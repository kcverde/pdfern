import PDFKit
import SwiftUI

// Each window owns its toolbar. Only the order of the items is shared between documents.
final class ReaderToolbar: NSToolbar, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    private typealias Command = Application.Command
    private typealias ID = NSToolbarItem.Identifier
    private static let navigation = ID("Page Navigation")
    private static let zoom = ID("Zoom")
    private static let layout = ID("Page Layout")
    private static let tools = ID("Tools")
    private static let open = ID("Open PDF…")
    private let workspace: ReadingWindow

    init(workspace: ReadingWindow, autosave: Bool = true) {
        self.workspace = workspace
        super.init(identifier: .init(autosave ? "PDFern.Reader" : UUID().uuidString))
        delegate = self
        displayMode = .iconOnly
        allowsUserCustomization = true
        autosavesConfiguration = autosave
        observeDocument()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            ID(Command.pages.rawValue), Self.navigation, Self.zoom, .flexibleSpace,
            ID(Command.find.rawValue), ID(Command.scan.rawValue), Self.tools, ID(Command.fill.rawValue),
            ID(Command.autofill.rawValue), ID(Command.sign.rawValue), ID(Command.printDocument.rawValue),
            ID(Command.saveAs.rawValue),
        ]
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Command.pages, .find, .scan, .ask].map { ID($0.rawValue) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let optional: [Command] = [.markup, .organize, .ask, .review, .save, .export, .larger, .smaller, .fit, .width]
        return toolbarDefaultItemIdentifiers(toolbar) + [Self.open, Self.layout, .space]
            + optional.map { ID($0.rawValue) }
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar inserted: Bool
    ) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch id {
        case Self.navigation:
            item = NSToolbarItem(itemIdentifier: id)
            let host = NSHostingView(rootView: PageNavigation(workspace: workspace))
            host.sizingOptions = [.intrinsicContentSize, .minSize, .maxSize]
            item.view = host
            let overflow = NSMenuItem()
            overflow.title = id.rawValue
            overflow.submenu = menu([.previous, .next, .first, .last])
            item.menuFormRepresentation = overflow
            item.visibilityPriority = .high
        case Self.zoom, Self.layout, Self.tools:
            let dropdown = NSMenuToolbarItem(itemIdentifier: id)
            if id == Self.zoom {
                dropdown.menu = menu([.larger, .smaller, nil, .fit, .width, nil])
                for percent in [50, 75, 100, 125, 150, 200, 400] {
                    let choice = dropdown.menu.addItem(
                        withTitle: "\(percent)%", action: #selector(setZoom(_:)), keyEquivalent: "")
                    choice.tag = percent
                    choice.target = self
                }
                dropdown.visibilityPriority = .high
            } else if id == Self.layout {
                dropdown.menu = menu(Command.layouts)
                dropdown.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Page layout")
            } else {
                dropdown.menu = menu([
                    .markup, .organize, .ask, nil, .compare, .separate, nil, .redact
                ])
                dropdown.menu.addItem(.separator())
                let layout = dropdown.menu.addItem(withTitle: Self.layout.rawValue, action: nil, keyEquivalent: "")
                layout.submenu = menu(Command.layouts)
                dropdown.image = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Tools")
            }
            item = dropdown
        case Self.open:
            item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Open PDF")
            item.target = NSApp.delegate
            item.action = #selector(Application.choosePDF)
        default:
            guard let command = Command(rawValue: id.rawValue) else { return nil }
            item = NSToolbarItem(itemIdentifier: id)
            item.target = self
            item.action = #selector(performItem(_:))
            item.menuFormRepresentation = menuItem(command)
            let symbols: [Command: String] = [
                .pages: "sidebar.left", .find: "magnifyingglass", .scan: "text.viewfinder",
                .sign: "signature", .printDocument: "printer", .markup: "pencil.tip",
                .organize: "rectangle.grid.2x2", .ask: "text.bubble", .review: "checklist",
                .save: "doc", .export: "photo.on.rectangle", .larger: "plus.magnifyingglass",
                .smaller: "minus.magnifyingglass", .fit: "arrow.down.right.and.arrow.up.left",
                .width: "arrow.left.and.right",
            ]
            if let symbol = symbols[command] {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: command.rawValue)
            } else {
                item.title = command == .autofill ? "Autofill" : command.rawValue
                item.visibilityPriority = .high
            }
            if [.scan, .sign, .printDocument].contains(command) { item.visibilityPriority = .low }
        }
        item.label = id.rawValue
        item.paletteLabel = item.label
        item.toolTip = item.label
        item.isBordered = true
        update(item)
        return item
    }

    private func menu(_ commands: [Command?]) -> NSMenu {
        let menu = NSMenu()
        for command in commands { menu.addItem(command.map(menuItem) ?? .separator()) }
        return menu
    }

    private func menuItem(_ command: Command) -> NSMenuItem {
        let item = NSMenuItem(title: command.rawValue, action: #selector(performMenuItem(_:)), keyEquivalent: "")
        item.representedObject = command
        item.target = self
        return item
    }

    private func observeDocument() {
        withObservationTracking {
            let reader = workspace.active
            _ = reader.zoom
            _ = reader.editor?.showing
            let panel: Command? = switch reader.panel {
            case .pages: .pages
            case .search: .find
            case .scan: .scan
            case .ask: .ask
            case nil: nil
            }
            selectedItemIdentifier = panel.map { ID($0.rawValue) }
            for item in items { update(item) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeDocument() }
        }
    }

    private func update(_ item: NSToolbarItem) {
        let reader = workspace.active
        switch item.itemIdentifier {
        case Self.navigation:
            if #available(macOS 15, *) { item.isHidden = reader.document.pageCount <= 1 }
        case Self.zoom:
            item.title = "\(reader.zoom)%"
        case ID(Command.fill.rawValue):
            item.title = reader.editor?.showing == true ? "Done" : "Fill"
            item.menuFormRepresentation?.title = item.title
        case ID(Command.pages.rawValue):
            item.toolTip = reader.panel == .pages ? "Hide Thumbnails (⌘1)" : "Show Thumbnails (⌘1)"
        default: break
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = Command(rawValue: item.itemIdentifier.rawValue) else { return true }
        if command == .printDocument { item.toolTip = workspace.printBlockReason ?? "Print (⌘P)" }
        return workspace.canRun(command)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setZoom(_:)) {
            item.state = item.tag == workspace.active.zoom ? .on : .off
            return !workspace.active.hasModalSheet
        }
        return workspace.validateCommand(item)
    }

    @objc private func setZoom(_ item: NSMenuItem) {
        guard !workspace.active.hasModalSheet else { return }
        workspace.active.view.autoScales = false
        workspace.active.view.scaleFactor = CGFloat(item.tag) / 100
    }

    @objc private func performItem(_ item: NSToolbarItem) {
        if let command = Command(rawValue: item.itemIdentifier.rawValue) { perform(command) }
    }

    @objc private func performMenuItem(_ item: NSMenuItem) {
        if let command = item.representedObject as? Command { perform(command) }
    }

    private func perform(_ command: Command) {
        if command == .fill, workspace.canRun(command), let editor = workspace.active.editor, editor.showing {
            editor.inspector = nil
            editor.toggle()
        } else {
            workspace.run(command)
        }
    }
}

