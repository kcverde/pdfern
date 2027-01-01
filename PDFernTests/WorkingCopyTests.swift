import CryptoKit
import Darwin
import PDFKit
import SwiftUI
import XCTest

@testable import PDFern

extension Editor {
    // Unit tests of individual tools start with an already prepared synthetic document.
    static func preparedFixture(
        url: URL, view: ReadingView, store: DraftStore, restored: (Draft, Data)? = nil,
        profileVault: ProfileVault? = nil
    ) throws -> Editor {
        let data = try restored?.1 ?? Data(contentsOf: url)
        return try Editor(
            url: url, view: view, store: store, prepared: prepare(data), draft: restored?.0,
            profileVault: profileVault)
    }

    // Let the real autosave finish or fail without forcing a synchronous flush.
    func waitForAutosave(timeout: Duration = .seconds(5)) async throws {
        let deadline = ContinuousClock.now + timeout
        while dirty && !saveFailed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@MainActor
final class WorkingCopyTests: XCTestCase {
    let key = SymmetricKey(size: .bits256)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func sample(_ name: String = "Form") throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(name + ".pdf")
        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
        try FileManager.default.copyItem(at: fixture, to: url)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root) }
        return url
    }

    private func store(_ url: URL) -> DraftStore {
        DraftStore(url: url, root: root.appendingPathComponent("private")) { [key] _ in key }
    }

    private func open(_ url: URL, store: DraftStore) throws -> Reader {
        let saved = try store.restore()
        let document = try Application.load(url)
        let reader = Reader(access: FileAccess(url), document: document)
        reader.editor = try Editor(
            url: url, view: reader.view, store: store, prepared: saved.map { try Editor.prepare($0.1) },
            draft: saved?.0)
        return reader
    }

    private func waitForPreparation(_ editor: Editor, expecting error: CopyError? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while editor.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(editor.preparing)
        XCTAssertEqual(editor.message, error?.localizedDescription)
    }

    func testPendingEditRespectsToolChangesAndClose() async throws {
        let url = try sample()
        let reader = try open(url, store: store(url))
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        XCTAssertTrue(editor.preparing)
        XCTAssertFalse(editor.showing)
        editor.openInspector(.markup)
        try await waitForPreparation(editor)
        XCTAssertEqual(editor.inspector, .markup)
        XCTAssertFalse(editor.showing)
        XCTAssertNil(editor.draft)
        try editor.discard()
        editor.toggle()
        reader.showSearch()
        XCTAssertFalse(editor.preparing)
        editor.openInspector(.sign)
        reader.close()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(editor.preparing)
        XCTAssertNil(editor.inspector)
        XCTAssertTrue(editor.fields.isEmpty)
    }

    func testSwitchingPaneCancelsPendingFieldSelection() async throws {
        let url = try sample()
        let other = try sample("Scan")
        let reader = try open(url, store: store(url))
        let second = try open(other, store: store(other))
        defer {
            reader.close()
            second.close()
        }
        let workspace = ReadingWindow(reader)
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        XCTAssertTrue(editor.preparing)
        workspace.attach(second)
        XCTAssertFalse(editor.preparing)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(editor.target)
        XCTAssertFalse(editor.showing)
        XCTAssertTrue(workspace.active === second)
    }

    func testFirstEditRejectsReplacedSource() async throws {
        let url = try sample()
        let reader = try open(url, store: store(url))
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        try Data(contentsOf: sample("Scan")).write(to: url, options: .atomic)
        try await waitForPreparation(editor, expecting: .changed)
        XCTAssertFalse(editor.showing)
        XCTAssertNil(editor.draft)
        XCTAssertTrue(editor.fields.isEmpty)
    }

    func testNativeFieldAndOverlayRecoverWithHistory() async throws {
        let url = try sample()
        let data = try Data(contentsOf: url)
        let store = store(url)
        let reader = try open(url, store: store)
        let editor = try XCTUnwrap(reader.editor)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        let field = try XCTUnwrap(page.annotations.first { $0.fieldName == "fullName" })
        XCTAssertTrue(editor.click(page: page, at: CGPoint(x: field.bounds.midX, y: field.bounds.midY)))
        try await waitForPreparation(editor)
        XCTAssertNil(try store.restore())
        editor.update("May")
        editor.update("Maya Chen")
        XCTAssertEqual(field.widgetStringValue, "Maya Chen")
        editor.place()
        XCTAssertTrue(editor.click(page: page, at: CGPoint(x: 45, y: 92)))
        editor.update("Fern4827")
        editor.finish()
        XCTAssertEqual(page.annotations.last?.contents, "Fern4827")
        try await editor.waitForAutosave(timeout: .milliseconds(750))
        XCTAssertFalse(editor.dirty)
        let recovered = try XCTUnwrap(store.restore())
        XCTAssertEqual(recovered.0.answers.fields["fullName"], "Maya Chen")
        XCTAssertEqual(recovered.0.answers.overlays.first?.text, "Fern4827")
        XCTAssertEqual(recovered.1, data)
        for file in try FileManager.default.subpathsOfDirectory(atPath: root.path)
        where file.hasSuffix("state") || file.hasSuffix("source") {
            let bytes = try Data(contentsOf: root.appendingPathComponent(file))
            for token in ["Maya Chen", "Fern4827", "%PDF-"] { XCTAssertNil(bytes.range(of: Data(token.utf8))) }
        }
        XCTAssertTrue(editor.flush())
        reader.close()
        let reopened = try open(url, store: store)
        defer { reopened.close() }
        let restored = try XCTUnwrap(reopened.editor)
        XCTAssertEqual(reopened.document.page(at: 0)?.annotations.last?.contents, "Fern4827")
        restored.undo()
        XCTAssertTrue(restored.draft?.answers.overlays.isEmpty == true)
        restored.undo()
        XCTAssertTrue(restored.draft?.answers.fields.isEmpty == true)
        restored.undo(redo: true)
        XCTAssertEqual(restored.draft?.answers.fields["fullName"], "Maya Chen")
        try restored.discard()
        try await waitForPreparation(editor)
        XCTAssertNil(try store.restore())
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    private func restoreAfterTouch() async throws -> Reader {
        let url = try sample()
        let writer = try open(url, store: store(url))
        let editor = try XCTUnwrap(writer.editor)
        editor.toggle()
        try await waitForPreparation(editor)
        editor.update("Saved answer")
        editor.finish()
        XCTAssertTrue(editor.flush())
        writer.close()

        let original = try SourceStamp(url)
        try FileManager.default.setAttributes(
            [.modificationDate: original.modified.addingTimeInterval(-60)], ofItemAtPath: url.path)
        XCTAssertNotEqual(try SourceStamp(url).modified, original.modified)
        let store = store(url)
        let result = try await store.restoreForOpening(url)
        XCTAssertFalse(result.changed)
        let saved = try XCTUnwrap(result.saved)
        let reader = Reader(access: FileAccess(url), document: try XCTUnwrap(PDFDocument(data: saved.1)))
        reader.editor = try Editor.preparedFixture(url: url, view: reader.view, store: store, restored: saved)
        XCTAssertEqual(reader.editor?.draft?.answers.fields["fullName"], "Saved answer")
        return reader
    }

    func testDiscardAfterTimestampChangeAllowsOrganize() async throws {
        let reader = try await restoreAfterTouch()
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.discard()
        reader.organize()
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        XCTAssertNil(session.error)
        XCTAssertEqual(session.book.pages.count, reader.document.pageCount)
    }

    func testDiscardAfterTimestampChangeAllowsFill() async throws {
        let reader = try await restoreAfterTouch()
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try editor.discard()
        editor.toggle()
        try await waitForPreparation(editor)
        XCTAssertTrue(editor.showing)
        editor.update("New answer")
        XCTAssertEqual(editor.draft?.answers.fields["fullName"], "New answer")
        XCTAssertEqual(editor.draft?.stamp, try SourceStamp(reader.url))
    }

    func testDiscardRejectsIdenticalReplacementAfterRestore() async throws {
        let reader = try await restoreAfterTouch()
        defer { reader.close() }
        let url = reader.url
        let stamp = try SourceStamp(url)
        let original = try Data(contentsOf: url)
        try original.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: stamp.modified], ofItemAtPath: url.path)
        XCTAssertNotEqual(try SourceStamp(url).file, stamp.file)
        try await assertChangedAfterDiscard(reader, original: original)
    }

    func testOtherPaneCanCancelAndRetryAfterDiscard() async throws {
        let other = try await restoreAfterTouch()
        defer { other.close() }
        let editor = try XCTUnwrap(other.editor)
        try editor.discard()
        let session = try XCTUnwrap(BookSession(companion: other))
        session.addCompanion()
        let canceled = try XCTUnwrap(session.task)
        session.cancel()
        await canceled.value
        XCTAssertTrue(session.book.pages.isEmpty)
        session.addCompanion()
        await session.task?.value
        XCTAssertNil(session.error)
        XCTAssertEqual(session.book.pages.count, other.document.pageCount)
    }

    func testDiscardRejectsContentChangeAfterRestore() async throws {
        let reader = try await restoreAfterTouch()
        defer { reader.close() }
        let url = reader.url
        let stamp = try SourceStamp(url)
        let original = try Data(contentsOf: url)
        let file = try FileHandle(forWritingTo: url)
        // Change just the PDF version, keeping the document readable and the stamp identical.
        try file.write(contentsOf: Data("%PDF-1.5".utf8))
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: stamp.modified], ofItemAtPath: url.path)
        XCTAssertEqual(try SourceStamp(url), stamp)
        XCTAssertNotEqual(try Data(contentsOf: url), original)
        try await assertChangedAfterDiscard(reader, original: original)
    }

    private func assertChangedAfterDiscard(_ reader: Reader, original: Data) async throws {
        let editor = try XCTUnwrap(reader.editor)
        // A separate reopen must still offer the untouched saved version.
        let reopened = try await store(reader.url).restoreForOpening(reader.url)
        XCTAssertTrue(reopened.changed)
        let saved = try XCTUnwrap(reopened.saved)
        XCTAssertEqual(saved.0.id, editor.draft?.id)
        XCTAssertEqual(saved.0.answers.fields["fullName"], "Saved answer")
        XCTAssertEqual(saved.1, original)
        try editor.discard()
        let companion = try XCTUnwrap(BookSession(companion: reader))
        companion.addCompanion()
        await companion.task?.value
        XCTAssertEqual(companion.error, CopyError.changed.localizedDescription)
        XCTAssertTrue(companion.book.pages.isEmpty)
        XCTAssertNil(editor.message)

        reader.organize()
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        XCTAssertEqual(session.error, CopyError.changed.localizedDescription)
        XCTAssertTrue(session.book.pages.isEmpty)
        reader.book = nil
        editor.toggle()
        try await waitForPreparation(editor, expecting: .changed)
        XCTAssertFalse(editor.showing)
        XCTAssertNil(editor.draft)
    }

    func testChangedAndIdenticalSourcesStaySeparate() async throws {
        let url = try sample()
        let other = root.appendingPathComponent("other.pdf")
        try FileManager.default.copyItem(at: url, to: other)
        let store = self.store(url)
        let reader = try open(url, store: store)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        try await waitForPreparation(editor)
        editor.update("First answer")
        editor.finish()
        XCTAssertTrue(editor.flush())
        var draft = try XCTUnwrap(store.restore()?.0)
        XCTAssertTrue(try draft.refreshStampIfMatching(url))
        let verified = draft.stamp
        XCTAssertFalse(try draft.refreshStampIfMatching(other))
        XCTAssertEqual(draft.stamp, verified)
        XCTAssertNil(try self.store(other).restore())
        try Data("changed".utf8).write(to: url)
        let result = try await store.restoreForOpening(url)
        XCTAssertTrue(result.changed)
        let saved = try XCTUnwrap(result.saved)
        XCTAssertEqual(saved.0.stamp, verified)
        XCTAssertEqual(saved.1, try Data(contentsOf: other))
        let detached = try Editor(
            url: url, view: reader.view, store: store, prepared: Editor.prepare(saved.1), draft: saved.0,
            detached: true)
        XCTAssertEqual(detached.status, "Saved version")
        XCTAssertEqual(detached.draft?.answers.fields["fullName"], "First answer")
    }

    private nonisolated static func attemptSave(_ store: DraftStore, _ draft: Draft, _ source: Data) throws -> Bool {
        do {
            try store.flush(draft, source: source)
            return true
        } catch CopyError.draftConflict {
            return false
        }
    }

    func testConcurrentFirstSavesAndUpdatesHaveOneWinner() async throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let stamp = try SourceStamp(url)
        for firstSave in [true, false] {
            let a = store(url), b = store(url)
            var left = try a.restore()?.0 ?? Draft(stamp: stamp, source: source)
            var right = try b.restore()?.0 ?? Draft(stamp: stamp, source: source)
            XCTAssertEqual(left.id != right.id, firstSave)
            left.answers.fields["fullName"] = "Left"
            right.answers.fields["fullName"] = "Right"
            let snapshots = (left, right)
            async let savedLeft = Self.attemptSave(a, snapshots.0, source)
            async let savedRight = Self.attemptSave(b, snapshots.1, source)
            let (won, otherWon) = try await (savedLeft, savedRight)
            XCTAssertNotEqual(won, otherWon)
            XCTAssertThrowsError(try (won ? b : a).discard()) {
                XCTAssertEqual($0 as? CopyError, .draftConflict)
            }
            let restored = try XCTUnwrap(store(url).restore())
            XCTAssertEqual(restored.0.answers, won ? left.answers : right.answers)
            XCTAssertEqual(restored.1, source)
        }
    }

    func testDifferentDraftIDRejectedAfterWriteAndRestore() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let draft = Draft(stamp: try SourceStamp(url), source: source)
        let replacement = Draft(stamp: draft.stamp, source: source)
        let writer = store(url), reader = store(url)
        try writer.flush(draft, source: source)
        XCTAssertEqual(try reader.restore()?.0.id, draft.id)
        for copy in [writer, reader] {
            XCTAssertThrowsError(try copy.flush(replacement, source: source)) {
                XCTAssertEqual($0 as? CopyError, .unavailable)
            }
        }
        XCTAssertEqual(try store(url).restore()?.0.id, draft.id)
    }

    func testChangedKeyRejectsUpdateAndOriginalKeyCanRetry() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        var currentKey = key
        let writer = DraftStore(url: url, root: root.appendingPathComponent("private")) { _ in currentKey }
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        try writer.flush(draft, source: source)
        draft.answers.fields["fullName"] = "Maya Chen"
        currentKey = SymmetricKey(size: .bits256)
        XCTAssertThrowsError(try writer.flush(draft, source: source))
        XCTAssertEqual(try store(url).restore()?.0.answers, Answers())
        currentKey = key
        try writer.flush(draft, source: source)
        XCTAssertEqual(try store(url).restore()?.0.answers, draft.answers)
    }

    func testHistorySurvivesRepeatedSavesAndReopening() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let writer = store(url), reader = store(url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        draft.undo = [Answers()]
        draft.answers.fields["fullName"] = "May"
        draft.redo = [Answers(fields: ["fullName": "Maya"])]
        try writer.flush(draft, source: source)
        draft.page = 2
        try writer.flush(draft, source: source)
        var reopened = try XCTUnwrap(reader.restore()?.0)
        XCTAssertEqual(reopened.page, 2)
        reopened.page = 1
        try reader.flush(reopened, source: source)
        let saved = try XCTUnwrap(store(url).restore()?.0)
        XCTAssertEqual(saved.page, 1)
        XCTAssertEqual(saved.answers, draft.answers)
        XCTAssertEqual(saved.undo, draft.undo)
        XCTAssertEqual(saved.redo, draft.redo)
    }

    func testLosingFirstSaveStaysConflictedAfterWinnerDiscards() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let winner = store(url), loser = store(url)
        XCTAssertNil(try winner.restore())
        XCTAssertNil(try loser.restore())
        let local = Draft(stamp: try SourceStamp(url), source: source)
        try winner.flush(Draft(stamp: local.stamp, source: source), source: source)
        XCTAssertThrowsError(try loser.flush(local, source: source)) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        try winner.discard()
        XCTAssertThrowsError(try loser.discard()) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        XCTAssertThrowsError(try loser.flush(local, source: source)) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        XCTAssertNil(try store(url).restore())
        XCTAssertNil(try loser.restore())
        let fresh = Draft(stamp: local.stamp, source: source)
        try loser.flush(fresh, source: source)
        XCTAssertEqual(try store(url).restore()?.0.id, fresh.id)
    }

    func testStaleDiscardReportsConflictEvenWithoutLocalEdits() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let owner = store(url)
        try owner.flush(Draft(stamp: SourceStamp(url), source: source), source: source)
        let reader = try open(url, store: store(url))
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        try owner.discard()
        XCTAssertFalse(editor.dirty)
        XCTAssertThrowsError(try editor.discard())
        XCTAssertTrue(editor.saveConflict)
        editor.saveWorkingCopy()
        XCTAssertEqual(editor.message, CopyError.draftConflict.localizedDescription)
        XCTAssertNil(try store(url).restore())
    }

    func testRestoreReleasesLockBeforeKeyLookupAndDetectsInterveningSave() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let owner = store(url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        try owner.flush(draft, source: source)
        draft.answers.fields["fullName"] = "Newer"
        let reader = DraftStore(url: url, root: root.appendingPathComponent("private")) { [key] _ in
            try owner.flush(draft, source: source)
            return key
        }
        let snapshot = try XCTUnwrap(reader.restore()?.0)
        XCTAssertNil(snapshot.answers.fields["fullName"])
        XCTAssertThrowsError(try reader.flush(snapshot, source: source)) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        XCTAssertEqual(try store(url).restore()?.0.answers, draft.answers)
    }

    func testEncodingFailurePrecedesSharedLockAndLeavesNoPartialDraft() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let writer = store(url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        draft.scale = .infinity
        let folder = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return XCTFail("Could not open the draft directory") }
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try writer.flush(draft, source: source)) { error in
            XCTAssertTrue(error is EncodingError, "\(error)")
        }
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        draft.scale = 1
        try writer.flush(draft, source: source)
        XCTAssertEqual(try store(url).restore()?.0.scale, 1)
    }

    func testBusyStoreCanRetryWithoutLosingEdits() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let writer = store(url)
        try writer.flush(Draft(stamp: SourceStamp(url), source: source), source: source)
        let reader = try open(url, store: writer)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        editor.update("Keep this")
        editor.finish()

        let fd = Darwin.open(root.appendingPathComponent("private").path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return XCTFail("Could not open the draft directory") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            return XCTFail("Could not lock the draft directory")
        }
        XCTAssertFalse(editor.flush())
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        XCTAssertTrue(editor.dirty && editor.saveFailed)
        XCTAssertFalse(editor.saveConflict)
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(try store(url).restore()?.0.answers.fields["fullName"], "Keep this")
    }

    func testStaleViewportAndDiscardCannotRemoveStagedRegions() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let a = store(url)
        try a.flush(Draft(stamp: SourceStamp(url), source: source), source: source)
        var draft = try XCTUnwrap(a.restore()?.0)
        let stale = try open(url, store: store(url))
        defer { stale.close() }
        let editor = try XCTUnwrap(stale.editor)
        let region = RedactionRegion(page: 0, bounds: CGRect(x: 24, y: 80, width: 100, height: 24))
        draft.answers.redactions = [region]
        try a.flush(draft, source: source)

        stale.view.autoScales = false
        stale.view.scaleFactor = 1.5
        XCTAssertFalse(editor.dirty)
        XCTAssertFalse(editor.flush())
        XCTAssertTrue(editor.dirty && editor.saveConflict)
        XCTAssertThrowsError(try editor.discard())
        let latest = try open(url, store: store(url))
        defer { latest.close() }
        XCTAssertEqual(latest.editor?.regions, [region])
        XCTAssertFalse(latest.canSaveAs)
        XCTAssertTrue(latest.view.blockOutput?() == true)
    }

    func testCloseAfterDiscardCannotRecreateDraftButNewEditCan() async throws {
        let url = try sample()
        let a = try open(url, store: store(url))
        defer { a.close() }
        let owner = try XCTUnwrap(a.editor)
        owner.toggle()
        try await waitForPreparation(owner)
        owner.update("Original")
        owner.saveWorkingCopy()
        let oldID = try XCTUnwrap(owner.draft?.id)
        let b = try open(url, store: store(url))
        defer { b.close() }
        let stale = try XCTUnwrap(b.editor)
        try owner.discard()
        b.view.autoScales = false
        b.view.scaleFactor = 1.5
        stale.finish()
        XCTAssertFalse(stale.flush())
        XCTAssertFalse(stale.flush())
        XCTAssertThrowsError(try stale.discard()) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        XCTAssertNil(try store(url).restore())

        owner.toggle()
        try await waitForPreparation(owner)
        owner.update("Fresh")
        owner.saveWorkingCopy()
        XCTAssertFalse(owner.dirty || owner.saveFailed)
        XCTAssertThrowsError(try stale.discard())
        let fresh = try XCTUnwrap(store(url).restore()?.0)
        XCTAssertNotEqual(fresh.id, oldID)
        XCTAssertEqual(fresh.answers.fields["fullName"], "Fresh")
    }

    func testStaleDiscardKeepsUnsavedRegionsAndLocalOutputGuards() throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let a = store(url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        try a.flush(draft, source: source)
        let b = try open(url, store: store(url))
        defer { b.close() }
        let editor = try XCTUnwrap(b.editor)
        editor.openInspector(.redact)
        let region = RedactionRegion(page: 0, bounds: CGRect(x: 24, y: 80, width: 100, height: 24))
        XCTAssertTrue(editor.replaceRegions([region]))
        draft.answers.fields["fullName"] = "Newer"
        try a.flush(draft, source: source)

        XCTAssertThrowsError(try editor.discard()) {
            XCTAssertEqual($0 as? CopyError, .draftConflict)
        }
        XCTAssertTrue(editor.dirty && editor.saveConflict)
        XCTAssertEqual(editor.regions, [region])
        XCTAssertFalse(b.canSaveAs)
        XCTAssertTrue(b.view.blockOutput?() == true)
        XCTAssertEqual(try store(url).restore()?.0.answers, draft.answers)
    }

    func testConflictingAutosaveKeepsLocalEditsAndExplainsRecovery() async throws {
        let url = try sample()
        let source = try Data(contentsOf: url)
        let a = store(url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        try a.flush(draft, source: source)
        let b = try open(url, store: store(url))
        defer { b.close() }
        let editor = try XCTUnwrap(b.editor)
        editor.toggle()
        editor.update("Local")
        draft.answers.fields["fullName"] = "Saved elsewhere"
        try a.flush(draft, source: source)
        try await editor.waitForAutosave()
        XCTAssertTrue(editor.dirty && editor.saveFailed)
        XCTAssertTrue(editor.saveConflict)
        XCTAssertEqual(editor.message, CopyError.draftConflict.localizedDescription)
        editor.message = nil
        editor.saveWorkingCopy()
        XCTAssertEqual(editor.message, CopyError.draftConflict.localizedDescription)
        XCTAssertTrue(editor.dirty && editor.saveFailed)
        XCTAssertEqual(editor.draft?.answers.fields["fullName"], "Local")
        XCTAssertEqual(try store(url).restore()?.0.answers, draft.answers)
    }

    func testFailedSaveRemainsDirtyAndRetrySucceeds() async throws {
        let url = try sample()
        var fail = true
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { [key] _ in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            return key
        }
        let reader = try open(url, store: store)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        try await waitForPreparation(editor)
        editor.update("Saved")
        XCTAssertFalse(editor.flush())
        XCTAssertTrue(editor.dirty && editor.saveFailed)
        fail = false
        XCTAssertTrue(editor.flush())
        XCTAssertFalse(editor.saveFailed)
        editor.finish()
        editor.toggle()
        editor.toggle()
        editor.update("Unsaved")
        fail = true
        XCTAssertFalse(editor.flush())
        fail = false
        XCTAssertEqual(try store.restore()?.0.answers.fields["fullName"], "Saved")
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(try store.restore()?.0.answers.fields["fullName"], "Unsaved")
    }

    func testExportsBothFormatsAndNeverOverwrites() throws {
        for name in ["Form", "Scan"] {
            let url = try sample(name)
            let data = try Data(contentsOf: url)
            var draft = Draft(stamp: try SourceStamp(url), source: data)
            if name == "Form" { draft.answers.fields["fullName"] = "Maya Chen" }
            draft.answers.overlays = [
                OverlayText(page: 0, bounds: CGRect(x: 45, y: 82, width: 140, height: 22), text: "Fern4827")
            ]
            for kind in ExportKind.allCases {
                let job = ExportJob(source: data, draft: draft, kind: kind)
                let output = root.appendingPathComponent("\(name)-\(kind).pdf")
                XCTAssertThrowsError(try job.write(to: url, original: url))
                try job.write(to: output, original: url)
                XCTAssertThrowsError(try job.write(to: output, original: url))
                let copy = try Application.load(output)
                let page = try XCTUnwrap(copy.page(at: 0))
                if kind == .flat {
                    XCTAssertTrue(page.annotations.isEmpty)
                    XCTAssertTrue(page.string?.contains("Fern4827") == true)
                } else {
                    XCTAssertTrue(
                        page.annotations.contains { $0.type == "FreeText" && $0.contents == "Fern4827" })
                    if name == "Form" {
                        let field = try XCTUnwrap(Form.widgets(copy).first { $0.fieldName == "fullName" })
                        XCTAssertEqual(field.widgetStringValue, "Maya Chen")
                        field.widgetStringValue = "Updated"
                        XCTAssertEqual(field.widgetStringValue, "Updated")
                    }
                }
                XCTAssertEqual(try Data(contentsOf: url), data)
            }
        }
    }

    func testCancelAndOverflow() async throws {
        let url = try sample("Scan")
        let reader = try open(url, store: store(url))
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.toggle()
        try await waitForPreparation(editor)
        XCTAssertTrue(
            editor.click(page: try XCTUnwrap(reader.document.page(at: 0)), at: CGPoint(x: 550, y: 100)))
        editor.update(String(repeating: "W", count: 40))
        XCTAssertTrue(editor.overflow)
        XCTAssertFalse(reader.canSaveAs)
        let job = ExportJob(
            source: try Data(contentsOf: url), draft: try XCTUnwrap(editor.draft), kind: .editable)
        XCTAssertThrowsError(try job.render())
        editor.finish(cancel: true)
        XCTAssertNil(editor.draft)
        XCTAssertFalse(editor.canUndo)
        try editor.discard()
    }

    func testEmptyKeyDirectoryAndSourceLoss() throws {
        let url = try sample()
        let folder = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var created = false
        let store = DraftStore(url: url, root: folder) { [key] allowCreation in
            if allowCreation { created = true }
            guard created else { throw CopyError.unavailable }
            return key
        }
        let source = try Data(contentsOf: url)
        var draft = Draft(stamp: try SourceStamp(url), source: source)
        draft.answers.fields["plate"] = "ABC 123"
        try store.flush(draft, source: source)
        try FileManager.default.removeItem(at: url)
        let saved = try XCTUnwrap(store.restore())
        let output = root.appendingPathComponent("recovered.pdf")
        let job = ExportJob(source: saved.1, draft: saved.0, kind: .editable)
        XCTAssertThrowsError(try job.write(to: url, original: url))
        try job.write(to: output, original: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Application.load(output).pageCount, 1)
    }

    func testMultipageToolbarFitsMinimumWindowWidth() async throws {
        let url = try sample()
        let pdf = try Application.load(url)
        pdf.insert(PDFPage(), at: 1)
        try XCTUnwrap(pdf.dataRepresentation()).write(to: url)
        let reader = try open(url, store: store(url))
        reader.scans = ScanIndex(url: url, frozen: nil, count: reader.document.pageCount)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let workspace = ReadingWindow(reader)
        let toolbar = ReaderToolbar(workspace: workspace, autosave: false)
        window.toolbarStyle = .expanded
        window.toolbar = toolbar
        let host = NSHostingView(rootView: ReaderScreen(reader: reader, workspace: workspace))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        window.setContentSize(NSSize(width: 660, height: 720))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.bounds.width, 660)
        XCTAssertTrue(toolbar.allowsUserCustomization)
        let visible = Set(try XCTUnwrap(toolbar.visibleItems).map(\.label))
        for label in ["Page Navigation", "Zoom", "Autofill…", "Save PDF Copy…"] {
            XCTAssertTrue(visible.contains(label), "\(label) missing from \(visible)")
        }

        let viewMenu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
        let layoutMenu = try XCTUnwrap(viewMenu.item(withTitle: "Page Layout")?.submenu)
        let single = try XCTUnwrap(layoutMenu.item(withTitle: "Single Page"))
        XCTAssertTrue(workspace.validateCommand(single))
        XCTAssertEqual(single.state, .off)
        workspace.run(.single)
        XCTAssertEqual(reader.view.displayMode, .singlePage)
        XCTAssertTrue(workspace.validateCommand(single))
        XCTAssertEqual(single.state, .on)

        let navigation = try XCTUnwrap(toolbar.items.first { $0.label == "Page Navigation" }?.view)
        let size = navigation.bounds.size
        XCTAssertGreaterThanOrEqual(size.height, 28)
        func click(_ x: CGFloat) async throws {
            let point = navigation.convert(CGPoint(x: x, y: size.height / 2), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        // Click the inset arrows and then the middle of the count, not just the current digit.
        try await click(size.width - 14)
        XCTAssertEqual(reader.pageNumber, 2)
        XCTAssertEqual(navigation.bounds.size, size)
        try await click(14)
        XCTAssertEqual(reader.pageNumber, 1)
        try await click(size.width / 2)
        let input = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(input.selectedRange(), NSRange(location: 0, length: 1))
        input.insertText("2", replacementRange: input.selectedRange())
        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reader.pageNumber, 2)

        // Commands, including the overflow menu, must follow the active pane.
        let otherURL = try sample("Scan")
        let other = Reader(access: FileAccess(otherURL), document: try Application.load(otherURL))
        workspace.attach(other)
        defer {
            workspace.detach()
            other.close()
        }
        let fill = try XCTUnwrap(toolbar.items.first { $0.label == "Fill Form" })
        XCTAssertFalse(toolbar.validateToolbarItem(fill))
        XCTAssertFalse(toolbar.validateMenuItem(try XCTUnwrap(fill.menuFormRepresentation)))
        let find = try XCTUnwrap(toolbar.items.first { $0.label == "Find…" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(find.action), to: find.target, from: find))
        XCTAssertEqual(other.panel, .search)
        XCTAssertNil(reader.panel)
        workspace.activate(reader)
        XCTAssertTrue(toolbar.validateToolbarItem(fill))
    }

    func testInlineEditorNeverFloatsOverAnUnrelatedPage() async throws {
        let url = try sample()
        let pdf = try Application.load(url)
        pdf.insert(PDFPage(), at: 1)
        try XCTUnwrap(pdf.dataRepresentation()).write(to: url)
        let reader = try open(url, store: store(url))
        let editor = try XCTUnwrap(reader.editor)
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
        reader.mode = .singlePage
        editor.toggle()
        try await waitForPreparation(editor)
        reader.view.autoScales = false
        reader.view.scaleFactor = 3
        let right = try XCTUnwrap(editor.fields.max { $0.bounds.minX < $1.bounds.minX })
        editor.select(.field(right.id), reveal: true, occurrence: right)
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(reader.view.inlineField)
        XCTAssertFalse(field.isHidden)
        let scroll = try XCTUnwrap(reader.view.documentView?.enclosingScrollView)
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        clip.scroll(to: CGPoint(x: 0, y: origin.y))
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(field.isHidden)
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(field.isHidden)
        reader.go(to: 2)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(field.isHidden || field.superview == nil)
    }

    func testInlineTypingTracksThePageAndValidatesBeforeSaving() async throws {
        let url = try sample()
        let reader = try open(url, store: store(url))
        let editor = try XCTUnwrap(reader.editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        editor.toggle()
        try await waitForPreparation(editor)
        try await Task.sleep(for: .milliseconds(150))
        let page = try XCTUnwrap(reader.view.currentPage)
        let name = try XCTUnwrap(page.annotations.first { $0.fieldName == "fullName" })
        let field = try XCTUnwrap(reader.view.inlineField)
        XCTAssertTrue(name.isReadOnly)
        XCTAssertTrue(field.superview === reader.view)
        func checkPosition() {
            let rect = reader.view.convert(name.bounds, from: page)
            XCTAssertEqual(field.frame.minX, rect.minX, accuracy: 1)
            XCTAssertEqual(field.frame.midY, rect.midY, accuracy: 1)
        }
        checkPosition()
        reader.view.autoScales = false
        reader.view.scaleFactor = 1.25
        reader.view.go(to: name.bounds, on: page)
        try await Task.sleep(for: .milliseconds(150))
        checkPosition()
        let input = try XCTUnwrap(field.currentEditor() as? NSTextView)
        input.insertText(String(repeating: "a", count: 76), replacementRange: input.selectedRange())
        XCTAssertEqual(input.string, "")
        XCTAssertTrue(editor.inputWarning?.contains("75") == true)
        XCTAssertNil(editor.draft)
        input.insertText("Ada", replacementRange: input.selectedRange())
        XCTAssertNil(editor.inputWarning)
        XCTAssertEqual(editor.text, "Ada")
        func press(_ value: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: value,
                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
            window.sendEvent(key)
        }
        try press("\t", 48)
        XCTAssertEqual(editor.target, .field("dateOfBirth"))
        try press("\u{19}", 48, .shift)
        XCTAssertEqual(editor.target, .field("fullName"))
        let restored = try XCTUnwrap(reader.view.inlineField?.currentEditor() as? NSTextView)
        XCTAssertEqual(restored.string, "Ada")
        restored.insertText("Changed", replacementRange: restored.selectedRange())
        try press("\u{1b}", 53)
        XCTAssertNil(reader.view.inlineField)
        XCTAssertEqual(name.widgetStringValue, "Ada")
        editor.select(.field("fullName"), reveal: true)
        let final = try XCTUnwrap(reader.view.inlineField?.currentEditor() as? NSTextView)
        final.insertText("Grace", replacementRange: NSRange(location: 0, length: 3))
        try press("\r", 36)
        XCTAssertNil(reader.view.inlineField)
        XCTAssertEqual(name.widgetStringValue, "Grace")
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(try editor.store.restore()?.0.answers.fields["fullName"], "Grace")
    }

    func testHostedReaderPageHitAndFormTraversal() async throws {
        let url = try sample()
        let reader = try open(url, store: store(url))
        let editor = try XCTUnwrap(reader.editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        window.orderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        try await Task.sleep(for: .milliseconds(120))
        reader.fitPage()
        let page = try XCTUnwrap(reader.view.currentPage)
        let field = try XCTUnwrap(page.annotations.first { $0.fieldName == "fullName" })
        let center = CGPoint(x: field.bounds.midX, y: field.bounds.midY)
        let point = reader.view.convert(center, from: page)
        let location = reader.view.convert(point, to: nil)
        let hit = try XCTUnwrap(window.contentView?.hitTest(location))
        let documentView = try XCTUnwrap(reader.view.documentView)
        XCTAssertTrue(hit === documentView || hit.isDescendant(of: documentView))
        XCTAssertTrue(reader.view.onPageClick?(page, center) == true)
        try await waitForPreparation(editor)
        XCTAssertEqual(editor.target, .field("fullName"))
        editor.update("Test Name")
        editor.advance(1)
        XCTAssertEqual(editor.target, .field("dateOfBirth"))
        editor.advance(-1)
        XCTAssertEqual(editor.text, "Test Name")
        editor.finish()
        XCTAssertTrue(editor.flush())
        let saved = try XCTUnwrap(editor.store.restore())
        XCTAssertEqual(saved.0.scale, reader.view.scaleFactor)
        XCTAssertEqual(saved.0.answers.fields["fullName"], "Test Name")
    }
}

extension WorkingCopyTests {
    func testSaveAsAfterPasswordUnlock() throws {
        let url = try sample()
        let input = try Data(contentsOf: url)
        let (original, _) = try PageBook.prepare(input, count: 1, quality: .original, password: "Source-123")
        try original.write(to: url)
        let pdf = try Application.load(url)
        let reader = Reader(access: FileAccess(url), document: pdf, unlockedSource: try SourceStamp(url))
        defer { reader.close() }
        XCTAssertFalse(reader.canSaveAs)
        XCTAssertTrue(pdf.unlock(withPassword: "Source-123"))
        reader.startScanning(frozen: nil)
        XCTAssertNil(reader.editor)
        XCTAssertNil(reader.scans)
        reader.saveAs()
        let session = try XCTUnwrap(reader.saveSession)
        var settings = SaveSettings(session)
        XCTAssertTrue(settings.protect)
        XCTAssertThrowsError(try settings.outputPassword())
        settings.protect = false
        let target = root.appendingPathComponent("plain.pdf")
        settings.current = "Wrong"
        XCTAssertThrowsError(try session.source.write(settings, to: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        settings.current = "Source-123"
        XCTAssertThrowsError(try session.source.write(settings, to: url))
        XCTAssertEqual(try session.source.write(settings, to: target), target)
        XCTAssertThrowsError(try session.source.write(settings, to: target))
        let copy = try Application.load(target)
        XCTAssertFalse(copy.isEncrypted)
        XCTAssertFalse(copy.isLocked)
        XCTAssertEqual(Form.widgets(copy).count, 8)
        XCTAssertEqual(copy.page(at: 0)?.string, pdf.page(at: 0)?.string)
        settings.protect = true
        settings.password = "Replacement-456"
        XCTAssertThrowsError(try session.source.render(settings))
        settings.confirmation = settings.password
        let protected = try XCTUnwrap(PDFDocument(data: session.source.render(settings)))
        XCTAssertTrue(protected.isLocked)
        XCTAssertFalse(protected.unlock(withPassword: settings.current))
        XCTAssertTrue(protected.unlock(withPassword: settings.password))
        XCTAssertTrue(try Application.load(url).isLocked)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertNil(try store(url).restore())
        settings.format = .png
        let folder = try session.source.write(settings, to: root)
        XCTAssertNotNil(NSImage(contentsOf: folder.appendingPathComponent("Page-1.png")))
        try input.write(to: url, options: .atomic)
        XCTAssertThrowsError(try session.source.render(settings))
    }

    func testRestrictedOrImplicitUnlockDoesNotAllowSaveAs() throws {
        let url = try sample()
        let pdf = try Application.load(url)
        let data = try XCTUnwrap(pdf.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "Owner-123",
            PDFDocumentWriteOption.userPasswordOption: "Reader-123",
            PDFDocumentWriteOption.accessPermissionsOption: 1,
        ]))
        try data.write(to: url)
        let locked = try Application.load(url)
        XCTAssertTrue(locked.unlock(withPassword: "Reader-123"))
        let stamp = try SourceStamp(url)
        let reader = Reader(access: FileAccess(url), document: locked, unlockedSource: stamp)
        defer { reader.close() }
        XCTAssertFalse(reader.canSaveAs)
        let source = SaveSource(url: url, stamp: stamp, count: 1)
        var settings = SaveSettings(SaveSession(source: source, format: .editable))
        settings.protect = false
        settings.current = "Reader-123"
        XCTAssertThrowsError(try source.render(settings))
        let owner = try Application.load(url)
        XCTAssertTrue(owner.unlock(withPassword: "Owner-123"))
        XCTAssertEqual(owner.permissionsStatus, .owner)
        XCTAssertTrue(SaveSession.permitsCopy(owner))
        settings.current = "Owner-123"
        let plain = try XCTUnwrap(PDFDocument(data: source.render(settings)))
        XCTAssertFalse(plain.isEncrypted)
        let automatic = try XCTUnwrap(pdf.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "Owner-123",
            PDFDocumentWriteOption.userPasswordOption: "",
        ]))
        let implicit = try XCTUnwrap(PDFDocument(data: automatic))
        XCTAssertTrue(implicit.isEncrypted)
        XCTAssertFalse(implicit.isLocked)
        let autoReader = Reader(access: FileAccess(url), document: implicit)
        defer { autoReader.close() }
        XCTAssertFalse(autoReader.canSaveAs)
    }

    func testSaveAsWithoutEditsThenSaveFieldAndExport() async throws {
        let url = try sample()
        let original = try Data(contentsOf: url)
        let store = store(url)
        let reader = try open(url, store: store)
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        reader.saveAs()
        try await waitForPreparation(editor)
        let initial = try XCTUnwrap(reader.saveSession)
        XCTAssertEqual(editor.status, "Original unchanged")
        var settings = SaveSettings(initial)
        XCTAssertFalse(settings.protect)
        XCTAssertEqual(try initial.source.render(settings), original)
        settings.format = .flat
        let flat = try XCTUnwrap(PDFDocument(data: initial.source.render(settings)))
        XCTAssertTrue(flat.page(at: 0)?.annotations.isEmpty == true)
        XCTAssertNil(try store.restore())
        reader.saveSession = nil
        editor.toggle()
        editor.update("Saved locally")
        editor.saveWorkingCopy()
        XCTAssertNil(editor.target)
        XCTAssertFalse(editor.dirty)
        XCTAssertEqual(editor.status, "Draft saved")
        XCTAssertEqual(try store.restore()?.0.answers.fields["fullName"], "Saved locally")
        reader.saveAs()
        let session = try XCTUnwrap(reader.saveSession)
        settings = SaveSettings(session)
        settings.quality = .balanced
        settings.protect = true
        settings.password = "New-secret"
        settings.confirmation = settings.password
        let output = try XCTUnwrap(PDFDocument(data: session.source.render(settings)))
        XCTAssertTrue(output.unlock(withPassword: settings.password))
        XCTAssertEqual(Form.widgets(output).first { $0.fieldName == "fullName" }?.widgetStringValue, "Saved locally")
        settings.format = .jpeg
        settings.range = "2"
        XCTAssertThrowsError(try session.source.write(settings, to: root))
        settings.range = "1"
        let folder = try session.source.write(settings, to: root)
        XCTAssertNotNil(NSImage(contentsOf: folder.appendingPathComponent("Page-1.jpg")))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testProtectedSaveSheetAndShortcuts() async throws {
        let menu = try XCTUnwrap(NSApp.mainMenu)
        let file = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "File" })
        let tools = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "Tools" })
        let saveDraft = try XCTUnwrap(file.item(withTitle: "Save Draft"))
        XCTAssertEqual(saveDraft.keyEquivalent, "s")
        XCTAssertEqual(saveDraft.keyEquivalentModifierMask, [.command])
        let saveAs = try XCTUnwrap(file.item(withTitle: "Save PDF Copy…"))
        XCTAssertEqual(saveAs.keyEquivalent, "s")
        XCTAssertEqual(saveAs.keyEquivalentModifierMask, [.command, .shift])
        let images = try XCTUnwrap(file.item(withTitle: "Export Images…"))
        XCTAssertEqual(images.keyEquivalent, "e")
        XCTAssertEqual(images.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(tools.items.first?.title, "Markup")
        XCTAssertEqual(tools.items.last?.title, "Redact (Experimental)…")
        let printItem = try XCTUnwrap(file.item(withTitle: "Print…"))
        XCTAssertEqual(printItem.keyEquivalent, "p")
        XCTAssertEqual(printItem.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(tools.item(withTitle: "Sign…")?.keyEquivalentModifierMask, [.option, .command])

        let url = try sample()
        let (bytes, _) = try PageBook.prepare(
            Data(contentsOf: url), count: 1, quality: .original, password: "Source-123")
        try bytes.write(to: url)
        let document = try Application.load(url)
        XCTAssertTrue(document.unlock(withPassword: "Source-123"))
        let reader = Reader(access: FileAccess(url), document: document, unlockedSource: try SourceStamp(url))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        try await Task.sleep(for: .milliseconds(150))
        reader.saveAs()
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNotNil(window.attachedSheet?.contentView)
        reader.saveSession = nil
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(reader.canSaveAs)
    }
}

