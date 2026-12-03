# Speech To Text Local — iOS

Dictate into any app on iPhone, the way Wispr Flow does it, with speech models that run on the phone. Switch to the
Speech To Text Local keyboard, tap the mic, speak and tap ✓: the text is typed where the cursor is. English, or
Hindi + English typed in Roman letters, with the dictation features of the Mac app (ThumbFree): the same models,
type as I speak, smart formatting, your words and History. Nothing you say leaves the iPhone.

## How it works

iOS doesn't let keyboards use the microphone (not even with Full Access) and gives them very little memory, so, like
every voice keyboard, the work is split:

- **The app records and transcribes.** A *flow session* (started in the app, from the keyboard, the Action button
  or Shortcuts) turns the microphone on and keeps the app running in the background with an active audio session
  (`UIBackgroundModes: audio`). Audio is kept only between the keyboard's mic and ✓ / ✕; everything else is dropped.
  The session ends after 5, 15 (default) or 60 minutes without a dictation, or when you end it. While it's on, iOS
  shows its orange microphone dot and the app shows "Mic on".
- **The keyboard is a button and a text inserter.** Mic → listening (level, timer, the words so far) → ✓ types the
  text through `textDocumentProxy`, ✕ throws it away. Also: space, delete (hold to repeat), return, the globe key
  (when iOS doesn't show its own), EN / HI+EN, undo the last dictation, and History (tap an entry to type it).
- **No session?** The keyboard shows "Start session": it opens the app (`speechtotextlocal://session/start`), which
  starts one; go back (◀ in the status bar) and dictate.
- **Different text box?** If the keyboard is back in another app or text box when the text is ready, it isn't typed
  there: it's kept in History, and for 2 minutes the keyboard offers "Insert: …".

### Keyboard ↔ app

Everything goes through the App Group `group.com.speechtotextlocal.app`:

- Keyboard → app: one JSON command per request in `Flow/Inbox/` (start, stop, cancel, ping, setLanguage, ack), each
  with a request ID, and a Darwin notification `com.speechtotextlocal.flow.<command>`.
- App → keyboard: `Flow/snapshot.json`, written atomically (session, phase, request ID, level, time, phrases,
  preview, result, heartbeat), and Darwin notifications (state, level, partial, result, heartbeat). The keyboard also
  rereads it every 0.5 s while it's shown.
- Clocks (`FlowTiming`): the app renews its heartbeat every 2 s, and one older than 5 s means the app is gone (killed
  or suspended), so the keyboard offers "Start session". The app has 3 s to start recording; a transcript is awaited
  for up to 120 s while the heartbeat stays fresh, or up to 30 minutes while the app says it's still transcribing
  (Hindi + English accurate reads a long dictation slowly on the CPU).

## Speech models

The Mac app's options. They are all part of the app (about 1.8 GB): nothing is downloaded.

| Language | Option | Model (id) | Engine |
|---|---|---|---|
| English | Fast (default) | English (`en-parakeet-110m`) | Parakeet TDT 110M, sherpa-onnx |
| English | Live | English, live (types as you speak) (`en-kroko-live`) | Kroko streaming Zipformer, sherpa-onnx |
| English | Accurate | English, accurate (slower; needs 6 GB+ memory) (`en-parakeet-0.6b`) | Parakeet TDT 0.6B, sherpa-onnx |
| Hindi + English | Fast (default) | Hindi + English (typed in Roman letters) (`hinglish-swift`) | Whisper base fine-tune, whisper.cpp |
| Hindi + English | Accurate | Hindi + English, accurate (much slower; needs 8 GB+ memory) (`hinglish-apex`) | Whisper large-v3-turbo fine-tune, whisper.cpp |

Choose one per language under Model (on the Flow tab or in Settings); the keyboard's EN / HI+EN key switches the
language. The picker warns when an accurate model wants more memory than the iPhone has.

- **GPU in the app, CPU in the background.** Only the Hindi + English (Whisper) models can use the GPU (Metal), and
  iOS allows GPU work only in the foreground. Dictations in the app use it. The keyboard's dictations run while the app
  is in the background, so their model is loaded with `allowGPU: false`, and a model loaded on the GPU is reloaded on
  the CPU before it's used again in the background (a dictation in the app stops when you leave the app, and its text
  is finished on the CPU). The English models always run on the CPU, and in the Simulator Whisper does too.
- **The engine starts in the foreground.** Its first start in a process sets up Metal, even for the CPU, so the app
  starts it whenever it comes on screen: at launch, and when the keyboard opens it to start a session. If a dictation
  needs the engine before that, while the app is in the background, it asks you to open the app.
- **Hindi + English, accurate** reads the whole dictation once, when you stop; while you speak you see the fast
  model's words. On the CPU it's several times slower than real time (about 20 s for a 5 s sentence in the
  Simulator), so the keyboard keeps waiting while the app says it's still transcribing. The keyboard's default for
  Hindi + English is the fast model.
- Settings › Acknowledgements lists the engines' versions and licences (`OfflineSpeechNotices.text`).

The engines are the `OfflineSpeech` package (`Packages/OfflineSpeech`; see its README). Only the app links it: a
keyboard gets about 50–70 MB of memory, less than any model needs. The app talks to it through `SpeechEngine`
(`SpeechToTextLocal/Speech/SpeechEngine.swift`), which `OfflineSpeechEngine.swift` implements; the unit tests use a
stand-in (`Tests/StubSpeechEngine.swift`).

