#!/bin/bash
# Puts the offline speech models (scripts/models.tsv) into a local cache, verified by SHA-256, laid out as the app's
# Models folder: scripts/bundle-models.sh copies them into the app from there, and the package's tests read them there.
# A file is cloned from a local copy when one with the right SHA-256 is on this Mac (the Mac apps' model folders),
# and downloaded from the URL in models.tsv otherwise. A verified file is recorded in <cache>/.verified (its path,
# SHA-256, size and modification time to the nanosecond), so later runs check only its size and time instead of
# hashing it again. Runs take turns with a cache (<cache>/.lock: one waits while another, two builds at once say,
# finishes), and each makes its files in a folder of its own in the cache, moving them into place once verified.
#
# Usage: scripts/fetch-models.sh [all | small | <model id>...]
#   all     every model (default): English, English live, English accurate, Hindi + English, Hindi + English accurate
#   small   all but the two accurate models (about 300 MB instead of 1.8 GB)
#   <id>    only these models, such as en-parakeet-110m hinglish-swift (ids are in models.tsv)
#   The Silero voice activity model (0.9 MB) always comes too: every model but the streaming one needs it.
# Environment:
#   STT_MODEL_CACHE       the cache folder (default <repo>/ModelCache, gitignored)
#   STT_LOCAL_MODEL_DIRS  folders with copies to clone, separated by ":" (default the Mac apps' folders:
#                         ~/Library/Application Support/ThumbFree/models and .../VoiceAssistant/models); "" for none
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
table="$root/scripts/models.tsv"
cache=${STT_MODEL_CACHE:-$root/ModelCache}
default_local="$HOME/Library/Application Support/ThumbFree/models:$HOME/Library/Application Support/VoiceAssistant/models"
local_dirs=${STT_LOCAL_MODEL_DIRS-$default_local}
stamp="$cache/.verified"

say() { printf 'fetch-models: %s\n' "$*" >&2; }
fail() { say "error: $*"; exit 1; }

sha256_of() {
    if command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 -r "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

size_of() { stat -f %z "$1"; }
mtime_of() { stat -f %Fm "$1"; }

# The rows wanted: every model of the set, or the models named; plus the voice activity model.
want_set=""
want_ids=" silero-vad "
if [ $# -eq 0 ]; then
    want_set=all
fi

for arg in "$@"; do
    case "$arg" in
        all | small) want_set=$arg ;;
        -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        *)
            awk -F'\t' -v id="$arg" '$1 == id { found = 1 } END { exit !found }' "$table" ||
                fail "unknown model id '$arg' (see scripts/models.tsv)"
            want_ids="$want_ids$arg "
            ;;
    esac
done

rows=$(awk -F'\t' -v set="$want_set" -v ids="$want_ids" '
    /^#/ || $1 == "id" { next }
    set == "all" || (set == "small" && $2 == "small") || index(ids, " " $1 " ") { print }
' "$table")
[ -n "$rows" ] || fail "nothing to fetch"

mkdir -p "$cache"

# One run at a time per cache: the lock on file descriptor 9 is held until the script exits. (lockf on a descriptor
# fails with 75, EX_TEMPFAIL, when another process holds the lock, and with 64 where it can't take a descriptor.)
exec 9>>"$cache/.lock"
lock_status=127
if command -v lockf >/dev/null 2>&1; then
    lock_status=0
    lockf -s -t 0 9 2>/dev/null || lock_status=$?
    if [ "$lock_status" = 75 ]; then
        say "waiting for another fetch-models.sh run with $cache to finish"
        lock_status=0
        lockf -s 9 2>/dev/null || lock_status=$?
    fi
fi

if [ "$lock_status" = 0 ]; then
    # What runs that were stopped left behind.
    rm -rf "$cache"/.staging.*
else
    say "warning: couldn't lock $cache/.lock (lockf: $lock_status), so another run may use the cache at the same time"
fi

staging="$cache/.staging.$$"
rm -rf "$staging"
mkdir "$staging"
trap 'rm -rf "$staging"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
touch "$stamp"

is_stamped() { # path sha size mtime
    grep -qxF "$(printf '%s\t%s\t%s\t%s' "$1" "$2" "$3" "$4")" "$stamp"
}

record() { # path sha file
    local others
    others=$(awk -F'\t' -v path="$1" '$1 != path' "$stamp")
    { [ -n "$others" ] && printf '%s\n' "$others"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(size_of "$3")" "$(mtime_of "$3")"; } \
        >"$staging/verified"
    mv -f "$staging/verified" "$stamp"
}

# A copy of `path` with the right size and SHA-256 in one of the local folders, if any.
local_copy() { # path sha bytes
    local dir candidate
    local IFS=:
    for dir in $local_dirs; do
        candidate="$dir/$1"
        if [ -f "$candidate" ] && [ "$(size_of "$candidate")" = "$3" ] && [ "$(sha256_of "$candidate")" = "$2" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    return 1
}

fetched=0
cloned=0
present=0
while IFS=$'\t' read -r id set path sha bytes url; do
    file="$cache/$path"
    if [ -f "$file" ] && [ "$(size_of "$file")" = "$bytes" ]; then
        if is_stamped "$path" "$sha" "$bytes" "$(mtime_of "$file")"; then
            present=$((present + 1))
            continue
        fi

        if [ "$(sha256_of "$file")" = "$sha" ]; then
            record "$path" "$sha" "$file"
            present=$((present + 1))
            continue
        fi

        say "$path doesn't match its SHA-256: fetching it again"
    fi

    mkdir -p "$(dirname "$file")"
    part="$staging/part"
    rm -f "$part"
    if source=$(local_copy "$path" "$sha" "$bytes"); then
        cp -c -p "$source" "$part" 2>/dev/null || cp -p "$source" "$part"
        how="cloned from $(dirname "$source")"
        cloned=$((cloned + 1))
    else
        say "downloading $path ($(((bytes + 999999) / 1000000)) MB) from $url"
        progress=(-sS)
        [ -t 2 ] && progress=(--progress-bar)
        curl -fL "${progress[@]}" --retry 3 --retry-delay 2 --connect-timeout 30 -o "$part" "$url" ||
            fail "couldn't download $url"
        how="downloaded"
        fetched=$((fetched + 1))
    fi

    actual=$(sha256_of "$part")
    if [ "$actual" != "$sha" ] || [ "$(size_of "$part")" != "$bytes" ]; then
        rm -f "$part"
        fail "$path: SHA-256 $actual, expected $sha"
    fi

    mv -f "$part" "$file"
    record "$path" "$sha" "$file"
    say "$path: $how, SHA-256 verified ($id)"
done <<<"$rows"

say "$(wc -l <<<"$rows" | tr -d ' ') files in $cache: $present already there, $cloned cloned, $fetched downloaded"
