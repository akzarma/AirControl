import { trackpad, clickFeedback } from "./trackpad.js";
import { canDictate, dictation } from "./voice.js";
// Browser physical key codes map to macOS virtual key codes. Composed text
// still uses the phone's own keyboard, including its IME and paste menu.
const macKeys = {
  KeyA: 0, KeyS: 1, KeyD: 2, KeyF: 3, KeyH: 4, KeyG: 5, KeyZ: 6, KeyX: 7, KeyC: 8,
  KeyV: 9, IntlBackslash: 10, KeyB: 11, KeyQ: 12, KeyW: 13, KeyE: 14, KeyR: 15,
  KeyY: 16, KeyT: 17, Digit1: 18, Digit2: 19, Digit3: 20, Digit4: 21, Digit6: 22,
  Digit5: 23, Equal: 24, Digit9: 25, Digit7: 26, Minus: 27, Digit8: 28, Digit0: 29,
  BracketRight: 30, KeyO: 31, KeyU: 32, BracketLeft: 33, KeyI: 34, KeyP: 35, Enter: 36,
  KeyL: 37, KeyJ: 38, Quote: 39, KeyK: 40, Semicolon: 41, Backslash: 42, Comma: 43,
  Slash: 44, KeyN: 45, KeyM: 46, Period: 47, Tab: 48, Space: 49, Backquote: 50,
  Backspace: 51, Escape: 53, NumpadEnter: 76, Home: 115, PageUp: 116, Delete: 117,
  End: 119, PageDown: 121, ArrowLeft: 123, ArrowRight: 124, ArrowDown: 125, ArrowUp: 126,
  F1: 122, F2: 120, F3: 99, F4: 118, F5: 96, F6: 97, F7: 98, F8: 100,
  F9: 101, F10: 109, F11: 103, F12: 111,
};

