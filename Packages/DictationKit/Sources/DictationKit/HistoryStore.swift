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

/// A dictation in History as the keyboard lists it: the start of its text, and where its line was in the file, so
/// only the chosen one is read in full (`HistoryStore.item(for:)`). Keyboards get very little memory.
public struct HistoryExcerpt: Identifiable, Hashable, Sendable {
    /// Unix ms.
    public let time: Int64
    public let source: String
    /// The start of the text; all of it when `isComplete`.
    public let excerpt: String
    public let isComplete: Bool
    /// Where its line was (the file may have changed since).
    let offset: UInt64
    let length: Int

    public var id: String { "\(time)-\(offset)" }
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

    /// Newest first, without expired entries. Expired ones are removed from the file too (the app's reads; the keyboard
    /// only uses `recent` and `item(for:)`, which never write).
    public func load(now: Date = Date()) -> [HistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return readPruning(now: now).map(HistoryItem.init)
    }

    /// Removes expired (over 30 days) and surplus entries from the file. The app does this when it starts.
    public func prune(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        _ = readPruning(now: now)
    }

    /// The newest dictations for the keyboard's list, newest first: at most `limit`, reading at most `maxBytes` of the
    /// file and keeping only the start of each text (`excerptLength` characters).
    public func recent(
        limit: Int = 20, excerptLength: Int = 160, maxBytes: Int = 1 << 20, now: Date = Date()
    ) -> [HistoryExcerpt] {
        lock.lock()
        defer { lock.unlock() }
        var found: [HistoryExcerpt] = []
        guard limit > 0 else { return found }
        let keep = Self.headBytes(excerptLength)
        let nowMs = Self.ms(now)
        scanLines(maxBytes: maxBytes, keep: keep) { offset, length, head in
            let truncated = length > head.count
            if let entry = Self.decodeHead(head, truncated: truncated), nowMs &- entry.time <= History.maxAgeMs {
                // A cut line's last character may be part of one (a Devanagari conjunct, say): it's left out.
                let text = truncated ? String(entry.text.dropLast()) : entry.text
                found.append(HistoryExcerpt(
                    time: entry.time, source: entry.app, excerpt: String(text.prefix(excerptLength)),
                    isComplete: !truncated && text.count <= excerptLength, offset: offset, length: length))
            }

            return found.count < limit
        }

        return found
    }

    /// The whole dictation a `recent` excerpt is from, if it's still in History (not deleted or expired since).
    public func item(for excerpt: HistoryExcerpt, now: Date = Date()) -> HistoryItem? {
        lock.lock()
        defer { lock.unlock() }
        guard Self.ms(now) &- excerpt.time <= History.maxAgeMs else { return nil }
        if let entry = entry(at: excerpt.offset, length: excerpt.length), Self.entry(entry, isFrom: excerpt) {
            return HistoryItem(entry)
        }

        // The file changed since the list was read (a new dictation moves every line): look for it.
        var candidates: [(offset: UInt64, length: Int)] = []
        scanLines(maxBytes: .max, keep: Self.headBytes(0)) { offset, length, head in
            if let start = Self.decodeHead(head, truncated: length > head.count),
               start.time == excerpt.time, start.app == excerpt.source {
                candidates.append((offset, length))
            }

            return true
        }

        return candidates.lazy.compactMap { self.entry(at: $0.offset, length: $0.length) }
            .first { Self.entry($0, isFrom: excerpt) }
            .map(HistoryItem.init)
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
        return History.search(readPruning(now: now), query).map(HistoryItem.init)
    }

    private func read(now: Date) -> [HistoryEntry] {
        readAll(now: now).entries
    }

    /// The entries, and whether the file holds anything else (expired, surplus or damaged lines).
    private func readAll(now: Date) -> (entries: [HistoryEntry], hasStale: Bool) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return ([], false) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let entries = History.prune(lines.compactMap { History.decode(String($0)) }, now: Self.ms(now))
        return (entries, entries.count != lines.count)
    }

    /// Reads, and writes back what's kept if anything was dropped, so pruning lasts (the Mac's History does the same
    /// when it loads).
    private func readPruning(now: Date) -> [HistoryEntry] {
        let (entries, hasStale) = readAll(now: now)
        if hasStale {
            write(entries)
        }

        return entries
    }

    /// The file's lines from the start, newest first (`write` keeps it so), without holding more than one 64 KB chunk
    /// and `keep` bytes of a line: `body` gets each line's offset, length and first bytes, and returns false to stop.
    /// At most `maxBytes` are read.
    private func scanLines(maxBytes: Int, keep: Int, _ body: (UInt64, Int, Data) -> Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var lineStart: UInt64 = 0
        var length = 0
        var head = Data()
        var read = 0
        while read < maxBytes {
            guard let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty else {
                // The last line, if the file doesn't end with a line break.
                if length > 0 {
                    _ = body(lineStart, length, head)
                }

                return
            }

            read += chunk.count
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 0x0A) ?? chunk.endIndex
                let piece = chunk[start..<end]
                if head.count < keep {
                    head.append(piece.prefix(keep - head.count))
                }

                length += piece.count
                guard end < chunk.endIndex else { break }
                if length > 0, !body(lineStart, length, head) {
                    return
                }

                lineStart += UInt64(length + 1)
                length = 0
                head.removeAll(keepingCapacity: true)
                start = chunk.index(after: end)
            }
        }
    }

    /// The line at `offset` decoded, if it's one.
    private func entry(at offset: UInt64, length: Int) -> HistoryEntry? {
        guard length > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: length), data.count == length,
              !data.contains(0x0A) else { return nil }
        return History.decode(String(decoding: data, as: UTF8.self))
    }

    private static func entry(_ entry: HistoryEntry, isFrom excerpt: HistoryExcerpt) -> Bool {
        guard entry.time == excerpt.time, entry.app == excerpt.source else { return false }
        return excerpt.isComplete
            ? entry.text == excerpt.excerpt : entry.text.unicodeScalars.starts(with: excerpt.excerpt.unicodeScalars)
    }

    /// Enough of a line for its time, source and `characters` of text: escaped, a character takes at most 4 bytes.
    private static func headBytes(_ characters: Int) -> Int { 320 + characters * 4 }

    /// A line's time, source and the start of its text, from its first bytes (`truncated` when that isn't all of it).
    private static func decodeHead(_ head: Data, truncated: Bool) -> HistoryEntry? {
        guard truncated else { return History.decode(String(decoding: head, as: UTF8.self)) }
        let tabs = Array(head.indices.lazy.filter { head[$0] == 0x09 }.prefix(2))
        guard tabs.count == 2, let second = tabs.last else { return nil }
        // Cut at a whole character, and not inside an escape (`\n`).
        var text = String(decoding: head[head.index(after: second)...], as: UTF8.self)
        if text.unicodeScalars.last == "\u{FFFD}" {
            text.unicodeScalars.removeLast()
        }

        if text.unicodeScalars.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 {
            text.unicodeScalars.removeLast()
        }

        let fields = String(decoding: head[...second], as: UTF8.self)
        return History.decode(fields + (text.isEmpty ? "…" : text))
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
