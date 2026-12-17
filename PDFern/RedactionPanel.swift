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
                Divider()
                Text("\(editor.regions.count) pending regions").font(.headline)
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
                    "Check every result. OCR may miss text or mark an entire line. Hidden text can be misaligned."
                )
                .font(.callout)
                if editor.scans?.ready != true {
                    Text("OCR incomplete. Search again after recognition finishes.").bold().font(.callout)
                }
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
                                Button("Show") { editor.revealRegion(first) }
                                Button("Mark") {
                                    editor.replaceRegions(editor.regions + hit.regions)
                                    editor.revealRegion(first)
                                    hits.removeAll { $0.id == hit.id }
                                }
                                Button("Skip") { hits.removeAll { $0.id == hit.id } }
                            }
                        } else {
                            Text("No visible bounds. Inspect this page manually.").bold()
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
            RedactionReview(copy: copy, editor: editor)
        }
    }

    private func adjustment(_ item: RedactionRegion, _ label: String, _ key: WritableKeyPath<CGRect, CGFloat>)
        -> some View
    {
        Stepper("\(label) · \(item.bounds[keyPath:key],specifier:"%.1f") pt") {
            adjust(item, key, 2)
        } onDecrement: {
            adjust(item, key, -2)
        }
    }

    private func adjust(_ item: RedactionRegion, _ key: WritableKeyPath<CGRect, CGFloat>, _ delta: CGFloat) {
        var items = editor.regions
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        var box = item.bounds
        box[keyPath: key] += delta
        guard box.size.width >= 1, box.size.height >= 1 else { return }
        items[i].bounds = box
        editor.replaceRegions(items)
    }

    private func addBox() {
        let index = editor.currentPageIndex
        guard let page = editor.view.document?.page(at: index) else { return }
        let crop = page.bounds(for: .cropBox)
        let rect = CGRect(x: crop.midX - 72, y: crop.midY - 14, width: 144, height: 28).intersection(crop)
        let box = RedactionRegion(page: index, bounds: rect)
        editor.replaceRegions(editor.regions + [box])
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
        let complete = editor.scans?.ready == true
        hits = []
        announce(ai ? "Checking this page locally…" : "Searching all pages…")
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let snapshot = try editor.redactionSearch()
                let worker = Task.detached { try snapshot.hits(query: ai ? "" : needle, on: page) }
                var results = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                if ai, #available(macOS 26, *) { results = try await LocalRedactions.suggest(results) }
                try Task.checkCancellation()
                guard ai || needle == query else { return }
                hits = results
                announce("\(hits.count) results found." + (complete ? "" : " OCR was incomplete."))
            } catch {
                if !Task.isCancelled { announce("Couldn’t complete the search. Check all pages manually.") }
            }
        }
    }
}

struct RedactionReview: View {
    let copy: RedactedPDF
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var reviewed = Set<Int>()
    @State private var zoom: CGFloat = 1
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review the rebuilt copy").font(.title2.bold())
            Text(
                "All \(copy.proofs.count) pages · \(copy.regions.count) regions · \(ByteCountFormatter.string(fromByteCount:Int64(copy.bytes.count),countStyle:.file))"
            )
            Text(
                "Image only. Files may grow. Search, selectable text, forms and screen reader access to text are lost. Check for missed content and incorrect black boxes."
            ).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Previous") { page -= 1 }.disabled(page == 0)
                Text(
                    "Page \(page+1) of \(copy.proofs.count) · \(copy.regions.filter { $0.page == page }.count) regions"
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
                    } else {
                        Text("Preview unavailable. Saving disabled.")
                    }
                }.id(page).background(.quaternary)
            }
            Toggle(
                "I checked page \(page+1)",
                isOn: Binding(
                    get: { reviewed.contains(page) },
                    set: {
                        if $0 { reviewed.insert(page) } else { reviewed.remove(page) }
                    })
            ).disabled(image == nil)
            Text("Evaluation only. Independent security review is pending. Use synthetic documents.").bold()
            HStack {
                Button("Back to Marks") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                #if DEBUG || REDACTION_EVALUATION
                    Button("Approve & Save Test Copy…") {
                        dismiss()
                        Task { @MainActor in
                            await Task.yield()
                            editor.saveEvaluation(copy)
                        }
                    }.disabled(
                        reviewed.count != copy.proofs.count || image == nil || !editor.approvedCopy(copy))
                #else
                    Text("Saving is disabled in this build.")
                #endif
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 760, minHeight: 520, idealHeight: 720)
            .onChange(of: page, initial: true) {
                let proof = copy.proofs[page]
                image = PDFDocument(data: copy.bytes)?.page(at: page)?.thumbnail(
                    of: CGSize(width: proof.width, height: proof.height), for: .mediaBox)
            }
    }
}
