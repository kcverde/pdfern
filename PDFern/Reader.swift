import AppKit
import Observation
import PDFKit

// Only navigation inside the open document is supported in the reader.
final class ReadingView: PDFView {
    var onPageClick: ((PDFPage, CGPoint) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window, self.onPageClick != nil else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            guard let hit = self.window?.contentView?.hitTest(event.locationInWindow),
                let documentView = self.documentView, hit == documentView || hit.isDescendant(of: documentView),
                self.visibleRect.contains(point), let page = self.page(for: point, nearest: false),
                self.onPageClick?(page, self.convert(point, to: page)) == true
            else { return event }
            return nil
        }
    }

    override func perform(_ action: PDFAction) {
        if let local = action as? PDFActionGoTo {
            go(to: local.destination)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard document?.allowsCopying == true, currentSelection != nil else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        return menu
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

    enum Panel { case pages, search }
    private var access: FileAccess?
    let url: URL
    let document: PDFDocument
    let view = ReadingView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    var editor: Editor?
    var panel: Panel?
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
        let selection: PDFSelection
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
    private(set) var searching = false
    private(set) var pagesSearched = 0
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var acceptingHits = false
    @ObservationIgnored private var pendingQuery: String?

    init(access: FileAccess, document: PDFDocument) {
        self.access = access
        self.url = access.url
        self.document = document
        super.init()
        document.delegate = self
        view.delegate = self
        view.acceptsDraggedFiles = false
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

    func close() {
        view.onPageClick = nil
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
        if let page = view.currentPage {
            let index = document.index(for: page)
            if index < document.pageCount { pageNumber = index + 1 }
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

    func togglePages() {
        if panel == .search { query = "" }
        panel = panel == .pages ? nil : .pages
    }

    func select(_ index: Int) {
        guard hits.indices.contains(index) else { return }
        selected = index
        let hit = hits[index]
        view.highlightedSelections = [hit.selection]
        view.setCurrentSelection(hit.selection, animate: false)
        view.go(to: hit.selection)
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
        document.beginFindString(pendingQuery, withOptions: .caseInsensitive)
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
                selection: instance, snippet: snippet))
        if selected == nil { select(0) }
    }

    func documentDidEndPageFind(_ notification: Notification) {
        if acceptingHits { pagesSearched += 1 }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        inFlight = false
        if acceptingHits { searching = false }
        acceptingHits = false
        Task { [weak self] in self?.startPendingSearch() }
    }
}
