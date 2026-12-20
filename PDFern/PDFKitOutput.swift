import Foundation

// PDFKit on macOS 27 can omit /Length on uncompressed embedded TrueType fonts.
// Only touch freshly generated, single-section classic xref output. Never locate
// objects by searching arbitrary stream content or rewrite the user’s input.
enum PDFKitOutput {
    static func completeFontLengths(_ data: Data) throws -> Data {
        guard data.range(of: Data("/Length1".utf8)) != nil else { return data }
        guard let start = data.range(of: Data("startxref".utf8), options: .backwards),
            let offset = Int(
                String(
                    decoding: data[start.upperBound...].drop(while: space).prefix(while: digit), as: UTF8.self)),
            offset > 0, offset < start.lowerBound,
            let header = data[offset..<start.lowerBound].range(of: Data("trailer".utf8)),
            let table = String(data: data[offset..<header.lowerBound], encoding: .ascii)
        else { throw CopyError.invalidOutput }
        var lines = table.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 4, lines[0] == "xref", lines[1] == "0 \(lines.count - 2)",
            !data[header.lowerBound..<start.lowerBound].contains(Data("/Prev".utf8))
        else { throw CopyError.invalidOutput }
        var objects: [(number: Int, generation: Int, position: Int)] = []
        for (index, line) in lines.dropFirst(2).enumerated() {
            let parts = line.split(separator: " ")
            guard parts.count == 3, let generation = Int(parts[1]), let position = Int(parts[0])
            else { throw CopyError.invalidOutput }
            if parts[2] == "f" {
                lines[index + 2] = try entry(position, generation, "f")
                continue
            }
            guard parts[2] == "n", position > 0, position < offset else { throw CopyError.invalidOutput }
            objects.append((index, generation, position))
        }
        objects.sort { $0.position < $1.position }
        guard let first = objects.first else { throw CopyError.invalidOutput }
        var result = Data(data.prefix(first.position))
        for (i, object) in objects.enumerated() {
            let end = i + 1 < objects.count ? objects[i + 1].position : offset
            guard object.position < end else { throw CopyError.invalidOutput }
            let bytes = data[object.position..<end]
            let prefix = "\(object.number) \(object.generation) obj"
            guard bytes.starts(with: prefix.utf8) else { throw CopyError.invalidOutput }
            lines[object.number + 2] = try entry(result.count, object.generation, "n")
            let dictionary = bytes.dropFirst(prefix.utf8.count).drop(while: space)
            if dictionary.starts(with: "<<".utf8) {
                let key = dictionary.dropFirst(2).drop(while: space)
                if key.starts(with: "/Length1 ".utf8) {
                    let digits = key.dropFirst(9).drop(while: space).prefix(while: digit)
                    let suffix = bytes[digits.endIndex...].drop(while: space)
                    if suffix.starts(with: ">>".utf8) {
                        let stream = suffix.dropFirst(2).drop(while: space)
                        guard let length = Int(String(decoding: digits, as: UTF8.self)),
                            stream.starts(with: "stream\n".utf8) || stream.starts(with: "stream\r\n".utf8)
                        else { throw CopyError.invalidOutput }
                        let body = stream.dropFirst(stream.starts(with: "stream\n".utf8) ? 7 : 8)
                        let tail = body.dropFirst(length).drop(while: space)
                        let endObject = tail.dropFirst(9).drop(while: space)
                        guard length <= body.count, tail.starts(with: "endstream".utf8),
                            endObject.starts(with: "endobj".utf8), endObject.dropFirst(6).allSatisfy(space)
                        else { throw CopyError.invalidOutput }
                        result.append(bytes[..<digits.endIndex])
                        result.append(contentsOf: " /Length \(length)".utf8)
                        result.append(bytes[digits.endIndex...])
                        continue
                    }
                    guard suffix.prefix(512).range(of: Data("/Length ".utf8)) != nil else {
                        throw CopyError.invalidOutput
                    }
                }
            }
            result.append(bytes)
        }
        if result.count == offset { return data }
        let newOffset = result.count
        result.append(contentsOf: (lines.joined(separator: "\n") + "\n").utf8)
        result.append(data[header.lowerBound..<start.upperBound])
        result.append(contentsOf: "\n\(newOffset)\n%%EOF\n".utf8)
        return result
    }

    // Both free-list links and object offsets need 19 bytes before the final LF.
    private static func entry(_ position: Int, _ generation: Int, _ flag: String) throws -> String {
        guard (0...9_999_999_999).contains(position), (0...65535).contains(generation)
        else { throw CopyError.invalidOutput }
        return String(format: "%010lld %05d ", Int64(position), Int32(generation)) + flag + " "
    }

    private static func space(_ byte: UInt8) -> Bool { [9, 10, 13, 32].contains(byte) }
    private static func digit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
}
