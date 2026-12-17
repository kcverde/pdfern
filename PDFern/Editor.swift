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

    func toggle() {
        if showing {
            finish()
            showing = false
            return
        }
        do {
            try begin()
            showing = true
            if !fields.isEmpty { select(.field(fields[0].id), reveal: true) } else { placing = true }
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
