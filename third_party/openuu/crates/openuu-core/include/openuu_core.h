#ifndef OPENUU_CORE_H
#define OPENUU_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct OpenUURuntime OpenUURuntime;

/// Callback invoked when a control message arrives (serialized as UTF-8 JSON for easy Swift Codable decoding).
typedef void (*OpenUUControlCallback)(void *user_ctx, const char *event_json);

/// Callback invoked when a hardware-encoded video frame arrives.
/// Pointer `data` is only valid during the callback; copy or wrap immediately.
typedef void (*OpenUUVideoCallback)(
    void *user_ctx,
    uint8_t codec,
    uint8_t flags,
    uint32_t window_id,
    uint64_t timestamp_us,
    uint16_t width,
    uint16_t height,
    const uint8_t *data,
    size_t data_len
);

/// Callback invoked on connection state changes (UTF-8 status message).
typedef void (*OpenUUStatusCallback)(void *user_ctx, const char *status);

/// Callback invoked when an encoded audio frame arrives (`StreamType::Audio` = 0x02).
/// `codec`: 1 = PCM S16LE, 2 = Opus, 3 = AAC-LC.
/// Pointer `data` is only valid during the callback; copy immediately.
typedef void (*OpenUUAudioCallback)(
    void *user_ctx,
    uint8_t codec,
    uint8_t flags,
    uint8_t channels,
    uint32_t sample_rate,
    uint64_t timestamp_us,
    const uint8_t *data,
    size_t data_len
);

/// Initialize Android TLS certificate verification (`rustls-platform-verifier`) with JNIEnv* and Android Context.
/// Must be called before any TLS / HTTPS / Iroh WAN calls on Android. No-op (returns 0) on non-Android platforms.
int32_t openuu_init_android_tls(void *jni_env, void *app_context);

/// Configure process-wide config and cache directories (recommended on iOS/Android sandboxes).
/// Passing NULL or empty string clears the respective override. Returns 0 on success.
int32_t openuu_set_app_dirs(const char *config_dir, const char *cache_dir);

OpenUURuntime *openuu_runtime_create(const char *device_name);

/// Create a OpenUURuntime using an explicit `config_dir` for `identity.json` (falls back to default if NULL/empty).
OpenUURuntime *openuu_runtime_create_with_dir(const char *device_name, const char *config_dir);

void openuu_runtime_destroy(OpenUURuntime *rt);

