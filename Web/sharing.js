// Authenticate once through Apple Screen Sharing. The Mac supplies its
// account, and its console state is the only source of unlock success.
export function sharing(getChannel, poll) {
  const $ = (id) => document.getElementById(id);
  const view = $("sharing"), login = $("sharingLogin"), password = $("sharingPassword");
  const message = $("sharingStatus"), start = $("unlockMac"), help = $("unlockHelp");
  const secure = window.isSecureContext && location.protocol === "https:";
  const unavailable = "Check Screen Sharing on your Mac.";
  let active, allowed = false;

  function clearFields(s) {
    password.value = "";
    password.disabled = false;
    if (s.credentials) {
      s.credentials.password = s.credentials.username = "";
      s.credentials = undefined;
    }
    s.account = undefined;
  }
  function release(s) {
    clearFields(s);
    clearTimeout(s.timer);
    const viewer = s.viewer, socket = s.socket;
    s.viewer = s.socket = undefined;
    try { viewer?.disconnect(); } catch {}
    try { socket?.close(); } catch {}
  }
  function close(reason) {
    const s = active;
    if (!s) return;
    active = undefined;
    clearInterval(s.check);
    release(s);
    login.hidden = true;
    view.close();
    help.textContent = reason || "";
  }
  function update(state) {
    const before = allowed;
    allowed = !!(secure && state.locked && state.unlock && state.screenView && state.pointer);
    start.hidden = !allowed;
    if (!allowed || (active && active.channel !== getChannel())) close();
    if (!state.locked) return;
    if (allowed) {
      if (!before) help.textContent = "";
    } else if (!secure) help.textContent = "Open your secure AirControl link to unlock.";
    else help.textContent = "Enable Unlock Mac for this device on your Mac.";
  }
  function resize() {
    const viewport = window.visualViewport;
    const height = viewport?.height ?? innerHeight;
    view.style.setProperty("--lift", Math.max(0, innerHeight - height - (viewport?.offsetTop || 0)) + "px");
    view.style.setProperty("--available", Math.max(0, height - 12) + "px");
  }
  window.visualViewport?.addEventListener("resize", resize);
  window.visualViewport?.addEventListener("scroll", resize);
  view.oncancel = (event) => { event.preventDefault(); close(); };
  $("sharingClose").onclick = () => close();

  function current(s) {
    return active === s && allowed && !document.hidden && s.channel === getChannel() &&
      s.channel.trusted && s.channel.host === s.channel.savedHost && s.origin === s.channel.origin;
  }
  function fail(s, reason = unavailable) {
    if (s === active && !s.verifying) close(reason);
  }
  function verify(s) {
    if (s !== active || s.verifying) return;
    s.verifying = true;
    release(s);
    // The host closes the sharing connection as soon as the lock clears.
    // A closed socket alone could equally mean a network interruption.
    message.textContent = "Checking Mac…";
    s.timer = setTimeout(() => {
      if (s === active) close("Mac still locked. Check sign-in on your Mac.");
    }, 6500);
    s.check = setInterval(() => { if (current(s)) void poll(); }, 550);
    void poll();
  }
  function submit(s) {
    if (!current(s) || !s.submitted || !s.ready || s.sent || s.verifying) return;
    s.sent = true;
    s.credentials = { username: s.account, password: password.value };
    password.value = "";
    clearTimeout(s.timer);
    s.timer = setTimeout(() => fail(s, "Sign-in timed out."), 14000);
    try {
      s.viewer.sendCredentials(s.credentials);
    } catch { fail(s); }
  }
  login.onsubmit = (event) => {
    event.preventDefault();
    const s = active;
    if (!s || !current(s) || s.submitted || !password.value) return;
    if (new TextEncoder().encode(password.value).length > 63) {
      message.textContent = "Mac passwords up to 63 bytes are supported.";
      return;
    }
    s.submitted = true;
    password.disabled = true;
    login.hidden = true;
    message.textContent = "Unlocking…";
    submit(s);
  };
  start.onclick = async () => {
    if (active || !allowed || document.hidden) return;
    const channel = getChannel();
    if (!channel.trusted || channel.savedHost !== channel.host) return;
    const s = active = { channel, origin: channel.origin };
    message.textContent = "";
    login.hidden = false;
    resize();
    view.showModal();
    // Focus synchronously within the tap so iOS opens the keyboard.
    password.focus({ preventScroll: true });
    s.timer = setTimeout(() => fail(s), 14000);
    try {
      const { default: RFB } = await import("@novnc/novnc");
      if (!current(s)) return fail(s);
      class AppleSignIn extends RFB {
        _isSupportedSecurityType(type) { return type === 30; }
      }
      const socket = s.socket = channel.socket("/sharing");
      socket.binaryType = "arraybuffer";
      let request;
      socket.onopen = () => {
        if (!current(s)) return fail(s);
        request = channel.pack("openSharing");
        socket.send(new TextEncoder().encode(request.body));
      };
      socket.onclose = socket.onerror = () => fail(s);
      socket.onmessage = (event) => {
        if (!current(s)) return fail(s);
        try {
          const reply = request && channel.unpack(event.data, request);
          request = null;
          if (!reply?.ok || typeof reply.account !== "string" || !reply.account ||
              new TextEncoder().encode(reply.account).length > 63) return fail(s);
          s.account = reply.account;
          // The library needs a target even for sign-in. Never mount it.
          const viewer = s.viewer = new AppleSignIn(document.createElement("div"), socket, { shared: true });
          viewer.focusOnClick = false;
          viewer.viewOnly = true;
          viewer.addEventListener("credentialsrequired", (event) => {
            if (!current(s) || s.sent || viewer._rfbAuthScheme !== 30 ||
                event.detail.types.join(",") !== "username,password") return fail(s);
            clearTimeout(s.timer);
            s.timer = setTimeout(() => fail(s, "Sign-in timed out."), 65000);
            s.ready = true;
            submit(s);
          });
          viewer.addEventListener("securityfailure", () => fail(s, "Mac sign-in declined. Check your password."));
          viewer.addEventListener("disconnect", () => s.sent ? verify(s) : fail(s));
          viewer.addEventListener("connect", () => {
            if (!current(s) || !s.sent) return fail(s);
            verify(s);
          });
        } catch { fail(s); }
      };
    } catch { fail(s); }
  };
  return { update, close, active: () => !!active };
}
