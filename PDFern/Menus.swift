import PDFKit

#if SIGNED_UPDATES
    import Sparkle
#endif

extension Application: NSMenuItemValidation {
    enum Command: String, CaseIterable {
        case save = "Save Draft"
        case saveAs = "Save PDF Copy…"
        case export = "Export Images…"
        case printDocument = "Print…"
        case fill = "Fill Form"
        case review = "Review Answers"
        case sign = "Sign…"
        case autofill = "Autofill…"
        case redact = "Redact (Experimental)…"
        case markup = "Markup"
        case organize = "Organize & Export…"
        case ask = "Ask PDF"
        case compare = "Open Beside…"
        case separate = "Separate Windows"
        case find = "Find…"
        case nextHit = "Find Next"
        case previousHit = "Find Previous"
        case pages = "Toggle Thumbnails"
        case scan = "Recognized Text and Fields"
        case continuous = "Continuous"
        case single = "Single Page"
        case facing = "Facing Pages"
        case facingContinuous = "Facing Continuous"
        case larger = "Zoom In"
        case smaller = "Zoom Out"
        case actual = "Actual Size"
        case fit = "Fit Page"
        case width = "Fit Width"
        case next = "Next Page"
        case previous = "Previous Page"
        case first = "First Page"
        case last = "Last Page"
        case back = "Back"
        case forward = "Forward"

        static let layouts: [Command] = [.continuous, .single, .facing, .facingContinuous]

        var key: String {
            switch self {
            case .fill: "f"
            case .review: "r"
            case .save, .saveAs, .sign: "s"
            case .export: "e"
            case .printDocument: "p"
            case .autofill: "7"
            case .markup: "3"
            case .organize: "4"
            case .ask: "5"
            case .compare: "6"
            case .separate, .redact, .continuous, .single, .facing, .facingContinuous: ""
            case .find: "f"
            case .nextHit, .previousHit: "g"
            case .pages: "1"
            case .scan: "2"
            case .larger: "="
            case .smaller: "-"
            case .actual: "0"
            case .fit: "9"
            case .width: "8"
            case .next: "\u{f701}"
            case .previous: "\u{f700}"
            case .first: "\u{f729}"
            case .last: "\u{f72b}"
            case .back: "["
            case .forward: "]"
            }
        }
    }

