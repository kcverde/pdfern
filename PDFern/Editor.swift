import AppKit
import CryptoKit
import Observation
import PDFKit

@MainActor @Observable
final class Editor {
    struct Field: Identifiable, Sendable {
        let id: String
        let page: Int
        let bounds: CGRect
        let value: String
        let limit: Int
        let required: Bool
        let hint: String?
        let printed: String
        let besideSignature: Bool

        var format: String? {
            FormDate.mask(printed) ?? FormDate.mask(hint ?? "") ?? FormDate.mask(id)
        }

        var requestsToday: Bool {
            let labels = [printed, hint ?? "", id]
            guard !labels.contains(where: FormDate.unrelated),
                ![id, hint ?? ""].contains(where: {
                    Attribute(label: $0) != nil || (Editor.excluded($0) && !FormDate.isToday($0))
                })
            else { return false }
            return labels.contains { FormDate.isToday($0, besideSignature: besideSignature) }
        }
    }
    enum Target: Hashable {
        case field(String)
        case text(UUID)

        func matches(_ item: ReviewItem) -> Bool {
            switch self {
            case .field(let name): return item.overlay == nil && item.id == name
            case .text(let id): return item.overlay == id
            }
        }
    }

    let url: URL
    let view: ReadingView
    let store: DraftStore
    let detached: Bool
    private let stamp: SourceStamp?
    private let restoredDigest: Data?
    private var prepared: Prepared?
    private var source: Data? { prepared?.data }
    private var preparation: Task<Void, Never>?
    var preparing: Bool { preparation != nil }
    private(set) var draft: Draft?
    var fields: [Field] { prepared?.fields ?? [] }
    private(set) var target: Target?
    private var baseline: Answers?
    private var originalRedo: [Answers] = []
    @ObservationIgnored private var renderedPages: [Int: (items: [PageItem], annotations: [PDFAnnotation])] = [:]
    private var timer: Task<Void, Never>?
    private var revision = 0
    private(set) var editVersion = UUID()
    private var didSubmit = false
    private(set) var dirty = false
    private var saveError: Error?
    var saveFailed: Bool { saveError != nil }
    var saveConflict: Bool { saveError as? CopyError == .draftConflict }
    private enum Placement { case text, field, markup }
    private var placement: (kind: Placement, page: Int, bounds: CGRect)? {
        didSet {
            if let placement { indicate(page: placement.page, bounds: placement.bounds) }
            else if oldValue != nil { clearIndicator() }
        }
    }
    var placing: Bool { placement?.kind == .text }
    var addingField: Bool { placement?.kind == .field }
    var placingMarkup: Bool { placement?.kind == .markup }
    private(set) var showing = false
    private(set) var exporting = false
    private(set) var inputWarning: String?
    private(set) var editingField: Field?
    var message: String?
    @ObservationIgnored var presentDraftAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    var text = ""
    var hasDraft: Bool { draft != nil }
    var canUndo: Bool { draft?.undo.isEmpty == false }
    var canRedo: Bool { draft?.redo.isEmpty == false }
    var signatureWarning: String? {
        if draft?.signatureRemoved == true {
            return "Signatures removed. Canceling an edit or using Undo won’t restore them."
        }
        if target != nil && draft?.signatures?.isEmpty == false {
            return "Typing removes signatures, even if you press Escape."
        }
        return nil
    }
    var status: String {
        if exporting { return "Exporting…" }
        if saveConflict { return "Save conflict" }
        if saveFailed { return "Couldn’t save" }
        if dirty { return "Saving…" }
        if detached { return "Saved version" }
        return hasDraft ? "Draft saved" : "Original unchanged"
    }

    init(
        url: URL, view: ReadingView, store: DraftStore, prepared: Prepared? = nil, draft: Draft? = nil,
        detached: Bool = false, profileVault: ProfileVault? = nil
    ) throws {
        if let profileVault { vault = profileVault }
        self.url = url
        self.view = view
        self.store = store
        self.detached = detached
        stamp = draft?.stamp ?? (try? SourceStamp(url))
        restoredDigest = draft?.digest
        if let prepared {
            guard prepared.count == view.document?.pageCount else { throw CopyError.changed }
            self.prepared = prepared
        }
        if let draft {
            guard prepared?.digest == draft.digest else { throw CopyError.changed }
            self.draft = draft
            if draft.answers.review != nil { try? vault.load() }
            didSubmit = true
            refresh()
        }
        view.blockOutput = { [weak self] in self?.hasRedactions == true }
        view.onFieldDrag = { [weak self] page, start, point, end in
            self?.dragField(page: page, from: start, to: point, end: end)
        }
        view.onPageClick = { [weak self] page, point in self?.click(page: page, at: point) ?? false }
    }

    func restoreViewport() {
        guard let draft else { return }
        if let scale = draft.scale {
            view.autoScales = false
            view.scaleFactor = scale
        }
        if draft.page > 0, let page = view.document?.page(at: draft.page - 1) { view.go(to: page) }
    }

    // Only value data crosses back to the view. Never inspect its live PDF off main.
    struct Prepared: Sendable {
        let data: Data
        let digest: Data
        let count: Int
        let rotated: Bool
        let fields: [Field]
        let targets: [ReviewItem]
    }

    nonisolated static func prepare(_ data: Data, expectedDigest: Data? = nil) throws -> Prepared {
        try Task.checkCancellation()
        let digest = Data(SHA256.hash(data: data))
        if let expectedDigest, digest != expectedDigest { throw CopyError.changed }
        guard let clean = PDFDocument(data: data) else { throw CopyError.changed }
        try Form.supported(clean, allowRotation: true)
        let rotated = (0..<clean.pageCount).contains { clean.page(at: $0)?.rotation != 0 }
        let widgets = Form.widgets(clean)
        let fields: [Field] = try widgets.compactMap { widget in
            try Task.checkCancellation()
            guard let page = widget.page, let name = widget.fieldName else { return nil }
            let top = CGRect(
                x: widget.bounds.minX - 2, y: widget.bounds.maxY, width: widget.bounds.width + 4, height: 20)
            let above = page.selection(for: top)?.string ?? ""
            let crop = page.bounds(for: .cropBox)
            let previous =
                page.annotations.filter {
                    $0.type == "Widget" && $0.bounds.maxX <= widget.bounds.minX
                        && $0.bounds.minY < widget.bounds.midY && $0.bounds.maxY > widget.bounds.midY
                }.map { $0.bounds.maxX }.max() ?? crop.minX
            let start = max(crop.minX, previous, widget.bounds.minX - 210)
            let side = CGRect(
                x: start, y: widget.bounds.minY + 2, width: max(0, widget.bounds.minX - 1 - start),
                height: max(1, widget.bounds.height - 4)
            ).intersection(crop)
            let leftLabel =
                side.isEmpty
                ? "" : page.selection(for: side)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // A form may have a generic field name and a printed caption to the left.
            // Retain only the field type and mask in the review, never the nearby page text.
            let printed: String
            if !Self.excluded(above), Attribute(label: above) == nil,
                !FormDate.isToday(above, besideSignature: true),
                Attribute(label: leftLabel) != nil || FormDate.isToday(leftLabel, besideSignature: true)
                    || Self.excluded(leftLabel)
            {
                printed = leftLabel
            } else {
                printed = above
            }
            let hint = widget.value(forAnnotationKey: .widgetTextLabelUI) as? String
            var besideSignature = false
            if [name, hint ?? "", printed].contains(where: { FormDate.isToday($0, besideSignature: true) }) {
                let left = CGRect(
                    x: page.bounds(for: .cropBox).minX, y: widget.bounds.minY - 20,
                    width: max(0, widget.bounds.minX - page.bounds(for: .cropBox).minX),
                    height: widget.bounds.height + 40)
                let nearby = page.selection(for: left)?.string ?? ""
                besideSignature =
                    nearby.localizedCaseInsensitiveContains("signature")
                    || nearby.localizedCaseInsensitiveContains("firma")
            }
            return Field(
                id: name, page: clean.index(for: page), bounds: widget.bounds,
                value: widget.widgetStringValue ?? "", limit: widget.maximumLength,
                required: ((widget.value(forAnnotationKey: .widgetFieldFlags) as? NSNumber)?.intValue ?? 0) & 2
                    != 0, hint: hint, printed: printed, besideSignature: besideSignature)
        }
        return Prepared(
            data: data, digest: digest, count: clean.pageCount,
            rotated: rotated, fields: fields, targets: try buildNativeTargets(fields))
    }