/// Start Host QUIC server + mDNS advertisement.
/// Returns the bound UDP port (>0) on success, or 0 on failure.
/// Writes the 6-digit pairing PIN into `out_pin_buf` (must be >= 7 bytes).
uint16_t openuu_start_host(
    OpenUURuntime *rt,
    uint16_t bind_port,
    char *out_pin_buf,
    size_t out_pin_buf_len,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Start a desktop host with its two connection modes independently enabled.
uint16_t openuu_start_host_with_modes(
    OpenUURuntime *rt, uint16_t bind_port, bool allow_dingpin, bool allow_tailscale,
    char *out_pin_buf, size_t out_pin_buf_len, OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video, OpenUUStatusCallback on_status, void *user_ctx
);

/// Start browsing for OpenUU Hosts on the LAN via mDNS.
int32_t openuu_start_discovery(OpenUURuntime *rt);
int32_t openuu_browse_lan(OpenUURuntime *rt);
int32_t openuu_stop_browsing_lan(OpenUURuntime *rt);

/// Returns a newly allocated JSON array of discovered peers. Caller must free with `openuu_free_string`.
char *openuu_list_peers_json(OpenUURuntime *rt);

/// Connect as Client to a Host at `host_ip:port` using `pin`. Returns 0 on success.
int32_t openuu_connect_client(
    OpenUURuntime *rt,
    const char *host_ip,
    uint16_t port,
    const char *pin,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Smart 5-layer cascading connect: accepts a 9-digit device code ("839 201 475"), a `openuu://` ticket,
/// a TrustedPeer `device_id`/`endpoint_id`, or `host[:port]` (IPv4 / IPv6 / DDNS domain).
/// Automatically cascades through direct paths and the managed DingPin relay.
int32_t openuu_connect_smart(
    OpenUURuntime *rt,
    const char *target,
    uint16_t default_port,
    const char *pin,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Options JSON carries mode ("dingpin" or "tailscale") and optional saved peer and QR information.
int32_t openuu_connect_in_mode(
    OpenUURuntime *rt, const char *target, uint16_t default_port, const char *pin,
    const char *options_json, OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video, OpenUUStatusCallback on_status, void *user_ctx
);

/// Notify the runtime that the OS network changed (e.g. Wi-Fi <-> Cellular / VPN switch)
/// so idle cached client iroh endpoints are invalidated and active endpoints re-probe.
void openuu_notify_network_change(OpenUURuntime *rt);

/// Returns JSON snapshot of local identity, 9-digit device code, live `openuu://` ticket, WAN config, and trusted peers.
/// Caller must free with `openuu_free_string`.
char *openuu_get_identity_json(OpenUURuntime *rt);
char *openuu_get_managed_wan_config_json(void);
/// Compile-time / default cloud endpoint and Ed25519 entitlement public key. Caller frees the JSON.
char *openuu_get_cloud_config_json(void);
/// Verifies an Ed25519 signature over the exact UTF-8 bytes of `payload_b64`. Returns 1 valid, 0 invalid, <0 error.
int32_t openuu_verify_ed25519_b64(const char *pubkey_b64, const char *payload_b64, const char *sig_b64);
/// Hot-updates cloud-issued short-lived relay credentials in memory (never overwrites manual self-hosted override).
/// Returns 0 applied, 1 skipped due to manual override, <0 error.
int32_t openuu_set_runtime_relay_auth_json(OpenUURuntime *rt, const char *json);
/// Blocking Cloud HTTP/HTTPS request using optional pinned custom CA strictly for configured origins.
/// Call off the UI thread and free returned JSON (`{"status":int,"body":str,"error":str}`) with `openuu_free_string`.
char *openuu_cloud_http_request_json(const char *request_json);
/// Saved operations settings. NULL uses the application config directory. Caller frees the JSON.
char *openuu_get_network_override_json(const char *config_dir);
/// 0 saved; -3 invalid settings; -4 I/O error. Settings apply on the next runtime start.
int32_t openuu_set_network_override_json(const char *config_dir, const char *json);
/// Blocking HTTPS health checks. Bits 0/1: coord/relay reachable; bits 2/3: coord/relay configured. Negative on error.
int32_t openuu_check_network_endpoints(const char *json);
/// Discover self-hosted coordinator & relay endpoints via GET <coord_url>/v1/bootstrap. Caller frees JSON.
char *openuu_fetch_selfhosted_bootstrap_json(const char *coord_url);
/// IP addresses on a local Tailscale tunnel. Caller must free with `openuu_free_string`.
char *openuu_get_tailscale_addresses_json(void);

/// Updates and persists the runtime's direct-only preference.
int32_t openuu_set_wan_config_json(OpenUURuntime *rt, const char *wan_json);

/// Removes a trusted peer by `device_id` (revoking passwordless reconnect). Returns 0 if removed.
int32_t openuu_remove_trusted_peer(OpenUURuntime *rt, const char *device_id);

/// Generates a fresh pairing code (6-digit numeric if `strong_alphanumeric == false`, 8-char alphanumeric if `true`).
/// Caller must free with `openuu_free_string`.
char *openuu_generate_access_code(bool strong_alphanumeric);

/// Asynchronously probes online status of saved devices (`[{"id":"...","target":"..."}]`).
/// Invokes `on_result(user_ctx, results_json)` when finished.
int32_t openuu_probe_devices_online(
    OpenUURuntime *rt,
    const char *queries_json,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Disconnect current active session (Host client or Client connection).
void openuu_disconnect(OpenUURuntime *rt);

/// Update Host-side diagnostic metadata (permissions, target FPS, dynamic resolution, active stream count)
/// reported to Clients during Link Health Diagnostics.
int32_t openuu_update_host_diag_state(
    OpenUURuntime *rt,
    uint32_t active_streams,
    uint32_t target_fps,
    bool dynamic_res_enabled,
    bool has_screen_permission,
    bool has_input_permission
);

/// Run non-disruptive Link Health Diagnostics on `rt`'s currently connected live `PeerSession`.
/// Emits progress step strings via `on_progress` and final `LinkDiagReport` JSON via `on_result`.
int32_t openuu_diagnose_active_session(
    OpenUURuntime *rt,
    OpenUUStatusCallback on_progress,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Run standalone 5-layer Link Health Diagnostics against `target` using `pin` (with `diagnostic_only = true`,
/// so neither local sessions nor any active controller on the remote Host are disconnected).
/// Emits progress step strings via `on_progress` and final `LinkDiagReport` JSON via `on_result`.
int32_t openuu_diagnose_target(
    OpenUURuntime *rt,
    const char *target,
    uint16_t default_port,
    const char *pin,
    OpenUUStatusCallback on_progress,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

int32_t openuu_diagnose_target_in_mode(
    OpenUURuntime *rt, const char *target, uint16_t default_port, const char *pin,
    const char *options_json, OpenUUStatusCallback on_progress,
    OpenUUStatusCallback on_result, void *user_ctx
);

/// Cancel any in-flight standalone or active link diagnostic task on `rt`.
void openuu_cancel_diagnosis(OpenUURuntime *rt);

/// Stop Host QUIC server, unregister mDNS, and disconnect any connected client.
void openuu_stop_host(OpenUURuntime *rt);

/// Host-only hint before encoding: 1 = defer ordinary samples, 0 = encode, negative = unavailable.
/// Never defer first/recovery frames. *max_kbps is an additional ceiling (0 = no ceiling).
int32_t openuu_video_encode_budget(OpenUURuntime *rt, uint32_t window_id, uint32_t *max_kbps);

/// Host-only switch for Direct Unlimited Quality (mode 99 on non-relay LAN/P2P paths).
int32_t openuu_set_video_unlimited_direct(OpenUURuntime *rt, bool enabled);

/// Send a video frame (Host -> Client). Returns 0 on success.
int32_t openuu_send_video_frame(
    OpenUURuntime *rt,
    uint8_t codec,
    uint8_t flags,
    uint32_t window_id,
    uint64_t timestamp_us,
    uint16_t width,
    uint16_t height,
    const uint8_t *data,
    size_t data_len
);

/// Register (or clear with NULL) a callback for incoming audio frames (`StreamType::Audio`).
int32_t openuu_set_audio_callback(
    OpenUURuntime *rt,
    OpenUUAudioCallback on_audio,
    void *user_ctx
);

/// Send an encoded audio frame (Host -> Client). Returns 0 on success.
int32_t openuu_send_audio_frame(
    OpenUURuntime *rt,
    uint8_t codec,
    uint8_t flags,
    uint8_t channels,
    uint32_t sample_rate,
    uint64_t timestamp_us,
    const uint8_t *data,
    size_t data_len
);

/// Send remote audio enable & host-speaker-mute preference (Client -> Host).
int32_t openuu_send_audio_control(
    OpenUURuntime *rt,
    bool enabled,
    bool mute_host
);

/// Send adaptive or manual video stream quality preference (Client -> Host).
/// `quality_mode`: 0=Auto, 1=High, 2=Balanced, 3=Smooth, 4=Low.
/// Pass 0 for `max_long_edge` / `max_fps` / `max_bitrate_kbps` to use preset/auto defaults.
/// Set `hevc_unsupported` to true when the client cannot decode HEVC so the Host locks to H.264.
int32_t openuu_send_stream_quality(
    OpenUURuntime *rt,
    uint32_t quality_mode,
    uint32_t max_long_edge,
    uint32_t max_fps,
    uint32_t max_bitrate_kbps,
    bool prefer_hevc,
    bool hevc_unsupported
);

/// Send a mouse event (Client -> Host). event_type: 0=Move, 1=Down, 2=Up, 3=Drag.
int32_t openuu_send_mouse_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    uint8_t event_type,
    uint32_t button,
    uint32_t click_count,
    uint32_t modifiers
);

/// Send a scroll event (Client -> Host).
int32_t openuu_send_scroll_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    float delta_x,
    float delta_y,
    bool is_continuous,
    uint32_t modifiers
);

/// Send a continuous pixel scroll event with explicit scroll & momentum phases (Client -> Host).
/// `scroll_phase`: 0=none, 1=began, 2=changed, 4=ended.
/// `momentum_phase`: 0=none, 1=begin, 2=continue, 3=end.
int32_t openuu_send_scroll_event_phased(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    float delta_x,
    float delta_y,
    bool is_continuous,
    uint32_t modifiers,
    uint32_t scroll_phase,
    uint32_t momentum_phase
);

/// Send a keyboard event (Client -> Host).
int32_t openuu_send_key_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    uint32_t key_code,
    bool is_down,
    bool is_repeat,
    uint32_t modifiers
);

/// Send composed UTF-8 text from local IME (Client -> Host).
int32_t openuu_send_text_commit(
    OpenUURuntime *rt,
    uint32_t window_id,
    const char *utf8_text
);

/// Send a request for a keyframe (Client -> Host).
int32_t openuu_request_keyframe(OpenUURuntime *rt, uint32_t window_id);

/// Send cursor shape update (Host -> Client).
int32_t openuu_send_cursor_update(
    OpenUURuntime *rt,
    const char *kind,
    const uint8_t *png_data,
    size_t png_len,
    float hotspot_x,
    float hotspot_y
);

/// Send active window topology list as JSON array (Host -> Client).
/// Format: [{"window_id":123,"title":"WeChat","width":900,"height":600,"kind":0}]
int32_t openuu_send_window_topology_json(
    OpenUURuntime *rt,
    const char *windows_json
);

/// Request Host to resize a specific remote window to logical `(width, height)` (Client -> Host).
int32_t openuu_send_resize_window(
    OpenUURuntime *rt,
    uint32_t window_id,
    float width,
    float height
);

/// Send UTF-8 clipboard text to peer (bidirectional).
int32_t openuu_send_clipboard_text(
    OpenUURuntime *rt,
    const char *content_hash,
    const char *utf8_text
);

/// Send clipboard image bytes (PNG/JPEG) to peer (bidirectional).
int32_t openuu_send_clipboard_image(
    OpenUURuntime *rt,
    const char *content_hash,
    const char *mime_type,
    const uint8_t *image_data,
    size_t image_len
);

/// Forward a remote app notification banner (Host -> Client).
int32_t openuu_send_notification(
    OpenUURuntime *rt,
    const char *app_bundle_id,
    const char *title,
    const char *subtitle,
    const char *body,
    uint64_t timestamp_ms
);

/// Forward a remote app Dock unread badge update (Host -> Client).
int32_t openuu_send_badge_update(
    OpenUURuntime *rt,
    const char *app_bundle_id,
    const char *badge_text
);

/// Send a DingPin extension JSON envelope over QUIC Stream 0 (bidirectional).
int32_t openuu_send_dingpin_ext(
    OpenUURuntime *rt,
    const char *kind,
    const char *payload_json
);

/// Stream a local file over a dedicated QUIC Blob Stream (0x03) to drop into a remote window (Client -> Host).
int32_t openuu_send_file_blob(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    const char *blob_id,
    const char *filename,
    const char *local_path
);

/// Cancel an in-flight incoming QUIC Blob Stream by its blob_id (aborts QUIC stream and cleans partial file).
int32_t openuu_cancel_file_blob(const char *blob_id);

/// Request list of running apps/windows from Host (Client -> Host).
int32_t openuu_request_app_list(OpenUURuntime *rt);

/// Request list of running apps/windows and optionally installed (unopened) apps from Host (Client -> Host).
int32_t openuu_request_app_list_ex(OpenUURuntime *rt, bool include_installed);

/// Send Snug-style mobile viewport fitting & font zoom specification to Host (Client -> Host).
int32_t openuu_send_mobile_viewport(
    OpenUURuntime *rt,
    bool enabled,
    float canvas_width_pt,
    float canvas_height_pt,
    float device_pixel_ratio,
    uint32_t preferred_base_width,
    const char *device_kind,
    uint32_t target_window_id,
    int32_t font_zoom_delta,
    bool has_default_zoom_override,
    int32_t default_zoom_steps,
    uint32_t height_overflow_policy,
    bool defer_restore_until_disconnect,
    bool has_disconnect_grace_override,
    uint32_t disconnect_grace_secs,
    bool force_restore_all
);

/// Request Host to perform an app/window lifecycle action (Client -> Host).
/// `action`: 0=LAUNCH_OR_ACTIVATE, 1=NEW_WINDOW, 2=CLOSE_WINDOW, 3=QUIT_APP, 4=FORCE_QUIT_APP.
int32_t openuu_send_app_action(
    OpenUURuntime *rt,
    int32_t action,
    const char *bundle_id,
    uint32_t pid,
    uint32_t window_id
);

/// Send list of running apps/windows as JSON array (Host -> Client).
/// Format: [{"bundle_id":"com.tencent.xinWeChat","name":"WeChat","pid":123,"window_count":1}]
int32_t openuu_send_app_list_json(
    OpenUURuntime *rt,
    const char *apps_json
);

/// Request Host to start streaming a specific app/window (Client -> Host).
int32_t openuu_start_remote_session(
    OpenUURuntime *rt,
    const char *bundle_id,
    uint32_t window_id
);

/// Request Host to stop streaming a specific window (Client -> Host).
int32_t openuu_stop_remote_session(
    OpenUURuntime *rt,
    uint32_t window_id
);

/// Host-only policy gate for Remote File Manager and Remote Terminal (PTY / ConPTY).
/// `restricted_root` may be NULL or empty to allow default home/system browsing (protected delete still enforced).
int32_t openuu_set_remote_tools_policy(
    OpenUURuntime *rt,
    bool allow_files,
    bool allow_terminal,
    const char *restricted_root
);

/// Client -> Host: send a Remote File Manager request JSON (`list_dir`, `stat`, `mkdir`, `delete`, `rename`, `read_chunk`, `write_chunk`).
int32_t openuu_send_fs_request_json(
    OpenUURuntime *rt,
    const char *req_json
);

/// Client -> Host: send a Remote Terminal command JSON (`open`, `data`, `resize`, `close`, `credit`).
int32_t openuu_send_term_command_json(
    OpenUURuntime *rt,
    const char *cmd_json
);

/// Returns the compiled OpenUU Core semantic version string (e.g. "0.7.0").
/// Caller must free with `openuu_free_string`.
char *openuu_get_core_version(void);
/* Blocking update check. Call off the UI thread and free the returned JSON. */
char *openuu_check_app_update_json(const char *request);

/// Asynchronously checks for a newer OpenUU release on the default Stable channel
/// and invokes `on_result(user_ctx, update_json)` with `UpdateCheckResult` JSON.
int32_t openuu_check_update(
    OpenUURuntime *rt,
    const char *current_version,
    const char *platform,
    const char *arch,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Asynchronously checks for a newer OpenUU release on `channel` (`"stable"` or `"beta"`).
int32_t openuu_check_update_channel(
    OpenUURuntime *rt,
    const char *current_version,
    const char *platform,
    const char *arch,
    const char *channel,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Free strings returned by OpenUU FFI functions.
void openuu_free_string(char *ptr);

/// Pair with Android 11+ built-in Wireless Debugging (`adb pair`) on `host:pairing_port` using `pairing_code`.
/// Returns newly allocated JSON `{"ok":bool,"guid":"...","error":"..."}`; free with `openuu_free_string`.
char *openuu_adb_pair_json(
    const char *host,
    uint16_t pairing_port,
    const char *pairing_code
);

/// Connect to paired Wireless Debugging (`STLS` or plain TCP ADB) on `host:connect_port` and execute `shell_cmd`.
/// Returns newly allocated JSON `{"ok":bool,"output":"...","error":"..."}`; free with `openuu_free_string`.
char *openuu_adb_exec_shell_json(
    const char *host,
    uint16_t connect_port,
    const char *shell_cmd
);

#ifdef __cplusplus
}
#endif

#endif // OPENUU_CORE_H
