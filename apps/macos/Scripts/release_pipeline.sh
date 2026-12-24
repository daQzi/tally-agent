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

SKIP_TESTS=0
UNIVERSAL_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --universal)
      UNIVERSAL_ARGS+=("--universal")
      ;;
    --skip-tests)
      SKIP_TESTS=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "[release_pipeline] Running test suite..."
  "$SCRIPT_DIR/run_tests.sh"
fi

ICON="$PROJECT_DIR/Resources/AppIcon.icns"
BRAND_SCRIPT="$PROJECT_DIR/../../shared/brand/generate_brand_assets.py"
if [[ ! -f "$ICON" || "$SCRIPT_DIR/generate_app_icon.swift" -nt "$ICON" || "$BRAND_SCRIPT" -nt "$ICON" ||
      "$PROJECT_DIR/../../packages/tally-shared-apple/Sources/TallySharedUI/Motion/LaunchCamera.swift" -nt "$ICON" ||
      "$PROJECT_DIR/../../packages/tally-shared-apple/Sources/TallySharedUI/BrushedReelTokens.swift" -nt "$ICON" ]]; then
  echo "[release_pipeline] Generating Tally AppIcon.icns..."
  python3 "$BRAND_SCRIPT" --macos-only
fi

echo "[release_pipeline] Building Tally app and packaging ULFO DMG..."
"$SCRIPT_DIR/package_dmg.sh" ${UNIVERSAL_ARGS[@]+"${UNIVERSAL_ARGS[@]}"}

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PROJECT_DIR/Resources/Info.plist")"
ARCH="$(uname -m)"
if [[ ${#UNIVERSAL_ARGS[@]} -gt 0 ]]; then
  ARCH="universal"
fi
DMG_NAME="Tally-Agent-v${VERSION}-macOS-${ARCH}.dmg"
DMG_PATH="$PROJECT_DIR/build/${DMG_NAME}"
RELEASE_DIR="$PROJECT_DIR/build/release"
mkdir -p "$RELEASE_DIR"

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
BYTE_LEN="$(stat -f%z "$DMG_PATH")"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
RELEASE_BASE_URL="${RELEASE_BASE_URL:-https://github.com/daQzi/tally-agent/releases/download}"
DOWNLOAD_URL="${RELEASE_BASE_URL}/v${VERSION}/${DMG_NAME}"
ED_SIG_ATTR=""
if [[ -n "${SPARKLE_ED_SIGNATURE:-}" ]]; then
  ED_SIG_ATTR=" sparkle:edSignature=\"${SPARKLE_ED_SIGNATURE}\""
fi

cat > "$RELEASE_DIR/appcast.xml" << EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Tally Releases</title>
    <language>zh-CN</language>
    <item>
      <title>Tally ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <description><![CDATA[<ul><li>新建应用监控，在桌面或右侧栏查看实时预览。</li><li>收起侧边栏后，盯屏和听窗继续运行。</li><li>提问时可按应用选择要引用的窗口。</li><li>全新相机快门开屏动画，点击或按 Esc 即可跳过。</li></ul>]]></description>
      <sparkle:version>${BUILD_NUM}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <enclosure url="${DOWNLOAD_URL}" length="${BYTE_LEN}"${ED_SIG_ATTR} type="application/octet-stream" sparkle:os="macos" />
    </item>
  </channel>
</rss>
EOF

cat > "$RELEASE_DIR/tally.rb" << EOF
cask "tally" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "${RELEASE_BASE_URL}/v#{version}/Tally-Agent-v#{version}-macOS-${ARCH}.dmg"
  name "Tally Agent"
  desc "Lightweight native macOS AI coding agent notifications & low-latency remote control"
  homepage "https://github.com/daQzi/tally-agent"

  livecheck do
    url "https://github.com/daQzi/tally-agent/releases/latest/download/appcast.xml"
    strategy :sparkle
  end

  depends_on macos: ">= :sequoia"

  app "Tally Agent.app"

  zap trash: [
    "~/Library/Application Support/Tally",
    "~/Documents/Tally Notes",
  ]
end
EOF

cat > "$RELEASE_DIR/RELEASE_CHECKSUMS.txt" << EOF
Tally ${VERSION} (build ${BUILD_NUM})
DMG: ${DMG_NAME}
Bytes: ${BYTE_LEN}
SHA-256: ${SHA256}
URL: ${DOWNLOAD_URL}
EOF

echo "[release_pipeline] Done! Artifacts generated in $RELEASE_DIR:"
ls -lh "$DMG_PATH" "$RELEASE_DIR/appcast.xml" "$RELEASE_DIR/tally.rb" "$RELEASE_DIR/RELEASE_CHECKSUMS.txt"
