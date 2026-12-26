// The socket is warmed when a paired page opens. Never wait for the previous
// packet on a normal swipe. Bound the queue and drop old input on reconnect.
const encode = new TextEncoder();
export class PointerLink {
  constructor(error, used) {
    this.used = used;
    this.error = error;
    this.pending = [];
    this.retryAt = 0;
    this.last = 0;
    this.ready = false;
  }
  open(channel) {
    if (this.socket || performance.now() < this.retryAt || document.hidden) return;
    this.channel = channel;
    const ws = channel.socket("/pointer");
    this.socket = ws;
    // WebKit can leave a socket connecting across a network change. The
    // normal heartbeat doesn't start until open, so bound this phase too.
    this.openTimer = setTimeout(() => {
      if (this.socket === ws) this.fail();
    }, 6500);
    ws.binaryType = "arraybuffer";
    ws.onopen = () => {
      if (this.socket !== ws) return;
      clearTimeout(this.openTimer);
      this.send("probe");
      this.clock = setInterval(() => {
        if (this.pending.length && performance.now() - this.pending[0].at > 1800) this.fail();
        else if (performance.now() - this.last > 8000) this.send("probe");
      }, 1000);
    };
    ws.onmessage = (event) => {
      if (this.socket !== ws) return;
      const packet = this.pending.shift();
      let reply;
      try {
        reply = channel.unpack(event.data, packet);
      } catch {
        this.fail();
        return;
      }
      if (reply.error) {
        if (packet.op === "screenKey" && reply.error !== "pointer") {
          this.screenReply?.(reply, packet, this.pending);
          return;
        }
        this.close();
        this.error(reply.error);
        return;
      }
      this.screenReply?.(reply, packet, this.pending);
      if (["click", "secondary", "dragStart"].includes(packet.op)) this.used();
      this.ready = true;
    };
    ws.onclose = () => {
      if (this.socket === ws) this.fail();
    };
    ws.onerror = () => {
      if (this.socket === ws) this.fail();
    };
  }
  fail() {
    this.close();
    this.retryAt = performance.now() + 900;
    this.error("reconnect");
  }
  close() {
    clearTimeout(this.openTimer);
    clearInterval(this.clock);
    const ws = this.socket;
    this.socket = null;
    this.ready = false;
    this.pending = [];
    ws?.close();
  }
  send(op, extra) {
    const ws = this.socket;
    if (ws?.readyState !== WebSocket.OPEN) return false;
    // A release goes behind any queued motion, even at the normal queue limit.
    if (op !== "dragEnd" && (ws.bufferedAmount > 2048 || this.pending.length >= 10)) return false;
    this.last = performance.now();
    const packet = this.channel.pack(op, extra);
    try {
      ws.send(encode.encode(packet.body));
    } catch {
      this.fail();
      return false;
    }
    this.pending.push({ ...packet, op, input: extra, at: this.last });
    return true;
  }
}

