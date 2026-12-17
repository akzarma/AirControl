"""Exercise live-session failures over the loopback bridge with silent fake audio."""

import json
import os
import subprocess
import sys
import time
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

root = Path(sys.argv[1]).resolve()
# Neither the mic nor the chime uses a hardware device. Check the generated
# wave in a private MediaStream and capture Mac alerts in the fixture's log.
mock = """
Object.defineProperty(navigator, "standalone", {value: true});
window.buzz = [];
window.notes = [];
window.peak = 0;
if (window.testVibration) Object.defineProperty(navigator, "vibrate", {
  value: pattern => { buzz.push(pattern); return true; }
});
window.mockMic = MediaDevices.prototype.getUserMedia = async () => {
  if (window.denied) throw new DOMException("Test denial", "NotAllowedError");
  const ctx = new AudioContext();
  const source = ctx.createConstantSource(), out = ctx.createMediaStreamDestination();
  source.offset.value = window.testPhoneAudio ? 0.13 : 0;
  source.connect(out);
  source.start();
  await ctx.resume();
  window.track = out.stream.getAudioTracks()[0];
  track.addEventListener("ended", () => ctx.close(), {once:true});
  const stop = track.stop.bind(track);
  track.stop = () => { stop(); if(ctx.state !== "closed") ctx.close(); };
  return out.stream;
};
window.WebSocket = new Proxy(WebSocket, { construct(cls, args) {
  const ws = new cls(...args);
  if (args[0].endsWith("/voice")) {
    window.socket = ws;
    if (window.replyDelay) {
      const delay = window.replyDelay;
      ws.addEventListener("message", event => {
        event.stopImmediatePropagation();
        setTimeout(() => ws.onmessage?.(event), delay);
      });
      const send = ws.send.bind(ws);
      ws.send = bytes => { window.voiceWrites++; send(bytes); };
    }
    const sendVoice = ws.send.bind(ws);
    let held;
    ws.send = bytes => {
      if (held) { held.push(bytes); return; }
      if (!window.holdVoice) return sendVoice(bytes);
      const ms = window.holdVoice;
      window.holdVoice = 0;
      held = [bytes];
      setTimeout(() => {
        const burst = held;
        held = undefined;
        if (ws.readyState === cls.OPEN) for (const data of burst) sendVoice(data);
      }, ms);
    };
  }
  if (args[0].endsWith("/pointer")) window.pointer = ws;
  if (args[0].endsWith("/screen")) {
    window.screenSocket = ws;
    const send = ws.send.bind(ws);
    ws.send = bytes => {
      if (!window.delayScreen) return send(bytes);
      const delay = window.delayScreen;
      window.delayScreen = 0;
      setTimeout(() => { if (ws.readyState === cls.OPEN) send(bytes); }, delay);
    };
  }
  return ws;
}});
window.AudioWorkletNode = new Proxy(AudioWorkletNode, { construct(cls, args) {
  window.worklet = new cls(...args);
  return worklet;
}});
const interval = window.setInterval;
window.setInterval = (callback, ms, ...args) =>
  interval(() => { if (!window.frozen) callback(...args); }, ms);
const start = OscillatorNode.prototype.start;
OscillatorNode.prototype.start = function(when) {
  notes.push([this.frequency.value, track.readyState]);
  return start.call(this, when);
};
const connect = AudioNode.prototype.connect;
AudioNode.prototype.connect = function(to, ...args) {
  if (this instanceof GainNode && to === this.context.destination) {
    const ctx = this.context;
    const meter = ctx.createAnalyser();
    connect.call(this,meter);
    meter.connect(ctx.createMediaStreamDestination());
    const buf = new Float32Array(2048);
    const timer = setInterval(() => {
      meter.getFloatTimeDomainData(buf);
      window.peak = Math.max(window.peak,...buf);
      if (ctx.state === "closed") clearInterval(timer);
    }, 15);
    return to;
  }
  return connect.call(this,to,...args);
};
window.background = hidden => {
  Object.defineProperty(document, "hidden", {value: hidden, configurable: true});
  document.dispatchEvent(new Event("visibilitychange"));
};
"""


