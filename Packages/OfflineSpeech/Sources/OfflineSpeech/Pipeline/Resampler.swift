import AVFoundation

/// Converts mono audio at any rate to the 16 kHz the models take, with Core Audio's band-limited converter (a plain
/// linear resampler would fold the microphone's 8–24 kHz into the speech band). Keeps its filter state between calls,
/// so a stream converts piece by piece without seams. Not thread-safe: one owner.
final class Resampler {
    let inputRate: Double
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat?
    private var ended = false

    init(inputRate: Double) throws {
        guard inputRate.isFinite, inputRate >= 1000 else {
            throw DictationError.engineFailure("Unsupported sample rate: \(inputRate) Hz.")
        }

        self.inputRate = inputRate
        if inputRate == Double(Decoding.sampleRate) {
            converter = nil
            inputFormat = nil
            outputFormat = nil
            return
        }

        guard let input = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
              let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(Decoding.sampleRate), channels: 1,
                interleaved: false),
              let converter = AVAudioConverter(from: input, to: output)
        else {
            throw DictationError.engineFailure("Can't convert audio at \(inputRate) Hz.")
        }

        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        converter.primeMethod = .none
        self.converter = converter
        inputFormat = input
        outputFormat = output
    }

    /// The whole of a recording at 16 kHz.
    static func convert(_ samples: [Float], from rate: Double) throws -> [Float] {
        let resampler = try Resampler(inputRate: rate)
        if resampler.converter == nil {
            return samples
        }

        return try resampler.process(samples) + resampler.flush()
    }

    /// The next piece of the signal at 16 kHz (the converter holds back a few samples until more come or `flush`).
    func process(_ samples: [Float]) throws -> [Float] {
        guard converter != nil else { return samples }
        return samples.isEmpty ? [] : try run(samples, end: false)
    }

    /// The samples held back, at the end of the signal. Nothing can follow.
    func flush() throws -> [Float] {
        guard converter != nil, !ended else { return [] }
        ended = true
        return try run([], end: true)
    }

    private func run(_ samples: [Float], end: Bool) throws -> [Float] {
        guard let converter, let inputFormat, let outputFormat, !ended || end else { return [] }
        var pending: AVAudioPCMBuffer?
        if !samples.isEmpty {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0]
            else { throw DictationError.engineFailure("Out of memory converting audio.") }

            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            pending = buffer
        }

        let ratio = Double(Decoding.sampleRate) / inputRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 2048
        var result: [Float] = []
        result.reserveCapacity(Int(capacity))
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw DictationError.engineFailure("Out of memory converting audio.")
            }

            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, inputStatus in
                if let buffer = pending {
                    pending = nil
                    inputStatus.pointee = .haveData
                    return buffer
                }

                inputStatus.pointee = end ? .endOfStream : .noDataNow
                return nil
            }

            if status == .error {
                throw DictationError.engineFailure(
                    "Couldn't convert the audio to 16 kHz: \(failure?.localizedDescription ?? "unknown error").")
            }

            if output.frameLength > 0, let channel = output.floatChannelData?[0] {
                result.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }

            // More output can be waiting only while the converter reports it has data.
            if status != .haveData {
                break
            }
        }

        return result
    }
}
