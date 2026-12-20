import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum SaveFormat: String {
    case editable = "Editable PDF"
    case flat = "Flattened PDF"
    case searchable = "Searchable PDF"
    case png = "PNG"
    case jpeg = "JPEG"

    var image: Bool { self == .png || self == .jpeg }
}

struct SaveSource {
    let url: URL
    let stamp: SourceStamp
    let count: Int
    // Protected sources are reopened only for the duration of a confirmed save.
    var data: Data?
    var draft: Draft?
    var rotated = false
    var recognition: SearchablePDF?
    var suffix = ""
    var encrypted: Bool { data == nil }
    var name: String { url.deletingPathExtension().lastPathComponent + suffix }

    func supports(_ format: SaveFormat) -> Bool {
        switch format {
        case .flat: !rotated
        case .searchable: !encrypted && recognition != nil
        default: true
        }
    }

    // Undo history and review state alone don't require rewriting the source PDF.
    var appliedDraft: Draft? {
        guard let draft else { return nil }
        let answers = draft.answers.forOutput
        if answers.fields.isEmpty && answers.overlays.isEmpty && answers.marks?.isEmpty != false
            && draft.signatures?.isEmpty != false && !answers.hasRedactions
        {
            return nil
        }
        return draft
    }

    private func read(password: String) throws -> Data {
        if let data {
            if draft == nil, try SourceStamp(url) != stamp { throw CopyError.changed }
            return data
        }
        guard try SourceStamp(url) == stamp else { throw CopyError.changed }
        let bytes = try Data(contentsOf: url)
        guard try SourceStamp(url) == stamp else { throw CopyError.changed }
        guard !password.isEmpty, let pdf = PDFDocument(data: bytes), pdf.isLocked,
            pdf.unlock(withPassword: password), SaveSession.permitsCopy(pdf),
            let plain = PFUnlockedCopy(bytes, password), let copy = PDFDocument(data: plain),
            !copy.isEncrypted, !copy.isLocked
        else { throw SaveError.unlock }
        try Form.supported(copy, allowRotation: true)
        try verify(pdf, copy)
        return plain
    }

    func verify(_ input: PDFDocument, _ output: PDFDocument) throws {
        // Rewriting an encrypted PDF can round fractional page coordinates.
        // Check every edge to within one thousandth of a PDF point.
        func sameBounds(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001
                && abs(a.maxX - b.maxX) < 0.001 && abs(a.maxY - b.maxY) < 0.001
        }

        guard input.pageCount == count, output.pageCount == count, count > 0 else {
            throw CopyError.invalidOutput
        }
        for i in 0..<count {
            guard let page = input.page(at: i), let copy = output.page(at: i),
                page.rotation == copy.rotation,
                sameBounds(page.bounds(for: .mediaBox), copy.bounds(for: .mediaBox)),
                sameBounds(page.bounds(for: .cropBox), copy.bounds(for: .cropBox)),
                page.string == copy.string
            else { throw CopyError.invalidOutput }
            try PageBook.verifyAnnotations(page, copy)
        }
    }

    func render(_ settings: SaveSettings) throws -> Data {
        guard draft?.answers.hasRedactions != true else { throw CopyError.pendingRedactions }
        guard supports(settings.format) else { throw SaveError.unavailable(settings.format) }
        let bytes = try read(password: settings.current)
        let base: Data
        switch settings.format {
        case .searchable:
            guard let recognition else { throw SaveError.unavailable(.searchable) }
            base = try recognition.render()
        case .flat:
            let snapshot = draft ?? Draft(stamp: stamp, source: bytes)
            base = try ExportJob(source: bytes, draft: snapshot, kind: .flat).render()
        case .editable, .png, .jpeg:
            if let draft = appliedDraft {
                base = try ExportJob(source: bytes, draft: draft, kind: .editable).render()
            } else {
                base = bytes
            }
        }
        if settings.format.image { return base }
        guard let input = PDFDocument(data: base), !input.isEncrypted, input.pageCount == count else {
            throw CopyError.invalidOutput
        }
        let (output, check) = try PageBook.prepare(
            base, count: count, quality: settings.quality, password: settings.outputPassword())
        if output != base { try verify(input, check) }
        return output
    }

