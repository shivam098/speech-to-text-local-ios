import Foundation
import ThumbFreeCore

/// Finds speech in 16 kHz mono audio by its loudness, for cutting phrases at pauses while you speak (type as I
/// speak) and for "stop when I stop talking". The speech engines run their own detector (Silero) for transcription;
/// this one only has to find pauses, and works on the app side before any model is loaded.
public struct EnergyVAD: Sendable {
    public var sampleRate: Int
    public var frameMs: Int = 30
    /// Speech must be louder than this (dBFS)…
    public var minThresholdDb: Float = -50
    /// …and louder than the background by this much…
    public var marginDb: Float = 12
    /// …but never needs to be louder than this to count.
    public var maxThresholdDb: Float = -34
    /// Dips shorter than this inside speech don't split it.
    public var bridgeMs: Int = 210
    /// Shorter bursts (clicks, taps) aren't speech.
    public var minSpeechMs: Int = 120

    public init(sampleRate: Int = 16_000) {
        self.sampleRate = sampleRate
    }

    /// The speech regions, in seconds from the start of `samples`. A region still going at the end of the audio ends
    /// at the last loud frame.
    public func detect(_ samples: [Float]) -> [SpeechRegion] {
        let frame = max(1, sampleRate * frameMs / 1000)
        let count = samples.count / frame
        guard count > 0 else { return [] }
        var levels = [Float](repeating: -120, count: count)
        samples.withUnsafeBufferPointer { buffer in
            for i in 0..<count {
                var sum: Float = 0
                for j in (i * frame)..<((i + 1) * frame) {
                    sum += buffer[j] * buffer[j]
                }

                let rms = (sum / Float(frame)).squareRoot()
                levels[i] = rms > 1e-6 ? 20 * log10(rms) : -120
            }
        }

        let background = levels.sorted()[count / 10]
        let threshold = min(max(background + marginDb, minThresholdDb), maxThresholdDb)
        let bridge = max(1, bridgeMs / frameMs)
        let minFrames = max(1, minSpeechMs / frameMs)
        var regions: [SpeechRegion] = []
        var start: Int?
        var lastLoud = -1
        func close() {
            if let s = start, lastLoud + 1 - s >= minFrames {
                regions.append(SpeechRegion(start: seconds(s * frame), end: seconds((lastLoud + 1) * frame)))
            }

            start = nil
        }

        for i in 0..<count {
            if levels[i] >= threshold {
                if start == nil {
                    start = i
                }

                lastLoud = i
            } else if start != nil && i - lastLoud > bridge {
                close()
            }
        }

        close()
        return regions
    }

    /// Any speech at all.
    public func hasSpeech(_ samples: [Float]) -> Bool { !detect(samples).isEmpty }

    /// Seconds of silence since the last speech (all of it when there's none).
    public func trailingSilence(_ samples: [Float]) -> TimeInterval {
        let total = seconds(samples.count)
        guard let last = detect(samples).last else { return total }
        return max(0, total - last.end)
    }

    private func seconds(_ samples: Int) -> TimeInterval { Double(samples) / Double(sampleRate) }
}
