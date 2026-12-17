# Tally Cross-Platform Transport & Control Protocol

This specification defines the unified transport, pairing, media streaming, and extension control contract shared across **macOS**, **Windows**, **iOS**, and **Android**.

## 1. Unified Brand & Versioning

| Property | Value |
|---|---|
| App Name | `Tally` (uniform across all platforms and locales) |
| Semantic Version | `1.0.0` (build `10000`) |
| macOS Bundle ID | `app.tally.desktop` |
| iOS Bundle ID | `app.tally.ios` |
| Android Application ID | `app.tally.remote` |
| Windows App ID / AUMID | `app.tally.desktop` |
| Default Coord and Relay | Configured via compile-time environment hooks |

## 2. Native Transport C FFI Surface (`third_party/openuu/crates/openuu-core/include/openuu_core.h`)

All four platform shells share the exact same Rust QUIC/Iroh transport core:
- **macOS**: static library `libopenuu_core.a` via Clang module `COpenUUCore`.
- **Android**: static library `libopenuu_core.a` (`arm64-v8a`) linked into `libopenuu_jni.so`.
- **iOS**: `DingPinTransport.xcframework` via Clang module `CDingPinTransport`.
- **Windows**: `dingpin_transport.dll` built via `cargo rustc --lib --release --crate-type cdylib`.

Wire-level handshake identifiers (`ALPN`, TLS SNI, coordination proof headers, and ticket prefix) remain constant inside the transport engine to preserve compatibility with deployed coordination and relay nodes while surfacing zero third-party brand names in any UI.

## 3. Unified Pairing QR URI

Host apps (macOS and Windows) generate QR codes using the canonical Tally URI:

```text
tally://connect?code=<9digits>&pin=<6digits>&lan=<ipv4>&port=39481
```

Mobile clients (iOS and Android) register `tally://` URI schemes and accept `tally://connect` and `tally://pair` natively (with silent legacy fallback in parsers only).

## 4. `dingpin_ext` Control Extension Messages (Bidirectional JSON over QUIC Stream 0)

| `kind` | Direction | Payload & Purpose |
|---|---|---|
| `watch_pins_snapshot` | Host → Mobile | Active pins list, optional status-only `follows`, watch rules (`WatchRuleState`), `hostScreenLocked`, `keepAwakeActive` |
| `watch_thumbnails` | Host → Mobile | Base64 JPEG thumbnails per pinned window (`pinId`, `imageBase64`, `width`, `height`, `updatedAtMs`) |
| `watch_request_snapshot` | Mobile → Host | Requests immediate pins + thumbnails + listen + privacy state push & wakes host screen |
| `watch_ack_alert` | Mobile → Host | Acknowledges alert banner for a `pinId` |
| `watch_list_candidates` / `watch_candidates` | Bidirectional | Lists running host application windows for remote pinning |
| `watch_pin_window` / `watch_pin_created` | Bidirectional | Pins a specific host `windowId` remotely |
| `watch_close_pin` | Mobile → Host | Unpins a session by `pinId` |
| `watch_toggle` / `watch_update_rule` | Mobile → Host | Toggles monitoring rules & AI vision watch settings |
| `watch_ai_analyze_once` / `watch_agent_ask` | Mobile → Host | Runs on-demand AI vision diagnosis or sets persistent watch goal |
| `workspace_follow` | Mobile → Host | With control: `actionKind=start` on an eligible visible `pinId`, optional `keyword`; `request` by `botId` for desktop approval; `unshare` with both IDs for an active shared task. |
| `workspace_follow_result` | Host → Mobile | `status`: `started`, `requested`, `shared`, `declined`, `unshared`, or `unavailable`. Render task state from the refreshed snapshot. |
| `workspace_read_items` | Mobile → Host | Mark at most 120 distinct visible `entryIds` read on one `pinId` per batch. Freeze IDs at click time. Remote navigation alone never acknowledges a window: only after its first visible frame, send the one selected event if still shared, unread and on the same connection (see `workspace-read.json`). Requires control; Bot events must match the currently shared `botId` and pin. |
| `workspace_task` | Mobile → Host | Updates the live task for `pinId`; requires `allowControl` and `watchRules[pinId].live` |
| `watch_skill_select` | Mobile → Host | Switches per-pin Watch Scene Skill preset |
| `watch_alert_push` | Host → Mobile | Pushes watch rule / AI anomaly notifications |
| `listen_state` | Host → Mobile | Active Listen sessions, live transcripts, AI Copilot Q&A cards, quick chips |
| `listen_toggle` / `listen_select` / `listen_config` | Mobile → Host | Starts/stops Listen session and toggles dual-track mic / auto-answer |
| `listen_quick_action` / `listen_ask` / `listen_summarize` | Mobile → Host | Triggers Answer / Explain / Catch-Up / Follow-Up / Summarize / Screen Context |
| `listen_skill_select` / `listen_rename_speaker` | Mobile → Host | Switches Listen scene skill or renames detected speaker cluster |
| `privacy_toggle` / `privacy_state` | Bidirectional | Toggles black-screen Host Privacy Curtain and `lockOnExit` preference |
| `wake_display` / `keep_awake_toggle` | Mobile → Host | Wakes host display or toggles host sleep-prevention |
| `adapt_config` / `adapt_state` | Bidirectional | Single-window virtual display / responsive adaptation & split-pane ratio |
| `mobile_stage_fit` | Mobile → Host | Fits host window canvas cleanly to mobile portrait viewport |
| `touch_native_config` / `touch_native_feedback` | Bidirectional | Smart target control alignment & IME focus feedback |
| `start_watch_pin_remote` | Mobile → Host | Enters live remote control stream for a pinned `pinId` |

