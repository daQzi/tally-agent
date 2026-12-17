#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

# CommandLineTools 27.2 omits libSwiftUIMacros.dylib needed by MacOSX27.2.sdk's @State macro;
# use sibling MacOSX26.5.sdk automatically when building with CommandLineTools-only setups.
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
    --release)
      CONFIG="release"
      ;;
    --universal)
      UNIVERSAL=1
      ;;
    --local-tally)
      LOCAL_TALLY=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

DEFAULT_LOCAL_SIGN_IDENTITY="${TALLY_LOCAL_SIGN_IDENTITY:-Tally Local Dev}"
if [[ "$LOCAL_TALLY" -eq 1 ]]; then
  # The local remote-control host must keep its macOS permission identity across rebuilds.
  if ! security find-identity -v -p codesigning | grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\""; then
    echo "Missing signing identity '$DEFAULT_LOCAL_SIGN_IDENTITY'. Run Scripts/setup_local_codesign.sh before building Tally.app." >&2
    exit 1
  fi
  CODESIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
fi

echo "[bundle_app] Building Tally ($CONFIG, universal=$UNIVERSAL)..."
if [[ "$UNIVERSAL" -eq 1 ]]; then
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 --product DingPin
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 --product tally-hook
  BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)"
  BIN_PATH="$BIN_DIR/DingPin"
  HOOK_BIN_PATH="$BIN_DIR/tally-hook"
else
  swift build -c "$CONFIG" --product DingPin
  swift build -c "$CONFIG" --product tally-hook
  BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
  BIN_PATH="$BIN_DIR/DingPin"
  HOOK_BIN_PATH="$BIN_DIR/tally-hook"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Built binary not found at $BIN_PATH" >&2
  exit 1
fi
if [[ ! -f "$HOOK_BIN_PATH" ]]; then
  echo "ERROR: Built tally-hook binary not found at $HOOK_BIN_PATH" >&2
  exit 1
fi

mkdir -p "$PROJECT_DIR/build"
LOCAL_STAGE="$(mktemp -d "$PROJECT_DIR/build/.tally.XXXXXX")"
APP_DIR="$LOCAL_STAGE/Tally.app"
trap 'rm -rf "$LOCAL_STAGE"' EXIT
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"

# Keep the local phone download paired with this checkout, not an older build.
if [[ "$CONFIG" == "debug" && "$LOCAL_TALLY" -eq 1 ]]; then
  LOCAL_ANDROID_APK="$PROJECT_DIR/../android/app/build/outputs/apk/debug/app-debug.apk"
  if [[ -f "$LOCAL_ANDROID_APK" ]]; then
    cp "$LOCAL_ANDROID_APK" "$RESOURCES_DIR/tally-android.apk"
  fi
fi

PI_DIR="$PROJECT_DIR/../../shared/pi"
PI_TARGET="darwin-$(node -p 'process.arch')"
if [[ "$UNIVERSAL" -eq 1 ]]; then PI_TARGET="darwin-universal"; fi
PI_OUT="$PI_DIR/dist/$PI_TARGET"
if [[ ! -x "$PI_DIR/node_modules/.bin/esbuild" || "$PI_DIR/package-lock.json" -nt "$PI_DIR/node_modules/.package-lock.json" ]]; then
  npm ci --prefix "$PI_DIR" --ignore-scripts --prefer-offline --no-audit --no-fund --fetch-timeout=600000
fi
node "$PI_DIR/build.mjs" "$PI_TARGET"
mkdir -p "$RESOURCES_DIR/Pi"
cp "$PI_OUT/agent.mjs" "$PI_OUT/NOTICE.txt" "$PI_OUT/NODE-LICENSE.txt" "$RESOURCES_DIR/Pi/"
cp "$PI_OUT/node" "$MACOS_DIR/TallyPi"
chmod +x "$MACOS_DIR/TallyPi"

cp "$BIN_PATH" "$MACOS_DIR/Tally"
chmod +x "$MACOS_DIR/Tally"
cp "$HOOK_BIN_PATH" "$MACOS_DIR/tally-hook"
chmod +x "$MACOS_DIR/tally-hook"

