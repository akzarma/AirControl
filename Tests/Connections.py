"""Real host restarts using the isolated HTTPS test host, no audio devices."""

import json
import re
import shutil
import subprocess
import sys
import time
from contextlib import contextmanager
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

from Sharing import sharing

root = Path(sys.argv[1]).resolve()
site = "https://127.0.0.1:18429/"


@contextmanager
def serve(folder):
    done = folder / "done"
    info = folder / "test.json"
    done.unlink(missing_ok=True)
    info.unlink(missing_ok=True)
    with (folder / "service.log").open("a") as output:
        server = subprocess.Popen(
            [root / "Voice", folder], stdout=output, stderr=output
        )
        try:
            for _ in range(120):
                if info.exists() or server.poll() is not None:
                    break
                time.sleep(0.1)
            yield json.loads(info.read_text())
        finally:
            done.touch()
            server.wait(timeout=5)


def voice_setup(context, engine):
    # Only the trust probe is simulated. No certificate is added to the OS.
    page = context.new_page()
    base = "http://aircontrol-test.local:8427/"
    secure = "https://aircontrol-test.local:8428/"
    health = {"enabled": True, "download": True, "name": "AirControl Voice A1B2C3"}
    requests = []

    def respond(route):
        url = route.request.url
        requests.append(url)
        if url == secure + "voice-ready":
            route.abort("failed")
        elif url == base + "voice-status":
            route.fulfill(json=health)
        elif url.startswith(base):
            path = url[len(base) :].split("?")[0]
            route.fulfill(path=root / "Site" / (path or "index.html"))
        else:
            route.abort()

    page.route("**/*", respond)
    page.goto(base + "#voice." + "a" * 43 + "." + "b" * 32)
    panel = page.locator("#voiceStart")
    expect(panel.locator("a.primary")).to_be_visible()
    panel.locator(".trustSteps button").tap()
    expect(panel.locator("ol")).to_contain_text(health["name"])
    expect(panel.get_by_text("Open secure address")).to_have_attribute("href", secure)
    assert all("#" not in url for url in requests)
    page.screenshot(path=root / (engine + "-trust.png"))
    health.update(enabled=False, download=False)
    panel.locator(".trustSteps button").tap()
    expect(panel).to_contain_text("Enable Voice")
    expect(panel.locator(".trustSteps a").first).to_be_hidden()
    expect(panel.get_by_text("Open secure address")).to_be_hidden()
    page.close()
    print(
        engine, "untrusted Voice setup, direct HTTPS fallback and disabled Voice passed"
    )


def cold_start(app, engine):
    # Model radio/VPN setup *before* a request reaches the Mac. Delaying the
    # server reply alone would test the wrong side of the clock estimate.
    app.add_init_script("""
      const real = window.fetch.bind(window);
      window.fetch = async (url, opts) => {
        if (typeof url === "string" && url.endsWith("/hello")) {
          const delay = +sessionStorage.coldStart;
          delete sessionStorage.coldStart;
          if (delay) {
            window.waitingForNetwork = true;
            await new Promise(r => setTimeout(r, delay));
            opts.signal.throwIfAborted();
          }
        }
        return real(url, opts);
      };
    """)
    received = []
    def observe(ws):
        if ws.url.endswith("/pointer"):
            ws.on("framereceived", lambda _: received.append(True))
    app.on("websocket", observe)
    try:
        for delay in (1350, 4150, 12500):
            app.evaluate("ms => sessionStorage.coldStart = ms", delay)
            received.clear()
            app.reload(wait_until="domcontentloaded")
            app.wait_for_function("window.waitingForNetwork === true")
            if delay == 12500:
                app.evaluate("dispatchEvent(new Event('online'))")
            expect(app.locator("#remote")).to_be_visible(timeout=2500 if delay == 12500 else 7200)
            for _ in range(30):
                if received:
                    break
                app.wait_for_timeout(50)
            assert received, "The remote appeared but no pointer probe was acknowledged"
        print(engine, "cold tunnel, clock resync and interrupted network recovery passed")
    finally:
        app.remove_listener("websocket", observe)


