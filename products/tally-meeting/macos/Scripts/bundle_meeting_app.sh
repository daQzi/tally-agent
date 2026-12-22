#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  fi
fi

CONFIG="debug"
UNIVERSAL=0
LOCAL_TALLY=0

for arg in "$@"; do
  case "$arg" in
    --release) CONFIG="release" ;;
    --universal) UNIVERSAL=1 ;;
    --local-tally) LOCAL_TALLY=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

DEFAULT_LOCAL_SIGN_IDENTITY="${TALLY_LOCAL_SIGN_IDENTITY:-Tally Local Dev}"
if [[ "$LOCAL_TALLY" -eq 1 ]]; then
  if ! security find-identity -v -p codesigning | grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\""; then
    echo "Missing signing identity '$DEFAULT_LOCAL_SIGN_IDENTITY'. Run Scripts/setup_local_codesign.sh first." >&2
    exit 1
  fi
  CODESIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
fi

echo "[bundle_meeting_app] Building TallyMeeting ($CONFIG, universal=$UNIVERSAL)..."
EXTRA_LINK_FLAGS=()
if [[ "$CONFIG" == "release" ]]; then
  EXTRA_LINK_FLAGS=(-Xlinker -dead_strip)
fi
if [[ "$UNIVERSAL" -eq 1 ]]; then
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product TallyMeeting
  BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)"
else
  swift build -c "$CONFIG" ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product TallyMeeting
  BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
fi

BIN_PATH="$BIN_DIR/TallyMeeting"
[[ -f "$BIN_PATH" ]] || { echo "ERROR: Built binary not found at $BIN_PATH" >&2; exit 1; }

mkdir -p "$PROJECT_DIR/build"
LOCAL_STAGE="$(mktemp -d "$PROJECT_DIR/build/.tally-meeting.XXXXXX")"
APP_DIR="$LOCAL_STAGE/Tally Meeting.app"
trap 'rm -rf "$LOCAL_STAGE"' EXIT
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/TallyMeeting"
chmod +x "$MACOS_DIR/TallyMeeting"

if [[ "$CONFIG" == "release" ]]; then
  strip -x "$MACOS_DIR/TallyMeeting" || true
fi

if [[ "$UNIVERSAL" -eq 1 ]]; then
  APP_ARCHS="$(lipo -archs "$MACOS_DIR/TallyMeeting")"
  if [[ "$APP_ARCHS" != *"arm64"* || "$APP_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal binary missing arm64/x86_64 (got: $APP_ARCHS)" >&2
    exit 1
  fi
fi

# Verify zero openuu linkage in standalone Tally Meeting binary
if otool -L "$MACOS_DIR/TallyMeeting" | grep -iq "openuu"; then
  echo "ERROR: TallyMeeting binary unexpectedly links openuu!" >&2
  exit 1
fi

cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
# Copy only Localizable.strings (never Agent's InfoPlist.strings) so Finder & TCC always display 'Tally Meeting'.
for lproj_dir in "$PROJECT_DIR/Resources/"*.lproj; do
  lproj_name="$(basename "$lproj_dir")"
  mkdir -p "$RESOURCES_DIR/$lproj_name"
  if [[ -f "$lproj_dir/Localizable.strings" ]]; then
    cp "$lproj_dir/Localizable.strings" "$RESOURCES_DIR/$lproj_name/Localizable.strings"
  fi
done
# Emit minimal Tally Cloud endpoint bundle (cloud_url + pinned_ca_origins + optional custom-ca.pem)
python3 "$PROJECT_DIR/../../../scripts/sync_endpoints.py" --emit-meeting-bundle "$RESOURCES_DIR"
[[ -f "$RESOURCES_DIR/cloud_endpoints.json" ]] || { echo "ERROR: Missing cloud_endpoints.json in Meeting bundle" >&2; exit 1; }

plutil -lint "$CONTENTS_DIR/Info.plist"

VALID_CODESIGN_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$CODESIGN_IDENTITY"
elif [[ -z "${CI:-}" ]] && grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\"" <<<"$VALID_CODESIGN_IDENTITIES"; then
  SIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
else
  SIGN_IDENTITY="-"
fi

echo "[bundle_meeting_app] Signing $APP_DIR with '$SIGN_IDENTITY' (identifier=app.tally.meeting)..."
case "$SIGN_IDENTITY" in
  "-")
    codesign --force --sign - --identifier "app.tally.meeting" "$APP_DIR"
    ;;
  "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
    codesign --force --options runtime --entitlements "$PROJECT_DIR/Resources/TallyMeeting.entitlements" --sign "$SIGN_IDENTITY" --identifier "app.tally.meeting" --timestamp "$APP_DIR"
    ;;
  *)
    codesign --force --entitlements "$PROJECT_DIR/Resources/TallyMeeting.entitlements" --sign "$SIGN_IDENTITY" --identifier "app.tally.meeting" --timestamp=none "$APP_DIR"
    ;;
esac

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [[ -e "$PROJECT_DIR/build/Tally Meeting.app" ]]; then
  mv "$PROJECT_DIR/build/Tally Meeting.app" "$LOCAL_STAGE/previous.app"
fi
if ! mv "$APP_DIR" "$PROJECT_DIR/build/Tally Meeting.app"; then
  if [[ -e "$LOCAL_STAGE/previous.app" ]]; then
    mv "$LOCAL_STAGE/previous.app" "$PROJECT_DIR/build/Tally Meeting.app" || trap - EXIT
  fi
  exit 1
fi

APP_DIR="$PROJECT_DIR/build/Tally Meeting.app"
APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
BIN_SIZE="$(du -sh "$APP_DIR/Contents/MacOS/TallyMeeting" | awk '{print $1}')"
echo "[bundle_meeting_app] Done: $APP_DIR (bundle=$APP_SIZE, binary=$BIN_SIZE)"
