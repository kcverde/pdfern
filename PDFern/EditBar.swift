import SwiftUI

struct EditBar: View {
    @Bindable var editor: Editor
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if editor.showing {
                    Button("Add Text", action: editor.place)
                        .tint(editor.placing ? Color.accentColor : nil)
                    if let target = editor.target {
                        ViewThatFits(in: .horizontal) {
                            Text(editor.editingLabel).fixedSize()
                            Text(editor.shortEditingLabel).lineLimit(1)
                        }.font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).help(editor.editingLabel)
                        if case .text = target {
                            Button("Remove", systemImage: "trash") {
                                editor.update("")
                                editor.finish()
                            }
                            .labelStyle(.iconOnly)
                        }
                    } else {
                        let hint = editor.placing ? "Click or use arrows and Return. Esc cancels." : "Select a field or add text"
                        ViewThatFits(in: .horizontal) {
                            Text(hint).fixedSize()
                            Text(editor.placing ? "Arrows to move, Return to place" : "Select a field")
                        }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).help(hint)
                    }
                    if editor.target != nil {
                        Button("Apply") { editor.finish(confirmRecovered: true) }
                    }
                    Divider().frame(height: 17)
                }
                HStack(spacing: 2) {
                    Button { editor.undo() } label: {
                        Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }.disabled(!editor.canUndo).accessibilityLabel("Undo").help("Undo edit (⌘Z)")
                    Button { editor.undo(redo: true) } label: {
                        Image(systemName: "arrow.uturn.forward").frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }.disabled(!editor.canRedo).accessibilityLabel("Redo").help("Redo edit (⇧⌘Z)")
                }.buttonStyle(.borderless)
                if !editor.showing { Spacer() }
                if editor.hasRedactions {
                    Button("Review \(editor.pendingRegionLabel)") { editor.openInspector(.redact) }
                } else if let review = editor.review {
                    Button(review.pending.isEmpty ? "Reviewed" : "Review", systemImage: "checklist") {
                        editor.openInspector(.review)
                    }.help("Review saved answers (⇧⌘R)")
                }
                Text(editor.status).font(.callout).foregroundStyle(editor.saveFailed ? Color.red : .secondary)
                    .fixedSize()
                Menu {
                    Button("Discard Draft…", role: .destructive) { confirmingDiscard = true }
                        .disabled(!editor.hasDraft || editor.exporting)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                    .accessibilityLabel("Draft options").help("Draft Options")
            }.frame(height: 38)
            if editor.saveFailed {
                HStack {
                    Label(editor.saveConflict ? "This draft has conflicting changes." : "Your latest changes haven’t been saved.",
                          systemImage: "exclamationmark.triangle")
                    Spacer()
                    if editor.saveConflict {
                        Button("Review Conflict") { editor.message = CopyError.draftConflict.localizedDescription }
                    } else {
                        Button("Retry Save Draft") { editor.flush() }
                    }
                }.padding(.bottom, 8)
            }
            if let warning = editor.inputWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            }
            if let warning = editor.signatureWarning {
                HStack {
                    Label { Text(warning) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Spacer()
                    if !editor.hasRedactions && editor.draft?.signatureRemoved == true {
                        Button("Sign Again") { editor.openInspector(.sign) }
                    }
                }.padding(.bottom, 8)
            }
            if editor.overflow {
                Label {
                    Text("Text doesn’t fit. Shorten it before exporting.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 14)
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
