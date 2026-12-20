import CryptoKit
import PDFKit
import SwiftUI
import Vision
import XCTest

@testable import PDFern

@MainActor
final class RedactionTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)
    func sample(_ name: String = "Form") throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
    }

    func testRejectsAlteredImagesMasksTransformsAndHistory() throws {
        for name in ["Form", "Scan"] {
            let url = try sample(name)
            let bytes = try Data(contentsOf: url)
            var draft = Draft(stamp: try SourceStamp(url), source: bytes)
            let region = RedactionRegion(page: 0, bounds: CGRect(x: 35.75, y: 550.5, width: 200, height: 45))
            draft.answers.redactions = [region]
            let copy = try RedactedPDF.build(source: bytes, draft: draft, version: UUID())
            XCTAssertEqual(copy.proofs.count, 1)
            let page = try XCTUnwrap(PDFDocument(data: copy.bytes)?.page(at: 0))
            XCTAssertTrue(page.annotations.isEmpty)
            func verify(_ data: Data, _ regions: [RedactionRegion] = [region]) throws {
                try RasterVerifier.check(
                    RedactedPDF(bytes: data, proofs: copy.proofs, regions: regions, version: copy.version))
            }
            XCTAssertThrowsError(
                try verify(copy.bytes + Data("\n1 0 obj\n<< /Secret (data) >>\nendobj\n%%EOF".utf8)))
            XCTAssertThrowsError(
                try verify(
                    copy.bytes, [RedactionRegion(page: 0, bounds: CGRect(x: 5, y: 5, width: 10, height: 10))]))
            for token in ["cm /I Do", "/DeviceRGB", "/FlateDecode", "/XObject", "xref\n", "/Root", "endstream"]
            {
                var altered = copy.bytes
                let range = try XCTUnwrap(altered.range(of: Data(token.utf8)))
                altered[range.lowerBound] ^= 1
                XCTAssertThrowsError(try verify(altered), token)
            }
            var changed = copy.bytes
            changed[changed.count / 2] ^= 1
            XCTAssertThrowsError(try verify(changed))
            draft.answers.redactions = [RedactionRegion(page: 1, bounds: region.bounds)]
            XCTAssertThrowsError(try RedactedPDF.build(source: bytes, draft: draft, version: UUID()))
            draft.answers.redactions = [
                RedactionRegion(page: 0, bounds: CGRect(x: -1, y: 0, width: 20, height: 30))
            ]
            XCTAssertThrowsError(try RedactedPDF.build(source: bytes, draft: draft, version: UUID()))
        }
    }

    func testEncryptedLegacyDraftSelectionAndOutputGuards() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try sample()
        let input = try Data(contentsOf: url)
        let store = DraftStore(url: url, root: root) { [key] _ in key }
        var old = Draft(stamp: try SourceStamp(url), source: input)
        old.undo = [Answers()]
        old.answers.fields["dateOfBirth"] = "04/05/1991"
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("redactions"))
        try store.flush(old, source: input)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, restored: store.restore())
        reader.editor = editor
        XCTAssertFalse(editor.hasRedactions)
        XCTAssertEqual(editor.draft?.answers, old.answers)
        editor.openInspector(.redact)
        reader.view.currentSelection = reader.document.findString("Annual", withOptions: []).first
        editor.redactSelection()
        XCTAssertEqual(editor.regions.count, 1)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        let bounds = try XCTUnwrap(editor.regions.first?.bounds)
        func hasGuide() -> Bool {
            page.annotations.contains { $0.type == "Square" && !$0.shouldPrint && $0.bounds == bounds }
        }
        XCTAssertTrue(hasGuide())
        XCTAssertTrue(reader.view.blockOutput?() == true)
        XCTAssertFalse(reader.canSaveAs)
        reader.saveAs(.png)
        XCTAssertNil(reader.saveSession)
        editor.saveWorkingCopy()
        XCTAssertTrue(try store.restore()?.0.answers.hasRedactions == true)
        reader.ask()
        XCTAssertNil(reader.panel)
        XCTAssertThrowsError(try editor.pageSource())
        let draft = try XCTUnwrap(editor.draft)
        let staged = try DraftStore.encodeState(draft)
        XCTAssertThrowsError(try JSONDecoder().decode(Draft.self, from: staged))
        for kind in ExportKind.allCases {
            XCTAssertThrowsError(try ExportJob(source: input, draft: draft, kind: kind).render())
        }
        let copy = try await editor.prepareRedaction()
        var approval = RedactionApproval()
        XCTAssertFalse(editor.approvedCopy(copy, approval: approval))
        let pixels = await ReviewRenderer().render(copy, page: 0)
        XCTAssertEqual(pixels?.width, copy.proofs[0].width)
        XCTAssertEqual(pixels?.height, copy.proofs[0].height)
        approval.set(true, page: 0, for: copy)
        XCTAssertTrue(editor.approvedCopy(copy, approval: approval))
        let other = try await editor.prepareRedaction()
        XCTAssertFalse(editor.approvedCopy(other, approval: approval))
        editor.undo()
        XCTAssertFalse(editor.approvedCopy(copy, approval: approval))
        XCTAssertFalse(editor.hasRedactions)
        XCTAssertFalse(hasGuide())
        editor.undo(redo: true)
        XCTAssertTrue(hasGuide())
        XCTAssertFalse(editor.approvedCopy(copy, approval: approval))
        editor.drawingRegion = true
        let start = CGPoint(x: 240, y: 88)
        XCTAssertTrue(editor.click(page: page, at: start))
        editor.dragField(page: page, from: start, to: CGPoint(x: 120, y: 63), end: true)
        XCTAssertEqual(editor.regions.last?.bounds, CGRect(x: 120, y: 63, width: 120, height: 25))
        XCTAssertTrue(editor.flush())
        let restored = try XCTUnwrap(store.restore())
        XCTAssertEqual(restored.0.answers.redactions, editor.regions)
        XCTAssertEqual(restored.0.answers.fields, old.answers.fields)
        XCTAssertEqual(try Data(contentsOf: url), input)
        editor.replaceRegions([])
        XCTAssertFalse(editor.hasRedactions)
        XCTAssertTrue(editor.flush())
        let afterClear = try XCTUnwrap(store.restore())
        XCTAssertFalse(afterClear.0.answers.hasRedactions)
        XCTAssertTrue(afterClear.0.undo.last?.hasRedactions == true)
    }

    func testAllPagesRequiredAndStagingMustMatch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("source.pdf")
        let doc = PDFDocument()
        for index in 0..<2 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 150, height: 150), for: .mediaBox)
            doc.insert(page, at: index)
        }
        let bytes = try XCTUnwrap(doc.dataRepresentation())
        try bytes.write(to: url)
        var draft = Draft(stamp: try SourceStamp(url), source: bytes)
        draft.answers.redactions = [
            RedactionRegion(page: 0, bounds: CGRect(x: 20, y: 20, width: 40, height: 30))
        ]
        let copy = try RedactedPDF.build(source: bytes, draft: draft, version: UUID())
        var approval = RedactionApproval()
        approval.set(true, page: 0, for: copy)
        approval.set(true, page: 2, for: copy)
        XCTAssertFalse(approval.covers(copy))
        approval.set(true, page: 1, for: copy)
        XCTAssertTrue(approval.covers(copy))
        approval.set(false, page: 0, for: copy)
        XCTAssertFalse(approval.covers(copy))

        let staged = root.appendingPathComponent("staged.pdf")
        try copy.bytes.write(to: staged)
        try PDFDestinationWriter.verify(staged, against: copy.bytes)
        for tampered in [copy.bytes.dropLast(), copy.bytes + Data([1]), Data([1]) + copy.bytes.dropFirst()] {
            try tampered.write(to: staged)
            XCTAssertThrowsError(try PDFDestinationWriter.verify(staged, against: copy.bytes))
        }
    }

    func testFractionalEdgeAndMalformedGeometry() {
        let crop = CGRect(x: -10.25, y: 2.1, width: 595.2756, height: 841.8898)
        let bounds = CGRect(x: crop.maxX - 12, y: crop.maxY - 20, width: 12.00000000001, height: 20)
        XCTAssertNotNil(RedactionRegion(page: 0, bounds: bounds).clipped(to: crop))
        for width: CGFloat in [-10, 0, .nan, .infinity, 600] {
            let item = RedactionRegion(page: 0, bounds: CGRect(x: 20, y: 30, width: width, height: 10))
            XCTAssertNil(item.clipped(to: crop))
        }
    }

    func testSearchOCRAcrossLinesAndFormData() throws {
        let bytes = try Data(contentsOf: sample())
        let scan = ScanPage(
            crop: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0, fingerprint: Data(),
            lines: [
                ScanLine(
                    text: "José Direccio\u{0301}n person", confidence: 0.4,
                    unit: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.05)
                ),
                ScanLine(text: "1234", confidence: 0.9, unit: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.05)),
            ], fields: [], widgets: [])
        var answers = Answers()
        answers.fields["dateOfBirth"] = "04/05/1991"
        let search = RedactionSearch(source: bytes, answers: answers, scans: [0: scan])
        XCTAssertEqual(try search.hits(query: "Person 1234").first?.regions.count, 2)
        let match = try XCTUnwrap(search.hits(query: "Jose Direccion").first)
        XCTAssertEqual(match.text, "José Dirección")
        XCTAssertTrue(match.kind.contains("Uncertain"))
        XCTAssertEqual(try search.hits(query: "1991").first?.kind, "Form field")
        XCTAssertFalse(try search.hits(query: "Annual").isEmpty)
        XCTAssertTrue(try search.hits(query: " ").isEmpty)
    }
}

