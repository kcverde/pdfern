import PDFKit

// PDFKit widgets stay read-only. Only Editor may change a working copy or approve a suggestion.
@MainActor
final class InlineField: NSTextField, NSTextFieldDelegate {
    private weak var editor: Editor?
    private let page: PDFPage
    private let box: CGRect

    init(editor: Editor, page: PDFPage, box: CGRect) {
        self.editor = editor
        self.page = page
        self.box = box
        super.init(frame: .zero)
        delegate = self
        usesSingleLineMode = true
        isEditable = true
        isSelectable = true
        isBezeled = true
        bezelStyle = .roundedBezel
        stringValue = editor.text
        setAccessibilityLabel(editor.editingLabel)
        if let scroll = editor.view.documentView?.enclosingScrollView {
            NotificationCenter.default.addObserver(
                self, selector: #selector(reposition), name: NSView.boundsDidChangeNotification,
                object: scroll.contentView)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func reposition() {
        guard let view = editor?.view, page.document === view.document else { return }
        let rect = view.convert(box, from: page)
        let visible = view.visibleRect.intersection(rect)
        isHidden = visible.isEmpty || !view.visiblePages.contains(page)
        guard !isHidden else { return }
        let size = max(13, min(24, rect.height * 0.64)).rounded()
        if font?.pointSize != size { font = .systemFont(ofSize: size) }
        let height = max(24, intrinsicContentSize.height)
        let width = min(view.bounds.width, max(60, visible.width))
        let x = min(visible.minX, view.bounds.maxX - width)
        let next = CGRect(x: x, y: rect.midY - height / 2, width: width, height: height).integral
        if frame != next { frame = next }
    }

    // The selected scan field still supports dragging at its edges while the center edits text.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let editor, case .text(let id) = editor.target, editor.chosen == id {
            let rect = editor.view.convert(box, from: page)
            let edge = min(rect.width / 3, 10)
            if rect.contains(point) && !rect.insetBy(dx: edge, dy: 0).contains(point) { return nil }
        }
        return super.hitTest(point)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor, let input = currentEditor() as? NSTextView, !input.hasMarkedText() else { return }
        editor.update(input.string)
        if input.string != editor.text {
            let cursor = min(input.selectedRange().location, editor.text.utf16.count)
            input.string = editor.text
            input.setSelectedRange(NSRange(location: cursor, length: 0))
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let editor, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(insertTab(_:)): editor.advance(1)
        case #selector(insertBacktab(_:)): editor.advance(-1)
        case #selector(insertNewline(_:)): editor.finish(confirmRecovered: true)
        case #selector(cancelOperation(_:)): editor.finish(cancel: true)
        default: return false
        }
        return true
    }
}
