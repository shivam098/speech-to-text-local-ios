import Foundation

/// A stretch of speech, in seconds from the start of the audio (C#'s `(TimeSpan Start, TimeSpan End)`), as a
/// voice-activity detector finds it.
struct SpeechRegion: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval

    init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }
}
