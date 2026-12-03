#!/bin/bash
# Xcode Run Script phase for the app target: puts the offline speech models into the app's Models folder,
# "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Models" (SpeechModelCatalog.bundledModelsDirectory), as APFS
# clones of the verified cache scripts/fetch-models.sh fills, so a build copies no data and takes no extra disk space.
# fetch-models.sh runs first when the cache lacks a file or one isn't verified. Files already in place (same size and
# modification time) are left alone and files that aren't wanted any more are removed, so the phase runs on every build
# in well under a second once the models are there.
#
# STT_MODEL_SET (a build setting or an environment variable):
#   all    every model (default; 1.8 GB): English, English live, English accurate, Hindi + English and
#          Hindi + English accurate, and the Silero voice activity model
#   small  all but the two accurate models (300 MB), for quicker installs while developing
#   none   no Models folder: the app gets its models some other way
# STT_MODEL_CACHE and STT_LOCAL_MODEL_DIRS: as for scripts/fetch-models.sh.
#
# Hooking it in with XcodeGen (project.yml, the app target only; an app extension finds the app's models through
# SpeechModelCatalog.bundledModelsDirectory):
#
#   targets:
#     <App>:
#       settings:
#         base:
#           ENABLE_USER_SCRIPT_SANDBOXING: NO  # it reads ModelCache/ and writes into the app
#           STT_MODEL_SET: all                 # or small
#       postBuildScripts:
#         - name: Bundle speech models
#           script: '"${SRCROOT}/scripts/bundle-models.sh"'
#           basedOnDependencyAnalysis: false   # run on every build: it checks for changes itself
#
# A post-build script runs after Copy Bundle Resources and before Xcode signs the app, so the models are signed with
# it. In a project without XcodeGen: a Run Script phase at the end of the app target with the same script, "Based on
# dependency analysis" off, and ENABLE_USER_SCRIPT_SANDBOXING = NO.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
table="$root/scripts/models.tsv"
cache=${STT_MODEL_CACHE:-$root/ModelCache}
model_set=${STT_MODEL_SET:-all}

: "${TARGET_BUILD_DIR:?bundle-models.sh is an Xcode Run Script phase: TARGET_BUILD_DIR is not set}"
: "${UNLOCALIZED_RESOURCES_FOLDER_PATH:?bundle-models.sh is an Xcode Run Script phase: UNLOCALIZED_RESOURCES_FOLDER_PATH is not set}"
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Models"

case "$model_set" in
    all | small) ;;
    none)
        rm -rf "$dest"
        echo "bundle-models: STT_MODEL_SET=none, so the app has no Models folder"
        exit 0
        ;;
    *)
        echo "error: STT_MODEL_SET must be all, small or none, not '$model_set'" >&2
        exit 1
        ;;
esac

# The files wanted (models.tsv's path column): no spaces in them.
paths=$(awk -F'\t' -v set="$model_set" '/^#/ || $1 == "id" { next } set == "all" || $2 == "small" { print $3 }' "$table")

# "path<TAB>size<TAB>mtime" for the wanted files under a folder (one stat for all; missing files are left out).
stats() {
    (cd "$1" 2>/dev/null && stat -f '%N%t%z%t%Fm' $paths 2>/dev/null) || true
}

# The cache is complete when every wanted file is there as fetch-models.sh recorded it after checking its SHA-256.
cache_stats=$(stats "$cache")
unverified=$(
    awk -F'\t' '
        FILENAME == ARGV[1] { if ($1 !~ /^#/ && $1 != "id") sha[$3] = $4; next }
        FILENAME == ARGV[2] { stamped[$0] = 1; next }
        $1 != "" && !(($1 "\t" sha[$1] "\t" $2 "\t" $3) in stamped) { bad++ }
        END { print bad + 0 }
    ' "$table" <(cat "$cache/.verified" 2>/dev/null || true) <(printf '%s\n' "$cache_stats")
)
missing=$(( $(grep -c . <<<"$paths") - $(grep -c . <<<"$cache_stats" || true) ))
if [ "$unverified" -gt 0 ] || [ "$missing" -gt 0 ]; then
    echo "bundle-models: the model cache isn't complete: running fetch-models.sh $model_set"
    "$root/scripts/fetch-models.sh" "$model_set"
    cache_stats=$(stats "$cache")
fi

mkdir -p "$dest"

# Clone the files that aren't in the app as they are in the cache.
changed=$(
    awk -F'\t' 'FILENAME == ARGV[1] { have[$0] = 1; next } $1 != "" && !($0 in have) { print $1 }' \
        <(stats "$dest") <(printf '%s\n' "$cache_stats")
)
copied=0
for path in $changed; do
    mkdir -p "$(dirname "$dest/$path")"
    rm -f "$dest/$path"
    cp -c -p "$cache/$path" "$dest/$path" 2>/dev/null || cp -p "$cache/$path" "$dest/$path"
    copied=$((copied + 1))
done

# Remove what isn't wanted any more (a model left out of the set, or an older version's file).
removed=0
while IFS= read -r stale; do
    [ -n "$stale" ] || continue
    rm -f "$dest/$stale"
    removed=$((removed + 1))
done < <(
    cd "$dest" && find . -type f | sed 's|^\./||' |
        awk 'FILENAME == ARGV[1] { want[$0] = 1; next } !($0 in want)' <(printf '%s\n' "$paths") -
)
find "$dest" -mindepth 1 -type d -empty -delete

total=$(du -sh "$dest" | cut -f1)
echo "bundle-models: STT_MODEL_SET=$model_set: $(wc -l <<<"$paths" | tr -d ' ') files ($total) in the app's Models folder; $copied cloned, $removed removed"
