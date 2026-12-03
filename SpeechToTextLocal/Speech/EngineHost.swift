import DictationKit
import Foundation

/// Keeps one model loaded in the engine: loads the one a dictation needs (once, however many ask at a time) and
/// reloads it on the CPU when the app may be in the background, where iOS doesn't allow GPU work.
///
/// The engine's first start in a process sets up Metal (whisper.cpp and the voice activity model do, even for the
/// CPU), which iOS allows only in the foreground: the app warms it up whenever it comes on screen, and a model that's
/// asked for before that, while the app is in the background, isn't loaded (`SpeechEngineError.needsForeground`).
actor EngineHost {
    struct Loaded: Equatable {
        let model: SpeechModelInfo
        let gpu: Bool
    }

    nonisolated let engine: SpeechEngine
    private(set) var loaded: Loaded?
    private(set) var isWarm = false
    private var inFlight: (key: Loaded, task: Task<Void, Error>)?
    private var warming: Task<Void, Never>?
    /// The app isn't in the background, so the engine may start.
    private let mayStart: @Sendable () async -> Bool

    init(engine: SpeechEngine, mayStart: @escaping @Sendable () async -> Bool = { true }) {
        self.engine = engine
        self.mayStart = mayStart
    }

    /// The engine's one-time setup; call it while the app is in the foreground. Once is enough; calls while it runs
    /// wait for it.
    func warmUp() async {
        if isWarm {
            return
        }

        let task: Task<Void, Never>
        if let warming {
            task = warming
        } else {
            let engine = self.engine
            task = Task { await engine.warmUp() }
            warming = task
        }

        await task.value
        isWarm = true
        warming = nil
    }

    /// Warm, or warming up since the app was last on screen; else warmed up now if the app isn't in the background.
    private func started() async throws {
        if isWarm {
            return
        }

        if warming == nil, !(await mayStart()) {
            throw SpeechEngineError.needsForeground
        }

        await warmUp()
    }

    /// A model loaded for the GPU is used only where the GPU is allowed; one loaded for the CPU works everywhere.
    private static func fits(_ loaded: Loaded, _ model: SpeechModelInfo, allowGPU: Bool) -> Bool {
        loaded.model.id == model.id && (!loaded.gpu || allowGPU)
    }

    func ensureLoaded(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
        try await started()
        while true {
            if let loaded, Self.fits(loaded, model, allowGPU: allowGPU) {
                return
            }

            if let flight = inFlight {
                if Self.fits(flight.key, model, allowGPU: allowGPU) {
                    try await flight.task.value
                    return
                }

                _ = try? await flight.task.value
                continue
            }

            let key = Loaded(model: model, gpu: allowGPU)
            let engine = self.engine
            let task = Task { try await engine.load(model, allowGPU: allowGPU) }
            inFlight = (key, task)
            let started = Date()
            let result = await task.result
            inFlight = nil
            switch result {
            case .success:
                loaded = key
                Log.speech.info(
                    "loaded \(model.id, privacy: .public) (gpu \(allowGPU)) in \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s")
                return
            case .failure(let error):
                loaded = nil
                Log.speech.error("couldn't load \(model.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
    }

    func unload() async {
        if let flight = inFlight {
            _ = try? await flight.task.value
        }

        if loaded != nil {
            loaded = nil
            await engine.unload()
        }
    }
}
