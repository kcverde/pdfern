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
                    $0.value.url.standardizedFileURL == url.standardizedFileURL
                }) {
                    existing.key.makeKeyAndOrderFront(nil)
                    gallery?.close()
                    recordRecent(existing.value.url)
                    continue
                }
                let access = FileAccess(url)
                let document = try Self.load(url)
                if document.isLocked && !unlock(document, name: url.lastPathComponent) { continue }
                guard document.pageCount > 0, document.page(at: 0) != nil else { throw OpenError.invalid }
                let reader = Reader(access: access, document: document)
                let window = makeWindow(title: url.lastPathComponent)
                if let origin = NSApp.mainWindow?.frame, !windows.isEmpty {
                    window.cascadeTopLeft(from: NSPoint(x: origin.minX, y: origin.maxY))
                }
                window.representedURL = url
                windows[window] = reader
                window.contentView = NSHostingView(
                    rootView: DropZone(open: open) {
                        ReaderScreen(reader: reader, recents: self.showRecents, choose: self.choosePDF)
                    })
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(reader.view)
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

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === gallery { gallery = nil }
        windows.removeValue(forKey: window)?.close()
        window.contentView = nil
    }
}
