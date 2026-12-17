import AppKit
import CoreText
import PDFKit
import Vision

// Synthetic fixtures only. Run in an empty scratch directory.
let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
for name in ["source.pdf", "scan.pdf", "burn.pdf", "clean.pdf", "explicit.pdf", "search.pdf"] {
  guard !FileManager.default.fileExists(atPath: file(name).path) else {
    print("Use an empty output folder. Refusing to overwrite \(name).")
    exit(1)
  }
}
let pageRect = CGRect(x: 0, y: 0, width: 660, height: 170)
let mask = CGRect(x: 25, y: 14, width: 595, height: 66)

func drawSample() {
  let a: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black,
  ]
  NSColor.white.setFill()
  NSBezierPath(rect: pageRect).fill()
  ("Northbank Park • Annual pass" as NSString).draw(at: NSPoint(x: 38, y: 103), withAttributes: a)
  ("Reference FERN4827" as NSString).draw(at: NSPoint(x: 38, y: 30), withAttributes: a)
}
var box = pageRect
let ctx = CGContext(file("source.pdf") as CFURL, mediaBox: &box, nil)!
ctx.beginPDFPage(nil)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
drawSample()
NSGraphicsContext.restoreGraphicsState()
ctx.endPDFPage()
ctx.closePDF()
let original = PDFDocument(url: file("source.pdf"))!
let p = original.page(at: 0)!
let cover = PDFAnnotation(bounds: mask, forType: .square, withProperties: nil)
cover.color = .black
cover.interiorColor = .black
p.addAnnotation(cover)
precondition(original.write(to: file("burn.pdf"), withOptions: [.burnInAnnotationsOption: true]))
let image = NSImage(size: pageRect.size, flipped: false) { _ in
  drawSample()
  return true
}
let scan = PDFDocument()
scan.insert(PDFPage(image: image)!, at: 0)
precondition(scan.write(to: file("scan.pdf")))
let opened = PDFDocument(url: file("scan.pdf"))!
let page = opened.page(at: 0)!
let pix = page.thumbnail(of: CGSize(width: 1320, height: 340), for: .mediaBox).cgImage(
  forProposedRect: nil, context: nil, hints: nil)!
let ocr = VNRecognizeTextRequest()
ocr.recognitionLevel = .accurate
ocr.automaticallyDetectsLanguage = true
try VNImageRequestHandler(cgImage: pix, options: [:]).perform([ocr])
print("Vision:", ocr.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])
print(
  "PDFKit OCR write:",
  scan.write(to: file("search.pdf"), withOptions: [.saveTextFromOCROption: true]))

// Compare an explicit text layer with PDFKit's automatic write option.
// This proof uses a single horizontal line per observation and zero rotation.
func rebuilt(_ name: String, _ bitmap: CGImage, _ lines: [VNRecognizedTextObservation]) {
  let output = CGContext(file(name) as CFURL, mediaBox: &box, nil)!
  output.beginPDFPage(nil)
  output.draw(bitmap, in: pageRect)
  output.setTextDrawingMode(.invisible)
  for result in lines {
    guard let value = result.topCandidates(1).first?.string else { continue }
    let b = VNImageRectForNormalizedRect(result.boundingBox, 660, 170)
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: value, attributes: [.font: NSFont(name: "Helvetica", size: 28)!]))
    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    output.textMatrix = CGAffineTransform(scaleX: b.width / max(width, 1), y: 1)
    output.textPosition = b.origin
    CTLineDraw(line, output)
  }
  output.endPDFPage()
  output.closePDF()
}
rebuilt("explicit.pdf", pix, ocr.results ?? [])
let surface = CGContext(
  data: nil, width: 1320, height: 340, bitsPerComponent: 8, bytesPerRow: 0,
  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
surface.scaleBy(x: 2, y: 2)
surface.draw(pix, in: pageRect)
surface.setFillColor(CGColor(gray: 0, alpha: 1))
surface.fill(mask)
rebuilt("clean.pdf", surface.makeImage()!, [])
