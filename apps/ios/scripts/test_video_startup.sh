#!/usr/bin/env bash
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

swiftc -parse-as-library \
  "$IOS_DIR/Sources/Media/VideoStartupTrace.swift" \
  "$IOS_DIR/Sources/UI/RemoteViewportProjection.swift" \
  "$IOS_DIR/Tests/RemoteViewportReplay.swift" \
  "$IOS_DIR/Tests/VideoStartupReplay.swift" \
  -o "$scratch/video-startup-replay"
"$scratch/video-startup-replay"

for replay in AppWorkspaceReplay LiveWorkspaceReplay; do
  swiftc -parse-as-library \
    "$IOS_DIR/../macos/Sources/DingPinCore/Companion/PhoneStudio.swift" \
    "$IOS_DIR/Sources/Core/L10n.swift" \
    "$IOS_DIR/Sources/Core/DingPinLinkModels.swift" \
    "$IOS_DIR/Tests/$replay.swift" -o "$scratch/$replay"
  "$scratch/$replay" "$IOS_DIR/../../shared/protocol/live-workspace.json"
done
