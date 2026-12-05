#!/bin/bash
# Fetches the offline speech engines that Packages/OfflineSpeech links, as iOS xcframeworks with a device slice
# (ios-arm64) and a Simulator slice (ios-arm64_x86_64-simulator), into Packages/OfflineSpeech/Engines (gitignored):
#
# - whisper.xcframework: whisper.cpp 1.9.5 with ggml, a dynamic framework. Metal (its shader library embedded) in the
#   foreground, the CPU backend with Accelerate otherwise: OfflineSpeech chooses per load (`allowGPU`), because iOS
#   forbids GPU work in the background. Core ML encoders are optional: without an `-encoder.mlmodelc` next to a model,
#   whisper.cpp falls back to ggml. This is whisper.cpp's own CI build (release b5454) of the v1.9.5 tag's commit; CI
#   builds leave WHISPER_BUILD_IS_DEV on, so `whisper_version()` says "1.9.5-dev".
# - SherpaOnnxC.xcframework: sherpa-onnx 2.0.1's C API with ONNX Runtime 1.28.2 linked in statically (CPU), a dynamic
#   framework, from sherpa-onnx's `xcframework` release. It was built from commit 222e0d61, the head of the v2.0.1
#   release pull request. That tree differs from the v2.0.1 tag's (af2d8d81) only in Package.swift, the SwiftPM
#   manifest with the checksums of these zips, which was written after they were built.
#
# Both are upstream release artifacts pinned by SHA-256. The engine code is unchanged. For Sherpa we add the
# integration's file-metadata privacy manifest. Other platforms are left out by repackaging the iOS slices with
# `xcodebuild -create-xcframework`. The headers the Swift code compiles against are pinned too (they are the same as
# ThumbFree for Mac's engines), and the C functions it calls are checked in both slices. Dynamic frameworks are embedded
# once in the app and can be shared with its extensions; SwiftPM binary targets need no build settings in the app.
#
# The licence notices for everything linked in are committed in Sources/OfflineSpeech/Resources/Notices and ship in the
# package's resource bundle (`OfflineSpeechNotices` in Swift). `--notices` rebuilds the engines' two notices from
# licence files pinned by SHA-256 (git then shows no change unless a pin changed).
#
# Runs take turns (build/engines/.lock: one waits while another, two builds at once say, finishes). Each unpacks and
# builds in a folder of its own (build/engines/run.<pid>), and Engines/ and the notices are replaced only when complete.
#
# Usage: scripts/fetch-engines.sh [--force] [--notices]
#   --force    download and repackage again even when Engines/ matches the pins
#   --notices  also rewrite whisper-NOTICE.txt and SherpaOnnxC-NOTICE.txt (needs the network)
# Environment: STT_ENGINE_DOWNLOADS, the folder the zips are kept in (default build/engines/downloads).
set -euo pipefail

whisper_version=1.9.5
whisper_commit=d1be6fde11ac6e0407606b4e42fe72d34add8037
whisper_release=b5454
whisper_zip=whisper-$whisper_release-xcframework.zip
whisper_url=https://github.com/ggml-org/whisper.cpp/releases/download/$whisper_release/$whisper_zip
whisper_sha256=e57f8c48933000acabc13bb913fbe82805d483a2deff692cc6738836bd92393b
whisper_header_sha256=a7d19f7feb5be52426628ff07e0602de28a30dc4312d0d0603e1e536753f76dd
whisper_license_sha256=94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d

sherpa_version=2.0.1
sherpa_commit=af2d8d81dbfa61c4cea4c568da78f3982edca005
sherpa_build_commit=222e0d61637abd1bcd55d634fc6ad847ed599146
sherpa_zip=sherpa-onnx-v$sherpa_version-ios-shared-onnxruntime-static.xcframework.zip
sherpa_url=https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/$sherpa_zip
sherpa_sha256=fc4c665e694322ced5393aafafaae6bb3e0a7449d98d5db60bc220ac7ac4cbc9
sherpa_header_sha256=5698f38ba09ad2bdf085c56a6cbbd7741acf15e25f4ce5c7097b9702cadf437f
sherpa_license_sha256=cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30

