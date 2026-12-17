<div align="center">

# Tally

**Important windows, lit up when they need you · Your desktop, right in your pocket.**

*Say it once and follow through to the result — step away without babysitting screens, catch up with verifiable evidence when you return, or pick right back up from your phone.*

<p>
  <img src="https://img.shields.io/badge/version-v1.0.0-E8392B?style=flat-square" alt="Version v1.0.0" />
  <img src="https://img.shields.io/badge/license-MIT-1E2022?style=flat-square" alt="License MIT" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS%20%C2%B7%20Web-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[简体中文](README.zh-CN.md) · [Website](https://tally.code1024.cc) · [Design System](DESIGN.md) · [Protocol Spec](shared/protocol/README.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

</div>

![Tally Overview — Important windows, lit up when they need you](assets/showcase/en/01-hero.jpg)

---

## Window Watch & 18 Built-in Bots

Like a broadcast studio **Tally Light**, Tally watches important windows quietly with **zero-LLM local pixel and keyword rules first**, calling AI analysis only when triggered or requested. Outbound helpers own the draft while **you own the last mile**—replies are only drafted and bug notes are never auto-submitted (defined in [`shared/bots/templates.json`](shared/bots/templates.json), with Webhooks and presence-aware alert routing).

![Tally 18 Built-in Watch Bots](assets/showcase/en/02-watch-bots.png)

---

## Coding Collaboration · Finished ≠ Tests Passed

Integrates natively with **Claude Code, Codex, Cursor, Antigravity, Gemini CLI, Cline, OpenCode, GitHub Copilot CLI, Kimi Code, Qwen Code**, and 19+ total coding tools or custom CLIs. Exit hooks never assume passing tests without verification, preserving full source context while ensuring **stopping a watcher never kills your running terminal or IDE**.

![Tally Coding Agent Hooks and Verification](assets/showcase/en/03-coding-hooks.png)

---

## Listen Notes, Embedded Pi & SQLite FTS5

Crafted around the 1960s studio **Brushed Reel** instrumentation strip ([`DESIGN.md`](DESIGN.md)): dual-track system + microphone capture, offline ONNX or cloud Whisper transcription, automatic screen-keyframe alignment, and Markdown/quiz export—paired with an isolated embedded **Pi workbench** ([`shared/pi`](shared/pi/README.md), BYO API key or local Ollama), hybrid **SQLite FTS5** search (BM25 + CJK substring recall), `~/.tally/skills`, and host-gated MCP tools.

![Brushed Reel Listen and Embedded Pi Workbench](assets/showcase/en/04-listen-pi.png)

---

## Mobile Companion & Single-Window Remote Control

**macOS (`arm64` + `x86_64`)** & **Windows (`x64`, with Service mode for lock-screen / UAC sessions)** ↔ **Android (`arm64-v8a`)**, **iOS / iPadOS (`17+`)**, and **Web (`apps/web/`, WASM + PWA)**. Mobile clients display only the chosen desktop window adapted cleanly for portrait control; powered by Rust **Iroh QUIC (`BBRv3`)**, **WebRTC P2P**, LAN mDNS, and Tailscale with encrypted `tally://connect` pairing, a **black-screen Host Privacy Curtain**, and emergency abort.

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

Ships with **10 system-following locales** (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `de`, `es`, `fr`, `pt-BR`, `ru`), zero licensing gates, zero hardcoded IPs or private keys, and **100% free, community-maintained MIT open source**. While `v1.0.0` cements the five-platform engineering foundation, future releases advance toward unified multi-task entry, cross-app ticket loops, and visual/voice desktop co-driving.

![Tally Open-Source Foundation and Product Roadmap](assets/showcase/en/06-craft-roadmap.png)

---

## Repository Layout

```text
Tally/
├── apps/
│   ├── macos/               # Swift 6 + SwiftUI/AppKit desktop host (DingPin / DingPinCore)
│   ├── windows/             # .NET 8 WPF + C++ media host + Inno Setup / NSIS installers
│   ├── android/             # Kotlin + Jetpack Compose + NDK remote client
│   ├── ios/                 # SwiftUI client + XcodeGen project generator
│   └── web/                 # Browser PWA + WebRTC/WASM remote client
├── assets/
│   ├── showcase/            # Visual design gallery spreads (zh/ & en/)
│   ├── tally-poster.jpg     # Promotional mobile remote poster
│   └── tally-mobile-demo.mp4# Mobile remote demo video
├── server/
│   └── coord/               # Optional self-hosted coordination service (FastAPI + Docker)
├── shared/
│   ├── bots/                # Preset Watch Bot templates and rule specs
│   ├── brand/               # Brushed Reel tokens and cross-platform icon generators
│   ├── i18n/                # 10-language source JSON catalogs (desktop + mobile)
│   ├── network/             # Default endpoint template (blank by default) + Rust loader
│   ├── pi/                  # Embedded Pi coding agent runtime & local model tests
│   └── protocol/            # Cross-platform signaling, pairing URI, and control protocol
├── scripts/                 # Rust build scripts, i18n sync, version sync, release helpers
├── third_party/
│   └── openuu/              # Rust QUIC / Iroh / WebRTC transport engine (`openuu-core`, `openuu-web`)
└── THIRD_PARTY_LICENSES/    # Retained third-party MIT/ISC notices (`NOTICE`)
```

---

## Quick Start & Self-Hosted Configuration

By default, open-source builds leave remote coordination, relay servers, custom CAs, and web console gateways unconfigured (`""`), so LAN discovery, local Watch/Listen/Pi workflows, and direct IP/Tailscale connections work offline with zero external dependencies.

When building custom distributions or self-hosted deployments, set compile-time environment hooks instead of editing tracked source files:

| Environment Variable | Target | Purpose |
|---|---|---|
| `TALLY_COORD_URL` | `openuu-core` | Self-hosted coordination API URL (e.g. `https://coord.example.com`) |
| `TALLY_RELAY_URL` | `openuu-core` | Self-hosted relay server URL(s), comma-separated |
| `TALLY_RELAY_AUTH_TOKEN` | `openuu-core` | Bearer auth token for private relay servers |
| `TALLY_CUSTOM_CA_PEM` | `openuu-core` | Path to a custom root CA PEM file for IP/private-CA endpoints |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | `openuu-core` / Desktop | Override default GitHub Releases update URLs (`daQzi/tally`) |
| `TALLY_WEB_GATEWAY` / `TALLY_WEB_CLIENT_URL` | `openuu-web` / Desktop | Browser Web client origin / share link base URL |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | Sparkle EdDSA public key & `appcast.xml` feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android Release APK signing credentials |

See [`server/coord/README.md`](server/coord/README.md) and [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml) to run your own coordination service with Docker.

---

## Build & Test

### Shared Checks & Rust Transport Core

```bash
# Verify 10-language catalogs and design tokens
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check

# Run Pi agent tests
cd shared/pi && npm ci --ignore-scripts --no-audit --no-fund && npm test

# Run Rust transport & Web WASM checks
cargo test --manifest-path third_party/openuu/Cargo.toml -p openuu-core
cargo check --manifest-path third_party/openuu/crates/openuu-web/Cargo.toml --target wasm32-unknown-unknown

# Run Web IME input tests
node --test apps/web/tests/ime-input.test.mjs

# Run Coordinator unit tests (Python 3.11+)
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS (`macOS 15.2+`, Universal `arm64 + x86_64`)

```bash
./scripts/build_transport_core.sh --macos-universal
cd apps/macos
./Scripts/run_tests.sh
./Scripts/bundle_app.sh --release
```

### Windows (`x64`, `.NET 8 SDK` + MSVC)

```powershell
.\apps\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
```

Optional installer packaging uses `apps/windows/installer/Tally.iss` (Inno Setup 6) or `apps/windows/installer/Tally.nsi` (NSIS).

### Android (`arm64-v8a`, `JDK 17` + `NDK 28.2.13676358`)

```bash
./scripts/build_transport_core.sh --android
cd apps/android
./gradlew testDebugUnitTest assembleDebug --no-daemon
```

### iOS (`Xcode` + `Swift 6`, `iOS 17+`)

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./apps/ios/scripts/build_ios.sh --simulator
./apps/ios/scripts/build_ios.sh --unsigned-ipa
```

### Web Client (`apps/web/`, WASM + PWA)

```bash
./scripts/build_web_client.sh
```

---

## License

Licensed under the [MIT License](LICENSE) — 100% free and community-maintained with zero commercial licensing or cloud lock-in. Third-party software notices are preserved in [`NOTICE`](NOTICE) and [`THIRD_PARTY_LICENSES/`](THIRD_PARTY_LICENSES/).
