import PDFKit
import SwiftUI

struct SignatureThumbnail: View {
    let art: SignatureArt
    var body: some View {
        Canvas { context, size in
            var path = Path()
            for stroke in art.strokes where stroke.count > 1 {
                for (i, p) in stroke.enumerated() {
                    let point = CGPoint(x: p.x * size.width, y: p.y * size.height)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            context.stroke(path, with: .color(.black), lineWidth: max(0.7, size.height * art.thickness))
        }.background(Color.white).accessibilityLabel("Visual mark for \(art.signer)")
    }
}

struct SigningPanel: View {
    enum Method: String, CaseIterable {
        case type = "Type"
        case draw = "Draw"
        case image = "Image"
        case saved = "Saved"
    }
    @Bindable var editor: Editor
    @State private var signer = ""
    @State private var mode = Method.type
    @State private var strokes: [[CGPoint]] = []
    @State private var drawing = false
    @State private var imported: SignatureArt?
    @State private var selected: UUID?
    @State private var saveTo: UUID?
    @State private var keep = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("A visual mark only. It can be copied or changed and has no digital certificate.").font(
                    .callout
                ).foregroundStyle(.secondary)
                if editor.requiredBlanks > 0 || editor.review?.pending.isEmpty == false || editor.overflow {
                    Text(
                        "Resolve pending answers, blank required fields (\(editor.requiredBlanks)) and text overflow before signing."
                    ).foregroundStyle(.orange)
                }
                ForEach((editor.draft?.signatures ?? []).filter { $0.id != editor.pendingMark?.id }) { applied in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Applied · \(applied.art.signer) · page \(applied.page+1)").fontWeight(.medium)
                        SignatureThumbnail(art: applied.art).aspectRatio(4, contentMode: .fit)
                        HStack {
                            Button("Reposition") {
                                keep = false
                                editor.repositionMark(applied)
                            }
                            Button("Remove", role: .destructive) { editor.removeMark(applied) }
                        }.disabled(editor.pendingMark != nil)
                        Divider()
                    }
                }
                if let mark = editor.pendingMark {
                    placement(mark)
                } else {
                    if editor.draft?.signatureRemoved == true {
                        Text("Document changed. Review it before signing again.").foregroundStyle(.orange)
                        Button("Continue Without Signing", action: editor.continueUnsigned)
                    }
                    TodayActions(editor: editor)
                    Picker("Method", selection: $mode) {
                        ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                    if mode == .saved {
                        library
                    } else {
                        TextField("Signer’s name", text: $signer)
                        if mode == .draw { drawingPad }
                        if mode == .image {
                            Button("Import Dark Ink on White…", action: loadImage)
                            if let imported {
                                SignatureThumbnail(art: imported).aspectRatio(4, contentMode: .fit)
                            }
                        }
                        Button("Preview on Page") { makePreview() }.disabled(
                            signer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Profile", selection: $selected) {
                Text("Choose…").tag(nil as UUID?)
                ForEach(editor.vault.profiles) { p in Text(p.name).tag(Optional(p.id)) }
            }
            if let profile = editor.vault.profile(selected) {
                if profile.signatures.isEmpty { Text("No saved signatures.") }
                ForEach(profile.signatures) { art in
                    Button {
                        suggest(art)
                    } label: {
                        SignatureThumbnail(art: art).frame(width: 210, height: 52)
                    }
                }
            }
        }.onAppear { do { try editor.vault.load() } catch { editor.message = error.localizedDescription } }
    }

    private var drawingPad: some View {
        VStack {
            GeometryReader { proxy in
                SignatureThumbnail(art: SignatureArt(signer: signer, strokes: strokes))
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { event in
                            if !drawing {
                                drawing = true
                                strokes.append([])
                            }
                            let point = CGPoint(
                                x: min(1, max(0, event.location.x / proxy.size.width)),
                                y: min(1, max(0, event.location.y / proxy.size.height)))
                            strokes[strokes.count - 1].append(point)
                        }.onEnded { _ in drawing = false })
            }.aspectRatio(4, contentMode: .fit).border(.secondary)
            Button("Clear Drawing") {
                strokes = []
                drawing = false
            }
        }
    }

    private func loadImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { imported = try SignatureArt.imported(url, signer: signer) } catch {
            imported = nil
            editor.message = error.localizedDescription
        }
    }

    private func makePreview() {
        do {
            switch mode {
            case .type: suggest(try .typed(signer))
            case .draw: suggest(SignatureArt(signer: signer, strokes: strokes))
            case .image:
                guard let imported else { throw CopyError.invalidMark }
                suggest(SignatureArt(signer: signer, strokes: imported.strokes, thickness: imported.thickness))
            case .saved: break
            }
        } catch { editor.message = error.localizedDescription }
    }

