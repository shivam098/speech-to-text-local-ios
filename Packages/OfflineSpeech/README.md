# OfflineSpeech

Offline dictation for the iPhone app: the five dictation models of the Mac's Voice Assistant (built on ThumbFree), run
on the device with no network. English fast, live and accurate run on sherpa-onnx with ONNX Runtime. Hindi + English
fast and accurate run on whisper.cpp, and write Hindi in Roman letters. The text goes through the Mac's
DictationFormatter and smart formatting. The library is `OfflineSpeech`, for iOS 17 and later.

## Models

| `SpeechModel` | id | Label (as on the Mac) | Engine | Size | Set |
|---|---|---|---|---|---|
| `englishFast` (english, fast) | en-parakeet-110m | English | NVIDIA Parakeet TDT 110M, int8, sherpa-onnx | 136 MB | small |
| `englishLive` (english, live) | en-apple-live | English, live (types as you speak) | Apple's on-device dictation model (`DictationTranscriber` with `SpeechAnalyzer`, iOS 26+); `streamsWordByWord` | — (part of iOS) | — |
| `englishAccurate` (english, accurate) | en-parakeet-0.6b | English, accurate (slower; needs 6 GB+ memory) | Parakeet TDT 0.6B v2, int8, sherpa-onnx | 661 MB | all |
| `hindiEnglishFast` (hindiEnglish, fast; also hindiEnglish + live) | hinglish-swift | Hindi + English (typed in Roman letters) | Whisper base fine-tune (Oriserve Hindi2Hinglish Swift), q8_0, whisper.cpp | 82 MB | small |
| `hindiEnglishAccurate` (hindiEnglish, accurate) | hinglish-apex | Hindi + English, accurate (much slower; needs 8 GB+ memory) | Whisper large-v3-turbo fine-tune (Hindi2Hinglish Apex), q8_0, whisper.cpp; vocabulary prompt | 874 MB | all |
| voice activity (`SpeechModelCatalog.voiceActivityFile`) | silero-vad | — | Silero VAD v6.2.0, whisper.cpp | 0.9 MB | small |

Every model except the live one needs the voice activity model. It splits long audio at pauses into pieces the model
takes (up to 14 s for Whisper, 30 s for Parakeet), and it ends phrases for live typing. `scripts/models.tsv` lists
every file with its URL, SHA-256 and size, and a test keeps that table and `SpeechModel.swift` the same.
`recommendedMemoryGB` (6 and 8) is the advice in the Mac's labels: hide or warn about the accurate models on iPhones
with less (`ProcessInfo.processInfo.physicalMemory`).

## From a fresh clone

```sh
scripts/fetch-engines.sh             # iOS xcframeworks into Packages/OfflineSpeech/Engines (gitignored)
scripts/fetch-models.sh [all|small]  # models into ModelCache/ (gitignored): 1.8 GB, or 300 MB without the accurate two
scripts/make-test-audio.sh           # only for the tests: speech clips made with macOS `say`
```

- `fetch-engines.sh` downloads whisper.cpp 1.9.5 (release b5454) and sherpa-onnx 2.0.1 with ONNX Runtime 1.28.2. Both
  are upstream releases pinned by SHA-256. It keeps their `ios-arm64` and `ios-arm64_x86_64-simulator` slices.
  Packaging adds a required-reason manifest to the Sherpa framework (it checks model file metadata), resealing its
  local ad-hoc signature without changing the recognition code. The pins are also in `Engines/PINS`.
- `fetch-models.sh` clones a model from the Mac apps' model folders when a copy there has the right SHA-256. Otherwise
  it downloads the model. Either way it verifies every file.
- Both scripts are safe to run while another run is going, as when two builds start at once. Runs take turns on a lock
  (`ModelCache/.lock`, `build/engines/.lock`) and work in folders of their own. Files are moved into place only once
  verified, and `Engines/` only once complete.

SwiftPM can't resolve the package until the engines are there.

## In the app

In XcodeGen's project.yml, link the package to the **app target only**:

```yaml
packages:
  OfflineSpeech:
    path: Packages/OfflineSpeech
targets:
  <App>:
    dependencies:
      - package: OfflineSpeech
    settings:
      base:
        ENABLE_USER_SCRIPT_SANDBOXING: NO   # bundle-models.sh reads ModelCache/ and writes into the app
        STT_MODEL_SET: all                  # or small (no accurate models), or none
    postBuildScripts:
      - name: Bundle speech models
        script: '"${SRCROOT}/scripts/bundle-models.sh"'
        basedOnDependencyAnalysis: false    # it checks for changes itself
```