    // The first edit is lazy. A newer command supersedes a pending one, including a field click.
    private func deferUntilPrepared(_ action: @escaping @MainActor (Editor) -> Void) -> Bool {
        guard prepared == nil else { return false }
        guard let stamp else {
            message = CopyError.changed.localizedDescription
            return true
        }
        cancelPreparation()
        let job = Task.detached(priority: .userInitiated) { [url, restoredDigest] in
            guard try SourceStamp(url) == stamp else { throw CopyError.changed }
            let data = try Data(contentsOf: url)
            guard try SourceStamp(url) == stamp else { throw CopyError.changed }
            return try Self.prepare(data, expectedDigest: restoredDigest)
        }
        preparation = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard !Task.isCancelled, let self, let doc = self.view.document else { return }
                guard doc.pageCount == result.count, try SourceStamp(self.url) == stamp else {
                    throw CopyError.changed
                }
                self.prepared = result
                self.preparation = nil
                action(self)
            } catch {
                guard !Task.isCancelled else { return }
                self?.preparation = nil
                self?.message = error.localizedDescription
            }
        }
        return true
    }

    func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    private func requirePrepared(allowRotation: Bool = false) throws {
        guard let prepared else { throw CopyError.unavailable }
        if prepared.rotated && !allowRotation { throw CopyError.incompatible }
    }

    // Document-session inputs only. Never include these in Draft or Answers.
    struct AutofillSetup {
        private(set) var selectedProfileID: UUID?
        var selectedReferenceIDs = Set<UUID>()
        private var selectionsByProfile: [UUID: Set<UUID>] = [:]
        private var knownReferenceIDs = Set<UUID>()
        var sessionFiles: [ReferenceFile] = []
        var oneOffNote = ""

        mutating func select(_ profile: Profile?, review: Review?) {
            let ids = Set(profile?.references.map(\.id) ?? [])
            let saved = review?.profileID == profile?.id ? review?.referenceIDs : nil
            if selectedProfileID != profile?.id {
                if let selectedProfileID { selectionsByProfile[selectedProfileID] = selectedReferenceIDs }
                selectedProfileID = profile?.id
                sessionFiles = []
                oneOffNote = ""
                // Live choices take precedence, including an explicit empty selection.
                selectedReferenceIDs = profile.flatMap { selectionsByProfile[$0.id] } ?? saved ?? ids
            } else if saved == nil {
                selectedReferenceIDs.formUnion(ids.subtracting(knownReferenceIDs))
            }
            selectedReferenceIDs.formIntersection(ids)
            knownReferenceIDs = ids
        }
    }
    var autofillSetup = AutofillSetup()

    enum Inspector { case setup, review, sign, learn, markup, redact }
    var drawingRegion = false
    var markTool = PageMark.Tool.highlight
    var markInk = PageMark.Ink.yellow
    var markWidth: CGFloat = 2
    var markText = ""
    private var markID: UUID?
    private var drawingPoints: [CGPoint] = []
    private var drawing: PDFAnnotation?
    var inspector: Inspector? {
        didSet {
            if inspector == .setup || inspector == .review { scans?.requestAll() }
            if oldValue == .markup || oldValue == .redact { clearDrawing() }
            if oldValue == .redact { drawingRegion = false }
            if oldValue == .sign && inspector != .sign { clearMarkPreview() }
            if oldValue == .review && inspector != .review {
                learningConfirmation = nil
                clearIndicator()
            }
            if review != nil && (oldValue == .redact || inspector == .redact) && oldValue != inspector {
                refresh()
            }
        }
    }
    private(set) var learningConfirmation: String?
    var vault = ProfileVault.shared
    var selectedReviewID: String? {
        didSet { if oldValue != nil && selectedReviewID == nil && inspector == .review { clearIndicator() } }
    }
    func closeInspector() {
        inspector = nil
        view.window?.makeFirstResponder(view)
    }
    func escapeInspector() {
        if inspector == .review && selectedReviewID != nil { selectedReviewID = nil } else { closeInspector() }
    }
    private(set) var pendingMark: VisualSignature?
    private var provisional = Set<String>()
    @ObservationIgnored private var originalColors: [ObjectIdentifier: NSColor?] = [:]
    var hasProvisionalPreviews: Bool { !provisional.isEmpty }
    var editingSuggestion: Bool {
        switch target {
        case .field(let id): provisional.contains(id)
        case .text(let id): provisional.contains("scan-" + id.uuidString)
        case nil: false
        }
    }
    var scans: ScanIndex?
    private var guides: [PDFAnnotation] = []
    private(set) var preview: [BlankField]?
    private var previewPage: Int?
    var chosen: UUID?
    var templateNote: String?
    var templates = TemplateStore()

    func blanks(_ index: Int) -> [BlankField] {
        if let preview, previewPage == index { return preview }
        return draft?.answers.layouts?[index] ?? scans?.pages[index]?.fields ?? []
    }

    func clearGuides() {
        let previous = guides
        guides = []
        let page = previous.first?.page
        for mark in previous { mark.page?.removeAnnotation(mark) }
        if let page { view.annotationsChanged(on: page) }
    }

    func showGuides(_ index: Int) {
        clearGuides()
        if previewPage != index {
            preview = nil
            previewPage = nil
        }
        guard showing, let scan = scans?.pages[index], let page = view.document?.page(at: index) else { return }
        for field in blanks(index) {
            let mark = PDFAnnotation(bounds: scan.pageRect(field.unit), forType: .square, withProperties: nil)
            let color: NSColor = preview != nil ? .systemOrange : .systemBlue
            mark.color = color.withAlphaComponent(chosen == field.id ? 1 : 0.6)
            mark.interiorColor = color.withAlphaComponent(chosen == field.id ? 0.13 : 0.04)
            mark.shouldPrint = false
            let border = PDFBorder()
            border.lineWidth = chosen == field.id ? 1.5 : 0.75
            border.style = .dashed
            border.dashPattern = [4, 3]
            mark.border = border
            guides.append(mark)
            page.addAnnotation(mark)
        }
        if !guides.isEmpty { view.annotationsChanged(on: page) }
    }

    func leaveFieldTools() {
        if addingField { placement = nil }
        endPreview(apply: false)
    }

    func inspectFields(_ index: Int) {
        if deferUntilPrepared({ $0.inspectFields($0.scans?.visible ?? index) }) { return }
        guard !hasRedactions else { return }
        do {
            try requirePrepared()
            finish()
            showing = true
            chosen = blanks(index).first?.id
            showGuides(index)
        } catch { message = error.localizedDescription }
    }

    func fill(_ field: BlankField, on index: Int) {
        guard let scan = scans?.pages[index], preview == nil else { return }
        placement = nil
        let rect = scan.pageRect(field.unit)
        pending = OverlayText(id: field.id, page: index, bounds: rect, text: "")
        chosen = field.id
        select(.text(field.id))
        showGuides(index)
        if let page = view.document?.page(at: index), !view.visiblePages.contains(page) {
            view.go(to: rect, on: page)
        }
    }

    // A drag previews the outline only. Commit one undo step on mouse-up.
    func dragField(page: PDFPage, from start: CGPoint, to point: CGPoint, end: Bool) {
        if inspector == .redact && drawingRegion {
            dragRegion(page, start, point, end)
            return
        }
        if inspector == .markup {
            dragMark(page, start, point, end)
            return
        }
        guard showing, preview == nil, case .text(let id) = target, chosen == id,
            let pdf = view.document, let scan = scans?.pages[pdf.index(for: page)]
        else { return }
        let index = pdf.index(for: page)
        var items = blanks(index)
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let original = scan.pageRect(items[i].unit)
        guard original.contains(start) else { return }
        let dx = point.x - start.x
        let dy = point.y - start.y
        if hypot(dx, dy) * view.scaleFactor < 3 {
            if end { indicate(page: index, bounds: original) }
            return
        }
        let crop = scan.crop
        var rect = original
        if start.x > original.maxX - min(original.width / 3, 10 / view.scaleFactor) {
            rect.size.width = max(24, min(original.width + dx, crop.maxX - original.minX))
            rect.size.height = max(14, min(original.height + dy, crop.maxY - original.minY))
        } else {
            rect.origin.x = max(crop.minX, min(original.minX + dx, crop.maxX - original.width))
            rect.origin.y = max(crop.minY, min(original.minY + dy, crop.maxY - original.height))
        }
        if !end {
            indicator?.bounds = rect
            return
        }
        items[i].unit = CGRect(
            x: (rect.minX - crop.minX) / crop.width, y: (rect.minY - crop.minY) / crop.height,
            width: rect.width / crop.width, height: rect.height / crop.height)
        changeLayout(items, on: index)
    }

    func addField() {
        finish()
        beginPlacement(.field, width: 140)
    }

    func hasAutofillAnswer(_ field: BlankField, on index: Int) -> Bool {
        review?.items.contains {
            $0.page == index && $0.overlay == field.id && $0.confirmed && !$0.manual && !$0.skipped
        } == true
    }

    func changeLayout(_ fields: [BlankField], on index: Int) {
        guard let scan = scans?.pages[index], stamp != nil, prepared != nil else { return }
        if addingField { placement = nil }
        let old = blanks(index)
        guard
            fields.allSatisfy({ field in
                let rect = scan.pageRect(field.unit)
                return rect.width >= 24 && rect.height >= 14
                    && scan.crop.insetBy(dx: -0.001, dy: -0.001).contains(rect)
                    && !scan.widgets.contains { $0.intersects(rect) }
            })
        else {
            message = "Keep fields on the page and clear of native form fields."
            return
        }
        // Removing the guide would detach the unfinished edit as ordinary printable text.
        if review?.items.contains(where: { item in
            item.unfinished && item.page == index && item.overlay != nil
                && !fields.contains { $0.id == item.overlay }
        }) == true {
            message = "Finish or clear the pending edit before removing its field."
            return
        }
        var fields = fields
        var changedMeaning = Set<UUID>()
        for i in fields.indices {
            let field = fields[i]
            guard let prior = old.first(where: { $0.id == field.id }), prior != field else { continue }
            let bounds = scan.pageRect(field.unit)
            if field.unit != prior.unit, draft?.answers.overlays.contains(where: {
                $0.page == index && $0.id != field.id && $0.bounds.intersects(bounds)
            }) == true {
                message = "Keep fields clear of other answers."
                return
            }
            let before = scan.caption(above: prior)
            let after = scan.caption(above: field)
            // Follow a new caption only if the old role was inferred. Keep explicit corrections.
            if field.role == prior.role, before != after, let after,
                prior.role == .inferred(from: before?.text ?? "")
            {
                fields[i].role = .inferred(from: after.text)
            }
            if prior.role != fields[i].role || before != after
                || scan.requestsToday(prior) != scan.requestsToday(fields[i])
            {
                if draft?.answers.overlays.contains(where: { $0.id == field.id && $0.page == index }) == true,
                    !hasAutofillAnswer(prior, on: index)
                {
                    message = "Clear the manual answer before changing the field’s role or caption."
                    return
                }
                changedMeaning.insert(field.id)
            }
        }
        // Layout edits end text entry without accepting a pending review answer.
        endEditing()
        var next = draft?.answers ?? Answers()
        if next.layouts == nil { next.layouts = [:] }
        next.layouts?[index] = fields
        for field in old {
            if let i = next.overlays.firstIndex(where: { $0.id == field.id && $0.page == index }) {
                if !changedMeaning.contains(field.id),
                    let replacement = fields.first(where: { $0.id == field.id })
                {
                    next.overlays[i].bounds = scan.pageRect(replacement.unit)
                } else if hasAutofillAnswer(field, on: index) {
                    // Use the original review before the guide and its provenance disappear together.
                    next.overlays.remove(at: i)
                } else {
                    // Keep manual text independently editable when its guide is gone.
                    next.overlays[i].id = UUID()
                }
            }
        }
        if var review = next.review {
            review.items.removeAll { item in
                item.page == index && item.overlay != nil && !fields.contains { $0.id == item.overlay }
            }
            for (offset, field) in fields.enumerated() {
                guard let prior = old.first(where: { $0.id == field.id }), prior != field else { continue }
                let row = review.items.firstIndex { $0.page == index && $0.overlay == field.id }
                if let row, !changedMeaning.contains(field.id) {
                    review.items[row].bounds = scan.pageRect(field.unit)
                } else if let fresh = Self.scanTarget(
                    field, scan: scan, page: index, offset: offset, overlays: next.overlays)
                {
                    // A previously protected location may have had no review row.
                    if let row {
                        review.items[row] = fresh
                    } else {
                        review.items.append(fresh)
                    }
                } else if let row {
                    review.items.remove(at: row)
                }
            }
            Self.markRepeatedFields(in: &review.items)
            next.review = review
        }
        commit(next)
    }

    func saveTemplate(_ index: Int) {
        guard let scan = scans?.pages[index] else { return }
        do {
            try templates.save(blanks(index), page: scan)
            templateNote = "Blank template saved for matching pages."
        } catch { message = "Couldn’t save the template. Check Keychain and disk access." }
    }

    func previewTemplate(_ index: Int) {
        guard let scan = scans?.pages[index] else { return }
        do {
            finish()
            // Give every application its own field identities, even on repeated pages.
            preview = try templates.load(scan).map { BlankField(unit: $0.unit, role: $0.role) }
            previewPage = index
            showGuides(index)
        } catch { message = "No readable template matches this page." }
    }

    func endPreview(apply: Bool) {
        guard let fields = preview, let index = previewPage else { return }
        preview = nil
        previewPage = nil
        if apply {
            // Template fields have fresh IDs. Only text that survives replacement can collide.
            let removedAnswers = Set(blanks(index).filter { hasAutofillAnswer($0, on: index) }.map(\.id))
            if let scan = scans?.pages[index],
                draft?.answers.overlays.contains(where: { answer in
                    answer.page == index && !removedAnswers.contains(answer.id)
                        && fields.contains { scan.pageRect($0.unit).intersects(answer.bounds) }
                }) == true
            {
                message = "A template field overlaps an existing answer. Apply the template to a blank copy."
                showGuides(index)
                return
            }
            changeLayout(fields, on: index)
            if blanks(index) == fields { chosen = fields.first?.id }
        }
        showGuides(index)
    }

    func toggle() {
        if deferUntilPrepared({ $0.toggle() }) { return }
        guard !hasRedactions else { return }
        if showing {
            finish()
            showing = false
            preview = nil
            clearGuides()
            return
        }
        do {
            try requirePrepared()
            showing = true
            let index = scans?.visible ?? 0
            showGuides(index)
            if let first = fields.first {
                select(.field(first.id), reveal: true)
            } else if scans == nil {
                place()
            }
        } catch { message = error.localizedDescription }
    }

    func place() {
        finish()
        leaveFieldTools()
        showing = true
        beginPlacement(.text, width: 220)
    }

    func click(page: PDFPage, at point: CGPoint) -> Bool {
        guard let document = view.document else { return false }
        let index = document.index(for: page)
        if inspector == .redact { return drawingRegion && !exporting }
        if inspector == .markup { return startMark(page, index, point) }
        if hasRedactions { return false }
        if inspector == .sign, var mark = pendingMark {
            mark.page = index
            mark.bounds.origin = CGPoint(x: point.x, y: point.y)
            previewMark(mark)
            return true
        }
        if inspector == .review {
            let native = fields.first { $0.page == index && $0.bounds.contains(point) }
            if let item = review?.items.first(where: {
                ($0.overlay == nil && $0.id == native?.id) || ($0.page == index && $0.bounds.contains(point))
            }) {
                selectedReviewID = item.id
                indicate(page: index, bounds: native?.bounds ?? item.bounds)
                return true
            }
        }
        guard inspector == nil else { return false }
        if preview != nil { return false }
        if showing, !placing, let scan = scans?.pages[index] {
            if addingField {
                let box = scan.crop
                let rect = CGRect(
                    x: max(0, min((point.x - box.minX) / box.width, 1 - 140 / box.width)),
                    y: max(0, min((point.y - box.minY - 11) / box.height, 1 - 22 / box.height)),
                    width: 140 / box.width, height: 22 / box.height)
                let added = BlankField(unit: rect)
                changeLayout(blanks(index) + [added], on: index)
                if blanks(index).contains(where: { $0.id == added.id }) {
                    chosen = added.id
                    showGuides(index)
                }
                return true
            }
            if let blank = blanks(index).first(where: { scan.pageRect($0.unit).contains(point) }),
                draft?.answers.overlays.contains(where: {
                    $0.page == index && $0.id != blank.id && $0.bounds.contains(point)
                }) != true
            {
                fill(blank, on: index)
                return true
            }
        }
        let widget = page.annotations.first {
            $0.type == "Widget" && $0.shouldDisplay && $0.widgetFieldType == .text && $0.bounds.contains(point)
        }
        let overlay = draft?.answers.overlays.last { $0.page == index && $0.bounds.contains(point) }
        guard widget != nil || overlay != nil || placing else {
            if target != nil { finish() }
            return false
        }
        if deferUntilPrepared({ [weak page] editor in
            if let page { _ = editor.click(page: page, at: point) }
        }) { return true }
        do {
            try requirePrepared()
            if let overlay, !placing {
                select(.text(overlay.id))
            } else if let widget, !placing {
                guard let name = widget.fieldName,
                    let field = fields.first(where: { $0.id == name && $0.page == index && $0.bounds == widget.bounds })
                else { return false }
                select(.field(name), occurrence: field)
                indicate(page: index, bounds: widget.bounds)
            } else {
                let box = page.bounds(for: .cropBox)
                guard page.rotation == 0, box.width >= 48, box.height >= 22 else {
                    throw CopyError.incompatible
                }
                let x = min(max(point.x, box.minX), box.maxX - 48)
                let y = min(max(point.y - 11, box.minY), box.maxY - 22)
                let bounds = CGRect(x: x, y: y, width: min(220, box.maxX - x), height: 22)
                let item = OverlayText(page: index, bounds: bounds, text: "")
                pending = item
                select(.text(item.id))
            }
        } catch { message = error.localizedDescription }
        return true
    }

    private var pending: OverlayText?
    private var indicator: PDFAnnotation?

    private func indicate(page: Int, bounds: CGRect) {
        clearIndicator()
        guard let page = view.document?.page(at: page) else { return }
        let outline = PDFAnnotation(
            bounds: bounds.insetBy(dx: -1, dy: -1), forType: .square, withProperties: nil)
        outline.color = .systemBlue
        outline.shouldPrint = false
        let border = PDFBorder()
        border.lineWidth = 1.25
        outline.border = border
        page.addAnnotation(outline)
        indicator = outline
    }

    private func clearIndicator() {
        if let indicator { indicator.page?.removeAnnotation(indicator) }
        indicator = nil
    }

    func select(_ selection: Target, reveal: Bool = false, occurrence: Field? = nil) {
        confirmPendingEdit()
        showing = true
        placement = nil
        baseline = draft?.answers ?? Answers()
        originalRedo = draft?.redo ?? []
        target = selection
        inputWarning = nil
        editingField = nil
        var location: (page: Int, box: CGRect)?
        switch selection {
        case .field(let name):
            let field = occurrence ?? fields.first { $0.id == name }
            editingField = field
            if let field { location = (field.page, field.bounds) }
            text = draft?.answers.fields[name] ?? field?.value ?? ""
            if reveal, let field, let page = view.document?.page(at: field.page) {
                indicate(page: field.page, bounds: field.bounds)
                view.go(to: field.bounds, on: page)
            }
        case .text(let id):
            let item = baseline?.overlays.first { $0.id == id } ?? pending
            if let item {
                location = (item.page, item.bounds)
                indicate(page: item.page, bounds: item.bounds)
            }
            text = proposal("scan-" + id.uuidString) ?? item?.text ?? ""
        }
        if case .field(let name) = selection, let proposed = proposal(name) { text = proposed }
        view.endInput()
        if let location, let page = view.document?.page(at: location.page), view.window != nil {
            if !view.visibleRect.intersects(view.convert(location.box, from: page)) {
                view.go(to: location.box, on: page)
            }
            view.beginInput(InlineField(editor: self, page: page, box: location.box))
        }
    }

    func advance(_ direction: Int) {
        let names = fields.map(\.id).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if let page = scans?.visible, case .text(let id) = target {
            let items = blanks(page)
            if let i = items.firstIndex(where: { $0.id == id }) {
                fill(items[(i + items.count + direction) % items.count], on: page)
                return
            }
        }
        guard !names.isEmpty else {
            finish()
            return
        }
        var index = direction > 0 ? -1 : 0
        if case .field(let name) = target { index = names.firstIndex(of: name) ?? index }
        select(.field(names[(index + names.count + direction) % names.count]), reveal: true)
    }

    // Only overlays change while editing. Index the live widgets once per page,
    // keeping separate bounds and fonts for repeated occurrences of a field.
    @ObservationIgnored private var widgetsByPage: [Int: [String: [PDFAnnotation]]] = [:]

    private func widget(for field: Field) -> PDFAnnotation? {
        if widgetsByPage[field.page] == nil, let page = view.document?.page(at: field.page) {
            let widgets = page.annotations.filter { $0.type == "Widget" }
            widgetsByPage[field.page] = Dictionary(grouping: widgets) { $0.fieldName ?? "" }
        }
        return widgetsByPage[field.page]?[field.id]?.first { $0.bounds == field.bounds }
    }

    private func fits(_ value: String, in field: Field) -> Bool {
        guard let widget = widget(for: field) else { return false }
        return Form.fits(value, in: field.bounds, font: widget.font)
    }

    var overflow: Bool {
        guard let answers = draft?.answers else { return false }
        for field in fields {
            if let value = answers.fields[field.id],
                !fits(value, in: field)
            {
                return true
            }
        }
        return answers.overlays.contains {
            !Form.fits($0.text, in: $0.bounds, font: NSFont(name: "Helvetica", size: 12))
        }
    }

    func update(_ typed: String) {
        guard let target, let baseline, let prepared, let stamp else { return }
        guard !typed.contains(where: \.isNewline) else {
            warnAboutInput("Enter a single line of text.")
            return
        }
        let input = typed.allSatisfy(\.isWhitespace) ? "" : typed
        var next = baseline
        switch target {
        case .field(let name):
            if let limit = fields.first(where: {
                $0.id == name && $0.limit > 0 && input.utf16.count > $0.limit
            })?.limit {
                warnAboutInput(limit == 1 ? "This field allows one character." : "This field allows up to \(limit) characters.")
                return
            }
            next.fields[name] = input == fields.first(where: { $0.id == name })?.value ? nil : input
        case .text(let id):
            guard var item = baseline.overlays.first(where: { $0.id == id }) ?? pending else { return }
            if !input.isEmpty && blanks(item.page).contains(where: { $0.id == id }) {
                var layouts = next.layouts ?? [:]
                layouts[item.page] = blanks(item.page)
                next.layouts = layouts
            }
            item.text = input
            next.overlays.removeAll { $0.id == id }
            if !input.isEmpty { next.overlays.append(item) }
        }
        if let i = baseline.review?.items.firstIndex(where: target.matches), let previous = baseline.review?.items[i] {
            let existing = previous.value(in: baseline)
            let preview = previous.previewValue
            // Returning to the displayed suggestion restores the preview, including its approval rules.
            if previous.matches(input, answer: preview)
                || (previous.confirmed && !previous.manual && previous.matches(input, answer: existing))
            {
                next = baseline
            } else if input != existing || (input.isEmpty && preview != nil) {
                next.review?.items[i].manual = !input.isEmpty
                next.review?.items[i].fromTemporary =
                    (previous.fromTemporary && !input.isEmpty)
                    || previous.matchesTemporary(input)
                if input.isEmpty { next.review?.items[i].candidates = [] }
                next.review?.items[i].confirmed = false
                next.review?.items[i].skipped = false
                next.review?.items[i].chosen = nil
            }
        }
        inputWarning = nil
        text = typed
        if draft == nil {
            guard next != baseline else { return }
            draft = Draft(stamp: stamp, digest: prepared.digest)
        }
        guard var current = draft, next != current.answers else { return }
        if current.answers == baseline {
            current.undo.append(baseline)
            current.undo = Array(current.undo.suffix(100))
        }
        current.redo.removeAll()
        if next == baseline {
            _ = current.undo.popLast()
            current.redo = originalRedo
        }
        current.answers = next
        draft = current
        refresh()
        schedule()
    }

    // Keep confirmation in the same undo step as typing, including when moving between fields.
    private func confirmPendingEdit(confirmRecovered: Bool = false) {
        guard let baseline, var current = draft, let target,
            let index = current.answers.review?.items.firstIndex(where: target.matches),
            let item = current.answers.review?.items[index], item.unfinished
        else { return }
        let value = item.value(in: current.answers)
        guard !value.allSatisfy(\.isWhitespace), fits(value, item) else { return }
        if value == item.value(in: baseline) {
            // Only Return or Apply approves untouched recovered text. Make that approval undoable.
            guard confirmRecovered else { return }
            var next = current.answers
            next.review?.items[index].confirmed = true
            commit(next)
            return
        }
        current.answers.review?.items[index].confirmed = true
        draft = current
        refresh()
        schedule()
    }

    func finish(cancel: Bool = false, confirmRecovered: Bool = false) {
        // Only Apply or Return may accept an untouched suggestion. Show the evidence
        // for uncertain matches, even when there is just one possible value.
        if confirmRecovered, !cancel, let target, let item = review?.items.first(where: target.matches),
            !text.isEmpty, item.matches(text, answer: item.previewValue)
        {
            endEditing()
            if item.state == .ready && reviewIsCurrent {
                do { try acceptReady(only: item.id) } catch { message = error.localizedDescription }
            } else {
                openInspector(.review)
                if inspector == .review { locate(item) }
            }
            return
        }
        if !cancel { confirmPendingEdit(confirmRecovered: confirmRecovered) }
        if cancel, let baseline, var current = draft, current.answers != baseline {
            current.answers = baseline
            _ = current.undo.popLast()
            current.redo = originalRedo
            draft = current
            refresh()
            schedule()
        }
        endEditing()
    }

    private func warnAboutInput(_ warning: String) {
        guard inputWarning != warning else { return }
        inputWarning = warning
        announce(warning)
    }

    private func endEditing() {
        view.endInput()
        editingField = nil
        inputWarning = nil
        placement = nil
        clearIndicator()
        baseline = nil
        originalRedo = []
        target = nil
        pending = nil
        text = ""
        view.window?.makeFirstResponder(view)
    }

    func undo(redo: Bool = false) {
        guard !exporting else { return }
        if inspector == .markup || inspector == .redact { clearDrawing() }
        finish()
        guard var current = draft else { return }
        if redo {
            guard let next = current.redo.popLast() else { return }
            current.undo.append(current.answers)
            current.answers = next
        } else {
            guard let prior = current.undo.popLast() else { return }
            current.redo.append(current.answers)
            current.answers = prior
        }
        draft = current
        refresh()
        schedule()
    }

    func proposal(_ id: String) -> String? {
        guard reviewIsCurrent, let item = review?.items.first(where: { $0.id == id }),
            let value = item.previewValue, fits(value, item)
        else { return nil }
        return value
    }

    private func refresh(previewing mark: VisualSignature? = nil) {
        if pendingMark != nil { clearIndicator() }
        pendingMark = mark
        guard let pdf = view.document else { return }
        var answers = draft?.answers ?? Answers()
        if hasRedactions || inspector == .redact { answers = answers.forOutput }
        var proposedIDs = Set<String>()
        if !hasRedactions, inspector != .redact, reviewIsCurrent, let ready = answers.review?.items {
            for item in ready where item.value(in: answers).isEmpty {
                if let value = item.previewValue, !value.isEmpty, fits(value, item) {
                    proposedIDs.insert(item.id)
                    item.put(value, in: &answers)
                }
            }
        }
        var changed = Set<Int>()
        for field in fields {
            guard let widget = widget(for: field) else { continue }
            let value = answers.fields[field.id] ?? field.value
            let ready = proposedIDs.contains(field.id)
            if ready != provisional.contains(field.id) {
                let id = ObjectIdentifier(widget)
                if ready {
                    if originalColors.index(forKey: id) == nil {
                        originalColors.updateValue(widget.fontColor, forKey: id)
                    }
                    widget.fontColor = NSColor(srgbRed: 0.13, green: 0.33, blue: 0.77, alpha: 1)
                } else if let original = originalColors.removeValue(forKey: id) {
                    widget.fontColor = original
                }
                changed.insert(field.page)
            }
            if (widget.widgetStringValue ?? "") != value {
                widget.widgetStringValue = value
                changed.insert(field.page)
            }
        }
        if provisional != proposedIDs {
            provisional = proposedIDs
            view.inlineField?.setAccessibilityLabel(editingLabel)
        }
        refreshAnnotations(answers, in: pdf, changed: &changed)
        if hasRedactions {
            showing = false
            if inspector != nil && inspector != .redact { inspector = .redact }
        }
        for index in changed { if let page = pdf.page(at: index) { view.annotationsChanged(on: page) } }
        if let scans { showGuides(scans.visible) }
        view.needsDisplay = true
    }

    // Compare the displayed content, including preview styling, independently of undo history.
    // Each page keeps its drawing order. Transient selection and drag guides are managed separately.
    private enum PageItem: Equatable {
        case text(OverlayText, proposed: Bool)
        case suggestion(CGRect)
        case mark(PageMark)
        case signature(VisualSignature, preview: Bool)
        case region(RedactionRegion)

        @MainActor func annotations() -> [PDFAnnotation] {
            switch self {
            case .suggestion(let box):
                let line = PDFAnnotation(
                    bounds: CGRect(x: box.minX, y: box.minY, width: box.width, height: 3),
                    forType: .line, withProperties: nil)
                line.startPoint = CGPoint(x: 0, y: 1.5)
                line.endPoint = CGPoint(x: box.width, y: 1.5)
                let border = PDFBorder()
                border.lineWidth = 1.5
                border.style = .dashed
                border.dashPattern = [4, 3]
                line.border = border
                line.color = .systemBlue
                line.isReadOnly = true
                line.shouldPrint = false
                return [line]
            case .text(let item, let proposed):
                let annotation = Form.overlay(item)
                if proposed {
                    annotation.fontColor = NSColor(srgbRed: 0.13, green: 0.33, blue: 0.77, alpha: 1)
                    annotation.shouldPrint = false
                }
                annotation.isReadOnly = true
                return [annotation]
            case .mark(let mark):
                let annotation = mark.annotation()
                if mark.tool.needsText { annotation.isReadOnly = true }
                return [annotation]
            case .signature(let signature, let preview):
                let annotations = signature.annotations()
                if preview {
                    for annotation in annotations { annotation.shouldPrint = false }
                }
                return annotations
            case .region(let region): return [Editor.regionGuide(region.bounds)]
            }
        }
    }

    private func refreshAnnotations(_ answers: Answers, in pdf: PDFDocument, changed: inout Set<Int>) {
        var pages: [Int: [PageItem]] = [:]
        for item in answers.overlays {
            let proposed = !provisional.isEmpty && provisional.contains("scan-" + item.id.uuidString)
            pages[item.page, default: []].append(.text(item, proposed: proposed))
            if proposed { pages[item.page, default: []].append(.suggestion(item.bounds)) }
        }
        if !provisional.isEmpty {
            for field in fields where provisional.contains(field.id) {
                pages[field.page, default: []].append(.suggestion(field.bounds))
            }
        }
        for mark in answers.marks ?? [] where mark.tool != .select {
            pages[mark.page, default: []].append(.mark(mark))
        }
        // The preview takes the original's place only on screen. Autosave still sees the approval.
        for signature in draft?.signatures ?? [] where signature.id != pendingMark?.id {
            pages[signature.page, default: []].append(.signature(signature, preview: false))
        }
        if let pendingMark {
            pages[pendingMark.page, default: []].append(.signature(pendingMark, preview: true))
        }
        for region in answers.redactions ?? [] {
            pages[region.page, default: []].append(.region(region))
        }

        // Include pages that lost their last annotation through undo, discard or signature removal.
        for index in Set(renderedPages.keys).union(pages.keys) {
            guard renderedPages[index]?.items != pages[index], let page = pdf.page(at: index) else { continue }
            if let previous = renderedPages.removeValue(forKey: index) {
                for annotation in previous.annotations { page.removeAnnotation(annotation) }
            }
            if let items = pages[index] {
                let annotations = items.flatMap { $0.annotations() }
                for annotation in annotations { page.addAnnotation(annotation) }
                renderedPages[index] = (items, annotations)
            }
            changed.insert(index)
        }
    }

    private func captureViewport() {
        if let page = view.currentPage, let document = view.document {
            draft?.page = document.index(for: page) + 1
        }
        draft?.scale = view.autoScales ? nil : view.scaleFactor
    }

    private func schedule() {
        editVersion = UUID()
        if !didSubmit, let draft, draft.signatures?.isEmpty != false, draft.signatureRemoved != true,
            draft.answers == Answers(), draft.undo.isEmpty, draft.redo.isEmpty
        {
            timer?.cancel()
            timer = nil
            dirty = false
            self.draft = nil
            return
        }
        dirty = true
        revision += 1
        guard timer == nil, !saveConflict else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.captureViewport()
            guard let draft = self.draft, let source = self.source else { return }
            let version = self.revision
            self.didSubmit = true
            self.store.save(draft, source: source) { [weak self] result in
                guard let self, self.revision == version else { return }
                self.recordSave(result)
                if self.saveConflict { self.message = self.saveError?.localizedDescription }
            }
        }
    }

    private func recordSave(_ result: Result<Void, Error>) {
        switch result {
        case .success: saveError = nil
        case .failure(let error): saveError = error
        }
        dirty = saveFailed
    }

    func saveWorkingCopy() {
        guard hasDraft, !exporting, view.window?.makeFirstResponder(nil) != false else { return }
        finish()
        if !flush() {
            message = saveConflict ? CopyError.draftConflict.localizedDescription
                : "Couldn’t save the working copy. Keep this window open and try Save Draft again."
        }
    }

    @discardableResult func flush() -> Bool {
        timer?.cancel()
        timer = nil
        revision += 1
        let page = draft?.page
        let scale = draft?.scale
        captureViewport()
        guard let draft, let source else { return true }
        if !dirty && !saveFailed && page == draft.page && scale == draft.scale { return true }
        didSubmit = true
        recordSave(Result { try store.flush(draft, source: source) })
        return !saveFailed
    }

    func discard() throws {
        cancelPreparation()
        editVersion = UUID()
        timer?.cancel()
        timer = nil
        revision += 1
        do { try store.discard() } catch {
            if hasDraft && error as? CopyError == .draftConflict {
                recordSave(.failure(error))
            } else if dirty {
                schedule()
            }
            throw error
        }
        finish()
        inspector = nil
        autofillSetup = AutofillSetup()
        draft = nil
        didSubmit = false
        dirty = false
        saveError = nil
        refresh()
        showing = false
        clearGuides()
        if detached { view.window?.close() }
        prepared = nil
        widgetsByPage.removeAll()
    }

    func prepareSave(_ present: @escaping @MainActor (SaveSource) -> Void) {
        guard !hasRedactions, !exporting, !overflow else { return }
        if deferUntilPrepared({ $0.prepareSave(present) }) { return }
        guard view.window?.makeFirstResponder(nil) != false else { return }
        finish()
        guard !overflow, let prepared, let stamp, let suffix = exportSuffix() else { return }
        var snapshot = SaveSource(url: url, stamp: stamp, count: prepared.count)
        snapshot.data = prepared.data
        snapshot.draft = draft
        snapshot.rotated = prepared.rotated
        snapshot.suffix = suffix
        if let scans, scans.ready, scans.digest == prepared.digest {
            snapshot.recognition = SearchablePDF(
                source: prepared.data, digest: prepared.digest, pages: scans.pages, draft: snapshot.appliedDraft)
        }
        present(snapshot)
    }
}

