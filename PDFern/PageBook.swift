import PDFKit
import UniformTypeIdentifiers

enum BookError: LocalizedError {
    case empty, selection, password, signed, review, source, image, failed
    var errorDescription: String? {
        switch self {
        case .empty: "Keep at least one page in the document."
        case .selection: "Enter page numbers or ranges within this document, such as 1, 3-5."
        case .password: "Choose matching passwords of 8–100 printable ASCII characters."
        case .signed: "Remove applied signatures before rearranging pages. You can sign the resulting copy."
        case .review: "Resolve pending answers and signature changes before rearranging pages."
        case .source: "Only unencrypted, editable PDFs without certificate signatures can be assembled."
        case .image: "This image couldn’t be converted, or the requested output is too large."
        case .failed: "The output could not be verified. No file was replaced."
        }
    }
}

enum Quality: String, CaseIterable {
    case original = "Original"
    case balanced = "Balanced"
    case smaller = "Smaller"
    var level: Int { self == .original ? 0 : self == .balanced ? 1 : 2 }
}

struct BookPage: Identifiable, Equatable {
    var id = UUID()
    let source: Int
    let index: Int
    let name: String
    let size: CGSize
    var exportSuffix = ""
    var rotation = 0
    var inset = 0
    var bookmark = ""
    var renamed = false
    var recipe: [NSNumber] { [source, index, rotation, inset].map { NSNumber(value: $0) } }
}

