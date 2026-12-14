// Isolate the prompt from Apple Screen Sharing. This test opens no sockets.
import assert from "node:assert/strict";
import { build } from "esbuild";

let client, stream, sends = 0, polls = 0;
globalThis.MockViewer = class extends EventTarget {
  constructor() {
    super();
    client = this;
    this._rfbAuthScheme = 30;
  }
  ready() {
    this.dispatchEvent(new CustomEvent("credentialsrequired", {
      detail: { types: ["username", "password"] },
    }));
  }
  sendCredentials(input) {
    sends++;
    this.input = { ...input };
  }
  disconnect() { this.closed = true; }
};
const { outputFiles } = await build({
  entryPoints: ["Web/sharing.js"], bundle: true, write: false, format: "esm",
  alias: { "@novnc/novnc": "data:text/javascript,export%20default%20globalThis.MockViewer" },
});
const { sharing } = await import("data:text/javascript;base64," + Buffer.from(outputFiles[0].contents).toString("base64"));
globalThis.location = new URL("https://example.invalid/");
globalThis.window = { isSecureContext: true };
globalThis.innerHeight = 844;
const ui = {
  sharing: { style: { setProperty() {} }, showModal() { this.open = true; }, close() { this.open = false; } },
  sharingLogin: {}, sharingPassword: { value: "", focus() {} }, sharingClose: {},
  sharingStatus: {}, unlockMac: {}, unlockHelp: {},
};
globalThis.document = { hidden: false, getElementById: id => ui[id], createElement: () => ({}) };
const channel = {
  trusted: true, savedHost: "mac", host: "mac", origin: location.origin,
  socket() { return stream = { close() {}, send() {} }; },
  pack: () => ({ body: "" }), unpack: () => ({ ok: true, account: "fixture" }),
};
const sheet = sharing(() => channel, () => polls++);
const state = { locked: true, pointer: true, screenView: true, unlock: true };
async function open() {
  sheet.update(state);
  await ui.unlockMac.onclick();
  stream.onopen();
  stream.onmessage({});
  assert.equal(client.viewOnly, true);
  assert.equal(ui.sharingPassword.value, "");
  assert.equal(ui.sharing.open, true);
}
function submit() {
  ui.sharingLogin.onsubmit({ preventDefault() {} });
}

// Return can arrive before the Mac is ready. Ignore a second submission.
await open();
ui.sharingPassword.value = "fixture-only";
submit();
submit();
assert.equal(sends, 0);
client.ready();
assert.equal(sends, 1);
assert.deepEqual(client.input, { username: "fixture", password: "fixture-only" });
assert.equal(ui.sharingPassword.value, "");
client.dispatchEvent(new Event("connect"));
assert(client.closed && sheet.active() && polls === 1);
sheet.update(state);
assert(sheet.active(), "Screen Sharing accepted the request but the console is still locked");
sheet.update({ ...state, locked: false });
assert(!sheet.active() && !ui.sharing.open);

// A revoked grant or dismissed sheet must cancel pending input.
await open();
ui.sharingPassword.value = "unused";
submit();
sheet.update({ ...state, unlock: false });
client.ready();
assert.equal(sends, 1);
assert.equal(ui.sharingPassword.value, "");
assert(!sheet.active() && client.closed);
await open();
client.ready();
ui.sharingPassword.value = "unused";
ui.sharingClose.onclick();
assert.equal(ui.sharingPassword.value, "");
assert.equal(sends, 1);

// A declined attempt must not retry or show an unlocked state.
await open();
client.ready();
ui.sharingPassword.value = "fixture-only";
submit();
client.dispatchEvent(new Event("securityfailure"));
client.dispatchEvent(new Event("disconnect"));
assert.match(ui.unlockHelp.textContent, /declined/);
assert(!sheet.active() && client.closed);
assert.equal(sends, 2);
assert.equal(polls, 1);
console.log("PASS · single submit, confirmed return, declined sign-in, cancellation and revocation");