extension Editor {
    var review: Review? { draft?.answers.review }
    var reviewIsCurrent: Bool {
        guard let review else { return false }
        return vault.profile(review.profileID)?.revision == review.revision
    }

    func openAutofill() {
        openInspector(review == nil ? .setup : .review)
    }

    func selectAutofillProfile(_ profile: Profile?) {
        autofillSetup.select(profile, review: review)
    }

    func openInspector(_ panel: Inspector) {
        if deferUntilPrepared({ $0.openInspector(panel) }) { return }
        do {
            guard panel == .redact || !hasRedactions else { throw CopyError.pendingRedactions }
            try requirePrepared(allowRotation: panel == .redact)
            if panel == .redact
                && (view.document?.allowsCopying != true || view.document?.allowsPrinting != true)
            {
                throw CopyError.protected
            }
            if panel == .setup || panel == .review || panel == .learn { try vault.load() }
            finish()
            leaveFieldTools()
            showing = false
            clearGuides()
            if panel == .setup {
                let selected = vault.profile(autofillSetup.selectedProfileID)
                    ?? vault.profile(review?.profileID)
                    ?? (vault.profiles.count == 1 ? vault.profiles.first : nil)
                selectAutofillProfile(selected)
            }
            inspector = panel
            if panel == .review { refresh() }
        } catch { message = error.localizedDescription }
    }

