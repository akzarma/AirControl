"""Screen and Voice upgrade integration using a synthetic desktop and loopback."""

from pathlib import Path
import subprocess
import sys
import time

from playwright.sync_api import expect, sync_playwright

root = Path(sys.argv[1]).resolve()
site = "http://127.0.0.1:18428/"
tls = "https://aircontrol-test.local:8428/"
errors = []


def run(browser, name):
    folder = root / ("screen-" + name)
    folder.mkdir(exist_ok=True)
    (folder / "Site").symlink_to(root / "Site")
    log = folder / "log.txt"
    with log.open("w") as out:
        host = subprocess.Popen([root / "ScreenHost", folder], stdout=out, stderr=out)
        try:
            for _ in range(70):
                if log.read_text().startswith("Ready"):
                    break
                assert host.poll() is None, log.read_text()[:800]
                time.sleep(0.1)
            exercise(browser, name, folder, log)
        finally:
            host.terminate()
            host.wait(timeout=5)


def exercise(browser, name, folder, log):
    app = browser.new_page(
        is_mobile=True,
        has_touch=True,
        viewport={"width": 393, "height": 793},
        user_agent="Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 Version/18.0 Mobile Safari/604.1",
    )
    app.on("pageerror", lambda error: errors.append(str(error)))
    app.add_init_script("""
        Object.defineProperty(navigator, "standalone", {value: true})
        window.paintCount = 0
        const draw = CanvasRenderingContext2D.prototype.drawImage
        CanvasRenderingContext2D.prototype.drawImage = function(...args) {
          paintCount++
          return draw.apply(this, args)
        }
        const send = WebSocket.prototype.send
        WebSocket.prototype.send = function(body) {
          if (this.url.endsWith("/pointer")) window.pointerSocket = this
          return send.call(this, body)
        }
    """)
    requested = []
    app.on("request", lambda req: requested.append(req.url))
    app.route(
        tls + "voice-ready",
        lambda r: r.fulfill(
            body="ready", headers={"Access-Control-Allow-Origin": site[:-1]}
        ),
    )
    app.goto(site + "?home=1")
    app.tap("#connect")
    expect(app.locator("#remote")).to_be_visible()
    app.tap("#mic")
    secure = app.get_by_role("link", name="Open secure app")
    expect(secure).to_be_visible()
    assert secure.get_attribute("href").startswith(tls + "?setup=voice#mac.")
    assert secure.get_attribute("target") == "_blank"
    expect(app.locator(".voiceSetup")).to_contain_text("Your certificate works")
    expect(app.locator('[href="/aircontrol.cer"]')).to_be_hidden()
    assert not any("aircontrol.cer" in url for url in requested)
    assert tls + "voice-ready" in requested
    app.wait_for_timeout(290)
    app.screenshot(path=root / (name + "-upgrade.png"))
    app.tap("#close")
    print(
        name,
        "HTTP icon discovers existing Voice trust without any certificate download",
        flush=True,
    )

    expect(app.locator("#keyboard + #screenShortcut")).to_be_visible()
    expect(app.locator("#mode, #subhead")).to_have_count(0)
    app.screenshot(path=root / (name + "-shortcut.png"))
    app.tap("#menu")
    expect(app.locator('#sheet [data-show="screen"]')).to_have_count(0)
    app.tap("#close")

    (folder / "automatic").touch()
    app.reload()
    expect(app.locator("#remote")).to_be_visible()
    before = len(requested)
    app.tap("#mic")
    link = app.get_by_role("link", name="Open secure app")
    expect(link).to_be_visible()
    assert link.get_attribute("href").startswith(
        "https://studio-fox.lancert.dev:8429/?setup=voice#mac."
    )
    assert link.get_attribute("target") == "_blank"
    expect(app.locator('[href="/aircontrol.cer"]')).to_have_count(0)
    assert not any("voice-ready" in url or ".cer" in url for url in requested[before:])
    app.tap("#close")
    print(name, "older HTTP icon opens automatic HTTPS without a certificate step")

    def tap_screen():
        app.tap("#screenShortcut")

    def check_tools(portrait):
        tools = app.locator("#screenTools")
        rail = tools.bounding_box()
        picture = app.locator("#screenImage").bounding_box()
        assert rail["x"] >= 0 and rail["y"] >= 0
        assert rail["x"] + rail["width"] <= app.viewport_size["width"]
        assert rail["y"] + rail["height"] <= app.viewport_size["height"]
        if portrait:
            assert picture["y"] + picture["height"] < rail["y"], (rail, picture)
        else:
            assert rail["x"] + rail["width"] < picture["x"], (rail, picture)
        expect(tools.locator("#screenSkydive")).to_be_hidden()
        buttons = tools.locator("button:visible")
        expect(buttons).to_have_count(6)
        for button in buttons.all():
            expect(button).to_be_enabled()
            box = button.bounding_box()
            assert min(box["width"], box["height"]) >= 44, box

    # Auto-connect alone never starts capture. The first tap works directly.
    assert "Start" not in log.read_text()
    tap_screen()
    expect(app.locator("#screenWindow")).to_be_visible()

    def wait(test):
        for _ in range(95):
            if app.evaluate(test):
                return
            app.wait_for_timeout(60)
        raise AssertionError(
            (
                test,
                errors,
                app.locator("body").inner_text()[-520:],
                log.read_text()[-320:],
            )
        )

    def swipe(selector, count, dx, dy, variant="parallel"):
        offset = len(log.read_text())
        app.locator(selector).evaluate("""(pad, [count, dx, dy, variant]) => {
          pad.setPointerCapture = () => {};
          const bounds = pad.getBoundingClientRect();
          function contact(id, type, travel = 0) {
            const sign = variant === "spread" && id % 2 ? -1 : 1;
            pad.dispatchEvent(new PointerEvent("pointer" + type, {
              pointerId: id, pointerType: "touch", bubbles: true, cancelable: true,
              clientX: bounds.left + bounds.width / 2 + 15 * (id - count / 2) + dx * travel * sign,
              clientY: bounds.top + bounds.height / 2 + dy * travel * sign,
            }));
          }
          if (variant === "late") {
            for (const id of [1, 2]) contact(id, "down");
            for (const id of [1, 2]) contact(id, "move", .3);
            contact(3, "down");
          } else {
            for (let id = 1; id <= count; id++) contact(id, "down");
          }
          for (const travel of variant === "cancel" ? [.3] : [.3, 1, 1.2]) {
            for (let id = 1; id <= count; id++) contact(id, "move", travel);
          }
          for (let id = 1; id <= count; id++) contact(id, variant === "cancel" ? "cancel" : "up");
        }""", [count, dx, dy, variant])
        app.wait_for_timeout(170)
        return [line for line in log.read_text()[offset:].splitlines()
                if line.startswith(("Input ", "Swipe "))]

    def browser_swipe(selector, count, dx):
        offset = len(log.read_text())
        if name == "chromium":
            # Chrome synthesizes its own TouchEvents and PointerEvents.
            cdp = app.context.new_cdp_session(app)
            box = app.locator(selector).bounding_box()
            points = [
                {"id": i, "x": box["x"] + box["width"] / 2 + 18 * i,
                 "y": box["y"] + box["height"] / 2}
                for i in range(count)
            ]
            try:
                cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": points})
                for distance in (dx / 2, dx):
                    cdp.send("Input.dispatchTouchEvent", {"type": "touchMove", "touchPoints": [
                        {**point, "x": point["x"] + distance} for point in points
                    ]})
                cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
            finally:
                cdp.detach()
        else:
            app.locator(selector).evaluate("""(pad, [count, dx]) => {
              const box = pad.getBoundingClientRect();
              function dispatch(type, offset) {
                const event = new Event(type, {bubbles: true, cancelable: true});
                Object.defineProperty(event, "touches", {value: type === "touchend" ? [] :
                  Array.from({length: count}, (_, id) => ({
                    identifier: id, target: pad, clientX: box.x + box.width / 2 + id * 18 + offset,
                    clientY: box.y + box.height / 2,
                  }))});
                if (pad.dispatchEvent(event)) throw Error("Trackpad did not claim " + type);
              }
              dispatch("touchstart", 0);
              dispatch("touchmove", dx / 2);
              dispatch("touchmove", dx);
              dispatch("touchend", dx);
            }""", [count, dx])
        for _ in range(40):
            recorded = log.read_text()[offset:].splitlines()
            if "Swipe left" in recorded:
                assert [line for line in recorded if line.startswith(("Input ", "Swipe "))] == ["Swipe left"]
                return
            app.wait_for_timeout(35)
        raise AssertionError(log.read_text()[offset:])

    wait("paintCount >= 4")
    expect(app.locator("#screenWindow")).to_be_visible()
    assert app.evaluate("screenImage.width === 960 && screenImage.height === 540")
    pad = app.locator("#screenPad")
    stage = app.locator("#screenStage")
    cursor = app.locator("#screenCursor")
    expect(cursor).to_be_visible()
    check_tools(True)
    app.screenshot(path=root / (name + "-portrait.png"))
    app.tap("#screenMic")
    expect(app.locator("#screenStatus")).to_contain_text("secure AirControl")
    expect(app.locator("#sheet")).to_be_hidden()
    app.tap("#screenReturn")
    expect(app.locator("#screenReturn")).to_be_enabled()
    assert log.read_text().count("Key return") == 1
    assert "Input click" not in log.read_text()
    image = stage.bounding_box()
    assert image["y"] > 35
    initial_x = cursor.evaluate("c => new DOMMatrix(getComputedStyle(c).transform).e")
    # Start in the black margin completely outside the displayed Mac frame.
    app.mouse.move(96, image["y"] - 30)
    app.mouse.down()
    app.mouse.move(165, image["y"] - 30)
    app.mouse.up()
    wait(f"new DOMMatrix(getComputedStyle(screenCursor).transform).e > {initial_x + 8}")
    app.keyboard.press("Control+a")
    for _ in range(30):
        if "Key 0" in log.read_text():
            break
        app.wait_for_timeout(35)
    else:
        raise AssertionError("The hardware keyboard shortcut did not reach the Mac")

    app.mouse.move(120, 350)
    app.mouse.down()
    app.mouse.move(120, 371)
    app.mouse.up()
    app.touchscreen.tap(200, 410)
    app.wait_for_timeout(110)
    moves = [s for s in log.read_text().splitlines() if s.startswith("Input move")]
    assert moves and moves[-1].split()[2] == "0" and int(moves[-1].split()[3]) > 0, moves
    assert "Input click" in log.read_text()
    assert swipe("#screenPad", 3, 0, -70) == ["Swipe up"]
    assert swipe("#screenPad", 4, 75, 75) == []
    assert swipe("#screenPad", 4, 75, 0, "spread") == []
    assert swipe("#screenPad", 5, 75, 0) == []
    browser_swipe("#screenPad", 3, -74)
    def pinch_to_zoom(check_follow=False, early_pan=False):
        cursor_x = folder / "cursor-x"
        if early_pan:
            cursor_x.write_text("480")
            wait("Math.abs(new DOMMatrix(getComputedStyle(screenCursor).transform).e + 2 - screenStage.clientWidth / 2) < 2")
        before = log.read_text().count("Input ")
        pad.evaluate("""p => {
          p.setPointerCapture = () => {};
          const r = p.getBoundingClientRect();
          const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
          const event = (id, type, x) => p.dispatchEvent(new PointerEvent("pointer" + type,
            {pointerId: id, pointerType: "touch", clientX: cx + x, clientY: cy, bubbles: true}));
          event(1, "down", -35); event(2, "down", 35);
          event(1, "move", -115); event(2, "move", 115);
          event(1, "up", -115); event(2, "up", 115);
        }""")
        expect(app.locator("#screenResetZoom")).to_be_visible()
        assert app.locator("#screenImage").evaluate("c => new DOMMatrix(getComputedStyle(c).transform).a") > 2
        assert log.read_text().count("Input ") == before
        if early_pan:
            width, scaled_width, pan = stage.evaluate("""stage => {
              const image = document.querySelector("#screenImage");
              const transform = new DOMMatrix(getComputedStyle(image).transform);
              return [stage.clientWidth, Math.min(stage.clientWidth, stage.clientHeight * 960 / 540) * transform.a, transform.e];
            }""")
            # This position used to stay inside the 24 px follow boundary.
            cursor_x.write_text(str(round(480 + (width * 0.30 - pan) * 960 / scaled_width)))
            wait(f"new DOMMatrix(getComputedStyle(screenImage).transform).e < {pan - width * 0.035}")
            offset = cursor.evaluate("c => new DOMMatrix(getComputedStyle(c).transform).e + 2")
            assert abs(offset - width * 0.75) < 2, (offset, width)
            cursor_x.unlink()
        if check_follow:
            pan_before = app.locator("#screenImage").evaluate("c => new DOMMatrix(getComputedStyle(c).transform).e")
            app.mouse.move(70, image["y"] - 30)
            app.mouse.down()
            app.mouse.move(340, image["y"] - 30)
            app.mouse.up()
            wait(f"Math.abs(new DOMMatrix(getComputedStyle(screenImage).transform).e - ({pan_before})) > 30")
            actual = cursor.bounding_box()
            assert image["x"] <= actual["x"] < image["x"] + image["width"], (image, actual)
        app.tap("#screenResetZoom")
        expect(app.locator("#screenResetZoom")).to_be_hidden()

    pinch_to_zoom(check_follow=True, early_pan=True)

    floating = app.locator("#screenWindow.screenFloating")

    def float_screen():
        app.tap("#screenMore")
        app.tap("#screenFloat")
        expect(floating).to_be_visible()
        expect(floating).to_have_attribute("role", "region")
        assert floating.get_attribute("aria-modal") is None
        assert not app.evaluate("document.querySelector('main').inert")
        expect(app.locator("#screenExpand")).to_be_focused()
        expect(pad).to_be_hidden()

    def adjust_with_preview(opener, slider, increase, result, landscape=False):
        app.tap(opener)
        expect(app.locator(slider)).to_be_visible()
        card, sheet = (app.locator(selector).bounding_box()
                       for selector in ("#screenWindow", "#sheet"))
        # Keep the video clear of the sheet in both layouts.
        if landscape:
            assert card["x"] + card["width"] <= sheet["x"] + 1, (card, sheet)
        else:
            assert card["y"] + card["height"] <= sheet["y"] + 1, (card, sheet)
        before = app.evaluate("paintCount")
        app.tap(increase)
        expect(app.locator(slider)).to_have_value(result)
        wait(f"paintCount > {before + 1}")
        expect(floating).to_be_visible()
        app.tap("#close")

    streams = log.read_text().splitlines().count("Start")
    app.evaluate("window.originalScreenImage = screenImage")
    float_screen()
    expect(app.locator("#pad")).to_be_visible()
    adjust_with_preview("#sound", "#volume", "#louder", "40")
    app.tap("#menu")
    expect(app.locator("#sheetTitle")).to_have_text("More controls")
    assert app.locator("#sheet").evaluate("s => s.scrollHeight > s.clientHeight")
    expect(floating).to_be_visible()
    app.tap("#close")
    app.screenshot(path=root / (name + "-floating.png"))
    app.tap("#screenExpand")
    expect(floating).to_have_count(0)
    assert app.evaluate("screenImage === originalScreenImage")
    assert log.read_text().splitlines().count("Start") == streams

    # The overflow menu can rotate in place on a portrait-locked phone.
    more = app.locator("#screenMore")
    rotate = app.locator("#screenRotate")
    app.tap("#screenMore")
    expect(more).to_have_attribute("aria-expanded", "true")
    expect(rotate).to_have_text("Rotate to Landscape")
    app.keyboard.press("Escape")
    expect(rotate).to_be_hidden()
    expect(more).to_be_focused()
    click_count = log.read_text().count("Input click")
    app.tap("#screenMore")
    app.touchscreen.tap(80, 350)
    expect(rotate).to_be_hidden()
    assert log.read_text().count("Input click") == click_count
    app.tap("#screenMore")
    app.tap("#screenRotate")
    expect(app.locator("#screenWindow")).to_have_class("screenRotated")
    pinch_to_zoom()
    assert swipe("#screenPad", 4, -70, 0) == ["Swipe down"]
    assert app.evaluate("screenImage.width === 960")
    assert log.read_text().splitlines().count("Start") == 1
    rail, screen = (app.locator(selector).bounding_box() for selector in ("#screenTools", "#screenStage"))
    assert rail["y"] + rail["height"] < screen["y"] and screen["y"] + screen["height"] <= app.viewport_size["height"]
    box = pad.bounding_box()
    x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
    app.mouse.move(x, y)
    app.mouse.down()
    app.mouse.move(x, y + 23)
    app.mouse.up()
    for _ in range(25):
        _, _, dx, dy = [line for line in log.read_text().splitlines() if line.startswith("Input move")][-1].split()
        if int(dx) > 0 and int(dy) == 0:
            break
        app.wait_for_timeout(35)
    else:
        raise AssertionError(f"Expected movement to the right after rotation, got ({dx}, {dy})")
    app.tap("#screenKeyboard")
    expect(app.locator("#screenDraft")).to_be_focused()
    expect(app.locator("#screenWindow")).not_to_have_class("screenRotated")
    app.tap("#screenKeyboard")
    expect(app.locator("#screenWindow")).to_have_class("screenRotated")
    app.screenshot(path=root / (name + "-rotated.png"))
    app.tap("#screenMore")
    expect(rotate).to_have_text("Follow Phone Orientation")
    app.tap("#screenRotate")
    expect(app.locator("#screenWindow")).not_to_have_class("screenRotated")
    check_tools(True)

    (folder / "readonly").touch()
    app.tap("#screenKeyboard")
    expect(app.locator("#screenDraft")).to_be_focused()
    expect(pad).to_be_visible()
    app.locator("#screenDraft").fill("Screen test")
    app.tap("#screenSend")
    expect(app.locator("#screenDraft")).to_have_value("")
    assert log.read_text().count("Text sent") == 1
    app.evaluate("""() => {
      Object.defineProperty(visualViewport, 'height', { configurable: true, value: 410 });
      visualViewport.dispatchEvent(new Event('resize'));
    }""")
    assert app.locator("#screenCompose").bounding_box()["y"] < 410
    assert pad.bounding_box()["height"] > 120
    app.screenshot(path=root / (name + "-keyboard.png"))
    app.evaluate("""() => {
      delete visualViewport.height;
      visualViewport.dispatchEvent(new Event('resize'));
    }""")
    app.tap("#screenKeyboard")
    expect(app.locator("#screenCompose")).to_be_hidden()
    app.set_viewport_size({"width": 852, "height": 393})
    app.wait_for_timeout(200)
    check_tools(False)
    pinch_to_zoom(early_pan=True)
    float_screen()
    adjust_with_preview("#awake", "#brightness", "#brighter", "55", landscape=True)
    app.tap("#screenShortcut")
    check_tools(False)
    assert log.read_text().splitlines().count("Start") == streams

    screen_fit = app.locator("#screenFit")
    def fit_display():
        app.tap("#screenMore")
        expect(screen_fit).to_have_text("Scale to Fit")
        width, height = stage.evaluate("s => [s.clientWidth, s.clientHeight]")
        app.tap("#screenFit")
        expect(screen_fit).to_have_text("Restore Mac Display Size")
        assert f"Fit request {width} {height}" in log.read_text()

    fit_display()
    app.tap("#screenMore")
    app.tap("#screenFit")
    expect(screen_fit).to_have_text("Scale to Fit")
    assert "Restore request" in log.read_text()

    app.tap("#screenMore")
    expect(rotate).to_have_text("Rotate 180°")
    app.tap("#screenRotate")
    expect(app.locator("#screenWindow")).to_have_class("screenFlipped")
    pinch_to_zoom()
    app.tap("#screenMore")
    app.tap("#screenRotate")
    expect(app.locator("#screenWindow")).not_to_have_class("screenFlipped")
    assert log.read_text().splitlines().count("Start") == 1
    app.tap("#screenDelete")
    expect(app.locator("#screenDelete")).to_be_enabled()
    assert log.read_text().count("Key backspace") == 1
    (folder / "protected").touch()
    app.tap("#screenDelete")
    expect(app.locator("#screenStatus")).to_contain_text("requires local keyboard input")
    assert log.read_text().count("Key backspace") == 1
    (folder / "readonly").unlink()
    (folder / "protected").unlink()
    color = "screenImage.getContext('2d').getImageData(42,42,1,1).data"
    assert app.evaluate(color + "[0] > 220")
    (folder / "blue").touch()
    wait(color + "[2] > 220")
    app.mouse.move(340, 160)
    app.mouse.down()
    app.mouse.move(340, 135)
    app.mouse.up()
    app.evaluate("""() => {
      const p = document.querySelector("#screenPad")
      p.setPointerCapture = () => {}
      const e = (id,t,y) => p.dispatchEvent(new PointerEvent("pointer"+t,
          {pointerId:id,pointerType:"touch",clientX:180+id*30,clientY:y,bubbles:true}))
      for(const move of [true,false]){
        for(let id of [1,2])e(id,"down",80)
        if(move)for(let id of [1,2])e(id,"move",110)
        for(let id of [1,2])e(id,"up",move?110:80)
      }
    }""")
    app.wait_for_timeout(200)
    text = log.read_text()
    assert (
        "Input move 0 -" in text
        and "Input scroll" in text
        and "Input secondary" in text
    ), text
    expect(app.locator("#screenStatus")).to_be_hidden(timeout=4500)
    app.screenshot(path=root / (name + "-landscape.png"))
    fit_display()
    float_screen()
    app.tap("#screenFloatExit")
    expect(app.locator("#screenWindow")).to_be_hidden()
    expect(app.locator("#screenShortcut")).to_be_focused()
    assert app.evaluate("screenImage.width === 1 && screenImage.height === 1")
    app.wait_for_timeout(240)
    assert "End" in log.read_text() and log.read_text().count("Input click") == 1
    assert "Restored on exit" in log.read_text()
    print(
        name,
        "portrait pinch, keyboard without editor metadata, viewport resize, protected prompts and landscape passed",
        flush=True,
    )

    app.set_viewport_size({"width": 393, "height": 793})
    (folder / "blocked").touch()
    tap_screen()
    expect(app.locator("#screenHelp")).to_contain_text(
        "Screen & System Audio Recording"
    )
    (folder / "blocked").unlink()
    app.tap("#openScreen")
    wait("screenImage.width === 960")
    app.evaluate('dispatchEvent(new Event("pagehide"))')
    expect(app.locator("#screenWindow")).to_be_hidden()
    assert app.evaluate("screenImage.width === 1")
    app.reload()
    expect(app.locator("#remote")).to_be_visible()
    tap_screen()
    wait("screenImage.width === 960")
    float_screen()
    (folder / "locked").touch()
    expect(app.locator("#lockPanel")).to_be_visible(timeout=6000)
    expect(app.locator("#screenWindow")).to_be_hidden()
    assert app.evaluate("screenImage.width === 1")
    (folder / "locked").unlink()
    expect(app.locator("#screenShortcut")).to_be_visible(timeout=6000)
    expect(app.locator("#screenWindow")).to_be_hidden()
    tap_screen()
    wait("screenImage.width === 960")
    (folder / "revoke").touch()
    expect(app.locator("#screenWindow")).to_be_hidden(timeout=3000)
    assert app.evaluate("screenImage.width === 1")
    app.reload()
    expect(app.locator("#remote")).to_be_visible()
    tap_screen()
    expect(app.locator("#screenHelp")).to_contain_text("Saved Devices")
    expect(app.locator("#openScreen")).to_be_disabled()
    (folder / "revoke").unlink()
    (folder / "grant").touch()
    expect(app.locator("#openScreen")).to_be_enabled(timeout=6000)
    app.tap("#openScreen")
    wait("screenImage.width === 960")

    def touch(pad_id, *actions):
        app.locator(pad_id).evaluate("""(pad, actions) => {
          pad.setPointerCapture = () => {};
          const rect = pad.getBoundingClientRect();
          for (const [type, offset] of actions) {
            pad.dispatchEvent(new PointerEvent("pointer" + type, {
              pointerId: 1, pointerType: "touch", bubbles: true,
              clientX: rect.left + rect.width / 2 + offset,
              clientY: rect.top + rect.height / 2,
            }));
          }
        }""", actions)

    def inputs_after(offset, until):
        for _ in range(75):
            inputs = [line.split()[1] for line in log.read_text()[offset:].splitlines()
                      if line.startswith("Input ")]
            if until in inputs:
                return inputs
            app.wait_for_timeout(45)
        raise AssertionError(log.read_text()[offset:])

    # Screen View should still send two quick clicks, including double-clicks.
    before = len(log.read_text())
    touch("#screenPad", ("down", 0), ("up", 0), ("down", 0), ("up", 0))
    inputs_after(before, "click")
    for _ in range(75):
        if log.read_text()[before:].count("Input click") == 2:
            break
        app.wait_for_timeout(45)
    else:
        raise AssertionError(log.read_text()[before:])
    assert "Input dragStart" not in log.read_text()[before:]

    # A fast second-tap swipe starts the drag before the hold timer fires.
    before = len(log.read_text())
    touch("#screenPad", ("down", 0), ("up", 0), ("down", 0), ("move", -40), ("up", -40))
    assert inputs_after(before, "dragEnd") == ["click", "dragStart", "dragMove", "dragEnd"]
    app.tap("#screenExit")

    assert swipe("#pad", 3, -70, 0) == ["Swipe left"]
    assert swipe("#pad", 4, 70, 0) == ["Swipe right"]
    assert swipe("#pad", 3, 70, 0, "cancel") == []
    continued = swipe("#pad", 3, 0, -75, "late")
    assert continued and all(line.startswith("Input scroll") for line in continued), continued
    print(name, "three- and four-finger swipes, rotation, cancellation and gesture isolation passed", flush=True)

    # The main trackpad can hold still before moving and release on cancellation.
    before = len(log.read_text())
    touch("#pad", ("down", 0), ("up", 0), ("down", 0))
    assert inputs_after(before, "dragStart") == ["click", "dragStart"]
    inputs_after(before, "dragMove")  # Stationary heartbeat keeps the hold alive.
    touch("#pad", ("move", 28), ("cancel", 28))
    assert inputs_after(before, "dragEnd") == ["click", "dragStart", "dragMove", "dragMove", "dragEnd"]

    # Closing the pointer socket releases the mouse even if pointerup never arrives.
    before = len(log.read_text())
    touch("#pad", ("down", 0), ("up", 0), ("down", 0), ("move", 40))
    assert inputs_after(before, "dragMove") == ["click", "dragStart", "dragMove"]
    app.evaluate("window.pointerSocket.close()")
    assert inputs_after(before, "dragEnd")[-1] == "dragEnd"
    print(name, "double-click, hold-and-drag, cancellation and disconnect release passed", flush=True)
    app.close()
    print(
        name,
        "missing recording permission, retry, background cleanup and live revocation passed",
        flush=True,
    )


with sync_playwright() as pw:
    for name in ["webkit", "chromium"]:
        chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        opts = (
            {"executable_path": chrome}
            if name == "chromium" and Path(chrome).exists()
            else {}
        )
        browser = getattr(pw, name).launch(**opts)
        try:
            run(browser, name)
        finally:
            browser.close()
assert not errors, errors
print("PASS · Screen View and upgrading an older Home Screen app")
