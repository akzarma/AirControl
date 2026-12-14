// A standard Apple Screen Sharing client, separate from the remote keyboard.
// Start only from a tap, for this Mac and a device explicitly enabled there.
export function sharing(getChannel, poll) {
  const $ = (id) => document.getElementById(id);
  const view = $("sharing"), login = $("sharingLogin"), display = $("sharingDisplay");
  const message = $("sharingStatus"), start = $("unlockMac"), help = $("unlockHelp");
  const secure = window.isSecureContext && location.protocol === "https:";
  const keyboard = $("sharingKeys");
  let active, allowed = false;

  function clearFields() {
    login.reset();
    keyboard.value = "";
    if (active?.credentials) {
      active.credentials.password = "";
      active.credentials.username = "";
      active.credentials = undefined;
    }
  }
  function close(reason) {
    const session = active;
    if (!session) return;
    clearFields();
    active = undefined;
    clearTimeout(session.timer);
    if (session.viewer) session.viewer.disconnect();
    session.socket?.close();
    display.replaceChildren();
    display.hidden = login.hidden = keyboard.hidden = true;
    view.close();
    if (reason) help.textContent = reason;
    void poll();
  }
  function update(state) {
    const before = allowed;
    allowed = !!(secure && state.locked && state.unlock && state.screenView && state.pointer);
    start.hidden = !allowed;
    if (!allowed || active && active.channel !== getChannel()) close();
    if (!state.locked) return;
    if (allowed) {
      if (!before) help.textContent = "Sign in with Apple Screen Sharing.";
    } else if (!secure) help.textContent = "Open your secure AirControl link to use Unlock Mac.";
    else help.textContent = "Unlock on your Mac, or enable Unlock Mac for this phone in AirControl on your Mac.";
  }
  function resize() {
    view.style.setProperty("--visible", (window.visualViewport?.height || innerHeight) + "px");
    view.style.setProperty("--offset", (window.visualViewport?.offsetTop || 0) + "px");
  }
  window.visualViewport?.addEventListener("resize", resize);
  window.visualViewport?.addEventListener("scroll", resize);
  view.oncancel = (event) => { event.preventDefault(); close(); };
  $("sharingClose").onclick = () => close();

  start.onclick = async () => {
    if (active || !allowed || document.hidden) return;
    const channel = getChannel();
    if (!channel.trusted || channel.savedHost !== channel.host) return;
    const session = { channel };
    active = session;
    message.textContent = "Connecting to Apple Screen Sharing…";
    message.hidden = false;
    resize();
    view.showModal();
    function fail(text) {
      if (session === active) close(text);
    }
    const unavailable = "Check Screen Sharing in System Settings → General → Sharing on this Mac.";
    session.timer = setTimeout(() => fail(unavailable), 14000);
    try {
      const { default: RFB } = await import("@novnc/novnc");
      if (active !== session) return;
      // Pin the client as well as the host. No anonymous, plain text or
      // legacy VNC password fallback, even when another mode is advertised.
      class AppleDisplay extends RFB {
        _isSupportedSecurityType(type) { return type === 30; }
      }
      const socket = session.socket = channel.socket("/sharing");
      socket.binaryType = "arraybuffer";
      let request;
      socket.onopen = () => {
        request = channel.pack("openSharing");
        socket.send(new TextEncoder().encode(request.body));
      };
      socket.onclose = socket.onerror = () => fail(unavailable);
      socket.onmessage = (event) => {
        if (session !== active) return;
        try {
          if (!request || channel.unpack(event.data, request).ok !== true) return fail(unavailable);
          request = null;
          const viewer = session.viewer = new AppleDisplay(display, socket, { shared: true });
          viewer.scaleViewport = true;
          viewer.resizeSession = false;
          viewer.addEventListener("credentialsrequired", (event) => {
            if (active !== session || session.signingIn || viewer._rfbAuthScheme !== 30 ||
              event.detail.types.join(",") !== "username,password") return fail(unavailable);
            clearTimeout(session.timer);
            message.hidden = true;
            login.hidden = false;
            session.timer = setTimeout(() => fail("Sign-in timed out."), 65000);
          });
          viewer.addEventListener("securityfailure", () => fail("Apple Screen Sharing declined sign-in."));
          viewer.addEventListener("disconnect", () => fail("Screen Sharing ended."));
          viewer.addEventListener("connect", () => {
            if (active !== session || !session.signingIn) return fail(unavailable);
            clearTimeout(session.timer);
            clearFields();
            session.live = true;
            message.hidden = login.hidden = true;
            display.hidden = keyboard.hidden = false;
            viewer.focus();
            void poll();
          });
        } catch { fail(unavailable); }
      };
    } catch { fail(unavailable); }
  };
  login.onsubmit = (event) => {
    event.preventDefault();
    const s = active;
    if (!s?.viewer || s.signingIn || login.hidden || s.viewer._rfbAuthScheme !== 30) return;
    const values = { username: $("sharingAccount").value, password: $("sharingPassword").value };
    if (Object.values(values).some((v) => !v || new TextEncoder().encode(v).length > 63)) {
      message.hidden = false;
      message.textContent = "Use a Mac account name and password of up to 63 bytes each.";
      return;
    }
    s.signingIn = true;
    login.reset();
    login.hidden = true;
    message.hidden = false;
    message.textContent = "Signing in…";
    s.credentials = values;
    s.viewer.sendCredentials(values);
  };
  // On iPhone a canvas cannot summon the software keyboard. This field
  // forwards only individual, live user key events to the connected viewer.
  keyboard.onbeforeinput = (event) => {
    event.preventDefault();
    if (!event.isTrusted || !active?.live) return;
    if (event.inputType === "deleteContentBackward") active.viewer.sendKey(0xff08, "Backspace");
    if (event.inputType !== "insertText" || !event.data || [...event.data].length !== 1) return;
    const code = event.data.codePointAt(0);
    active.viewer.sendKey(code <= 255 ? code : 0x1000000 + code);
  };
  keyboard.oninput = () => { keyboard.value = ""; };
  keyboard.onkeydown = (event) => {
    if (!event.isTrusted || !active?.live || !["Enter", "Backspace"].includes(event.key)) return;
    event.preventDefault();
    active.viewer.sendKey(event.key === "Enter" ? 0xff0d : 0xff08, event.key);
  };
  return { update, close, active: () => !!active };
}
