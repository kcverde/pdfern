import Foundation
import PDFKit
import Vision

// Run from the repository root with a fresh output directory.
guard CommandLine.arguments.count == 2 else {
  print("Usage: NorthbankProbe OUTPUT_DIRECTORY")
  exit(1)
}
let sample = [
  "fullName": "Maya Chen", "dateOfBirth": "03/18/1991", "email": "maya@example.org",
  "phone": "(503) 555-0142", "street": "42 Cedar Lane", "city": "Portland", "stateZip": "OR 97205",
  "plate": "ABC 123",
]
let input = URL(fileURLWithPath: "Reference/Northbank-Form.pdf")
let original = try Data(contentsOf: input)
let form = PDFDocument(url: input)!
let widgets = form.page(at: 0)!.annotations
precondition(widgets.count == 8)
for w in widgets { w.widgetStringValue = sample[w.fieldName!]! }
let copy = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("filled.pdf")
precondition(!FileManager.default.fileExists(atPath: copy.path), "Use a fresh output directory")
precondition(form.write(to: copy))
let reopened = PDFDocument(url: copy)!
let values = Dictionary(
  uniqueKeysWithValues: reopened.page(at: 0)!.annotations.map {
    ($0.fieldName!, $0.widgetStringValue!)
  })
let source = try Data(contentsOf: input)
precondition(source == original && values == sample)
print("8 PDFKit widget values round-tripped. Source unchanged.")
let scan = PDFDocument(url: URL(fileURLWithPath: "Reference/Northbank-Scan.pdf"))!
let image = scan.page(at: 0)!.thumbnail(of: CGSize(width: 1224, height: 1584), for: .mediaBox)
  .cgImage(forProposedRect: nil, context: nil, hints: nil)!
let ocr = VNRecognizeTextRequest()
ocr.recognitionLevel = .accurate
ocr.automaticallyDetectsLanguage = true
try VNImageRequestHandler(cgImage: image, options: [:]).perform([ocr])
print(ocr.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])
