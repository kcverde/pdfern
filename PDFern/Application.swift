import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    private var windows: [NSWindow: Reader] = [:]
    private var gallery: NSWindow?
    private let history = RecentStore()
    var active: Reader? { NSApp.mainWindow.flatMap { windows[$0] } }

    func applicationWillFinishLaunching(_ notification: Notification) {
        installMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty && !isTesting { showRecents() }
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
        let window = NSWindow(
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

    func open(_ urls: [URL]) {
        for url in urls {
            do {
                if let existing = windows.first(where: {
                    $0.value.url.resolvingSymlinksInPath().standardizedFileURL
                        == url.resolvingSymlinksInPath().standardizedFileURL
                }) {
                    existing.key.makeKeyAndOrderFront(nil)
                    gallery?.close()
                    recordRecent(existing.value.url)
                    continue
                }
                let access = FileAccess(url)
                let store = DraftStore(url: url)
                var saved: (Draft, Data)?
                var readOnly = false
                var detached = false
                do { saved = try store.restore() } catch {
                    let alert = NSAlert()
                    alert.messageText = "Working copy unavailable"
                    alert.informativeText =
                        "Your saved work is unchanged. Check Keychain access and reopen the file to retry."
                    alert.addButton(withTitle: "View Original Only")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { continue }
                    readOnly = true
                }
                if let draft = saved?.0, (try? draft.matches(url)) != true {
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
                let display: PDFDocument
                if let saved {
                    guard let frozen = PDFDocument(data: saved.1) else { throw CopyError.unavailable }
                    display = frozen
                } else {
                    display = try Self.load(url)
                    if display.isLocked && !unlock(display, name: url.lastPathComponent) { continue }
                }
                guard display.pageCount > 0, display.page(at: 0) != nil else { throw OpenError.invalid }
                let reader = Reader(access: access, document: display)
                if !readOnly && !display.isEncrypted {
                    reader.editor = try Editor(
                        url: url, view: reader.view, store: store, restored: saved, detached: detached)
                }
                let window = makeWindow(title: url.lastPathComponent)
                if let origin = NSApp.mainWindow?.frame, !windows.isEmpty {
                    window.cascadeTopLeft(from: NSPoint(x: origin.minX, y: origin.maxY))
                }
                if !detached { window.representedURL = url } else { window.title += " — Saved Version" }
                windows[window] = reader
                window.contentView = NSHostingView(
                    rootView: DropZone(open: open) {
                        ReaderScreen(reader: reader, recents: self.showRecents, choose: self.choosePDF)
                    })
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
        guard let editor = windows[sender]?.editor else { return true }
        if editor.exporting {
            NSSound.beep()
            return false
        }
        guard sender.makeFirstResponder(nil) else { return false }
        editor.finish()
        if editor.flush() { return true }
        let alert = NSAlert()
        alert.messageText = "The working copy couldn’t be saved"
        alert.informativeText = "Keep this window open to retry or export a separate PDF."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Export Copy…")
        let discard = alert.addButton(withTitle: "Close Without Saving")
        discard.hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return editor.flush()
        case NSApplication.ModalResponse(rawValue: 1003): return true
        case .alertThirdButtonReturn: editor.export(.editable)
        default: break
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for window in windows.keys where !windowShouldClose(window) {
            window.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        return .terminateNow
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === gallery { gallery = nil }
        windows.removeValue(forKey: window)?.close()
        window.contentView = nil
    }
}
