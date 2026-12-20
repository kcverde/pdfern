import CryptoKit
import PDFKit
import Vision

enum ScanLanguage: String, CaseIterable {
    case automatic = "Automatic"
    case english = "English"
    case spanish = "Español"
}

struct ScanLine: Equatable {
    let text: String
    let confidence: Float
    // Coordinates in the visible upright page, normalized from bottom left.
    let unit: CGRect

    struct Word: Equatable {
        let range: NSRange
        let box: CGRect
    }
    var words: [Word] = []

    func matches(_ query: String) -> [CGRect] {
        guard !query.isEmpty else { return [] }
        var result: [CGRect] = []
        var start = text.startIndex
        while start < text.endIndex,
            let range = text.range(
                of: query, options: [.caseInsensitive, .diacriticInsensitive],
                range: start..<text.endIndex), !range.isEmpty
        {
            let search = NSRange(range, in: text)
            let covered = words.filter { NSIntersectionRange($0.range, search).length > 0 }
            if !covered.isEmpty {
                result.append(covered.reduce(CGRect.null) { $0.union($1.box) })
                start = range.upperBound
                continue
            }
            let advance = unit.width / CGFloat(text.count)
            result.append(
                CGRect(
                    x: unit.minX + CGFloat(text.distance(from: text.startIndex, to: range.lowerBound))
                        * advance,
                    y: unit.minY, width: CGFloat(text[range].count) * advance, height: unit.height))
            start = range.upperBound
        }
        return result
    }
}

struct ScanPage {
    let crop: CGRect
    let rotation: Int
    let fingerprint: Data
    let lines: [ScanLine]
    let fields: [BlankField]
    let widgets: [CGRect]
    var dateSlots: [DateSlot] = []

    func label(above field: BlankField) -> String? {
        caption(above: field)?.text
    }

    func caption(above field: BlankField) -> ScanLine? {
        lines.filter {
            let gap = ($0.unit.minY - field.unit.maxY) * size.height
            return gap >= -2 && gap < 18 && abs($0.unit.minX - field.unit.minX) * size.width < 18
        }.min(by: { $0.unit.minY < $1.unit.minY })
    }

    func requestsToday(_ field: BlankField) -> Bool {
        guard let label = label(above: field) else { return false }
        let beside = lines.contains {
            abs($0.unit.midY - field.unit.midY) * size.height < 32 && $0.unit.maxX < field.unit.minX
                && ($0.text.localizedCaseInsensitiveContains("signature")
                    || $0.text.localizedCaseInsensitiveContains("firma"))
        }
        return FormDate.isToday(label, besideSignature: beside)
    }

