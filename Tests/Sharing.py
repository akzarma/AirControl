"""Only a loopback test host and a synthetic display. No login credentials or Mac input."""
import socket
import struct
import threading

from playwright.sync_api import expect


def sharing(app, folder, engine):
    button = app.locator("#unlockMac")
    login = app.locator("#sharingLogin")
    locked = folder / "locked"
    locked.touch()
    expect(app.locator("#lockPanel")).to_be_visible(timeout=7000)
    expect(button).to_be_visible()
    expect(app.locator("#keyboard")).to_be_hidden()
    expect(login).to_be_hidden()
    app.screenshot(path=folder / "lock.png")

    # This fixture advertises Apple account authentication alongside legacy
    # VNC. Stop at the sign-in prompt. The client must not send any input.
    errors = []
    ready = threading.Event()
    closed = threading.Event()
    returned = threading.Event()

    def receive(client, length):
        data = b""
        while len(data) < length:
            chunk = client.recv(length - len(data))
            assert chunk, "Client left before handshake"
            data += chunk
        return data

    def accepted(conn):
        # Disposable protocol fixture. Discard the dummy client's response.
        # No server private key, login service or real desktop is involved.
        conn.sendall((2**1024 - 109).to_bytes(128, "big") + bytes([31]) * 128)
        receive(conn, 256)
        conn.sendall(bytes(4))
        assert receive(conn, 1) == b"\x01"
        width, height = 320, 200
        fmt = bytes([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
        conn.sendall(struct.pack(">HH", width, height) + fmt + b"\0\0\0\4Test")
        assert receive(conn, 20)[0] == 0
        encodings = receive(conn, 4)
        assert encodings[0] == 2
        receive(conn, int.from_bytes(encodings[2:], "big") * 4)
        assert receive(conn, 10)[0] == 3
        # A solid test frame. Only the user's explicit live keystrokes
        # should arrive. There must be no second password submission.
        rect = struct.pack(">HHHHHHi", 0, 1, 0, 0, width, height, 0)
        conn.sendall(rect + bytes([140, 70, 45, 0]) * (width * height))
        assert receive(conn, 10)[0] == 3
        for key in [ord("a"), 0xff08, 0xff0d]:
            for down in [1, 0]:
                assert receive(conn, 8) == struct.pack(">BBHI", 4, down, 0, key)
        returned.set()
        assert conn.recv(1) == b""

    def fixture(server, complete=False):
        try:
            conn, _ = server.accept()
            with conn:
                conn.settimeout(12)
                conn.sendall(b"RFB 003.889\n")
                assert receive(conn, 12) == b"RFB 003.008\n"
                conn.sendall(bytes([3, 1, 2, 30]))
                assert receive(conn, 1) == bytes([30])
                conn.sendall(bytes([0, 2, 0, 128]))
                ready.set()
                if complete:
                    accepted(conn)
                else:
                    assert conn.recv(1) == b""
        except Exception as exc:
            errors.append(repr(exc))
        finally:
            closed.set()

    with socket.socket() as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 18490))
        listener.settimeout(15)
        listener.listen(1)
        threading.Thread(target=fixture, args=(listener,), daemon=True).start()
        app.tap("#unlockMac")
        expect(login).to_be_visible(timeout=8000)
        expect(app.locator("#sharingPassword")).to_have_value("")
        expect(app.locator("#sharingPassword")).to_be_focused()
        expect(app.locator("#sharing input")).to_have_count(1)
        expect(app.locator('#sharing input[type="password"]')).to_have_count(1)
        expect(app.locator("#sharingDisplay,#sharingKeys,#sharingAccount,#sharing canvas")).to_have_count(0)
        expect(app.locator("#sharingLogin button")).to_have_text("Unlock")
        expect(app.locator("#sharingStatus")).to_be_empty()
        assert app.locator("#sharing").bounding_box()["height"] < 300
        # The sheet is visible before the sign-in channel finishes opening.
        assert ready.wait(7), (errors, app.locator("#unlockHelp").text_content())
        expect(login).to_be_visible()
        app.screenshot(path=folder / "sharing.png", animations="disabled")
        (folder / "disableLogin").touch()
        expect(app.locator("#sharing")).to_be_hidden(timeout=7000)
        expect(button).to_be_hidden(timeout=7000)
        expect(app.locator("#sharingDisplay canvas")).to_have_count(0)
        assert closed.wait(3) and not errors, errors
        # Exercise actual noVNC connect, followed by an independently locked
        # console. Respect the host's three-second spacing between requests.
        app.wait_for_timeout(3100)
        (folder / "enableLogin").touch()
        expect(button).to_be_visible(timeout=7000)
        closed.clear()
        threading.Thread(target=fixture, args=(listener, True), daemon=True).start()
        app.tap("#unlockMac")
        app.fill("#sharingPassword", "synthetic-only")
        app.press("#sharingPassword", "Enter")
        expect(app.locator("#finishSignIn")).to_be_visible(timeout=8000)
        expect(app.locator("#sharingPassword")).to_have_value("")
        expect(app.locator("#pad")).to_be_hidden()
        expect(app.locator("#sharing canvas")).to_have_count(0)
        app.screenshot(path=folder / "finish.png", animations="disabled")
        app.tap("#finishSignIn")
        expect(app.locator("#consolePreview canvas")).to_be_visible()
        expect(app.locator("#consoleKeys")).to_be_focused()
        app.screenshot(path=folder / "console.png", animations="disabled")
        app.keyboard.type("a")
        expect(app.locator("#consoleKeys")).to_have_value("")
        app.keyboard.press("Backspace")
        app.tap("#consoleReturn")
        assert returned.wait(3), errors
        locked.unlink()
        expect(app.locator("#pad")).to_be_visible(timeout=7000)
        expect(app.locator("#sharing")).to_be_hidden()
        expect(app.locator("#sharing canvas, #consoleKeys")).to_have_count(0)
        expect(app.locator("#endSignIn")).to_be_visible()
        # The ordinary remote must stay available past an idle check.
        app.wait_for_timeout(1250)
        assert not closed.is_set(), errors
        app.screenshot(path=folder / "unlocked.png", animations="disabled")
        app.tap("#endSignIn")
        assert closed.wait(3) and not errors, errors
        expect(app.locator("#endSignIn")).to_be_hidden()
    print(engine, "sign-in accepted, console still locked, interactive Return, home and end passed")