- `bundle-models.sh` makes APFS clones of the chosen models from `ModelCache/` into `<App>.app/Models`. That is
  `SpeechModelCatalog.bundledModelsDirectory`, which `DictationEngine()` uses by default. The script runs
  `fetch-models.sh` first if the cache is incomplete.
- With `all`, the app is about 1.8 GB.
- whisper and SherpaOnnxC are dynamic frameworks, and Xcode embeds them in the app.
- Keyboard extensions get about 48–70 MB of memory, which is less than any model needs. The keyboard should hand
  dictation to the app (audio in the background) and not link this package itself.
- Ship `OfflineSpeechNotices.text` on an acknowledgements screen. It holds the licences of the engines, ONNX Runtime's
  third-party notices and model-specific terms. English, live bundles nothing: it uses Apple's dictation model,
  part of iOS.

## API

The contract the app is built against. Nothing in it is renamed or removed; the members marked *added* are extras.

```swift
public enum DictationLanguage: String, Codable, CaseIterable, Sendable { case english, hindiEnglish }
public enum ModelTier: String, Codable, CaseIterable, Sendable { case fast, live, accurate }

public struct SpeechModel: Identifiable, Hashable, Codable, Sendable {
    public let id: String; public let label: String; public let language: DictationLanguage
    public let tier: ModelTier; public let approxBytes: Int64; public let streamsWordByWord: Bool
    public var files: [String] { get }               // added: paths in the models folder
    public var requiredFiles: [String] { get }       // added: files + the voice activity model when needed
    public var recommendedMemoryGB: Int? { get }     // added: 6 (English accurate), 8 (Hindi + English accurate)
    public var needsVAD: Bool { get }                // added
    public var usesVocabularyPrompt: Bool { get }    // added: true for Hindi + English accurate
}

public enum SpeechModelCatalog {
    public static let all: [SpeechModel]
    public static func model(language: DictationLanguage, tier: ModelTier) -> SpeechModel // hindiEnglish+live -> fast
    public static func isInstalled(_ model: SpeechModel, in directory: URL) -> Bool        // every file, right size
    public static var bundledModelsDirectory: URL? { get }  // <main bundle>/Models (from an extension: the app's)
    public static let englishFast, englishLive, englishAccurate, hindiEnglishFast, hindiEnglishAccurate: SpeechModel // added
    public static let voiceActivityFile: String                    // added
    public static func model(id: String) -> SpeechModel?           // added
    public static func installed(in directory: URL) -> [SpeechModel] // added
}

public struct TranscriptionOptions: Sendable, Equatable {
    public var vocabulary: [String]; public var smartFormatting: Bool; public var allowGPU: Bool; public var maxSeconds: Double
    public init(vocabulary: [String] = [], smartFormatting: Bool = true, allowGPU: Bool = true, maxSeconds: Double = 600)
    // added, with the Mac's defaults:
    public var removeFillerWords = true, spokenPunctuation = true, correctionsAndLayout = true
    public var replacements: [TextReplacement] = [], snippets: [TextReplacement] = []
    public var field: DictationFieldContext? = nil
    public var liveTyping = true
}
public struct TextReplacement: Codable, Hashable, Sendable { public var spoken, written: String }        // added
public struct DictationFieldContext: Sendable, Equatable {                                               // added
    public var textBefore: String?; public var multiLine, email, search: Bool
    public init(textBefore: String? = nil, multiLine: Bool = false, email: Bool = false, search: Bool = false)
    public func insertionText(for text: String) -> String   // adds the joining space before the text when needed
}

public actor DictationEngine {
    public init(modelsDirectory: URL? = nil)                 // nil: SpeechModelCatalog.bundledModelsDirectory
    public var loadedModel: SpeechModel? { get }
    public func load(_ model: SpeechModel, allowGPU: Bool) async throws
    public func unload()
    public func transcribe(samples: [Float], sampleRate: Double, options: TranscriptionOptions) async throws -> String
    public func makeStream(options: TranscriptionOptions) async throws -> DictationStream
    public nonisolated let modelsDirectory: URL?             // added
    public nonisolated var installedModels: [SpeechModel]    // added
    public var loadedModelUsesGPU: Bool { get }              // added
    public func transcribeResult(samples: [Float], sampleRate: Double, options: TranscriptionOptions) async throws
        -> DictationResult                                   // added: text + phrases
    public static func warmUp(allowGPU: Bool = true) async   // added: ggml's one-time setup; call while active
    public static var isWarmedUp: Bool { get }               // added: ggml is set up in this process
    public static var isGPUAvailable: Bool { get }           // added: ...with Metal (never in the Simulator)
    public static var engineVersions: [String: String] { get } // added: whisper.cpp, sherpa-onnx, onnxruntime
}

public final class DictationStream: @unchecked Sendable {
    public func accept(_ samples: [Float], sampleRate: Double)  // audio thread, non-blocking
    public var partialText: String { get }
    public func finish() async throws -> String
    public func cancel()
    public let model: SpeechModel                    // added
    public var finishedPhrases: [String] { get }     // added: phrases a pause ended, final; only grows
    public var currentPhrase: String { get }         // added
    public var reachedTimeLimit: Bool { get }        // added
    public var recordedSeconds: Double { get }       // added
    public func finishResult() async throws -> DictationResult // added
}
public struct DictationResult: Sendable, Equatable { public let text: String; public let phrases: [String] } // added

public enum DictationError: Error, Sendable { case modelMissing(String), engineFailure(String), cancelled, tooLong }
                                                     // also Equatable and LocalizedError
public enum OfflineSpeechNotices { public static var files: [URL]; public static var text: String } // added
```

