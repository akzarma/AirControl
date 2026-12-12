import { microphone, canDictate } from "./voice.js";
import { voiceSetup } from "./voice-setup.js";
import { isInstalled, watchInstallation, ready, warmAssets, sizeStandalone } from "./startup.js";
import { levels } from "./levels.js";
import { installGuide } from "./install.js";
import { timeline } from "./playback.js";
import { composer } from "./keyboard.js";
import { PointerLink, trackpad, clickFeedback } from "./trackpad.js";
import { Channel } from "./transport.js";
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
    active ? Math.max(0, Math.round(window.innerHeight - viewport.height - viewport.offsetTop)) + "px" : "0px",
  );
}
window.visualViewport?.addEventListener("resize", visibleKeyboard);
window.visualViewport?.addEventListener("scroll", visibleKeyboard);
const pin = $("code");
const label = /iPhone/.test(navigator.userAgent)
  ? "iPhone"
  : /iPad/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
    ? "iPad"
    : /Mac/.test(navigator.platform)
      ? "Mac"
      : "Browser";
const voiceQR = location.protocol === "http:" && location.hash.match(/^#voice\.([\w-]{43})\.([\w-]{32})$/);
const installQR = location.protocol === "https:" && location.hash.match(/^#install\.([\w-]{43})\.([\w-]{32})$/);
const qr = location.hash.match(/^#v1\.([\w-]{43})\.([\w-]{32})$/);
if (location.hash) history.replaceState(null, "", "/");
let channel = new Channel();
let claimHome =
  location.protocol === "https:" &&
  (navigator.standalone === true ||
    matchMedia("(display-mode: standalone)").matches ||
    new URLSearchParams(location.search).get("home") === "1");
let view = "loading",
  sheet = "",
  model = {},
  epoch = 0,
  polling = false,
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
  () => !isInstalled() && view === "remote" && !dialog.open && !model.locked && !connecting && !heldKey,
  () => show("install"),
);
const playhead = timeline(send);
const link = new PointerLink((reason) => {
  if (view !== "remote" || document.hidden) return;
  resetPad();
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
  setTimeout(() => {
    if (view === "remote" && !document.hidden && !connecting && !link.socket) void connect();
  }, 1350);
}, tour.used);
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
function setMode() {
  $("pad").hidden = arrows;
  const quick = !arrows && canDictate(model);
  $("voiceCorner").hidden = !quick;
  $("mic").hidden = quick;
  document.querySelector(".wheelArea").hidden = !arrows;
  $("switch")
    .querySelector("use")
    .setAttribute("href", arrows ? "#i-pad" : "#i-arrows");
  $("switch").querySelector("span").textContent = arrows ? "Trackpad" : "Arrows";
  $("switch").setAttribute("aria-label", arrows ? "Show trackpad" : "Show arrows");
  $("mode").textContent = arrows ? "Navigation" : "Trackpad";
  $("subhead").textContent = arrows
    ? model.player || "Open a player on your Mac"
    : !model.permission
      ? "Check Mac permissions"
      : !model.pointer
        ? "Enable mouse control on Mac"
        : "Two fingers to scroll";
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
  if (view !== id) {
    cancelHold();
    interruptVoice();
    if (dialog.open) dialog.close();
    $("notice").hidden = true;
  }
  if (id !== "remote") {
    light.cancel();
    sound.cancel();
    playhead.clear();
    link.close();
    resetPad();
    arrows = false;
  }
  view = id;
  document.documentElement.classList.add("remoteReady");
  document.querySelector('meta[name="theme-color"]').content = "#1c1d20";
  for (const v of ["loading", "remote", "pair", "offline", "voiceStart"]) $(v).hidden = v !== id;
  for (const el of document.querySelectorAll('.tip[data-show="install"]')) el.hidden = isInstalled();
};
function notice(text, duration = 2400) {
  clearTimeout(toastTimer);
  $("notice").textContent = text;
  $("notice").hidden = false;
  toastTimer = setTimeout(() => {
    $("notice").hidden = true;
  }, duration);
}
function pairing(note = "") {
  pin.value = "";
  $("connect").disabled = true;
  $("pairNote").textContent = note;
  page("pair");
}
function lost(e) {
  pause();
  ++epoch;
  connecting = false;
  $("clearSaved").hidden = !channel.trusted;
  $("unavailable").textContent = channel.name ? channel.name + " is offline" : "Mac out of reach";
  $("reason").textContent =
    e?.message === "changed"
      ? "The Mac identity has changed. Verify the address on your Mac before forgetting this pairing and scanning a new code."
      : e?.message === "version"
        ? "Reload AirControl to use the latest version."
        : "Make sure your Mac is awake, AirControl is on and both devices are on the same Wi-Fi.";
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
function paint(s, seq) {
  if (seq < latest) return;
  latest = seq;
  const previous = model;
  model = s;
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
    link.close();
    resetPad();
  }
  $("name").textContent = s.name;
  $("device").setAttribute("aria-label", "Connected to " + s.name + ". Device details.");
  feedback.sync();
  $("timer").classList.toggle("on", s.awake > 0);
  $("awakeLabel").textContent = s.awake > 0 ? Math.ceil(s.awake / 60) + " min left" : "Stay awake";
  const fresh = view !== "remote";
  page("remote");
  if (s.locked && (!previous.locked || fresh)) show("locked");
  else if (!s.locked && sheet === "locked" && dialog.open) dialog.close();
  else if (!s.permission && !s.locked && fresh && offerSetupOnce()) show("permission");
  else if (s.permission && !previous.permission && dialog.open && sheet === "permission") {
    dialog.close();
    notice("Controls enabled");
  }
}
async function connect(ticket, expectedKey) {
  if (connecting) return;
  connecting = true;
  const generation = ++epoch;
  $("retry").textContent = "Connecting…";
  try {
    link.close();
    resetPad();
    await channel.open(expectedKey);
    warmAssets(channel.ui);
    if (generation !== epoch) return;
    if (channel.trusted) {
      const seq = ++revision;
      const s = await channel.call("state");
      if (generation !== epoch) return;
      if (s.name) {
        paint(s, seq);
        return;
      }
      if (s.error === "unpaired") {
        channel.remove();
        if (!ticket) return pairing("This device needs a new code.");
      }
    }
    if (ticket) return await submit(ticket, generation);
    if (claimHome) {
      claimHome = false;
      const s = await channel.call("pair", { confirmation: "home", device: label });
      if (generation !== epoch) return;
      if (s.name) {
        channel.remember(s.name);
        paint(s, ++revision);
        return;
      }
    }
    pairing();
  } catch (e) {
    if (generation === epoch) lost(e);
  } finally {
    if (generation === epoch) connecting = false;
  }
}
async function submit(proof, generation) {
  $("connect").disabled = true;
  $("connect").textContent = "Connecting…";
  try {
    const seq = ++revision;
    const s = await channel.call("pair", { proof, device: label });
    if (generation !== epoch) return;
    if (s.name) {
      channel.remember(s.name);
      paint(s, seq);
      if (!dialog.open && !channel.persistent) notice("Connected for this visit");
    } else {
      pairing(
        {
          wrong: "Check the code and try again.",
          expired: "Get a new code from AirControl on your Mac.",
          limit: "Remove an old device on your Mac first.",
          storage: "Your Mac couldn’t save this device.",
        }[s.error] || "Try a new code.",
      );
      if (s.error === "wrong") pin.focus();
    }
  } catch (e) {
    if (generation === epoch) lost(e);
  } finally {
    $("connect").textContent = "Connect";
  }
}
pin.addEventListener("input", () => {
  pin.value = pin.value.replace(/\D/g, "").slice(0, 6);
  $("connect").disabled = pin.value.length !== 6;
  $("pairNote").textContent = "";
});
$("pairForm").onsubmit = async (e) => {
  e.preventDefault();
  if (connecting || pin.value.length !== 6) return;
  connecting = true;
  const gen = ++epoch;
  try {
    await channel.open();
    await submit(pin.value, gen);
  } catch (e) {
    if (gen === epoch) lost(e);
  } finally {
    if (gen === epoch) connecting = false;
  }
};
$("retry").onclick = () => connect();

const navOps = ["select", "up", "down", "left", "right", "back", "full", "space"];
const free = ["mute", "volume", "brightness", "awake", "forget", "state"];
async function send(op, extra = {}) {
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
      epoch++;
      channel.remove();
      return pairing("This device needs a new code.");
    }
    if (op === "forget" && s.ok) {
      epoch++;
      channel.remove();
      channel = new Channel();
      model = {};
      return pairing("Disconnected from your Mac.");
    }
    if (s.name) paint(s, seq);
    if (
      !s.error &&
      !s.confirmation &&
      ["mute", "play", "previous", "next", "awake", "seek", "type", ...navOps].includes(op)
    )
      tour.used();
    if (s.error) {
      if (op === "type" || op === "keyboardTarget") return s;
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
  const fraction = (Number(element.value) - Number(element.min)) / (Number(element.max) - Number(element.min));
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
  if (which === "install" && isInstalled()) return;
  if (which === "keyboard" || which === "voice") {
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
    device: "Saved Mac",
    pointer: "Enable mouse and keyboard",
    keyboard: "Keyboard",
    voice: "Voice typing",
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
    locked: "Mac locked",
  };
  $("sheetTitle").textContent = titles[which];
  if (voiceInterrupted) p("Dictation stopped.");
  switch (which) {
    case "voice":
      stopVoice = microphone(box, model, channel, send, direct);
      break;
    case "keyboard":
      editor = composer(box, send);
      break;
    case "settings":
      list(
        row("Saved Mac", "device", "mac"),
        row("Voice typing", "voice", "mic"),
        row("Trackpad settings", "tune", "tune"),
        button("Send Space bar", { op: "space" }, "play"),
      );
      list(
        ...(!isInstalled() ? [row("Add to Home Screen", "install", "share")] : []),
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
        "Slide a finger to move the pointer. Tap once to click or twice to double-click. Scroll with two fingers or tap with both to right-click.",
      );
      p(
        "Play and pause works like the media key on your Mac. Choose Send Space bar in More controls if a website ignores it.",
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
      const toggle = append("label", "Haptic feedback");
      toggle.className = "toggleRow";
      const toggleInput = document.createElement("input");
      toggleInput.type = "checkbox";
      toggleInput.setAttribute("switch", "");
      toggleInput.id = "haptics";
      if (!("switch" in toggleInput)) toggleInput.className = "fallback";
      toggleInput.checked = channel.haptics;
      toggleInput.onchange = () => {
        channel.haptics = toggleInput.checked;
        channel.remember(model.name);
        feedback.sync();
      };
      toggle.append(toggleInput);
      if (!feedback.supported) p("This browser can show a press but can’t provide physical feedback.");
      p("Tap to click. Tap twice to double-click. Use two fingers to scroll or tap with both to right-click.");
      list(
        button("Click", { mouse: "click" }, "pointer"),
        button("Right-click", { mouse: "secondary" }, "pointer"),
      );
      break;
    }
    case "device":
      append("strong", model.name);
      p(
        channel.persistent
          ? "Saved on this device. AirControl reconnects when this address is reachable."
          : "Connected for this visit. Allow website storage to save this Mac.",
      );
      list(row(model.device || label, "tune", "pad"), row("Connection help", "help", "wifi"));
      p(
        "Connected over Wi-Fi or Ethernet at " +
          location.host +
          ". To save a different Mac, scan its QR code and add it to your Home Screen.",
      );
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
      if (!model.permission) return show("permission");
      if (model.locked) return show("locked");
      p("You’ll need to unlock " + model.name + " in person. This also ends the Stay awake timer.");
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
    case "locked":
      p("Unlock your Mac in person to resume using the remote.");
      primary("Done", { dismiss: "yes" });
      break;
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
      p("This device will need to pair again. Safari and your Home Screen app can have separate pairings.");
      primary("Forget This Mac", { op: "forget" }, true);
      primary("Cancel", { dismiss: "yes" });
      break;
    case "install":
      tour.mount(box);
      break;
    case "help":
      steps(
        "Join the same private Wi-Fi as your Mac. Guest networks can block nearby devices.",
        "Click the AirControl remote icon in the Mac menu bar. Choose Pair iPhone or New Code.",
        "Scan the QR code with Camera, or open the address shown and enter the six digits.",
      );
      p(
        "If the address changes, scan the new code. Allow Local Network access on the Mac and iPhone if asked.",
      );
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
  if (sheet === "keyboard" || sheet === "voice") $("sheetBody").replaceChildren();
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
    pairing("Scan a fresh QR code or enter the code from your Mac.");
    return;
  }
  if (d.special || b.id === "sendText") return;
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
    if (view === "remote" && !heldKey) await send("state");
    else if (view === "offline" && channel.trusted && !dialog.open) await connect();
  } finally {
    polling = false;
  }
}
function nextPoll() {
  setTimeout(
    async () => {
      await poll();
      nextPoll();
    },
    playhead.visible() ? 1150 : 2500,
  );
}
nextPoll();
function interruptVoice() {
  if (sheet !== "voice" || !$("talk")) return;
  const interrupted = stopVoice?.(dialog.open);
  stopVoice = undefined;
  dialog.close();
  if (!interrupted) return;
  // The sheet has gone away. Keep a warning for the next visible frame.
  const report = () => requestAnimationFrame(() => notice("Dictation stopped", 6000));
  if (document.hidden) document.addEventListener("visibilitychange", report, { once: true });
  else report();
}
function pause() {
  interruptVoice();
  light.cancel();
  sound.cancel();
  playhead.clear();
  link.close();
  resetPad();
  cancelHold();
  if (dialog.open && ["lock", "forget"].includes(sheet)) dialog.close();
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) pause();
  else if (view === "remote" || view === "offline") void connect();
});
window.addEventListener("pagehide", pause);
window.addEventListener("online", () => {
  if (view === "offline") void connect();
});
window.addEventListener("pageshow", (e) => {
  if (e.persisted && view !== "voiceStart") void connect();
});
window.addEventListener("hashchange", () => {
  if (/^#(v1|voice|install)\./.test(location.hash)) location.reload();
});
watchInstallation(() => {
  if (dialog.open && sheet === "install") dialog.close();
  for (const node of document.querySelectorAll('[data-show="install"]')) node.hidden = true;
});
// Safari and an installed iPhone app have separate localStorage. Stage
// only the unused invitation for iOS to copy on Add to Home Screen.
// The new app makes its own private key, never shared with Safari.
async function installVoice(invite) {
  page("voiceStart");
  const box = $("voiceStart");
  box.innerHTML =
    '<div class="voiceSetup"><img class="logo" alt=""><h1>AirControl with Voice</h1>' +
    "<p>Share → Add to Home Screen.<br>Keep Open as Web App on, then tap Add.</p>" +
    '<p class="handoff" role="status"></p>' +
    '<button class="tip" disabled>Continue in Safari</button></div>';
  box.querySelector("img").src = document.querySelector('link[rel="apple-touch-icon"]').href;
  const use = box.querySelector("button");
  const next = box.querySelector(".handoff");
  try {
    await channel.open(invite[1]);
    const s = await channel.call("prepareInstall", { proof: invite[2] });
    if (!s.ok) throw Error("expired");
  } catch {
    next.textContent = "Use the six-digit code on your Mac if asked.";
  }
  use.disabled = false;
  use.onclick = () => {
    box.replaceChildren();
    page("loading");
    void connect(invite[2], invite[1]);
  };
}
ready().then((ok) => {
  if (ok) {
    sizeStandalone();
    if (voiceQR && location.hostname.endsWith(".local")) {
      page("voiceStart");
      voiceSetup($("voiceStart"), location.hostname, voiceQR, () => {
        page("loading");
        $("voiceStart").replaceChildren();
        void connect(voiceQR[2], voiceQR[1]);
      });
    } else if (installQR && !claimHome && ["iPhone", "iPad"].includes(label)) {
      void installVoice(installQR);
    } else {
      const link = installQR || qr;
      void connect(link?.[2], link?.[1]);
    }
  }
});