    var size: CGSize {
        rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    func pageRect(_ unit: CGRect) -> CGRect {
        let rect: CGRect
        switch (rotation + 360) % 360 {
        case 90: rect = CGRect(x: 1 - unit.maxY, y: unit.minX, width: unit.height, height: unit.width)
        case 180: rect = CGRect(x: 1 - unit.maxX, y: 1 - unit.maxY, width: unit.width, height: unit.height)
        case 270: rect = CGRect(x: unit.minY, y: 1 - unit.maxX, width: unit.height, height: unit.width)
        default: rect = unit
        }
        return CGRect(
            x: crop.minX + rect.minX * crop.width, y: crop.minY + rect.minY * crop.height,
            width: rect.width * crop.width, height: rect.height * crop.height)
    }
}

// One worker owns its PDF objects. Only immutable geometry and strings leave the worker.
actor ScanWorker {
    private var pdf: PDFDocument?
    private(set) var digest: Data?

    func open(url: URL, frozen: Data?, expected: SourceStamp?) throws -> Data {
        if let digest { return digest }
        let bytes: Data
        if let frozen {
            bytes = frozen
        } else {
            guard let expected, try SourceStamp(url) == expected else { throw CopyError.changed }
            bytes = try Data(contentsOf: url)
            guard try SourceStamp(url) == expected else { throw CopyError.changed }
        }
        try Task.checkCancellation()
        guard let doc = PDFDocument(data: bytes), !doc.isEncrypted, doc.allowsCopying else {
            throw CopyError.protected
        }
        let hash = Data(SHA256.hash(data: bytes))
        pdf = doc
        digest = hash
        return hash
    }

    func openForRedaction(source: Data, answers: Answers) throws -> Int {
        guard let doc = PDFDocument(data: source), doc.allowsCopying, !doc.isEncrypted else {
            throw CopyError.protected
        }
        try Form.apply(answers, to: doc)
        pdf = doc
        return doc.pageCount
    }

    func scan(_ index: Int, language: ScanLanguage, unmasked: Bool = false) async throws -> ScanPage {
        let request = VNRecognizeTextRequest()
        return try await withTaskCancellationHandler {
            try recognize(index, language: language, request: request, unmasked: unmasked)
        } onCancel: {
            request.cancel()
        }
    }

    private func recognize(
        _ index: Int, language: ScanLanguage, request: VNRecognizeTextRequest, unmasked: Bool
    ) throws
        -> ScanPage
    {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let page = pdf?.page(at: index), let ref = page.pageRef else { throw CopyError.incompatible }
            let crop = ref.getBoxRect(.cropBox).intersection(ref.getBoxRect(.mediaBox))
            let rotated = ref.rotationAngle % 180 != 0
            let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0 else {
                throw CopyError.incompatible
            }
            let scale = min(3, 3000 / max(size.width, size.height))
            let width = Int((size.width * scale).rounded())
            let height = Int((size.height * scale).rounded())
            guard width >= 32, height >= 32, width <= 3000, height <= 3000,
                let surface = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { throw CopyError.incompatible }
            let canvas = CGRect(x: 0, y: 0, width: width, height: height)
            surface.setFillColor(gray: 1, alpha: 1)
            surface.fill(canvas)
            let transform = ref.getDrawingTransform(
                .cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: false
            )
            .concatenating(CGAffineTransform(scaleX: canvas.width / size.width, y: canvas.height / size.height))
            surface.saveGState()
            if unmasked {
                // Inspect what will be rendered, even under a contradictory hidden text layer.
                surface.scaleBy(x: canvas.width / size.width, y: canvas.height / size.height)
                page.draw(with: .cropBox, to: surface)
            } else {
                surface.concatenate(transform)
                surface.drawPDFPage(ref)
            }
            surface.restoreGState()
            guard let pixels = surface.data else { throw CopyError.incompatible }
            let buffer = UnsafeBufferPointer(
                start: pixels.assumingMemoryBound(to: UInt8.self), count: width * height)
            let widgets = page.annotations.filter { $0.type == "Widget" }.map(\.bounds)
            var hash = SHA256()
            hash.update(data: Data("form-v1|\(crop)|\(ref.rotationAngle)|\(widgets)".utf8))
            hash.update(bufferPointer: UnsafeRawBufferPointer(buffer))
            let boxes =
                unmasked ? [] : BlankField.detect(pixels: buffer, width: width, height: height, size: size)
            let geometry = ScanPage(
                crop: crop, rotation: Int(ref.rotationAngle), fingerprint: Data(hash.finalize()),
                lines: [], fields: [], widgets: widgets)
            let fields = boxes.filter { candidate in
                !widgets.contains { $0.intersects(geometry.pageRect(candidate.unit)) }
            }

            // Mask embedded words, not whole lines. A mixed line can contain both a native
            // label and a scanned answer. Exclude PDF widgets from recognition as well.
            if !unmasked { for rect in widgets { surface.fill(rect.applying(transform)) } }
            let native = unmasked ? 0 : page.numberOfCharacters
            if native > 0 {
                for i in 0..<native {
                    if i % 256 == 0 { try Task.checkCancellation() }
                    let bounds = page.characterBounds(at: i)
                    if !bounds.isEmpty && bounds.intersects(crop) {
                        surface.fill(bounds.insetBy(dx: -1.5, dy: -1.5).applying(transform))
                    }
                }
            }
            var lines: [ScanLine] = []
            try Task.checkCancellation()
            // Avoid invoking Vision on a page that is blank after masking.
            if unmasked || buffer.contains(where: { $0 < 200 }) {
                guard let image = surface.makeImage() else { throw CopyError.incompatible }
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                let supported = try request.supportedRecognitionLanguages()
                let preferred = language == .spanish ? ["es"] : language == .english ? ["en"] : ["en", "es"]
                request.recognitionLanguages = preferred.compactMap { prefix in
                    supported.first { $0.hasPrefix(prefix) }
                }
                guard !request.recognitionLanguages.isEmpty else { throw CopyError.incompatible }
                request.automaticallyDetectsLanguage = language == .automatic
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                try Task.checkCancellation()
                for observation in request.results ?? [] {
                    guard let best = observation.topCandidates(1).first, !best.string.isEmpty else { continue }
                    let unit = observation.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                    guard !unit.isEmpty else { continue }
                    let rect = geometry.pageRect(unit)
                    if native > 0, let existing = page.selection(for: rect),
                        existing.bounds(for: page).intersects(rect),
                        existing.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                            .caseInsensitiveCompare(best.string) == .orderedSame
                    {
                        continue
                    }
                    var line = ScanLine(text: best.string, confidence: best.confidence, unit: unit)
                    let text = best.string
                    text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) {
                        _, range, _, _ in
                        if let box = try? best.boundingBox(for: range)?.boundingBox, !box.isEmpty {
                            line.words.append(ScanLine.Word(range: NSRange(range, in: text), box: box))
                        }
                    }
                    lines.append(line)
                }
            }
            let labeled = ScanPage(
                crop: crop, rotation: geometry.rotation, fingerprint: geometry.fingerprint,
                lines: lines, fields: [], widgets: widgets)
            if unmasked { return labeled }
            let empty = fields.compactMap { field -> BlankField? in
                guard
                    !lines.contains(where: {
                        field.unit.contains(CGPoint(x: $0.unit.midX, y: $0.unit.midY))
                    })
                else { return nil }
                let rect = geometry.pageRect(field.unit)
                if native > 0, let text = page.selection(for: rect.insetBy(dx: 2, dy: 2))?.string,
                    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return nil
                }
                var blank = field
                if let label = labeled.label(above: field) {
                    blank.role = BlankField.Role.inferred(from: label)
                }
                return blank
            }
            return ScanPage(
                crop: crop, rotation: geometry.rotation, fingerprint: geometry.fingerprint,
                lines: lines, fields: empty, widgets: widgets,
                dateSlots: dateSlots(
                    page: page, geometry: geometry, lines: lines, pixels: buffer, width: width, height: height))
        }
    }

    // A printed date underline isn't a widget. Require an actual empty line
    // and a current-date label or "Date" next to the signature on the same row.
    private func dateSlots(
        page: PDFPage, geometry: ScanPage, lines: [ScanLine],
        pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int
    ) -> [DateSlot] {
        let crop = geometry.crop
        guard geometry.rotation == 0 else { return [] }
        var labels = lines.map { ($0.text, geometry.pageRect($0.unit)) }
        if let text = page.string as NSString? {
            for line in page.selection(for: crop)?.selectionsByLine() ?? [] {
                guard let string = line.string else { continue }
                labels.append((string, line.bounds(for: page)))
            }
            // PDFKit can group the two captions into a single line.
            let words = try? NSRegularExpression(pattern: #"(?i)\b(?:date|fecha)\b"#)
            for match in words?.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                ?? []
            {
                guard let word = page.selection(for: match.range) else { continue }
                let rect = word.bounds(for: page)
                if labels.contains(where: { label, bounds in
                    abs(bounds.midY - rect.midY) < 5 && FormDate.isToday(label) && bounds.minX < rect.minX - 40
                }) {
                    labels.append((text.substring(with: match.range), rect))
                }
            }
        }
        let sx = CGFloat(width) / crop.width
        let sy = CGFloat(height) / crop.height
        var results: [DateSlot] = []
        for (text, label) in labels where crop.contains(label) && FormDate.isToday(text, besideSignature: true)
        {
            let beside = labels.contains { caption, rect in
                abs(rect.midY - label.midY) < 10 && rect.minX < label.minX - 30
                    && (caption.localizedCaseInsensitiveContains("signature")
                        || caption.localizedCaseInsensitiveContains("firma"))
            }
            guard FormDate.isToday(text, besideSignature: beside) else { continue }
            // A joint caption must be anchored at its date word, not the signature line.
            if label.width > 180 && text.localizedCaseInsensitiveContains("signature") { continue }
            let x = Int(((label.minX - crop.minX) + 6) * sx)
            guard x >= 0, x < width else { continue }
            let bottom = Int((crop.maxY - label.maxY) * sy)
            let start = max(0, bottom - Int(16 * sy))
            guard bottom > start, bottom < height else { continue }
            for y in (start..<bottom).reversed() where pixels[y * width + x] < 215 {
                var left = x
                var right = x
                while left > 0 && pixels[y * width + left - 1] < 215 { left -= 1 }
                while right < width - 1 && pixels[y * width + right + 1] < 215 { right += 1 }
                guard CGFloat(right - left) / sx >= 72, abs(CGFloat(left) / sx + crop.minX - label.minX) <= 8
                else { continue }
                let rect = CGRect(
                    x: crop.minX + CGFloat(left) / sx, y: crop.maxY - CGFloat(y) / sy + 2,
                    width: min(140, CGFloat(right - left) / sx), height: 20)
                guard crop.contains(rect), !geometry.widgets.contains(where: { $0.intersects(rect) }),
                    !results.contains(where: { $0.bounds.intersects(rect) }),
                    page.selection(for: rect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        != false
                else { break }
                let upper = max(0, y - Int(22 * sy))
                let lower = y - Int(3 * sy)
                guard lower > upper else { break }
                let occupied = (upper..<lower).contains { row in
                    pixels[(row * width + left)..<(row * width + right)].contains { $0 < 200 }
                }
                if !occupied { results.append(DateSlot(bounds: rect, format: FormDate.mask(text))) }
                break
            }
        }
        return results
    }
}
