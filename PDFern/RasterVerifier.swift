import Accelerate
import CryptoKit
import PDFKit
import zlib

// Accept exactly one representation of the approved rasters, including stream framing,
// offsets and EOF. A tolerant PDF parser alone could ignore extra objects or a second trailer.
enum RasterVerifier {
    private struct Cursor {
        let data: Data
        var position = 0

        mutating func expect(_ literal: String) throws {
            let end = position + literal.utf8.count
            guard end <= data.count, data[position..<end].elementsEqual(literal.utf8) else {
                throw CopyError.invalidOutput
            }
            position = end
        }

        mutating func image(_ p: RasterProof) throws -> Data {
            var end = position
            while end < data.count && (48...57).contains(data[end]) && end - position < 9 { end += 1 }
            guard let count = Int(String(decoding: data[position..<end], as: UTF8.self)),
                count > 0, count <= compressBound(UInt(p.width * p.height * 3))
            else { throw CopyError.invalidOutput }
            try expect("\(count) >>\nstream\n")
            guard position + count <= data.count else { throw CopyError.invalidOutput }
            let compressed = data[position..<position + count]
            position += count
            try expect("\nendstream\nendobj\n")
            var n = UInt(p.width * p.height * 3)
            var consumed = UInt(count)
            var decoded = Data(count: Int(n))
            let status = decoded.withUnsafeMutableBytes { dst in
                compressed.withUnsafeBytes { src in
                    uncompress2(
                        dst.bindMemory(to: UInt8.self).baseAddress, &n,
                        src.bindMemory(to: UInt8.self).baseAddress, &consumed)
                }
            }
            guard status == Z_OK, n == decoded.count, consumed == count,
                Data(SHA256.hash(data: decoded)) == p.digest
            else { throw CopyError.invalidOutput }
            // Also disallow covert extra bytes inside a valid deflate representation.
            var size = compressBound(n)
            var canonical = Data(count: Int(size))
            let result = canonical.withUnsafeMutableBytes { dst in
                decoded.withUnsafeBytes { src in
                    compress2(
                        dst.bindMemory(to: UInt8.self).baseAddress, &size,
                        src.bindMemory(to: UInt8.self).baseAddress, n, 1)
                }
            }
            guard result == Z_OK, canonical.prefix(Int(size)) == compressed else {
                throw CopyError.invalidOutput
            }
            return decoded
        }
    }

