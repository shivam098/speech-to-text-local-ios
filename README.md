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
  there: it's kept in History, and the keyboard offers "Insert: …".

### Keyboard ↔ app

Everything goes through the App Group `group.com.speechtotextlocal.app`:

- Keyboard → app: one JSON command per request in `Flow/Inbox/` (start, stop, cancel, ping, setLanguage, ack), each
  with a request ID, and a Darwin notification `com.speechtotextlocal.flow.<command>`.
- App → keyboard: `Flow/snapshot.json`, written atomically (session, phase, request ID, level, time, phrases,
  preview, result, heartbeat), and Darwin notifications (state, level, partial, result, heartbeat). The keyboard also
  rereads it every 0.5 s while it's shown.
- Clocks (`FlowTiming`): the app renews its heartbeat every 2 s, and one older than 5 s means the app is gone (killed
  or suspended), so the keyboard offers "Start session". The app has 3 s to start recording; a transcript is awaited
  for up to 120 s while the heartbeat stays fresh.

## Speech models

The Mac app's options. They are all part of the app: nothing is downloaded.

| Language | Option | Model (id) |
|---|---|---|
| English | Fast (default) | English (`en-parakeet-110m`) |
| English | Live | English, live (types as you speak) (`en-kroko-live`) |
| English | Accurate | English, accurate (slower; needs 6 GB+ memory) (`en-parakeet-0.6b`) |
| Hindi + English | Fast (default) | Hindi + English (typed in Roman letters) (`hinglish-swift`) |
| Hindi + English | Accurate | Hindi + English, accurate (much slower; needs 8 GB+ memory) (`hinglish-apex`) |

Choose one per language under Model (on the Flow tab or in Settings); the keyboard's EN / HI+EN key switches the
language. During a session the app is in the background, so the models run on the CPU (`allowGPU: false`).

The engines are the `OfflineSpeech` package from the `feat/ios-offline-engines` branch. Until it's merged, a
stand-in engine ("Stub engine (no models yet)") types sample sentences so the session, keyboard and History work.
The app talks to engines through `SpeechEngine` (`SpeechToTextLocal/Speech/SpeechEngine.swift`);
`OfflineSpeechEngine.swift` adapts `OfflineSpeech` when the package is linked.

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
xcodegen generate
open SpeechToTextLocal.xcodeproj   # choose your Team for the app and the keyboard, then run on the iPhone

# or, without signing:
xcodebuild -scheme SpeechToTextLocal -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

A free Personal Team works: the app and the keyboard use an App Group and the background audio mode, nothing that
needs a paid account. That's two App IDs (app and keyboard); there's no widget extension.

## Tests

```bash
# The shared package: session and keyboard state machines, IPC, settings, History, and the Mac's formatter,
# vocabulary and live-typing test vectors.
(cd Packages/DictationKit && swift test)

# The app's unit tests (recorder, session controller, audio, results).
xcodebuild test -scheme SpeechToTextLocal -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# End to end on a simulator: adds the keyboard with Full Access in Settings, starts a session, dictates with the
# keyboard into Contacts (English, then Hindi + English), and checks History, the keyboard's "Start session",
# Dictate to clipboard, ✕ / undo / keys and the dictation pad.
scripts/e2e-simulator.sh
```

The end-to-end test needs no microphone: the DEBUG app plays sound files made with `say` instead
(`-DebugAudioFile <path>`), so every run hears the same speech. Screenshots go to `.build/e2e-screenshots`.

## Layout

```
Packages/DictationKit/      ThumbFreeCore (the Mac's ThumbFree code: formatter, live typing, vocabulary, preview,
                            History rules) and DictationKit (App Group, settings, IPC, session and keyboard state
                            machines, History store)
SpeechToTextLocal/          the app: Flow (the session), Audio, Speech (engines, recorder), Intents, Views
SpeechToTextLocalKeyboard/  the keyboard extension
Tests/, UITests/            unit tests and the simulator end-to-end test
scripts/e2e-simulator.sh    runs the end-to-end test
project.yml                 XcodeGen spec (the source of truth)
```

## Limits

- Dictation needs a session in the app, because iOS keyboards can't record (Wispr Flow works the same way). iOS
  can end a background session, for example during a phone call; the keyboard then offers "Start session".
- There's no Control Center button or Live Activity: they need a widget extension, which costs another App ID on a
  free team. Use the Action button or Shortcuts instead.
- A dictation is at most 10 minutes.
