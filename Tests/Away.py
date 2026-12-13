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
        # A second Home Screen app was installed directly on the private
        # origin. Even an old saved Wi-Fi route must never be dialled.
        private = browser.new_context(
            ignore_https_errors=name=="webkit", has_touch=True, is_mobile=True, viewport={"width": 393, "height": 793},
            user_agent=page.evaluate("navigator.userAgent"),
        )
        private.add_init_script(mock)
        # Map the advertised test name to the isolated TLS fixture. Keep the
        # real CORS, encrypted control, pairing and WebSocket checks in place.
        private.add_init_script("""
          const secureLAN = "wifi-demo.lancert.dev:8429/";
          const localFixture = "127.0.0.1:18439/";
          const realFetch = window.fetch.bind(window);
          window.blockLAN = window.helloOnly = sessionStorage.testRoute === "helloOnly";
          window.fetch = (url, ...args) => {
            if (typeof url === "string" && sessionStorage.testRoute === "wifiOnly" &&
                url.startsWith(location.origin + "/"))
              return Promise.reject(new TypeError("Private path offline"));
            if (typeof url === "string" && url.includes(secureLAN)) {
              if (window.dropOnce && url.endsWith("/control")) {
                window.dropOnce = false;
                return Promise.reject(new TypeError("Wi-Fi briefly changed"));
              }
              if (window.blockLAN && (!window.helloOnly || !url.endsWith("/hello")))
                return Promise.reject(new TypeError("Wi-Fi disconnected"));
              url = url.replace(secureLAN, localFixture);
            }
            return realFetch(url, ...args);
          };
          window.WebSocket = class extends WebSocket {
            constructor(url, ...args) { super(url.replace(secureLAN, localFixture), ...args); }
          };
        """)
        direct = private.new_page()
        direct.on("pageerror", lambda e: errors.append(str(e)))
        stale = []
        def reject_lan(route):
            stale.append(route.request.url)
            route.abort()
        private.route("https://*.lancert.dev:8429/**", reject_lan)
        streams = []
        direct.on("websocket", lambda ws: streams.append(ws))
        start = away + "?home=1"
        direct.goto(start)
        direct.tap("#connect", timeout=8000)
        expect(direct.locator("#remote")).to_be_visible()
        wait(direct, "!!navigator.serviceWorker.controller")
        direct.evaluate("""() => {
            const key = 'aircontrol.identity.v1';
            const data = JSON.parse(localStorage.getItem(key));
            data.home = 'old-demo.lancert.dev';
            localStorage.setItem(key, JSON.stringify(data));
        }""")
        direct.reload()
        expect(direct.locator("#remote")).to_be_visible()
        assert not stale, stale
        (root / "advertise").touch()
        wait(direct, """JSON.parse(localStorage.getItem("aircontrol.identity.v1")).wifi === "wifi-demo.lancert.dev" """)
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("On this network")
        direct.tap("#close")
        # A reachable LAN hello followed by a failed encrypted request
        # must never strand the installed app or send it to the Mac picker.
        direct.evaluate("sessionStorage.testRoute = 'helloOnly'")
        direct.reload()
        expect(direct.locator("#remote")).to_be_visible()
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("Connected over Tailscale")
        direct.tap("#close")
        # Verify the saved local route with private API requests unavailable.
        direct.evaluate("sessionStorage.testRoute = 'wifiOnly'")
        direct.reload()
        expect(direct.locator("#remote")).to_be_visible()
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("On this network")
        direct.tap("#close")
        assert any(ws.url == "wss://127.0.0.1:18439/pointer" for ws in streams)
        # A single failed Wi-Fi poll used to suppress the only working route
        # for ten seconds, even with a fresh reply available immediately.
        direct.evaluate("window.dropOnce = true; dispatchEvent(new Event('online'))")
        direct.wait_for_function("window.dropOnce === false", timeout=3500)
        expect(direct.locator("#remote")).to_be_visible(timeout=3500)
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("On this network")
        direct.tap("#close")
        print(name, "settled back on Wi-Fi with Tailscale unavailable after one dropped poll")
        direct.evaluate("delete sessionStorage.testRoute; window.blockLAN = true")
        direct.evaluate("dispatchEvent(new Event('online'))")
        wait(direct, "document.querySelector('#remote').hidden === false && performance.getEntriesByType('resource').filter(e => e.name === location.origin + '/hello').length > 0")
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("Connected over Tailscale")
        direct.tap("#close")
        # Count only sockets opened after Wi-Fi was restored. Earlier retries
        # can already have made several local HTTP requests on this page.
        streams.clear()
        direct.evaluate("window.blockLAN = false; dispatchEvent(new Event('online'))")
        for _ in range(85):
            direct.wait_for_timeout(100)
            local_streams = [ws for ws in streams if ws.url == "wss://127.0.0.1:18439/pointer"]
            if len(local_streams) >= 2 and not local_streams[-1].is_closed():
                break
        else:
            raise AssertionError("Wi-Fi did not regain a working pointer")
        direct.tap("#device")
        expect(direct.locator("#sheet")).to_contain_text("On this network")
        direct.tap("#close")
        print(name, "Wi-Fi preference, failed control after hello, Tailscale fallback and Wi-Fi return passed")
        # Keep an active screen session on the private route through a LAN rebind.
        (root / "advertise").unlink()
        direct.evaluate("window.blockLAN = true; dispatchEvent(new Event('online'))")
        wait(direct, "performance.getEntriesByType('resource').filter(e => e.name === location.origin + '/hello').length >= 2")
        expect(direct.locator("#remote")).to_be_visible()
        streams.clear()
        direct.tap("#screenShortcut")
        wait(direct, "screenImage.width === 960")
        screen = next(ws for ws in streams if ws.url.endswith("/screen"))
        sockets.clear()
        (root / "no-lan").touch()
        page.wait_for_timeout(350)
        assert not screen.is_closed()
        (root / "restore-lan").touch()
        for _ in range(50):
            if (root / "restored").exists():
                break
            page.wait_for_timeout(100)
        assert (root / "restored").exists() and not screen.is_closed()
        direct.tap("#screenExit")
        direct.reload()
        expect(direct.locator("#remote")).to_be_visible()
        assert direct.url == start and not stale, stale
        assert screen.url.startswith(away.replace("https:", "wss:"))
        print(name, "same private app and Screen View survived LAN removal and rebind")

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
        print(name, "cached relaunch, saved pairing, controls, screen and synthetic voice passed")
        page.close()
        # An actual interruption of the Mac listener should expose the
        # offline UI, then reconnect the same installation without a tap.
        (root / "pause").touch()
        expect(direct.locator("#offline")).to_be_visible(timeout=12000)
        direct.reload(timeout=9000)
        expect(direct.locator("#offline")).to_be_visible(timeout=10000)
        (root / "pause").unlink()
        expect(direct.locator("#remote")).to_be_visible(timeout=15000)
        assert direct.url == start and not stale, stale
        assert not errors, errors
        assert process.poll() is None
        print(name, "offline cold start and automatic private-only recovery passed")
    finally:
        if browser:
            browser.close()
        (root / "done").touch()
        process.wait(timeout=6)
        time.sleep(0.5)


with sync_playwright() as pw:
    for engine in ("chromium", "webkit"):
        check(pw, engine)
