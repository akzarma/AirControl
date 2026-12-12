// A Voice QR keeps the single-use invite in memory until the user chooses a
// remote. Never put it in a request, storage, the trust probe, or a profile.
export function voiceSetup(container, host, invite, skip) {
  const group = document.createElement("div");
  group.className = "voiceSetup";
  group.innerHTML =
    '<div class="logo glass"><svg><use href="#i-mic"/></svg></div>' +
    "<h1>Voice with Wispr Flow</h1>" +
    '<p role="status">Checking this Mac…</p>' +
    '<div class="trustSteps" hidden>' +
    '<a class="primary" href="/aircontrol.cer">Download certificate</a>' +
    "<ol hidden><li>Settings → Profile Downloaded → More Details. Install only if the SHA-256 matches your Mac.</li>" +
    "<li>General → About → Certificate Trust Settings. Trust that AirControl Voice certificate.</li></ol>" +
    '<button class="tip">Already trusted? Open remote</button></div>';
  container.append(group);
  const note = group.querySelector("p");
  const steps = group.querySelector(".trustSteps");
  const download = group.querySelector("a");
  const list = group.querySelector("ol");
  const open = group.querySelector("button");
  let busy = false,
    active = true;
  const valid = /^[a-z0-9-]{1,63}\.local$/.test(host);
  const address = "https://" + host + ":8428";
  const resume = () => {
    if (!document.hidden && !list.hidden) void check(false);
  };
  function dispose() {
    active = false;
    document.removeEventListener("visibilitychange", resume);
    window.removeEventListener("pageshow", resume);
  }
  async function check(retry) {
    if (!active || busy || !valid) return;
    busy = true;
    open.disabled = true;
    try {
      // An ordinary browser TLS handshake verifies the existing iOS trust
      // decision, even after storage is cleared. No warning is bypassed.
      const response = await fetch(address + "/voice-ready", {
        credentials: "omit",
        cache: "no-store",
        redirect: "error",
        signal: AbortSignal.timeout(2300),
      });
      if (active && response.ok && (await response.text()) === "ready" && active) {
        dispose();
        const fragment = invite ? "#install." + invite[1] + "." + invite[2] : "";
        location.replace(address + "/" + fragment);
        return;
      }
    } catch {}
    busy = false;
    if (!active) return;
    open.disabled = false;
    steps.hidden = false;
    note.textContent = retry
      ? "Can’t connect. Check Voice on your Mac and certificate trust on iPhone."
      : invite
        ? "Trust this Mac once to use Voice."
        : "Open AirControl → Voice on your Mac first.";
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
  if (!invite && (navigator.standalone === true || matchMedia("(display-mode: standalone)").matches)) {
    group.querySelector("h1").textContent = "Upgrade this icon";
    note.textContent =
      "On your Mac, open AirControl → Voice. Scan once and add the secure icon to your Home Screen.";
    return dispose;
  }
  if (!valid) {
    note.textContent = "Open AirControl → Voice on your Mac.";
    return dispose;
  }
  download.onclick = () => {
    list.hidden = false;
    note.textContent = "Finish in Settings, then come back here.";
    open.textContent = "Open AirControl";
    open.className = "primary";
    download.className = "tip subtle";
    download.textContent = "Download again";
  };
  open.onclick = () => check(true);
  document.addEventListener("visibilitychange", resume);
  window.addEventListener("pageshow", resume);
  void check(false);
  return dispose;
}
