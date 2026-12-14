"""Only a loopback test host and a synthetic display. No login credentials or Mac input."""
import socket
import threading

from playwright.sync_api import expect


def sharing(app, folder, engine):
    button = app.locator("#unlockMac")
    login = app.locator("#sharingLogin")
    locked = folder / "locked"
    locked.touch()
    expect(app.locator("#lockPanel")).to_be_visible(timeout=7000)
    expect(button).to_be_hidden()
    expect(app.locator("#keyboard")).to_be_hidden()
    expect(login).to_be_hidden()
    (folder / "enableLogin").touch()
    expect(button).to_be_visible(timeout=7000)
    app.screenshot(path=folder / "lock.png")

    # This fixture advertises Apple account authentication alongside legacy
    # VNC. Stop at the sign-in prompt. The client must not send any input.
    errors = []
    closed = threading.Event()

    def receive(client, length):
        data = b""
        while len(data) < length:
            chunk = client.recv(length - len(data))
            assert chunk, "Client left before handshake"
            data += chunk
        return data

    def fixture(server):
        try:
            conn, _ = server.accept()
            with conn:
                conn.settimeout(12)
                conn.sendall(b"RFB 003.889\n")
                assert receive(conn, 12) == b"RFB 003.008\n"
                conn.sendall(bytes([3, 1, 2, 30]))
                assert receive(conn, 1) == bytes([30])
                conn.sendall(bytes([0, 2, 0, 128]))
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
        expect(app.locator("#sharingAccount")).to_have_value("")
        expect(app.locator("#sharingDisplay")).to_be_hidden()
        app.screenshot(path=folder / "sharing.png")
        (folder / "disableLogin").touch()
        expect(app.locator("#sharing")).to_be_hidden(timeout=7000)
        expect(button).to_be_hidden(timeout=7000)
        expect(app.locator("#sharingDisplay canvas")).to_have_count(0)
        assert closed.wait(3) and not errors, errors
    locked.unlink()
    expect(app.locator("#pad")).to_be_visible(timeout=7000)
    print(engine, "local opt-in, Apple sign-in prompt, revocation and lock state passed")
