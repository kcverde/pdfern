import CryptoKit
import PDFKit
import XCTest

@testable import PDFern

@MainActor
final class AutofillAITests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)
    let natural = "Maya Chen born April 18 1991\ni live on Garden Lane 8, 456, 12345 Sampleton"

    func fixture(notes: String) throws -> (Reader, Editor, Profile) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-Form", withExtension: "pdf"))
        let vault = ProfileVault(file: root.appendingPathComponent("profiles")) { [key] _ in key }
        let profile = try vault.save(Profile(name: "Applicant", notes: notes), creating: true)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in key }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, profileVault: vault)
        reader.editor = editor
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return (reader, editor, profile)
    }

    func testAutofillModelsStaySeparateByProvider() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AutofillSettings.saveModel("model-a", for: .openAI, defaults: defaults)
        AutofillSettings.saveModel("model-b", for: .gemini, defaults: defaults)
        AutofillSettings.saveModel("ignored", for: .device, defaults: defaults)
        XCTAssertEqual(AutofillSettings.model(for: .openAI, defaults: defaults), "model-a")
        XCTAssertEqual(AutofillSettings.model(for: .gemini, defaults: defaults), "model-b")
        XCTAssertEqual(AutofillSettings.model(for: .anthropic, defaults: defaults), "")
        XCTAssertEqual(AutofillSettings.model(for: .device, defaults: defaults), "")
        XCTAssertFalse(Provider.device.hasSavedKey)
        XCTAssertFalse(Provider.excerpts.hasSavedKey)
    }

    func testCloudGroupConsentKeepsUncheckedLinesOutOfPrompt() {
        let file = ReferenceFile(
            name: "ID · line 7.pdf", pages: [
                .init(text: "first\nsecond", recognized: false), .init(text: "third", recognized: false),
            ])
        let request = AutofillRequest(
            items: [], profile: Profile(name: "Demo", notes: "private\nnotes"), referenceIDs: [],
            session: [file], note: "temporary")
        let groups = request.sourceGroups
        guard groups.count == 4 else { return XCTFail("Expected four source groups") }
        XCTAssertEqual(groups.map(\.title), [
            "Profile notes", "This form", "ID · line 7.pdf · page 1", "ID · line 7.pdf · page 2",
        ])
        var included = Set<Int>()
        XCTAssertEqual(request.prompt(including: included), "Fields:\n\nSources:\n")
        included.formUnion(groups[2].ids)
        XCTAssertEqual(request.prompt(including: included), "Fields:\n\nSources:\n4 first\n5 second")
        included = request.allIDs
        included.subtract(groups[0].ids)
        included.remove(5)
        XCTAssertEqual(request.prompt(including: included), "Fields:\n\nSources:\n3 temporary\n4 first\n6 third")
    }

    func testDuplicateReferenceNamesKeepSeparateConsentAndPageOrder() {
        let saved = ReferenceFile(name: "ID.pdf", pages: [
            .init(text: "saved first\nextra", recognized: false), .init(text: "saved second", recognized: false),
        ])
        let temporary = ReferenceFile(name: "ID.pdf", pages: [
            .init(text: "temporary first", recognized: false), .init(text: "temporary second", recognized: false),
        ])
        let request = AutofillRequest(
            items: [], profile: Profile(name: "Demo", references: [saved]), referenceIDs: [saved.id],
            session: [temporary], note: "")
        let groups = request.sourceGroups
        XCTAssertEqual(groups.map(\.id), [1, 3, 4, 5])
        XCTAssertEqual(groups.map(\.temporary), [false, false, true, true])
        XCTAssertEqual(groups.map(\.ids), [[1, 2], [3], [4], [5]])
        XCTAssertEqual(groups.flatMap(\.lines).map(\.id), request.sources.map(\.id))
        XCTAssertFalse(request.prompt(including: groups.first?.ids ?? []).contains("temporary"))
    }

    func testAdjacentSavedAndTemporaryPagesWithSameTitleStaySeparate() {
        let saved = ReferenceFile(name: "ID.pdf", pages: [.init(text: "saved", recognized: false)])
        let temporary = ReferenceFile(name: "ID.pdf", pages: [.init(text: "\ntemporary", recognized: false)])
        let request = AutofillRequest(
            items: [], profile: Profile(name: "Demo", references: [saved]), referenceIDs: [saved.id],
            session: [temporary], note: "")
        XCTAssertEqual(request.sourceGroups.map(\.ids), [[1], [2]])
        let plain = AutofillRequest.Source(id: 3, label: "Plain", text: "text", temporary: false)
        XCTAssertNil(plain.lineNumber)
        XCTAssertEqual(plain.origin, "Plain")
    }

    func testPreferredProviderRoundTrip() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(AutofillSettings.preferredProvider(defaults: defaults).cloud)
        AutofillSettings.saveProvider(.gemini, defaults: defaults)
        XCTAssertEqual(AutofillSettings.preferredProvider(defaults: defaults), .gemini)
        AutofillSettings.saveProvider(.excerpts, defaults: defaults)
        XCTAssertEqual(AutofillSettings.preferredProvider(defaults: defaults), .excerpts)
    }

    func testNoEligibleFieldsPreservesPartialScanNotice() throws {
        let (reader, editor, profile) = try fixture(notes: natural)
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        let request = AutofillRequest(items: [], profile: profile, referenceIDs: [], session: [], note: "")
        let partial = Editor.AutofillPlan(
            request: request, answers: plan.answers, review: plan.review, editVersion: plan.editVersion,
            partialScan: true, scanVersion: plan.scanVersion, documentID: plan.documentID)
        let local = partial.localResult(for: .device)
        XCTAssertEqual(local.review.engine, "Basic matching · no AI-eligible fields")
        try editor.applyAutofill(local, matches: [], included: [], engine: nil)
        XCTAssertEqual(
            editor.review?.engine,
            "Basic matching · no AI-eligible fields · partial scan. Run again after recognition.")
    }

    func testSkippedAIReasonSurvivesOpeningReview() throws {
        let (reader, editor, profile) = try fixture(notes: "")
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        XCTAssertNil(plan.localResult(for: .excerpts).review.engine)
        let local = plan.localResult(for: .openAI)
        XCTAssertEqual(local.review.engine, plan.localResult(for: .device).review.engine)
        try editor.applyAutofill(local, matches: [], included: [], engine: nil)
        XCTAssertTrue(editor.review?.engine?.hasPrefix("Basic matching · no source notes for AI") == true)
    }

    func testNaturalNotesWithoutModel() throws {
        let (reader, editor, profile) = try fixture(notes: natural)
        defer { reader.close() }
        try editor.propose(profile: profile, referenceIDs: [])
        let review = try XCTUnwrap(editor.review)
        func value(_ id: String) -> String? { review.items.first { $0.id == id }?.candidates.first?.value }
        XCTAssertEqual(value("fullName"), "Maya Chen")
        XCTAssertEqual(value("dateOfBirth"), "04/18/1991")
        XCTAssertEqual(value("street"), "Garden Lane 8, 456")
        XCTAssertEqual(value("city"), "Sampleton")
        XCTAssertEqual(value("stateZip"), "12345")
        XCTAssertEqual(editor.proposal("street"), "Garden Lane 8, 456")
        XCTAssertEqual(review.items.first { $0.id == "stateZip" }?.state, .conflict)
        XCTAssertNil(value("phone"))
        XCTAssertNil(value("email"))
        XCTAssertNil(value("plate"))
    }

    func testLiveAppleMatchingOnFictionalForm() async throws {
        guard AutofillRequest.deviceAvailable else { throw XCTSkip("No Apple model on this Mac") }
        let (reader, editor, profile) = try fixture(notes: natural)
        defer { reader.close() }
        editor.openInspector(.setup)
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        let matches = try await plan.request.onDevice()
        try editor.applyAutofill(
            plan, matches: matches, included: plan.request.allIDs, engine: "Apple Intelligence")
        let review = try XCTUnwrap(editor.review)
        let ai = review.items.filter { $0.candidates.contains { $0.model != nil } }
        print("Fictional form AI evidence", ai.map(\.label))
        XCTAssertFalse(ai.isEmpty)
        for id in ["fullName", "dateOfBirth", "city", "street"] {
            XCTAssertNotNil(editor.proposal(id), id)
        }
        XCTAssertNil(editor.proposal("stateZip"))
        XCTAssertEqual(review.items.first { $0.id == "stateZip" }?.candidates.first?.value, "12345")
        for id in ["email", "phone", "plate"] {
            XCTAssertTrue(review.items.first { $0.id == id }?.candidates.isEmpty == true)
        }
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
        XCTAssertEqual(review.items.first { $0.id == "dateOfBirth" }?.candidates.first?.value, "04/18/1991")
        XCTAssertNil(editor.draft?.signatures)
    }

    func testVerifiedOnlyAndNoBulkApproval() throws {
        let (reader, editor, profile) = try fixture(
            notes: "Applicant goes by Maya Chen.\nTemporary residence in Sampleton.")
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        let matches = [
            FieldMatch(field: 1, source: 1, value: "Maya Chen"),
            FieldMatch(field: 3, source: 1, value: "gardenlane8@example.com"),
            FieldMatch(field: 4, source: 1, value: "+1234567890"),
            FieldMatch(field: 6, source: 2, value: "Sampleton"),
            FieldMatch(field: 8, source: 2, value: "ABC123"),
            FieldMatch(field: 99, source: 1, value: "Maya Chen"),
            FieldMatch(field: 5, source: 99, value: "Maya Chen"),
            FieldMatch(field: 1, source: 1, value: "aya"),
        ]
        try editor.applyAutofill(plan, matches: matches, included: [1], engine: "Test")
        XCTAssertEqual(editor.proposal("fullName"), "Maya Chen")
        XCTAssertEqual(editor.review?.items.flatMap(\.candidates).map(\.value), ["Maya Chen"])
        XCTAssertTrue(editor.review?.ready.isEmpty == true)
        try editor.acceptReady()
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
        let item = try XCTUnwrap(editor.review?.items.first { $0.id == "fullName" })
        try editor.resolve(item.id, .source(XCTUnwrap(item.candidates.first?.id)))
        XCTAssertEqual(editor.draft?.answers.fields["fullName"], "Maya Chen")
        XCTAssertThrowsError(try editor.applyAutofill(plan, matches: matches, included: [1], engine: "Test"))
    }

    func testLateResultCannotOverwriteEditOrChangedProfile() throws {
        let (reader, editor, profile) = try fixture(notes: natural)
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        editor.select(.field("fullName"))
        editor.update("Manual")
        editor.finish()
        XCTAssertThrowsError(try editor.applyAutofill(plan, matches: [], included: [], engine: "Test"))
        XCTAssertEqual(editor.draft?.answers.fields["fullName"], "Manual")
        let changed = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        XCTAssertFalse(changed.request.fields.contains { $0.label == "Full name" })
        var updated = profile
        updated.notes += "\nCity: New Town"
        try editor.vault.save(updated)
        XCTAssertThrowsError(try editor.applyAutofill(changed, matches: [], included: [], engine: "Test"))
        XCTAssertNil(editor.review)
    }

    func testCloudAndSessionBoundaries() throws {
        let (reader, editor, profile) = try fixture(notes: "Applicant goes by Maya Chen.\nOmit this line.")
        defer { reader.close() }
        let temporary = ReferenceFile(
            name: "private.pdf", pages: [.init(text: "Vehicle tag ZZZ 567", recognized: false)])
        let plan = try editor.prepareAutofill(
            profile: profile, referenceIDs: [], session: [temporary], note: "")
        let prompt = plan.request.prompt(including: [3])
        XCTAssertTrue(prompt.contains("Vehicle tag ZZZ 567"))
        for secret in ["Maya", "Omit", "private.pdf", "Signature", "Applicant"] {
            XCTAssertFalse(prompt.contains(secret))
        }
        for provider in [Provider.openAI, .gemini, .anthropic] {
            let request = try provider.request(
                prompt: prompt, model: "test-model", key: "test-key",
                instructions: AutofillRequest.cloudInstructions)
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(body.contains("matches"))
            XCTAssertFalse(body.contains("test-key"))
            XCTAssertFalse(body.contains("Maya"))
        }
        let matches = try AutofillRequest.decode(#"{"matches":[{"field":8,"source":3,"value":"ZZZ 567"}]}"#)
        try editor.applyAutofill(plan, matches: matches, included: [3], engine: "Test")
        let item = try XCTUnwrap(editor.review?.items.first { $0.id == "plate" })
        XCTAssertTrue(item.candidates.first?.temporary == true)
        XCTAssertTrue(editor.flush())
        let restored = try XCTUnwrap(editor.store.restore()?.0)
        let encoded = String(decoding: try JSONEncoder().encode(restored), as: UTF8.self)
        XCTAssertFalse(encoded.contains("ZZZ 567"))
        XCTAssertFalse(encoded.contains("private.pdf"))
    }

    func testOnDeviceFindsEvidenceBeyondBasicRules() async throws {
        guard AutofillRequest.deviceAvailable else { throw XCTSkip("No Apple model on this Mac") }
        let (reader, editor, profile) = try fixture(
            notes: "The applicant goes by Elena Vega. Her home city is Granada.")
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        XCTAssertTrue(plan.review.items.flatMap(\.candidates).isEmpty)
        let matches = try await plan.request.onDevice()
        try editor.applyAutofill(
            plan, matches: matches, included: plan.request.allIDs, engine: "Apple Intelligence")
        let name = editor.proposal("fullName")
        let city = editor.proposal("city")
        print("Fictional prose: name matched", name == "Elena Vega", "city matched", city == "Granada")
        XCTAssertTrue(name == "Elena Vega" || city == "Granada")
        XCTAssertTrue(editor.review?.ready.isEmpty == true)
        XCTAssertTrue(editor.draft?.answers.fields.isEmpty == true)
    }

    func testExistingReviewMigrationAndInternationalDates() throws {
        let json =
            #"{"profileID":"A48FDB80-E1CC-4AE8-976D-D768D34F6F02","revision":"56DD98AB-662D-4D09-9F3E-F9D120369A1F","name":"Example","items":[]}"#
        XCTAssertNil(try JSONDecoder().decode(Review.self, from: Data(json.utf8)).engine)
        var row = ReviewItem(
            id: "dateOfBirth", label: "Birth", attribute: .birth, page: 0, bounds: .zero, overlay: nil,
            required: false)
        row.dateFormat = "DD/MM/YYYY"
        XCTAssertEqual(row.formatted("18 de abril de 1991"), "18/04/1991")
        XCTAssertEqual(row.formatted("February 31 2001"), "February 31 2001")
        XCTAssertEqual(row.formatted("04/05/1991"), "04/05/1991")
        XCTAssertEqual(Attribute(label: "Código postal"), .postal)
        XCTAssertEqual(Attribute(label: "Country"), .country)
        XCTAssertEqual(Attribute(label: "Apellidos"), .family)
        XCTAssertNil(LocalFacts.extract("I was born April 18 1991", source: "Notes")[.name])
    }

    func testUnsafeTargetsAndPartialTokens() {
        for label in [
            "Card Number", "opt-in", "Opt_In", "Social Security", "PIN", "CVC", "creditCardNumber",
            "Declaración", "Contraseña", "Firma del solicitante", "clientSignature", "Initials",
        ] {
            XCTAssertTrue(Editor.excluded(label), label)
        }
        for label in ["BusinessName", "AddressNumber", "Secretary", "EmailConfirmation", "City"] {
            XCTAssertFalse(Editor.excluded(label), label)
        }
        XCTAssertFalse(AutofillRequest.containsValue("alice", in: "alice@example.org"))
        XCTAssertFalse(AutofillRequest.containsValue("123-4567", in: "555-123-4567"))
        XCTAssertFalse(AutofillRequest.containsValue("18/1991", in: "03/18/1991"))
        XCTAssertTrue(AutofillRequest.containsValue("94107", in: "ID 9410789, ZIP 94107"))
        XCTAssertTrue(AutofillRequest.containsValue("alice@example.org", in: "Email alice@example.org."))
        let item = ReviewItem(
            id: "scan", label: "Page 1 · field 1", attribute: nil, page: 0, bounds: .zero, overlay: UUID(),
            required: false)
        let request = AutofillRequest(
            items: [item], profile: Profile(name: "Demo", notes: natural), referenceIDs: [], session: [],
            note: "")
        XCTAssertTrue(request.fields.isEmpty)
    }

    func testClearPreviewAndNoOpFlush() throws {
        let (reader, editor, profile) = try fixture(notes: "Applicant goes by Maya Chen.")
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        XCTAssertTrue(editor.flush())
        try editor.applyAutofill(
            plan, matches: [FieldMatch(field: 1, source: 1, value: "Maya Chen")], included: [1], engine: "Test")
        XCTAssertEqual(editor.proposal("fullName"), "Maya Chen")
        editor.inspector = nil
        editor.select(.field("fullName"))
        editor.update("")
        editor.finish()
        XCTAssertNil(editor.proposal("fullName"))
        XCTAssertEqual(editor.review?.items.first?.state, .missing)
        XCTAssertTrue(editor.flush())
    }

    func testSuppressedConflictingEvidenceAndCancellation() async throws {
        let (reader, editor, profile) = try fixture(
            notes: "Previous address was 12 Old Road.\nA different residence is 16 New Lane.")
        defer { reader.close() }
        let plan = try editor.prepareAutofill(profile: profile, referenceIDs: [], session: [], note: "")
        let answer = FieldMatch(field: 5, source: 2, value: "16 New Lane")
        let cancelled = Task { @MainActor in
            try editor.applyAutofill(plan, matches: [answer], included: [2], engine: "Test")
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("Cancelled run applied answers")
        } catch is CancellationError {}
        XCTAssertNil(editor.draft)
        try editor.applyAutofill(plan, matches: [answer], included: [2], engine: "Test")
        XCTAssertNil(editor.proposal("street"))
        XCTAssertEqual(editor.review?.items.first { $0.id == "street" }?.candidates.count, 2)
        try editor.acceptReady()
        XCTAssertNil(editor.draft?.answers.fields["street"])
    }

    func testScannedFormUsesPrintedDateMask() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-Scan", withExtension: "pdf"))
        let vault = makeVaultForScan()
        let profile = try vault.save(Profile(name: "Applicant", notes: natural), creating: true)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let store = DraftStore(url: url, root: root.appendingPathComponent("scans")) { [key] _ in key }
        let editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, profileVault: vault)
        reader.editor = editor
        reader.startScanning(frozen: nil)
        let deadline = ContinuousClock.now + .seconds(60)
        while reader.scans?.running == true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try editor.propose(profile: profile, referenceIDs: [])
        let birth = try XCTUnwrap(editor.review?.items.first { $0.attribute == .birth })
        XCTAssertEqual(birth.dateFormat, "MM/DD/YYYY")
        XCTAssertEqual(birth.candidates.first?.value, "04/18/1991")
    }

    private func makeVaultForScan() -> ProfileVault {
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return ProfileVault(file: root.appendingPathComponent("profiles")) { [key] _ in key }
    }

    func testClearNumericDatesConvertToTargetOrder() {
        var item = ReviewItem(
            id: "dob", label: "Date of birth", attribute: .birth, page: 0, bounds: .zero, overlay: nil,
            required: false)
        item.dateFormat = "MM/DD/YYYY"
        XCTAssertEqual(item.formatted("18/04/1991"), "04/18/1991")
        XCTAssertEqual(item.formatted("1991-04-18"), "04/18/1991")
        item.dateFormat = "DD.MM.YYYY"
        XCTAssertEqual(item.formatted("04/18/1991"), "18.04.1991")
    }
}
