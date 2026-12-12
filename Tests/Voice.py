"""Local HTTPS with a generated test identity and a synthetic mono tone."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time
from playwright.sync_api import sync_playwright, expect

root = Path(sys.argv[1]).resolve()
log = root / "voice.log"
with log.open("w") as out:
    host = subprocess.Popen([root / "Voice", root], stdout=out, stderr=out)
    receiver = None
    try:
        for _ in range(120):
            if (root / "test.json").exists() or host.poll() is not None:
                break
            time.sleep(0.1)
        config = json.loads((root / "test.json").read_text())
        # Verify the certificate against only the freshly generated test CA.
        subprocess.run(
            [
                "/usr/bin/openssl",
                "x509",
                "-inform",
                "DER",
                "-in",
                root / "fixture.cer",
                "-out",
                root / "fixture.pem",
            ],
            check=True,
        )
        subprocess.run(
            [
                "curl",
                "-q",
                "-fsS",
                "--max-time",
                "6",
                "--cacert",
                root / "fixture.pem",
                "--noproxy",
                "*",
                "--resolve",
                "aircontrol-test.local:18429:127.0.0.1",
                "https://aircontrol-test.local:18429/",
                "-o",
                "/dev/null",
            ],
            check=True,
        )
        receiver = subprocess.Popen(
            [root / "Receiver", config["uid"]], stdout=subprocess.PIPE, text=True
        )
        assert receiver.stdout.readline().strip() == "Receiver ready"
        with sync_playwright() as pw:
            local = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
            opts = {"executable_path": local} if Path(local).exists() else {}
            b = (
                pw.webkit.launch()
                if os.environ.get("VOICE_WEBKIT")
                else pw.chromium.launch(**opts)
            )
            # The throwaway browser uses a loopback IP while the leaf above
            # names the test Bonjour host. No system trust settings are changed.
            page = b.new_page(
                ignore_https_errors=True,
                is_mobile=True,
                has_touch=True,
                viewport={"width": 393, "height": 800},
            )
            page.set_default_timeout(6000)
            page.on("pageerror", lambda exc: print(str(exc)))
            page.add_init_script("""window.mockMic = MediaDevices.prototype.getUserMedia = async () => {
              window.micCalls=(window.micCalls||0)+1;
              if (window.micCalls<3) throw new DOMException("Test denial","NotAllowedError");
              const ctx = new AudioContext({latencyHint:'interactive'});
              const node = ctx.createOscillator(), gain=ctx.createGain();
              const output=ctx.createMediaStreamDestination();
              gain.gain.value=0;
              node.frequency.value=680;
              node.connect(gain).connect(output);
              node.start();
              await ctx.resume();
              window.tone=on=>{gain.gain.value=on?0.11:0; return Date.now()};
              window.testStream=output.stream;
              return output.stream;
            }""")
            page.goto("https://127.0.0.1:18429/")
            assert page.evaluate(
                "!!window.mockMic && navigator.mediaDevices.getUserMedia === window.mockMic"
            )
            page.fill("#code", config["pin"])
            page.tap("#connect")
            page.tap("#mic")
            expect(page.locator("#micReady")).to_be_hidden()
            for i in (1, 2):
                page.tap("#talk")
                expect(page.locator("#talk")).to_have_attribute(
                    "aria-label", "Retry microphone access"
                )
                expect(page.locator("#voiceDescription")).to_contain_text(
                    "Website Settings"
                )
                assert page.evaluate("window.micCalls") == i
                assert "Pressed" not in log.read_text()
            print("Two permission denials retried without opening the Mac input")
            expect(page.locator("#talk")).to_be_enabled()
            page.evaluate("""() => {
              const el=document.getElementById('talk');
              el.addEventListener('click',()=>window.tapped=performance.now(),{once:true,capture:true});
              const obs=new MutationObserver(()=>{
                if (el.classList.contains('listening')) {
                  window.readyTime=performance.now()-window.tapped; obs.disconnect();
                }
              });
              obs.observe(el,{attributes:true});
            }""")
            page.tap("#talk")
            try:
                expect(page.locator("#voiceState")).to_have_text(
                    "Listening…", timeout=5000
                )
            except Exception:
                print(page.locator(".voicePanel").inner_text())
                raise
            print(
                "Tap to listening %.1f ms with simulated permission and hotkey"
                % page.evaluate("window.readyTime")
            )
            assert page.evaluate("window.micCalls") == 3
            expect(page.locator("[data-edit=clearAll]")).to_be_disabled()
            sent = []
            for i in range(20):
                sent.append(page.evaluate("tone(true)"))
                page.wait_for_timeout(130)
                if i == 0:
                    page.screenshot(path=root / "mic.png")
                page.evaluate("tone(false)")
                page.wait_for_timeout(245)

            page.tap("#talk")
            expect(page.locator("#voiceState")).to_have_text("Stopped")
            assert page.evaluate(
                "testStream.getTracks().every(t=>t.readyState==='ended')"
            )
            peak, *received = map(float, receiver.stdout.readline().split())
            assert 0.02 < peak < 0.25 and len(received) == len(sent), (peak, received)
            delays = [r - t for r, t in zip(received, sent)]
            import statistics

            print(
                "20 pulses to second app, median %.1f ms, p95 %.1f ms, max %.1f ms"
                % (statistics.median(delays), sorted(delays)[18], max(delays))
            )
            assert min(delays) >= 0 and max(delays) < 400, delays
            assert log.read_text().splitlines().count("Released") == 1
            page.screenshot(path=root / "stopped.png")
            page.tap("#talk")
            expect(page.locator("#talk")).to_have_attribute(
                "aria-label", "Stop dictation"
            )
            page.wait_for_timeout(300)
            page.tap("#close")
            page.wait_for_timeout(400)
            assert page.evaluate(
                "testStream.getTracks().every(t=>t.readyState==='ended')"
            )
            assert log.read_text().splitlines().count("Released") == 2
            receiver.wait(timeout=6)
            # A missing input reader should release Fn and prompt for setup.
            page.tap("#mic")
            page.tap("#talk")
            expect(page.locator("#voiceState")).to_have_text(
                "Check Wispr Flow", timeout=5500
            )
            expect(page.locator("#micReady")).to_be_visible()
            assert page.evaluate(
                "testStream.getTracks().every(t=>t.readyState==='ended')"
            )
            b.close()
        assert log.read_text().splitlines().count("Released") == 3
        print(
            "PASS · TLS, pairing, audio worklet, encrypted WebSocket, virtual mic, second process, stop and disconnect."
        )
    finally:
        if receiver is not None and receiver.poll() is None:
            receiver.terminate()
        (root / "done").touch()
        host.wait(timeout=5)
