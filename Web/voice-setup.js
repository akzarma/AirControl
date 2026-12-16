// Keep the single-use QR invite in memory. Hand it off only after this
// browser has confirmed that it trusts the secure address.
export function voiceSetup(container, host, invite, skip, expectedKey, title = "Voice with Wispr Flow") {
  const group = document.createElement("div");
  group.className = "voiceSetup";
  group.innerHTML =
    '<div class="logo glass"><svg><use href="#i-mic"/></svg></div>' +
    "<h1></h1>" +
    '<p role="status">Checking this Mac…</p>' +
    '<div class="trustSteps" hidden>' +
    '<a class="primary" href="/aircontrol.cer">Download certificate</a>' +
    "<ol hidden><li>In Settings → Profile Downloaded, check the SHA-256 under More Details. Install only if it matches your Mac.</li>" +
    "<li>Settings → General → About → Certificate Trust Settings. Turn on <b>AirControl Voice</b>.</li></ol>" +
    '<button class="tip">Already trusted? Open remote</button>' +
    '<a class="tip" hidden>Open secure address</a></div>';
  container.append(group);
  group.querySelector("h1").textContent = title;
  const note = group.querySelector("p");
  const steps = group.querySelector(".trustSteps");
  const [download, direct] = group.querySelectorAll("a");
  const list = group.querySelector("ol");
  const open = group.querySelector("button");
  const valid = /^[a-z0-9-]{1,63}\.local$/.test(host);
  const automatic =
    !invite && typeof host === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.lancert\.dev$/.test(host);
  const address = "https://" + host + (automatic ? ":8429" : ":8428");
  const home =
    navigator.standalone === true ||
    matchMedia("(display-mode: standalone)").matches ||
    new URLSearchParams(location.search).get("home") === "1";
  // The old HTTP shortcut cannot change its own origin. Link to the HTTPS
  // installation page, carrying only the public Mac identifier.
  const secureApp = address + "/?setup=voice" + (expectedKey ? "#mac." + expectedKey : "");
  function offerSecureApp() {
    group.querySelector("h1").textContent = "Voice on your Home Screen";
    steps.hidden = direct.hidden = false;
    open.hidden = download.hidden = list.hidden = true;
    direct.className = "primary";
    direct.textContent = "Open secure app";
    direct.href = secureApp;
    if (home) {
      direct.target = "_blank";
      direct.rel = "noopener noreferrer";
    }
    note.textContent = automatic
      ? "Add the secure AirControl icon once to use the mic."
      : "Your certificate works. Add the secure AirControl icon once to use the mic.";
  }
  let active = true,
    busy = false,
    downloaded = false;
  const resume = () => {
    if (!document.hidden && !steps.hidden) void check(downloaded);
  };
  function dispose() {
    active = false;
    document.removeEventListener("visibilitychange", resume);
    window.removeEventListener("pageshow", resume);
  }
  function instructions(installed = false) {
    list.hidden = false;
    list.firstElementChild.hidden = installed;
    list.classList.toggle("installed", installed);
    open.textContent = "Open AirControl";
    open.className = "primary";
    download.className = "tip subtle";
    download.textContent = installed ? "Need the certificate?" : "Download again";
  }
  async function check(retry) {
    if (!active || busy || !valid) return;
    busy = true;
    open.disabled = true;
    note.textContent = "Checking this Mac…";
    const probe = (url, ms) =>
      fetch(url, {
        credentials: "omit",
        cache: "no-store",
        redirect: "error",
        signal: AbortSignal.timeout(ms),
      });
    let timeout = false;
    try {
      const response = await probe(address + "/voice-ready", 5500);
      if (response.ok && (await response.text()) === "ready" && active) {
        dispose();
        if (!invite) return offerSecureApp();
        location.replace(address + "/#install." + invite[1] + "." + invite[2]);
        return;
      }
    } catch (error) {
      timeout = error.name === "TimeoutError";
    }
    if (!active) return;
    let status;
    try {
      const local = await probe("/voice-status", 3000);
      if (local.ok) status = await local.json();
    } catch {}
    if (!active) return;
    busy = false;
    open.disabled = false;
    steps.hidden = false;
    download.hidden = !status?.download;
    direct.hidden = true;
    list.hidden = true;
    if (!status || !status.enabled) {
      note.textContent = status
        ? "Enable Voice in AirControl on your Mac."
        : "Mac unreachable. Check Wi-Fi and leave AirControl open.";
      open.textContent = "Try again";
      return;
    }
    group.querySelector("li b").textContent = status.name;
    if (invite && !retry && !timeout) {
      note.textContent = status.download
        ? "Trust this Mac once on this iPhone."
        : "For a new certificate, open AirControl → Voice on your Mac.";
      open.textContent = "Already trusted? Open remote";
      return;
    }
    // A cross-origin probe failure alone cannot diagnose a certificate.
    // Top-level navigation still uses normal TLS validation. Never forward
    // the invitation on this fallback, even if the user accepts a warning.
    direct.hidden = false;
    direct.href = invite ? address + "/" : secureApp;
    if (home) {
      direct.target = "_blank";
      direct.rel = "noopener noreferrer";
    }
    instructions(true);
    if (timeout) {
      list.hidden = true;
      note.textContent = "Voice is on, but the secure address timed out. Check Wi-Fi. Stop if Safari warns.";
    } else {
      note.textContent = "Voice is on. Check full trust on this iPhone. Stop if Safari warns.";
    }
    open.textContent = "Check again";
  }
  if (skip) {
    const basic = document.createElement("button");
    basic.className = "tip subtle";
    basic.textContent = "Continue without Voice";
    basic.onclick = () => {
      dispose();
      skip();
    };
    group.append(basic);
  }
  // The paired Mac supplied its public HTTPS name in its encrypted state.
  // Older HTTP icons can open it without a profile, probe or pairing ticket.
  if (automatic) {
    offerSecureApp();
    steps.replaceChildren(direct);
    return dispose;
  }
  if (!valid) {
    note.textContent = "Open AirControl → Voice on your Mac.";
    return dispose;
  }
  download.onclick = () => {
    downloaded = true;
    direct.hidden = true;
    instructions();
    note.textContent = "Finish both steps, then return here.";
  };
  open.onclick = () => check(true);
  document.addEventListener("visibilitychange", resume);
  window.addEventListener("pageshow", resume);
  void check(false);
  return dispose;
}
