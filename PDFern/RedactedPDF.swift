import Accelerate
import CryptoKit
import PDFKit
import zlib

// A page's proof is kept in memory only. Dimensions in thousandths of a point.
struct RasterProof {
    let width, height, across, down: Int
    let crop: CGRect
    let rotation: Int
    let digest: Data
}

struct RedactionApproval {
    private var copyID: UUID?
    private(set) var pages = Set<Int>()

    mutating func set(_ checked: Bool, page: Int, for copy: RedactedPDF) {
        guard copy.proofs.indices.contains(page) else { return }
        if copyID != copy.id {
            pages.removeAll()
            copyID = copy.id
        }
        if checked { pages.insert(page) } else { pages.remove(page) }
    }

    func covers(_ copy: RedactedPDF) -> Bool {
        copy.id == copyID && !pages.isEmpty && pages == Set(copy.proofs.indices)
    }
}

struct RedactedPDF: Identifiable {
    let id = UUID()
    let bytes: Data
    let proofs: [RasterProof]
    let regions: [RedactionRegion]
    let version: UUID

    static func build(source: Data, draft: Draft, version: UUID) throws -> Self {
        guard let regions = draft.answers.redactions, !regions.isEmpty,
            draft.digest == Data(SHA256.hash(data: source)),
            let pdf = PDFDocument(data: source), pdf.pageCount > 0, pdf.pageCount <= 2000,
            pdf.allowsCopying, pdf.allowsPrinting,
            regions.allSatisfy({ (0..<pdf.pageCount).contains($0.page) }),
            draft.signatures?.isEmpty != false
        else { throw CopyError.invalidOutput }
        try Form.supported(pdf, allowRotation: true)
        try Form.apply(draft.answers, to: pdf)
        let grouped = Dictionary(grouping: regions, by: \.page)
        var writer = RasterWriter()
        writer.start(pdf.pageCount)
        var proofs = [RasterProof]()
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = pdf.page(at: index), let ref = page.pageRef else {
                    throw CopyError.incompatible
                }
                var unit: CGPDFReal = 1
                guard let dictionary = ref.dictionary else { throw CopyError.incompatible }
                var value: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(dictionary, "UserUnit", &value) {
                    guard CGPDFDictionaryGetNumber(dictionary, "UserUnit", &unit), unit == 1 else {
                        throw CopyError.incompatible
                    }
                }
                let crop = ref.getBoxRect(.cropBox).intersection(ref.getBoxRect(.mediaBox))
                let rotation = (Int(ref.rotationAngle) % 360 + 360) % 360
                guard rotation % 90 == 0, crop == page.bounds(for: .cropBox),
                    min(crop.width, crop.height) >= 1, max(crop.width, crop.height) <= 14400,
                    crop.minX.isFinite, crop.minY.isFinite
                else { throw CopyError.incompatible }
                let size = rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
                let scale = min(3, 4096 / max(size.width, size.height))
                let w = min(4096, Int(ceil(size.width * scale)))
                let h = min(4096, Int(ceil(size.height * scale)))
                guard
                    let surface = CGContext(
                        data: nil, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let pixels = surface.data
                else { throw CopyError.invalidOutput }
                let sx = CGFloat(w) / size.width
                let sy = CGFloat(h) / size.height
                surface.setFillColor(gray: 1, alpha: 1)
                surface.fill(CGRect(x: 0, y: 0, width: w, height: h))
                surface.scaleBy(x: sx, y: sy)
                page.draw(with: .cropBox, to: surface)
                surface.flush()

                // Overwrite backing memory after all page graphics and annotations have finished.
                // Bitmap scanlines start at the top. Do not retain unused bytes from RGBX.
                let upright = ref.getDrawingTransform(
                    .cropBox, rect: CGRect(origin: .zero, size: size),
                    rotate: 0, preserveAspectRatio: false)
                for region in grouped[index] ?? [] {
                    guard let clipped = region.clipped(to: crop) else {
                        throw CopyError.invalidOutput
                    }
                    let box = clipped.applying(upright).insetBy(dx: -2, dy: -2)
                    let left = max(0, Int(floor(box.minX * sx)) - 1)
                    let right = min(w, Int(ceil(box.maxX * sx)) + 1)
                    let top = max(0, h - Int(ceil(box.maxY * sy)) - 1)
                    let bottom = min(h, h - Int(floor(box.minY * sy)) + 1)
                    guard left < right, top < bottom else { throw CopyError.invalidOutput }
                    for row in top..<bottom { memset(pixels + (row * w + left) * 4, 0, (right - left) * 4) }
                }
                var rgb = Data(count: w * h * 3)
                try rgb.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                    var src = vImage_Buffer(data: pixels, height: UInt(h), width: UInt(w), rowBytes: w * 4)
                    var dst = vImage_Buffer(
                        data: out.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w * 3)
                    guard vImageConvert_RGBA8888toRGB888(&src, &dst, 0) == kvImageNoError else {
                        throw CopyError.invalidOutput
                    }
                }
                let proof = RasterProof(
                    width: w, height: h, across: Int((size.width * 1000).rounded()),
                    down: Int((size.height * 1000).rounded()), crop: crop, rotation: rotation,
                    digest: Data(SHA256.hash(data: rgb)))
                try writer.page(proof, rgb)
                proofs.append(proof)
            }
        }
        let copy = RedactedPDF(bytes: writer.finish(), proofs: proofs, regions: regions, version: version)
        try RasterVerifier.check(copy)
        return copy
    }
}

