import { trackpad, clickFeedback } from "./trackpad.js";

// Keep the pointer on its own low-latency socket. Only request another
// picture once the previous one is displayed. No backlog after a Wi-Fi stall.
export function screenView(link, current, enabled, report) {
  const root = document.getElementById("screenWindow");
  const surface = document.getElementById("screenPad");
  const exit = document.getElementById("screenExit");
  const status = document.getElementById("screenStatus");
  const main = document.querySelector("main");
  const canvas = document.getElementById("screenImage");
  const context = canvas.getContext("2d", { alpha: false });
  const portrait = matchMedia("(orientation: portrait)");
  const haptics = clickFeedback(surface, () => current().haptics);
  const encoder = new TextEncoder();
  let session;

  function hint(text, duration = 0) {
    if (!session) return;
    clearTimeout(session.tip);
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

  function close() {
    const s = session;
    if (!s) return;
    session = null;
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
    if (!document.hidden) document.getElementById("menu").focus({ preventScroll: true });
  }

  function open() {
    if (session || !enabled() || document.hidden) return;
    const s = (session = { live: false, started: performance.now() });
    const channel = current();
    function fail(reason = "offline") {
      if (s !== session) return;
      close();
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
      ws = s.socket = new WebSocket(
        (location.protocol === "https:" ? "wss://" : "ws://") + location.host + "/screen",
      );
      ws.binaryType = "arraybuffer";
    } catch {
      return fail();
    }
    function request() {
      if (session !== s) return;
      if (document.hidden) return close();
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
            }
            context.drawImage(bitmap, 0, 0);
          } finally {
            bitmap.close();
          }
          if (!s.live) hint("Swipe to move · Tap to click", 1900);
          s.live = true;
        } else {
          const state = JSON.parse(new TextDecoder().decode(bytes));
          if (state.error) return fail(state.error);
          if (state.waiting && s.live) {
            s.live = false;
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
  exit.onclick = close;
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
  return { open, close, reset, active: () => !!session };
}
