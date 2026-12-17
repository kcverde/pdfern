import Foundation
import Observation

@MainActor @Observable
final class ScanIndex {
    let count: Int
    var language = ScanLanguage.automatic
    private(set) var pages: [Int: ScanPage] = [:]
    private(set) var failures: Set<Int> = []
    private(set) var running = false
    private(set) var version = UUID()
    private(set) var digest: Data?
    var pending: Int { count - pages.count - failures.count }
    var ready: Bool { pages.count == count && digest != nil }
    var visible = 0
    var onUpdate: ((Int) -> Void)?
    private let worker = ScanWorker()
    private let url: URL
    private let stamp: SourceStamp?
    private let frozen: Data?
    private var task: Task<Void, Never>?
    private var cache: [ScanLanguage: [Int: ScanPage]] = [:]

    init(url: URL, frozen: Data?, count: Int) {
        self.url = url
        self.frozen = frozen
        self.count = count
        stamp = try? SourceStamp(url)
    }

    func start(language: ScanLanguage) {
        version = UUID()
        task?.cancel()
        cache[self.language] = pages
        self.language = language
        pages = cache.removeValue(forKey: language) ?? [:]
        failures.removeAll()
        if ready {
            running = false
            return
        }
        running = true
        // At most one Vision request per document. Re-evaluate the viewport between pages.
        task = Task(priority: .utility) { [weak self, worker, url, frozen, stamp, count] in
            do {
                try await Task.sleep(for: .milliseconds(150))
                let hash = try await worker.open(url: url, frozen: frozen, expected: stamp)
                try Task.checkCancellation()
                self?.digest = hash
            } catch {
                if !Task.isCancelled {
                    self?.failures = Set(0..<count)
                    self?.running = false
                }
                return
            }
            var queue = Set(0..<count).subtracting(self?.pages.keys.map { $0 } ?? [])
            var next = 0
            while !queue.isEmpty, let self, !Task.isCancelled {
                while next < count && !queue.contains(next) { next += 1 }
                let index = queue.contains(self.visible) ? self.visible : next
                queue.remove(index)
                do {
                    let page = try await worker.scan(index, language: language)
                    try Task.checkCancellation()
                    self.pages[index] = page
                    self.onUpdate?(index)
                } catch {
                    if !Task.isCancelled { self.failures.insert(index) }
                }
            }
            if !Task.isCancelled { self?.running = false }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
    }
}
