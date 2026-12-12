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
        device_scale_factor=2,
    )
    page.set_default_timeout(3900)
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
            """[...document.querySelectorAll('#remote button,#remote input')].filter(e=>e.getClientRects().length&&(e.offsetWidth<44 || e.offsetHeight<44)).map(e=>e.getAttribute('aria-label')||e.textContent)"""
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
    page.locator("#pad").tap()
    page.mouse.move(72, 154)
    page.mouse.down()
    for step in range(1, 81):
        page.mouse.move(72 + step * 3, 154 + step)
        page.wait_for_timeout(12)
    page.mouse.up()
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
    visible("#sheetBody input")
    page.locator("#sheetBody input").press("ArrowRight")
    click("#close")
    page.reload()
    visible("#remote")
    click('[data-show="tune"]')
    expect(page.locator("#sheetBody input")).to_have_value("1.05")
    click("#close")
    click("#switch")
    visible(".wheel")
    hidden("#pad")
    capture("arrows")
    initial_mute = page.locator("#mute").get_attribute("aria-label")
    initial_volume = int(page.locator("#volume").input_value())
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
    ]:
        click('[data-op="' + op + '"]')
    expect(page.locator("#mute")).to_have_attribute(
        "aria-label", "Unmute" if initial_mute == "Mute" else "Mute"
    )
    page.locator("#volume").press("ArrowRight")
    expect(page.locator("#level")).to_have_text(str(initial_volume + 1) + "%")
    click("#awake")
    click('[data-minutes="60"]')
    expect(page.locator("#awakeLabel")).to_have_text("60 min left")
    click('[data-show="lock"]')
    visible('[data-confirm="lock"]')
    click('[data-dismiss="yes"]')
    assert "Simulated lock" not in runtime.read_text().split("Simulated awake")[-1]
    click('[data-show="lock"]')
    click('[data-confirm="lock"]')
    expect(page.locator("#notice")).to_have_text("Lock shortcut sent")
    click("#switch")
    visible("#pad")
    click("#menu")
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
    click("#close")
    visible("#fixed")
    (config / "denied").rename(config / (engine + "-denied"))
    (config / "fixed").rename(config / (engine + "-fixed"))
    page.reload()
    visible("#remote")
    hidden("#fixed")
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
            "volume",
            "awake",
            "lock",
        ]:
            assert events.count("Simulated " + op) == 2, (op, events)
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
            "PASS · 15 buttons, pointer movement, clicks, two-finger scroll and saved device preferences."
        )
    finally:
        proc.terminate()
        proc.wait(timeout=4)
