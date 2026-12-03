import Foundation

/// Why a model couldn't be loaded or a dictation couldn't be recognized.
public enum DictationError: Error, Sendable {
    /// A model file isn't there (or has the wrong size), or the model isn't in the catalog: the path, or the id.
    case modelMissing(String)

    /// An engine couldn't load a model or run it, no model is loaded, or the audio can't be read: what went wrong.
    case engineFailure(String)

    /// The task was cancelled, or `DictationStream.cancel()` was called.
    case cancelled

    /// The audio is longer than `TranscriptionOptions.maxSeconds`.
    case tooLong
}

extension DictationError: Equatable {}

extension DictationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .modelMissing(what): return "The speech model isn't installed (\(what))."
        case let .engineFailure(message): return message
        case .cancelled: return "Dictation was cancelled."
        case .tooLong: return "The dictation is too long."
        }
    }
}

extension DictationError {
    /// An error from the engines or the queue as the public error.
    static func from(_ error: Error) -> DictationError {
        switch error {
        case let error as DictationError: return error
        case let SpeechError.notFound(_, path): return .modelMissing(path)
        case let SpeechError.invalidData(message): return .engineFailure(message)
        case SpeechError.closed: return .engineFailure("The speech model was closed.")
        case is CancellationError: return .cancelled
        default: return .engineFailure(error.localizedDescription)
        }
    }
}
