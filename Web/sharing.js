// Apple Screen Sharing and the macOS Lock Screen are separate sign-ins.
// Only an authenticated console state can restore the normal remote.
export function sharing(getChannel, poll, notice, onControls) {
  const $ = (id) => document.getElementById(id);
  const view = $("sharing"), login = $("sharingLogin"), password = $("sharingPassword");
  const message = $("sharingStatus"), start = $("unlockMac"), help = $("unlockHelp");
  const title = $("sharingTitle"), finish = $("finishSignIn");
  const consoleView = $("consoleSignIn"), preview = $("consolePreview");
  const interrupted = "Screen Sharing ended. Your Mac is still locked.";
  const secure = window.isSecureContext && location.protocol === "https:";
  const unavailable = "Check Screen Sharing on your Mac.";
  let active, allowed = false;
  const display = phoneDisplay();

  function clearFields(s) {
    password.value = "";
    password.disabled = false;
    if (s.credentials) {
      s.credentials.password = s.credentials.username = "";
      s.credentials = undefined;
    }
    s.account = undefined;
  }
  function dismiss(s) {
    clearFields(s);
    clearTimeout(s.timer);
    clearTimeout(s.offer);
    clearInterval(s.check);
    s.interactive = false;
    s.keys?.remove();
    s.keys = undefined;
    preview.replaceChildren();
    login.hidden = finish.hidden = consoleView.hidden = true;
    if (view.open) view.close();
  }
  function close(reason) {
    const s = active;
    if (!s) return;
    active = undefined;
    dismiss(s);
    if (s.controls) {
      display.stop();
      onControls(false);
    }
    const viewer = s.viewer, socket = s.socket;
    s.viewer = s.socket = undefined;
    try { viewer?.disconnect(); } catch {}
    try { socket?.close(); } catch {}
    help.textContent = reason || "";
  }
  function update(state) {
    const before = allowed;
    const granted = secure && state.unlock && state.screenView && state.pointer;
    allowed = !!(granted && state.locked);
    start.hidden = !allowed;
    const s = active;
    if (s) {
      if (!granted || !current(s) || (s.controls && state.locked)) close();
      else if (state.locked === false) {
        if (!s.confirmed) close();
        else if (!s.controls) {
          // Keep Screen Sharing connected only for the foreground remote.
          // The host has stopped relaying display and input in both directions.
          s.controls = true;
          s.viewer.viewOnly = true;
          dismiss(s);
          onControls(true);
          display.start();
        }
      } else if (s.connected && state.signInID === s.id && !s.confirmed) {
        s.confirmed = true;
        // Give a normal console transition a chance to finish without
        // presenting another action. Only show a preview on an explicit tap.
        s.offer = setTimeout(() => {
          if (!current(s) || s.controls || !allowed) return;
          message.textContent = "Screen Sharing connected. macOS still needs you to sign in.";
          finish.hidden = false;
        }, 800);
      }
    }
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
  function disconnect() {
    if (!active?.controls || !current(active)) return;
    close();
    notice("Screen Sharing disconnected.");
    void poll();
  }

  function current(s) {
    return !!s && active === s && !document.hidden && s.channel === getChannel() &&
      s.channel.trusted && s.channel.host === s.channel.savedHost && s.origin === s.channel.origin;
  }
  function fail(s, reason = unavailable) {
    if (s === active) close(reason);
  }
  function connected(s) {
    if (!current(s) || !s.sent || s.connected || !allowed) return fail(s);
    s.connected = true;
    clearFields(s);
    clearTimeout(s.timer);
    message.textContent = "Checking Mac…";
    s.timer = setTimeout(() => fail(s, "Sign-in timed out. Try again."),
      Math.max(0, s.deadline - performance.now()));
    s.check = setInterval(() => { if (current(s) && !s.controls) void poll(); }, 550);
    void poll();
  }
  function live(s) {
    return current(s) && allowed && s.interactive && !s.controls && view.open && !consoleView.hidden;
  }
  // iOS needs a real editable control to bring up the software keyboard.
  // Relay only live user input to the visible, interactive Apple client.
  // Never use the first password, clipboard or remote text commands here.
  finish.onclick = () => {
    const s = active;
    if (!current(s) || !allowed || !s.confirmed || s.interactive || finish.hidden) return;
    finish.hidden = true;
    title.textContent = "Mac Lock Screen";
    message.textContent = "Tap the password field on the Mac, then type.";
    consoleView.hidden = false;
    preview.replaceChildren(s.target);
    s.viewer.scaleViewport = true;
    s.viewer.viewOnly = false;
    s.interactive = true;
    const keys = s.keys = document.createElement("input");
    keys.type = "password";
    keys.id = "consoleKeys";
    keys.placeholder = "Keyboard";
    keys.enterKeyHint = "go";
    keys.autocomplete = keys.autocapitalize = "off";
    keys.setAttribute("aria-label", "Type directly on the Mac Lock Screen");
    $("consoleKeyboard").append(keys);
    keys.onbeforeinput = (event) => {
      event.preventDefault();
      if (!event.isTrusted || !live(s)) return;
      if (event.inputType === "deleteContentBackward") s.viewer.sendKey(0xff08, "Backspace");
      if (event.inputType !== "insertText" || !event.data || [...event.data].length !== 1) return;
      const code = event.data.codePointAt(0);
      s.viewer.sendKey(code <= 255 ? code : 0x1000000 + code);
    };
    keys.oninput = () => { keys.value = ""; };
    keys.onkeydown = (event) => {
      if (!event.isTrusted || !live(s) || !["Enter", "Backspace"].includes(event.key)) return;
      event.preventDefault();
      s.viewer.sendKey(event.key === "Enter" ? 0xff0d : 0xff08, event.key);
    };
    keys.focus({ preventScroll: true });
    resize();
  };
  $("consoleReturn").onclick = (event) => {
    if (event.isTrusted && live(active)) active.viewer.sendKey(0xff0d, "Enter");
  };
  preview.addEventListener("touchend", (event) => {
    if (event.isTrusted && live(active)) active.keys.focus({ preventScroll: true });
  }, { capture: true, passive: true });
  function submit(s) {
    if (!current(s) || !allowed || !s.submitted || !s.ready || s.sent) return;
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
    if (!current(s) || !allowed || s.submitted || !password.value) return;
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
    const s = active = { channel, origin: channel.origin, deadline: performance.now() + 88000 };
    title.textContent = "Unlock Mac";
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
          if (!reply?.ok || typeof reply.signInID !== "string" || !reply.signInID ||
              typeof reply.account !== "string" || !reply.account ||
              new TextEncoder().encode(reply.account).length > 63) return fail(s);
          s.id = reply.signInID;
          s.account = reply.account;
          s.target = document.createElement("div");
          const viewer = s.viewer = new AppleSignIn(s.target, socket, { shared: true });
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
          viewer.addEventListener("disconnect", () => {
            if (s !== active) return;
            if (s.controls) notice("Screen Sharing ended.");
            close(s.controls ? "" : s.sent ? interrupted : unavailable);
            void poll();
          });
          viewer.addEventListener("connect", () => connected(s));
        } catch { fail(s); }
      };
    } catch { fail(s); }
  };
  function pollFields() {
    return current(active) && active.connected ? { signInID: active.id } : {};
  }
  return {
    update, close, pollFields, disconnect, display,
    active: () => !!active, inControl: () => !!active?.controls,
  };
}

