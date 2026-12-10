/// Decoding constants shared by the engines (ThumbFreeCore's `Decoding`).
enum Decoding {
    static let sampleRate = 16_000

    /// Whisper pieces are at most 14 s: inside a 768-frame encoder window, ~3x faster than the full 30 s window.
    static let maxPieceSamples = sampleRate * 14

    static let finalAudioContext = 768

    /// 100 ms: how much audio a live model gets at a time, as the app gives it while recording.
    static let liveChunkSamples = sampleRate / 10
}
