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

export const isAwayHost = (name) =>
  typeof name === "string" && /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.){2}ts\.net$/.test(name);
const isHomeHost = (name) =>
  typeof name === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.lancert\.dev$/.test(name);
const secure = location.protocol === "https:";
export const tailnetPage = secure && isAwayHost(location.hostname) && location.port === "8430";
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
    this.origin = location.origin;
    // Older private installs saved untested LAN hints in "home". Only use
    // a Wi-Fi route that passed both encrypted checks on this installation.
    this.retryWiFiAt = 0;
    if (tailnetPage && this.trusted && isHomeHost(old?.wifi)) this.wifi = old.wifi;
    if (secure && this.trusted && !tailnetPage) {
      if (isAwayHost(old?.away)) this.away = old.away;
      if (isHomeHost(location.hostname) && isHomeHost(old?.home)) this.home = old.home;
    }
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
          away: this.away,
          home: this.home,
          wifi: this.wifi,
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
    this.away = undefined;
    this.home = undefined;
    this.wifi = undefined;
    this.origin = location.origin;
    this.name = undefined;
  }
  // Only a decrypted reply from the saved Mac may advertise its fallback.
  learnAway(state) {
    if (!secure || !this.trusted || tailnetPage) return;
    if (!isAwayHost(state.awayHost) && state.awayState !== "off") return;
    const name = isAwayHost(state.awayHost) ? state.awayHost : undefined;
    const home = isHomeHost(location.hostname) && isHomeHost(state.homeHost)
      ? state.homeHost : undefined;
    if (name !== this.away || home !== this.home) {
      this.away = name;
      this.home = home;
      this.save();
    }
  }
  get awayOrigin() {
    if (tailnetPage) return location.origin;
    return this.away ? "https://" + this.away + ":8430" : "";
  }
  get usingAway() {
    return this.origin === this.awayOrigin;
  }
  socket(path) {
    return new WebSocket(this.origin.replace(/^http/, "ws") + path);
  }
  async checkAway() {
    return (await this.checkRoute(this.awayOrigin)).elapsed;
  }
  async checkRoute(origin, wifi) {
    if (!origin || !this.trusted) throw Error("unavailable");
    // A readable hello is insufficient. Verify an authenticated round trip
    // with this installation's key without touching the working LAN channel.
    const start = performance.now();
    const reply = await this.call("state", {}, origin);
    if (!reply.name || reply.error) throw Error("unavailable");
    if (wifi && (reply.homeHost !== wifi || (reply.awayHost ?? reply.wifiClientHost) !== location.hostname))
      throw Error("changed");
    const elapsed = Math.ceil(performance.now() - start);
    if (reply.pointer) {
      await new Promise((resolve, reject) => {
        const socket = new WebSocket(origin.replace(/^https:/, "wss:") + "/pointer");
        let packet;
        const done = (ok) => {
          clearTimeout(deadline);
          socket.onclose = socket.onerror = socket.onmessage = socket.onopen = null;
          socket.close();
          if (ok) resolve();
          else reject(Error("unavailable"));
        };
        const deadline = setTimeout(() => done(false), 4500);
        socket.binaryType = "arraybuffer";
        socket.onopen = () => {
          packet = this.pack("probe");
          socket.send(utf(packet.body));
        };
        socket.onclose = socket.onerror = () => done(false);
        socket.onmessage = (event) => {
          try {
            done(this.unpack(event.data, packet).ok === true);
          } catch {
            done(false);
          }
        };
      });
    }
    return { elapsed, reply };
  }
  // The app, pairing cookies and updates always live at the private URL.
  // Only a paired Mac can advertise a direct route for the live controls.
  async preferWiFi(state, idle) {
    if (!tailnetPage || !this.trusted || !this.usingAway) return false;
    const host = state.awayHost === location.hostname && isHomeHost(state.homeHost)
      ? state.homeHost : undefined;
    // A Mac that is waking or changing interfaces may briefly have no LAN
    // address to advertise. Retain the verified route until its replacement
    // passes both checks. Every reconnect still checks the saved identity.
    if (!host || this.checkingWiFi || performance.now() < this.retryWiFiAt || !idle())
      return false;
    this.checkingWiFi = true;
    const origin = "https://" + host + ":8429";
    try {
      await this.checkRoute(origin, host);
      if (!idle() || !this.usingAway) return false;
      this.wifi = host;
      this.save();
      this.origin = origin;
      return true;
    } catch {
      // Stay on the working private connection while away from this LAN.
      this.retryWiFiAt = performance.now() + 15000;
      return false;
    } finally {
      this.checkingWiFi = false;
    }
  }
  failedWiFi() {
    if (!tailnetPage || this.usingAway) return false;
    this.retryWiFiAt = performance.now() + 10000;
    return true;
  }
  async hello(expectedKey, origin = this.origin) {
    const started = performance.now();
    const response = await fetch(origin + "/hello", {
      cache: "no-store",
      redirect: "error",
      // A cold VPN or cellular radio can take several seconds to wake. This
      // deadline is for a read-only handshake, never for a control.
      signal: AbortSignal.timeout(9500),
    });
    if (!response.ok) throw Error("offline");
    const h = await response.json();
    if (h.v !== 1) throw Error("version");
    const host = h.key.replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
    if ((expectedKey && host !== expectedKey) || (this.savedHost && host !== this.savedHost))
      throw Error("changed");
    return { host, h, origin, started };
  }
  // A candidate has its own clock and derived keys. A late reply on the
  // losing route must never overwrite the live connection.
  async candidate(expectedKey, origin) {
    const next = Object.create(this);
    next.establish(await this.hello(expectedKey, origin));
    const reply = tailnetPage && !next.usingAway
      ? (await next.checkRoute(origin, this.wifi)).reply
      : await next.call("state");
    // Only the original origin can direct the user back to the Mac picker.
    if (!reply.name && (origin !== location.origin || reply.error !== "unpaired"))
      throw Error("unavailable");
    return { next, reply };
  }
  async open(expectedKey, preferLocal = false) {
    const wifi = tailnetPage ? this.wifi : this.home;
    if (!this.trusted || !this.awayOrigin || (tailnetPage && (!preferLocal || !wifi))) {
      this.establish(await this.hello(expectedKey, location.origin));
      return;
    }
    const home = wifi ? "https://" + wifi + ":8429" : location.origin;
    // After a Wi-Fi failure give the private path a head start, without
    // excluding Wi-Fi if it has already recovered. Only read state and probe
    // the pointer here. Pairing, clicks, keystrokes and voice are never raced.
    const preferAway = performance.now() < this.retryWiFiAt;
    const first = this.candidate(expectedKey, preferAway ? this.awayOrigin : home);
    let timer;
    try {
      const fast = await Promise.race([
        first.catch(() => null),
        new Promise((resolve) => (timer = setTimeout(resolve, tailnetPage ? 90 : 300))),
      ]);
      const { next, reply } = fast || await Promise.any([
        first, this.candidate(expectedKey, preferAway ? home : this.awayOrigin),
      ]);
      Object.assign(this, next);
      if (this.usingAway) this.retryWiFiAt = performance.now() + 3000;
      return reply;
    } catch (error) {
      throw error.errors?.find((e) => e.message === "changed") || error;
    } finally {
      clearTimeout(timer);
    }
  }
  establish({ host, h, origin, started: before }) {
    this.origin = origin;
    this.host = host;
    this.computer = h.name || location.hostname;
    this.nearby = h.nearby || [];
    this.ui = h.ui;
    const secret = x25519.getSharedSecret(this.privateKey, bytes(h.key));
    const context = join(utf("AirControl/v1"), bytes(h.key), this.key);
    const derive = (dir) => hkdf(sha256, secret, bytes(h.salt), join(context, utf(dir)), 32);
    this.out = derive("command");
    this.incoming = derive("reply");
    const after = performance.now();
    this.clockRTT = after - before;
    this.offset = h.clock - (before + after) / 2000;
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
  async call(op, extra = {}, origin = this.origin) {
    const start = performance.now();
    const packet = this.pack(op, extra);

    const r = await fetch(origin + "/control", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: packet.body,
      cache: "no-store",
      credentials:
        op === "prepareInstall" || (op === "pair" && extra.confirmation === "home") ? "same-origin" : "omit",
      redirect: "error",
      // A 4 KB edit can take several seconds while the Mac verifies each part.
      signal: AbortSignal.timeout(op === "uiPackage" ? 15000 : op === "state" || (op === "type" && extra.text) ? 5500 : 3200),
    });
    if (!r.ok) throw Error(r.status === 429 ? "busy" : "refresh");
    const buffer = await r.arrayBuffer();
    const end = performance.now();
    const reply = this.unpack(buffer, packet);
    // Discard DNS, VPN and initial TLS setup latency from the stream clock.
    // Use a fresh authenticated sample from the current route only.
    if (op === "state" && origin === this.origin && packet.key === this.incoming &&
        Number.isFinite(reply.clock) && end - start <= Math.max(300, this.clockRTT)) {
      this.clockRTT = end - start;
      this.offset = reply.clock - (start + end) / 2000;
    }
    return reply;
  }
}
