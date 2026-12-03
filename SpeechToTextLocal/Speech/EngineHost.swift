import DictationKit
import Foundation

/// Keeps one model loaded in the engine: loads the one a dictation needs (once, however many ask at a time) and
/// reloads it on the CPU when the app may be in the background, where iOS doesn't allow GPU work.
actor EngineHost {
    struct Loaded: Equatable {
        let model: SpeechModelInfo
        let gpu: Bool
    }

    nonisolated let engine: SpeechEngine
    private(set) var loaded: Loaded?
    private var inFlight: (key: Loaded, task: Task<Void, Error>)?

    init(engine: SpeechEngine) {
        self.engine = engine
    }

    /// A model loaded for the GPU is used only where the GPU is allowed; one loaded for the CPU works everywhere.
    private static func fits(_ loaded: Loaded, _ model: SpeechModelInfo, allowGPU: Bool) -> Bool {
        loaded.model.id == model.id && (!loaded.gpu || allowGPU)
    }

    func ensureLoaded(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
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
