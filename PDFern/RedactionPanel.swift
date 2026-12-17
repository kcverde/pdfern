import CryptoKit
import PDFKit
import SwiftUI

struct RedactionPanel: View {
    @Bindable var editor: Editor
    @State private var query = ""
    @State private var hits = [RedactionHit]()
    @State private var status = ""
    @State private var selected: UUID?
    @State private var task: Task<Void, Never>?
    @State private var preview: RedactedPDF?
    @State private var clearing = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text("For synthetic testing only. Pending marks leave the original text readable.").font(
                    .callout)
                #if !DEBUG && !REDACTION_EVALUATION
                    Text("Preview only. This build cannot save a redacted copy.").bold()
                #endif
                Picker("Mark with", selection: $editor.drawingRegion) {
                    Text("Select text").tag(false)
                    Text("Draw box").tag(true)
                }.pickerStyle(.segmented)
                if editor.drawingRegion {
                    Text("Drag across the page or add a box and adjust it below.")
                } else {
                    Button("Mark Selected Text", action: editor.redactSelection)
                }
                Button("Add Box at Page Center", action: addBox)
                    .keyboardShortcut("k", modifiers: [.command])
                    .help("Add a region without dragging (⌘K)")
                Divider()
                Text(editor.pendingRegionLabel).font(.headline)
                if editor.draft?.signatures?.isEmpty == false {
                    Text("Adding a region will remove signature approval.").bold()
                }
                if editor.hasRedactions {
                    Text(
                        "Ordinary exports, printing and Ask are paused. Marks stay in the working copy after saving."
                    )
                    .font(.callout)
                    HStack {
                        Button("Preview All Pages…", action: prepare).buttonStyle(.borderedProminent)
                            .disabled(task != nil || editor.exporting || editor.overflow)
                        Button("Clear All…") { clearing = true }
                    }
                    ForEach(Array(editor.regions.enumerated()), id: \.element.id) { index, item in
                        HStack {
                            Button("Region \(index+1) · Page \(item.page+1)") {
                                selected = item.id
                                editor.revealRegion(item)
                            }
                            Spacer()
                            Button("Remove", systemImage: "trash") {
                                editor.replaceRegions(editor.regions.filter { $0.id != item.id })
                            }.labelStyle(.iconOnly).accessibilityLabel("Remove region \(index+1)")
                        }
                        if selected == item.id {
                            adjustment(item, "Left", \.origin.x)
                            adjustment(item, "Bottom", \.origin.y)
                            adjustment(item, "Width", \.size.width)
                            adjustment(item, "Height", \.size.height)
                        }
                    }
                }
                Divider()
                Text("Find across all pages").font(.headline)
                TextField("Text to find", text: $query).onSubmit { search() }
                    .onChange(of: query) {
                        hits = []
                        status = ""
                    }
                Button("Find All") { search() }
                    .disabled(task != nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if AutofillRequest.deviceAvailable {
                    Button("Suggest on This Page") { search(ai: true) }.disabled(task != nil)
                    Text("Apple Intelligence runs locally. Suggestions can miss sensitive information.")
                        .font(.callout)
                }
                Text(
                    "Check each page. OCR can miss text or mark a whole line. Hidden text can be misaligned. Search does not cover every layer, attachment or form option."
                )
                .font(.callout)
                if task != nil {
                    HStack {
                        ProgressView().controlSize(.small).accessibilityLabel(status)
                        Button("Cancel", action: cancel)
                    }
                }
                Text(status).font(.callout)
                ForEach(hits) { hit in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Page \(hit.page+1) · \(hit.kind)").font(.headline)
                        Text(hit.text).textSelection(.enabled)
                        if let first = hit.regions.first {
                            HStack {
                                Button("Show") { editor.revealRegion(first) }.accessibilityLabel(
                                    "Show match on page \(hit.page+1)")
                                Button("Mark") {
                                    guard editor.replaceRegions(editor.regions + hit.regions) else { return }
                                    editor.revealRegion(first)
                                    hits.removeAll { $0.id == hit.id }
                                }
                                Button("Skip") { hits.removeAll { $0.id == hit.id } }
                            }
                        } else {
                            Text("No visible bounds. Inspect this page manually.").bold()
                            HStack {
                                Button("Go to Page") {
                                    if let page = editor.view.document?.page(at: hit.page) {
                                        editor.view.go(to: page)
                                    }
                                }
                                Button("Skip") { hits.removeAll { $0.id == hit.id } }
                            }
                        }
                    }.accessibilityElement(children: .contain)
                    Divider()
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear(perform: cancel)
        .onChange(of: editor.editVersion) { preview = nil }
        .confirmationDialog("Remove every pending region and enable ordinary exports?", isPresented: $clearing)
        {
            Button("Remove All Regions", role: .destructive) { editor.replaceRegions([]) }
        }
        .sheet(item: $preview) { copy in
            RedactionReview(copy: copy, editor: editor).id(copy.id)
        }
    }