// Fixed grammar. No PDF serialization, strings, or compressed data from the input.
private struct RasterWriter {
    var bytes = Data()
    var offsets = [Int]()
    mutating func put(_ text: String) { bytes.append(contentsOf: text.utf8) }
    mutating func object(_ text: String) {
        offsets.append(bytes.count)
        put("\(offsets.count) 0 obj\n\(text)")
    }
    mutating func start(_ count: Int) {
        put("%PDF-1.4\n")
        object("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
        let kids = (0..<count).map { "\($0*3+3) 0 R" }.joined(separator: " ")
        object("<< /Type /Pages /Count \(count) /Kids [\(kids)] >>\nendobj\n")
    }
    mutating func page(_ proof: RasterProof, _ rgb: Data) throws {
        func points(_ n: Int) -> String { "\(n/1000)." + String(format: "%03d", n % 1000) }
        let size = "\(points(proof.across)) \(points(proof.down))"
        let content = offsets.count + 2
        object(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(size)] /Resources << /XObject << /I \(content+1) 0 R >> >> /Contents \(content) 0 R >>\nendobj\n"
        )
        let commands = "q \(points(proof.across)) 0 0 \(points(proof.down)) 0 0 cm /I Do Q\n"
        object("<< /Length \(commands.utf8.count) >>\nstream\n\(commands)endstream\nendobj\n")
        var count = compressBound(UInt(rgb.count))
        var encoded = Data(count: Int(count))
        let status = encoded.withUnsafeMutableBytes { dest in
            rgb.withUnsafeBytes { src in
                compress2(
                    dest.bindMemory(to: Bytef.self).baseAddress, &count,
                    src.bindMemory(to: Bytef.self).baseAddress, UInt(src.count), Z_BEST_SPEED)
            }
        }
        guard status == Z_OK, bytes.count + Int(count) <= 256 * 1024 * 1024 else {
            throw CopyError.invalidOutput
        }
        object(
            "<< /Type /XObject /Subtype /Image /Width \(proof.width) /Height \(proof.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length \(count) >>\nstream\n"
        )
        bytes.append(encoded.prefix(Int(count)))
        put("\nendstream\nendobj\n")
    }
    mutating func finish() -> Data {
        let start = bytes.count
        put("xref\n0 \(offsets.count+1)\n0000000000 65535 f \n")
        for address in offsets { put(String(format: "%010d 00000 n \n", address)) }
        put("trailer\n<< /Size \(offsets.count+1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n")
        return bytes
    }
}