// Keep click feedback on the phone. The click packet never waits for animation
// or a host response. WebKit supplies its own tick for a direct switch tap.
export function clickFeedback(area, enabled) {
  const press = area.querySelector("input[switch]");
  const vibration = typeof navigator.vibrate === "function";
  const useSwitch =
    !vibration &&
    (navigator.maxTouchPoints > 0 || matchMedia("(pointer: coarse)").matches) &&
    "switch" in press;
  let acceptedUntil = 0;
  let release;
  // Short, sparse slider detents. Browsers without the Vibration API still
  // have a visual detent and WebKit can tick on a direct step-button tap.
  const levels = new WeakMap();
  let lastPulse = -Infinity;
  function levelStart(field) {
    levels.set(field, Number(field.value));
  }
  function pulse(value) {
    if (!enabled() || performance.now() - lastPulse < 115) return;
    lastPulse = performance.now();
    if (vibration) {
      try {
        navigator.vibrate(3 + Math.round(value * 0.04));
      } catch {}
    }
  }
  function level(field) {
    const previous = levels.get(field);
    const current = Number(field.value);
    if (previous === undefined) {
      levelStart(field);
      return;
    }
    if (Math.abs(previous - current) < 4 && current !== 100 && current > 1) return;
    levels.set(field, current);
    if (previous === current || !enabled()) return;
    if (current === 100 || current <= 1 || Math.floor(current / 20) !== Math.floor(previous / 20)) {
      pulse(current);
      const surface = field.matches(".levels button") ? field : field.parentElement;
      surface?.classList.add("detent");
      setTimeout(() => surface?.classList.remove("detent"), 90);
    }
  }
  function step(button, value) {
    if (useSwitch) {
      const input = document.createElement("input");
      input.type = "checkbox";
      input.setAttribute("switch", "");
      input.setAttribute("aria-hidden", "true");
      input.tabIndex = -1;
      input.className = "stepTouch";
      // The button has one accessible action. Its touch surface bubbles
      // one click to that same action. Never simulate a switch interaction.
      button.classList.add("tactile");
      button.append(input);
    }
    button.addEventListener("click", () => pulse(value()));
  }
  function sync() {
    press.hidden = !useSwitch || !enabled();
    press.disabled = press.hidden;
    for (const el of document.querySelectorAll(".stepTouch")) {
      el.hidden = !enabled() || el.parentElement.disabled;
      el.disabled = el.hidden;
    }
  }
  function reset() {
    acceptedUntil = 0;
  }
  function tick(secondary = false) {
    acceptedUntil = performance.now() + 360;
    clearTimeout(release);
    area.classList.add("pressed");
    release = setTimeout(() => area.classList.remove("pressed"), 110);
    if (enabled() && vibration) {
      try {
        navigator.vibrate(secondary ? 12 : 8);
      } catch {}
    }
  }
  // Swipes, rejected commands, and long presses are never treated as clicks.
  press.addEventListener("click", (e) => {
    e.stopPropagation();
    if (!enabled() || performance.now() > acceptedUntil) e.preventDefault();
    reset();
  });
  sync();
  return { sync, reset, tick, levelStart, level, step, supported: useSwitch || vibration };
}

