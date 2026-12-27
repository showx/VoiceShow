#!/bin/bash
# Create a local archive. Distribution signing is performed separately on export.
set -euo pipefail
cd "$(dirname "$0")"
./prepare.sh
build=${BUILD_NUMBER:-1}
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'BUILD_NUMBER 必须是正整数。' >&2; exit 1; }
archive=${ARCHIVE_PATH:-"$PWD/dist/VoiceShow.xcarchive"}
if [[ -e "$archive" ]]; then
  archive="$PWD/dist/VoiceShow-$build-$(date +%Y%m%d-%H%M%S).xcarchive"
fi
xcodebuild -project VoiceShow.xcodeproj -scheme VoiceShow -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$PWD/.build/DerivedData" \
  -archivePath "$archive" archive CODE_SIGN_IDENTITY=- CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  CURRENT_PROJECT_VERSION="$build"
app="$archive/Products/Applications/VoiceShow.app"
codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = com.shengsheng.voiceshow
echo "$archive"
