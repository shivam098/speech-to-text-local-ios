# ThumbFree — iOS

Dictate into any app on iPhone, the way Wispr Flow does it, with speech models that run on the phone. Switch to the
ThumbFree keyboard, tap the mic, speak and tap ✓: the text is typed where the cursor is. English, or Hindi + English
typed in Roman letters, with the dictation features of the Mac app (also ThumbFree): the same models, type as I speak,
smart formatting, your words and History. Nothing you say leaves the iPhone.

The app was called Speech To Text Local; only what users see changed. The bundle IDs (`com.speechtotextlocal.app`,
`.keyboard`, `.widgets`), the App Group, the `speechtotextlocal://` links, the targets and the module names keep that
name.

## How it works

iOS doesn't let keyboards use the microphone (not even with Full Access) and gives them very little memory, so, like
every voice keyboard, the work is split:

- **The app records and transcribes.** A *flow session* (started by the keyboard's mic, which opens the app when none
  is on, or from the app, the Control Center control, the Action button or Shortcuts) turns the microphone on and
  keeps the app running in the background with an active audio session (`UIBackgroundModes: audio`). Audio is kept
  only between the keyboard's mic and ✓ / ✕; everything else is dropped. Nobody has to end it: it ends by itself after
  5 (default), 15 or 60 minutes without a dictation ("End after no dictation for", on the Flow tab and in Settings),
  or when you end it ("End session now", small, on the Flow tab). While it's on, iOS shows its orange microphone dot
  and the app shows "Mic on". Ending it turns the microphone off as soon as the dictation being spoken has its last
  words in; that dictation is still written and kept.
