// The socket is warmed when a paired page opens. Never wait for the previous
// packet on a normal swipe. Bound the queue and drop old input on reconnect.
const encode = new TextEncoder();
export class PointerLink {
  constructor(error) {
    this.error = error;
    this.pending = [];
    this.retryAt = 0;
    this.last = 0;
    this.ready = false;
  }
  open(channel) {
    if (this.socket || performance.now() < this.retryAt || document.hidden) return;
    this.channel = channel;
    const ws = new WebSocket("ws://" + location.host + "/pointer");
    this.socket = ws;
    ws.binaryType = "arraybuffer";
    ws.onopen = () => {
      if (this.socket !== ws) return;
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
        this.close();
        this.error(reply.error);
        return;
      }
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
    clearInterval(this.clock);
    const ws = this.socket;
    this.socket = null;
    this.ready = false;
    this.pending = [];
    ws?.close();
  }
  send(op, extra) {
    if (
      this.socket?.readyState !== WebSocket.OPEN ||
      this.socket.bufferedAmount > 2048 ||
      this.pending.length >= 10
    )
      return false;
    this.last = performance.now();
    const packet = this.channel.pack(op, extra);
    this.pending.push({ ...packet, at: this.last });
    this.socket.send(encode.encode(packet.body));
    return true;
  }
}

export function trackpad(area, link, authorize, speed, notice) {
  let points = new Map();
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
    if (link.send(fingers === 1 ? "move" : "scroll", { x, y })) {
      sentAt = performance.now();
      dx -= Math.round(dx);
      dy -= Math.round(dy);
    } else if (points.size) frame = requestAnimationFrame(flush);
  }
  function clear() {
    cancelAnimationFrame(frame);
    frame = null;
    points.clear();
    dx = dy = fingers = 0;
    end = false;
    area.classList.remove("tracking");
  }
  function click(secondary) {
    if (!link.send(secondary ? "secondary" : "click")) notice("Trackpad is reconnecting. Tap again.");
  }
  function locate(e) {
    const r = area.getBoundingClientRect();
    spot.style.transform = "translate3d(" + (e.clientX - r.left) + "px," + (e.clientY - r.top) + "px,0)";
  }
  area.oncontextmenu = (e) => e.preventDefault();
  area.onpointerdown = (e) => {
    if (e.button !== 0) return;
    e.preventDefault();
    if (!authorize()) return;
    if (!points.size) {
      clear();
      moved = false;
      began = performance.now();
    }
    if (end || points.size >= 2) {
      clear();
      return;
    }
    area.setPointerCapture(e.pointerId);
    points.set(e.pointerId, { x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY });
    fingers = points.size;
    dx = dy = 0;
    locate(e);
    area.classList.add("tracking");
  };
  area.onpointermove = (e) => {
    const p = points.get(e.pointerId);
    if (!p || end) return;
    if (!moved && Math.hypot(e.clientX - p.startX, e.clientY - p.startY) < 2.5) return;
    moved = true;
    const x = e.clientX - p.x,
      y = e.clientY - p.y;
    p.x = e.clientX;
    p.y = e.clientY;
    // Small movements are precise. A flick can cross a large external display.
    const gain = fingers === 1 ? speed() * (1.15 + Math.min(4.65, Math.hypot(x, y) * 0.19)) : 1.35;
    dx += x * gain;
    dy += y * gain;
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
    if (!moved && performance.now() - began < 375) click(fingers === 2);
    clear();
  };
  area.onpointercancel = clear;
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