# Locate and embed Sparkle.framework from local Vendor cache, SwiftPM binary artifact, or build outputs.
SPARKLE_SRC="$(find "$PROJECT_DIR/Vendor/Sparkle.xcframework" -path "*/macos-*/Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
if [[ -z "$SPARKLE_SRC" ]]; then
  SPARKLE_SRC="$(find "$PROJECT_DIR/.build/artifacts" -path "*/Sparkle.xcframework/macos-*/Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$SPARKLE_SRC" && -d "$BIN_DIR/Sparkle.framework" ]]; then
  SPARKLE_SRC="$BIN_DIR/Sparkle.framework"
fi
if [[ -n "$SPARKLE_SRC" && -d "$SPARKLE_SRC" ]]; then
  echo "[bundle_app] Embedding Sparkle.framework from $SPARKLE_SRC..."
  ditto "$SPARKLE_SRC" "$FRAMEWORKS_DIR/Sparkle.framework"
  OTOOL_LOAD_CMDS="$(otool -l "$MACOS_DIR/Tally")"
  if ! grep -Fq "@executable_path/../Frameworks" <<<"$OTOOL_LOAD_CMDS"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/Tally"
  fi
fi

if [[ "$CONFIG" == "release" ]]; then
  strip -x "$MACOS_DIR/Tally" || true
  strip -x "$MACOS_DIR/tally-hook" || true
fi

