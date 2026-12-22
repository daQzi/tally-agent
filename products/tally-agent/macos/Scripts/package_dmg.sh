#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

PASS_ARGS=("--release")
ARCH="$(uname -m)"
for arg in "$@"; do
  case "$arg" in
    --universal)
      PASS_ARGS+=("--universal")
      ARCH="universal"
      ;;
    --local-tally)
      PASS_ARGS+=("--local-tally")
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

"$SCRIPT_DIR/bundle_app.sh" "${PASS_ARGS[@]}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
APP_DIR="$PROJECT_DIR/build/Tally Agent.app"
STAGE_DIR="$PROJECT_DIR/build/dmg_stage_agent"
DMG_PATH="$PROJECT_DIR/build/Tally-Agent-v${VERSION}-macOS-${ARCH}.dmg"

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"
cp -R "$APP_DIR" "$STAGE_DIR/Tally Agent.app"
ln -s /Applications "$STAGE_DIR/Applications"

TMP_DMG="$PROJECT_DIR/build/Tally-Agent-${VERSION}-rw.dmg"
STAGE_MB="$(du -sm "$STAGE_DIR" | awk '{print $1}')"
VOL_MB=$((STAGE_MB + 48))

echo "[package_dmg] Creating LZFSE (ULFO) compressed DMG (stage=${STAGE_MB}MB, volume=${VOL_MB}MB)..."
rm -f "$TMP_DMG"
hdiutil create \
  -size "${VOL_MB}m" \
  -fs HFS+ \
  -volname "Tally Agent" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDRW \
  "$TMP_DMG"

hdiutil convert "$TMP_DMG" -format ULFO -ov -o "$DMG_PATH"
rm -f "$TMP_DMG"
rm -rf "$STAGE_DIR"

if [[ -n "${APPLE_NOTARY_PROFILE:-}" && "${CODESIGN_IDENTITY:--}" != "-" ]]; then
  echo "[package_dmg] Signing DMG and submitting for Apple notarization..."
  codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG_PATH"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
fi

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
echo "[package_dmg] Created: $DMG_PATH"
echo "[package_dmg] Sizes -> Tally Agent.app: $APP_SIZE | ULFO DMG: $DMG_SIZE"
