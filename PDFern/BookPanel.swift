import CryptoKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// Snapshot the editor only after the field editor has committed and any draft warning was accepted.
struct PageSource: Sendable {
    let url: URL
    let stamp: SourceStamp?
    let restoredDigest: Data?
    let bytes: Data?
    let draft: Draft?
    let suffix: String
    let version: UUID

    func render() throws -> Data {
        if let draft {
            guard let bytes else { throw CopyError.changed }
            return try ExportJob(source: bytes, draft: draft, kind: .editable).render()
        }
        guard try SourceStamp(url) == stamp else { throw CopyError.changed }
        // After discard the view still shows the restored version. Check the live
        // bytes even when an in-place edit preserved both date and size.
        let cached = restoredDigest == nil ? bytes : nil
        let data = try cached ?? Data(contentsOf: url)
        try Task.checkCancellation()
        if let restoredDigest, Data(SHA256.hash(data: data)) != restoredDigest { throw CopyError.changed }
        guard try SourceStamp(url) == stamp else { throw CopyError.changed }
        return data
    }
}

struct BookPreview: Sendable {
    let bytes: Data
    let thumbnail: CGImage
    let firstImageBytes: Int?

    init(_ book: PageBook, indices: IndexSet, quality: Quality, password: String, dpi: Int?, jpeg: Double?)
        throws
    {
        bytes = try book.render(indices: indices, quality: quality, password: password)
        try Task.checkCancellation()
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked || pdf.unlock(withPassword: password)
        else { throw BookError.failed }
        if let dpi {
            let image = try PageBook.raster(pdf, page: 0, dpi: dpi, jpeg: jpeg)
            guard let source = CGImageSourceCreateWithData(image as CFData, nil),
                let preview = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceThumbnailMaxPixelSize: 400] as CFDictionary)
            else { throw BookError.image }
            thumbnail = preview
            firstImageBytes = image.count
        } else {
            guard let preview = pdf.page(at: 0)?.thumbnail(
                of: CGSize(width: 400, height: 400), for: .cropBox
            ).cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw BookError.failed }
            thumbnail = preview
            firstImageBytes = nil
        }
    }

    // The prepared PDF contains only the requested pages, in range order.
    static func writeImages(_ bytes: Data, indices: IndexSet, to output: URL, dpi: Int, jpeg: Double?) throws {
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked, pdf.pageCount == indices.count else {
            throw BookError.image
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        do {
            for (index, page) in indices.enumerated() {
                try autoreleasepool {
                    try Task.checkCancellation()
                    let data = try PageBook.raster(pdf, page: index, dpi: dpi, jpeg: jpeg)
                    let file = output.appendingPathComponent("Page-\(page + 1)." + (jpeg == nil ? "png" : "jpg"))
                    try Task.checkCancellation()
                    try data.write(to: file, options: .withoutOverwriting)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SaveError.images(output.lastPathComponent)
        }
    }
}

@MainActor @Observable
final class BookSession: Identifiable {
    let id = UUID()
    private weak var reader: Reader?
    let companion: Reader?
    private var opening: PageSource?
    private(set) var initial = PageBook.Arrangement()
    var book = PageBook()
    var error: String?
    private(set) var progress: String?
    private(set) var task: Task<Void, Never>?
    private var closed = false
    var loading: Bool { opening != nil }
    var busy: Bool { task != nil }

    init?(reader: Reader? = nil, companion: Reader? = nil) throws {
        self.reader = reader
        self.companion = companion
        if let reader {
            guard let editor = reader.editor else { throw BookError.source }
            guard let source = try editor.pageSource() else { return nil }
            opening = source
        }
    }

    func close() {
        closed = true
        cancel()
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
    }

    // A canceled waiter can never publish even if a PDFKit call finishes after a new job starts.
    func run<Value: Sendable>(
        _ message: String, work: @escaping @Sendable (PageBook) throws -> Value,
        apply: @escaping @MainActor (Value) throws -> Void
    ) {
        guard !closed, !busy else { return }
        let snapshot = book
        let access = reader?.access
        progress = message
        error = nil
        task = Task {
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                defer { withExtendedLifetime(access) {} }
                try Task.checkCancellation()
                return try work(snapshot)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            task = nil
            progress = nil
            guard book.side == snapshot.side, book.arrangement == snapshot.arrangement,
                book.sources.count == snapshot.sources.count else { return }
            do { try apply(result.get()) } catch { self.error = error.localizedDescription }
        }
    }

    func load() {
        guard let opening, let reader else { return }
        append(opening, from: reader, initialLoad: true)
    }

    func addCompanion() {
        guard !busy, !closed, let companion, companion.view.document != nil,
            let editor = companion.editor else { return }
        do {
            guard let source = try editor.pageSource() else { return }
            append(source, from: companion, initialLoad: false)
        } catch { self.error = error.localizedDescription }
    }

    private func append(_ source: PageSource, from pane: Reader, initialLoad: Bool) {
        let access = pane.access
        run(initialLoad ? "Opening pages…" : "Adding other pane…") { book in
            defer { withExtendedLifetime(access) {} }
            var next = book
            let bytes = try source.render()
            try Task.checkCancellation()
            try next.append(bytes, name: source.url.lastPathComponent, exportSuffix: source.suffix)
            return next
        } apply: { [self] next in
            guard pane.view.document != nil, let editor = pane.editor, editor.editVersion == source.version,
                !editor.hasRedactions, editor.pendingMark == nil, !editor.exporting
            else { throw CopyError.changed }
            book = next
            if initialLoad {
                initial = next.arrangement
                opening = nil
            }
        }
    }

    func importFiles(_ urls: [URL]) {
        run("Adding files…") { book in
            var next = book
            for url in urls {
                try Task.checkCancellation()
                try autoreleasepool {
                    let access = FileAccess(url)
                    defer { withExtendedLifetime(access) {} }
                    let data = try url.pathExtension.lowercased() == "pdf"
                        ? Data(contentsOf: url) : PageBook.imagePDF(url)
                    try next.append(data, name: url.lastPathComponent)
                }
            }
            return next
        } apply: { self.book = $0 }
    }

    func save(_ bytes: Data, to url: URL, completion: @escaping @MainActor () -> Void) {
        let original = reader?.url
        run("Saving PDF…") { _ in
            let access = FileAccess(url)
            defer { withExtendedLifetime(access) {} }
            try PDFDestinationWriter.write(to: url, original: original) {
                try Task.checkCancellation()
                return bytes
            }
        } apply: { completion() }
    }
}

struct BookPanel: View {
    private struct OutputSettings: Equatable {
        var range = ""
        var quality = Quality.original
        var protect = false
        var password = ""
        var confirmation = ""
        var format = "PDF"
        var dpi = 144
        var jpeg = 0.85

        var isPDF: Bool { format == "PDF" }
        var compression: Double? { format == "JPEG" ? jpeg : nil }
    }

    @Bindable var session: BookSession
    private var book: PageBook { session.book }
    @State private var selected = 0
    @State private var settings = OutputSettings()
    @State private var preview: BookPreview?
    @State private var tileRenderer = TileRenderer()
    @State private var status = ""
    @State private var confirmClose = false
    @State private var saved = [Int: [BookPage]]()
    private var unsaved: Bool {
        (0..<2).contains { side in
            let pages = book.arrangement.documents[side]
            return !pages.isEmpty && pages != session.initial.documents[side]
                && saved[side] != pages
        }
    }
    @Environment(\.dismiss) private var dismiss

    private var indices: IndexSet? {
        if settings.range.isEmpty { return IndexSet(book.pages.indices) }
        return try? PageBook.range(settings.range, count: book.pages.count)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Organize & Export").font(.title2.bold())
                Spacer()
                if let progress = session.progress {
                    ProgressView().controlSize(.small)
                    Text(progress).accessibilityAddTraits(.updatesFrequently)
                    Button("Cancel") {
                        session.cancel()
                        if session.loading { dismiss() }
                    }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Undo") { session.book.step(back: true) }
                        .disabled(!book.canUndo).keyboardShortcut("z")
                    Button("Redo") { session.book.step(back: false) }
                        .disabled(!book.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
                    Button("Done") { if unsaved { confirmClose = true } else { dismiss() } }
                        .keyboardShortcut(.cancelAction)
                }
            }
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    inputs
                    if session.loading {
                        Spacer()
                    } else if book.pages.isEmpty {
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
                VStack(alignment: .leading, spacing: 10) {
                    ScrollViewReader { proxy in
                        ScrollView { output }.onChange(of: preview != nil) {
                            if preview != nil { proxy.scrollTo("preview", anchor: .bottom) }
                        }
                    }
                    if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                    Button("Prepare Preview", action: prepare).disabled(indices?.isEmpty != false)
                    Button(settings.isPDF ? "Save New PDF…" : "Export Images…", action: save)
                        .buttonStyle(.borderedProminent).disabled(preview == nil)
                }.frame(width: 265)
            }.disabled(session.busy || session.loading)
        }
        .padding(18)
        .frame(minWidth: 660, idealWidth: 900, maxWidth: .infinity,
               minHeight: 430, idealHeight: 655, maxHeight: .infinity)
        .interactiveDismissDisabled(session.busy || unsaved)
        .onAppear { session.load() }
        .onDisappear { session.close() }
        .confirmationDialog("Close without saving all page changes?", isPresented: $confirmClose) {
            Button("Discard Page Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Only the organizer workspace will close. Original files and exported copies will remain.")
        }
        .onChange(of: book.arrangement) { resetSelection() }
        .onChange(of: book.side) {
            settings.range = ""
            resetSelection()
        }
        .onChange(of: settings) { invalidate() }
        .alert(
            "Organize & Export",
            isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })
        ) {
            Button("OK") { if session.loading { dismiss() } }
        } message: {
            Text(session.error ?? "")
        }
    }

    private var inputs: some View {
        HStack {
            Picker("Document", selection: $session.book.side) {
                ForEach(0..<2, id: \.self) { i in
                    Text("\(i == 0 ? "A" : "B") · \(book.arrangement.documents[i].count)").tag(i)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 142)
            ViewThatFits(in: .horizontal) {
                HStack { additions }
                Menu("Add") { additions }.fixedSize()
            }
        }
    }

    @ViewBuilder private var additions: some View {
        Button("Add PDFs or Images…", action: importFiles)
        Button("Blank Page") {
            perform {
                try session.book.insertBlank(after: selected)
                selected = min(selected + 1, book.pages.count - 1)
            }
        }
        if let other = session.companion, other.view.document != nil, other.editor != nil {
            Button("Add Other Pane", action: session.addCompanion)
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
                            .overlay {
                                if selected == index {
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(.primary, lineWidth: 2)
                                }
                            }
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(selected == index ? .isSelected : [])
                        .draggable(page.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            guard !session.busy, let first = ids.first,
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
            ViewThatFits(in: .horizontal) {
                pageActions(item)
                pageActions(item).labelStyle(.titleOnly)
                pageActions(item).labelStyle(.iconOnly)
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
                            session.book.rename(item.id, to: value)
                        }))
            }
            HStack {
                Text("To document \(book.side == 0 ? "B" : "A")").foregroundStyle(.secondary)
                Button("Copy") { transfer(false) }
                Button("Move") { transfer(true) }.disabled(book.pages.count == 1)
                Text(settings.range.isEmpty ? "Selected page" : "Entered range").font(.caption)
            }
        }
    }

    private func pageActions(_ item: BookPage) -> some View {
        HStack {
            Button("Earlier", systemImage: "arrow.left") { move(selected, to: selected - 1) }
                .disabled(selected == 0).help("Move Page Earlier")
            Button("Later", systemImage: "arrow.right") { move(selected, to: selected + 1) }
                .disabled(selected + 1 == book.pages.count).help("Move Page Later")
            Button("Rotate", systemImage: "rotate.right") {
                edit { $0.rotation = ($0.rotation + 90) % 360 }
            }.help("Rotate Page")
            Button("Duplicate", systemImage: "plus.square.on.square") {
                var copy = item
                copy.id = UUID()
                perform {
                    try session.book.change { $0.insert(copy, at: selected + 1) }
                    selected += 1
                }
            }.help("Duplicate Page")
            Button("Delete", systemImage: "trash", role: .destructive) {
                perform { try session.book.change { $0.remove(at: selected) } }
            }.disabled(book.pages.count < 2).help("Delete Page")
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Output", selection: $settings.format) {
                ForEach(["PDF", "PNG", "JPEG"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            TextField("All pages, or 1, 3-5", text: $settings.range)
            Text(indices.map { "\($0.count) of \(book.pages.count) pages" } ?? "Invalid range").font(.caption)
            if let indices, !book.exportSuffix(for: indices).isEmpty {
                Label("Draft · Required fields left blank", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
            if settings.isPDF {
                Picker("Quality", selection: $settings.quality) {
                    ForEach(Quality.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("Require password · AES-256", isOn: $settings.protect)
                if settings.protect {
                    SecureField("8–100 ASCII characters", text: $settings.password)
                    SecureField("Confirm password", text: $settings.confirmation)
                }
                Text("Reduced quality may blur images. Text stays selectable.").font(.caption).foregroundStyle(
                    .secondary)
            } else {
                Picker("Resolution", selection: $settings.dpi) {
                    ForEach([72, 144, 300], id: \.self) { Text("\($0) dpi") }
                }
                if settings.format == "JPEG" { Slider(value: $settings.jpeg, in: 0.2...1) { Text("Quality") } }
                Text("One unencrypted image per page.").font(.caption)
            }
            if let preview {
                Image(decorative: preview.thumbnail, scale: 2).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 175)
                let label = preview.firstImageBytes == nil ? "PDF" : "First " + settings.format
                Text(
                    label + " · "
                        + ByteCountFormatter.string(
                            fromByteCount: Int64(preview.firstImageBytes ?? preview.bytes.count), countStyle: .file))
                    .id("preview")
            }
        }
    }

    private func invalidate() {
        session.cancel()
        preview = nil
        status = ""
    }
    private func resetSelection() {
        selected = min(max(0, book.pages.count - 1), selected)
        invalidate()
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { session.error = error.localizedDescription }
    }
    private func move(_ from: Int, to: Int) {
        guard book.pages.indices.contains(from), book.pages.indices.contains(to) else { return }
        perform {
            try session.book.change {
                let page = $0.remove(at: from)
                $0.insert(page, at: to)
            }
            selected = to
        }
    }
    private func edit(_ action: (inout BookPage) -> Void) {
        guard book.pages.indices.contains(selected) else { return }
        perform { try session.book.change { action(&$0[selected]) } }
    }
    private func transfer(_ move: Bool) {
        let selection = settings.range.isEmpty ? IndexSet(integer: selected) : indices
        guard let selection else {
            session.error = BookError.selection.localizedDescription
            return
        }
        perform { try session.book.transfer(selection, move: move) }
    }
    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        session.importFiles(panel.urls)
    }

    private func prepare() {
        guard !session.busy, let indices else { return }
        invalidate()
        let encrypted = settings.protect && settings.isPDF
        if encrypted && (settings.password.isEmpty || settings.password != settings.confirmation) {
            session.error = BookError.password.localizedDescription
            return
        }
        let secret = encrypted ? settings.password : ""
        let preset = settings.isPDF ? settings.quality : .original
        let resolution = settings.isPDF ? nil : settings.dpi
        let compression = settings.compression
        session.run("Preparing preview…") { book in
            try BookPreview(
                book, indices: indices, quality: preset, password: secret, dpi: resolution, jpeg: compression)
        } apply: { preview = $0 }
    }

    private func save() {
        guard let preview, let indices else { return }
        let name = "Document-" + (book.side == 0 ? "A" : "B") + book.exportSuffix(for: indices)
        if settings.isPDF {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name + ".pdf"
            panel.allowedContentTypes = [.pdf]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            session.save(preview.bytes, to: url) {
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
            let quality = settings.compression
            let resolution = settings.dpi
            let output = folder.appendingPathComponent(name + "-" + UUID().uuidString.prefix(6))
            session.run("Exporting \(indices.count) images…") { _ in
                let access = FileAccess(folder)
                defer { withExtendedLifetime(access) {} }
                try BookPreview.writeImages(
                    preview.bytes, indices: indices, to: output, dpi: resolution, jpeg: quality)
            } apply: {
                status = "Saved \(indices.count) images."
                NSWorkspace.shared.activateFileViewerSelecting([output])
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