def roaming(app, folder, engine):
    # Resolve only the fixture addresses to our disposable HTTPS host.
    # Preserve real pairing, clock, state, stream probes and PWA storage.
    network = folder / "network"
    network.write_text("home")
    app.add_init_script(r"""
      const request = window.fetch.bind(window);
      const reachable = url => {
        const host = new URL(url).hostname;
        return host === sessionStorage.route;
      };
      window.routeAttempts = [];
      window.fetch = (url, opts) => {
        if (typeof url === "string" && /\/(hello|control)$/.test(url)) {
          window.routeAttempts.push(new URL(url).hostname);
          if (!reachable(url)) return Promise.reject(new Error("offline"));
          url = location.origin + new URL(url).pathname;
        }
        return request(url, opts);
      };
      window.WebSocket = class extends WebSocket {
        constructor(url, ...opts) {
          if (!reachable(url)) throw new Error("offline");
          super("wss://" + location.host + new URL(url).pathname, ...opts);
        }
      };
    """)
    def launch(host):
        app.evaluate("host => sessionStorage.route = host", host)
        app.reload(wait_until="domcontentloaded")
        expect(app.locator("#remote")).to_be_visible(timeout=5000)
        assert app.evaluate("window.routeAttempts.includes(sessionStorage.route)")
        assert app.url == site + "?home=1"

    launch("127.0.0.1")
    launch("home.lancert.dev")
    # Old IP and VPN both unavailable. The local name reaches the same
    # host across the router change and teaches the PWA its new route.
    network.write_text("travel")
    launch("aircontrol-test.local")
    launch("travel.lancert.dev")
    launch("travel.tail123.ts.net")
    network.write_text("home")
    launch("home.lancert.dev")
    assert app.evaluate("""() => {
      const saved = JSON.parse(localStorage.getItem("aircontrol.identity.v1"));
      return saved.networks.join(",") === "home.lancert.dev,travel.lancert.dev" && !saved.pending;
    }""")
    app.evaluate("sessionStorage.route = 'offline'; window.dispatchEvent(new Event('online'))")
    expect(app.locator("#offline")).to_be_visible(timeout=7500)
    app.evaluate("sessionStorage.route = 'aircontrol-test.local'")
    expect(app.locator("#remote")).to_be_visible(timeout=6500)
    network.unlink()
    print(engine, "Wi-Fi change, offline VPN, Bonjour recovery, returning home and automatic retry passed")


