import CryptoKit
import PDFKit
import XCTest

@testable import PDFern

@MainActor
final class ReaderTests: XCTestCase {
    private func fixture(_ name: String = "Form") throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-\(name)", withExtension: "pdf"))
    }

    private func multipage(_ count: Int) throws -> Reader {
        let url = try fixture()
        let source = try Application.load(url)
        let page = try XCTUnwrap(source.page(at: 0))
        let pdf = PDFDocument()
        for index in 0..<count {
            pdf.insert(try XCTUnwrap(page.copy() as? PDFPage), at: index)
        }
        return Reader(access: FileAccess(url), document: pdf)
    }

    func testOpensAndScalesBothFixturesWithoutWriting() throws {
        for name in ["Form", "Scan"] {
            let url = try fixture(name)
            let bytes = try Data(contentsOf: url)
            let reader = Reader(access: FileAccess(url), document: try Application.load(url))
            XCTAssertEqual(reader.document.pageCount, 1)
            XCTAssertNotNil(reader.view.currentPage)
            XCTAssertTrue(reader.view.autoScales)
            reader.fitWidth()
            XCTAssertGreaterThan(reader.view.scaleFactor, 0)
            reader.view.zoomIn(nil)
            reader.view.autoScales = true
            let widgets = try XCTUnwrap(reader.document.page(at: 0)).annotations.filter { $0.type == "Widget" }
            XCTAssertEqual(widgets.count, name == "Form" ? 8 : 0)
            XCTAssertTrue(widgets.allSatisfy(\.isReadOnly))
            reader.close()
            XCTAssertNil(reader.view.document)
            XCTAssertEqual(bytes, try Data(contentsOf: url))
        }
    }

    func testPrintPermissionsInSplitView() throws {
        let first = try multipage(2)
        defer { first.close() }
        let workspace = ReadingWindow(first)
        XCTAssertTrue(workspace.canPrint)
        let bytes = try XCTUnwrap(first.document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "Owner-123",
            PDFDocumentWriteOption.userPasswordOption: "Reader-123",
            PDFDocumentWriteOption.accessPermissionsOption: 0,
        ]))
        let restricted = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(restricted.unlock(withPassword: "Reader-123"))
        XCTAssertFalse(restricted.allowsPrinting)
        let second = Reader(access: FileAccess(try fixture()), document: restricted)
        defer { second.close() }
        workspace.attach(second)
        XCTAssertFalse(workspace.canPrint)
        workspace.activate(first)
        XCTAssertFalse(workspace.canPrint)
        workspace.detach()
        XCTAssertTrue(workspace.canPrint)
    }

    func testNavigationAndLayout() throws {
        let reader = try multipage(10)
        defer { reader.close() }
        reader.mode = .singlePage
        reader.go(to: 7)
        XCTAssertEqual(reader.pageNumber, 7)
        reader.go(to: 0)
        reader.go(to: 11)
        XCTAssertEqual(reader.pageNumber, 7)
        reader.view.goToNextPage(nil)
        XCTAssertEqual(reader.pageNumber, 8)
        reader.view.goToPreviousPage(nil)
        XCTAssertEqual(reader.pageNumber, 7)
        reader.mode = .singlePageContinuous
        XCTAssertEqual(reader.pageNumber, 7)
    }

    private func finish(_ reader: Reader) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while reader.searching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(reader.searching)
    }

    func testSearchReplacesResultsAndWraps() async throws {
        let reader = try multipage(10)
        defer { reader.close() }
        reader.showSearch()
        reader.query = "Northbank"
        reader.query = "annual PASS"
        try await finish(reader)
        XCTAssertEqual(reader.hits.map(\.page), Array(1...10))
        XCTAssertEqual(reader.selected, 0)
        reader.step(-1)
        XCTAssertEqual(reader.selected, 9)
        XCTAssertEqual(reader.pageNumber, 10)
        reader.step(1)
        XCTAssertEqual(reader.selected, 0)
        reader.query = "not in the document"
        try await finish(reader)
        XCTAssertTrue(reader.hits.isEmpty)
        XCTAssertNil(reader.selected)
        reader.togglePages()
        XCTAssertEqual(reader.panel, .pages)
        XCTAssertEqual(reader.query, "")
    }

    func testCachedAndLateScanHitsKeepTheSelectedMatch() async throws {
        let reader = try multipage(3)
        defer { reader.close() }
        reader.query = "Annual pass"
        try await finish(reader)
        reader.select(2)
        let selectedID = try XCTUnwrap(reader.selectedHitID)
        let crop = try XCTUnwrap(reader.document.page(at: 0)).bounds(for: .cropBox)
        // One OCR match overlaps the native text. The other is in the blank page margin.
        let scan = ScanPage(
            crop: crop, rotation: 0, fingerprint: Data(),
            lines: [
                ScanLine(text: reader.query, confidence: 1, unit: CGRect(x: 0, y: 0, width: 1, height: 1)),
                ScanLine(text: reader.query, confidence: 1, unit: CGRect(x: 0, y: 0, width: 0.1, height: 0.01)),
            ], fields: [], widgets: [])
        reader.appendRecognizedHits([0: scan, 2: scan])
        XCTAssertEqual(reader.hits.map(\.page), [1, 1, 2, 3, 3])
        XCTAssertEqual(reader.selectedHitID, selectedID)
        reader.appendRecognizedHits([1: scan])
        XCTAssertEqual(reader.hits.map(\.page), [1, 1, 2, 2, 3, 3])
        XCTAssertEqual(reader.selectedHitID, selectedID)
    }

    func testClosingCancelsDebouncedSearch() async throws {
        let reader = try multipage(2)
        reader.query = "Northbank"
        reader.close()
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertFalse(reader.document.isFinding)
        XCTAssertTrue(reader.hits.isEmpty)
    }

    func testPreviewsRespectPreference() async throws {
        for name in ["Form", "Scan"] {
            let url = try fixture(name)
            let shown = await PreviewLoader.shared.load(url, showPreview: true)
            XCTAssertNotNil(shown.0)
            XCTAssertNotNil(shown.1)
            let hidden = await PreviewLoader.shared.load(url, showPreview: false)
            XCTAssertNil(hidden.1)
        }
    }

    func testRejectsUnavailableAndMalformedFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try Application.load(url))
        try Data("invalid".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try Application.load(url))
        XCTAssertThrowsError(try Application.load(XCTUnwrap(URL(string: "https://example.invalid/test.pdf"))))
    }

    func testProtectedRecentHistoryReopensAndClears() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        let store = RecentStore(file: file) { _ in key }
        let form = try fixture()
        store.record(form)
        store.record(try fixture("Scan"))
        store.record(form)
        XCTAssertNil(store.warning)
        let data = try Data(contentsOf: file)
        XCTAssertNil(data.range(of: Data("Northbank".utf8)))
        let wrongKey = RecentStore(file: file) { _ in SymmetricKey(size: .bits256) }
        wrongKey.record(form)
        XCTAssertNotNil(wrongKey.warning)
        XCTAssertEqual(try Data(contentsOf: file), data)
        let restored = RecentStore(file: file) { _ in key }
        restored.load()
        XCTAssertEqual(restored.items.map(\.name), ["Northbank-Form.pdf", "Northbank-Scan.pdf"])
        let access = FileAccess(try XCTUnwrap(restored.items.first?.url))
        XCTAssertEqual(try Application.load(access.url).pageCount, 1)
        restored.clear()
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: form.path))
    }

    func testRapidSearchAndClose() async throws {
        let reader = try multipage(100)
        reader.query = "e"
        try await Task.sleep(for: .milliseconds(185))
        reader.query = "app"
        reader.query = ""
        reader.query = "License plate"
        try await finish(reader)
        XCTAssertEqual(reader.hits.count, 100)
        reader.query += " "
        XCTAssertFalse(reader.searching)
        reader.query = "a"
        try await Task.sleep(for: .milliseconds(185))
        reader.close()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(reader.document.isFinding)
        XCTAssertFalse(reader.searching)
        XCTAssertTrue(reader.hits.isEmpty)
    }

    func testSymlinkAndDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
        let link = dir.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture())
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertEqual(try Application.load(link).pageCount, 1)
        XCTAssertThrowsError(try Application.load(dir))
    }

    func testLockedFileRequiresPasswordAndHasNoPreview() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let fixture = try Application.load(fixture())
        let bytes = try XCTUnwrap(
            fixture.dataRepresentation(options: [
                PDFDocumentWriteOption.userPasswordOption: "synthetic", PDFDocumentWriteOption.ownerPasswordOption: "synthetic-owner",
            ]))
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let preview = await PreviewLoader.shared.load(url, showPreview: true)
        XCTAssertNil(preview.1)
        let document = try Application.load(url)
        XCTAssertTrue(document.isLocked)
        XCTAssertFalse(document.unlock(withPassword: "wrong"))
        XCTAssertTrue(document.unlock(withPassword: "synthetic"))
        let reader = Reader(access: FileAccess(url), document: document, unlockedSource: try SourceStamp(url))
        XCTAssertNotNil(reader.view.currentPage)
        reader.saveAs()
        let session = try XCTUnwrap(reader.saveSession)
        var settings = SaveSettings(session)
        settings.current = "synthetic"
        settings.protect = false
        let plain = try XCTUnwrap(PDFDocument(data: session.source.render(settings)))
        XCTAssertFalse(plain.isEncrypted)
        XCTAssertEqual(plain.pageCount, fixture.pageCount)
        reader.close()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testFacingPagesAndProtectedNeighbors() throws {
        let reader = try multipage(4)
        defer { reader.close() }
        reader.mode = .twoUp
        reader.go(to: 3)
        reader.fitPage()
        XCTAssertFalse(reader.hasNext)
        XCTAssertTrue(reader.hasPrevious)
        for index in 2...3 {
            let page = try XCTUnwrap(reader.document.page(at: index))
            XCTAssertTrue(page.annotations.filter { $0.type == "Widget" }.allSatisfy(\.isReadOnly))
        }
    }
}
