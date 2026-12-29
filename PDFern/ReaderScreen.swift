import PDFKit
import SwiftUI

struct ReaderScreen: View {
    @Bindable var reader: Reader
    let choose: () -> Void
    var workspace: ReadingWindow? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var number = ""
    @FocusState private var editingPage: Bool

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                controls()
                controls().labelStyle(.titleOnly)
                controls(compact: true).labelStyle(.titleOnly)
                controls(compact: true).labelStyle(.iconOnly).controlSize(.small)
            }
            if let editor = reader.editor, editor.showing || editor.hasDraft {
                EditBar(editor: editor)
            }
            if let editor = reader.editor, editor.preparing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing document for editing…")
                    Button("Cancel", action: editor.cancelPreparation)
                }.padding(.bottom, 6)
            }
            Divider()
            HStack(spacing: 0) {
                if let panel = reader.panel, panel != .ask, reader.editor?.inspector == nil {
                    if panel == .pages {
                        Thumbnails(view: reader.view).frame(width: 174)
                    } else if panel == .scan, let scans = reader.scans {
                        ScanPanel(reader: reader, scans: scans).frame(width: 292)
                    } else {
                        SearchPanel(reader: reader).frame(width: 258)
                    }
                    Divider()
                }
                Group {
                    if let workspace {
                        SplitCanvas(workspace: workspace)
                    } else {
                        PageCanvas(view: reader.view)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(-1)
                if reader.panel == .ask {
                    Divider()
                    AskPanel(reader: reader).id(ObjectIdentifier(reader)).frame(width: 320)
                } else if let editor = reader.editor, editor.inspector != nil {
                    Divider()
                    AssistantPanel(editor: editor, saveAs: { reader.saveAs() }, editFields: reader.adjustFields)
                        .id(ObjectIdentifier(editor))
                        .frame(width: 310)
                }
            }
        }
        .sheet(item: $reader.saveSession) { session in SavePanel(session: session) }
        .sheet(item: $reader.book) { session in BookPanel(session: session) }
        .onChange(of: ObjectIdentifier(reader)) {
            number = String(reader.pageNumber)
            editingPage = false
        }
        .onChange(of: reader.editor?.hasRedactions) {
            if reader.editor?.hasRedactions == true && reader.panel == .ask { reader.panel = nil }
        }
        .onChange(of: reader.editor?.vault.profiles) { reader.editor?.profileDidChange() }
        .onChange(of: reader.panel) { if reader.panel != nil { reader.editor?.inspector = nil } }
        .onChange(of: reader.editor?.inspector) {
            if reader.editor?.inspector != nil {
                if reader.panel == .search { reader.query = "" }
                reader.panel = nil
            }
        }
        .onChange(of: reader.pageNumber, initial: true) { number = String(reader.pageNumber) }
        .onChange(of: editingPage) { if !editingPage { number = String(reader.pageNumber) } }
    }

    private func tool(
        _ name: String, _ symbol: String, active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 25, height: 27)
                .foregroundStyle(.primary)
                .background(
                    active ? Color.accentColor.opacity(contrast == .increased ? 0.32 : 0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: 5).stroke(
                            .primary, lineWidth: contrast == .increased ? 2 : 1)
                    }
                }
        }.buttonStyle(.borderless).accessibilityLabel(name).help(name)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func controls(compact: Bool = false) -> some View {
        HStack(spacing: compact ? 3 : 5) {
            if !compact {
                tool("Open PDF (⌘O)", "folder", action: choose)
                Divider().frame(height: 18)
            }
            tool("Thumbnails (⌘1)", "sidebar.left", active: reader.panel == .pages, action: reader.togglePages)
            Spacer()
            if reader.document.pageCount > 1 {
                tool("Previous Page", "chevron.up") { reader.view.goToPreviousPage(nil) }
                    .disabled(!reader.hasPrevious)
                TextField("Page", text: $number)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
                    .frame(width: compact ? 44 : 56).focused($editingPage).accessibilityLabel("Page number")
                    .onExitCommand {
                        editingPage = false
                        number = String(reader.pageNumber)
                        reader.view.window?.makeFirstResponder(reader.view)
                    }
                    .onSubmit {
                        if let target = Int(number.trimmingCharacters(in: .whitespaces)) { reader.go(to: target) }
                        number = String(reader.pageNumber)
                        editingPage = false
                        reader.view.window?.makeFirstResponder(reader.view)
                    }
                Text("of \(reader.document.pageCount)").foregroundStyle(.secondary).monospacedDigit().fixedSize()
                tool("Next Page", "chevron.down") { reader.view.goToNextPage(nil) }
                    .disabled(!reader.hasNext)
                Divider().frame(height: 18).padding(.horizontal, 4)
            }
            if !compact {
                tool("Zoom Out", "minus.magnifyingglass") { reader.view.zoomOut(nil) }
            }
            Menu {
                if compact {
                    Button("Zoom In") { reader.view.zoomIn(nil) }
                    Button("Zoom Out") { reader.view.zoomOut(nil) }
                    Divider()
                }
                Button("Fit Page") { reader.fitPage() }
                Button("Fit Width", action: reader.fitWidth)
                Divider()
                ForEach([50, 75, 100, 125, 150, 200, 400], id: \.self) { size in
                    Button("\(size)%") {
                        reader.view.autoScales = false
                        reader.view.scaleFactor = CGFloat(size) / 100
                    }
                }
            } label: {
                Text("\(reader.zoom)%").monospacedDigit()
            }
            .menuStyle(.borderlessButton).frame(width: 64).help("Zoom").accessibilityLabel("Zoom")
            .accessibilityValue("\(reader.zoom) percent")
            if !compact {
                tool("Zoom In", "plus.magnifyingglass") { reader.view.zoomIn(nil) }
            }
            Spacer()
            Menu {
                Picker("Page Layout", selection: $reader.mode) {
                    Text("Continuous").tag(PDFDisplayMode.singlePageContinuous)
                    Text("Single Page").tag(PDFDisplayMode.singlePage)
                    Text("Facing Pages").tag(PDFDisplayMode.twoUp)
                    Text("Facing Continuous").tag(PDFDisplayMode.twoUpContinuous)
                }
            } label: {
                Image(systemName: "rectangle.split.2x1")
            }
            .menuStyle(.borderlessButton).frame(width: 36).accessibilityLabel("Page layout").help("Page layout")
            tool("Find (⌘F)", "magnifyingglass", active: reader.panel == .search, action: reader.showSearch)
            if reader.scans != nil {
                tool(
                    "Recognized Text and Fields (⌘2)", "text.viewfinder", active: reader.panel == .scan,
                    action: reader.toggleScan)
            }
            Menu {
                if let editor = reader.editor {
                    Button("Markup…", systemImage: "pencil.tip") { editor.openInspector(.markup) }
                        .disabled(editor.hasRedactions)
                    Button("Organize & Export…", systemImage: "rectangle.grid.2x2") {
                        reader.organize(beside: workspace?.available.first { $0 !== reader })
                    }.disabled(editor.hasRedactions)
                }
                Button("Ask PDF…", systemImage: "text.bubble", action: reader.ask)
                    .disabled(
                        reader.editor?.hasRedactions == true || reader.document.isEncrypted
                            || !reader.document.allowsCopying)
                if let workspace {
                    Button(
                        workspace.secondary == nil ? "Open Beside…" : "Separate Windows",
                        systemImage: "rectangle.split.2x1"
                    ) {
                        if workspace.secondary == nil { workspace.split?() } else { workspace.separate?() }
                    }
                }
                if let editor = reader.editor {
                    Divider()
                    Button(Application.Command.redact.rawValue, systemImage: "rectangle.dashed") {
                        editor.openInspector(.redact)
                    }.disabled(!reader.document.allowsCopying || !reader.document.allowsPrinting)
                }
            } label: {
                Label("Tools", systemImage: "wrench.and.screwdriver")
            }.fixedSize()
            if let editor = reader.editor {
                EditTools(editor: editor)
            } else {
                Label("Read Only", systemImage: "lock").font(.callout).help(
                    reader.canSaveAs ? "Use Save PDF Copy to create a separate PDF." :
                    "Editing and saving copies are unavailable for this document or its permissions.")
            }
            if let workspace {
                tool("Print (⌘P)", "printer", action: workspace.printDocument)
                    .disabled(!workspace.canPrint)
            }
            Button("Save PDF Copy…", systemImage: "square.and.arrow.down") { reader.saveAs() }
                .fixedSize().disabled(!reader.canSaveAs).help("Save a separate PDF (⇧⌘S)")
        }.padding(.horizontal, compact ? 8 : 14).frame(height: 46)
    }
}

