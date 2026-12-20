import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension PageBook {
    @MainActor @discardableResult
    mutating func append(_ reader: Reader) throws -> Bool {
        guard let editor = reader.editor else { throw BookError.source }
        guard let source = try editor.pageSource() else { return false }
        try append(source.data, name: reader.url.lastPathComponent, exportSuffix: source.suffix)
        return true
    }
}

struct BookSession: Identifiable {
    let id = UUID()
    let source: URL?
    let initial: PageBook
    let companion: Reader?

    @MainActor init?(reader: Reader? = nil, companion: Reader? = nil) throws {
        self.companion = companion
        source = reader?.url
        var book = PageBook()
        if let reader, try !book.append(reader) { return nil }
        initial = book
    }
}

struct BookPanel: View {
    let session: BookSession
    @State private var book: PageBook
    @State private var selected = 0
    @State private var range = ""
    @State private var quality = Quality.original
    @State private var protect = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var format = "PDF"
    @State private var dpi = 144
    @State private var jpeg = 0.85
    @State private var result: Data?
    @State private var thumbnail: NSImage?
    @State private var firstImageBytes: Int?
    @State private var tileRenderer = TileRenderer()
    @State private var error: String?
    @State private var busy = false
    private var isBusy: Bool { busy || session.companion?.editor?.preparing == true }
    @State private var status = ""
    @State private var confirmClose = false
    @State private var saved = [Int: [BookPage]]()
    private var unsaved: Bool {
        (0..<2).contains { side in
            let pages = book.arrangement.documents[side]
            return !pages.isEmpty && pages != session.initial.arrangement.documents[side]
                && saved[side] != pages
        }
    }
    @Environment(\.dismiss) private var dismiss

    init(session: BookSession) {
        self.session = session
        _book = State(initialValue: session.initial)
    }

