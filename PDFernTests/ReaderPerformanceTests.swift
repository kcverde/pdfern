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
}
