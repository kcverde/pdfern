import SwiftUI

struct EditBar: View {
    @Bindable var editor: Editor
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                if editor.showing {
                    Button("Add Text", action: editor.place)
                        .tint(editor.placing ? Color.accentColor : nil)
                    if let target = editor.target {
                        Text(editor.editingLabel).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        if case .text = target {
                            Button("Remove", systemImage: "trash") {
                                editor.update("")
                                editor.finish()
                            }
                            .labelStyle(.iconOnly)
                        }
                    } else {
                        Text(editor.placing ? "Click or use arrows and Return. Esc cancels." : "Select a field or add text")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    if editor.target != nil {
                        Button("Apply") { editor.finish(confirmRecovered: true) }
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
                    Button(review.pending.isEmpty ? "Reviewed" : "Review", systemImage: "checklist") {
                        editor.openInspector(.review)
                    }.help("Review saved answers (⇧⌘R)")
                }
                if editor.saveConflict {
                    Button("Review Conflict") { editor.message = CopyError.draftConflict.localizedDescription }
                } else if editor.saveFailed {
                    Button("Retry Save Draft") { editor.flush() }
                }
                if !editor.hasRedactions && editor.draft?.signatureRemoved == true {
                    Button("Sign Again") { editor.openInspector(.sign) }.foregroundStyle(.orange)
                }
                Text(editor.status).font(.callout).foregroundStyle(editor.saveFailed ? Color.red : .secondary)
                Menu {
                    Button("Discard Draft…", role: .destructive) { confirmingDiscard = true }
                        .disabled(!editor.hasDraft || editor.exporting)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).frame(width: 32).accessibilityLabel("Draft options")
            }.padding(.horizontal, 16).frame(height: 42)
            if let warning = editor.inputWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.primary).padding(.bottom, 8)
            }
            if let warning = editor.signatureWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(.bottom, 8)
            }
            if editor.overflow {
                Label("Text doesn’t fit. Shorten it before exporting.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(.bottom, 8)
            }
        }
        .confirmationDialog("Discard this draft and its undo history?", isPresented: $confirmingDiscard)
        {
            Button("Discard Draft", role: .destructive) {
                do { try editor.discard() } catch { editor.message = error.localizedDescription }
            }
        } message: {
            Text("The original PDF and exported copies will stay on disk.")
        }
    }
}
