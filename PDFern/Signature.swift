import CoreText
import PDFKit

// Ink points use a unit square with the origin at the top left.
struct SignatureArt: Identifiable, Codable, Equatable {
    var id = UUID()
    let signer: String
    let strokes: [[CGPoint]]
    var thickness: CGFloat = 0.035

    static func typed(_ name: String) throws -> Self {
        let font = CTFontCreateWithName("SnellRoundhand" as CFString, 78, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [.font: font]))
        return try raster(name) { context, box in
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard !bounds.isEmpty else { return }
            context.translateBy(x: box.midX, y: box.midY)
            let scale = min((box.width - 16) / bounds.width, (box.height - 16) / bounds.height)
            context.scaleBy(x: scale, y: scale)
            context.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
            context.setFillColor(gray: 0, alpha: 1)
            CTLineDraw(line, context)
        }
    }

    static func imported(_ url: URL, signer: String) throws -> Self {
        let access = FileAccess(url)
        defer { withExtendedLifetime(access) {} }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1200,
                ] as CFDictionary)
        else { throw CopyError.incompatible }
        return try raster(signer) { context, box in
            let scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
            let w = CGFloat(image.width) * scale
            let h = CGFloat(image.height) * scale
            context.draw(image, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
        }
    }

    // Convert dark strokes to ink, dropping the background and all source image metadata.
    private static func raster(_ signer: String, draw: (CGContext, CGRect) -> Void) throws -> Self {
        let w = 480
        let h = 120
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw CopyError.invalidMark }
        let box = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(box)
        draw(ctx, box)
        guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw CopyError.invalidMark }
        var strokes: [[CGPoint]] = []
        var ink = 0
        for y in 0..<h {
            var x = 0
            while x < w {
                guard bytes[y * w + x] < 175 else {
                    x += 1
                    continue
                }
                let start = x
                while x < w && bytes[y * w + x] < 175 { x += 1 }
                ink += x - start
                let row = (CGFloat(y) + 0.5) / CGFloat(h)
                strokes.append([
                    CGPoint(x: CGFloat(start) / CGFloat(w), y: row),
                    CGPoint(x: CGFloat(x) / CGFloat(w), y: row),
                ])
            }
        }
        guard ink >= 8, ink < w * h / 2, strokes.count < 4000 else { throw CopyError.invalidMark }
        return SignatureArt(signer: signer, strokes: strokes, thickness: 1.2 / CGFloat(h))
    }

    var valid: Bool {
        !signer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && strokes.contains { path in path.dropFirst().contains(where: { $0 != path.first }) }
            && strokes.joined().allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
    }
}

struct VisualSignature: Identifiable, Codable, Equatable {
    var id = UUID()
    let art: SignatureArt
    var page: Int
    var bounds: CGRect
    var date: String?

    var placementBounds: CGRect { date == nil ? bounds : bounds.union(dateBounds) }
    var dateBounds: CGRect { CGRect(x: bounds.maxX + 8, y: bounds.minY, width: 94, height: 20) }

    func annotations() -> [PDFAnnotation] {
        let ink = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        ink.userName = "PDFern"
        ink.color = .black
        let border = PDFBorder()
        border.lineWidth = max(0.25, art.thickness * bounds.height)
        ink.border = border
        var paths: [NSBezierPath] = []
        for stroke in art.strokes where stroke.count > 1 {
            let path = NSBezierPath()
            for (i, p) in stroke.enumerated() {
                let position = CGPoint(x: p.x * bounds.width, y: (1 - p.y) * bounds.height)
                if i == 0 { path.move(to: position) } else { path.line(to: position) }
            }
            paths.append(path)
        }
        // Setting the complete ink list avoids rebuilding the appearance for every stroke.
        if !ink.setValue(paths, forAnnotationKey: .inklist) {
            for path in paths { ink.add(path) }
        }
        if let date {
            let label = OverlayText(page: page, bounds: dateBounds, text: date)
            return [ink, Form.overlay(label)]
        }
        return [ink]
    }

    func validate(in pdf: PDFDocument) throws {
        guard art.valid, page >= 0, page < pdf.pageCount, let p = pdf.page(at: page),
            bounds.width >= 48, bounds.height >= 12, p.bounds(for: .cropBox).contains(bounds),
            date == nil
                || (p.bounds(for: .cropBox).contains(dateBounds)
                    && Form.fits(date ?? "", in: dateBounds, font: NSFont(name: "Helvetica", size: 12)))
        else { throw CopyError.invalidMark }
    }
}
