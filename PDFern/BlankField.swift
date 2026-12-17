import CryptoKit
import Foundation

// Only these values can be encoded in a template. Labels are chosen roles, never OCR excerpts.
struct BlankField: Codable, Equatable, Identifiable {
    enum Role: String, Codable, CaseIterable {
        case text = "Text"
        case name = "Name"
        case address = "Address"
        case phone = "Phone"
        case email = "Email"
        case date = "Date"
        case number = "Number"
        case birth = "Date of birth"
        case city = "City"
        case region = "State and ZIP"
        case plate = "License plate"
        case postal = "Postal code"
        case country = "Country"
        case given = "First name"
        case family = "Last name"
        case state = "State or province"

        static func inferred(from label: String) -> Self {
            let lower = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            if let attribute = Attribute(label: label) {
                switch attribute {
                case .name: return .name
                case .street: return .address
                default: if let role = Self(rawValue: attribute.rawValue) { return role }
                }
            }
            if lower.contains("date of birth") || lower.contains("nacimiento") { return .birth }
            if lower.contains("license plate") || lower.contains("matricula") { return .plate }
            if lower == "city" || lower == "ciudad" { return .city }
            if lower.contains("state") && lower.contains("zip") { return .region }
            if ["postal code", "postcode", "zip", "zip code", "codigo postal"].contains(lower) {
                return .postal
            }
            if ["country", "pais"].contains(lower) { return .country }
            if ["first name", "given name"].contains(lower) { return .given }
            if ["last name", "surname", "family name", "apellido", "apellidos"].contains(lower) {
                return .family
            }
            if ["state", "province", "provincia"].contains(lower) { return .state }
            if lower.contains("email") || lower.contains("correo") { return .email }
            if lower.contains("phone") || lower.contains("telefono") { return .phone }
            if lower.contains("address") || lower.contains("direccion") { return .address }
            if lower.contains("name") || lower.contains("nombre") { return .name }
            if lower.contains("date") || lower.contains("fecha") { return .date }
            return .text
        }
    }
    var id = UUID()
    var unit: CGRect
    var role: Role = .text

    // Find paired horizontal rules with matching side borders. Pixel rows are top-down.
    static func detect(pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int, size: CGSize)
        -> [BlankField]
    {
        struct Rule {
            let x: Int
            let end: Int
            let y: Int
        }
        let sx = CGFloat(width) / size.width
        let sy = CGFloat(height) / size.height
        let minWidth = max(25, Int(40 * sx))
        let tolerance = max(2, Int(2 * sx))
        var recent: [Rule] = []
        var fields: [BlankField] = []
        func border(_ x: Int, _ top: Int, _ bottom: Int) -> Bool {
            let left = max(0, x - tolerance)
            let right = min(width - 1, x + tolerance)
            var count = 0
            for y in top...bottom {
                if (left...right).contains(where: { pixels[y * width + $0] < 213 }) { count += 1 }
            }
            return count * 5 >= (bottom - top) * 4
        }
        for y in 0..<height {
            if Task.isCancelled { break }
            recent.removeAll { CGFloat(y - $0.y) > 55 * sy }
            var x = 0
            while x < width {
                if pixels[y * width + x] >= 213 {
                    x += 1
                    continue
                }
                let first = x
                while x < width && pixels[y * width + x] < 213 { x += 1 }
                guard x - first >= minWidth else { continue }
                if let top = recent.last(where: {
                    abs($0.x - first) <= tolerance && abs($0.end - x) <= tolerance
                }),
                    CGFloat(y - top.y) >= 16 * sy, border(first, top.y, y), border(x - 1, top.y, y)
                {
                    let unit = CGRect(
                        x: CGFloat(first) / CGFloat(width), y: 1 - CGFloat(y) / CGFloat(height),
                        width: CGFloat(x - first) / CGFloat(width), height: CGFloat(y - top.y) / CGFloat(height)
                    )
                    if !fields.contains(where: { $0.unit.contains(CGPoint(x: unit.midX, y: unit.midY)) }) {
                        fields.append(BlankField(unit: unit))
                        if fields.count == 150 { return fields }
                    }
                }
                recent.append(Rule(x: first, end: x, y: y))
            }
        }
        return fields
    }
}

struct TemplateStore {
    static let changed = Notification.Name("PDFernTemplatesChanged")
    let folder: URL
    let key: (Bool) throws -> SymmetricKey
    init(
        folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Templates"),
        key: @escaping (Bool) throws -> SymmetricKey = { try RecentStore.key(create: $0, service: "Templates") }
    ) {
        self.folder = folder
        self.key = key
    }
    private func file(_ page: ScanPage) -> URL {
        folder.appendingPathComponent(page.fingerprint.map { String(format: "%02x", $0) }.joined())
    }
    func exists(_ page: ScanPage) -> Bool { FileManager.default.fileExists(atPath: file(page).path) }
    func save(_ fields: [BlankField], page: ScanPage) throws {
        let manager = FileManager.default
        let fresh =
            try !manager.fileExists(atPath: folder.path)
            || manager.contentsOfDirectory(atPath: folder.path).allSatisfy { $0 == ".DS_Store" }
        let secret = try key(fresh)
        let box = try AES.GCM.seal(
            JSONEncoder().encode(fields), using: secret, authenticating: page.fingerprint)
        guard let data = box.combined else { throw CopyError.unavailable }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(page), options: .atomic)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    func load(_ page: ScanPage) throws -> [BlankField] {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file(page)))
        let data = try AES.GCM.open(box, using: key(false), authenticating: page.fingerprint)
        return try JSONDecoder().decode([BlankField].self, from: data)
    }
    func remove(_ page: ScanPage) throws {
        try FileManager.default.removeItem(at: file(page))
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