# The ONNX Runtime inside SherpaOnnxC is the static iOS build in csukuangfj/onnxruntime-libs v1.28.2 (see sherpa-onnx's
# build-ios-shared-sherpa-with-static-onnxruntime.sh). Its licence and third-party notices come from the same release's
# macOS package, as for ThumbFree for Mac: ONNX Runtime's own repository is no longer online.
onnxruntime_version=1.28.2
onnxruntime_commit=33ca9628233dc8f002435e868d4c2e9f82766ca1
onnxruntime_package=onnxruntime-osx-arm64-$onnxruntime_version
onnxruntime_url=https://github.com/csukuangfj/onnxruntime-libs/releases/download/v$onnxruntime_version/$onnxruntime_package.zip
onnxruntime_package_sha256=d9e5c0c79929e201f5b8eb095e6809a91ce78be9866a1bca0dfab7e20b40ae40
onnxruntime_license_sha256=2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c
onnxruntime_notices_sha256=0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2

# The libraries sherpa-onnx 2.0.1's build links in (its cmake folder, and kaldi-decoder's for kaldifst), at the
# versions it uses: the same set as ThumbFree for Mac's notice (its scripts/engines/build-sherpa-onnx.sh). Since 2.0.0,
# sherpa-onnx's text-to-speech no longer uses espeak-ng or piper-phonemize, so this iOS build (which has text-to-speech)
# adds none.
kissfft_commit=febd4caeed32e33ad8b2e0bb5ea77542c40f18ec
darts_clone_commit=87b71afd6cf784953e3c08f24c64203397f3b724
threadpool_commit=9a42ec1329f259a5f4881a291db1dcb8f2ad9040
hclust_cpp_version=2026-02-25
utf8proc_version=2.12.0
json_version=3.12.0
eigen_version=5.0.1
kaldi_native_fbank_version=1.22.4
kaldi_decoder_version=0.3.0
kaldifst_version=1.8.0
openfst_version=1.8.5-2026-07-09
simple_sentencepiece_version=0.7
onnxruntime_eigen_commit=1d8b82b0740839c0de7f1242a3585e3390ff5f33
eigen_archive=https://gitlab.com/libeigen/eigen/-/archive
github=https://raw.githubusercontent.com

# Every C function OfflineSpeech calls; both slices must export each one.
whisper_symbols="whisper_version whisper_log_set whisper_context_default_params
whisper_init_from_file_with_params_no_state whisper_init_state whisper_free whisper_free_state whisper_full_default_params
whisper_full_with_state whisper_full_n_segments_from_state whisper_full_get_segment_text_from_state
whisper_full_n_tokens_from_state whisper_full_get_token_p_from_state whisper_vad_default_context_params
whisper_vad_default_params whisper_vad_init_from_file_with_params whisper_vad_detect_speech
whisper_vad_segments_from_probs whisper_vad_segments_n_segments whisper_vad_segments_get_segment_t0
whisper_vad_segments_get_segment_t1 whisper_vad_free_segments whisper_vad_free ggml_backend_dev_count"
sherpa_symbols="SherpaOnnxGetVersionStr SherpaOnnxGetOnnxruntimeVersionStr SherpaOnnxCreateOfflineRecognizer
SherpaOnnxDestroyOfflineRecognizer SherpaOnnxCreateOfflineStream SherpaOnnxDestroyOfflineStream
SherpaOnnxAcceptWaveformOffline SherpaOnnxDecodeOfflineStream SherpaOnnxGetOfflineStreamResult
SherpaOnnxDestroyOfflineRecognizerResult SherpaOnnxCreateOnlineRecognizer SherpaOnnxDestroyOnlineRecognizer
SherpaOnnxCreateOnlineStream SherpaOnnxDestroyOnlineStream SherpaOnnxOnlineStreamAcceptWaveform
SherpaOnnxOnlineStreamInputFinished SherpaOnnxIsOnlineStreamReady SherpaOnnxDecodeOnlineStream
SherpaOnnxGetOnlineStreamResult SherpaOnnxDestroyOnlineRecognizerResult SherpaOnnxOnlineStreamIsEndpoint
SherpaOnnxOnlineStreamReset SherpaOnnxCreateOnlinePunctuation SherpaOnnxDestroyOnlinePunctuation
SherpaOnnxOnlinePunctuationAddPunct SherpaOnnxOnlinePunctuationFreeText"

