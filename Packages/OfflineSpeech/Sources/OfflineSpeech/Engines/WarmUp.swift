import whisper
import Dispatch
import Foundation

/// ggml's one-time setup (`DictationEngine.warmUp()`).
enum Ggml {
    /// Serial and of utility priority: what's queued after the warm-up runs once it has finished, and a `sync` from a
    /// thread of higher priority raises the warm-up's priority while it waits.
    private static let queue = DispatchQueue(label: "OfflineSpeech.ggml", qos: .utility)
    private static let counter = Counter()

    /// Queues the warm-up the first time it's read. Counting the devices makes ggml's device registry: the CPU,
    /// Accelerate, and Metal with its shaders.
    private static let started: Void = queue.async {
        _ = quietWhisperLogs
        _ = ggml_backend_dev_count()
        counter.add()
    }

    /// How many times the warm-up has run: 0, then 1.
    static var runs: Int { counter.value }

    static func warmUp(then done: (@Sendable () -> Void)?) {
        _ = started
        guard let done else { return }
        queue.async { DispatchQueue.global(qos: .utility).async(execute: done) }
    }

    /// Returns once the warm-up has finished, starting it if nothing has. Every whisper.cpp object is made after this.
    static func wait() {
        _ = started
        queue.sync {}
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func add() {
            lock.lock()
            count += 1
            lock.unlock()
        }
    }
}