    func profileDidChange() {
        if review != nil && !reviewIsCurrent { refresh() }
    }

    private func commit(_ next: Answers) {
        guard let prepared, let stamp else { return }
        var current = draft ?? Draft(stamp: stamp, digest: prepared.digest)
        guard next != current.answers else { return }
        current.undo = Array((current.undo + [current.answers]).suffix(100))
        current.redo.removeAll()
        current.answers = next
        draft = current
        refresh()
        schedule()
    }

    func refreshAutofill() throws {
        guard let review, let profile = vault.profile(review.profileID) else { throw CopyError.staleProfile }
        try propose(profile: profile, referenceIDs: review.referenceIDs ?? [])
    }

    func propose(profile: Profile, referenceIDs: Set<UUID>, session: [ReferenceFile] = [], note: String = "")
        throws
    {
        let plan = try prepareAutofill(
            profile: profile, referenceIDs: referenceIDs, session: session, note: note)
        try applyAutofill(plan, matches: [], included: [], engine: nil)
    }

    struct AutofillPlan {
        let request: AutofillRequest
        let answers: Answers
        let review: Review
        let editVersion: UUID
        let partialScan: Bool
        let scanVersion: UUID?
        let documentID: ObjectIdentifier
    }

    nonisolated private static func buildNativeTargets(_ fields: [Field]) throws -> [ReviewItem] {
        var items: [ReviewItem] = []
        let groups = Dictionary(grouping: fields, by: \.id)
        var seen = Set<String>()
        for field in fields where seen.insert(field.id).inserted {
            try Task.checkCancellation()
            guard let group = groups[field.id] else { continue }
            guard group.allSatisfy({ $0.value.isEmpty && !$0.requestsToday }) else { continue }
            let hints = group.compactMap { $0.hint?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
                !$0.isEmpty
            }
            guard !Self.excluded(field.id), !hints.contains(where: Self.excluded),
                !group.contains(where: { Self.excluded($0.printed) })
            else { continue }
            let declared = Set(([field.id] + hints).compactMap(Attribute.init(label:)))
            let printed = Set(group.compactMap { Attribute(label: $0.printed) })
            let meanings = declared.union(printed)
            let formats = Set(group.compactMap(\.format))
            guard meanings.count <= 1, formats.count <= 1 else { continue }
            let attribute = meanings.first
            let hint = hints.first ?? ""
            var item = ReviewItem(
                id: field.id, label: attribute?.rawValue ?? (hint.isEmpty ? field.id : hint),
                attribute: attribute,
                page: field.page, bounds: field.bounds, overlay: nil,
                required: group.contains(where: \.required))
            item.dateFormat = formats.first
            if declared.isEmpty && attribute != nil {
                item.reviewOnly = true
                item.inferredCaption = true
            }
            items.append(item)
        }
        return items
    }