extension WorkingCopyTests {
    func testSplitWindowKeepsActivePaneDuringSaveAndOrganize() async throws {
        let url = try sample()
        let otherURL = try sample("Scan")
        let first = try open(url, store: store(url))
        let second = try open(otherURL, store: store(otherURL))
        defer {
            first.close()
            second.close()
        }
        let workspace = ReadingWindow(first)
        workspace.attach(second)
        second.saveAs()
        try await waitForPreparation(try XCTUnwrap(second.editor))
        XCTAssertNotNil(second.saveSession)
        XCTAssertTrue(second.hasModalSheet)
        XCTAssertFalse(workspace.canPrint)
        workspace.activate(first)
        XCTAssertTrue(workspace.active === second)
        second.saveSession = nil
        workspace.activate(first)
        XCTAssertTrue(workspace.active === first)
        first.organize()
        let book = try XCTUnwrap(first.book)
        XCTAssertTrue(first.hasModalSheet)
        first.organize()
        XCTAssertEqual(first.book?.id, book.id)
        workspace.activate(second)
        XCTAssertTrue(workspace.active === first)
        first.book = nil
        XCTAssertTrue(workspace.canPrint)
        workspace.activate(second)
        XCTAssertTrue(workspace.active === second)
    }

    func testImageFolderWithFinderSlashInFilename() throws {
        let url = root.appendingPathComponent("North:South.pdf")
        let fixture = try sample()
        try FileManager.default.copyItem(at: fixture, to: url)
        let source = SaveSource(url: url, stamp: try SourceStamp(url), count: 1, data: try Data(contentsOf: url))
        let settings = SaveSettings(SaveSession(source: source, format: .png))
        let folder = try source.write(settings, to: root)
        XCTAssertEqual(folder.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertNotNil(NSImage(contentsOf: folder.appendingPathComponent("Page-1.png")))
    }

    func testUnavailableSearchableSaveAndClearedRotatedRedactions() async throws {
        let url = try sample("Scan")
        let pdf = try Application.load(url)
        pdf.page(at: 0)?.rotation = 90
        let rotated = try XCTUnwrap(pdf.dataRepresentation())
        try rotated.write(to: url, options: .atomic)
        let reader = try open(url, store: store(url))
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        reader.saveAs(.searchable)
        let deadline = ContinuousClock.now + .seconds(10)
        while editor.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(editor.preparing)
        XCTAssertNil(reader.saveSession)
        XCTAssertTrue(editor.message?.contains("recognition") == true)
        editor.message = nil
        editor.openInspector(.redact)
        XCTAssertTrue(editor.replaceRegions([
            RedactionRegion(page: 0, bounds: CGRect(x: 100, y: 100, width: 80, height: 24))
        ]))
        editor.saveWorkingCopy()
        XCTAssertTrue(editor.replaceRegions([]))
        XCTAssertTrue(editor.hasDraft)
        XCTAssertFalse(editor.hasRedactions)
        reader.saveAs()
        let session = try XCTUnwrap(reader.saveSession)
        var settings = SaveSettings(session)
        XCTAssertEqual(try session.source.render(settings), rotated)
        settings.format = .flat
        XCTAssertThrowsError(try session.source.render(settings))
        settings.format = .png
        let folder = try session.source.write(settings, to: root)
        XCTAssertNotNil(NSImage(contentsOf: folder.appendingPathComponent("Page-1.png")))
    }
}
