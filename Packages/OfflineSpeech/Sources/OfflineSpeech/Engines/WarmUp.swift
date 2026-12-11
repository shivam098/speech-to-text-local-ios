import whisper
import Dispatch
import Foundation
import os

/// ggml's one-time setup in a process (`DictationEngine.warmUp(allowGPU:)`): the device registry whisper.cpp makes
/// the first time it needs one, even for the CPU. Setting up a Metal device compiles ggml's shaders, commits a first
/// GPU command buffer (iOS 18 and later) and starts a thread that wakes every 5 ms for the rest of the process, and iOS
/// doesn't let an app in the background use the GPU. So the first caller decides, once per process: a caller that
/// allows the GPU (it's on screen) on an iPhone gets Metal; any other gets a registry with no Metal device, and Metal
/// is never touched in that process.
enum Ggml {
    /// Serial and of utility priority: what's queued after the setup runs once it has finished, and a `sync` from a
    /// thread of higher priority raises the setup's priority while it waits.
    private static let queue = DispatchQueue(label: "OfflineSpeech.ggml", qos: .utility)
    private static let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var started = false
        var gpuDevices: [String]?
        var runs = 0
    }

    /// A Whisper model can run on Metal here: on an iPhone, not in the Simulator (see `LoadedModel.usesGPU`).
    static let platformRunsMetal: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }()

    /// Starts the setup unless one has started: with Metal when `metal` (the caller allows the GPU) and the platform
    /// runs it, else for the CPU only.
    static func start(metal: Bool) {
        let first = state.withLock { state -> Bool in
            defer { state.started = true }
            return !state.started
        }

        guard first else { return }
        let withMetal = metal && platformRunsMetal
        queue.async { setUp(withMetal: withMetal) }
    }

    static func warmUp(metal: Bool, then done: (@Sendable () -> Void)?) {
        start(metal: metal)
        guard let done else { return }
        queue.async { DispatchQueue.global(qos: .utility).async(execute: done) }
    }

    /// Returns once the setup has finished, starting it as `start(metal:)` does if none has. Every whisper.cpp object
    /// is made after this.
    static func wait(metal: Bool) {
        start(metal: metal)
        queue.sync {}
    }

    /// Whether the setup gave ggml a Metal device; nil until it has run.
    static var metal: Bool? { state.withLock { $0.gpuDevices.map { !$0.isEmpty } } }

    /// The GPU devices in ggml's registry after the setup ("MTL0" with Metal), and none before it.
    static var gpuDevices: [String] { state.withLock { $0.gpuDevices ?? [] } }

    /// How many times the setup has run: 0, then 1.
    static var runs: Int { state.withLock { $0.runs } }

    private static func setUp(withMetal: Bool) {
        _ = quietWhisperLogs
        // No residency sets: with them (iOS 18 and later) ggml-metal keeps a thread that wakes every 5 ms for the rest
        // of the process (requesting residency 200 times a second for 3 minutes after each use), which an app kept
        // running in the background by a dictation session pays for in battery. Metal works without them, as on iOS 17.
        setenv("GGML_METAL_NO_RESIDENCY", "1", 0)
        if withMetal {
            _ = ggml_backend_dev_count()
        } else {
            withoutMetalDevices { _ = ggml_backend_dev_count() }
        }

        let gpus = (0..<ggml_backend_dev_count()).compactMap { index -> String? in
            let device = ggml_backend_dev_get(index)
            let type = ggml_backend_dev_type(device)
            guard type == GGML_BACKEND_DEVICE_TYPE_GPU || type == GGML_BACKEND_DEVICE_TYPE_IGPU else { return nil }
            return ggml_backend_dev_name(device).map { String(cString: $0) } ?? "GPU \(index)"
        }

        state.withLock { state in
            state.gpuDevices = gpus
            state.runs += 1
        }
    }

    /// Runs `body` with GGML_METAL_DEVICES=0, then puts the variable back as it was. ggml-metal makes that many Metal
    /// devices the first time it registers Metal (1 by default), and never again, so the registry `body` makes has
    /// none.
    private static func withoutMetalDevices(_ body: () -> Void) {
        let name = "GGML_METAL_DEVICES"
        let saved = getenv(name).map { String(cString: $0) }
        setenv(name, "0", 1)
        defer {
            if let saved {
                setenv(name, saved, 1)
            } else {
                unsetenv(name)
            }
        }

        body()
    }
}
