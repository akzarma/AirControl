// Simulate the installed tailnet origin without binding the user's VPN port.
// Browser tests exercise the real ciphertext, clock and pointer over loopback.
import assert from "node:assert/strict";
import { x25519 } from "@noble/curves/ed25519.js";

const vpn = "https://studio.tail123.ts.net:8430";
const home = "https://home.lancert.dev:8429";
const hotel = "https://hotel.lancert.dev:8429";
const bonjour = "https://studio.local:8428";
globalThis.location = new URL(vpn);
let data;
globalThis.localStorage = {
  getItem: () => data,
  setItem: (_, value) => { data = value; },
  removeItem: () => { data = undefined; },
};
const { Channel } = await import("../Web/transport.js");
const key = () => Buffer.from(x25519.getPublicKey(crypto.getRandomValues(new Uint8Array(32))));
const mac = key();
const other = key();
const calls = [];
let routes;
globalThis.fetch = async (url) => {
  const { origin, pathname } = new URL(url);
  assert.equal(pathname, "/hello");
  const target = routes.get(origin);
  calls.push(["hello", origin]);
  if (!target) throw Error("unreachable");
  if (target.delay) await new Promise((resolve) => setTimeout(resolve, target.delay));
  return Response.json({ v: 1, key: (target.other ? other : mac).toString("base64"),
    salt: btoa("fixture"), clock: 45 });
};
Channel.prototype.call = async function(op, args, origin = this.origin) {
  calls.push([op, origin]);
  assert.equal(op, "state");
  return routes.get(origin);
};
const state = {
  name: "Mac", homeHost: "home.lancert.dev", bonjourHost: "studio.local",
  awayHost: location.hostname, awayState: "ready",
};
async function connect(expected) {
  const channel = new Channel();
  const reply = await channel.open(undefined, true);
  assert.equal(channel.origin, expected);
  assert.equal(channel.host, mac.toString("base64url"));
  channel.learnRoutes(reply);
  return channel;
}

// Migrate a private install without trusting the old, untested home hint.
data = JSON.stringify({ host: mac.toString("base64url"), secret: key().toString("base64"),
  wifi: state.homeHost, home: "stale.lancert.dev", bonjour: "wrong.local.example",
  networks: ["other.lancert.dev.example", "bad.local:443"] });
// A pre-Bonjour installation may have never seen its local hostname. The
// Mac still has to prove the saved key and confirm the guessed name.
const legacy = data;
routes = new Map([[bonjour, { ...state, bonjourHost: "wrong.local" }]]);
await assert.rejects(new Channel().open(undefined, true));
routes = new Map([[bonjour, state]]);
await connect(bonjour);
assert.equal(JSON.parse(data).bonjour, "studio.local");
assert(calls.every(([, origin]) => [home, bonjour, vpn].includes(origin)));
calls.length = 0;
data = legacy;
routes = new Map([[home, state]]);
await connect(home);
assert.deepEqual(calls.splice(0), [["hello", home], ["state", home]]);

// Wi-Fi changed, no VPN. Do not send a state request to a different Mac.
const travel = { ...state, awayHost: undefined, wifiClientHost: location.hostname,
  homeHost: "hotel.lancert.dev" };
routes = new Map([[home, { other: true }], [bonjour, travel]]);
await connect(bonjour);
assert(!calls.some(([op, origin]) => op === "state" && origin === home));
routes = new Map([[hotel, travel]]);
await connect(hotel);
assert.deepEqual(JSON.parse(data).networks, [travel.homeHost, state.homeHost]);

// Late and mismatched replies cannot replace the working path.
routes = new Map([[hotel, { ...travel, delay: 260 }], [vpn, state]]);
const active = await connect(vpn);
await new Promise((resolve) => setTimeout(resolve, 300));
assert.equal(active.origin, vpn);
routes = new Map([[home, { ...state, awayHost: "another.tail123.ts.net" }]]);
active.retryWiFiAt = 0;
assert.equal(await active.preferWiFi(state, () => true), false);
assert.equal(active.origin, vpn);
routes.set(home, state);
active.retryWiFiAt = 0;
assert.equal(await active.preferWiFi(state, () => true), true);
assert.equal(active.origin, home);
routes.clear();
await assert.rejects(new Channel().open(undefined, true));
assert.equal(JSON.parse(data).host, mac.toString("base64url"));
routes.set(home, state);
await connect(home);
assert(calls.every(([op, origin]) => ["hello", "state"].includes(op) &&
  [home, hotel, vpn, bonjour].includes(origin)));
console.log("PASS · private PWA migration, new Wi-Fi, VPN offline, stale identity, route races and retry");

// A private Home Screen installation can use the local link with no VPN,
// no valid public DNS record and no Voice certificate. Exercise fallback
// and return with the same saved identity without contacting real hosts.
const { LocalWiFi, savedWiFi, pinsFor } = await import("../Web/wifi.js");
const period = 12 * 86400000;
const route = {
  name: "aircontrol-abcde12345abcde12345.local", bonjour: "studio.local",
  first: Math.floor(Date.now() / period), stamp: "a".repeat(24),
  hashes: crypto.getRandomValues(Buffer.alloc(160 * 32)).toString("base64"),
};
assert(!savedWiFi({ ...route, name: "aircontrol-abcde12345abcde12345.local.test" }));
assert(!savedWiFi({ ...route, hashes: "" }));
assert.equal(pinsFor(route, (route.first + 1) * period).length, 3);
assert.equal(pinsFor(route, (route.first + 190) * period).length, 0);
const stable = "https://" + route.name + ":8431";
const open = new Set();
globalThis.WebTransport = class {
  constructor(url, options) {
    assert.equal(new URL(url).pathname, "/wifi");
    assert(options.serverCertificateHashes.length);
    this.ready = Promise.resolve();
    this.closed = new Promise(resolve => this.finish = resolve);
    open.add(this);
  }
  close() { open.delete(this); this.finish(); }
  async createBidirectionalStream() { throw Error("offline"); }
};
LocalWiFi.prototype.packet = function() { return fetch(this.origin + "/hello"); };
const saved = JSON.parse(data);
routes = new Map([[home, { ...state, wifiRoute: route }]]);
await connect(home);
assert.equal(JSON.parse(data).wifiRoute.stamp, route.stamp);
calls.length = 0;
routes = new Map([[stable, { name: "Mac", awayState: "off" }]]);
const direct = await connect(stable);
assert.deepEqual(calls.splice(0), [["hello", stable], ["state", stable]]);
assert.equal(open.size, 1);
routes = new Map([[vpn, state]]);
await direct.open(undefined, true);
assert.equal(direct.origin, vpn);
assert.equal(open.size, 0);
routes = new Map([[stable, state]]);
direct.retryWiFiAt = 0;
assert(await direct.preferWiFi(state, () => true));
assert.equal(direct.origin, stable);
assert.equal(JSON.parse(data).host, saved.host);
assert.equal(JSON.parse(data).secret, saved.secret);
// When the transport goes away before it opens a stream, WebSocket clients
// still need a close event with a code to finish their disconnect handlers.
const lost = direct.socket("/sharing");
const event = await new Promise(resolve => { lost.onclose = resolve; });
assert.equal(event?.type, "close");
assert.equal(typeof event.code, "number");
assert.equal(lost.readyState, WebSocket.CLOSED);
direct.closeLocal();
assert.equal(open.size, 0);
console.log("PASS · saved Tailscale icon uses Bonjour alone, falls back, then returns without pairing");