// Keep the pointer on its own low-latency socket. Only request another
// picture once the previous one is displayed. No backlog after a Wi-Fi stall.
export function screenView(link, current, enabled, model, send, report, interrupted, sky) {
  const root = document.getElementById("screenWindow");
  const surface = document.getElementById("screenPad");
  const stage = document.getElementById("screenStage");
  const proxy = document.getElementById("screenCursor");
  const exit = document.getElementById("screenExit");
  const more = document.getElementById("screenMore");
  const options = document.getElementById("screenOptions");
  const float = document.getElementById("screenFloat");
  const fit = document.getElementById("screenFit");
  const rotate = document.getElementById("screenRotate");
  const toolbar = document.getElementById("screenToolbar");
  const floatTools = document.getElementById("screenFloatTools");
  const expand = document.getElementById("screenExpand");
  const floatExit = document.getElementById("screenFloatExit");
  const mic = document.getElementById("screenMic");
  const skydive = document.getElementById("screenSkydive");
  const enter = document.getElementById("screenReturn");
  const del = document.getElementById("screenDelete");
  const keyboard = document.getElementById("screenKeyboard");
  const compose = document.getElementById("screenCompose");
  const draft = document.getElementById("screenDraft");
  const submit = document.getElementById("screenSend");
  const resetZoom = document.getElementById("screenResetZoom");
  const status = document.getElementById("screenStatus");
  const main = document.querySelector("main");
  const homePanel = document.querySelector("#remote .panel");
  const homeSheet = document.getElementById("sheet");
  const fullParent = root.parentElement;
  const fullNext = root.nextElementSibling;
  const canvas = document.getElementById("screenImage");
  const context = canvas.getContext("2d", { alpha: false });
  const portrait = matchMedia("(orientation: portrait)");
  const haptics = clickFeedback(surface, () => current().haptics);
  const encoder = new TextEncoder();
  let session;
  let orientationOverride, rotation = 0;
  let zoom = 1, offsetX = 0, offsetY = 0;

  function cursorDelta(cursor, x, y) {
    if (cursor?.x == null || cursor?.y == null) return;
    cursor.x = Math.max(0, Math.min(cursor.width - 1, cursor.x + x));
    cursor.y = Math.max(0, Math.min(cursor.height - 1, cursor.y + y));
  }

  function showZoom(followCursor = false) {
    // These dimensions are in viewer coordinates even when it is rotated.
    const width = stage.clientWidth, height = stage.clientHeight;
    const ratio = canvas.width / canvas.height;
    const imageWidth = Math.min(width, height * ratio) * zoom;
    const imageHeight = Math.min(height, width / ratio) * zoom;
    const borderX = Math.max(0, (imageWidth - width) / 2);
    const borderY = Math.max(0, (imageHeight - height) / 2);
    const bound = (value, limit) => Math.min(limit, Math.max(-limit, value));
    const cursor = session?.cursor;
    const showCursor = cursor?.x != null && cursor?.y != null;
    proxy.toggleAttribute("hidden", !showCursor);
    if (showCursor) {
      const x = width / 2 + (cursor.x / cursor.width - 0.5) * imageWidth;
      const y = height / 2 + (cursor.y / cursor.height - 0.5) * imageHeight;
      const follow = (position, size) => {
        const inset = size / 4;
        return Math.max(inset, Math.min(size - inset, position)) - position;
      };
      if (zoom > 1 && followCursor) {
        offsetX += follow(x + offsetX, width);
        offsetY += follow(y + offsetY, height);
      }
      offsetX = bound(offsetX, borderX);
      offsetY = bound(offsetY, borderY);
      proxy.style.transform = `translate(${x + offsetX - 2}px, ${y + offsetY - 1}px)`;
    } else {
      offsetX = bound(offsetX, borderX);
      offsetY = bound(offsetY, borderY);
    }
    canvas.style.transform = `translate(${offsetX}px, ${offsetY}px) scale(${zoom})`;
    resetZoom.hidden = zoom === 1;
  }

  function syncCursor(s, cursor, fromFrame) {
    if (!cursor || !Number.isFinite(cursor.width) || !Number.isFinite(cursor.height) ||
        cursor.width < 1 || cursor.height < 1) return;
    if (fromFrame && typeof cursor.fitActive === "boolean") updateFit(s, cursor.fitActive);
    if (!fromFrame && s.cursor?.display !== cursor.display) return;
    if (fromFrame && s.cursor?.display === cursor.display && performance.now() - (s.lastMove ?? 0) < 300) return;
    s.cursor = { ...cursor };
    if (!fromFrame) {
      for (const { op, input } of link.pending) {
        if ((op === "move" || op === "dragMove") && input?.screenCursor) cursorDelta(s.cursor, input.x, input.y);
      }
    }
    showZoom(true);
  }
  link.screenReply = (reply, request) => {
    const s = session;
    if (!s) return;
    if (request.op === "screenKey" && reply.error) return hint(reply.error, 3600, true);
    syncCursor(s, reply.cursor, false);
  };
  function fitDisplay() {
    zoom = 1;
    offsetX = offsetY = 0;
    showZoom();
  }
  resetZoom.onclick = fitDisplay;
  function updateFit(s, active = !!s.fitActive) {
    s.fitActive = active;
    fit.textContent = active ? "Restore Mac Display Size" : "Scale to Fit";
    fit.disabled = !s.live || s.fitting;
  }
  fit.onclick = () => {
    const s = session;
    if (!s?.live || s.fitting) return;
    if (!compose.hidden) showKeyboard(false);
    reset();
    fitDisplay();
    showOptions(false, true);
    if (typeof s.cursor?.fitActive !== "boolean") return hint("Showing the whole display.", 1800);
    s.fitRequest = s.fitActive ? { value: 0 } : {
      value: 1, x: stage.clientWidth, y: stage.clientHeight,
    };
    s.fitting = true;
    updateFit(s);
  };
  new ResizeObserver(() => {
    if (!session) return;
    if (session.floating) {
      homeSheet.style.setProperty("--preview-bottom", root.getBoundingClientRect().bottom + "px");
    }
    showZoom(true);
  }).observe(stage);

  function pinch(point, other, event) {
    const before = Math.max(14, Math.hypot(point.x - other.x, point.y - other.y));
    const after = Math.max(14, Math.hypot(event.clientX - other.x, event.clientY - other.y));
    const next = Math.min(4, Math.max(1, zoom * after / before));
    const { left, top, width, height } = stage.getBoundingClientRect();
    const local = (x, y) => rotation === 90 ? [y, -x] : rotation === 180 ? [-x, -y] : [x, y];
    const [centerX, centerY] = local(
      (point.x + other.x) / 2 - left - width / 2, (point.y + other.y) / 2 - top - height / 2);
    const [dx, dy] = local((event.clientX - point.x) / 2, (event.clientY - point.y) / 2);
    offsetX += dx + (centerX - offsetX) * (1 - next / zoom);
    offsetY += dy + (centerY - offsetY) * (1 - next / zoom);
    zoom = next;
    showZoom();
  }

  function resize() {
    const viewport = window.visualViewport;
    if (!session || !viewport) return;
    root.style.setProperty("--screen-width", viewport.width + "px");
    root.style.setProperty("--screen-height", viewport.height + "px");
    root.style.setProperty("--screen-top", viewport.offsetTop + "px");
    root.style.setProperty("--screen-left", viewport.offsetLeft + "px");
  }
  window.visualViewport?.addEventListener("resize", resize);
  window.visualViewport?.addEventListener("scroll", resize);

  function hint(text, duration = 0, warning = false) {
    if (!session) return;
    clearTimeout(session.tip);
    status.classList.toggle("interrupted", warning);
    status.setAttribute("aria-live", warning ? "assertive" : "polite");
    status.textContent = text;
    status.hidden = false;
    if (duration) session.tip = setTimeout(() => (status.hidden = true), duration);
  }
  const reset = trackpad(
    surface,
    link,
    () => !!session?.live && link.ready && enabled() && !document.hidden && options.hidden,
    () => current().speed,
    (text) => hint(text, 1600),
    haptics,
    pinch,
    () => rotation,
    (x, y) => {
      if (!session) return;
      session.lastMove = performance.now();
      cursorDelta(session.cursor, x, y);
      showZoom(true);
    },
  );

  function updateRotation() {
    if (portrait.matches && orientationOverride === "flipped") orientationOverride = undefined;
    // Keep the editor upright while the phone shows its system keyboard.
    rotation = session?.floating || !compose.hidden ? 0
      : orientationOverride === "landscape" && portrait.matches ? 90
      : orientationOverride === "flipped" ? 180 : 0;
    root.classList.toggle("screenRotated", rotation === 90);
    root.classList.toggle("screenFlipped", rotation === 180);
    rotate.textContent = orientationOverride ? "Follow Phone Orientation"
      : portrait.matches ? "Rotate to Landscape" : "Rotate 180°";
  }
  function showOptions(open, restoreFocus = false) {
    options.hidden = !open;
    more.setAttribute("aria-expanded", String(open));
    if (open) {
      reset();
      rotate.focus({ preventScroll: true });
    } else if (restoreFocus) more.focus({ preventScroll: true });
  }
  more.onclick = () => showOptions(options.hidden, true);
  float.onclick = () => setFloating(true);
  expand.onclick = () => setFloating(false);
  rotate.onclick = () => {
    // Hide the onscreen keyboard before changing the viewer's orientation.
    if (!compose.hidden) showKeyboard(false);
    orientationOverride = orientationOverride ? undefined : portrait.matches ? "landscape" : "flipped";
    updateRotation();
    reset();
    fitDisplay();
    showOptions(false, true);
  };
  root.addEventListener("pointerdown", (event) => {
    if (options.hidden || options.contains(event.target) || more.contains(event.target)) return;
    showOptions(false, options.contains(document.activeElement));
    if (surface.contains(event.target)) {
      event.preventDefault();
      event.stopPropagation();
    }
  }, true);
  portrait.addEventListener("change", () => {
    updateRotation();
    reset();
    fitDisplay();
    resize();
  });

  function syncTools(s) {
    if (s !== session) return;
    updateFit(s);
    const speaking = s.speech.active();
    skydive.disabled = speaking || (!sky.active() && (!s.live || s.editing));
    enter.disabled = del.disabled = !s.live || s.editing || speaking;
    keyboard.disabled = !s.live || speaking;
    const size = encoder.encode(draft.value).length;
    submit.disabled = !s.live || s.editing || speaking || size === 0 || size > 4096;
    // Keep Stop available through display changes. Only the voice controller
    // disables it while the Mac is finishing a dictation.
    if (!speaking) mic.disabled = !s.live || s.editing;
  }
  mic.onclick = () => {
    const s = session;
    if (!s || s.editing || document.hidden || sky.active()) return;
    if (!s.speech.active()) {
      if (!s.live || !enabled()) return;
      const state = model();
      if (!state.voiceEnabled) return hint("Enable Voice in AirControl on your Mac.", 3500);
      if (location.protocol !== "https:") return hint("Open the secure AirControl app for Voice.", 3500);
      if (!state.flowRunning) return hint("Open Wispr Flow on your Mac.", 3000);
      if (!canDictate(state)) return hint("Check microphone access for AirControl.", 3500);
    }
    s.speech.toggle();
  };
  function pressKey(payload) {
    if (!session?.live || session.editing || session.speech.active() || document.hidden || !enabled()) return;
    if (!link.send("screenKey", payload)) hint("Keyboard is reconnecting.", 1700, true);
  }
  enter.onclick = () => pressKey({ special: "return" });
  del.onclick = () => pressKey({ special: "backspace" });
  surface.onkeydown = (event) => {
    if (event.isComposing || !options.hidden) return;
    const keyCode = macKeys[event.code];
    if (keyCode === undefined || event.key === "Tab" && !compose.hidden) return;
    event.preventDefault();
    event.stopPropagation();
    const keyModifiers = Number(event.shiftKey) | Number(event.ctrlKey) << 1 |
      Number(event.altKey) << 2 | Number(event.metaKey) << 3;
    pressKey({ keyCode, keyModifiers });
  };
  surface.addEventListener("pointerdown", () => {
    if (compose.hidden && options.hidden) surface.focus({ preventScroll: true });
  });
  async function sendDraft() {
    const s = session;
    if (!s?.live || s.editing || document.hidden || !enabled()) return;
    const text = draft.value;
    s.editing = true;
    syncTools(s);
    try {
      const result = await send("screenText", { text });
      if (s !== session) return;
      if (!result?.ok) return hint(result?.error || "Text could not be sent.", 3600, true);
      if (draft.value === text) draft.value = "";
      hint("Text sent", 1200);
    } finally {
      s.editing = false;
      syncTools(s);
    }
  }
  function showKeyboard(visible) {
    compose.hidden = !visible;
    if (orientationOverride) {
      updateRotation();
      reset();
      fitDisplay();
    }
    keyboard.setAttribute("aria-expanded", String(visible));
    keyboard.setAttribute("aria-label", visible ? "Hide keyboard" : "Show keyboard");
    if (visible) draft.focus({ preventScroll: true });
    else draft.blur();
  }
  keyboard.onclick = () => showKeyboard(compose.hidden);
  draft.oninput = () => {
    if (!session) return;
    syncTools(session);
    if (encoder.encode(draft.value).length > 4096) hint("Send up to 4 KB at a time.", 2000);
  };
  compose.onsubmit = (event) => {
    event.preventDefault();
    if (!submit.disabled) void sendDraft();
  };

  function placeViewer(floating) {
    root.classList.toggle("screenFloating", floating);
    root.setAttribute("role", floating ? "region" : "dialog");
    if (floating) {
      root.removeAttribute("aria-modal");
      homePanel.append(root);
    } else {
      root.setAttribute("aria-modal", "true");
      if (root.parentElement !== fullParent) fullParent.insertBefore(root, fullNext);
    }
    toolbar.hidden = surface.hidden = floating;
    floatTools.hidden = !floating;
    main.inert = !!session && !floating;
    updateRotation();
    document.querySelector('meta[name="theme-color"]').content = session && !floating ? "#000000" : "#1c1d20";
  }

  function setFloating(floating) {
    const s = session;
    if (!s || !!s.floating === floating) return;
    reset();
    showOptions(false);
    if (s.live && !status.classList.contains("interrupted")) status.hidden = true;
    if (floating) {
      if (s.speech.active()) s.speech.toggle();
      if (!compose.hidden) showKeyboard(false);
      s.fullView = { zoom, offsetX, offsetY };
    }
    s.floating = floating;
    placeViewer(floating);
    if (floating) fitDisplay();
    else {
      ({ zoom, offsetX, offsetY } = s.fullView);
      showZoom(true);
    }
    (floating ? expand : exit).focus({ preventScroll: true });
  }

  function close(forced = false) {
    const s = session;
    if (!s) return;
    session = null;
    if (!s.floating || forced) sky.disconnect(forced);
    const stopped = s.speech.dispose(forced);
    mic.disabled = keyboard.disabled = enter.disabled = del.disabled = fit.disabled = true;
    clearTimeout(s.tip);
    clearTimeout(s.next);
    clearTimeout(s.timeout);
    s.socket?.close();
    reset();
    showOptions(false);
    orientationOverride = undefined;
    showKeyboard(false);
    updateRotation();
    draft.value = "";
    proxy.setAttribute("hidden", "");
    fitDisplay();
    root.hidden = true;
    placeViewer(false);
    canvas.width = canvas.height = 1;
    if (!document.hidden) document.getElementById("screenShortcut").focus({ preventScroll: true });
    if (stopped) interrupted();
  }

  function open() {
    if (!enabled() || document.hidden) return;
    if (session) return setFloating(false);
    const s = (session = { live: false });
    const channel = current();
    s.speech = dictation(mic, channel, send, {
      blockEdits: () => syncTools(s),
      say(title, note, warning) {
        if (s !== session) return;
        if (warning) return hint(title + " · " + note, 5500, true);
        if (mic.classList.contains("preparing") || mic.disabled) return hint(title);
        if (mic.classList.contains("listening") || title === "Stopped") return hint(title, 1200);
        hint(note || title, 4200);
      },
    });
    function fail(reason = "offline") {
      if (s !== session) return;
      close(true);
      report(reason);
    }
    root.hidden = false;
    placeViewer(false);
    resize();
    haptics.sync();
    exit.focus({ preventScroll: true });
    hint("Connecting…");
    function connectScreen() {
      if (session !== s) return;
      if (document.hidden || !enabled() || current() !== channel) return close(true);
      let ws;
      const currentSocket = () => session === s && ws === s.socket;
      function recover(reason = "offline") {
        if (!currentSocket()) return;
        if (document.hidden || !enabled() || current() !== channel) return close(true);
        const transient = ["offline", "unavailable"].includes(reason) || (reason === "busy" && s.recoverUntil);
        if (!s.hadFrame || !transient) return fail(reason);
        s.recoverUntil ??= performance.now() + 7000;
        if (performance.now() >= s.recoverUntil) return fail(reason);

        // Keep the last picture and the mic while retrying the display socket.
        clearTimeout(s.timeout);
        clearTimeout(s.next);
        s.socket = undefined;
        ws?.close();
        s.live = false;
        s.fitRequest = undefined;
        s.fitting = false;
        reset();
        syncTools(s);
        hint("Reconnecting screen…");
        s.next = setTimeout(connectScreen, 350);
      }
      const arm = () => {
        clearTimeout(s.timeout);
        s.timeout = setTimeout(recover, 3200);
      };
      try {
        ws = s.socket = channel.socket("/screen");
        ws.binaryType = "arraybuffer";
      } catch {
        return recover();
      }
      const started = performance.now();
      arm();
      function request() {
        if (!currentSocket()) return;
        if (document.hidden || !enabled() || current() !== channel) return close(true);
        if (ws.readyState !== WebSocket.OPEN) return recover();
        try {
          arm();
          const sent = performance.now();
          const preview = sky.active();
          const quality = preview ? { screenPreview: true } : channel.usingAway ? { screenAway: true } : {};
          const fitRequest = s.fitRequest;
          s.fitRequest = undefined;
          const packet = fitRequest ? channel.pack("screenFit", fitRequest) :
            channel.pack("screenFrame", { ...quality, screenCursor: true });
          ws.onmessage = async (event) => {
            if (!currentSocket()) return;
            try {
              let bytes = channel.decrypt(event.data, packet);
              let cursor;
              if (bytes[0] === 0 && bytes[1] === 67) {
                const end = 4 + (bytes[2] << 8 | bytes[3]);
                if (end >= bytes.length) return recover("unavailable");
                cursor = JSON.parse(new TextDecoder().decode(bytes.subarray(4, end)));
                bytes = bytes.subarray(end);
              }
              s.lastReply = performance.now();
              if (fitRequest) {
                const result = JSON.parse(new TextDecoder().decode(bytes));
                s.fitting = false;
                if (typeof result.fitActive === "boolean" && result.fitActive !== !!s.fitActive) {
                  s.live = false;
                  s.switchingAt = performance.now();
                  syncTools(s);
                }
                updateFit(s, result.fitActive);
                hint(result.error || result.message || "Showing the whole display.", 2400, !!result.error);
              } else if (bytes[0] === 0xff && bytes[1] === 0xd8) {
                const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }));
                try {
                  if (!currentSocket() || document.hidden) return;
                  if (canvas.width !== bitmap.width || canvas.height !== bitmap.height) {
                    canvas.width = bitmap.width;
                    canvas.height = bitmap.height;
                    if (zoom > 1) showZoom();
                  }
                  context.drawImage(bitmap, 0, 0);
                  syncCursor(s, cursor, true);
                  showZoom(true);
                } finally {
                  bitmap.close();
                }
                if (!s.live) {
                  const firstFrame = !s.hadFrame;
                  const recovered = !!s.recoverUntil;
                  s.live = s.hadFrame = true;
                  s.recoverUntil = s.switchingAt = undefined;
                  syncTools(s);
                  if (firstFrame && !s.floating) hint("Swipe to move · Tap to click", 1900);
                  else if (recovered) hint("Screen reconnected", 1200);
                  else status.hidden = true;
                }
              } else {
                const state = JSON.parse(new TextDecoder().decode(bytes));
                if (state.error) return recover(state.error);
                syncCursor(s, state.cursor, true);
                if (state.waiting && s.live) {
                  s.live = false;
                  s.switchingAt = performance.now();
                  syncTools(s);
                  reset();
                  hint("Switching displays…");
                }
                const deadline = s.recoverUntil ?? (s.switchingAt ?? started) + 8500;
                if (!s.live && performance.now() >= deadline) return recover("unavailable");
              }
              clearTimeout(s.timeout);
              const interval = sky.active() ? 160 : channel.usingAway ? 125 : s.floating ? 100 : 50;
              s.next = setTimeout(request, Math.max(0, interval - (performance.now() - sent)));
            } catch {
              recover("unavailable");
            }
          };
          ws.send(encoder.encode(packet.body));
        } catch {
          recover();
        }
      }
      ws.onopen = request;
      ws.onerror = ws.onclose = () => recover();
    }
    connectScreen();
  }

  exit.onclick = () => close();
  floatExit.onclick = () => close();
  document.addEventListener("keydown", (e) => {
    if (session && e.key === "Escape" && (!session.floating || root.contains(e.target))) {
      e.preventDefault();
      if (!options.hidden) showOptions(false, true);
      else if (!compose.hidden) showKeyboard(false);
      else close();
    }
  });
  return {
    open, close, reset, hint, active: () => !!session, floating: () => !!session?.floating,
    healthy: () => !!session?.live && performance.now() - session.lastReply < 2000,
  };
}
