import PDFKit
import SwiftUI

@MainActor @Observable
final class ReadingWindow {
    let primary: Reader
    private(set) var secondary: Reader?
    private(set) var active: Reader
    var synchronized = false
    var changed: ((Reader) -> Void)?
    var split: (() -> Void)?
    var separate: (() -> Void)?
    var available: [Reader] { [primary] + [secondary].compactMap { $0 } }
    var printBlockReason: String? {
        if active.hasModalSheet { return "Close the open sheet before printing." }
        if let reason = active.view.printBlockReason { return reason }
        if let other = available.first(where: { $0 !== active }), let reason = other.view.printBlockReason {
            return "Other pane · " + reason
        }
        return nil
    }
    var canPrint: Bool { printBlockReason == nil }
    var showPrintNotice = false

    func explainPrintBlock() {
        guard let reason = printBlockReason else { return }
        showPrintNotice = true
        if let window = active.view.window {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                userInfo: [.announcement: reason, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    private var syncing = false

    init(_ reader: Reader) {
        primary = reader
        active = reader
    }

    func printDocument() {
        guard canPrint else { return }
        active.view.print(with: .shared, autoRotate: true, pageScaling: .pageScaleDownToFit)
    }

    func attach(_ other: Reader) {
        guard other !== primary, secondary == nil else { return }
        secondary = other
        for reader in available {
            reader.view.activatePane = { [weak self, weak reader] in
                if let reader { self?.activate(reader) }
            }
        }
        activate(other)
    }

    func activate(_ reader: Reader) {
        guard reader !== active, !active.hasModalSheet, available.contains(where: { $0 === reader }) else {
            return
        }
        active.editor?.cancelPreparation()
        active.editor?.finish()
        active.editor?.inspector = nil
        active.panel = nil
        active = reader
        changed?(reader)
        reader.view.window?.makeFirstResponder(reader.view)
    }

    func detach() {
        activate(primary)
        for reader in available { reader.view.activatePane = nil }
        secondary = nil
        synchronized = false
    }

    func sync(_ clip: NSClipView) {
        guard synchronized, !syncing, let secondary,
            clip === active.view.documentView?.enclosingScrollView?.contentView,
            let page = active.view.currentPage
        else { return }
        let other = active === primary ? secondary : primary
        let index = active.document.index(for: page)
        guard index < active.document.pageCount, other.document.pageCount > 0,
            let target = other.document.page(at: min(index, other.document.pageCount - 1))
        else { return }
        let sourceBox = active.view.convert(page.bounds(for: .cropBox), from: page)
        guard sourceBox.height > 0 else { return }
        let fraction =
            index >= other.document.pageCount
            ? 1 : min(1, max(0, (sourceBox.maxY - active.view.bounds.maxY) / sourceBox.height))
        syncing = true
        defer { syncing = false }
        let box = target.bounds(for: .cropBox)
        let display = other.view.convert(box, from: target)
        let point = other.view.convert(
            CGPoint(x: display.minX, y: display.maxY - fraction * display.height), to: target)
        other.view.go(to: PDFDestination(page: target, at: point))
    }
}

struct SplitCanvas: View {
    @Bindable var workspace: ReadingWindow
    var body: some View {
        VStack(spacing: 0) {
            if workspace.secondary != nil {
                HStack {
                    Toggle("Sync scroll", isOn: $workspace.synchronized).toggleStyle(.switch).controlSize(
                        .small)
                    Spacer()
                    Button("Separate Windows") { workspace.separate?() }
                }.padding(7)
            }
            HSplitView {
                ForEach(workspace.available, id: \.self) { reader in
                    VStack(spacing: 0) {
                        if workspace.secondary != nil {
                            Button {
                                workspace.activate(reader)
                            } label: {
                                Label(
                                    reader.url.lastPathComponent,
                                    systemImage: workspace.active === reader ? "checkmark.circle.fill" : "doc"
                                )
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity)
                                .padding(6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background(
                                    workspace.active === reader ? Color.accentColor.opacity(0.18) : .clear)
                        }
                        PageCanvas(view: reader.view)
                    }.frame(minWidth: 140)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification)) { event in
            if let clip = event.object as? NSClipView { workspace.sync(clip) }
        }
    }
}
