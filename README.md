<div align="center">

# Tally

**Important windows, lit up when they need you · Your desktop, right in your pocket.**

*Say it once and follow through to the result — step away without babysitting screens, catch up with verifiable evidence when you return, or pick right back up from your phone.*

<p>
  <img src="https://img.shields.io/badge/version-v1.0.0-E8392B?style=flat-square" alt="Version v1.0.0" />
  <img src="https://img.shields.io/badge/license-Apache%202.0-1E2022?style=flat-square" alt="License Apache 2.0" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows%20%C2%B7%20Android%20%C2%B7%20iOS-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[简体中文](README.zh-CN.md) · [Website](https://tally.code1024.cc) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [WeChat](#wechat)

</div>

![Tally Overview — Important windows, lit up when they need you](assets/showcase/en/01-hero.jpg)

---

## Window Watch & 18 Built-in Bots

Like a broadcast studio **Tally Light**, Tally watches important windows quietly with **local rules first (zero model calls when idle)**, calling AI analysis only when triggered or requested. Outbound helpers own the draft while **you own the last mile**—replies are only drafted and bug notes are never auto-submitted, with Webhooks and presence-aware alert routing.

![Tally 18 Built-in Watch Bots](assets/showcase/en/02-watch-bots.png)

---

## Coding Collaboration · Finished ≠ Tests Passed

Integrates natively with **Claude Code, Codex, Cursor, Antigravity, Gemini CLI, Cline, OpenCode, GitHub Copilot CLI, Kimi Code, Qwen Code**, and 19+ total coding tools or custom CLIs. Exit hooks never assume passing tests without verification, preserving full source context while ensuring **stopping a watcher never kills your running terminal or IDE**.

On first launch, Tally for Mac and Windows detects installed agents and merges its hooks. Restart Tally to pick up new tools. Integrations you removed stay off. If prompted, review the six Tally hooks for Codex together. Existing approvals are preserved. If your Codex version does not support this dialog, review the hooks in Codex and start a new session.

Check authorization and the last event time in the agent integration settings. Alerts are limited to watched windows by default. Enable alerts for unwatched sessions to include other tasks.

![Tally Coding Assistants and Test Verification](assets/showcase/en/03-coding-hooks.png)

---

## Listen Notes & Local Knowledge

Crafted around a restrained 1960s studio hardware aesthetic: dual-track system + microphone capture, offline or cloud transcription, automatic screen-keyframe alignment, and visual notes/quiz export—paired with an isolated read-only Q&A assistant and instant offline full-text search (BYO API key or local Ollama), custom skills, and permissioned tools that trace every answer back to the exact quote.

![Tally Synced Listen Notes and Local Knowledge](assets/showcase/en/04-listen-notes.png)

---

## Mobile Companion & Single-Window Remote Control

Works across **macOS**, **Windows** (with Service mode for lock-screen and elevated-prompt sessions) ↔ **Android** and **iOS / iPadOS**. Mobile clients display only the chosen desktop window adapted cleanly for portrait control; supports automatic LAN discovery, encrypted direct links, Tailscale, a **black-screen Host Privacy Curtain**, encrypted QR pairing, and emergency abort.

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

Ships with **10 system-following locales** (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `de`, `es`, `fr`, `pt-BR`, `ru`), no hardcoded IPs or private keys, and **free, community-maintained source code under Apache-2.0**. While `v1.0.0` cements the four-platform engineering foundation, future releases advance toward unified multi-task entry, cross-app ticket loops, and visual/voice desktop co-driving.

![Tally Open-Source Foundation and Product Roadmap](assets/showcase/en/06-craft-roadmap.png)

---

## Repository Layout

```text
Tally/
├── apps/
│   ├── macos/               # macOS desktop host
│   ├── windows/             # Windows desktop host & installers
│   ├── android/             # Android mobile companion
│   └── ios/                 # iOS / iPadOS mobile companion
├── assets/
│   ├── showcase/            # Visual design gallery spreads (zh/ & en/)
│   ├── tally-poster.jpg     # Promotional mobile remote poster
│   └── tally-mobile-demo.mp4# Mobile remote demo video
├── server/
│   └── coord/               # Optional self-hosted coordination service (Docker)
├── shared/                  # Shared configs, 10-language i18n, bot presets & helpers
├── scripts/                 # Build scripts, i18n sync, version sync & release helpers
├── third_party/             # Third-party transport core & runtime dependencies
└── THIRD_PARTY_LICENSES/    # Retained third-party MIT/ISC notices (`NOTICE`)
```

---

## Quick Start & Self-Hosted Configuration

All four clients use `https://61.184.23.186` for device lookup and encrypted relay when needed. The bundled public CA certificate applies only to that HTTPS origin. No relay token is included. Click the current version ten times in About or Updates to edit or clear both addresses, then save and restart. LAN, direct IP and Tailscale connections do not require these services.

Desktop clients default to the OpenAI-compatible endpoint `https://api.code1024.cc/v1` with an empty API key. Updates use GitHub Releases.

When building custom distributions or self-hosted deployments, set compile-time environment hooks instead of editing tracked source files:

| Environment Variable | Target | Purpose |
|---|---|---|
| `TALLY_COORD_URL` | Transport Core | Self-hosted coordination API URL (e.g. `https://coord.example.com`) |
| `TALLY_RELAY_URL` | Transport Core | Self-hosted relay server URL(s), comma-separated |
| `TALLY_RELAY_AUTH_TOKEN` | Transport Core | Bearer auth token for private relay servers |
| `TALLY_CUSTOM_CA_PEM` | Transport Core | Path to a custom root CA PEM file for IP/private-CA endpoints |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | Transport Core / Desktop | Override default GitHub Releases update URLs (`daQzi/tally`) |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | macOS update public key & `appcast.xml` feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android Release APK signing credentials |

See [`server/coord/README.md`](server/coord/README.md) and [`server/coord/docker-compose.example.yml`](server/coord/docker-compose.example.yml) to run your own coordination service with Docker.

---

## Build & Test

### Shared Checks & Verification

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the full low-level test suite, contribution workflow, and dependency prerequisites.

```bash
# Verify 10-language catalogs and design tokens
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check

# Run Coordinator unit tests
python3 -m unittest discover -s server/coord -p 'test_*.py' -v
```

### macOS (`macOS 15.2+`)

```bash
./scripts/build_transport_core.sh --macos-universal
cd apps/macos
./Scripts/run_tests.sh
./Scripts/bundle_app.sh --release
```

### Windows (`x64`)

```powershell
.\apps\windows\scripts\build.ps1 -Configuration Release -Runtime win-x64
```

Optional installer packaging uses `apps/windows/installer/Tally.iss` or `apps/windows/installer/Tally.nsi`.

### Android

```bash
./scripts/build_transport_core.sh --android
cd apps/android
./gradlew testDebugUnitTest assembleDebug --no-daemon
```

### iOS (`iOS 17+`)

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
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
