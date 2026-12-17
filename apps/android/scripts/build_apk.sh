#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
elif /usr/libexec/java_home -v 17 >/dev/null 2>&1; then
  export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
fi
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"

RELEASE_BUILD=false
for arg in "$@"; do
  case "$arg" in
    --release)
      RELEASE_BUILD=true
      ;;
    *)
      echo "Unknown option: $arg (supported: --release)" >&2
      exit 1
      ;;
  esac
done

cd "$ANDROID_DIR"
if [[ "$RELEASE_BUILD" == "true" ]]; then
  ./gradlew testDebugUnitTest assembleRelease
  APK_PATH="$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk"
  if [[ -f "$APK_PATH" ]]; then
    ls -lh "$APK_PATH"
    APKSIGNER="$(ls -d "$ANDROID_HOME"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$APKSIGNER" ]]; then
      "$APKSIGNER" verify --verbose --print-certs "$APK_PATH"
    fi
  fi
else
  ./gradlew testDebugUnitTest assembleDebug
  APK_PATH="$ANDROID_DIR/app/build/outputs/apk/debug/app-debug.apk"
  if [[ -f "$APK_PATH" ]]; then
    ls -lh "$APK_PATH"
  fi
fi