root=$(cd "$(dirname "$0")/.." && pwd)
package=$root/Packages/OfflineSpeech
engines=$package/Engines
sherpa_privacy=$package/Packaging/SherpaOnnxC/PrivacyInfo.xcprivacy
notices=$package/Sources/OfflineSpeech/Resources/Notices
work=$root/build/engines
downloads=${STT_ENGINE_DOWNLOADS:-$work/downloads}

force=0
write_notices=0
for arg in "$@"; do
  case $arg in
    --force) force=1 ;;
    --notices) write_notices=1 ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) echo "fetch-engines: unknown option $arg" >&2; exit 2 ;;
  esac
done

for tool in curl shasum unzip xcodebuild lipo nm vtool codesign; do
  if ! command -v "$tool" > /dev/null; then
    echo "fetch-engines: needs $tool (install Xcode and its command line tools)" >&2
    exit 1
  fi
done

# One run at a time: the lock on file descriptor 9 is held until the script exits. (lockf on a descriptor fails with
# 75, EX_TEMPFAIL, when another process holds the lock, and with 64 where it can't take a descriptor.)
mkdir -p "$work"
exec 9>> "$work/.lock"
lock_status=127
if command -v lockf > /dev/null; then
  lock_status=0
  lockf -s -t 0 9 2> /dev/null || lock_status=$?
  if [[ $lock_status == 75 ]]; then
    echo "fetch-engines: waiting for another fetch-engines.sh run to finish"
    lock_status=0
    lockf -s 9 2> /dev/null || lock_status=$?
  fi
fi

if [[ $lock_status == 0 ]]; then
  # What runs that were stopped left behind (and the folders of this script's versions before run.<pid>).
  rm -rf "$work"/run.* "$work/unpacked" "$work/out" "$work/licenses"
else
  echo "fetch-engines: warning: couldn't lock $work/.lock (lockf: $lock_status), so another run may work at the" \
    "same time" >&2
fi

run=$work/run.$$
partial=""
rm -rf "$run"
mkdir -p "$run"
trap 'rm -rf "$run" ${partial:+"$partial"}' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sha256() { shasum -a 256 "$1" | cut -d ' ' -f 1; }

# check_file FILE SHA256
check_file() {
  local actual
  actual=$(sha256 "$1")
  if [[ $actual != "$2" ]]; then
    echo "fetch-engines: $1 has SHA-256 $actual, expected $2" >&2
    exit 1
  fi
}

# fetch URL NAME SHA256: downloads into $downloads, unless a file with that hash is already there. The download is
# moved into place once verified, so a run that shares the folder (STT_ENGINE_DOWNLOADS) never sees part of it.
fetch() {
  local file=$downloads/$2
  mkdir -p "$downloads"
  if [[ -f $file && $(sha256 "$file") == "$3" ]]; then
    return
  fi

  echo "fetch-engines: downloading $1"
  partial=$file.part.$$
  curl --fail --location --silent --show-error --retry 5 --retry-all-errors --output "$partial" "$1"
  check_file "$partial" "$3"
  mv -f "$partial" "$file"
  partial=""
}