### Loading, the GPU and the background

- `load` reads the model and the voice activity model from `modelsDirectory`. It throws `modelMissing(path)` when a
  file is missing or the wrong size, and `modelMissing(id)` for a model that isn't in the catalog.
  - Loading the loaded model again does nothing.
  - `unload()` during a load, or while a load waits for another, makes that load throw `.cancelled`, so it never
    brings a model back. A stream that's still running keeps its model until it finishes.
  - Loads take about 0.2–2 s; see Measurements.
- **Call `DictationEngine.warmUp()` while the app is active,** as its scene becomes active (an app can be launched in
  the background). ggml, the library under the Hindi + English models and the voice activity model (every model but
  English live), is set up once per process, and that setup decides whether the process ever uses the GPU:
  - `warmUp()`, or a first load with `allowGPU: true`, sets ggml up with Metal on an iPhone. Metal's setup compiles
    ggml's shaders and commits a first GPU command buffer, which iOS doesn't allow in the background.
  - A first load with `allowGPU: false` (from the background, say) or `warmUp(allowGPU: false)` sets ggml up for the
    CPU only, and Metal is never touched in that process: its Hindi + English models run on the CPU until it ends.
  - Later calls change nothing. `isWarmedUp` and `isGPUAvailable` tell which setup the process got.
  - `warmUp()` also takes the setup's time off the first load.
- Only the Hindi + English (Whisper) models can use the GPU (Metal); sherpa-onnx always runs on the CPU. iOS doesn't
  allow GPU work in the background, so pass `allowGPU: false` there, to `load` or in `TranscriptionOptions`. A model
  loaded for the GPU is then loaded again for the CPU before it's used. The GPU copy is let go first, so the two copies
  (1.75 GB for the accurate model) aren't in memory together, unless a stream that's still running holds it.
- **In the Simulator, Whisper always runs on the CPU,** `loadedModelUsesGPU` is false, and ggml never sets Metal up.
  The Simulator's GPU is an Apple2-family device without the SIMD-group operations ggml's kernels use, and its Metal
  driver traps on ggml's model buffers. whisper.cpp's own iOS example uses the CPU in the Simulator too.
- Models use two thirds of the cores, from 2 to 8 threads. As on the Mac, Parakeet uses at most 4 and the live model 2.

### Transcribing a recording

`transcribe` takes mono audio at any sample rate and converts it to 16 kHz.
- The voice activity model splits the audio at pauses, as the Mac does, and each piece is transcribed once.
- `transcribe` throws `.tooLong` for audio longer than `maxSeconds`, and `.engineFailure` for a sample rate below
  1 kHz or not finite. Task cancellation throws `.cancelled` and stops whisper.cpp mid-run.
- Silence gives "".

### Streaming from the microphone

