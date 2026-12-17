#!/usr/bin/env python3
"""Synchronize or verify the Tally release version across all 5 client targets."""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SEMVER_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?$")


def parse_semver(raw: str) -> tuple[str, str, int, int, int]:
    ver = raw.strip()
    if ver.startswith(("v", "V")):
        ver = ver[1:]
    match = SEMVER_RE.match(ver)
    if not match:
        raise ValueError(f"Invalid semantic version '{raw}'; expected e.g. 1.1.0 or 1.1.0-beta.1")
    major, minor, patch = int(match.group(1)), int(match.group(2)), int(match.group(3))
    return ver, f"v{ver}", major, minor, patch


def replace_exact_count(path: Path, pattern: re.Pattern[str], repl: str, expected_count: int, label: str) -> bool:
    text = path.read_text(encoding="utf-8")
    new_text, count = pattern.subn(repl, text)
    if count != expected_count:
        raise RuntimeError(f"{label} in {path}: expected {expected_count} match(es), found {count}")
    if new_text != text:
        path.write_text(new_text, encoding="utf-8")
        return True
    return False


def update_plist_version(path: Path, version: str, build: int) -> None:
    text = path.read_text(encoding="utf-8")
    text = re.sub(
        r"(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*(</string>)",
        rf"\g<1>{version}\g<2>",
        text,
        count=1,
    )
    text = re.sub(
        r"(<key>CFBundleVersion</key>\s*<string>)[^<]*(</string>)",
        rf"\g<1>{build}\g<2>",
        text,
        count=1,
    )
    path.write_text(text, encoding="utf-8")


def apply_version(version: str, tag_ver: str, major: int, minor: int, patch: int, build: int) -> None:
    mac_plist = ROOT / "apps/macos/Resources/Info.plist"
    ios_plist = ROOT / "apps/ios/Resources/Info.plist"
    update_plist_version(mac_plist, version, build)
    update_plist_version(ios_plist, version, build)

    ios_gen = ROOT / "apps/ios/generate_xcodeproj.py"
    replace_exact_count(
        ios_gen,
        re.compile(r'(CURRENT_PROJECT_VERSION\s*=\s*)\d+(;)'),
        rf"\g<1>{build}\g<2>",
        1,
        "CURRENT_PROJECT_VERSION",
    )
    replace_exact_count(
        ios_gen,
        re.compile(r'(w\("\\t\\t\\t\\tMARKETING_VERSION = )(?:\\")?[^;"\\]+(?:\\")?(;"\))'),
        lambda m: f'{m.group(1)}\\"{version}\\"{m.group(2)}',
        1,
        "MARKETING_VERSION",
    )
    subprocess.run([sys.executable, str(ios_gen)], check=True, cwd=str(ROOT))

    csproj = ROOT / "apps/windows/DingPin.csproj"
    replace_exact_count(
        csproj,
        re.compile(r"(<Version>)[^<]+(</Version>)"),
        rf"\g<1>{version}\g<2>",
        1,
        "<Version>",
    )
    replace_exact_count(
        csproj,
        re.compile(r"(<FileVersion>)[^<]+(</FileVersion>)"),
        rf"\g<1>{major}.{minor}.{patch}.{build}\g<2>",
        1,
        "<FileVersion>",
    )
    replace_exact_count(
        csproj,
        re.compile(r"(<AssemblyVersion>)[^<]+(</AssemblyVersion>)"),
        rf"\g<1>{major}.{minor}.{patch}.0\g<2>",
        1,
        "<AssemblyVersion>",
    )

    iss = ROOT / "apps/windows/installer/Tally.iss"
    replace_exact_count(
        iss,
        re.compile(r'(#define\s+MyAppVersion\s+")[^"]+(")'),
        rf"\g<1>{version}\g<2>",
        1,
        "MyAppVersion",
    )

    gradle = ROOT / "apps/android/app/build.gradle.kts"
    replace_exact_count(
        gradle,
        re.compile(r"(versionCode\s*=\s*)\d+"),
        rf"\g<1>{build}",
        1,
        "versionCode",
    )
    replace_exact_count(
        gradle,
        re.compile(r'(versionName\s*=\s*")[^"]+(")'),
        rf"\g<1>{version}\g<2>",
        1,
        "versionName",
    )

    web_index = ROOT / "apps/web/index.html"
    replace_exact_count(
        web_index,
        re.compile(r'(\./(?:manifest\.webmanifest|styles\.css|app\.js)\?v=)[^"\']+'),
        rf"\g<1>{version}",
        3,
        "web index ?v=",
    )
    replace_exact_count(
        web_index,
        re.compile(r'(<span class="ver-num">)[^<]+(</span>)'),
        rf"\g<1>{tag_ver}\g<2>",
        1,
        "web index ver-num",
    )

    web_popup = ROOT / "apps/web/popup.html"
    replace_exact_count(
        web_popup,
        re.compile(r'(\./(?:styles\.css|keymap\.js)\?v=)[^"\']+'),
        rf"\g<1>{version}",
        2,
        "web popup ?v=",
    )

    web_app = ROOT / "apps/web/app.js"
    replace_exact_count(
        web_app,
        re.compile(r'(\./(?:i18n|keymap|media|transport)\.js\?v=)[^"\']+'),
        rf"\g<1>{version}",
        4,
        "web app imports ?v=",
    )

    web_transport = ROOT / "apps/web/transport.js"
    replace_exact_count(
        web_transport,
        re.compile(r'(\./(?:stun\.js|pkg/openuu_web\.js|pkg/openuu_web_bg\.wasm)\?v=)[^"\']+'),
        rf"\g<1>{version}",
        3,
        "web transport ?v=",
    )

    web_sw = ROOT / "apps/web/sw.js"
    replace_exact_count(
        web_sw,
        re.compile(r'(const CACHE_NAME\s*=\s*")tally-web-v[^"]+(";)'),
        rf"\g<1>tally-web-{tag_ver}\g<2>",
        1,
        "sw CACHE_NAME",
    )

    web_i18n = ROOT / "apps/web/i18n.js"
    replace_exact_count(
        web_i18n,
        re.compile(r'(expBadge:\s*")[^"]+(")'),
        rf"\g<1>{tag_ver}\g<2>",
        2,
        "web i18n expBadge",
    )


