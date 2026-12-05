# Public iOS distribution audit — 2026-12-05

**Hold submission.** The icon and acknowledgements are packaged. The unsigned Release app contains all five speech
profiles and Silero VAD. The keyboard's Full Access dependency and containing-app launch need a product decision;
the model licenses need a distribution decision. A successful build settles neither.

Base: `28c8cc2ee9dccc55093a449ca5638a344c09b949`. No model, entitlement, device family or keyboard behavior changed.

## What the app would distribute

[`scripts/models.tsv`](../scripts/models.tsv) is the per-file record of URL, size and SHA-256. All 17 files in the
built app matched it: **1,833,313,849 bytes**. For the four GitHub release mirrors below, each digest also matched
the release's `SHA256SUMS.txt`; for the two Hugging Face downloads it matched the file at the cited revision.
A matching hash identifies the bytes, not a license grant.

| Bundled profile | Source and redistribution evidence | Conditions / open question |
|---|---|---|
| `en-parakeet-110m` · 4 files | [NVIDIA 110M card](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m/blob/431a349f3051ab85c22b9b7a2741b5fe77065665/README.md) specifies **CC BY 4.0**. [Mirror notice](https://github.com/shivam098/thumbfree-mac/releases/download/models-parakeet-110m-1/NOTICE.txt) identifies the k2-fsa ONNX/int8 TDT-head export and NVIDIA copyright. | Commercial sharing permitted subject to attribution, license link, change indication and no added restrictions. Preserve the export credit. |
| `en-parakeet-0.6b` · 4 files | [NVIDIA v2 card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2/blob/c00e38779b028d48624b08ab3d9909952db43901/README.md) explicitly allows commercial/non-commercial use under **CC BY 4.0**. [Exact int8 export](https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/blob/84b478d541cdbf0c296a7ab5f1e20a6f8f998114/README.md) credits NVIDIA and sherpa-onnx. | Same conditions. The exporter's Apache software license does not relicense the weights. |
| `en-kroko-live` · 6 files | [Mirror notice](https://github.com/shivam098/thumbfree-mac/releases/download/models-kroko-en-live-1/NOTICE.txt) names the 2025-08-06 Banafo community model, **CC BY-SA 4.0**. All four ASR digests also match the [sherpa rehost](https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/tree/572aaf4e2e0c603c3fc2a574d096e755a178faa1), whose README points to Banafo. The two punctuation files are separately attributed to [frankyoujian/Edge-Punct-Casing](https://huggingface.co/frankyoujian/Edge-Punct-Casing/blob/bde453bde24b544f38ffdd56398bfadcd22ce935/README.md), **Apache-2.0**, renamed without content changes. | [Banafo's card](https://huggingface.co/Banafo/Kroko-ASR/blob/d45212aeb212dd66083dd22710c9954f40ff8cc1/README.md) says community = CC-BY-SA and distinguishes commercial/OEM models. Its metadata says `license: other`, `license_name: test`; the [linked LICENSE](https://huggingface.co/Banafo/Kroko-ASR/blob/d45212aeb212dd66083dd22710c9954f40ff8cc1/LICENSE) is empty. The mirror supplies the version number, not a signed OEM grant. Confirm coverage of these exact weights and Store delivery with the rights holder if the evidence is insufficient. |
| `hinglish-swift` · 1 file | [Oriserve Swift card](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Swift/blob/cd0d4d013062d542569135460a79025337df1982/README.md) declares **Apache-2.0**. [Release](https://github.com/shivam098/windows-voice-assistant/releases/tag/models-hinglish-swift-1): Whisper-base fine-tune, converted to ggml/q8_0, not retrained. | Commercial redistribution subject to Apache notice/license and modification requirements; retain the OpenAI MIT notice for the bundled Whisper assets. Both license texts from the release are present in the app. |
| `hinglish-apex` · 1 file | [Oriserve Apex card](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Apex/blob/f3214eed20b4e4d4144e739982d911f87b9cb223/README.md) declares **Apache-2.0**. [Release](https://github.com/shivam098/windows-voice-assistant/releases/tag/models-hinglish-apex-1): Whisper-large-v3-turbo fine-tune, converted to ggml/q8_0, not retrained. | Same obligations; the Apex release independently supplies the Apache and OpenAI MIT texts, both present in the app. |

**Common asset:** `ggml-silero-v6.2.0.bin` (885,098 bytes). The [ggml VAD release files](https://huggingface.co/ggml-org/whisper-vad/tree/9ffd54a1e1ee413ddf265af9913beaf518d1639b) identify the exact digest even though the download URL uses `main`. The text of [Silero's v6.2 MIT license](https://github.com/snakers4/silero-vad/blob/be95df9152c0d7618fa1edfeb296fc3dae32376f/LICENSE), including its copyright notice, is in the app.

**Publisher decision:** [CC BY](https://creativecommons.org/licenses/by/4.0/) and [CC BY-SA](https://creativecommons.org/licenses/by-sa/4.0/) both allow commercial sharing, but prohibit imposing terms or effective technological measures that restrict recipients' licensed rights. ShareAlike also applies when *adapted material* is shared; it is not evidence that every file in an app is an adaptation. Check the actual Store terms, EULA and delivery protections for the models. Attribution or an alternative download URL alone is not a determination that those terms are met. Document the assessment or obtain explicit Store distribution rights for the exact assets; otherwise hold. No alternate models are assumed.

## Software notices in the shipping artifact

[`fetch-engines.sh`](../scripts/fetch-engines.sh) pins the archives, headers and license sources. `whisper.framework`
contains whisper.cpp **1.9.5** (`b5454`, `d1be6fde`) and ggml, MIT. `SherpaOnnxC.framework` contains sherpa-onnx
**2.0.1** (`222e0d61`), Apache-2.0, with statically linked ONNX Runtime **1.28.2** (`33ca9628`), MIT. Its notice
includes the third-party texts (incl. Kaldi/OpenFst, KISS FFT, utf8proc/Unicode and Eigen/MPL-2.0) and source links
for both Eigen versions. The ONNX Runtime third-party list is from the same version's **macOS** archive, not an
independently generated inventory of the iOS binary. Retain the notices and ensure the referenced MPL sources remain available.

[`OfflineSpeech/Package.swift`](../Packages/OfflineSpeech/Package.swift) copies `Resources/Notices`. All three
files were byte-identical in `SpeechToTextLocal.app/OfflineSpeech_OfflineSpeech.bundle/Notices/` and the package:
`whisper-NOTICE.txt` (1,712 bytes), `SherpaOnnxC-NOTICE.txt` (382,807), `models-NOTICE.txt` (5,969).
Settings → Acknowledgements uses `OfflineSpeechEngine.notices` → `OfflineSpeechNotices.text`; no network needed.
The model notice now distinguishes the two Kroko components and credits the exports. The full Apache text in the
sherpa notice and OpenAI MIT text in the model notice match both Oriserve releases (ignoring boundary whitespace
and line endings). Neither extension embeds models or engine frameworks.

Separately, [`DictationKit/Package.swift`](../Packages/DictationKit/Package.swift) identifies its vendored
`ThumbFreeCore` source as `shivam098/thumbfree-mac` at `2da48f5`. The engine notices are not an app-wide license.

## Keyboard: two separate review issues

[Apple §4.4.1](https://developer.apple.com/app-store/review/guidelines/#extensions) requires keyboard input,
progression to the next keyboard, and functionality “without full network access and without requiring full access.”
It also says keyboards must not “Launch other apps besides Settings.”

- With Full Access **off**, [`KeyboardModel.attach`](../SpeechToTextLocalKeyboard/KeyboardModel.swift) skips the snapshot/observer/poll setup, and
  [`KeyboardFlowMachine.handle(.appeared)`](../Packages/DictationKit/Sources/DictationKit/KeyboardFlowMachine.swift) returns no effects and sets `.needsFullAccess`. [`KeyboardView.stateView`](../SpeechToTextLocalKeyboard/KeyboardView.swift)
  shows instructions instead of a mic. Language and History aren't available in the normal denied state.
  The bottom row is **not** disabled: space and return insert whitespace through `textDocumentProxy`, delete edits
  the field, and the globe calls `advanceToNextInputMode()` when iOS asks the extension to supply it. There are
  no character keys for typing a word. This is limited input, not a demonstrated useful standalone keyboard.
- Even with Full Access **on**, “Start session” in the keyboard emits `.openApp(FlowURL.startSession)`.
  [`KeyboardViewController.openApp`](../SpeechToTextLocalKeyboard/KeyboardViewController.swift) walks the responder chain and calls `UIApplication`'s open selector for
  `speechtotextlocal://session/start`. That is the containing app, **not Settings**. Also check the globe while
  dictating: `KeyboardView.bottomRow` replaces the whole row with a hint in that state.

**Choose:** retain the extension and design meaningful on-device input with Full Access denied, keep the required
switcher available, and replace the keyboard-triggered app launch with instructions to start the session manually
from the app or its control. Otherwise choose a container-app-only Store product or defer submission. Merely changing
`RequestsOpenAccess` or the permission text doesn't solve these issues. Re-test on a device with Full Access off/on
and networking off. The container's dictation pad is an alternative for users, not keyboard-extension functionality.

## Icon, verification and remaining packaging decisions

- The original iOS `AppIcon.appiconset/Contents.json` had a universal slot with no filename. `AppIcon.png` uses
  the same project's Mac `Design/AppIcon.svg` at commit `02d361a14f3834d1666a1a8a51e6a8a7bf4c0b83`
  (`speech-to-text-local-mac`, blob `b306acb135e11b3cd291af192a668b7f790bb4ff`). Only the tile background was
  extended to the canvas and its Mac inset rim omitted; the speech bubble, waveform, text and colors are unchanged.
  RGB PNG, no alpha, 1024×1024, SHA-256 `0918476307f84d534844cf19ed9edeaa8e444a4a87d17f1b4234dbf0745e5c86`.
- Reused the validated engines/cache via local APFS copy-on-write clones, not writable links to the trial.
  XcodeGen + Xcode **27.2 (27B52)**, Release `generic/platform=iOS`, `CODE_SIGNING_ALLOWED=NO`,
  `CODE_SIGNING_REQUIRED=NO`, default `STT_MODEL_SET=all`: **build succeeded**. `assetutil --info` on the app's
  `Assets.car` showed opaque 1024×1024 `AppIcon` renditions for phone **and** pad, with both primary icon entries in
  the compiled plist. All model digests were checked in the resulting app, not just the cache.
- Focused unsigned `DictationKitTests.KeyboardFlowMachineTests`:
  `testWithoutFullAccessItOnlyExplains` and `testNoSessionOffersToStartOneInTheApp` both passed. These exercise
  the state machine, not a keyboard running inside another app. No phone install, archive, signing or Store validation.
- The Release build still warns about iPad orientations: device families `[1, 2]`, portrait only, no iPad override.
  Decide whether to support/test all iPad orientations or deliberately change the supported product; neither was
  silently changed. The keyboard also logs skipped App Intents metadata extraction (no AppIntents dependency).
- No `PrivacyInfo.xcprivacy` was present anywhere in the built app. Review [Apple's required-reason API rules](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
  per target: [`AppGroup.swift`](../Packages/DictationKit/Sources/DictationKit/AppGroup.swift) uses a shared `UserDefaults` suite, while [`Components.swift`](../SpeechToTextLocal/Views/Components.swift)
  reads the system `AppleKeyboards` key. Don't claim all accesses are to the app's own settings. Confirm allowed
  uses or change the code, supply accurate manifests and App Privacy answers, then validate the final distribution
  artifact. No privacy, rights or export declarations have been made here.
