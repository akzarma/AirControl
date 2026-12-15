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
  sharingTitle: {}, finishSignIn: { hidden: true },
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
let sharingActive = false;
const locks = [];
function mockLock() {
  const lock = new EventTarget();
  lock.release = async () => {
    lock.released = true;
    lock.dispatchEvent(new Event("release"));
  };
  locks.push(lock);
  return lock;
}
const wakeLock = { request: async kind => {
  assert.equal(kind, "screen");
  return mockLock();
} };
Object.defineProperty(globalThis, "navigator", { value: { wakeLock }, configurable: true });
const sheet = sharing(() => channel, () => polls++, text => notices.push(text), value => sharingActive = value);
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
assert(client.viewOnly && ui.consoleSignIn.hidden && sharingActive && sheet.inControl());
assert.equal(locks.length, 0, "leave phone auto-lock alone by default");
const input = { isConnected: true }, warning = {};
sheet.display.bind(input, warning);
assert(!input.checked && warning.hidden);
input.checked = true;
input.onchange();
await Promise.resolve();
assert.equal(locks.length, 1);
assert(!locks[0].released);
sheet.disconnect();
assert(!sheet.active() && client.closed && !sharingActive && !sheet.inControl());
assert(locks[0].released);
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
assert(!sheet.active() && !ui.sharing.open && !sharingActive);
assert.match(ui.unlockHelp.textContent, /still locked/);
assert.equal(locks.length, 1, "never request a wake lock while signing in");

async function useRemote() {
  await open();
  client.ready();
  ui.sharingPassword.value = "fixture-only";
  submit();
  client.dispatchEvent(new Event("connect"));
  sheet.update({ ...state, ...sheet.pollFields() });
  sheet.update({ ...state, locked: false });
  assert(sheet.inControl());
}
await useRemote();
sheet.display.bind(input, warning);
assert(input.checked && warning.hidden);
await locks[1].release();
assert(!warning.hidden && sheet.inControl(), "respect OS release without disconnecting");
input.checked = false;
input.onchange();
assert(warning.hidden);
input.checked = true;
input.onchange();
await Promise.resolve();
sheet.update({ ...state, locked: false, unlock: false });
assert(!sheet.active() && locks[2].released, "revocation releases the phone display");
let resolveLock;
wakeLock.request = () => new Promise(resolve => { resolveLock = resolve; });
await useRemote();
document.hidden = true;
sheet.close();
const late = mockLock();
resolveLock(late);
await Promise.resolve();
assert(late.released && !sharingActive, "no stale wake lock after the app leaves the foreground");
document.hidden = false;
wakeLock.request = async () => { throw Error("denied"); };
await useRemote();
sheet.display.bind(input, warning);
assert(!warning.hidden && sheet.inControl());
sheet.update(state);
assert(!sharingActive && !sheet.active());
console.log("PASS · optional foreground display, denial, late grant, OS release and revocation");
console.log("PASS · accepted but locked, explicit completion, confirmed return, decline, disconnect and revocation");
