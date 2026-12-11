import DictationStatusKit
import Foundation
import ThumbFreeCore

/// What a dictation is spoken in. The raw values are the offline engine's (`OfflineSpeech.DictationLanguage`), so the
/// two map one to one; the names differ so the app's one file that imports the engine sees no clash.
public typealias SpeechLanguage = DictationStatusKit.SpeechLanguage

extension SpeechLanguage {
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

/// A speech model as the app shows it, filled from the engine's catalog (`SpeechModelCatalog.all`).
public struct SpeechModelInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let label: String
    public let language: SpeechLanguage
    public let tier: SpeechTier
    public let approxBytes: Int64
    /// A streaming model: the preview grows word by word.
    public let streamsWordByWord: Bool
    /// The memory the Mac's label asks for (6 GB for English accurate, 8 GB for Hindi + English accurate).
    public let recommendedMemoryGB: Int?

    /// Only whisper.cpp, under the Hindi + English models, can run on the GPU (Metal); the English models run on the
    /// CPU, or in iOS (English, live).
    public var canUseGPU: Bool { language == .hindiEnglish }

    public init(
        id: String,
        label: String,
        language: SpeechLanguage,
        tier: SpeechTier,
        approxBytes: Int64,
        streamsWordByWord: Bool,
        recommendedMemoryGB: Int? = nil
    ) {
        self.id = id
        self.label = label
        self.language = language
        self.tier = tier
        self.approxBytes = approxBytes
        self.streamsWordByWord = streamsWordByWord
        self.recommendedMemoryGB = recommendedMemoryGB
    }

    /// "82 MB".
    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: approxBytes, countStyle: .file)
    }

    /// Hindi + English, accurate: seconds per read on the CPU, too slow to re-read while you speak. The fast model's
    /// reading is the preview, nothing is typed as you speak, and the whole dictation is read once when it's stopped.
    public var readsOnceAtTheEnd: Bool {
        language == .hindiEnglish && tier == .accurate
    }

    /// The memory advice when this iPhone has less (`physicalMemory` in bytes): "Needs 8 GB+ memory; this iPhone
    /// has 6 GB."
    public func memoryWarning(physicalMemory: UInt64) -> String? {
        guard let needed = recommendedMemoryGB else { return nil }
        // An "8 GB" iPhone reports about 7.98 billion bytes (7.4 GiB).
        let gigabytes = Int((Double(physicalMemory) / 1_000_000_000).rounded())
        guard gigabytes < needed else { return nil }
        return "Needs \(needed) GB+ memory; this iPhone has \(gigabytes) GB."
    }

    /// The Mac's models and labels (ThumbFreeCore `ModelCatalog`), for the tests' stand-in engine.
    public static let placeholderCatalog: [SpeechModelInfo] = SpeechLanguage.allCases.flatMap { language in
        language.tiers.map { tier in
            let spec = ModelCatalog.forLanguage(
                language == .english ? .english : .hinglish,
                tier == .fast ? .standard : tier == .live ? .live : .accurate)
            return SpeechModelInfo(
                id: spec.id, label: spec.label, language: language, tier: tier, approxBytes: spec.bytes,
                streamsWordByWord: spec.streaming,
                recommendedMemoryGB: tier == .accurate ? (language == .english ? 6 : 8) : nil)
        }
    }
}
