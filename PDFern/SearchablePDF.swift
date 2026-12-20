import CoreText
import CryptoKit
import PDFKit

struct SearchablePDF {
    let source: Data
    let digest: Data
    let pages: [Int: ScanPage]
    let draft: Draft?

    private func exportLines(_ scan: ScanPage, overlays: [OverlayText]) -> [ScanLine] {
        guard !overlays.isEmpty else { return scan.lines }
        return scan.lines.filter { line in
            let rect = scan.pageRect(line.unit)
            return !overlays.contains { overlay in
                let overlap = rect.intersection(overlay.bounds)
                return !overlap.isEmpty && overlap.height > rect.height * 0.4 && overlap.width > 2
            }
        }
    }

    private func verifyText(_ source: PDFPage, on page: PDFPage) throws {
        // Check the final derivative too, including answers painted into the flat base.
        guard source.numberOfCharacters > 0 else { return }
        let crop = source.bounds(for: .cropBox)
        let lines = source.selection(for: crop)?.selectionsByLine() ?? []
        for line in lines {
            let expected = line.string?.filter { !$0.isWhitespace } ?? ""
            if expected.isEmpty { continue }
            let area = line.bounds(for: source).insetBy(dx: -1, dy: -1)
            let actual = page.selection(for: area)?.string?.filter { !$0.isWhitespace } ?? ""
            guard actual.contains(expected) else { throw CopyError.invalidOutput }
        }
    }

    func render() throws -> Data {
        guard Data(SHA256.hash(data: source)) == digest, let original = PDFDocument(data: source),
            !original.isEncrypted, original.allowsCopying, original.pageCount > 0,
            pages.count == original.pageCount
        else { throw CopyError.changed }
        // Render from an immutable snapshot. Never include transient field guides or highlights.
        let base: Data
        if let draft {
            base = try ExportJob(source: source, draft: draft, kind: .flat).render()
        } else if (0..<original.pageCount).contains(where: {
            original.page(at: $0)?.annotations.isEmpty == false
        }) {
            try Form.supported(original, allowRotation: true)
            guard
                let burned = original.dataRepresentation(options: [
                    PDFDocumentWriteOption.burnInAnnotationsOption: true
                ])
            else { throw CopyError.invalidOutput }
            base = burned
        } else {
            base = source
        }
        let overlays = Dictionary(grouping: draft?.answers.forOutput.overlays ?? [], by: \.page)
        let bytes = NSMutableData()
        guard let provider = CGDataProvider(data: base as CFData), let pdf = CGPDFDocument(provider),
            let consumer = CGDataConsumer(data: bytes),
            let output = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw CopyError.invalidOutput }
        for index in 0..<pdf.numberOfPages {
            try Task.checkCancellation()
            guard let page = pdf.page(at: index + 1), let scan = pages[index],
                page.rotationAngle == scan.rotation
            else { throw CopyError.invalidOutput }
            let box = CGRect(origin: .zero, size: scan.size)
            var media = page.getBoxRect(.mediaBox)
            var crop = page.getBoxRect(.cropBox)
            output.beginPDFPage(
                [
                    kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size),
                    kCGPDFContextCropBox as String: Data(bytes: &crop, count: MemoryLayout<CGRect>.size),
                ] as CFDictionary)
            output.drawPDFPage(page)
            output.saveGState()
            output.concatenate(
                page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: false).inverted())
            output.setTextDrawingMode(.invisible)
            for item in exportLines(scan, overlays: overlays[index] ?? []) {
                let rect = item.unit.applying(CGAffineTransform(scaleX: box.width, y: box.height))
                let font = CTFontCreateWithName("Helvetica" as CFString, max(1, rect.height), nil)
                let line = CTLineCreateWithAttributedString(
                    NSAttributedString(string: item.text, attributes: [.font: font]))
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
                guard width > 0, ascent + descent > 0 else { throw CopyError.invalidOutput }
                let sy = rect.height / (ascent + descent)
                output.saveGState()
                output.translateBy(x: rect.minX, y: rect.minY)
                output.scaleBy(x: rect.width / width, y: sy)
                output.textMatrix = .identity
                output.textPosition = CGPoint(x: 0, y: descent)
                CTLineDraw(line, output)
                output.restoreGState()
            }
            output.restoreGState()
            output.endPDFPage()
        }
        output.closePDF()
        var result = bytes as Data
        if pages.values.contains(where: { $0.rotation != 0 }) {
            guard let rotated = PDFDocument(data: result) else { throw CopyError.invalidOutput }
            for (index, scan) in pages { rotated.page(at: index)?.rotation = scan.rotation }
            guard let saved = rotated.dataRepresentation() else { throw CopyError.invalidOutput }
            result = try PDFKitOutput.completeFontLengths(saved)
        }
        guard let baseDocument = PDFDocument(data: base), let check = PDFDocument(data: result),
            check.pageCount == pages.count
        else {
            throw CopyError.invalidOutput
        }
        for (index, scan) in pages {
            guard let page = check.page(at: index), page.annotations.isEmpty,
                page.bounds(for: .mediaBox) == original.page(at: index)?.bounds(for: .mediaBox),
                page.bounds(for: .cropBox) == original.page(at: index)?.bounds(for: .cropBox),
                page.rotation == original.page(at: index)?.rotation
            else { throw CopyError.invalidOutput }
            guard let basePage = baseDocument.page(at: index) else { throw CopyError.invalidOutput }
            try verifyText(basePage, on: page)
            for item in exportLines(scan, overlays: overlays[index] ?? []) {
                let rect = scan.pageRect(item.unit)
                let text = page.selection(for: rect.insetBy(dx: -1, dy: -1))?.string ?? ""
                guard text.filter({ !$0.isWhitespace }).contains(item.text.filter { !$0.isWhitespace })
                else { throw CopyError.invalidOutput }
            }
        }
        return result
    }
}
