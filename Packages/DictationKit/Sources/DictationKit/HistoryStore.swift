import Foundation
import ThumbFreeCore

/// One dictation in History.
public struct HistoryItem: Identifiable, Hashable, Sendable {
    /// Unix ms.
    public let time: Int64
    /// Where it was dictated: "Keyboard", "Dictation pad", "Clipboard" (a keyboard isn't told which app it's in).
    public let source: String
    public let text: String

    public var id: String { "\(time)-\(text.hashValue)" }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(time) / 1000) }

    public init(time: Int64, source: String, text: String) {
        self.time = time
        self.source = source
        self.text = text
    }

    init(_ entry: HistoryEntry) {
        self.init(time: entry.time, source: entry.app, text: entry.text)
    }

    var entry: HistoryEntry { HistoryEntry(time: time, app: source, text: text) }
}

/// History in the App Group, in the Mac's (and every ThumbFree app's) format and rules: one line per dictation, kept
/// 30 days, at most 500, newest first (ThumbFreeCore `History`). The app writes it; the keyboard reads it to offer
/// recent text.
public final class HistoryStore: @unchecked Sendable {
    public static let sourceKeyboard = "Keyboard"
    public static let sourcePad = "Dictation pad"
    public static let sourceClipboard = "Clipboard"

    public let url: URL
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
    }

    public static var shared: HistoryStore { HistoryStore(url: FlowPaths.shared.history) }

    /// Newest first, without expired entries.
    public func load(now: Date = Date()) -> [HistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return read(now: now).map(HistoryItem.init)
    }

    /// Keeps a dictation. Blank text isn't kept.
    @discardableResult
    public func add(_ text: String, source: String, at now: Date = Date()) -> HistoryItem? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let entry = HistoryEntry(time: Self.ms(now), app: source, text: text)
        write(History.prune(read(now: now) + [entry], now: Self.ms(now)))
        return HistoryItem(entry)
    }

    public func delete(_ item: HistoryItem, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        write(read(now: now).filter { !($0.time == item.time && $0.text == item.text) })
    }

    /// Deletes History (turning "Keep history" off does this, as on the Mac).
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }

    public func search(_ query: String, now: Date = Date()) -> [HistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return History.search(read(now: now), query).map(HistoryItem.init)
    }

    private func read(now: Date) -> [HistoryEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let entries = text.split(separator: "\n", omittingEmptySubsequences: true).compactMap {
            History.decode(String($0))
        }

        return History.prune(entries, now: Self.ms(now))
    }

    private func write(_ entries: [HistoryEntry]) {
        let text = entries.map(History.encode).joined(separator: "\n") + (entries.isEmpty ? "" : "\n")
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            // History is a convenience: a full disk mustn't stop dictation.
        }
    }

    private static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}
