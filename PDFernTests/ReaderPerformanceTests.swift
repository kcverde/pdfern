import CryptoKit
import PDFKit
import XCTest

@testable import PDFern

// Synthetic, in-process reader measurements. Values include file loading and the first
// visible render but exclude app launch. Avoid hard timing assertions on shared runners.
@MainActor
final class ReaderPerformanceTests: XCTestCase {
    private func fixture(_ count: Int, at url: URL) throws {
        func sample(_ name: String) throws -> CGPDFPage {
            let path = try XCTUnwrap(
                Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
            return try XCTUnwrap(CGPDFDocument(path as CFURL)?.page(at: 1))
        }
        let text = try sample("Form")
        let scan = try sample("Scan")
        var media = text.getBoxRect(.mediaBox)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &media, nil))
        for index in 0..<count {
            ctx.beginPDFPage(nil)
            ctx.drawPDFPage(count > 10 && index % 2 == 1 ? scan : text)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private func p95(_ times: [Double]) -> Int {
        Int(times.sorted()[Int(ceil(Double(times.count) * 0.95)) - 1])
    }

    func testReadingDefersOtherPagesUntilSearch() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(12, at: url)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let editor = try Editor(url: url, view: reader.view, store: DraftStore(url: url))
        reader.editor = editor
        reader.startScanning(frozen: nil)
        let scans = try XCTUnwrap(reader.scans)
        let start = now()
        while scans.running && now() - start < 60_000 { try await Task.sleep(for: .milliseconds(20)) }
        print("Reading only: \(scans.pages.count) pages scanned in \(Int(now() - start)) ms")
        XCTAssertEqual(Set(scans.pages.keys), [0])
        XCTAssertFalse(scans.ready)
        reader.go(to: 4)
        while scans.running && now() - start < 60_000 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(Set(scans.pages.keys), [0, 3])
        reader.go(to: 1)
        XCTAssertFalse(scans.running)
        reader.query = "Annual"
        while (scans.running || reader.searching) && now() - start < 60_000 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(scans.ready)
        XCTAssertGreaterThanOrEqual(reader.hits.count, 12)
        XCTAssertEqual(Set(reader.hits.map(\.page)), Set(1...12))
        XCTAssertFalse(try XCTUnwrap(scans.pages[11]).lines.isEmpty)
    }

