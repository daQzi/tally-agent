# Contributing to Tally

Thank you for your interest in contributing to **Tally**!

## Development Prerequisites

- **Rust** (stable toolchain + platform targets needed for `third_party/openuu`)
- **Python 3.11+** (`sync_i18n.py`, `sync_version.py`, `sync_brushed_reel.py`, `server/coord/`)
- **Node.js 24+** (`shared/pi` agent runtime & `apps/web` tests)
- **macOS host**: macOS 15.2+ with Swift 6 / Xcode or CommandLineTools
- **Windows host**: Windows x64, .NET 8 SDK, Visual Studio C++ build tools
- **Android client**: JDK 17, Android SDK 35, NDK `28.2.13676358`, CMake `3.22.1`
- **iOS client**: Xcode + Swift 6 (`python3 apps/ios/generate_xcodeproj.py`)

## Workspace Structure

- `apps/macos/` — macOS desktop host (Swift 6 + SwiftUI)
- `apps/windows/` — Windows desktop host (.NET 8 WPF + C++ Media)
- `apps/android/` — Android mobile client (Kotlin + Jetpack Compose)
- `apps/ios/` — iOS mobile client (SwiftUI + XcodeGen script)
- `apps/web/` — Browser WebRTC/WASM remote client & PWA
- `server/coord/` — Optional self-hosted coordination service (FastAPI)
- `shared/` — Cross-platform i18n catalogs, design tokens, Pi runtime, Bot presets, protocol docs
- `third_party/openuu/` — Rust QUIC / Iroh / WebRTC transport engine

## Before Opening a Pull Request

1. **Keep secrets and personal endpoints out of Git.**
   Never hardcode production coordinator/relay URLs, auth tokens, TLS certificates, keystores, or personal paths. Use the compile-time environment hooks documented in `README.md` / `SECURITY.md`.
2. **Run shared validations:**
   ```bash
   python3 scripts/sync_i18n.py --check
   python3 scripts/sync_version.py --check
   python3 scripts/sync_brushed_reel.py --check
   cargo test --manifest-path third_party/openuu/Cargo.toml -p openuu-core
   cargo check --manifest-path third_party/openuu/crates/openuu-web/Cargo.toml --target wasm32-unknown-unknown
   ```
3. **Run component tests for the area you modified:**
   - Pi runtime: `cd shared/pi && npm test`
   - Web input tests: `node --test apps/web/tests/ime-input.test.mjs`
   - Coordinator: `python3 -m unittest discover -s server/coord -p 'test_*.py' -v`
   - macOS tests: `cd apps/macos && ./Scripts/run_tests.sh`

## License

By submitting a contribution to Tally, you agree that your contribution will be licensed under the [Apache License 2.0](LICENSE).