    // A layout edit can make a native field ambiguous too. Only a fresh match may
    // relax reviewOnly, which can also reflect contextual evidence or inferred labels.
    private static func markRepeatedFields(in items: inout [ReviewItem]) {
        let counts = Dictionary(grouping: items.compactMap(\.attribute), by: { $0 })
        for i in items.indices {
            guard let key = items[i].attribute else { continue }
            let repeated = (counts[key]?.count ?? 0) > 1
            items[i].repeated = repeated
            if repeated { items[i].reviewOnly = true }
        }
    }

    private static func scanTarget(
        _ blank: BlankField, scan: ScanPage, page: Int, offset: Int, overlays: [OverlayText]
    ) -> ReviewItem? {
        let bounds = scan.pageRect(blank.unit)
        guard !overlays.contains(where: {
            $0.id != blank.id && $0.page == page && $0.bounds.intersects(bounds)
        }) else { return nil }
        let label = scan.label(above: blank) ?? ""
        guard !Self.excluded(label), !scan.requestsToday(blank) else { return nil }
        let attribute = blank.role == .date ? nil : Attribute(label: blank.role.rawValue)
        var item = ReviewItem(
            id: "scan-" + blank.id.uuidString,
            label: attribute?.rawValue ?? "Page \(page+1) · field \(offset+1)",
            attribute: attribute, page: page, bounds: bounds, overlay: blank.id, required: false)
        if blank.role == .birth || blank.role == .date { item.dateFormat = FormDate.mask(label) }
        return item
    }

    private func targets(in next: inout Answers, saveLayout: Bool) -> [ReviewItem] {
        var items = prepared?.targets ?? []
        if let scans {
            for index in scans.pages.keys.sorted() {
                guard let scan = scans.pages[index] else { continue }
                let layout = next.layouts?[index] ?? scan.fields
                if layout.isEmpty { continue }
                if saveLayout {
                    if next.layouts == nil { next.layouts = [:] }
                    next.layouts?[index] = layout
                }
                for (offset, blank) in layout.enumerated() {
                    if let item = Self.scanTarget(
                        blank, scan: scan, page: index, offset: offset, overlays: next.overlays)
                    {
                        items.append(item)
                    }
                }
            }
        }
        return items
    }

    var detectedFieldCount: Int {
        var snapshot = draft?.answers ?? Answers()
        return targets(in: &snapshot, saveLayout: false).count
    }

    func prepareAutofill(profile: Profile, referenceIDs: Set<UUID>, session: [ReferenceFile], note: String)
        throws -> AutofillPlan
    {
        guard !hasRedactions else { throw CopyError.pendingRedactions }
        try requirePrepared()
        if scans?.running == true && review != nil { throw AutofillError.changed }
        guard vault.profile(profile.id)?.revision == profile.revision else { throw CopyError.staleProfile }
        finish()
        var next = draft?.answers ?? Answers()
        let previous = next.review
        // Accepted automatic values are specific to the selected person. Manual work always wins.
        if let previous {
            for item in previous.items where item.confirmed && !item.manual && !item.skipped {
                item.put("", in: &next)
            }
        }
        let facts = LocalFacts.collect(
            profile, references: profile.references.filter { referenceIDs.contains($0.id) }, session: session,
            note: note)
        var items = targets(in: &next, saveLayout: true)
        // An incomplete scan must not detach unfinished edits or drop accepted answers.
        if let previous {
            let ids = Set(items.map(\.id))
            guard !previous.items.contains(where: {
                ($0.unfinished || ($0.confirmed && !$0.manual)) && !ids.contains($0.id)
            }) else {
                throw AutofillError.unavailableFields
            }
        }
        guard !items.isEmpty else { throw CopyError.noFields }
        Self.markRepeatedFields(in: &items)
        for i in items.indices {
            let item = items[i]
            if let key = item.attribute {
                let partialPostal = key == .region && facts[key] == nil
                let candidates = facts[partialPostal ? .postal : key] ?? []
                items[i].partialPostal = partialPostal && !candidates.isEmpty
                items[i].reviewOnly =
                    item.reviewOnly == true || partialPostal
                    || candidates.contains { $0.contextual == true }
                items[i].candidates = candidates.flatMap { fact -> [Evidence] in
                    var values = [fact.value]
                    if item.attribute == .birth, let mask = item.dateFormat {
                        values = FormDate.conversions(fact.value, mask: mask)
                    }
                    return values.map { value in
                        Evidence(
                            value: value, source: fact.source, excerpt: fact.excerpt,
                            uncertain: fact.uncertain || item.reviewOnly == true || values.count > 1
                                || partialPostal
                                || item.overlay != nil || !fits(value, item),
                            temporary: fact.temporary, contextual: fact.contextual,
                            recognized: fact.recognized, derived: fact.derived)
                    }
                }
            }
            let old = previous?.items.first { $0.id == item.id }
            let value = item.value(in: next)
            if !value.allSatisfy(\.isWhitespace) {
                items[i].manual = true
                items[i].confirmed = old?.confirmed ?? true
                items[i].fromTemporary = old?.fromTemporary == true || items[i].matchesTemporary(value)
            } else if !value.isEmpty {
                // Older autosaves can contain whitespace that would block a new suggestion.
                item.put("", in: &next)
            } else if previous?.profileID == profile.id, old?.skipped == true {
                items[i].skipped = true
            }
        }
        let proposed = Review(
            profileID: profile.id, revision: profile.revision, name: profile.name, items: items,
            referenceIDs: referenceIDs.intersection(profile.references.map(\.id)))
        let request = AutofillRequest(
            items: items, profile: profile, referenceIDs: referenceIDs, session: session, note: note)
        return AutofillPlan(
            request: request, answers: next, review: proposed, editVersion: editVersion,
            partialScan: scans?.ready == false, scanVersion: scans?.version,
            documentID: ObjectIdentifier(self))
    }

