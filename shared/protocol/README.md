# Tally Cross-Platform Transport & Control Protocol (v2.0)

This specification defines the unified transport, pairing, media streaming, and extension control contract for the **Tally v2.0** dual-product family.

## 1. Dual-Product Family & Versioning

Starting with **v2.0.0** (build `20000`), Tally ships two independent native products sharing the `Tally Cloud` account system and `Brushed Reel` design tokens:

| Product | Platforms | Bundle / App IDs | Transport Core (`openuu-core`) | Tier |
|---|---|---|---|---|
| **Tally Agent** (Coding Agent hooks + low-latency remote control) | macOS, Windows, iOS, Android | `app.tally.desktop` (macOS/Win), `app.tally.ios`, `app.tally.remote` | Linked (QUIC / Iroh / LAN / Tailscale / Pro Relay) | Free (direct + 1 host) / Pro (4 hosts + hosted relay) |
| **Tally Meeting** (Meeting Summary + Live Q&A) | macOS, Windows (desktop-only) | `app.tally.meeting` | **Zero linkage** (pure system TLS + bundled public CA) | 100% Free (`enableHostSync = false`) |

## 2. Native Transport C FFI Surface (`third_party/openuu/crates/openuu-core/include/openuu_core.h`)

All four **Tally Agent** shells share the same Rust QUIC/Iroh transport core:
- **macOS**: static library `libopenuu_core.a` via Clang module `COpenUUCore`.
- **Android**: static library `libopenuu_core.a` (`arm64-v8a`) linked into `libopenuu_jni.so`.
- **iOS**: `DingPinTransport.xcframework` via Clang module `CDingPinTransport`.
- **Windows**: `dingpin_transport.dll` built via `cargo rustc --lib --release --crate-type cdylib`.

Wire-level handshake identifiers (`ALPN`, TLS SNI, coordination proof headers, and ticket prefix) remain constant inside the transport engine to preserve compatibility with deployed coordination and relay nodes while surfacing zero third-party brand names in any UI.

## 3. Unified Pairing QR URI

**Tally Agent** desktop hosts (macOS and Windows) generate QR codes using the canonical Tally URI:

```text
tally://connect?code=<9digits>&pin=<6digits>&lan=<ipv4>&port=39481
```

Mobile clients (iOS and Android) register `tally://` URI schemes and accept `tally://connect`, `tally://pair`, `tally://remote`, and `tally://login` natively (with silent legacy fallback in parsers only).

## 4. `dingpin_ext` Control Extension Messages (Bidirectional JSON over QUIC Stream 0)

Active messages in **Tally Agent v2.0**:

| `kind` | Direction | Payload & Purpose |
|---|---|---|
| `agent_hooks_feed` | Host → Mobile | Live list of up to 24 active Coding Agent hook sessions (`session_id`, `agent`, `agent_name`, `project_name`, `session_title`, `cwd`, `phase`, `headline`, `detail`, `markdown_body`, `updated_at_ms`) |
| `request_agent_hooks_feed` | Mobile → Host | Requests immediate push of `agent_hooks_feed` |
| `agent_voice_reply` | Mobile → Host | Sends an editable mobile voice/text draft (`session_id`, `agent`, `text`, `submit`, `source`) to the matching desktop Coding Agent session |
| `watch_pins_snapshot` | Host → Mobile | Minimal host status snapshot (`allowControl`, `pins: []`, `watchRules: {}`, `hostScreenLocked`, `keepAwakeActive`, `windowLayout`) |
| `watch_request_snapshot` | Mobile → Host | Requests immediate host status, `agent_hooks_feed`, `privacy_state`, and host app library push & wakes host screen |
| `request_app_library` / `app_library_action` | Bidirectional | Lists running & installed host applications/windows and dispatches window actions (`open`, `focus`, `close`) |
| `workspace_previews` / `workspace_preview` | Bidirectional | On-demand scaled JPEG window previews for multi-window switching |
| `privacy_toggle` / `privacy_state` | Bidirectional | Toggles black-screen Host Privacy Curtain and `lockOnExit` preference |
| `wake_display` / `keep_awake_toggle` | Mobile → Host | Wakes host display or toggles host sleep-prevention |
| `window_layout` / `window_layout_state` | Bidirectional | [Single-window layout v1](window-layout.json): query after focus, then send one complete set or restore. Newer clientRevision wins. [Replay cases](window-layout-cases.json). Only confirmed state may update preferences; protocol mismatch requires updating both peers. |
| `adapt_state` | Host → Mobile | Optional viewport telemetry and gesture recommendations only |
| `touch_native_config` / `touch_native_feedback` | Bidirectional | Smart target control alignment & IME focus feedback |
| `video_stats` | Host → Mobile | Optional per-window sample while streaming: `windowId`, `captureFps`, `encodeFps`, `writeFps` (successful transport writes), `encodeMs` and `queueMs` (mean pre-write wait). Ignore unknown extensions and samples outside the current target. These are not display FPS or end-to-end latency. |
| `send_sas` | Mobile → Host | Sends Secure Attention Sequence on Windows hosts when allowed |

### Removed Legacy Extensions (v2.0)

The following Phase-1 Watch/Pin/Bot/PhoneStudio and Meeting-coupling extensions were retired in v2.0 (see local branch `archive/v1.5.0-unified` for historical reference):
- Legacy window-pinning & visual watch rules (`watch_list_candidates`, `watch_pin_window`, `watch_close_pin`, `watch_toggle`, `watch_update_rule`, `watch_ai_analyze_once`, `watch_agent_ask`, `watch_skill_select`, `watch_thumbnails`, `start_watch_pin_remote`)
- Legacy Phone Studio & Bot sharing (`workspace_studio`, `workspace_studio_state`, `workspace_follow`, `workspace_task`, `workspace_read*`)
- Legacy remote Listen/Teleprompter coupling (`listen_state`, `listen_toggle`, `listen_ask`, `listen_summarize`, `listen_rename_speaker`, `live_qa_teleprompter`) — Meeting Summary & Live Q&A now run exclusively inside the standalone **Tally Meeting** desktop app.

## 5. Platform Feature Parity & Isolation

| Capability | Tally Agent (macOS) | Tally Agent (Windows) | Tally Agent (Android / iOS) | Tally Meeting (macOS / Windows) |
|---|---|---|---|---|
| Coding Agent Hooks (19+ IDEs/CLIs) | `TallyHook` + floating capsule + jump-back | `tally-hook.exe` + named pipe + tray + jump-back | Live feed + voice-to-draft reply + alerts | — |
| Remote Capture & Control | ScreenCaptureKit + VideoToolbox H.264/HEVC + Virtual Display | `PrintWindow` / DXGI + Media Foundation H.264 + WASAPI | MediaCodec / VideoToolbox + touch/trackpad/keyboard | — (zero `openuu-core` linkage) |
| Meeting Summary & Live Q&A | — | — | — | Dual-track audio + local ASR (`SFSpeech` / `Sherpa-ONNX`) + native HTTP LLM + anti-screen-share stealth |
| Secret Vault | SQLite + AES-256-GCM (`DingPin`) | Windows DPAPI (`DingPin`) | Private prefs / Keychain | Isolated vault (`TallyMeeting`) |
| Cloud Account (`tally-cloud`) | Login + host binding + Pro relay | Login + host binding + Pro relay | Login + device book + Pro relay | Login only (`enableHostSync = false`, 100% free) |
