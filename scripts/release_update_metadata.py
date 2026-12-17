"""Validate the per-release policy before publishing an update manifest."""

import json
import re
from pathlib import Path
from urllib.parse import urlsplit


def version_key(version: str) -> tuple:
    match = re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*))?", version)
    if not match:
        raise ValueError(f"Invalid release version: {version}")
    pre = match[4].split(".") if match[4] else []
    if any(part.isdigit() and part.startswith("0") and len(part) > 1 for part in pre):
        raise ValueError(f"Invalid prerelease version: {version}")
    return (
        int(match[1]), int(match[2]), int(match[3]), not pre,
        tuple((0, int(part)) if part.isdigit() else (1, part) for part in pre),
    )


def load_minimum_versions(path: Path, release_version: str, installable: set[str]) -> dict:
    policy = json.loads(path.read_text(encoding="utf-8"))
    release_key = version_key(release_version)
    if not isinstance(policy, dict) or policy.keys() - {"stable", "beta"}:
        raise ValueError("Update policy supports stable and beta channels.")
    for channel, versions in policy.items():
        if not isinstance(versions, dict) or versions.keys() - {"macos", "windows", "android", "ios"}:
            raise ValueError(f"Invalid platform in {channel} update policy.")
        for platform, minimum in versions.items():
            if platform not in installable:
                raise ValueError(f"Cannot require a {platform} update without an installable release.")
            if not isinstance(minimum, str) or version_key(minimum) > release_key:
                raise ValueError(f"Invalid minimum version for {channel}/{platform}: {minimum}")
            if channel == "stable" and "-" in minimum:
                raise ValueError(f"Stable minimum for {platform} must be a stable version.")
    return policy


def write_ios_install_marker(assets: Path, url: str) -> None:
    if not url:
        return
    parsed = urlsplit(url)
    is_store = parsed.netloc == "apps.apple.com" and "/app/" in parsed.path
    is_testflight = parsed.netloc == "testflight.apple.com" and re.fullmatch(r"/join/[A-Za-z0-9]+/?", parsed.path)
    if parsed.scheme != "https" or not (is_store or is_testflight):
        raise ValueError("Use a verified App Store or TestFlight link for this iOS release.")
    (assets / "Tally-iOS-Install.json").write_text(
        json.dumps({"install_url": url}) + "\n", encoding="utf-8"
    )
