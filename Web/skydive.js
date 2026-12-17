import { dictation } from "./voice.js";

// One foreground session follows the user between the remote and Screen
// View. The two controls never create two tracks, sockets or wake locks.
export function skydiveMic(getChannel, model, guidance, report) {
  const $ = id => document.getElementById(id);
  const home = $("skydiveMic"), screen = $("screenSkydive"), stop = $("stopSkydive");
  let mic, origin;
  const active = () => !!mic?.active();

  function setup() {
    const m = model();
    if (!m.voiceEnabled) return "On your Mac, open AirControl → Voice and enable Voice.";
    if (location.protocol !== "https:" || !isSecureContext)
      return "Open the secure AirControl link on this phone.";
    if (!navigator.mediaDevices?.getUserMedia || !window.AudioWorkletNode)
      return "Open AirControl in Safari and allow microphone access.";
    if (!m.skydive) return "Update AirControl on your Mac.";
    if (m.skydive === "install") return "On your Mac, open AirControl → Voice → Install Skydive Mic.";
    if (m.skydive === "restart") return "Skydive mic is installed. Restart your Mac to load it.";
    if (m.skydive === "unavailable") return "Check AirControl → Voice on your Mac. The Skydive mic is unavailable.";
    if (!m.skydiveAllowed)
      return "On your Mac, open AirControl → Saved Devices and enable Skydive mic for this phone" +
        (m.deviceTag ? " (" + m.deviceTag + ")" : "") + ".";
    if (m.skydive !== "ready") return "Open Skydive in ChatGPT on your Mac and switch to Voice.";
    return "";
  }

  function sync() {
    const busy = active();
    const live = busy && home.classList.contains("listening");
    home.querySelector("span").textContent = live ? "Stop mic" : busy ? "Connecting…" : "Skydive mic";
    for (const control of [home, screen]) {
      control.setAttribute("aria-pressed", String(busy));
      control.setAttribute("aria-label", busy ? "Stop Skydive mic" : "Skydive mic");
    }
    screen.classList.toggle("listening", live);
    screen.classList.toggle("preparing", busy && !live);
    screen.querySelector("use").setAttribute("href", busy ? "#i-stop" : "#i-waveform");
    stop.hidden = !busy;
    $("padMic").disabled = $("mic").disabled = busy;
    $("screenMic").toggleAttribute("inert", busy);
  }

  function disconnect(forced = false) {
    const interrupted = mic?.dispose(forced);
    mic = origin = undefined;
    sync();
    if (interrupted) report("Skydive mic stopped", true);
  }
  function refresh(hidden) {
    home.hidden = screen.hidden = hidden;
    if (active() && (hidden || origin !== getChannel() || model().locked || !model().permission ||
        !model().pointer || setup())) disconnect(true);
    if (!active() && $("startSkydive")) {
      const reason = setup();
      $("startSkydive").hidden = !!reason;
      $("skydiveHelp").textContent = reason ||
        "Switch Skydive to Voice first. Your phone replaces the Mac mic until you stop.";
    }
  }
  function toggle() {
    if (active()) return mic.toggle();
    if (document.hidden || home.hidden || model().locked) return;
    if (!model().permission || !model().pointer || setup()) return guidance();
    origin = getChannel();
    mic = dictation(home, origin, null, {
      skydive: true,
      blockEdits: sync,
      say(title, note, interrupted) {
        sync();
        if (title === "Reconnecting Skydive mic…" || title === "Skydive audio interrupted briefly") return report(title);
        if (home.classList.contains("preparing")) return;
        if (home.classList.contains("listening") && !home.disabled)
          return report("Skydive mic on · Tap to stop");
        if (!active()) report(interrupted ? title + " · " + note : note || title, interrupted);
      },
    });
    mic.toggle();
  }
  home.onclick = screen.onclick = stop.onclick = toggle;
  return { active, healthy: () => !!mic?.healthy(), refresh, disconnect, setup, toggle };
}
