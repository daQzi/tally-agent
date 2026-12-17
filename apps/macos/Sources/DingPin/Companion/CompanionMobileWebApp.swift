import Foundation

/// Self-contained zero-dependency mobile web companion served directly by `CompanionServer`.
/// Provides an app carousel deck and a pure 100% fullscreen UU-Remote-style single-app controller.
public enum CompanionMobileWebApp {
    public static let html: String = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover" />
  <meta name="apple-mobile-web-app-capable" content="yes" />
  <title>Tally 远程</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #f3f4f8;
      --surface: #ffffff;
      --surface-alt: #eceff5;
      --border: #dfe3ec;
      --ink: #141824;
      --muted: #6c7385;
      --accent: #0a84ff;
      --accent-ink: #ffffff;
      --success: #16a34a;
      --error: #e5484d;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0f1218;
        --surface: #1a1f29;
        --surface-alt: #232937;
        --border: rgba(255, 255, 255, 0.14);
        --ink: #f3f5fa;
        --muted: #9aa2b4;
        --accent: #33b3ff;
        --accent-ink: #0c1017;
        --success: #22c55e;
        --error: #f87171;
      }
    }
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
    html, body {
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      background: var(--bg);
      color: var(--ink);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
      overscroll-behavior: none;
      overflow: hidden;
    }
    button, input { font-family: inherit; }

    /* Carousel Mode */
    .carousel-shell {
      display: flex;
      flex-direction: column;
      height: 100dvh;
      max-width: 720px;
      margin: 0 auto;
    }
    .topbar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: calc(10px + env(safe-area-inset-top)) 16px 10px;
      background: var(--surface);
      border-bottom: 1px solid var(--border);
      flex-shrink: 0;
    }
    .brand-row { display: flex; align-items: center; gap: 8px; min-width: 0; }
    .dot { width: 8px; height: 8px; border-radius: 999px; background: var(--success); flex-shrink: 0; }
    .dot.err { background: var(--error); }
    .title { font-size: 15px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .pill {
      font-size: 12px;
      padding: 4px 10px;
      border-radius: 999px;
      background: var(--surface-alt);
      border: 1px solid var(--border);
      color: var(--muted);
      white-space: nowrap;
    }
    .btn {
      border: 1px solid var(--border);
      background: var(--surface-alt);
      color: var(--ink);
      border-radius: 10px;
      padding: 7px 12px;
      font-size: 13px;
      font-weight: 500;
      cursor: pointer;
      white-space: nowrap;
    }
    .btn.primary {
      background: var(--accent);
      color: var(--accent-ink);
      border-color: var(--accent);
    }
    .btn:active { opacity: 0.78; transform: scale(0.98); }

    .carousel-wrap {
      flex: 1;
      display: flex;
      flex-direction: column;
      justify-content: space-between;
      padding: 12px 0 calc(14px + env(safe-area-inset-bottom));
      min-height: 0;
    }
    .carousel-track {
      flex: 1;
      display: flex;
      align-items: center;
      gap: 14px;
      overflow-x: auto;
      scroll-snap-type: x mandatory;
      padding: 8px 7%;
      scrollbar-width: none;
    }
    .carousel-track::-webkit-scrollbar { display: none; }
    .pin-card {
      flex: 0 0 86%;
      max-width: 410px;
      height: 100%;
      max-height: 580px;
      scroll-snap-align: center;
      background: var(--surface);
      border: 1.5px solid var(--border);
      border-radius: 24px;
      padding: 14px;
      display: flex;
      flex-direction: column;
      gap: 10px;
      box-shadow: 0 8px 28px rgba(0,0,0,0.07);
      cursor: pointer;
    }
    .pin-card.active { border-color: var(--accent); }
    .card-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
    .card-meta { min-width: 0; }
    .card-app { font-size: 16px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .card-sub { font-size: 12px; color: var(--muted); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .card-thumb {
      flex: 1;
      min-height: 200px;
      background: #0b0d12;
      border-radius: 16px;
      overflow: hidden;
      display: flex;
      align-items: center;
      justify-content: center;
    }
    .card-thumb img {
      width: 100%;
      height: 100%;
      object-fit: contain;
      display: block;
    }
    .badge-kind {
      font-size: 11px;
      padding: 2px 8px;
      border-radius: 999px;
      background: rgba(10, 132, 255, 0.14);
      color: var(--accent);
      font-weight: 600;
    }
    .badge-kind.desktop {
      background: rgba(245, 158, 11, 0.16);
      color: #d97706;
    }
    @media (prefers-color-scheme: dark) {
      .badge-kind.desktop { color: #fbbf24; }
    }
    .card-foot {
      display: flex;
      align-items: center;
      justify-content: space-between;
      font-size: 12px;
      color: var(--muted);
    }
    .dock-strip {
      display: flex;
      align-items: center;
      justify-content: center;
      gap: 8px;
      padding: 8px 16px 0;
      overflow-x: auto;
      flex-shrink: 0;
    }
    .dock-pill {
      padding: 6px 13px;
      border-radius: 999px;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--muted);
      font-size: 12px;
      font-weight: 500;
      white-space: nowrap;
      cursor: pointer;
    }
    .dock-pill.active {
      background: var(--accent);
      color: var(--accent-ink);
      border-color: var(--accent);
    }
    .empty-box {
      margin: auto;
      max-width: 320px;
      padding: 24px;
      text-align: center;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 22px;
    }

    /* 100% Fullscreen UU-Remote Canvas */
    .remote-shell {
      position: fixed;
      inset: 0;
      background: #080a0f;
      display: flex;
      flex-direction: column;
      overflow: hidden;
    }
    .remote-stage-wrap {
      flex: 1;
      min-height: 0;
      position: relative;
      display: flex;
      align-items: center;
      justify-content: center;
      overflow: hidden;
      touch-action: none;
    }
    .remote-transform {
      position: relative;
      transform-origin: center center;
      max-width: 100%;
      max-height: 100%;
      display: flex;
      align-items: center;
      justify-content: center;
    }
    .remote-img {
      display: block;
      max-width: 100vw;
      max-height: 100dvh;
      width: auto;
      height: auto;
      object-fit: contain;
      user-select: none;
      -webkit-user-drag: none;
    }
    .ripple-dot {
      position: absolute;
      width: 26px;
      height: 26px;
      border-radius: 999px;
      border: 2px solid #33b3ff;
      background: rgba(51, 179, 255, 0.25);
      transform: translate(-50%, -50%) scale(0.4);
      pointer-events: none;
      animation: tapPop 0.42s ease-out forwards;
      z-index: 20;
    }
    @keyframes tapPop {
      to { transform: translate(-50%, -50%) scale(2.0); opacity: 0; }
    }
    .virtual-cursor {
      position: absolute;
      width: 22px;
      height: 22px;
      transform: translate(-25%, -20%);
      pointer-events: none;
      z-index: 25;
      filter: drop-shadow(0 2px 4px rgba(0,0,0,0.65));
    }
    .drag-overlay-svg {
      position: absolute;
      inset: 0;
      width: 100%;
      height: 100%;
      pointer-events: none;
      z-index: 24;
    }

    /* UU-style Floating Orb */
    .floating-orb {
      position: fixed;
      right: 16px;
      bottom: calc(24px + env(safe-area-inset-bottom));
      width: 46px;
      height: 46px;
      border-radius: 999px;
      background: rgba(24, 28, 38, 0.78);
      backdrop-filter: blur(12px);
      -webkit-backdrop-filter: blur(12px);
      border: 1.5px solid rgba(255, 255, 255, 0.22);
      color: #ffffff;
      display: flex;
      align-items: center;
      justify-content: center;
      box-shadow: 0 6px 20px rgba(0,0,0,0.45);
      z-index: 50;
      cursor: pointer;
      touch-action: none;
      font-size: 13px;
      font-weight: 600;
    }
    .floating-orb:active { transform: scale(0.94); }
    .space-hand-pill {
      position: fixed;
      left: 16px;
      bottom: calc(26px + env(safe-area-inset-bottom));
      padding: 9px 14px;
      border-radius: 999px;
      background: rgba(24, 28, 38, 0.76);
      backdrop-filter: blur(12px);
      -webkit-backdrop-filter: blur(12px);
      border: 1.5px solid rgba(255, 255, 255, 0.22);
      color: #f3f5fa;
      font-size: 12px;
      font-weight: 600;
      z-index: 48;
      cursor: pointer;
      touch-action: none;
      user-select: none;
    }
    .space-hand-pill.active {
      background: #0a84ff;
      border-color: #33b3ff;
      color: #ffffff;
    }
    .drift-banner {
      position: fixed;
      top: calc(12px + env(safe-area-inset-top));
      left: 50%;
      transform: translateX(-50%);
      width: calc(100vw - 24px);
      max-width: 420px;
      background: rgba(24, 28, 38, 0.94);
      backdrop-filter: blur(14px);
      -webkit-backdrop-filter: blur(14px);
      border: 1px solid rgba(255, 255, 255, 0.18);
      border-radius: 14px;
      padding: 10px 12px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      color: #f3f5fa;
      font-size: 12px;
      z-index: 80;
      box-shadow: 0 8px 24px rgba(0,0,0,0.42);
    }

    /* Floating Glass Control Sheet */
    .orb-sheet-backdrop {
      position: fixed;
      inset: 0;
      background: rgba(0, 0, 0, 0.42);
      z-index: 55;
      display: flex;
      align-items: flex-end;
      justify-content: center;
      padding: 12px 12px calc(16px + env(safe-area-inset-bottom));
    }
    .orb-sheet {
      width: 100%;
      max-width: 440px;
      background: rgba(24, 28, 38, 0.94);
      backdrop-filter: blur(18px);
      -webkit-backdrop-filter: blur(18px);
      border: 1px solid rgba(255, 255, 255, 0.16);
      border-radius: 22px;
      padding: 14px;
      color: #f3f5fa;
      display: flex;
      flex-direction: column;
      gap: 12px;
      box-shadow: 0 14px 36px rgba(0,0,0,0.5);
    }
    .sheet-row {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
    }
    .sheet-btn {
      flex: 1;
      padding: 9px 10px;
      border-radius: 12px;
      border: 1px solid rgba(255, 255, 255, 0.14);
      background: rgba(255, 255, 255, 0.08);
      color: #f3f5fa;
      font-size: 13px;
      font-weight: 500;
      cursor: pointer;
      text-align: center;
      white-space: nowrap;
    }
    .sheet-btn.active {
      background: #0a84ff;
      border-color: #0a84ff;
      color: #ffffff;
    }
    .app-jump-strip {
      display: flex;
      gap: 6px;
      overflow-x: auto;
      scrollbar-width: none;
    }
    .app-jump-strip::-webkit-scrollbar { display: none; }
    .app-jump-pill {
      padding: 6px 12px;
      border-radius: 999px;
      font-size: 12px;
      border: 1px solid rgba(255, 255, 255, 0.15);
      background: rgba(255, 255, 255, 0.06);
      color: #d0d5e0;
      white-space: nowrap;
      cursor: pointer;
    }
    .app-jump-pill.active {
      background: #0a84ff;
      border-color: #0a84ff;
      color: #ffffff;
    }

    /* Collapsible Keyboard Drawer (only shown on demand) */
    .kbd-drawer {
      background: rgba(22, 26, 35, 0.96);
      backdrop-filter: blur(16px);
      -webkit-backdrop-filter: blur(16px);
      border-top: 1px solid rgba(255, 255, 255, 0.15);
      padding: 8px 10px calc(10px + env(safe-area-inset-bottom));
      display: flex;
      flex-direction: column;
      gap: 8px;
      z-index: 45;
      color: #f3f5fa;
    }
    .kbd-keys {
      display: flex;
      gap: 6px;
      overflow-x: auto;
      scrollbar-width: none;
    }
    .kbd-keys::-webkit-scrollbar { display: none; }
    .kbd-key {
      padding: 6px 10px;
      border-radius: 8px;
      background: rgba(255, 255, 255, 0.1);
      border: 1px solid rgba(255, 255, 255, 0.14);
      color: #f3f5fa;
      font-size: 12px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      white-space: nowrap;
      cursor: pointer;
    }
    .kbd-key.mod-on {
      background: #0a84ff;
      border-color: #33b3ff;
      color: #ffffff;
    }
    .kbd-input-row { display: flex; align-items: center; gap: 6px; }
    .kbd-input {
      flex: 1;
      min-width: 0;
      padding: 8px 11px;
      border-radius: 10px;
      border: 1px solid rgba(255, 255, 255, 0.18);
      background: rgba(0, 0, 0, 0.35);
      color: #ffffff;
      font-size: 14px;
      outline: none;
    }
    .kbd-act {
      padding: 8px 11px;
      border-radius: 10px;
      border: 1px solid rgba(255, 255, 255, 0.16);
      background: rgba(255, 255, 255, 0.12);
      color: #ffffff;
      font-size: 13px;
      font-weight: 500;
      cursor: pointer;
      white-space: nowrap;
    }
    .kbd-act.primary {
      background: #0a84ff;
      border-color: #0a84ff;
    }

    .toast {
      position: fixed;
      top: calc(16px + env(safe-area-inset-top));
      left: 50%;
      transform: translateX(-50%);
      background: rgba(20, 24, 36, 0.88);
      color: #ffffff;
      padding: 7px 14px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 500;
      z-index: 90;
      opacity: 0;
      pointer-events: none;
      transition: opacity 0.18s ease;
      max-width: 88vw;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .toast.show { opacity: 1; }

    .modal-mask {
      position: fixed;
      inset: 0;
      background: rgba(0, 0, 0, 0.62);
      display: none;
      align-items: center;
      justify-content: center;
      padding: 16px;
      z-index: 95;
    }
    .modal-mask.open { display: flex; }
    .modal-card {
      width: 100%;
      max-width: 360px;
      background: var(--surface);
      color: var(--ink);
      border: 1px solid var(--border);
      border-radius: 20px;
      padding: 16px;
      display: flex;
      flex-direction: column;
      gap: 12px;
    }
    .cmd-preview {
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 12px;
      background: var(--surface-alt);
      border: 1px solid var(--border);
      padding: 10px;
      border-radius: 10px;
      word-break: break-all;
    }
    .slider-confirm { width: 100%; height: 38px; accent-color: var(--error); }
    .hidden { display: none !important; }
  </style>
</head>
<body>
  <div id="rootEl" style="width:100%;height:100%;">
    <div style="display:flex;flex-direction:column;align-items:center;justify-content:center;height:100%;gap:10px;padding:24px;text-align:center;color:var(--ink);">
      <div style="width:28px;height:28px;border-radius:999px;border:3px solid var(--border);border-top-color:var(--accent);"></div>
      <div style="font-size:15px;font-weight:600;">正在连接 Tally 远程控制台…</div>
      <div style="font-size:12px;color:var(--muted);">若长时间停留此界面，请检查局域网或 Tailscale 网络连通性</div>
    </div>
  </div>
  <div class="toast" id="toastEl"></div>

  <div class="modal-mask" id="dangerModal">
    <div class="modal-card">
      <div style="display:flex;justify-content:space-between;align-items:center;">
        <strong style="color:var(--error);font-size:15px;">高危指令二次确认</strong>
        <span class="pill" id="dangerCountdown">15s</span>
      </div>
      <div class="cmd-preview" id="dangerCmdText"></div>
      <div style="font-size:12px;color:var(--muted);" id="dangerReasonText">请向右拖满滑块放行执行</div>
      <input type="range" min="0" max="100" value="0" class="slider-confirm" id="dangerSlider" />
      <div style="display:flex;justify-content:space-between;align-items:center;font-size:12px;color:var(--muted);">
        <span id="dangerSliderLabel">拖动至 100% 确认执行</span>
        <button type="button" class="btn" id="dangerCancelBtn">取消</button>
      </div>
    </div>
  </div>

  <script>
    (function () {
      const bootRoot = document.getElementById("rootEl");
      function renderFatalError(title, detail) {
        if (!bootRoot) return;
        const safe = (v) => String(v || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
        bootRoot.innerHTML =
          '<div style="display:flex;flex-direction:column;align-items:center;justify-content:center;height:100%;padding:24px;text-align:center;gap:12px;">' +
          '<div style="font-size:16px;font-weight:700;color:var(--error);">' + safe(title) + '</div>' +
          '<div style="font-size:12px;color:var(--muted);max-width:340px;word-break:break-word;">' + safe(detail) + '</div>' +
          '<button type="button" class="btn primary" onclick="location.reload()">重新加载</button>' +
          '</div>';
      }
      window.addEventListener("error", function (ev) {
        renderFatalError("控制台脚本加载异常", ev && ev.message ? ev.message : "未知脚本错误");
      });
      window.addEventListener("unhandledrejection", function (ev) {
        const msg = ev && ev.reason ? (ev.reason.message || String(ev.reason)) : "异步请求失败";
        renderFatalError("连接异常", msg);
      });
      const STORAGE_TOKEN_KEY = "dingpin_companion_token";
      const STORAGE_PRESET_KEY = "dingpin_gesture_presets_v1";
      const STORAGE_STAGE_KEY = "dingpin_stage_prefs_v1";

      let token = "";
      const queryParams = new URLSearchParams(location.search);
      let deepLinkPinId = queryParams.get("pin") || "";
      const pendingClaimCode = queryParams.get("claim") || "";

      if (location.hash && location.hash.includes("t=")) {
        const hashParams = new URLSearchParams(location.hash.slice(1));
        const hashToken = hashParams.get("t");
        if (hashToken) {
          token = hashToken;
          saveStoredToken(token);
          try { history.replaceState(null, "", location.pathname + location.search); } catch (_) {}
        }
      }
      if (!token) {
        token = loadStoredToken();
      }

      function saveStoredToken(t) {
        try { localStorage.setItem(STORAGE_TOKEN_KEY, t); } catch (_) {}
        try { sessionStorage.setItem(STORAGE_TOKEN_KEY, t); } catch (_) {}
      }

      function loadStoredToken() {
        try {
          return localStorage.getItem(STORAGE_TOKEN_KEY) || sessionStorage.getItem(STORAGE_TOKEN_KEY) || "";
        } catch (_) {
          return "";
        }
      }

      function readJSONMap(key) {
        try {
          const raw = localStorage.getItem(key);
          return raw ? JSON.parse(raw) : {};
        } catch (_) {
          return {};
        }
      }

      function writeJSONMap(key, map) {
        try { localStorage.setItem(key, JSON.stringify(map)); } catch (_) {}
      }

      const presetByBundle = readJSONMap(STORAGE_PRESET_KEY);
      const stagePrefByBundle = readJSONMap(STORAGE_STAGE_KEY);

      const state = {
        mode: "carousel", // "carousel" | "control"
        pins: [],
        allowControl: true,
        connected: true,
        authRequired: false,
        wsConnected: false,
        activeIndex: 0,
        activePinId: null,
        gesturePreset: "content", // "content" | "canvas" | "trackpad"
        canvasPinchMode: "local", // "local" | "hostZoom"
        spaceHandLocked: false,
        stageActive: false,
        stageMode: "off", // "off" | "portrait" | "landscape" | "inplace"
        stageSupported: true,
        stickyMods: { cmd: false, ctrl: false, opt: false, shift: false },
        driftInfo: null, // { appName, message }
        sheetOpen: false,
        keyboardOpen: false,
        zoom: 1.0,
        panX: 0,
        panY: 0,
        cursor: { nx: 0.5, ny: 0.5 },
        orbPos: null,
        frameHashes: {},
        frameURLs: {},
        pendingDanger: null,
        dangerTimer: null,
        dangerSec: 15
      };

      const rootEl = document.getElementById("rootEl");
      const toastEl = document.getElementById("toastEl");
      let toastTimer = null;
      let streamGeneration = 0;
      let ws = null;
      let wsRetryMs = 500;
      let wsRetryTimer = null;

      function showToast(msg) {
        if (!msg) return;
        toastEl.textContent = msg;
        toastEl.classList.add("show");
        if (toastTimer) clearTimeout(toastTimer);
        toastTimer = setTimeout(() => toastEl.classList.remove("show"), 1900);
      }

      function escapeHtml(str) {
        return String(str || "")
          .replace(/&/g, "&amp;")
          .replace(/</g, "&lt;")
          .replace(/>/g, "&gt;")
          .replace(/"/g, "&quot;");
      }

      async function claimTokenIfNeeded() {
        if (!pendingClaimCode) return;
        try {
          const res = await fetch("/api/claim", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ claim: pendingClaimCode, pinId: deepLinkPinId || null })
          });
          const data = await res.json();
          if (res.ok && data.ok && data.token) {
            token = data.token;
            saveStoredToken(token);
            if (data.pinId) deepLinkPinId = data.pinId;
            state.authRequired = false;
            showToast("直连验证成功");
          } else {
            showToast(data.message || "直连码已失效");
          }
        } catch (_) {
          showToast("直连兑换失败");
        } finally {
          const cleanUrl = deepLinkPinId ? `${location.pathname}?pin=${encodeURIComponent(deepLinkPinId)}` : location.pathname;
          try { history.replaceState(null, "", cleanUrl); } catch (_) {}
        }
      }

      async function apiFetch(path, options = {}) {
        const headers = Object.assign({ "X-DingPin-Token": token }, options.headers || {});
        if (options.body && !headers["Content-Type"]) {
          headers["Content-Type"] = "application/json";
        }
        const res = await fetch(path, Object.assign({}, options, { headers }));
        if (res.status === 401) {
          state.connected = false;
          state.authRequired = true;
          if (state.mode === "carousel") renderCarousel();
          throw new Error("请先用手机扫码 Mac 端二维码完成一次配对");
        }
        return res;
      }

      function preloadAndStoreBlob(pinId, blob) {
        return new Promise((resolve) => {
          const prev = state.frameURLs[pinId];
          const nextUrl = URL.createObjectURL(blob);
          const loader = new Image();
          loader.onload = () => {
            state.frameURLs[pinId] = nextUrl;
            if (prev) setTimeout(() => URL.revokeObjectURL(prev), 800);
            resolve(nextUrl);
          };
          loader.onerror = () => {
            URL.revokeObjectURL(nextUrl);
            resolve(null);
          };
          loader.src = nextUrl;
        });
      }

      async function fetchPinFrame(pinId, width, quality, force) {
        const since = force ? "" : (state.frameHashes[pinId] || "");
        const q = `/api/pins/${encodeURIComponent(pinId)}/frame?w=${width}&q=${quality}&since=${encodeURIComponent(since)}`;
        const res = await apiFetch(q);
        if (res.status === 204 || res.status === 404 || !res.ok) return null;
        const hash = res.headers.get("X-Frame-Hash") || "";
        const blob = await res.blob();
        if (hash) state.frameHashes[pinId] = hash;
        return await preloadAndStoreBlob(pinId, blob);
      }

      function applyPinFrameURL(pinId, url) {
        if (!url) return;
        if (state.mode === "control" && state.activePinId === pinId) {
          const img = document.getElementById("remoteImg");
          if (img) img.src = url;
        } else if (state.mode === "carousel") {
          const img = document.getElementById(`thumbImg-${pinId}`);
          const wait = document.getElementById(`thumbWait-${pinId}`);
          if (img) { img.src = url; img.classList.remove("hidden"); }
          if (wait) wait.classList.add("hidden");
        }
      }

      function wsSend(obj) {
        if (ws && ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify(obj));
          return true;
        }
        return false;
      }

      function subscribeActivePinOverWS(pinId) {
        if (!pinId) return;
        wsSend({
          type: "subscribe",
          pinId,
          maxWidth: state.mode === "control" ? 1120 : 560,
          quality: state.mode === "control" ? 0.72 : 0.56
        });
      }

      function connectWebSocket() {
        if (!token) return;
        if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;

        const proto = location.protocol === "https:" ? "wss:" : "ws:";
        const url = `${proto}//${location.host}/ws?token=${encodeURIComponent(token)}`;
        try {
          const socket = new WebSocket(url);
          socket.binaryType = "arraybuffer";
          ws = socket;

          socket.onopen = () => {
            state.wsConnected = true;
            state.connected = true;
            state.authRequired = false;
            wsRetryMs = 500;
            if (state.mode === "control" && state.activePinId) {
              subscribeActivePinOverWS(state.activePinId);
            }
          };

          socket.onmessage = async (event) => {
            if (event.data instanceof ArrayBuffer) {
              const buf = event.data;
              if (buf.byteLength <= 8) return;
              const headerLen = new DataView(buf).getUint32(0, false);
              if (headerLen <= 0 || 4 + headerLen >= buf.byteLength) return;
              const headerText = new TextDecoder().decode(new Uint8Array(buf, 4, headerLen));
              let header;
              try { header = JSON.parse(headerText); } catch (_) { return; }
              const blob = new Blob([buf.slice(4 + headerLen)], { type: "image/jpeg" });
              if (header.hash) state.frameHashes[header.pinId] = header.hash;
              const nextUrl = await preloadAndStoreBlob(header.pinId, blob);
              applyPinFrameURL(header.pinId, nextUrl);
              return;
            }

            if (typeof event.data === "string") {
              let msg;
              try { msg = JSON.parse(event.data); } catch (_) { return; }
              if (msg.type === "focusDrift") {
                state.driftInfo = {
                  appName: msg.driftedAppName || "其他应用",
                  message: msg.message || "已切离目标应用"
                };
                if (state.mode === "control") renderControl();
              } else if (msg.type === "stageStatus") {
                state.stageActive = !!msg.stageActive;
                state.stageMode = msg.stageMode || "off";
                if (typeof msg.stageSupported === "boolean") state.stageSupported = msg.stageSupported;
                if (msg.message) showToast(msg.message);
                if (state.mode === "control" && !state.keyboardOpen) renderControl();
              } else if (msg.type === "toast") {
                if (msg.message) showToast(msg.message);
              }
            }
          };

          socket.onclose = () => {
            state.wsConnected = false;
            if (ws === socket) ws = null;
            if (!state.authRequired && token) {
              if (wsRetryTimer) clearTimeout(wsRetryTimer);
              wsRetryTimer = setTimeout(connectWebSocket, wsRetryMs);
              wsRetryMs = Math.min(5000, Math.round(wsRetryMs * 1.6));
            }
          };
        } catch (_) {
          state.wsConnected = false;
        }
      }

      function currentPin() {
        if (!state.pins.length) return null;
        if (state.activePinId) {
          const found = state.pins.find((p) => p.id === state.activePinId);
          if (found) return found;
        }
        return state.pins[Math.min(state.activeIndex, state.pins.length - 1)] || null;
      }

      function defaultPresetForPin(pin) {
        if (!pin) return "content";
        const saved = presetByBundle[pin.bundleID];
        if (saved === "content" || saved === "canvas" || saved === "trackpad") return saved;
        if (pin.profile === "design" || pin.profile === "media") return "canvas";
        if (pin.isFullDesktop || pin.profile === "ide") return "trackpad";
        return "content";
      }

      function renderCarousel() {
        const topbar = `
          <header class="topbar">
            <div class="brand-row">
              <span class="dot ${state.connected && !state.authRequired ? "" : "err"}"></span>
              <span class="title">${state.authRequired ? "需要先用手机扫码配对一次" : (state.connected ? "Tally 远程" : "连接已断开")}</span>
            </div>
            <div style="display:flex;align-items:center;gap:8px;">
              <span class="pill">${state.pins.length} 个目标</span>
              <button type="button" class="btn" id="refreshPinsBtn">刷新</button>
            </div>
          </header>
        `;

        if (state.authRequired) {
          rootEl.innerHTML = `
            <div class="carousel-shell">
              ${topbar}
              <div class="empty-box">
                <div style="font-size:15px;font-weight:600;margin-bottom:8px;">需要首次扫码绑定本机</div>
                <div style="font-size:13px;color:var(--muted);line-height:1.55;">
                  通知里的链接未包含长期密钥（防群聊泄露）。请先用手机扫一次 Mac 上 Tally「手机遥控」二维码配对，之后即可直接点开提醒进入窗口。
                </div>
                <button type="button" class="btn primary" style="margin-top:14px;" id="emptyRetryBtn">我已扫码重试</button>
              </div>
            </div>
          `;
          const rb = document.getElementById("refreshPinsBtn");
          if (rb) rb.onclick = () => loadPins(true);
          const eb = document.getElementById("emptyRetryBtn");
          if (eb) eb.onclick = () => loadPins(true);
          return;
        }

        if (!state.pins.length) {
          rootEl.innerHTML = `
            <div class="carousel-shell">
              ${topbar}
              <div class="empty-box">
                <div style="font-size:15px;font-weight:600;margin-bottom:8px;">Mac 上暂无应用或屏幕监控</div>
                <div style="font-size:13px;color:var(--muted);line-height:1.5;">
                  在 Mac 菜单栏选择「桌面预览 → 窗口预览」，再选择窗口。之后就能在这里查看预览或进入全屏操作。
                </div>
                <button type="button" class="btn primary" style="margin-top:14px;" id="emptyRetryBtn">立即同步</button>
              </div>
            </div>
          `;
          const rb = document.getElementById("refreshPinsBtn");
          if (rb) rb.onclick = () => loadPins(true);
          const eb = document.getElementById("emptyRetryBtn");
          if (eb) eb.onclick = () => loadPins(true);
          return;
        }

        const cardsHtml = state.pins.map((p, idx) => {
          const url = state.frameURLs[p.id] || "";
          const badgeClass = p.isFullDesktop ? "badge-kind desktop" : "badge-kind";
          const badgeLabel = p.isFullDesktop ? "整屏电脑" : "单 App 围栏";
          return `
            <article class="pin-card ${idx === state.activeIndex ? "active" : ""}" data-enter-pin="${p.id}">
              <div class="card-head">
                <div class="card-meta">
                  <div class="card-app">${escapeHtml(p.appName)}</div>
                  <div class="card-sub">${escapeHtml(p.title || p.appName)}</div>
                </div>
                <span class="${badgeClass}">${badgeLabel}</span>
              </div>
              <div class="card-thumb">
                <img id="thumbImg-${p.id}" src="${url}" alt="${escapeHtml(p.appName)}" class="${url ? "" : "hidden"}" />
                <span id="thumbWait-${p.id}" style="font-size:12px;color:var(--muted);" class="${url ? "hidden" : ""}">正在获取画面…</span>
              </div>
              <div class="card-foot">
                <span>点击全屏远程操控</span>
                <span>${escapeHtml(p.stateLabel)}</span>
              </div>
            </article>
          `;
        }).join("");

        const dockHtml = state.pins.map((p, idx) => `
          <button type="button" class="dock-pill ${idx === state.activeIndex ? "active" : ""}" data-dock-idx="${idx}">
            ${escapeHtml(p.appName)}
          </button>
        `).join("");

        rootEl.innerHTML = `
          <div class="carousel-shell">
            ${topbar}
            <div class="carousel-wrap">
              <div class="carousel-track" id="carouselTrack">${cardsHtml}</div>
              <div class="dock-strip">${dockHtml}</div>
            </div>
          </div>
        `;

        const rb = document.getElementById("refreshPinsBtn");
        if (rb) rb.onclick = () => loadPins(true);

        const track = document.getElementById("carouselTrack");
        if (track) {
          track.addEventListener("scroll", () => {
            const cards = Array.from(track.querySelectorAll(".pin-card"));
            const center = track.scrollLeft + track.clientWidth * 0.5;
            let bestIdx = 0;
            let bestDist = Infinity;
            cards.forEach((c, i) => {
              const d = Math.abs(c.offsetLeft + c.offsetWidth * 0.5 - center);
              if (d < bestDist) { bestDist = d; bestIdx = i; }
            });
            if (bestIdx !== state.activeIndex) {
              state.activeIndex = bestIdx;
              document.querySelectorAll(".pin-card").forEach((c, i) => c.classList.toggle("active", i === bestIdx));
              document.querySelectorAll(".dock-pill").forEach((d, i) => d.classList.toggle("active", i === bestIdx));
            }
          }, { passive: true });
        }

        document.querySelectorAll("[data-dock-idx]").forEach((btn) => {
          btn.onclick = () => {
            const idx = Number(btn.dataset.dockIdx);
            state.activeIndex = idx;
            const targetCard = track ? track.children[idx] : null;
            if (targetCard) targetCard.scrollIntoView({ behavior: "smooth", inline: "center", block: "nearest" });
          };
        });

        document.querySelectorAll("[data-enter-pin]").forEach((el) => {
          el.onclick = () => enterRemotePin(el.dataset.enterPin);
        });
      }

      function enterRemotePin(pinId) {
        const target = state.pins.find((p) => p.id === pinId);
        state.activePinId = pinId;
        state.mode = "control";
        state.sheetOpen = false;
        state.driftInfo = null;
        state.spaceHandLocked = false;
        state.zoom = 1.0;
        state.panX = 0;
        state.panY = 0;
        state.gesturePreset = defaultPresetForPin(target);
        streamGeneration += 1;

        renderControl();
        connectWebSocket();
        subscribeActivePinOverWS(pinId);
        startControlHTTPFallbackLoop(pinId);

        if (target && !target.isFullDesktop && target.supportsReflow) {
          const prefStage = stagePrefByBundle[target.bundleID];
          if (prefStage === "portrait" || prefStage === "landscape") {
            setTimeout(() => requestStageMode(pinId, true, prefStage), 120);
          }
        }
      }

      function requestStageMode(pinId, enabled, orientation) {
        const sent = wsSend({
          type: "stageMode",
          pinId,
          stageEnabled: enabled,
          stageOrientation: orientation || "portrait",
          viewportWidth: window.innerWidth,
          viewportHeight: window.innerHeight,
          dpr: window.devicePixelRatio || 2
        });
        if (!sent) {
          apiFetch(`/api/pins/${encodeURIComponent(pinId)}/reflow`, {
            method: "POST",
            body: JSON.stringify({ enabled, targetWidth: 430, targetHeight: 820 })
          }).then((r) => r.json()).then((d) => {
            showToast(d.message);
            loadPins(false);
          }).catch(() => {});
        }
      }

      function renderControl() {
        const pin = currentPin();
        if (!pin) {
          state.mode = "carousel";
          renderCarousel();
          return;
        }
        const imgUrl = state.frameURLs[pin.id] || "";
        const cursorSVG = `
          <svg viewBox="0 0 24 24" class="virtual-cursor ${state.gesturePreset === "trackpad" ? "" : "hidden"}" id="virtualCursor" style="left:${(state.cursor.nx * 100).toFixed(2)}%;top:${(state.cursor.ny * 100).toFixed(2)}%;">
            <path d="M4 2 L4 19 L9 14.5 L13.2 21.5 L15.6 20.1 L11.4 13.1 L18 13 Z" fill="#ffffff" stroke="#0a84ff" stroke-width="1.6" stroke-linejoin="round" />
          </svg>
        `;

        const modButtons = [
          ["⌘", "cmd"], ["⌃", "ctrl"], ["⌥", "opt"], ["⇧", "shift"]
        ].map(([lbl, key]) => `<button type="button" class="kbd-key ${state.stickyMods[key] ? "mod-on" : ""}" data-mod="${key}">${lbl}</button>`).join("");

        const quickKeys = [
          ["Esc", 53], ["Tab", 48], ["⌫", 51], ["Space", 49], ["↵", 36],
          ["↑", 126], ["↓", 125], ["←", 123], ["→", 124]
        ].map(([lbl, code]) => `<button type="button" class="kbd-key" data-hwkey="${code}">${lbl}</button>`).join("");

        const chordKeys = [
          ["⌘A", "cmdA"], ["⌘C", "cmdC"], ["⌘V", "cmdV"], ["⌘Z", "cmdZ"], ["^C", "ctrlC"]
        ].map(([lbl, key]) => `<button type="button" class="kbd-key" data-skey="${key}">${lbl}</button>`).join("");

        const kbdDrawer = state.keyboardOpen ? `
          <div class="kbd-drawer" id="kbdDrawer">
            <div class="kbd-keys">
              ${modButtons}
              ${quickKeys}
              ${chordKeys}
            </div>
            <div class="kbd-input-row">
              <input type="text" class="kbd-input" id="kbdTextInput" placeholder="输入中/英文无损发送到 ${escapeHtml(pin.appName)}..." />
              <button type="button" class="kbd-act" id="kbdFillBtn">填入</button>
              <button type="button" class="kbd-act primary" id="kbdSendBtn">发送</button>
              <button type="button" class="kbd-act" id="kbdCloseBtn">收起</button>
            </div>
          </div>
        ` : "";

        const orbStyle = state.orbPos
          ? `left:${state.orbPos.left}px;top:${state.orbPos.top}px;right:auto;bottom:auto;`
          : "";

        const spaceHandHtml = (!state.keyboardOpen && !state.sheetOpen && state.gesturePreset === "canvas")
          ? `<button type="button" class="space-hand-pill ${state.spaceHandLocked ? "active" : ""}" id="spaceHandPill">Space 抓手</button>`
          : "";

        const driftHtml = state.driftInfo ? `
          <div class="drift-banner" id="driftBanner">
            <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">已切换至「${escapeHtml(state.driftInfo.appName)}」（围栏暂停）</span>
            <div style="display:flex;gap:6px;flex-shrink:0;">
              <button type="button" class="btn primary" style="padding:5px 10px;font-size:12px;" id="driftReturnBtn">退回原 App</button>
              <button type="button" class="btn" style="padding:5px 8px;font-size:12px;" id="driftDismissBtn">忽略</button>
            </div>
          </div>
        ` : "";

        const stageControlsHtml = pin.isFullDesktop ? `
          <div class="sheet-row">
            <span class="pill" style="background:rgba(245,158,11,0.18);border-color:rgba(245,158,11,0.35);color:#fbbf24;">整屏电脑模式 · 系统快捷键全放行</span>
            <span class="pill" style="background:rgba(255,255,255,0.08);color:#cfd6e4;">${state.wsConnected ? "WS 实时" : "HTTP 兜底"}</span>
          </div>
        ` : (pin.supportsReflow ? `
          <div class="sheet-row">
            <button type="button" class="sheet-btn ${(state.stageActive && state.stageMode === "portrait") ? "active" : ""}" data-stage="portrait">竖屏舞台</button>
            <button type="button" class="sheet-btn ${(state.stageActive && state.stageMode === "landscape") ? "active" : ""}" data-stage="landscape">横屏宽舞台</button>
            <button type="button" class="sheet-btn ${!state.stageActive ? "active" : ""}" data-stage="off">原位窗口</button>
          </div>
        ` : "");

        const sheetHtml = state.sheetOpen ? `
          <div class="orb-sheet-backdrop" id="orbSheetBackdrop">
            <div class="orb-sheet" id="orbSheet">
              <div class="sheet-row">
                <button type="button" class="btn" id="sheetBackBtn" style="background:rgba(255,255,255,0.1);border-color:rgba(255,255,255,0.16);color:#fff;">‹ 返回并还原</button>
                <span style="font-size:14px;font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(pin.appName)}</span>
                <button type="button" class="btn" id="sheetCloseBtn" style="background:rgba(255,255,255,0.1);border-color:rgba(255,255,255,0.16);color:#fff;">关闭</button>
              </div>

              ${state.pins.length > 1 ? `
                <div class="app-jump-strip">
                  ${state.pins.map((p) => `
                    <button type="button" class="app-jump-pill ${p.id === pin.id ? "active" : ""}" data-jump-pin="${p.id}">
                      ${escapeHtml(p.appName)}
                    </button>
                  `).join("")}
                </div>
              ` : ""}

              <div class="sheet-row">
                <button type="button" class="sheet-btn ${state.gesturePreset === "content" ? "active" : ""}" data-preset="content">浏览</button>
                <button type="button" class="sheet-btn ${state.gesturePreset === "canvas" ? "active" : ""}" data-preset="canvas">画布 / 拖拽</button>
                <button type="button" class="sheet-btn ${state.gesturePreset === "trackpad" ? "active" : ""}" data-preset="trackpad">精细指针</button>
              </div>

              ${stageControlsHtml}

              <div class="sheet-row">
                <button type="button" class="sheet-btn ${state.keyboardOpen ? "active" : ""}" id="sheetKbdBtn">键盘输入</button>
                ${state.gesturePreset === "canvas" ? `
                  <button type="button" class="sheet-btn ${state.canvasPinchMode === "hostZoom" ? "active" : ""}" id="sheetPinchModeBtn">
                    ${state.canvasPinchMode === "hostZoom" ? "捏合: 缩远端画布" : "捏合: 局部放大"}
                  </button>
                ` : ""}
                ${state.zoom > 1.05 ? `<button type="button" class="sheet-btn" id="sheetResetZoomBtn">重置 ${state.zoom.toFixed(1)}x</button>` : ""}
              </div>
            </div>
          </div>
        ` : "";

        rootEl.innerHTML = `
          <div class="remote-shell">
            ${driftHtml}
            <div class="remote-stage-wrap" id="remoteStageWrap">
              <div class="remote-transform" id="remoteTransform" style="transform: translate(${state.panX}px, ${state.panY}px) scale(${state.zoom});">
                <img class="remote-img" id="remoteImg" src="${imgUrl}" alt="${escapeHtml(pin.appName)}" draggable="false" />
                ${cursorSVG}
                <div id="rippleHost" style="position:absolute;inset:0;pointer-events:none;overflow:hidden;"></div>
              </div>
            </div>
            ${kbdDrawer}
            ${spaceHandHtml}
            ${(state.keyboardOpen || state.sheetOpen) ? "" : `<button type="button" class="floating-orb" id="floatingOrb" style="${orbStyle}" aria-label="遥控菜单">•••</button>`}
            ${sheetHtml}
          </div>
        `;

        bindControlInteractions(pin);
      }

      function setSpaceHand(pinId, hold) {
        state.spaceHandLocked = hold;
        wsSend({ type: "keyEvent", pinId, keyCode: 49, isDown: hold, modifiers: { cmd: false, ctrl: false, opt: false, shift: false } });
      }

      function bindControlInteractions(pin) {
        const orb = document.getElementById("floatingOrb");
        if (orb) {
          let orbDrag = false, orbMoved = false, oStartX = 0, oStartY = 0, oBaseL = 0, oBaseT = 0;
          orb.onpointerdown = (ev) => {
            ev.stopPropagation();
            orbDrag = true;
            orbMoved = false;
            const rect = orb.getBoundingClientRect();
            oStartX = ev.clientX;
            oStartY = ev.clientY;
            oBaseL = rect.left;
            oBaseT = rect.top;
            orb.setPointerCapture(ev.pointerId);
          };
          orb.onpointermove = (ev) => {
            if (!orbDrag) return;
            const dx = ev.clientX - oStartX;
            const dy = ev.clientY - oStartY;
            if (Math.hypot(dx, dy) > 8) orbMoved = true;
            if (orbMoved) {
              const nextL = Math.min(Math.max(8, oBaseL + dx), window.innerWidth - 54);
              const nextT = Math.min(Math.max(12, oBaseT + dy), window.innerHeight - 54);
              state.orbPos = { left: nextL, top: nextT };
              orb.style.left = `${nextL}px`;
              orb.style.top = `${nextT}px`;
              orb.style.right = "auto";
              orb.style.bottom = "auto";
            }
          };
          orb.onpointerup = (ev) => {
            ev.stopPropagation();
            orbDrag = false;
            if (!orbMoved) {
              state.sheetOpen = !state.sheetOpen;
              renderControl();
            }
          };
        }

        const spacePill = document.getElementById("spaceHandPill");
        if (spacePill) {
          spacePill.onclick = () => {
            setSpaceHand(pin.id, !state.spaceHandLocked);
            spacePill.classList.toggle("active", state.spaceHandLocked);
            showToast(state.spaceHandLocked ? "已锁定 Space 抓手：单指滑动即拖画布" : "已释放 Space 抓手");
          };
        }

        const driftReturnBtn = document.getElementById("driftReturnBtn");
        if (driftReturnBtn) {
          driftReturnBtn.onclick = () => {
            state.driftInfo = null;
            wsSend({ type: "returnToTargetApp", pinId: pin.id });
            renderControl();
          };
        }
        const driftDismissBtn = document.getElementById("driftDismissBtn");
        if (driftDismissBtn) {
          driftDismissBtn.onclick = () => {
            state.driftInfo = null;
            renderControl();
          };
        }

        const backdrop = document.getElementById("orbSheetBackdrop");
        if (backdrop) {
          backdrop.onclick = (ev) => {
            if (ev.target === backdrop) {
              state.sheetOpen = false;
              renderControl();
            }
          };
        }
        const closeBtn = document.getElementById("sheetCloseBtn");
        if (closeBtn) closeBtn.onclick = () => { state.sheetOpen = false; renderControl(); };

        const backBtn = document.getElementById("sheetBackBtn");
        if (backBtn) {
          backBtn.onclick = async () => {
            if (state.spaceHandLocked) setSpaceHand(pin.id, false);
            if (state.stageActive || pin.isReflowed) {
              requestStageMode(pin.id, false, "off");
            }
            state.mode = "carousel";
            state.activePinId = null;
            state.sheetOpen = false;
            state.keyboardOpen = false;
            state.stageActive = false;
            state.stageMode = "off";
            state.driftInfo = null;
            state.zoom = 1.0;
            state.panX = 0;
            state.panY = 0;
            streamGeneration += 1;
            wsSend({ type: "subscribe", pinId: "" });
            loadPins(true).then(() => startCarouselThumbLoop());
          };
        }

        document.querySelectorAll("[data-jump-pin]").forEach((btn) => {
          btn.onclick = () => enterRemotePin(btn.dataset.jumpPin);
        });

        document.querySelectorAll("[data-preset]").forEach((btn) => {
          btn.onclick = () => {
            const p = btn.dataset.preset;
            if (state.spaceHandLocked && p !== "canvas") setSpaceHand(pin.id, false);
            state.gesturePreset = p;
            presetByBundle[pin.bundleID] = p;
            writeJSONMap(STORAGE_PRESET_KEY, presetByBundle);
            state.sheetOpen = false;
            const hintMap = {
              content: "浏览档：单指点按 / 滑动滚屏 / 双指放大",
              canvas: "画布档：按下即拖滚动条与画布 / 双指平移",
              trackpad: "指针档：触控板滑移 / Hover 悬停 / 双指轻点右键"
            };
            showToast(hintMap[p]);
            renderControl();
          };
        });

        document.querySelectorAll("[data-stage]").forEach((btn) => {
          btn.onclick = () => {
            const targetMode = btn.dataset.stage;
            stagePrefByBundle[pin.bundleID] = targetMode;
            writeJSONMap(STORAGE_STAGE_KEY, stagePrefByBundle);
            state.sheetOpen = false;
            requestStageMode(pin.id, targetMode !== "off", targetMode);
            renderControl();
          };
        });

        const sheetKbd = document.getElementById("sheetKbdBtn");
        if (sheetKbd) {
          sheetKbd.onclick = () => {
            state.keyboardOpen = !state.keyboardOpen;
            state.sheetOpen = false;
            renderControl();
            setTimeout(() => {
              const inp = document.getElementById("kbdTextInput");
              if (inp && state.keyboardOpen) inp.focus();
            }, 60);
          };
        }

        const pinchBtn = document.getElementById("sheetPinchModeBtn");
        if (pinchBtn) {
          pinchBtn.onclick = () => {
            state.canvasPinchMode = state.canvasPinchMode === "hostZoom" ? "local" : "hostZoom";
            state.sheetOpen = false;
            showToast(state.canvasPinchMode === "hostZoom" ? "双指捏合已切为缩放远端画布" : "双指捏合已切为手机局部放大");
            renderControl();
          };
        }

        const resetZoomBtn = document.getElementById("sheetResetZoomBtn");
        if (resetZoomBtn) {
          resetZoomBtn.onclick = () => {
            state.zoom = 1.0;
            state.panX = 0;
            state.panY = 0;
            state.sheetOpen = false;
            renderControl();
          };
        }

        // Keyboard drawer + sticky modifiers
        document.querySelectorAll("[data-mod]").forEach((btn) => {
          btn.onclick = () => {
            const m = btn.dataset.mod;
            state.stickyMods[m] = !state.stickyMods[m];
            btn.classList.toggle("mod-on", state.stickyMods[m]);
          };
        });

        document.querySelectorAll("[data-hwkey]").forEach((btn) => {
          btn.onclick = () => {
            const code = Number(btn.dataset.hwkey);
            const mods = Object.assign({}, state.stickyMods);
            if (!wsSend({ type: "keyEvent", pinId: pin.id, keyCode: code, isDown: true, modifiers: mods }) ||
                !wsSend({ type: "keyEvent", pinId: pin.id, keyCode: code, isDown: false, modifiers: mods })) {
              const fallbackMap = { 53: "escape", 48: "tab", 51: "backspace", 49: "space", 36: "returnKey", 126: "up", 125: "down", 123: "left", 124: "right" };
              if (fallbackMap[code]) sendAction(pin.id, "specialKey", fallbackMap[code], true, null);
            }
            state.stickyMods = { cmd: false, ctrl: false, opt: false, shift: false };
            document.querySelectorAll("[data-mod]").forEach((b) => b.classList.remove("mod-on"));
          };
        });

        document.querySelectorAll("[data-skey]").forEach((btn) => {
          btn.onclick = () => sendAction(pin.id, "specialKey", btn.dataset.skey, true, null);
        });

        const kbdIn = document.getElementById("kbdTextInput");
        const kbdFill = document.getElementById("kbdFillBtn");
        const kbdSend = document.getElementById("kbdSendBtn");
        const kbdClose = document.getElementById("kbdCloseBtn");
        if (kbdClose) kbdClose.onclick = () => { state.keyboardOpen = false; renderControl(); };

        if (kbdIn && kbdFill && kbdSend) {
          const submit = async (pressReturn) => {
            const val = kbdIn.value;
            if (!val) return;
            kbdIn.value = "";
            const sent = wsSend({ type: "textCommit", pinId: pin.id, text: val, submitMode: pressReturn ? "return" : "none" });
            if (!sent) await sendAction(pin.id, "sendText", val, pressReturn, null);
          };
          kbdFill.onclick = () => submit(false);
          kbdSend.onclick = () => submit(true);
          kbdIn.onkeydown = (ev) => {
            if (ev.key === "Enter" && !ev.isComposing) {
              ev.preventDefault();
              submit(true);
            }
          };
        }

        // Main stage multi-touch 3-mode gesture engine
        const stage = document.getElementById("remoteStageWrap");
        const transformEl = document.getElementById("remoteTransform");
        const imgEl = document.getElementById("remoteImg");
        if (!stage || !imgEl || !transformEl) return;

        const activePointers = new Map();
        let gesture = null;
        let lastTapAt = 0;
        let lastTapX = 0;
        let lastTapY = 0;
        let pendingDragFrame = null;
        let queuedDrag = null;
        let pendingScrollFrame = null;
        let queuedScroll = { dx: 0, dy: 0, nx: 0.5, ny: 0.5, zoom: false };

        function computeNorm(clientX, clientY) {
          const rect = imgEl.getBoundingClientRect();
          if (rect.width <= 1 || rect.height <= 1) return { nx: 0.5, ny: 0.5 };
          return {
            nx: Math.min(1, Math.max(0, (clientX - rect.left) / rect.width)),
            ny: Math.min(1, Math.max(0, (clientY - rect.top) / rect.height))
          };
        }

        function updateTransformCSS() {
          transformEl.style.transform = `translate(${state.panX}px, ${state.panY}px) scale(${state.zoom})`;
        }

        function flushQueuedDrag() {
          pendingDragFrame = null;
          if (!queuedDrag) return;
          const d = queuedDrag;
          queuedDrag = null;
          if (state.gesturePreset === "trackpad") {
            if (d.dragging) {
              wsSend({ type: "pointerDrag", pinId: pin.id, nx: state.cursor.nx, ny: state.cursor.ny, relative: false, button: "left", modifiers: state.stickyMods });
            } else {
              wsSend({ type: "pointerMove", pinId: pin.id, nx: state.cursor.nx, ny: state.cursor.ny, relative: false });
            }
          } else {
            if (!wsSend({ type: "pointerDrag", pinId: pin.id, nx: d.nx, ny: d.ny, relative: false, button: "left", modifiers: state.stickyMods })) {
              d.fallback && d.fallback();
            }
          }
        }

        function scheduleScrollFlush(nx, ny, dx, dy, isPinchZoom) {
          queuedScroll.nx = nx;
          queuedScroll.ny = ny;
          queuedScroll.dx += dx;
          queuedScroll.dy += dy;
          queuedScroll.zoom = !!isPinchZoom;
          if (pendingScrollFrame) return;
          pendingScrollFrame = requestAnimationFrame(() => {
            pendingScrollFrame = null;
            const s = queuedScroll;
            queuedScroll = { dx: 0, dy: 0, nx: s.nx, ny: s.ny, zoom: false };
            const rDx = Math.round(s.dx);
            const rDy = Math.round(s.dy);
            if (rDx === 0 && rDy === 0) return;
            if (!wsSend({ type: "scroll", pinId: pin.id, nx: s.nx, ny: s.ny, deltaX: rDx, deltaY: rDy, isPinchZoom: s.zoom })) {
              apiFetch(`/api/pins/${encodeURIComponent(pin.id)}/scroll`, {
                method: "POST",
                body: JSON.stringify({ nx: s.nx, ny: s.ny, deltaX: rDx, deltaY: rDy })
              }).then(() => scheduleBurstFrames(pin.id)).catch(() => {});
            }
          });
        }

        stage.onpointerdown = (ev) => {
          activePointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
          stage.setPointerCapture(ev.pointerId);

          if (activePointers.size === 2) {
            if (gesture && gesture.longTimer) clearTimeout(gesture.longTimer);
            if (gesture && gesture.type === "canvasDrag" && gesture.downSent) {
              wsSend({ type: "pointerUp", pinId: pin.id, nx: gesture.lastNx, ny: gesture.lastNy, button: "left", modifiers: state.stickyMods });
            }
            const pts = Array.from(activePointers.values());
            const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
            const midX = (pts[0].x + pts[1].x) * 0.5;
            const midY = (pts[0].y + pts[1].y) * 0.5;
            gesture = {
              type: "twoFinger",
              startAt: Date.now(),
              startDist: Math.max(10, dist),
              lastDist: Math.max(10, dist),
              startZoom: state.zoom,
              lastMidX: midX,
              lastMidY: midY,
              moved: false
            };
            return;
          }

          if (activePointers.size === 1) {
            const norm = computeNorm(ev.clientX, ev.clientY);
            const now = Date.now();

            // CANVAS PRESET: immediate real-time pointerDown -> drag -> pointerUp
            if (state.gesturePreset === "canvas") {
              wsSend({ type: "pointerDown", pinId: pin.id, nx: norm.nx, ny: norm.ny, button: "left", clickCount: 1, modifiers: state.stickyMods });
              gesture = {
                type: "canvasDrag",
                startX: ev.clientX,
                startY: ev.clientY,
                startNx: norm.nx,
                startNy: norm.ny,
                lastNx: norm.nx,
                lastNy: norm.ny,
                moved: false,
                downSent: true,
                longFired: false,
                longTimer: setTimeout(() => {
                  if (gesture && !gesture.moved && activePointers.size === 1) {
                    gesture.longFired = true;
                    wsSend({ type: "pointerUp", pinId: pin.id, nx: norm.nx, ny: norm.ny, button: "left", modifiers: state.stickyMods });
                    sendClick(pin.id, norm.nx, norm.ny, 1, true);
                  }
                }, 460)
              };
              return;
            }

            // TRACKPAD OR CONTENT PRESET
            const isDoubleHoldStart = state.gesturePreset === "trackpad" && (now - lastTapAt) < 280 && Math.hypot(ev.clientX - lastTapX, ev.clientY - lastTapY) < 30;
            const g = {
              type: "oneFinger",
              startX: ev.clientX,
              startY: ev.clientY,
              lastX: ev.clientX,
              lastY: ev.clientY,
              startNx: norm.nx,
              startNy: norm.ny,
              moved: false,
              longFired: false,
              trackpadDragStarted: isDoubleHoldStart,
              longTimer: null
            };
            if (isDoubleHoldStart) {
              wsSend({ type: "pointerDown", pinId: pin.id, nx: state.cursor.nx, ny: state.cursor.ny, button: "left", clickCount: 1, modifiers: state.stickyMods });
            } else {
              g.longTimer = setTimeout(() => {
                if (!g.moved && activePointers.size === 1) {
                  g.longFired = true;
                  const pt = state.gesturePreset === "trackpad" ? state.cursor : { nx: g.startNx, ny: g.startNy };
                  sendClick(pin.id, pt.nx, pt.ny, 1, true);
                }
              }, 430);
            }
            gesture = g;
          }
        };

        stage.onpointermove = (ev) => {
          if (!activePointers.has(ev.pointerId)) return;
          activePointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });

          if (gesture && gesture.type === "twoFinger" && activePointers.size === 2) {
            const pts = Array.from(activePointers.values());
            const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
            const midX = (pts[0].x + pts[1].x) * 0.5;
            const midY = (pts[0].y + pts[1].y) * 0.5;
            const dx = midX - gesture.lastMidX;
            const dy = midY - gesture.lastMidY;
            const dDist = dist - gesture.lastDist;
            gesture.lastMidX = midX;
            gesture.lastMidY = midY;
            gesture.lastDist = dist;
            if (Math.abs(dx) + Math.abs(dy) > 3 || Math.abs(dist - gesture.startDist) > 12) gesture.moved = true;

            const scaleDelta = Math.abs(dist - gesture.startDist);
            const focusPt = state.gesturePreset === "trackpad" ? state.cursor : computeNorm(midX, midY);

            if (state.gesturePreset === "canvas" && state.canvasPinchMode === "hostZoom" && scaleDelta > 16) {
              scheduleScrollFlush(focusPt.nx, focusPt.ny, 0, dDist * 1.8, true);
              return;
            }

            if (scaleDelta < 26) {
              scheduleScrollFlush(focusPt.nx, focusPt.ny, dx * 1.5, dy * 1.5, false);
            } else {
              const nextZoom = Math.min(3.5, Math.max(1.0, gesture.startZoom * (dist / gesture.startDist)));
              state.zoom = nextZoom;
              if (nextZoom <= 1.03) {
                state.zoom = 1.0;
                state.panX = 0;
                state.panY = 0;
              } else {
                const maxPanX = window.innerWidth * (state.zoom - 1) * 0.5;
                const maxPanY = window.innerHeight * (state.zoom - 1) * 0.5;
                state.panX = Math.min(maxPanX, Math.max(-maxPanX, state.panX + dx));
                state.panY = Math.min(maxPanY, Math.max(-maxPanY, state.panY + dy));
              }
              updateTransformCSS();
            }
            return;
          }

          if (gesture && gesture.type === "canvasDrag" && activePointers.size === 1) {
            if (Math.hypot(ev.clientX - gesture.startX, ev.clientY - gesture.startY) > 5) {
              gesture.moved = true;
              if (gesture.longTimer) { clearTimeout(gesture.longTimer); gesture.longTimer = null; }
            }
            const cur = computeNorm(ev.clientX, ev.clientY);
            gesture.lastNx = cur.nx;
            gesture.lastNy = cur.ny;
            if (!gesture.longFired) {
              queuedDrag = { nx: cur.nx, ny: cur.ny, dragging: true };
              if (!pendingDragFrame) pendingDragFrame = requestAnimationFrame(flushQueuedDrag);
            }
            return;
          }

          if (gesture && gesture.type === "oneFinger" && activePointers.size === 1) {
            if (Math.hypot(ev.clientX - gesture.startX, ev.clientY - gesture.startY) > 7) {
              gesture.moved = true;
              if (gesture.longTimer) { clearTimeout(gesture.longTimer); gesture.longTimer = null; }
            }
            const dx = ev.clientX - gesture.lastX;
            const dy = ev.clientY - gesture.lastY;
            gesture.lastX = ev.clientX;
            gesture.lastY = ev.clientY;

            if (state.gesturePreset === "trackpad" && gesture.moved) {
              const rect = imgEl.getBoundingClientRect();
              if (rect.width > 1 && rect.height > 1) {
                const gain = Math.hypot(dx, dy) > 10 ? 1.65 : 1.15;
                state.cursor.nx = Math.min(1, Math.max(0, state.cursor.nx + (dx * gain) / rect.width));
                state.cursor.ny = Math.min(1, Math.max(0, state.cursor.ny + (dy * gain) / rect.height));
                const vc = document.getElementById("virtualCursor");
                if (vc) {
                  vc.style.left = `${(state.cursor.nx * 100).toFixed(2)}%`;
                  vc.style.top = `${(state.cursor.ny * 100).toFixed(2)}%`;
                }
                queuedDrag = { nx: state.cursor.nx, ny: state.cursor.ny, dragging: !!gesture.trackpadDragStarted };
                if (!pendingDragFrame) pendingDragFrame = requestAnimationFrame(flushQueuedDrag);
              }
            } else if (state.gesturePreset === "content" && gesture.moved) {
              scheduleScrollFlush(gesture.startNx, gesture.startNy, dx * 1.6, dy * 1.6, false);
            }
          }
        };

        const finishPointer = (ev) => {
          activePointers.delete(ev.pointerId);
          if (!gesture) return;
          if (gesture.longTimer) { clearTimeout(gesture.longTimer); gesture.longTimer = null; }

          if (gesture.type === "twoFinger" && activePointers.size === 0) {
            if (!gesture.moved && (Date.now() - gesture.startAt) < 260 && state.gesturePreset === "trackpad") {
              sendClick(pin.id, state.cursor.nx, state.cursor.ny, 1, true);
            }
            gesture = null;
            return;
          }

          if (gesture.type === "canvasDrag") {
            const cur = computeNorm(ev.clientX, ev.clientY);
            if (!gesture.longFired) {
              if (!wsSend({ type: "pointerUp", pinId: pin.id, nx: cur.nx, ny: cur.ny, button: "left", modifiers: state.stickyMods })) {
                if (gesture.moved) sendDrag(pin.id, gesture.startNx, gesture.startNy, cur.nx, cur.ny);
                else sendClick(pin.id, cur.nx, cur.ny, 1, false);
              } else if (!gesture.moved) {
                spawnTapRipple(cur.nx, cur.ny);
              }
            }
            if (activePointers.size === 0) gesture = null;
            return;
          }

          if (gesture.type === "oneFinger") {
            if (gesture.longFired) { gesture = null; return; }
            if (gesture.trackpadDragStarted) {
              wsSend({ type: "pointerUp", pinId: pin.id, nx: state.cursor.nx, ny: state.cursor.ny, button: "left", modifiers: state.stickyMods });
            } else if (!gesture.moved) {
              const now = Date.now();
              const isDouble = (now - lastTapAt) < 280 && Math.hypot(ev.clientX - lastTapX, ev.clientY - lastTapY) < 28;
              lastTapAt = now;
              lastTapX = ev.clientX;
              lastTapY = ev.clientY;
              const pt = state.gesturePreset === "trackpad" ? state.cursor : computeNorm(ev.clientX, ev.clientY);
              sendClick(pin.id, pt.nx, pt.ny, isDouble ? 2 : 1, false);
            }
          }

          if (activePointers.size === 0) gesture = null;
        };

        stage.onpointerup = finishPointer;
        stage.onpointercancel = finishPointer;
      }

      // Optional hardware Bluetooth keyboard passthrough when controlling in non-text-input context
      const HW_CODE_TO_MAC = {
        Escape: 53, Tab: 48, Backspace: 51, Enter: 36, Space: 49,
        ArrowUp: 126, ArrowDown: 125, ArrowLeft: 123, ArrowRight: 124,
        KeyA: 0, KeyB: 11, KeyC: 8, KeyD: 2, KeyE: 14, KeyF: 3, KeyG: 5, KeyH: 4, KeyI: 34, KeyJ: 38,
        KeyK: 40, KeyL: 37, KeyM: 46, KeyN: 45, KeyO: 31, KeyP: 35, KeyQ: 12, KeyR: 15, KeyS: 1,
        KeyT: 17, KeyU: 32, KeyV: 9, KeyW: 13, KeyX: 7, KeyY: 16, KeyZ: 6
      };
      window.addEventListener("keydown", (ev) => {
        if (state.mode !== "control" || !state.activePinId) return;
        if (document.activeElement && document.activeElement.id === "kbdTextInput") return;
        const macCode = HW_CODE_TO_MAC[ev.code];
        if (macCode === undefined) return;
        ev.preventDefault();
        wsSend({
          type: "keyEvent",
          pinId: state.activePinId,
          keyCode: macCode,
          isDown: true,
          modifiers: { cmd: ev.metaKey, ctrl: ev.ctrlKey, opt: ev.altKey, shift: ev.shiftKey }
        });
      });
      window.addEventListener("keyup", (ev) => {
        if (state.mode !== "control" || !state.activePinId) return;
        if (document.activeElement && document.activeElement.id === "kbdTextInput") return;
        const macCode = HW_CODE_TO_MAC[ev.code];
        if (macCode === undefined) return;
        ev.preventDefault();
        wsSend({
          type: "keyEvent",
          pinId: state.activePinId,
          keyCode: macCode,
          isDown: false,
          modifiers: { cmd: ev.metaKey, ctrl: ev.ctrlKey, opt: ev.altKey, shift: ev.shiftKey }
        });
      });

      function spawnTapRipple(nx, ny) {
        const host = document.getElementById("rippleHost");
        if (!host) return;
        const dot = document.createElement("div");
        dot.className = "ripple-dot";
        dot.style.left = `${(nx * 100).toFixed(2)}%`;
        dot.style.top = `${(ny * 100).toFixed(2)}%`;
        host.appendChild(dot);
        setTimeout(() => dot.remove(), 450);
      }

      async function sendClick(pinId, nx, ny, clickCount, rightClick) {
        spawnTapRipple(nx, ny);
        if (ws && ws.readyState === WebSocket.OPEN) {
          const btn = rightClick ? "right" : "left";
          wsSend({ type: "pointerDown", pinId, nx, ny, button: btn, clickCount, modifiers: state.stickyMods });
          setTimeout(() => wsSend({ type: "pointerUp", pinId, nx, ny, button: btn, modifiers: state.stickyMods }), 16);
          return;
        }
        try {
          const res = await apiFetch(`/api/pins/${encodeURIComponent(pinId)}/click`, {
            method: "POST",
            body: JSON.stringify({ nx, ny, clickCount, rightClick })
          });
          const data = await res.json();
          if (!data.ok) showToast(data.message);
          else scheduleBurstFrames(pinId);
        } catch (err) {
          showToast(err.message || "点击失败");
        }
      }

      async function sendDrag(pinId, fromNx, fromNy, toNx, toNy) {
        try {
          const res = await apiFetch(`/api/pins/${encodeURIComponent(pinId)}/drag`, {
            method: "POST",
            body: JSON.stringify({ fromNx, fromNy, toNx, toNy })
          });
          const data = await res.json();
          if (!data.ok) showToast(data.message);
          else scheduleBurstFrames(pinId);
        } catch (err) {
          showToast(err.message || "拖拽失败");
        }
      }

      async function sendAction(pinId, kind, payload, pressReturn, challengeId) {
        try {
          const res = await apiFetch(`/api/pins/${encodeURIComponent(pinId)}/action`, {
            method: "POST",
            body: JSON.stringify({ kind, payload, pressReturn, challengeId })
          });
          const data = await res.json();
          if (data.blockedHighRisk && data.challengeId) {
            openDangerModal(pinId, kind, payload, pressReturn, data.challengeId, data.message);
            return;
          }
          if (!data.ok) showToast(data.message);
          scheduleBurstFrames(pinId);
        } catch (err) {
          showToast(err.message || "发送失败");
        }
      }

      function openDangerModal(pinId, kind, payload, pressReturn, challengeId, reason) {
        state.pendingDanger = { pinId, kind, payload, pressReturn, challengeId };
        state.dangerSec = 15;
        document.getElementById("dangerCmdText").textContent = payload;
        document.getElementById("dangerReasonText").textContent = reason || "高危操作，请向右拖满滑块放行";
        const slider = document.getElementById("dangerSlider");
        slider.value = "0";
        document.getElementById("dangerSliderLabel").textContent = "拖动至 100% 确认执行";
        document.getElementById("dangerCountdown").textContent = "15s";
        document.getElementById("dangerModal").classList.add("open");

        if (state.dangerTimer) clearInterval(state.dangerTimer);
        state.dangerTimer = setInterval(() => {
          state.dangerSec -= 1;
          if (state.dangerSec <= 0) {
            closeDangerModal();
            showToast("确认超时，已取消");
            return;
          }
          document.getElementById("dangerCountdown").textContent = `${state.dangerSec}s`;
        }, 1000);
      }

      function closeDangerModal() {
        if (state.dangerTimer) { clearInterval(state.dangerTimer); state.dangerTimer = null; }
        state.pendingDanger = null;
        document.getElementById("dangerModal").classList.remove("open");
      }

      document.getElementById("dangerCancelBtn").onclick = closeDangerModal;
      document.getElementById("dangerSlider").oninput = async (ev) => {
        const val = Number(ev.target.value);
        document.getElementById("dangerSliderLabel").textContent = `已拖动 ${val}%`;
        if (val >= 95 && state.pendingDanger) {
          const d = state.pendingDanger;
          closeDangerModal();
          await sendAction(d.pinId, d.kind, d.payload, d.pressReturn, d.challengeId);
        }
      };

      function scheduleBurstFrames(pinId) {
        setTimeout(() => forceBurstFrames(pinId), 55);
        setTimeout(() => forceBurstFrames(pinId), 175);
      }

      async function forceBurstFrames(pinId) {
        try {
          const url = await fetchPinFrame(pinId, state.mode === "control" ? 1040 : 560, state.mode === "control" ? 68 : 55, true);
          applyPinFrameURL(pinId, url);
        } catch (_) {}
      }

      async function startCarouselThumbLoop() {
        const gen = ++streamGeneration;
        while (state.mode === "carousel" && gen === streamGeneration) {
          if (!state.authRequired && token) {
            const pins = state.pins.slice();
            for (const p of pins) {
              if (state.mode !== "carousel" || gen !== streamGeneration) break;
              try {
                const url = await fetchPinFrame(p.id, 560, 55, false);
                applyPinFrameURL(p.id, url);
              } catch (_) {}
            }
          }
          await new Promise((r) => setTimeout(r, 900));
        }
      }

      async function startControlHTTPFallbackLoop(pinId) {
        const gen = ++streamGeneration;
        let first = true;
        while (state.mode === "control" && state.activePinId === pinId && gen === streamGeneration) {
          if (!state.wsConnected) {
            try {
              const url = await fetchPinFrame(pinId, 1040, 68, first);
              first = false;
              applyPinFrameURL(pinId, url);
            } catch (_) {}
          } else {
            first = false;
          }
          await new Promise((r) => setTimeout(r, state.wsConnected ? 300 : 55));
        }
      }

      async function loadPins(rerender) {
        try {
          const res = await apiFetch("/api/pins");
          const data = await res.json();
          state.connected = true;
          state.authRequired = false;
          state.allowControl = data.allowControl;
          const oldSig = state.pins.map((p) => `${p.id}:${p.isReflowed}:${p.isFullDesktop}`).join(",");
          state.pins = data.pins || [];
          const newSig = state.pins.map((p) => `${p.id}:${p.isReflowed}:${p.isFullDesktop}`).join(",");
          connectWebSocket();

          if (deepLinkPinId && state.pins.length) {
            const matched = state.pins.find((p) => p.id.toLowerCase() === deepLinkPinId.toLowerCase());
            deepLinkPinId = "";
            if (matched) {
              enterRemotePin(matched.id);
              return;
            }
          }

          if (rerender || oldSig !== newSig) {
            if (state.mode === "carousel") {
              renderCarousel();
            } else if (!state.keyboardOpen && !state.sheetOpen) {
              renderControl();
            }
          }
        } catch (err) {
          if (rerender) showToast(err.message || "加载失败");
        }
      }

      claimTokenIfNeeded().then(() => loadPins(true)).then(() => {
        if (state.mode === "carousel") startCarouselThumbLoop();
      });
      setInterval(() => loadPins(false), 2600);
    })();
  </script>
</body>
</html>
"""#
}
