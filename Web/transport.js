import { x25519 } from "@noble/curves/ed25519.js";
import { directID, nearbyPacket, NearbyStream } from "./nearby.js";
import { LocalWiFi, localNames, savedWiFi } from "./wifi.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { chacha20poly1305 } from "@noble/ciphers/chacha.js";

const utf = (s) => new TextEncoder().encode(s);
const b64 = (bytes) => btoa(String.fromCharCode(...bytes));
const bytes = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
const join = (...args) => new Uint8Array(args.flatMap((a) => Array.from(a)));
const random = (count) => crypto.getRandomValues(new Uint8Array(count));
const store = directID ? "aircontrol.nearby.v1." + directID : "aircontrol.identity.v1";

export const isAwayHost = (name) =>
  typeof name === "string" && /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.){2}ts\.net$/.test(name);
const isHomeHost = (name) =>
  typeof name === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.lancert\.dev$/.test(name);
const isBonjourHost = (name) =>
  typeof name === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local$/.test(name);
const directOrigin = (name) =>
  isHomeHost(name) ? "https://" + name + ":8429" : isBonjourHost(name) ? "https://" + name + ":8428" : "";
const recentNetworks = (names) => [...new Set(names.filter(isHomeHost))].slice(0, 3);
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
    // Only migrate the verified "wifi" field on private installations.
    // Older versions wrote unverified hints into "home" on that origin.
    this.retryWiFiAt = 0;
    this.networks = [];
    if (secure && this.trusted) {
      this.wifiRoute = savedWiFi(old.wifiRoute);
      if (!tailnetPage && isAwayHost(old?.away)) this.away = old.away;
      const previous = tailnetPage ? old.wifi : isHomeHost(location.hostname) && old.home;
      this.networks = recentNetworks([previous, ...(Array.isArray(old.networks) ? old.networks : [])]);
      if (isBonjourHost(old.bonjour)) this.bonjour = old.bonjour;
      else if (tailnetPage) {
        // Older icons have only a Tailscale name and a stale Wi-Fi lease.
        // Try its exact local label, still requiring trusted TLS, the saved
        // Mac identity and its authenticated declaration of the local name.
        const local = location.hostname.split(".")[0] + ".local";
        if (isBonjourHost(local)) this.bonjour = local;
      }
      if (isHomeHost(old.advertised)) this.advertised = old.advertised;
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
          home: !tailnetPage ? this.networks[0] : undefined,
          wifi: tailnetPage ? this.networks[0] : undefined,
          networks: this.networks,
          wifiRoute: this.wifiRoute,
          bonjour: this.bonjour,
          advertised: this.advertised,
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
    this.closeLocal();
    this.wifiRoute = undefined;
    try {
      localStorage.removeItem(store);
    } catch {}
    this.trusted = false;
    this.savedHost = undefined;
    this.away = undefined;
    this.networks = [];
    this.bonjour = undefined;
    this.advertised = undefined;
    this.origin = location.origin;
    this.name = undefined;
  }
  // Only a decrypted reply from the saved Mac may advertise its fallback.
  learnRoutes(state) {
    if (!secure || !this.trusted || this.host !== this.savedHost) return;
    const name = tailnetPage || state.awayState === "off" ? undefined :
      isAwayHost(state.awayHost) ? state.awayHost : this.away;
    // Keep a stable mDNS route through DHCP and router changes. Safari must
    // already trust the Mac's local certificate for that route to work.
    const bonjour = isBonjourHost(state.bonjourHost) ? state.bonjourHost : this.bonjour;
    // The phone may be suspended before it finishes testing a new lease.
    // Keep that hint separate from working routes until authentication.
    const advertised = isHomeHost(state.homeHost) ? state.homeHost : this.advertised;
    const direct = directOrigin(state.homeHost) === this.origin ? state.homeHost : undefined;
    const route = savedWiFi(state.wifiRoute) ?? this.wifiRoute;
    if (name !== this.away || bonjour !== this.bonjour || advertised !== this.advertised ||
        route !== this.wifiRoute || (direct && direct !== this.networks[0])) {
      if (advertised !== this.advertised || bonjour !== this.bonjour || route !== this.wifiRoute)
        this.retryWiFiAt = 0;
      this.wifiRoute = route;
      this.away = name;
      this.bonjour = bonjour;
      this.advertised = advertised;
      if (direct) this.networks = recentNetworks([direct, ...this.networks]);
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
    if (directID) return new NearbyStream(path);
    if (this.localLink) return this.localLink.socket(path);
    return new WebSocket(this.origin.replace(/^http/, "ws") + path);
  }
  closeLocal() {
    this.localLink?.close();
    this.localLink = undefined;
    this.cancelRoutes?.();
    this.cancelRoutes = undefined;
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
    if (wifi && !this.localLink) {
      const host = isBonjourHost(wifi) ? reply.bonjourHost : reply.homeHost;
      if (host !== wifi || (tailnetPage && (reply.awayHost ?? reply.wifiClientHost) !== location.hostname))
        throw Error("unavailable");
    }
    const elapsed = Math.ceil(performance.now() - start);
    if (reply.pointer) {
      await new Promise((resolve, reject) => {
        const socket = this.localLink?.origin === origin ? this.localLink.socket("/pointer")
          : new WebSocket(origin.replace(/^https:/, "wss:") + "/pointer");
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
  // The app and its storage stay at the install URL. Only a paired Mac can
  // advertise a different route for the live controls and signed-in updates.
  async preferWiFi(state, idle) {
    if (!this.trusted || !this.usingAway || (tailnetPage && state.awayHost !== location.hostname)) return false;
    const routes = this.wifiCandidates([state.homeHost, state.bonjourHost]);
    // A Mac that is waking or changing interfaces may briefly have no LAN
    // address to advertise. Retain the verified route until its replacement
    // passes both checks. Every reconnect still checks the saved identity.
    if (!routes.size || this.checkingWiFi || performance.now() < this.retryWiFiAt || !idle())
      return false;
    this.checkingWiFi = true;
    try {
      const { next, reply } = await this.choose(this.savedHost, routes);
      if (!idle() || !this.usingAway) {
        next.localLink?.close();
        return false;
      }
      Object.assign(this, next);
      this.learnRoutes(reply);
      return true;
    } catch {
      // Stay on the working private connection while away from this LAN.
      this.retryWiFiAt = performance.now() + (this.wifiRoute ? 6500 : 15000);
      return false;
    } finally {
      this.checkingWiFi = false;
    }
  }
  failedWiFi() {
    if (!this.awayOrigin || this.usingAway) return false;
    this.retryWiFiAt = performance.now() + 10000;
    return true;
  }
  async hello(expectedKey, origin = this.origin) {
    const started = performance.now();
    const response = directID ? new Response(await nearbyPacket(0))
      : this.localLink?.origin === origin ? await this.localLink.packet() : await fetch(origin + "/hello", {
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
    if ((directID && host !== directID) || (expectedKey && host !== expectedKey) ||
        (this.savedHost && host !== this.savedHost))
      throw Error("changed");
    return { host, h, origin, started };
  }
  // A candidate has its own clock and derived keys. A late reply on the
  // losing route must never overwrite the live connection.
  async candidate(expectedKey, origin, wifi, links) {
    const next = Object.create(this);
    next.localLink = undefined;
    if (origin.endsWith(":8431")) {
      next.localLink = new LocalWiFi(origin, this.wifiRoute);
      links.add(next.localLink);
      await next.localLink.open();
    }
    next.establish(await next.hello(expectedKey, origin));
    const reply = wifi
      ? (await next.checkRoute(origin, wifi)).reply
      : await next.call("state");
    // Only the original origin can direct the user back to the Mac picker.
    if (!reply.name && (origin !== location.origin || reply.error !== "unpaired"))
      throw Error("unavailable");
    return { next, reply };
  }
  wifiCandidates(hosts) {
    const routes = new Map();
    for (const name of localNames(this.wifiRoute)) routes.set("https://" + name + ":8431", name);
    for (const host of hosts) {
      const origin = directOrigin(host);
      if (origin && origin !== location.origin) routes.set(origin, host);
    }
    return routes;
  }
  async open(expectedKey, preferLocal = false) {
    this.closeLocal();
    if (!secure || !this.trusted || !preferLocal) {
      this.establish(await this.hello(expectedKey, location.origin));
      return;
    }
    // Only the installation and routes learned from the paired Mac. Never
    // search a subnet, downgrade to HTTP, or race a pairing or a control.
    const local = this.wifiCandidates([this.advertised || this.networks[0], this.bonjour, ...this.networks]);
    const routes = this.awayOrigin && performance.now() < this.retryWiFiAt && !localNames(this.wifiRoute).length
      ? new Map([[this.awayOrigin, undefined], ...local]) : local;
    routes.set(location.origin);
    if (this.awayOrigin) routes.set(this.awayOrigin);
    const { next, reply } = await this.choose(expectedKey, routes);
    Object.assign(this, next);
    if (this.usingAway && routes.size > 1) this.retryWiFiAt = performance.now() + 3000;
    return reply;
  }
  async choose(expectedKey, routes) {
    this.cancelRoutes?.();
    const links = new Set();
    let cancelled = false;
    const cancel = this.cancelRoutes = () => {
      cancelled = true;
      for (const link of links) link.close();
    };
    const [[primary, wifi], ...alternates] = routes;
    const attempt = async (origin, name) => {
      try {
        if (cancelled) throw Error("offline");
        return await this.candidate(expectedKey, origin, name, links);
      } catch (error) {
        // A stale lease can now belong to somebody else. Only the original
        // installation address can signal a changed Mac identity.
        if (error.message === "changed" && origin !== location.origin) throw Error("unavailable");
        throw error;
      }
    };
    // Give the stable LAN name a short head start. Never race a user action.
    const first = attempt(primary, wifi);
    let timer, retry;
    try {
      const fast = !alternates.length ? await first : await Promise.race([
        first.catch(() => null),
        new Promise((resolve) => (timer = setTimeout(resolve, primary.endsWith(":8431") ? 220 : 90))),
      ]);
      const remaining = () => {
        const probes = [first, ...alternates.map(([origin, host]) => attempt(origin, host))];
        // A newly announced address may arrive after the first lookup.
        // Give it a fresh resolution while an older request is still asleep.
        if (primary.endsWith(":8431")) probes.push(new Promise((resolve, reject) => {
          retry = setTimeout(() => attempt(primary, wifi).then(resolve, reject), 1200);
        }));
        return Promise.any(probes);
      };
      const { next, reply } = fast || await remaining();
      if (cancelled) throw Error("offline");
      links.delete(next.localLink);
      return { next, reply };
    } catch (error) {
      throw error.errors?.find((e) => e.message === "changed") || error;
    } finally {
      clearTimeout(timer);
      clearTimeout(retry);
      if (this.cancelRoutes === cancel) this.cancelRoutes = undefined;
      cancel();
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
    if (secure && (op === "state" || op === "pair") && typeof WebTransport === "function")
      extra = { ...extra, wifiStamp: this.wifiRoute?.stamp || "" };
    const packet = this.pack(op, extra);

    const r = directID ? new Response(await nearbyPacket(1, packet.body))
      : this.localLink?.origin === origin
        ? await this.localLink.packet(packet.body,
          op === "uiPackage" ? 15000 : op === "type" ? 5500 : op === "state" ? 1300 : 3000)
        : await fetch(origin + "/control", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: packet.body,
      cache: "no-store",
      credentials:
        op === "prepareInstall" || (op === "pair" && extra.confirmation === "home") ? "same-origin" : "omit",
      redirect: "error",
      // A 4 KB edit can take several seconds while the Mac verifies each part.
      // Leave time for one status retry within the foreground check interval.
      signal: AbortSignal.timeout(op === "uiPackage" ? 15000 : op === "state" && extra.signInID ? 2400 :
        op === "state" || (op === "type" && extra.text) ? 5500 : 3200),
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
