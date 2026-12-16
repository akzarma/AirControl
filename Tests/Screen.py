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

    def check_tools(rotated):
        tools = app.locator("#screenTools")
        rail = tools.bounding_box()
        picture = app.locator("#screenImage").bounding_box()
        assert rail["x"] >= 0 and rail["y"] >= 0
        assert rail["x"] + rail["width"] <= app.viewport_size["width"]
        assert rail["y"] + rail["height"] <= app.viewport_size["height"]
        axis, length = ("y", "height") if rotated else ("x", "width")
        assert rail[axis] + rail[length] < picture[axis], (rail, picture)
        # This fixture advertises no Skydive support. Older hosts retain
        # their four controls and never expose an unavailable input.
        expect(tools.locator("#screenSkydive")).to_be_hidden()
        buttons = tools.locator("button:visible")
        expect(buttons).to_have_count(4)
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

    wait("paintCount >= 4")
    expect(app.locator("#screenWindow")).to_be_visible()
    assert app.evaluate("screenImage.width === 960 && screenImage.height === 540")
    pad = app.locator("#screenPad")
    assert pad.bounding_box() == {"x": 0, "y": 0, "width": 393, "height": 793}
    check_tools(True)
    app.screenshot(path=root / (name + "-portrait.png"))
    app.tap("#screenMic")
    expect(app.locator("#screenStatus")).to_contain_text("secure AirControl")
    expect(app.locator("#sheet")).to_be_hidden()
    app.tap("#screenReturn")
    expect(app.locator("#screenReturn")).to_be_enabled()
    assert log.read_text().count("Key return") == 1
    assert "Input click" not in log.read_text()
    app.mouse.move(120, 95)
    app.mouse.down()
    app.mouse.move(120, 116)
    app.mouse.up()
    app.touchscreen.tap(200, 410)
    app.wait_for_timeout(110)
    moves = [s for s in log.read_text().splitlines() if s.startswith("Input move")]
    assert moves and int(moves[-1].split()[2]) > 0 and moves[-1].endswith(" 0"), moves
    assert "Input click" in log.read_text()
    app.set_viewport_size({"width": 852, "height": 393})
    app.wait_for_timeout(200)
    assert pad.bounding_box() == {"x": 0, "y": 0, "width": 852, "height": 393}
    check_tools(False)
    app.tap("#screenDelete")
    expect(app.locator("#screenDelete")).to_be_enabled()
    assert log.read_text().count("Key backspace") == 1
    (folder / "readonly").touch()
    app.tap("#screenDelete")
    expect(app.locator("#screenStatus")).to_contain_text("text field")
    assert log.read_text().count("Key backspace") == 1
    (folder / "readonly").unlink()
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
    expect(app.locator("#screenStatus")).to_be_hidden()
    app.screenshot(path=root / (name + "-landscape.png"))
    app.tap("#screenExit")
    expect(app.locator("#screenWindow")).to_be_hidden()
    expect(app.locator("#screenShortcut")).to_be_focused()
    assert app.evaluate("screenImage.width === 1 && screenImage.height === 1")
    app.wait_for_timeout(240)
    assert "End" in log.read_text() and log.read_text().count("Input click") == 1
    print(
        name,
        "shortcut, 4 controls, editable target, rotation, pointer, click, right-click, scroll and close passed",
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
    app.tap("#screenExit")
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
