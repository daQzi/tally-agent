import { WindowVideoDecoder } from "../media.js";
import test from "node:test";
import assert from "node:assert/strict";
import {
  CODE_TO_MAC_KEYCODE,
  IME_SENTINEL,
  mapKeyCode,
  createImeInputController,
  moveImeProxyToPoint,
  isSelectNavigationKey,
  createRemoteKeyboardController,
} from "../keymap.js";

function createFakeTextarea() {
  const listeners = new Map();
  return {
    value: "",
    selectionStart: 0,
    selectionEnd: 0,
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type).add(fn);
    },
    removeEventListener(type, fn) {
      listeners.get(type)?.delete(fn);
    },
    setSelectionRange(start, end) {
      this.selectionStart = start;
      this.selectionEnd = end;
    },
    dispatch(type, event = {}) {
      let prevented = false;
      const ev = {
        ...event,
        preventDefault() {
          prevented = true;
        },
      };
      for (const fn of listeners.get(type) || []) {
        fn(ev);
      }
      return { prevented };
    },
  };
}

function setupController({ active = true } = {}) {
  const el = createFakeTextarea();
  const events = [];
  let nowMs = 1000;
  const ctrl = createImeInputController(el, {
    isActive: () => active,
    onTextCommit: (text) => events.push({ type: "text_commit", text }),
    onKeyTap: (keyCode) => events.push({ type: "key_tap", keyCode }),
    now: () => nowMs,
  });
  return {
    el,
    events,
    ctrl,
    advance(ms) {
      nowMs += ms;
    },
  };
}

test("issue #35: non-composed ASCII input outside composition emits text_commit", () => {
  const { el, events } = setupController();
  el.value = "a";
  el.dispatch("input", { inputType: "insertText", data: "a" });
  assert.deepEqual(events, [{ type: "text_commit", text: "a" }]);
  assert.equal(el.value, IME_SENTINEL);
});

test("Android Chrome: typing 'hello 123' via non-composed input events preserves all characters", () => {
  const { el, events, advance } = setupController();
  el.dispatch("focus");
  assert.equal(el.value, IME_SENTINEL);

  for (const ch of "hello 123") {
    el.value = `${IME_SENTINEL}${ch}`;
    el.dispatch("input", { inputType: "insertText", data: ch });
    advance(15);
  }
  assert.equal(
    events.filter((e) => e.type === "text_commit").map((e) => e.text).join(""),
    "hello 123"
  );
});

test("Android Chrome / iOS Safari: composed CJK text commits once even with trailing input event", () => {
  const { el, events, ctrl, advance } = setupController();
  el.dispatch("focus");
  el.dispatch("compositionstart");
  assert.equal(ctrl.isComposing, true);

  el.value = `${IME_SENTINEL}ni`;
  el.dispatch("input", { inputType: "insertCompositionText", isComposing: true, data: "ni" });
  assert.equal(events.length, 0);

  el.value = `${IME_SENTINEL}你好`;
  el.dispatch("compositionend", { data: "你好" });
  assert.equal(ctrl.isComposing, false);
  // Trailing duplicate input event fired by Safari / Android WebView right after compositionend
  advance(5);
  el.value = `${IME_SENTINEL}你好`;
  el.dispatch("input", { inputType: "insertText", isComposing: false, data: "你好" });

  assert.deepEqual(events, [{ type: "text_commit", text: "你好" }]);
});

test("Android Chrome: Backspace via beforeinput + input sends single Backspace key_tap", () => {
  const { el, events, advance } = setupController();
  el.dispatch("focus");

  const bi = el.dispatch("beforeinput", { inputType: "deleteContentBackward" });
  assert.equal(bi.prevented, true);
  // Even if mobile browser ignores preventDefault and fires input too
  advance(2);
  el.value = "";
  el.dispatch("input", { inputType: "deleteContentBackward" });

  assert.deepEqual(events, [{ type: "key_tap", keyCode: CODE_TO_MAC_KEYCODE.Backspace }]);
  assert.equal(el.value, IME_SENTINEL);
});

test("Android Chrome fallback: deleting sentinel with plain input event sends Backspace", () => {
  const { el, events } = setupController();
  el.dispatch("focus");
  el.value = "";
  el.dispatch("input", {});
  assert.deepEqual(events, [{ type: "key_tap", keyCode: CODE_TO_MAC_KEYCODE.Backspace }]);
  assert.equal(el.value, IME_SENTINEL);
});

