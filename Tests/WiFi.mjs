import { Channel } from "../Web/transport.js";
import { LocalWiFi } from "../Web/wifi.js";

const note = message => webkit.messageHandlers.test.postMessage(message);
const check = (ok, text) => { if (!ok) throw Error(text); };
const step = action => new Promise(resolve => { window.next = resolve; note(action); });
const record = (c, path, op) => new Promise((resolve, reject) => {
  const socket = c.socket(path);
  const packet = c.pack(op);
  socket.onopen = () => socket.send(new TextEncoder().encode(packet.body));
  socket.onmessage = ({data}) => {
    try {
      const result = c.decrypt(data, packet);
      check(op === "screenFrame" ? result[0] === 255 : JSON.parse(new TextDecoder().decode(result)).ok,
        "No acknowledgement for " + path);
      resolve();
    } catch (e) { reject(e); }
    socket.close();
  };
  socket.onclose = () => reject(Error(path + " closed"));
});
async function run() {
  check(isSecureContext && typeof WebTransport === "function", "WebKit needs WebTransport support");
  const c = new Channel();
  await c.open();
  c.stage();
  check((await c.call("join", {device:"iPhone"})).ok, "join failed");
  const state = await c.call("state");
  c.remember(state.name);
  c.learnRoutes(state);
  const route = c.wifiRoute;
  check(route && new Channel().wifiRoute?.stamp === route.stamp, "route was not saved");
  note("Initial pairing saved");
  await step("disconnect");
  const origin = "https://" + route.name + ":8431";
  const wrong = new LocalWiFi(origin, { ...route, hashes: btoa("\x00".repeat(160 * 32)) });
  let accepted = false;
  try { await wrong.open(); accepted = true; } catch {} finally { wrong.close(); }
  check(!accepted, "wrong fingerprint accepted");
  note("Rejected mismatched fingerprint");
  const cached = new Channel();
  const connected = await cached.open(undefined, true);
  check(cached.localLink && connected.name === state.name && !connected.wifiRoute, "missing saved Mac");
  note("Recovered over " + (cached.origin === origin ? "stable alias" : "system Bonjour name"));
  await record(cached, "/pointer", "click");
  await record(cached, "/screen", "screenFrame");
  await record(cached, "/voice", "voiceStart");
  const bundle = await cached.call("uiPackage", {target: cached.ui});
  check(bundle?.files?.["/app.js"], "missing update package");
  note("Pointer, synthetic screen and voice, and UI download passed");
  await step("restart");
  const next = await cached.open(undefined, true);
  check(next.name === state.name && cached.localLink && cached.savedHost === c.savedHost, "lost pairing");
  cached.closeLocal();
  const waitForLevel = async target => {
    for (let i = 0; i < 180; i++) {
      check(document.querySelector("#pair").hidden, "asked to pick a Mac again");
      if (!document.querySelector("#remote").hidden &&
          document.querySelector("#soundLevel").textContent === target) return;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw Error("remote did not receive " + target + " " + document.visibilityState);
  };
  await import("../Web/main.js");
  await waitForLevel("47%");
  note("Full remote opened with the original endpoint unavailable");
  const start = performance.now();
  await step("handoff");
  // No reload, synthetic online event, button press or explicit connect.
  await waitForLevel("68%");
  note("Foreground remote recovered in " + Math.round(performance.now() - start) + " ms");
  note("complete");
}
run().catch(e => note("FAIL · " + e.message + " " + e.stack?.slice(0,350)));