    private func adjustment(_ item: RedactionRegion, _ label: String, _ key: WritableKeyPath<CGRect, CGFloat>)
        -> some View
    {
        let visual = frame(item.page).map { item.bounds.applying($0.upright) } ?? item.bounds
        return Stepper("\(label) · \(visual[keyPath:key],specifier:"%.1f") pt") {
            adjust(item, key, 2)
        } onDecrement: {
            adjust(item, key, -2)
        }
    }

    private func adjust(_ item: RedactionRegion, _ key: WritableKeyPath<CGRect, CGFloat>, _ delta: CGFloat) {
        var items = editor.regions
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        guard let frame = frame(item.page) else { return }
        var box = item.bounds.applying(frame.upright)
        box[keyPath: key] += delta
        box.size.width = min(max(1, box.width), frame.size.width)
        box.size.height = min(max(1, box.height), frame.size.height)
        box.origin.x = min(max(0, box.origin.x), frame.size.width - box.width)
        box.origin.y = min(max(0, box.origin.y), frame.size.height - box.height)
        items[i].bounds = box.applying(frame.upright.inverted())
        if editor.replaceRegions(items) { editor.revealRegion(items[i]) }
    }

    private func frame(_ index: Int) -> (size: CGSize, upright: CGAffineTransform)? {
        guard let page = editor.view.document?.page(at: index), let ref = page.pageRef else { return nil }
        let crop = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
        return (
            size,
            ref.getDrawingTransform(
                .cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: false)
        )
    }

    private func addBox() {
        let index = editor.currentPageIndex
        guard let frame = frame(index) else { return }
        let crop = CGRect(origin: .zero, size: frame.size)
        let rect = CGRect(x: crop.midX - 72, y: crop.midY - 14, width: 144, height: 28).intersection(crop)
        let box = RedactionRegion(page: index, bounds: rect.applying(frame.upright.inverted()))
        guard editor.replaceRegions(editor.regions + [box]) else { return }
        selected = box.id
        editor.revealRegion(box)
    }

    private func cancel() {
        task?.cancel()
        task = nil
        status = ""
    }

    private func announce(_ text: String) {
        status = text
        if let window = editor.view.window {
            NSAccessibility.post(
                element: window, notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func prepare() {
        guard task == nil else { return }
        announce("Rebuilding and verifying all pages…")
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let copy = try await editor.prepareRedaction()
                try Task.checkCancellation()
                status = ""
                preview = copy
            } catch { if !Task.isCancelled { announce(error.localizedDescription) } }
        }
    }

    private func search(ai: Bool = false) {
        guard task == nil else { return }
        let needle = query
        let page = ai ? editor.currentPageIndex : nil
        let language = editor.scans?.language ?? .automatic
        hits = []
        announce(ai ? "Checking this page locally…" : "Searching all pages…")
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let snapshot = try editor.redactionSearch()
                let result = try await snapshot.review(query: ai ? "" : needle, on: page, language: language) {
                    page, count in
                    await MainActor.run {
                        if !Task.isCancelled { status = "Reading visible text · page \(page) of \(count)" }
                    }
                }
                var results = result.hits
                try Task.checkCancellation()
                var coverage =
                    result.missed.isEmpty
                    ? "" : " OCR failed on pages \(result.missed.map(String.init).joined(separator:", "))."
                if ai, #available(macOS 26, *) {
                    status = "Checking local suggestions…"
                    let chunks = LocalRedactions.chunks(results)
                    if chunks.partial { coverage += " Only the first 128 text segments were checked." }
                    results = try await LocalRedactions.suggest(chunks.rows)
                }
                try Task.checkCancellation()
                guard ai || needle == query else { return }
                hits = results
                announce((hits.count == 1 ? "1 result found." : "\(hits.count) results found.") + coverage)
            } catch {
                if !Task.isCancelled { announce("Couldn’t complete the search. Check all pages manually.") }
            }
        }
    }
}

