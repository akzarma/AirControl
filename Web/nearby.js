// Only a bundled, signed iOS page gets this bridge. Web origins always use
// the ordinary transport. No arbitrary addresses or JavaScript cross it.
const handler = location.protocol === "file:" && globalThis.webkit?.messageHandlers?.airNearby;
export const directID = handler && /^[\w-]{43}$/.test(globalThis.airNearbyID) ? globalThis.airNearbyID : "";
export const nearbyAction = (action) => handler.postMessage({ action });
export async function nearbyPacket(kind, body = "") {
  const result = await handler.postMessage({ kind, body });
  const text = atob(result);
  const data = new Uint8Array(text.length);
  for (let i = 0; i < text.length; i++) data[i] = text.charCodeAt(i);
  return data.buffer;
}

// Match the small subset used by the trackpad and screen viewer. Each
// stream has its own backpressure and cannot replay a command on recovery.
export class NearbyStream {
  constructor(path) {
    if (path !== "/pointer" && path !== "/screen") throw Error("unsupported");
    this.kind = path === "/pointer" ? 2 : 3;
    this.readyState = WebSocket.CONNECTING;
    this.bufferedAmount = 0;
    this.order = Promise.resolve();
    queueMicrotask(() => {
      if (this.readyState !== WebSocket.CONNECTING) return;
      this.readyState = WebSocket.OPEN;
      this.onopen?.();
    });
  }
  send(bytes) {
    if (this.readyState !== WebSocket.OPEN) return;
    this.bufferedAmount += bytes.byteLength;
    const request = nearbyPacket(this.kind, new TextDecoder().decode(bytes)).catch(() => null);
    this.order = this.order.then(async () => {
      const data = await request;
      this.bufferedAmount -= bytes.byteLength;
      if (this.readyState !== WebSocket.OPEN) return;
      if (!data) return this.close();
      this.onmessage?.({ data });
    });
  }
  close() {
    if (this.readyState === WebSocket.CLOSED) return;
    this.readyState = WebSocket.CLOSED;
    if (this.kind === 3) nearbyPacket(4).catch(() => {});
    queueMicrotask(() => this.onclose?.());
  }
}