// The phone's screen can sleep even with a live connection. Only request
// a visible-page wake lock if the user opted in, never on the Lock Screen.
function phoneDisplay() {
  const key = "aircontrol.keepPhoneAwake";
  let preferred = false, foreground = false, request, control, status;
  try { preferred = localStorage.getItem(key) === "1"; } catch {}
  const supported = !!navigator.wakeLock?.request;
  function refresh() {
    if (!control?.isConnected) return;
    control.checked = preferred;
    status.hidden = !preferred || !!request;
  }
  function release() {
    const previous = request;
    request = undefined;
    previous?.lock?.release().catch(() => {});
  }
  async function acquire() {
    if (!supported || !foreground || !preferred || request || document.hidden) return;
    const pending = request = {};
    const lost = () => {
      if (request !== pending) return;
      request = undefined;
      refresh();
    };
    try {
      const lock = await navigator.wakeLock.request("screen");
      if (pending !== request || document.hidden) {
        lost();
        await lock.release();
        return;
      }
      pending.lock = lock;
      if (lock.released) lost();
      else lock.addEventListener("release", lost, { once: true });
    } catch { lost(); }
  }
  return {
    supported,
    start() {
      foreground = true;
      void acquire();
    },
    stop() {
      foreground = false;
      control = status = undefined;
      release();
    },
    bind(input, warning) {
      control = input;
      status = warning;
      refresh();
      input.onchange = () => {
        if (!foreground || input !== control || !input.isConnected) return;
        preferred = input.checked;
        try { localStorage.setItem(key, preferred ? "1" : "0"); } catch {}
        if (preferred) void acquire();
        else release();
        refresh();
      };
    },
  };
}
