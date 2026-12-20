import CryptoKit
import PDFKit
import XCTest

@testable import PDFern

@MainActor
final class ToolTests: XCTestCase {
    func sample(_ name: String = "Form") throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
    }

    func testAssemblyAndIndependentWidgets() throws {
        var book = PageBook()
        let input = try Data(contentsOf: sample())
        try book.append(input, name: "form")
        try book.append(Data(contentsOf: sample("Scan")), name: "scan")
        try book.change { pages in
            var copy = pages[0]
            copy.id = UUID()
            copy.rotation = 90
            copy.inset = 10
            copy.bookmark = "Duplicate"
            pages.append(copy)
        }
        let bytes = try book.render(indices: IndexSet(0..<3), quality: .original, password: "")
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(pdf.pageCount, 3)
        XCTAssertEqual(pdf.page(at: 2)?.rotation, 90)
        XCTAssertEqual(pdf.page(at: 2)?.bounds(for: .cropBox).width, 592)
        XCTAssertEqual(pdf.outlineRoot?.child(at: 0)?.label, "Duplicate")
        let fields = Form.widgets(pdf)
        XCTAssertEqual(fields.count, 16)
        XCTAssertEqual(Set(fields.compactMap(\.fieldName)).count, 16)
        XCTAssertThrowsError(try book.change { $0.removeAll() })
        try book.transfer(IndexSet(integer: 1), move: true)
        XCTAssertEqual(book.other.count, 1)
        XCTAssertEqual(book.pages.count, 2)
        book.step(back: true)
        XCTAssertEqual(book.pages.count, 3)
        try book.insertBlank(after: 0)
        XCTAssertEqual(book.pages.count, 4)
        let blank = try book.render(indices: IndexSet(integer: 1), quality: .original, password: "")
        let empty = try XCTUnwrap(PDFDocument(data: blank))
        XCTAssertEqual(empty.pageCount, 1)
        XCTAssertEqual(empty.page(at: 0)?.numberOfCharacters, 0)
        XCTAssertEqual(try Data(contentsOf: sample()), input)
    }

    func testCompressionAndPasswords() throws {
        var book = PageBook()
        let data = try Data(contentsOf: sample("Scan"))
        try book.append(data, name: "scan")
        let one = IndexSet(integer: 0)
        let compressed = try book.render(indices: one, quality: .smaller, password: "")
        XCTAssertLessThan(compressed.count, data.count)
        let bytes = try book.render(indices: one, quality: .balanced, password: "Synthetic-123")
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(pdf.isLocked)
        XCTAssertFalse(pdf.unlock(withPassword: "wrong"))
        XCTAssertTrue(pdf.unlock(withPassword: "Synthetic-123"))
        XCTAssertThrowsError(try book.render(indices: one, quality: .original, password: "short"))
        XCTAssertThrowsError(try book.append(bytes, name: "encrypted"))
        XCTAssertThrowsError(try PageBook.range("2-1", count: 2))
        XCTAssertEqual(try PageBook.range("1, 3-4", count: 4), IndexSet([0, 2, 3]))
        for quality: Double? in [nil, 0.8] {
            let image = try PageBook.raster(compressed, page: 0, dpi: 144, jpeg: quality)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: image))
            XCTAssertEqual(rep.pixelsWide, 1224)
            XCTAssertEqual(rep.pixelsHigh, 1584)
        }
    }

    func testMarkupDraftAndExport() throws {
        let url = try sample()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let store = DraftStore(url: url, root: root) { _ in key }
        let doc = try Application.load(url)
        let reader = Reader(access: FileAccess(url), document: doc)
        defer { reader.close() }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store)
        editor.openInspector(.markup)
        let page = try XCTUnwrap(doc.page(at: 0))
        for tool in PageMark.Tool.allCases where tool != .select {
            editor.markTool = tool
            editor.markText = "Check here"
            if tool.usesSelection {
                reader.view.currentSelection = doc.findString("Annual", withOptions: []).first
                editor.markSelection()
            } else {
                let start = CGPoint(x: 45, y: 110)
                XCTAssertTrue(editor.click(page: page, at: start))
                if !tool.needsText {
                    editor.dragField(page: page, from: start, to: CGPoint(x: 120, y: 140), end: true)
                }
            }
        }
        XCTAssertEqual(editor.marks.count, 10)
        let first = try XCTUnwrap(editor.marks.first)
        editor.deleteMark(first.id)
        XCTAssertEqual(editor.marks.count, 9)
        editor.undo()
        XCTAssertTrue(editor.flush())
        let draft = try XCTUnwrap(store.restore()?.0)
        XCTAssertEqual(draft.answers.marks?.count, 10)
        for kind in ExportKind.allCases {
            let bytes = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: kind).render()
            let pdf = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertEqual(pdf.page(at: 0)?.annotations.count, kind == .editable ? 18 : 0)
        }
    }

    func testSplitOutputsAndReorderingKeepIdentity() throws {
        var book = PageBook()
        try book.append(Data(contentsOf: sample("Scan")), name: "A")
        let original = try XCTUnwrap(book.pages.first)
        try book.append(Data(contentsOf: sample()), name: "B")
        try book.change { $0.swapAt(0, 1) }
        XCTAssertEqual(book.pages[1].id, original.id)
        try book.transfer(IndexSet(integer: 1), move: false)
        XCTAssertNotEqual(book.other[0].id, original.id)
        try book.transfer(IndexSet(integer: 0), move: true)
        XCTAssertEqual(book.pages.first?.id, original.id)
        book.side = 1
        let result = try book.render(indices: IndexSet(0..<2), quality: .original, password: "")
        let pdf = try XCTUnwrap(PDFDocument(data: result))
        XCTAssertEqual(pdf.pageCount, 2)
        XCTAssertEqual(Form.widgets(pdf).count, 8)
        XCTAssertThrowsError(try book.transfer(IndexSet(0..<2), move: true))
    }

    func testMarkupRevokesSignatureAndOrganizerBlocksAppliedMark() throws {
        let url = try sample("Scan")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let store = DraftStore(url: url, root: root) { _ in key }
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store)
        editor.openInspector(.sign)
        editor.previewMark(
            VisualSignature(
                art: try .typed("Example"), page: 0, bounds: CGRect(x: 45, y: 85, width: 144, height: 36)))
        try editor.approveMark()
        XCTAssertThrowsError(try editor.pageSource())
        reader.editor = editor
        reader.saveAs(.png)
        let session = try XCTUnwrap(reader.saveSession)
        let settings = SaveSettings(session)
        let signed = try XCTUnwrap(PDFDocument(data: session.source.render(settings)))
        XCTAssertTrue(signed.page(at: 0)?.annotations.contains { $0.type == "Ink" } == true)
        reader.saveSession = nil
        editor.openInspector(.markup)
        editor.replaceMark(
            PageMark(page: 0, tool: .oval, bounds: CGRect(x: 70, y: 110, width: 140, height: 50), ink: .blue))
        XCTAssertNil(editor.draft?.signatures)
        editor.undo()
        XCTAssertNil(editor.draft?.signatures)
        XCTAssertTrue(editor.flush())
    }

    private func fixturePDF(_ objects: [String]) -> Data {
        var pdf = "%PDF-1.6\n"
        var xref = "xref\n0 \(objects.count+1)\n0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            xref += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(index+1) 0 obj\n\(object)\nendobj\n"
        }
        let offset = pdf.utf8.count
        pdf += xref + "trailer\n<< /Size \(objects.count+1) /Root 1 0 R >>\nstartxref\n\(offset)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    func testSaveVerificationAllowsOnlySubPointRounding() throws {
        func document(width: String = "595.2756", inset: String = "12.1234", rotation: Int = 0) throws
            -> PDFDocument
        {
            let bytes = fixturePDF([
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
                "<< /Type /Page /Parent 2 0 R /Resources << >> /Rotate \(rotation) "
                    + "/MediaBox [0 0 \(width) 841.8898] /CropBox [\(inset) 10 580 820] >>",
            ])
            return try XCTUnwrap(PDFDocument(data: bytes))
        }
        let url = try sample()
        let source = SaveSource(url: url, stamp: try SourceStamp(url), count: 1)
        let original = try document()
        let rounded = try document(width: "595.2758", inset: "12.1236")
        for box in [PDFDisplayBox.mediaBox, .cropBox] {
            XCTAssertNotEqual(original.page(at: 0)?.bounds(for: box), rounded.page(at: 0)?.bounds(for: box))
        }
        XCTAssertNoThrow(try source.verify(original, rounded))
        XCTAssertThrowsError(try source.verify(original, document(width: "595.2776")))
        XCTAssertThrowsError(try source.verify(original, document(inset: "12.1254")))
        XCTAssertThrowsError(try source.verify(original, document(rotation: 90)))
    }

    func testProtectedSaveRejectsCertificationAndInvisibleSignatureFields() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        for entry in ["/Perms << /DocMDP 4 0 R >>", "/AcroForm << /Fields [4 0 R] >>"] {
            let input = fixturePDF([
                "<< /Type /Catalog /Pages 2 0 R \(entry) >>",
                "<< /Type /Pages /Count 1 /Kids [3 0 R] /MediaBox [0 0 612 792] >>",
                "<< /Type /Page /Parent 2 0 R /Resources << >> >>",
                "<< /FT /Sig /T (Invisible) >>",
            ])
            let (protected, _) = try PageBook.prepare(input, count: 1, quality: .original, password: "Source-123")
            try protected.write(to: url)
            let source = SaveSource(url: url, stamp: try SourceStamp(url), count: 1)
            var settings = SaveSettings(SaveSession(source: source, format: .editable))
            settings.current = "Source-123"
            settings.protect = false
            XCTAssertThrowsError(try source.render(settings)) { error in
                guard case CopyError.protected = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testReorderedLinkedWidgetsAndFractionalCrop() throws {
        // Both page widgets refer to one logical AcroForm field.
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] /NeedAppearances true >> >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] /MediaBox [0 0 595.2756 841.8898] >>",
            "<< /Type /Page /Parent 2 0 R /Resources << >> /Annots [6 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /Resources << >> /Annots [7 0 R] >>",
            "<< /FT /Tx /T (shared) /V (Example) /Kids [6 0 R 7 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /P 3 0 R /F 4 /Rect [20 50 200 75] >>",
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /P 4 0 R /F 4 /Rect [20 70 200 95] >>",
        ]
        var book = PageBook()
        try book.append(fixturePDF(objects), name: "Shared")
        try book.change { pages in
            pages.swapAt(0, 1)
            pages[0].inset = 2
        }
        let bytes = try book.render(indices: IndexSet([0, 1]), quality: .original, password: "")
        let reopened = try XCTUnwrap(PDFDocument(data: bytes))
        let widgets = Form.widgets(reopened)
        XCTAssertEqual(widgets.count, 2)
        XCTAssertEqual(Set(widgets.compactMap(\.fieldName)), ["shared"])
        XCTAssertThrowsError(try book.render(indices: IndexSet(integer: 0), quality: .original, password: ""))
    }
}
