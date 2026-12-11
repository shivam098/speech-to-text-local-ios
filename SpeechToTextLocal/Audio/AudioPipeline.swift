import AVFoundation
import DictationKit
import os

/// The audio a dictation is recorded into: 16 kHz mono samples, appended on the audio thread and read by the
/// recorder while it's still being recorded.
final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private let maxSamples: Int
    private var released = false

    /// Audio past `maxSeconds` is dropped (the session finishes a dictation at its length limit anyway).
    init(maxSeconds: Double) {
        maxSamples = Int(maxSeconds * 16_000)
        samples.reserveCapacity(16_000 * 30)
    }

    func append(_ chunk: [Float]) {
        lock.withLock {
            guard !released else { return }
            let room = maxSamples - samples.count
            if room > 0 {
                samples += room >= chunk.count ? chunk : Array(chunk.prefix(room))
            }
        }
    }

    var count: Int { lock.withLock { samples.count } }

    func samples(from start: Int, to end: Int? = nil) -> [Float] {
        lock.withLock {
            let upper = min(end ?? samples.count, samples.count)
            let lower = min(max(0, start), upper)
            return Array(samples[lower..<upper])
        }
    }

    var all: [Float] { lock.withLock { samples } }

    /// The dictation is over: its audio is freed, and nothing more is kept.
    func release() {
        lock.withLock {
            released = true
            samples = []
        }
    }
}

/// Where the audio thread's samples go: the dictation being recorded, if any. Also measures the level.
final class SampleTap: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: SampleBuffer?
    private var lastLevelAt: CFTimeInterval = 0
    private var peak: Float = 0
    /// About 10 times a second, on the main thread: 0 (silence) to 1 (loud speech).
    var onLevel: (@Sendable (Float) -> Void)?

    func attach(_ buffer: SampleBuffer) {
        lock.withLock { self.buffer = buffer }
    }

    func detach(_ buffer: SampleBuffer? = nil) {
        lock.withLock {
            if buffer == nil || self.buffer === buffer {
                self.buffer = nil
            }
        }
    }

    var isRecording: Bool { lock.withLock { buffer != nil } }

    /// On the audio thread. With no dictation attached (an idle session) nothing is done: no level, no main-thread
    /// wake-up, nothing kept.
    func deliver(_ chunk: [Float]) {
        guard !chunk.isEmpty, let target = lock.withLock({ buffer }) else { return }
        var sum: Float = 0
        for sample in chunk {
            sum += sample * sample
        }

        let rms = (sum / Float(chunk.count)).squareRoot()
        let level = Self.meterLevel(rms: rms)
        let now = ProcessInfo.processInfo.systemUptime
        let report: Float? = lock.withLock {
            peak = max(peak, level)
            guard now - lastLevelAt >= 0.1 else { return nil }
            lastLevelAt = now
            defer { peak = 0 }
            return peak
        }

        target.append(chunk)
        if let report, let onLevel {
            DispatchQueue.main.async { onLevel(report) }
        }
    }

    /// -55 dBFS (silence) to -12 dBFS (loud speech) as 0 to 1.
    static func meterLevel(rms: Float) -> Float {
        let db = 20 * log10(max(rms, 1e-7))
        return min(1, max(0, (db + 55) / 43))
    }
}

enum AudioInputError: LocalizedError {
    case noInput
    case unreadable(String)
    /// The input may not open now (`AudioPipeline.inputBlocked` says why).
    case notAllowed(String)

    var errorDescription: String? {
        switch self {
        case .noInput: return "No microphone is available."
        case .unreadable(let name): return "Couldn't read the test audio \(name)."
        case .notAllowed(let reason): return reason
        }
    }
}

/// A source of 16 kHz mono audio.
protocol AudioSource: AnyObject {
    /// The real microphone (a test file isn't).
    var usesMicrophone: Bool { get }
    var isRunning: Bool { get }
    func start(into tap: SampleTap) throws
    func stop()
    /// Before each dictation: a test file starts over.
    func rewind()
}

/// Whether the microphone's tap was idle (no dictation attached) at its last buffer. Only the audio thread uses it.
private final class IdleGate: @unchecked Sendable {
    var idle = true
}