    func write(_ settings: SaveSettings, to destination: URL) throws -> URL {
        if !settings.format.image {
            try PDFDestinationWriter.write(to: destination, original: url, verifyStaging: true) {
                try render(settings)
            }
            return destination
        }
        let indices = try settings.indices(count)
        guard let pdf = PDFDocument(data: try render(settings)), pdf.pageCount == count else {
            throw BookError.image
        }
        let folder = destination.appendingPathComponent(name + "-" + UUID().uuidString.prefix(6))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let jpeg = settings.format == .jpeg ? settings.jpeg : nil
        do {
            for index in indices {
                try autoreleasepool {
                    let image = try PageBook.raster(pdf, page: index, dpi: settings.dpi, jpeg: jpeg)
                    let file = folder.appendingPathComponent(
                        "Page-\(index + 1)." + (jpeg == nil ? "png" : "jpg"))
                    try image.write(to: file, options: .withoutOverwriting)
                }
            }
        } catch { throw SaveError.images(folder.lastPathComponent) }
        return folder
    }
}

enum SaveError: LocalizedError {
    case unlock
    case unavailable(SaveFormat)
    case images(String)
    var errorDescription: String? {
        switch self {
        case .unavailable(.searchable):
            "Finish text recognition in Recognized Text and Fields (⌘2), then try again."
        case .unavailable: "This format is unavailable for the current page layout."
        case .unlock: "Check the current password. PDFern can only copy supported PDFs with full permissions."
        case .images(let folder): "Image export stopped. Check “\(folder)” for completed pages."
        }
    }
}

struct SaveSession: Identifiable {
    let id = UUID()
    let source: SaveSource
    let format: SaveFormat

    static func permitsCopy(_ pdf: PDFDocument) -> Bool {
        pdf.isEncrypted && !pdf.isLocked
            && (pdf.permissionsStatus == .owner
                || (pdf.allowsCopying && pdf.allowsPrinting && pdf.allowsDocumentChanges
                    && pdf.allowsDocumentAssembly && pdf.allowsCommenting && pdf.allowsFormFieldEntry
                    && pdf.allowsContentAccessibility))
    }
}

struct SaveSettings {
    var format: SaveFormat
    var quality = Quality.original
    var current = ""
    var protect: Bool
    var password = ""
    var confirmation = ""
    var range = ""
    var dpi = 144
    var jpeg = 0.85

    init(_ session: SaveSession) {
        format = session.format
        protect = session.source.encrypted && !format.image
    }

    func outputPassword() throws -> String {
        guard protect else { return "" }
        guard password == confirmation, PageBook.validPassword(password) else { throw BookError.password }
        return password
    }

    func indices(_ count: Int) throws -> IndexSet {
        try range.isEmpty ? IndexSet(0..<count) : PageBook.range(range, count: count)
    }
}

struct SavePanel: View {
    let session: SaveSession
    @Environment(\.dismiss) private var dismiss
    @State private var settings: SaveSettings
    @State private var busy = false
    @State private var error: String?
    private var source: SaveSource { session.source }
    private var images: Bool { session.format.image }
    private var ready: Bool {
        guard source.supports(settings.format) else { return false }
        if source.encrypted && settings.current.isEmpty { return false }
        if images { return (try? settings.indices(source.count))?.isEmpty == false }
        return (try? settings.outputPassword()) != nil
    }

