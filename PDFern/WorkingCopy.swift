import CryptoKit
import Foundation

enum CopyError: LocalizedError {
    case pendingRedactions, changed, protected, unavailable, incompatible, invalidOutput, destination, overflow,
        staleProfile,
        invalidMark, noFields, incomplete

    var errorDescription: String? {
        switch self {
        case .pendingRedactions: "Open Redact to review or remove pending regions first."
        case .incomplete: "Resolve pending answers, required fields and overflow before signing."
        case .staleProfile: "The profile changed. Choose it again to refresh the suggestions."
        case .invalidMark:
            "Check the signer, ink and placement. Keep the entire signature and date on the page."
        case .noFields:
            "No empty supported fields found. Wait for recognition or add a field in Recognized Text and Fields."
        case .changed: "The original changed. Reopen it to choose which version to use."
        case .protected: "This PDF has protection, signatures or form features that PDFern can’t safely edit."
        case .unavailable: "The working copy couldn’t be read. Check Keychain access and reopen the document."
        case .incompatible: "This field or page layout isn’t supported for editing yet."
        case .invalidOutput: "PDFern couldn’t verify the exported PDF. No copy was written."
        case .destination: "Choose a new filename. PDFern won’t replace an existing file."
        case .overflow: "The text doesn’t fit. Shorten it before exporting."
        }
    }
}

struct OverlayText: Codable, Equatable, Identifiable {
    var id = UUID()
    let page: Int
    var bounds: CGRect
    var text: String
}

struct RedactionRegion: Codable, Equatable, Identifiable {
    var id = UUID()
    let page: Int
    var bounds: CGRect

    func clipped(to crop: CGRect) -> CGRect? {
        guard bounds.size.width > 0, bounds.size.height > 0,
            [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite),
            crop.insetBy(dx: -0.001, dy: -0.001).contains(bounds)
        else { return nil }
        let clipped = bounds.intersection(crop)
        return clipped.isEmpty ? nil : clipped
    }
}

struct Answers: Codable, Equatable {
    var fields: [String: String] = [:]
    var overlays: [OverlayText] = []
    var layouts: [Int: [BlankField]]?
    var review: Review?
    var marks: [PageMark]?
    var redactions: [RedactionRegion]?
    var hasRedactions: Bool { redactions?.isEmpty == false }
}

struct SourceStamp: Codable, Equatable {
    let volume: UInt64
    let file: UInt64
    let size: UInt64
    let modified: Date

    init(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        guard let volume = attributes[.systemNumber] as? NSNumber,
            let file = attributes[.systemFileNumber] as? NSNumber,
            let size = attributes[.size] as? NSNumber,
            let modified = attributes[.modificationDate] as? Date
        else { throw CopyError.changed }
        self.volume = volume.uint64Value
        self.file = file.uint64Value
        self.size = size.uint64Value
        self.modified = modified
    }
}

struct Draft: Codable {
    let id: UUID
    let stamp: SourceStamp
    let digest: Data
    var answers = Answers() {
        didSet {
            if signatures?.isEmpty == false && answers != oldValue {
                signatures = nil
                signatureRemoved = true
            }
        }
    }
    var undo: [Answers] = []
    var redo: [Answers] = []
    // Approval is deliberately outside undo history. Undo must never sign a document.
    var signatures: [VisualSignature]?
    var signatureRemoved: Bool?
    var page = 1
    var scale: CGFloat?

    init(stamp: SourceStamp, source: Data) {
        self.init(stamp: stamp, digest: Data(SHA256.hash(data: source)))
    }

    init(stamp: SourceStamp, digest: Data) {
        id = UUID()
        self.stamp = stamp
        self.digest = digest
    }

    func matches(_ url: URL) throws -> Bool {
        let current = try SourceStamp(url)
        guard stamp.file == current.file, stamp.volume == current.volume else { return false }
        return try Data(SHA256.hash(data: Data(contentsOf: url, options: .mappedIfSafe))) == digest
    }
}