    private func suggest(_ art: SignatureArt) {
        guard let page = editor.view.currentPage, let pdf = editor.view.document else { return }
        let index = pdf.index(for: page)
        let box = page.bounds(for: .cropBox)
        var location = CGPoint(x: box.minX + 40, y: box.minY + 64)
        if let scan = editor.scans?.pages[index],
            let line = scan.lines.first(where: {
                $0.text.localizedCaseInsensitiveContains("signature")
                    || $0.text.localizedCaseInsensitiveContains("firma")
            })
        {
            let rect = scan.pageRect(line.unit)
            location = CGPoint(x: rect.minX, y: rect.maxY + 5)
        } else if let line = page.selection(for: box)?.selectionsByLine().first(where: {
            $0.string?.localizedCaseInsensitiveContains("signature") == true
        }) {
            let rect = line.bounds(for: page)
            location = CGPoint(x: rect.minX, y: rect.maxY + 5)
        }
        let mark = VisualSignature(
            art: art, page: index, bounds: CGRect(origin: location, size: CGSize(width: 136, height: 34)))
        keep = false
        editor.previewMark(mark)
        editor.view.go(to: mark.bounds, on: page)
    }

    @ViewBuilder private func placement(_ mark: VisualSignature) -> some View {
        Text("Preview · \(mark.art.signer)").font(.headline)
        SignatureThumbnail(art: mark.art).aspectRatio(4, contentMode: .fit)
        if let original = editor.draft?.signatures?.first(where: { $0.id == mark.id }) {
            Text("Apply to replace the signature on page \(original.page + 1). Cancel to keep it there. Printing is paused during the move.")
        }
        Text("Click the page or use arrow keys to move. Hold Shift for larger steps.")
            .font(.callout)
            .onAppear { editor.view.window?.makeFirstResponder(editor.view) }
        if let pdf = editor.view.document, pdf.pageCount > 1 {
            Stepper("Page \(mark.page + 1) of \(pdf.pageCount)", value: Binding(
                get: { mark.page + 1 },
                set: { number in
                    guard let page = pdf.page(at: number - 1) else { return }
                    var moved = mark
                    moved.page = number - 1
                    editor.previewMark(moved)
                    if let preview = editor.pendingMark, preview.page == moved.page {
                        editor.view.go(to: preview.placementBounds, on: page)
                    }
                }), in: 1...pdf.pageCount)
        }
        Button("Move with Arrow Keys") { editor.view.window?.makeFirstResponder(editor.view) }
        Text("Left \(Int(mark.bounds.minX)) · bottom \(Int(mark.bounds.minY)) pt").font(.caption)
        Slider(
            value: Binding(
                get: { mark.bounds.width },
                set: { width in
                    var resized = mark
                    resized.bounds.size = CGSize(width: width, height: width / 4)
                    editor.previewMark(resized)
                }), in: 72...252
        ).accessibilityLabel("Signature width")
        if editor.hasDateSpace(on: mark.page) && mark.date == nil {
            if editor.todayTargets.contains(where: { $0.page == mark.page }) {
                Text("Cancel the preview to fill the form’s date line before signing.").font(.callout)
            }
        } else {
            Toggle("Include date", isOn: Binding(
                get: { mark.date != nil },
                set: { include in
                    var changed = mark
                    changed.date = include ? FormDate.today(Date(), mask: editor.pageDateFormat(mark.page)) : nil
                    editor.previewMark(changed)
                }))
        }
        if let date = mark.date { Text(date) }
        if mode != .saved {
            Toggle("Save for reuse in a profile", isOn: $keep).onChange(of: keep) {
                saveTo = nil
                if keep {
                    do { try editor.vault.load() } catch {
                        keep = false
                        editor.message = error.localizedDescription
                    }
                }
            }
            if keep {
                Picker("Save to", selection: $saveTo) {
                    Text("Choose…").tag(nil as UUID?)
                    ForEach(editor.vault.profiles) { p in Text(p.name).tag(Optional(p.id)) }
                }
            }
        }
        Button("Apply to Page \(mark.page+1)") {
            do {
                try editor.approveMark()
                if keep, var profile = editor.vault.profile(saveTo) {
                    profile.signatures.append(mark.art)
                    try editor.vault.save(profile)
                }
            } catch { editor.message = error.localizedDescription }
        }.buttonStyle(.borderedProminent).disabled(
            (keep && editor.vault.profile(saveTo) == nil) || editor.requiredBlanks > 0
                || editor.review?.pending.isEmpty == false || editor.overflow)
        Button("Cancel Preview") { editor.clearMarkPreview() }
    }
}