test("Android Chrome: Enter via beforeinput insertLineBreak or input newline sends single Enter", () => {
  const { el, events, advance } = setupController();
  el.dispatch("focus");

  const bi = el.dispatch("beforeinput", { inputType: "insertLineBreak" });
  assert.equal(bi.prevented, true);
  advance(2);
  el.value = `${IME_SENTINEL}\n`;
  el.dispatch("input", { inputType: "insertLineBreak" });

  assert.deepEqual(events, [{ type: "key_tap", keyCode: CODE_TO_MAC_KEYCODE.Enter }]);

  advance(150);
  el.value = `${IME_SENTINEL}\n`;
  el.dispatch("input", {});
  assert.deepEqual(events, [
    { type: "key_tap", keyCode: CODE_TO_MAC_KEYCODE.Enter },
    { type: "key_tap", keyCode: CODE_TO_MAC_KEYCODE.Enter },
  ]);
});

test("iOS Safari: keydown with empty code maps Backspace/Enter and deduplicates subsequent beforeinput", () => {
  assert.equal(mapKeyCode({ code: "", key: "Backspace" }), CODE_TO_MAC_KEYCODE.Backspace);
  assert.equal(mapKeyCode({ code: "", key: "Enter" }), CODE_TO_MAC_KEYCODE.Enter);
  assert.equal(mapKeyCode({ code: "", key: "a" }), null);

  const { el, events, ctrl, advance } = setupController();
  el.dispatch("focus");

  ctrl.noteKeydownHandled(CODE_TO_MAC_KEYCODE.Backspace, "Backspace");
  advance(5);
  el.dispatch("beforeinput", { inputType: "deleteContentBackward" });
  el.value = "";
  el.dispatch("input", { inputType: "deleteContentBackward" });

  assert.deepEqual(events, []);
});

test("Desktop physical keyboard: keydown-handled printable key is not duplicated by input", () => {
  const { el, events, ctrl, advance } = setupController();
  el.dispatch("focus");

  ctrl.noteKeydownHandled(CODE_TO_MAC_KEYCODE.KeyA, "a");
  advance(5);
  el.value = `${IME_SENTINEL}a`;
  el.dispatch("input", { inputType: "insertText", data: "a" });

  assert.deepEqual(events, []);
});

test("stuck isComposing self-heals on blur or fresh canvas click focus when compositionend is missed", () => {
  const { el, events, ctrl } = setupController();
  el.dispatch("focus");
  el.dispatch("compositionstart");
  assert.equal(ctrl.isComposing, true);

  // Simulate browser / third-party IME losing focus (Alt+Tab / toolbar click) without firing compositionend
  el.dispatch("blur");
  assert.equal(ctrl.isComposing, false);

  el.value = `${IME_SENTINEL}x`;
  el.dispatch("input", { inputType: "insertText", isComposing: false, data: "x" });
  assert.deepEqual(events, [{ type: "text_commit", text: "x" }]);

  // Also verify fresh focus (clicking remote canvas) clears any wedged composition state
  el.dispatch("compositionstart");
  assert.equal(ctrl.isComposing, true);
  el.dispatch("focus");
  assert.equal(ctrl.isComposing, false);
});

test("stuck isComposing self-heals on explicit non-composing input or clean physical keydown", () => {
  const { el, events, ctrl } = setupController();
  el.dispatch("focus");
  el.dispatch("compositionstart");
  assert.equal(ctrl.isComposing, true);

  // Explicit non-composing insertText input event heals missed compositionend
  el.value = `${IME_SENTINEL}k`;
  el.dispatch("input", { inputType: "insertText", isComposing: false, data: "k" });
  assert.equal(ctrl.isComposing, false);
  assert.deepEqual(events, [{ type: "text_commit", text: "k" }]);

  // Clean physical keydown (!isComposing, keyCode !== 229) also heals stuck composition
  el.dispatch("compositionstart");
  assert.equal(ctrl.isComposing, true);
  const sentKeys = [];
  const kb = createRemoteKeyboardController({
    getWindowId: () => 101,
    getRemoteOs: () => "windows",
    imeController: ctrl,
    sendKey: (cmd) => sentKeys.push(cmd),
    localIsMac: false,
  });
  kb.handleKeyDown({ code: "KeyA", key: "a", keyCode: 65, isComposing: false });
  assert.equal(ctrl.isComposing, false);
  assert.equal(sentKeys.length, 1);
  assert.equal(sentKeys[0].key_code, CODE_TO_MAC_KEYCODE.KeyA);
  assert.equal(sentKeys[0].is_down, true);
});

