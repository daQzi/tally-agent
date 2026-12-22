#!/usr/bin/env python3
"""Render Tally's vector Tally Window mark and package native and web icons on macOS."""
import argparse
from pathlib import Path
import subprocess
import tempfile

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--macos-only", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    ui = root / "packages/tally-shared-apple/Sources/TallySharedUI"
    with tempfile.TemporaryDirectory() as tmp:
        renderer = Path(tmp) / "generate_app_icon"
        subprocess.run([
            "swiftc", "-parse-as-library", ui / "BrushedReelTokens.swift",
            root / "products/tally-agent/macos/Scripts/generate_app_icon.swift",
            "-o", renderer,
        ], check=True)
        subprocess.run([renderer] if args.macos_only else [renderer, "--all"], check=True)
