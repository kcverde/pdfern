import AppKit
import Observation
import PDFKit

// Only navigation inside the open document is supported in the reader.
final class ReadingView: PDFView {
    var blockOutput: (() -> Bool)?
    var blocksPrinting: Bool { printBlockReason != nil }
    var printBlockReason: String? {
        guard document?.allowsPrinting == true else { return "This PDF doesn’t allow printing." }
        if blockOutput?() == true { return "Printing is unavailable while redaction marks are pending." }
        guard let editor = (delegate as? Reader)?.editor else { return nil }
        // Printing draws the live page, including edits and previews that a PDF export omits.
        if editor.hasProvisionalPreviews || editor.review?.items.contains(where: \.unfinished) == true {
            return "Review suggested or unfinished answers before printing."
        }
        // A move temporarily hides the approved ink behind a nonprinting preview.
        if let preview = editor.pendingMark, editor.draft?.signatures?.contains(where: { $0.id == preview.id }) == true {
            return "Apply or cancel the signature move before printing."
        }
        return nil
    }

    override func printView(_ sender: Any?) {
        guard !blocksPrinting else { return }
        super.printView(sender)
    }
    override func print(with printInfo: NSPrintInfo, autoRotate: Bool) {
        guard !blocksPrinting else { return }
        super.print(with: printInfo, autoRotate: autoRotate)
    }
    override func print(with printInfo: NSPrintInfo, autoRotate: Bool, pageScaling: PDFPrintScalingMode) {
        guard !blocksPrinting else { return }
        super.print(with: printInfo, autoRotate: autoRotate, pageScaling: pageScaling)
    }
    var askSelection: (() -> Void)?
    @objc private func askSelectedText() { askSelection?() }
    var activatePane: (() -> Void)?
    var onPageClick: ((PDFPage, CGPoint) -> Bool)?
    var onFieldDrag: ((PDFPage, CGPoint, CGPoint, Bool) -> Void)?
    private var down: (page: PDFPage, point: CGPoint)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseDown, self.visibleRect.contains(point),
                let hit = self.window?.contentView?.hitTest(event.locationInWindow),
                hit === self || hit.isDescendant(of: self)
            {
                self.activatePane?()
            }
            guard self.onPageClick != nil else { return event }
            if event.type != .leftMouseDown {
                guard let down = self.down else { return event }
                let end = event.type == .leftMouseUp
                if end { self.down = nil }
                self.onFieldDrag?(down.page, down.point, self.convert(point, to: down.page), end)
                return nil
            }
            self.down = nil
            guard let hit = self.window?.contentView?.hitTest(event.locationInWindow),
                let documentView = self.documentView, hit == documentView || hit.isDescendant(of: documentView),
                self.visibleRect.contains(point), let page = self.page(for: point, nearest: false),
                self.onPageClick?(page, self.convert(point, to: page)) == true
            else { return event }
            self.down = (page, self.convert(point, to: page))
            return nil
        }
    }

    private(set) var inlineField: InlineField?

    func beginInput(_ field: InlineField) {
        inlineField = field
        addSubview(field)
        field.reposition()
        window?.makeFirstResponder(field)
    }

    func endInput() {
        inlineField?.abortEditing()
        inlineField?.removeFromSuperview()
        inlineField = nil
    }

    override func layout() {
        super.layout()
        inlineField?.reposition()
    }

    override func keyDown(with event: NSEvent) {
        if (delegate as? Reader)?.editor?.handlePlacementKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let editor = (delegate as? Reader)?.editor, editor.inspector != nil {
            editor.escapeInspector()
        } else {
            super.cancelOperation(sender)
        }
    }

    override func perform(_ action: PDFAction) {
        if let local = action as? PDFActionGoTo {
            go(to: local.destination)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard document?.allowsCopying == true, let selection = currentSelection else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        if (delegate as? Reader)?.editor?.canMarkSelection == true,
            selection.pages.allSatisfy({ $0.rotation == 0 })
        {
            menu.addItem(.separator())
            for tool in [PageMark.Tool.highlight, .underline, .strike] {
                let item = menu.addItem(
                    withTitle: tool.title, action: #selector(markSelectedText(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = (selection, tool)
            }
        }
        if blockOutput?() != true, askSelection != nil {
            menu.addItem(.separator())
            menu.addItem(
                withTitle: "Ask About Selection…", action: #selector(askSelectedText), keyEquivalent: ""
            ).target = self
        }
        return menu
    }

    @objc private func markSelectedText(_ sender: NSMenuItem) {
        guard let reader = delegate as? Reader, !reader.hasModalSheet,
            let (selection, tool) = sender.representedObject as? (PDFSelection, PageMark.Tool)
        else { return }
        activatePane?()
        reader.editor?.markSelection(selection, with: tool)
    }

    override func copy(_ sender: Any?) {
        guard document?.allowsCopying == true else { return }
        super.copy(sender)
    }
}

@MainActor @Observable
final class Reader: NSObject, @MainActor PDFDocumentDelegate, @MainActor PDFViewDelegate {
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}

    enum Panel { case pages, search, scan, ask }
    private(set) var access: FileAccess?
    let url: URL
    let document: PDFDocument
    let view = ReadingView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    var editor: Editor?
    let unlockedSource: SourceStamp?
    var saveSession: SaveSession?
    var hasModalSheet: Bool { saveSession != nil || book != nil || view.window?.attachedSheet != nil }

    var canSaveAs: Bool {
        guard saveSession == nil, book == nil else { return false }
        if document.isEncrypted {
            return unlockedSource != nil && SaveSession.permitsCopy(document)
        }
        guard let editor else { return false }
        return !editor.hasRedactions && !editor.exporting && !editor.overflow
    }

    func saveAs(_ format: SaveFormat = .editable) {
        guard canSaveAs, !hasModalSheet else { return }
        if let editor {
            editor.prepareSave { [weak self] source in
                guard let self, self.canSaveAs, !self.hasModalSheet else { return }
                guard source.supports(format) else {
                    self.editor?.message = SaveError.unavailable(format).localizedDescription
                    return
                }
                self.saveSession = SaveSession(source: source, format: format)
            }
        } else if let unlockedSource {
            var source = SaveSource(url: url, stamp: unlockedSource, count: document.pageCount)
            source.rotated = (0..<document.pageCount).contains { document.page(at: $0)?.rotation != 0 }
            guard source.supports(format) else { return }
            saveSession = SaveSession(source: source, format: format)
        }
    }

    var book: BookSession? {
        didSet { if oldValue !== book { oldValue?.close() } }
    }
    func organize(beside other: Reader? = nil) {
        guard !hasModalSheet else { return }
        editor?.cancelPreparation()
        do { book = try BookSession(reader: self, companion: other) } catch {
            editor?.message = error.localizedDescription
        }
    }
    private(set) var selectionRequest = 0
    func askAboutSelection() {
        guard editor?.hasRedactions != true else { return }
        guard document.allowsCopying, !document.isEncrypted, let selected = view.currentSelection else {
            return
        }
        if panel == .search {
            query = ""
            view.currentSelection = selected
        }
        editor?.inspector = nil
        panel = .ask
        selectionRequest += 1
    }
    func ask() {
        guard editor?.hasRedactions != true else { return }
        guard document.allowsCopying, !document.isEncrypted else { return }
        if panel == .search { query = "" }
        editor?.inspector = nil
        panel = panel == .ask ? nil : .ask
    }
    var scans: ScanIndex?
    private var recognitionMark: PDFAnnotation?
    private var indexedHits = Set<Int>()

    var panelCollapsed = false
    var panel: Panel? {
        didSet {
            panelCollapsed = false
            if panel != oldValue { editor?.cancelPreparation() }
            if panel == .scan { scans?.requestAll() }
            if oldValue == .scan && panel != .scan {
                returnToAutofill = false
                requestedFieldTools = false
                editor?.leaveFieldTools()
                clearRecognitionMark()
            }
        }
    }
    var focusSearch = 0
    private(set) var hasNext = false
    private(set) var hasPrevious = false
    var pageNumber = 1
    var zoom = 100
    var mode: PDFDisplayMode = .singlePageContinuous {
        didSet {
            let page = view.currentPage
            view.displayMode = mode
            if let page { view.go(to: page) }
        }
    }

    struct Hit: Identifiable {
        let id: Int
        let page: Int
        let selection: PDFSelection?
        let bounds: CGRect
        let snippet: String
    }
    var query = "" {
        didSet {
            if searchText != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { scheduleSearch() }
        }
    }
    var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var hits: [Hit] = []
    private(set) var selected: Int?
    var selectedHitID: Int? {
        guard let selected, hits.indices.contains(selected) else { return nil }
        return hits[selected].id
    }
    private(set) var searching = false
    private(set) var pagesSearched = 0
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var acceptingHits = false
    @ObservationIgnored private var pendingQuery: String?

    init(access: FileAccess, document: PDFDocument, unlockedSource: SourceStamp? = nil) {
        self.unlockedSource = unlockedSource
        self.access = access
        self.url = access.url
        self.document = document
        super.init()
        document.delegate = self
        view.delegate = self
        if !document.isEncrypted && document.allowsCopying {
            view.askSelection = { [weak self] in self?.askAboutSelection() }
        }
        view.acceptsDraggedFiles = false
        view.clipsToBounds = true
        view.displayMode = mode
        view.displayBox = .cropBox
        view.pageBreakMargins = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        view.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.082, green: 0.086, blue: 0.102, alpha: 1)
                : NSColor(srgbRed: 0.906, green: 0.91, blue: 0.922, alpha: 1)
        }
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewVisiblePagesChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(syncViewport), name: name, object: view)
        }
        if let first = document.page(at: 0) { protectWidgets(on: first) }
        view.document = document
        view.autoScales = true
        syncViewport()
    }

    func startScanning(frozen: Data?) {
        guard document.allowsCopying, !document.isEncrypted else { return }
        let index = ScanIndex(url: url, frozen: frozen, count: document.pageCount)
        scans = index
        editor?.scans = index
        index.onUpdate = { [weak self] page in
            guard let self else { return }
            if !self.searching, let scan = self.scans?.pages[page] {
                self.appendRecognizedHits([page: scan])
            }
            if self.pageNumber == page + 1 { self.editor?.showGuides(page) }
        }
        index.follow(pageNumber - 1)
        if !searchText.isEmpty || panel == .scan { index.requestAll() }
    }

    func setLanguage(_ language: ScanLanguage) {
        scans?.start(language: language)
        editor?.showGuides(pageNumber - 1)
        if !searchText.isEmpty { scheduleSearch() }
    }

    func close() {
        book = nil
        editor?.cancelPreparation()
        scans?.cancel()
        clearRecognitionMark()
        editor?.clearGuides()
        view.endInput()
        view.onPageClick = nil
        view.onFieldDrag = nil
        debounce?.cancel()
        acceptingHits = false
        pendingQuery = nil
        searching = false
        hits.removeAll()
        selected = nil
        NotificationCenter.default.removeObserver(self)
        document.delegate = nil
        document.cancelFindString()
        view.document = nil
        access = nil
    }

    private func protectWidgets(on page: PDFPage) {
        for widget in page.annotations
        where ["Widget", "Text", "Popup", "FreeText"].contains(widget.type ?? "") && !widget.isReadOnly {
            widget.isReadOnly = true
        }
    }

    @objc private func syncViewport() {
        view.inlineField?.reposition()
        if let page = view.currentPage {
            let index = document.index(for: page)
            if index < document.pageCount { pageNumber = index + 1 }
        }
        if scans?.visible != pageNumber - 1, let scans {
            scans.follow(pageNumber - 1)
            editor?.showGuides(scans.visible)
        }
        hasNext = view.canGoToNextPage
        hasPrevious = view.canGoToPreviousPage
        for page in view.visiblePages {
            protectWidgets(on: page)
            let index = document.index(for: page)
            if index > 0, index < document.pageCount, let previous = document.page(at: index - 1) {
                protectWidgets(on: previous)
            }
            if index < document.pageCount - 1, let next = document.page(at: index + 1) {
                protectWidgets(on: next)
            }
        }
        let percent = (view.scaleFactor * 100).rounded()
        if let value = Int(exactly: percent) { zoom = value }
    }

    func go(to number: Int) {
        guard number > 0, number <= document.pageCount, let page = document.page(at: number - 1) else { return }
        protectWidgets(on: page)
        view.go(to: page)
    }

    func fitPage() {
        guard let page = view.currentPage else { return }
        let bounds = page.bounds(for: view.displayBox)
        let height = page.rotation % 180 == 0 ? bounds.height : bounds.width
        guard height > 0 else { return }
        fitWidth()
        view.scaleFactor = min(view.scaleFactor, max(0.01, (view.bounds.height - 24) / height))
        view.go(to: page)
    }

    func fitWidth() {
        guard let page = view.currentPage else { return }
        let bounds = page.bounds(for: view.displayBox)
        var width = page.rotation % 180 == 0 ? bounds.width : bounds.height
        if document.pageCount > 1 && (mode == .twoUp || mode == .twoUpContinuous) { width *= 2 }
        guard width > 0 else { return }
        view.autoScales = false
        view.scaleFactor = max(0.01, (view.bounds.width - 48) / width)
    }

    func showSearch() {
        panel = .search
        focusSearch += 1
    }

    private(set) var returnToAutofill = false
    var requestedFieldTools = false
    func adjustFields() {
        guard let editor, !editor.hasRedactions, scans?.pages[pageNumber - 1] != nil else { return }
        returnToAutofill = editor.inspector == .setup
        editor.inspector = nil
        panel = .scan
        requestedFieldTools = true
    }

    func backToAutofill() {
        guard returnToAutofill else { return }
        panel = nil
        editor?.openInspector(.setup)
    }

    func toggleScan() {
        guard scans != nil else { return }
        if panel == .search { query = "" }
        panel = panel == .scan ? nil : .scan
    }

    func togglePages() {
        if panel == .search { query = "" }
        panel = panel == .pages ? nil : .pages
    }

    func select(_ index: Int) {
        guard hits.indices.contains(index) else { return }
        selected = index
        let hit = hits[index]
        clearRecognitionMark()
        if let selection = hit.selection {
            view.highlightedSelections = [selection]
            view.setCurrentSelection(selection, animate: false)
            view.go(to: selection)
        } else {
            reveal(page: hit.page - 1, bounds: hit.bounds)
        }
    }

    func clearRecognitionMark() {
        if let recognitionMark, let page = recognitionMark.page {
            page.removeAnnotation(recognitionMark)
            view.annotationsChanged(on: page)
        }
        recognitionMark = nil
    }

    func reveal(page index: Int, bounds: CGRect) {
        guard let page = document.page(at: index) else { return }
        clearRecognitionMark()
        view.highlightedSelections = nil
        view.clearSelection()
        let mark = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        mark.interiorColor = NSColor.systemYellow.withAlphaComponent(0.35)
        mark.color = .clear
        mark.shouldPrint = false
        page.addAnnotation(mark)
        recognitionMark = mark
        view.annotationsChanged(on: page)
        view.go(to: bounds, on: page)
    }

    func appendRecognizedHits(_ pages: [Int: ScanPage]) {
        let text = searchText
        guard !text.isEmpty, !pages.isEmpty else { return }
        let total = hits.count
        var native: [Int: [CGRect]] = [:]
        for hit in hits where hit.selection != nil && pages[hit.page - 1] != nil {
            native[hit.page - 1, default: []].append(hit.bounds)
        }
        for (index, scan) in pages where indexedHits.insert(index).inserted {
            let bounds = native[index] ?? []
            for line in scan.lines {
                for match in line.matches(text) {
                    let box = scan.pageRect(match)
                    guard !bounds.contains(where: { $0.intersects(box) }) else { continue }
                    hits.append(
                        Hit(id: hits.count, page: index + 1, selection: nil, bounds: box, snippet: line.text))
                }
            }
        }
        guard total != hits.count else { return }
        let currentID = selectedHitID
        hits.sort { a, b in
            if a.page != b.page { return a.page < b.page }
            if a.bounds.midY != b.bounds.midY { return a.bounds.midY > b.bounds.midY }
            return a.bounds.minX < b.bounds.minX
        }
        if let currentID { selected = hits.firstIndex { $0.id == currentID } } else { select(0) }
    }

    func step(_ delta: Int) {
        guard !hits.isEmpty else { return }
        let start = selected ?? (delta > 0 ? -1 : 0)
        select((start + hits.count + delta) % hits.count)
    }

    private func scheduleSearch() {
        debounce?.cancel()
        pendingQuery = nil
        acceptingHits = false
        if document.isFinding { document.cancelFindString() }
        hits.removeAll()
        clearRecognitionMark()
        indexedHits.removeAll()
        pagesSearched = 0
        selected = nil
        view.highlightedSelections = nil
        view.clearSelection()
        let text = searchText
        searching = !text.isEmpty
        guard searching else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.scans?.requestAll()
            self.pendingQuery = text
            self.startPendingSearch()
        }
    }

    // PDFKit completes cancellation asynchronously. Never overlap two searches.
    private func startPendingSearch() {
        guard access != nil, !inFlight, let pendingQuery else { return }
        self.pendingQuery = nil
        inFlight = true
        acceptingHits = true
        document.beginFindString(pendingQuery, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    func didMatchString(_ instance: PDFSelection) {
        guard acceptingHits, let page = instance.pages.first else { return }
        var snippet = ""
        if document.allowsCopying, let context = instance.copy() as? PDFSelection {
            context.extend(atStart: 28)
            context.extend(atEnd: 40)
            snippet = context.string?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
        }
        hits.append(
            Hit(
                id: hits.count, page: document.index(for: page) + 1,
                selection: instance, bounds: instance.bounds(for: page), snippet: snippet))
        if selected == nil { select(0) }
    }

    func documentDidEndPageFind(_ notification: Notification) {
        if acceptingHits { pagesSearched += 1 }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        inFlight = false
        if acceptingHits {
            searching = false
            if let scans { appendRecognizedHits(scans.pages) }
        }
        acceptingHits = false
        Task { [weak self] in self?.startPendingSearch() }
    }
}
