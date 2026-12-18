import SwiftUI

struct EditBar: View {
    @Bindable var editor: Editor
    @FocusState private var focused: Bool
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if editor.showing {
                    Button("Add Text", systemImage: "textformat.badge.plus", action: editor.place)
                        .tint(editor.placing ? Color.accentColor : nil)
                    if let target = editor.target {
                        if case .field(let name) = target {
                            Text(name).lineLimit(1).frame(maxWidth: 105, alignment: .trailing)
                        }
                        TextField("Type here", text: Binding(get: { editor.text }, set: editor.update))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(editor.editingLabel)
                            .id(editor.target)
                            .focused($focused)
                            .task(id: editor.focus) {
                                await Task.yield()
                                focused = true
                            }
                            .onSubmit { editor.finish() }
                            .onExitCommand { editor.finish(cancel: true) }
                            .onKeyPress(keys: [.tab]) { press in
                                editor.advance(press.modifiers.contains(.shift) ? -1 : 1)
                                return .handled
                            }
                        if case .text = target {
                            Button("Remove", systemImage: "trash") {
                                editor.update("")
                                editor.finish()
                            }
                            .labelStyle(.iconOnly)
                        }
                    } else {
                        Text(editor.placing ? "Click the page to place text" : "Click a field or add text")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    if editor.target != nil {
                        Button("Apply") { editor.finish() }
                    }
                    Divider().frame(height: 17)
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                    .disabled(!editor.canUndo).labelStyle(.iconOnly).help("Undo edit")
                Button("Redo", systemImage: "arrow.uturn.forward") { editor.undo(redo: true) }
                    .disabled(!editor.canRedo).labelStyle(.iconOnly).help("Redo edit")
                if !editor.showing { Spacer() }
                if editor.hasRedactions {
                    Button("Review \(editor.pendingRegionLabel)") { editor.openInspector(.redact) }
                } else if let review = editor.review {
                    let count = review.pending.count
                    Button(count == 0 ? "Reviewed" : "Review (\(count))", systemImage: "checklist") {
                        editor.openInspector(.review)
                    }.help("Review saved answers (⇧⌘R)")
                }
                if editor.saveFailed {
                    Button("Retry Save") { editor.flush() }
                }
                if !editor.hasRedactions && editor.draft?.signatureRemoved == true {
                    Button("Sign again") { editor.openInspector(.sign) }.foregroundStyle(.orange)
                }
                Text(editor.status).font(.callout).foregroundStyle(editor.saveFailed ? Color.red : .secondary)
                Menu {
                    Button("Discard Working Copy…", role: .destructive) { confirmingDiscard = true }
                        .disabled(!editor.hasDraft || editor.exporting)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).frame(width: 32).accessibilityLabel("Working copy options")
            }.padding(.horizontal, 16).frame(height: 42)
            if editor.overflow {
                Label("Text doesn’t fit. Shorten it before exporting.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(.bottom, 8)
            }
        }
        .confirmationDialog("Discard this working copy and its undo history?", isPresented: $confirmingDiscard)
        {
            Button("Discard Working Copy", role: .destructive) {
                do { try editor.discard() } catch { editor.message = error.localizedDescription }
            }
        } message: {
            Text("The original PDF and exported copies will stay on disk.")
        }
    }
}

struct EditTools: View {
    @Bindable var editor: Editor
    let showRecognition: () -> Void

    var body: some View {
        Button(editor.showing ? "Done" : "Fill", systemImage: "pencil") {
            editor.inspector = nil
            editor.toggle()
        }
        .help("Fill a text field or place text on a page (⇧⌘F)").disabled(editor.hasRedactions)
        Button("Autofill") { editor.openAutofill() }
            .accessibilityHint(
                editor.review == nil
                    ? "Choose a profile to suggest answers. Command 7."
                    : "Open saved answer review. Command 7.")
            .fixedSize()
            .help(editor.review == nil ? "Suggest answers from a profile (⌘7)" : "Review Autofill answers (⌘7)")
            .disabled(editor.hasRedactions)
        Button("Sign", systemImage: "signature") { editor.openInspector(.sign) }
            .labelStyle(.iconOnly).accessibilityLabel("Sign document").help("Sign document (⇧⌘S)").disabled(
                editor.hasRedactions)
        Menu {
            if editor.scans?.ready == true {
                Button("Searchable PDF…", action: editor.exportSearchable)
            } else {
                Button("Prepare Searchable PDF…", action: showRecognition).disabled(editor.scans == nil)
            }
            Button("Editable PDF…") { editor.export(.editable) }.disabled(!editor.hasDraft)
            Button("Flattened PDF…") { editor.export(.flat) }.disabled(!editor.hasDraft)
            Divider()
            Text("Editable answers can be changed. Flattening does not redact content.")
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .fixedSize().disabled(editor.hasRedactions || editor.exporting || editor.overflow)
        .alert(
            "PDFern",
            isPresented: Binding(
                get: { editor.message != nil },
                set: { if !$0 { editor.message = nil } })
        ) {
            Button("OK") { editor.message = nil }
        } message: {
            Text(editor.message ?? "")
        }
    }
}
