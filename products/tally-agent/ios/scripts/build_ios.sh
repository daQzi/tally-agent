#!/usr/bin/env bash
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$IOS_DIR/../../.." && pwd)"

MODE="${1:---simulator}"

python3 "$ROOT_DIR/scripts/sync_i18n.py" --check
python3 "$IOS_DIR/generate_xcodeproj.py"

if [ "$MODE" = "--simulator" ]; then
  "$ROOT_DIR/scripts/build_transport_core.sh" --ios-sim
  xcodebuild \
    -project "$IOS_DIR/DingPin.xcodeproj" \
    -scheme DingPin \
    -configuration Debug \
    -sdk iphonesimulator \
    -destination "generic/platform=iOS Simulator" \
    -derivedDataPath "$IOS_DIR/build/DerivedData" \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    CODE_SIGNING_ALLOWED=NO \
    build
elif [ "$MODE" = "--unsigned-ipa" ]; then
  "$ROOT_DIR/scripts/build_transport_core.sh" --ios-device
  BUILD_DIR="$IOS_DIR/build"
  xcodebuild \
    -project "$IOS_DIR/DingPin.xcodeproj" \
    -scheme DingPin \
    -configuration Release \
    -sdk iphoneos \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$BUILD_DIR/DerivedData" \
    ARCHS=arm64 \
    CODE_SIGNING_ALLOWED=NO \
    build

  APP="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/Tally.app"
  VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Info.plist")"
  IPA="Tally-Agent-v${VERSION}-iOS-unsigned.ipa"
  STAGE="$(mktemp -d "$BUILD_DIR/.ipa.XXXXXX")"
  trap 'rm -rf "$STAGE"' EXIT
  mkdir "$STAGE/Payload"
  ditto "$APP" "$STAGE/Payload/Tally.app"
  ditto -c -k --norsrc --keepParent "$STAGE/Payload" "$STAGE/$IPA"
  python3 "$ROOT_DIR/scripts/ios_ipa.py" "$STAGE/$IPA"
  mv -f "$STAGE/$IPA" "$BUILD_DIR/$IPA"
  echo "Unsigned IPA (sign before installing): $BUILD_DIR/$IPA"
elif [ "$MODE" = "--archive" ]; then
  "$ROOT_DIR/scripts/build_transport_core.sh" --ios
  xcodebuild \
    -project "$IOS_DIR/DingPin.xcodeproj" \
    -scheme DingPin \
    -configuration Release \
    -sdk iphoneos \
    -destination "generic/platform=iOS" \
    -archivePath "$IOS_DIR/build/Tally.xcarchive" \
    archive
else
  echo "Usage: $0 [--simulator | --unsigned-ipa | --archive]" >&2
  exit 1
fi
