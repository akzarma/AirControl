"""End-to-end local tests. The harness has no ability to send real Mac events."""

import json, sys, os, time, subprocess
from pathlib import Path
from playwright.sync_api import sync_playwright, expect

stage = Path(sys.argv[1]).resolve()
config = stage / "Devices"
params = config / "params.json"
runtime = stage / "log.txt"
site = "http://127.0.0.1:18427/"
errors = []


def invite():
    for i in range(80):
        if params.exists():
            return json.loads(params.read_text())
        time.sleep(0.1)
    raise RuntimeError("No test host invite. Check the test log.")


def routine(pw, engine):
    kw = {}
    if engine == "chromium" and Path("/Applications/Google Chrome.app").exists():
        kw["executable_path"] = (
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        )
    b = getattr(pw, engine).launch(**kw)
    page = b.new_page(
        viewport={"width": 393, "height": 800},
        is_mobile=True,
        has_touch=True,
        user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1",
        device_scale_factor=2,
    )
    page.set_default_timeout(3900)
    if engine == "chromium":
        page.add_init_script("""window.pulses = [];
        Object.defineProperty(navigator,"vibrate",{value: ms => {window.pulses.push(ms);return true;}});""")
    page.add_init_script("""{
      const socket=WebSocket.prototype.send
      const queue=[]
      window.acks=[]
      WebSocket.prototype.send=function(body) {
        if(!this.measured){
          this.measured=true
          this.addEventListener('message',()=>window.acks.push(performance.now()-queue.shift()))
        }
        queue.push(performance.now())
        return socket.call(this,body)
      }
    }""")
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    # Playwright's optional screenshot styles are blocked by the app CSP.
    # Leave the policy in place and check the page CSS and JS directly.
    page.add_init_script(
        "window.addEventListener('securitypolicyviolation', e => { if(e.violatedDirective.includes('script')) throw Error('Script policy') })"
    )
    page.on(
        "request",
        lambda request: (
            errors.append("unexpected external request")
            if not request.url.startswith(site)
            else None
        ),
    )

    def click(name):
        page.locator(name).first.tap()

    def visible(sel):
        expect(page.locator(sel).first).to_be_visible(timeout=5500)

    def hidden(sel):
        expect(page.locator(sel).first).to_be_hidden(timeout=5500)

    def capture(name):
        page.wait_for_timeout(440)
        page.screenshot(path=stage / (engine + "-" + name + ".png"))

    if params.exists():
        params.rename(config / (engine + "-old.json"))
    auth = invite()
    page.goto(site)
    visible("#pair")
    capture("pair")
    if engine == "webkit":
        page.fill("#code", "222222" if auth["pin"] != "222222" else "333333")
        click("#connect")
        expect(page.locator("#pairNote")).to_contain_text("Check the code")
        page.fill("#code", auth["pin"])
        click("#connect")
    else:
        page.goto(site + auth["fragment"])
    visible("#remote")
    visible("#pad")
    hidden(".wheel")
    assert "#" not in page.url
    capture("remote")
    page.reload()
    visible("#remote")
    for w, h in [
        (320, 568),
        (375, 630),
        (393, 795),
        (430, 932),
        (844, 390),
        (768, 1024),
    ]:
        page.set_viewport_size({"width": w, "height": h})
        page.wait_for_timeout(100)
        assert page.evaluate(
            "document.documentElement.scrollWidth <= window.innerWidth"
        ), (w, h, "overflow")
        tiny = page.evaluate(
            """[...document.querySelectorAll('#remote button,#remote input')].filter(e=>e.getClientRects().length&&(e.getBoundingClientRect().width<44 || e.getBoundingClientRect().height<44)).map(e=>e.getAttribute('aria-label')||e.textContent)"""
        )
        assert not tiny, (w, h, tiny)
        print(
            engine,
            "layout",
            w,
            h,
            "document height",
            page.evaluate("document.documentElement.scrollHeight"),
        )
        if w in [375, 844]:
            capture(str(w))
    page.set_viewport_size({"width": 393, "height": 800})
    for _ in range(40):
        if page.evaluate("window.acks.length"):
            break
        page.wait_for_timeout(100)
    assert page.evaluate("window.acks.length") > 0
    press = page.locator("#padPress")
    native_tick = press.is_visible()
    page.locator("#pad").tap()
    if native_tick:
        expect(press).to_be_checked()
        print("Native click control received a direct tap")
    page.mouse.move(72, 154)
    page.mouse.down()
    for step in range(1, 81):
        page.mouse.move(72 + step * 3, 154 + step)
        page.wait_for_timeout(12)
    page.mouse.up()
    if native_tick:
        expect(press).to_be_checked()
    page.wait_for_timeout(100)
    ack = sorted(page.evaluate("window.acks.slice(2)"))
    print(
        engine,
        "local pointer acknowledgements",
        len(ack),
        "p50 %.2f ms, p95 %.2f ms" % (ack[len(ack) // 2], ack[int(0.95 * len(ack))]),
    )
    assert len(ack) >= 24
    page.evaluate("""() => {
      let p=document.querySelector('#pad')
      p.setPointerCapture=()=>{}
      function event(id,type,y) {
        p.dispatchEvent(new PointerEvent("pointer"+type,{pointerId:id,pointerType:"touch",clientX:90+id*18,clientY:y,bubbles:true}))
      }
      for(let move of [false,true]){
        for(let id of [1,2]) event(id,"down",165)
        if(move) for(let id of [1,2]) event(id,"move",205)
        for(let id of [1,2]) event(id,"up",move?205:165)
      }
    }""")
    page.wait_for_timeout(100)
    click('[data-show="tune"]')
    visible("#sheetBody input[type=range]")
    page.locator("#sheetBody input[type=range]").press("ArrowRight")
    expect(page.locator("#haptics")).to_be_checked()
    capture("tune")
    click("#haptics")
    expect(page.locator("#haptics")).not_to_be_checked()
    click("#close")
    page.reload()
    visible("#remote")
    click('[data-show="tune"]')
    expect(page.locator("#sheetBody input[type=range]")).to_have_value("1.05")
    expect(page.locator("#haptics")).not_to_be_checked()
    click("#haptics")
    expect(page.locator("#haptics")).to_be_checked()
    click("#close")
    click("#switch")
    visible(".wheel")
    hidden("#pad")
    capture("arrows")
    hidden("#volume")
    hidden("#brightness")
    hidden("#seek")
    hidden("#sheet")
    assert (
        page.evaluate("JSON.parse(localStorage.getItem('aircontrol.install.v1')).uses")
        == 2
    )
    click("#sound")
    initial_mute = page.locator("#mute").get_attribute("aria-label")
    initial_volume = int(page.locator("#volume").input_value())
    capture("volume")
    click("#mute")
    expect(page.locator("#mute")).to_have_attribute(
        "aria-label", "Unmute" if initial_mute == "Mute" else "Mute"
    )
    page.locator("#volume").press("ArrowRight")
    expect(page.locator("#level")).to_have_text(str(initial_volume + 1) + "%")
    if engine == "chromium":
        # Coalesced input from one fast continuous drag should produce a single pulse.
        page.wait_for_timeout(200)
        page.evaluate("""() => {
          window.pulses = [];
          const slider = document.querySelector("#volume");
          slider.dispatchEvent(new PointerEvent("pointerdown",{bubbles:true}));
          for (let n=50;n<=100;n++) {
            slider.value=String(n);
            slider.dispatchEvent(new Event("input",{bubbles:true}));
          }
          slider.dispatchEvent(new PointerEvent("pointerup",{bubbles:true}));
        }""")
        expect(page.locator("#level")).to_have_text("100%")
        page.wait_for_timeout(160)
        pulses = page.evaluate("window.pulses")
        assert len(pulses) == 1 and 3 <= pulses[0] <= 7, pulses
        click("#louder")
        page.wait_for_timeout(140)
        assert page.evaluate("window.pulses.at(-1)") == 7
        assert (
            page.evaluate(
                "JSON.parse(localStorage.getItem('aircontrol.install.v1')).uses"
            )
            == 6
        )
    click("#close")
    hidden("#volume")
    for op in [
        "play",
        "previous",
        "next",
        "left",
        "right",
        "up",
        "down",
        "select",
        "back",
        "full",
    ]:
        click('[data-op="' + op + '"]')
    hidden("#sheet")
    visible("#noInstall")
    expect(page.locator("#sheetTitle")).to_have_text("Use it like an app")
    capture("install")
    page.wait_for_timeout(4500)
    capture("share")
    page.wait_for_timeout(3000)
    capture("add")
    click("#noInstall")
    hidden("#sheet")
    assert page.evaluate(
        "JSON.parse(localStorage.getItem('aircontrol.install.v1')).never"
    )
    click("#awake")
    visible("#brightness")
    expect(page.locator("#brightnessNote")).to_have_text("Built-in display")
    capture("display")
    page.locator("#brightness").press("ArrowRight")
    expect(page.locator("#brightnessValue")).to_have_text("62%")
    page.wait_for_timeout(150)
    click("#close")
    page.reload()
    visible("#remote")
    click("#awake")
    expect(page.locator("#brightness")).to_have_value("62")
    click("#brighter")
    expect(page.locator("#brightnessValue")).to_have_text("67%")
    click("#close")
    click("#timer")
    click('[data-minutes="60"]')
    expect(page.locator("#awakeLabel")).to_have_text("60 min left")
    click('[data-show="lock"]')
    visible('[data-confirm="lock"]')
    assert (
        page.evaluate("getComputedStyle(document.getElementById('close')).outlineStyle")
        == "none"
    )
    click('[data-dismiss="yes"]')
    assert "Simulated lock" not in runtime.read_text().split("Simulated awake")[-1]
    click('[data-show="lock"]')
    click('[data-confirm="lock"]')
    expect(page.locator("#notice")).to_have_text("Lock shortcut sent")
    visible("#pad")
    assert page.evaluate(
        """!document.dispatchEvent(new Event("gesturestart",{cancelable:true}))"""
    )
    assert (
        page.evaluate("getComputedStyle(document.getElementById('pad')).touchAction")
        == "none"
    )
    hidden("#draft")
    count = runtime.read_text().count("Simulated type")
    click("#keyboard")
    visible("#draft")
    expect(page.locator(".keyTarget")).to_contain_text("Safari")
    expect(page.locator("#sendText")).to_be_disabled()
    page.locator("#draft").fill("Movie night 🎬\nनमस्ते")
    capture("keyboard")
    assert runtime.read_text().count("Simulated type") == count
    click("#sendText")
    expect(page.locator(".keyStatus")).to_have_text("Text sent")
    expect(page.locator("#draft")).to_have_value("")
    page.locator("#draft").fill("🪴" * 1050)
    expect(page.locator("#sendText")).to_be_disabled()
    page.locator("#draft").fill("🪴" * 900)
    click("#sendText")
    expect(page.locator("#draft")).to_have_value("")
    page.locator("#draft").fill("Keep this draft")
    click('[data-special="return"]')
    expect(page.locator(".keyStatus")).to_have_text("Return sent")
    expect(page.locator("#draft")).to_have_value("Keep this draft")
    click("#close")
    hidden("#draft")
    assert runtime.read_text().count("Simulated type") == count + 3
    print("Zoom blocked, Unicode drafts, explicit Send and special keys passed")
    playing = config / "playing"
    playing.touch()
    visible("#seek")
    expect(page.locator("#seek")).to_have_attribute("max", "5437")
    capture("playing")
    page.locator("#seek").press("ArrowRight")
    page.wait_for_timeout(120)
    assert "Simulated seek" in runtime.read_text()
    playing.rename(config / (engine + "-paused"))
    hidden("#seek")
    print("Seek only during active playback passed")
    click("#menu")
    assert (
        page.evaluate("getComputedStyle(document.getElementById('close')).outlineStyle")
        == "none"
    )
    expect(page.locator("a")).to_have_count(2)
    expect(page.locator("a").first).to_have_attribute(
        "href", "https://github.com/akzarma/AirControl"
    )
    capture("more")
    click('[data-op="space"]')
    visible("#notice")
    print("Control dispatch and two-step lock passed")
    # A mobile device may use separate storage for Home Screen and Safari.
    other = b.new_page()
    other.goto(site + auth["fragment"])
    expect(other.locator("#pairNote")).to_contain_text("new code")
    other.close()
    flag = config / "mouse-off"
    flag.touch()
    page.wait_for_timeout(300)
    page.reload()
    visible("#pad")
    expect(page.locator("#hint")).to_have_text("Tap to set up")
    click("#pad")
    visible("#sheet")
    expect(page.locator("#sheetBody")).to_contain_text("Test Phone")
    click("#close")
    flag.rename(config / (engine + "-oldflag"))
    page.wait_for_timeout(300)
    page.reload()
    expect(page.locator("#hint")).to_have_text("Tap to click")
    print("Saved device name, pointer permission and persistence passed")
    # Disable Mac permission and switch to an HDMI-like output.
    (config / "denied").touch()
    (config / "fixed").touch()
    page.reload()
    visible("#sheet")
    expect(page.locator("#sheetTitle")).to_have_text("Allow controls")
    expect(page.locator("#sheetBody")).to_contain_text("Device Control and Data Access")
    click("#close")
    page.reload()
    visible("#remote")
    hidden("#sheet")
    click("#pad")
    visible("#sheet")
    click("#close")
    click("#sound")
    visible("#fixed")
    hidden("#volume")
    click("#close")
    click("#awake")
    hidden("#brightness")
    expect(page.locator("#brightnessNote")).to_contain_text("TV or monitor")
    click("#close")
    click("#pad")
    visible("#sheet")
    (config / "denied").rename(config / (engine + "-denied"))
    (config / "fixed").rename(config / (engine + "-fixed"))
    # A granted permission is picked up by the existing page without reloading.
    hidden("#sheet")
    hidden("#fixed")
    expect(page.locator("#hint")).to_have_text("Tap to click")
    print("Permission prompt, relaunch, manual help and live grant passed")
    count = runtime.read_text().count("Simulated play")
    page.context.set_offline(True)
    click('[data-op="play"]')
    visible("#offline")
    visible("#clearSaved")
    expect(page.locator("#unavailable")).to_contain_text("Living Room Mac")
    page.context.set_offline(False)
    visible("#remote")
    assert count == runtime.read_text().count("Simulated play")
    click("#device")
    click('[data-show="forget"]')
    click('[data-op="forget"]')
    visible("#pair")
    page.reload()
    visible("#pair")
    b.close()
    print(
        engine,
        "passed pair, resume, QR expiration, permissions, HDMI, offline, reconnect and removal",
    )


with open(runtime, "w") as log:
    proc = subprocess.Popen(
        [stage / "Simulator", config, stage / "Site"], stdout=log, stderr=log
    )
    try:
        invite()
        with sync_playwright() as pw:
            routine(pw, "webkit")
            proc.terminate()
            proc.wait(timeout=4)
            params.rename(config / "first-host.json")
            proc = subprocess.Popen(
                [stage / "Simulator", config, stage / "Site"], stdout=log, stderr=log
            )
            invite()
            routine(pw, "chromium")
        assert errors == [], errors
        events = runtime.read_text().splitlines()
        for op in [
            "play",
            "previous",
            "next",
            "left",
            "right",
            "up",
            "down",
            "select",
            "back",
            "full",
            "mute",
            "space",
            "seek",
            "awake",
            "lock",
        ]:
            assert events.count("Simulated " + op) == 2, (op, events)
        assert events.count("Simulated volume") == 4
        assert events.count("Simulated brightness") == 4
        for op in ["click", "secondary"]:
            assert events.count("Simulated " + op) == 2, (
                op,
                events.count("Simulated " + op),
            )
        # Each two-finger gesture scrolls 40 points. Touch samples may be coalesced.
        for log_part in runtime.read_text().split("Ready")[1:]:
            assert (
                sum(
                    int(line.split()[1])
                    for line in log_part.splitlines()
                    if line.startswith("ScrollDelta ")
                )
                == 108
            )
        assert events.count("Simulated move") >= 48
        print(
            "PASS · Buttons, brightness, click feedback, two-finger scroll and saved preferences."
        )
    finally:
        proc.terminate()
        proc.wait(timeout=4)
