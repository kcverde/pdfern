import AppKit
import CoreText
import PDFKit

@main
struct RecognitionProbe {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let mixed = folder.appendingPathComponent("Mixed.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(mixed as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        func draw(_ string: String, _ y: CGFloat, in context: CGContext) {
            let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: string, attributes: [.font: font]))
            context.textPosition = CGPoint(x: 30, y: y)
            CTLineDraw(line, context)
        }
        draw("Embedded heading", 684, in: context)
        let bitmap = CGContext(
            data: nil, width: 1536, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.scaleBy(x: 3, y: 3)
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 512, height: 200))
        bitmap.setFillColor(gray: 0, alpha: 1)
        draw("Annual visitor pass", 130, in: bitmap)
        draw("Dirección de correo", 55, in: bitmap)
        context.draw(bitmap.makeImage()!, in: CGRect(x: 20, y: 395, width: 512, height: 200))
        context.endPDFPage()
        context.closePDF()
        let rotated = folder.appendingPathComponent("Rotated.pdf")
        let raw = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 850, height: 660)
        let sideways = CGContext(consumer: CGDataConsumer(data: raw)!, mediaBox: &media, nil)!
        sideways.beginPDFPage(nil)
        sideways.translateBy(x: 812, y: 24)
        sideways.rotate(by: .pi / 2)
        sideways.drawPDFPage(CGPDFDocument(mixed as CFURL)!.page(at: 1)!)
        sideways.endPDFPage()
        sideways.closePDF()
        let turned = PDFDocument(data: raw as Data)!
        turned.page(at: 0)!.rotation = 90
        turned.page(at: 0)!.setBounds(CGRect(x: 20, y: 24, width: 792, height: 612), for: .cropBox)
        precondition(turned.write(to: rotated))
        for url in [
            mixed, rotated, URL(fileURLWithPath: "Reference/Northbank-Scan.pdf"),
            URL(fileURLWithPath: "Reference/Northbank-Form.pdf"),
        ] {
            let name = url.deletingPathExtension().lastPathComponent
            let worker = ScanWorker()
            let source = try Data(contentsOf: url)
            let digest = try await worker.open(url: url, frozen: source, expected: nil)
            let page = try await worker.scan(0, language: .automatic)
            print(name, page.fields.count, page.lines.map(\.text))
            fflush(stdout)
            if name == "Northbank-Form" {
                precondition(page.fields.isEmpty)
                continue
            }
            let job = SearchablePDF(source: source, digest: digest, pages: [0: page], draft: nil)
            let output = folder.appendingPathComponent(name + "-searchable.pdf")
            try PDFDestinationWriter.write(to: output, original: url, render: job.render)
            let after = try Data(contentsOf: url)
            precondition(source == after)
            if name == "Northbank-Scan" { precondition(page.fields.count == 8) }
        }
    }
}