    func validateAutofill(_ plan: AutofillPlan) throws {
        guard plan.documentID == ObjectIdentifier(self), view.document != nil, editVersion == plan.editVersion,
            plan.partialScan || scans?.running != true, scans?.version == plan.scanVersion
        else { throw AutofillError.changed }
        guard vault.profile(plan.review.profileID)?.revision == plan.review.revision else {
            throw CopyError.staleProfile
        }
    }

    func applyAutofill(_ plan: AutofillPlan, matches: [FieldMatch], included: Set<Int>, engine: String?) throws
    {
        try Task.checkCancellation()
        try validateAutofill(plan)
        var next = plan.answers
        var proposed = plan.review
        if let engine {
            plan.request.merge(matches, into: &proposed.items, including: included, engine: engine)
            // A contextual match can set reviewOnly without adding a second candidate.
            for i in proposed.items.indices where proposed.items[i].reviewOnly == true
                && plan.review.items[i].reviewOnly != true {
                proposed.items[i].contextualMatch = true
            }
            let count = proposed.items.filter { $0.candidates.contains { $0.model != nil } }.count
            proposed.engine =
                "\(engine) · \(count) fields matched by AI" + (plan.request.partial ? " · partial input" : "")
        }
        if plan.partialScan {
            proposed.engine =
                (proposed.engine ?? "Basic matching") + " · partial scan. Run again after recognition."
        }
        learningConfirmation = nil
        next.review = proposed
        commit(next)
        inspector = .review
        announce("\(proposed.ready.count) ready, \(proposed.exceptions.count) need attention")
        selectedReviewID = proposed.exceptions.first?.id
        if let item = proposed.exceptions.first { locate(item, announceField: false) }
    }

    nonisolated static func excluded(_ name: String) -> Bool {
        let separated = name.replacingOccurrences(
            of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression
        )
        .replacingOccurrences(of: #"([A-Z])([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
        let words = separated.folding(
            options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")
        )
        .split(whereSeparator: { !$0.isLetter }).map(String.init)
        let protected = Set([
            "ssn", "cvv", "cvc", "pin", "firma", "firmar", "secret", "initial", "initials", "sign", "signed",
            "consent", "agree", "acepto", "swear", "attest", "acknowledge",
        ])
        if !protected.isDisjoint(with: words) { return true }
        let compact = words.joined()
        return [
            "signature", "declaration", "declaracion", "certif", "consent", "agreement", "optin", "optout",
            "password", "autoriz", "contrasena", "passcode", "cardnumber", "socialsecurity", "pinentry",
            "creditcard",
            "signhere", "esign", "signer", "initials", "datesigned", "firmaal", "numerodetarjeta",
        ].contains { compact.contains($0) }
    }

    func fits(_ value: String, _ item: ReviewItem) -> Bool {
        if item.overlay != nil {
            return Form.fits(value, in: item.bounds, font: NSFont(name: "Helvetica", size: 12))
        }
        return fields.filter { $0.id == item.id }.allSatisfy {
            ($0.limit <= 0 || value.utf16.count <= $0.limit) && fits(value, in: $0)
        }
    }

    func locate(_ item: ReviewItem, announceField: Bool = true) {
        selectedReviewID = item.id
        if announceField { announce("\(item.label), page \(item.page+1), \(item.state.rawValue)") }
        guard let page = view.document?.page(at: item.page) else { return }
        indicate(page: item.page, bounds: item.bounds)
        view.go(to: item.bounds, on: page)
    }

    func acceptReady(only fieldID: String? = nil) throws {
        guard var next = draft?.answers, var review = next.review, reviewIsCurrent else {
            throw CopyError.staleProfile
        }
        for i in review.items.indices {
            let item = review.items[i]
            guard fieldID == nil || fieldID == item.id, item.state == .ready,
                let fact = item.candidates.first, fits(fact.value, item), item.value(in: next).isEmpty else {
                continue
            }
            item.put(fact.value, in: &next)
            review.items[i].chosen = fact.id
            review.items[i].fromTemporary = fact.temporary
            review.items[i].confirmed = true
        }
        next.review = review
        commit(next)
        if fieldID == nil, let id = selectedReviewID, !review.pending.contains(where: { $0.id == id }) {
            advanceReview(in: review)
        }
    }

    private func advanceReview(in review: Review, at index: Int = 0) {
        let exceptions = review.exceptions
        let queue = exceptions.isEmpty ? review.ready : exceptions
        if !queue.isEmpty {
            let next = queue[index % queue.count]
            locate(next)
        } else {
            selectedReviewID = nil
            clearIndicator()
        }
    }

    enum Resolution {
        case source(UUID)
        case manual(String)
        case skip
    }
    func resolve(_ id: String, _ choice: Resolution) throws {
        guard var next = draft?.answers, var review = next.review,
            let i = review.items.firstIndex(where: { $0.id == id })
        else { throw CopyError.incompatible }
        // Removing a pending row moves its successor into the same queue position.
        let exceptions = review.exceptions
        let queue = exceptions.isEmpty ? review.ready : exceptions
        let position = queue.firstIndex { $0.id == id } ?? 0
        var item = review.items[i]
        var choice = choice
        if case .manual(let input) = choice {
            if item.confirmed && item.matches(input, answer: item.value(in: next)) { return }
            if item.matches(input, answer: item.previewValue), let fact = item.candidates.first {
                choice = .source(fact.id)
            }
        }
        let temporaryValue = item.fromTemporary ? item.value(in: next) : nil
        let value: String
        item.chosen = nil
        item.skipped = false
        item.manual = false
        item.fromTemporary = false
        switch choice {
        case .source(let factID):
            guard reviewIsCurrent, let fact = item.candidates.first(where: { $0.id == factID }) else {
                throw CopyError.staleProfile
            }
            value = fact.value
            item.chosen = factID
            item.fromTemporary = fact.temporary
        case .manual(let input):
            value = item.formatted(input)
            guard !value.isEmpty else { throw CopyError.incompatible }
            item.manual = true
            item.fromTemporary =
                (temporaryValue != nil && review.items[i].unfinished) || item.matches(value, answer: temporaryValue)
                || item.matchesTemporary(value)
        case .skip:
            value = ""
            item.skipped = true
        }
        guard value.isEmpty || fits(value, item) else { throw CopyError.overflow }
        item.put(value, in: &next)
        item.confirmed = !item.skipped
        review.items[i] = item
        next.review = review
        commit(next)
        advanceReview(in: review, at: position)
    }

    var requiredBlanks: Int {
        let values = draft?.answers.forOutput.fields ?? [:]
        let blank = fields.filter { $0.required && (values[$0.id] ?? $0.value).allSatisfy(\.isWhitespace) }
        return Set(blank.map(\.id)).count
    }

    private func exportSuffix() -> String? {
        if pendingMark != nil {
            message = "Apply or cancel the signature preview before exporting."
            return nil
        }
        let pending = review?.pending.count ?? 0
        let missing = requiredBlanks
        guard pending > 0 || missing > 0 || draft?.signatureRemoved == true else { return "" }
        let alert = NSAlert()
        alert.messageText = "Save an unfinished draft?"
        var reasons = [String]()
        if missing > 0 {
            reasons.append(missing == 1 ? "One required field is blank." : "\(missing) required fields are blank.")
        }
        if pending > 0 {
            reasons.append("Unresolved answers: \(pending). Suggestions are excluded.")
        }
        if draft?.signatureRemoved == true {
            reasons.append("The signature needs new approval and won’t be included.")
        }
        alert.informativeText = reasons.joined(separator: " ")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Continue with Draft")
        return presentDraftAlert(alert) == .alertSecondButtonReturn ? " - DRAFT" : nil
    }

    // Transient consent belongs to the displayed value and cannot travel with undo history.
    struct LearningApproval: Hashable {
        let profileID: UUID
        let profileRevision: UUID
        let editToken: UUID
        let editVersion: UUID
        let fieldID: String
        let value: String
    }

    struct LearningItem: Identifiable {
        let field: ReviewItem
        let approval: LearningApproval
        var id: String { field.id }
    }

    var learningItems: [LearningItem] {
        guard let review, let answers = draft?.answers, review.pending.isEmpty,
            let profile = vault.profile(review.profileID), profile.revision == review.revision
        else { return [] }
        return review.items.compactMap { item in
            guard item.confirmed, !item.fromTemporary, item.attribute != nil, item.manual || item.chosen != nil
            else { return nil }
            let value = item.value(in: answers)
            guard !value.isEmpty,
                !item.candidates.contains(where: {
                    ($0.temporary || $0.source.hasPrefix("Profile notes")) && item.matches(value, answer: $0.value)
                })
            else { return nil }
            let approval = LearningApproval(
                profileID: profile.id, profileRevision: profile.revision, editToken: profile.editToken,
                editVersion: editVersion, fieldID: item.id, value: value)
            return LearningItem(field: item, approval: approval)
        }
    }

    func learn(_ approved: Set<LearningApproval>) throws {
        guard !approved.isEmpty else { return }
        let chosen = learningItems.filter { approved.contains($0.approval) }
        guard chosen.count == approved.count, Set(chosen.map(\.approval)) == approved,
            let review, var profile = vault.profile(review.profileID)
        else { throw CopyError.staleLearning }
        for item in chosen {
            if !profile.notes.isEmpty && profile.notes.last?.isNewline != true { profile.notes += "\n" }
            profile.notes += "\(item.field.label): \(item.approval.value)"
        }
        do {
            try vault.save(profile)
        } catch CopyError.staleProfile {
            throw CopyError.staleLearning
        }
        learningConfirmation = "Appended \(chosen.count) \(chosen.count == 1 ? "fact" : "facts") to \(profile.name)."
        inspector = .review
    }

    func repositionMark(_ applied: VisualSignature) {
        guard draft?.signatures?.contains(applied) == true else { return }
        previewMark(applied)
        if let page = view.document?.page(at: applied.page) {
            view.go(to: applied.placementBounds, on: page)
        }
    }

    func previewMark(_ mark: VisualSignature) {
        guard let pdf = view.document else { return }
        var mark = mark
        guard let page = pdf.page(at: mark.page) else { return }
        let box = page.bounds(for: .cropBox)
        let width = min(mark.bounds.width, box.width - (mark.date == nil ? 0 : 102), box.height * 4)
        guard width >= 48 else {
            message = CopyError.invalidMark.localizedDescription
            return
        }
        mark.bounds.size = CGSize(width: width, height: width / 4)
        mark.bounds.origin.x = max(
            box.minX, min(mark.bounds.minX, box.maxX - mark.bounds.width - (mark.date == nil ? 0 : 102)))
        mark.bounds.origin.y = max(
            box.minY, min(mark.bounds.minY, box.maxY - max(mark.bounds.height, mark.date == nil ? 0 : 20)))
        do { try mark.validate(in: pdf) } catch {
            message = error.localizedDescription
            return
        }
        refresh(previewing: mark)
        indicate(page: mark.page, bounds: mark.placementBounds)
        view.annotationsChanged(on: page)
    }

    func clearMarkPreview() {
        if pendingMark != nil { refresh() }
    }

    func approveMark() throws {
        guard !hasRedactions else { throw CopyError.pendingRedactions }
        try requirePrepared()
        guard let mark = pendingMark, let pdf = view.document, let prepared, let stamp else {
            throw CopyError.invalidMark
        }
        try mark.validate(in: pdf)
        guard review?.pending.isEmpty != false, requiredBlanks == 0, !overflow else {
            throw CopyError.incomplete
        }
        var current = draft ?? Draft(stamp: stamp, digest: prepared.digest)
        var signatures = current.signatures ?? []
        guard !signatures.contains(where: {
            $0.id != mark.id && $0.page == mark.page && $0.placementBounds.intersects(mark.placementBounds)
        }) else { throw CopyError.overlappingMark }
        if let index = signatures.firstIndex(where: { $0.id == mark.id }) {
            signatures[index] = mark
        } else {
            signatures.append(mark)
        }
        current.signatures = signatures
        current.signatureRemoved = false
        draft = current
        refresh()
        schedule()
    }

    func removeMark(_ mark: VisualSignature) {
        draft?.signatures?.removeAll { $0.id == mark.id }
        draft?.signatureRemoved = false
        refresh()
        schedule()
    }
}

extension Editor {
    // The nonprinting outline is transient. Return goes through the same validation and
    // undo path as a click or drag. A signature still requires its separate Apply action.
    private func beginPlacement(_ kind: Placement, width: CGFloat, height: CGFloat = 22) {
        let index = currentPageIndex
        guard let page = view.document?.page(at: index) else { return }
        let crop = page.bounds(for: .cropBox)
        let available = view.convert(view.visibleRect, to: page).intersection(crop)
        let visible = available.isEmpty ? crop : available
        let w = min(width, crop.width)
        let h = min(height, crop.height)
        let rect = CGRect(
            x: max(crop.minX, min(visible.midX - w / 2, crop.maxX - w)),
            y: max(crop.minY, min(visible.midY - h / 2, crop.maxY - h)), width: w, height: h)
        placement = (kind, index, rect)
        view.window?.makeFirstResponder(view)
        announce("Move with arrow keys. Return places the item. Escape cancels.")
    }

