import Foundation

/// The language a dictation is in. Hindi + English is typed in Roman letters ("Hinglish").
public enum DictationLanguage: String, Codable, CaseIterable, Sendable {
    case english, hindiEnglish
}

/// How a language's model trades speed for accuracy. Hindi + English has no live model: `live` gives its fast one, as
/// on the Mac.
public enum ModelTier: String, Codable, CaseIterable, Sendable {
    case fast, live, accurate
}

/// One of the offline speech models, as the Mac apps (ThumbFree, Voice Assistant) list them. Get them from
/// `SpeechModelCatalog`; a model decoded from elsewhere is only usable if its `id` is in the catalog.
public struct SpeechModel: Identifiable, Hashable, Codable, Sendable {
    /// ThumbFree's model id, such as "en-parakeet-110m".
    public let id: String

    /// The Mac's label, such as "English, accurate (slower; needs 6 GB+ memory)".
    public let label: String
    public let language: DictationLanguage
    public let tier: ModelTier

    /// The size of the model's own files in bytes (without the 0.9 MB voice activity model).
    public let approxBytes: Int64

    /// Text comes back word by word while you speak (the live model); other models re-read the newest audio every
    /// half second.
    public let streamsWordByWord: Bool

    init(
        id: String, label: String, language: DictationLanguage, tier: ModelTier, approxBytes: Int64,
        streamsWordByWord: Bool
    ) {
        self.id = id
        self.label = label
        self.language = language
        self.tier = tier
        self.approxBytes = approxBytes
        self.streamsWordByWord = streamsWordByWord
    }

    /// The model's files, relative to the models directory.
    public var files: [String] { spec?.files.map(\.path) ?? [] }

    /// Everything `SpeechModelCatalog.isInstalled` checks: `files`, plus the voice activity model when `needsVAD`.
    public var requiredFiles: [String] { needsVAD ? files + [SpeechModelCatalog.voiceActivityFile] : files }

    /// Physical memory (GB) the Mac apps ask for before offering the model; nil when any device will do. Compare it
    /// with `ProcessInfo.processInfo.physicalMemory`.
    public var recommendedMemoryGB: Int? { spec?.recommendedMemoryGB }

    /// The model uses the Silero voice activity model to cut long audio at pauses and to skip silence. The live model
    /// hears the audio as it comes and needs none.
    public var needsVAD: Bool { spec.map { !$0.engine.isLive } ?? false }

    /// Words from `TranscriptionOptions.vocabulary` are given to the model as a prompt, not only corrected afterwards
    /// (the accurate Hindi + English model, as on the Mac).
    public var usesVocabularyPrompt: Bool { spec?.promptVocabulary ?? false }

    var spec: ModelSpec? { ModelSpec.byID[id] }
}

/// The five offline models: English fast, live and accurate; Hindi + English fast and accurate.
public enum SpeechModelCatalog {
    /// NVIDIA Parakeet TDT 110M (sherpa-onnx).
    public static let englishFast = ModelSpec.englishFast.model

    /// Apple's on-device dictation model (iOS 26 and later; part of iOS, not the app): types as you speak.
    public static let englishLive = ModelSpec.englishLive.model

    /// NVIDIA Parakeet TDT 0.6B v2 (sherpa-onnx).
    public static let englishAccurate = ModelSpec.englishAccurate.model

    /// Oriserve Whisper-Hindi2Hinglish-Swift, q8 (whisper.cpp).
    public static let hindiEnglishFast = ModelSpec.hinglishFast.model

    /// Oriserve Whisper-Hindi2Hinglish-Apex, q8 (whisper.cpp).
    public static let hindiEnglishAccurate = ModelSpec.hinglishAccurate.model

    /// In the Mac's order: English, English live, Hindi + English, then the two accurate models.
    public static let all: [SpeechModel] = ModelSpec.all.map(\.model)

    /// The Silero voice activity model (ggml), relative to the models directory.
    public static let voiceActivityFile = ModelSpec.vad.path

    /// The model for a language and tier. Hindi + English has no live model, so `live` gives its fast one, as on the
    /// Mac.
    public static func model(language: DictationLanguage, tier: ModelTier) -> SpeechModel {
        switch (language, tier) {
        case (.english, .fast): return englishFast
        case (.english, .live): return englishLive
        case (.english, .accurate): return englishAccurate
        case (.hindiEnglish, .fast), (.hindiEnglish, .live): return hindiEnglishFast
        case (.hindiEnglish, .accurate): return hindiEnglishAccurate
        }
    }

