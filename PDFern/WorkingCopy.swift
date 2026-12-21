import CryptoKit
import Darwin
import Foundation

enum CopyError: LocalizedError {
    case pendingRedactions, changed, protected, unavailable, incompatible, invalidOutput, destination, overflow,
        staleProfile, staleLearning, draftConflict, draftBusy,
        invalidMark, overlappingMark, noFields, incomplete

    var errorDescription: String? {
        switch self {
        case .pendingRedactions: "Open Redact to review or remove pending regions first."
        case .incomplete: "Resolve pending answers, required fields and overflow before signing."
        case .staleProfile: "The profile changed. Choose it again to refresh the suggestions."
        case .staleLearning: "The answers or profile changed. Review the profile updates again before appending facts."
        case .draftBusy: "Another working copy operation is still in progress. Try again in a moment."
        case .draftConflict:
            """
            The working copy changed or was discarded elsewhere. Keep this window open to review your unsaved edits. \
            A separate PDF saved from here may omit newer edits or redactions. \
            To load the latest version, close without saving and reopen the original.
            """
        case .overlappingMark: "Move the preview so it doesn’t overlap another signature or its date."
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

    // Autosave includes interrupted Fill edits. Only the editor should display them.
    var forOutput: Answers {
        guard let review else { return self }
        var result = self
        var omitted = Set<UUID>()
        for item in review.items where !item.confirmed {
            if let overlay = item.overlay {
                omitted.insert(overlay)
            } else {
                result.fields[item.id] = nil
            }
        }
        if !omitted.isEmpty { result.overlays.removeAll { omitted.contains($0.id) } }
        return result
    }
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
    private(set) var stamp: SourceStamp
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

    mutating func refreshStampIfMatching(_ url: URL) throws -> Bool {
        let current = try SourceStamp(url)
        guard stamp.file == current.file, stamp.volume == current.volume, stamp.size == current.size else {
            return false
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard Data(SHA256.hash(data: data)) == digest, try SourceStamp(url) == current else { return false }
        // Keep the stamp verified here for edits after discard, even if only the date changed.
        stamp = current
        return true
    }
}

// One serial writer per open document. The original bytes are sealed once. Subsequent
// saves atomically replace only the encrypted edit history and viewport.
final class DraftStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kverde.PDFern.working-copy", qos: .userInitiated)
    private let getKey: (Bool) throws -> SymmetricKey
    private let root: URL
    private let folder: URL
    private let binding: Data
    // Queue-confined. A lost first save stays conflicted even if the winner
    // later discards its draft. Only a successful restore can rebase the store.
    private enum Revision: Equatable {
        case absent, saved(SHA256.Digest, id: UUID), conflicted
    }
    private var expectedState = Revision.absent
    private var state: URL { folder.appendingPathComponent("state") }
    private var original: URL { folder.appendingPathComponent("source") }

    init(
        url: URL, root: URL = URL.applicationSupportDirectory.appendingPathComponent("Drafts"),
        key: @escaping (Bool) throws -> SymmetricKey = { try RecentStore.key(create: $0, service: "Drafts") }
    ) {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        self.root = root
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

    // The root survives discard and atomic replacement. Locking it also serializes
    // the empty-root check and first Keychain creation across documents and processes.
    private func withLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw CopyError.unavailable }
        defer { close(descriptor) }
        // Close and discard can wait here on the main thread. A paused process
        // must not hold up the whole app indefinitely.
        let deadline = ContinuousClock.now + .milliseconds(500)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw CopyError.unavailable }
            guard ContinuousClock.now < deadline else { throw CopyError.draftBusy }
            usleep(10_000)
        }
        return try operation()
    }

    private func withMutationLock<T>(_ operation: () throws -> T) throws -> T {
        guard expectedState != .conflicted else { throw CopyError.draftConflict }
        return try withLock(operation)
    }

    private func sealedState() throws -> Data? {
        do { return try Data(contentsOf: state) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func checkedState() throws -> (bytes: Data, id: UUID)? {
        switch (expectedState, try sealedState()) {
        case (.absent, nil):
            return nil
        case let (.saved(digest, id), bytes?) where SHA256.hash(data: bytes) == digest:
            return (bytes, id)
        default:
            expectedState = .conflicted
            throw CopyError.draftConflict
        }
    }

    func restoreForOpening(_ url: URL) async throws -> (saved: (Draft, Data)?, changed: Bool) {
        try await Task.detached(priority: .userInitiated) {
            guard var saved = try self.restore() else { return (nil, false) }
            let matches = try? saved.0.refreshStampIfMatching(url)
            return (saved, matches != true)
        }.value
    }

    func restore() throws -> (Draft, Data)? {
        try queue.sync {
            // Snapshot both files together, then release the directory lock
            // before a Keychain prompt or a large PDF can stall other documents.
            let snapshot = try withLock { () -> (Data, Data)? in
                guard let bytes = try sealedState() else { return nil }
                return (bytes, try Data(contentsOf: original))
            }
            guard let (bytes, sealedSource) = snapshot else {
                expectedState = .absent
                return nil
            }
            let key = try getKey(false)
            let data = try AES.GCM.open(
                AES.GCM.SealedBox(combined: bytes),
                using: key, authenticating: binding)
            let draft = try Self.decodeState(data)
            let source = try AES.GCM.open(
                AES.GCM.SealedBox(combined: sealedSource),
                using: key, authenticating: binding + Data(draft.id.uuidString.utf8))
            guard Data(SHA256.hash(data: source)) == draft.digest else { throw CopyError.unavailable }
            expectedState = .saved(SHA256.hash(data: bytes), id: draft.id)
            return (draft, source)
        }
    }

    private func write(_ draft: Draft, source: Data) throws {
        // Encode on this document's queue before locking the directory shared by all drafts.
        let encoded = try Self.encodeState(draft)
        try withMutationLock { try persist(draft, source: source, encoded: encoded) }
    }

    private func persist(_ draft: Draft, source: Data, encoded: Data) throws {
        let manager = FileManager.default
        let previous = try checkedState()
        let mayCreate = try previous == nil
            && manager.contentsOfDirectory(atPath: root.path).allSatisfy { $0 == ".DS_Store" }
        let key = try getKey(mayCreate)
        if let previous {
            // The matching ciphertext identifies the draft. Still authenticate it with the current key.
            _ = try AES.GCM.open(
                AES.GCM.SealedBox(combined: previous.bytes),
                using: key, authenticating: binding)
            guard previous.id == draft.id,
                manager.fileExists(atPath: original.path)
            else { throw CopyError.unavailable }
        } else {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let box = try AES.GCM.seal(
                source, using: key, authenticating: binding + Data(draft.id.uuidString.utf8))
            guard let bytes = box.combined else { throw CopyError.unavailable }
            try bytes.write(to: original, options: .atomic)
        }
        let box = try AES.GCM.seal(encoded, using: key, authenticating: binding)
        guard let bytes = box.combined else { throw CopyError.unavailable }
        try bytes.write(to: state, options: .atomic)
        expectedState = .saved(SHA256.hash(data: bytes), id: draft.id)
    }

    func save(_ draft: Draft, source: Data, completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        queue.async {
            let result = Result { try self.write(draft, source: source) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func flush(_ draft: Draft, source: Data) throws {
        try queue.sync { try write(draft, source: source) }
    }

    func discard() throws {
        try queue.sync {
            try withMutationLock {
                _ = try checkedState()
                if FileManager.default.fileExists(atPath: folder.path) {
                    try FileManager.default.removeItem(at: folder)
                }
                expectedState = .absent
            }
        }
    }
}