    private var markTextWidth: CGFloat {
        max(100, (markText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 14)
    }

    func placeMarkup() {
        guard inspector == .markup, markTool != .select, !markTool.usesSelection, markTool != .pen else { return }
        clearDrawing()
        beginPlacement(.markup, width: markTool.needsText ? markTextWidth : 104, height: markTool.needsText ? 22 : 48)
    }

    func handlePlacementKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
            !exporting, !hasRedactions, placement != nil || (inspector == .sign && pendingMark != nil)
        else { return false }
        if event.charactersIgnoringModifiers == "\u{1b}" {
            if pendingMark != nil { clearMarkPreview() } else { placement = nil }
            return true
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var delta = CGPoint.zero
        switch event.specialKey {
        case .leftArrow: delta.x = -step
        case .rightArrow: delta.x = step
        case .downArrow: delta.y = -step
        case .upArrow: delta.y = step
        case .carriageReturn, .enter:
            guard let placement, let page = view.document?.page(at: placement.page) else { return false }
            let bounds = placement.bounds
            if placement.kind == .markup && !markTool.needsText {
                let start = bounds.origin
                let end = CGPoint(x: bounds.maxX, y: bounds.maxY)
                if startMark(page, placement.page, start) { dragMark(page, start, end, true) }
            } else {
                let y = placement.kind == .markup ? bounds.minY + 10 : bounds.midY
                _ = click(page: page, at: CGPoint(x: bounds.minX, y: y))
            }
            return true
        default: return false
        }
        if var mark = pendingMark {
            mark.bounds = mark.bounds.offsetBy(dx: delta.x, dy: delta.y)
            previewMark(mark)
        } else if var next = placement, let page = view.document?.page(at: next.page) {
            let box = page.bounds(for: .cropBox)
            let rect = next.bounds.offsetBy(dx: delta.x, dy: delta.y)
            next.bounds.origin.x = max(box.minX, min(rect.minX, box.maxX - rect.width))
            next.bounds.origin.y = max(box.minY, min(rect.minY, box.maxY - rect.height))
            placement = next
        }
        if let indicator, let page = indicator.page {
            let rect = indicator.bounds
            if !view.visibleRect.contains(view.convert(rect, from: page)) { view.go(to: rect, on: page) }
            if !event.isARepeat { announce("Left \(Int(rect.minX + 1)), bottom \(Int(rect.minY + 1)) points.") }
        }
        return true
    }

    var marks: [PageMark] { draft?.answers.marks ?? [] }
    var selectedMark: PageMark? { marks.first { $0.id == markID } }

    func chooseMark(_ mark: PageMark) {
        placement = nil
        markTool = .select
        markID = mark.id
        markInk = mark.ink
        markText = mark.text
        markWidth = mark.width
        if let page = view.document?.page(at: mark.page) {
            indicate(page: mark.page, bounds: mark.bounds)
            if !view.visiblePages.contains(page) { view.go(to: mark.bounds, on: page) }
        }
    }

    func replaceMark(_ mark: PageMark) {
        guard let page = view.document?.page(at: mark.page), mark.bounds.width >= 2, mark.bounds.height >= 2,
            page.bounds(for: .cropBox).insetBy(dx: -0.001, dy: -0.001).contains(mark.bounds)
        else {
            message = "Keep the mark inside the page."
            return
        }
        if mark.tool.needsText
            && (mark.text.isEmpty
                || !Form.fits(mark.text, in: mark.bounds, font: NSFont(name: "Helvetica", size: 12)))
        {
            message = CopyError.overflow.localizedDescription
            return
        }
        var next = draft?.answers ?? Answers()
        var list = marks
        if let i = list.firstIndex(where: { $0.id == mark.id }) { list[i] = mark } else { list.append(mark) }
        next.marks = list
        commit(next)
        chooseMark(mark)
    }

    func deleteMark(_ id: UUID) {
        guard var next = draft?.answers else { return }
        next.marks?.removeAll { $0.id == id }
        clearDrawing()
        commit(next)
    }

    var canMarkSelection: Bool {
        guard let pdf = view.document else { return false }
        return !pdf.isEncrypted && pdf.allowsCopying && pdf.allowsCommenting && pdf.allowsDocumentChanges
            && !exporting && !hasRedactions && inspector != .redact && pendingMark == nil
    }

    func markSelection() {
        guard let selection = view.currentSelection else {
            message = "Select text on a page first."
            return
        }
        markSelection(selection, with: markTool)
    }

    func markSelection(_ selection: PDFSelection, with tool: PageMark.Tool) {
        guard tool.usesSelection, canMarkSelection, let pdf = view.document else { return }
        // Keep the original selection if the first edit has to wait for preparation.
        if deferUntilPrepared({ $0.markSelection(selection, with: tool) }) { return }
        do { try requirePrepared() } catch {
            message = error.localizedDescription
            return
        }
        if target != nil { finish() }
        var next = draft?.answers ?? Answers()
        var list = marks
        for line in selection.selectionsByLine() {
            for page in line.pages {
                guard page.document === pdf else { return }
                let rect = line.bounds(for: page).intersection(page.bounds(for: .cropBox))
                if rect.width >= 2 && rect.height >= 2 {
                    list.append(
                        PageMark(page: pdf.index(for: page), tool: tool, bounds: rect, ink: markInk))
                }
            }
        }
        guard list.count > marks.count else { return }
        next.marks = list
        if view.currentSelection === selection { view.clearSelection() }
        commit(next)
        if inspector == .markup, let last = list.last { chooseMark(last) }
    }

    func clearDrawing() {
        if placingMarkup { placement = nil }
        markID = nil
        drawingPoints = []
        if let drawing, let page = drawing.page {
            page.removeAnnotation(drawing)
            view.annotationsChanged(on: page)
        }
        drawing = nil
        clearIndicator()
    }

    private func startMark(_ page: PDFPage, _ index: Int, _ point: CGPoint) -> Bool {
        clearDrawing()
        if markTool.usesSelection { return false }
        if markTool == .select {
            guard
                let mark = marks.last(where: {
                    $0.page == index && $0.bounds.insetBy(dx: -2, dy: -2).contains(point)
                })
            else { return false }
            chooseMark(mark)
        } else if markTool.needsText {
            let crop = page.bounds(for: .cropBox)
            let width = min(crop.width, markTextWidth)
            let rect = CGRect(
                x: max(crop.minX, min(point.x, crop.maxX - width)),
                y: max(crop.minY, min(point.y - 10, crop.maxY - 22)), width: width, height: 22)
            replaceMark(PageMark(page: index, tool: markTool, bounds: rect, ink: markInk, text: markText))
            return true
        }
        drawingPoints = [point]
        return true
    }

    private func dragMark(_ page: PDFPage, _ start: CGPoint, _ point: CGPoint, _ end: Bool) {
        guard let pdf = view.document, !drawingPoints.isEmpty else { return }
        let crop = page.bounds(for: .cropBox)
        let p = CGPoint(x: min(max(point.x, crop.minX), crop.maxX), y: min(max(point.y, crop.minY), crop.maxY))
        defer {
            if end { drawingPoints = [] }
            view.annotationsChanged(on: page)
        }
        if var mark = selectedMark, markTool == .select {
            mark.bounds.origin.x = min(
                max(mark.bounds.minX + p.x - start.x, crop.minX), crop.maxX - mark.bounds.width)
            mark.bounds.origin.y = min(
                max(mark.bounds.minY + p.y - start.y, crop.minY), crop.maxY - mark.bounds.height)
            if end { replaceMark(mark) } else { indicator?.bounds = mark.bounds }
            return
        }
        if let drawing {
            page.removeAnnotation(drawing)
            self.drawing = nil
        }
        drawingPoints.append(p)
        guard
            let mark = PageMark.drawn(
                page: pdf.index(for: page), tool: markTool, ink: markInk, points: drawingPoints, crop: crop,
                width: markWidth)
        else { return }
        if end {
            replaceMark(mark)
        } else {
            let preview = mark.annotation()
            page.addAnnotation(preview)
            drawing = preview
        }
    }
}

extension Editor {
    func continueUnsigned() {
        guard draft?.signatureRemoved == true, draft?.signatures?.isEmpty != false else { return }
        draft?.signatureRemoved = false
        schedule()
    }