export function trackpad(area, link, authorize, speed, notice, feedback, pinch, rotation, moveCursor) {
  const points = new Map();
  let twoFingerMode, gestureSocket;
  let touchSwipe;
  let lastTap, dragCandidate, dragDelay, dragSocket, dragHeartbeat;
  let fingers = 0,
    began = 0,
    moved = false,
    end = false,
    frame,
    dx = 0,
    dy = 0,
    last = 0,
    sentAt = 0;
  const spot = area.querySelector(".touch");
  const limit = (v) => Math.max(-512, Math.min(512, Math.round(v)));
  function sendPointer(op, extra) {
    return link.send(op, moveCursor ? { ...extra, screenCursor: true } : extra);
  }
  function releaseDrag() {
    clearTimeout(dragDelay);
    clearInterval(dragHeartbeat);
    dragCandidate = undefined;
    const socket = dragSocket;
    dragSocket = undefined;
    if (socket && socket === link.socket && !sendPointer("dragEnd") && link.socket === socket) {
      link.close();
    }
  }
  function startDrag() {
    clearTimeout(dragDelay);
    const socket = dragCandidate;
    dragCandidate = undefined;
    if (!link.ready || link.socket !== socket || !sendPointer("dragStart")) {
      clear();
      return false;
    }
    dragSocket = socket;
    feedback.tick();
    dragHeartbeat = setInterval(() => {
      if (dragSocket !== link.socket) clear();
      else sendPointer("dragMove", { x: 0, y: 0 });
    }, 700);
    return true;
  }
  function flush() {
    cancelAnimationFrame(frame);
    frame = null;
    if (performance.now() - last > 95) {
      dx = dy = 0;
      return;
    }
    const x = limit(dx),
      y = limit(dy);
    if (!x && !y) return;
    if (dragSocket && dragSocket !== link.socket) return clear();
    const op = dragSocket ? "dragMove" : fingers === 1 ? "move" : "scroll";
    if (sendPointer(op, { x, y })) {
      if (op !== "scroll") moveCursor?.(x, y);
      sentAt = performance.now();
      dx -= Math.round(dx);
      dy -= Math.round(dy);
    } else if (points.size) frame = requestAnimationFrame(flush);
  }
  function clear() {
    releaseDrag();
    cancelAnimationFrame(frame);
    frame = null;
    points.clear();
    twoFingerMode = undefined;
    gestureSocket = undefined;
    touchSwipe = undefined;
    lastTap = undefined;
    dx = dy = fingers = 0;
    end = false;
    area.classList.remove("tracking");
  }
  function click(secondary) {
    if (!sendPointer(secondary ? "secondary" : "click")) {
      notice("Trackpad is reconnecting. Tap again.");
      return false;
    }
    feedback.tick(secondary);
    return true;
  }
  // Invert the viewer rotation for both gestures and the touch indicator.
  function localCoordinates(x, y, width = 0, height = 0) {
    switch (rotation?.()) {
      case 90: return [y, width - x];
      case 180: return [width - x, height - y];
      default: return [x, y];
    }
  }
  function locate(e) {
    const r = area.getBoundingClientRect();
    const [x, y] = localCoordinates(e.clientX - r.left, e.clientY - r.top, r.width, r.height);
    spot.style.transform = "translate3d(" + x + "px," + y + "px,0)";
  }
  function swipeDirection(moves) {
    const [x, y] = moves.reduce(([x, y], [dx, dy]) => [x + dx, y + dy], [0, 0]);
    const horizontal = Math.abs(x) > Math.abs(y);
    const travel = horizontal ? x : y;
    const across = horizontal ? y : x;
    if (Math.abs(travel) < 36 * moves.length || Math.abs(travel) < Math.abs(across) * 1.5) return;
    const sign = Math.sign(travel);
    if (!moves.every(([dx, dy]) => {
      const along = sign * (horizontal ? dx : dy);
      return along >= 12 && Math.abs(horizontal ? dy : dx) <= along;
    })) return;
    return horizontal ? (sign < 0 ? "left" : "right") : (sign < 0 ? "up" : "down");
  }
  function sendSwipe(direction, socket) {
    if (socket === link.socket && sendPointer("swipe", { special: direction })) feedback.tick();
    else notice("Trackpad is reconnecting. Try the swipe again.");
  }
  // Touch events expose all contacts together on iPadOS. Claim multi-touch
  // on this surface before Safari treats it as an editing gesture.
  const localTouches = (event) => Array.from(event.touches).filter((touch) => area.contains(touch.target));
  area.addEventListener("touchstart", (event) => {
    const touches = localTouches(event);
    if (touches.length < 3) return;
    if (!touchSwipe) {
      if (end || twoFingerMode || !authorize()) return;
      clear();
      touchSwipe = { socket: link.socket };
    }
    if (event.cancelable) event.preventDefault();
    if (touches.length > 4) touchSwipe.done = true;
    if (!touchSwipe.done) touchSwipe.start = new Map(touches.map((touch) => [touch.identifier, touch]));
  }, { passive: false });
  area.addEventListener("touchmove", (event) => {
    if (!touchSwipe) return;
    if (event.cancelable) event.preventDefault();
    if (touchSwipe.done) return;
    const touches = localTouches(event);
    if (touches.length !== touchSwipe.start.size ||
        touches.some((touch) => !touchSwipe.start.has(touch.identifier))) return;
    const direction = swipeDirection(touches.map((touch) => {
      const start = touchSwipe.start.get(touch.identifier);
      return localCoordinates(touch.clientX - start.clientX, touch.clientY - start.clientY);
    }));
    if (!direction) return;
    touchSwipe.done = true;
    sendSwipe(direction, touchSwipe.socket);
  }, { passive: false });
  for (const type of ["touchend", "touchcancel"]) {
    area.addEventListener(type, (event) => {
      if (!touchSwipe) return;
      if (event.cancelable) event.preventDefault();
      if (localTouches(event).length) touchSwipe.done = true;
      else clear();
    }, { passive: false });
  }
  area.oncontextmenu = (e) => e.preventDefault();
  area.onpointerdown = (e) => {
    if (e.button !== 0 || end || touchSwipe) return;
    // Let a two-finger scroll or pinch finish if another finger brushes the pad.
    if (points.size === 2 && twoFingerMode) return;
    feedback.reset();
    if (!authorize()) {
      e.preventDefault();
      return;
    }
    if (e.target === area) e.preventDefault();
    if (!points.size) {
      const tap = lastTap;
      clear();
      gestureSocket = link.socket;
      moved = false;
      began = performance.now();
      if (e.pointerType === "touch" && tap && tap.socket === link.socket &&
          began - tap.at < 340 && Math.hypot(e.clientX - tap.x, e.clientY - tap.y) < 28) {
        dragCandidate = tap.socket;
        dragDelay = setTimeout(startDrag, 155);
      }
    }
    e.target.setPointerCapture(e.pointerId);
    points.set(e.pointerId, { x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY });
    fingers = points.size;
    if (fingers >= 2) {
      if (dragSocket) moved = true;
      releaseDrag();
      if (fingers >= 3 && (e.pointerType !== "touch" || fingers > 4)) end = true;
      for (const point of points.values()) {
        point.startX = point.x;
        point.startY = point.y;
      }
    }
    dx = dy = 0;
    locate(e);
    area.classList.add("tracking");
  };
  area.onpointermove = (e) => {
    const p = points.get(e.pointerId);
    if (!p || end) return;
    if (fingers >= 3) {
      if (e.cancelable) e.preventDefault();
      p.x = e.clientX;
      p.y = e.clientY;
      const direction = swipeDirection([...points.values()].map((finger) =>
        localCoordinates(finger.x - finger.startX, finger.y - finger.startY)));
      if (direction) {
        end = true;
        sendSwipe(direction, gestureSocket);
      }
      return;
    }
    if (fingers === 2 && !pinch && !twoFingerMode &&
        Math.hypot(e.clientX - p.startX, e.clientY - p.startY) < 5) return;
    if (!moved && Math.hypot(e.clientX - p.startX, e.clientY - p.startY) < (dragCandidate ? 5 : 2.5)) return;
    if (dragCandidate && !startDrag()) return;
    moved = true;
    if (e.cancelable) e.preventDefault();
    const x = e.clientX - p.x,
      y = e.clientY - p.y;
    const other = fingers === 2 && [...points.values()].find((point) => point !== p);
    if (other && pinch && twoFingerMode !== "scroll") {
      if (!twoFingerMode) {
        const startX = p.startX - other.startX, startY = p.startY - other.startY;
        const span = Math.hypot(startX, startY);
        const otherX = other.x - other.startX, otherY = other.y - other.startY;
        const pointX = e.clientX - p.startX, pointY = e.clientY - p.startY;
        const spread = Math.abs((pointX - otherX) * startX + (pointY - otherY) * startY)
          / Math.max(1, span);
        const travel = Math.hypot(pointX + otherX, pointY + otherY) / 2;
        if (span >= 14 && spread >= 7 && spread > travel * 1.5) twoFingerMode = "pinch";
        else if (travel >= 7) twoFingerMode = "scroll";
      }
      if (twoFingerMode !== "scroll") {
        if (twoFingerMode === "pinch") pinch(p, other, e);
        p.x = e.clientX;
        p.y = e.clientY;
        return;
      }
    }
    if (fingers === 2) twoFingerMode = "scroll";
    p.x = e.clientX;
    p.y = e.clientY;
    // Small movements are precise. A flick can cross a large external display.
    const gain = fingers === 1 ? speed() * (1.15 + Math.min(4.65, Math.hypot(x, y) * 0.19)) : 1.35;
    const [localX, localY] = localCoordinates(x, y);
    dx += localX * gain;
    dy += localY * gain;
    last = performance.now();
    // Send immediately at ordinary touch rates. Coalesce bursts between samples.
    if (last - sentAt >= 7.5) flush();
    else if (!frame) frame = requestAnimationFrame(flush);
    locate(e);
  };
  area.onpointerup = (e) => {
    if (!points.delete(e.pointerId)) return;
    if (!end) flush();
    end = true;
    if (points.size) return;
    const recordTap = !dragSocket && !dragCandidate && fingers === 1 && e.pointerType === "touch";
    const clicked = fingers <= 2 && !dragSocket && !moved && performance.now() - began < 375 && click(fingers === 2);
    clear();
    if (recordTap && clicked) lastTap = { x: e.clientX, y: e.clientY, at: performance.now(), socket: link.socket };
  };
  area.onpointercancel = () => { if (!touchSwipe) clear(); };
  area.onlostpointercapture = (e) => {
    if (points.has(e.pointerId)) clear();
  };
  area.onkeydown = (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      if (!e.repeat && authorize()) click(e.shiftKey);
    }
  };
  area.onclick = (e) => {
    if (e.detail === 0 && e.pointerType !== "touch" && authorize()) click(false);
  };
  return clear;
}