struct PageBook {
    struct Arrangement: Equatable {
        var documents: [[BookPage]] = [[], []]
    }
    private(set) var sources: [Data] = []
    private(set) var arrangement = Arrangement()
    private var undo: [Arrangement] = []
    private var redo: [Arrangement] = []
    private var renaming: UUID?
    mutating func rename(_ id: UUID, to title: String) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        var next = arrangement
        next.documents[side][index].bookmark = title
        next.documents[side][index].renamed = true
        if renaming == id {
            arrangement = next
        } else {
            commit(next)
            renaming = id
        }
    }
    var canUndo: Bool { !undo.isEmpty }
    var canRedo: Bool { !redo.isEmpty }
    var side = 0
    var pages: [BookPage] { arrangement.documents[side] }
    var other: [BookPage] { arrangement.documents[1 - side] }

    mutating func change(_ edit: (inout [BookPage]) -> Void) throws {
        var next = arrangement
        edit(&next.documents[side])
        guard !next.documents[side].isEmpty else { throw BookError.empty }
        commit(next)
    }
    private mutating func commit(_ next: Arrangement) {
        guard next != arrangement else { return }
        renaming = nil
        if arrangement.documents.contains(where: { !$0.isEmpty }) { undo.append(arrangement) }
        redo.removeAll()
        arrangement = next
    }
    mutating func step(back: Bool) {
        renaming = nil
        if back, let last = undo.popLast() {
            redo.append(arrangement)
            arrangement = last
        } else if !back, let next = redo.popLast() {
            undo.append(arrangement)
            arrangement = next
        }
        if pages.isEmpty { side = 1 - side }
    }

    func exportSuffix(for indices: IndexSet) -> String {
        for i in indices where pages.indices.contains(i) && !pages[i].exportSuffix.isEmpty {
            return pages[i].exportSuffix
        }
        return ""
    }

    mutating func append(_ data: Data, name: String, exportSuffix: String = "") throws {
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else { throw BookError.source }
        do { try Form.supported(pdf, allowRotation: true) } catch { throw BookError.source }
        var labels = [Int: [String]]()
        func collect(_ outline: PDFOutline, depth: Int) {
            guard depth < 32 else { return }
            if let page = (outline.destination ?? (outline.action as? PDFActionGoTo)?.destination)?.page,
                let label = outline.label
            {
                labels[pdf.index(for: page), default: []].append(label)
            }
            for i in 0..<outline.numberOfChildren {
                if let child = outline.child(at: i) { collect(child, depth: depth + 1) }
            }
        }
        if let root = pdf.outlineRoot { collect(root, depth: 0) }
        let items = try (0..<pdf.pageCount).map { i in
            try Task.checkCancellation()
            guard let page = pdf.page(at: i) else { throw BookError.source }
            let size = page.bounds(for: .cropBox).size
            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0 else {
                throw BookError.source
            }
            return BookPage(
                source: sources.count, index: i, name: name, size: size, exportSuffix: exportSuffix,
                bookmark: labels[i]?.joined(separator: " · ") ?? "")
        }
        sources.append(data)
        try change { $0.append(contentsOf: items) }
    }

    mutating func insertBlank(after index: Int) throws {
        let pdf = PDFDocument()
        let page = PDFPage()
        let size = pages.indices.contains(index) ? pages[index].size : CGSize(width: 612, height: 792)
        page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
        pdf.insert(page, at: 0)
        guard let data = pdf.dataRepresentation() else { throw BookError.failed }
        let blank = BookPage(source: sources.count, index: 0, name: "Blank", size: size)
        sources.append(data)
        try change { $0.insert(blank, at: min($0.count, max(0, index + 1))) }
    }

    mutating func transfer(_ indices: IndexSet, move: Bool) throws {
        guard !indices.isEmpty, indices.allSatisfy(pages.indices.contains) else { throw BookError.selection }
        if move && indices.count == pages.count { throw BookError.empty }
        var next = arrangement
        for index in indices {
            var page = pages[index]
            if !move { page.id = UUID() }
            next.documents[1 - side].append(page)
        }
        if move { for index in indices.reversed() { next.documents[side].remove(at: index) } }
        commit(next)
    }

    static func range(_ input: String, count: Int) throws -> IndexSet {
        var indices = IndexSet()
        for part in input.components(separatedBy: ",") {
            let ends = part.components(separatedBy: "-").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard (1...2).contains(ends.count), let first = ends[0], let last = ends[ends.count - 1],
                first >= 1, last >= first, last <= count
            else { throw BookError.selection }
            indices.insert(integersIn: (first - 1)..<last)
        }
        return indices
    }

    static func validPassword(_ value: String) -> Bool {
        (8...100).contains(value.utf8.count) && value.utf8.allSatisfy { (32...126).contains($0) }
            && !value.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func render(indices: IndexSet, quality: Quality, password: String) throws -> Data {
        guard !indices.isEmpty, indices.allSatisfy(pages.indices.contains) else { throw BookError.selection }
        let order = indices.map { pages[$0] }
        let original =
            order.allSatisfy { $0.source == 0 && $0.rotation == 0 && $0.inset == 0 && !$0.renamed }
            && order.map(\.index) == Array(0..<order.count)
            && PDFDocument(data: sources[0])?.pageCount == order.count
        let base: Data
        if original {
            base = sources[0]
        } else {
            guard let assembled = PFAssemble(sources, order.map(\.recipe), order.map(\.bookmark)) else {
                throw BookError.failed
            }
            base = assembled
        }
        let (output, check) = try Self.prepare(base, count: order.count, quality: quality, password: password)
        var originals: [Int: PDFDocument] = [:]
        for (i, item) in order.enumerated() {
            try Task.checkCancellation()
            if originals[item.source] == nil {
                originals[item.source] = PDFDocument(data: sources[item.source])
            }
            guard let source = originals[item.source]?.page(at: item.index), let page = check.page(at: i),
                (page.rotation + 360) % 360 == (source.rotation + item.rotation + 360) % 360
            else { throw BookError.failed }
            let expected = source.bounds(for: .cropBox).insetBy(
                dx: CGFloat(item.inset), dy: CGFloat(item.inset))
            let actual = page.bounds(for: .cropBox)
            guard abs(expected.minX - actual.minX) < 0.01, abs(expected.minY - actual.minY) < 0.01,
                abs(expected.width - actual.width) < 0.01, abs(expected.height - actual.height) < 0.01
            else { throw BookError.failed }
            try Self.verifyAnnotations(source, page)
        }
        return output
    }

    static func prepare(_ base: Data, count: Int, quality: Quality, password: String) throws
        -> (Data, PDFDocument)
    {
        guard password.isEmpty || validPassword(password) else { throw BookError.password }
        var output = base
        if quality != .original || !password.isEmpty {
            guard let result = PFPrepare(base, quality.level, password) else { throw BookError.failed }
            if result.count < base.count || !password.isEmpty { output = result }
        }
        guard let check = PDFDocument(data: output) else { throw BookError.failed }
        if !password.isEmpty {
            guard check.isEncrypted, check.isLocked, check.unlock(withPassword: password) else {
                throw BookError.failed
            }
        }
        guard check.isEncrypted == !password.isEmpty, !check.isLocked, check.pageCount == count else {
            throw BookError.failed
        }
        return (output, check)
    }

    static func verifyAnnotations(_ source: PDFPage, _ page: PDFPage) throws {
        guard page.annotations.count == source.annotations.count else { throw BookError.failed }
        for (from, to) in zip(source.annotations, page.annotations) {
            guard from.type == to.type, !from.hasAppearanceStream || to.hasAppearanceStream else {
                throw BookError.failed
            }
            if from.type == "Widget" {
                guard from.widgetFieldType == to.widgetFieldType,
                    from.widgetStringValue == to.widgetStringValue,
                    from.widgetFieldType != .button || from.buttonWidgetState == to.buttonWidgetState
                else { throw BookError.failed }
            }
        }
    }

    static func imagePDF(_ url: URL) throws -> Data {
        let access = FileAccess(url)
        defer { withExtendedLifetime(access) {} }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 8192,
                ] as CFDictionary)
        else { throw BookError.image }
        let bytes = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        guard let consumer = CGDataConsumer(data: bytes),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw BookError.image }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return bytes as Data
    }

    static func raster(_ pdf: Data, page: Int, dpi: Int, jpeg: Double?) throws -> Data {
        guard let document = PDFDocument(data: pdf) else { throw BookError.image }
        return try raster(document, page: page, dpi: dpi, jpeg: jpeg)
    }

    static func raster(_ pdf: PDFDocument, page: Int, dpi: Int, jpeg: Double?) throws -> Data {
        guard let ref = pdf.documentRef?.page(at: page + 1), let display = pdf.page(at: page) else {
            throw BookError.image
        }
        let size = ref.getBoxRect(.cropBox).size
        let box = CGRect(
            origin: .zero,
            size: ref.rotationAngle % 180 == 0 ? size : CGSize(width: size.height, height: size.width))
        let scale = CGFloat(dpi) / 72
        guard box.width > 0, box.height > 0, box.width * scale < 20000, box.height * scale < 20000,
            box.width * box.height * scale * scale < 48_000_000,
            let context = CGContext(
                data: nil, width: Int(ceil(box.width * scale)), height: Int(ceil(box.height * scale)),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw BookError.image }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        display.draw(with: .cropBox, to: context)
        let bytes = NSMutableData()
        let type = jpeg == nil ? UTType.png : UTType.jpeg
        guard let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil)
        else { throw BookError.image }
        CGImageDestinationAddImage(
            destination, image,
            [
                kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
                kCGImageDestinationLossyCompressionQuality: jpeg ?? 1,
            ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw BookError.image }
        return bytes as Data
    }
}