// Show the exact decoded raster, including every black edge, without asking PDFKit
// to draw a fresh thumbnail. Fail closed if Core Graphics returns different pixels.
actor ReviewRenderer {
    private var document: CGPDFDocument?
    private var copyID: UUID?

    func render(_ copy: RedactedPDF, page: Int) -> CGImage? {
        guard !Task.isCancelled, copy.proofs.indices.contains(page) else { return nil }
        if copy.id != copyID {
            guard let source = CGDataProvider(data: copy.bytes as CFData) else { return nil }
            document = CGPDFDocument(source)
            copyID = copy.id
        }
        let proof = copy.proofs[page]
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard let dictionary = document?.page(at: page + 1)?.dictionary,
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
            CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects,
            CGPDFDictionaryGetStream(objects, "I", &stream), let stream,
            let data = CGPDFStreamCopyData(stream, &format), format == .raw,
            CFDataGetLength(data) == proof.width * proof.height * 3,
            Data(SHA256.hash(data: data as Data)) == proof.digest,
            let provider = CGDataProvider(data: data)
        else { return nil }
        return CGImage(
            width: proof.width, height: proof.height, bitsPerComponent: 8, bitsPerPixel: 24,
            bytesPerRow: proof.width * 3, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

struct RedactionReview: View {
    let copy: RedactedPDF
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var approval = RedactionApproval()
    @State private var zoom: CGFloat = 1
    @State private var renderer = ReviewRenderer()
    @State private var rendered: (page: Int, image: NSImage)?
    @State private var failed = false
    @State private var error: String?
    @State private var saving = false
    private var image: NSImage? { rendered?.page == page ? rendered?.image : nil }

    private func regionCount(_ n: Int) -> String {
        n == 1 ? "1 region" : "\(n) regions"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the rebuilt copy").font(.title2.bold())
            if editor.review?.pending.isEmpty == false || editor.draft?.signatureRemoved == true {
                Text("This copy excludes unapproved suggestions and removed signatures.").bold()
            }
            Text(
                "All \(copy.proofs.count) pages · \(regionCount(copy.regions.count)) · \(ByteCountFormatter.string(fromByteCount:Int64(copy.bytes.count),countStyle:.file))"
            )
            Text(
                "Image only. Files may grow. Search, selectable text, forms and screen reader access to text are lost. Check for missed content and incorrect black boxes."
            ).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Previous") { page -= 1 }.disabled(page == 0)
                Text(
                    "Page \(page+1) of \(copy.proofs.count) · \(regionCount(copy.regions.filter { $0.page == page }.count))"
                )
                Button("Next") { page += 1 }.disabled(page + 1 == copy.proofs.count)
                Spacer()
                Picker("Zoom", selection: $zoom) {
                    Text("Fit").tag(CGFloat(1))
                    Text("2×").tag(CGFloat(2))
                    Text("4×").tag(CGFloat(4))
                }.frame(width: 135)
            }
            GeometryReader { area in
                ScrollView([.horizontal, .vertical]) {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(width: area.size.width * zoom, height: area.size.height * zoom)
                            .accessibilityLabel("Image preview, page \(page+1)")
                    } else if failed {
                        Text("Preview unavailable. Saving disabled.")
                    } else {
                        ProgressView("Rendering preview…")
                    }
                }.id(page).background(.quaternary)
            }
            Toggle(
                "I checked page \(page+1)",
                isOn: Binding(
                    get: { approval.pages.contains(page) },
                    set: {
                        if image != nil { approval.set($0, page: page, for: copy) }
                    })
            ).disabled(image == nil)
            Text("Evaluation only. Independent security review is pending. Use synthetic documents.").bold()
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Back to Marks") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                #if DEBUG || REDACTION_EVALUATION
                    Button("Approve & Save Test Copy…") {
                        guard !saving else { return }
                        saving = true
                        error = nil
                        Task {
                            defer { saving = false }
                            do {
                                if try await editor.saveEvaluation(copy, approval: approval) { dismiss() }
                            } catch { self.error = error.localizedDescription }
                        }
                    }.disabled(
                        image == nil || !editor.approvedCopy(copy, approval: approval))
                #else
                    Text("Saving is disabled in this build.")
                #endif
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 760, minHeight: 520, idealHeight: 720)
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .task(id: page) {
                let index = page
                failed = false
                rendered = nil
                let pixels = await renderer.render(copy, page: index)
                guard !Task.isCancelled, index == page else { return }
                if let pixels {
                    rendered = (index, NSImage(cgImage: pixels, size: .zero))
                } else {
                    failed = true
                }
            }
    }
}
