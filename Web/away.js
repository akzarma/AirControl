import { isAwayHost, tailnetPage } from "./transport.js";

// The phone asks the Mac to display its setup. Authorization and sign-in
// stay on the Mac, even when automatic nearby connections are enabled.
export function awayPanel(box, model, channel) {
  const panel = document.createElement("div");
  panel.className = "voiceSetup awayPanel";
  panel.innerHTML =
    '<div class="awayMark"><svg aria-hidden="true"><use href="#i-away"/></svg></div>' +
    '<h1 role="status"></h1><p></p><button class="primary"></button>' +
    '<a class="tip" target="_blank" rel="noopener noreferrer" hidden></a>';
  box.append(panel);
  const title = panel.querySelector("h1");
  const info = panel.querySelector("p");
  const action = panel.querySelector("button");
  const more = panel.querySelector("a");
  const show = (heading, note, text, press) => {
    title.textContent = heading;
    info.textContent = note;
    action.textContent = text;
    action.onclick = press;
    action.disabled = !press;
  };
  const link = (text, url) => {
    more.textContent = text;
    more.href = url;
    more.hidden = false;
  };
  const openMac = async () => {
    action.disabled = true;
    try {
      if (!(await channel.call("openAway")).ok) throw Error();
      show("Continue on your Mac", "Choose Tailscale in AirControl. This screen will update automatically.", "Open on Mac", openMac);
    } catch {
      show("Check your Mac", "Open AirControl on your Mac and click the globe.", "Try Again", openMac);
    }
  };
  if (!isAwayHost(model.awayHost)) {
    const stage = {
      off: ["Connect with Tailscale", "Use this remote on cellular or another Wi-Fi network."],
      starting: ["Connecting your Mac…", "Waiting for Tailscale."],
      login: ["Sign in on your Mac", "Use the same Tailscale account as your iPhone."],
      error: ["Check Tailscale on your Mac", "Open AirControl to finish connecting."],
    }[model.awayState] || ["Connect with Tailscale", "Update AirControl on your Mac to get started."];
    show(...stage, "Open on Mac", openMac);
    return;
  }
  const direct = "https://" + model.awayHost + ":8430/?setup=away#mac." + channel.host;
  if (location.protocol !== "https:") {
    title.textContent = "Your Mac is ready";
    info.textContent = "Connect Tailscale on iPhone, then save the private remote to your Home Screen.";
    action.hidden = true;
    link("Open private remote", direct);
    more.className = "primary";
    return;
  }
  const check = async () => {
    panel.classList.remove("ready");
    more.hidden = true;
    show("Checking connection…", "Reaching your Mac through Tailscale.", "Checking…", null);
    try {
      const ms = await channel.checkAway();
      panel.classList.add("ready");
      show("Ready anywhere", (channel.usingAway ? "Using Tailscale" : "Wi-Fi first, Tailscale when away") + " · " + ms + " ms", "Check Again", check);
      // iOS can evict a cache. The original Lancert URL cannot bootstrap
      // a fresh launch after the Mac gets a different Wi-Fi address.
      if (!tailnetPage) link("Save a stable Home Screen link", direct);
    } catch {
      show("Connect Tailscale", "On iPhone, turn on Tailscale with the same account as your Mac.", "Check Again", check);
      link("Get Tailscale for iPhone", "https://apps.apple.com/app/tailscale/id1470499037");
    }
  };
  void check();
}
