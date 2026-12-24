<div align="center">

# Tally Agent

**Important windows, lit up when they need you · Your desktop, right in your pocket.**

Coding assistant notifications and remote control for macOS, Windows, iOS and Android. For transcription and live Q&A, see [Tally Meeting](https://github.com/daQzi/tally-meeting).

<p>
  <img src="https://img.shields.io/badge/version-v0.1.1-E8392B?style=flat-square" alt="Version v0.1.1" />
  <img src="https://img.shields.io/badge/license-Apache%202.0-1E2022?style=flat-square" alt="License Apache 2.0" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[简体中文](README.zh-CN.md) · [Website](https://tally.code1024.cc) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [WeChat](#wechat)

</div>

![Tally Overview — Important windows, lit up when they need you](assets/showcase/en/01-hero.jpg)

---

## Tally Agent v0.1.1

[Official installers](https://github.com/daQzi/tally-agent/releases/latest) connect to Tally Cloud and require sign-in on first use. Source builds have no cloud endpoint by default.

| Product | Platforms | Highlights | Tier |
| --- | --- | --- | --- |
| **Tally Agent** | macOS · Windows · Android · iOS | 19+ Coding Agent native hooks, floating capsule, one-tap jump back, voice-to-draft replies, LAN/P2P/Tailscale/managed-relay remote control | Free (direct + 1 host) / Pro (4 hosts + managed relay) |

---

## Tally Agent · Coding Collaboration & Hook Alerts

Integrates natively with **Claude Code, Codex, Cursor, Antigravity, Gemini CLI, Cline, OpenCode, GitHub Copilot CLI, Kimi Code, Qwen Code**, and 19+ total coding tools or custom CLIs. Exit hooks never assume passing tests without verification, preserving full source context while surfacing alerts inside a restrained floating capsule with one-tap jump back to the originating window.

On first launch, Tally Agent for macOS and Windows detects installed agents and merges its hooks automatically. Restart Tally Agent to pick up newly installed tools; integrations you removed stay off. You can review hook status, last event time, and external push channels (Bark, Feishu, WeCom, Telegram, ntfy, Webhook) under Settings → Agent Integrations.

![Tally Coding Assistants and Test Verification](assets/showcase/en/03-coding-hooks.png)

---

## Tally Agent · Mobile Companion & Remote Control

Works across **macOS**, **Windows** (with optional SYSTEM Service mode for lock-screen and elevated-prompt sessions) ↔ **Android** and **iOS / iPadOS**. Mobile clients display your desktop or selected application window cleanly, with automatic LAN discovery, encrypted direct P2P / Tailscale links, optional Pro managed relay, a **black-screen Host Privacy Curtain**, QR pairing, link diagnostics, and hold-to-speak voice-to-draft replies.

![Tally Mobile Companion and Single-Window Remote Control](assets/showcase/en/05-mobile-remote.png)

<!-- Tip: After pushing to GitHub, drag assets/tally-mobile-demo.mp4 into the GitHub README editor to replace this link with an inline-playing user-attachments video URL. -->
<p align="center">
  <a href="assets/tally-mobile-demo.mp4">
    <img src="assets/tally-poster.jpg" alt="Tally Mobile Remote Demo Poster" width="280" />
  </a>
</p>
<p align="center">
  <a href="assets/tally-mobile-demo.mp4">▶ Click poster to watch the mobile remote demo video (MP4)</a>
</p>

---

## Open-Source Craft, Locales & Roadmap

Ships with **10 system-following locales** (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `de`, `es`, `fr`, `pt-BR`, `ru`), strict TLS origin pinning with zero hardcoded secrets or private keys, and **Apache-2.0 licensed source code**.

![Tally Open-Source Foundation and Product Roadmap](assets/showcase/en/06-craft-roadmap.png)

---

## Repository Layout

```text
tally-agent/
├── packages/
│   ├── tally-shared-apple/     # Shared Apple SwiftPM package (TallySharedCore + TallySharedUI)
│   └── tally-shared-windows/   # Shared Windows .NET 8 WPF library (Tally.Shared)
├── apps/                      # macOS · Windows · Android · iOS
├── assets/
│   ├── showcase/               # Visual design gallery spreads (zh/ & en/)
│   ├── tally-poster.jpg        # Promotional mobile remote poster
│   └── tally-mobile-demo.mp4   # Mobile remote demo video
├── server/
│   └── coord/                  # Optional self-hosted coordination & blind-push service (Docker)
├── shared/                     # Single source of truth: i18n, brand tokens, protocol, network, release
├── scripts/                    # Transport build, i18n/version/token/STUN sync & release checks
├── tests/
│   └── WindowsRemote/          # Windows remote video and layout tests
├── third_party/                # Third-party transport core & runtime dependencies
└── THIRD_PARTY_LICENSES/       # Retained third-party MIT/ISC notices (`NOTICE`)
```

---

## Quick Start & Self-Hosted Configuration

The open-source repository ships empty defaults in `shared/network/default_endpoints.json` with **no production server addresses or CA certificates**. LAN, direct IP, and Tailscale connections work without any server, and users can configure a self-hosted coordinator/relay (with `/v1/bootstrap` auto-discovery) directly in Settings. Official commercial builds inject `TALLY_CLOUD_URL` (plus optional `TALLY_PINNED_CA_ORIGINS` and `TALLY_CUSTOM_CA_PEM`) at compile time and receive `coord_url`, `direct_domains`, and short-lived Pro `relay_url + ticket` dynamically after sign-in. No relay token, entitlement private key, or API key is included.

Updates use GitHub Releases. When building custom distributions or self-hosted deployments, set compile-time environment hooks instead of editing tracked source files:

| Environment Variable | Target | Purpose |
|---|---|---|
| `TALLY_COORD_URL` | Transport Core | Self-hosted coordination API URL (e.g. `https://coord.example.com`) |
| `TALLY_RELAY_URL` | Transport Core | Self-hosted relay server URL(s), comma-separated |
| `TALLY_RELAY_AUTH_TOKEN` | Transport Core | Bearer auth token for private relay servers |
| `TALLY_CLOUD_URL` | Transport Core / Shared Clients | Override Tally Cloud account & entitlement API URL |
| `TALLY_CLOUD_ENTITLEMENT_PUBKEY` | Transport Core / Shared Clients | Ed25519 public key used to verify signed entitlement payloads |
| `TALLY_CUSTOM_CA_PEM` | Transport Core | Path to a custom root CA PEM file for IP/private-CA endpoints |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | Transport Core / Desktop | Override default GitHub Releases update URLs (`daQzi/tally-agent`) |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | macOS update public key & `appcast.xml` feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android Release APK signing credentials |

See [`server/coord/README.md`](server/coord/README.md) and [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml) to run your own coordination service with Docker.

---

## Build & Test

### Shared Checks & Coordinator

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for full prerequisites and contribution guidelines.

```bash
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_stun.py --check
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS (`macOS 15.2+`)

```bash
# Tally Agent
./scripts/build_transport_core.sh --macos-universal
cd apps/macos
./Scripts/run_tests.sh
./Scripts/package_dmg.sh --universal

```

### Windows (`x64`)

```powershell
dotnet run --project tests/WindowsRemote/WindowsRemote.csproj
.\apps\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
```


### Android

```bash
./scripts/build_transport_core.sh --android
cd apps/android
./gradlew :app:testDebugUnitTest assembleDebug --no-daemon
```

### iOS (`iOS 17+`)

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./apps/ios/scripts/test_video_startup.sh
./apps/ios/scripts/build_ios.sh --simulator
./apps/ios/scripts/build_ios.sh --unsigned-ipa
```

---

## WeChat

<p align="center">
  <a href="assets/wechat-qr.png">
    <img src="assets/wechat-qr.png" alt="Tally WeChat QR code" width="220" />
  </a>
</p>
<p align="center">Scan with WeChat to discuss Tally.</p>

---

## License

Tally’s original code is licensed under the [Apache License 2.0](LICENSE). You may use it commercially, modify it, and redistribute it under the license terms. Third-party software notices are preserved in [`NOTICE`](NOTICE) and [`THIRD_PARTY_LICENSES/`](THIRD_PARTY_LICENSES/).
