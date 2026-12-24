import PDFKit
import SwiftUI

struct DropZone<Content: View>: View {
    let open: ([URL]) -> Void
    @ViewBuilder let content: () -> Content
    @State private var targeted = false

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 3)
                        .padding(6).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                open(files)
                return true
            } isTargeted: {
                targeted = $0
            }
    }
}

struct Recents: View {
    private static let logo = Bundle.main.url(forResource: "PDFern", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    @State private var book: BookSession?
    let choose: () -> Void
    let open: ([URL]) -> Void
    let history: RecentStore
    private var files: [RecentStore.Item] { history.items }
    @AppStorage("showPreviews") private var showPreviews = true
    @Environment(\.colorScheme) var scheme

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: files.isEmpty ? 0 : 32)
            if files.isEmpty { Spacer() }
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    if let logo = Self.logo {
                        Image(nsImage: logo).resizable().scaledToFit().frame(width: 56, height: 56)
                            .accessibilityHidden(true)
                    }
                    Text("PDFern").font(.system(size: 32, weight: .semibold, design: .rounded))
                }
                Button(action: choose) {
                    Label("Open PDF…", systemImage: "folder").frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Create PDF from Images or Files…") { book = try? BookSession() }
                    .buttonStyle(.link)
                    .sheet(item: $book) { BookPanel(session: $0) }
                Text("Drop a PDF here or press ⌘O").foregroundStyle(.secondary)
            }
            if let warning = history.warning {
                Text(warning).font(.callout).padding(.top, 12)
            }
            if files.isEmpty {
                Spacer()
            } else {
                HStack {
                    Text("Recents").font(.title3.weight(.semibold))
                    Spacer()
                    Toggle("Show previews", isOn: $showPreviews).toggleStyle(.switch).controlSize(.small)
                    Divider().frame(height: 16).padding(.horizontal, 8)
                    Button("Clear Recents") {
                        history.clear()
                    }.buttonStyle(.link)
                }.padding(.top, 28).padding(.bottom, 12)
                Divider()
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 18)], spacing: 24) {
                        ForEach(files) { file in
                            Button {
                                if let url = file.url { open([url]) } else { choose() }
                            } label: {
                                RecentTile(file: file, showPreview: showPreviews)
                            }
                            .buttonStyle(.plain)
                            .help(file.url?.path ?? "Locate this file again")
                        }
                    }.padding(.vertical, 20)
                }
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(scheme == .dark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color(white: 0.98))
    }
}

private struct RecentTile: View {
    let file: RecentStore.Item
    let showPreview: Bool
    @State private var preview: CGImage?
    @State private var modified: Date?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(hovering ? 0.16 : 0.07))
                if showPreview, let preview {
                    Image(decorative: preview, scale: 2)
                        .resizable().scaledToFit().shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                        .padding(12)
                } else {
                    Image(systemName: "doc.richtext").font(.system(size: 42, weight: .light)).foregroundStyle(
                        .secondary)
                }
            }.frame(height: 158).padding(.bottom, 3)
            Text(file.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
            if let modified {
                Text(modified.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(
                    .secondary
                )
                .accessibilityLabel("Modified \(modified.formatted())")
            } else if file.url == nil {
                Text("Locate PDF…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: showPreview) {
            preview = nil
            guard let url = file.url else { return }
            let result = await PreviewLoader.shared.load(url, showPreview: showPreview)
            guard !Task.isCancelled else { return }
            modified = result.0
            preview = result.1
        }
    }
}

// One worker, separate PDF objects and no disk cache of private page images.
actor PreviewLoader {
    static let shared = PreviewLoader()
    func load(_ url: URL, showPreview: Bool) -> (Date?, CGImage?) {
        guard !Task.isCancelled, url.isFileURL else { return (nil, nil) }
        let access = FileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard showPreview, let pdf = PDFDocument(url: url), !pdf.isEncrypted,
            let page = pdf.page(at: 0)
        else { return (date, nil) }
        let thumbnail = page.thumbnail(of: CGSize(width: 320, height: 280), for: .cropBox)
        return (date, thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}