    static func check(_ copy: RedactedPDF) throws {
        let count = copy.proofs.count
        guard count > 0, !copy.regions.isEmpty,
            copy.regions.allSatisfy({ copy.proofs.indices.contains($0.page) }),
            let provider = CGDataProvider(data: copy.bytes as CFData), let doc = CGPDFDocument(provider),
            !doc.isEncrypted, doc.numberOfPages == count
        else { throw CopyError.invalidOutput }
        var input = Cursor(data: copy.bytes)
        try input.expect("%PDF-1.4\n")
        var offsets = [input.position]
        try input.expect("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
        offsets.append(input.position)
        try input.expect("2 0 obj\n<< /Type /Pages /Count \(count) /Kids [")
        for i in 1...count { try input.expect("\(3*i) 0 R" + (i == count ? "] >>\nendobj\n" : " ")) }
        for i in 1...count {
            try Task.checkCancellation()
            try autoreleasepool {
                let proof = copy.proofs[i - 1]
                guard let page = doc.page(at: i), page.rotationAngle == 0,
                    (1...4096).contains(proof.width), (1...4096).contains(proof.height)
                else { throw CopyError.invalidOutput }
                let media = page.getBoxRect(.mediaBox)
                let wide = proof.rotation == 90 || proof.rotation == 270
                guard media.origin == .zero, media == page.getBoxRect(.cropBox),
                    abs(media.width - (wide ? proof.crop.height : proof.crop.width)) < 0.001,
                    abs(media.height - (wide ? proof.crop.width : proof.crop.height)) < 0.001
                else { throw CopyError.invalidOutput }
                let x = String(format: "%.3f", Double(proof.across) / 1000)
                let y = String(format: "%.3f", Double(proof.down) / 1000)
                offsets.append(input.position)
                try input.expect("\(3*i) 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(x) \(y)] ")
                try input.expect(
                    "/Resources << /XObject << /I \(3*i+2) 0 R >> >> /Contents \(3*i+1) 0 R >>\nendobj\n")
                offsets.append(input.position)
                let paint = "q \(x) 0 0 \(y) 0 0 cm /I Do Q\n"
                try input.expect(
                    "\(3*i+1) 0 obj\n<< /Length \(paint.count) >>\nstream\n\(paint)endstream\nendobj\n")
                offsets.append(input.position)
                try input.expect(
                    "\(3*i+2) 0 obj\n<< /Type /XObject /Subtype /Image /Width \(proof.width) /Height \(proof.height) "
                )
                try input.expect("/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ")
                let pixels = try input.image(proof)
                for region in copy.regions where region.page == i - 1 {
                    try verifyMask(region.bounds, proof, pixels)
                }
                try rerender(page, proof, pixels)
            }
        }
        let xref = input.position
        try input.expect("xref\n0 \(3*count+3)\n0000000000 65535 f \n")
        for offset in offsets { try input.expect(String(format: "%010d", offset) + " 00000 n \n") }
        try input.expect("trailer\n<< /Size \(3*count+3) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
        guard input.position == copy.bytes.count else { throw CopyError.invalidOutput }
    }

    // Independently derive top-left pixel coordinates without the writer's drawing transform.
    private static func verifyMask(_ rect: CGRect, _ p: RasterProof, _ pixels: Data) throws {
        let c = p.crop
        guard rect.size.width > 0, rect.size.height > 0, rect.intersects(c),
            c.insetBy(dx: -0.001, dy: -0.001).contains(rect)
        else { throw CopyError.invalidOutput }
        let r = rect.insetBy(dx: -2, dy: -2).intersection(c)
        let x = (r.minX - c.minX) / c.width
        let y = (r.minY - c.minY) / c.height
        let w = r.width / c.width
        let h = r.height / c.height
        let box: CGRect
        switch p.rotation {
        case 0: box = CGRect(x: x, y: 1 - y - h, width: w, height: h)
        case 90: box = CGRect(x: y, y: x, width: h, height: w)
        case 180: box = CGRect(x: 1 - x - w, y: y, width: w, height: h)
        case 270: box = CGRect(x: 1 - y - h, y: 1 - x - w, width: h, height: w)
        default: throw CopyError.invalidOutput
        }
        let area = box.applying(CGAffineTransform(scaleX: CGFloat(p.width), y: CGFloat(p.height))).integral
            .intersection(CGRect(x: 0, y: 0, width: p.width, height: p.height))
        guard !area.isEmpty else { throw CopyError.invalidOutput }
        let zero = Data(count: Int(area.width) * 3)
        for row in Int(area.minY)..<Int(area.maxY) {
            let start = (p.width * row + Int(area.minX)) * 3
            guard pixels[start..<start + zero.count] == zero else { throw CopyError.invalidOutput }
        }
    }

    private static func rerender(_ page: CGPDFPage, _ p: RasterProof, _ pixels: Data) throws {
        let w = p.width
        let h = p.height
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { throw CopyError.invalidOutput }
        let media = page.getBoxRect(.mediaBox)
        ctx.scaleBy(x: CGFloat(w) / media.width, y: CGFloat(h) / media.height)
        ctx.interpolationQuality = .none
        ctx.drawPDFPage(page)
        ctx.flush()
        var rgb = Data(count: w * h * 3)
        try rgb.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            var src = vImage_Buffer(data: ctx.data, height: UInt(h), width: UInt(w), rowBytes: w * 4)
            var dst = vImage_Buffer(data: out.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w * 3)
            guard vImageConvert_ARGB8888toRGB888(&src, &dst, 0) == kvImageNoError else {
                throw CopyError.invalidOutput
            }
        }
        guard rgb == pixels else { throw CopyError.invalidOutput }
    }
}
