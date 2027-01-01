import CryptoKit
import PDFKit
import SwiftUI
import XCTest

@testable import PDFern

@MainActor
final class ToolTests: XCTestCase {
    func sample(_ name: String = "Form") throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
    }

    private func requiredForm() throws -> Reader {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let form = try XCTUnwrap(PDFDocument(url: sample()))
        let name = try XCTUnwrap(Form.widgets(form).first { $0.fieldName == "fullName" })
        name.setValue(2, forAnnotationKey: .widgetFieldFlags)
        let url = root.appendingPathComponent("Required.pdf")
        try XCTUnwrap(form.dataRepresentation()).write(to: url)
        let key = SymmetricKey(size: .bits256)
        let store = DraftStore(url: url, root: root.appendingPathComponent("drafts")) { _ in key }
        let vault = ProfileVault(file: root.appendingPathComponent("people")) { _ in key }
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        reader.editor = try Editor.preparedFixture(
            url: url, view: reader.view, store: store, profileVault: vault)
        reader.editor?.presentDraftAlert = { _ in
            XCTFail("Unexpected draft warning")
            return .alertFirstButtonReturn
        }
        return reader
    }

    func testOrganizerRequiresDraftConsentForEditedForm() async throws {
        let reader = try requiredForm()
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        editor.select(.field("city"))
        editor.update("Portland")
        XCTAssertEqual(editor.requiredBlanks, 1)
        var prompts = 0
        editor.presentDraftAlert = { alert in
            prompts += 1
            XCTAssertTrue(alert.informativeText.contains("One required field is blank"))
            XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Continue with Draft"])
            return .alertFirstButtonReturn
        }
        reader.organize()
        XCTAssertNil(reader.book)
        XCTAssertNil(editor.message)
        XCTAssertEqual(prompts, 1)

        editor.presentDraftAlert = { _ in .alertSecondButtonReturn }
        reader.saveAs()
        let ordinary = try XCTUnwrap(reader.saveSession?.source)
        XCTAssertEqual(ordinary.suffix, " - DRAFT")
        reader.saveSession = nil
        reader.organize()
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        let book = session.book
        let all = IndexSet(book.pages.indices)
        XCTAssertEqual(book.exportSuffix(for: all), ordinary.suffix)
        let data = try book.render(indices: all, quality: .original, password: "")
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(Form.widgets(pdf).first { $0.fieldName == "city" }?.widgetStringValue, "Portland")
        XCTAssertEqual(editor.requiredBlanks, 1)
    }

    func testOrganizerSkipsAndFinalManualAnswer() throws {
        let reader = try requiredForm()
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let profile = try editor.vault.save(Profile(name: "Example", notes: ""), creating: true)
        try editor.propose(profile: profile, referenceIDs: [])
        XCTAssertThrowsError(try editor.pageSource())
        for item in try XCTUnwrap(editor.review).pending {
            try editor.resolve(item.id, .skip)
        }
        XCTAssertTrue(try XCTUnwrap(editor.review).pending.isEmpty)
        editor.presentDraftAlert = { _ in .alertSecondButtonReturn }
        XCTAssertEqual(try editor.pageSource()?.suffix, " - DRAFT")

        editor.select(.field("fullName"))
        editor.update("Maya Chen")
        XCTAssertEqual(editor.review?.pending.map(\.id), ["fullName"])
        let source = try XCTUnwrap(editor.pageSource())
        XCTAssertEqual(source.suffix, "")
        XCTAssertEqual(editor.requiredBlanks, 0)
        XCTAssertTrue(try XCTUnwrap(editor.review).pending.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: try source.render()))
        XCTAssertEqual(Form.widgets(pdf).first { $0.fieldName == "fullName" }?.widgetStringValue, "Maya Chen")
    }

    func testOrganizerWaitsForFieldEditorToCommit() throws {
        final class FieldEditor: NSView {
            override var acceptsFirstResponder: Bool { true }
            var commit: (() -> Void)?
            override func resignFirstResponder() -> Bool {
                guard let commit else { return false }
                commit()
                return true
            }
        }
        let reader = try requiredForm()
        let window = NSWindow(
            contentRect: reader.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = reader.view
        defer {
            window.close()
            reader.close()
        }
        let editor = try XCTUnwrap(reader.editor)
        editor.select(.field("fullName"))
        let field = FieldEditor()
        reader.view.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertNil(try editor.pageSource())
        XCTAssertEqual(editor.target, .field("fullName"))

        field.commit = { [weak editor] in editor?.update("Maya Chen") }
        let source = try XCTUnwrap(editor.pageSource())
        XCTAssertEqual(source.suffix, "")
        let pdf = try XCTUnwrap(PDFDocument(data: try source.render()))
        XCTAssertEqual(Form.widgets(pdf).first { $0.fieldName == "fullName" }?.widgetStringValue, "Maya Chen")
    }

    func testOrganizerTemplateAndCompanionDraft() async throws {
        let reader = try requiredForm()
        let other = try requiredForm()
        defer {
            reader.close()
            other.close()
        }
        let editor = try XCTUnwrap(other.editor)
        editor.select(.field("city"))
        editor.update("Portland")
        reader.organize(beside: other)
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        XCTAssertEqual(session.book.sources, [try Data(contentsOf: reader.url)])
        try session.book.change { $0[0].rotation = 90 }
        XCTAssertTrue(session.companion === other)
        editor.presentDraftAlert = { _ in .alertFirstButtonReturn }
        session.addCompanion()
        XCTAssertNil(session.task)
        XCTAssertEqual(session.book.sources.count, 1)
        XCTAssertEqual(session.book.pages.count, 1)
        editor.presentDraftAlert = { _ in .alertSecondButtonReturn }
        session.addCompanion()
        await session.task?.value
        var book = session.book
        XCTAssertEqual(book.pages.count, 2)
        XCTAssertEqual(book.exportSuffix(for: IndexSet(integer: 0)), "")
        XCTAssertEqual(book.exportSuffix(for: IndexSet(book.pages.indices)), " - DRAFT")
        try book.transfer(IndexSet(integer: 1), move: true)
        XCTAssertEqual(book.exportSuffix(for: IndexSet(book.pages.indices)), "")
        book.side = 1
        XCTAssertEqual(book.exportSuffix(for: IndexSet(book.pages.indices)), " - DRAFT")
    }

    func testOrganizerBlocksOverflowBeforeDraftConsent() throws {
        let reader = try requiredForm()
        defer { reader.close() }
        let editor = try XCTUnwrap(reader.editor)
        let city = try XCTUnwrap(editor.fields.first { $0.id == "city" })
        editor.select(.field(city.id))
        editor.update(String(repeating: "W", count: city.limit > 0 ? city.limit : 200))
        XCTAssertTrue(editor.overflow)
        XCTAssertThrowsError(try editor.pageSource()) { XCTAssertEqual($0 as? CopyError, .overflow) }
    }

    func testOrganizerCancellationFailureAndSupersededResults() async throws {
        let reader = try requiredForm()
        defer { reader.close() }
        reader.organize()
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        XCTAssertEqual(session.book.pages.count, 1)
        try session.book.change { $0[0].rotation = 90 }
        let arranged = session.book.arrangement
        let missing = reader.url.deletingLastPathComponent().appendingPathComponent("Missing.pdf")
        session.importFiles([reader.url, missing])
        await session.task?.value
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.book.sources.count, 1)
        XCTAssertEqual(session.book.arrangement, arranged)

        session.importFiles([reader.url])
        let canceled = try XCTUnwrap(session.task)
        session.cancel()
        session.importFiles([reader.url])
        let replacement = try XCTUnwrap(session.task)
        await canceled.value
        await replacement.value
        XCTAssertNil(session.error)
        XCTAssertEqual(session.book.pages.count, 2)
        session.book.step(back: true)
        XCTAssertEqual(session.book.arrangement, arranged)

        session.importFiles([reader.url])
        try session.book.change { $0[0].rotation = 180 }
        await session.task?.value
        XCTAssertEqual(session.book.pages.map(\.rotation), [180])
        let original = try Data(contentsOf: reader.url)
        session.save(Data(), to: reader.url) { XCTFail("Replaced the original") }
        await session.task?.value
        XCTAssertNotNil(session.error)
        XCTAssertEqual(try Data(contentsOf: reader.url), original)
        session.save(original, to: missing) { XCTFail("Published canceled save") }
        let save = try XCTUnwrap(session.task)
        session.cancel()
        await save.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        session.importFiles([reader.url])
        let pending = try XCTUnwrap(session.task)
        reader.close()
        await pending.value
        XCTAssertNil(session.progress)
        XCTAssertEqual(session.book.pages.map(\.rotation), [180])
    }

    func testOrganizerRejectsChangedPaneAndDismissedSession() async throws {
        let reader = try requiredForm()
        let other = try requiredForm()
        defer {
            reader.close()
            other.close()
        }
        reader.organize(beside: other)
        let session = try XCTUnwrap(reader.book)
        session.load()
        await session.task?.value
        session.addCompanion()
        let editor = try XCTUnwrap(other.editor)
        editor.select(.field("fullName"))
        editor.update("New value")
        await session.task?.value
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.book.arrangement, session.initial)
        session.addCompanion()
        let pending = try XCTUnwrap(session.task)
        reader.book = nil
        reader.organize()
        await pending.value
        XCTAssertEqual(session.book.arrangement, session.initial)
        XCTAssertTrue(try XCTUnwrap(reader.book).book.pages.isEmpty)
    }

    func testOrganizerSkipsDraftPromptForClosedPane() throws {
        let reader = try requiredForm()
        defer { reader.close() }
        let other = try requiredForm()
        let editor = try XCTUnwrap(other.editor)
        editor.select(.field("city"))
        editor.update("Portland")
        editor.finish()
        XCTAssertEqual(editor.requiredBlanks, 1)
        reader.organize(beside: other)
        let session = try XCTUnwrap(reader.book)
        other.close()
        session.addCompanion()
        XCTAssertNil(session.task)
        XCTAssertNil(session.error)
        XCTAssertThrowsError(try editor.pageSource()) { XCTAssertEqual($0 as? CopyError, .changed) }
    }

    func testOrganizerImageImportProtectedPreviewAndExportFailures() async throws {
        let reader = try requiredForm()
        defer { reader.close() }
        let session = try XCTUnwrap(BookSession())
        let folder = reader.url.deletingLastPathComponent()
        let image = folder.appendingPathComponent("Page.png")
        let bytes = try Data(contentsOf: reader.url)
        try PageBook.raster(bytes, page: 0, dpi: 72, jpeg: nil).write(to: image)
        session.importFiles([reader.url, image])
        await session.task?.value
        XCTAssertEqual(session.book.pages.map(\.name), ["Required.pdf", "Page.png"])
        let indices = IndexSet([0, 1])
        session.run("Preparing…") { book in
            try BookPreview(
                book, indices: indices, quality: .original, password: "Synthetic-123", dpi: nil, jpeg: nil)
        } apply: { preview in
            let document = try XCTUnwrap(PDFDocument(data: preview.bytes))
            XCTAssertTrue(document.isLocked)
            XCTAssertTrue(document.unlock(withPassword: "Synthetic-123"))
            XCTAssertEqual(document.pageCount, 2)
        }
        await session.task?.value
        XCTAssertNil(session.error)
        let single = IndexSet(integer: 4)
        XCTAssertThrowsError(try BookPreview.writeImages(bytes, indices: single, to: folder, dpi: 72, jpeg: nil)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists)
        }
        let failed = folder.appendingPathComponent("Partial")
        XCTAssertThrowsError(try BookPreview.writeImages(bytes, indices: single, to: failed, dpi: 5000, jpeg: nil)) {
            guard case SaveError.images("Partial") = $0 else { return XCTFail("Expected partial export error") }
        }
        let output = folder.appendingPathComponent("Images")
        try BookPreview.writeImages(bytes, indices: single, to: output, dpi: 72, jpeg: 0.8)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), ["Page-5.jpg"])
        let canceled = Task {
            try BookPreview.writeImages(bytes, indices: single, to: folder.appendingPathComponent("Canceled"),
                                        dpi: 72, jpeg: nil)
        }
        canceled.cancel()
        do {
            try await canceled.value
            XCTFail("Export should have stopped")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Canceled").path))
    }

    func testHostedOrganizerCancellation() async throws {
        let reader = try requiredForm()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReaderScreen(reader: reader))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        try await Task.sleep(for: .milliseconds(150))
        reader.organize()
        let session = try XCTUnwrap(reader.book)
        let deadline = ContinuousClock.now + .seconds(10)
        while session.loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(session.book.pages.count, 1)
        let sheet = try XCTUnwrap(window.attachedSheet)
        try session.book.change { $0[0].rotation = 90 }
        let arrangement = session.book.arrangement
        try await Task.sleep(for: .milliseconds(350))
        let compact = NSSize(width: 660, height: 430)
        sheet.setContentSize(compact)
        try await Task.sleep(for: .milliseconds(150))
        let content = try XCTUnwrap(sheet.contentView)
        XCTAssertEqual(content.bounds.size, compact)
        if checkVisibleLabels {
            let labels = try await visibleText(in: content, rect: content.bounds)
            XCTAssertTrue(labels.contains("Prepare Preview"), labels)
            XCTAssertTrue(labels.contains("Done"), labels)
        }
        let started = expectation(description: "Detached worker started")
        let gate = DispatchSemaphore(value: 0)
        session.run("Adding files…") { _ in
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)
            XCTAssertTrue(Task.isCancelled)
            return PageBook()
        } apply: { session.book = $0 }
        let pending = try XCTUnwrap(session.task)
        await fulfillment(of: [started], timeout: 10)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(session.progress)
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        sheet.sendEvent(escape)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(session.progress)
        session.importFiles([reader.url])
        let replacement = session.task
        gate.signal()
        await pending.value
        await replacement?.value
        XCTAssertNil(session.error)
        XCTAssertEqual(session.book.pages.count, 2)
        session.book.step(back: true)
        XCTAssertEqual(session.book.arrangement, arrangement)
        XCTAssertTrue(window.attachedSheet === sheet)
        reader.book = nil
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

    func testSelectionMenuMarksOriginalTextWithoutOpeningInspector() async throws {
        let url = try sample()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        defer { reader.close() }
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let selection = try XCTUnwrap(reader.document.findString("Annual", withOptions: []).first)
        reader.view.currentSelection = selection
        XCTAssertNil(reader.view.menu(for: event)?.item(withTitle: "Highlight"))
        let editor = try Editor(url: url, view: reader.view, store: DraftStore(url: url, root: root) { _ in key })
        reader.editor = editor
        let menu = try XCTUnwrap(reader.view.menu(for: event))
        for tool in [PageMark.Tool.highlight, .underline, .strike] {
            reader.view.currentSelection = selection
            let item = try XCTUnwrap(menu.item(withTitle: tool.title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            if tool == .highlight {
                XCTAssertTrue(editor.preparing)
                reader.view.clearSelection()
                let deadline = ContinuousClock.now + .seconds(10)
                while editor.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            }
            XCTAssertNil(editor.inspector)
            XCTAssertEqual(editor.marks.map(\.tool), [tool])
            editor.undo()
            XCTAssertTrue(editor.marks.isEmpty)
        }
        editor.openInspector(.redact)
        editor.replaceRegions([RedactionRegion(page: 0, bounds: CGRect(x: 35, y: 50, width: 100, height: 15))])
        editor.closeInspector()
        reader.view.currentSelection = selection
        XCTAssertNil(reader.view.menu(for: event)?.item(withTitle: "Highlight"))
        let stale = try XCTUnwrap(menu.item(withTitle: "Highlight"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stale.action), to: stale.target, from: stale))
        XCTAssertTrue(editor.marks.isEmpty)
        XCTAssertTrue(editor.flush())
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

    func testKeyboardPlacementAndSignatureApproval() throws {
        let reader = try requiredForm()
        let window = NSWindow(
            contentRect: reader.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = reader.view
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            reader.close()
        }
        let editor = try XCTUnwrap(reader.editor)
        let page = try XCTUnwrap(reader.document.page(at: 0))
        func key(_ value: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
        }
        let right = try key("\u{f703}", 124, [.shift, .numericPad, .function])
        let up = try key("\u{f700}", 126, [.numericPad, .function])
        let enter = try key("\r", 36)
        let escape = try key("\u{1b}", 53)
        XCTAssertFalse(editor.handlePlacementKey(right))
        editor.place()
        let guide = try XCTUnwrap(page.annotations.last)
        XCTAssertFalse(guide.shouldPrint)
        let initial = guide.bounds
        XCTAssertFalse(editor.handlePlacementKey(try key("\u{f700}", 126, .command)))
        window.sendEvent(right)
        window.sendEvent(up)
        XCTAssertEqual(page.annotations.last?.bounds, initial.offsetBy(dx: 10, dy: 1))
        XCTAssertNil(editor.draft)
        window.sendEvent(escape)
        XCTAssertFalse(editor.placing)
        XCTAssertNil(editor.target)
        editor.place()
        window.sendEvent(enter)
        XCTAssertNotNil(editor.target)
        editor.update("Keyboard text")
        editor.finish()
        XCTAssertEqual(editor.draft?.answers.overlays.first?.text, "Keyboard text")
        XCTAssertEqual(editor.draft?.undo.count, 1)

        editor.openInspector(.markup)
        editor.markTool = .oval
        editor.placeMarkup()
        window.sendEvent(up)
        window.sendEvent(enter)
        XCTAssertEqual(editor.selectedMark?.tool, .oval)
        XCTAssertEqual(editor.marks.count, 1)
        editor.undo()
        XCTAssertTrue(editor.marks.isEmpty)

        editor.openInspector(.sign)
        let original = VisualSignature(
            art: try .typed("Example"), page: 0, bounds: CGRect(x: 45, y: 85, width: 144, height: 36))
        editor.previewMark(original)
        window.sendEvent(right)
        XCTAssertEqual(editor.pendingMark?.bounds, original.bounds.offsetBy(dx: 10, dy: 0))
        XCTAssertFalse(editor.handlePlacementKey(enter))
        XCTAssertThrowsError(try editor.approveMark(), "Required field is blank")
        XCTAssertNil(editor.draft?.signatures)
        window.sendEvent(escape)
        XCTAssertNil(editor.pendingMark)
        XCTAssertTrue(editor.flush())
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
        XCTAssertThrowsError(try editor.pageSource())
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
        XCTAssertThrowsError(try editor.pageSource())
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

    func testFontLengthRepairPreservesClassicXrefEntries() throws {
        for eol in ["\n", "\r\n"] {
            func fixture(length: String, previous: String = "", free: String = "0000000000 00003 f") -> Data {
                var pdf = "%PDF-1.6\(eol)"
                func object(_ id: String, _ body: String) -> String {
                    let offset = pdf.utf8.count
                    pdf += "\(id) obj\(eol)\(body)\(eol)endobj\(eol)"
                    return String(format: "%010d", offset)
                }
                let catalog = object("1 0", "<< /Type /Catalog /Pages 2 0 R >>")
                let pages = object("2 0", "<< /Type /Pages /Count 1 /Kids [3 7 R] >>")
                let font = object("5 0", "<< /Length1 4\(length) >>\(eol)stream\(eol)abcd\(eol)endstream")
                let page = object(
                    "3 7", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << >> >>")
                let xref = pdf.utf8.count
                let rows = [
                    "0000000004 65535 f", "\(catalog) 00000 n", "\(pages) 00000 n",
                    "\(page) 00007 n", free, "\(font) 00000 n",
                ]
                pdf += "xref\(eol)0 6\(eol)"
                for row in rows { pdf += row + (eol == "\n" ? " \n" : "\r\n") }
                pdf += "trailer\(eol)<< /Size 6 /Root 1 0 R\(previous) >>\(eol)"
                pdf += "startxref\(eol)\(xref)\(eol)%%EOF\(eol)"
                return Data(pdf.utf8)
            }

            let repaired = try PDFKitOutput.completeFontLengths(fixture(length: ""))
            XCTAssertTrue(repaired.contains(Data("/Length1 4 /Length 4 >>".utf8)))
            let table = try XCTUnwrap(repaired.range(of: Data("xref\n0 6\n".utf8)))
            let trailer = try XCTUnwrap(repaired.range(of: Data("trailer".utf8)))
            let entries = repaired[table.upperBound..<trailer.lowerBound]
            XCTAssertEqual(entries.count, 6 * 20)
            XCTAssertEqual(entries.last, 10)
            let rows = entries.split(separator: 10)
            XCTAssertEqual(rows.map { $0.count + 1 }, [20, 20, 20, 20, 20, 20])
            let end = Data("startxref\n\(table.lowerBound)\n%%EOF\n".utf8)
            XCTAssertEqual(repaired.suffix(end.count), end)
            guard rows.count == 6 else { continue }
            XCTAssertEqual(String(decoding: rows[0], as: UTF8.self), "0000000004 65535 f ")
            XCTAssertEqual(String(decoding: rows[4], as: UTF8.self), "0000000000 00003 f ")
            for (number, generation) in [(1, 0), (2, 0), (3, 7), (5, 0)] {
                let header = Data("\(number) \(generation) obj".utf8)
                let offset = try XCTUnwrap(repaired.range(of: header)).lowerBound
                let expected = String(format: "%010d %05d n ", offset, generation)
                XCTAssertEqual(String(decoding: rows[number], as: UTF8.self), expected)
            }

            let complete = fixture(length: " /Length 4")
            XCTAssertEqual(try PDFKitOutput.completeFontLengths(complete), complete)
            XCTAssertThrowsError(try PDFKitOutput.completeFontLengths(fixture(length: "", previous: " /Prev 12")))
            for invalid in ["10000000000 00003 f", "0000000000 100000 f"] {
                XCTAssertThrowsError(try PDFKitOutput.completeFontLengths(fixture(length: "", free: invalid)))
            }
        }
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