    init(session: SaveSession) {
        self.session = session
        _settings = State(initialValue: SaveSettings(session))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(images ? "Export Images" : "Save As").font(.title2.bold())
            Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            SwiftUI.Form {
                if source.encrypted {
                    SecureField("Current password", text: $settings.current)
                    Text("Re-enter the original password. PDFern doesn’t store it.").font(.caption)
                }
                if images { imageOptions } else { pdfOptions }
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(images ? "Choose Folder…" : "Choose Location…", action: save)
                    .keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .frame(width: 440).padding(20)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onDisappear {
            settings.current = ""
            settings.password = ""
            settings.confirmation = ""
        }
        .alert(
            "Couldn’t save the copy",
            isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder private var pdfOptions: some View {
        Picker("Format", selection: $settings.format) {
            Text("Editable PDF").tag(SaveFormat.editable)
            if source.supports(.flat) { Text("Flattened PDF").tag(SaveFormat.flat) }
            if source.supports(.searchable) { Text("Searchable PDF").tag(SaveFormat.searchable) }
        }
        Text((source.count == 1 ? "1 page" : "All \(source.count) pages") + " · " + formatHint).font(.caption)
            .fixedSize(
                horizontal: false, vertical: true)
        Picker("Quality", selection: $settings.quality) {
            ForEach(Quality.allCases, id: \.self) { Text($0.rawValue) }
        }
        Toggle("Require password to open the copy", isOn: $settings.protect)
        if settings.protect {
            SecureField("New password", text: $settings.password)
            SecureField("Confirm password", text: $settings.confirmation)
            Text("Use 8–100 printable ASCII characters.").font(.caption)
            if !settings.password.isEmpty && !PageBook.validPassword(settings.password) {
                Text("Choose a valid password.").foregroundStyle(.red).font(.caption)
            } else if !settings.confirmation.isEmpty && settings.password != settings.confirmation {
                Text("Passwords don’t match.").foregroundStyle(.red).font(.caption)
            }
        } else if source.encrypted {
            Label("Anyone with the copy can open it without a password.", systemImage: "lock.open")
                .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var formatHint: String {
        switch settings.format {
        case .flat: return "Flattens fields and annotations. This does not redact content."
        case .searchable: return "Flattens fields and adds recognized text. Check for mistakes."
        default:
            if source.rotated { return "Flattening is unavailable for rotated pages." }
            if source.recognition == nil && !source.encrypted {
                return "For searchable output, finish recognition in Recognized Text and Fields (⌘2)."
            }
            return "Fields and annotations can be changed."
        }
    }

    @ViewBuilder private var imageOptions: some View {
        Picker("Format", selection: $settings.format) {
            Text("PNG").tag(SaveFormat.png)
            Text("JPEG").tag(SaveFormat.jpeg)
        }.pickerStyle(.segmented)
        TextField("Pages", text: $settings.range, prompt: Text("All pages, or 1, 3-5"))
        if let pages = try? settings.indices(source.count) {
            Text("\(pages.count) of \(source.count) pages · One unencrypted image per page.").font(.caption)
        } else {
            Text("Invalid page range.").foregroundStyle(.red)
        }
        Picker("Resolution", selection: $settings.dpi) {
            ForEach([72, 144, 300], id: \.self) { Text("\($0) dpi") }
        }
        if settings.format == .jpeg { Slider(value: $settings.jpeg, in: 0.2...1) { Text("Quality") } }
    }

    private func save() {
        guard ready, !busy else { return }
        let panel: NSSavePanel
        if images {
            let folder = NSOpenPanel()
            folder.canChooseDirectories = true
            folder.canChooseFiles = false
            folder.canCreateDirectories = true
            folder.prompt = "Export Images"
            folder.message = "Save unencrypted images in a new folder here."
            panel = folder
        } else {
            panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = source.name + " - Copy.pdf"
            panel.message =
                settings.protect
                ? "Choose a new file for the password-protected copy."
                : "Choose a new file. This PDF will have no password."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = settings
        let input = source
        busy = true
        Task {
            defer { busy = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try input.write(snapshot, to: url)
                }.value
                dismiss()
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch { self.error = error.localizedDescription }
        }
    }
}
