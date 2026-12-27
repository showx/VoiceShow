#!/bin/bash
# Local proof only. Build separately so the desktop app and its data stay untouched.
set -euo pipefail
cd "$(dirname "$0")"
mlx=${MLX_ROOT:-"$PWD/../.venv-mlx/lib/python3.11/site-packages/mlx"}
model=${QWEN_MODEL_DIR:-"$HOME/.cache/huggingface/hub/models--mlx-community--Qwen3-TTS-12Hz-0.6B-Base-4bit/snapshots/0d6bb6fe33f92d47a507e23b9148940e8366ab5b"}
name='VoiceShow Probe'
bundle=com.voiceshow.qwen-sandbox-probe
bin=VoiceShowProbe
swift=(main.swift Studio.swift)
outdir=dist
weight=07dcb37b323614af64624af687876edd5c9a8b442da2a7b549d62f9ba2770ec1
config=ba59b8d2d47746e844f6a96e2232a969d8d89dcc34450fbad94d912bb9ee2e27
case "${1:-}" in
  --custom|--longform|--retake)
    model=${QWEN_MODEL_DIR:-"$PWD/.build/custom"}
    name='VoiceShow CustomVoice'
    bundle=com.voiceshow.qwen-custom-voice
    bin=VoiceShowCustomVoice
    swift=(CustomVoice/*.swift)
    weight=4ab02a20be381700f6e73dbb5efdc424cadf9f1d0652cbffd662872ea41e296a
    config=612cb591b44547319e5c68a78c0e93e4defb57882a4aa9ef5f06cc2f071ed036
    if [[ "$1" == --longform ]]; then
        name='VoiceShow Longform'
        bundle=com.voiceshow.qwen-longform
        bin=VoiceShowLongform
        swift=(Longform/*.swift)
    elif [[ "$1" == --retake ]]; then
        name='VoiceShow Retake'
        bundle=com.voiceshow.qwen-retake
        bin=VoiceShowRetake
        swift=(Retake/*.swift)
    fi
    ;;
  --control)
    # Same unconditioned Base code, isolated from earlier samples and user previews.
    name='VoiceShow Base Control'
    bundle=com.voiceshow.qwen-base-control
    outdir=.build
    ;;
  '') ;;
  *) echo "usage: ./build.sh [--custom | --longform | --retake | --control]" >&2; exit 2 ;;
esac
if [[ $(uname -m) != arm64 || ! -f "$mlx/lib/mlx.metallib" || ! -f "$model/model.safetensors" ]]; then
    echo '需要 Apple Silicon、MLX 0.32.4 原生库和 Qwen3-TTS 0.6B 4bit 权重。请检查 MLX_ROOT 和 QWEN_MODEL_DIR。' >&2
    exit 1
fi
mkdir -p .build dist
stage=$(mktemp -d "$PWD/.build/staging.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
contents="$app/Contents"
res="$contents/Resources"
libs="$contents/Frameworks"
mkdir -p "$contents/MacOS" "$libs" "$res/model/speech_tokenizer"
cp Info.plist "$contents/"
plutil -replace CFBundleName -string "$name" "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$bundle" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string "$bin" "$contents/Info.plist"
cp ../src-tauri/icons/icon.icns "$res/"
cp "$mlx/lib/"{libmlx,libjaccl}.dylib "$libs/"
cp "$mlx/lib/mlx.metallib" "$res/"
cp -L "$model/"{config.json,model.safetensors,vocab.json,merges.txt} "$res/model/"
cp -L "$model/speech_tokenizer/"{config.json,model.safetensors} "$res/model/speech_tokenizer/"
# These two immutable checkpoints have the same transformer dimensions
# and share one codec. Reject partial downloads and incompatible weights.
verify_weight() {
    local digest
    digest=$(shasum -a 256 "$res/model/$1" | cut -d ' ' -f 1)
    shift
    for expected in "$@"; do
        if [[ "$digest" == "$expected" ]]; then return 0; fi
    done
    echo "模型校验失败，未知或不完整的权重 $digest" >&2
    exit 1
}
verify_weight config.json "$config"
verify_weight model.safetensors "$weight"
verify_weight vocab.json ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910
verify_weight merges.txt 599bab54075088774b1733fde865d5bd747cbcc7a547c5bc12610e874e26f5e3
verify_weight speech_tokenizer/config.json ee65bb901c876664ab8707c487157aa1a6ee57c65969b28fb5ec9dc211e68167
verify_weight speech_tokenizer/model.safetensors 836b7b357f5ea43e889936a3709af68dfe3751881acefe4ecf0dbd30ba571258
cp NOTICES.md "$res/"
if [[ "${1:-}" == --longform ]]; then cp Longform/essay.txt "$res/"; fi
if [[ "${1:-}" == --retake ]]; then
    # Sentence marks are for this exact narration. Do not silently apply them to another recording.
    cp dist/long-results/vivian.wav "$res/original.wav"
    if [[ $(shasum -a 256 "$res/original.wav" | cut -d ' ' -f 1) != 5e41fa3d9085568ac30bb755fb73a182ef8134a44bf2644ed69704a659b23ef8 ]]; then
        echo '局部重做验证需要上次已核对句界的长文原声。' >&2
        exit 1
    fi
    cp Retake/lines.json "$res/"
fi
for file in "$libs/"*.dylib; do
    codesign --force --sign - --timestamp=none "$file"
done
for source in Transformer Decoder Inference; do
    xcrun clang++ -arch arm64 -mmacosx-version-min=26.2 -O2 -std=c++20 -Wall -Wextra \
      -isystem "$mlx/include" -c "$source.cpp" -o "$stage/$source.o"
done
xcrun swiftc -target arm64-apple-macosx26.2 -O -import-objc-header Inference.h \
  Probe.swift Tokenizer.swift "${swift[@]}" "$stage/"*.o -L "$libs" -lmlx -lc++ -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$contents/MacOS/$bin"
codesign --force --sign - --timestamp=none --entitlements Sandbox.entitlements "$app"
codesign --verify --deep --strict "$app"
output="$PWD/$outdir/$name.app"
if [[ -e "$output" ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$output/Contents/Info.plist")" == "$bundle" ]]
    mv "$output" "$stage/previous.app"
fi
if ! mv "$app" "$output"; then
    [[ ! -d "$stage/previous.app" ]] || mv "$stage/previous.app" "$output"
    exit 1
fi
echo "$output"