    /// The catalog's model with this id, if any.
    public static func model(id: String) -> SpeechModel? { ModelSpec.byID[id]?.model }

    /// Whether `requiredFiles` are all in `directory` with their exact sizes (a quick check; the scripts verify
    /// SHA-256 when they fetch and bundle the files). For the live model, which is part of iOS, whether this iOS has
    /// it (iOS 26 and later). False for a model that isn't in the catalog.
    public static func isInstalled(_ model: SpeechModel, in directory: URL) -> Bool {
        guard let spec = model.spec else { return false }
        if spec.engine == .appleDictation {
            return ModelSpec.appleDictationAvailable
        }

        return model.requiredFiles.allSatisfy { ModelSpec.hasFile($0, in: directory) }
    }

    /// The installed models in `directory`, in catalog order.
    public static func installed(in directory: URL) -> [SpeechModel] {
        all.filter { isInstalled($0, in: directory) }
    }

    /// The models bundled with the app by `scripts/bundle-models.sh`: `<main bundle>/Models`. From an app extension
    /// (`<App>.app/PlugIns/<Ext>.appex`), the containing app's `Models` folder. Nil when there is none.
    public static var bundledModelsDirectory: URL? {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Models", isDirectory: true))
        }

        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "appex" {
            let app = bundle.deletingLastPathComponent().deletingLastPathComponent()
            if app.pathExtension == "app" {
                candidates.append(app.appendingPathComponent("Models", isDirectory: true))
            }
        }

        return candidates.first { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }
}

/// The engine that runs a model.
enum EngineKind: Sendable {
    case whisper, parakeet

    /// Apple's on-device dictation model (`AppleDictationRecognizer`): part of iOS, not files in the app.
    case appleDictation

    /// Hears the audio as it comes and gives the text word by word (English, live).
    var isLive: Bool { self == .appleDictation }
}

/// One file of a model: where it goes in the models directory, its SHA-256 and size, and where it's downloaded from.
/// `scripts/models.tsv` has the same table (a test keeps them equal).
struct ModelFileSpec: Equatable, Sendable {
    let path: String
    let sha256: String
    let bytes: Int64
    let url: String
}

/// A model as ThumbFree's `ModelCatalog` (thumbfree-mac Sources/ThumbFreeCore/Models.swift) describes it: the same
/// ids, labels, files, hashes and download URLs. English, live is the exception: Apple's dictation model, built into
/// iOS, instead of ThumbFree's bundled streaming model.
struct ModelSpec: Sendable {
    let id: String
    let label: String
    let language: DictationLanguage
    let tier: ModelTier
    let engine: EngineKind
    let files: [ModelFileSpec]
    var recommendedMemoryGB: Int?
    var promptVocabulary = false

    var model: SpeechModel {
        SpeechModel(
            id: id, label: label, language: language, tier: tier, approxBytes: files.reduce(0) { $0 + $1.bytes },
            streamsWordByWord: engine.isLive)
    }

    /// The longest piece of audio the model gets at once: 14 s for Whisper (its encoder window as set up here), 30 s
    /// for Parakeet.
    var maxPieceSamples: Int { engine == .whisper ? Decoding.maxPieceSamples : Decoding.sampleRate * 30 }

    /// Where a sherpa-onnx model's files are (they share a folder); a Whisper model is its one file. A model with no
    /// files (the live model) has `directory`.
    func path(in directory: URL) -> URL {
        guard let file = files.first else { return directory }
        let first = directory.appendingPathComponent(file.path)
        return engine == .whisper ? first : first.deletingLastPathComponent()
    }

    /// iOS 26 and later have Apple's on-device dictation model for apps (`SpeechAnalyzer`).
    static var appleDictationAvailable: Bool {
        if #available(iOS 26.0, *) {
            return true
        }

