import { trackpad, clickFeedback } from "./trackpad.js";
import { canDictate, dictation } from "./voice.js";

// Keep the pointer on its own low-latency socket. Only request another
// picture once the previous one is displayed. No backlog after a Wi-Fi stall.
export function screenView(link, current, enabled, model, send, report, interrupted, sky) {
  const root = document.getElementById("screenWindow");
  const surface = document.getElementById("screenPad");
  const exit = document.getElementById("screenExit");
  const mic = document.getElementById("screenMic");
  const skydive = document.getElementById("screenSkydive");
  const enter = document.getElementById("screenReturn");
  const del = document.getElementById("screenDelete");
  const status = document.getElementById("screenStatus");
  const main = document.querySelector("main");
  const canvas = document.getElementById("screenImage");
  const context = canvas.getContext("2d", { alpha: false });
  const portrait = matchMedia("(orientation: portrait)");
  const haptics = clickFeedback(surface, () => current().haptics);
  const encoder = new TextEncoder();
  let session;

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
    () => !!session?.live && link.ready && enabled() && !document.hidden,
    () => current().speed,
    (text) => hint(text, 1600),
    haptics,
    () => portrait.matches,
  );
  portrait.addEventListener("change", reset);

  function syncTools(s) {
    if (s !== session) return;
    const speaking = s.speech.active();
    skydive.disabled = speaking || (!sky.active() && (!s.live || s.editing));
    enter.disabled = del.disabled = !s.live || s.editing || speaking;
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
  async function press(special) {
    const s = session;
    if (!s?.live || s.editing || s.speech.active() || document.hidden || !enabled()) return;
    s.editing = true;
    syncTools(s);
    try {
      const dest = await send("keyboardTarget");
      if (session !== s || !s.live || document.hidden || !enabled()) return;
      if (!dest?.target || !dest.editable)
        return hint(dest?.error || "Click a text field on your Mac.", 2800);
      const result = await send("type", { target: dest.target, special });
      if (s === session && !result?.ok) hint(result?.error || "Couldn’t confirm the keystroke.", 2800);
    } finally {
      s.editing = false;
      syncTools(s);
    }
  }
  enter.onclick = () => press("return");
  del.onclick = () => press("backspace");

  function close(forced = false) {
    const s = session;
    if (!s) return;
    session = null;
    sky.disconnect(forced);
    const stopped = s.speech.dispose(forced);
    mic.disabled = enter.disabled = del.disabled = true;
    clearTimeout(s.tip);
    clearTimeout(s.next);
    clearTimeout(s.timeout);
    s.socket?.close();
    reset();
    root.hidden = true;
    main.inert = false;
    canvas.width = canvas.height = 1;
    document.querySelector('meta[name="theme-color"]').content = "#1c1d20";
    if (s.locked) screen.orientation?.unlock?.();
    if (document.fullscreenElement === root) document.exitFullscreen().catch(() => {});
    if (!document.hidden) document.getElementById("screenShortcut").focus({ preventScroll: true });
    if (stopped) interrupted();
  }

  function open() {
    if (session || !enabled() || document.hidden) return;
    const s = (session = { live: false, started: performance.now() });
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
    haptics.sync();
    exit.focus({ preventScroll: true });
    hint("Connecting…");
    document.querySelector('meta[name="theme-color"]').content = "#000000";
    // A standalone iPhone can refuse element fullscreen or orientation lock.
    // The viewport overlay and rotated coordinate system work independently.
    if (
      root.requestFullscreen &&
      !navigator.standalone &&
      !matchMedia("(display-mode: standalone)").matches
    ) {
      root
        .requestFullscreen({ navigationUI: "hide" })
        .then(async () => {
          if (s !== session) {
            if (document.fullscreenElement === root && !session) await document.exitFullscreen();
            return;
          }
          if (screen.orientation?.lock) {
            await screen.orientation.lock("landscape");
            if (session === s) s.locked = true;
            else screen.orientation.unlock();
          }
        })
        .catch(() => {});
    }
    const arm = () => {
      clearTimeout(s.timeout);
      s.timeout = setTimeout(() => fail(), 3200);
    };
    arm();
    let ws;
    try {
      ws = s.socket = channel.socket("/screen");
      ws.binaryType = "arraybuffer";
    } catch {
      return fail();
    }
    function request() {
      if (session !== s) return;
      if (document.hidden) return close(true);
      if (!enabled() || current() !== channel || ws.readyState !== WebSocket.OPEN) return fail();
      arm();
      s.sent = performance.now();
      s.packet = channel.pack("screenFrame");
      ws.send(encoder.encode(s.packet.body));
    }
    ws.onopen = request;
    ws.onerror = ws.onclose = () => fail();
    ws.onmessage = async (event) => {
      if (session !== s) return;
      try {
        const bytes = channel.decrypt(event.data, s.packet);
        s.packet = null;
        if (bytes[0] === 0xff && bytes[1] === 0xd8) {
          const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }));
          try {
            if (session !== s || document.hidden) return;
            if (canvas.width !== bitmap.width || canvas.height !== bitmap.height) {
              canvas.width = bitmap.width;
              canvas.height = bitmap.height;
              canvas.style.setProperty("--ratio", String(bitmap.width / bitmap.height));
            }
            context.drawImage(bitmap, 0, 0);
          } finally {
            bitmap.close();
          }
          if (!s.live) {
            s.live = true;
            syncTools(s);
            hint("Swipe to move · Tap to click", 1900);
          }
        } else {
          const state = JSON.parse(new TextDecoder().decode(bytes));
          if (state.error) return fail(state.error);
          if (state.waiting && s.live) {
            s.live = false;
            syncTools(s);
            reset();
            canvas.width = canvas.height = 1;
            s.started = performance.now();
            hint("Switching displays…");
          }
          if (!s.live && performance.now() - s.started > 8500) return fail("unavailable");
        }
        clearTimeout(s.timeout);
        s.next = setTimeout(request, Math.max(0, 50 - (performance.now() - s.sent)));
      } catch {
        fail("unavailable");
      }
    };
  }
  exit.onclick = () => close();
  document.addEventListener("fullscreenchange", () => {
    if (!session) return;
    if (document.fullscreenElement === root) session.fullscreen = true;
    else if (session.fullscreen) close();
  });
  document.addEventListener("keydown", (e) => {
    if (session && e.key === "Escape") {
      e.preventDefault();
      close();
    }
  });
  return { open, close, reset, hint, active: () => !!session };
}