    func testOpeningScrollingSearchingAndClosing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let small = root.appendingPathComponent("short.pdf")
        let large = root.appendingPathComponent("mixed.pdf")
        try fixture(10, at: small)
        try fixture(300, at: large)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var opening = [Double]()
        for _ in 0...20 {
            try autoreleasepool {
                let start = now()
                let reader = Reader(access: FileAccess(small), document: try Application.load(small))
                window.contentView = reader.view
                window.orderFront(nil)
                window.display()
                XCTAssertNotNil(reader.view.currentPage)
                let rect = reader.view.bounds
                let bitmap = try XCTUnwrap(reader.view.bitmapImageRepForCachingDisplay(in: rect))
                reader.view.cacheDisplay(in: rect, to: bitmap)
                opening.append(now() - start)
                reader.close()
            }
        }
        let reader = Reader(access: FileAccess(large), document: try Application.load(large))
        defer { reader.close() }
        window.contentView = reader.view
        XCTAssertEqual(reader.document.pageCount, 300)
        var scroll = [Double]()
        for index in stride(from: 1, through: 300, by: 7) {
            let start = now()
            reader.go(to: index)
            window.display()
            scroll.append(now() - start)
            await Task.yield()
        }
        let start = now()
        reader.query = "Annual"
        while reader.searching && now() - start < 30000 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(reader.searching)
        XCTAssertGreaterThanOrEqual(reader.hits.count, 150)
        let search = Int(now() - start)
        reader.startScanning(frozen: nil)
        try await Task.sleep(for: .milliseconds(240))
        let closing = now()
        reader.close()
        XCTAssertNil(reader.view.document)
        XCTAssertFalse(reader.scans?.running == true)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(
            "Reader benchmark ms first \(Int(opening.removeFirst())) warmP95 \(p95(opening)) pageJumpP95 \(p95(scroll)) search \(search) close \(Int(now()-closing)) processPeakMiB \(usage.ru_maxrss/1_048_576)"
        )
    }

    // M3 Pro, arm64 Debug, one run in ms. Before: init 213, companion 211, import 46, save 5.5.
    // After: init 0.76, submissions under 1 each. Worker totals including scheduling: open 222,
    // companion 257, import 49, save 6. Five PNGs at 72 dpi took 121 before and 93 after.
    func testOrganizerWork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Synthetic.pdf")
        let sample = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Northbank-Form", withExtension: "pdf"))
        let form = PDFDocument()
        for index in 0..<90 {
            let source = try XCTUnwrap(PDFDocument(url: sample))
            let page = try XCTUnwrap(source.page(at: 0))
            for widget in page.annotations where widget.type == "Widget" {
                widget.fieldName = "p\(index)_\(try XCTUnwrap(widget.fieldName))"
            }
            form.insert(page, at: index)
        }
        try XCTUnwrap(form.dataRepresentation()).write(to: url)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let key = SymmetricKey(size: .bits256)
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { _ in key }
        let vault = ProfileVault(file: root.appendingPathComponent("people")) { _ in key }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, profileVault: vault)
        reader.editor = editor
        editor.select(.field("p0_fullName"))
        editor.update("Maya Chen")
        editor.finish()
        let start = now()
        let session = try XCTUnwrap(BookSession(reader: reader, companion: reader))
        print("Organizer init ms \(now() - start)")
        XCTAssertTrue(session.book.pages.isEmpty)
        func measureJob(_ label: String, _ action: () -> Void) async throws {
            let start = now()
            action()
            let submission = now() - start
            let job = try XCTUnwrap(session.task)
            XCTAssertNotNil(session.progress)
            var ticks = 0
            let heartbeat = Task { @MainActor in
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(2))
                    ticks += 1
                }
            }
            await job.value
            heartbeat.cancel()
            XCTAssertNil(session.error)
            XCTAssertNil(session.progress)
            print("Organizer \(label) ms submit \(submission) total \(now() - start) main ticks \(ticks)")
        }
        try await measureJob("open", session.load)
        XCTAssertEqual(session.book.pages.count, 90)
        let bytes = try XCTUnwrap(session.book.sources.first)
        try await measureJob("companion", session.addCompanion)
        XCTAssertEqual(session.book.pages.count, 180)
        try await measureJob("import") { session.importFiles([url, sample]) }
        XCTAssertEqual(session.book.pages.count, 271)
        let destination = root.appendingPathComponent("Copy.pdf")
        try await measureJob("save") { session.save(bytes, to: destination) {} }
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        let indices = IndexSet([0, 2, 4, 6, 8])
        var preview: BookPreview?
        try await measureJob("preview") {
            session.run("Preparing…") { book in
                try BookPreview(book, indices: indices, quality: .original, password: "", dpi: 72, jpeg: nil)
            } apply: { preview = $0 }
        }
        let range = try XCTUnwrap(preview?.bytes)
        let folder = root.appendingPathComponent("Images")
        try await measureJob("images") {
            session.run("Exporting…") { _ in
                try BookPreview.writeImages(range, indices: indices, to: folder, dpi: 72, jpeg: nil)
            } apply: {}
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(files.sorted(), indices.map { "Page-\($0 + 1).png" })
    }

    // Measure synchronous editing only, without SwiftUI layout, autosave or a screen refresh.
    func testTypingInAnnotatedFormReusesUnchangedPages() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let sample = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Northbank-Form", withExtension: "pdf"))
        let form = PDFDocument()
        for index in 0..<30 {
            let source = try XCTUnwrap(PDFDocument(url: sample))
            let page = try XCTUnwrap(source.page(at: 0))
            for widget in page.annotations where widget.type == "Widget" {
                widget.fieldName = "p\(index)_\(try XCTUnwrap(widget.fieldName))"
            }
            form.insert(page, at: index)
        }
        let bytes = try XCTUnwrap(form.dataRepresentation())
        try bytes.write(to: url, options: .atomic)
        var draft = Draft(stamp: try SourceStamp(url), source: bytes)
        draft.answers.marks = []
        for index in 0..<form.pageCount {
            for row in 0..<8 {
                let box = CGRect(x: 45, y: 75 + row * 25, width: 110, height: 20)
                draft.answers.overlays.append(OverlayText(page: index, bounds: box, text: "Example"))
                draft.answers.marks?.append(PageMark(page: index, tool: .box, bounds: box, ink: .blue))
            }
        }
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let store = DraftStore(url: url) { _ in throw CopyError.unavailable }
        let prepared = try await Task.detached { try Editor.prepare(bytes) }.value
        let prep = now()
        let editor = try Editor(url: url, view: reader.view, store: store, prepared: prepared, draft: draft)
        print("Synchronous editor setup ms \(now() - prep)")
        XCTAssertEqual(editor.fields.count, 240)
        let last = try XCTUnwrap(reader.document.page(at: 29))
        let original = last.annotations.filter { $0.userName == "PDFern" }
        XCTAssertEqual(original.count, 16)
        let first = try XCTUnwrap(reader.document.page(at: 0))
        let widget = try XCTUnwrap(first.annotations.first { $0.fieldName == "p0_fullName" })
        editor.select(.field("p0_fullName"))
        var times = [Double]()
        for i in 0..<32 {
            let start = now()
            editor.update("Maya \(i)")
            times.append(now() - start)
        }
        times.sort()
        let median = (times[15] + times[16]) / 2
        print("Annotated form update ms median \(median) p95 \(times[30])")
        XCTAssertEqual(widget.widgetStringValue, "Maya 31")
        editor.select(.text(try XCTUnwrap(draft.answers.overlays.first?.id)))
        editor.update("Changed")
        XCTAssertEqual(first.annotations.filter { $0.contents == "Changed" }.count, 1)
        editor.undo()
        XCTAssertFalse(first.annotations.contains { $0.contents == "Changed" })
        XCTAssertEqual(first.annotations.filter { $0.contents == "Example" }.count, 8)
        let remaining = last.annotations.filter { $0.userName == "PDFern" }
        XCTAssertTrue(remaining.elementsEqual(original, by: { $0 === $1 }))
    }
}