# check_slice BINARY PLATFORM ARCHS SYMBOLS: the Mach-O is built for PLATFORM (IOS or IOSSIMULATOR), has exactly the
# architectures ARCHS, and exports every symbol in SYMBOLS from each of them.
check_slice() {
  local binary=$1 platform=$2 archs=$3 symbols=$4 arch exported symbol missing=""
  if [[ $(lipo -archs "$binary" | tr ' ' '\n' | sort | xargs) != "$archs" ]]; then
    echo "fetch-engines: $binary has the architectures $(lipo -archs "$binary"), expected $archs" >&2
    exit 1
  fi

  for arch in $archs; do
    if ! vtool -arch "$arch" -show-build "$binary" | grep -q "platform $platform\$"; then
      echo "fetch-engines: the $arch slice of $binary isn't built for $platform" >&2
      exit 1
    fi

    exported=$(nm -gU -arch "$arch" "$binary" | awk '{ print $3 }')
    for symbol in $symbols; do
      grep -qx "_$symbol" <<< "$exported" || missing="$missing $arch:$symbol"
    done
  done

  if [[ -n $missing ]]; then
    echo "fetch-engines: $binary doesn't export$missing" >&2
    exit 1
  fi
}

# repackage NAME SOURCE: the iOS device and Simulator slices of the xcframework SOURCE, with their dSYMs where SOURCE
# has them, as $run/Engines/NAME.xcframework.
repackage() {
  local name=$1 source=$2 args=() id
  for id in ios-arm64 ios-arm64_x86_64-simulator; do
    args+=(-framework "$source/$id/$name.framework")
    if [[ -d $source/$id/dSYMs/$name.framework.dSYM ]]; then
      args+=(-debug-symbols "$source/$id/dSYMs/$name.framework.dSYM")
    elif [[ -d $source/$id/dSYMs/$name.dSYM ]]; then
      args+=(-debug-symbols "$source/$id/dSYMs/$name.dSYM")
    fi
  done

  xcodebuild -create-xcframework "${args[@]}" -output "$run/Engines/$name.xcframework" > /dev/null
}

pins="whisper.cpp $whisper_version $whisper_commit $whisper_zip $whisper_sha256
sherpa-onnx $sherpa_version $sherpa_build_commit $sherpa_zip $sherpa_sha256
onnxruntime $onnxruntime_version $onnxruntime_commit (static, inside SherpaOnnxC)
SherpaOnnxC PrivacyInfo.xcprivacy $(shasum -a 256 "$sherpa_privacy" | cut -d' ' -f1)"

if [[ $force == 0 && -f $engines/PINS && $(cat "$engines/PINS") == "$pins" && -d $engines/whisper.xcframework ]] &&
  cmp -s "$sherpa_privacy" "$engines/SherpaOnnxC.xcframework/ios-arm64/SherpaOnnxC.framework/PrivacyInfo.xcprivacy" &&
  cmp -s "$sherpa_privacy" "$engines/SherpaOnnxC.xcframework/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/PrivacyInfo.xcprivacy"; then
  echo "fetch-engines: Engines/ is up to date (whisper.cpp $whisper_version, sherpa-onnx $sherpa_version)"
