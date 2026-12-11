import DictationKit
import Foundation

/// Whether the app may use the GPU right now: only while it's active, since iOS allows no GPU work in the background.
/// Revoked as the app resigns active (before it reaches the background); the GPU work in progress is stopped then, and
/// done again on the CPU.
final class GPUAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = false
    private var revocations = 0
    private var work: [UUID: @Sendable () -> Void] = [:]

    var isAllowed: Bool { lock.withLock { allowed } }

    /// How many times the GPU has been taken away: a dictation that saw it change stays on the CPU.
    var revocationCount: Int { lock.withLock { revocations } }

    /// The app is active.
    func grant() {
        lock.withLock { allowed = true }
    }

    /// The app is resigning active: no GPU work from now on, and what's running stops now (on the caller's thread).
    func revoke() {
        let stops = lock.withLock { () -> [@Sendable () -> Void] in
            if allowed {
                revocations += 1
            }

            allowed = false
            defer { work.removeAll() }
            return Array(work.values)
        }

        for stop in stops {
            stop()
        }
    }

    /// GPU work starting: `stop` is called when the GPU is revoked, at once if it already is (and then nil is
    /// returned). `untrack` it when the work is over.
    func track(_ stop: @escaping @Sendable () -> Void) -> UUID? {
        let token = UUID()
        let tracked = lock.withLock { () -> Bool in
            guard allowed else { return false }
            work[token] = stop
            return true
        }

        if !tracked {
            stop()
        }

        return tracked ? token : nil
    }

    func untrack(_ token: UUID?) {
        guard let token else { return }
        _ = lock.withLock { work.removeValue(forKey: token) }
    }
}

/// Set once, from any thread.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false

    var isSet: Bool { lock.withLock { set } }

    func raise() {
        lock.withLock { set = true }
    }
}

