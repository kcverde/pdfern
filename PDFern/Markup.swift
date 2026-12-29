import PDFKit

struct PageMark: Codable, Equatable, Identifiable {
    enum Tool: String, Codable, CaseIterable {
        case select = "Select"
        case highlight = "Highlight"
        case underline = "Underline"
        case strike = "Strikeout"
        case note = "Note"
        case text = "Text"
        case line = "Line"
        case arrow = "Arrow"
        case box = "Rectangle"
        case oval = "Oval"
        case pen = "Pen"
        // Keep the original raw value in existing drafts.
        var title: String { self == .strike ? "Strikethrough" : rawValue }
        var usesSelection: Bool { [.highlight, .underline, .strike].contains(self) }
        var needsText: Bool { self == .text || self == .note }
    }
    enum Ink: String, Codable, CaseIterable {
        case yellow, red, blue, green, black
        var color: NSColor {
            switch self {
            case .yellow: return .yellow
            case .red: return .red
            case .blue: return .blue
            case .green: return NSColor(srgbRed: 0.05, green: 0.52, blue: 0.24, alpha: 1)
            case .black: return .black
            }
        }
    }
    var id = UUID()
    let page: Int
    let tool: Tool
    var bounds: CGRect
    var ink: Ink
    var text = ""
    var points: [CGPoint] = []
    var width: CGFloat = 2

    func annotation() -> PDFAnnotation {
        let type: PDFAnnotationSubtype
        switch tool {
        case .highlight: type = .highlight
        case .underline: type = .underline
        case .strike: type = .strikeOut
        case .box: type = .square
        case .oval: type = .circle
        case .arrow, .line, .pen: type = .ink
        case .text, .note:
            let label = Form.overlay(OverlayText(page: page, bounds: bounds, text: text))
            label.fontColor = tool == .note ? .black : ink.color
            if tool == .note { label.color = ink.color.withAlphaComponent(0.35) }
            let color =
                label.fontColor?.usingColorSpace(.deviceRGB) ?? NSColor.black.usingColorSpace(.deviceRGB)!
            let appearance = String(
                format: " /Helvetica 12 Tf %.4f %.4f %.4f rg", locale: Locale(identifier: "en_US_POSIX"),
                color.redComponent, color.greenComponent, color.blueComponent)
            label.setValue(appearance, forAnnotationKey: .defaultAppearance)
            return label
        case .select: preconditionFailure("Selection is not a mark")
        }
        let mark = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        mark.userName = "PDFern"
        mark.color = ink.color
        if tool.usesSelection {
            mark.quadrilateralPoints = [
                CGPoint(x: 0, y: bounds.height), CGPoint(x: bounds.width, y: bounds.height),
                CGPoint.zero, CGPoint(x: bounds.width, y: 0),
            ].map { NSValue(point: $0) }
        } else {
            let border = PDFBorder()
            border.lineWidth = width
            mark.border = border
        }
        if type == .ink, let first = points.first {
            func point(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
            }
            let path = NSBezierPath()
            path.move(to: point(first))
            for p in points.dropFirst() { path.line(to: point(p)) }
            mark.add(path)
            if tool == .arrow, let last = points.last {
                let a = point(first)
                let b = point(last)
                let angle = atan2(b.y - a.y, b.x - a.x)
                let head = NSBezierPath()
                for (i, d) in [-0.5, 0.5].enumerated() {
                    let p = CGPoint(x: b.x - 9 * cos(angle + d), y: b.y - 9 * sin(angle + d))
                    if i == 0 {
                        head.move(to: p)
                        head.line(to: b)
                    } else {
                        head.line(to: p)
                    }
                }
                mark.add(head)
            }
        }
        return mark
    }

    static func drawn(page: Int, tool: Tool, ink: Ink, points: [CGPoint], crop: CGRect, width: CGFloat) -> Self?
    {
        guard let a = points.first, let b = points.last else { return nil }
        let path = tool == .pen ? points : [a, b]
        let extent = path.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        guard max(extent.width, extent.height) >= 3 else { return nil }
        let padding: CGFloat = tool == .arrow ? 10 : (tool == .line || tool == .pen ? width : 0)
        let rect = extent.insetBy(dx: -padding, dy: -padding).intersection(crop)
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        return Self(
            page: page, tool: tool, bounds: rect, ink: ink,
            points: path.map {
                CGPoint(x: ($0.x - rect.minX) / rect.width, y: ($0.y - rect.minY) / rect.height)
            }, width: width)
    }
}