private struct PageNavigation: View {
    let workspace: ReadingWindow
    @State private var number = ""
    @FocusState private var editing: Bool

    var body: some View {
        let reader = workspace.active
        let count = reader.document.pageCount
        if count > 1 {
            // The whole count is an editable target. Reserve room for the last page so the arrows stay put.
            let digits = String(count).count
            HStack(spacing: 0) {
                step("Previous Page", "chevron.left", enabled: reader.hasPrevious) { workspace.run(.previous) }
                TextField("Page", text: $number)
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .foregroundStyle(editing ? Color(nsColor: .labelColor) : .clear)
                    .frame(width: max(50, CGFloat(digits) * 17 + 28), height: 22)
                    .overlay {
                        if editing {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .allowsHitTesting(false)
                        } else {
                            Text(verbatim: "\(reader.pageNumber) of \(count)")
                                .foregroundStyle(Color(nsColor: .labelColor))
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                    .font(.body.monospacedDigit())
                    .focused($editing).accessibilityLabel("Page number, \(count) pages")
                    .help("Go to Page")
                    .onExitCommand { finish(reader) }
                    .onSubmit {
                        if let target = Int(number.trimmingCharacters(in: .whitespaces)) { reader.go(to: target) }
                        finish(reader)
                    }
                step("Next Page", "chevron.right", enabled: reader.hasNext) { workspace.run(.next) }
            }.fixedSize()
                .onChange(of: ObjectIdentifier(reader), initial: true) {
                    editing = false
                    number = String(reader.pageNumber)
                }
                .onChange(of: reader.pageNumber) { number = String(reader.pageNumber) }
                .onChange(of: editing) {
                    if editing {
                        // A click anywhere in “2 of 12” should let the user type a replacement immediately.
                        if let field = reader.view.window?.firstResponder as? NSTextView, field.isFieldEditor {
                            field.selectAll(nil)
                        }
                    } else {
                        number = String(reader.pageNumber)
                    }
                }
        } else {
            // AppKit measures even the hidden item when it builds the toolbar.
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private func step(_ name: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }.buttonStyle(.borderless).disabled(!enabled).accessibilityLabel(name).help(name)
    }

    private func finish(_ reader: Reader) {
        editing = false
        number = String(reader.pageNumber)
        reader.view.window?.makeFirstResponder(reader.view)
    }
}