def exercise(browser, engine):
    folder = root / engine
    folder.mkdir()
    # Boot the Home Screen install on an earlier revision, then replace the
    # host bundle across a restart while the page and device keys stay live.
    bundle = folder / "Site"
    shutil.copytree(root / "Site", bundle)
    build = (bundle / "revision.txt").read_text().splitlines()[0]
    previous = "a" * 24
    for name in ("revision.txt", "index.html", "app.webmanifest", "worker.js"):
        path = bundle / name
        path.write_text(path.read_text().replace(build, previous))
    context = browser.new_context(
        ignore_https_errors=True,
        has_touch=True,
        is_mobile=True,
        viewport={"width": 393, "height": 793},
        user_agent="Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 Version/18.0 Mobile Safari/604.1",
    )
    errors = []
    context.on(
        "page",
        lambda page: page.on("pageerror", lambda error: errors.append(str(error))),
    )
    voice_setup(context, engine)
    with serve(folder) as config:
        # An older HTTP Home Screen icon opens the secure setup link without
        # a new QR. The link carries only the Mac's public identifier.
        secure = site + "?setup=voice#mac." + config["key"]
        migrated = context.new_page()
        migrated.goto(secure)
        expect(migrated.locator("#voiceStart button")).to_be_enabled()
        expect(migrated.locator("#voiceStart")).to_contain_text("Add to Home Screen")
        expect(migrated).to_have_url(site + "?setup=voice")
        migrated.screenshot(path=root / (engine + "-secure-install.png"))
        migrated.close()
        safari = context.new_page()
        safari.goto(site + "#install." + config["key"] + "." + config["ticket"])
        expect(safari.locator("#voiceStart button")).to_be_enabled()
        expect(safari.locator(".handoff")).to_be_empty()
        safari.goto(secure)
        expect(safari.locator("#voiceStart button")).to_be_enabled()
        expect(safari.locator(".handoff")).to_be_empty()
        safari.tap("#voiceStart button")
        expect(safari.locator("#remote")).to_be_visible()
        # The installed app gets an independent data store, with only the
        # installation cookie carried over. No key is read by the test.
        safari.evaluate("localStorage.clear()")
        safari.close()

    with serve(folder):
        app = context.new_page()
        app.add_init_script(
            "Object.defineProperty(navigator, 'standalone', {value:true})"
        )
        app.goto(site + "?home=1")
        expect(app.locator("#remote")).to_be_visible()
        expect(app.locator("#padMic")).to_be_visible()
        app.tap("#menu")
        app.tap('#sheetBody [data-show="voice"]')
        expect(app.locator("#talk")).to_be_enabled()
        expect(app.locator("#voiceState")).to_have_text("Tap to speak")
        expect(app.locator(".trustSteps")).to_have_count(0)
        expect(app).to_have_url(site + "?home=1")
        app.tap("#close")
        print(
            engine,
            "secure Voice install, independent Home Screen mic and no certificate loop passed",
        )
        sharing(app, folder, engine)
        (folder / "disablePointer").touch()
        app.wait_for_timeout(275)
        app.reload()
        expect(app.locator("#remote")).to_be_visible()
        expect(app.locator("#padMic")).to_be_hidden()
        print(
            engine,
            "Safari → host restart → independent app key and shared permission passed",
        )

        # Simulate interrupted installation (blocked CSS, both the encrypted
        # package and network fallback). Keep the last working page live.
        app.evaluate("""id => {
          const affected = "/style.css?v=" + id;
          const request = window.fetch.bind(window);
          const put = window.Cache?.prototype.put;
          window.stalled = true;
          window.fetch = (url, opts) => window.stalled && String(url).endsWith(affected)
            ? Promise.reject(new Error("drop")) : request(url, opts);
          if (put) Cache.prototype.put = function(url, body) {
            return window.stalled && String(url).endsWith(affected)
              ? Promise.reject(new Error("drop")) : put.call(this, url, body);
          };
        }""", build)
    bundle.rename(folder / "Previous")
    bundle.symlink_to(root / "Site")
    with serve(folder):
        app.evaluate('document.dispatchEvent(new Event("visibilitychange"))')
        expect(app.locator("#remote")).to_be_visible(timeout=9500)
        revision = app.locator('meta[name="aircontrol-revision"]')
        expect(revision).to_have_attribute("content", previous)
        app.tap("#menu")
        update = app.locator("#updateVersion")
        expect(update).to_contain_text("Update version")
        update.tap()
        expect(update).to_contain_text("Retrying automatically", timeout=8000)
        expect(revision).to_have_attribute("content", previous)
        app.tap("#close")
        app.evaluate("window.stalled = false")
        # No tap, reinstall, or storage reset after the interrupted update.
        expect(revision).to_have_attribute("content", build, timeout=21000)
        expect(app.locator("#remote")).to_be_visible()
        expect(app.locator("#notice")).to_contain_text("Updated to")
        expect(app).to_have_url(site + "?home=1")
        expect(app.locator("#padMic")).to_be_hidden()
        app.tap("#menu")
        update.tap()
        expect(update).to_contain_text("Up to date")
        app.tap("#close")
        print(engine, "partial update, automatic recovery, saved access and manual check passed")
        app.tap("#device")
        expect(app.locator('#sheetBody [data-show="tune"]')).to_have_text(
            re.compile(r"Living Room Phone · [0-9A-F]{6}")
        )
        app.tap('[data-show="forget"]')
        app.tap('[data-op="forget"]')
        expect(app.locator("#connect")).to_be_visible()
        app.reload()
        expect(app.locator("#connect")).to_be_visible()
        expect(app.locator("#pair input")).to_have_count(0)

        # Seeing the Mac is passive. Tapping it connects with no Mac prompt.
        app.tap("#connect")
        expect(app.locator("#remote")).to_be_visible()
        expect(app.locator("#cancelJoin")).to_be_hidden()
        app.reload()
        expect(app.locator("#remote")).to_be_visible()
        (folder / "review").touch()
        app.wait_for_timeout(350)
        assert not (folder / "review").exists()
        app.reload()
        expect(app.locator("#remote")).to_be_visible()
        app.tap("#device")
        app.tap('[data-show="forget"]')
        app.tap('[data-op="forget"]')
        expect(app.locator("#connect")).to_be_visible()
        print(engine, "automatic Nearby join, saved device and opt-in review passed")

        # Simulate the PWA being torn down during approval, before it can
        # receive the response. Relaunching must use the very same key.
        app.tap("#connect")
        expect(app.locator("#cancelJoin")).to_be_visible()
        assert app.evaluate(
            "JSON.parse(localStorage.getItem('aircontrol.identity.v1')).pending === true"
        )
        app.close()
        (folder / "allow").touch()
        time.sleep(0.35)
        assert not (folder / "allow").exists()

    with serve(folder):
        app = context.new_page()
        app.goto(site + "?home=1")
        expect(app.locator("#remote")).to_be_visible()
        expect(app.locator("#padMic")).to_be_visible()
        expect(app.locator("#pair input")).to_have_count(0)
        assert app.evaluate("""() => {
          const saved = JSON.parse(localStorage.getItem('aircontrol.identity.v1'));
          return saved.name.startsWith('Living Room Mac · Air Control ') && saved.pending === false;
        }""")
        print(
            engine,
            "revocation, dropped approval response, relaunch and three restarts passed",
        )
        cold_start(app, engine)
        roaming(app, folder, engine)
    assert not errors, errors
    context.close()


with sync_playwright() as pw:
    for engine in ("webkit", "chromium"):
        chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        opts = (
            {"executable_path": chrome}
            if engine == "chromium" and Path(chrome).exists()
            else {}
        )
        browser = getattr(pw, engine).launch(**opts)
        try:
            exercise(browser, engine)
        finally:
            browser.close()
print("PASS · code-free connections")
