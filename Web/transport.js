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
    if (wifi && (reply.homeHost !== wifi || reply.awayHost !== location.hostname))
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
    if (this.wifi && this.wifi !== host) {
      this.wifi = undefined;
      this.save();
    }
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
      signal: AbortSignal.timeout(3600),
    });
    if (!response.ok) throw Error("offline");
    const h = await response.json();
    if (h.v !== 1) throw Error("version");
    const host = h.key.replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
    if ((expectedKey && host !== expectedKey) || (this.savedHost && host !== this.savedHost))
      throw Error("changed");
    return { host, h, origin, started };
  }
  async route(expectedKey, preferLocal) {
    const wifi = tailnetPage ? this.wifi : this.home;
    if (!this.trusted || !this.awayOrigin ||
        (tailnetPage && (!preferLocal || !wifi || performance.now() < this.retryWiFiAt)))
      return this.hello(expectedKey, location.origin);
    const home = wifi ? "https://" + wifi + ":8429" : location.origin;
    const local = this.hello(expectedKey, home);
    // Give Wi-Fi a head start, then race a slow or unreachable home address.
    // Only this read-only handshake can be duplicated, never a user action.
    let timer;
    try {
      const first = await Promise.race([
        local.catch(() => null),
        new Promise((resolve) => (timer = setTimeout(resolve, tailnetPage ? 90 : 300))),
      ]);
      if (first) return first;
      return await Promise.any([local, this.hello(expectedKey, this.awayOrigin)]);
    } catch (error) {
      throw error.errors?.find((e) => e.message === "changed") || error;
    } finally {
      clearTimeout(timer);
    }
  }
  async open(expectedKey, preferLocal = false) {
    this.establish(await this.route(expectedKey, preferLocal));
    if (tailnetPage && !this.usingAway) {
      try {
        return (await this.checkRoute(this.origin, this.wifi)).reply;
      } catch {
        // A reachable hello alone can't prove the LAN accepts this device.
        this.failedWiFi();
        this.establish(await this.hello(expectedKey, location.origin));
      }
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
  async call(op, extra = {}, origin = this.origin) {
    const packet = this.pack(op, extra);

    const r = await fetch(origin + "/control", {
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