test("keyboard controller: does not leak standalone modifier keydowns and replays exact down modifiers on keyup", () => {
  const sentKeys = [];
  const kb = createRemoteKeyboardController({
    getWindowId: () => 42,
    getRemoteOs: () => "windows",
    sendKey: (cmd) => sentKeys.push(cmd),
    localIsMac: false,
  });

  // Pressing Ctrl / Alt / Win alone (e.g. Alt+Tab, Win+Space, Ctrl+T) must NOT latch remote modifiers
  kb.handleKeyDown({ code: "ControlLeft", key: "Control", keyCode: 17, ctrlKey: true });
  kb.handleKeyDown({ code: "AltLeft", key: "Alt", keyCode: 18, altKey: true });
  kb.handleKeyDown({ code: "MetaLeft", key: "Meta", keyCode: 91, metaKey: true });
  assert.equal(sentKeys.length, 0);

  // Press Ctrl+V, then release Ctrl BEFORE releasing V (common fast-typing order)
  kb.handleKeyDown({ code: "KeyV", key: "v", keyCode: 86, ctrlKey: true });
  kb.handleKeyUp({ code: "ControlLeft", key: "Control", keyCode: 17, ctrlKey: false });
  kb.handleKeyUp({ code: "KeyV", key: "v", keyCode: 86, ctrlKey: false });

  assert.deepEqual(sentKeys, [
    {
      window_id: 42,
      key_code: CODE_TO_MAC_KEYCODE.KeyV,
      is_down: true,
      is_repeat: false,
      modifiers: 2, // ModCtrl
    },
    {
      window_id: 42,
      key_code: CODE_TO_MAC_KEYCODE.KeyV,
      is_down: false,
      is_repeat: false,
      modifiers: 2, // Exact down modifiers preserved so Windows/Linux Hosts release VK_CONTROL!
    },
  ]);
});

test("keyboard controller: macOS Meta+Key swallowed keyup auto-releases cleanly on Windows Host", () => {
  const sentKeys = [];
  const timers = [];
  const kb = createRemoteKeyboardController({
    getWindowId: () => 77,
    getRemoteOs: () => "windows",
    sendKey: (cmd) => sentKeys.push(cmd),
    localIsMac: true,
    setTimer: (fn, ms) => {
      const entry = { fn, ms, cleared: false };
      timers.push(entry);
      return entry;
    },
    clearTimer: (entry) => {
      if (entry) entry.cleared = true;
    },
  });

  // Mac user presses Cmd+C -> smartSwap translates Meta -> Ctrl (modifiers=2), no VK_LWIN sent
  kb.handleKeyDown({ code: "MetaLeft", key: "Meta", keyCode: 91, metaKey: true });
  kb.handleKeyDown({ code: "KeyC", key: "c", keyCode: 67, metaKey: true });
  // macOS swallows KeyC keyup while Meta is held; timer or MetaLeft keyup releases KeyC with modifiers=2
  assert.equal(timers.length, 1);
  timers[0].fn();
  kb.handleKeyUp({ code: "MetaLeft", key: "Meta", keyCode: 91, metaKey: false });

  assert.deepEqual(sentKeys, [
    {
      window_id: 77,
      key_code: CODE_TO_MAC_KEYCODE.KeyC,
      is_down: true,
      is_repeat: false,
      modifiers: 2,
    },
    {
      window_id: 77,
      key_code: CODE_TO_MAC_KEYCODE.KeyC,
      is_down: false,
      is_repeat: false,
      modifiers: 2,
    },
  ]);
  assert.equal(kb.activeKeyCount, 0);
});

test("keyboard controller: ensures IME focus before returning on keyCode 229 and releases held keys on blur", () => {
  const { ctrl } = setupController();
  let imeFocusedCount = 0;
  const sentKeys = [];
  const kb = createRemoteKeyboardController({
    getWindowId: () => 99,
    getRemoteOs: () => "macos",
    imeController: ctrl,
    ensureImeFocus: () => {
      imeFocusedCount += 1;
    },
    sendKey: (cmd) => sentKeys.push(cmd),
    localIsMac: false,
  });

  // Windows IME keyCode 229 triggers ensureImeFocus BEFORE returning so proxy textarea captures IME input
  kb.handleKeyDown({ code: "KeyN", key: "Process", keyCode: 229, isComposing: false });
  assert.equal(imeFocusedCount, 1);
  assert.equal(sentKeys.length, 0);

  // Hold KeyW, then blur window -> releaseAll sends matching keyup
  kb.handleKeyDown({ code: "KeyW", key: "w", keyCode: 87 });
  assert.equal(kb.activeKeyCount, 1);
  kb.releaseAll();
  assert.equal(kb.activeKeyCount, 0);
  assert.equal(sentKeys.length, 2);
  assert.equal(sentKeys[1].is_down, false);
  assert.equal(sentKeys[1].key_code, CODE_TO_MAC_KEYCODE.KeyW);
});

