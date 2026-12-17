import CryptoKit
import Observation
import PDFKit
import Vision

struct ReferenceFile: Identifiable, Codable, Equatable {
    struct Page: Codable, Equatable {
        let text: String
        let recognized: Bool
    }
    var id = UUID()
    let name: String
    let pages: [Page]

    // Keep an extract with page numbers. Never retain security-scoped access to a reference.
    static func read(_ url: URL) async throws -> Self {
        let access = FileAccess(url)
        defer { withExtendedLifetime(access) {} }
        guard url.isFileURL, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= 30_000_000
        else { throw CopyError.incompatible }
        let bytes = try Data(contentsOf: url)
        var pages: [Page] = []
        if let pdf = PDFDocument(data: bytes) {
            guard !pdf.isEncrypted, pdf.allowsCopying, pdf.pageCount <= 50 else { throw CopyError.protected }
            let worker = ScanWorker()
            _ = try await worker.open(url: url, frozen: bytes, expected: nil)
            for i in 0..<pdf.pageCount {
                try Task.checkCancellation()
                let page = pdf.page(at: i)
                let text = page?.string ?? ""
                let fields = (page?.annotations ?? []).compactMap { field -> String? in
                    guard field.type == "Widget", !field.isPasswordField, field.shouldDisplay,
                        let name = field.fieldName, let value = field.widgetStringValue, !value.isEmpty
                    else { return nil }
                    return name + ": " + value
                }
                let lines = try await worker.scan(i, language: .automatic).lines.map(\.text)
                pages.append(
                    Page(text: ([text] + fields + lines).joined(separator: "\n"), recognized: !lines.isEmpty))
            }
        } else {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 3000,
                    ] as CFDictionary)
            else { throw CopyError.incompatible }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            pages.append(Page(text: lines.joined(separator: "\n"), recognized: true))
        }
        guard pages.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw CopyError.incompatible
        }
        return Self(name: url.lastPathComponent, pages: pages)
    }
}

struct Profile: Identifiable, Codable, Equatable {
    var id = UUID()
    var revision = UUID()
    var editToken = UUID()
    var name = ""
    var notes = ""
    var references: [ReferenceFile] = []
    var signatures: [SignatureArt] = []
}

@MainActor @Observable
final class ProfileVault {
    static let shared = ProfileVault()
    private let file: URL
    private let key: (Bool) throws -> SymmetricKey
    private(set) var profiles: [Profile] = []
    private(set) var loaded = false
    private let binding = Data("PDFern-Profiles-v1".utf8)

    init(
        file: URL = URL.applicationSupportDirectory.appendingPathComponent("Profiles.v1"),
        key: @escaping (Bool) throws -> SymmetricKey = { try RecentStore.key(create: $0, service: "Profiles") }
    ) {
        self.file = file
        self.key = key
    }

    func load() throws {
        if loaded { return }
        if FileManager.default.fileExists(atPath: file.path) {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
            let bytes = try AES.GCM.open(box, using: key(false), authenticating: binding)
            profiles = try JSONDecoder().decode([Profile].self, from: bytes)
        }
        loaded = true
    }

    func profile(_ id: UUID?) -> Profile? { profiles.first { $0.id == id } }

    @discardableResult func save(_ profile: Profile, creating: Bool = false) throws -> Profile {
        try load()
        var next = profiles
        var item = profile
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty else { throw CopyError.incompatible }
        if let i = next.firstIndex(where: { $0.id == item.id }) {
            guard !creating, next[i].editToken == item.editToken else { throw CopyError.staleProfile }
            if next[i].notes != item.notes || next[i].references != item.references || next[i].name != item.name
            {
                item.revision = UUID()
            }
            item.editToken = UUID()
            next[i] = item
        } else {
            guard creating else { throw CopyError.staleProfile }
            next.append(item)
        }
        try persist(next)
        return item
    }

    func delete(_ item: Profile) throws {
        guard loaded, profile(item.id)?.editToken == item.editToken else { throw CopyError.staleProfile }
        try persist(profiles.filter { $0.id != item.id })
    }

    private func persist(_ next: [Profile]) throws {
        let exists = FileManager.default.fileExists(atPath: file.path)
        let secret = try key(!exists && profiles.isEmpty)
        if exists {
            let old = try AES.GCM.open(
                AES.GCM.SealedBox(combined: Data(contentsOf: file)), using: secret, authenticating: binding)
            guard try JSONDecoder().decode([Profile].self, from: old) == profiles else {
                throw CopyError.staleProfile
            }
        }
        let box = try AES.GCM.seal(JSONEncoder().encode(next), using: secret, authenticating: binding)
        guard let data = box.combined else { throw CopyError.unavailable }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        profiles = next
    }
}