/// The microphone, through AVAudioEngine, converted to 16 kHz mono. Restarted when the route changes (headphones in
/// or out); `onInputLost` (on the main thread) says when that fails.
final class MicrophoneSource: AudioSource {
    let usesMicrophone = true
    private var engine = AVAudioEngine()
    private var tap: SampleTap?
    private var observer: NSObjectProtocol?
    var onInputLost: ((String) -> Void)?
    /// Why the microphone may not open again after a route change, if it may not (it's then lost).
    var restartBlocked: () -> String? = { nil }
    private static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    var isRunning: Bool { engine.isRunning }

    func start(into tap: SampleTap) throws {
        self.tap = tap
        try startEngine()
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, (note.object as? AVAudioEngine) === self.engine, self.tap != nil else { return }
                Log.audio.info("audio route changed: restarting the microphone")
                if let reason = self.restartBlocked() {
                    Log.audio.error("the microphone may not restart: \(reason, privacy: .public)")
                    self.engine.inputNode.removeTap(onBus: 0)
                    self.engine.stop()
                    self.onInputLost?(reason)
                    return
                }

                do {
                    try self.startEngine()
                } catch {
                    Log.audio.error("the microphone didn't restart: \(error.localizedDescription, privacy: .public)")
                    self.onInputLost?(error.localizedDescription)
                }
            }
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: Self.format) else {
            throw AudioInputError.noInput
        }

        let tap = self.tap
        let gate = IdleGate()
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            // An idle session keeps the microphone on (that keeps the app ready in the background), but converts and
            // measures nothing until a dictation is attached.
            guard let tap, tap.isRecording else {
                gate.idle = true
                return
            }

            if gate.idle {
                // The audio from before the idle time isn't joined to this dictation's.
                gate.idle = false
                converter.reset()
            }

            guard let samples = Self.convert(buffer, with: converter) else { return }
            tap.deliver(samples)
        }

        engine.prepare()
        try engine.start()
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> [Float]? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }

            given = true
            status.pointee = .haveData
            return buffer
        }

        guard error == nil, let data = output.floatChannelData, output.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }

    func stop() {
        tap = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func rewind() {}
}

#if DEBUG
/// DEBUG only: plays a sound file into the session instead of the microphone, in real time, so the whole loop (the
/// keyboard, the session, the models) can be tested again and again with the same speech (the simulator has no
/// microphone of its own). After the file, silence. A silent player keeps the audio session, and so the app in the
/// background, running as the microphone would.
final class FileAudioSource: AudioSource {
    let usesMicrophone = false
    private let samples: [Float]
    private var position = 0
    private let queue = DispatchQueue(label: "com.speechtotextlocal.file-audio")
    private var timer: DispatchSourceTimer?
    private let keepAlive = AVAudioEngine()
    private var silence: AVAudioSourceNode?
    private let lock = NSLock()
    let name: String

    init(url: URL) throws {
        name = url.lastPathComponent
        samples = try Self.decode(url)
    }

    var isRunning: Bool { timer != nil }

    static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw AudioInputError.unreadable(url.lastPathComponent)
        }

        try file.read(into: input)
        let ratio = target.sampleRate / file.processingFormat.sampleRate
        guard let output = AVAudioPCMBuffer(
            pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(input.frameLength) * ratio + 1024)) else {
            throw AudioInputError.unreadable(url.lastPathComponent)
        }

        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .endOfStream
                return nil
            }

            given = true
            status.pointee = .haveData
            return input
        }

        guard error == nil, let data = output.floatChannelData else {
            throw AudioInputError.unreadable(url.lastPathComponent)
        }

        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }

    func start(into tap: SampleTap) throws {
        if silence == nil {
            let node = AVAudioSourceNode { isSilence, _, frameCount, audioBufferList in
                isSilence.pointee = true
                for buffer in UnsafeMutableAudioBufferListPointer(audioBufferList) {
                    if let data = buffer.mData {
                        memset(data, 0, Int(buffer.mDataByteSize))
                    }
                }

                return noErr
            }

            keepAlive.attach(node)
            keepAlive.connect(node, to: keepAlive.mainMixerNode, format: nil)
            silence = node
        }

        keepAlive.prepare()
        try keepAlive.start()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self, tap] in
            // As the microphone's: nothing is read while no dictation is attached (each one starts the file over).
            guard let self, tap.isRecording else { return }
            tap.deliver(self.next(1_600))
        }

        timer.resume()
        self.timer = timer
    }

    private func next(_ count: Int) -> [Float] {
        lock.withLock {
            guard position < samples.count else { return [Float](repeating: 0, count: count) }
            let end = min(samples.count, position + count)
            var chunk = Array(samples[position..<end])
            position = end
            if chunk.count < count {
                chunk += [Float](repeating: 0, count: count - chunk.count)
            }

            return chunk
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        keepAlive.stop()
    }

    func rewind() {
        lock.withLock { position = 0 }
    }
}
#endif