### Live workspace

`follows` lists active or paused tasks not represented by `live.bot.id`. Each row has only `id` (task), `bundleID`, `appName`, `template` (preset display name), `paused`, and optional `canRequest`. The last flag only offers a request for desktop approval; it does not grant access. `live.bot.quickStart` describes the host's local screen-only preset for an eligible idle pin. A custom keyword replaces the preset, and `live.bot.canUnshare` enables stopping task sharing without stopping the task. Never treat a follow row as a pin or grant access based on this ID. Clients count shared tasks by distinct Bot ID and clear all statuses on disconnect or snapshot replacement. Hosts supporting `workspace_read_items` send the array even when empty. Older hosts omit it; clients keep single-item receipts.

The host sends the current task, trigger, reply, notes, skills and material selections in the optional `watchRules[pinId].live` object ([sample snapshot](live-workspace.json)). Clients without this field keep the original controls. Show listen actions and results only when `live.shared` is true. Material IDs refer to the host selection, not file paths. `live.agent` controls how to interpret questions; it does not enable `aiVisionEnabled`.

Send `workspace_task` with `pinId` and `actionKind`; render state from the next host snapshot. The values below are protocol strings, independent of the UI language.

| `actionKind` | Other fields |
|---|---|
| `watch` | `enabled` selects continuous AI vision; false selects local OCR. Optional `keyword` sets or clears the local match. |
| `once` | `question` for one AI frame, or an empty string for the default question |
| `task` | `question`: `仅转写`, `会议纪要`, `面试辅助`, `课程笔记`, or `节目回顾` |
| `trigger` | `question`: `手动接话`, `点名时接话` (with `newName`), or `提问时接话` |
| `endOnly`, `agent` | `enabled` |
| `material` | `question`: host material ID; `enabled`: include or exclude |
| `suggest`, `dismiss`, `summary` | No additional fields |

## 5. Platform Feature Parity & Clean Omissions

| Feature | macOS Host | Windows Host | Android Mobile | iOS Mobile |
|---|---|---|---|---|
| Single-window Capture | ScreenCaptureKit | `PrintWindow(PW_RENDERFULLCONTENT)` (zero driver) | Client | Client |
| Full-desktop Fallback | SCDisplay | DXGI Desktop Duplication + GDI | Client | Client |
| Video Codec | VideoToolbox H.264/HEVC | Media Foundation H.264 | MediaCodec H.264/HEVC | VideoToolbox `AVSampleBufferDisplayLayer` |
| Audio Stream | ScreenCaptureKit Audio | WASAPI Loopback 48kHz PCM | AudioTrack PCM | `AVAudioEngine` PCM |
| Privacy Curtain | Topmost obsidian overlay (`⌘⌥⇧P`) | Topmost obsidian overlay (`Ctrl+Alt+Shift+P`) | Remote toggle | Remote toggle |
| Secret Vault | SQLite + AES-256-GCM (zero prompt) | Windows DPAPI `ProtectedData` | Encrypted app private prefs | Keychain / app sandbox |
| Platform Omissions | — | No Notch HUD, no Apple Calendar, no kernel virtual display driver | No local iOS APIs | No disallowed background keep-alive or local ADB mode |

### Optional `live.bot` for desktop assistants