- **Idle costs only the microphone.** While a session waits for the keyboard, the app keeps the microphone running
  (that's what keeps it ready in the background) and does nothing with its audio: nothing is converted, metered,
  kept, recognized or sent to the main thread, and no model runs. It renews the keyboard's heartbeat every 2 s and
  the control's `status.json` every 5 s, and the Live Activity shows a fixed time. The audio session asks for a 0.1 s
  I/O buffer (dictation needs no low latency), so the audio thread wakes several times less often. While the app is
  in the background, the screens aren't redrawn for heartbeats or levels. When the session ends in the background,
  the model is let go. Measured in the iOS 27.2 Simulator (DEBUG build, the test WAV as microphone, app in the
  background, CPU time over 90 s, one run each): an idle session's app process used 2.48 % of a core before, 2.08 %
  with the idle audio path, warm-up and Live Activity changes, and 1.33 % with the I/O buffer and background-redraw
  changes too. A 30 s Time Profiler sample of the middle build showed 1,207 ms (audio I/O thread 743 ms; main thread
  363 ms, mostly SwiftUI redraws on heartbeats), of the final build 50 ms. The ggml-metal thread doesn't run in the
  Simulator (no Metal there): that saving shows only on an iPhone.
- **Paused.** A call, Siri, or a microphone that stops when the audio route changes pauses the session: what was said
  so far is still written and kept, and no dictation starts (keyboard, pad or clipboard) until the microphone is back.
  It comes back on its own when the interruption ends, or with "Try the microphone again"; if it can't, the session
  ends. A retry after a lost route belongs to that loss: a newer interruption (a call) cancels it, and the microphone
  is tried again only once that interruption has ended. A microphone that won't start again never costs a dictation
  already recorded: it's written and delivered first, and the failure is reported on its own.
- **The keyboard types without Full Access:** QWERTY letters, shift, numbers and punctuation go directly into the
  current field; the keyboard does not open shared settings, History or the voice mailbox, or the app. For voice,
  grant Full Access: the mic is always there (ABC shows the letter keys). Mic → listening (level, timer, the words so
  far) → ✓ types the text through `textDocumentProxy`, ✕ throws it away. Also: space, delete (hold to repeat), return,
  the globe key (tap to advance, hold for the system picker, including during dictation), EN / HI+EN, undo the last
  dictation, and History (the newest 20; tap one to type it). Text is typed only into the text box the dictation was
  started in. Undo and ✕ delete typed words only where they were typed: in that text box, with the text around the
  cursor exactly as the keyboard's last insert left it.
  If a full field refuses an insert, or its context doesn't show that it accepted all the words, nothing is undone.
  Anything else that moves the cursor or changes the text (a tap in the text, a key, iOS reporting a change, putting
  the keyboard away) ends undo for good, and ✕ then leaves the words already typed ("The cursor moved or the text
  changed…").
- **No session?** Tap the mic anyway ("ThumbFree opens to turn the mic on." under it). The keyboard writes its request
  (`KeyboardLaunch`: request ID, text box, language, and a digest of the text around the cursor and the text box's
  traits, never the text) to the App Group and opens ThumbFree at `speechtotextlocal://dictate/keyboard?id=…`, the way
  voice keyboards do: through the `UIApplication` in its responder chain, with `open(_:options:completionHandler:)`
  (unavailable to extension code at compile time, so called through the Objective-C runtime; the old `openURL:` does
  nothing since iOS 18). It opens only the app it belongs to, and only on that tap. The app acts only on a request
  from the last 30 s with the link's ID (a link alone starts nothing): it turns the session on, asking for the
  microphone permission the first time, and starts that dictation at once, with no button, showing "Listening — go
  back to your app" ("Tap ◀︎ at the top left, or swipe right along the bottom edge. Keep talking, then tap ✓ on the
  keyboard."; Cancel throws the dictation away). Back in your app, the keyboard carries on with it, types its words as
  you speak and the rest at ✓, as a dictation started in place; a keyboard process iOS started meanwhile takes it up
  from the App Group. iOS gives the text box a new identifier when its app comes back from the background: the same
  text around the cursor in the same kind of text box shows it's the same place, so the dictation moves to it, once,
  before anything is typed (only the dictation the keyboard opened the app for; anywhere else it's offered as
  "Insert: …"). If iOS doesn't open the app, or nothing comes from it within 5 s while the keyboard is still on
  screen, the keyboard says "Couldn't open ThumbFree. Open it, then tap the mic again." and withdraws the request.
  If the microphone can't start (permission refused), the app says why ("Open Settings") and so does the keyboard.
  The session then stays on: the next tap dictates in place, until it turns off by itself.
- **Different text box?** If the keyboard is back in another app or text box when the text is ready, it isn't typed
  there: it's kept in History, and for 2 minutes the keyboard offers "Insert: …" (even with History off). Each
  dictation's result is kept separately, by request ID: the newest one not yet typed or dismissed is offered, and
  once it is, the one before it (a newer result never strands an older one). Once typed or dismissed, no keyboard
  offers it again, even after iOS restarts the keyboard. Relaunching the app preserves outstanding offers for the
  rest of their original two minutes without restarting the microphone. Tapping "Insert" checks the offer again
  (still there, not too old) before typing it.
- **Field refused the words?** Automatic delivery and the Insert button check the field again after each edit:
  the keyboard proxy can initially echo words that the field rejects. Moving the caret before that check cannot
  confirm the edit, even if the field already contains the same words. If any edit cannot be confirmed, the transcript
  stays on offer for the rest of its original window, even with History off.
  Check the field first (it may have accepted part of the text), then tap Insert where you want the full transcript.
  Reopening the keyboard or polling the app does not automatically type it again. Moving the cursor after confirmed
  typing disarms Undo, but does not re-offer a delivered transcript.
- **Dictating in the app?** While the dictation pad or "Dictate to clipboard" is listening, the keyboard shows
  "Dictating in the app…" and can't stop, cancel or type that dictation.
- **Nothing of the text box is read while the keyboard appears.** Its identifier, traits and text are read from
  `viewDidAppear` and `textDidChange(_:)` on (keys tapped before then do nothing), each trait only if the proxy
  answers its selector (`TextTraits`), and `documentIdentifier` only if it answers that. On an iPhone 17 Pro with
  iOS 27.2.1, build 1's keyboard crashed reading `returnKeyType` from `viewWillAppear` (SIGABRT: UIKit's
  `-[_UITextDocumentInterface _controllerState]`, an unrecognized selector).

### Keyboard ↔ app

Everything goes through the App Group `group.com.speechtotextlocal.app`:

- Keyboard → app, with no session on: the `KeyboardLaunch` in the shared settings and the link
  `speechtotextlocal://dictate/keyboard?id=<request ID>`. The app's session machine keeps the start until the
  microphone is on (`pendingLaunch`), receipts it at once, and gives the keyboard a failed result if it can't start
  (no microphone, the session ended, or 60 s without the microphone), or an empty / cancelled one for ✓ / ✕ before
  then. It never stops a dictation in the app for it (that launch is refused instead).
- Keyboard → app: one JSON command per request in `Flow/Inbox/` (start, stop, cancel, ping, setLanguage, ack), each
  with a request ID, and a Darwin notification `com.speechtotextlocal.flow.<command>`. A start, ping or setLanguage
  older than 10 s is dropped; a stop, cancel or ack never expires. The snapshot lists the keyboard commands the app
  has read (receipts: the request ID, or a setLanguage command's own ID). The keyboard sends ✓ / ✕ again every 2 s,
  even before the app has acknowledged the start, until a snapshot proves the app acted on that request (its
  receipt, its result, or transcribing it after ✓) or the dictation is over; an older snapshot, or one it can't
  read, proves nothing. The app acts on a stop or cancel only for the keyboard's own dictation. A language switch on
  the keyboard is saved immediately. If the heartbeat is stale or unreadable, the key keeps that choice and sends
  it when a live session answers. The saved choice and any in-flight command survive keyboard process replacement.
  An off-session ping can't undo it; Start reloads the current settings. A command that expires after 10 s is
  reissued to a live session. Reading the matching receipt clears the pending command, not the saved choice. The
  key then shows the session's language: if another dictation is running in English, it can show English while
  HI+EN stays saved. When that dictation ends, the session returns to the saved language.
- App → keyboard: `Flow/snapshot.json`, written atomically (session, phase, request ID and owner, level, time,
  phrases, preview, the keyboard's results by request ID, heartbeat), and Darwin notifications (state, level, partial,
  result, heartbeat). The keyboard also rereads it every 0.5 s while it's shown.
- Clocks (`FlowTiming`): the app renews its heartbeat every 2 s, and one older than 5 s means the app is gone (killed
  or suspended), so the keyboard takes the session as off (its mic then opens the app). After opening the app, the
  keyboard waits 5 s for its receipt while still on screen, then 75 s for the dictation to start. During a dictation
  it waits 10 s longer ("Waiting for the app…", pinging and keeping ✓ / ✕) before it says the app stopped. The app
  has 3 s to start recording; a transcript is awaited for up to 120 s while the heartbeat stays fresh (then the
  keyboard sends ✓ once more if the app still says it's listening), or up to 30 minutes while the app says it's still
  transcribing (Hindi + English accurate reads a long dictation slowly on the CPU).

## Speech models

The Mac app's options. English, live uses Apple's on-device dictation model, which is part of iOS 26 and later; the
others are part of the app (about 1.75 GB). Recognition always runs on the iPhone.

| Language | Option | Model (id) | Engine |
|---|---|---|---|
| English | Fast (default) | English (`en-parakeet-110m`) | Parakeet TDT 110M, sherpa-onnx |
| English | Live | English, live (types as you speak) (`en-apple-live`) | Apple's on-device dictation model (`DictationTranscriber`), iOS 26+ |
| English | Accurate | English, accurate (slower; needs 6 GB+ memory) (`en-parakeet-0.6b`) | Parakeet TDT 0.6B, sherpa-onnx |
| Hindi + English | Fast (default) | Hindi + English (typed in Roman letters) (`hinglish-swift`) | Whisper base fine-tune, whisper.cpp |
| Hindi + English | Accurate | Hindi + English, accurate (much slower; needs 8 GB+ memory) (`hinglish-apex`) | Whisper large-v3-turbo fine-tune, whisper.cpp |

Choose one per language under Model (on the Flow tab or in Settings); the keyboard's EN / HI+EN key switches the
language. The picker warns when an accurate model wants more memory than the iPhone has.

- **GPU in the app, CPU in the background.** Only the Hindi + English (Whisper) models can use the GPU (Metal), and
  iOS allows GPU work only in the foreground. Dictations in the app use it. The keyboard's dictations run while the app
  is in the background, so their model is loaded with `allowGPU: false`. Whether the GPU may be used is decided at
  each engine call, never carried across one. The moment the app starts leaving the screen, no GPU work is started:
  a decode running on the GPU is abandoned and the dictation's recorded audio is read again on the CPU (with
  background time from iOS), so nothing is lost, and a model loaded on the GPU is reloaded on the CPU. Opening a
  stream submits no GPU work; one opened on the GPU is registered as it's returned and, if the app resigned active
  meanwhile, stopped then and opened again on the CPU. A dictation in the app stops when you leave the app. The
  English models always run on the CPU, and in the Simulator Whisper does too.
- **The engine's first start decides.** ggml (under the Hindi + English models and the voice activity model) is set
  up once per process, by the first model load: with the GPU only for a Hindi + English dictation in the app, on
  screen; anything else (a session's model, even with the app on screen, or an English model) sets it up for the CPU
  only, and it stays so until the app restarts. Coming on screen alone (the keyboard's mic opening the app to start a
  session) doesn't set the GPU up: a session's dictations run on the CPU in the background anyway, and Metal's setup
  compiles shaders. ggml-metal's residency sets are off (`GGML_METAL_NO_RESIDENCY`): with them (iOS 18+) a thread
  wakes every 5 ms for the rest of the process, which a session kept in the background would pay for in battery. A
  failed engine call shows its reason ("The speech engine failed: …").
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

- **Onboarding**: add the keyboard. For voice, allow Full Access and the app's microphone.
- **Flow** (the first tab): the session (on / off, what it's doing, when it turns off by itself, "End after no
  dictation for", a small "End session now" / "Start session"), the model, the last dictation; **My words** (add one or
  several with commas, tap one to change it, ⊖ to remove it; "N of 40"), the same list as Settings › My words; and
  how to dictate. Opened by the keyboard's mic, the app shows only the listening screen.
- **Dictate**: a dictation pad in the app (copy, share, clear).
- **History**: copy, delete; the keyboard can type any entry again.
- **Settings** (as on the Mac):
  - Language and model; type as I speak (on: each phrase is typed at a 0.7 s pause while you keep talking); show
    words as I speak; smart formatting; remove filler words; spoken punctuation; haptics.
  - My words (defaults "GitHub Copilot", "vibe coding", "iterate", "pull request", "commit"; up to 40; also on the
    Flow tab), word fixes ("git hub" → "GitHub"), snippets, and your field of work.
  - End session after 5 (default) / 15 / 60 minutes; longest dictation 1–10 minutes (default 10, the Mac's 600 s).
  - Keep history (on): 30 days, at most 500 (older ones leave the file when the app starts or reads History);
    turning it off deletes it. The keyboard reads only the start of the newest 20, and the whole text of the one
    you tap, if it's still there.
- **Shortcuts and the Action button** (App Intents, no Siri entitlement): "Start dictation session" (finishes once
  the microphone is on, or fails with the reason, such as no microphone permission), "Dictate to clipboard" (refused,
  with the reason, while another dictation is on) and "End dictation session" (says how it left things, as checked:
  ended with the microphone off, the microphone off with the last dictation still being written, the microphone kept
  on by a dictation in the app, or a verified restart. If a newer Start was requested but the session isn't confirmed
  running, it reports only the request; it says the microphone is off only once it has seen it stop). For the Action
  button: Settings › Action Button › Shortcut › ThumbFree › Start dictation session. App Intent titles and
  descriptions never say "iPhone" (App Store Connect rejects such builds: ITMS-90626).
- **The "Dictation session" control** (iOS 18+; Control Center, the Lock Screen or the Action button › Controls):
  on turns the microphone on without opening the app, off ends the session. It shows what the app last checked, not
  what was tapped: "Mic on" only while the session is on *and* the microphone is, "Paused" while a call or Siri has
  it, and off once the app stopped renewing its status for 10 s (killed or suspended). It's an audio-recording
  intent, so iOS requires a Live Activity while it records: the app reads the settings, then shows the Live Activity
  *before* it turns the microphone on, and turns it on only while that Live Activity is still on screen. If it can't
  (Live Activities turned off for the app, or the Live Activity gone before the microphone opened), it doesn't
  start, or, if the microphone was already on, it ends the session, and says why. Off with no Live Activity possible
  while the dictation pad records stops the pad's dictation as its Stop does (written and kept, not discarded), so
  the microphone goes off; so does a start whose Live Activity is gone while the pad has the microphone, and the
  control then says the microphone is off only once it is. A session the control started keeps that rule for as long
  as it's on: each time its microphone would turn back on (after a call or Siri, or a route change such as
  headphones), its Live Activity is shown again first if it was dismissed; if iOS refuses (from the background), the
  session ends instead and says why. A session started in the app is not affected. The first time, with the microphone permission not yet asked, the control opens the app to
  ask (iOS 26+; on iOS 18 open the app once first).
- **The Live Activity** (Lock Screen and Dynamic Island) is on while a session is: the microphone as it is (Mic on,
  Listening, Writing, Paused, Ending), how long the dictation has been going (the system's own timer) or, while the
  session waits, the fixed time the microphone turns off ("Off at 3:05 PM"), and **End**. It updates only when that
  changes, never on a clock, and stays until the
  microphone is off (it only goes when the session has ended and no dictation in the app still records). If the app
  stops updating it, it shows "The session may have stopped" once the session would have timed out; the next launch
  ends it.

## Set up on the iPhone

1. Build and install (below), open the app and follow the onboarding.
2. Settings › General › Keyboard › Keyboards › Add New Keyboard… › ThumbFree. Typing works immediately. For voice and
   History, turn on **Allow Full Access**: these features reach the app through the App Group.
3. Allow the microphone when the app asks (or the first time the keyboard opens it).
4. Open any app, hold the globe key, pick ThumbFree and tap the mic. With the microphone off, ThumbFree opens and
   listens: go back with ◀︎, keep talking and tap ✓.
5. Optional, iOS 18+: open Control Center, tap +, Add a Control, search "ThumbFree" and add **Dictation session** (or
   put it on the Lock Screen, or on the Action button: Settings › Action Button › Controls). Keep Live Activities on
   for the app (Settings › ThumbFree › Live Activities): the control needs them.

## Build

Needs Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`); runs on iOS 17+.

For public distribution, see the [App Store packaging audit](docs/app-store-packaging.md). An unsigned build is
not clearance to distribute the models or submit the keyboard.

```bash
scripts/fetch-engines.sh       # whisper.cpp and sherpa-onnx for iOS, into Packages/OfflineSpeech/Engines (gitignored)
scripts/fetch-models.sh all    # the models, into ModelCache/ (gitignored): 1.8 GB
xcodegen generate
open SpeechToTextLocal.xcodeproj   # choose your Team for the app, the keyboard and the widgets, then run on the iPhone

# or, without signing:
xcodebuild -scheme SpeechToTextLocal -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

A build phase (`scripts/bundle-models.sh`) copies the models from `ModelCache/` into the app as APFS clones.
`STT_MODEL_SET` in `project.yml` chooses them: `all` (the default), or `small` (300 MB, without the two accurate
models) for quicker installs while developing.

Signing needs a paid Apple Developer Program team. There are three App IDs (`com.speechtotextlocal.app`, `.keyboard`
and `.widgets`, all in the App Group `group.com.speechtotextlocal.app`), and the app (only the app: the keyboard and
the widgets never load a model) has the **Increased Memory Limit** capability
(`com.apple.developer.kernel.increased-memory-limit`) for the accurate models, which its provisioning profile has to
include. Xcode's automatic signing adds the App IDs and the capability; with a free Personal Team, remove that key
from `project.yml` (and run `xcodegen generate`) to sign the rest.

## Tests

```bash
# The shared package: session and keyboard state machines, IPC, settings, History, and the Mac's formatter,
# vocabulary and live-typing test vectors.
(cd Packages/DictationKit && swift test)

# The app's unit tests (recorder, session controller, audio, results).
xcodebuild test -scheme SpeechToTextLocal -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# End to end on a simulator: type in Contacts with Full Access off and switch keyboards using the globe.
# Then grant Full Access in Settings, start a session, and dictate English and Hindi + English. With no session, the
# keyboard's mic opens the app, which listens at once; back in Contacts the keyboard types it at ✓. Covers My words on
# the Flow tab, History, clipboard, undo, the pad, App Shortcuts, the Lock Screen control/Live Activity and
# Acknowledgements. Each of the five models also runs in both the pad and keyboard.
E2E_EXPECT_EN="testing&pull request" scripts/e2e-simulator.sh
scripts/e2e-simulator.sh FlowE2ETests/testModel4HindiEnglishFast   # or only some tests
```

A run of only some tests starts with `FlowE2ETests/test1SetUpTheKeyboard` (the script adds it), so it also works on a
fresh simulator: the others need the keyboard added with Full Access and onboarding done.

`FlowE2ETests/testZIdleSessionForSampling` is skipped unless `TEST_RUNNER_E2E_IDLE_SECONDS` is set: it then holds an
idle session (no dictation) with the app in the background for that long, so the app's CPU can be sampled from
outside (`ps`, `top`, or `xcrun xctrace record --template 'Time Profiler' --attach <pid>`).

The end-to-end test needs no microphone: the DEBUG app plays sound files made with `say` instead
(`-DebugAudioFile <path>`), so every run hears the same speech without changing the simulator's microphone
permission. `E2E_EXPECT_EN` and `E2E_EXPECT_HI` are the words the
typed text must contain ("|" between alternatives, "&" between words that must all be there). Screenshots go to
`.build/e2e-screenshots`.

## Layout

```
Packages/DictationKit/      ThumbFreeCore (the Mac's ThumbFree code: formatter, live typing, vocabulary, preview,
                            History rules) and DictationKit (App Group, settings, IPC, session and keyboard state
                            machines, History store); the widget links only DictationStatusKit (status.json)
Packages/OfflineSpeech/     the speech engines and the model catalog (the app only)
SpeechToTextLocal/          the app: Flow (the session), Audio, Speech (engines, recorder), Intents, Views
SpeechToTextLocalKeyboard/  the keyboard extension
SpeechToTextLocalWidgets/   the widget extension (iOS 18+): the "Dictation session" control and the Live Activity
SpeechToTextLocalShared/    in the app and the widgets: the Live Activity's attributes and the control's intents (they
                            run in the app)
Tests/, UITests/            unit tests and the simulator end-to-end test
scripts/                    fetch-engines.sh, fetch-models.sh and bundle-models.sh (the models); e2e-simulator.sh
                            (the end-to-end test)
project.yml                 XcodeGen spec (the source of truth)
```

## Limits

- Dictation needs a session in the app, because iOS keyboards can't record (Wispr Flow works the same way): with none
  on, the keyboard's mic opens the app for it, so the first dictation (and the first after the session turned off by
  itself) goes through the app and back. A call pauses the session; while it's paused the keyboard shows that
  dictation starts again when the microphone is back. Paused, the app has no active audio session, so iOS may suspend
  it; the keyboard then takes the session as off and its mic opens the app again.
- Opening the app from a keyboard is what voice keyboards do, but App Review guideline 4.4.1 says keyboards must not
  "Launch other apps besides Settings"; see the [packaging audit](docs/app-store-packaging.md#keyboard-review-behavior).
  It works on the iOS 26.5 and 27.2 Simulators; check it on a device. A device may give the text box a new
  identifier in other ways than the Simulator does: if the text around the cursor changed meanwhile, the dictation's
  text is offered as "Insert: …" instead of typed.
- Once the microphone is off (End session, or a GPU decode moved to the CPU as the app leaves the screen), iOS gives
  the app in the background about 30 s to finish. A longer decode (Hindi + English accurate on the CPU) carries on
  the next time the app runs.
- The control and the Live Activity need iOS 18 (on iOS 17 the app works without them). The control starts a session
  only with Live Activities on for the app, and iOS may still refuse a Live Activity (too many on at once, say):
  then the control says why and leaves the microphone off. Dismissing the Live Activity while the control's session
  records doesn't stop the microphone at once: the session ends at the next time its microphone would turn back on
  (after a call or a route change) unless the app can show the Live Activity again then.
- The end-to-end test runs the control and the Live Activity on a simulator, which has no Dynamic Island, real
  microphone or Action button: a locked iPhone, the Dynamic Island, the Action button, the microphone indicator and
  the memory limit can only be checked on a device.
- iOS runs App Shortcuts (and so the Action button) only for an app signed with a team. A simulator build without
  one gets "Unable to run App Shortcut", so there the end-to-end test only checks they're listed.
- The Hindi + English models haven't run on an iPhone's GPU yet (the Simulator has none they can use), and on the CPU
  the accurate one is slow.
- Undo and ✕ see only what iOS shows a keyboard: the text just around the cursor, and its reports of changes. A tap
  that moves the cursor is reported (the end-to-end test checks it). If an app moved the cursor without a report, to
  a place where the text around it is exactly the same, undo couldn't tell.
- A dictation is at most 10 minutes.