/// The engine as the app's dictations use it: one call at a time, in the order asked, each with the model it asks for
/// (loaded first if it isn't), so a dictation never runs on a model another one asked for.
///
/// The GPU is used where the caller prefers it (a dictation in the app, with no session) and only while the app is
/// active (`gpu`), decided at the moment of each engine call. GPU work in progress when the app resigns active is
/// stopped and done again on the CPU, so a dictation isn't lost.
///
/// The engine's one-time setup decides for the whole process: the app warms it up with the GPU when its scene becomes
/// active; a first load while the app is in the background sets it up for the CPU only, which is safe there (the
/// keyboard works without the app having been opened), and the process then stays on the CPU until it's quit.
actor EngineHost {
    struct Loaded: Equatable {
        let model: SpeechModelInfo
        /// Asked to load with the GPU allowed.
        let allowGPU: Bool
        /// The engine runs it on the GPU.
        let usesGPU: Bool
    }

    nonisolated let engine: SpeechEngine
    nonisolated let gpu: GPUAccess
    /// What the engine has loaded, as far as the host knows; nil while a load runs and after one fails.
    private(set) var loaded: Loaded?
    private var warming: Task<Void, Never>?
    private var busy = false
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, Error>)] = []

    init(engine: SpeechEngine, gpu: GPUAccess = GPUAccess()) {
        self.engine = engine
        self.gpu = gpu
    }

    /// Whether an engine call may use the GPU now: the caller prefers it, the app is active, and the engine was set up
    /// with it.
    nonisolated func allowsGPU(_ prefersGPU: Bool) -> Bool {
        prefersGPU && gpu.isAllowed && engine.isGPUAvailable
    }

    /// The engine's one-time setup (ggml, under the Hindi + English models and the voice activity model), done by the
    /// first engine call that needs it: with the GPU only for a call that may use it now (`allowGPU`: a Hindi + English
    /// dictation in the app, on screen), else for the CPU only. Not done just because the app came on screen: on an
    /// iPhone, setting Metal up costs shader compiling, and a session's dictations run on the CPU in the background
    /// anyway. Does nothing once done; calls while it runs wait for it.
    func warmUp(allowGPU: Bool) async {
        if engine.isWarmedUp {
            return
        }

        if let warming {
            await warming.value
            return
        }

        let engine = self.engine
        let task = Task { await engine.warmUp(allowGPU: allowGPU) }
        warming = task
        await task.value
        warming = nil
    }

    /// Loads `model` before a dictation needs it.
    func preload(_ model: SpeechModelInfo, prefersGPU: Bool) async throws {
        try await exclusively { _ = try await self.ensureLoaded(model, prefersGPU: prefersGPU) }
    }

    /// 16 kHz audio to raw text with `model`. A read on the GPU that's stopped because the app resigned active is read
    /// again on the CPU.
    func transcribe(
        _ samples: [Float], model: SpeechModelInfo, prefersGPU: Bool, vocabulary: [String], maxSeconds: Double
    ) async throws -> String {
        try await exclusively {
            while true {
                let usesGPU = try await self.ensureLoaded(model, prefersGPU: prefersGPU)
                let allowGPU = self.allowsGPU(prefersGPU)
                let options = EngineOptions(vocabulary: vocabulary, allowGPU: allowGPU, maxSeconds: maxSeconds)
                guard usesGPU && allowGPU else {
                    return try await self.onCPU { try await self.engine.transcribe(samples, options: options) }
                }

                let engine = self.engine
                let read = Task { try await engine.transcribe(samples, options: options) }
                let stopped = StopFlag()
                let token = self.gpu.track {
                    stopped.raise()
                    read.cancel()
                }

                let result = await withTaskCancellationHandler {
                    await read.result
                } onCancel: {
                    read.cancel()
                }

                self.gpu.untrack(token)
                switch result {
                case .success(let text):
                    return text
                case .failure(let error):
                    guard stopped.isSet, !Task.isCancelled else {
                        self.loaded = nil
                        throw error
                    }

                    Log.speech.info("the app resigned active during a read on the GPU: reading it again on the CPU")
                }
            }
        }
    }

    /// A stream with `model`, and whether it runs on the GPU: the caller stops it if the GPU is revoked (`gpu.track`).
    func makeStream(
        model: SpeechModelInfo, prefersGPU: Bool, vocabulary: [String], maxSeconds: Double
    ) async throws -> (stream: SpeechStreaming, usesGPU: Bool) {
        try await exclusively {
            let usesGPU = try await self.ensureLoaded(model, prefersGPU: prefersGPU)
            let allowGPU = self.allowsGPU(prefersGPU)
            let options = EngineOptions(vocabulary: vocabulary, allowGPU: allowGPU, maxSeconds: maxSeconds)
            if usesGPU && allowGPU {
                return (try await self.engine.makeStream(options: options), true)
            }

            return (try await self.onCPU { try await self.engine.makeStream(options: options) }, false)
        }
    }

    /// Frees the model, after the calls already asked for.
    func unload() async {
        try? await exclusively {
            self.loaded = nil
            await self.engine.unload()
        }
    }

    // MARK: Private

    /// With the turn held: `model` loaded, for the GPU if it may be used now. Returns whether it runs on the GPU.
    private func ensureLoaded(_ model: SpeechModelInfo, prefersGPU: Bool) async throws -> Bool {
        await warmUp(allowGPU: prefersGPU && model.canUseGPU && gpu.isAllowed)
        var retries = 0
        while true {
            if Task.isCancelled {
                throw SpeechEngineError.cancelled
            }

            let allowGPU = allowsGPU(prefersGPU)
            if let loaded, loaded.model.id == model.id, loaded.allowGPU == allowGPU {
                return loaded.usesGPU
            }

            // Whatever was loaded is being replaced: nothing is known to be loaded until this load ends.
            loaded = nil
            let started = Date()
            let stopped = StopFlag()
            do {
                if allowGPU {
                    let engine = self.engine
                    let load = Task { try await engine.load(model, allowGPU: true) }
                    let token = gpu.track {
                        stopped.raise()
                        load.cancel()
                    }

                    defer { gpu.untrack(token) }
                    try await withTaskCancellationHandler {
                        try await load.value
                    } onCancel: {
                        load.cancel()
                    }
                } else {
                    try await engine.load(model, allowGPU: false)
                }
            } catch let error where Self.isCancellation(error) && !Task.isCancelled && retries < 3 {
                // The app resigned active during a load for the GPU (it's loaded again for the CPU), or an unload
                // came first.
                retries += 1
                Log.speech.info("the load of \(model.id, privacy: .public) was stopped (gpu \(stopped.isSet)): again")
                continue
            } catch {
                Log.speech.error(
                    "couldn't load \(model.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                throw error
            }

            let usesGPU = allowGPU ? await engine.loadedModelUsesGPU() : false
            loaded = Loaded(model: model, allowGPU: allowGPU, usesGPU: usesGPU)
            Log.speech.info(
                "loaded \(model.id, privacy: .public) (gpu \(usesGPU)) in \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s")
            if usesGPU && !gpu.isAllowed {
                // The app resigned active as it loaded: the next turn of the loop loads it for the CPU.
                continue
            }

            return usesGPU
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? SpeechEngineError) == .cancelled
    }

    /// An engine call with the GPU not allowed, which loads a model on the GPU again for the CPU first.
    private func onCPU<T>(_ call: () async throws -> T) async throws -> T {
        if let current = loaded, current.usesGPU {
            loaded = nil
            let value = try await call()
            loaded = Loaded(model: current.model, allowGPU: false, usesGPU: false)
            return value
        }

        do {
            return try await call()
        } catch {
            loaded = nil
            throw error
        }
    }

    /// Runs `work` when it's this caller's turn: one at a time, first come first served. A caller cancelled while it
    /// waits leaves the line (`SpeechEngineError.cancelled`).
    private func exclusively<T>(_ work: () async throws -> T) async throws -> T {
        try await takeTurn()
        defer { endTurn() }
        return try await work()
    }

    private func takeTurn() async throws {
        if !busy {
            busy = true
            return
        }

        let id = UUID()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        turn.resume(throwing: CancellationError())
                    } else {
                        waiting.append((id, turn))
                    }
                }
            } onCancel: {
                Task { await self.leaveLine(id) }
            }
        } catch {
            throw SpeechEngineError.cancelled
        }
    }

    private func leaveLine(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
    }

    /// Hands the turn to the next caller waiting, if any.
    private func endTurn() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().turn.resume()
        }
    }
}
