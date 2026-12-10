import Foundation

/// A flag set from any thread and read from another (the C# code's `volatile bool`).
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// One holder at a time for async code, waiting in order (C#'s `SemaphoreSlim(1, 1)` with `WaitAsync(token)`): a task
/// cancelled while it waits stops waiting with `CancellationError`.
final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var nextWaiter = 0
    private var waiters: [(id: Int, continuation: CheckedContinuation<Void, Error>)] = []

    func acquire() async throws {
        let id = newWaiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if !held {
                    held = true
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let index = waiters.firstIndex { $0.id == id }
            let waiter = index.map { waiters.remove(at: $0) }
            lock.unlock()
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Hands the gate to the next waiter, or opens it.
    func release() {
        lock.lock()
        guard !waiters.isEmpty else {
            held = false
            lock.unlock()
            return
        }

        let next = waiters.removeFirst()
        lock.unlock()
        next.continuation.resume()
    }

    private func newWaiter() -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextWaiter += 1
        return nextWaiter
    }
}

/// Async work run from the speech queue, which may block: Apple's speech APIs are async, the engines' calls aren't.
/// Never call it from the main thread or from a task.
enum AsyncBridge {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    /// Waits for `work`. With a `timeout`, gives up after that many seconds (cancelling the work) and throws.
    static func wait<T>(timeout: TimeInterval? = nil, _ work: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        let task = Task {
            do {
                box.result = .success(try await work())
            } catch {
                box.result = .failure(error)
            }

            done.signal()
        }

        if let timeout {
            if done.wait(timeout: .now() + timeout) == .timedOut {
                task.cancel()
                throw SpeechError.invalidData("The speech model didn't answer in time.")
            }
        } else {
            done.wait()
        }

        guard let result = box.result else { throw SpeechError.closed }
        return try result.get()
    }
}

/// C copies of strings for a C call that reads a configuration of `const char *` fields (sherpa-onnx copies what it
/// needs), freed when `with` returns.
final class CStrings {
    private var pointers: [UnsafeMutablePointer<CChar>] = []

    private init() {}

    static func with<Result>(_ body: (CStrings) throws -> Result) rethrows -> Result {
        let strings = CStrings()
        defer { strings.pointers.forEach { free($0) } }
        return try body(strings)
    }

    func callAsFunction(_ text: String) -> UnsafePointer<CChar> {
        guard let pointer = strdup(text) else { preconditionFailure("Out of memory") }
        pointers.append(pointer)
        return UnsafePointer(pointer)
    }
}

/// File-system helpers that behave like the .NET calls the C# code makes.
enum Files {
    /// `File.Exists`: a file, not a folder.
    static func isFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// `Path.Combine`.
    static func combine(_ folder: String, _ name: String) -> String {
        (folder as NSString).appendingPathComponent(name)
    }

    /// `Path.GetDirectoryName`.
    static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    /// `Path.GetFullPath`: absolute, without "." and "..", "//" or a trailing "/"; symbolic links aren't resolved.
    static func fullPath(_ path: String) -> String {
        let absolute = path.hasPrefix("/") ? path : combine(FileManager.default.currentDirectoryPath, path)
        var parts: [Substring] = []
        for part in absolute.split(separator: "/") where part != "." {
            if part == ".." {
                _ = parts.popLast()
            } else {
                parts.append(part)
            }
        }

        return "/" + parts.joined(separator: "/")
    }

    /// Validate model assets by file type and byte count; no timestamp is needed.
    static func regularFileSize(_ path: String) -> Int64? {
        var status = stat()
        // S_IFMT and S_IFREG: the file-type bits, and a regular file.
        guard stat(path, &status) == 0, status.st_mode & 0o170000 == 0o100000 else { return nil }
        return Int64(status.st_size)
    }
}
