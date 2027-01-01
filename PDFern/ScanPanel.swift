import SwiftUI

struct ScanPanel: View {
    let reader: Reader
    let scans: ScanIndex
    @State private var fields = false
    private var index: Int { reader.pageNumber - 1 }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Page \(index+1)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.borderless)
            }
            if reader.returnToAutofill {
                Button("Back to Autofill", systemImage: "chevron.backward", action: reader.backToAutofill)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Picker("Page tools", selection: $fields) {
                Text("Text").tag(false)
                if reader.editor?.hasRedactions == false { Text("Fields").tag(true) }
            }.pickerStyle(.segmented).labelsHidden()
                .onAppear {
                    if reader.requestedFieldTools {
                        reader.requestedFieldTools = false
                        fields = true
                    }
                }
                .onChange(of: fields) {
                    if fields {
                        reader.editor?.inspectFields(index)
                        if reader.editor?.showing != true && reader.editor?.preparing != true { fields = false }
                    } else {
                        reader.editor?.cancelPreparation()
                        reader.editor?.leaveFieldTools()
                    }
                }
                .onChange(of: reader.editor?.preparing) {
                    if reader.editor?.preparing != true && reader.editor?.showing != true { fields = false }
                }
                .onChange(of: reader.editor?.showing) { if reader.editor?.showing != true { fields = false } }
                .onChange(of: index) {
                    reader.editor?.templateNote = nil
                    if fields { reader.editor?.inspectFields(index) }
                }
            if !fields {
                Picker("Language", selection: Binding(get: { scans.language }, set: reader.setLanguage)) {
                    ForEach(ScanLanguage.allCases, id: \.self) { Text($0.rawValue) }
                }
            }
            if scans.running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("\(scans.pending) pages left").font(.callout)
                    Spacer()
                    Button("Stop", action: scans.cancel)
                }
            } else if !scans.ready {
                HStack {
                    Text(
                        scans.failures.isEmpty ? "Recognition stopped" : "\(scans.failures.count) pages failed")
                    Spacer()
                    Button("Retry") { scans.start(language: scans.language) }
                }
            }
            Divider()
            if let scan = scans.pages[index] {
                if fields, let editor = reader.editor, editor.showing {
                    LayoutPanel(editor: editor, scan: scan, index: index).id(index)
                } else {
                    if scan.lines.isEmpty {
                        Text("No additional text detected. Use Find to search embedded text.").foregroundStyle(
                            .secondary)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(scan.lines.indices, id: \.self) { i in
                                let line = scan.lines[i]
                                HStack(alignment: .top) {
                                    Button {
                                        reader.reveal(page: index, bounds: scan.pageRect(line.unit))
                                    } label: {
                                        Image(systemName: "scope")
                                    }.buttonStyle(.borderless).accessibilityLabel("Locate line \(i+1)")
                                    VStack(alignment: .leading) {
                                        Text(line.text).textSelection(.enabled).fixedSize(
                                            horizontal: false, vertical: true)
                                        if line.confidence < 0.6 {
                                            Label("Check reading", systemImage: "exclamationmark.triangle")
                                                .font(.caption).foregroundStyle(.orange)
                                        }
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.id(index)
                }
            } else {
                Spacer()
            }
            if !fields, let editor = reader.editor {
                Button("Save Searchable PDF…") { reader.saveAs(.searchable) }
                    .disabled(editor.hasRedactions || !scans.ready || editor.exporting || editor.overflow)
            }
        }.padding(12)
    }
    private func dismiss() {
        reader.editor?.leaveFieldTools()
        reader.panel = nil
        reader.clearRecognitionMark()
    }
}

private struct LayoutPanel: View {
    @Bindable var editor: Editor
    let scan: ScanPage
    let index: Int
    @State private var confirmDelete = false
    @State private var confirmReplace = false
    @State private var hasTemplate = false
    private var blanks: [BlankField] { editor.blanks(index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if editor.preview != nil {
                Text(
                    "Check the orange outlines. Applying replaces this page’s fields and removes their Autofill answers. Manual text stays in place."
                )
                HStack {
                    Button("Cancel") { editor.endPreview(apply: false) }
                    Button("Apply Template") { editor.endPreview(apply: true) }.buttonStyle(.borderedProminent)
                }
                Spacer()
            } else {
                HStack {
                    Text("\(blanks.count) text fields").font(.headline)
                    Spacer()
                    Button("Add Field", action: editor.addField)
                        .help("Click the page or position a new field with the arrow keys")
                }
                if editor.addingField {
                    Text("Click the page or move the box with arrow keys. Return adds the field. Esc cancels.")
                } else if !blanks.isEmpty {
                    Text("Drag the left edge to move a field or the right edge to resize.").foregroundStyle(
                        .secondary)
                }
                if blanks.isEmpty {
                    Text("No empty boxes detected. You can add fields manually.").foregroundStyle(.secondary)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(blanks.enumerated()), id: \.element.id) { offset, field in
                                fieldRow(field, at: offset)
                            }
                        }
                    }.onChange(of: editor.chosen) {
                        if let id = editor.chosen { proxy.scrollTo(id) }
                    }
                }
                Divider()
                if let note = editor.templateNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                Button("Save Blank Template") {
                    if editor.templates.exists(scan) {
                        confirmReplace = true
                    } else {
                        editor.saveTemplate(index)
                    }
                }.disabled(blanks.isEmpty)
                    .confirmationDialog(
                        "Replace the saved template for this page?", isPresented: $confirmReplace
                    ) {
                        Button("Replace Template") { editor.saveTemplate(index) }
                    }
                if hasTemplate {
                    HStack {
                        Button("Preview Template") { editor.previewTemplate(index) }
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                            .labelStyle(.iconOnly)
                    }.confirmationDialog("Delete this page template?", isPresented: $confirmDelete) {
                        Button("Delete Template", role: .destructive) {
                            do {
                                try editor.templates.remove(scan)
                                editor.templateNote = "Template deleted."
                            } catch { editor.message = error.localizedDescription }
                        }
                    }
                }
            }
        }.font(.callout)
            .onAppear { hasTemplate = editor.templates.exists(scan) }
            .onReceive(NotificationCenter.default.publisher(for: TemplateStore.changed)) { _ in
                hasTemplate = editor.templates.exists(scan)
            }
    }

    private func fieldRow(_ field: BlankField, at offset: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                editor.fill(field, on: index)
            } label: {
                HStack {
                    Text("\(offset+1). \(field.role.rawValue)")
                    Spacer()
                    Image(systemName: "pencil")
                }.padding(7).background(
                    editor.chosen == field.id ? Color.accentColor.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6)
                ).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityAddTraits(editor.chosen == field.id ? .isSelected : [])
            if editor.chosen == field.id {
                DisclosureGroup("Adjust Field") {
                    adjustments(field, at: offset)
                }.padding(.horizontal, 6).padding(.bottom, 6)
            }
        }.id(field.id)
    }

    @ViewBuilder private func adjustments(_ field: BlankField, at i: Int) -> some View {
        Picker(
            "Role",
            selection: Binding(
                get: { field.role },
                set: { role in
                    update(field) { $0.role = role }
                })
        ) {
            ForEach(BlankField.Role.allCases, id: \.self) { Text($0.rawValue) }
        }
        Grid(alignment: .leading) {
            GridRow {
                adjust("Left", field, \.origin.x, scan.size.width)
                adjust("Bottom", field, \.origin.y, scan.size.height)
            }
            GridRow {
                adjust("Width", field, \.size.width, scan.size.width)
                adjust("Height", field, \.size.height, scan.size.height)
            }
        }
        HStack(spacing: 4) {
            Button("Move Up", systemImage: "arrow.up") { reorder(field, -1) }.disabled(i == 0)
                .labelStyle(.iconOnly)
            Button("Move Down", systemImage: "arrow.down") { reorder(field, 1) }.disabled(
                i + 1 == blanks.count
            ).labelStyle(.iconOnly)
            Spacer()
            let removesAnswer = editor.hasAutofillAnswer(field, on: index)
            Button(removesAnswer ? "Remove Field and Answer" : "Remove Field") {
                editor.changeLayout(blanks.filter { $0.id != field.id }, on: index)
            }
        }
    }

    private func adjust(
        _ label: String, _ field: BlankField, _ key: WritableKeyPath<CGRect, CGFloat>, _ length: CGFloat
    ) -> some View {
        let value = Int((field.unit[keyPath: key] * length).rounded())
        return Stepper("\(label) \(value)") {
            update(field) { $0.unit[keyPath: key] += 1 / length }
        } onDecrement: {
            update(field) { $0.unit[keyPath: key] -= 1 / length }
        }
    }

    private func reorder(_ field: BlankField, _ delta: Int) {
        var items = blanks
        guard let i = items.firstIndex(where: { $0.id == field.id }), items.indices.contains(i + delta) else { return }
        items.swapAt(i, i + delta)
        editor.changeLayout(items, on: index)
    }

    private func update(_ field: BlankField, edit: (inout BlankField) -> Void) {
        var items = blanks
        guard let i = items.firstIndex(where: { $0.id == field.id }) else { return }
        edit(&items[i])
        editor.changeLayout(items, on: index)
    }
}