        return false
    }

    static func hasFile(_ path: String, in directory: URL) -> Bool {
        guard let file = byPath[path] else { return false }
        let url = directory.appendingPathComponent(path)
        return Files.regularFileSize(url.path) == file.bytes
    }

    private static let thumbfree = "https://github.com/shivam098/thumbfree-mac/releases/download"
    private static let voiceAssistant = "https://github.com/shivam098/windows-voice-assistant/releases/download"
    private static let parakeet06B =
        "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/resolve/84b478d541cdbf0c296a7ab5f1e20a6f8f998114"

    static let englishFast = ModelSpec(
        id: "en-parakeet-110m",
        label: "English",
        language: .english,
        tier: .fast,
        engine: .parakeet,
        files: [
            ModelFileSpec(
                path: "parakeet-tdt-110m/encoder.int8.onnx",
                sha256: "0f35509ddeb9b39002fb077d979a9fe74f06eb0bc4dd5c34f512f82e5111d657", bytes: 131_113_202,
                url: "\(thumbfree)/models-parakeet-110m-1/encoder.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-110m/decoder.int8.onnx",
                sha256: "f7c331c5504c2e593c76ed22b728e3f554af6c4a383dde862e719ced08b1da19", bytes: 3_955_863,
                url: "\(thumbfree)/models-parakeet-110m-1/decoder.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-110m/joiner.int8.onnx",
                sha256: "bf7dff69e9f2cdbe9943d70da358f38b361c115ba0105bae7e908e0d6ec782f6", bytes: 1_411_403,
                url: "\(thumbfree)/models-parakeet-110m-1/joiner.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-110m/tokens.txt",
                sha256: "450e56bd2f036fe5b6aa821865838cc5aa9d8b0106134ce9a9ba0664abe6cd10", bytes: 9_953,
                url: "\(thumbfree)/models-parakeet-110m-1/tokens.txt"),
        ])

    static let englishLive = ModelSpec(
        id: "en-apple-live",
        label: "English, live (types as you speak)",
        language: .english,
        tier: .live,
        engine: .appleDictation,
        files: [])

    static let englishAccurate = ModelSpec(
        id: "en-parakeet-0.6b",
        label: "English, accurate (slower; needs 6 GB+ memory)",
        language: .english,
        tier: .accurate,
        engine: .parakeet,
        files: [
            ModelFileSpec(
                path: "parakeet-tdt-0.6b-v2/encoder.int8.onnx",
                sha256: "92a10bd9c23936ea0566c29f963bc57c2a5df4261b6a8921c39abea66557ca8b", bytes: 652_282_309,
                url: "\(parakeet06B)/encoder.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-0.6b-v2/decoder.int8.onnx",
                sha256: "4d097bae3bac5c96018d5293ba39f1b657296102b142affda40378f38b020f41", bytes: 7_257_753,
                url: "\(parakeet06B)/decoder.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-0.6b-v2/joiner.int8.onnx",
                sha256: "77a29f3e5ac7d37074e0af465391b80f314015d5b97f0f90c6c7767f1d56f428", bytes: 1_739_080,
                url: "\(parakeet06B)/joiner.int8.onnx"),
            ModelFileSpec(
                path: "parakeet-tdt-0.6b-v2/tokens.txt",
                sha256: "ec182b70dd42113aff6c5372c75cac58c952443eb22322f57bbd7f53977d497d", bytes: 9_384,
                url: "\(parakeet06B)/tokens.txt"),
        ],
        recommendedMemoryGB: 6)

    static let hinglishFast = ModelSpec(
        id: "hinglish-swift",
        label: "Hindi + English (typed in Roman letters)",
        language: .hindiEnglish,
        tier: .fast,
        engine: .whisper,
        files: [
            ModelFileSpec(
                path: "ggml-hinglish-swift-q8_0.bin",
                sha256: "0cf6e7077971d9aa43963b04bf764a47600e873f7e0f3f0f9742323560171245", bytes: 81_768_585,
                url: "\(voiceAssistant)/models-hinglish-swift-1/ggml-hinglish-swift-q8_0.bin"),
        ])

    static let hinglishAccurate = ModelSpec(
        id: "hinglish-apex",
        label: "Hindi + English, accurate (much slower; needs 8 GB+ memory)",
        language: .hindiEnglish,
        tier: .accurate,
        engine: .whisper,
        files: [
            ModelFileSpec(
                path: "ggml-hinglish-apex-q8_0.bin",
                sha256: "0b4324d2c1ad64f20883ee7fcd5d2bb0a8466287dc70d74bc47066200c28c719", bytes: 874_188_075,
                url: "\(voiceAssistant)/models-hinglish-apex-1/ggml-hinglish-apex-q8_0.bin"),
        ],
        recommendedMemoryGB: 8,
        promptVocabulary: true)

    /// Silero VAD v6.2.0 for whisper.cpp, used with every model but the live one.
    static let vad = ModelFileSpec(
        path: "ggml-silero-v6.2.0.bin",
        sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987", bytes: 885_098,
        url: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin")

    /// The Mac's order: English, English live, Hindi + English, then the accurate ones.
    static let all = [englishFast, englishLive, hinglishFast, englishAccurate, hinglishAccurate]

    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    private static let byPath = Dictionary(uniqueKeysWithValues: (all.flatMap(\.files) + [vad]).map { ($0.path, $0) })
}
