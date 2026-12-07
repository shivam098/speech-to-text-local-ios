#!/bin/bash
# The end-to-end check on a simulator: adds the keyboard in Settings (with Full Access), starts a flow session in the
# app, dictates with the keyboard into Contacts (English, then Hindi + English), checks a dictation finished in another
# app goes to History, local typing with/without Full Access and a manually started session, Dictate to clipboard, the keyboard's
# ✕, undo, History and keys, the in-app dictation pad, the App Shortcuts and the Acknowledgements. Then each of the
# five models (testModel1…5) in the pad and with the keyboard.
#
# The DEBUG app plays sound files made here with `say` instead of the microphone, so every run hears the same speech.
#
#   scripts/e2e-simulator.sh                                   # all of it (about 20 minutes)
#   scripts/e2e-simulator.sh FlowE2ETests/test2DictateInAnotherApp FlowE2ETests/testModel1EnglishFast
#
# A run of only some tests starts with FlowE2ETests/test1SetUpTheKeyboard (added if it isn't there): the others need the
# keyboard added with Full Access and onboarding done, which a fresh simulator hasn't. It's quick when they already are.
#
# SIMULATOR (default "iPhone 17 Pro dictation", made if missing), DERIVED (.build/dictation-dd) and SHOTS
# (.build/e2e-screenshots) can be set. E2E_EXPECT_EN / E2E_EXPECT_HI: words the typed text must contain ("|" between
# alternatives, "&" between words that must all be there).
set -euo pipefail
cd "$(dirname "$0")/.."

SIMULATOR="${SIMULATOR:-iPhone 17 Pro dictation}"
DERIVED="${DERIVED:-.build/dictation-dd}"
SHOTS="${SHOTS:-.build/e2e-screenshots}"
AUDIO="$PWD/.build/test-audio"
ONLY=()
SETUP=FlowE2ETests/test1SetUpTheKeyboard
if [ $# -gt 0 ]; then
    case " $* " in
        *" $SETUP "* | *" FlowE2ETests "*) ;;
        *) set -- "$SETUP" "$@" ;;
    esac
fi

for test in "$@"; do
    ONLY+=("-only-testing:SpeechToTextLocalUITests/$test")
done

mkdir -p "$AUDIO" "$SHOTS"
SHOTS="$(cd "$SHOTS" && pwd)"

make_audio() { # voice, text, output
    [ -f "$AUDIO/$3" ] && return
    say -v "$1" -r 165 "$2" -o "$AUDIO/$3.aiff"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$AUDIO/$3.aiff" "$AUDIO/$3"
    rm "$AUDIO/$3.aiff"
}

make_audio Samantha "Testing the flow keyboard on the iPhone simulator. Send the pull request and commit." english.wav
make_audio Samantha "The meeting starts at nine. [[slnc 2500]] Please send the notes today." english-live-pause.wav
make_audio Lekha "नमस्ते, आज की meeting बहुत अच्छी थी। कल हम pull request भेजेंगे।" hindi-english.wav

UDID=$(xcrun simctl list devices available -j | python3 -c "
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)['devices'].items():
    for device in devices:
        if device['name'] == name:
            print(device['udid']); sys.exit()
" "$SIMULATOR")
if [ -z "$UDID" ]; then
    RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "
import json, sys
print([r['identifier'] for r in json.load(sys.stdin)['runtimes'] if r['platform'] == 'iOS' and r['isAvailable']][-1])")
    UDID=$(xcrun simctl create "$SIMULATOR" "iPhone 17 Pro" "$RUNTIME")
fi

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null

xcodegen generate >/dev/null
xcodebuild build-for-testing -scheme SpeechToTextLocalE2E -destination "id=$UDID" -derivedDataPath "$DERIVED" -quiet
xcrun simctl install "$UDID" "$DERIVED/Build/Products/Debug-iphonesimulator/SpeechToTextLocal.app"

# The DEBUG WAV source doesn't require microphone permission. Keep the simulator's privacy decisions untouched.
export TEST_RUNNER_E2E_AUDIO_EN="$AUDIO/english.wav"
export TEST_RUNNER_E2E_AUDIO_EN_PAUSE="$AUDIO/english-live-pause.wav"
export TEST_RUNNER_E2E_AUDIO_HI="$AUDIO/hindi-english.wav"
export TEST_RUNNER_E2E_EXPECT_EN="${E2E_EXPECT_EN:-testing|flow}"
export TEST_RUNNER_E2E_EXPECT_HI="${E2E_EXPECT_HI:-meeting|request|namaste|नमस्ते}"
export TEST_RUNNER_E2E_SCREENSHOTS="$SHOTS"

LOG="$DERIVED/e2e.log"
STATUS=0
xcodebuild test-without-building -scheme SpeechToTextLocalE2E -destination "id=$UDID" -derivedDataPath "$DERIVED" \
    -parallel-testing-enabled NO ${ONLY[@]+"${ONLY[@]}"} >"$LOG" 2>&1 || STATUS=$?
grep -E "Test Case|error:|E2E |\*\* TEST" "$LOG" || true
echo "Screenshots: $SHOTS (full log: $LOG)"
exit $STATUS