else
  fetch "$whisper_url" "$whisper_zip" "$whisper_sha256"
  fetch "$sherpa_url" "$sherpa_zip" "$sherpa_sha256"

  mkdir -p "$run/unpacked/whisper" "$run/unpacked/sherpa" "$run/Engines"
  unzip -q "$downloads/$whisper_zip" -d "$run/unpacked/whisper"
  unzip -q "$downloads/$sherpa_zip" -d "$run/unpacked/sherpa"
  whisper_source=$run/unpacked/whisper/build-apple/whisper.xcframework
  sherpa_source=$run/unpacked/sherpa/SherpaOnnxC.xcframework

  for id in ios-arm64 ios-arm64_x86_64-simulator; do
    check_file "$whisper_source/$id/whisper.framework/Headers/whisper.h" "$whisper_header_sha256"
    check_file "$sherpa_source/$id/SherpaOnnxC.framework/Headers/sherpa-onnx/c-api/c-api.h" "$sherpa_header_sha256"
    # sherpa checks regular model files with stat; the containing app's manifest can't cover a dynamic library.
    # The upstream slices are ad-hoc signed. Reseal the local packaging, not the pinned upstream ZIP.
    cp "$sherpa_privacy" "$sherpa_source/$id/SherpaOnnxC.framework/PrivacyInfo.xcprivacy"
    codesign --force --sign - --timestamp=none "$sherpa_source/$id/SherpaOnnxC.framework"
  done

  check_slice "$whisper_source/ios-arm64/whisper.framework/whisper" IOS arm64 "$whisper_symbols"
  check_slice "$whisper_source/ios-arm64_x86_64-simulator/whisper.framework/whisper" IOSSIMULATOR "arm64 x86_64" \
    "$whisper_symbols"
  check_slice "$sherpa_source/ios-arm64/SherpaOnnxC.framework/SherpaOnnxC" IOS arm64 "$sherpa_symbols"
  check_slice "$sherpa_source/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/SherpaOnnxC" IOSSIMULATOR \
    "arm64 x86_64" "$sherpa_symbols"

  repackage whisper "$whisper_source"
  repackage SherpaOnnxC "$sherpa_source"

  printf '%s\n' "$pins" > "$run/Engines/PINS"

  # Swaps in the complete folder.
  if [[ -e $engines ]]; then
    mv "$engines" "$run/previous"
  fi

  mv "$run/Engines" "$engines"
  echo "fetch-engines: Engines/whisper.xcframework (whisper.cpp $whisper_version) and" \
    "Engines/SherpaOnnxC.xcframework (sherpa-onnx $sherpa_version, ONNX Runtime $onnxruntime_version) are ready"
fi

if [[ $write_notices == 0 ]]; then
  for notice in whisper-NOTICE.txt SherpaOnnxC-NOTICE.txt models-NOTICE.txt; do
    if [[ ! -s $notices/$notice ]]; then
      echo "fetch-engines: $notices/$notice is missing (git checkout it, or run with --notices)" >&2
      exit 1
    fi
  done

  exit 0
fi

# The engines' notices, from licence files pinned by SHA-256, written in $run and then moved into place.
licenses=$run/licenses
mkdir -p "$licenses" "$notices"

# license URL NAME SHA256
license() {
  curl --fail --location --silent --show-error --retry 5 --retry-all-errors --output "$licenses/$2" "$1"
  check_file "$licenses/$2" "$3"
}

section() {
  local rule=================================================================================
  printf '\n%s\n%s\n%s\n\n' "$rule" "$1" "$rule"
}

license "$github/ggml-org/whisper.cpp/$whisper_commit/LICENSE" whisper-LICENSE "$whisper_license_sha256"
{
  echo "whisper.xcframework: whisper.cpp $whisper_version (https://github.com/ggml-org/whisper.cpp, commit"
  echo "$whisper_commit) with ggml, as whisper.cpp's own build of that commit for Apple platforms: the"
  echo "$whisper_zip asset of its release $whisper_release"
  echo "(SHA-256 $whisper_sha256), of which only the iOS"
  echo "slices are used, unmodified. whisper.cpp and ggml are under the license that follows."
  section "whisper.cpp and ggml"
  cat "$licenses/whisper-LICENSE"
} > "$run/whisper-NOTICE.txt"

license "$github/k2-fsa/sherpa-onnx/$sherpa_commit/LICENSE" LICENSE "$sherpa_license_sha256"
license "$github/mborgerding/kissfft/$kissfft_commit/COPYING" kissfft-COPYING \
  a2840585f8411be8e6826a31ef15ae65c950bd74a2437a73b013398a934ad0c6
license "$github/mborgerding/kissfft/$kissfft_commit/LICENSES/BSD-3-Clause" kissfft-BSD-3-Clause \
  4d6bcab46f27d6d0c878e8305d4bdcfe040d52bf6656b9771f04c9fb9902c0ed
license "$github/s-yata/darts-clone/$darts_clone_commit/COPYING.md" darts-clone-COPYING.md \
  c6ab19db56ed127201dfb05346ea702ab53c4e387f43eafc343a7f4c2f2ae91e