extension RedactionTests {
    func testHostedKeyboardPlacementAndReadableControls() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try sample()
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        let editor = try Editor.preparedFixture(
            url: url, view: reader.view, store: DraftStore(url: url, root: root) { [key] _ in key })
        reader.editor = editor
        editor.openInspector(.redact)
        editor.replaceRegions([RedactionRegion(page: 0, bounds: CGRect(x: 100, y: 100, width: 50, height: 12))])
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 330, height: 750), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AssistantPanel(editor: editor, saveAs: { reader.saveAs() }))
        window.contentView = host
        defer {
            window.close()
            reader.close()
        }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(160))
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero,
                modifierFlags: [.command], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(editor.regions.count, 2)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(bitmap.cgImage), options: [:]).perform([request])
        let list = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
            separator: " ")
        for expected in [
            "Mark Selected Text", "Add Box at Page Center", "Preview All Pages", "Width", "Height",
        ] {
            XCTAssertTrue(list.localizedCaseInsensitiveContains(expected), "Missing \(expected) in \(list)")
        }
        XCTAssertTrue(editor.flush())
    }
}

extension RedactionTests {
    func testDeviceSuggestionsOnlyReturnSuppliedRegions() async throws {
        guard #available(macOS 26, *), AutofillRequest.deviceAvailable else {
            throw XCTSkip("No Apple model on this Mac")
        }
        let line = RedactionHit(
            kind: "PDF text", text: "Email: maya.chen@example.org",
            regions: [
                RedactionRegion(page: 0, bounds: CGRect(x: 12, y: 22, width: 120, height: 18))
            ], page: 0)
        let suggestions = try await LocalRedactions.suggest([line])
        XCTAssertEqual(suggestions.map(\.id), [line.id])
        XCTAssertEqual(suggestions.first?.regions, line.regions)
    }
}