def check(browser, engine, folder, cfg):
    page = browser.new_page(
        viewport={"width": 393, "height": 793},
        is_mobile=True,
        has_touch=True,
        ignore_https_errors=True,
    )
    errors = []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.set_default_timeout(5500)
    vibrate = engine == "chromium"
    page.add_init_script("window.testVibration=" + json.dumps(vibrate) + ";\n" + mock)
    page.goto("https://127.0.0.1:18429/?home=1#v1." + cfg["key"] + "." + cfg["ticket"])
    assert page.evaluate(
        "!!window.mockMic && navigator.mediaDevices.getUserMedia===mockMic"
    )
    expect(page.locator("#remote")).to_be_visible()
    state = page.locator("#voiceState")
    log = folder / "voice.log"

    def start(selector="#talk"):
        page.tap(selector)
        expect(state).to_have_text("Listening…")
        expect(page.locator(".voicePanel.interrupted")).to_have_count(0)

    def stopped(count, extra_buzz=0):
        expect(state).to_have_text("Dictation stopped", timeout=3000)
        expect(state).to_have_attribute("aria-live", "assertive")
        expect(page.locator("#talk")).to_have_attribute("aria-label", "Start dictation")
        expect(page.locator("[data-edit=return]")).to_be_enabled()
        for _ in range(30):
            if page.evaluate("worklet.context.state === 'closed'"):
                break
            page.wait_for_timeout(50)
        assert page.evaluate("worklet.context.state === 'closed'")
        assert page.evaluate("notes") == [[880, "ended"], [554, "ended"]] * count
        assert page.evaluate("buzz") == [[90, 65, 150]] * (
            count + extra_buzz if vibrate else 0
        )

    page.evaluate("window.denied = true")
    page.tap("#padMic")
    expect(state).to_have_text("Tap to try again")
    page.evaluate("window.denied = false")
    start()
    page.wait_for_timeout(1550)
    expect(state).to_have_text("Listening…")
    page.tap("#talk")
    expect(state).to_have_text("Stopped")
    start()
    page.tap("#close")
    page.wait_for_timeout(350)
    assert page.evaluate(
        "!buzz.length && !notes.length && track.readyState === 'ended'"
    )
    print(
        engine,
        "permission denial, silence, intentional Stop and dismissal stayed quiet",
    )

    start("#padMic")
    page.evaluate("track.dispatchEvent(new Event('ended'));socket.close()")
    stopped(1)
    assert page.evaluate("peak") > 0.02, "no warning audio"
    page.screenshot(path=folder / "interrupted.png")
    start()
    page.evaluate("socket.close()")
    stopped(2)
    start()
    before = time.monotonic()
    page.evaluate("worklet.port.onmessage=null")
    while state.text_content() == "Listening…" and time.monotonic() - before < 2:
        page.wait_for_timeout(25)
    elapsed = time.monotonic() - before
    print(engine, f"worklet stall detected in {elapsed:.2f}s")
    assert elapsed < 1.5, (state.text_content(), errors, log.read_text())
    stopped(3)
    start()
    (folder / "disconnected").touch()
    stopped(4)
    expect(page.locator("#micReady")).to_be_hidden()
    (folder / "disconnected").unlink()
    start()
    page.evaluate("socket.onmessage=null")
    stopped(5)
    assert "Mac alert" not in log.read_text()
    print(
        engine,
        "mic loss, simultaneous socket error, dropped connection, Mac reader and missed replies passed",
    )

    start()
    page.evaluate("background(true)")
    expect(page.locator("#sheet")).to_be_hidden()
    page.wait_for_timeout(450)
    page.evaluate("background(false)")
    expect(page.locator("#notice")).to_have_text("Dictation stopped")
    expect(page.locator("#notice")).to_be_visible()
    page.wait_for_timeout(250)
    assert log.read_text().count("Mac alert") == 1, log.read_text()
    start("#padMic")
    page.evaluate("worklet.context.suspend()")
    stopped(5, extra_buzz=1)
    page.wait_for_timeout(350)
    assert log.read_text().count("Mac alert") == 2, log.read_text()
    print(engine, "Mac fallback and return-to-app warning passed")

    if os.environ.get("VOICE_FULL_LIMIT") and engine == "webkit":
        start()
        expect(state).to_have_text("Dictation stopped", timeout=121000)
        expect(page.locator("#voiceDescription")).to_contain_text("Time limit")
        stopped(6, extra_buzz=1)
        print(engine, "automatic duration limit passed")

    # No phone timer, no more frames, and no explicit end message.
    start()
    page.evaluate("window.frozen=true; worklet.port.onmessage=null")
    page.wait_for_timeout(1850)
    assert log.read_text().count("Mac alert") == 3, log.read_text()
    page.tap("#close")
    page.evaluate("window.frozen=false")
    print(engine, "Mac watchdog released the frozen stream and signaled once")
    # Both sockets run together over HTTPS. Use a synthetic desktop and
    # silent stream, with the same voice transport as the regular mic sheet.
    assert not errors, errors
    page.evaluate("notes.length = buzz.length = 0")
    expect(page.locator("#remote")).to_be_visible()
    expect(page.locator("#padMic")).to_be_visible()
    expect(page.locator("#keyboard + #screenShortcut")).to_be_visible()
    page.set_viewport_size({"width": 852, "height": 393})
    page.tap("#screenShortcut")
    mic = page.locator("#screenMic")
    expect(mic).to_be_enabled()
    page.evaluate("window.denied=true")
    mic.tap()
    expect(page.locator("#screenStatus")).to_contain_text("Allow")
    page.evaluate("window.denied=false")

    def dictate():
        mic.tap()
        expect(page.locator("#screenMic.listening")).to_have_count(1)
        expect(page.locator("#screenWindow")).to_be_visible()
        expect(page.locator("#sheet")).to_be_hidden()
        expect(page.locator("#screenReturn")).to_be_disabled()
        expect(page.locator("#screenDelete")).to_be_disabled()
        assert page.evaluate("screenImage.width===960 && track.readyState==='live'")

    dictate()
    page.screenshot(path=folder / "inline-voice.png")
    # Keep the pointer still past the initial socket deadline. A delayed
    # host timer must not end the view (or the dictation) after a valid probe.
    page.evaluate("window.originalPointer = window.pointer")
    page.wait_for_timeout(5500)
    assert page.evaluate(
        "pointer === originalPointer && pointer.readyState === WebSocket.OPEN"
    )
    expect(page.locator("#screenMic.listening")).to_have_count(1)
    mic.tap()
    expect(page.locator("#screenStatus")).to_have_text("Stopped")
    expect(page.locator("#screenReturn")).to_be_enabled()
    expect(page.locator("#screenDelete")).to_be_enabled()
    assert page.evaluate("track.readyState==='ended' && !buzz.length && !notes.length")

    dictate()
    page.evaluate("track.dispatchEvent(new Event('ended'))")
    expect(page.locator("#screenStatus.interrupted")).to_contain_text(
        "Dictation stopped"
    )
    expect(page.locator("#screenReturn")).to_be_enabled()
    page.wait_for_timeout(350)
    assert page.evaluate("track.readyState==='ended' && notes.length===2")

    dictate()
    page.tap("#screenExit")
    expect(page.locator("#screenWindow")).to_be_hidden()
    page.wait_for_timeout(350)
    assert page.evaluate("track.readyState==='ended' && notes.length===2")

    page.tap("#screenShortcut")
    dictate()
    page.evaluate("background(true)")
    expect(page.locator("#screenWindow")).to_be_hidden()
    page.wait_for_timeout(400)
    with page.expect_response(lambda r: r.url.endswith("/hello")) as hello:
        page.evaluate("background(false)")
    assert hello.value.ok
    expect(page.locator("#notice")).to_have_text("Dictation stopped")
    assert page.evaluate("track.readyState==='ended'")
    print(
        engine,
        "inline voice, retry, stop, interruption, close and background release passed",
    )
    assert not errors, errors
    lines = log.read_text().splitlines()
    assert lines.count("Pressed") == lines.count("Released"), lines
    skydive(page, folder, engine, log)
    assert not errors, errors
    page.close()