test("helpers: moveImeProxyToPoint clamps inside viewport and isSelectNavigationKey distinguishes typing", () => {
  const fakeEl = { style: {} };
  moveImeProxyToPoint(fakeEl, -50, 9999, { innerWidth: 800, innerHeight: 600 });
  assert.equal(fakeEl.style.left, "4px");
  assert.equal(fakeEl.style.top, "592px");

  assert.equal(isSelectNavigationKey({ code: "ArrowDown", key: "ArrowDown" }), true);
  assert.equal(isSelectNavigationKey({ code: "KeyA", key: "a" }), false);
  assert.equal(isSelectNavigationKey({ code: "ArrowDown", key: "ArrowDown", ctrlKey: true }), false);
});

test("WindowVideoDecoder: extracts Mac logical dimensions independently of decoded resolution from 23-byte VideoFrame header on frame 1", () => {
  const origVideoDecoder = globalThis.VideoDecoder;
  const origEncodedVideoChunk = globalThis.EncodedVideoChunk;
  try {
    globalThis.EncodedVideoChunk = class {
      constructor(init) {
        Object.assign(this, init);
      }
    };
    globalThis.VideoDecoder = class {
      constructor({ output }) {
        this._output = output;
        this.state = "unconfigured";
      }
      configure() {
        this.state = "configured";
      }
      decode(chunk) {
        // Simulate a scaled Mac frame (logical 1536x864 -> reported 3072x1728)
        this._output({
          timestamp: chunk.timestamp,
          displayWidth: 1920,
          displayHeight: 1080,
          close() {},
        });
      }
      close() {
        this.state = "closed";
      }
    };

    const received = [];
    const dec = new WindowVideoDecoder(1001, (wid, frame, meta) => {
      received.push({ wid, meta });
      frame.close();
    });

    // Minimal Annex-B H.264 IDR packet (SPS + PPS + IDR slice)
    const fakeAnnexB = new Uint8Array([
      0, 0, 0, 1, 0x67, 0x64, 0x00, 0x2a, 0xac,
      0, 0, 0, 1, 0x68, 0xee, 0x3c, 0x80,
      0, 0, 0, 1, 0x65, 0x88, 0x84,
    ]);
    dec.decodePacket(1, 0x01, 12345, 3072, 1728, fakeAnnexB);

    assert.equal(received.length, 1);
    assert.equal(received[0].meta.width, 1920);
    assert.equal(received[0].meta.height, 1080);
    assert.equal(received[0].meta.logicalWidth, 1536);
    assert.equal(received[0].meta.logicalHeight, 864);

    // Windows does not multiply the capture size by two, even at high DPI.
    const win = new WindowVideoDecoder(1002, (wid, frame, meta) => {
      received.push({ wid, meta });
      frame.close();
    }, null, null, "windows");
    win.decodePacket(1, 0x01, 22345, 1920, 1080, fakeAnnexB);
    assert.equal(received[1].meta.logicalWidth, 1920);
    assert.equal(received[1].meta.logicalHeight, 1080);
  } finally {
    globalThis.VideoDecoder = origVideoDecoder;
    globalThis.EncodedVideoChunk = origEncodedVideoChunk;
  }
});


test("switching targets releases the original key and drops late repeat, keyup and IME events", () => {
  const sent = [];
  let id = 17;
  const input = createFakeTextarea();
  const ime = createImeInputController(input, { onTextCommit: (text) => sent.push(text) });
  const keyboard = createRemoteKeyboardController({
    getWindowId: () => id, getRemoteOs: () => "windows", localIsMac: false,
    sendKey: (key) => sent.push([key.window_id, key.key_code, key.is_down, key.modifiers]),
    imeController: ime,
  });
  keyboard.handleKeyDown({ code: "KeyA", ctrlKey: true });
  input.dispatch("compositionstart");
  keyboard.handleKeyDown({ code: "Digit1", key: "1" });
  keyboard.releaseAll();
  id = 29;
  let prevented = false;
  keyboard.handleKeyDown({ code: "KeyA", repeat: true, preventDefault() { prevented = true; } });
  assert.equal(prevented, true, "late repeats must not enter the new window as text");
  keyboard.handleKeyUp({ code: "KeyA" });
  input.dispatch("compositionend", { data: "迟到" });
  assert.deepEqual(sent, [[17, 0, true, 2], [17, 0, false, 2]]);
});
