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
    private(set) var visible = 0
    private enum Scope { case reading, document, stopped }
    private var scope = Scope.reading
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

    func follow(_ index: Int) {
        guard (0..<count).contains(index) else { return }
        visible = index
        if scope == .reading && needsScan(index) { run() }
    }

    func requestAll() {
        guard scope == .reading else { return }
        scope = .document
        run()
    }

    func start(language: ScanLanguage) {
        version = UUID()
        cancel()
        cache[self.language] = pages
        self.language = language
        pages = cache.removeValue(forKey: language) ?? [:]
        failures.removeAll()
        scope = .document
        run()
    }

    private func needsScan(_ index: Int) -> Bool {
        pages[index] == nil && !failures.contains(index)
    }

    private func run() {
        guard !running, pending > 0 else { return }
        running = true
        // At most one Vision request per document. Re-evaluate the viewport between pages.
        task = Task(priority: .utility) { [weak self, worker, url, frozen, stamp, count, language] in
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
            var next = 0
            while let self, !Task.isCancelled {
                var index = self.visible
                if !self.needsScan(index) {
                    guard self.scope == .document else { break }
                    while next < count && !self.needsScan(next) { next += 1 }
                    guard next < count else { break }
                    index = next
                }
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
        scope = .stopped
        task?.cancel()
        task = nil
        running = false
    }
}