def skydive(page, folder, engine, log):
    def wait_for_screen(condition):
        # Evaluate through Playwright rather than injecting eval into the CSP.
        for _ in range(65):
            if page.evaluate(condition):
                return
            page.wait_for_timeout(60)
        assert page.evaluate(condition), condition

    previous = log.read_text().count("Pressed")
    (folder / "restartDriver").touch()
    (folder / "skydive").touch()
    page.set_viewport_size({"width": 393, "height": 793})
    home = page.locator("#skydiveMic")
    expect(home).to_be_visible()
    expect(home).to_have_text("Skydive mic")
    expect(page.locator("#padMic")).to_be_hidden()
    page.evaluate("window.testPhoneAudio=true; notes.length = buzz.length = 0")
    home.tap()
    expect(page.locator("#skydiveHelp")).to_contain_text("Skydive mic is installed. Restart your Mac")
    expect(page.locator("#startSkydive")).to_be_hidden()
    (folder / "restartDriver").unlink()
    expect(page.locator("#skydiveHelp")).to_contain_text("Saved Devices")
    assert page.evaluate("track.readyState === 'ended'")
    (folder / "enableSky").touch()
    expect(page.locator("#startSkydive")).to_be_visible()
    page.tap("#close")
    page.screenshot(path=folder / "skydive.png", animations="disabled")
    (folder / "muted").touch()
    home.tap()
    expect(page.locator("#notice")).to_contain_text("Turn on Voice in its composer")
    (folder / "muted").unlink()
    (folder / "busyMic").touch()
    home.tap()
    expect(page.locator("#notice")).to_contain_text("Another app")
    (folder / "busyMic").unlink()
    expect(home).to_have_attribute("aria-pressed", "false")

    def listen():
        home.tap()
        expect(page.locator("#skydiveMic.listening")).to_have_count(1)
        expect(home).to_have_text("Stop mic")
        assert page.evaluate("track.readyState === 'live'")

    listen()
    page.wait_for_timeout(450)
    assert "Received phone samples" in log.read_text()
    if os.environ.get("SKYDIVE_LONG") and engine == "webkit":
        page.wait_for_timeout(123000)
        expect(page.locator("#skydiveMic.listening")).to_have_count(1)
        print("Skydive stayed live across the Flow time limit")
    page.screenshot(path=folder / "skydive-live.png", animations="disabled")
    page.tap("#screenShortcut")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    expect(page.locator("#screenMic")).to_have_attribute("inert", "")
    page.evaluate("window.voiceBeforeRotation = socket")
    page.tap("#screenMore")
    page.tap("#screenRotate")
    expect(page.locator("#screenWindow")).to_have_class("screenRotated")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    page.tap("#screenMore")
    page.tap("#screenRotate")
    expect(page.locator("#screenWindow")).not_to_have_class("screenRotated")
    assert page.evaluate("socket === voiceBeforeRotation && track.readyState === 'live'")
    page.tap("#screenSkydive")
    expect(home).to_have_attribute("aria-pressed", "false")
    assert page.evaluate("track.readyState === 'ended' && !notes.length")
    assert "Input: Laptop" in log.read_text()
    # Exceed the old 360 ms reply window while displaying the Mac.
    page.evaluate("window.replyDelay = 480; window.voiceWrites = 0")
    page.tap("#screenSkydive")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    page.evaluate("""() => {
      window.voiceWrites = window.produced = 0;
      worklet.port.addEventListener('message', () => window.produced++);
    }""")
    page.wait_for_timeout(1250)
    made, sent = page.evaluate("[produced, voiceWrites]")
    assert made >= 80 and abs(4 * sent - made) <= 3, (made, sent)
    expect(page.locator("#screenWindow")).to_be_visible()
    wait_for_screen("screenImage.width === 480")
    # A failure on either socket must leave the mic and display open.
    page.evaluate("""() => {
      window.liveVoice = socket;
      window.oldPointer = pointer;
      window.oldScreen = screenSocket;
      oldPointer.close();
      oldScreen.close();
    }""")
    expect(page.locator("#screenWindow")).to_be_visible()
    assert page.evaluate("screenImage.width === 480")
    wait_for_screen("""pointer !== oldPointer && pointer.readyState === WebSocket.OPEN &&
      screenSocket !== oldScreen && screenSocket.readyState === WebSocket.OPEN""")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    assert page.evaluate("socket === liveVoice && track.readyState === 'live'")
    expect(page.locator("#screenReturn")).to_be_enabled()
    print(engine, f"Skydive batched {made} frames with 480 ms delayed replies. Screen and pointer recovered independently.")
    # A late read-only screen pull can get a fresh image on the same socket.
    page.evaluate("window.stableScreen = screenSocket; window.delayScreen = 900")
    page.wait_for_timeout(1350)
    assert page.evaluate("screenSocket === stableScreen && screenSocket.readyState === WebSocket.OPEN")
    # A dropped voice socket can recover without reopening the screen or mic.
    page.evaluate("""() => {
      window.replyDelay = 0;
      window.trackBeforeDrop = track;
      window.voiceBeforeDrop = socket;
      socket.close();
    }""")
    expect(page.locator("#screenStatus")).to_contain_text("Reconnecting Skydive")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    assert page.evaluate("socket !== voiceBeforeDrop && track === trackBeforeDrop && screenSocket === stableScreen")
    page.evaluate("window.stableVoice = socket; window.holdVoice = 540")
    expect(page.locator("#screenStatus")).to_contain_text("audio interrupted briefly")
    assert page.evaluate("socket === stableVoice && track === trackBeforeDrop && screenSocket === stableScreen")
    (folder / "menuBusy").touch()
    page.wait_for_timeout(750)
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    assert page.evaluate("socket === stableVoice && track === trackBeforeDrop")
    (folder / "menuBusy").unlink()
    # Replies can take longer than the bounded outbound queue can hold.
    # While acknowledgments still arrive, keep the same recovered socket.
    page.evaluate("window.replyDelay = 720; socket.close()")
    expect(page.locator("#screenStatus")).to_contain_text("Reconnecting Skydive")
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    page.evaluate("window.stableVoice = socket; window.replyDelay = 0")
    page.wait_for_timeout(1500)
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    assert page.evaluate("socket === stableVoice && track === trackBeforeDrop")
    (folder / "disconnected").touch()
    page.wait_for_timeout(240)
    (folder / "disconnected").unlink()
    expect(page.locator("#screenSkydive.listening")).to_be_visible()
    assert page.evaluate("track === trackBeforeDrop && socket.readyState === WebSocket.OPEN")
    (folder / "disconnected").touch()
    expect(page.locator("#screenStatus")).to_contain_text("Skydive mic stopped")
    expect(page.locator("#screenWindow")).to_be_visible()
    wait_for_screen("screenImage.width === 960")
    (folder / "disconnected").unlink()
    page.tap("#screenExit")
    listen()
    restored = log.read_text().count("Input: Laptop")
    (folder / "userChanged").touch()
    expect(home).to_have_attribute("aria-pressed", "false")
    assert log.read_text().count("Input: Laptop") == restored
    (folder / "userChanged").unlink()
    listen()
    page.evaluate("background(true)")
    assert page.evaluate("track.readyState === 'ended'")
    page.evaluate("background(false)")
    expect(page.locator("#remote")).to_be_visible()
    expect(home).to_have_attribute("aria-pressed", "false")
    listen()
    (folder / "disableSky").touch()
    expect(home).to_have_attribute("aria-pressed", "false")
    assert page.evaluate("track.readyState === 'ended'")
    assert "Field requested" not in log.read_text()
    assert log.read_text().count("Pressed") == previous
    print(engine, "Skydive PCM, no Fn or field, consent, other reader, restore, screen, manual input, background and revoke passed")


with sync_playwright() as pw:
    for engine in ("webkit", "chromium"):
        folder = root / engine
        folder.mkdir()
        (folder / "Site").symlink_to(root / "Site")
        with (folder / "voice.log").open("w") as out:
            host = subprocess.Popen([root / "Voice", folder], stdout=out, stderr=out)
            try:
                for _ in range(120):
                    if (folder / "test.json").exists() or host.poll() is not None:
                        break
                    time.sleep(0.1)
                cfg = json.loads((folder / "test.json").read_text())
                local = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
                opts = (
                    {"executable_path": local}
                    if engine == "chromium" and Path(local).exists()
                    else {}
                )
                browser = getattr(pw, engine).launch(**opts)
                try:
                    check(browser, engine, folder, cfg)
                finally:
                    browser.close()
            finally:
                (folder / "done").touch()
                host.wait(timeout=5)
print("PASS · interrupted voice and explicit stops")
