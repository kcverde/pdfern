import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

#if SIGNED_UPDATES
    import Sparkle
#endif

// Block the window print action as well as a print shortcut routed to a nested PDFKit responder.
private final class ReaderWindow: NSWindow {
    weak var workspace: ReadingWindow?
    private var blocked: Bool { workspace?.available.contains { $0.editor?.hasRedactions == true } == true }

    override func printWindow(_ sender: Any?) {
        guard !blocked else { return }
        super.printWindow(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "p",
            blocked
        {
            NSSound.beep()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    #if SIGNED_UPDATES
        let updates = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    private var windows: [NSWindow: ReadingWindow] = [:]
    private var gallery: NSWindow?
    private let history = RecentStore()
    var current: ReadingWindow? { NSApp.mainWindow.flatMap { windows[$0] } }
    var active: Reader? { current?.active }

    func applicationWillFinishLaunching(_ notification: Notification) {
        installMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if SIGNED_UPDATES
            if !isTesting { updates.startUpdater() }
        #endif
        if windows.isEmpty && opening == nil && !isTesting { showRecents() }
    }

    private var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showRecents() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    @objc func choosePDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { open(panel.urls) }
    }

    private func makeWindow(title: String) -> NSWindow {
        let window = ReaderWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: true)
        window.title = title
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 660, height: 430)
        window.center()
        return window
    }

    @objc func showRecents() {
        if let gallery {
            gallery.makeKeyAndOrderFront(nil)
            return
        }
        history.load()
        let window = makeWindow(title: "PDFern")
        window.tabbingMode = .disallowed
        gallery = window
        window.contentView = NSHostingView(
            rootView: DropZone(open: open) {
                Recents(choose: self.choosePDF, open: self.open, history: self.history)
            })
        window.makeKeyAndOrderFront(nil)
    }

    private var opening: Task<Void, Never>?

    func open(_ urls: [URL]) {
        enqueueOpen(urls)
    }

    // Keep Finder batches and Open Beside in order, even while restoring a working copy.
    private func enqueueOpen(_ urls: [URL], completion: (() -> Void)? = nil) {
        opening = Task { [opening] in
            await opening?.value
            await openDocuments(urls)
            completion?()
        }
    }