A paired client with `allowControl` may receive `watchRules[pinId].live.bot` for a desktop-shared run or saved profile. Absence means use the ordinary workspace UI. `id` is an active run UUID, or `""` for an inactive or finalizing task. `name`, `status`, `focus` and `result` are display strings; `result` is a bounded excerpt of notes and recent events, not an archive. `paused` and `canAsk` are booleans. Disable resume if optional `canResume` is false; the host also blocks remote microphone restarts. `profiles` maps available profile UUIDs to display names. Never send provider credentials, material paths or skill definitions. Private profiles, microphone starts and automatic expansion to other windows are excluded.

Use `workspace_task` with the current `pinId`. For `actionKind: botStart`, `question` is an advertised profile UUID. The host rechecks app authorization, source identity and availability. For `botPause`, `botResume`, `botFinish`, `botFocus` and `botAsk`, `question` is the active run UUID and the action applies to the whole run, including its other selected windows. `newName` contains the focus or question (up to 600 characters). The desktop ignores stale run IDs. Use the next snapshot as the source of truth. The last shared result is available while the host retains that session; export full notes and attachments from the desktop.

## Phone Agent workspace

`workspace_studio_state` is an optional host snapshot. See [phone-studio.json](phone-studio.json) for a trusted snapshot shared by both client tests. Hide the workspace on older hosts, on `{}`, and when the host locks, disables control or disconnects. The existing follow list and sharing requests remain separate. A status-only follow never grants permission to read a window.

1. The host supplies a fresh `nonce` with status `hello`. The phone returns a signed `workspace_studio` envelope `{key, body, signature}`. `key` is the Base64 uncompressed P-256 point and `signature` is Base64 DER ECDSA/SHA-256 over the UTF-8 bytes of `Tally/Studio/1\n<nonce>\n<body>`. `body` is the exact JSON string, including its original escaping. Every command, including `hello`, has an increasing integer `serial` and `op`.
2. The phone checks the first 12 hex digits of SHA-256 of the point against `fingerprint`. On the first control connection for this phone and computer, `untrusted` triggers a signed `request` to open enrollment on the desktop. The phone remembers having offered enrollment for this device-book entry and phone fingerprint (also on `trusted`). Repeated snapshots, switching apps, locking, reconnecting and revocation do not re-prompt. An unapproved phone can explicitly retry; forgetting the computer clears the prompt preference. This preference never grants access. Trust covers the workspace across shared apps; it neither shares private tasks nor approves individual actions. The desktop stores the full fingerprint only after confirmation. An approved key can reconnect, but still requires an active control connection and a fresh proof. Revoking trust does not erase saved notes or recipes.
3. `saveBot` takes `name`, `preset`, optional `text` (keywords), `model` and `skill`. Omit `id` for creation or a copy. `saveNote` takes `name` and `text`. `deleteNote` and `deleteBot` use a device-scoped `id`. `start` takes a preset or recipe `id` and one available `pin`. It runs local screen rules, without microphone, audio, tools or model calls.
4. The phone opens chat **from an app**, not from a global composer. The draft and displayed conversation are grouped by computer session and case-insensitive application identifier. `ask`, `watch` and `start` require the selected `bundle`, decimal `window` ID, `pin`, and `run` (empty before monitoring); include the window's decimal owner `pid` when available. Never substitute a same-name app, another window or the desktop. A signed `attach` with `bundle`, `window` and optional `pid` can pin a running window on the first submission. Wait for a matching pin and eligible studio window in fresh snapshots before sending the command. Merely entering chat does not pin or start monitoring.
   - `ask` takes `text`, `model` and optional `skill`. The host reads just the selected window's text (one OCR sample on an eligible pin without a task, or the current shared run's text and recent events). History sent to the model is scoped to that pin and run. `customModel` permits alternate model IDs on the current provider. Model credentials stay on the host.
   - `watch` sends an explicit reminder instruction in `text`. An optional `keyword` selects a local keyword rule on a new task; `action: completed` narrows the completion shortcut consistently across locales. For an existing run the host requires a single matching target before changing focus. The operation never starts microphone capture or clicks in the application. Keep notes explicitly to retain them beyond the current connection.
5. `plan` takes the source `pin` + `run`, a different `target` pin, `text` to match in future unread alerts, and `action` (`raise` or `refresh`). `cancel` uses the plan `id`. `approve` and `reject` use the single-use **approval token** as `id`, not the plan ID. The host rechecks both window bindings before execution. An approval expires after 90 seconds. An ended connection, a changed binding, or a rejected or consumed approval requires a new plan. There is no fallback to clicking at coordinates or sending keystrokes. `executed` means the window action was issued, not that a website finished loading or a task succeeded.
