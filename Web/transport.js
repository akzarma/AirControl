import { x25519 } from "@noble/curves/ed25519.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { chacha20poly1305 } from "@noble/ciphers/chacha.js";

const utf = (s) => new TextEncoder().encode(s);
const b64 = (bytes) => btoa(String.fromCharCode(...bytes));
const bytes = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
const join = (...args) => new Uint8Array(args.flatMap((a) => Array.from(a)));
const random = (count) => crypto.getRandomValues(new Uint8Array(count));
const store = "aircontrol.identity.v1";

export class Channel {
  constructor() {
    let old;
    try {
      const saved = JSON.parse(localStorage.getItem(store));
      if (saved?.secret && bytes(saved.secret).length === 32 && /^[\w-]{43}$/.test(saved.host)) old = saved;
    } catch {}
    this.privateKey = old ? bytes(old.secret) : random(32);
    this.key = x25519.getPublicKey(this.privateKey);
    this.savedHost = old?.host;
    this.name = old?.name;
    this.speed = old?.speed ?? 1;
    this.haptics = old?.haptics !== false;
    this.trusted = Boolean(this.savedHost && !old.pending);
    this.persistent = true;
    this.nearby = [];
  }
  // Save the requesting key before the Mac approves it. A lost response,
  // reload or suspended Safari tab must not strand a saved approval.
  stage() {
    if (this.savedHost) return;
    this.savedHost = this.host;
    this.save();
  }
  remember(name) {
    this.name = name;
    this.savedHost = this.host;
    this.trusted = true;
    this.save();
  }
  save() {
    try {
      localStorage.setItem(
        store,
        JSON.stringify({
          host: this.savedHost,
          name: this.name,
          pending: !this.trusted,
          speed: this.speed,
          haptics: this.haptics,
          secret: b64(this.privateKey),
        }),
      );
      this.persistent = true;
    } catch {
      this.persistent = false;
    }
  }
  remove() {
    try {
      localStorage.removeItem(store);
    } catch {}
    this.trusted = false;
    this.savedHost = undefined;
    this.name = undefined;
  }
  async hello(expectedKey) {
    const response = await fetch("/hello", {
      cache: "no-store",
      redirect: "error",
      signal: AbortSignal.timeout(3600),
    });
    if (!response.ok) throw Error("offline");
    const h = await response.json();
    if (h.v !== 1) throw Error("version");
    const host = h.key.replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
    if ((expectedKey && host !== expectedKey) || (this.savedHost && host !== this.savedHost))
      throw Error("changed");
    return { host, h };
  }
  async open(expectedKey) {
    const before = performance.now();
    const { host, h } = await this.hello(expectedKey);
    this.host = host;
    this.computer = h.name || location.hostname;
    this.nearby = h.nearby || [];
    this.ui = h.ui;
    const secret = x25519.getSharedSecret(this.privateKey, bytes(h.key));
    const context = join(utf("AirControl/v1"), bytes(h.key), this.key);
    const derive = (dir) => hkdf(sha256, secret, bytes(h.salt), join(context, utf(dir)), 32);
    this.out = derive("command");
    this.incoming = derive("reply");
    this.offset = h.clock - (before + performance.now()) / 2000;
  }
  pack(op, extra = {}) {
    const nonce = random(12);
    const t = this.offset + performance.now() / 1000;
    const msg = utf(JSON.stringify({ op, t, ...extra }));
    const box = join(nonce, chacha20poly1305(this.out, nonce).encrypt(msg));
    const body = JSON.stringify({ key: b64(this.key), box: b64(box) });
    return { nonce, body, key: this.incoming };
  }
  decrypt(buffer, { key, nonce }) {
    const packed = new Uint8Array(buffer);
    return chacha20poly1305(key, packed.subarray(0, 12), nonce).decrypt(packed.subarray(12));
  }
  unpack(buffer, packet) {
    return JSON.parse(new TextDecoder().decode(this.decrypt(buffer, packet)));
  }
  async call(op, extra = {}) {
    const packet = this.pack(op, extra);

    const r = await fetch("/control", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: packet.body,
      cache: "no-store",
      credentials:
        op === "prepareInstall" || (op === "pair" && extra.confirmation === "home") ? "same-origin" : "omit",
      redirect: "error",
      signal: AbortSignal.timeout(3200),
    });
    if (!r.ok) throw Error(r.status === 429 ? "busy" : "refresh");
    return this.unpack(await r.arrayBuffer(), packet);
  }
}