    private var indices: IndexSet? {
        if range.isEmpty { return IndexSet(book.pages.indices) }
        return try? PageBook.range(range, count: book.pages.count)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Organize & Export").font(.title2.bold())
                Spacer()
                Button("Undo") { book.step(back: true) }.disabled(!book.canUndo).keyboardShortcut("z")
                Button("Redo") { book.step(back: false) }.disabled(!book.canRedo).keyboardShortcut(
                    "z", modifiers: [.command, .shift])
                Button("Done") { if unsaved { confirmClose = true } else { dismiss() } }.keyboardShortcut(
                    .cancelAction)
            }
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    inputs
                    if book.pages.isEmpty {
                        ContentUnavailableView(
                            "Add PDFs or images", systemImage: "doc.badge.plus",
                            description: Text("Arrange the pages in the order you want."))
                    } else {
                        grid
                        pageControls
                    }
                    Text(
                        "This workspace lasts until Done. Export each document you want to keep. Cropping only changes the visible area."
                    ).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity)
                Divider()
                output.frame(width: 265)
            }
        }
        .padding(18).frame(width: 900, height: 655)
        .disabled(isBusy).interactiveDismissDisabled(isBusy || unsaved)
        .onDisappear { session.companion?.editor?.cancelPreparation() }
        .confirmationDialog("Close without saving all page changes?", isPresented: $confirmClose) {
            Button("Discard Page Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Only the organizer workspace will close. Original files and exported copies will remain.")
        }
        .onChange(of: book.arrangement) { resetSelection() }
        .onChange(of: book.side) {
            range = ""
            resetSelection()
        }
        .onChange(of: dpi) { invalidate() }
        .onChange(of: jpeg) { invalidate() }
        .onChange(of: range) { invalidate() }
        .onChange(of: quality) { invalidate() }
        .onChange(of: protect) { invalidate() }
        .onChange(of: password) { invalidate() }
        .onChange(of: confirmation) { invalidate() }
        .onChange(of: format) { invalidate() }
        .alert(
            "Organize & Export", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private var inputs: some View {
        HStack {
            Picker("Document", selection: $book.side) {
                ForEach(0..<2, id: \.self) { i in
                    Text("\(i == 0 ? "A" : "B") · \(book.arrangement.documents[i].count)").tag(i)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 142)
            Button("Add PDFs or Images…", action: importFiles)
            Button("Blank") {
                perform {
                    try book.insertBlank(after: selected)
                    selected = min(selected + 1, book.pages.count - 1)
                }
            }
            if let other = session.companion, other.editor != nil {
                Button("Add Other Pane") {
                    other.editor?.prepareForOrganizer(onFailure: { error = $0.localizedDescription }) {
                        perform { try book.append(other) }
                    }
                }
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 119), spacing: 12)], spacing: 14) {
                ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                    Button {
                        selected = index
                    } label: {
                        VStack(spacing: 5) {
                            BookTile(page: page, data: book.sources[page.source], renderer: tileRenderer)
                            Text("Page \(index+1)").bold()
                            Text("\(page.name) · \(page.index+1)").font(.caption).lineLimit(1).truncationMode(
                                .middle)
                        }.padding(7).background(
                            selected == index ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                        .draggable(page.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let first = ids.first,
                                let from = book.pages.firstIndex(where: { $0.id.uuidString == first })
                            else { return false }
                            move(from, to: index)
                            return true
                        }
                }
            }.padding(.vertical, 4)
        }
    }

    @ViewBuilder private var pageControls: some View {
        if book.pages.indices.contains(selected) {
            let item = book.pages[selected]
            HStack {
                Button("Earlier", systemImage: "arrow.left") { move(selected, to: selected - 1) }.disabled(
                    selected == 0)
                Button("Later", systemImage: "arrow.right") { move(selected, to: selected + 1) }.disabled(
                    selected + 1 == book.pages.count)
                Button("Rotate", systemImage: "rotate.right") {
                    edit { $0.rotation = ($0.rotation + 90) % 360 }
                }
                Button("Duplicate") {
                    var copy = item
                    copy.id = UUID()
                    perform {
                        try book.change { $0.insert(copy, at: selected + 1) }
                        selected += 1
                    }
                }
                Button("Delete", role: .destructive) { perform { try book.change { $0.remove(at: selected) } } }
                    .disabled(book.pages.count < 2)
            }.controlSize(.small)
            HStack {
                Stepper(
                    "Crop · \(item.inset) pt",
                    value: Binding(get: { item.inset }, set: { v in edit { $0.inset = v } }),
                    in: 0...Int(min(500, max(0, min(item.size.width, item.size.height) / 2 - 2))), step: 2)
                TextField(
                    "Page bookmark",
                    text: Binding(
                        get: { item.bookmark },
                        set: { value in
                            book.rename(item.id, to: value)
                        }))
            }
            HStack {
                Text("To document \(book.side == 0 ? "B" : "A")").foregroundStyle(.secondary)
                Button("Copy") { transfer(false) }
                Button("Move") { transfer(true) }.disabled(book.pages.count == 1)
                Text(range.isEmpty ? "Selected page" : "Entered range").font(.caption)
            }
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Output", selection: $format) {
                ForEach(["PDF", "PNG", "JPEG"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            TextField("All pages, or 1, 3-5", text: $range)
            Text(indices.map { "\($0.count) of \(book.pages.count) pages" } ?? "Invalid range").font(.caption)
            if let indices, !book.exportSuffix(for: indices).isEmpty {
                Label("Draft · Required fields left blank", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
            if format == "PDF" {
                Picker("Quality", selection: $quality) {
                    ForEach(Quality.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("Require password · AES-256", isOn: $protect)
                if protect {
                    SecureField("8–100 ASCII characters", text: $password)
                    SecureField("Confirm password", text: $confirmation)
                }
                Text("Reduced quality may blur images. Text stays selectable.").font(.caption).foregroundStyle(
                    .secondary)
            } else {
                Picker("Resolution", selection: $dpi) {
                    ForEach([72, 144, 300], id: \.self) { Text("\($0) dpi") }
                }
                if format == "JPEG" { Slider(value: $jpeg, in: 0.2...1) { Text("Quality") } }
                Text("One unencrypted image per page.").font(.caption)
            }
            Spacer()
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 175)
            }
            if let result {
                let label = firstImageBytes == nil ? "PDF" : "First " + format
                Text(
                    label + " · "
                        + ByteCountFormatter.string(
                            fromByteCount: Int64(firstImageBytes ?? result.count), countStyle: .file))
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            if isBusy { ProgressView().controlSize(.small) }
            Button("Prepare Preview", action: prepare).disabled(indices?.isEmpty != false)
            Button(format == "PDF" ? "Save New PDF…" : "Export Images…", action: save)
                .buttonStyle(.borderedProminent).disabled(result == nil)
        }
    }

    private func invalidate() {
        result = nil
        thumbnail = nil
        firstImageBytes = nil
        status = ""
    }
    private func resetSelection() {
        selected = min(max(0, book.pages.count - 1), selected)
        invalidate()
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
    private func move(_ from: Int, to: Int) {
        guard book.pages.indices.contains(from), book.pages.indices.contains(to) else { return }
        perform {
            try book.change {
                let page = $0.remove(at: from)
                $0.insert(page, at: to)
            }
            selected = to
        }
    }
    private func edit(_ action: (inout BookPage) -> Void) {
        guard book.pages.indices.contains(selected) else { return }
        perform { try book.change { action(&$0[selected]) } }
    }
    private func transfer(_ move: Bool) {
        let selection = range.isEmpty ? IndexSet(integer: selected) : indices
        guard let selection else {
            error = BookError.selection.localizedDescription
            return
        }
        perform { try book.transfer(selection, move: move) }
    }
    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        perform {
            var next = book
            for url in panel.urls {
                let access = FileAccess(url)
                defer { withExtendedLifetime(access) {} }
                let data =
                    try url.pathExtension.lowercased() == "pdf" ? Data(contentsOf: url) : PageBook.imagePDF(url)
                try next.append(data, name: url.lastPathComponent)
            }
            book = next
        }
    }
    private func prepare() {
        guard let indices else { return }
        invalidate()
        let encrypted = protect && format == "PDF"
        if encrypted && (password.isEmpty || password != confirmation) {
            error = BookError.password.localizedDescription
            return
        }
        let secret = encrypted ? password : ""
        let snapshot = book
        let preset = format == "PDF" ? quality : .original
        busy = true
        Task {
            defer { busy = false }
            do {
                let bytes = try await Task.detached {
                    try snapshot.render(indices: indices, quality: preset, password: secret)
                }.value
                guard let pdf = PDFDocument(data: bytes), !pdf.isLocked || pdf.unlock(withPassword: secret)
                else { throw BookError.failed }
                if format == "PDF" {
                    thumbnail = pdf.page(at: 0)?.thumbnail(of: CGSize(width: 400, height: 400), for: .cropBox)
                } else {
                    let resolution = dpi
                    let quality = format == "JPEG" ? jpeg : nil
                    let image = try await Task.detached {
                        try PageBook.raster(bytes, page: 0, dpi: resolution, jpeg: quality)
                    }.value
                    thumbnail = NSImage(data: image)
                    firstImageBytes = image.count
                }
                result = bytes
            } catch { self.error = error.localizedDescription }
        }
    }
    private func save() {
        guard let bytes = result, let indices else { return }
        let name = "Document-" + (book.side == 0 ? "A" : "B") + book.exportSuffix(for: indices)
        if format == "PDF" {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name + ".pdf"
            panel.allowedContentTypes = [.pdf]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            perform {
                try PDFDestinationWriter.write(to: url, original: session.source) { bytes }
                status = "Saved \(url.lastPathComponent)"
                if indices.count == book.pages.count { saved[book.side] = book.pages }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Export Images"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let quality = format == "JPEG" ? jpeg : nil
            let resolution = dpi
            let output = folder.appendingPathComponent(name + "-" + UUID().uuidString.prefix(6))
            busy = true
            Task {
                defer { busy = false }
                do {
                    try await Task.detached {
                        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                        for (i, page) in indices.enumerated() {
                            let data = try PageBook.raster(bytes, page: i, dpi: resolution, jpeg: quality)
                            let file = output.appendingPathComponent(
                                "Page-\(page+1)." + (quality == nil ? "png" : "jpg"))
                            try data.write(to: file, options: .withoutOverwriting)
                        }
                    }.value
                    status = "Saved \(indices.count) images."
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                } catch { self.error = "Image export stopped. Check the destination for completed pages." }
            }
        }
    }
}

private struct BookTile: View {
    let page: BookPage
    let data: Data
    let renderer: TileRenderer
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().shadow(radius: 1)
            } else {
                ProgressView().controlSize(.small)
            }
        }.frame(width: 100, height: 116)
            .task(id: page) {
                guard let cg = await renderer.render(page, bytes: data), !Task.isCancelled else { return }
                image = NSImage(cgImage: cg, size: .zero)
            }
    }
}

// One renderer per organizer. Its private document is never shared with the viewer.
private actor TileRenderer {
    private var source: Int?
    private var document: PDFDocument?
    func render(_ page: BookPage, bytes: Data) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if source != page.source {
            source = page.source
            document = PDFDocument(data: bytes)
        }
        guard let item = document?.page(at: page.index)?.copy() as? PDFPage else { return nil }
        let preview = PDFDocument()
        preview.insert(item, at: 0)
        defer { withExtendedLifetime(preview) {} }
        item.rotation = (item.rotation + page.rotation) % 360
        let inset = CGFloat(page.inset)
        item.setBounds(item.bounds(for: .cropBox).insetBy(dx: inset, dy: inset), for: .cropBox)
        return item.thumbnail(of: CGSize(width: 200, height: 232), for: .cropBox).cgImage(
            forProposedRect: nil, context: nil, hints: nil)
    }
}
