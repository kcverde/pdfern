import CryptoKit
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

    private func waitForPreparation(_ editor: Editor) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while editor.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(editor.preparing)
        XCTAssertNil(editor.message)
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
        let deadline = ContinuousClock.now + .seconds(10)
        while editor.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(editor.message, CopyError.changed.localizedDescription)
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
        try await Task.sleep(for: .milliseconds(750))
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
        let draft = try XCTUnwrap(store.restore()?.0)
        XCTAssertTrue(try draft.matches(url))
        XCTAssertFalse(try draft.matches(other))
        XCTAssertNil(try self.store(other).restore())
        try Data("changed".utf8).write(to: url)
        XCTAssertFalse(try draft.matches(url))
        XCTAssertEqual(try store.restore()?.1, try Data(contentsOf: other))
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

    func testHostedReaderPageHitAndFormTraversal() async throws {
        let url = try sample()
        let reader = try open(url, store: store(url))
        let editor = try XCTUnwrap(reader.editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader, recents: {}, choose: {}))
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
