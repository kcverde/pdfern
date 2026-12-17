import AppKit
import Observation
import PDFKit

@MainActor @Observable
final class Editor {
    struct Field: Identifiable {
        let id: String
        let page: Int
        let bounds: CGRect
        let value: String
        let limit: Int
        let font: NSFont?
    }
    enum Target: Hashable {
        case field(String)
        case text(UUID)
    }

    let url: URL
    let view: ReadingView
    let store: DraftStore
    let detached: Bool
    private let stamp: SourceStamp?
    private var source: Data?
    private(set) var draft: Draft?
    private(set) var fields: [Field] = []
    private(set) var target: Target?
    private var baseline: Answers?
    private var originalRedo: [Answers] = []
    private var annotations: [UUID: PDFAnnotation] = [:]
    private var timer: Task<Void, Never>?
    private var revision = 0
    private var didSubmit = false
    private(set) var dirty = false
    private(set) var saveFailed = false
    private(set) var placing = false
    private(set) var showing = false
    private(set) var exporting = false
    var focus = 0
    var message: String?
    var text = ""
    var hasDraft: Bool { draft != nil }
    var canUndo: Bool { draft?.undo.isEmpty == false }
    var canRedo: Bool { draft?.redo.isEmpty == false }
    var status: String {
        if exporting { return "Exporting…" }
        if saveFailed { return "Couldn’t save" }
        if dirty { return "Saving…" }
        if detached { return "Saved version" }
        return hasDraft ? "Saved locally" : "Original"
    }

    init(
        url: URL, view: ReadingView, store: DraftStore, restored: (Draft, Data)? = nil,
        detached: Bool = false
    ) throws {
        self.url = url
        self.view = view
        self.store = store
        self.detached = detached
        stamp = restored?.0.stamp ?? (try? SourceStamp(url))
        if let (draft, data) = restored {
            try prepare(data)
            self.draft = draft
            didSubmit = true
            refresh()
        }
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

    private func prepare(_ data: Data) throws {
        guard let clean = PDFDocument(data: data), clean.pageCount == view.document?.pageCount else {
            throw CopyError.changed
        }
        try Form.supported(clean)
        fields = Form.widgets(clean).compactMap { widget in
            guard let page = widget.page, let name = widget.fieldName else { return nil }
            return Field(
                id: name, page: clean.index(for: page), bounds: widget.bounds,
                value: widget.widgetStringValue ?? "", limit: widget.maximumLength, font: widget.font)
        }
        source = data
    }

    private func begin() throws {
        if source != nil { return }
        guard let stamp, try SourceStamp(url) == stamp else { throw CopyError.changed }
        let bytes = try Data(contentsOf: url)
        guard try SourceStamp(url) == stamp else { throw CopyError.changed }
        try prepare(bytes)
    }

    var scans: ScanIndex?
    private var guides: [PDFAnnotation] = []
    private(set) var addingField = false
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
        addingField = false
        endPreview(apply: false)
    }

    func inspectFields(_ index: Int) {
        do {
            try begin()
            finish()
            showing = true
            chosen = blanks(index).first?.id
            showGuides(index)
        } catch { message = error.localizedDescription }
    }

    func fill(_ field: BlankField, on index: Int) {
        guard let scan = scans?.pages[index], preview == nil else { return }
        addingField = false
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
        addingField = true
    }

