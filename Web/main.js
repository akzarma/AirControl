import { sharing } from "./sharing.js";
import { screenView } from "./screen.js";
import { microphone, canDictate } from "./voice.js";
import { skydiveMic } from "./skydive.js";
import { voiceSetup } from "./voice-setup.js";
import {
  isInstalled,
  watchInstallation,
  ready,
  warmAssets,
  sizeStandalone,
  updates,
  updateNotice,
} from "./startup.js";
import { levels } from "./levels.js";
import { installGuide } from "./install.js";
import { timeline } from "./playback.js";
import { composer } from "./keyboard.js";
import { PointerLink, trackpad, clickFeedback } from "./trackpad.js";
import { macList, splitName } from "./macs.js";
import { Channel, tailnetPage } from "./transport.js";
import { directID, nearbyAction } from "./nearby.js";
import { awayPanel } from "./away.js";
const $ = (id) => document.getElementById(id);
const dialog = $("sheet");
document.addEventListener(
  "keydown",
  (e) => {
    if (e.key === "Tab") document.documentElement.classList.add("usingKeys");
  },
  true,
);
document.addEventListener("pointerdown", () => document.documentElement.classList.remove("usingKeys"), true);

// Keep two-finger gestures local to the trackpad. Ordinary text selection
// and the system paste menu still work inside the composer.
for (const type of ["gesturestart", "gesturechange", "gestureend"]) {
  document.addEventListener(type, (event) => event.preventDefault(), { passive: false });
}
document.addEventListener(
  "touchmove",
  (event) => {
    if (event.touches.length > 1 && event.cancelable) event.preventDefault();
  },
  { passive: false },
);
function visibleKeyboard() {
  const viewport = window.visualViewport;
  const active = dialog.open && dialog.classList.contains("keyboardSheet") && viewport;
  dialog.style.setProperty("--visibleHeight", active ? Math.round(viewport.height) + "px" : "100dvh");
  dialog.style.setProperty(
    "--lift",
    active
      ? Math.max(0, Math.round(window.innerHeight - viewport.height - viewport.offsetTop)) + "px"
      : "0px",
  );
}
window.visualViewport?.addEventListener("resize", visibleKeyboard);
window.visualViewport?.addEventListener("scroll", visibleKeyboard);
const label = /iPhone/.test(navigator.userAgent)
  ? "iPhone"
  : /iPad/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
    ? "iPad"
    : /Mac/.test(navigator.platform)
      ? "Mac"
      : "Browser";