license "$github/progschj/ThreadPool/$threadpool_commit/COPYING" threadpool-COPYING \
  8afbc5160151ecc1fc27dce6cb03e4af8fb1033d59848107ce7561161242b0c7
license "$github/csukuangfj/hclust-cpp/$hclust_cpp_version/LICENSE" hclust-cpp-LICENSE \
  e361d842da1d290351860ad6dcce2673a1e42e4f873a3ae1ff4eb92c6adaa882
license "$github/JuliaStrings/utf8proc/v$utf8proc_version/LICENSE.md" utf8proc-LICENSE.md \
  3b510150d34f248a221bb88e1d811238d6c6c18b51231822c42974c39bb07256
license "$github/nlohmann/json/v$json_version/LICENSE.MIT" json-LICENSE.MIT \
  46a65cffd1ea955132d95a8dd921640714a8d6b537d2e4e482d31145ae95b603
license "$github/csukuangfj/kaldi-native-fbank/v$kaldi_native_fbank_version/LICENSE" kaldi-native-fbank-LICENSE \
  "$sherpa_license_sha256"
license "$github/k2-fsa/kaldi-decoder/v$kaldi_decoder_version/LICENSE" kaldi-decoder-LICENSE "$sherpa_license_sha256"
license "$github/k2-fsa/kaldifst/v$kaldifst_version/LICENSE" kaldifst-LICENSE \
  a682d6efd1ee5dee08a8e405c233c2c198ea70ae0718129daa83ab58cfe31c5d
license "$github/csukuangfj/openfst/v$openfst_version/COPYING" openfst-COPYING \
  4300529197035fd3452350718a0b8cee984e9412c9932d7f35fcde849fc97a4b
license "$github/pkufool/simple-sentencepiece/v$simple_sentencepiece_version/LICENSE" simple-sentencepiece-LICENSE \
  c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4
# Both Eigens have the same license file (from the GitHub mirror of Eigen's repository that ONNX Runtime uses).
license "$github/eigen-mirror/eigen/$eigen_version/COPYING.MPL2" eigen-COPYING.MPL2 \
  66a3107d5ad6a058aab753eaac2047ccb2ed0e39465dd0fe5844da3e300d5172
license "$github/eigen-mirror/eigen/$onnxruntime_eigen_commit/COPYING.MPL2" onnxruntime-eigen-COPYING.MPL2 \
  66a3107d5ad6a058aab753eaac2047ccb2ed0e39465dd0fe5844da3e300d5172

fetch "$onnxruntime_url" "$onnxruntime_package.zip" "$onnxruntime_package_sha256"
unzip -q -o -j -d "$licenses/onnxruntime" "$downloads/$onnxruntime_package.zip" "$onnxruntime_package/LICENSE" \
  "$onnxruntime_package/ThirdPartyNotices.txt" "$onnxruntime_package/VERSION_NUMBER" \
  "$onnxruntime_package/GIT_COMMIT_ID"
check_file "$licenses/onnxruntime/LICENSE" "$onnxruntime_license_sha256"
check_file "$licenses/onnxruntime/ThirdPartyNotices.txt" "$onnxruntime_notices_sha256"
if [[ $(cat "$licenses/onnxruntime/VERSION_NUMBER") != "$onnxruntime_version" ||
  $(cat "$licenses/onnxruntime/GIT_COMMIT_ID") != "$onnxruntime_commit" ]]; then
  echo "fetch-engines: $onnxruntime_package.zip isn't ONNX Runtime $onnxruntime_version at $onnxruntime_commit" >&2
  exit 1
fi

