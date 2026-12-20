import CryptoKit
import PDFKit
import XCTest

@testable import PDFern

@MainActor
final class RecognitionTests: XCTestCase {
    let key = SymmetricKey(size: .bits256)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func sample(_ name: String = "Scan") throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(UUID().uuidString + ".pdf")
        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
        try FileManager.default.copyItem(at: fixture, to: url)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return url
    }

    private func open(_ url: URL) throws -> Reader {
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        reader.editor = try Editor.preparedFixture(url: url, view: reader.view, store: store)
        reader.startScanning(frozen: nil)
        return reader
    }

    private func waitForIndex(_ reader: Reader) async throws -> ScanPage {
        let scans = try XCTUnwrap(reader.scans)
        let deadline = ContinuousClock.now + .seconds(90)
        while scans.running && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(scans.ready)
        return try XCTUnwrap(scans.pages[0])
    }

    func testScanSearchCorrectionAndTemplateReuse() async throws {
        let url = try sample()
        let bytes = try Data(contentsOf: url)
        let reader = try open(url)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let store = TemplateStore(folder: root.appendingPathComponent("templates")) { [key] _ in key }
        editor.templates = store
        let scan = try await waitForIndex(reader)
        XCTAssertEqual(scan.fields.count, 8)
        XCTAssertTrue(scan.lines.contains { $0.text.localizedCaseInsensitiveContains("License plate") })
        reader.query = "License plate"
        let deadline = ContinuousClock.now + .seconds(5)
        while reader.searching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(reader.hits.count, 1)
        XCTAssertEqual(reader.hits.first?.page, 1)
        reader.query = ""
        reader.toggleScan()
        editor.inspectFields(0)
        editor.addField()
        reader.showSearch()
        XCTAssertFalse(editor.addingField)
        reader.toggleScan()
        var fields = editor.blanks(0)
        let first = try XCTUnwrap(fields.first)
        editor.fill(first, on: 0)
        editor.update("Private Answer")
        let pageView = try XCTUnwrap(reader.document.page(at: 0))
        let bounds = scan.pageRect(first.unit)
        let start = CGPoint(x: bounds.midX, y: bounds.midY)
        let end = CGPoint(x: start.x + 12, y: start.y)
        editor.dragField(page: pageView, from: start, to: end, end: false)
        XCTAssertEqual(editor.blanks(0).first, first)
        editor.dragField(page: pageView, from: start, to: end, end: true)
        XCTAssertEqual(
            try XCTUnwrap(editor.draft?.answers.overlays.first?.bounds.minX), bounds.minX + 12, accuracy: 0.01)
        editor.undo()
        XCTAssertEqual(editor.blanks(0).first, first)
        editor.finish()
        fields[0].unit.origin.x += 0.01
        fields[0].unit.size.width -= 0.02
        fields[0].role = .name
        editor.changeLayout(fields, on: 0)
        let rect = scan.pageRect(fields[0].unit)
        XCTAssertEqual(editor.draft?.answers.overlays.first?.bounds, rect)
        editor.undo()
        XCTAssertEqual(editor.blanks(0).first, first)
        editor.undo(redo: true)
        editor.saveTemplate(0)
        XCTAssertTrue(store.exists(scan))
        let saved = try store.load(scan)
        let json = try JSONEncoder().encode(saved)
        XCTAssertNil(json.range(of: Data("Private Answer".utf8)))
        XCTAssertNil(json.range(of: Data("Northbank".utf8)))
        editor.previewTemplate(0)
        reader.togglePages()
        XCTAssertNil(editor.preview)
        editor.previewTemplate(0)
        editor.endPreview(apply: true)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.draft?.answers.overlays.first?.text, "Private Answer")
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(try editor.store.restore()?.0.answers.layouts?[0], fields)

        let other = try open(sample())
        defer { other.close() }
        let secondScan = try await waitForIndex(other)
        XCTAssertEqual(secondScan.fingerprint, scan.fingerprint)
        let second = try XCTUnwrap(other.editor)
        second.templates = store
        second.inspectFields(0)
        second.previewTemplate(0)
        XCTAssertNil(second.draft)
        XCTAssertEqual(second.preview?.first?.unit, fields[0].unit)
        second.endPreview(apply: true)
        XCTAssertTrue(second.draft?.answers.overlays.isEmpty == true)
        XCTAssertEqual(second.blanks(0).first?.role, .name)
        XCTAssertEqual(second.blanks(0).first?.unit, fields[0].unit)
        XCTAssertNotEqual(second.blanks(0).first?.id, first.id)
        try store.remove(scan)
        XCTAssertFalse(store.exists(scan))
        let digest = try XCTUnwrap(reader.scans?.digest)
        let copy = try SearchablePDF(source: bytes, digest: digest, pages: [0: scan], draft: editor.draft)
            .render()
        let page = try XCTUnwrap(PDFDocument(data: copy)?.page(at: 0))
        XCTAssertTrue(page.string?.contains("Private Answer") == true)
        XCTAssertEqual(bytes, try Data(contentsOf: url))
    }

    func testNativeWidgetsExcludedAndNoDuplicateHeading() async throws {
        let reader = try open(sample("Form"))
        defer { reader.close() }
        let scan = try await waitForIndex(reader)
        XCTAssertTrue(scan.fields.isEmpty)
        XCTAssertEqual(scan.widgets.count, 8)
        XCTAssertFalse(scan.lines.contains { $0.text.contains("Annual pass application") })
    }

    func testCancelPreventsLateResults() async throws {
        let reader = try open(sample())
        reader.setLanguage(.spanish)
        reader.close()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reader.scans?.running, false)
        XCTAssertTrue(reader.scans?.pages.isEmpty == true)
    }

    func testStopPersistsAcrossNavigationAndDocumentRequestsUntilRetry() async throws {
        let reader = try open(sample())
        defer { reader.close() }
        let scans = try XCTUnwrap(reader.scans)
        scans.cancel()
        scans.follow(0)
        reader.toggleScan()
        reader.query = "Annual"
        XCTAssertFalse(scans.running)
        XCTAssertTrue(scans.pages.isEmpty)
        scans.start(language: .automatic)
        _ = try await waitForIndex(reader)
    }

    func testRotationsAndCropOffsets() throws {
        let pdf = try Application.load(sample())
        let page = try XCTUnwrap(pdf.page(at: 0))
        let crop = CGRect(x: 18, y: 29, width: 510, height: 680)
        let unit = CGRect(x: 0.25, y: 0.55, width: 0.4, height: 0.12)
        for angle in [0, 90, 180, 270] {
            page.rotation = angle
            page.setBounds(crop, for: .cropBox)
            let data = try XCTUnwrap(pdf.dataRepresentation())
            let reopened = try XCTUnwrap(PDFDocument(data: data))
            let ref = try XCTUnwrap(reopened.page(at: 0)?.pageRef)
            let scan = ScanPage(
                crop: crop, rotation: angle, fingerprint: Data(), lines: [], fields: [], widgets: [])
            let transform = ref.getDrawingTransform(
                .cropBox, rect: CGRect(origin: .zero, size: scan.size),
                rotate: 0, preserveAspectRatio: false)
            let mapped = scan.pageRect(unit).applying(transform)
            XCTAssertEqual(mapped.minX, unit.minX * scan.size.width, accuracy: 0.1)
            XCTAssertEqual(mapped.minY, unit.minY * scan.size.height, accuracy: 0.1)
            XCTAssertEqual(mapped.width, unit.width * scan.size.width, accuracy: 0.1)
        }
    }

    func testAccentSearchAndStaleSnapshot() throws {
        let text = ScanLine(
            text: "Dirección y DIRECCIÓN", confidence: 1, unit: CGRect(x: 0, y: 0, width: 1, height: 0.1))
        let matches = text.matches("direccion")
        XCTAssertEqual(matches.count, 2)
        XCTAssertLessThan(matches[0].maxX, matches[1].minX)
        let bytes = try Data(contentsOf: sample())
        let page = ScanPage(
            crop: .zero, rotation: 0, fingerprint: Data(), lines: [text], fields: [], widgets: [])
        XCTAssertThrowsError(
            try SearchablePDF(source: bytes, digest: Data(), pages: [0: page], draft: nil).render())
    }

    func testTemplateAuthenticationAndLayoutIsolation() throws {
        let folder = root.appendingPathComponent("templates")
        let store = TemplateStore(folder: folder) { [key] _ in key }
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        let page = ScanPage(
            crop: CGRect(x: 0, y: 0, width: 600, height: 800), rotation: 0,
            fingerprint: Data([1]), lines: [], fields: [], widgets: [])
        let changed = ScanPage(
            crop: page.crop, rotation: 0, fingerprint: Data([2]), lines: [], fields: [], widgets: [])
        let field = BlankField(unit: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.1), role: .email)
        try store.save([field], page: page)
        XCTAssertFalse(store.exists(changed))
        XCTAssertThrowsError(try store.load(changed))
        let wrong = TemplateStore(folder: folder) { _ in SymmetricKey(size: .bits256) }
        XCTAssertThrowsError(try wrong.load(page))
        XCTAssertEqual(try store.load(page), [field])
    }

    func testLanguageRetryAndCachedPage() async throws {
        let reader = try open(sample())
        defer { reader.close() }
        reader.toggleScan()
        XCTAssertEqual(reader.panel, .scan)
        let first = try await waitForIndex(reader)
        reader.setLanguage(.spanish)
        reader.scans?.cancel()
        reader.setLanguage(.automatic)
        let cached = try await waitForIndex(reader)
        XCTAssertEqual(cached.fields, first.fields)
        reader.setLanguage(.english)
        let second = try await waitForIndex(reader)
        XCTAssertEqual(second.fingerprint, first.fingerprint)
        XCTAssertEqual(reader.scans?.language, .english)
    }

    func testReopenedSpanishSearchIgnoresAccents() async throws {
        let url = try sample()
        let bytes = try Data(contentsOf: url)
        let line = ScanLine(
            text: "Dirección de correo", confidence: 1,
            unit: CGRect(x: 0.1, y: 0.4, width: 0.4, height: 0.035))
        let page = ScanPage(
            crop: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0,
            fingerprint: Data(), lines: [line], fields: [], widgets: [])
        let pdf = try SearchablePDF(
            source: bytes, digest: Data(SHA256.hash(data: bytes)), pages: [0: page], draft: nil
        ).render()
        var snapshot = SaveSource(url: url, stamp: try SourceStamp(url), count: 1, data: bytes)
        snapshot.recognition = SearchablePDF(
            source: bytes, digest: Data(SHA256.hash(data: bytes)), pages: [0: page], draft: nil)
        var settings = SaveSettings(SaveSession(source: snapshot, format: .searchable))
        settings.protect = true
        settings.quality = .smaller
        settings.password = "Synthetic-123"
        settings.confirmation = settings.password
        let protected = try XCTUnwrap(PDFDocument(data: snapshot.render(settings)))
        XCTAssertTrue(protected.unlock(withPassword: settings.password))
        XCTAssertTrue(protected.page(at: 0)?.string?.contains(line.text) == true)
        let reader = Reader(access: FileAccess(url), document: try XCTUnwrap(PDFDocument(data: pdf)))
        defer { reader.close() }
        reader.query = "direccion"
        let deadline = ContinuousClock.now + .seconds(5)
        while reader.searching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(reader.hits.count, 1)
    }
}
