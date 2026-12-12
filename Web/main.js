import { PointerLink, trackpad } from "./trackpad.js";
import { Channel } from "./transport.js";
const $ = (id) => document.getElementById(id);
const dialog = $("sheet");
const pin = $("code");
const standalone = navigator.standalone || matchMedia("(display-mode: standalone)").matches;
const label = /iPhone/.test(navigator.userAgent)
  ? "iPhone"
  : /iPad/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
    ? "iPad"
    : /Mac/.test(navigator.platform)
      ? "Mac"
      : "Browser";
const qr = location.hash.match(/^#v1\.([\w-]{43})\.([\w-]{32})$/);
if (location.hash) history.replaceState(null, "", "/");
let channel = new Channel();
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
  dragging = false,
  adjusting = 0,
  revision = 0,
  latest = 0;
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
const resetPad = trackpad($("pad"), link, authorize, () => channel.speed, notice);
function setMode() {
  $("pad").hidden = arrows;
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
      ? "Allow Accessibility on Mac"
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
$("louder").onclick = () => {
  if (Number.isInteger(model.volume)) void send("volume", { value: Math.min(model.volume + 6, 100) });
};
const page = (id) => {
  if (view !== id) {
    cancelHold();
    if (dialog.open) dialog.close();
    $("notice").hidden = true;
  }
  if (id !== "remote") {
    link.close();
    resetPad();
    arrows = false;
  }
  view = id;
  for (const v of ["loading", "remote", "pair", "offline"]) $(v).hidden = v !== id;
  for (const el of document.querySelectorAll('.tip[data-show="install"]')) el.hidden = standalone;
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
function drawVolume(v) {
  $("volume").value = String(v);
  $("volume").parentNode.style.setProperty("--level", v + "%");
  $("level").textContent = v + "%";
}
function paint(s, seq) {
  if (seq < latest) return;
  latest = seq;
  const previous = model;
  model = s;
  if (channel.trusted && channel.name !== s.name) channel.remember(s.name);
  setMode();
  if (s.pointer && s.permission && !s.locked && !document.hidden) link.open(channel);
  else {
    link.close();
    resetPad();
  }
  $("name").textContent = s.name;
  $("device").setAttribute("aria-label", "Connected to " + s.name + ". Device details.");
  const hasVolume = Number.isInteger(s.volume);
  $("fixed").hidden = hasVolume;
  $("louder").hidden = !hasVolume;
  $("level").hidden = !hasVolume;
  $("volume").parentNode.hidden = !hasVolume;
  $("mute").disabled = typeof s.muted !== "boolean";
  $("mute").setAttribute("aria-label", s.muted ? "Unmute" : "Mute");
  $("mute").setAttribute("aria-pressed", String(Boolean(s.muted)));
  $("mute")
    .querySelector("use")
    .setAttribute("href", s.muted ? "#i-muted" : "#i-low");
  $("mute").parentNode.classList.toggle("silent", !!s.muted);
  if (hasVolume && !dragging && Date.now() > adjusting) drawVolume(s.volume);
  $("awake").classList.toggle("on", s.awake > 0);
  $("awakeLabel").textContent = s.awake > 0 ? Math.ceil(s.awake / 60) + " min left" : "Stay awake";
  const fresh = view !== "remote";
  page("remote");
  if (s.locked && (!previous.locked || fresh)) show("locked");
  else if (!s.locked && sheet === "locked" && dialog.open) dialog.close();
  else if (!s.permission && fresh) show("permission");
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
const free = ["mute", "volume", "awake", "forget", "state"];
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
    if (s.error) {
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
let volumeTimer,
  volumeBusy = false,
  desired;
async function sendVolume() {
  clearTimeout(volumeTimer);
  volumeTimer = null;
  if (volumeBusy || desired === undefined) return;
  if (view !== "remote" || document.hidden) {
    desired = undefined;
    return;
  }
  volumeBusy = true;
  const target = desired;
  desired = undefined;
  await send("volume", { value: target });
  volumeBusy = false;
  if (desired !== undefined) volumeTimer = setTimeout(sendVolume, 75);
}
$("volume").oninput = (e) => {
  dragging = true;
  desired = Number(e.target.value);
  drawVolume(desired);
  adjusting = Date.now() + 900;
  if (!volumeTimer)
    volumeTimer = setTimeout(() => {
      volumeTimer = null;
      void sendVolume();
    }, 95);
};
$("volume").onchange = $("volume").onpointerup = () => {
  dragging = false;
  clearTimeout(volumeTimer);
  volumeTimer = null;
  void sendVolume();
};
$("volume").onpointercancel = () => {
  dragging = false;
  desired = undefined;
};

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
function show(which) {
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
    pointer: "Enable mouse control",
    tune: "Trackpad settings",
    awake: "Stay awake",
    lock: "Lock this Mac?",
    forget: "Forget this Mac?",
    offlineForget: "Forget saved Mac?",
    help: "Connection help",
    install: "Add to Home Screen",
    permission: "Allow controls",
    guide: "Using the remote",
    locked: "Mac locked",
  };
  $("sheetTitle").textContent = titles[which];
  switch (which) {
    case "settings":
      list(
        row("Saved Mac", "device", "mac"),
        row("Trackpad settings", "tune", "tune"),
        button("Send Space bar", { op: "space" }, "play"),
      );
      list(
        ...(!standalone ? [row("Add to Home Screen", "install", "share")] : []),
        row("Using the remote", "guide", "code"),
        row("Connection help", "help", "wifi"),
      );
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
      p("Full screen uses Control-Command-F. For fixed HDMI audio, use your TV remote.");
      break;
    case "pointer":
      p(
        "Open AirControl on your Mac. In Saved Devices, turn on Mouse control for " +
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
        speedCaption.textContent =
          Number(range.value).toFixed(2) + "×" + (range.value === "1" ? " · Default" : "");
      };
      update();
      range.oninput = update;
      range.onchange = () => {
        channel.speed = Number(range.value);
        channel.remember(model.name);
      };
      p(
        "Tap to click. Tap twice to double-click. Use two fingers to scroll or tap with both to right-click.",
      );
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
        "On your Mac, open AirControl from the menu bar and click Enable. Turn on AirControl under Privacy & Security → Accessibility.",
      );
      p(
        "Mouse control, playback, navigation and lock need permission. Volume and Stay awake work independently.",
      );
      primary("Got It", { dismiss: "yes" });
      break;
    case "awake":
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
      steps(
        "In Safari, tap Share. You may need to open the page menu first.",
        "Choose Add to Home Screen, turn on Open as Web App and tap Add.",
        "Open AirControl from your Home Screen. If asked, enter a fresh code from your Mac.",
      );
      p("Safari and the Home Screen app can save separate connections.");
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
  $("close").focus({ preventScroll: true });
}
dialog.addEventListener("close", () => {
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
  if (d.mouse) {
    dialog.close();
    if (arrows) {
      arrows = false;
      setMode();
    }
    if (authorize() && !link.send(d.mouse)) notice("Try again.");
    return;
  }
  if (d.show) return show(d.show);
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
    if (view === "remote" && !dragging && !heldKey) await send("state");
    else if (view === "offline" && channel.trusted && !dialog.open) await connect();
  } finally {
    polling = false;
  }
}
setInterval(poll, 3500);
function pause() {
  link.close();
  resetPad();
  cancelHold();
  desired = undefined;
  dragging = false;
  clearTimeout(volumeTimer);
  volumeTimer = null;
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
  if (e.persisted) void connect();
});
window.addEventListener("hashchange", () => {
  if (location.hash.startsWith("#v1.")) location.reload();
});
void connect(qr?.[2], qr?.[1]);