/// The audio session and the input: on for a flow session (which keeps the app running in the background, as a voice
/// recorder does) or a dictation in the app; interruptions (a call, Siri) are reported.
@MainActor
final class AudioPipeline {
    enum Interruption {
        case began
        case ended(shouldResume: Bool)
        case servicesReset
        /// The microphone stopped on its own: it couldn't be restarted after the route changed.
        case inputLost(String)
    }

    let tap = SampleTap()
    private(set) var source: AudioSource?
    var onInterruption: ((Interruption) -> Void)?
    /// Asked each time the input would open (`start`, `restart`, the microphone after a route change): why it may not
    /// now, if it may not.
    var inputBlocked: () -> String? = { nil }
    private var observers: [NSObjectProtocol] = []

    var isRunning: Bool { source?.isRunning == true }
    var usesTestAudio: Bool { source.map { !$0.usesMicrophone } ?? (Self.testAudioURL != nil) }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            MainActor.assumeIsolated {
                self?.onInterruption?(type == .began ? .began : .ended(shouldResume: options.contains(.shouldResume)))
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.source = nil
                self?.onInterruption?(.servicesReset)
            }
        })
    }

    /// The test file the app was told to use instead of the microphone (DEBUG builds only): the launch argument
    /// `-DebugAudioFile <path>`, else the setting in the App Group.
    static var testAudioURL: URL? {
        #if DEBUG
        let path = UserDefaults.standard.string(forKey: "DebugAudioFile") ?? SettingsStore.shared.debugAudioFile
        guard let path, !path.isEmpty else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : FlowPaths.shared.debugAudio.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
        #else
        return nil
        #endif
    }

    /// The audio session's I/O buffer: dictation needs no low latency (the words show at pauses), and a longer buffer
    /// wakes the audio thread several times less often, for as long as a session keeps the microphone on. iOS may
    /// round it to what the route allows.
    static let ioBufferDuration: TimeInterval = 0.1

    /// Turns the audio session and the input on (if they aren't).
    func start() throws {
        if isRunning {
            return
        }

        // One that stopped on its own (an interruption, a lost input) is replaced.
        source?.stop()
        source = nil
        if let reason = inputBlocked() {
            throw AudioInputError.notAllowed(reason)
        }

        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredIOBufferDuration(Self.ioBufferDuration)
        #if DEBUG
        if let url = Self.testAudioURL {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let file = try FileAudioSource(url: url)
            try file.start(into: tap)
            source = file
            Log.audio.info("test audio \(file.name, privacy: .public) instead of the microphone")
            return
        }
        #endif

        try session.setCategory(
            .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let mic = MicrophoneSource()
        mic.onInputLost = { [weak self] reason in
            MainActor.assumeIsolated { self?.onInterruption?(.inputLost(reason)) }
        }
        mic.restartBlocked = { [weak self] in
            MainActor.assumeIsolated { self?.inputBlocked() }
        }

        try mic.start(into: tap)
        source = mic
    }

    /// Before a dictation.
    func rewind() {
        source?.rewind()
    }

    func stop() {
        tap.detach()
        source?.stop()
        source = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// After an interruption: on again, if the system lets it.
    func restart() throws {
        source?.stop()
        source = nil
        try start()
    }
}

enum Log {
    static let flow = Logger(subsystem: "com.speechtotextlocal.app", category: "flow")
    static let audio = Logger(subsystem: "com.speechtotextlocal.app", category: "audio")
    static let speech = Logger(subsystem: "com.speechtotextlocal.app", category: "speech")
}
