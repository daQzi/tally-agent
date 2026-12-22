# Contributing to Tally

Thank you for your interest in contributing to **Tally**!

## Development Prerequisites

- **Rust** (stable toolchain + platform targets needed for `third_party/openuu`)
- **Python 3.11+** (`sync_i18n.py`, `sync_version.py`, `sync_brushed_reel.py`, `sync_stun.py`, `server/coord/`)
- **macOS host**: macOS 15.2+ with Swift 6 / Xcode or CommandLineTools
- **Windows host**: Windows x64, .NET 8 SDK, Visual Studio C++ build tools
- **Android client**: JDK 17, Android SDK 35, NDK `28.2.13676358`, CMake `3.22.1`
- **iOS client**: Xcode + Swift 6 (`python3 products/tally-agent/ios/generate_xcodeproj.py`)

## Workspace Structure

- `packages/tally-shared-apple/` — Shared Apple SwiftPM package (`TallySharedCore` + `TallySharedUI`)
- `packages/tally-shared-windows/` — Shared Windows .NET 8 WPF library (`Tally.Shared.csproj`)
- `products/tally-agent/` — **Tally Agent** (`macos/`, `windows/`, `android/`, `ios/`)
- `products/tally-meeting/` — **Tally Meeting** (`macos/`, `windows/`, free standalone PC apps)
- `server/coord/` — Optional self-hosted coordination & blind-push service (FastAPI)
- `shared/` — Cross-platform single source of truth (`i18n/`, `brand/`, `protocol/`, `network/`, `release/`)
- `tests/WindowsListen/` — Windows transcription & summary replay tests
- `third_party/openuu/` — Rust QUIC / Iroh / WebRTC transport engine

## Before Opening a Pull Request

1. **Keep secrets and personal endpoints out of Git.**
   Never hardcode private coordinator/relay URLs, auth tokens, TLS private keys, keystores, or personal paths. Use the compile-time environment hooks documented in `README.md` / `SECURITY.md`.
2. **Run shared validations:**
   ```bash
   python3 scripts/sync_i18n.py --check
   python3 scripts/sync_version.py --check
   python3 scripts/sync_brushed_reel.py --check
   python3 scripts/sync_stun.py --check
   cargo test --manifest-path third_party/openuu/Cargo.toml -p openuu-core
   ```
3. **Run component tests for the area you modified:**
   - Coordinator: `python3 -m unittest discover -s server/coord -p 'test_*.py' -v`
   - macOS Tally Agent: `cd products/tally-agent/macos && ./Scripts/run_tests.sh`
   - macOS Tally Meeting: `cd products/tally-meeting/macos && ./Scripts/run_tests.sh`
   - iOS replay: `./products/tally-agent/ios/scripts/test_video_startup.sh`
   - Android unit tests: `cd products/tally-agent/android && ./gradlew :app:testDebugUnitTest --no-daemon`
   - Windows listen replay: `dotnet run --project tests/WindowsListen/WindowsListen.csproj`

## License

By submitting a contribution to Tally, you agree that your contribution will be licensed under the [Apache License 2.0](LICENSE).