{
  echo "SherpaOnnxC.xcframework: sherpa-onnx $sherpa_version (https://github.com/k2-fsa/sherpa-onnx), its C API with"
  echo "the libraries its build links in, and ONNX Runtime $onnxruntime_version (https://onnxruntime.ai) linked in"
  echo "statically: sherpa-onnx's own iOS build, the asset"
  echo "$sherpa_zip of its xcframework release"
  echo "(SHA-256 $sherpa_sha256), built from commit"
  echo "$sherpa_build_commit, whose code is that of the v$sherpa_version tag. Used unmodified."
  echo "Inside, under the licenses that follow, each from the library's own repository at the version used:"
  echo "- Apache License 2.0: sherpa-onnx $sherpa_version, and kaldi-native-fbank $kaldi_native_fbank_version," \
    "kaldi-decoder $kaldi_decoder_version and"
  echo "  simple-sentencepiece $simple_sentencepiece_version, which have the same license file; kaldifst" \
    "$kaldifst_version (in kaldi-decoder) and OpenFst ${openfst_version%%-*},"
  echo "  with their own."
  echo "- KISS FFT (commit $kissfft_commit, in kaldi-native-fbank): BSD 3-Clause."
  echo "- darts-clone (in simple-sentencepiece): BSD 2-Clause."
  echo "- ThreadPool by Jakob Progsch and Vaclav Zeman (in simple-sentencepiece): zlib License."
  echo "- hclust-cpp with fastcluster ($hclust_cpp_version): BSD 2-Clause."
  echo "- utf8proc $utf8proc_version: MIT, with the Unicode data license."
  echo "- nlohmann/json $json_version: MIT."
  echo "- Eigen: Mozilla Public License 2.0. Eigen is used unmodified, in two versions, whose source code is at:"
  echo "  - Eigen $eigen_version, in kaldi-decoder:"
  echo "    $eigen_archive/$eigen_version/eigen-$eigen_version.tar.gz"
  echo "  - Eigen 3.4.90 at commit $onnxruntime_eigen_commit, in ONNX Runtime:"
  echo "    $eigen_archive/$onnxruntime_eigen_commit/eigen-$onnxruntime_eigen_commit.tar.gz"
  echo "- ONNX Runtime $onnxruntime_version (commit $onnxruntime_commit), with its MLAS kernels: MIT."
  echo "  ONNX Runtime builds in other open source software, listed with their licenses in its third-party"
  echo "  notices below. Those notices come from $onnxruntime_package.zip in"
  echo "  https://github.com/csukuangfj/onnxruntime-libs/releases/tag/v$onnxruntime_version, the release whose"
  echo "  static iOS build this framework links: ONNX Runtime's own repository is no longer online."
  section "Apache License 2.0: sherpa-onnx, kaldi-native-fbank, kaldi-decoder, simple-sentencepiece"
  cat "$licenses/LICENSE"
  section "kaldifst"
  cat "$licenses/kaldifst-LICENSE"
  section "OpenFst"
  cat "$licenses/openfst-COPYING"
  section "KISS FFT"
  cat "$licenses/kissfft-COPYING"
  echo
  cat "$licenses/kissfft-BSD-3-Clause"
  section "darts-clone"
  cat "$licenses/darts-clone-COPYING.md"
  section "ThreadPool"
  cat "$licenses/threadpool-COPYING"
  section "hclust-cpp (fastcluster)"
  cat "$licenses/hclust-cpp-LICENSE"
  section "utf8proc"
  cat "$licenses/utf8proc-LICENSE.md"
  section "nlohmann/json"
  cat "$licenses/json-LICENSE.MIT"
  section "Eigen"
  cat "$licenses/eigen-COPYING.MPL2"
  section "ONNX Runtime"
  cat "$licenses/onnxruntime/LICENSE"
  section "ONNX Runtime: third-party notices"
  cat "$licenses/onnxruntime/ThirdPartyNotices.txt"
} > "$run/SherpaOnnxC-NOTICE.txt"

mv -f "$run/whisper-NOTICE.txt" "$run/SherpaOnnxC-NOTICE.txt" "$notices/"
echo "fetch-engines: wrote whisper-NOTICE.txt and SherpaOnnxC-NOTICE.txt in $notices"
