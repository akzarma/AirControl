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
    this.input = input;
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
  sharingTitle: {}, finishSignIn: { hidden: true }, endSignIn: { hidden: true },
  consolePreview: { replaceChildren() {}, addEventListener() {} },
  consoleSignIn: { hidden: true }, consoleKeyboard: { append() {} }, consoleReturn: {},
};
globalThis.document = { hidden: false, getElementById: id => ui[id],
  createElement: () => ({ setAttribute() {}, focus() {}, remove() {} }) };
const channel = {
  trusted: true, savedHost: "mac", host: "mac", origin: location.origin,
  socket() { return stream = { close() {}, send() {} }; },
  pack: () => ({ body: "" }), unpack: () => ({ ok: true, account: "fixture", signInID: "test-session" }),
};
const notices = [];
const sheet = sharing(() => channel, () => polls++, text => notices.push(text));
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
assert(!client.closed && sheet.active() && polls === 1);
assert.deepEqual(client.input, { username: "", password: "" });
assert.deepEqual(sheet.pollFields(), { signInID: "test-session" });
sheet.update(state);
assert(sheet.active(), "Screen Sharing accepted the request but the console is still locked");
assert(ui.finishSignIn.hidden);
sheet.update({ ...state, ...sheet.pollFields() });
await new Promise(resolve => setTimeout(resolve, 850));
assert(!ui.finishSignIn.hidden && ui.consoleSignIn.hidden && client.viewOnly);
ui.finishSignIn.onclick();
assert(!client.viewOnly && !ui.consoleSignIn.hidden && !client.closed);
assert.equal(sends, 1, "do not reuse credentials at the console");
sheet.update({ ...state, ...sheet.pollFields(), locked: false });
assert(sheet.active() && !ui.sharing.open && !client.closed);
assert(client.viewOnly && ui.consoleSignIn.hidden && !ui.endSignIn.hidden);
ui.endSignIn.onclick();
assert(!sheet.active() && client.closed && ui.endSignIn.hidden);
assert.deepEqual(sheet.pollFields(), {});
assert.equal(notices.length, 1);
const afterEnd = polls;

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
assert.equal(polls, afterEnd);
await open();
client.ready();
ui.sharingPassword.value = "fixture-only";
submit();
client.dispatchEvent(new Event("connect"));
client.dispatchEvent(new Event("disconnect"));
assert(!sheet.active() && !ui.sharing.open && ui.endSignIn.hidden);
assert.match(ui.unlockHelp.textContent, /still locked/);
console.log("PASS · accepted but locked, explicit completion, confirmed return, decline, disconnect and revocation");
