#!/bin/bash
# Use the actual archived resources with an isolated local executable, never the release ID.
set -euo pipefail
cd "$(dirname "$0")"
archive=${ARCHIVE_PATH:-"$PWD/dist/VoiceShow.xcarchive"}
sourceApp="$archive/Products/Applications/VoiceShow.app"
codesign --verify --strict --deep "$sourceApp"
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/smoke.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/VoiceShowSmoke.app"
cp -cR "$sourceApp" "$app"
contents="$app/Contents"
plutil -replace CFBundleIdentifier -string com.shengsheng.voiceshow.smoke "$contents/Info.plist"
plutil -replace CFBundleExecutable -string VoiceShowSmoke "$contents/Info.plist"
rm "$contents/MacOS/VoiceShow"
shared=../sandbox-poc
for name in Transformer Decoder Inference; do
    xcrun clang++ -arch arm64 -mmacosx-version-min=26.2 -O2 -std=c++20 \
      -isystem .build/include -c "$shared/$name.cpp" -o "$stage/$name.o"
done
xcrun swiftc -swift-version 6 -O -target arm64-apple-macosx26.2 -import-objc-header "$shared/Inference.h" \
  Engine/*.swift Tests/*.swift "$shared/Tokenizer.swift" "$shared/CustomVoice/Voices.swift" \
  "$shared/Longform/Segment.swift" "$stage/"*.o -L "$contents/Frameworks" -lmlx -lc++ \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$contents/MacOS/VoiceShowSmoke"
codesign --force -s - --options 0 --entitlements VoiceShow.entitlements "$app"
codesign --verify --strict --deep "$app"
"$contents/MacOS/VoiceShowSmoke"
codesign --verify --strict --deep "$sourceApp"
