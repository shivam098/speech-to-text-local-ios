import Foundation

/// The files the app and the keyboard talk through, in the App Group: the keyboard drops one file per command into
/// the inbox, the app writes the whole session state to the snapshot. Each file is written atomically (to a temporary
/// file, then renamed), so a reader never sees half of one.
public final class FlowMailbox: @unchecked Sendable {
    public let paths: FlowPaths
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lock = NSLock()
    private static var sequence = 0
    private static let sequenceLock = NSLock()

    public init(paths: FlowPaths) {
        self.paths = paths
    }

    // MARK: Keyboard → app

    /// Drops a command into the inbox (the caller then posts its `FlowSignal`). Names sort in sending order.
    @discardableResult
    public func send(_ command: FlowCommand) throws -> URL {
        try FileManager.default.createDirectory(at: paths.inbox, withIntermediateDirectories: true)
        let ms = Int64((command.sentAt.timeIntervalSince1970 * 1000).rounded())
        let name = String(format: "%013lld-%06d-%@.json", ms, Self.nextSequence(), command.id.uuidString)
        let url = paths.inbox.appendingPathComponent(name)
        try encoder.encode(command).write(to: url, options: .atomic)
        return url
    }

    /// The commands waiting, oldest first, each removed as it's read. Starts, pings and language changes older than
    /// `maxAge` (the keyboard has given up on them) and unreadable files are removed unread; stops, cancels and acks are
    /// always read (`FlowCommand.Kind.expires`).
    public func receive(now: Date = Date(), maxAge: TimeInterval = FlowTiming.commandMaxAge) -> [FlowCommand] {
        lock.lock()
        defer { lock.unlock() }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.inbox.path) else { return [] }
        var commands: [FlowCommand] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = paths.inbox.appendingPathComponent(name)
            let data = try? Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)
            guard let data, let command = try? decoder.decode(FlowCommand.self, from: data) else { continue }
            if !command.kind.expires || now.timeIntervalSince(command.sentAt) <= maxAge {
                commands.append(command)
            }
        }

        return commands
    }

    public func clearInbox() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: paths.inbox)
    }

    // MARK: App → keyboard

    public func writeSnapshot(_ snapshot: FlowSnapshot) throws {
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(
            at: paths.snapshot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: paths.snapshot, options: .atomic)
    }

    /// Nil when there's none (the app never ran a session) or it can't be read.
    public func readSnapshot() -> FlowSnapshot? {
        guard let data = try? Data(contentsOf: paths.snapshot) else { return nil }
        return try? decoder.decode(FlowSnapshot.self, from: data)
    }

    private static func nextSequence() -> Int {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        sequence = (sequence + 1) % 1_000_000
        return sequence
    }
}

/// Darwin notifications between the app and the keyboard (they cross processes, carry no data and are only delivered
/// to running processes). Handlers run on the main queue.
public final class DarwinNotifier: @unchecked Sendable {
    public static let shared = DarwinNotifier()

    public final class Observation: @unchecked Sendable {
        fileprivate let id = UUID()
        fileprivate weak var notifier: DarwinNotifier?

        fileprivate init(notifier: DarwinNotifier) {
            self.notifier = notifier
        }

        public func cancel() {
            notifier?.remove(id)
        }

        deinit {
            cancel()
        }
    }

    private struct Handler {
        let signals: Set<FlowSignal>
        let call: (FlowSignal) -> Void
    }

    private let lock = NSLock()
    private var handlers: [UUID: Handler] = [:]
    private var registered: Set<FlowSignal> = []

    private init() {}

    public func post(_ signal: FlowSignal) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(signal.name as CFString), nil, nil, true)
    }

    /// Calls `handler` on the main queue for each of `signals` posted by any process (this one included), until the
    /// returned observation is cancelled or released.
    public func observe(_ signals: [FlowSignal], handler: @escaping (FlowSignal) -> Void) -> Observation {
        let observation = Observation(notifier: self)
        lock.lock()
        handlers[observation.id] = Handler(signals: Set(signals), call: handler)
        let toRegister = Set(signals).subtracting(registered)
        registered.formUnion(toRegister)
        lock.unlock()

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        for signal in toRegister {
            CFNotificationCenterAddObserver(
                center, me,
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    let notifier = Unmanaged<DarwinNotifier>.fromOpaque(observer).takeUnretainedValue()
                    notifier.deliver(name.rawValue as String)
                },
                signal.name as CFString, nil, .deliverImmediately)
        }

        return observation
    }

    private func deliver(_ name: String) {
        guard let signal = FlowSignal.allCases.first(where: { $0.name == name }) else { return }
        lock.lock()
        let calls = handlers.values.filter { $0.signals.contains(signal) }.map(\.call)
        lock.unlock()
        DispatchQueue.main.async {
            for call in calls {
                call(signal)
            }
        }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        handlers[id] = nil
        lock.unlock()
    }
}
