// A foreground reconnect must not inherit a frozen request or the delay
// caused by a failed download on the previous network.
import assert from "node:assert/strict";

const installed = "a".repeat(24);
const next = "b".repeat(24);
globalThis.location = new URL("https://studio.tail123.ts.net:8430/?home=1");
globalThis.document = {
  hidden: false,
  querySelector: () => ({ content: installed }),
};
globalThis.matchMedia = () => ({ matches: false });
globalThis.window = { caches: {} };
Object.defineProperty(navigator, "serviceWorker", { value: { controller: {} } });

const { updates } = await import("../Web/startup.js");
const requests = [];
let fallback = 0;
const channel = {
  host: "studio", savedHost: "studio", trusted: true, persistent: true,
  call(op, args) {
    assert.equal(op, "uiPackage");
    assert.equal(args.target, next);
    return new Promise((_, reject) => requests.push(() => reject(Error("stalled"))));
  },
  async hello() { ++fallback; throw Error("offline"); },
};
const updater = updates(() => channel, () => true);
const frozen = updater.check(next);
assert.equal(requests.length, 1);
updater.reconnected();
const retry = updater.check(next);
assert.equal(requests.length, 2);
requests[0]();
await frozen;
assert.equal(fallback, 0, "stale download must not contact the old address");
requests[1]();
assert.equal(await retry, "Retrying automatically");
assert.equal(fallback, 1);
assert.equal(await updater.check(next), undefined, "same route should back off");
updater.reconnected();
const fresh = updater.check(next);
assert.equal(requests.length, 3, "new connection should start immediately");
requests[2]();
await fresh;
assert.equal(await updater.check(installed), "Up to date");
console.log("PASS · suspended downloads, retry delay and foreground recovery");