struct PageCanvas: NSViewRepresentable {
    let view: PDFView
    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}

private struct Thumbnails: NSViewRepresentable {
    let view: PDFView
    func makeNSView(context: Context) -> PDFThumbnailView {
        let sidebar = PDFThumbnailView()
        sidebar.thumbnailSize = NSSize(width: 124, height: 146)
        sidebar.maximumNumberOfColumns = 1
        sidebar.allowsDragging = false
        sidebar.pdfView = view
        return sidebar
    }
    func updateNSView(_ nsView: PDFThumbnailView, context: Context) {}
    static func dismantleNSView(_ nsView: PDFThumbnailView, coordinator: ()) { nsView.pdfView = nil }
}

private struct SearchPanel: View {
    @Bindable var reader: Reader
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Find in document", text: $reader.query).textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { reader.step(1) }
                    .task(id: reader.focusSearch) {
                        await Task.yield()
                        if !Task.isCancelled { focused = true }
                    }
                Button("Done", action: dismiss).buttonStyle(.borderless)
            }.padding(12)
            if !reader.searchText.isEmpty {
                HStack {
                    if reader.searching {
                        ProgressView().controlSize(.small)
                        Text(
                            "\(reader.hits.count) found · \(max(0, reader.document.pageCount - reader.pagesSearched)) left"
                        )
                    } else if let selected = reader.selected {
                        Text("\(selected + 1) of \(reader.hits.count)")
                    } else {
                        Text(reader.scans?.running == true ? "Searching…" : "No matches")
                    }
                    Spacer()
                    Button("Previous Match", systemImage: "chevron.up") { reader.step(-1) }.disabled(
                        reader.hits.isEmpty)
                    Button("Next Match", systemImage: "chevron.down") { reader.step(1) }.disabled(
                        reader.hits.isEmpty)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).font(.callout)
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider()
            if let scans = reader.scans, !scans.ready {
                Text(
                    scans.running ? "Recognizing text · \(scans.pending) pages left" : "Recognition incomplete"
                )
                .font(.caption).padding(6)
            }
            if !reader.document.allowsCopying {
                Text("This PDF restricts copying. Search previews are hidden.").font(.callout).padding()
            }
            if reader.hits.isEmpty {
                Text(reader.scans == nil ? "Search embedded text." : "Search embedded and recognized text.")
                    .foregroundStyle(.secondary).font(.callout).padding()
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(reader.hits) { hit in
                                Button {
                                    if let index = reader.hits.firstIndex(where: { $0.id == hit.id }) {
                                        reader.select(index)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("Page \(hit.page)").fontWeight(.semibold)
                                        if !hit.snippet.isEmpty {
                                            Text(highlight(hit.snippet)).lineLimit(3).font(.callout)
                                        }
                                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            reader.selectedHitID == hit.id
                                                ? Color.accentColor.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7)
                                        )
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .accessibilityAddTraits(reader.selectedHitID == hit.id ? .isSelected : [])
                                    .id(hit.id)
                            }
                        }.padding(8)
                    }
                    .onChange(of: reader.selected) {
                        if let id = reader.selectedHitID { proxy.scrollTo(id) }
                    }
                }
            }
        }.onExitCommand(perform: dismiss)
    }

    private func highlight(_ snippet: String) -> AttributedString {
        var text = AttributedString(snippet)
        if let match = text.range(of: reader.searchText, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[match].backgroundColor = Color.yellow.opacity(0.45)
        }
        return text
    }

    private func dismiss() {
        reader.query = ""
        reader.panel = nil
        reader.view.window?.makeFirstResponder(reader.view)
    }
}