// One serial writer per open document. The original bytes are sealed once. Subsequent
// saves atomically replace only the encrypted edit history and viewport.
final class DraftStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kverde.PDFern.working-copy", qos: .userInitiated)
    private let getKey: (Bool) throws -> SymmetricKey
    private let folder: URL
    private let binding: Data
    private var state: URL { folder.appendingPathComponent("state") }
    private var original: URL { folder.appendingPathComponent("source") }

    init(
        url: URL, root: URL = URL.applicationSupportDirectory.appendingPathComponent("Drafts"),
        key: @escaping (Bool) throws -> SymmetricKey = { try RecentStore.key(create: $0, service: "Drafts") }
    ) {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        binding = Data(SHA256.hash(data: Data(("PDFern-v1:" + path).utf8)))
        folder = root.appendingPathComponent(binding.map { String(format: "%02x", $0) }.joined())
        getKey = key
    }

    // Older apps silently ignore unknown Answers keys. Wrap staged histories so an
    // older reader cannot open and resave the draft with its export guard removed.
    struct StagedHistory: Codable {
        let staged: Draft
    }

    static func encodeState(_ draft: Draft) throws -> Data {
        if draft.answers.hasRedactions || draft.undo.contains(where: \.hasRedactions)
            || draft.redo.contains(where: \.hasRedactions)
        {
            return try JSONEncoder().encode(StagedHistory(staged: draft))
        }
        return try JSONEncoder().encode(draft)
    }

    private static func decodeState(_ data: Data) throws -> Draft {
        let decoder = JSONDecoder()
        if let history = try? decoder.decode(StagedHistory.self, from: data) { return history.staged }
        return try decoder.decode(Draft.self, from: data)
    }

    func restore() throws -> (Draft, Data)? {
        try queue.sync {
            guard FileManager.default.fileExists(atPath: state.path) else { return nil }
            let key = try getKey(false)
            let data = try AES.GCM.open(
                AES.GCM.SealedBox(combined: Data(contentsOf: state)),
                using: key, authenticating: binding)
            let draft = try Self.decodeState(data)
            let source = try AES.GCM.open(
                AES.GCM.SealedBox(combined: Data(contentsOf: original)),
                using: key, authenticating: binding + Data(draft.id.uuidString.utf8))
            guard Data(SHA256.hash(data: source)) == draft.digest else { throw CopyError.unavailable }
            return (draft, source)
        }
    }

    private func write(_ draft: Draft, source: Data) throws {
        let manager = FileManager.default
        let fresh = !manager.fileExists(atPath: state.path)
        let root = folder.deletingLastPathComponent()
        var mayCreate = fresh
        if fresh && manager.fileExists(atPath: root.path) {
            mayCreate = try manager.contentsOfDirectory(atPath: root.path).allSatisfy { $0 == ".DS_Store" }
        }
        let key = try getKey(mayCreate)
        if !fresh {
            // Never replace a locked or externally changed history with a different copy.
            let prior = try AES.GCM.open(
                AES.GCM.SealedBox(combined: Data(contentsOf: state)),
                using: key, authenticating: binding)
            guard try Self.decodeState(prior).id == draft.id,
                manager.fileExists(atPath: original.path)
            else { throw CopyError.unavailable }
        }
        if fresh {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let box = try AES.GCM.seal(
                source, using: key, authenticating: binding + Data(draft.id.uuidString.utf8))
            guard let bytes = box.combined else { throw CopyError.unavailable }
            try bytes.write(to: original, options: .atomic)
        }
        let box = try AES.GCM.seal(Self.encodeState(draft), using: key, authenticating: binding)
        guard let bytes = box.combined else { throw CopyError.unavailable }
        try bytes.write(to: state, options: .atomic)
    }

    func save(_ draft: Draft, source: Data, completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            let success = (try? self.write(draft, source: source)) != nil
            DispatchQueue.main.async { completion(success) }
        }
    }

    func flush(_ draft: Draft, source: Data) throws {
        try queue.sync { try write(draft, source: source) }
    }

    func discard() throws {
        try queue.sync {
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
        }
    }
}