    func changeLayout(_ fields: [BlankField], on index: Int) {
        guard let scan = scans?.pages[index], let stamp, let source else { return }
        addingField = false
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
        finish()
        var current = draft ?? Draft(stamp: stamp, source: source)
        var next = current.answers
        var layouts = next.layouts ?? [:]
        layouts[index] = fields
        next.layouts = layouts
        for field in old {
            if let i = next.overlays.firstIndex(where: { $0.id == field.id && $0.page == index }) {
                if let replacement = fields.first(where: { $0.id == field.id }) {
                    next.overlays[i].bounds = scan.pageRect(replacement.unit)
                } else {
                    // Removing a guide never silently removes a filled answer.
                    next.overlays[i].id = UUID()
                }
            }
        }
        guard next != current.answers else { return }
        current.undo = Array((current.undo + [current.answers]).suffix(100))
        current.redo.removeAll()
        current.answers = next
        draft = current
        refresh()
        schedule()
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
            if let scan = scans?.pages[index],
                draft?.answers.overlays.contains(where: { answer in
                    answer.page == index && fields.contains { scan.pageRect($0.unit).intersects(answer.bounds) }
                }) == true
            {
                message = "A template field overlaps an existing answer. Apply the template to a blank copy."
                showGuides(index)
                return
            }
            changeLayout(fields, on: index)
            chosen = fields.first?.id
        }
        showGuides(index)
    }

    func exportSearchable() {
        guard let scans, scans.ready, let digest = scans.digest, !exporting else { return }
        view.window?.makeFirstResponder(nil)
        finish()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + " - Searchable.pdf"
        panel.message = "This copy flattens annotations and form fields. Recognized text may contain mistakes."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let original = url
        let frozen = source
        let snapshot = draft
        let pages = scans.pages
        exporting = true
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let bytes = try frozen ?? Data(contentsOf: original)
                    let job = SearchablePDF(source: bytes, digest: digest, pages: pages, draft: snapshot)
                    try PDFDestinationWriter.write(to: destination, original: original, render: job.render)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch { message = error.localizedDescription }
        }
    }

    func toggle() {
        if showing {
            finish()
            showing = false
            preview = nil
            clearGuides()
            return
        }
        do {
            try begin()
            showing = true
            let index = scans?.visible ?? 0
            showGuides(index)
            if let first = fields.first {
                select(.field(first.id), reveal: true)
            } else if scans == nil {
                placing = true
            }
        } catch { message = error.localizedDescription }
    }

    func place() {
        finish()
        showing = true
        placing = true
    }

    func click(page: PDFPage, at point: CGPoint) -> Bool {
        guard let document = view.document else { return false }
        let index = document.index(for: page)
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
        do {
            try begin()
            if let overlay, !placing {
                select(.text(overlay.id))
            } else if let widget, !placing {
                guard let name = widget.fieldName,
                    fields.contains(where: { $0.id == name && $0.page == index && $0.bounds == widget.bounds })
                else { return false }
                select(.field(name))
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

    func select(_ selection: Target, reveal: Bool = false) {
        showing = true
        placing = false
        baseline = draft?.answers ?? Answers()
        originalRedo = draft?.redo ?? []
        target = selection
        switch selection {
        case .field(let name):
            let field = fields.first { $0.id == name }
            text = draft?.answers.fields[name] ?? field?.value ?? ""
            if reveal, let field, let page = view.document?.page(at: field.page) {
                indicate(page: field.page, bounds: field.bounds)
                view.go(to: field.bounds, on: page)
            }
        case .text(let id):
            let item = baseline?.overlays.first { $0.id == id } ?? pending
            if let item { indicate(page: item.page, bounds: item.bounds) }
            text = item?.text ?? ""
        }
        focus += 1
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

    var overflow: Bool {
        guard let answers = draft?.answers else { return false }
        for field in fields {
            if let value = answers.fields[field.id],
                !Form.fits(value, in: field.bounds, font: field.font)
            {
                return true
            }
        }
        return answers.overlays.contains {
            !Form.fits($0.text, in: $0.bounds, font: NSFont(name: "Helvetica", size: 12))
        }
    }

    func update(_ input: String) {
        guard let target, let baseline, let source, let stamp, !input.contains(where: \.isNewline) else {
            return
        }
        var next = baseline
        switch target {
        case .field(let name):
            guard !fields.contains(where: { $0.id == name && $0.limit > 0 && input.utf16.count > $0.limit })
            else {
                NSSound.beep()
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
        text = input
        if draft == nil {
            guard next != baseline else { return }
            draft = Draft(stamp: stamp, source: source)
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

    func finish(cancel: Bool = false) {
        if cancel, let baseline, var current = draft, current.answers != baseline {
            current.answers = baseline
            _ = current.undo.popLast()
            current.redo = originalRedo
            draft = current
            refresh()
            schedule()
        }
        addingField = false
        clearIndicator()
        baseline = nil
        originalRedo = []
        target = nil
        pending = nil
        placing = false
        text = ""
        view.window?.makeFirstResponder(view)
    }

    func undo(redo: Bool = false) {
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

    private func refresh() {
        guard let pdf = view.document else { return }
        let answers = draft?.answers ?? Answers()
        var changed = Set<Int>()
        for field in fields {
            guard let page = pdf.page(at: field.page),
                let widget = page.annotations.first(where: {
                    $0.type == "Widget" && $0.fieldName == field.id && $0.bounds == field.bounds
                })
            else { continue }
            let value = answers.fields[field.id] ?? field.value
            if (widget.widgetStringValue ?? "") != value {
                widget.widgetStringValue = value
                changed.insert(field.page)
            }
        }
        for annotation in annotations.values {
            if let page = annotation.page {
                changed.insert(pdf.index(for: page))
                page.removeAnnotation(annotation)
            }
        }
        annotations.removeAll()
        for item in answers.overlays {
            let annotation = Form.overlay(item)
            annotation.isReadOnly = true
            annotations[item.id] = annotation
            pdf.page(at: item.page)?.addAnnotation(annotation)
            changed.insert(item.page)
        }
        for index in changed { if let page = pdf.page(at: index) { view.annotationsChanged(on: page) } }
        if let scans { showGuides(scans.visible) }
        view.needsDisplay = true
    }

    private func captureViewport() {
        if let page = view.currentPage, let document = view.document {
            draft?.page = document.index(for: page) + 1
        }
        draft?.scale = view.autoScales ? nil : view.scaleFactor
    }

    private func schedule() {
        if !didSubmit, let draft, draft.answers == Answers(), draft.undo.isEmpty, draft.redo.isEmpty {
            timer?.cancel()
            timer = nil
            dirty = false
            self.draft = nil
            return
        }
        dirty = true
        revision += 1
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.captureViewport()
            guard let draft = self.draft, let source = self.source else { return }
            let version = self.revision
            self.didSubmit = true
            self.store.save(draft, source: source) { [weak self] success in
                guard let self, self.revision == version else { return }
                self.saveFailed = !success
                self.dirty = !success
            }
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
        do {
            didSubmit = true
            try store.flush(draft, source: source)
            dirty = false
            saveFailed = false
            return true
        } catch {
            dirty = true
            saveFailed = true
            return false
        }
    }

    func discard() throws {
        timer?.cancel()
        timer = nil
        revision += 1
        do { try store.discard() } catch {
            if dirty { schedule() }
            throw error
        }
        finish()
        draft = nil
        didSubmit = false
        dirty = false
        saveFailed = false
        refresh()
        showing = false
        clearGuides()
        if detached { view.window?.close() }
        source = nil
        fields = []
    }

    func export(_ kind: ExportKind) {
        view.window?.makeFirstResponder(nil)
        finish()
        guard let draft, let source, !exporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue =
            url.deletingPathExtension().lastPathComponent + (kind == .flat ? " - Flat.pdf" : " - Editable.pdf")
        panel.message = "Choose a new file. PDFern never replaces an existing PDF."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let job = ExportJob(source: source, draft: draft, kind: kind)
        exporting = true
        let original = url
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try job.write(to: destination, original: original)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch { message = error.localizedDescription }
        }
    }
}