def check_versions() -> list[str]:
    errors: list[str] = []

    with (ROOT / "apps/macos/Resources/Info.plist").open("rb") as f:
        mac_plist = plistlib.load(f)
    version = str(mac_plist.get("CFBundleShortVersionString", "")).strip()
    build = str(mac_plist.get("CFBundleVersion", "")).strip()

    try:
        norm_ver, tag_ver, major, minor, patch = parse_semver(version)
        if norm_ver != version:
            errors.append(f"macOS Info.plist version '{version}' is not canonical (expected '{norm_ver}')")
    except ValueError as exc:
        errors.append(f"macOS Info.plist: {exc}")
        return errors

    if not build.isdigit():
        errors.append(f"macOS Info.plist CFBundleVersion '{build}' is not numeric")
        return errors

    with (ROOT / "apps/ios/Resources/Info.plist").open("rb") as f:
        ios_plist = plistlib.load(f)
    if str(ios_plist.get("CFBundleShortVersionString", "")) != version:
        errors.append(f"iOS Info.plist CFBundleShortVersionString mismatch (expected {version})")
    if str(ios_plist.get("CFBundleVersion", "")) != build:
        errors.append(f"iOS Info.plist CFBundleVersion mismatch (expected {build})")

    pbxproj = (ROOT / "apps/ios/DingPin.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    pbx_mkt = re.findall(r'MARKETING_VERSION\s*=\s*"?([^";\n]+)"?;', pbxproj)
    pbx_bld = re.findall(r'CURRENT_PROJECT_VERSION\s*=\s*(\d+);', pbxproj)
    if not pbx_mkt or any(v != version for v in pbx_mkt):
        errors.append(f"project.pbxproj MARKETING_VERSION mismatch: {pbx_mkt} != {version}")
    if not pbx_bld or any(b != build for b in pbx_bld):
        errors.append(f"project.pbxproj CURRENT_PROJECT_VERSION mismatch: {pbx_bld} != {build}")

    csproj = (ROOT / "apps/windows/DingPin.csproj").read_text(encoding="utf-8")
    expected_file_ver = f"{major}.{minor}.{patch}.{build}"
    if f"<Version>{version}</Version>" not in csproj:
        errors.append(f"DingPin.csproj <Version> mismatch (expected {version})")
    if f"<FileVersion>{expected_file_ver}</FileVersion>" not in csproj:
        errors.append(f"DingPin.csproj <FileVersion> mismatch (expected {expected_file_ver})")

    iss = (ROOT / "apps/windows/installer/Tally.iss").read_text(encoding="utf-8")
    if f'#define MyAppVersion "{version}"' not in iss:
        errors.append(f"Tally.iss MyAppVersion mismatch (expected {version})")

    gradle = (ROOT / "apps/android/app/build.gradle.kts").read_text(encoding="utf-8")
    if f'versionName = "{version}"' not in gradle or not re.search(rf"\bversionCode\s*=\s*{build}\b", gradle):
        errors.append(f"build.gradle.kts version mismatch (expected {version} / {build})")

    web_index = (ROOT / "apps/web/index.html").read_text(encoding="utf-8")
    if f'<span class="ver-num">{tag_ver}</span>' not in web_index:
        errors.append(f"apps/web/index.html missing ver-num {tag_ver}")
    for asset in ("./manifest.webmanifest", "./styles.css", "./app.js"):
        if f"{asset}?v={version}" not in web_index:
            errors.append(f"apps/web/index.html missing {asset}?v={version}")

    web_popup = (ROOT / "apps/web/popup.html").read_text(encoding="utf-8")
    for asset in ("./styles.css", "./keymap.js"):
        if f"{asset}?v={version}" not in web_popup:
            errors.append(f"apps/web/popup.html missing {asset}?v={version}")

    web_app = (ROOT / "apps/web/app.js").read_text(encoding="utf-8")
    for mod in ("./i18n.js", "./keymap.js", "./media.js", "./transport.js"):
        if f"{mod}?v={version}" not in web_app:
            errors.append(f"apps/web/app.js missing {mod}?v={version}")

    web_transport = (ROOT / "apps/web/transport.js").read_text(encoding="utf-8")
    for asset in ("./stun.js", "./pkg/openuu_web.js", "./pkg/openuu_web_bg.wasm"):
        if f"{asset}?v={version}" not in web_transport:
            errors.append(f"apps/web/transport.js missing {asset}?v={version}")

    web_sw = (ROOT / "apps/web/sw.js").read_text(encoding="utf-8")
    if f'const CACHE_NAME = "tally-web-{tag_ver}";' not in web_sw:
        errors.append(f"apps/web/sw.js CACHE_NAME mismatch (expected tally-web-{tag_ver})")

    web_i18n = (ROOT / "apps/web/i18n.js").read_text(encoding="utf-8")
    if web_i18n.count(f'expBadge: "{tag_ver}"') != 2:
        errors.append(f"apps/web/i18n.js expBadge mismatch (expected 2x {tag_ver})")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--set", dest="set_version", help="Set semantic version across all platforms (e.g. 1.1.0-beta.1)")
    parser.add_argument("--build", type=int, help="Numeric build / versionCode integer (e.g. 10101)")
    parser.add_argument("--check", action="store_true", help="Verify all platforms share the exact same version & build")
    args = parser.parse_args()

    if args.set_version:
        if args.build is None or args.build <= 0:
            parser.error("--set requires a positive integer --build")
        version, tag_ver, major, minor, patch = parse_semver(args.set_version)
        apply_version(version, tag_ver, major, minor, patch, args.build)
        print(f"[sync_version] Updated all 5 platforms to {version} (build={args.build}).")

    if args.check or not args.set_version:
        errors = check_versions()
        if errors:
            for err in errors:
                print(f"[sync_version] ERROR: {err}", file=sys.stderr)
            return 1
        with (ROOT / "apps/macos/Resources/Info.plist").open("rb") as f:
            mac_plist = plistlib.load(f)
        print(
            f"[sync_version] PASS: all 5 platforms synced at "
            f"{mac_plist['CFBundleShortVersionString']} (build={mac_plist['CFBundleVersion']})."
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