    func installMenus() {
        let bar = NSMenu()
        NSApp.mainMenu = bar
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: name)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }
        func add(_ menu: NSMenu, _ title: String, _ key: String, _ action: Selector, target: AnyObject? = nil) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = target
        }
        func commands(_ menu: NSMenu, _ list: [Command]) {
            for command in list {
                let item = menu.addItem(
                    withTitle: command.rawValue, action: #selector(runCommand(_:)), keyEquivalent: command.key)
                item.target = self
                item.representedObject = command
                if [.next, .previous, .sign].contains(command) {
                    item.keyEquivalentModifierMask = [.command, .option]
                }
                if [.previousHit, .fill, .review, .saveAs, .export].contains(command) {
                    item.keyEquivalentModifierMask = [.command, .shift]
                }
            }
        }
        let app = menu("PDFern")
        add(app, "About PDFern", "", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        #if SIGNED_UPDATES
            add(
                app, "Check for Updates…", "", #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                target: updates)
            add(app, "Automatically Check for Updates", "", #selector(toggleUpdateChecks), target: self)
            add(app, "Automatically Download Updates", "", #selector(toggleUpdateDownloads), target: self)
        #endif
        app.addItem(.separator())
        add(app, "Hide PDFern", "h", #selector(NSApplication.hide(_:)))
        add(app, "Quit PDFern", "q", #selector(NSApplication.terminate(_:)))
        let file = menu("File")
        add(file, "Open PDF…", "o", #selector(choosePDF), target: self)
        add(file, "Show Recents", "r", #selector(showRecents), target: self)
        file.addItem(.separator())
        add(file, "Close Window", "w", #selector(NSWindow.performClose(_:)))
        commands(file, [.save, .saveAs, .export])
        file.addItem(.separator())
        commands(file, [.printDocument])
        let edit = menu("Edit")
        add(edit, "Undo", "z", #selector(undo(_:)))
        add(edit, "Redo", "z", #selector(redo(_:)))
        edit.items.last?.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        add(edit, "Cut", "x", #selector(NSText.cut(_:)))
        add(edit, "Copy", "c", #selector(NSText.copy(_:)))
        add(edit, "Paste", "v", #selector(NSText.paste(_:)))
        add(edit, "Select All", "a", #selector(NSText.selectAll(_:)))
        edit.addItem(.separator())
        commands(edit, [.find, .nextHit, .previousHit])
        let view = menu("View")
        commands(view, [.pages, .scan])
        let layout = NSMenu(title: "Page Layout")
        view.addItem(withTitle: layout.title, action: nil, keyEquivalent: "").submenu = layout
        commands(layout, Command.layouts)
        view.addItem(.separator())
        commands(view, [.larger, .smaller, .actual, .fit, .width])
        view.addItem(.separator())
        add(view, "Show Toolbar", "t", #selector(NSWindow.toggleToolbarShown(_:)))
        view.items.last?.keyEquivalentModifierMask = [.command, .option]
        add(view, "Customize Toolbar…", "", #selector(NSWindow.runToolbarCustomizationPalette(_:)))
        view.addItem(.separator())
        add(view, "Enter Full Screen", "f", #selector(NSWindow.toggleFullScreen(_:)))
        view.items.last?.keyEquivalentModifierMask = [.control, .command]
        let tools = menu("Tools")
        commands(tools, [.markup, .fill, .autofill, .review, .sign])
        tools.addItem(.separator())
        commands(tools, [.organize, .ask])
        tools.addItem(.separator())
        commands(tools, [.compare, .separate])
        tools.addItem(.separator())
        commands(tools, [.redact])
        let go = menu("Go")
        commands(go, [.back, .forward, .previous, .next, .first, .last])
        let window = menu("Window")
        add(window, "Minimize", "m", #selector(NSWindow.performMiniaturize(_:)))
        add(window, "Zoom", "", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = window
    }

    #if SIGNED_UPDATES
        @objc private func toggleUpdateChecks() {
            let updater = updates.updater
            if updater.automaticallyChecksForUpdates { updater.automaticallyDownloadsUpdates = false }
            updater.automaticallyChecksForUpdates.toggle()
        }
        @objc private func toggleUpdateDownloads() {
            if updates.updater.automaticallyChecksForUpdates {
                updates.updater.automaticallyDownloadsUpdates.toggle()
            }
        }
    #endif

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        #if SIGNED_UPDATES
            if item.action == #selector(toggleUpdateChecks) {
                item.state = updates.updater.automaticallyChecksForUpdates ? .on : .off
                return true
            }
            if item.action == #selector(toggleUpdateDownloads) {
                item.state = updates.updater.automaticallyDownloadsUpdates ? .on : .off
                return updates.updater.automaticallyChecksForUpdates
            }
        #endif
        if active?.hasModalSheet == true { return false }
        if item.action == #selector(undo(_:)) { return active?.editor?.canUndo == true }
        if item.action == #selector(redo(_:)) { return active?.editor?.canRedo == true }
        guard item.action == #selector(runCommand(_:)) else { return true }
        return current?.validateCommand(item) == true
    }

    @objc func undo(_ sender: Any?) {
        guard let active, !active.hasModalSheet else { return }
        active.editor?.undo()
    }
    @objc func redo(_ sender: Any?) {
        guard let active, !active.hasModalSheet else { return }
        active.editor?.undo(redo: true)
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        if let command = item.representedObject as? Command { current?.run(command) }
    }
}

// Menu bar, toolbar, and overflow items all target the active pane of the same window.
extension ReadingWindow {
    func validateCommand(_ item: NSMenuItem) -> Bool {
        guard let command = item.representedObject as? Application.Command else { return false }
        switch command {
        case .pages: item.title = active.panel == .pages ? "Hide Thumbnails" : "Show Thumbnails"
        case .continuous: item.state = active.mode == .singlePageContinuous ? .on : .off
        case .single: item.state = active.mode == .singlePage ? .on : .off
        case .facing: item.state = active.mode == .twoUp ? .on : .off
        case .facingContinuous: item.state = active.mode == .twoUpContinuous ? .on : .off
        default: break
        }
        return canRun(command)
    }

    func canRun(_ command: Application.Command) -> Bool {
        let reader = active
        guard !reader.hasModalSheet else { return false }
        switch command {
        case .save:
            return reader.editor?.hasDraft == true && reader.editor?.exporting == false
        case .saveAs, .export: return reader.canSaveAs
        case .printDocument: return canPrint
        case .redact:
            return reader.editor != nil && reader.document.allowsCopying && reader.document.allowsPrinting
        case .review: return reader.editor?.review != nil && reader.editor?.hasRedactions == false
        case .fill, .sign, .autofill, .markup, .organize: return reader.editor?.hasRedactions == false
        case .ask:
            return reader.editor?.hasRedactions != true && !reader.document.isEncrypted
                && reader.document.allowsCopying
        case .compare: return secondary == nil
        case .separate: return secondary != nil
        case .scan: return reader.scans != nil
        case .nextHit, .previousHit: return !reader.hits.isEmpty
        case .back: return reader.view.canGoBack
        case .forward: return reader.view.canGoForward
        case .next, .last: return reader.hasNext
        case .previous, .first: return reader.hasPrevious
        default: return true
        }
    }

    func run(_ command: Application.Command) {
        guard canRun(command) else { return }
        let reader = active
        switch command {
        case .save: reader.editor?.saveWorkingCopy()
        case .saveAs: reader.saveAs()
        case .export: reader.saveAs(.png)
        case .printDocument: printDocument()
        case .fill:
            reader.editor?.inspector = nil
            if reader.editor?.showing == false { reader.editor?.toggle() }
        case .review: reader.editor?.openInspector(.review)
        case .sign: reader.editor?.openInspector(.sign)
        case .autofill: reader.editor?.openAutofill()
        case .redact: reader.editor?.openInspector(.redact)
        case .markup: reader.editor?.openInspector(.markup)
        case .organize: reader.organize(beside: available.first { $0 !== reader })
        case .ask: reader.ask()
        case .compare: split?()
        case .separate: separate?()
        case .find: reader.showSearch()
        case .nextHit: reader.step(1)
        case .previousHit: reader.step(-1)
        case .pages: reader.togglePages()
        case .scan: reader.toggleScan()
        case .continuous: reader.mode = .singlePageContinuous
        case .single: reader.mode = .singlePage
        case .facing: reader.mode = .twoUp
        case .facingContinuous: reader.mode = .twoUpContinuous
        case .larger: reader.view.zoomIn(nil)
        case .smaller: reader.view.zoomOut(nil)
        case .actual:
            reader.view.autoScales = false
            reader.view.scaleFactor = 1
        case .fit: reader.fitPage()
        case .width: reader.fitWidth()
        case .next: reader.view.goToNextPage(nil)
        case .previous: reader.view.goToPreviousPage(nil)
        case .first: reader.go(to: 1)
        case .last: reader.go(to: reader.document.pageCount)
        case .back: reader.view.goBack(nil)
        case .forward: reader.view.goForward(nil)
        }
    }
}
