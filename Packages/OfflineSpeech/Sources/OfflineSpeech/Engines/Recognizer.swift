import Foundation

/// A loaded speech model, the same contract as ThumbFree's Recognizer (the Android app's Recognizer, the Windows app's
/// IRecognizer). `transcribe` runs on the engine's speech queue, one call at a time; `abort` may be called from any
/// thread, so a cancelled dictation never waits for a result nobody wants. On iOS each call also takes the job's own
/// `cancel` flag, so cancelling one dictation never aborts another call on the same model.
protocol Recognizer: AnyObject, Sendable {
    /// Raw text for 16 kHz mono audio, or nil if aborted, cancelled (`cancel` set) or closed. `preview` trades accuracy
    /// for speed where the engine can; `prompt` is a vocabulary hint only Whisper uses.
    func transcribe(_ samples16k: [Float], preview: Bool, prompt: String?, cancel: Flag?) throws -> String?

    /// Stops the call in progress (or throws its result away); later calls return nil until `resume`.
    func abort()

    func resume()

    /// Frees the model (C#'s `Dispose`); later calls return nil. Safe to call twice.
    func close()
}

extension Recognizer {
    func transcribe(_ samples16k: [Float], preview: Bool, prompt: String? = nil) throws -> String? {
        try transcribe(samples16k, preview: preview, prompt: prompt, cancel: nil)
    }
}

/// A model that hears the audio as it's recorded (English, live): a session gives the text so far while you speak,
/// instead of reading a whole piece of audio at once.
protocol LiveRecognizer: Recognizer {
    /// Speech queue: a new dictation. Close it (or call `LiveSession.finish`) when done. Throws `SpeechError.closed`
    /// once the model is closed.
    func startSession() throws -> any LiveSession
}

/// One dictation on a `LiveRecognizer`. `accept` and `finish` run on the speech queue; `finished` and `partial` can be
/// read from any thread.
protocol LiveSession: AnyObject {
    /// Phrases the model has settled, in order. Only ever grows.
    var finished: [String] { get }

    /// The words still being spoken, still changing.
    var partial: String { get }

    /// Adds 16 kHz audio (`Decoding.liveChunkSamples` at a time) and returns the text so far.
    @discardableResult
    func accept(_ chunk: [Float]) -> String

    /// Hears the audio to its end and returns every phrase in order. The session can't be used afterwards; calling it
    /// again returns the same phrases.
    @discardableResult
    func finish() -> [String]

    /// Stops without hearing the rest (cancel). Safe to call twice.
    func close()
}

/// Why a model couldn't be loaded or run.
enum SpeechError: Error, Equatable, LocalizedError {
    /// A file isn't there (C#'s FileNotFoundException): the message, and the path or name of the file.
    case notFound(String, String)

    /// An engine rejected a model, or a file isn't what it should be (C#'s InvalidDataException).
    case invalidData(String)

    /// The model was closed (C#'s ObjectDisposedException).
    case closed

    var errorDescription: String? {
        switch self {
        case let .notFound(message, _), let .invalidData(message): return message
        case .closed: return "The speech model was closed."
        }
    }
}