    private func openDocuments(_ urls: [URL]) async {
        for url in urls {
            do {
                if let existing = workspaceFor(url) {
                    existing.0.makeKeyAndOrderFront(nil)
                    existing.1.activate(existing.2)
                    gallery?.close()
                    recordRecent(url)
                    continue
                }
                let access = FileAccess(url)
                let store = DraftStore(url: url)
                var saved: (Draft, Data)?
                var readOnly = false
                var detached = false
                var changed = false
                do {
                    (saved, changed) = try await Task.detached(priority: .userInitiated) {
                        guard let saved = try store.restore() else { return (nil, false) }
                        return (saved, (try? saved.0.matches(url)) != true)
                    }.value
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Working copy unavailable"
                    alert.informativeText = error as? CopyError == .draftBusy
                        ? CopyError.draftBusy.localizedDescription
                        : "Your saved work is unchanged. Check Keychain access and reopen the file to retry."
                    alert.addButton(withTitle: "View Original Only")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { continue }
                    readOnly = true
                }
                if changed {
                    let alert = NSAlert()
                    alert.messageText = "The original has changed"
                    alert.informativeText =
                        "Your edits belong to the saved version. The current file can be viewed separately without applying those edits."
                    alert.addButton(withTitle: "Open Saved Version")
                    alert.addButton(withTitle: "View Current File")
                    alert.addButton(withTitle: "Cancel")
                    switch alert.runModal() {
                    case .alertFirstButtonReturn: detached = true
                    case .alertSecondButtonReturn:
                        readOnly = true
                        saved = nil
                    default: continue
                    }
                }
                var unlockedSource: SourceStamp?
                let display: PDFDocument
                var prepared: Editor.Prepared?
                if let saved {
                    prepared = try await Task.detached(priority: .userInitiated) {
                        try Editor.prepare(saved.1)
                    }.value
                    guard let frozen = PDFDocument(data: saved.1) else { throw CopyError.unavailable }
                    display = frozen
                } else {
                    let stamp = try? SourceStamp(url)
                    display = try Self.load(url)
                    if display.isLocked {
                        guard unlock(display, name: url.lastPathComponent) else { continue }
                        if !readOnly, let stamp, (try? SourceStamp(url)) == stamp { unlockedSource = stamp }
                    }
                }
                guard display.pageCount > 0, display.page(at: 0) != nil else { throw OpenError.invalid }
                let reader = Reader(access: access, document: display, unlockedSource: unlockedSource)
                if !readOnly && !display.isEncrypted {
                    reader.editor = try Editor(
                        url: url, view: reader.view, store: store, prepared: prepared, draft: saved?.0,
                        detached: detached)
                }
                let window = makeWindow(title: url.lastPathComponent)
                if let origin = NSApp.mainWindow?.frame, !windows.isEmpty {
                    window.cascadeTopLeft(from: NSPoint(x: origin.minX, y: origin.maxY))
                }
                if !detached { window.representedURL = url } else { window.title += " — Saved Version" }
                install(reader, in: window)
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(reader.view)
                reader.editor?.restoreViewport()
                reader.startScanning(frozen: saved?.1)
                gallery?.close()
                recordRecent(url)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open “\(url.lastPathComponent)”"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
        if windows.isEmpty && gallery == nil { showRecents() }
    }

    private func workspaceFor(_ url: URL) -> (NSWindow, ReadingWindow, Reader)? {
        for (window, workspace) in windows {
            if let reader = workspace.available.first(where: {
                $0.url.resolvingSymlinksInPath().standardizedFileURL
                    == url.resolvingSymlinksInPath().standardizedFileURL
            }) {
                return (window, workspace, reader)
            }
        }
        return nil
    }

    private func install(_ reader: Reader, in window: NSWindow) {
        let workspace = ReadingWindow(reader)
        windows[window] = workspace
        (window as? ReaderWindow)?.workspace = workspace
        workspace.changed = { [weak window] active in
            window?.title = active.url.lastPathComponent
            window?.representedURL = active.url
        }
        workspace.split = { [weak self, weak window] in
            guard let self, let window else { return }
            self.compare(in: window)
        }
        workspace.separate = { [weak self, weak workspace] in
            guard let self, let workspace, !workspace.active.hasModalSheet,
                let second = workspace.secondary else { return }
            workspace.detach()
            let other = self.makeWindow(title: second.url.lastPathComponent)
            if second.editor?.detached != true { other.representedURL = second.url }
            self.install(second, in: other)
            other.makeKeyAndOrderFront(nil)
        }
        window.contentView = NSHostingView(
            rootView: DropZone(open: open) {
                ReaderScreen(
                    reader: workspace.active, recents: self.showRecents, choose: self.choosePDF,
                    workspace: workspace)
            })
    }

    private func compare(in window: NSWindow) {
        guard let workspace = windows[window], workspace.secondary == nil, !workspace.active.hasModalSheet,
            workspace.primary.editor?.exporting != true
        else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf]
        picker.prompt = "Open Beside"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        if workspaceFor(url) != nil {
            attach(url, to: window)
        } else {
            enqueueOpen([url]) { [weak self, weak window] in
                if let window { self?.attach(url, to: window) }
            }
        }
    }

    private func attach(_ url: URL, to window: NSWindow) {
        guard let workspace = windows[window], workspace.secondary == nil, !workspace.active.hasModalSheet,
            workspace.primary.editor?.exporting != true,
            let (other, container, reader) = workspaceFor(url), other !== window,
            container.secondary == nil, reader.editor?.exporting != true, !reader.hasModalSheet,
            reader.editor?.detached != true, workspace.primary.editor?.detached != true
        else {
            NSSound.beep()
            return
        }
        windows.removeValue(forKey: other)
        other.contentView = nil
        other.close()
        workspace.attach(reader)
        window.makeKeyAndOrderFront(nil)
    }

    private func recordRecent(_ url: URL) {
        DispatchQueue.main.async { self.history.record(url) }
    }

    enum OpenError: LocalizedError {
        case unavailable, invalid
        var errorDescription: String? {
            switch self {
            case .unavailable: "The file isn’t accessible. Locate it again with Open PDF."
            case .invalid: "This file is damaged or isn’t a supported PDF."
            }
        }
    }

    static func load(_ url: URL) throws -> PDFDocument {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
            throw OpenError.unavailable
        }
        guard
            try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw OpenError.invalid }
        guard let pdf = PDFDocument(url: url) else { throw OpenError.invalid }
        return pdf
    }

    private func unlock(_ document: PDFDocument, name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Unlock “\(name)”"
        alert.informativeText = "Enter the document password. PDFern won’t save it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Unlock")
        alert.addButton(withTitle: "Cancel")
        while alert.runModal() == .alertFirstButtonReturn {
            let unlocked = document.unlock(withPassword: field.stringValue)
            field.stringValue = ""
            if unlocked { return true }
            alert.informativeText = "Incorrect password. Try again."
        }
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil, windows[sender]?.active.hasModalSheet != true else {
            NSSound.beep()
            return false
        }
        guard let workspace = windows[sender] else { return true }
        for reader in workspace.available {
            if let editor = reader.editor, !canClose(editor, reader: reader, in: sender) {
                workspace.activate(reader)
                return false
            }
        }
        return true
    }

    private func canClose(_ editor: Editor, reader: Reader, in sender: NSWindow) -> Bool {
        if editor.exporting {
            NSSound.beep()
            return false
        }
        guard sender.makeFirstResponder(nil) else { return false }
        editor.finish()
        if editor.flush() { return true }
        let alert = NSAlert()
        alert.messageText = "The working copy couldn’t be saved"
        if editor.saveConflict {
            alert.informativeText = CopyError.draftConflict.localizedDescription
        } else if editor.hasRedactions {
            alert.informativeText = "Keep this window open to retry saving the pending regions. Ordinary export is disabled."
        } else if editor.overflow {
            alert.informativeText = "Retry saving the working copy or shorten the overflowing text before using Save As."
        } else {
            alert.informativeText = "Keep this window open to retry or save a separate PDF."
        }
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Retry").isEnabled = !editor.saveConflict
        alert.addButton(withTitle: "Save As…").isEnabled = reader.canSaveAs
        let discard = alert.addButton(withTitle: "Close Without Saving")
        discard.hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return editor.flush()
        case NSApplication.ModalResponse(rawValue: 1003): return true
        case .alertThirdButtonReturn: reader.saveAs()
        default: break
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let gallery, gallery.attachedSheet != nil {
            gallery.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        for window in windows.keys where !windowShouldClose(window) {
            window.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        return .terminateNow
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === gallery { gallery = nil }
        windows.removeValue(forKey: window)?.available.forEach { $0.close() }
        window.contentView = nil
    }
}
