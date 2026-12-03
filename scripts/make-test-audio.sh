#!/bin/bash
# Makes the speech the OfflineSpeech tests transcribe, with macOS text-to-speech (`say`), into
# Packages/OfflineSpeech/Tests/Audio (gitignored): mono 16-bit WAVs, each with a .txt of what's
# said. English is Samantha (en_US); Hindi is Lekha (hi_IN), written in Devanagari, which the Hindi + English models
# should type in Roman letters.
#
# Usage: scripts/make-test-audio.sh [--force]   (--force makes the files again even when they're there)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/Packages/OfflineSpeech/Tests/Audio"
force=0
[ "${1:-}" = "--force" ] && force=1
mkdir -p "$out"
made=0

# name voice sample-rate text ([[slnc ms]] is a pause, left out of the .txt)
clip() {
    local wav="$out/$1.wav" txt="$out/$1.txt"
    if [ "$force" = 0 ] && [ -s "$wav" ] && [ -s "$txt" ]; then
        return
    fi

    say -v "$2" --file-format=WAVE --data-format="LEI16@$3" -o "$wav" -- "$4"
    printf '%s\n' "$4" | sed -E 's/ *\[\[slnc [0-9]+\]\] */ /g' >"$txt"
    made=$((made + 1))
}

clip english Samantha 16000 \
    "Please send the quarterly report to the marketing team before Friday afternoon."

# The same sentence at a microphone's 48 kHz, for the conversion to 16 kHz.
clip english-48k Samantha 48000 \
    "Please send the quarterly report to the marketing team before Friday afternoon."

# About 40 seconds in eight sentences with pauses between them: longer than one piece for every model (14 s for
# Whisper, 30 s for Parakeet), so it's cut at pauses.
clip english-long Samantha 16000 "Good morning everyone, thank you for joining the weekly planning meeting. [[slnc 900]] \
First, the mobile team finished the new onboarding screens last Thursday. [[slnc 900]] \
Second, we still need to fix the crash that happens when the network connection drops. [[slnc 900]] \
Third, the design review for the settings page is scheduled for next Monday at ten. [[slnc 900]] \
Please add your questions to the shared document before the end of the day. [[slnc 900]] \
We will also talk about the budget for the next quarter and the hiring plan. [[slnc 900]] \
Finally, remember to update your tasks so that everyone knows what is blocked. [[slnc 900]] \
That is all for today, have a great week."

# Spoken punctuation for the formatter: "question mark" and "new line". (Parakeet hears Samantha's "comma" after a
# name as "Kama"; the formatter vectors cover "comma".)
clip english-commands Samantha 16000 \
    "Can we move the meeting to Tuesday question mark [[slnc 700]] New line. [[slnc 500]] Thanks for the update"

clip hindi Lekha 16000 \
    "नमस्ते, मैं कल सुबह दस बजे ऑफिस पहुँचूँगा। उसके बाद हम नए प्रोजेक्ट के बारे में मीटिंग करेंगे।"

# Mixed Hindi and English for the vocabulary. Lekha's English words come out garbled: her "pull request" is
# "pul request" to the fast model (which the vocabulary fixes), her "GitHub" is "githa" or "guitar" and her
# "Copilot" "kaapilak".
clip hindi-vocabulary Lekha 16000 \
    "आज मैंने GitHub पर एक नया फ़ीचर बनाया, और फिर pull request भेज दी।"

echo "make-test-audio: $made made, in $out"