    func pageSource() throws -> PageSource? {
        guard view.document != nil else { throw CopyError.changed }
        guard !hasRedactions else { throw CopyError.pendingRedactions }
        guard !exporting, pendingMark == nil, draft?.signatures?.isEmpty != false else {
            throw BookError.signed
        }
        if target != nil, view.window?.makeFirstResponder(nil) == false { return nil }
        finish()
        guard !overflow else { throw CopyError.overflow }
        guard review?.pending.isEmpty != false, draft?.signatureRemoved != true else {
            throw BookError.review
        }
        // An untouched template is a page source, even if it has required fields.
        let version = editVersion
        guard let suffix = hasDraft ? exportSuffix() : "" else { return nil }
        guard version == editVersion, view.document != nil else { throw CopyError.changed }
        inspector = nil
        return PageSource(
            url: url, stamp: stamp, restoredDigest: restoredDigest, bytes: source,
            draft: draft, suffix: suffix, version: version)
    }
}

extension Editor {
    struct TodayTarget: Identifiable {
        let id: String
        let page: Int
        let bounds: CGRect
        let overlay: UUID?
        let format: String?
    }

    func pageDateFormat(_ index: Int) -> String? {
        var formats = Set(fields.filter { $0.page == index }.compactMap(\.format))
        if let page = scans?.pages[index] {
            for field in page.fields {
                if let label = page.label(above: field), let mask = FormDate.mask(label) {
                    formats.insert(mask)
                }
            }
        }
        return formats.count == 1 ? formats.first : nil
    }

    func hasDateSpace(on index: Int) -> Bool {
        if fields.contains(where: { $0.page == index && $0.requestsToday }) { return true }
        guard let scan = scans?.pages[index] else { return false }
        return !scan.dateSlots.isEmpty || blanks(index).contains { $0.role == .date && scan.requestsToday($0) }
    }

    var todayTargets: [TodayTarget] {
        let answers = draft?.answers ?? Answers()
        var targets: [TodayTarget] = []
        func empty(_ index: Int, _ rect: CGRect) -> Bool {
            !answers.overlays.contains { $0.page == index && $0.bounds.intersects(rect) }
                && !(answers.marks ?? []).contains { $0.page == index && $0.bounds.intersects(rect) }
                && !(draft?.signatures ?? []).contains {
                    $0.page == index && ($0.date != nil || $0.bounds.intersects(rect))
                }
                && !targets.contains { $0.page == index && $0.bounds.intersects(rect) }
        }
        for field in fields where field.requestsToday && (answers.fields[field.id] ?? "").isEmpty {
            let group = fields.filter { $0.id == field.id }
            guard
                group.allSatisfy({
                    $0.value.isEmpty && $0.requestsToday && $0.format == field.format
                        && empty($0.page, $0.bounds)
                }),
                !targets.contains(where: { $0.id == field.id }), empty(field.page, field.bounds)
            else { continue }
            targets.append(
                TodayTarget(
                    id: field.id, page: field.page, bounds: field.bounds, overlay: nil,
                    format: field.format ?? pageDateFormat(field.page)))
        }
        if let scans {
            for index in scans.pages.keys.sorted() {
                guard let scan = scans.pages[index], scan.rotation == 0 else { continue }
                for blank in blanks(index) where blank.role == .date {
                    let label = scan.label(above: blank) ?? ""
                    let rect = scan.pageRect(blank.unit)
                    guard scan.requestsToday(blank), empty(index, rect) else { continue }
                    targets.append(
                        TodayTarget(
                            id: "scan-" + blank.id.uuidString, page: index, bounds: rect, overlay: blank.id,
                            format: FormDate.mask(label) ?? pageDateFormat(index)))
                }
                for slot in scan.dateSlots where empty(index, slot.bounds) {
                    targets.append(
                        TodayTarget(
                            id: "line-" + slot.id.uuidString, page: index, bounds: slot.bounds,
                            overlay: slot.id, format: slot.format ?? pageDateFormat(index)))
                }
            }
        }
        return targets.sorted { $0.page < $1.page }
    }

    func useToday(_ target: TodayTarget, now: Date = Date()) throws {
        try requirePrepared()
        finish()
        guard pendingMark == nil, let current = todayTargets.first(where: { $0.id == target.id }),
            current.bounds == target.bounds, current.page == target.page
        else { throw CopyError.changed }
        var next = draft?.answers ?? Answers()
        let value = FormDate.today(now, mask: current.format)
        if let id = current.overlay {
            guard Form.fits(value, in: current.bounds, font: NSFont(name: "Helvetica", size: 12)) else {
                throw CopyError.overflow
            }
            next.overlays.append(OverlayText(id: id, page: current.page, bounds: current.bounds, text: value))
        } else {
            guard
                fields.filter({ $0.id == current.id }).allSatisfy({
                    ($0.limit <= 0 || value.utf16.count <= $0.limit)
                        && fits(value, in: $0)
                })
            else { throw CopyError.overflow }
            next.fields[current.id] = value
        }
        if let i = next.review?.items.firstIndex(where: { $0.id == current.id }) {
            next.review?.items[i].manual = true
            next.review?.items[i].confirmed = true
            next.review?.items[i].chosen = nil
            next.review?.items[i].skipped = false
        }
        commit(next)
        if let page = view.document?.page(at: current.page) { view.go(to: current.bounds, on: page) }
    }
}

extension Editor {
    var regions: [RedactionRegion] { draft?.answers.redactions ?? [] }
    var pendingRegionLabel: String {
        regions.count == 1 ? "1 pending region" : "\(regions.count) pending regions"
    }
    var hasRedactions: Bool { draft?.answers.hasRedactions == true }
    var currentPageIndex: Int {
        guard let pdf = view.document, let page = view.currentPage else { return 0 }
        return pdf.index(for: page)
    }

    private static func regionGuide(_ bounds: CGRect) -> PDFAnnotation {
        let guide = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        guide.color = .systemRed
        guide.interiorColor = NSColor.systemRed.withAlphaComponent(0.25)
        guide.isReadOnly = true
        guide.shouldPrint = false
        return guide
    }

    private func dragRegion(_ page: PDFPage, _ start: CGPoint, _ point: CGPoint, _ end: Bool) {
        clearDrawing()
        guard let pdf = view.document else { return }
        let box = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
            .standardized.intersection(page.bounds(for: .cropBox))
        guard box.width >= 1, box.height >= 1 else { return }
        if end {
            replaceRegions(regions + [RedactionRegion(page: pdf.index(for: page), bounds: box)])
        } else {
            let guide = Self.regionGuide(box)
            drawing = guide
            page.addAnnotation(guide)
            view.annotationsChanged(on: page)
        }
    }

    @discardableResult func replaceRegions(_ items: [RedactionRegion]) -> Bool {
        guard inspector == .redact, !exporting, let pdf = view.document else { return false }
        var items = items
        for index in items.indices {
            guard let page = pdf.page(at: items[index].page),
                let clipped = items[index].clipped(to: page.bounds(for: .cropBox))
            else {
                message = "Keep the region inside the page."
                return false
            }
            items[index].bounds = clipped
        }
        clearIndicator()
        var next = draft?.answers ?? Answers()
        next.redactions = items.isEmpty ? nil : items
        commit(next)
        return regions == items
    }

    func redactSelection() {
        guard let pdf = view.document, let selection = view.currentSelection else {
            message = "Select text on the page first."
            return
        }
        let areas = RedactionSearch.rectangles(selection, in: pdf)
        guard !areas.isEmpty else {
            message = "Draw a region over this area instead."
            return
        }
        if replaceRegions(regions + areas) { view.clearSelection() }
    }

    func revealRegion(_ region: RedactionRegion) {
        guard let page = view.document?.page(at: region.page) else { return }
        view.go(to: region.bounds.insetBy(dx: -10, dy: -10), on: page)
        indicate(page: region.page, bounds: region.bounds)
    }

    func redactionSearch() throws -> RedactionSearch {
        guard let source else { throw CopyError.unavailable }
        return RedactionSearch(source: source, answers: draft?.answers ?? Answers(), scans: [:])
    }

    func prepareRedaction() async throws -> RedactedPDF {
        guard !exporting, let source, let draft, hasRedactions, !overflow else { throw CopyError.invalidOutput }
        let version = editVersion
        let job = Task.detached(priority: .userInitiated) {
            try RedactedPDF.build(source: source, draft: draft, version: version)
        }
        let copy = try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
        guard editVersion == version else { throw CopyError.changed }
        return copy
    }

    func approvedCopy(_ copy: RedactedPDF, approval: RedactionApproval) -> Bool {
        approval.covers(copy) && !exporting && hasRedactions && regions == copy.regions
            && editVersion == copy.version
    }

    #if DEBUG || REDACTION_EVALUATION
        func saveEvaluation(_ copy: RedactedPDF, approval: RedactionApproval) async throws -> Bool {
            guard approvedCopy(copy, approval: approval) else {
                throw CopyError.changed
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "Evaluation Copy.pdf"
            panel.message =
                "For synthetic testing only. The original and working copy will retain their contents."
            guard panel.runModal() == .OK, let destination = panel.url else { return false }
            guard approvedCopy(copy, approval: approval) else { throw CopyError.changed }
            exporting = true
            let original = url
            defer { exporting = false }
            try await Task.detached(priority: .userInitiated) {
                try PDFDestinationWriter.write(to: destination, original: original) {
                    try RasterVerifier.check(copy)
                    return copy.bytes
                }
            }.value
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            return true
        }
    #endif
}
