import Foundation
import ThumbFreeCore

/// What a dictation is spoken in. The raw values are the offline engine's (`OfflineSpeech.DictationLanguage`), so the
/// two map one to one; the names differ so the app's one file that imports the engine sees no clash.
public enum SpeechLanguage: String, Codable, CaseIterable, Sendable {
    case english
    case hindiEnglish

    public var title: String {
        switch self {
        case .english: return "English"
        case .hindiEnglish: return "Hindi + English"
        }
    }

    /// For the keyboard's language key.
    public var shortTitle: String {
        switch self {
        case .english: return "EN"
        case .hindiEnglish: return "HI+EN"
        }
    }

    /// The other one: the keyboard's language key switches between the two, as the Mac's hotkey does.
    public var toggled: SpeechLanguage { self == .english ? .hindiEnglish : .english }

    /// The tiers this language has models for. Hindi + English has no streaming model (as on the Mac).
    public var tiers: [SpeechTier] {
        switch self {
        case .english: return [.fast, .live, .accurate]
        case .hindiEnglish: return [.fast, .accurate]
        }
    }
}

/// Which of a language's models: the engine's `ModelTier`, by raw value.
public enum SpeechTier: String, Codable, CaseIterable, Sendable {
    case fast
    case live
    case accurate

    public var title: String {
        switch self {
        case .fast: return "Fast"
        case .live: return "Live"
        case .accurate: return "Accurate"
        }
    }
}

/// A speech model as the app shows it. Filled from the engine's catalog (`SpeechModelCatalog.all`), or from
/// `SpeechModelInfo.placeholderCatalog` while the app runs on the stub engine.
public struct SpeechModelInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let label: String
    public let language: SpeechLanguage
    public let tier: SpeechTier
    public let approxBytes: Int64
    /// A streaming model: the preview grows word by word.
    public let streamsWordByWord: Bool

    public init(
        id: String,
        label: String,
        language: SpeechLanguage,
        tier: SpeechTier,
        approxBytes: Int64,
        streamsWordByWord: Bool
    ) {
        self.id = id
        self.label = label
        self.language = language
        self.tier = tier
        self.approxBytes = approxBytes
        self.streamsWordByWord = streamsWordByWord
    }

    /// "82 MB".
    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: approxBytes, countStyle: .file)
    }

    /// The Mac's models and labels (ThumbFreeCore `ModelCatalog`), shown until the offline engine is built in.
    public static let placeholderCatalog: [SpeechModelInfo] = SpeechLanguage.allCases.flatMap { language in
        language.tiers.map { tier in
            let spec = ModelCatalog.forLanguage(
                language == .english ? .english : .hinglish,
                tier == .fast ? .standard : tier == .live ? .live : .accurate)
            return SpeechModelInfo(
                id: spec.id, label: spec.label, language: language, tier: tier, approxBytes: spec.bytes,
                streamsWordByWord: spec.streaming)
        }
    }
}
