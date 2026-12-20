import CryptoKit
import Foundation
import Observation
import Security

// A bookmark grants read access only while a thumbnail or document needs it.
final class FileAccess: Sendable {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

@MainActor @Observable
final class RecentStore {
    private struct Entry: Codable {
        let path: String
        let bookmark: Data
    }

    struct Item: Identifiable {
        let id: String
        let url: URL?
        var name: String { (url ?? URL(fileURLWithPath: id)).lastPathComponent }
    }

    private let file: URL
    private let getKey: (Bool) throws -> SymmetricKey
    private var entries: [Entry]?
    private(set) var items: [Item] = []
    private(set) var warning: String?

    init(
        file: URL = URL.applicationSupportDirectory.appendingPathComponent("Recents.v1"),
        getKey: @escaping (Bool) throws -> SymmetricKey = { try RecentStore.key(create: $0) }
    ) {
        self.file = file
        self.getKey = getKey
    }

    func load() {
        do {
            if entries == nil {
                if FileManager.default.fileExists(atPath: file.path) {
                    let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
                    let data = try AES.GCM.open(sealed, using: getKey(false))
                    entries = try JSONDecoder().decode([Entry].self, from: data)
                } else {
                    entries = []
                }
            }
            items = (entries ?? []).map { entry in
                var stale = false
                let url = try? URL(
                    resolvingBookmarkData: entry.bookmark,
                    options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale)
                return Item(id: entry.path, url: stale ? nil : url)
            }
        } catch {
            warning = "Recents couldn’t be unlocked. Your saved history is unchanged."
        }
    }

    func record(_ url: URL) {
        if entries == nil { load() }
        guard var list = entries else { return }
        do {
            let bookmark = try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil, relativeTo: nil)
            let path = url.standardizedFileURL.path
            list.removeAll { $0.path == path }
            list.insert(Entry(path: path, bookmark: bookmark), at: 0)
            list = Array(list.prefix(20))
            let data = try JSONEncoder().encode(list)
            let sealed = try AES.GCM.seal(
                data, using: getKey(!FileManager.default.fileExists(atPath: file.path)))
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let bytes = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
            try bytes.write(to: file, options: .atomic)
            entries = list
            warning = nil
        } catch {
            warning = "This PDF couldn’t be added to Recents. Reopen it with Open PDF."
        }
    }

    func clear() {
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            entries = []
            items = []
            warning = nil
        } catch {
            warning = "Couldn’t clear Recents. Try again."
        }
    }

    // Never create a replacement key for an existing history.
    nonisolated static func key(create: Bool, service: String = "Recents") throws -> SymmetricKey {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.kverde.PDFern") + "." + service,
            kSecAttrAccount as String: "v1",
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound && create else { throw CocoaError(.fileReadNoPermission) }
        let key = SymmetricKey(size: .bits256)
        query.removeValue(forKey: kSecReturnData as String)
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return key
    }
}