Call `accept(_:sampleRate:)` from the audio tap. It copies the samples and wakes the engine's queue, and never blocks.
- **English, live (Apple's dictation model, iOS 26+)** updates `partialText` word by word as the audio arrives.
  - Phrases are settled as the model finalizes them; the app's recorder also ends a stream at each 0.7 s pause.
  - `finish()` waits for the model to settle the last words (well under 0.2 s on the test clips), at most 15 s.
  - Loading finds the English for the device's region (en_IN, en_GB, …, else en_US). If iOS doesn't have that model
    yet, it asks iOS to install it (once, from Apple); without a connection, loading fails with a message.
  - The model doesn't run in the Simulator: its tests skip there and run on an iPhone. SpeechAnalyzer never sends
    audio to Apple's servers and needs no speech recognition permission.
- **Other models, with `liveTyping` on (the default):** a 0.7 s pause ends a phrase.
  - Each phrase is transcribed once at final quality and appended to `finishedPhrases`.
  - The current phrase is read again every 0.5 s of speech for `partialText`.
  - `finish()` only reads the last phrase.
  - A phrase longer than the model reads at once (14 s for Whisper, as when audio queued up while the model was busy)
    is cut at pauses and read in pieces, as `transcribe` cuts a recording. It's kept only once every piece is read.
- **With `liveTyping` off,** `partialText` is for display only, and `finish()` reads the whole recording again.
- **Hindi + English accurate** always works the second way. While you speak, `partialText` shows the fast Hindi + English
  model's reading when that model is installed in the same folder, and nothing otherwise.
- `maxSeconds` stops taking audio and sets `reachedTimeLimit`; finish the dictation then. Zero or less, or `.infinity`,
  is no limit.
- A sample rate `accept` can't use (below 1 kHz, not finite, or one the converter rejects) fails the dictation:
  `finish()` throws `.engineFailure`, and later audio is dropped. No audio is lost without `finish()` saying so.
- `cancel()` (from any thread), or cancelling the task that called `finish()` before the text is ready, cancels the
  dictation: `finish()` throws `.cancelled`, and the stream lets go of its model and audio. Calling `finish()` again
  returns the same text, or throws the same error.

### Text

- `smartFormatting` (on by default) formats the text as the Mac types it:
  - The port of ThumbFree's DictationFormatter: filler words removed, spoken punctuation ("comma", "question mark",
    "new line", "new paragraph"), "scratch that", replacements and snippets, capitals and spacing tidied.
  - Smart formatting: self-corrections ("at 3 PM… actually 4 PM" → "at 4 PM") and email or list layout in a
    multi-line field.
  - The field's rules from `field`: continuing a sentence in lower case, no full stop in a search box, no line breaks
    in a single-line field.
- With `smartFormatting` off, the phrases are only cleaned, vocabulary-corrected and joined, for a caller that formats
  them itself.
- `vocabulary` entries (names, jargon) are written the way they're listed when the model hears something close
  ("github" → "GitHub", "pul request" → "pull request"). The accurate Hindi + English model also gets them as its
  prompt, as on the Mac.
- `partialText` is corrected but not laid out: layout waits for the end.

## Measurements

These come from the test suite in the iOS 26.5 Simulator on an Apple M1 Max (8 performance and 2 efficiency cores).
- **The Mac was busy.** Other work held its load average between 14 and 177 during the run, so the numbers are
  somewhat slower than an idle Mac would give. An iPhone will differ again. (An earlier run, at a load average of
  650–790, was up to twice as slow.)
- Whisper ran on the CPU, since the Simulator never uses Metal.
- The real-time factor (RTF) is processing time ÷ audio length: 0.1 is ten times faster than real time.
- "Wait at the end" is how long `finish()` takes after the last audio. The stream is fed in 0.1 s pieces and catches up
  after each one.

| Model | Load | RTF, 4.2 s sentence | RTF, 38.5 s talk with pauses | RTF, 48 kHz input | Wait at the end, stream |
|---|---|---|---|---|---|
| English (Parakeet 110M) | 0.74 s | 0.027 | 0.026 | 0.092 | 0.05 s (38.5 s talk); 0.61 s without live typing |
| English, accurate (Parakeet 0.6B) | 1.9 s | 0.135 | 0.070 | 0.067 | — |
| Hindi + English (Whisper Swift), CPU | 0.15 s | 0.18 on a 6.8 s Hindi sentence | — | — | 0.98 s (6.8 s sentence) |
| Hindi + English, accurate (Whisper Apex), CPU | 1.4 s | 4.4 on a 6.8 s Hindi sentence | — | — | 17 s (6.8 s sentence) |

