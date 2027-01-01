import PDFKit
import SwiftUI

struct ReaderScreen: View {
    @Bindable var reader: Reader
    var workspace: ReadingWindow? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let editor = reader.editor, editor.showing || editor.hasDraft {
                EditBar(editor: editor)
            }
            if reader.editor == nil {
                Label("Read Only", systemImage: "lock").font(.callout).padding(.vertical, 6)
                    .help(
                        reader.canSaveAs
                            ? "Use Save PDF Copy to create a separate PDF."
                            : "Editing and saving copies are unavailable for this document or its permissions."
                    )
            }
            if let workspace, workspace.showPrintNotice, let reason = workspace.printBlockReason {
                HStack {
                    Label(reason, systemImage: "printer")
                    Button("Dismiss") { workspace.showPrintNotice = false }
                }.padding(6)
            }
            if let editor = reader.editor, editor.preparing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing document for editing…")
                    Button("Cancel", action: editor.cancelPreparation)
                }.padding(.bottom, 6)
            }
            Divider()
            GeometryReader { area in
                let compact = area.size.width < (workspace?.secondary == nil ? 860 : 1100)
                HStack(spacing: 0) {
                    if let panel = reader.panel, panel != .ask, reader.editor?.inspector == nil {
                        ReaderPanel(reader: reader, compact: compact, leading: true) {
                            if panel == .pages {
                                VStack(spacing: 0) {
                                    PanelHeader(title: "Pages") { reader.togglePages() }
                                    Thumbnails(view: reader.view)
                                }.frame(width: 174)
                            } else if panel == .scan, let scans = reader.scans {
                                ScanPanel(reader: reader, scans: scans).frame(width: 292)
                            } else {
                                SearchPanel(reader: reader).frame(width: 258)
                            }
                        }.id(panel)
                    }
                    Group {
                        if let workspace {
                            SplitCanvas(workspace: workspace)
                        } else {
                            PageCanvas(view: reader.view)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(-1)
                    if reader.panel == .ask {
                        ReaderPanel(reader: reader, compact: compact, leading: false) {
                            AskPanel(reader: reader).id(ObjectIdentifier(reader))
                        }
                    } else if let editor = reader.editor, editor.inspector != nil {
                        ReaderPanel(reader: reader, compact: compact, leading: false) {
                            AssistantPanel(
                                editor: editor, saveAs: { reader.saveAs() }, editFields: reader.adjustFields
                            )
                            .id(ObjectIdentifier(editor))
                        }.id(editor.inspector)
                    }
                }
            }
        }
        .alert(
            "PDFern",
            isPresented: Binding(
                get: { reader.editor?.message != nil },
                set: { if !$0 { reader.editor?.message = nil } })
        ) {
            Button("OK") { reader.editor?.message = nil }
        } message: {
            Text(reader.editor?.message ?? "")
        }
        .onChange(of: workspace?.canPrint) {
            if workspace?.canPrint == true { workspace?.showPrintNotice = false }
        }
        .sheet(item: $reader.saveSession) { session in SavePanel(session: session) }
        .sheet(item: $reader.book) { session in BookPanel(session: session) }
        .onChange(of: reader.editor?.hasRedactions) {
            if reader.editor?.hasRedactions == true && reader.panel == .ask { reader.panel = nil }
        }
        .onChange(of: reader.editor?.vault.profiles) { reader.editor?.profileDidChange() }
        .onChange(of: reader.panel) { if reader.panel != nil { reader.editor?.inspector = nil } }
        .onChange(of: reader.editor?.selectedReviewID) {
            if reader.editor?.inspector == .review { reader.panelCollapsed = false }
        }
        .onChange(of: reader.editor?.inspector) {
            reader.panelCollapsed = false
            if reader.editor?.inspector != nil {
                if reader.panel == .search { reader.query = "" }
                reader.panel = nil
            }
        }
    }
}

// Keep the inspector mounted while collapsed so an unfinished question, profile or signature survives.
private struct ReaderPanel<Content: View>: View {
    let reader: Reader
    let compact: Bool
    let leading: Bool
    @ViewBuilder let content: () -> Content
    private var collapsed: Bool { compact && reader.panelCollapsed }

    var body: some View {
        HStack(spacing: 0) {
            if !leading { Divider() }
            content()
                .environment(\.compactPanelReader, compact ? reader : nil)
                .frame(width: leading ? nil : 320)
                .frame(width: collapsed ? 0 : nil)
                .clipped().allowsHitTesting(!collapsed).disabled(collapsed).accessibilityHidden(collapsed)
            if collapsed {
                Button {
                    reader.panelCollapsed = false
                } label: {
                    Image(systemName: leading ? "chevron.right" : "chevron.left")
                        .frame(width: 24, height: 40).contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityLabel("Expand panel").help("Expand panel")
            }
            if leading { Divider() }
        }
        .onChange(of: compact) { if !compact { reader.panelCollapsed = false } }
    }
}

private extension EnvironmentValues {
    @Entry var compactPanelReader: Reader?
}

struct PanelHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            PanelButtons(title: title, close: close)
        }.padding(.horizontal, 14).frame(height: 46)
        Divider()
    }
}

private struct PanelButtons: View {
    let title: String
    let close: () -> Void
    @Environment(\.compactPanelReader) private var reader

    var body: some View {
        HStack(spacing: 2) {
            if let reader {
                let leading = reader.panel != nil && reader.panel != .ask
                Button {
                    reader.panelCollapsed = true
                    reader.view.window?.makeFirstResponder(reader.view)
                } label: {
                    Image(systemName: leading ? "chevron.left" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }.accessibilityLabel("Collapse " + title).help("Collapse " + title)
            }
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 24, height: 26).contentShape(Rectangle())
            }.accessibilityLabel("Close " + title).help("Close " + title)
        }.buttonStyle(.borderless)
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
                PanelButtons(title: "Find", close: dismiss)
            }.padding(.horizontal, 14).frame(height: 46)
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
                    scans.running
                        ? "Recognizing text · \(scans.pending) pages left" : "Recognition incomplete"
                )
                .font(.caption).padding(6)
            }
            if !reader.document.allowsCopying {
                Text("This PDF restricts copying. Search previews are hidden.").font(.callout).padding()
            }
            if reader.hits.isEmpty {
                if reader.searchText.isEmpty {
                    Text(reader.scans == nil ? "Search embedded text." : "Search embedded and recognized text.")
                        .foregroundStyle(.secondary).font(.callout).padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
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
