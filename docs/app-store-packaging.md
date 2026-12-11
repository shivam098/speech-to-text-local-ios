# Public iOS distribution audit — updated 2026-12-11

**English, live no longer bundles Banafo's Kroko model.** It now runs Apple's on-device dictation model
(`DictationTranscriber` with `SpeechAnalyzer`, iOS 26+), which is part of iOS, so the app distributes no
non-commercial model weights. The signed Release IPA keeps iPhone, iPad, all five profiles and Silero VAD; see
[English, live on Apple's dictation model](#english-live-on-apples-dictation-model). Neither tests nor an archive
establish App Privacy answers or App Review acceptance.

Original packaging audit base: `28c8cc2`. Keyboard review work: isolated checkout based on `42fb0ba`.

## What the app would distribute

[`scripts/models.tsv`](../scripts/models.tsv) is the per-file record of URL, size and SHA-256. All 11 files in the
signed app matched it: **1,754,620,705 bytes** (17 files / 1,833,313,849 bytes before the six Kroko and punctuation
files were removed). For the four GitHub release mirrors below, each digest also matched
the release's `SHA256SUMS.txt`; for the two Hugging Face downloads it matched the file at the cited revision.
A matching hash identifies the bytes, not a license grant.

| Bundled profile | Source and redistribution evidence | Conditions / open question |
|---|---|---|
| `en-parakeet-110m` · 4 files | [NVIDIA 110M card](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m/blob/431a349f3051ab85c22b9b7a2741b5fe77065665/README.md) specifies **CC BY 4.0**. [Mirror notice](https://github.com/shivam098/thumbfree-mac/releases/download/models-parakeet-110m-1/NOTICE.txt) identifies the k2-fsa ONNX/int8 TDT-head export and NVIDIA copyright. | Commercial sharing permitted subject to attribution, license link, change indication and no added restrictions. Preserve the export credit. |
| `en-parakeet-0.6b` · 4 files | [NVIDIA v2 card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2/blob/c00e38779b028d48624b08ab3d9909952db43901/README.md) explicitly allows commercial/non-commercial use under **CC BY 4.0**. [Exact int8 export](https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/blob/84b478d541cdbf0c296a7ab5f1e20a6f8f998114/README.md) credits NVIDIA and sherpa-onnx. | Same conditions. The exporter's Apache software license does not relicense the weights. |
| `en-apple-live` · no files | Apple's on-device dictation model, part of iOS 26 and later; the app includes no model files for it. [`DictationTranscriber`](https://developer.apple.com/documentation/speech/dictationtranscriber) uses the same models as system dictation. Apple: SpeechAnalyzer [transcriber modules don't send audio to Apple's servers](https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition), so no speech recognition permission is requested. | Not available before iOS 26 (the picker shows "Needs iOS 26") or in the Simulator. If iOS lacks the English model, loading asks iOS to install it once from Apple. |
| `hinglish-swift` · 1 file | [Oriserve Swift card](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Swift/blob/cd0d4d013062d542569135460a79025337df1982/README.md) declares **Apache-2.0**. [Release](https://github.com/shivam098/windows-voice-assistant/releases/tag/models-hinglish-swift-1): Whisper-base fine-tune, converted to ggml/q8_0, not retrained. | Commercial redistribution subject to Apache notice/license and modification requirements; retain the OpenAI MIT notice for the bundled Whisper assets. Both license texts from the release are present in the app. |
| `hinglish-apex` · 1 file | [Oriserve Apex card](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Apex/blob/f3214eed20b4e4d4144e739982d911f87b9cb223/README.md) declares **Apache-2.0**. [Release](https://github.com/shivam098/windows-voice-assistant/releases/tag/models-hinglish-apex-1): Whisper-large-v3-turbo fine-tune, converted to ggml/q8_0, not retrained. | Same obligations; the Apex release independently supplies the Apache and OpenAI MIT texts, both present in the app. |

**Common asset:** `ggml-silero-v6.2.0.bin` (885,098 bytes). The [ggml VAD release files](https://huggingface.co/ggml-org/whisper-vad/tree/9ffd54a1e1ee413ddf265af9913beaf518d1639b) identify the exact digest even though the download URL uses `main`. The text of [Silero's v6.2 MIT license](https://github.com/snakers4/silero-vad/blob/be95df9152c0d7618fa1edfeb296fc3dae32376f/LICENSE), including its copyright notice, is in the app.

**Publisher gate:** For the CC BY Parakeet models, assess the Store terms, EULA and delivery protections against the
license's restriction on additional terms or technological measures. No rights determination was made here.

## Software notices in the shipping artifact

[`fetch-engines.sh`](../scripts/fetch-engines.sh) pins the archives, headers and license sources. `whisper.framework`
contains whisper.cpp **1.9.5** (`b5454`, `d1be6fde`) and ggml, MIT. `SherpaOnnxC.framework` contains sherpa-onnx
**2.0.1** (`222e0d61`), Apache-2.0, with statically linked ONNX Runtime **1.28.2** (`33ca9628`), MIT. Its notice
includes the third-party texts (incl. Kaldi/OpenFst, KISS FFT, utf8proc/Unicode and Eigen/MPL-2.0) and source links
for both Eigen versions. The ONNX Runtime third-party list is from the same version's **macOS** archive, not an
independently generated inventory of the iOS binary. Retain the notices and ensure the referenced MPL sources remain available.

[`OfflineSpeech/Package.swift`](../Packages/OfflineSpeech/Package.swift) copies `Resources/Notices`. All three
files were byte-identical in `SpeechToTextLocal.app/OfflineSpeech_OfflineSpeech.bundle/Notices/` and the package:
`whisper-NOTICE.txt`, `SherpaOnnxC-NOTICE.txt`, and the corrected `models-NOTICE.txt`. The model notice is a
checked-in SwiftPM copy resource, not generated by `fetch-engines.sh --notices` (that generates the engine notices).
The model notice in the signed IPA is 5,185 bytes, SHA-256 `8af5e01edcd66116c179d74d3ae509208d9987962002c822d9a739933c44c39d`.
Settings → Acknowledgements uses `OfflineSpeechEngine.notices` → `OfflineSpeechNotices.text`; no network needed.
The model notice says English, live uses Apple's model, with no Kroko or punctuation files, and credits the
exports. The full Apache text in the sherpa notice and OpenAI MIT text in the model notice match both Oriserve
releases (ignoring boundary whitespace and line endings). Neither extension embeds models or engine frameworks.

Separately, [`DictationKit/Package.swift`](../Packages/DictationKit/Package.swift) identifies its vendored
`ThumbFreeCore` source as `shivam098/thumbfree-mac` at `2da48f5`. The engine notices are not an app-wide license.

## English, live on Apple's dictation model

Commit `64fa3581cd53cc0f93f38b84c0f006a301143619` (2026-12-11).

- **Same 16 synthetic clips as the Kroko qualification**, through the app's own `AppleDictationRecognizer` source
  compiled for macOS 27 with Apple's real model (it doesn't run in the iOS Simulator). 100 ms chunks in real time,
  one session per clip as the recorder opens one stream per phrase: **14/16 exact** (10 core: 8, 6 holdout: 6), 3
  word edits in 122 words (Kroko: 15/16, 1 edit). Every first and last word right, both questions keep "?", all
  names and "PDF" exact; first words on screen after 0.6 s of audio (Kroko 1.5 s); the last words settle 0.03–0.10 s
  after the audio ends. Misses: "a quarterly report", "pool request", "sent" (Kroko also "sent").
- The 38.5 s package clip, cut at its 0.7 s pauses as the recorder does: 8 punctuated sentences, WER 3.9 %. One
  session over all 38.5 s runs sentences together, which the recorder's pause splitting avoids.
- In the Simulator (iPhone 17 Pro, iOS 26.5): package tests 47 (3 English, live skipped: the model doesn't run
  there), app tests 51/51, DictationKit 92/92 on macOS; system E2E **18 passed, 0 failed, 3 skipped**
  (`testModel2EnglishLive` by design, `test9AppShortcuts` unsigned build, iPad rotation on an iPhone).
- Signed IPA (Apple Distribution, three bundles) passed the entitlement/profile audit. A scan of every file in it by
  SHA-256 and name found none of the four Kroko or two punctuation files. `Speech.framework` is weak-linked, so the
  app still launches on iOS 17–25.
- **Still needed on an iPhone:** English, live in the pad and with the keyboard in another app (the app dictates in
  the background), a real microphone, and the first-use model install on a device without the English model.

## Keyboard review behavior

[Apple §4.4.1](https://developer.apple.com/app-store/review/guidelines/#extensions) requires keyboard input,
progression to the next keyboard, and functionality “without full network access and without requiring full access.”
It also says keyboards must not “Launch other apps besides Settings.”

- Full Access **off**: type letters, shift, numbers, punctuation, space, delete and return. Keystrokes go directly
  into the host via `textDocumentProxy`; shared settings, mailbox and History are not opened for ordinary typing.
- Full Access **on**, no session: the same keys work. For offline voice open the app yourself, tap **Start session**
  (or use the **Dictation session** control), return to the field and tap the mic. The extension cannot open the app
  from either the view or its state machine. App Shortcuts and the control retain their own user-initiated paths.
- A persistent [UIKit globe](../SpeechToTextLocalKeyboard/KeyboardViewController.swift), outside the changing
  voice/typing/History views, handles **all touch events** with `handleInputModeList(from:with:)`: tap to advance,
  hold/swipe for the system picker. VoiceOver activation calls `advanceToNextInputMode()`.
- Setup reports a **prior** successful group connection, not current keyboard installation or grant status.
  The app no longer probes `AppleKeyboards` or enumerates active input methods.

## In-app privacy policy access

Settings → Privacy & data use explains on-device recognition, keyboard Full
Access, and what deleting History does and does not erase. The help works
offline. The app target's `STT_PRIVACY_POLICY_URL` defaults to the
[publisher's privacy policy](https://shivam098.github.io/speech-to-text-local-ios/privacy/).
An empty or non-HTTPS override hides the link without hiding local help. For
submission, use the same approved URL in App Store Connect, check the archived
app's `STTPrivacyPolicyURL`, and open the link on the signed candidate.

## Required-reason APIs in the shipped bundles

[Apple's rules](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
apply per executable/dynamic library. These manifests describe API reasons, **not** a publisher's App Privacy form.

| Bundle | Declared category / reason | Source and purpose |
|---|---|---|
| App | UserDefaults `CA92.1`, `1C8F.1` | The pad and History share `DictationPadDocument`, which persists edits in the existing app-only `padText` default. `SettingsStore.shared` uses the team's App Group suite, falling back only to its own defaults. |
| App | FileTimestamp `C617.1`; SystemBootTime `35F9.1` | `SpeechModel.hasFile` → `Files.regularFileSize` checks regular-file type/size of bundled models via `stat`, not modification dates. `AudioPipeline` uses system uptime for the 100 ms meter interval, and `WhisperRecognizer` measures decode duration. Neither leaves the device. |
| Keyboard | UserDefaults `1C8F.1`, `CA92.1` | `KeyboardModel` lazily opens `SettingsStore.shared` only for Full Access voice/settings/history coordination; its group suite and private fallback are the only defaults domains. |
| Widget | Empty required-reason list | `DictationStatusKit` reads only the team's `Flow/status.json`, not defaults. The widget no longer links the rest of `DictationKit`; the archived executable has no `NSUserDefaults`/`CFPreferences` import. |
| `SherpaOnnxC.framework` | FileTimestamp `C617.1` | The [pinned `FileExists`](https://github.com/k2-fsa/sherpa-onnx/blob/222e0d61637abd1bcd55d634fc6ad847ed599146/sherpa-onnx/csrc/file-utils.cc#L43-L51) checks regular files via `stat`. The framework imports `stat`/`fstat`; the app supplies bundled model/token paths. `fetch-engines.sh` adds the framework's own manifest to both local slices and reseals them ad hoc. |

No disk-space, active-keyboard, tracking, global-defaults or vendor-purpose reason was invented. The pinned
`whisper.framework` has no listed direct required-reason import in the checked arm64 slice. Re-audit on SDK updates.

## Archive verification

- The original iOS `AppIcon.appiconset/Contents.json` had a universal slot with no filename. `AppIcon.png` uses
  the same project's Mac `Design/AppIcon.svg` at commit `02d361a14f3834d1666a1a8a51e6a8a7bf4c0b83`
  (`speech-to-text-local-mac`, blob `b306acb135e11b3cd291af192a668b7f790bb4ff`). Only the tile background was
  extended to the canvas and its Mac inset rim omitted; the speech bubble, waveform, text and colors are unchanged.
  RGB PNG, no alpha, 1024×1024, SHA-256 `0918476307f84d534844cf19ed9edeaa8e444a4a87d17f1b4234dbf0745e5c86`.
- Xcode **27.2 (27B52)**: `archive -scheme SpeechToTextLocal -configuration Release -destination
  generic/platform=iOS CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`, default `STT_MODEL_SET=all`.
  The `.xcarchive`'s app matched the manifest for **all 17 files / 1,833,313,849 bytes**, with **no extra model
  files**. All three notices matched their sources byte-for-byte, and both native arm64 `__TEXT,__text` sections
  matched the pinned upstream ZIPs. No models or frameworks in either extension.
- Verified four archive privacy manifests; both primary icon entries; families `[1,2]` on all three products;
  phone portrait and all four iPad orientations; microphone description, background audio, Live Activities,
  keyboard `RequestsOpenAccess` and absence of the app-opening selector in the archived keyboard.
- Actual simulator Mach-O entitlement sections matched the three target declarations: the same App Group in all;
  increased memory in the app only. **Not distribution-signing evidence:** the archived app/appexes are unsigned,
  have no embedded profiles, and no matching capability-complete local profiles were found. A signed archive and
  export with matching profiles must be verified before upload.
- Local evidence (ignored): `.build/store-review/DictationReview.xcarchive`, `ArchiveEvidence.json`,
  `DictationReview.log`, and simulator `.xcresult` bundles in that directory.

### Simulator evidence and limitations

- On a fresh iPhone 17 Pro simulator (iOS 26.5), keyboard setup and all five model cases passed with the real
  offline decoders in the pad and the keyboard inside Contacts. The tests read the fields **after** dictation
  finished. English Live retained both pause-separated sentences exactly on both surfaces:
  “The meeting starts at nine. Please send the notes today.” Previously the settled pad lost the first sentence.
  This is a synthetic-audio regression check, not a model license or a physical microphone test.
- Dedicated iOS 26.5 iPhone 17 Pro: `FinalHost` 5/5, full `FinalApp` 51/51; `FinalAppUI` 3/3 for the real
  app's dictation pad, clipboard and acknowledgements with synthetic speech; full `FinalEngines` 47/47 with
  `OFFLINE_SPEECH_REQUIRE_MODELS=1` (real-model recognition, all five profiles). Dedicated iPad Air 11″ (M4):
  `FinalReducer` 28/28, full `FinalShared` 211/211, `Pad` 1/1 across all four orientations. Targeted suites overlap
  the full suites and are **not** extra distinct tests. After the notice-only correction, `CorrectedNotice` 1/1
  verified the actual SwiftPM resource, and the fresh Release archive was checked again.
- First-party UI fixture `KeyboardKeysUI` tapped the production SwiftUI shift, letters, space, number, punctuation,
  delete and return to type `Hi 2` and a newline; it exercised denied access, granted/no session, and then a
  simulated user-started session. It supplies its own document proxy. The controller test verifies the native
  globe's persistent placement and UIKit target/actions, not an actual system input-mode transition.
- The system-app E2E uses a fresh, account-free iPhone 17 Pro simulator, normal Settings dialogs and synthetic
  WAVs with real offline decoding. No microphone pregrant or real microphone/contacts are needed. The keyboard
  typed `Hi 2` into a simulator Contacts field with Full Access **off**, switched input modes with its own globe,
  and dictated with Full Access **on** after the user started the app session. The simulator Lock Screen control
  and Live Activity started and ended the session. **17 passed, 0 failed, 1 skipped** (`e2e/Verified.xcresult`):
  all five profiles transcribed in both the app and external keyboard. `test9AppShortcuts` verified the three
  shortcuts were listed, but iOS displayed “Unable to run App Shortcut” for the non-team-signed build. Running
  them requires a signed device check. These are simulator tests, not physical-device evidence.
- `.build/store-review/screenshots-final/` contains four native, unedited portrait XCTest candidates:
  `iPhone17ProMax-{dictation-pad,offline-models}.png` (**1320 × 2868**) and
  `iPadPro13-{dictation-pad,offline-models}.png` (**2064 × 2752**), matching the
  [large iPhone and 13-inch iPad slots](https://developer.apple.com/help/app-store-connect/reference/screenshot-specifications/).
  Both are the actual app UI. A synthetic project-note WAV produced the pad text; the model picker shows the five
  shipped profiles. Both screens passed their UI assertions on each simulator. `ScreenshotEvidence.json` records
  their sources, dimensions and hashes. The older 1206 × 2622 screenshots are QA only. No final artwork or upload.

**Remaining release gates:** signed physical-device Full Access off/on, networking off, globe tap/hold during
recording, real microphone, English, live on an iPhone, background/lock-screen control and accurate-model memory;
App Privacy/export answers and App Review. Distribution signing and the IPA audit passed (see above). No upload.
