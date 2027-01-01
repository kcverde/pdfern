import PDFKit
import SwiftUI

struct MarkupPanel: View {
    @Bindable var editor: Editor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Tool").accessibilityHidden(true)
                        Picker("Tool", selection: $editor.markTool) {
                            ForEach(PageMark.Tool.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden()
                    }
                    GridRow {
                        Text("Color").accessibilityHidden(true)
                        Picker("Color", selection: $editor.markInk) {
                            ForEach(PageMark.Ink.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }.labelsHidden()
                    }
                }.onChange(of: editor.markTool) {
                    if editor.markTool != .select || editor.placingMarkup { editor.clearDrawing() }
                }
                if editor.markTool.usesSelection {
                    Text("Select text on the page, then apply the mark.")
                    Button("Apply to Selection") { editor.markSelection() }
                } else if editor.markTool.needsText {
                    TextField("Text to place", text: $editor.markText)
                    Text("Click on the page to place this text.")
                } else if editor.markTool == .select {
                    Text("Click a mark to edit it. Drag to move it.")
                } else {
                    Text("Drag on the page to draw.")
                    Slider(value: $editor.markWidth, in: 1...8, step: 1) { Text("Stroke") }
                }
                if !editor.markTool.usesSelection, editor.markTool != .select, editor.markTool != .pen {
                    Button("Place with Keyboard", action: editor.placeMarkup)
                        .disabled(editor.markTool.needsText && editor.markText.isEmpty)
                    if editor.placingMarkup {
                        Text("Move with arrow keys. Return places the mark. Esc cancels.").font(.callout)
                    }
                }
                Divider()
                if let mark = editor.selectedMark {
                    Text("\(mark.tool.title) · Page \(mark.page+1)").font(.headline)
                    if mark.tool.needsText {
                        TextField("Edit text", text: $editor.markText)
                    }
                    Button("Apply Color and Style") {
                        var edited = mark
                        edited.ink = editor.markInk
                        edited.width = editor.markWidth
                        if mark.tool.needsText { edited.text = editor.markText }
                        editor.replaceMark(edited)
                    }
                    ForEach(["Left", "Bottom", "Width", "Height"], id: \.self) { label in
                        Stepper(label) {
                            adjust(mark, label, 2)
                        } onDecrement: {
                            adjust(mark, label, -2)
                        }
                    }
                    Button("Delete Mark", role: .destructive) { editor.deleteMark(mark.id) }
                }
                Text("Marks and crops don’t remove sensitive content.")
                    .foregroundStyle(.secondary).font(.callout)
                Button("Open Redact…") { editor.openInspector(.redact) }
                ForEach(editor.marks) { mark in
                    Button("Page \(mark.page+1) · \(mark.tool.title)") { editor.chooseMark(mark) }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func adjust(_ mark: PageMark, _ label: String, _ delta: CGFloat) {
        var edited = mark
        switch label {
        case "Left": edited.bounds.origin.x += delta
        case "Bottom": edited.bounds.origin.y += delta
        case "Width": edited.bounds.size.width += delta
        default: edited.bounds.size.height += delta
        }
        editor.replaceMark(edited)
    }
}