- English, live isn't here: Apple's dictation model doesn't run in the Simulator.
- Each load is that model's first in the test run, with its files already in the file cache from earlier runs. A cold
  read of the 0.6B model from disk once took 23 s under heavy load.
- ggml's setup is in none of these loads (the first test does it). Without Metal, as in the Simulator, it takes under
  0.02 s. Before ggml was kept off Metal in the Simulator, its Metal setup there compiled 35 shader libraries, which
  took 18 s.
- With live typing, the fast models have already read every phrase a pause ended, so the wait at the end covers only
  the last phrase.
- Cancelling the task that waits for `finish()`, while English accurate reads the 38.5 s talk, ended it in 0.17 s.

## Tests

```sh
cd Packages/OfflineSpeech
xcrun simctl create "iPhone 17 Pro engines" "iPhone 17 Pro" com.apple.CoreSimulator.SimRuntime.iOS-26-5
TEST_RUNNER_OFFLINE_SPEECH_REQUIRE_MODELS=1 xcodebuild test -scheme OfflineSpeech \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro engines" -parallel-testing-enabled NO
xcodebuild build -scheme OfflineSpeech -destination generic/platform=iOS
```

What the tests cover:
- the catalog against models.tsv
- the formatter against the vectors shared with the Mac
- the text pipeline
- the voice activity model
- every model on speech from `say`: English through the three English models (word error rate), and Hindi (Lekha)
  through both Hindi + English models (Roman letters only, keywords)
- vocabulary, spoken commands, streaming partials, live typing, cancelling, time limits and sample rates
- loads racing `unload()`, the GPU copy let go before the CPU copy loads, long live phrases read in pieces, and
  ggml's one-time setup (no Metal in the Simulator)

They read the models from `ModelCache/` (or `OFFLINE_SPEECH_MODELS`) and the clips from `Tests/Audio/`. Without them a
test is skipped, unless `OFFLINE_SPEECH_REQUIRE_MODELS=1`; the `TEST_RUNNER_` prefix passes it into the Simulator.
Measurements print as `METRIC <model> <name>=<value>` lines. `OFFLINE_SPEECH_ENGINE_LOGS=1` shows whisper.cpp's and
ggml's logs, such as which backend a model got.

## Known limits

- **Metal on the iPhone is untested.** The Simulator runs Whisper on the CPU, and no iPhone was connected, so the
  Hindi + English models haven't run on Metal yet (the default in the foreground). Try them on an iPhone first.
  `allowGPU: false` is the fallback.
- **A process that first uses ggml in the background stays on the CPU.** If the app is launched in the background
  (by the keyboard, say) and loads a model with `allowGPU: false` before `warmUp()` runs in the foreground, ggml is set
  up without Metal, and the Hindi + English models run on the CPU until iOS ends the process. ggml can't add Metal
  later.
- **Hindi + English accurate is slow on the CPU.** In the background it can only use the CPU. In the Simulator it is
  several times slower than real time (see Measurements). The device slice of whisper.cpp's release is built for every
  arm64 iPhone, without the dot-product instructions the Simulator slice uses.
  - For dictation from the keyboard, which runs while the app is in the background, prefer Hindi + English (fast).
  - Or keep the accurate model for dictation in the app.
  - Or look at iOS 26's `BGContinuedProcessingTask` with GPU resources, or a Core ML encoder (whisper.cpp supports an
    `-encoder.mlmodelc` next to the model).
- **The vocabulary prompt can change more than the listed words.** On the test speech, Hindi + English accurate
  sometimes dropped the start of a sentence with a prompt, or added a stray "A.". The decoding parameters and the prompt
  are the Mac's, so the Mac behaves the same way.
- **Doubled punctuation.** When Parakeet punctuates a spoken "question mark" itself ("Tuesday question mark?"), the text
  gets "Tuesday??". ThumbFree's formatter absorbs only "," and "." after a spoken symbol, so the Mac does the same.
- **The voice activity model is loaded with the model.** As on the Mac, a model other than the live one counts as
  installed only together with it. If its file can't be loaded, `load` fails, where the Mac carries on and treats the
  whole recording as speech.
- whisper.cpp reports its version as "1.9.5-dev", because the release is CI's build of the v1.9.5 tag.
