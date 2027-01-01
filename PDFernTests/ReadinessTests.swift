import CoreText
import CryptoKit
import PDFKit
import SwiftUI
import Vision
import XCTest

@testable import PDFern

// xcodebuild forwards TEST_RUNNER_ variables to the test host without the prefix.
let checkVisibleLabels = ProcessInfo.processInfo.environment["PDFERN_SKIP_UI_OCR"] != "1"

@MainActor
func visibleText(in view: NSView, rect: CGRect) async throws -> String {
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
    view.cacheDisplay(in: rect, to: bitmap)
    let image = try XCTUnwrap(bitmap.cgImage)
    return try await Task.detached {
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }.value
}

@MainActor
final class ReadinessTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)

    func testDateFormatsAndSplitNames() {
        XCTAssertNil(FormDate.mask("Form D AA"))
        XCTAssertEqual(FormDate.conversions("1991-Sep-18", mask: "DD/MM/YYYY"), ["18/09/1991"])
        XCTAssertEqual(FormDate.conversions("1991-Mar-18", mask: "DD-MMMM-AAAA"), ["18-marzo-1991"])
        XCTAssertEqual(
            LocalFacts.extract("Born: 18-Sep-1991", source: "Notes")[.birth]?.first?.value, "18-Sep-1991")
        XCTAssertNil(
            LocalFacts.collect(Profile(name: "Work Account"), references: [], session: [], note: "")[.given])
        XCTAssertEqual(FormDate.mask("Date of birth (DD-MMM-YYYY)"), "DD-MMM-YYYY")
        XCTAssertEqual(FormDate.conversions("18th September 1991", mask: "DD-MMM-YYYY"), ["18-Sep-1991"])
        XCTAssertEqual(FormDate.conversions("18 sept. 1991", mask: "YYYY-MM-DD"), ["1991-09-18"])
        XCTAssertEqual(FormDate.mask("DOB (D   M   YYYY)"), "D M YYYY")
        XCTAssertTrue(FormDate.conversions("2023-02-29", mask: "DD/MM/YYYY").isEmpty)
        let facts = LocalFacts.collect(
            Profile(name: "Home", notes: "Full name: Elena Vega\nState and ZIP: OR 97205"), references: [],
            session: [], note: "")
        XCTAssertEqual(facts[.given]?.first?.value, "Elena")
        XCTAssertEqual(facts[.family]?.first?.value, "Vega")
        XCTAssertEqual(facts[.postal]?.first?.value, "97205")
        XCTAssertEqual(facts[.state]?.first?.value, "OR")
        XCTAssertTrue(facts[.given]?.first?.uncertain == true)
        XCTAssertNil(LocalFacts.extract("First name: Elena\nLast name: Vega", source: "Notes")[.name])
        XCTAssertEqual(BlankField.Role.inferred(from: "DOB (DD/MM/YYYY)"), .birth)
        XCTAssertEqual(BlankField.Role.inferred(from: "1. Given name *"), .given)
        XCTAssertEqual(BlankField.Role.inferred(from: "Correo electrónico:"), .email)
    }

    // Synthetic business form with opaque field IDs, side labels and a prefilled field.
    func testPrintedLabelsAndManualOverrides() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("fields.pdf")
        var media = CGRect(x: 0, y: 0, width: 500, height: 640)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &media, nil))
        ctx.beginPDFPage(nil)
        let labels = [
            "First name", "Last name", "Fecha de nacimiento (DD.MM.AAAA)", "Email address", "PIN", "City",
        ]
        for (i, label) in labels.enumerated() {
            ctx.textPosition = CGPoint(x: 20, y: 510 - i * 64)
            CTLineDraw(
                CTLineCreateWithAttributedString(
                    NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 11)])), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        let pdf = try Application.load(url)
        let page = try XCTUnwrap(pdf.page(at: 0))
        for i in labels.indices {
            let field = PDFAnnotation(
                bounds: CGRect(x: 222, y: 502 - i * 64, width: 220, height: 24), forType: .widget,
                withProperties: nil)
            field.widgetFieldType = .text
            field.fieldName = i == 2 ? "f1_01" : "Text\(i)"
            field.font = NSFont.systemFont(ofSize: 12)
            if i == 5 { field.widgetStringValue = "Madrid" }
            page.addAnnotation(field)
        }
        try XCTUnwrap(pdf.dataRepresentation()).write(to: url, options: .atomic)
        let vault = ProfileVault(file: root.appendingPathComponent("people")) { [key] _ in key }
        let profile = try vault.save(
            Profile(name: "Applicant", notes: "Full name: Elena Vega\nBorn 1991-04-18\nelena@example.org"),
            creating: true)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, profileVault: vault)
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        XCTAssertEqual(plan.review.items.compactMap(\.attribute), [.given, .family, .birth, .email])
        XCTAssertEqual(editor.detectedFieldCount, 4)
        XCTAssertEqual(plan.review.items.count, 4)
        XCTAssertFalse(plan.request.prompt(including: plan.request.allIDs).contains("PIN"))
        XCTAssertEqual(
            plan.review.items.map { $0.candidates.first?.value },
            ["Elena", "Vega", "18.04.1991", "elena@example.org"])
        XCTAssertTrue(plan.review.ready.isEmpty)
        try editor.applyAutofill(plan, matches: [], included: [], engine: nil)
        try editor.resolve("f1_01", .manual("18 de abril de 1991"))
        XCTAssertEqual(editor.draft?.answers.fields["f1_01"], "18.04.1991")
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertEqual(editor.draft?.answers.fields["f1_01"], "18.04.1991")
        XCTAssertTrue(editor.flush())
    }
}