## The app

- **Onboarding**: add the keyboard, allow Full Access, allow the microphone.
- **Flow**: session on / off and what it's doing, the model, the last dictation.
- **Dictate**: a dictation pad in the app (copy, share, clear).
- **History**: copy, delete; the keyboard can type any entry again.
- **Settings** (as on the Mac):
  - Language and model; type as I speak (on: each phrase is typed at a 0.7 s pause while you keep talking); show
    words as I speak; smart formatting; remove filler words; spoken punctuation; haptics.
  - Words I use often (defaults "GitHub Copilot", "vibe coding", "iterate", "pull request", "commit"; up to 40), word
    fixes ("git hub" → "GitHub"), snippets, and your field of work.
  - End session after 5 / 15 / 60 minutes; longest dictation 1–10 minutes (default 10, the Mac's 600 s).
  - Keep history (on): 30 days, at most 500; turning it off deletes it.
- **Shortcuts and the Action button** (App Intents, no Siri entitlement): "Start dictation session", "Dictate to
  clipboard" and "End dictation session". For the Action button: Settings › Action Button › Shortcut › Speech To
  Text Local › Start dictation session.

## Set up on the iPhone

1. Build and install (below), open the app and follow the onboarding.
2. Settings › General › Keyboard › Keyboards › Add New Keyboard… › Speech To Text Local. Tap it and turn on
   **Allow Full Access**: the keyboard needs it to reach the app through the App Group.
3. Allow the microphone when the app asks.
4. Start a session, open any app, hold the globe key, pick Speech To Text Local and tap the mic.

## Build

Needs Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`); runs on iOS 17+.

```bash
scripts/fetch-engines.sh       # whisper.cpp and sherpa-onnx for iOS, into Packages/OfflineSpeech/Engines (gitignored)
scripts/fetch-models.sh all    # the models, into ModelCache/ (gitignored): 1.8 GB
xcodegen generate
open SpeechToTextLocal.xcodeproj   # choose your Team for the app and the keyboard, then run on the iPhone

# or, without signing:
xcodebuild -scheme SpeechToTextLocal -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

A build phase (`scripts/bundle-models.sh`) copies the models from `ModelCache/` into the app as APFS clones.
`STT_MODEL_SET` in `project.yml` chooses them: `all` (the default), or `small` (300 MB, without the two accurate
models) for quicker installs while developing.

A free Personal Team works: the app and the keyboard use an App Group and the background audio mode, nothing that
needs a paid account. That's two App IDs (app and keyboard); there's no widget extension.

## Tests

```bash
# The shared package: session and keyboard state machines, IPC, settings, History, and the Mac's formatter,
# vocabulary and live-typing test vectors.
(cd Packages/DictationKit && swift test)

# The app's unit tests (recorder, session controller, audio, results).
xcodebuild test -scheme SpeechToTextLocal -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# End to end on a simulator (about 20 minutes): adds the keyboard with Full Access in Settings, starts a session,
# dictates with the keyboard into Contacts (English, then Hindi + English), and checks History, the keyboard's
# "Start session", Dictate to clipboard, ✕ / undo / keys, the dictation pad, the App Shortcuts and the
# Acknowledgements. Then each of the five models, in the dictation pad and with the keyboard.
E2E_EXPECT_EN="testing&pull request" scripts/e2e-simulator.sh
scripts/e2e-simulator.sh FlowE2ETests/testModel4HindiEnglishFast   # or only some tests
```

A run of only some tests starts with `FlowE2ETests/test1SetUpTheKeyboard` (the script adds it), so it also works on a
fresh simulator: the others need the keyboard added with Full Access and onboarding done.

The end-to-end test needs no microphone: the DEBUG app plays sound files made with `say` instead
(`-DebugAudioFile <path>`), so every run hears the same speech. `E2E_EXPECT_EN` and `E2E_EXPECT_HI` are the words the
typed text must contain ("|" between alternatives, "&" between words that must all be there). Screenshots go to
`.build/e2e-screenshots`.

## Layout

```
Packages/DictationKit/      ThumbFreeCore (the Mac's ThumbFree code: formatter, live typing, vocabulary, preview,
                            History rules) and DictationKit (App Group, settings, IPC, session and keyboard state
                            machines, History store)
Packages/OfflineSpeech/     the speech engines and the model catalog (the app only)
SpeechToTextLocal/          the app: Flow (the session), Audio, Speech (engines, recorder), Intents, Views
SpeechToTextLocalKeyboard/  the keyboard extension
Tests/, UITests/            unit tests and the simulator end-to-end test
scripts/                    fetch-engines.sh, fetch-models.sh and bundle-models.sh (the models); e2e-simulator.sh
                            (the end-to-end test)
project.yml                 XcodeGen spec (the source of truth)
```

## Limits

- Dictation needs a session in the app, because iOS keyboards can't record (Wispr Flow works the same way). iOS
  can end a background session, for example during a phone call; the keyboard then offers "Start session".
- There's no Control Center button or Live Activity: they need a widget extension, which costs another App ID on a
  free team. Use the Action button or Shortcuts instead.
- iOS runs App Shortcuts (and so the Action button) only for an app signed with a team. A simulator build without
  one gets "Unable to run App Shortcut", so there the end-to-end test only checks they're listed.
- The Hindi + English models haven't run on an iPhone's GPU yet (the Simulator has none they can use), and on the CPU
  the accurate one is slow.
- A dictation is at most 10 minutes.
