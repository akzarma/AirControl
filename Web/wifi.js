// One saved Mac, two names on the local link. These public certificate
// fingerprints arrive inside the authenticated state response. They never
// come from an unauthenticated /hello or from a service on the internet.
const slotMS = 12 * 86400000;
export function savedWiFi(value) {
  if (!value || !/^aircontrol-[0-9a-f]{20}\.local$/.test(value.name) ||
      !/^[0-9a-f]{24}$/.test(value.stamp) || !Number.isSafeInteger(value.first) ||
      typeof value.hashes !== "string" || value.hashes.length !== 6828) return;
  try {
    if (atob(value.hashes).length !== 160 * 32) return;
  } catch { return; }
  return value;
}
export function localNames(route) {
  if (!route || typeof WebTransport !== "function") return [];
  return [route.name, route.bonjour].filter((name) =>
    typeof name === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local$/.test(name));
}
export function pinsFor(route, now = Date.now()) {
  const i = Math.floor(now / slotMS) - route.first;
  const pins = Uint8Array.from(atob(route.hashes), (ch) => ch.charCodeAt(0));
  // Cover either side of a UTC rotation without trusting an arbitrary leaf.
  return [i, i - 1, i + 1].filter((n) => n >= 0 && n < pins.length / 32)
    .map((n) => ({ algorithm: "sha-256", value: pins.slice(32 * n, 32 * (n + 1)).buffer }));
}

function frame(bytes, type) {
  const offset = type == null ? 0 : 1;
  const data = new Uint8Array(offset + 4 + bytes.byteLength);
  if (offset) data[0] = type;
  new DataView(data.buffer).setUint32(offset, bytes.byteLength);
  data.set(new Uint8Array(bytes.buffer ?? bytes, bytes.byteOffset ?? 0, bytes.byteLength), offset + 4);
  return data;
}
function deadline(work, ms, abort) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => {
      reject(Error("offline"));
      abort();
    }, ms);
  });
  return Promise.race([work, timeout]).finally(() => clearTimeout(timer));
}
export class LocalWiFi {
  constructor(origin, route) {
    if (!localNames(route).some((name) => origin === "https://" + name + ":8431")) throw Error("offline");
    const pins = pinsFor(route);
    if (!pins.length) throw Error("offline");
    this.origin = origin;
    this.transport = new WebTransport(origin + "/wifi", { serverCertificateHashes: pins });
    this.transport.closed.then(() => this.ended = true, () => this.ended = true);
  }
  async open() {
    await deadline(this.transport.ready, 2400, () => this.close());
  }
  close() {
    if (this.ended) return;
    this.ended = true;
    try { this.transport.close(); } catch {}
  }
  packet(body = null, timeout = 3500) {
    return deadline(this.request(body), timeout, () => this.close());
  }
  async request(body) {
    const stream = await this.transport.createBidirectionalStream();
    const writer = stream.writable.getWriter();
    await writer.write(body === null ? Uint8Array.of(0) : frame(new TextEncoder().encode(body), 1));
    writer.close().catch(() => {});
    const reader = stream.readable.getReader(), chunks = [];
    let size = 0;
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      if ((size += value.byteLength) > 4194306) {
        this.close();
        throw Error("offline");
      }
      chunks.push(value);
    }
    if (size < 2) throw Error("offline");
    const data = new Uint8Array(size);
    let offset = 0;
    for (const chunk of chunks) {
      data.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return new Response(data.subarray(2), { status: new DataView(data.buffer).getUint16(0) });
  }
  socket(path) {
    return new WiFiSocket(this.transport, path);
  }
}

// Preserve WebSocket message boundaries on a reliable bidirectional stream.
// A closed stream never migrates pending input onto another connection.
class WiFiSocket {
  constructor(transport, path) {
    this.readyState = WebSocket.CONNECTING;
    this.protocol = "";
    this.bufferedAmount = 0;
    this.binaryType = "arraybuffer";
    this.onopen = this.onmessage = this.onerror = this.onclose = null;
    this.run(transport, path).catch(() => this.close());
  }
  async run(transport, path) {
    const type = ["/pointer", "/screen", "/voice", "/sharing"].indexOf(path) + 2;
    if (type < 2) throw Error("unsupported");
    const stream = await transport.createBidirectionalStream();
    const writer = this.writer = stream.writable.getWriter();
    const reader = this.reader = stream.readable.getReader();
    if (this.readyState === WebSocket.CLOSED) return this.dispose();
    await writer.write(Uint8Array.of(type));
    if (this.readyState === WebSocket.CLOSED) return;
    this.readyState = WebSocket.OPEN;
    this.onopen?.();
    let data = new Uint8Array(4), offset = 0, header = true;
    while (this.readyState === WebSocket.OPEN) {
      const { value, done } = await reader.read();
      if (done) return this.close();
      for (let i = 0; i < value.byteLength && this.readyState === WebSocket.OPEN;) {
        const take = Math.min(value.byteLength - i, data.length - offset);
        data.set(value.subarray(i, i + take), offset);
        i += take;
        offset += take;
        if (offset < data.length) continue;
        if (header) {
          const size = new DataView(data.buffer).getUint32(0);
          if (!size || size > 4194304) return this.close();
          data = new Uint8Array(size);
        } else {
          this.onmessage?.({ data: data.buffer });
          data = new Uint8Array(4);
        }
        header = !header;
        offset = 0;
      }
    }
  }
  send(bytes) {
    if (this.readyState !== WebSocket.OPEN) return;
    const size = bytes.byteLength;
    if (!size || size > 65536 || this.bufferedAmount > 262144) return this.close();
    this.bufferedAmount += size;
    this.writer.write(frame(bytes)).catch(() => this.close()).finally(() => this.bufferedAmount -= size);
  }
  dispose() {
    this.reader?.cancel().catch(() => {});
    this.writer?.close().catch(() => {});
  }
  close() {
    if (this.readyState === WebSocket.CLOSED) return;
    this.readyState = WebSocket.CLOSED;
    this.dispose();
    // The Apple sign-in client reads the close code, even on a lost stream.
    queueMicrotask(() => this.onclose?.(new CloseEvent("close")));
  }
}
