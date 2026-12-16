import { trackpad, clickFeedback } from "./trackpad.js";
import { canDictate, dictation } from "./voice.js";
import { keyDestination } from "./keyboard.js";

// Keep the pointer on its own low-latency socket. Only request another
// picture once the previous one is displayed. No backlog after a Wi-Fi stall.
export function screenView(link, current, enabled, model, send, report, interrupted, sky) {
  const root = document.getElementById("screenWindow");
  const surface = document.getElementById("screenPad");
  const exit = document.getElementById("screenExit");
  const more = document.getElementById("screenMore");
  const options = document.getElementById("screenOptions");
  const rotate = document.getElementById("screenRotate");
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
  const canvas = document.getElementById("screenImage");
  const context = canvas.getContext("2d", { alpha: false });
  const portrait = matchMedia("(orientation: portrait)");
  const haptics = clickFeedback(surface, () => current().haptics);
  const encoder = new TextEncoder();
  let session;
  let orientationOverride, rotation = 0;
  let zoom = 1, offsetX = 0, offsetY = 0;

  function showZoom() {
    // These dimensions are in viewer coordinates even when it is rotated.
    const width = surface.clientWidth, height = surface.clientHeight;
    const ratio = canvas.width / canvas.height;
    const borderX = Math.max(0, (Math.min(width, height * ratio) * zoom - width) / 2);
    const borderY = Math.max(0, (Math.min(height, width / ratio) * zoom - height) / 2);
    const bound = (value, limit) => Math.min(limit, Math.max(-limit, value));
    offsetX = bound(offsetX, borderX);
    offsetY = bound(offsetY, borderY);
    canvas.style.transform = `translate(${offsetX}px, ${offsetY}px) scale(${zoom})`;
    resetZoom.hidden = zoom === 1;
  }
  function fitDisplay() {
    zoom = 1;
    offsetX = offsetY = 0;
    showZoom();
  }
  resetZoom.onclick = fitDisplay;
  new ResizeObserver(() => { if (session && zoom > 1) showZoom(); }).observe(surface);

  function pinch(point, other, event) {
    const before = Math.max(14, Math.hypot(point.x - other.x, point.y - other.y));
    const after = Math.max(14, Math.hypot(event.clientX - other.x, event.clientY - other.y));
    const next = Math.min(4, Math.max(1, zoom * after / before));
    const { left, top, width, height } = surface.getBoundingClientRect();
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
  );

  function updateRotation() {
    if (portrait.matches && orientationOverride === "flipped") orientationOverride = undefined;
    // Keep the editor upright while the phone shows its system keyboard.
    rotation = !compose.hidden ? 0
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
  async function press(payload) {
    const s = session;
    if (!s?.live || s.editing || s.speech.active() || document.hidden || !enabled()) return;
    s.editing = true;
    syncTools(s);
    try {
      const dest = keyDestination(await send("keyboardTarget"));
      if (session !== s || !s.live || document.hidden || !enabled()) return;
      if (!dest?.target || !dest.editable)
        return hint(dest.error, 3600, true);
      const result = await send("type", { target: dest.target, keystrokes: dest.keystrokes, ...payload });
      if (s !== session) return;
      if (!result?.ok) return hint(result?.error || "Couldn’t confirm the keystroke.", 3600, true);
      if (payload.text !== undefined && draft.value === payload.text) {
        draft.value = "";
        hint("Text sent", 1200);
      }
    } finally {
      s.editing = false;
      syncTools(s);
    }
  }
  enter.onclick = () => press({ special: "return" });
  del.onclick = () => press({ special: "backspace" });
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
    if (!submit.disabled) void press({ text: draft.value });
  };

  function close(forced = false) {
    const s = session;
    if (!s) return;
    session = null;
    sky.disconnect(forced);
    const stopped = s.speech.dispose(forced);
    mic.disabled = keyboard.disabled = enter.disabled = del.disabled = true;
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
    fitDisplay();
    root.hidden = true;
    main.inert = false;
    canvas.width = canvas.height = 1;
    document.querySelector('meta[name="theme-color"]').content = "#1c1d20";
    if (!document.hidden) document.getElementById("screenShortcut").focus({ preventScroll: true });
    if (stopped) interrupted();
  }

  function open() {
    if (session || !enabled() || document.hidden) return;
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
    main.inert = true;
    root.hidden = false;
    updateRotation();
    resize();
    haptics.sync();
    exit.focus({ preventScroll: true });
    hint("Connecting…");
    document.querySelector('meta[name="theme-color"]').content = "#000000";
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
          const packet = channel.pack("screenFrame", quality);
          ws.onmessage = async (event) => {
            if (!currentSocket()) return;
            try {
              const bytes = channel.decrypt(event.data, packet);
              s.lastReply = performance.now();
              if (bytes[0] === 0xff && bytes[1] === 0xd8) {
                const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }));
                try {
                  if (!currentSocket() || document.hidden) return;
                  if (canvas.width !== bitmap.width || canvas.height !== bitmap.height) {
                    canvas.width = bitmap.width;
                    canvas.height = bitmap.height;
                    if (zoom > 1) showZoom();
                  }
                  context.drawImage(bitmap, 0, 0);
                } finally {
                  bitmap.close();
                }
                if (!s.live) {
                  const firstFrame = !s.hadFrame;
                  const recovered = !!s.recoverUntil;
                  s.live = s.hadFrame = true;
                  s.recoverUntil = s.switchingAt = undefined;
                  syncTools(s);
                  if (firstFrame) hint("Swipe to move · Tap to click", 1900);
                  else if (recovered) hint("Screen reconnected", 1200);
                  else status.hidden = true;
                }
              } else {
                const state = JSON.parse(new TextDecoder().decode(bytes));
                if (state.error) return recover(state.error);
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
              const interval = sky.active() ? 160 : channel.usingAway ? 125 : 50;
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
  document.addEventListener("keydown", (e) => {
    if (session && e.key === "Escape") {
      e.preventDefault();
      if (!options.hidden) showOptions(false, true);
      else if (!compose.hidden) showKeyboard(false);
      else close();
    }
  });
  return {
    open, close, reset, hint, active: () => !!session,
    healthy: () => !!session?.live && performance.now() - session.lastReply < 2000,
  };
}
