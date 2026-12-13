"""Exercise a real private Tailscale endpoint with simulated Mac inputs only."""
import base64
import hashlib
import ssl
import subprocess
import sys
import time
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

stage = Path(sys.argv[1]).resolve()
local = "https://127.0.0.1:18439/"
mock = """
  Object.defineProperty(navigator, 'standalone', {value: true});
  MediaDevices.prototype.getUserMedia = async () => {
    const ctx = new AudioContext();
    const source = ctx.createConstantSource(), out = ctx.createMediaStreamDestination();
    source.offset.value = 0;
    source.connect(out);
    source.start();
    await ctx.resume();
    return out.stream;
  };
"""


def wait(page, condition):
    for _ in range(85):
        if page.evaluate(condition):
            return
        page.wait_for_timeout(100)
    raise AssertionError("Timed out waiting for " + condition)


def check(p, name):
    root = stage / name
    root.mkdir()
    (root / "Site").symlink_to(stage / "Site")
    (root / "hide").touch()
    process = subprocess.Popen([stage / "TestAway", root])
    browser = None
    try:
        for _ in range(180):
            if (root / "address").exists() and (root / "test.json").exists():
                break
            if process.poll() is not None:
                raise RuntimeError("test host stopped")
            time.sleep(0.1)
        away = (root / "address").read_text()
        # The real Tailscale endpoint must have a trusted certificate.
        subprocess.run(["curl", "-q", "--noproxy", "*", "--max-time", "8", "-fsS",
                        "-o", "/dev/null", away], check=True)
        # Trust just the throwaway test certificate in the isolated Chrome process.
        leaf = ssl.get_server_certificate(("127.0.0.1",18439))
        pub = subprocess.check_output(["openssl", "x509", "-noout", "-pubkey"], input=leaf.encode())
        der = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=pub)
        spki = base64.b64encode(hashlib.sha256(der).digest()).decode()
        opts = {} if name == "webkit" else {
            "executable_path": "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "args": ["--ignore-certificate-errors-spki-list=" + spki],
        }
        browser = getattr(p, name).launch(**opts)
        page = browser.new_page(ignore_https_errors=name=="webkit", has_touch=True, is_mobile=True,
                                viewport={"width": 393, "height": 793},
                                user_agent="Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 Version/18.0 Mobile Safari/604.1")
        page.add_init_script(mock)
        sockets = []
        page.on("websocket", lambda ws: sockets.append(ws.url))
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto(local + "?home=1")
        page.tap("#connect", timeout=8000)
        expect(page.locator("#remote")).to_be_visible()
        page.tap("#menu")
        page.tap('[data-show="away"]')
        expect(page.locator(".awayPanel button")).to_have_text("Open on Mac")
        page.tap(".awayPanel button")
        expect(page.locator(".awayPanel h1")).to_have_text("Continue on your Mac")
        assert (root / "open-request").exists()
        (root / "hide").unlink()
        expect(page.locator(".awayPanel h1")).to_have_text("Ready anywhere", timeout=12000)
        print(name, "paired Mac setup, Wi-Fi priority, encrypted cross-origin test passed")
        # The permanent install link must remain available after the service
        # worker takes control, even following an offline restart.
        expect(page.locator(".awayPanel a")).to_be_visible()
        assert page.locator(".awayPanel a").get_attribute("href").startswith(away + "?setup=away#mac.")
        page.screenshot(path=root / "away.png")
        page.tap("#close")
        wait(page, "!!navigator.serviceWorker.controller")
        assert page.evaluate("""async () => {
          const names = (await caches.keys()).filter(n => n.startsWith("aircontrol-shell-"));
          const files = await (await caches.open(names[0])).keys();
          return files.length === 8 && files.every(f => !/hello|control$|voice$|screen$/.test(f.url));
        }""")
        sockets.clear()
        (root / "no-lan").touch()
        page.wait_for_timeout(270)
        page.reload(timeout=9000)
        expect(page.locator("#remote")).to_be_visible(timeout=10000)
        page.tap("#screenShortcut")
        wait(page, "screenImage.width === 960")
        page.tap("#screenMic")
        expect(page.locator("#screenMic.listening")).to_have_count(1, timeout=6500)
        page.tap("#screenMic")
        page.tap("#screenExit")
        for path in ["pointer", "screen", "voice"]:
            assert away.replace("https:", "wss:") + path in sockets, path
        page.tap("#menu")
        page.tap('[data-show="away"]')
        expect(page.locator(".awayPanel p")).to_contain_text("Using Tailscale")
        expect(page.locator(".awayPanel a")).to_be_visible()
        assert not errors, errors
        print(name, "cached relaunch, saved pairing, controls, screen and synthetic voice passed")
    finally:
        if browser:
            browser.close()
        (root / "done").touch()
        process.wait(timeout=6)
        time.sleep(0.5)


with sync_playwright() as pw:
    for engine in ("chromium", "webkit"):
        check(pw, engine)