extension ReadinessTests {
    private func setupReader() throws -> (Reader, Editor, Profile) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-Form", withExtension: "pdf"))
        let vault = ProfileVault(file: root.appendingPathComponent("people")) { [key] _ in key }
        let profile = try vault.save(
            Profile(name: "Elena Vega", notes: "Email: elena@example.org\nBorn 1991-04-18"), creating: true)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        let editor = try Editor.preparedFixture(
            url: url, view: reader.view,
            store: DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key },
            profileVault: vault)
        reader.editor = editor
        reader.startScanning(frozen: nil)
        editor.openInspector(.setup)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return (reader, editor, profile)
    }

    func testEarlySuggestionsRespectSnapshotAndScanReset() throws {
        let (reader, editor, profile) = try setupReader()
        defer { reader.close() }
        XCTAssertEqual(editor.detectedFieldCount, 8)
        XCTAssertTrue(editor.canStartMatching)
        let old = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        reader.setLanguage(.spanish)
        XCTAssertThrowsError(try editor.validateAutofill(old))
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertTrue(editor.review?.engine?.contains("partial scan") == true)
        XCTAssertFalse(editor.canStartMatching)
        XCTAssertEqual(editor.review?.items.count, 8)
        XCTAssertThrowsError(try editor.propose(profile: profile, referenceIDs: []))
        XCTAssertTrue(editor.flush())
    }

    func testCompactPanelRestoresDocumentSpaceWithoutClosingTheTool() async throws {
        let (reader, editor, _) = try setupReader()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 430),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        editor.autofillSetup.oneOffNote = "Only this session"
        try await Task.sleep(for: .milliseconds(150))
        let original = reader.view.frame.width
        reader.panelCollapsed = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThan(reader.view.frame.width, original + 290)
        XCTAssertEqual(editor.inspector, .setup)
        window.setContentSize(NSSize(width: 960, height: 640))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(reader.panelCollapsed)
        XCTAssertEqual(editor.autofillSetup.oneOffNote, "Only this session")
        let inspectorWidth = reader.view.frame.width
        reader.ask()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reader.panel, .ask)
        XCTAssertEqual(reader.view.frame.width, inspectorWidth, accuracy: 1)
        reader.showSearch()
        reader.panelCollapsed = true
        reader.showSearch()
        XCTAssertFalse(reader.panelCollapsed)
    }

    func testHostedReviewKeyboardAndFieldTools() async throws {
        let (reader, editor, profile) = try setupReader()
        defer { reader.close() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        let deadline = ContinuousClock.now + .seconds(40)
        while reader.scans?.running == true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(reader.scans?.ready == true)
        try editor.propose(profile: profile, referenceIDs: [])
        // Let SwiftUI install the Review keyboard shortcuts.
        try await Task.sleep(for: .milliseconds(240))
        let order = try XCTUnwrap(editor.review?.exceptions.map(\.id))
        XCTAssertGreaterThan(order.count, 1)
        XCTAssertEqual(editor.selectedReviewID, order[0])
        let arrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .control, .function, .numericPad],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: arrow,
                charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 125))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(editor.selectedReviewID, order[1])
        try editor.resolve(order[1], .skip)
        XCTAssertEqual(editor.selectedReviewID, order.count > 2 ? order[2] : order[0])
        let next = editor.selectedReviewID
        let selected = try XCTUnwrap(editor.review?.items.first { $0.id == next })
        XCTAssertEqual(selected.state, .missing)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue((window.firstResponder as? NSTextView)?.isFieldEditor == true)
        editor.stepReview(-1)
        editor.stepReview(1)
        XCTAssertEqual(editor.selectedReviewID, next)
        reader.view.cancelOperation(nil)
        XCTAssertNil(editor.selectedReviewID)
        XCTAssertEqual(editor.inspector, .review)
        reader.view.cancelOperation(nil)
        XCTAssertNil(editor.inspector)
        editor.openInspector(.setup)
        editor.autofillSetup.oneOffNote = "This form only"
        reader.adjustFields()
        XCTAssertTrue(reader.returnToAutofill)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(reader.panel, .scan)
        XCTAssertTrue(editor.showing)
        XCTAssertFalse(reader.requestedFieldTools)
        reader.backToAutofill()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(reader.panel)
        XCTAssertFalse(reader.returnToAutofill)
        XCTAssertFalse(editor.showing)
        XCTAssertEqual(editor.inspector, .setup)
        XCTAssertEqual(editor.autofillSetup.selectedProfileID, profile.id)
        XCTAssertEqual(editor.autofillSetup.oneOffNote, "This form only")
        XCTAssertTrue(editor.flush())
    }

    func testContextualCorroborationCannotEnableBatchAcceptance() {
        let profile = Profile(name: "Example", notes: "City: Portland\nPrevious city: Portland")
        let evidence = Evidence(
            value: "Portland", source: "Profile", excerpt: "City: Portland", uncertain: false, temporary: false)
        var items = [
            ReviewItem(
                id: "city", label: "City", attribute: .city, page: 0, bounds: .zero, overlay: nil,
                required: false, candidates: [evidence])
        ]
        let request = AutofillRequest(items: items, profile: profile, referenceIDs: [], session: [], note: "")
        request.merge(
            [FieldMatch(field: 1, source: 2, value: "Portland")], into: &items, including: request.allIDs,
            engine: "Fixture")
        XCTAssertNil(items[0].previewValue)
        XCTAssertEqual(items[0].state, .conflict)
    }

    func testDerivedTemporaryEvidenceAndInvalidAIDates() {
        let profile = Profile(name: "Example", notes: "")
        let derived = LocalFacts.collect(profile, references: [], session: [], note: "Full name: Elena Vega")
        XCTAssertTrue(derived[.family]?.first?.temporary == true)
        XCTAssertTrue(derived[.given]?.first?.uncertain == true)
        let item = ReviewItem(
            id: "dob", label: "Birth date", attribute: .birth, page: 0, bounds: .zero, overlay: nil,
            required: false)
        XCTAssertNil(item.verifiedValue("2023-02-29"))
        XCTAssertNil(item.verifiedValue("123-456-7890"))
        XCTAssertEqual(item.verifiedValue("29/02/2024"), "29/02/2024")
    }
}
