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
        reader.editor = try Editor.preparedFixture(
            url: url, view: reader.view, store: store, restored: store.restore(), profileVault: vault)
        return reader
    }

    func mark() throws -> VisualSignature {
        VisualSignature(
            art: try .typed("Maya Chen"), page: 0, bounds: CGRect(x: 45, y: 85, width: 144, height: 36))
    }

    func testRefreshPreservesCommittedTypingAndSkips() throws {
        let url = try fixture()
        let vault = makeVault()
        var profile = try vault.save(Profile(name: "Maya", notes: notes, references: [old]), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [old.id])
        try editor.resolve("plate", .skip)
        editor.select(.field("fullName"))
        editor.update("Canceled")
        editor.finish(cancel: true)
        XCTAssertEqual(editor.proposal("fullName"), "Maya Chen")
        editor.select(.field("fullName"))
        editor.update("Manual")
        editor.finish()
        let item = try XCTUnwrap(editor.review?.items.first { $0.id == "fullName" })
        XCTAssertTrue(item.confirmed && item.manual)
        XCTAssertNil(item.chosen)
        XCTAssertFalse(editor.fits(String(repeating: "W", count: 200), item))
        profile.notes = "Email: changed@example.org"
        try vault.save(profile)
        XCTAssertFalse(editor.reviewIsCurrent)
        try editor.refreshAutofill()
        XCTAssertTrue(editor.reviewIsCurrent)
        XCTAssertEqual(editor.proposal("email"), "changed@example.org")
        XCTAssertEqual(editor.proposal("street"), "18 Alder Road")
        XCTAssertEqual(editor.draft?.answers.fields["fullName"], "Manual")
        XCTAssertEqual(editor.review?.items.first { $0.id == "plate" }?.state, .skipped)
    }

    func testReconfirmingAnUnchangedAnswerKeepsItWithItsProfile() throws {
        let url = try fixture()
        let vault = makeVault()
        let maya = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let taylor = try vault.save(Profile(name: "Taylor", notes: "Full name: Taylor Fox"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: maya, referenceIDs: [])
        try editor.acceptReady()
        let version = editor.editVersion
        try editor.resolve("fullName", .manual("Maya Chen"))
        try editor.resolve("fullName", .manual(" Maya Chen "))
        XCTAssertEqual(editor.editVersion, version)

        try editor.propose(profile: taylor, referenceIDs: [])
        try editor.acceptReady()
        for item in try XCTUnwrap(editor.review?.pending) { try editor.resolve(item.id, .skip) }
        XCTAssertFalse(editor.learningItems.contains { $0.id == "fullName" })
        let flat = try ExportJob(source: Data(contentsOf: url), draft: XCTUnwrap(editor.draft), kind: .flat).render()
        let text = try XCTUnwrap(PDFDocument(data: flat)?.string)
        XCTAssertTrue(text.contains("Taylor Fox"))
        XCTAssertFalse(text.contains("Maya Chen"))
    }

    func testEquivalentPreviewsStayWithTheirProfileInFillAndReview() throws {
        let url = try fixture()
        let vault = makeVault()
        let maya = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let taylor = try vault.save(
            Profile(name: "Taylor", notes: "Full name: Taylor Fox\nEmail: taylor@example.org"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: maya, referenceIDs: [])
        try editor.resolve("fullName", .manual(" Maya Chen "))
        editor.closeInspector()
        editor.select(.field("email"))
        let preview = editor.text
        XCTAssertEqual(preview, "maya@example.org")
        editor.update(preview + "x")
        editor.update(preview)
        XCTAssertNil(editor.draft?.answers.fields["email"])
        editor.finish(confirmRecovered: true)
        for id in ["fullName", "email"] {
            let item = try XCTUnwrap(editor.review?.items.first { $0.id == id })
            XCTAssertTrue(item.confirmed && !item.manual)
            XCTAssertEqual(item.chosen, item.candidates.first?.id)
        }
        editor.undo()
        XCTAssertEqual(editor.proposal("email"), preview)
        editor.undo(redo: true)
        editor.select(.field("email"))
        editor.update(preview + " ")
        editor.finish()

        try editor.propose(profile: taylor, referenceIDs: [])
        try editor.acceptReady()
        for item in try XCTUnwrap(editor.review?.pending) { try editor.resolve(item.id, .skip) }
        XCTAssertTrue(editor.learningItems.isEmpty)
        let flat = try ExportJob(source: Data(contentsOf: url), draft: XCTUnwrap(editor.draft), kind: .flat).render()
        let text = try XCTUnwrap(PDFDocument(data: flat)?.string)
        XCTAssertTrue(text.contains("Taylor Fox"))
        XCTAssertTrue(text.contains("taylor@example.org"))
        XCTAssertFalse(text.lowercased().contains("maya"))
    }

    func testExplicitLabelsDoNotSupplyUnrelatedReadyAnswers() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(
            Profile(name: "Maya", notes: "Email address: maya@example.org\nCompany name: Northbank"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [])
        try editor.acceptReady()
        let draft = try XCTUnwrap(editor.draft)
        XCTAssertEqual(draft.answers.fields, ["email": "maya@example.org"])
        let bytes = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: .editable).render()
        let copy = try XCTUnwrap(PDFDocument(data: bytes))
        let filled = Form.widgets(copy).filter { !($0.widgetStringValue ?? "").isEmpty }
        XCTAssertEqual(filled.map(\.fieldName), ["email"])

        let facts = LocalFacts.extract(
            "Email address = maya@example.org\nName: Maya Chen\nAddress: 42 Cedar Lane", source: "Notes")
        XCTAssertEqual(facts[.name]?.map(\.value), ["Maya Chen"])
        XCTAssertEqual(facts[.street]?.map(\.value), ["42 Cedar Lane"])
        let history = LocalFacts.extract("Previous address: 18 Alder Road", source: "Notes")
        XCTAssertTrue(history[.street]?.first?.contextual == true)
    }

    func testPunctuatedNamesRequireReviewAndStreetKeepsUnitInExport() throws {
        let url = try fixture()
        let vault = makeVault()
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        for name in ["Maya A. Chen", "J. I. Smith", "Dr. Maya Chen", "Chen, Maya", "Maya Chen, Jr."] {
            let notes = "Full name: \(name)\nStreet address: 42 Cedar St. Apt 5, Portland, OR 97205"
            let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
            try editor.propose(profile: profile, referenceIDs: [])
            let item = try XCTUnwrap(editor.review?.items.first { $0.id == "fullName" })
            XCTAssertEqual(item.candidates.map(\.value), [name])
            XCTAssertEqual(item.state, .conflict)
            try editor.acceptReady()
            XCTAssertNil(editor.draft?.answers.fields["fullName"])
            try editor.resolve(item.id, .source(XCTUnwrap(item.candidates.first?.id)))
            let draft = try XCTUnwrap(editor.draft)
            let bytes = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: .editable).render()
            let copy = try XCTUnwrap(PDFDocument(data: bytes))
            let widgets = Form.widgets(copy)
            XCTAssertEqual(widgets.first { $0.fieldName == "fullName" }?.widgetStringValue, name)
            XCTAssertEqual(widgets.first { $0.fieldName == "street" }?.widgetStringValue, "42 Cedar St. Apt 5")
        }
        let prose = LocalFacts.extract("I’m Maya A. Chen, born 03/18/1991.", source: "Notes")
        XCTAssertEqual(prose[.name]?.map(\.value), ["Maya A. Chen"])
        XCTAssertTrue(prose[.name]?.first?.uncertain == true)
        let mixed = LocalFacts.extract("Full name: Maya A. Chen. Email: maya@example.org", source: "Notes")
        XCTAssertEqual(mixed[.name]?.map(\.value), ["Maya A. Chen"])
        XCTAssertEqual(mixed[.email]?.map(\.value), ["maya@example.org"])
    }

    func testLearningAppendsOnlyApprovedFactsWithOneSeparator() throws {
        let url = try fixture()
        let vault = makeVault()
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        for prefix in ["", "Existing notes\n"] {
            let profile = try vault.save(Profile(name: "Maya", notes: prefix), creating: true)
            try editor.propose(profile: profile, referenceIDs: [])
            for item in try XCTUnwrap(editor.review?.pending) {
                try editor.resolve(item.id, .skip)
            }
            try editor.resolve("plate", .manual("ABC 123"))
            try editor.resolve("city", .manual("Portland"))
            let plate = try XCTUnwrap(editor.learningItems.first { $0.id == "plate" })
            try editor.learn([plate.approval])
            XCTAssertEqual(vault.profile(profile.id)?.notes, prefix + "License plate: ABC 123")
            XCTAssertEqual(editor.learningConfirmation, "Appended 1 fact to Maya.")
        }
    }

    private func prepareLearning(_ editor: Editor, profile: Profile) throws {
        try editor.propose(profile: profile, referenceIDs: [])
        for item in try XCTUnwrap(editor.review?.pending) {
            try editor.resolve(item.id, .skip)
        }
        try editor.resolve("city", .manual("Portland"))
        editor.inspector = .learn
    }

    func testLearningRejectsSelectionAfterUndo() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try prepareLearning(editor, profile: profile)
        try editor.resolve("city", .manual("Madrid"))
        let approved = try XCTUnwrap(editor.learningItems.first { $0.id == "city" }?.approval)
        XCTAssertEqual(approved.value, "Madrid")

        editor.undo()
        let portland = try XCTUnwrap(editor.learningItems.first { $0.id == "city" }?.approval)
        XCTAssertEqual(portland.value, "Portland")
        XCTAssertThrowsError(try editor.learn([approved])) { error in
            XCTAssertEqual(error as? CopyError, .staleLearning)
            XCTAssertTrue(error.localizedDescription.contains("Review"))
        }
        XCTAssertEqual(vault.profile(profile.id)?.notes, "")

        editor.undo(redo: true)
        XCTAssertEqual(editor.draft?.answers.fields["city"], "Madrid")
        XCTAssertThrowsError(try editor.learn([portland]))
        XCTAssertThrowsError(try editor.learn([approved]))
        XCTAssertNil(editor.learningConfirmation)
        XCTAssertEqual(vault.profile(profile.id)?.notes, "")
        try editor.learn(Set(editor.learningItems.map(\.approval)))
        XCTAssertEqual(vault.profile(profile.id)?.notes, "City: Madrid")
    }

    func testLearningRejectsEntireSelectionIfOneValueChanged() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try prepareLearning(editor, profile: profile)
        try editor.resolve("plate", .manual("ABC 123"))
        let all = Set(editor.learningItems.map(\.approval))
        XCTAssertEqual(all.count, 2)
        let city = try XCTUnwrap(all.first { $0.fieldID == "city" })
        try editor.resolve("city", .manual("Madrid"))
        let plate = try XCTUnwrap(editor.learningItems.first { $0.id == "plate" }?.approval)
        XCTAssertThrowsError(try editor.learn(all))
        XCTAssertThrowsError(try editor.learn([city, plate]))
        let wrongValue = Editor.LearningApproval(
            profileID: profile.id, profileRevision: profile.revision, editToken: profile.editToken,
            editVersion: editor.editVersion, fieldID: city.fieldID, value: city.value)
        XCTAssertThrowsError(try editor.learn([wrongValue, plate]))
        XCTAssertEqual(vault.profile(profile.id), profile)
        try editor.learn([plate])
        XCTAssertEqual(vault.profile(profile.id)?.notes, "License plate: ABC 123")
    }

    func testLearningRequiresReselectionAfterProfileSwitchOrSave() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya"), creating: true)
        var other = try vault.save(Profile(name: "Other"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try prepareLearning(editor, profile: profile)
        let first = try XCTUnwrap(editor.learningItems.first?.approval)
        try editor.propose(profile: other, referenceIDs: [])
        XCTAssertTrue(editor.learningItems.isEmpty)
        for item in try XCTUnwrap(editor.review?.pending) {
            try editor.resolve(item.id, .skip)
        }
        let second = try XCTUnwrap(editor.learningItems.first?.approval)
        XCTAssertEqual(first.value, second.value)
        XCTAssertThrowsError(try editor.learn([first]))
        XCTAssertEqual(vault.profile(profile.id)?.notes, "")
        XCTAssertEqual(vault.profile(other.id)?.notes, "")

        other = try vault.save(other)
        XCTAssertTrue(editor.reviewIsCurrent)
        XCTAssertThrowsError(try editor.learn([second]))
        XCTAssertEqual(vault.profile(other.id), other)
        let renewed = try XCTUnwrap(editor.learningItems.first?.approval)
        other.notes = "Saved elsewhere"
        other = try vault.save(other)
        XCTAssertFalse(editor.reviewIsCurrent)
        XCTAssertThrowsError(try editor.learn([renewed]))
        try editor.refreshAutofill()
        XCTAssertThrowsError(try editor.learn([renewed]))
        XCTAssertEqual(vault.profile(other.id), other)

        let current = try XCTUnwrap(editor.learningItems.first?.approval)
        other.notes = "Saved by a second vault"
        other = try makeVault().save(other)
        XCTAssertThrowsError(try editor.learn([current])) { error in
            XCTAssertEqual(error as? CopyError, .staleLearning)
        }
        let reopened = makeVault()
        try reopened.load()
        XCTAssertEqual(reopened.profile(other.id), other)
    }

    func testBulkAcceptanceKeepsApartmentWithStreet() throws {
        try checkAddress("42 Cedar St. #5", street: "42 Cedar St. #5", city: nil, region: nil)
        try checkAddress(
            "42 Cedar St. Apt. 5, Portland, OR 97205.",
            street: "42 Cedar St. Apt. 5", city: "Portland", region: "OR 97205")
        try checkAddress(
            "42 Cedar Lane, Apt 5, Portland, OR 97205.",
            street: "42 Cedar Lane, Apt 5", city: "Portland", region: "OR 97205")
        try checkAddress(
            "42 Cedar Lane, Suite 12B, Portland, OR 97205-1234.",
            street: "42 Cedar Lane, Suite 12B", city: "Portland", region: "OR 97205-1234")
        try checkAddress(
            "42 Cedar Lane, Portland, OR 97205.",
            street: "42 Cedar Lane", city: "Portland", region: "OR 97205")
        try checkAddress(
            "42 Cedar Ln., Apt. 5, St. Louis, MO 63101.", followedBy: " I work downtown.",
            street: "42 Cedar Ln., Apt. 5", city: "St. Louis", region: "MO 63101")
        try checkAddress(
            "42 St. Charles Blvd, Apt 5, Portland, OR 97205.",
            street: "42 St. Charles Blvd, Apt 5", city: "Portland", region: "OR 97205")
        try checkAddress(
            "42 St. Charles Blvd Apt. 5, Portland, OR 97205.",
            street: "42 St. Charles Blvd Apt. 5", city: "Portland", region: "OR 97205")
        try checkAddress(
            "42 St. Charles Blvd Apt. 5.",
            street: "42 St. Charles Blvd Apt. 5", city: nil, region: nil)
        try checkAddress(
            "42 Cedar Lane, Portland, OR 97205", followedBy: ", USA.",
            street: "42 Cedar Lane", city: "Portland", region: "OR 97205")
    }

    func testAddressStopsBeforeOtherPersonalDetails() throws {
        try checkAddress(
            "42 Cedar Lane, Apt 5.", followedBy: " My email is maya@example.org.",
            street: "42 Cedar Lane, Apt 5", city: nil, region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Apt 5", followedBy: "; phone: 12345678",
            street: "42 Cedar Lane, Apt 5", city: nil, region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Apt 5, Portland.", followedBy: " I work in Boise, ID 83702.",
            street: "42 Cedar Lane, Apt 5", city: "Portland", region: nil, review: true)
        try checkAddress(
            "42 Cedar St.", followedBy: " Office is at 18 Oak Rd, Boise, ID 83702.",
            street: "42 Cedar St", city: nil, region: nil)
        try checkAddress(
            "42 Cedar St.", followedBy: " Born April 18, 1991.",
            street: "42 Cedar St", city: nil, region: nil)
    }

    func testAddressKeepsUncertainUnitLabelsForReview() throws {
        for unit in ["Bldg. 5", "Rm. 5", "Fl. 3", "No. 5"] {
            try checkAddress(
                "42 Cedar Lane, \(unit), Portland, OR 97205.",
                street: "42 Cedar Lane, \(unit)", city: "Portland", region: "OR 97205", review: true)
        }
        for unit in ["PH", "Wing B", "Loft B", "Rear", "Studio B", "A."] {
            try checkAddress(
                "42 Cedar Lane, \(unit), OR 97205.",
                street: "42 Cedar Lane, \(unit)", city: nil, region: "OR 97205", review: true)
        }
    }

    func testBulkAcceptanceSkipsUncertainAddressSplits() throws {
        try checkAddress(
            "42 Cedar Lane, Apt 5,, Portland, OR 97205.",
            street: "42 Cedar Lane, Apt 5", city: "Portland", region: "OR 97205", review: true)
        try checkAddress(
            "42 Cedar Lane, North Wing, Suite 3, Portland, OR 97205.",
            street: "42 Cedar Lane, North Wing, Suite 3", city: "Portland", region: "OR 97205", review: true)
        try checkAddress(
            "42 Cedar Lane, Suite North, OR 97205.",
            street: "42 Cedar Lane, Suite North", city: nil, region: "OR 97205", review: true)
        try checkAddress(
            "42 Cedar Lane, Apt 5, Portland, OR.",
            street: "42 Cedar Lane, Apt 5", city: "Portland", region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Apt 5, Portland.",
            street: "42 Cedar Lane, Apt 5", city: "Portland", region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Apt 5.",
            street: "42 Cedar Lane, Apt 5", city: nil, region: nil, review: true)
        try checkAddress(
            "Garden Lane 8, 456, 12345 Sampleton.",
            street: "Garden Lane 8, 456", city: "Sampleton", region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Portland, Oregon.",
            street: "42 Cedar Lane", city: "Portland", region: nil, review: true)
        try checkAddress(
            "42 Cedar Lane, Madrid, Spain.",
            street: "42 Cedar Lane", city: "Madrid", region: nil, review: true)
    }

    private func checkAddress(
        _ address: String, followedBy suffix: String = "", street: String, city: String?, region: String?,
        review: Bool = false
    ) throws {
        let note = "I live at " + address + suffix
        let facts = LocalFacts.extract(note, source: "Notes")
        XCTAssertEqual(facts[.street]?.map(\.value), [street], address)
        XCTAssertEqual(facts[.city]?.map(\.value), city.map { [$0] }, address)
        XCTAssertEqual(facts[.region]?.first(where: { !$0.uncertain })?.value, region, address)
        for fact in (facts[.street] ?? []) + (facts[.city] ?? []) {
            XCTAssertEqual(fact.uncertain, review, address)
            XCTAssertEqual(fact.excerpt, address.contains(",") ? address : "live at \(street)")
        }

        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: note), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [])
        let items = try XCTUnwrap(editor.review?.items)
        XCTAssertEqual(items.first { $0.id == "street" }?.state, review ? .conflict : .ready, address)
        let cityState: ReviewItem.State = city == nil ? .missing : (review ? .conflict : .ready)
        XCTAssertEqual(items.first { $0.id == "city" }?.state, cityState, address)
        try editor.acceptReady()
        let fields = try XCTUnwrap(editor.draft?.answers.fields)
        XCTAssertEqual(fields["street"], review ? nil : street, address)
        XCTAssertEqual(fields["city"], review ? nil : city, address)
        XCTAssertEqual(fields["stateZip"], region, address)
        try editor.discard()
    }

    func testCombinedRegionRequiresReviewAndUniqueComponents() throws {
        let profile = Profile(name: "Maya", notes: "State: OR")
        let facts = LocalFacts.collect(profile, references: [], session: [], note: "ZIP: 97205")
        let region = try XCTUnwrap(facts[.region]?.first)
        XCTAssertEqual(region.value, "OR 97205")
        XCTAssertTrue(region.uncertain && region.temporary)
        let ambiguous = LocalFacts.collect(profile, references: [], session: [], note: "State: WA\nZIP: 97205")
        XCTAssertNil(ambiguous[.region])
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

    func testReopenedAutofillPreservesEmptySelectionWithoutSessionInputs() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", references: [old]), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        editor.openAutofill()
        editor.autofillSetup.selectedReferenceIDs.remove(old.id)
        editor.autofillSetup.sessionFiles = [ReferenceFile(name: "Session.pdf", pages: old.pages)]
        editor.autofillSetup.oneOffNote = "My plate is XYZ 987."
        let setup = editor.autofillSetup
        try editor.propose(
            profile: profile, referenceIDs: setup.selectedReferenceIDs, session: setup.sessionFiles,
            note: setup.oneOffNote)
        XCTAssertTrue(editor.flush())
        reader.close()

        let resumed = try open(url, vault: makeVault())
        defer { resumed.close() }
        let restored = try XCTUnwrap(resumed.editor)
        restored.openAutofill()
        XCTAssertEqual(restored.inspector, .review)
        XCTAssertEqual(restored.review?.referenceIDs, [])
        restored.openInspector(.setup)
        XCTAssertEqual(restored.autofillSetup.selectedProfileID, profile.id)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [])
        XCTAssertTrue(restored.autofillSetup.sessionFiles.isEmpty)
        XCTAssertTrue(restored.autofillSetup.oneOffNote.isEmpty)
        try restored.propose(profile: profile, referenceIDs: restored.autofillSetup.selectedReferenceIDs)
        XCTAssertNil(restored.proposal("street"))
    }

    func testReopenedAutofillFiltersSavedReferencesAndKeepsLiveChoicesByProfile() throws {
        let url = try fixture()
        let vault = makeVault()
        let removed = ReferenceFile(name: "Removed", pages: old.pages)
        let excluded = ReferenceFile(name: "Excluded", pages: old.pages)
        let added = ReferenceFile(name: "Added", pages: old.pages)
        var profile = try vault.save(
            Profile(name: "Maya", references: [old, removed, excluded]), creating: true)
        let other = try vault.save(Profile(name: "Other", references: [excluded]), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [old.id, removed.id])
        XCTAssertTrue(editor.flush())
        reader.close()
        profile.references = [old, excluded, added]
        profile = try vault.save(profile)

        let resumed = try open(url, vault: makeVault())
        defer { resumed.close() }
        let restored = try XCTUnwrap(resumed.editor)
        restored.openAutofill()
        restored.openInspector(.setup)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [old.id])
        restored.selectAutofillProfile(other)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [excluded.id])
        restored.selectAutofillProfile(profile)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [old.id])
        restored.autofillSetup.selectedReferenceIDs.removeAll()
        restored.openInspector(.review)
        restored.openInspector(.setup)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [])
        restored.selectAutofillProfile(other)
        restored.selectAutofillProfile(profile)
        XCTAssertEqual(restored.autofillSetup.selectedReferenceIDs, [])
    }

    func testAdjustFieldsKeepsLiveReferencesWhenReviewUsedNone() async throws {
        let url = try fixture()
        let vault = makeVault()
        var profile = try vault.save(Profile(name: "Maya", references: [old]), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try await scan(reader)
        try editor.propose(profile: profile, referenceIDs: [])
        editor.openInspector(.setup)
        profile.references.append(ReferenceFile(name: "New", pages: old.pages))
        profile = try vault.save(profile)
        editor.selectAutofillProfile(profile)
        XCTAssertEqual(editor.autofillSetup.selectedReferenceIDs, [])
        editor.autofillSetup.selectedReferenceIDs.insert(old.id)
        reader.adjustFields()
        XCTAssertTrue(reader.returnToAutofill)
        reader.backToAutofill()
        XCTAssertEqual(editor.inspector, .setup)
        XCTAssertEqual(editor.autofillSetup.selectedReferenceIDs, [old.id])
        XCTAssertEqual(editor.review?.referenceIDs, [])
    }

    func testLegacyReviewWithoutReferenceIDsUsesInitialSetupDefaults() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", references: [old]), creating: true)
        let source = try Data(contentsOf: url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        draft.answers.review = Review(
            profileID: profile.id, revision: profile.revision, name: profile.name, items: [])
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        try store.flush(draft, source: source)

        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.openAutofill()
        XCTAssertEqual(editor.inspector, .review)
        XCTAssertNil(editor.review?.referenceIDs)
        editor.openInspector(.setup)
        XCTAssertEqual(editor.autofillSetup.selectedReferenceIDs, [old.id])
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
        editor.selectAutofillProfile(other)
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
        XCTAssertEqual(editor.selectedReviewID, "plate")
        try editor.resolve("plate", .manual("ABC 123"))
        XCTAssertNil(editor.selectedReviewID)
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
        try restored.learn([XCTUnwrap(restored.learningItems.first?.approval)])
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

    func testSkipsStayWithTheActiveProfileAfterReopening() throws {
        let form = try XCTUnwrap(PDFDocument(url: try fixture()))
        let email = try XCTUnwrap(Form.widgets(form).first { $0.fieldName == "email" })
        email.setValue(2, forAnnotationKey: .widgetFieldFlags)
        let url = root.appendingPathComponent("RequiredEmail.pdf")
        try XCTUnwrap(form.dataRepresentation()).write(to: url)
        let vault = makeVault()
        let first = try vault.save(Profile(name: "First", notes: "Full name: Maya Chen"), creating: true)
        let second = try vault.save(Profile(name: "Second", notes: "My plate is ABC 123."), creating: true)
        do {
            let reader = try open(url, vault: vault)
            defer { reader.close() }
            let editor = try XCTUnwrap(reader.editor)
            try editor.propose(profile: first, referenceIDs: [])
            try editor.resolve("plate", .skip)
            try editor.resolve("email", .skip)
            try editor.resolve("city", .manual("Portland"))
            XCTAssertTrue(editor.flush())
        }

        let reopened = try open(url, vault: vault)
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertEqual(restored.review?.items.first { $0.id == "plate" }?.state, .skipped)
        XCTAssertEqual(restored.review?.items.first { $0.id == "email" }?.state, .skipped)
        try restored.refreshAutofill()
        XCTAssertEqual(Set(restored.review?.items.filter(\.skipped).map(\.id) ?? []), ["plate", "email"])
        XCTAssertEqual(restored.draft?.answers.fields["city"], "Portland")

        try restored.propose(profile: second, referenceIDs: [])
        let review = try XCTUnwrap(restored.review)
        XCTAssertFalse(review.items.contains(where: \.skipped))
        XCTAssertEqual(review.exceptions.first { $0.id == "email" && $0.required }?.state, .missing)
        XCTAssertEqual(restored.requiredBlanks, 1)
        let plate = try XCTUnwrap(review.items.first { $0.id == "plate" })
        XCTAssertFalse(plate.required)
        let candidate = try XCTUnwrap(plate.candidates.first)
        XCTAssertEqual(candidate.value, "ABC 123")
        XCTAssertTrue(review.ready.contains { $0.id == "plate" })
        try restored.resolve("plate", .source(candidate.id))
        XCTAssertEqual(restored.draft?.answers.fields["plate"], "ABC 123")
        try restored.resolve("fullName", .skip)

        try restored.propose(profile: first, referenceIDs: [])
        let switchedBack = try XCTUnwrap(restored.review)
        XCTAssertFalse(switchedBack.items.contains(where: \.skipped))
        XCTAssertEqual(switchedBack.ready.first { $0.id == "fullName" }?.previewValue, "Maya Chen")
        XCTAssertNil(restored.draft?.answers.fields["plate"])
        XCTAssertEqual(restored.draft?.answers.fields["city"], "Portland")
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
        let page = try XCTUnwrap(reader.document.page(at: 0))
        XCTAssertTrue(page.annotations.contains { $0.type == "Ink" })
        XCTAssertTrue(page.annotations.contains { $0.contents == signature.date })
        editor.inspector = nil
        editor.place()
        XCTAssertTrue(editor.click(page: page, at: CGPoint(x: 120, y: 300)))
        editor.update("Later edit")
        XCTAssertNil(editor.draft?.signatures?.first)
        XCTAssertFalse(page.annotations.contains { $0.type == "Ink" || $0.contents == signature.date })
        editor.finish()
        editor.undo()
        XCTAssertNil(editor.draft?.signatures?.first)
        XCTAssertFalse(page.annotations.contains { $0.userName == "PDFern" })
        XCTAssertEqual(editor.draft?.signatureRemoved, true)
    }

    private func scan(_ reader: Reader) async throws {
        reader.startScanning(frozen: nil)
        let deadline = ContinuousClock.now + .seconds(60)
        while reader.scans?.running == true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(reader.scans?.ready == true)
    }

    func testRemovedScanFieldDoesNotCarryAnAnswerAcrossProfiles() async throws {
        let url = try fixture("Scan")
        let vault = makeVault()
        let maya = try vault.save(Profile(name: "Maya", notes: "Full name: Maya Chen"), creating: true)
        let ana = try vault.save(Profile(name: "Ana", notes: "Email: ana@example.org"), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        try await scan(reader)
        try editor.propose(profile: maya, referenceIDs: [], note: "Email: maya@example.org")
        let email = try XCTUnwrap(editor.review?.items.first { $0.attribute == .email })
        let field = try XCTUnwrap(editor.blanks(0).first { $0.id == email.overlay })
        XCTAssertFalse(editor.hasAutofillAnswer(field, on: 0))
        try editor.resolve(email.id, .source(XCTUnwrap(email.candidates.first?.id)))
        XCTAssertTrue(editor.hasAutofillAnswer(field, on: 0))
        let name = try XCTUnwrap(editor.review?.items.first { $0.attribute == .name })
        try editor.resolve(name.id, .source(XCTUnwrap(name.candidates.first?.id)))
        let nameField = try XCTUnwrap(editor.blanks(0).first { $0.id == name.overlay })
        editor.fill(nameField, on: 0)
        editor.update("Manual Name")
        XCTAssertFalse(editor.hasAutofillAnswer(nameField, on: 0))
        editor.changeLayout(editor.blanks(0).filter { $0.id != name.overlay }, on: 0)
        XCTAssertTrue(editor.blanks(0).contains(nameField))
        XCTAssertTrue(editor.review?.items.first { $0.id == name.id }?.unfinished == true)
        XCTAssertFalse(try XCTUnwrap(editor.draft).answers.forOutput.overlays.contains { $0.id == name.overlay })
        editor.finish(confirmRecovered: true)
        editor.changeLayout(editor.blanks(0).filter { $0.id != name.overlay }, on: 0)
        XCTAssertFalse(editor.blanks(0).contains(nameField))
        let page = try XCTUnwrap(reader.document.page(at: 0))
        XCTAssertTrue(page.annotations.contains { $0.contents == "maya@example.org" })
        editor.changeLayout(editor.blanks(0).filter { $0.id != field.id }, on: 0)
        XCTAssertFalse(page.annotations.contains { $0.contents == "maya@example.org" })
        XCTAssertEqual(editor.draft?.answers.overlays.map(\.text), ["Manual Name"])
        XCTAssertTrue(editor.flush())
        reader.close()

        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        try await scan(reopened)
        XCTAssertEqual(restored.draft?.answers.overlays.map(\.text), ["Manual Name"])
        restored.undo()
        XCTAssertTrue(restored.blanks(0).contains(field))
        let recovered = try XCTUnwrap(restored.review?.items.first { $0.id == email.id })
        XCTAssertEqual(recovered.state, .confirmed)
        XCTAssertTrue(recovered.fromTemporary)
        XCTAssertNil(recovered.chosen)
        XCTAssertTrue(recovered.candidates.isEmpty)
        XCTAssertTrue(restored.hasAutofillAnswer(field, on: 0))
        XCTAssertEqual(restored.draft?.answers.overlays.first { $0.id == field.id }?.text, "maya@example.org")
        restored.undo(redo: true)
        XCTAssertFalse(restored.blanks(0).contains(field))
        XCTAssertFalse(try XCTUnwrap(restored.review).items.contains { $0.id == email.id })
        XCTAssertEqual(restored.draft?.answers.overlays.map(\.text), ["Manual Name"])

        // Remove again from recovered history, after session-only evidence has been stripped.
        restored.undo()
        restored.changeLayout(restored.blanks(0).filter { $0.id != field.id }, on: 0)
        XCTAssertEqual(restored.draft?.answers.overlays.map(\.text), ["Manual Name"])

        func checkCopies(containing values: [String]) throws {
            for item in try XCTUnwrap(restored.review?.pending) { try restored.resolve(item.id, .skip) }
            XCTAssertTrue(restored.review?.pending.isEmpty == true)
            let draft = try XCTUnwrap(restored.draft)
            for kind in ExportKind.allCases {
                let data = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: kind).render()
                let copy = try XCTUnwrap(PDFDocument(data: data))
                let page = try XCTUnwrap(copy.page(at: 0))
                let annotations = page.annotations.compactMap(\.contents)
                let text = page.string ?? ""
                XCTAssertFalse(text.contains("maya@example.org"))
                XCTAssertFalse(annotations.contains("maya@example.org"))
                for value in values {
                    XCTAssertTrue(kind == .flat ? text.contains(value) : annotations.contains(value))
                }
            }
        }
        try restored.propose(profile: ana, referenceIDs: [])
        try checkCopies(containing: ["Manual Name"])
        let replacement = BlankField(unit: field.unit, role: .email)
        restored.changeLayout(restored.blanks(0) + [replacement], on: 0)
        try restored.propose(profile: ana, referenceIDs: [])
        let item = try XCTUnwrap(restored.review?.items.first { $0.overlay == replacement.id })
        let candidate = try XCTUnwrap(item.candidates.first)
        XCTAssertEqual(candidate.value, "ana@example.org")
        try restored.resolve(item.id, .source(candidate.id))
        try checkCopies(containing: ["Manual Name", "ana@example.org"])
    }

    func testReplacingScanLayoutRemovesOnlyAutofillAnswers() async throws {
        let url = try fixture("Scan")
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try await scan(reader)
        let page = try XCTUnwrap(reader.scans?.pages[0])
        editor.templates = TemplateStore(folder: root.appendingPathComponent("templates")) { [key] _ in key }
        try editor.propose(profile: profile, referenceIDs: [])
        let email = try XCTUnwrap(editor.review?.items.first { $0.attribute == .email })
        let name = try XCTUnwrap(editor.review?.items.first { $0.attribute == .name })
        try editor.resolve(email.id, .source(XCTUnwrap(email.candidates.first?.id)))
        try editor.resolve(name.id, .manual("Manual Name"))
        let before = try XCTUnwrap(editor.draft?.answers)
        let emailField = try XCTUnwrap(editor.blanks(0).first { $0.id == email.overlay })
        let nameField = try XCTUnwrap(editor.blanks(0).first { $0.id == name.overlay })
        try editor.templates.save([emailField, nameField], page: page)
        editor.previewTemplate(0)
        editor.endPreview(apply: true)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.draft?.answers, before)

        editor.message = nil
        try editor.templates.save([emailField], page: page)
        editor.previewTemplate(0)
        editor.endPreview(apply: true)
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.blanks(0).map(\.role), [.email])
        XCTAssertNotEqual(editor.blanks(0).first?.id, emailField.id)
        XCTAssertEqual(editor.draft?.answers.overlays.map(\.text), ["Manual Name"])
        XCTAssertTrue(editor.review?.items.isEmpty == true)
        editor.undo()
        XCTAssertEqual(editor.draft?.answers, before)
    }

    func testScanRequiresReviewAndMapsRealFields() async throws {
        let url = try fixture("Scan")
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try await scan(reader)
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertEqual(editor.review?.items.count, 8)
        XCTAssertTrue(editor.review?.ready.isEmpty == true)
        let email = try XCTUnwrap(editor.review?.items.first { $0.attribute == .email })
        let page = try XCTUnwrap(reader.document.page(at: 0))
        func emailColor() throws -> NSColor {
            try XCTUnwrap(page.annotations.first { $0.contents == "maya@example.org" }?.fontColor)
        }
        let preview = try emailColor()
        try editor.resolve(email.id, .source(XCTUnwrap(email.candidates.first?.id)))
        XCTAssertEqual(editor.draft?.answers.overlays.first?.text, "maya@example.org")
        XCTAssertNotEqual(try emailColor(), preview)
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

    func testCorroborationAndConflictReasons() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(
            Profile(name: "Maya", notes: "City: Portland\nPostal code: SW1A 1AA\nCall me Maya Chen"),
            creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        func match(_ id: String, _ line: Int, _ value: String) throws -> FieldMatch {
            let field = try XCTUnwrap(plan.request.fields.first { plan.review.items[$0.item].id == id })
            return FieldMatch(field: field.id, source: line, value: value)
        }
        try editor.applyAutofill(
            plan, matches: [match("city", 1, "Portland"), match("fullName", 3, "Maya Chen")],
            included: plan.request.allIDs, engine: "Fixture")
        let review = try XCTUnwrap(editor.review)
        let city = try XCTUnwrap(review.items.first { $0.id == "city" })
        XCTAssertEqual(city.candidates.first?.model, "Fixture")
        XCTAssertEqual(city.state, .ready)
        let name = try XCTUnwrap(review.items.first { $0.id == "fullName" })
        XCTAssertEqual(name.candidates.first?.model, "Fixture")
        XCTAssertEqual(name.state, .conflict)
        editor.closeInspector()
        editor.select(.field("fullName"))
        XCTAssertEqual(editor.text, "Maya Chen")
        editor.update("Maya C")
        editor.update(" Maya Chen ")
        editor.finish(confirmRecovered: true)
        XCTAssertEqual(editor.inspector, .review)
        XCTAssertEqual(editor.selectedReviewID, name.id)
        XCTAssertNil(editor.draft?.answers.fields[name.id])
        var region = try XCTUnwrap(review.items.first { $0.id == "stateZip" })
        XCTAssertEqual(try XCTUnwrap(region.candidates.first).value, "SW1A 1AA")
        region.candidates[0].model = "Fixture"
        region.inferredCaption = true
        XCTAssertTrue(region.conflictReason.contains("postal code"))
        region.candidates[0].contextual = true
        XCTAssertTrue(region.conflictReason.contains("another person"))
        try editor.acceptReady()
        XCTAssertEqual(editor.draft?.answers.fields["city"], "Portland")
        XCTAssertNil(editor.draft?.answers.fields["fullName"])
        XCTAssertNil(editor.draft?.answers.fields["stateZip"])
    }

    func testApplyConfirmsOnlyTheDisplayedReadyAnswer() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: "Full name: Maya Chen"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [], note: "Email: once@example.org")
        editor.closeInspector()
        let email = try XCTUnwrap(editor.review?.ready.first { $0.id == "email" })
        editor.select(.field(email.id))
        editor.advance(1)
        editor.finish()
        editor.select(.field(email.id))
        editor.finish(cancel: true)
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)

        editor.select(.field(email.id))
        XCTAssertEqual(editor.text, "once@example.org")
        editor.update("once@example.or")
        editor.update("once@example.org")
        editor.finish()
        XCTAssertNil(editor.draft?.answers.fields[email.id])
        XCTAssertEqual(editor.proposal(email.id), "once@example.org")
        editor.select(.field(email.id))
        editor.finish(confirmRecovered: true)
        let draft = try XCTUnwrap(editor.draft)
        let accepted = try XCTUnwrap(draft.answers.review?.items.first { $0.id == email.id })
        XCTAssertTrue(accepted.confirmed && !accepted.manual && accepted.fromTemporary)
        XCTAssertEqual(accepted.chosen, email.candidates.first?.id)
        XCTAssertEqual(draft.answers.forOutput.fields, ["email": "once@example.org"])
        let data = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: .editable).render()
        let copy = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(Form.widgets(copy).first { $0.fieldName == "email" }?.widgetStringValue, "once@example.org")
        editor.undo()
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
        XCTAssertEqual(editor.proposal(email.id), "once@example.org")

        editor.select(.field("fullName"))
        var changed = profile
        changed.notes = "Full name: Maya Smith"
        try vault.save(changed)
        editor.finish(confirmRecovered: true)
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
    }

    func testFillNavigationCommitsOneUndoStepPerField() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [])
        func state(_ id: String) -> ReviewItem.State? {
            editor.review?.items.first { $0.id == id }?.state
        }
        editor.select(.field("fullName"))
        editor.update("Maya")
        editor.update("Maya Smith")
        editor.advance(1)
        XCTAssertEqual(state("fullName"), .confirmed)
        editor.select(.field("city"))
        editor.update("Seattle")
        editor.select(.field("street"))
        XCTAssertEqual(state("city"), .confirmed)
        editor.undo()
        XCTAssertEqual(state("city"), .ready)
        XCTAssertEqual(state("fullName"), .confirmed)
        editor.undo()
        XCTAssertEqual(state("fullName"), .ready)
        XCTAssertEqual(editor.proposal("fullName"), "Maya Chen")

        let field = try XCTUnwrap(editor.fields.first { field in
            let length = field.limit > 0 ? field.limit : 200
            return editor.review?.items.contains {
                $0.id == field.id && !editor.fits(String(repeating: "W", count: length), $0)
            } == true
        })
        editor.select(.field(field.id))
        editor.update(String(repeating: "W", count: field.limit > 0 ? field.limit : 200))
        editor.finish()
        XCTAssertTrue(editor.overflow)
        XCTAssertEqual(state(field.id), .conflict)
    }

    func testInterruptedFillStaysOutOfCopies() async throws {
        for fixtureName in ["Form", "Scan"] {
            let url = try fixture(fixtureName)
            let source = try Data(contentsOf: url)
            let vault = makeVault()
            let profile = try vault.save(Profile(name: fixtureName), creating: true)
            let reader = try open(url, vault: vault)
            defer { reader.close() }
            let editor = try XCTUnwrap(reader.editor)
            if fixtureName == "Scan" { try await scan(reader) }
            try editor.propose(profile: profile, referenceIDs: [], note: "Email: once@example.org")
            let name = try XCTUnwrap(editor.review?.items.first { $0.attribute == .name })
            try editor.resolve(name.id, .manual("Kept"))
            let email = try XCTUnwrap(editor.review?.items.first { $0.attribute == .email })
            XCTAssertEqual(email.candidates.first?.value, "once@example.org")
            let target = email.overlay.map(Editor.Target.text) ?? .field(email.id)
            if let id = email.overlay {
                editor.fill(try XCTUnwrap(editor.blanks(0).first { $0.id == id }), on: 0)
            } else {
                editor.select(target)
            }
            let partial = "once@example.or"
            editor.update(partial)
            let deadline = ContinuousClock.now + .seconds(5)
            while editor.dirty && !editor.saveFailed && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(editor.dirty)
            XCTAssertEqual(editor.target, target)

            // Reopen the autosave before the original window finishes the edit.
            let reopened = try open(url, vault: makeVault())
            defer { reopened.close() }
            let restored = try XCTUnwrap(reopened.editor)
            let draft = try XCTUnwrap(restored.draft)
            XCTAssertEqual(email.value(in: draft.answers), partial)
            XCTAssertEqual(restored.review?.items.first { $0.id == email.id }?.state, .conflict)
            XCTAssertNil(try JSONEncoder().encode(draft).range(of: Data("once@example.org".utf8)))
            XCTAssertTrue(reopened.view.blocksPrinting)
            XCTAssertFalse(reopened.view.blockOutput?() == true)
            try checkInterruptedOutput(source, draft: draft, email: email, partial: partial)
            if let id = email.overlay {
                XCTAssertThrowsError(try restored.refreshAutofill()) { error in
                    XCTAssertEqual(error as? AutofillError, .unavailableFields)
                }
                try await scan(reopened)
                restored.chosen = id
                let fields = restored.blanks(0)
                restored.changeLayout(fields.filter { $0.id != id }, on: 0)
                XCTAssertNotNil(restored.message)
                XCTAssertEqual(restored.draft?.answers, draft.answers)
                restored.message = nil
                restored.templates = TemplateStore(folder: root.appendingPathComponent("templates")) { [key] _ in key }
                let replacement = try XCTUnwrap(fields.first { $0.id != id && $0.id != name.overlay })
                try restored.templates.save([replacement], page: XCTUnwrap(reopened.scans?.pages[0]))
                restored.previewTemplate(0)
                restored.endPreview(apply: true)
                XCTAssertEqual(restored.chosen, id)
                XCTAssertNotNil(restored.message)
                XCTAssertEqual(restored.draft?.answers, draft.answers)
            }
            try restored.refreshAutofill()
            XCTAssertEqual(restored.review?.items.first { $0.id == email.id }?.state, .conflict)
            restored.select(target)
            XCTAssertEqual(restored.text, partial)
            if email.overlay == nil {
                restored.update("once@example.org")
                restored.finish()
            } else {
                restored.finish()
                XCTAssertTrue(reopened.view.blocksPrinting)
                try restored.resolve(email.id, .manual("once@example.org"))
            }
            let completed = try XCTUnwrap(restored.draft)
            XCTAssertEqual(restored.review?.items.first { $0.id == email.id }?.state, .confirmed)
            XCTAssertFalse(reopened.view.blocksPrinting)
            XCTAssertNotEqual(try previewDigest(source, completed), try previewDigest(source, draft))
            let flat = try ExportJob(source: source, draft: completed, kind: .flat).render()
            XCTAssertTrue(PDFDocument(data: flat)?.string?.contains("once@example.org") == true)
            for item in try XCTUnwrap(restored.review?.pending) { try restored.resolve(item.id, .skip) }
            XCTAssertEqual(restored.learningItems.map(\.id), [name.id])
        }
    }

    private func previewDigest(_ source: Data, _ draft: Draft) throws -> Data {
        var marked = draft
        marked.answers.redactions = [RedactionRegion(page: 0, bounds: CGRect(x: 10, y: 10, width: 20, height: 20))]
        let copy = try RedactedPDF.build(source: source, draft: marked, version: UUID())
        return try XCTUnwrap(copy.proofs.first?.digest)
    }

    private func checkInterruptedOutput(_ source: Data, draft: Draft, email: ReviewItem, partial: String) throws {
        let editable = try ExportJob(source: source, draft: draft, kind: .editable).render()
        let copy = try XCTUnwrap(PDFDocument(data: editable))
        let page = try XCTUnwrap(copy.page(at: 0))
        let values = Form.widgets(copy).compactMap(\.widgetStringValue) + page.annotations.compactMap(\.contents)
        XCTAssertFalse(values.contains(partial))
        XCTAssertTrue(values.contains("Kept"))

        // An omitted overlay must not suppress the underlying OCR line either.
        let unit = draft.answers.layouts?[0]?.first { $0.id == email.overlay }?.unit
        let lines = unit.map { [ScanLine(text: "Original", confidence: 1, unit: $0)] } ?? []
        let scanPage = ScanPage(
            crop: page.bounds(for: .cropBox), rotation: 0, fingerprint: Data(), lines: lines, fields: [], widgets: [])
        let searchable = try SearchablePDF(source: source, digest: draft.digest, pages: [0: scanPage], draft: draft).render()
        if email.overlay != nil { XCTAssertTrue(PDFDocument(data: searchable)?.string?.contains("Original") == true) }
        let flat = try ExportJob(source: source, draft: draft, kind: .flat).render()
        for data in [flat, searchable] {
            let text = try XCTUnwrap(PDFDocument(data: data)?.string)
            XCTAssertFalse(text.contains(partial))
            XCTAssertTrue(text.contains("Kept"))
        }
        var clean = draft
        email.put("", in: &clean.answers)
        XCTAssertEqual(try previewDigest(source, draft), try previewDigest(source, clean))
    }

    func testUndoRecoversCommittedAnswerAfterInterruptedReplacement() throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [])
        try editor.resolve("city", .manual("Madrid"))
        editor.select(.field("city"))
        editor.update("Par")
        XCTAssertTrue(editor.flush())

        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertNil(restored.draft?.answers.forOutput.fields["city"])
        var source = SaveSource(url: url, stamp: try SourceStamp(url), count: 1)
        source.draft = restored.draft
        XCTAssertNil(source.appliedDraft)
        restored.select(.field("city"))
        restored.advance(1)
        restored.finish()
        XCTAssertNil(restored.draft?.answers.forOutput.fields["city"])
        restored.select(.field("city"))
        restored.finish(confirmRecovered: true)
        XCTAssertEqual(restored.draft?.answers.forOutput.fields["city"], "Par")
        restored.undo()
        XCTAssertNil(restored.draft?.answers.forOutput.fields["city"])
        restored.undo()
        XCTAssertEqual(restored.draft?.answers.forOutput.fields["city"], "Madrid")
        restored.undo(redo: true)
        XCTAssertEqual(restored.draft?.answers.fields["city"], "Par")
        XCTAssertNil(restored.draft?.answers.forOutput.fields["city"])
        restored.select(.field("city"))
        restored.update("Paris")
        restored.finish(cancel: true)
        XCTAssertEqual(restored.draft?.answers.fields["city"], "Par")
        XCTAssertNil(restored.draft?.answers.forOutput.fields["city"])
        restored.select(.field("city"))
        restored.update("Paris")
        restored.finish()
        XCTAssertTrue(restored.flush())
        XCTAssertEqual(try restored.store.restore()?.0.answers.forOutput.fields["city"], "Paris")
    }

    func testWhitespaceLeavesRequiredAnswerBlank() throws {
        let form = try XCTUnwrap(PDFDocument(url: try fixture()))
        let email = try XCTUnwrap(Form.widgets(form).first { $0.fieldName == "email" })
        email.setValue(2, forAnnotationKey: .widgetFieldFlags)
        let url = root.appendingPathComponent("Required.pdf")
        try XCTUnwrap(form.dataRepresentation()).write(to: url)
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.propose(profile: profile, referenceIDs: [], note: "Email: once@example.org")
        editor.select(.field("email"))
        editor.update("   ")
        editor.finish()
        XCTAssertEqual(editor.requiredBlanks, 1)
        XCTAssertEqual(editor.review?.items.first { $0.id == "email" }?.state, .missing)
        let draft = try XCTUnwrap(editor.draft)
        let data = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: .editable).render()
        let copy = try XCTUnwrap(PDFDocument(data: data))
        let field = try XCTUnwrap(Form.widgets(copy).first { $0.fieldName == "email" })
        XCTAssertEqual(field.widgetStringValue ?? "", "")
    }

    func testTemporaryFillEditStaysOutOfLearningAfterRelaunch() throws {
        try checkTemporaryFact(manual: true)
    }

    func testTemporaryFactsStayOutOfLearningAfterRelaunch() throws {
        try checkTemporaryFact(manual: false)
    }

    func testPaddedTemporaryFillEditStaysOutOfLearningAfterRelaunch() throws {
        try checkTemporaryFact(manual: true, value: " ABC 123 ")
    }

    private func checkTemporaryFact(manual: Bool, value: String = "ABC 123") throws {
        let url = try fixture()
        let vault = makeVault()
        let profile = try vault.save(Profile(name: "Maya", notes: notes), creating: true)
        let reader = try open(url, vault: vault)
        let editor = try XCTUnwrap(reader.editor)
        // Two competing temporary facts leave no preview. Typing one is a genuine manual entry.
        let note = manual ? "My plate is ABC 123.\nMy plate is DEF 456." : "My plate is ABC 123."
        try editor.propose(profile: profile, referenceIDs: [], note: note)
        if manual {
            XCTAssertNil(editor.proposal("plate"))
            editor.select(.field("plate"))
            editor.update(value)
            editor.finish()
            XCTAssertEqual(editor.review?.items.first { $0.id == "plate" }?.manual, true)
            XCTAssertTrue(editor.review?.items.first { $0.id == "plate" }?.fromTemporary == true)
        }
        try editor.acceptReady()
        XCTAssertTrue(editor.review?.pending.isEmpty == true)
        XCTAssertTrue(editor.learningItems.isEmpty)
        XCTAssertTrue(editor.flush())
        reader.close()
        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertEqual(restored.draft?.answers.fields["plate"], value)
        XCTAssertTrue(restored.reviewIsCurrent)
        XCTAssertTrue(restored.learningItems.isEmpty)
        let encoded = try JSONEncoder().encode(restored.draft)
        XCTAssertNil(encoded.range(of: Data("My plate is".utf8)))
        try restored.resolve("plate", .manual("ABC 123"))
        XCTAssertEqual(restored.review?.items.first { $0.id == "plate" }?.manual, manual)
        XCTAssertTrue(restored.learningItems.isEmpty)
        let excluded = Editor.LearningApproval(
            profileID: profile.id, profileRevision: profile.revision, editToken: profile.editToken,
            editVersion: restored.editVersion, fieldID: "plate", value: "ABC 123")
        XCTAssertThrowsError(try restored.learn([excluded]))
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
        XCTAssertEqual(restored.review?.items.first { $0.id == "fullName" }?.confirmed, true)
        XCTAssertThrowsError(try restored.resolve("street", .source(oldFact.id)))
        var edited = profile
        edited.name = "Unsaved name"
        try restored.vault.delete(edited)
        restored.profileDidChange()
        XCTAssertNil(restored.proposal("street"))
        XCTAssertThrowsError(try restored.acceptReady())
    }

    func testCancelRepositionKeepsSignedDraftAndExport() throws {
        let url = try fixture("Scan")
        let reader = try open(url, vault: makeVault())
        let editor = try XCTUnwrap(reader.editor)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        editor.openInspector(.sign)
        var original = try mark()
        original.date = "12/17/26"
        editor.previewMark(original)
        try editor.approveMark()
        XCTAssertTrue(editor.flush())

        editor.repositionMark(original)
        XCTAssertTrue(editor.click(page: page, at: CGPoint(x: 120, y: 300)))
        XCTAssertTrue(reader.view.blocksPrinting)
        let candidate = try XCTUnwrap(editor.pendingMark)
        XCTAssertTrue(editor.draft?.signatures == [original])
        XCTAssertFalse(editor.dirty)
        let ink = page.annotations.filter { $0.type == "Ink" }
        XCTAssertEqual(ink.map(\.bounds), [candidate.bounds])
        XCTAssertEqual(ink.first?.shouldPrint, false)
        XCTAssertEqual(page.annotations.filter { $0.contents == original.date }.map(\.bounds), [candidate.dateBounds])
        editor.clearMarkPreview()
        XCTAssertNil(editor.pendingMark)
        XCTAssertFalse(reader.view.blocksPrinting)
        XCTAssertFalse(editor.canUndo)
        XCTAssertEqual(page.annotations.filter { $0.type == "Ink" }.map(\.bounds), [original.bounds])
        XCTAssertEqual(page.annotations.filter { $0.contents == original.date }.map(\.bounds), [original.dateBounds])
        XCTAssertTrue(editor.flush())
        reader.close()

        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        let draft = try XCTUnwrap(reopened.editor?.draft)
        XCTAssertTrue(draft.signatures == [original])
        let data = try ExportJob(source: Data(contentsOf: url), draft: draft, kind: .editable).render()
        let annotations = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)?.annotations)
        XCTAssertEqual(annotations.filter { $0.type == "Ink" }.map(\.bounds), [original.bounds])
        XCTAssertEqual(annotations.filter { $0.contents == original.date }.count, 1)
    }

    func testRepositionDuringAutosaveSurvivesEscapeAndInspectorDismissal() async throws {
        let url = try fixture("Scan")
        let reader = try open(url, vault: makeVault())
        let editor = try XCTUnwrap(reader.editor)
        editor.openInspector(.sign)
        var original = try mark()
        original.date = "12/17/26"
        editor.previewMark(original)
        try editor.approveMark()
        editor.repositionMark(original)
        var candidate = original
        candidate.bounds.origin.y += 100
        candidate.date = nil
        editor.previewMark(candidate)
        let deadline = ContinuousClock.now + .seconds(5)
        while editor.dirty && !editor.saveFailed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(editor.dirty)
        XCTAssertTrue(editor.pendingMark == candidate)
        XCTAssertTrue(try editor.store.restore()?.0.signatures == [original])
        editor.escapeInspector()
        XCTAssertNil(editor.pendingMark)
        XCTAssertTrue(editor.draft?.signatures == [original])
        editor.openInspector(.sign)
        editor.repositionMark(original)
        editor.previewMark(candidate)
        editor.closeInspector()
        XCTAssertNil(editor.pendingMark)
        XCTAssertTrue(editor.draft?.signatures == [original])
        XCTAssertTrue(editor.flush())
        reader.close()

        let reopened = try open(url, vault: makeVault())
        defer { reopened.close() }
        XCTAssertTrue(reopened.editor?.draft?.signatures == [original])
    }

    func testRepositionRejectsOtherInkAndDateThenReplacesOnlyOriginal() throws {
        let url = try fixture("Scan")
        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        editor.openInspector(.sign)
        var first = try mark()
        first.date = "12/17/26"
        var second = try mark()
        second.bounds.origin = CGPoint(x: 210, y: 200)
        second.date = "12/18/26"
        for mark in [first, second] {
            editor.previewMark(mark)
            try editor.approveMark()
        }
        XCTAssertTrue(editor.flush())
        editor.repositionMark(first)
        for x in [second.bounds.minX, second.dateBounds.minX, second.bounds.minX - 200] {
            XCTAssertTrue(editor.click(page: page, at: CGPoint(x: x, y: second.bounds.minY)))
            let candidate = try XCTUnwrap(editor.pendingMark)
            XCTAssertEqual(candidate.bounds.minX, x)
            if x == second.dateBounds.minX {
                XCTAssertFalse(candidate.placementBounds.intersects(second.bounds))
                XCTAssertTrue(candidate.bounds.intersects(second.dateBounds))
            } else if x < second.bounds.minX {
                XCTAssertFalse(candidate.bounds.intersects(second.placementBounds))
                XCTAssertTrue(candidate.dateBounds.intersects(second.bounds))
            }
            XCTAssertThrowsError(try editor.approveMark()) {
                XCTAssertEqual($0 as? CopyError, .overlappingMark)
            }
            XCTAssertTrue(editor.draft?.signatures == [first, second])
            XCTAssertFalse(editor.dirty)
            XCTAssertEqual(page.annotations.filter { $0.type == "Ink" }.count, 2)
        }
        var moved = first
        moved.bounds.origin.x += 10
        XCTAssertTrue(editor.click(page: page, at: moved.bounds.origin))
        try editor.approveMark()
        XCTAssertNil(editor.pendingMark)
        XCTAssertTrue(editor.draft?.signatures == [moved, second])
        XCTAssertFalse(reader.view.blocksPrinting)
        XCTAssertEqual(page.annotations.filter { $0.type == "Ink" }.map(\.bounds), [moved.bounds, second.bounds])
        XCTAssertTrue(editor.flush())
        XCTAssertTrue(try editor.store.restore()?.0.signatures == [moved, second])
        editor.removeMark(moved)
        XCTAssertTrue(editor.flush())
        XCTAssertTrue(try editor.store.restore()?.0.signatures == [second])
        XCTAssertNil(editor.signatureWarning)
    }

    func testCancelTypingRestoresAnswersButKeepsSignatureRevoked() throws {
        try checkCanceledTyping(afterSave: false)
        try checkCanceledTyping(afterSave: true)
    }

    private func checkCanceledTyping(afterSave: Bool) throws {
        let url = try fixture("Scan")
        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        editor.openInspector(.sign)
        editor.previewMark(try mark())
        try editor.approveMark()
        if afterSave { XCTAssertTrue(editor.flush()) }
        editor.closeInspector()
        editor.place()
        XCTAssertTrue(editor.click(page: page, at: CGPoint(x: 120, y: 300)))
        XCTAssertTrue(editor.signatureWarning?.contains("Escape") == true)
        editor.update("X")
        XCTAssertNil(editor.draft?.signatures)
        editor.finish(cancel: true)
        XCTAssertTrue(editor.signatureWarning?.contains("Undo") == true)
        XCTAssertFalse(editor.canUndo)
        XCTAssertTrue(editor.flush())
        let saved = try XCTUnwrap(editor.store.restore()?.0)
        XCTAssertEqual(saved.answers, Answers())
        XCTAssertNil(saved.signatures)
        XCTAssertEqual(saved.signatureRemoved, true)
        XCTAssertFalse(page.annotations.contains { $0.type == "Ink" })
        try editor.discard()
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

    func testRepeatedWidgetsOnOnePageKeepTheirOwnBounds() throws {
        let form = try XCTUnwrap(PDFDocument(url: fixture()))
        let short = try XCTUnwrap(Form.widgets(form).first { $0.fieldName == "plate" })
        short.fieldName = "fullName"
        short.bounds.size.width = 36
        let url = root.appendingPathComponent("Shared.pdf")
        try XCTUnwrap(form.dataRepresentation()).write(to: url)
        let reader = try open(url, vault: makeVault())
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let widgets = try XCTUnwrap(reader.document.page(at: 0)).annotations.filter { $0.fieldName == "fullName" }
        XCTAssertEqual(widgets.count, 2)
        editor.select(.field("fullName"))
        editor.update("Maya Chen")
        XCTAssertTrue(editor.overflow)
        editor.update("Jo")
        XCTAssertFalse(editor.overflow)
        XCTAssertEqual(widgets.map(\.widgetStringValue), ["Jo", "Jo"])
        editor.undo()
        XCTAssertTrue(widgets.allSatisfy { ($0.widgetStringValue ?? "").isEmpty })
    }

    func testAutofillPreviewPreservesOriginalColorsAndAvoidsUnchangedRewrites() throws {
        let sample = try fixture()
        let form = PDFDocument()
        let colors: [[String: NSColor]] = [
            ["fullName": .systemRed, "plate": .systemOrange, "street": .systemPurple],
            ["fullName": .systemGreen, "city": .systemBrown],
        ]
        for (pageIndex, map) in colors.enumerated() {
            let page = try XCTUnwrap(PDFDocument(url: sample)?.page(at: 0))
            for w in page.annotations where w.type == "Widget" {
                if let color = w.fieldName.flatMap({ map[$0] }) { w.fontColor = color }
                else if pageIndex == 1 || w.fieldName == "city" { page.removeAnnotation(w) }
            }
            form.insert(page, at: pageIndex)
        }
        let url = root.appendingPathComponent("Colors.pdf")
        try XCTUnwrap(form.dataRepresentation()).write(to: url)

        let vault = makeVault()
        let maya = try vault.save(
            Profile(name: "Maya", notes: "Full name: Maya Chen\nCity: Seattle\nStreet address: 42 Cedar Lane",
                    references: [old]),
            creating: true)
        let elena = try vault.save(Profile(name: "Elena", notes: "Full name: Elena Vega\nCity: Portland"), creating: true)
        let reader = try open(url, vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        func widget(_ page: Int, _ name: String) throws -> PDFAnnotation {
            try XCTUnwrap(reader.document.page(at: page)?.annotations.first { $0.fieldName == name })
        }
        let name0 = try widget(0, "fullName"), name1 = try widget(1, "fullName")
        let plate = try widget(0, "plate"), street = try widget(0, "street"), city = try widget(1, "city")
        let widgets = [name0, name1, plate, street, city]
        let originals = try widgets.map { try XCTUnwrap($0.fontColor) }
        XCTAssertNotEqual(originals[0], originals[1])

        try editor.propose(profile: maya, referenceIDs: [old.id])
        XCTAssertEqual([name0, name1, city].map(\.widgetStringValue), ["Maya Chen", "Maya Chen", "Seattle"])
        XCTAssertNotEqual(name0.fontColor, originals[0])
        XCTAssertNotEqual(name1.fontColor, originals[1])
        XCTAssertEqual([plate.fontColor, street.fontColor], [originals[2], originals[3]])

        city.fontColor = .magenta
        let sentinel = try XCTUnwrap(city.fontColor)
        editor.select(.field("plate"))
        editor.update("ABC-123")
        editor.finish()
        XCTAssertEqual(plate.widgetStringValue, "ABC-123")
        XCTAssertEqual(plate.fontColor, originals[2])
        XCTAssertEqual(city.fontColor, sentinel)

        try editor.propose(profile: elena, referenceIDs: [])
        XCTAssertEqual([name0, name1, city].map(\.widgetStringValue), ["Elena Vega", "Elena Vega", "Portland"])
        XCTAssertEqual(city.fontColor, sentinel)
        let candidate = try XCTUnwrap(editor.review?.items.first { $0.id == "city" }?.candidates.first)
        try editor.resolve("city", .source(candidate.id))
        XCTAssertEqual(city.fontColor, originals[4])

        try editor.discard()
        XCTAssertEqual(widgets.compactMap(\.fontColor), originals)
        XCTAssertTrue([name0, name1, plate, city].allSatisfy { ($0.widgetStringValue ?? "").isEmpty })
    }

    func testProvisionalPreviewsBlockPrintingAndDisableScanOverlayPrint() async throws {
        let vault = makeVault()
        let conflict = try vault.save(Profile(name: "Conflict", notes: "Street address: 42 Cedar Lane", references: [old]), creating: true)
        var maya = try vault.save(Profile(name: "Maya", notes: "Full name: Maya Chen"), creating: true)
        let reader = try open(try fixture("Form"), vault: vault)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let name = try XCTUnwrap(reader.document.page(at: 0)?.annotations.first { $0.fieldName == "fullName" })

        try editor.propose(profile: conflict, referenceIDs: [old.id])
        XCTAssertFalse(reader.view.blocksPrinting)
        try editor.propose(profile: maya, referenceIDs: [])
        XCTAssertTrue(reader.view.blocksPrinting && name.shouldPrint)
        editor.inspector = .redact
        XCTAssertFalse(reader.view.blocksPrinting)
        editor.inspector = .review
        XCTAssertTrue(reader.view.blocksPrinting)
        maya.notes = "Full name: Maya Lin"
        maya = try vault.save(maya)
        editor.profileDidChange()
        XCTAssertFalse(reader.view.blocksPrinting)
        try editor.propose(profile: maya, referenceIDs: [])
        try editor.acceptReady()
        XCTAssertFalse(reader.view.blocksPrinting)
        editor.undo()
        XCTAssertTrue(reader.view.blocksPrinting)
        try editor.discard()
        XCTAssertFalse(reader.view.blocksPrinting)

        let scanReader = try open(try fixture("Scan"), vault: vault)
        defer { scanReader.close() }
        try await scan(scanReader)
        let scanEditor = try XCTUnwrap(scanReader.editor)
        try scanEditor.propose(profile: maya, referenceIDs: [])
        let scanPage = try XCTUnwrap(scanReader.document.page(at: 0))
        XCTAssertEqual(scanPage.annotations.first { $0.userName == "PDFern" && $0.contents == "Maya Lin" }?.shouldPrint, false)
        XCTAssertTrue(scanReader.view.blocksPrinting)
        let item = try XCTUnwrap(scanEditor.review?.items.first { $0.previewValue == "Maya Lin" })
        try scanEditor.resolve(item.id, .source(try XCTUnwrap(item.candidates.first?.id)))
        XCTAssertEqual(scanPage.annotations.first { $0.userName == "PDFern" && $0.contents == "Maya Lin" }?.shouldPrint, true)
        XCTAssertFalse(scanReader.view.blocksPrinting)
    }
}
