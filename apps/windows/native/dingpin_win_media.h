#ifndef DINGPIN_WIN_MEDIA_H
#define DINGPIN_WIN_MEDIA_H

#include <stdint.h>
#include <stddef.h>

#ifdef _WIN32
  #ifdef DINGPIN_WIN_MEDIA_EXPORTS
    #define DP_WIN_API __declspec(dllexport)
  #else
    #define DP_WIN_API __declspec(dllimport)
  #endif
#else
  #define DP_WIN_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DpWinEncoder DpWinEncoder;
typedef void (*dp_win_audio_callback_t)(
    void* user_ctx,
    uint8_t channels,
    uint32_t sample_rate,
    uint64_t timestamp_us,
    const uint8_t* pcm_s16_data,
    int32_t data_len
);

/// Enumerates visible top-level non-cloaked application windows into `out_json` (UTF-8).
/// Returns number of bytes written (excluding NUL), or negative on error.
DP_WIN_API int32_t dp_win_list_windows(char* out_json, int32_t out_cap);

/// Returns the foreground window handle, or 0 if none.
DP_WIN_API uint64_t dp_win_get_foreground_hwnd(void);

/// Return code from `dp_win_capture_*_bgra` when `*out_hash` already matches the source frame (zero-copy skip).
#define DP_CAPTURE_UNCHANGED 1
#define DP_CAPTURE_WINDOW_GONE (-7)

/// Free unused capture resources. Returns 1 if a cache still needs a later trim.
DP_WIN_API int32_t dp_win_trim_capture_cache(uint32_t idle_ms);

/// Captures a specific window (including background/partially occluded windows via PrintWindow(PW_RENDERFULLCONTENT))
/// into a tight top-down 32bpp BGRA buffer and computes an FNV-1a content hash.
/// Pass `*out_hash = 0` to force copying pixels, or seed `*out_hash` with the caller buffer's previous hash
/// to allow returning `DP_CAPTURE_UNCHANGED` without copying pixels when unchanged.
DP_WIN_API int32_t dp_win_capture_window_bgra(
    uint64_t hwnd_val,
    uint8_t* out_bgra,
    int32_t max_bytes,
    int32_t* out_w,
    int32_t* out_h,
    uint64_t* out_hash
);

/// Captures the primary desktop via DXGI Desktop Duplication (falling back to GDI BitBlt).
/// Returns 0 on new frame copied, `DP_CAPTURE_UNCHANGED` when `*out_hash` matches cached frame, or negative on error.
DP_WIN_API int32_t dp_win_capture_desktop_bgra(
    uint8_t* out_bgra,
    int32_t max_bytes,
    int32_t* out_w,
    int32_t* out_h,
    uint64_t* out_hash
);

/// Creates a Windows Media Foundation H.264 encoder emitting Annex-B frames.
DP_WIN_API DpWinEncoder* dp_win_encoder_create(int32_t width, int32_t height, int32_t fps, int32_t bitrate_kbps);

/// Encodes one top-down BGRA frame to H.264 Annex-B. Writes byte count to `*out_len` and `*out_is_keyframe`.
/// Returns 0 on success (0 bytes emitted if encoder is warming up).
DP_WIN_API int32_t dp_win_encoder_encode_bgra(
    DpWinEncoder* enc,
    const uint8_t* bgra_data,
    int32_t width,
    int32_t height,
    int32_t force_keyframe,
    uint64_t timestamp_us,
    uint8_t* out_annexb,
    int32_t max_out_bytes,
    int32_t* out_len,
    int32_t* out_is_keyframe
);

/// Dynamically updates the target bitrate (in kbps) of an active H.264 encoder without recreation.
DP_WIN_API int32_t dp_win_encoder_set_bitrate(DpWinEncoder* enc, int32_t bitrate_kbps);

DP_WIN_API void dp_win_encoder_destroy(DpWinEncoder* enc);

/// Starts WASAPI shared loopback capture normalized to 48kHz stereo PCM S16LE. Returns 0 on success.
DP_WIN_API int32_t dp_win_audio_start_loopback(dp_win_audio_callback_t cb, void* user_ctx);
DP_WIN_API void dp_win_audio_stop(void);

DP_WIN_API int32_t dp_win_set_topmost(uint64_t hwnd_val, int32_t topmost);
DP_WIN_API int32_t dp_win_resize_window(uint64_t hwnd_val, int32_t width, int32_t height);
DP_WIN_API int32_t dp_win_set_keep_awake(int32_t enabled);
DP_WIN_API int32_t dp_win_lock_workstation(void);

/// Injects normalized `[0,1]` mouse movement/clicks against `hwnd_val` (0 = primary desktop).
/// `event_type`: 0=Move, 1=Down, 2=Up, 3=Drag. `button`: 0=Left, 1=Right, 2=Middle.
DP_WIN_API int32_t dp_win_inject_mouse(
    uint64_t hwnd_val,
    float nx,
    float ny,
    uint8_t event_type,
    uint32_t button,
    uint32_t click_count,
    uint32_t modifiers
);

DP_WIN_API int32_t dp_win_inject_scroll(
    uint64_t hwnd_val,
    float nx,
    float ny,
    float delta_x,
    float delta_y,
    uint32_t modifiers
);

/// Injects unified virtual key code (mapped from cross-platform keyCode table) + modifiers.
DP_WIN_API int32_t dp_win_inject_key(
    uint64_t hwnd_val,
    uint32_t key_code,
    int32_t is_down,
    int32_t is_repeat,
    uint32_t modifiers
);

/// Injects composed UTF-8 Unicode text cleanly via `SendInput(KEYEVENTF_UNICODE)`.
DP_WIN_API int32_t dp_win_inject_text(uint64_t hwnd_val, const char* utf8_text);

/// Returns 1 if the current active desktop is the Winlogon lock screen or UAC Secure Desktop, 0 otherwise.
DP_WIN_API int32_t dp_win_is_secure_desktop_active(void);

/// Synthesizes Ctrl+Alt+Del (Secure Attention Sequence) via sas.dll when running as a privileged Windows service.
DP_WIN_API int32_t dp_win_send_sas(void);

/// Queries window rectangle, minimized/maximized state, and host monitor work area in virtual-screen pixels.
DP_WIN_API int32_t dp_win_get_window_placement_info(
    uint64_t hwnd_val,
    int32_t* out_x,
    int32_t* out_y,
    int32_t* out_w,
    int32_t* out_h,
    int32_t* out_is_minimized,
    int32_t* out_is_maximized,
    int32_t* out_work_x,
    int32_t* out_work_y,
    int32_t* out_work_w,
    int32_t* out_work_h
);

/// Moves and resizes a window in place (optionally restoring from minimized/maximized first).
DP_WIN_API int32_t dp_win_set_window_rect(
    uint64_t hwnd_val,
    int32_t x,
    int32_t y,
    int32_t width,
    int32_t height,
    int32_t restore_if_minimized
);

/// Injects smooth 60/120Hz phased pixel scroll with sub-pixel remainder accumulation and InputDesktopGuard.
DP_WIN_API int32_t dp_win_inject_scroll_phased(
    uint64_t hwnd_val,
    float nx,
    float ny,
    float delta_x,
    float delta_y,
    int32_t is_continuous,
    uint32_t modifiers,
    uint32_t scroll_phase,
    uint32_t momentum_phase
);

#ifdef __cplusplus
}
#endif

#endif // DINGPIN_WIN_MEDIA_H
