import CryptoKit
import PDFKit
import SwiftUI
import XCTest

@testable import PDFern

@MainActor
final class FormDateTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)
    var fixedDay: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
    }

    func testTodayIsAnOfferOnBothFictionalPDFs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Form", "Scan"] {
            let url = try XCTUnwrap(
                Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
            let bytes = try Data(contentsOf: url)
            let reader = Reader(access: FileAccess(url), document: try Application.load(url))
            defer { reader.close() }
            let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
            let vault = ProfileVault(file: root.appendingPathComponent("people")) { [key] _ in key }
            let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, profileVault: vault)
            reader.editor = editor
            reader.startScanning(frozen: nil)
            editor.openInspector(.setup)
            let deadline = ContinuousClock.now + .seconds(60)
            while reader.scans?.running == true && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertNil(editor.draft)
            XCTAssertEqual(editor.todayTargets.count, 1, name)
            let target = try XCTUnwrap(editor.todayTargets.first)
            XCTAssertEqual(target.bounds.minX, 404, accuracy: 2)
            XCTAssertEqual(target.bounds.minY, 84, accuracy: 2)
            try editor.useToday(target, now: fixedDay)
            let value = try XCTUnwrap(editor.draft?.answers.overlays.first?.text)
            XCTAssertEqual(value, "12/31/2026")
            XCTAssertEqual(value, FormDate.today(fixedDay, mask: target.format))
            XCTAssertTrue(editor.todayTargets.isEmpty)
            XCTAssertThrowsError(try editor.useToday(target, now: fixedDay))
            XCTAssertNil(editor.draft?.signatures)
            editor.undo()
            XCTAssertEqual(editor.todayTargets.count, 1)
            editor.undo(redo: true)
            XCTAssertTrue(editor.flush())
            let saved = try XCTUnwrap(store.restore()?.0)
            XCTAssertEqual(saved.answers.overlays.first?.text, value)
            let exported = try ExportJob(source: bytes, draft: saved, kind: .flat).render()
            XCTAssertTrue(PDFDocument(data: exported)?.string?.contains(value) == true)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testFormatsAndIntent() {
        for label in [
            "Date of birth", "Expiration date", "Arrival date", "Date", "Fecha de nacimiento",
            "Appointment date", "Start date",
        ] {
            XCTAssertFalse(FormDate.isToday(label), label)
        }
        for label in [
            "Date signed", "Today's date (MM/DD/YYYY)", "fecha de hoy", "Application date", "signatureDate",
            "Date of signing",
        ] {
            XCTAssertTrue(FormDate.isToday(label), label)
        }
        for name in ["signature", "dateOfBirth", "email", "expirationDate", "consent"] {
            let field = Editor.Field(
                id: name, page: 0, bounds: .zero, value: "", limit: 0,
                required: false, hint: nil, printed: "Date", besideSignature: true)
            XCTAssertFalse(field.requestsToday, name)
        }
        XCTAssertTrue(FormDate.isToday("Date", besideSignature: true))
        XCTAssertFalse(FormDate.isToday("Birth date", besideSignature: true))
        XCTAssertEqual(FormDate.mask("Fecha de nacimiento (dd / mm / aaaa)"), "DD/MM/YYYY")
        XCTAssertEqual(FormDate.today(fixedDay, mask: "MM/DD/YYYY"), "12/31/2026")
        XCTAssertEqual(FormDate.today(fixedDay, mask: "DD-MM-YY"), "31-12-26")
        XCTAssertEqual(FormDate.today(fixedDay, mask: "YYYY.MM.DD"), "2026.12.31")
        XCTAssertEqual(FormDate.conversions("04/05/1991", mask: "YYYY-MM-DD"), ["1991-04-05", "1991-05-04"])
        XCTAssertTrue(FormDate.conversions("2023-02-29", mask: "DD/MM/YYYY").isEmpty)
    }

    func testDatedWidgetDoesNotReplaceManualInput() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("dates.pdf")
        let pdf = PDFDocument()
        let page = PDFPage()
        pdf.insert(page, at: 0)
        for (i, name) in ["todayDate", "dateOfBirth", "expirationDate", "applicationDate"].enumerated() {
            let field = PDFAnnotation(
                bounds: CGRect(x: 30, y: 100 + 50 * i, width: 200, height: 28), forType: .widget,
                withProperties: nil)
            field.widgetFieldType = .text
            field.fieldName = name
            field.font = NSFont.systemFont(ofSize: 12)
            field.setValue(name + " (DD.MM.YYYY)", forAnnotationKey: .widgetTextLabelUI)
            if name == "applicationDate" { field.widgetStringValue = "22.03.2026" }
            page.addAnnotation(field)
        }
        try XCTUnwrap(pdf.dataRepresentation()).write(to: url)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store)
        editor.toggle()
        XCTAssertEqual(editor.todayTargets.map(\.id), ["todayDate"])
        let target = try XCTUnwrap(editor.todayTargets.first)
        try editor.useToday(target, now: fixedDay)
        XCTAssertEqual(editor.draft?.answers.fields, ["todayDate": "31.12.2026"])
        editor.select(.field("todayDate"))
        editor.update("03.04.2001")
        editor.finish()
        XCTAssertThrowsError(try editor.useToday(target, now: fixedDay))
        XCTAssertEqual(editor.draft?.answers.fields["todayDate"], "03.04.2001")
        XCTAssertTrue(editor.flush())
    }

    func testSavedReviewKeepsAutofillVisible() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-Form", withExtension: "pdf"))
        let vault = ProfileVault(file: root.appendingPathComponent("people")) { [key] _ in key }
        let profile = try vault.save(Profile(name: "Example", notes: "Born 04/05/1991"), creating: true)
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        let first = Reader(access: FileAccess(url), document: try Application.load(url))
        let initial = try Editor.preparedFixture(url: url, view: first.view, store: store, profileVault: vault)
        try initial.propose(profile: profile, referenceIDs: [])
        XCTAssertTrue(initial.flush())
        first.close()
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        reader.editor = try Editor.preparedFixture(
            url: url, view: reader.view, store: store, restored: store.restore(), profileVault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let dob = try XCTUnwrap(editor.review?.items.first { $0.id == "dateOfBirth" })
        XCTAssertEqual(Set(dob.candidates.map(\.value)), ["04/05/1991", "05/04/1991"])
        XCTAssertNil(editor.proposal("dateOfBirth"))
        guard checkVisibleLabels else { print("Skipped Autofill UI OCR"); return }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let workspace = ReadingWindow(reader)
        window.toolbarStyle = .expanded
        window.toolbar = ReaderToolbar(workspace: workspace, autosave: false)
        let host = NSHostingView(
            rootView: DropZone(open: { _ in }) {
                ReaderScreen(reader: reader, workspace: workspace)
                    .background(Color(nsColor: .windowBackgroundColor))
            })
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            for width: CGFloat in [1040, 660] {
                window.setContentSize(NSSize(width: width, height: 720))
                try await Task.sleep(for: .milliseconds(150))
                // The native toolbar lives in the window frame, above the SwiftUI content.
                var frame: NSView = host
                while let parent = frame.superview { frame = parent }
                let toolbar = CGRect(
                    x: 0, y: frame.isFlipped ? 0 : frame.bounds.height - 140, width: width, height: 140)
                let labels = try await visibleText(in: frame, rect: toolbar)
                let context = "Buttons at \(width) in \(appearance.rawValue) · \(labels)"
                XCTAssertTrue(labels.contains("Autofill"), context)
                XCTAssertTrue(labels.contains("Review"), context)
                XCTAssertTrue(labels.contains("Save PDF Copy"), context)
            }
        }
    }
}