if [[ "$UNIVERSAL" -eq 1 ]]; then
  APP_ARCHS="$(lipo -archs "$MACOS_DIR/Tally")"
  if [[ "$APP_ARCHS" != *"arm64"* || "$APP_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal app binary missing arm64/x86_64 architectures (got: $APP_ARCHS)" >&2
    exit 1
  fi
  HOOK_ARCHS="$(lipo -archs "$MACOS_DIR/tally-hook")"
  if [[ "$HOOK_ARCHS" != *"arm64"* || "$HOOK_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal tally-hook binary missing arm64/x86_64 architectures (got: $HOOK_ARCHS)" >&2
    exit 1
  fi
  lipo -info "$MACOS_DIR/Tally"
fi

cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -n "${TALLY_SPARKLE_PUBLIC_KEY:-}" ]]; then
  plutil -replace SUPublicEDKey -string "$TALLY_SPARKLE_PUBLIC_KEY" "$CONTENTS_DIR/Info.plist"
fi
if [[ -n "${TALLY_SU_FEED_URL:-}" ]]; then
  plutil -replace SUFeedURL -string "$TALLY_SU_FEED_URL" "$CONTENTS_DIR/Info.plist"
fi
if [[ -n "${TALLY_WEB_CLIENT_URL:-}" ]]; then
  plutil -replace TallyWebClientURL -string "$TALLY_WEB_CLIENT_URL" "$CONTENTS_DIR/Info.plist"
fi
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
cp "$PROJECT_DIR/../../shared/bots/templates.json" "$RESOURCES_DIR/bot-templates.json"
cp -R "$PROJECT_DIR/Resources/"*.lproj "$RESOURCES_DIR/"

plutil -lint "$CONTENTS_DIR/Info.plist"
for lproj in "$RESOURCES_DIR/"*.lproj/*.strings; do
  plutil -lint "$lproj" >/dev/null
done

VALID_CODESIGN_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
ALL_CODESIGN_IDENTITIES="$(security find-identity -p codesigning 2>/dev/null || true)"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$CODESIGN_IDENTITY"
elif [[ -z "${CI:-}" ]]; then
  if grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\"" <<<"$VALID_CODESIGN_IDENTITIES"; then
    SIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
  else
    if [[ "$CONFIG" == "debug" ]] && grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\"" <<<"$ALL_CODESIGN_IDENTITIES"; then
      echo "[bundle_app] WARNING: Certificate '$DEFAULT_LOCAL_SIGN_IDENTITY' exists in Keychain but is not trusted for Code Signing (set Trust -> Code Signing -> Always Trust in Keychain Access). Falling back to ad-hoc '-'." >&2
    fi
    SIGN_IDENTITY="-"
    echo "[bundle_app] Tip: Run ./apps/macos/Scripts/setup_local_codesign.sh once to reuse macOS Screen Recording / Accessibility / Audio permissions across rebuilds."
  fi
else
  SIGN_IDENTITY="-"
fi

echo "[bundle_app] Signing $APP_DIR with identity '$SIGN_IDENTITY' (identifier=app.tally.desktop)..."

sign_nested_component() {
  local target="$1"
  [[ -e "$target" ]] || return 0
  case "$SIGN_IDENTITY" in
    "-")
      codesign --force --sign - "$target"
      ;;
    "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
      codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp "$target"
      ;;
    *)
      codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$target"
      ;;
  esac
}

sign_nested_component "$MACOS_DIR/tally-hook"

# Only the isolated JS engine needs JIT, never the screen capture host.
case "$SIGN_IDENTITY" in
  "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
    codesign --force --options runtime --entitlements "$PROJECT_DIR/Resources/TallyPi.entitlements" --sign "$SIGN_IDENTITY" --timestamp "$MACOS_DIR/TallyPi" ;;
  *) sign_nested_component "$MACOS_DIR/TallyPi" ;;
esac

if [[ -d "$FRAMEWORKS_DIR/Sparkle.framework" ]]; then
  # Sign Sparkle 2 helpers strictly inside-out so XPC/Updater/Autoupdate retain valid signatures.
  SPARKLE_VER_DIR="$FRAMEWORKS_DIR/Sparkle.framework/Versions/Current"
  if [[ ! -d "$SPARKLE_VER_DIR" ]]; then
    SPARKLE_VER_DIR="$FRAMEWORKS_DIR/Sparkle.framework/Versions/B"
  fi
  sign_nested_component "$SPARKLE_VER_DIR/XPCServices/Installer.xpc"
  sign_nested_component "$SPARKLE_VER_DIR/XPCServices/Downloader.xpc"
  sign_nested_component "$SPARKLE_VER_DIR/Autoupdate"
  sign_nested_component "$SPARKLE_VER_DIR/Updater.app"
  sign_nested_component "$FRAMEWORKS_DIR/Sparkle.framework"
fi

case "$SIGN_IDENTITY" in
  "-")
    codesign --force --sign - --identifier "app.tally.desktop" "$APP_DIR"
    ;;
  "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
    codesign --force --options runtime --entitlements "$PROJECT_DIR/Resources/DingPin.entitlements" --sign "$SIGN_IDENTITY" --identifier "app.tally.desktop" --timestamp "$APP_DIR"
    ;;
  *)
    codesign --force --entitlements "$PROJECT_DIR/Resources/DingPin.entitlements" --sign "$SIGN_IDENTITY" --identifier "app.tally.desktop" --timestamp=none "$APP_DIR"
    ;;
esac

codesign --verify --deep --strict --verbose=2 "$APP_DIR"
codesign -dr - "$APP_DIR" 2>&1 | grep "designated =>" || true
if [[ -d "$FRAMEWORKS_DIR/Sparkle.framework" ]]; then
  OTOOL_LIBS="$(otool -L "$MACOS_DIR/Tally")"
  grep -Fq "Sparkle.framework" <<<"$OTOOL_LIBS"
fi

# Only replace the previous build once the new signature has passed verification.
if [[ -e "$PROJECT_DIR/build/Tally.app" ]]; then
  mv "$PROJECT_DIR/build/Tally.app" "$LOCAL_STAGE/previous.app"
fi
if ! mv "$APP_DIR" "$PROJECT_DIR/build/Tally.app"; then
  if [[ -e "$LOCAL_STAGE/previous.app" ]]; then
    mv "$LOCAL_STAGE/previous.app" "$PROJECT_DIR/build/Tally.app" || trap - EXIT
  fi
  exit 1
fi
APP_DIR="$PROJECT_DIR/build/Tally.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
BIN_SIZE="$(du -sh "$MACOS_DIR/Tally" | awk '{print $1}')"
echo "[bundle_app] Done: $APP_DIR (bundle=$APP_SIZE, binary=$BIN_SIZE)"
