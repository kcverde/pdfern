import CryptoKit
import PDFKit

@main
struct ToolsProbe {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = URL(fileURLWithPath: "Reference/Northbank-Form.pdf")
        let bytes = try Data(contentsOf: source)
        let scan = try Data(contentsOf: URL(fileURLWithPath: "Reference/Northbank-Scan.pdf"))
        var book = PageBook()
        try book.append(scan, name: "Scan")
        let small = try book.render(indices: IndexSet(integer: 0), quality: .smaller, password: "")
        precondition(small.count < scan.count)
        print("Scan size", scan.count, "compressed", small.count)
        try small.write(to: folder.appendingPathComponent("small.pdf"))
        let png = try PageBook.raster(small, page: 0, dpi: 120, jpeg: nil)
        let pngURL = folder.appendingPathComponent("page.png")
        try png.write(to: pngURL)
        var pictures = PageBook()
        let imported = try PageBook.imagePDF(pngURL)
        try pictures.append(imported, name: "first")
        try pictures.append(imported, name: "second")
        let converted = try pictures.render(indices: IndexSet(0..<2), quality: .original, password: "")
        try converted.write(to: folder.appendingPathComponent("images.pdf"))
        var draft = Draft(stamp: try SourceStamp(source), source: bytes)
        draft.answers.fields["fullName"] = "Maya Chen"
        draft.answers.marks = [
            PageMark(page: 0, tool: .box, bounds: CGRect(x: 35, y: 410, width: 315, height: 60), ink: .red),
            PageMark(
                page: 0, tool: .note, bounds: CGRect(x: 60, y: 95, width: 180, height: 22), ink: .yellow,
                text: "Review 4057"),
            PageMark(
                page: 0, tool: .highlight, bounds: CGRect(x: 40, y: 545, width: 190, height: 32), ink: .yellow),
        ]
        for kind in ExportKind.allCases {
            let marked = try ExportJob(source: bytes, draft: draft, kind: kind).render()
            try marked.write(to: folder.appendingPathComponent("markup-\(kind).pdf"))
            if kind == .editable { try book.append(marked, name: "Form") }
        }
        try book.change { pages in
            var page = pages[1]
            page.id = UUID()
            page.rotation = 90
            page.inset = 10
            pages.append(page)
        }
        let final = try book.render(indices: IndexSet(0..<3), quality: .balanced, password: "Synthetic-123")
        try final.write(to: folder.appendingPathComponent("protected.pdf"))
        let after = try Data(contentsOf: source)
        precondition(bytes == after)
    }
}