const voiceQR = location.protocol === "http:" && location.hash.match(/^#voice\.([\w-]{43})\.([\w-]{32})$/);
const installQR =
  location.protocol === "https:" && location.hash.match(/^#install\.([\w-]{43})\.([\w-]{32})$/);
const voiceInstall =
  location.protocol === "https:" &&
  (new URLSearchParams(location.search).get("setup") === "voice" ||
    (tailnetPage && new URLSearchParams(location.search).get("setup") === "away"));
const voiceMac = voiceInstall && location.hash.match(/^#mac\.([\w-]{43})$/);
const qr = location.hash.match(/^#v1\.([\w-]{43})\.([\w-]{32})$/);
if (location.hash) history.replaceState(null, "", location.pathname + location.search);
let channel = new Channel();
// Only a connection drop can carry an open draft across a sheet dismissal.
// Keep it in memory and never transfer it to another pairing.
let interruptedDraft;
const homeApp =
  navigator.standalone === true ||
  matchMedia("(display-mode: standalone)").matches ||
  new URLSearchParams(location.search).get("home") === "1";
let claimHome = location.protocol === "https:" && homeApp;
let installPrepared = false,
  askedForStorage = false,
  joinTimer,
  waiting = false;
let view = "loading",
  sheet = "",
  model = {},
  epoch = 0,
  polling = false,
  reconnecting = false,
  connecting = false;
let toastTimer,
  heldTimer,
  heldKey,
  pendingLock,
  revision = 0,
  latest = 0;
const tour = installGuide(
  !isInstalled() &&
    ["iPhone", "iPad"].includes(label) &&
    /Safari/.test(navigator.userAgent) &&
    !/CriOS|EdgiOS|FxiOS|OPiOS/.test(navigator.userAgent),
  () =>
    !isInstalled() &&
    view === "remote" &&
    !sky.active() &&
    !viewer.active() &&
    !dialog.open &&
    !model.locked &&
    !connecting &&
    !heldKey,
  () => show("install"),
);
const playhead = timeline(send);
const link = new PointerLink((reason) => {
  if (view !== "remote" || document.hidden) return;
  resetPad();
  if (viewer.active() && reason === "reconnect") {
    // A transient pointer failure should leave the display and mic alone.
    // The next successful state poll also reopens the pointer.
    const current = channel;
    setTimeout(() => {
      if (viewer.active() && channel === current && canViewScreen() && !connecting) link.open(current);
    }, 1000);
    return;
  }
  if (reason === "pointer") {
    model.pointer = false;
    void send("state");
    return;
  }
  if (reason !== "reconnect") {
    notice(reason);
    void send("state");
    return;
  }
  // A dropped trackpad socket alone doesn't mean Screen Sharing disconnected.
  // A successful state check will reopen the pointer on the current route.
  if (loginView.inControl()) {
    void poll();
    return;
  }
  const fallback = channel.failedWiFi() || !!channel.wifiRoute;
  setTimeout(() => {
    if (view === "remote" && !document.hidden && !connecting && !link.socket) void connect();
  }, fallback ? 0 : 1350);
}, tour.used);
function canViewScreen() {
  return view === "remote" && !model.locked && model.permission && model.pointer && model.screenView;
}
let screenIssue = "";
const sky = skydiveMic(() => channel, () => model, () => {
  if (viewer.active()) viewer.hint(sky.setup() || "Check Mac permissions.", 4500);
  else show("skydive");
}, (text, warning) => {
  const display = () => {
    if (viewer.active()) viewer.hint(text, warning ? 5500 : 3000, warning);
    else notice(text, warning ? 5500 : 3100);
  };
  if (document.hidden) document.addEventListener("visibilitychange", display, { once: true });
  else display();
});
const viewer = screenView(
  link,
  () => channel,
  canViewScreen,
  () => model,
  send,
  (reason) => {
    screenIssue = reason;
    show("screenSetup");
    void send("state");
  },
  reportVoiceStopped,
  sky,
);
const loginView = sharing(() => channel, poll, notice, (active) => {
  $("sharingActive").hidden = !active;
  if (active) $("device").setAttribute("aria-describedby", "sharingActive");
  else {
    $("device").removeAttribute("aria-describedby");
    if (dialog.open && sheet === "sharingOptions") dialog.close();
    else if (dialog.open && sheet === "settings") show("settings");
  }
});
let arrows = false;
function authorize() {
  if (view !== "remote" || arrows || dialog.open) return false;
  if (model.locked) {
    show("locked");
    return false;
  }
  if (!model.permission) {
    show("permission");
    return false;
  }
  if (!model.pointer) {
    show("pointer");
    return false;
  }
  if (!link.ready) {
    link.open(channel);
    notice("Connecting trackpad…", 1100);
    return false;
  }
  return true;
}
const feedback = clickFeedback($("pad"), () => channel.haptics);
const sound = levels("volume", send, feedback, tour.used);
const light = levels("brightness", send, feedback, tour.used);
const resetPad = trackpad($("pad"), link, authorize, () => channel.speed, notice, feedback);
function canNavigate() {
  return !!model.player && model.permission && !model.locked;
}
function setMode() {
  $("remote").classList.toggle("macLocked", !!model.locked);
  $("lockPanel").hidden = !model.locked;
  loginView.update(model);
  const navigation = canNavigate();
  if (!navigation && arrows) {
    cancelHold();
    arrows = false;
  }
  $("switch").hidden = !navigation;
  document.querySelector('[data-op="full"]').hidden = !navigation;
  $("pad").hidden = arrows;
  const quick = !arrows && canDictate(model);
  $("voiceCorner").hidden = !quick;
  $("mic").hidden = !!directID || quick;
  sky.refresh(!!directID || model.locked || model.skydive === undefined);
  if (directID) $("screenMic").hidden = true;
  document.querySelector(".wheelArea").hidden = !arrows;
  $("switch")
    .querySelector("use")
    .setAttribute("href", arrows ? "#i-pad" : "#i-arrows");
  $("switch").querySelector("span").textContent = arrows ? "Trackpad" : "Arrows";
  $("switch").setAttribute("aria-label", arrows ? "Show trackpad" : "Show arrows");
  $("hint").textContent = model.locked
    ? "Mac locked"
    : !model.permission || !model.pointer
      ? "Tap to set up"
      : "Tap to click";
}
$("switch").onclick = () => {
  resetPad();
  cancelHold();
  arrows = !arrows;
  setMode();
};
const page = (id) => {
  if (id === "pair") interruptedDraft = undefined;
  if (view !== id) {
    if (id === "offline" && sheet === "keyboard" && dialog.open && channel.trusted && $("draft")?.value) {
      interruptedDraft = { host: channel.savedHost, text: $("draft").value };
    }
    cancelHold();
    interruptVoice();
    viewer.close(true);
    if (dialog.open) dialog.close();
    $("notice").hidden = true;
  }
  if (id !== "remote") {
    sky.disconnect(true);
    loginView.close();
    light.cancel();
    sound.cancel();
    playhead.clear();
    resetPad();
    link.close();
    arrows = false;
  }
  view = id;
  document.documentElement.classList.add("remoteReady");
  if (!viewer.active()) document.querySelector('meta[name="theme-color"]').content = "#1c1d20";
  for (const v of ["loading", "remote", "pair", "offline", "voiceStart"]) $(v).hidden = v !== id;
  for (const el of document.querySelectorAll('.tip[data-show="install"]')) el.hidden = !!directID || isInstalled();
};
function notice(text, duration = 2400) {
  clearTimeout(toastTimer);
  $("notice").textContent = text;
  $("notice").hidden = false;
  toastTimer = setTimeout(() => {
    $("notice").hidden = true;
  }, duration);
}
function pairing(note = "", address = "") {
  clearTimeout(joinTimer);
  waiting = !!address;
  $("pairOptions").classList.toggle("waiting", waiting);
  $("pairTitle").textContent = waiting ? "Waiting for approval" : "Nearby Macs";
  $("pairHint").textContent = waiting
    ? "Open AirControl on your Mac and choose Allow."
    : "Choose a Mac running AirControl.";
  $("pairNote").textContent = note;
  $("cancelJoin").hidden = !waiting;
  macList($("macList"), channel, waiting ? null : requestAccess, waiting ? label + " · " + address : "");
  page("pair");
  if (waiting)
    joinTimer = setTimeout(() => {
      if (!document.hidden && waiting && view === "pair") void connect(undefined, undefined, "joinStatus");
    }, 850);
}
function requestAccess() {
  if (!connecting) void connect(undefined, undefined, "join");
}
$("cancelJoin").onclick = () => {
  if (!waiting) return;
  ++epoch;
  connecting = false;
  void channel.call("cancelJoin").catch(() => {});
  pairing();
};
function showNearby() {
  if (view === "pair" && !waiting) macList($("macList"), channel, requestAccess);
  if (dialog.open && sheet === "device" && $("deviceList")) macList($("deviceList"), channel);
}
async function refreshNearby() {
  if (directID) return;
  const current = channel;
  try {
    const s = await current.call("nearby");
    if (channel !== current || !Array.isArray(s.nearby)) return;
    // Approval can finish after the waiting page has been reloaded.
    if (s.saved && view === "pair" && !waiting && !connecting) return void connect();
    if (JSON.stringify(s.nearby) === JSON.stringify(current.nearby)) return;
    current.nearby = s.nearby;
    showNearby();
  } catch {
    if (view === "pair" && channel === current && !connecting && !waiting) void connect();
  }
}
function lost(e) {
  clearTimeout(joinTimer);
  $("remote").removeAttribute("aria-busy");
  channel.closeLocal();
  waiting = false;
  pause();
  ++epoch;
  connecting = false;
  $("clearSaved").hidden = !channel.trusted || !!directID;
  $("unavailable").textContent = channel.name ? "Reconnecting to " + splitName(channel.name)[0] : "Mac out of reach";
  $("reason").textContent =
    e?.message === "changed"
      ? "The Mac identity has changed. Verify the address on your Mac before forgetting this pairing."
      : e?.message === "version"
        ? "Reload AirControl to use the latest version."
        : directID ? "Looking for this Mac nearby. Leave Wi-Fi and Bluetooth on."
        : channel.trusted
          ? "Your pairing is saved. Keep AirControl open on the Mac. " +
            (channel.away || tailnetPage
              ? "Check both devices are on the same Wi-Fi. When away, check Tailscale on both devices."
              : "Check both devices are on the same Wi-Fi.")
          : "Retrying automatically. Keep AirControl open on your Mac and join the same Wi-Fi.";
  page("offline");
  $("retry").textContent = "Try Again";
}
// Offer setup once per visit. A disabled trackpad still opens help on demand.
let offeredSetup = false;
function offerSetupOnce() {
  if (offeredSetup) return false;
  offeredSetup = true;
  try {
    if (sessionStorage.getItem("aircontrol.setup")) return false;
    sessionStorage.setItem("aircontrol.setup", "shown");
  } catch {}
  return true;
}
function preferWiFi(state) {
  if (!homeApp || !channel.usingAway) return;
  const current = channel, generation = epoch;
  const idle = () =>
    current === channel && generation === epoch && model.homeHost === state.homeHost &&
    model.bonjourHost === state.bonjourHost &&
    view === "remote" && !document.hidden && !viewer.active() && !loginView.active() && !sky.active() && !dialog.open &&
    !heldKey && !link.pending.length && !document.querySelector(":active");
  void current.preferWiFi(state, idle).then((changed) => {
    if (!changed || generation !== epoch || current !== channel) return;
    resetPad();
    link.close();
    if (model.pointer && model.permission && !model.locked) link.open(current);
  });
}
const updater = updates(
  () => channel,
  () => view === "remote" && !connecting && !interruptedDraft && !viewer.active() && !loginView.active() && !sky.active() &&
    (!dialog.open || sheet === "settings") && !heldKey && !link.pending.length &&
    !document.querySelector(":active, .scrubbing"),
);
function paint(s, seq) {
  if (seq < latest) return;
  latest = seq;
  const previous = model;
  model = s;
  channel.learnRoutes(s);
  if (sheet === "away" && dialog.open &&
      (s.awayHost !== previous.awayHost || s.awayState !== previous.awayState)) show("away");
  if (viewer.active() && !canViewScreen()) {
    viewer.close(true);
    notice("Screen View stopped.");
  }
  if (sheet === "screenSetup" && dialog.open && $("openScreen")) {
    if (canViewScreen() && $("openScreen").disabled) {
      $("screenHelp").textContent = "Screen View is ready.";
      $("openScreen").disabled = false;
    } else if (!canViewScreen() && !$("openScreen").disabled) {
      show("screenSetup");
    }
  }
  if (s.permission && !previous.permission) {
    offeredSetup = false;
    try {
      sessionStorage.removeItem("aircontrol.setup");
    } catch {}
  }
  if (channel.trusted && channel.name !== s.name) channel.remember(s.name);
  setMode();
  sound.update(s);
  light.update(s);
  playhead.update(s);
  if (s.pointer && s.permission && !s.locked && !document.hidden) link.open(channel);
  else {
    resetPad();
    link.close();
  }
  const [computer, suffix] = splitName(s.name);
  $("name").textContent = computer;
  $("serviceLabel").textContent = suffix;
  $("serviceLabel").hidden = !suffix;
  $("device").setAttribute("aria-label", "Connected to " + s.name + ". Device details.");
  feedback.sync();
  $("timer").classList.toggle("on", s.awake > 0);
  $("awakeLabel").textContent = s.awake > 0 ? Math.ceil(s.awake / 60) + " min left" : "Stay awake";
  const fresh = view !== "remote";
  page("remote");
  if (interruptedDraft && (interruptedDraft.host !== channel.savedHost || !s.pointer || s.locked))
    interruptedDraft = undefined;
  if (fresh && interruptedDraft) notice("Your draft is in Keyboard.");
  preferWiFi(s);
  void updater.check(s.ui || channel.ui);
  if (s.locked && (!previous.locked || fresh)) {
    interruptVoice();
    cancelHold();
    if (dialog.open) dialog.close();
    $("notice").hidden = true;
  } else if (previous.locked && s.locked === false) notice("Mac unlocked");
  else if (!s.permission && !s.locked && fresh && offerSetupOnce()) show("permission");
  else if (s.permission && !previous.permission && dialog.open && sheet === "permission") {
    dialog.close();
    notice("Controls enabled");
  }
}
function cacheRemote() {
  if (!askedForStorage) {
    askedForStorage = true;
    if (location.protocol === "https:" && navigator.serviceWorker) {
      navigator.serviceWorker.register("/worker.js", { updateViaCache: "none" })
        .then((registration) => {
          // An existing icon can already have a worker from a much older release.
          if (registration.active && !registration.installing) return registration.update();
        })
        .catch(() => { askedForStorage = false; });
    }
    if (homeApp) navigator.storage?.persist?.().catch(() => {});
  }
}
function refreshWorker() {
  if (location.protocol === "https:" && navigator.serviceWorker) {
    navigator.serviceWorker.getRegistration().then((r) => r?.update()).catch(() => {});
  }
}
function connected(s) {
  clearTimeout(joinTimer);
  waiting = false;
  if (!channel.trusted || channel.name !== s.name || !channel.persistent) channel.remember(s.name);
  if (directID) void nearbyAction("remember");
  updater.reconnected();
  cacheRemote();
  if (!homeApp && channel.origin === location.origin && !installPrepared && location.protocol === "https:" && ["iPhone", "iPad"].includes(label)) {
    // Prepare a one-use handoff even when Safari was paired long before
    // the user chose Add to Home Screen.
    installPrepared = true;
    channel.call("prepareInstall", { device: label }).catch(() => {
      installPrepared = false;
    });
  }
  paint(s, ++revision);
  const updated = updateNotice();
  if (updated && !dialog.open) notice(updated);
  else if (!dialog.open && !channel.persistent) notice("Connected for this visit");
}
async function connect(ticket, expectedKey, action) {
  if (connecting) return;
  connecting = true;
  reconnecting = channel.trusted && channel.persistent && !ticket && !action;
  const generation = ++epoch;
  const switching = reconnecting && view === "remote" && !directID;
  if (switching) $("remote").setAttribute("aria-busy", "true");
  $("retry").textContent = "Connecting…";
  try {
    resetPad();
    link.close();
    let verified;
    try {
      verified = await channel.open(expectedKey, !ticket && !action);
    } catch (error) {
      // A router can withdraw the previous address before the new Bonjour
      // record arrives. Keep the controls in place for a short handoff.
      if (!switching || !channel.wifiRoute || ["changed", "version"].includes(error.message))
        throw error;
      await new Promise((resolve) => setTimeout(resolve, 600));
      if (generation !== epoch) return;
      verified = await channel.open(expectedKey, true);
    }
    if (generation !== epoch) return;
    warmAssets(channel.ui);
    if (channel.savedHost && action !== "joinStatus") {
      let s = verified || await channel.call("state");
      if (generation !== epoch) return;
      // A wake or Mac restart can race the previous connection. Never
      // discard this device's key or replay its last control on a retry.
      if (s.error === "unpaired" && channel.trusted && !ticket && !action) {
        await channel.open(expectedKey);
        if (generation !== epoch) return;
        s = await channel.call("state");
        if (generation !== epoch) return;
      }
      if (s.name) return connected(s);
    }
    let result;
    if (ticket || (claimHome && !channel.trusted) || action) {
      channel.stage();
      if (ticket) {
        result = await channel.call("pair", { proof: ticket, device: label });
      } else if (claimHome && !action) {
        result = await channel.call("pair", { confirmation: "home", device: label });
        claimHome = false;
      } else {
        result = await channel.call(action, { device: label });
      }
      if (generation !== epoch) return;
      if (result.waiting) return pairing("", result.address);
      if (result.ok || result.name) {
        const s = result.pointer !== undefined ? result : await channel.call("state");
        if (generation !== epoch) return;
        if (s.name) return connected(s);
      }
    }
    pairing(
      {
        pending: "Another device is waiting. Try again shortly.",
        declined: "Request closed. Tap your Mac to try again.",
        limit: "Remove an old device on your Mac first.",
        locked: "Unlock the Mac before adding a new device.",
        storage: "Couldn’t save this device on the Mac.",
      }[result?.error] || (channel.trusted ? "Tap your Mac to reconnect." : ""),
    );
  } catch (e) {
    if (generation === epoch) lost(e);
  } finally {
    if (generation === epoch) {
      connecting = false;
      $("remote").removeAttribute("aria-busy");
    }
  }
}
// iOS may suspend a fetch before the timeout fires. After a network change
// discard only a read-only attempt, preserving pairing and pending approvals.
// The previous attempt holds its own channel and can't replace this one.
function reconnectNow() {
  refreshWorker();
  channel.retryWiFiAt = 0;
  if (connecting) {
    if (!reconnecting) return;
    ++epoch;
    channel.closeLocal();
    channel = new Channel();
    connecting = false;
  }
  clearTimeout(joinTimer);
  void connect(undefined, undefined, waiting ? "joinStatus" : undefined);
}
$("retry").onclick = reconnectNow;
window.addEventListener("focus", () => {
  if (view === "remote" && model.locked) void poll();
});

const navOps = ["select", "up", "down", "left", "right", "back", "full", "space"];
const free = ["mute", "volume", "brightness", "awake", "forget", "state"];
async function send(op, extra = {}, retryState = true) {
  if (view !== "remote" || connecting) return;
  if (!free.includes(op)) {
    if (model.locked) {
      show("locked");
      return;
    }
    if (!model.permission) {
      cancelHold();
      show("permission");
      return;
    }
    if (navOps.includes(op) && !model.player) {
      cancelHold();
      notice("Bring a player or browser to the front on your Mac.");
      return;
    }
  }
  const gen = epoch,
    seq = ++revision;
  try {
    const s = await channel.call(op, extra);
    if (epoch !== gen) return;
    if (s.error === "unpaired") {
      pause();
      void connect();
      return;
    }
    if (op === "forget" && s.ok) {
      epoch++;
      channel.remove();
      if (directID) { void nearbyAction("forget"); return; }
      channel = new Channel();
      installPrepared = false;
      model = {};
      pairing("Disconnected from your Mac.");
      void connect();
      return;
    }
    if (s.name) paint(s, seq);
    if (
      !s.error &&
      !s.confirmation &&
      ["mute", "play", "previous", "next", "awake", "seek", "type", ...navOps].includes(op)
    )
      tour.used();
    if (s.error) {
      if (op === "type" || op === "keyboardTarget" || op === "screenText") return s;
      cancelHold();
      notice(
        s.error === "confirm"
          ? "Confirmation expired. Tap Lock again."
          : s.error === "storage"
            ? "Couldn’t update devices. Try again."
            : s.error,
      );
    } else if (op === "lock") notice("Lock shortcut sent");
    else if (op === "awake")
      notice(extra.value ? "Keeping display awake for " + extra.value + " min" : "Display timer off");
    else if (op === "space") notice("Space bar sent");

    return s;
  } catch (e) {
    if (epoch !== gen) return;
    if (e.message === "busy") {
      cancelHold();
      notice("Please slow down.");
      return;
    }
    // One lost status response shouldn't tear down a healthy, visible remote.
    // Only retry a read on this exact connection. Never replay user input.
    const timedOut = e instanceof TypeError || e.name === "TimeoutError" || e.name === "AbortError";
    if (op === "state" && timedOut && (viewer.healthy() || sky.healthy())) return;
    if (retryState && op === "state" &&
        (viewer.active() || (extra.signInID && loginView.inControl() &&
          extra.signInID === loginView.pollFields().signInID)) &&
        timedOut)
      return send("state", extra, false);
    channel.failedWiFi();
    if (channel.trusted && channel.wifiRoute && !document.hidden) {
      // Do not flash an offline sheet or replay the failed command when a
      // different path can take over immediately.
      pause();
      void connect();
      return;
    }
    lost(e);
    if (!document.hidden) void connect(); // Refresh state only. Never replay a control.
  }
}
function cancelHold() {
  clearTimeout(heldTimer);
  heldKey?.classList.remove("held");
  heldKey = null;
}
let suppress = false;
for (const el of document.querySelectorAll(".wheel button:not([data-op=select])")) {
  el.onpointerdown = (e) => {
    if (!e.isPrimary || e.button !== 0) return;
    cancelHold();
    suppress = false;
    heldKey = el;
    el.setPointerCapture(e.pointerId);
    el.classList.add("held");
    const repeat = async () => {
      if (heldKey !== el || document.hidden || dialog.open) return;
      suppress = true;
      await send(el.dataset.op);
      if (heldKey === el) heldTimer = setTimeout(repeat, 165);
    };
    heldTimer = setTimeout(repeat, 390);
  };
  el.onpointercancel = el.onlostpointercapture = el.onpointerup = cancelHold;
  el.oncontextmenu = (e) => e.preventDefault();
  el.addEventListener("click", (e) => {
    if (suppress && e.detail > 0) {
      e.stopPropagation();
      suppress = false;
    }
  });
}
function fillSlider(element) {
  const fraction =
    (Number(element.value) - Number(element.min)) / (Number(element.max) - Number(element.min));
  element.style.setProperty("--fill", Math.round(fraction * 100) + "%");
}
function button(text, attr, icon, arrow = false, danger = false) {
  const b = document.createElement("button");
  Object.assign(b.dataset, attr);
  if (icon) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    const use = document.createElementNS(svg.namespaceURI, "use");
    use.setAttribute("href", "#i-" + icon);
    svg.append(use);
    b.append(svg);
    if (arrow) {
      const end = svg.cloneNode(true);
      end.firstChild.setAttribute("href", "#i-chevron");
      b.append(text, end);
    } else b.append(text);
  } else b.textContent = text;
  if (danger) b.className = "danger";
  return b;
}
let stopVoice;
function show(which, direct = false) {
  const voiceInterrupted = stopVoice?.(dialog.open);
  stopVoice = undefined;
  if (which === "locked") {
    if (dialog.open) dialog.close();
    return;
  }
  if (which === "install" && isInstalled()) return;
  if (which === "screen") {
    screenIssue = "";
    if (canViewScreen()) {
      if (dialog.open) dialog.close();
      resetPad();
      cancelHold();
      $("notice").hidden = true;
      viewer.open();
      return;
    }
    which = "screenSetup";
  }
  if (!viewer.floating() || which === "screenSetup") viewer.close(true);
  if (which === "keyboard" || which === "voice" || which === "skydive" || which === "screenSetup") {
    if (model.locked) return show("locked");
    if (!model.permission) return show("permission");
    if (!model.pointer) return show("pointer");
  }
  let editor;
  dialog.classList.toggle("keyboardSheet", which === "keyboard");
  resetPad();
  cancelHold();
  $("notice").hidden = true;
  backdrop = false;
  sheet = which;
  pendingLock = undefined;
  const box = $("sheetBody");
  box.replaceChildren();
  function append(tag, text) {
    const item = document.createElement(tag);
    item.textContent = text;
    box.append(item);
    return item;
  }
  function list(...entries) {
    const group = append("div", "");
    group.className = "list";
    group.append(...entries);
  }
  function row(text, page, icon) {
    return button(text, { show: page }, icon, true);
  }
  function toggle(text, id) {
    const label = append("label", text);
    label.className = "toggleRow";
    const input = document.createElement("input");
    input.type = "checkbox";
    input.setAttribute("switch", "");
    input.id = id;
    if (!("switch" in input)) input.className = "fallback";
    label.append(input);
    return input;
  }
  function primary(text, attr, danger = false) {
    const b = button(text, attr);
    b.className = "primary" + (danger ? " danger" : "");
    box.append(b);
    return b;
  }
  function p(text) {
    append("p", text);
  }
  function steps(...entries) {
    const ol = append("ol", "");
    for (const s of entries) {
      const li = document.createElement("li");
      li.textContent = s;
      ol.append(li);
    }
  }
  const titles = {
    settings: "More controls",
    sharingOptions: "Screen Sharing",
    away: "Away from Home",
    screenSetup: "Screen View",
    device: "Nearby Macs",
    pointer: "Enable mouse and keyboard",
    keyboard: "Keyboard",
    voice: "Voice typing",
    skydive: "Skydive mic",
    tune: "Trackpad settings",
    awake: "Brightness",
    sound: "Volume",
    timer: "Stay awake",
    lock: "Lock this Mac?",
    forget: "Forget this Mac?",
    offlineForget: "Forget saved Mac?",
    help: "Connection help",
    install: "Use it like an app",
    permission: "Allow controls",
    guide: "Using the remote",
  };
  $("sheetTitle").textContent = titles[which];
  if (voiceInterrupted) p("Dictation stopped.");
  switch (which) {
    case "skydive": {
      if (location.protocol === "http:" && model.voiceEnabled && model.voiceHost) {
        stopVoice = voiceSetup(box, model.voiceHost, null, null, channel.host, "Skydive mic");
        break;
      }
      append("p", "").id = "skydiveHelp";
      const start = primary("Start Skydive mic", {});
      start.id = "startSkydive";
      start.onclick = () => { dialog.close(); sky.toggle(); };
      sky.refresh(!!directID || model.locked || model.skydive === undefined);
      break;
    }
    case "voice":
      if (sky.active()) {
        p("Stop the Skydive mic before starting Wispr Flow.");
        primary("Stop Skydive mic", {}).onclick = () => { sky.disconnect(); show("voice"); };
        break;
      }
      stopVoice = microphone(box, model, channel, send, direct);
      break;
    case "keyboard":
      editor = composer(box, send, interruptedDraft?.host === channel.savedHost ? interruptedDraft?.text : "");
      interruptedDraft = undefined;
      break;
    case "screenSetup": {
      const message = !model.screenView
        ? "On your Mac, open AirControl → Saved Devices. Turn on Screen View for " +
          (model.device || "this phone") +
          (model.deviceTag ? " · " + model.deviceTag : "") +
          ". Allow screen recording if asked."
        : {
            permission:
              "On your Mac, choose AirControl → Saved Devices → Allow Screen Recording. If asked, enable AirControl under Screen & System Audio Recording.",
            busy: "Another device is viewing this screen. Close Screen View there first.",
            blocked: "Check screen sharing and mouse access for this device on your Mac.",
            unavailable:
              "Couldn’t show the display. Check screen recording access and make sure your Mac is awake.",
          }[screenIssue] || "Screen View stopped. Check Wi-Fi and try again.";
      append("p", message).id = "screenHelp";
      const button = primary(model.screenView ? "Try again" : "Open Screen View", { show: "screen" });
      button.id = "openScreen";
      button.disabled = !model.screenView;
      break;
    }
    case "away":
      awayPanel(box, model, channel);
      break;
    case "sharingOptions":
      if (!loginView.inControl()) return show("settings");
      p("Keep AirControl open. Leaving the app or disconnecting can lock your Mac again.");
      if (loginView.display.supported) {
        const input = toggle("Keep iPhone awake", "keepPhoneAwake");
        const warning = append("p", "Your iPhone may still go to sleep. Check Low Power Mode.");
        warning.setAttribute("role", "status");
        loginView.display.bind(input, warning);
      }
      primary("Keep connected", { dismiss: "yes" });
      list(button("Disconnect Screen Sharing", { disconnectSharing: "yes" }, "x", false, true));
      break;
    case "settings":
      list(
        ...(loginView.inControl() ? [row("Screen Sharing", "sharingOptions", "screen")] : []),
        row("Nearby Macs", "device", "mac"),
        ...(!directID ? [row("Away from Home", "away", "away")] : []),
        ...(!directID && !model.locked ? [row("Voice typing", "voice", "mic")] : []),
        ...(!directID && !model.locked ? [sky.active()
          ? button("Stop Skydive mic", { stopSkydive: "yes" }, "stop", false, true)
          : row("Skydive mic", "skydive", "waveform")] : []),
        row("Trackpad settings", "tune", "tune"),
        ...(canNavigate() ? [
          button("Send Escape", { op: "back" }, "back"),
          button("Send Space bar", { op: "space" }, "play"),
        ] : []),
      );
      list(
        ...(!directID && !isInstalled() ? [row("Add to Home Screen", "install", "share")] : []),
        ...(!directID ? [updater.button(button("Update version", {}, "update"))] : []),
        row("Using the remote", "guide", "code"),
        row("Connection help", "help", "wifi"),
      );
      {
        const external = (label, icon, suffix) => {
          const a = document.createElement("a");
          a.href = "https://github.com/akzarma/AirControl" + suffix;
          a.target = "_blank";
          a.rel = "noopener noreferrer";
          a.innerHTML =
            '<svg aria-hidden="true"><use href="#i-' +
            icon +
            '"/></svg>' +
            label +
            '<svg aria-hidden="true"><use href="#i-out"/></svg>';
          return a;
        };
        list(
          external("Star on GitHub", "star", ""),
          external("Contribute to AirControl", "codework", "#contribute"),
        );
      }
      p(
        model.player
          ? "Active app · " + model.player
          : "Open a browser or player on your Mac to use the arrow pad.",
      );
      break;
    case "guide":
      p(
        "Tap the display beside Keyboard to open Screen View. Swipe to move, use the mic to dictate and tap × to close.",
      );
      p(
        "Slide a finger to move the pointer. Tap once to click or twice to double-click. Scroll with two fingers or tap with both to right-click.",
      );
      p(
        "Playback controls appear when your Mac detects media. Tap Pause while playing or Resume in the quick controls. If a website ignores media keys, try Send Space bar.",
      );
      p("Use Arrows to navigate a player or browser. Hold to repeat. OK sends Return and Back sends Escape.");
      p(
        "Use the keyboard button to type or paste. Only Send inserts your draft. Special keys act immediately.",
      );
      p(
        "A timeline appears when the active player exposes a seekable, advancing track. Drag and release to jump.",
      );
      p("Full screen uses Control-Command-F. For fixed HDMI audio, use your TV remote.");
      break;
    case "pointer":
      p(
        "Open AirControl on your Mac. In Saved Devices, turn on Mouse and keyboard for " +
          (model.device || "this device") +
          ".",
      );
      primary("Done", { dismiss: "yes" });
      break;
    case "tune": {
      if (!model.pointer) list(row("Enable mouse control", "pointer", "pointer"));
      append("strong", "Tracking speed");
      const range = append("input", "");
      range.type = "range";
      range.min = "0.45";
      range.max = "2";
      range.step = "0.05";
      range.value = String(channel.speed);
      range.setAttribute("aria-label", "Tracking speed");
      const speedCaption = append("p", "");
      const update = () => {
        fillSlider(range);
        speedCaption.textContent =
          Number(range.value).toFixed(2) + "×" + (range.value === "1" ? " · Default" : "");
      };
      update();
      range.oninput = update;
      range.onchange = () => {
        channel.speed = Number(range.value);
        channel.remember(model.name);
      };
      const toggleInput = toggle("Haptic feedback", "haptics");
      toggleInput.checked = channel.haptics;
      toggleInput.onchange = () => {
        channel.haptics = toggleInput.checked;
        channel.remember(model.name);
        feedback.sync();
      };
      if (!feedback.supported) p("This browser can show a press but can’t provide physical feedback.");
      p(
        "Tap to click. Tap twice and hold the second tap to drag. Use two fingers to scroll or tap with both to right-click.",
      );
      p("Swipe with three or four fingers. Left or right switches desktops, up opens Mission Control, and down shows the current app’s windows.");
      list(
        button("Click", { mouse: "click" }, "pointer"),
        button("Right-click", { mouse: "secondary" }, "pointer"),
      );
      break;
    }
    case "device":
      const deviceList = append("div", "");
      deviceList.id = "deviceList";
      deviceList.className = "list macList";
      macList(deviceList, channel);
      void refreshNearby();
      p(
        channel.persistent
          ? "Saved on this device. Reconnects automatically."
          : "Connected for this visit. Allow website storage to save this Mac.",
      );
      const phoneName = (model.device || label) + (model.deviceTag ? " · " + model.deviceTag : "");
      list(row(phoneName, "tune", "pad"), row("Connection help", "help", "wifi"));
      if (directID) {
        const choose = button("Choose another Mac", {}, "mac");
        choose.onclick = () => nearbyAction("choose");
        list(choose);
        p("Connected directly to your Mac.");
      } else {
        list(row("Away from Home", "away", "away"));
        p(channel.usingAway ? "Connected over Tailscale" : channel.localLink
          ? "Connected directly over Wi-Fi" : "On this network · " + new URL(channel.origin).host);
      }
      if (!model.permission) list(row("Enable Mac controls", "permission", "mac"));
      list(button("Forget This Mac", { show: "forget" }, "x", false, true));
      break;
    case "permission":
      p(
        "On your Mac, click Enable in AirControl. Check the AirControl switch in Privacy & Security → " +
          (model.accessPane || "Accessibility") +
          ".",
      );
      p(
        "Already on after an update? Open Help in the Mac app to locate the current copy. Remove the old permission entry and add that copy again.",
      );
      p("Volume, brightness and Stay awake work without this permission.");
      primary("Got It", { dismiss: "yes" });
      break;
    case "awake":
      light.mount(box);
      break;
    case "sound":
      sound.mount(box);
      break;
    case "timer":
      p(
        model.awake
          ? "About " + Math.ceil(model.awake / 60) + " minutes left. Choose a new duration or end the timer."
          : "Keep your Mac’s display on while you watch. The timer ends automatically, even if you put your phone away.",
      );
      list(
        ...[30, 60, 120, 180].map((n, i) =>
          button(["30 minutes", "1 hour", "2 hours", "3 hours"][i], { minutes: String(n) }, "awake"),
        ),
        ...(model.awake ? [button("End Timer", { minutes: "0" }, "x", false, true)] : []),
      );
      break;
    case "lock": {
      if (model.locked) return show("locked");
      if (!model.permission) return show("permission");
      p((model.unlock ? "Use your Mac password to unlock." : "Controls pause until you unlock your Mac.") +
        (model.awake ? " Locking ends the Stay awake timer." : ""));
      const confirm = primary("Lock Mac", { confirm: "lock" }, true);
      confirm.disabled = true;
      primary("Cancel", { dismiss: "yes" });
      send("prepareLock").then((reply) => {
        if (!confirm.isConnected || !dialog.open || !reply?.confirmation) return;
        pendingLock = reply.confirmation;
        confirm.disabled = false;
      });
      break;
    }
    case "offlineForget":
      p(
        "Remove this phone’s saved key for " +
          (channel.name || "this Mac") +
          "? To remove the phone from the Mac too, use Saved Devices in AirControl.",
      );
      primary("Forget Saved Mac", { clear: "yes" }, true);
      primary("Cancel", { dismiss: "yes" });
      break;
    case "forget":
      p("This disconnects this device and any linked Home Screen app. You can connect again later.");
      primary("Forget This Mac", { op: "forget" }, true);
      primary("Cancel", { dismiss: "yes" });
      break;
    case "install":
      if (location.protocol === "http:" && model.voiceEnabled && model.voiceHost) {
        stopVoice = voiceSetup(
          box,
          model.voiceHost,
          null,
          () => {
            box.replaceChildren();
            tour.mount(box);
          },
          channel.host,
        );
      } else tour.mount(box);
      break;
    case "help":
      if (directID) {
        p("Keep both devices nearby with Wi-Fi and Bluetooth on. Open AirControl on the Mac and enable Nearby in its menu.");
        const choose = primary("Nearby Macs", {});
        choose.onclick = () => nearbyAction("choose");
        break;
      }
      if (channel.trusted || tailnetPage || channel.away) {
        steps(
          "Keep the Mac awake with AirControl open.",
          "On the same Wi-Fi, AirControl finds your saved Mac automatically. Guest networks can isolate devices.",
          ...(tailnetPage || channel.away ? ["Away from Wi-Fi, AirControl can use Tailscale."] : []),
        );
        if (channel.trusted) p("Your Mac is still saved.");
        break;
      }
      steps(
        "Join the same private Wi-Fi as your Mac. Guest networks can block nearby devices.",
        "Open AirControl on the Mac. Choose Add Device if you already have a saved phone.",
        "Scan with Camera or tap your Mac. If asked, choose Allow on the Mac.",
      );
      p("Allow Local Network access if asked. Saved devices reconnect automatically.");
      break;
  }
  if (!dialog.open) dialog.showModal();
  dialog.scrollTop = 0;
  visibleKeyboard();
  (editor || $("sheetTitle")).focus({ preventScroll: true });
}
dialog.addEventListener("close", () => {
  if (dialog.open) return;
  dialog.classList.remove("keyboardSheet");
  stopVoice?.();
  stopVoice = undefined;
  if (["keyboard", "voice", "skydive"].includes(sheet)) $("sheetBody").replaceChildren();
  visibleKeyboard();
  if (["sound", "awake", "install"].includes(sheet)) $("sheetBody").replaceChildren();
  tour.schedule();
  sheet = "";
  pendingLock = undefined;
});
let backdrop = false;
dialog.addEventListener("pointerdown", (e) => {
  backdrop = e.target === dialog && e.clientY < dialog.getBoundingClientRect().top;
});
dialog.addEventListener("click", (e) => {
  if (backdrop && e.target === dialog && e.clientY < dialog.getBoundingClientRect().top) dialog.close();
});
$("close").onclick = () => dialog.close();
let startY;
dialog.querySelector(".sheetHead").addEventListener(
  "touchstart",
  (e) => {
    startY = e.touches[0].clientY;
  },
  { passive: true },
);
dialog.querySelector(".sheetHead").addEventListener(
  "touchend",
  (e) => {
    if (e.changedTouches[0].clientY - startY > 62) dialog.close();
  },
  { passive: true },
);
document.addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (!b || b.disabled) return;
  const d = b.dataset;
  if (d.clear && view === "offline") {
    ++epoch;
    connecting = false;
    channel.remove();
    channel = new Channel();
    model = {};
    dialog.close();
    installPrepared = false;
    pairing();
    void connect();
    return;
  }
  if (d.special || b.id === "sendText") return;
  if (d.stopSkydive) {
    dialog.close();
    return sky.disconnect();
  }
  if (d.mouse) {
    dialog.close();
    if (arrows) {
      arrows = false;
      setMode();
    }
    if (authorize()) {
      if (link.send(d.mouse)) feedback.tick(d.mouse === "secondary");
      else notice("Try again.");
    }
    return;
  }
  if (d.show) return show(d.show, b.id === "padMic");
  if (d.dismiss) return dialog.close();
  if (d.disconnectSharing && dialog.open && sheet === "sharingOptions") return loginView.disconnect();
  if (d.op || d.minutes || d.confirm) {
    const token = pendingLock;
    if (dialog.open) dialog.close();
    if (d.minutes) void send("awake", { value: Number(d.minutes) });
    else if (d.confirm && token) void send("lock", { confirmation: token });
    else if (d.op) void send(d.op);
  }
});
async function poll() {
  if (document.hidden || polling || connecting) return;
  polling = true;
  try {
    if (view === "remote" && (!heldKey || loginView.inControl())) {
      await send("state", loginView.pollFields());
      if (sheet === "device" && dialog.open) await refreshNearby();
    } else if (view === "pair" && !waiting && !dialog.open) await refreshNearby();
    else if (view === "offline" && (!dialog.open || sheet !== "offlineForget")) await connect();
  } finally {
    polling = false;
  }
}
function nextPoll() {
  setTimeout(
    async () => {
      try {
        await poll();
      } finally {
        nextPoll();
      }
    },
    loginView.inControl() || playhead.visible() || channel.localLink || (view === "loading" && channel.wifiRoute) ? 1150 : 2500,
  );
}
nextPoll();
function interruptVoice() {
  if (sheet !== "voice" || !$("talk")) return;
  const interrupted = stopVoice?.(dialog.open);
  stopVoice = undefined;
  dialog.close();
  if (interrupted) reportVoiceStopped();
}
function reportVoiceStopped() {
  // Keep a warning for the next visible frame after either voice UI closes.
  const report = () => requestAnimationFrame(() => notice("Dictation stopped", 6000));
  if (document.hidden) document.addEventListener("visibilitychange", report, { once: true });
  else report();
}
function pause() {
  sky.disconnect(true);
  loginView.close();
  viewer.close(true);
  interruptVoice();
  light.cancel();
  sound.cancel();
  playhead.clear();
  resetPad();
  link.close();
  cancelHold();
  if (dialog.open && ["lock", "forget"].includes(sheet)) dialog.close();
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) pause();
  else if (loginView.active()) void poll();
  else if (view === "remote" || view === "offline" || view === "pair" ||
           (view === "loading" && connecting && reconnecting)) reconnectNow();
});
window.addEventListener("pagehide", () => { pause(); channel.closeLocal(); });
function networkChanged() {
  channel.retryWiFiAt = 0;
  if (document.hidden) return;
  if (view === "offline" || (connecting && reconnecting)) reconnectNow();
  else if (view === "remote") void poll();
}
window.addEventListener("online", networkChanged);
// Chromium also signals a change while going offline or updating its
// bandwidth estimate. Neither should interrupt an active interaction.
let connectionTimer;
navigator.connection?.addEventListener?.("change", () => {
  clearTimeout(connectionTimer);
  if (navigator.onLine) connectionTimer = setTimeout(() => {
    if (navigator.onLine && (view === "offline" || reconnecting && connecting || channel.usingAway))
      networkChanged();
  }, 350);
});
window.addEventListener("pageshow", (e) => {
  if (e.persisted && view !== "voiceStart") reconnectNow();
});
window.addEventListener("hashchange", () => {
  if (/^#(v1|voice|install)\./.test(location.hash)) location.reload();
});
watchInstallation(() => {
  if (dialog.open && sheet === "install") dialog.close();
  for (const node of document.querySelectorAll('[data-show="install"]')) node.hidden = true;
});
// iOS copies cookies on installation but gives the app independent storage.
// Only the one-use HttpOnly handoff crosses over. Each side keeps its own key.
async function installVoice(invite) {
  page("voiceStart");
  const box = $("voiceStart");
  box.innerHTML =
    '<div class="voiceSetup"><img class="logo" alt=""><h1>AirControl with Voice</h1>' +
    "<p>Tap Share → Add to Home Screen.<br>Keep Open as Web App on, then tap Add.</p>" +
    "<p>Open the new icon for Voice.</p>" +
    '<p class="handoff" role="status"></p>' +
    '<button class="tip" disabled>Continue in Safari</button></div>';
  if (tailnetPage) {
    box.querySelector("h1").textContent = "AirControl anywhere";
    box.querySelectorAll("p")[1].textContent = "AirControl prefers Wi-Fi. Keep Tailscale on for automatic backup.";
  }
  box.querySelector("img").src = document.querySelector('link[rel="apple-touch-icon"]').href;
  const use = box.querySelector("button");
  const next = box.querySelector(".handoff");
  const expected = invite?.[1] || voiceMac?.[1];
  try {
    await channel.open(expected);
    if (invite || channel.savedHost) {
      channel.stage();
      const s = await channel.call("prepareInstall", { proof: invite?.[2], device: label });
      if (!s.ok) throw Error("unavailable");
      if (s.name) channel.remember(s.name);
      installPrepared = true;
    } else {
      next.textContent = "If asked, tap your Mac in the new app.";
    }
  } catch (error) {
    if (error.message === "changed") return lost(error);
    next.textContent = "Tap your Mac to connect if asked.";
  }
  use.disabled = false;
  use.onclick = () => {
    history.replaceState(null, "", "/");
    box.replaceChildren();
    page("loading");
    const join = tailnetPage && !invite && expected && !channel.trusted;
    void connect(invite?.[2], expected, join ? "join" : undefined);
  };
}
ready().then((ok) => {
  if (ok) {
    sizeStandalone();
    // Refresh the recovery shell even if the first handshake never finishes.
    if (homeApp) cacheRemote();
    if (voiceInstall && homeApp) history.replaceState(null, "", "/?home=1");
    if (voiceQR && location.hostname.endsWith(".local")) {
      page("voiceStart");
      voiceSetup($("voiceStart"), location.hostname, voiceQR, () => {
        page("loading");
        $("voiceStart").replaceChildren();
        void connect(voiceQR[2], voiceQR[1]);
      });
    } else if ((installQR || voiceInstall) && !claimHome && ["iPhone", "iPad"].includes(label)) {
      void installVoice(installQR || undefined);
    } else {
      const link = installQR || qr;
      void connect(link?.[2], link?.[1] || voiceMac?.[1], directID && !channel.trusted ? "join" : undefined);
    }
  }
});
