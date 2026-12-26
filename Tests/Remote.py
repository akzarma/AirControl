"""End-to-end local tests. The harness has no ability to send real Mac events."""

import json, sys, os, socket, time, subprocess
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
    # A cold load can paint the logo before either external bundle arrives.
    cold = b.new_page(
        viewport={"width": 393, "height": 852}, is_mobile=True, has_touch=True
    )
    cold.route("**/app.js?*", lambda route: route.abort())
    cold.route("**/style.css?*", lambda route: route.abort())
    root = cold.goto(site + "?home=1")
    assert "no-cache" in root.headers["cache-control"]
    etag = root.headers["etag"]
    build = cold.locator('meta[name="aircontrol-revision"]').get_attribute("content")
    assert etag == '"' + build + '"'
    assert cold.request.get(site, headers={"If-None-Match": etag}).status == 304
    for path in (
        "style.css",
        "app.js",
        "mic-worklet.js",
        "launch-1179x2556.png",
        "app.webmanifest",
    ):
        res = cold.request.get(site + path + "?v=" + build)
        assert res.ok and "immutable" in res.headers["cache-control"] and res.body()
        assert (
            "immutable"
            not in cold.request.get(site + path + "?v=old").headers["cache-control"]
        )
    hello = cold.request.get(site + "hello")
    assert hello.json()["ui"] == build and hello.headers["cache-control"] == "no-store"
    assert cold.request.get(site + "voice").status == 404
    assert cold.request.get(site + "aircontrol.cer").status == 404
    # Read the whole launch bundle to EOF with a constrained receive buffer.
    # A 200 header alone does not mean Safari received the script.
    with socket.socket() as peer:
        peer.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 16384)
        peer.settimeout(6)
        peer.connect(("127.0.0.1", 18427))
        peer.sendall(b"GET /app.js HTTP/1.1\r\nHost: 127.0.0.1:18427\r\nConnection: close\r\n\r\n")
        with peer.makefile("rb") as response:
            headers, body = response.read().split(b"\r\n\r\n", 1)
        assert headers.startswith(b"HTTP/1.1 200 ")
        assert body == (stage / "Site" / "app.js").read_bytes()
    expect(cold.locator("#loading svg")).to_be_visible()
    expect(cold.locator("#loading")).to_have_css("background-color", "rgb(0, 0, 0)")
    expect(cold.locator("#loading circle")).to_have_css("stroke", "rgb(255, 255, 255)")
    cold.screenshot(path=stage / (engine + "-launch.png"))
    cold.close()
    print(engine, "cold launch, immutable assets and revalidation passed")
    # Match the reported 393 x 852 Home Screen with a 793-point layout
    # viewport that still includes the 59-point status inset.
    inset = b.new_page(
        viewport={"width": 393, "height": 793},
        screen={"width": 393, "height": 852},
        is_mobile=True,
        has_touch=True,
    )
    inset.add_init_script("Object.defineProperty(navigator,'standalone',{value:true})")
    inset.goto(site + "?home=1")
    expect(inset.locator("#pair")).to_be_visible()
    inset.evaluate("""() => {
        document.getElementById("statusSurface").style.height="59px"
        window.dispatchEvent(new Event("resize"))
    }""")
    # The web view ends at y=793. Stretching the grid to 852 clips
    # the labels even if the surrounding background happens to match.
    expect(inset.locator("main")).to_have_css("height", "793px")
    inset.evaluate("""() => {
      document.querySelector("#pair").hidden=true
      document.querySelector("#remote").hidden=false
      document.documentElement.style.setProperty("--top","69px")
    }""")
    expect(inset.locator("#remote")).to_have_css("padding-bottom", "12px")
    assert inset.evaluate("""[...document.querySelectorAll(".dock button,.dock span")].every(b=>{
        const r=b.getBoundingClientRect()
        return r.height>0 && r.bottom<=innerHeight-11
    })""")
    inset.screenshot(path=stage / (engine + "-home-dock.png"))
    assert inset.evaluate(
        """['html','body','main','#statusSurface'].every(q=>getComputedStyle(document.querySelector(q)).backgroundColor==='rgb(28, 29, 32)')"""
    )
    inset.evaluate("""() => {
        document.getElementById("statusSurface").style.height="12px"
        window.dispatchEvent(new Event("resize"))
    }""")
    expect(inset.locator("main")).to_have_css("height", "793px")
    expect(inset.locator("#remote")).to_have_css("padding-bottom", "16px")
    inset.close()
    print("Standalone 59-point inset and separately reserved status bar passed")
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
    expect(page.locator("#pair input")).to_have_count(0)
    expect(page.locator("#macList a")).to_have_attribute("href", "http://studio.local:8427/")
    expect(page.locator("#connect")).to_contain_text("Living Room Mac")
    if engine == "webkit":
        click("#connect")
        visible("#cancelJoin")
        capture("approval")
        (config / "decline").touch()
        expect(page.locator("#pairNote")).to_contain_text("Request closed")
        click("#connect")
        visible("#cancelJoin")
        (config / "allow").touch()
    else:
        page.goto(site + auth["fragment"])
    visible("#remote")
    visible("#pad")
    hidden(".wheel")
    assert "#" not in page.url
    hidden(".transport")
    hidden('[data-op="play"]')
    hidden("#seek")
    capture("remote")
    expect(page.locator("#serviceLabel")).to_contain_text("Air Control ")
    click("#device")
    expect(page.locator("#deviceList")).to_contain_text("Studio Mac")
    expect(page.locator("#deviceList")).to_contain_text("Air Control 7BA532")
    capture("picker")
    click("#close")
    # Advance the phone clock by four hours without advancing the Mac.
    # The command has to resync, with no loss of device identity.
    page.evaluate("""() => {
        const clock=performance.now.bind(performance);
        Object.defineProperty(performance,'now',{value:()=>clock()+14400000, configurable:true});
    }""")
    page.evaluate("window.dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true}))")
    page.wait_for_timeout(550)
    visible("#remote")
    stale = config / "stale"
    stale.touch()
    page.reload()
    visible("#remote")
    assert not stale.exists()
    print(engine, "nearby list, four-hour clock jump and stale approval reply recovered")
    pos = page.locator("#timer").bounding_box()
    page.evaluate("window.scrollTo(0, 400)")
    page.wait_for_timeout(180)
    assert page.evaluate("window.scrollY") == 0
    assert page.locator("#timer").bounding_box() == pos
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
    expect(page.locator('#remote [data-show="tune"]')).to_have_count(0)
    click("#menu")
    click('#sheet [data-show="tune"]')
    visible("#sheetBody input[type=range]")
    page.locator("#sheetBody input[type=range]").press("ArrowRight")
    expect(page.locator("#haptics")).to_be_checked()
    capture("tune")
    click("#haptics")
    expect(page.locator("#haptics")).not_to_be_checked()
    click("#close")
    page.reload()
    visible("#remote")
    click("#menu")
    click('#sheet [data-show="tune"]')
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
    playing = config / "playing"
    playing.touch()
    visible(".transport")
    expect(page.locator('[data-op="play"]')).to_have_attribute("aria-label", "Pause")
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
        if op == "back":
            expect(page.locator('#remote header [data-op="back"]')).to_have_count(0)
            click("#menu")
            expect(page.locator('#sheet [data-op="back"]')).to_have_text("Send Escape")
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
    playing.unlink()
    hidden(".transport")
    hidden('[data-op="play"]')
    assert page.evaluate(
        "JSON.parse(localStorage.getItem('aircontrol.install.v1')).never"
    )
    hidden("#padMic")
    click("#mic")
    expect(page.locator("#talk")).to_be_disabled()
    expect(page.locator("#voiceState")).to_have_text("Set up Voice on your Mac")
    before = runtime.read_text().count("Special clearAll")
    click("[data-edit=clearAll]")
    expect(page.locator("[data-edit=clearAll]")).to_have_text("Tap to Clear")
    assert runtime.read_text().count("Special clearAll") == before
    (config / "inactive").touch()
    click("[data-edit=clearAll]")
    expect(page.locator("#voiceState")).to_have_text("Choose a text field")
    assert runtime.read_text().count("Special clearAll") == before
    (config / "inactive").rename(config / (engine + "-changed"))
    click("[data-edit=clearAll]")
    expect(page.locator("[data-edit=clearAll]")).to_have_text("Tap to Clear")
    click("[data-edit=clearAll]")
    expect(page.locator("#voiceState")).to_have_text("Field cleared")
    assert runtime.read_text().count("Special clearAll") == before + 1
    for shortcut, label in [
        ("selectAll", "Select All sent"),
        ("pasteLast", "Paste requested"),
        ("return", "Return sent"),
    ]:
        click("[data-edit=" + shortcut + "]")
        expect(page.locator("#voiceState")).to_have_text(label)
        assert "Special " + shortcut in runtime.read_text()
    print("Voice actions passed including changed focus and two-step Clear All")
    click("#close")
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
    expect(page.locator("#lightLevel")).to_have_text("67%")
    page.locator("#brightness").press("Home")
    expect(page.locator("#lightLevel")).to_have_text("0%")
    expect(page.locator("#brightnessValue")).to_have_text("0%")
    click("#brighter")
    expect(page.locator("#lightLevel")).to_have_text("5%")
    click("#dimmer")
    expect(page.locator("#lightLevel")).to_have_text("0%")
    page.reload()
    visible("#remote")
    expect(page.locator("#lightLevel")).to_have_text("0%")
    click("#awake")
    page.locator("#brightness").fill("67")
    expect(page.locator("#lightLevel")).to_have_text("67%")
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
    hidden("#lockPanel")
    (config / "locked").touch()
    visible("#lockPanel")
    hidden("#keyboard")
    hidden("#screenShortcut")
    hidden("#pad")
    hidden('[data-show="lock"]')
    expect(page.locator("#lockPanel input, #lockPanel textarea")).to_have_count(0)
    expect(page.locator("#lockPanel a")).to_have_count(0)
    capture("locked")
    for w, h in [(844, 390), (320, 568), (393, 800)]:
        page.set_viewport_size({"width": w, "height": h})
        expect(page.locator("#lockPanel")).to_be_in_viewport(ratio=1)
    page.reload()
    visible("#lockPanel")
    hidden("#pad")
    (config / "locked").unlink()
    page.evaluate('dispatchEvent(new Event("focus"))')
    visible("#pad")
    hidden("#lockPanel")
    expect(page.locator("#notice")).to_have_text("Mac unlocked")
    print("Lock, locked relaunch and confirmed return passed")
    assert page.evaluate(
        """!document.dispatchEvent(new Event("gesturestart",{cancelable:true}))"""
    )
    assert (
        page.evaluate("getComputedStyle(document.getElementById('pad')).touchAction")
        == "none"
    )
    hidden("#draft")
    count = runtime.read_text().count("Simulated type")
    (config / "inactive").touch()
    click("#keyboard")
    visible("#draft")
    expect(page.locator(".keyTarget")).to_contain_text("Pages")
    expect(page.locator("#sendText")).to_be_disabled()
    page.locator("#draft").fill("Retained")
    (config / "inactive").rename(config / (engine + "-previous"))
    expect(page.locator("#sendText")).to_be_enabled()
    expect(page.locator("#draft")).to_have_value("Retained")
    page.locator("#draft").fill("")
    hidden("[data-special=copy]")
    expect(page.locator(".keyTarget")).to_contain_text("Safari")
    expect(page.locator("#sendText")).to_be_disabled()
    page.locator("#draft").fill("Movie night 🎬\nनमस्ते")
    capture("keyboard")
    assert runtime.read_text().count("Simulated type") == count
    click("#sendText")
    expect(page.locator(".keyStatus")).to_have_text("Text inserted")
    expect(page.locator("#draft")).to_have_value("")
    page.locator("#draft").fill("Ignored by editor")
    click("#sendText")
    expect(page.locator("#sendText")).to_be_disabled()
    expect(page.locator(".keyStatus")).to_contain_text("Couldn’t confirm the edit")
    expect(page.locator("#draft")).to_have_value("Ignored by editor")
    expect(page.locator("#sendText")).to_be_enabled()
    page.locator("#draft").fill("🪴" * 1050)
    expect(page.locator("#sendText")).to_be_disabled()
    page.locator("#draft").fill("🪴" * 900)
    click("#sendText")
    expect(page.locator("#draft")).to_have_value("")
    page.locator("#draft").fill("Keep this draft")
    click(".specialHeading")
    visible("[data-special=copy]")
    capture("keys")
    for name in ["copy", "paste", "cut", "selectAll", "undo", "redo"]:
        click("[data-special=" + name + "]")
        expect(page.locator(".keyStatus")).to_contain_text("sent")
        expect(page.locator("#draft")).to_have_value("Keep this draft")
    click('[data-special="return"]')
    expect(page.locator(".keyStatus")).to_have_text("Return sent")
    expect(page.locator("#draft")).to_have_value("Keep this draft")
    click("#close")
    hidden("#draft")
    assert runtime.read_text().count("Simulated type") == count + 10
    print("Zoom blocked, Unicode drafts, explicit Send and special keys passed")
    idle_pad = page.locator("#pad").bounding_box()
    dock = page.locator("#timer").bounding_box()
    playing.touch()
    visible("#seek")
    visible(".transport")
    assert page.locator("#pad").bounding_box()["height"] < idle_pad["height"] - 60
    assert page.locator("#timer").bounding_box() == dock
    expect(page.locator("#seek")).to_have_attribute("max", "5437")
    capture("playing")
    seeker = page.locator("#seek")
    seeks = runtime.read_text().count("Simulated seek")
    rect = seeker.bounding_box()
    y = rect["y"] + rect["height"] / 2
    x = rect["x"]
    w = rect["width"]
    page.touchscreen.tap(x + w * 0.35, y)
    page.wait_for_timeout(240)
    assert runtime.read_text().count("Simulated seek") == seeks + 1
    page.mouse.move(x + w * 0.1, y)
    page.mouse.down()
    page.mouse.move(x + w * 0.7, y, steps=6)
    page.wait_for_timeout(1350)  # a state poll cannot reset the preview
    assert abs(int(seeker.input_value()) - 5437 * 0.7) < 20
    assert runtime.read_text().count("Simulated seek") == seeks + 1
    page.mouse.up()
    page.wait_for_timeout(240)
    assert runtime.read_text().count("Simulated seek") == seeks + 2
    seeker.press("ArrowRight")
    page.wait_for_timeout(240)
    assert runtime.read_text().count("Simulated seek") == seeks + 3
    page.mouse.down()
    playing.rename(config / "paused")
    hidden("#seek")
    page.mouse.up()
    page.wait_for_timeout(180)
    assert runtime.read_text().count("Simulated seek") == seeks + 3
    hidden(".transport")
    hidden('[data-op="previous"]')
    hidden('[data-op="next"]')
    visible('.context [data-op="play"]')
    expect(page.locator('[data-op="play"]')).to_have_attribute("aria-label", "Resume")
    assert page.locator("#timer").bounding_box() == dock
    capture("resume")
    print("Single seek on tap, drag and keyboard, cancelled on pause passed")
    (config / "paused").rename(config / "stream")
    expect(page.locator('.context [data-op="play"]')).to_have_attribute("aria-label", "Pause")
    hidden("#seek")
    hidden(".transport")
    (config / "nextTrack").touch()
    visible('[data-op="next"]')
    hidden('[data-op="previous"]')
    hidden("#seek")
    (config / "nextTrack").unlink()
    (config / "stream").rename(config / "desktop")
    hidden(".transport")
    hidden('[data-op="play"]')
    hidden('[data-op="full"]')
    hidden('[data-op="back"]')
    hidden("#switch")
    visible("#timer")
    capture("idle")
    assert page.locator("#pad").bounding_box() == idle_pad
    (config / "desktop").unlink()
    visible("#switch")
    hidden(".transport")
    print(engine, "idle, active, paused, non-seekable and partial playback controls passed")
    click("#menu")
    assert (
        page.evaluate("getComputedStyle(document.getElementById('close')).outlineStyle")
        == "none"
    )
    expect(page.locator("a:visible")).to_have_count(2)
    expect(page.locator("#sheet a")).to_have_count(2)
    expect(page.locator("#sheet a").first).to_have_attribute(
        "href", "https://github.com/akzarma/AirControl"
    )
    capture("more")
    version = page.locator('meta[name="aircontrol-version"]').get_attribute("content")
    update = page.locator("#updateVersion")
    expect(update).to_contain_text("v" + version)
    # A failed hello should fall back to the authenticated state without closing the menu.
    page.route(site + "hello", lambda route: route.abort(), times=1)
    update.tap()
    expect(update).to_contain_text("Up to date")
    update.tap()
    expect(update).to_contain_text("Up to date")
    visible("#remote")
    click('[data-op="space"]')
    visible("#notice")
    print("Control dispatch and two-step lock passed")
    # A mobile device may use separate storage for Home Screen and Safari.
    other = b.new_page()
    other.goto(site + auth["fragment"])
    expect(other.locator("#connect")).to_be_visible()
    expect(other.locator("#remote")).to_be_hidden()
    expect(other.locator("#pair input")).to_have_count(0)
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
    expect(page.locator("#sheetTitle")).to_have_text("Allow controls")
    (config / "denied").rename(config / (engine + "-denied"))
    (config / "fixed").rename(config / (engine + "-fixed"))
    # A granted permission is picked up by the existing page without reloading.
    hidden("#sheet")
    hidden("#fixed")
    expect(page.locator("#hint")).to_have_text("Tap to click")
    print("Permission prompt, relaunch, manual help and live grant passed")
    count = runtime.read_text().count("Simulated type")
    click("#keyboard")
    page.locator("#draft").fill("Keep this on reconnect")
    expect(page.locator("#sendText")).to_be_enabled()
    page.context.set_offline(True)
    visible("#offline")
    page.context.set_offline(False)
    visible("#remote")
    click("#keyboard")
    expect(page.locator("#draft")).to_have_value("Keep this on reconnect")
    expect(page.locator("#sendText")).to_be_enabled()
    assert count == runtime.read_text().count("Simulated type")
    click("#close")
    click("#keyboard")
    expect(page.locator("#draft")).to_have_value("")
    click("#close")
    print("Draft recovered after a disconnect without sending, discarded on close")
    playing.touch()
    visible(".transport")
    count = runtime.read_text().count("Simulated play")
    page.context.set_offline(True)
    click('[data-op="play"]')
    visible("#offline")
    visible("#clearSaved")
    expect(page.locator("#reason")).to_contain_text("Your pairing is saved.")
    expect(page.locator("#reason")).to_contain_text("Check both devices are on the same Wi-Fi.")
    expect(page.locator("#offline a")).to_have_count(0)
    playing.unlink()
    expect(page.locator("#unavailable")).to_contain_text("Living Room Mac")
    page.context.set_offline(False)
    visible("#remote")
    assert count == runtime.read_text().count("Simulated play")
    page.evaluate("""() => {
        localStorage.removeItem("aircontrol.install.v1")
        sessionStorage.removeItem("aircontrol.install.visit")
    }""")
    page.goto(site + "?home=1")
    visible("#remote")
    click("#menu")
    hidden('[data-show="install"]')
    click("#close")
    assert page.evaluate("localStorage.getItem('aircontrol.home.v1')") == "1"
    page.goto(site)
    visible("#remote")
    click("#menu")
    hidden('[data-show="install"]')
    click("#close")
    print("Home Screen launch and remembered installation passed")
    for selector, op in [("#sound", "volume"), ("#awake", "brightness")]:
        rect = page.locator(selector).bounding_box()
        x = rect["x"] + rect["width"] / 2
        y = rect["y"] + rect["height"] / 2
        for dx in [-30, 30]:
            before = runtime.read_text().count("Simulated " + op)
            page.mouse.move(x, y)
            page.mouse.down()
            page.mouse.move(x + dx, y, steps=2)
            page.mouse.up()
            page.wait_for_timeout(190)
            hidden("#sheet")
            assert runtime.read_text().count("Simulated " + op) == before + 1
        if op == "brightness":
            page.mouse.move(x, y)
            page.mouse.down()
            page.mouse.move(x - rect["width"], y)
            page.mouse.up()
            expect(page.locator("#lightLevel")).to_have_text("0%")
            page.wait_for_timeout(200)
            hidden("#sheet")
        click(selector)
        visible("#" + op)
        if op == "brightness":
            expect(page.locator("#brightness")).to_have_value("0")
        click("#close")
    print("Direct level drags and ordinary taps passed")
    click("#device")
    click('[data-show="forget"]')
    click('[data-op="forget"]')
    visible("#pair")
    page.reload()
    visible("#pair")
    page.close()
    b.close()
    print(
        engine,
        "passed pair, resume, QR reuse rejection, permissions, HDMI, offline, reconnect and removal",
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
            "awake",
            "lock",
        ]:
            assert events.count("Simulated " + op) == 2, (op, events)
        assert events.count("Simulated seek") == 6  # tap, drag, keyboard in each browser
        assert events.count("Simulated volume") == 8
        assert events.count("Simulated brightness") == 18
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
