import CoreText
import CryptoKit
import PDFKit
import SwiftUI
import XCTest

@testable import PDFern

@MainActor
final class ProfileTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)
    let notes =
        "I’m Maya Chen, born 03/18/1991. My email is maya@example.org and my phone number is (503) 555-0142.\nI live at 42 Cedar Lane, Portland, OR 97205."
    let old = ReferenceFile(
        name: "Previous pass.pdf", pages: [.init(text: "Street address: 18 Alder Road", recognized: false)])

    func fixture(_ name: String = "Form") throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
    }

    func makeVault() -> ProfileVault {
        ProfileVault(file: root.appendingPathComponent("people")) { [key] _ in key }
    }

    func open(_ url: URL, vault: ProfileVault) throws -> Reader {
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        reader.editor = try Editor(
            url: url, view: reader.view, store: store, restored: store.restore(), profileVault: vault)
        return reader
    }

    func mark() throws -> VisualSignature {
        VisualSignature(
            art: try .typed("Maya Chen"), page: 0, bounds: CGRect(x: 45, y: 85, width: 144, height: 36))
    }

    func testAutofillSetupRetainsOnlySessionSelectionsUntilDiscard() throws {
        let url = try fixture()
        let vault = makeVault()
        let removed = ReferenceFile(name: "Removed", pages: old.pages)
        let added = ReferenceFile(name: "Added", pages: old.pages)
        var person = try vault.save(Profile(name: "Maya", references: [old, removed]), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.openAutofill()
        XCTAssertEqual(editor.inspector, .setup)
        XCTAssertNil(editor.review)
        XCTAssertEqual(editor.autofillSetup.selectedProfileID, person.id)
        XCTAssertEqual(editor.autofillSetup.selectedReferenceIDs, [old.id, removed.id])
        editor.autofillSetup.selectedReferenceIDs.remove(old.id)
        editor.autofillSetup.sessionFiles = [
            ReferenceFile(name: "Temporary.pdf", pages: [.init(text: "City: Riverton", recognized: false)])
        ]
        editor.autofillSetup.oneOffNote = "My plate is XYZ 987."
        editor.closeInspector()
        person.references = [old, added]
        person = try vault.save(person)
        editor.openAutofill()
        XCTAssertEqual(editor.autofillSetup.selectedReferenceIDs, [added.id])
        XCTAssertEqual(editor.autofillSetup.sessionFiles.first?.name, "Temporary.pdf")
        XCTAssertEqual(editor.autofillSetup.oneOffNote, "My plate is XYZ 987.")
        XCTAssertNil(editor.draft)
        let setup = editor.autofillSetup
        try editor.propose(
            profile: person, referenceIDs: setup.selectedReferenceIDs, session: setup.sessionFiles,
            note: setup.oneOffNote)
        let data = try JSONEncoder().encode(XCTUnwrap(editor.draft))
        for privateText in ["Temporary.pdf", "Riverton", "XYZ 987"] {
            XCTAssertNil(data.range(of: Data(privateText.utf8)))
        }
        try editor.discard()
        XCTAssertNil(editor.autofillSetup.selectedProfileID)
        XCTAssertTrue(editor.autofillSetup.selectedReferenceIDs.isEmpty)
        XCTAssertTrue(editor.autofillSetup.sessionFiles.isEmpty)
        XCTAssertTrue(editor.autofillSetup.oneOffNote.isEmpty)
    }

    func testAutofillRoutesToReviewAndRespectsExplicitProfile() throws {
        let url = try fixture()
        let vault = makeVault()
        let person = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let other = try vault.save(Profile(name: "Other"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.openAutofill()
        XCTAssertNil(editor.autofillSetup.selectedProfileID)
        try editor.propose(profile: person, referenceIDs: [])
        editor.closeInspector()
        editor.openAutofill()
        XCTAssertEqual(editor.inspector, .review)
        editor.openInspector(.setup)
        XCTAssertEqual(editor.inspector, .setup)
        XCTAssertEqual(editor.autofillSetup.selectedProfileID, person.id)
        editor.autofillSetup.oneOffNote = "Private"
        editor.autofillSetup.sessionFiles = [old]
        editor.autofillSetup.select(other)
        editor.openInspector(.setup)
        XCTAssertEqual(editor.autofillSetup.selectedProfileID, other.id)
        XCTAssertTrue(editor.autofillSetup.sessionFiles.isEmpty)
        XCTAssertTrue(editor.autofillSetup.oneOffNote.isEmpty)
        try vault.delete(other)
        editor.openInspector(.setup)
        XCTAssertEqual(editor.autofillSetup.selectedProfileID, person.id)
    }

    func testReviewAndSignatureLifecycle() throws {
        let url = try fixture()
        let bytes = try Data(contentsOf: url)
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes, references: [old]), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [old.id])
        let review = try XCTUnwrap(editor.review)
        XCTAssertEqual(review.items.count, 8)
        XCTAssertEqual(review.ready.count, 6)
        XCTAssertEqual(Set(review.exceptions.map(\.id)), ["street", "plate"])
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
        XCTAssertEqual(
            reader.document.page(at: 0)?.annotations.first { $0.fieldName == "fullName" }?.widgetStringValue,
            "Maya Chen")
        let proposed = try ExportJob(source: bytes, draft: XCTUnwrap(editor.draft), kind: .editable).render()
        XCTAssertTrue(
            Form.widgets(try XCTUnwrap(PDFDocument(data: proposed))).allSatisfy {
                ($0.widgetStringValue ?? "").isEmpty
            })
        editor.previewMark(try mark())
        XCTAssertThrowsError(try editor.approveMark())
        XCTAssertNil(editor.draft?.signatures?.first)
        editor.clearMarkPreview()
        try editor.acceptReady()
        XCTAssertEqual(editor.draft?.answers.fields.count, 6)
        XCTAssertNil(editor.draft?.answers.fields["street"])
        editor.undo()
        XCTAssertEqual(editor.draft?.answers.fields.count, 0)
        editor.undo(redo: true)
        let street = try XCTUnwrap(review.items.first { $0.id == "street" })
        XCTAssertEqual(street.candidates.map(\.value), ["42 Cedar Lane", "18 Alder Road"])
        try editor.resolve("street", .source(street.candidates[0].id))
        try editor.resolve("plate", .manual("ABC 123"))
        XCTAssertTrue(editor.review?.pending.isEmpty == true)
        XCTAssertEqual(editor.learningItems.map(\.id), ["plate"])
        XCTAssertEqual(vault.profile(profile.id)?.notes, notes)
        editor.previewMark(try mark())
        XCTAssertNil(editor.draft?.signatures?.first)
        try editor.approveMark()
        XCTAssertNotNil(editor.draft?.signatures?.first)
        XCTAssertTrue(editor.flush())
        reader.close()
        let reopened = try open(url, vault: vault)
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertNotNil(restored.draft?.signatures?.first)
        XCTAssertEqual(restored.draft?.answers.fields["plate"], "ABC 123")
        for kind in ExportKind.allCases {
            let data = try ExportJob(source: bytes, draft: XCTUnwrap(restored.draft), kind: kind).render()
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let page = try XCTUnwrap(pdf.page(at: 0))
            XCTAssertEqual(page.annotations.contains(where: { $0.type == "Ink" }), kind == .editable)
            XCTAssertNil(data.range(of: Data("Previous pass.pdf".utf8)))
        }
        try restored.resolve("plate", .manual("ABC 123"))
        XCTAssertEqual(restored.learningItems.map(\.id), ["plate"])
        try restored.learn(["plate"])
        XCTAssertTrue(vault.profile(profile.id)?.notes.hasSuffix("License plate: ABC 123") == true)
        try restored.resolve("plate", .manual("DEF 234"))
        XCTAssertNil(restored.draft?.signatures?.first)
        XCTAssertEqual(restored.draft?.signatureRemoved, true)
        restored.undo()
        XCTAssertNil(restored.draft?.signatures?.first)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testSessionAndProfileIsolation() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "First", notes: notes), creating: true)
        let second = try vault.save(Profile(name: "Second", notes: "Email: second@example.org"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [], session: [old], note: "My plate is ABC 123.")
        let encoded = try JSONEncoder().encode(editor.draft)
        XCTAssertNil(encoded.range(of: Data("Alder".utf8)))
        XCTAssertNil(encoded.range(of: Data("ABC 123".utf8)))
        XCTAssertNil(encoded.range(of: Data("second@example.org".utf8)))
        try editor.acceptReady()
        try editor.resolve("street", .manual("Manual address"))
        try editor.propose(profile: second, referenceIDs: [])
        XCTAssertEqual(editor.draft?.answers.fields["street"], "Manual address")
        XCTAssertNil(editor.draft?.answers.fields["email"])
        XCTAssertTrue(editor.review?.ready.first?.candidates.first?.value == "second@example.org")
        var changed = second
        changed.notes = "new@example.org"
        try vault.save(changed)
        XCTAssertThrowsError(try editor.acceptReady())
        XCTAssertThrowsError(try vault.save(second))
        let sealed = try Data(contentsOf: root.appendingPathComponent("people"))
        XCTAssertNil(sealed.range(of: Data("Maya Chen".utf8)))
        let wrong = ProfileVault(file: root.appendingPathComponent("people")) { _ in
            SymmetricKey(size: .bits256)
        }
        XCTAssertThrowsError(try wrong.load())
        XCTAssertThrowsError(try wrong.save(profile, creating: true))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("people")), sealed)
        let reloaded = makeVault()
        try reloaded.load()
        XCTAssertEqual(reloaded.profiles.count, 2)
    }

    func testIndependentSigningAndManualInvalidation() throws {
        let url = try fixture("Scan")
        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.openInspector(.sign)
        var signature = try mark()
        signature.date = "12/17/26"
        editor.previewMark(signature)
        XCTAssertNil(editor.draft)
        try editor.approveMark()
        XCTAssertNotNil(editor.draft?.signatures?.first)
        editor.inspector = nil
        editor.place()
        XCTAssertTrue(
            editor.click(page: try XCTUnwrap(reader.document.page(at: 0)), at: CGPoint(x: 120, y: 300)))
        editor.update("Later edit")
        XCTAssertNil(editor.draft?.signatures?.first)
        editor.finish()
        editor.undo()
        XCTAssertNil(editor.draft?.signatures?.first)
        XCTAssertEqual(editor.draft?.signatureRemoved, true)
    }

    func testScanRequiresReviewAndMapsRealFields() async throws {
        let url = try fixture("Scan")
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        reader.startScanning(frozen: nil)
        let deadline = ContinuousClock.now + .seconds(60)
        while reader.scans?.running == true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertEqual(editor.review?.items.count, 8)
        XCTAssertTrue(editor.review?.ready.isEmpty == true)
        let email = try XCTUnwrap(editor.review?.items.first { $0.attribute == .email })
        try editor.resolve(email.id, .source(XCTUnwrap(email.candidates.first?.id)))
        XCTAssertEqual(editor.draft?.answers.overlays.first?.text, "maya@example.org")
        let output = try ExportJob(source: Data(contentsOf: url), draft: XCTUnwrap(editor.draft), kind: .flat)
            .render()
        XCTAssertTrue(PDFDocument(data: output)?.string?.contains("maya@example.org") == true)
    }

    func testAmbiguityAndSensitiveFields() throws {
        let facts = LocalFacts.extract("Born 05/06/1991. My plate is ABC 123.", source: "Notes")
        XCTAssertTrue(facts[.birth]?.first?.uncertain == true)
        XCTAssertTrue(LocalFacts.extract("Born 02/31/1991.", source: "Notes")[.birth]?.first?.uncertain == true)
        XCTAssertNil(LocalFacts.extract("ID 90210", source: "Notes")[.region])
        XCTAssertEqual(facts[.plate]?.first?.value, "ABC 123")
        for name in ["signature", "consent", "initials", "spouseName", "optIn", "dateSigned"] {
            XCTAssertNil(Attribute(label: name))
        }
    }

    func testRealReferenceAndUnselectedSources() async throws {
        let url = try fixture()
        let referenceURL = root.appendingPathComponent("reference.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let context = try XCTUnwrap(CGContext(referenceURL as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 25, y: 110)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: "Street address: 18 Alder Road",
                attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 18, nil)]))
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        let file = try await ReferenceFile.read(referenceURL)
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes, references: [file]), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertEqual(editor.review?.ready.count, 7)
        try editor.propose(profile: profile, referenceIDs: [file.id])
        let item = try XCTUnwrap(editor.review?.items.first { $0.id == "street" })
        XCTAssertEqual(item.state, .conflict)
        XCTAssertEqual(item.candidates.last?.value, "18 Alder Road")
        XCTAssertTrue(item.candidates.last?.source.contains("reference.pdf · page 1") == true)
        XCTAssertEqual(editor.review?.ready.count, 6)
    }

    func testSeparatePlacementsAndImageImport() throws {
        let url = try fixture("Scan")
        let bytes = try Data(contentsOf: url)
        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.openInspector(.sign)
        let drawn = SignatureArt(
            signer: "Test",
            strokes: [[CGPoint(x: 0, y: 0.2), CGPoint(x: 0.3, y: 0.9), CGPoint(x: 0.8, y: 0.15)]])
        let first = VisualSignature(art: drawn, page: 0, bounds: CGRect(x: 45, y: 85, width: 144, height: 36))
        editor.previewMark(first)
        try editor.approveMark()
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 240,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setLineWidth(4)
        ctx.move(to: CGPoint(x: 5, y: 5))
        ctx.addLine(to: CGPoint(x: 120, y: 55))
        ctx.strokePath()
        let image = try XCTUnwrap(ctx.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let file = root.appendingPathComponent("test.png")
        try png.write(to: file)
        let imported = try SignatureArt.imported(file, signer: "Test")
        XCTAssertTrue(imported.valid)
        let second = VisualSignature(
            art: imported, page: 0, bounds: CGRect(x: 230, y: 85, width: 144, height: 36))
        editor.previewMark(second)
        XCTAssertEqual(editor.draft?.signatures?.count, 1)
        try editor.approveMark()
        XCTAssertTrue(editor.flush())
        let draft = try XCTUnwrap(editor.store.restore()?.0)
        XCTAssertEqual(draft.signatures?.count, 2)
        let result = try ExportJob(source: bytes, draft: draft, kind: .editable).render()
        XCTAssertEqual(PDFDocument(data: result)?.page(at: 0)?.annotations.filter { $0.type == "Ink" }.count, 2)
        editor.removeMark(first)
        XCTAssertEqual(editor.draft?.signatures, [second])
    }

    func testProfileSelectionAndMenuInWindow() async throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader, recents: {}, choose: {}))
        window.orderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        editor.openInspector(.setup)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(editor.draft)
        try editor.propose(profile: profile, referenceIDs: [])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.inspector, .review)
        XCTAssertTrue(reader.view.bounds.width > 400)
        XCTAssertTrue(reader.view.bounds.width < 850)
        editor.openInspector(.sign)
        editor.previewMark(try mark())
        XCTAssertNotNil(editor.pendingMark)
        editor.inspector = nil
        XCTAssertNil(editor.pendingMark)
        XCTAssertNil(editor.draft?.signatures)
        try editor.discard()
    }

    func testTemporaryFactsStayOutOfLearningAfterRelaunch() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [], note: "My plate is ABC 123.")
        try editor.acceptReady()
        XCTAssertTrue(editor.review?.pending.isEmpty == true)
        XCTAssertTrue(editor.flush())
        reader.close()
        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertEqual(restored.draft?.answers.fields["plate"], "ABC 123")
        XCTAssertTrue(restored.reviewIsCurrent)
        XCTAssertTrue(restored.learningItems.isEmpty)
        let encoded = try JSONEncoder().encode(restored.draft)
        XCTAssertNil(encoded.range(of: Data("My plate is".utf8)))
        try restored.resolve("plate", .manual("ABC 123"))
        XCTAssertTrue(restored.learningItems.isEmpty)
        try restored.learn(["plate"])
        XCTAssertEqual(restored.vault.profile(profile.id)?.notes, notes)
    }

    func testRebuildSuggestionsAfterChangingSources() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes, references: [old]), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [old.id])
        let oldFact = try XCTUnwrap(editor.review?.items.first { $0.id == "street" }?.candidates.last)
        try editor.resolve("street", .source(oldFact.id))
        XCTAssertTrue(editor.flush())
        reader.close()
        let resumed = try open(url, vault: makeVault())
        defer { resumed.close() }
        let restored = try XCTUnwrap(resumed.editor)
        XCTAssertEqual(restored.proposal("fullName"), "Maya Chen")
        restored.inspector = nil
        restored.select(.field("fullName"))
        XCTAssertEqual(restored.text, "Maya Chen")
        restored.update("Correction")
        restored.finish()
        try restored.propose(profile: profile, referenceIDs: [])
        XCTAssertNil(restored.draft?.answers.fields["street"])
        XCTAssertEqual(restored.proposal("street"), "42 Cedar Lane")
        XCTAssertFalse(restored.review?.items.first { $0.id == "fullName" }?.confirmed ?? true)
        XCTAssertThrowsError(try restored.resolve("street", .source(oldFact.id)))
        var edited = profile
        edited.name = "Unsaved name"
        try restored.vault.delete(edited)
        restored.profileDidChange()
        XCTAssertNil(restored.proposal("street"))
        XCTAssertThrowsError(try restored.acceptReady())
    }

    func testSignOnlyReopensAndDateStaysOnPage() throws {
        let url = try fixture("Scan")
        let bytes = try Data(contentsOf: url)
        let reader = try open(url, vault: makeVault())
        let editor = try XCTUnwrap(reader.editor)
        editor.openInspector(.sign)
        var signature = try mark()
        signature.bounds = CGRect(x: 600, y: 790, width: 72, height: 18)
        signature.date = "12/17/26"
        editor.previewMark(signature)
        let preview = try XCTUnwrap(editor.pendingMark)
        XCTAssertLessThanOrEqual(preview.dateBounds.maxY, 792)
        XCTAssertLessThanOrEqual(preview.dateBounds.maxX, 612)
        try editor.approveMark()
        XCTAssertTrue(editor.flush())
        reader.close()
        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let draft = try XCTUnwrap(reopened.editor?.draft)
        XCTAssertEqual(draft.signatures?.first?.date, signature.date)
        for kind in ExportKind.allCases {
            let data = try ExportJob(source: bytes, draft: draft, kind: kind).render()
            XCTAssertFalse(data.isEmpty)
        }
    }
}
