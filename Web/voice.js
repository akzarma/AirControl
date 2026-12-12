export function microphone(box, model, channel, send) {
  const secure = location.protocol === "https:" && window.isSecureContext;
  const view = document.createElement("div");
  view.className = "voicePanel";
  view.innerHTML =
    '<div class="voiceApp">Wispr Flow on Mac</div>' +
    '<button id="talk" aria-label="Start dictation"><svg><use href="#i-mic"/></svg></button>' +
    '<div id="voiceState" role="status"></div><p id="voiceDescription"></p>' +
    '<div class="voiceActions" role="group" aria-label="Edit on Mac">' +
    '<button data-edit="selectAll">Select All</button><button data-edit="clearAll">Clear All</button>' +
    '<button data-edit="pasteLast">Paste Last Dictation</button><button data-edit="return">Return <span aria-hidden="true">↵</span></button></div>' +
    '<button class="primary" id="micReady" hidden>I selected AirControl Mic</button>' +
    '<details class="micHelp"><summary>Voice setup</summary><ol>' +
    "<li>Install and open Wispr Flow on your Mac. Set Push to talk to Fn.</li>" +
    "<li>In AirControl on the Mac, choose Voice. Follow the certificate steps and pair the secure remote.</li>" +
    "<li>AirControl switches the input in Flow during dictation and then switches it back.</li>" +
    "<li>If asked, use Flow’s Microphone menu to choose AirControl Mic (Virtual).</li>" +
    "<li>Click a text field on your Mac. Tap the mic, speak when ready and tap Stop to insert.</li></ol></details>";
  box.append(view);
  const button = view.querySelector("#talk"),
    status = view.querySelector("#voiceState");
  const description = view.querySelector("#voiceDescription"),
    help = view.querySelector(".micHelp");
  const normal = "Tap to speak";
  const ready = "Choose a text field on your Mac. Wispr Flow processes your voice and inserts the result.";
  function say(title, note) {
    status.textContent = title;
    description.textContent = note;
  }
  const check = view.querySelector("#micReady");
  const actions = [...view.querySelectorAll("[data-edit]")];
  const clear = view.querySelector('[data-edit="clearAll"]');
  let pending,
    cancelTimer,
    busy = false,
    run,
    disposed = false,
    manual = false;
  function blockEdits(lock) {
    for (const action of actions) action.disabled = lock;
  }
  function cancelClear() {
    clearTimeout(cancelTimer);
    pending = undefined;
    clear.classList.remove("armed");
    clear.textContent = "Clear All";
  }
  for (const action of actions)
    action.onclick = async () => {
      if (disposed || run || busy || document.hidden) return;
      const special = action.dataset.edit;
      const second = special === "clearAll" && pending;
      cancelClear();
      busy = true;
      blockEdits(true);
      try {
        const dest = await send("keyboardTarget");
        if (disposed || document.hidden) return;
        if (!dest?.target || !dest.editable)
          return say("Choose a text field", dest?.error || "Click a text field on the Mac and try again.");
        if (second && second.target !== dest.target)
          return say("Clear canceled", "The active field changed. No text was cleared.");
        const answer = await send("type", {
          special,
          target: dest.target,
          ...(second ? { confirmation: second.code } : {}),
        });
        if (disposed) return;
        if (answer?.confirmation && special === "clearAll") {
          pending = { target: dest.target, code: answer.confirmation };
          clear.textContent = "Tap to Clear";
          clear.classList.add("armed");
          say("Clear all text?", "Tap again to clear the current field in " + dest.targetName + ".");
          cancelTimer = setTimeout(() => {
            cancelClear();
            say("Clear canceled", "No text was cleared.");
          }, 3700);
        } else if (answer?.ok) {
          say(
            {
              selectAll: "Select All sent",
              clearAll: "Field cleared",
              pasteLast: "Paste requested",
              return: "Return sent",
            }[special],
            special === "pasteLast"
              ? "Flow uses Control–Command–V. Check the last transcript on your Mac."
              : "Sent to " + dest.targetName + ".",
          );
        } else say("Check your Mac", answer?.error || "Couldn’t confirm the action.");
      } finally {
        busy = false;
        blockEdits(false);
      }
    };
  if (!secure || !model.voiceEnabled || !navigator.mediaDevices?.getUserMedia || !window.AudioWorkletNode) {
    button.disabled = true;
    say(
      !secure || !model.voiceEnabled ? "Set up Voice on your Mac" : "Microphone unavailable",
      !secure || !model.voiceEnabled
        ? "Open AirControl on your Mac and choose Voice to pair the secure remote."
        : "Open the secure remote in Safari and allow microphone access.",
    );
    help.open = true;
    return () => {
      disposed = true;
      cancelClear();
    };
  }
  if (!model.flowRunning)
    say("Open Wispr Flow", "Wispr Flow must be installed and running on the Mac. Tap the mic when ready.");
  else say(normal, ready);

  check.onclick = () => {
    if (disposed || run || busy) return;
    check.hidden = true;
    manual = true;
    say(normal, ready);
  };
  function release(r) {
    clearTimeout(r.timeout);
    clearInterval(r.monitor);
    if (r.node) {
      r.node.port.onmessage = null;
      r.node.disconnect();
    }
    r.input?.disconnect();
    for (const track of r.stream?.getTracks() || []) track.stop();
    if (r.context && r.context.state !== "closed") void r.context.close().catch(() => {});
  }
  function reset(title = normal, note = ready) {
    const r = run;
    run = undefined;
    if (r) {
      release(r);
      r.socket?.close();
    }
    blockEdits(false);
    button.classList.remove("listening", "preparing");
    button.setAttribute("aria-label", "Start dictation");
    button.querySelector("use").setAttribute("href", "#i-mic");
    button.disabled = false;
    say(title, note);
  }
  function push(r, op, extra) {
    if (r.socket?.readyState !== WebSocket.OPEN) return false;
    const packet = channel.pack(op, extra);
    r.waiting.push({ nonce: packet.nonce, key: packet.key, op, at: performance.now() });
    r.socket.send(new TextEncoder().encode(packet.body));
    return true;
  }
  function finish() {
    const r = run;
    if (!r || r.finishing) return;
    r.finishing = true;
    release(r);
    if (!r.accepted || !push(r, "voiceEnd")) return reset();
    button.disabled = true;
    say("Finishing…", "Waiting for the Mac.");
    r.timeout = setTimeout(() => {
      if (run === r) reset("Connection lost", "Check the Mac before trying again.");
    }, 1600);
  }
  async function begin() {
    if (busy || run || disposed || document.hidden || button.disabled) return;
    cancelClear();
    check.hidden = true;
    blockEdits(true);
    help.open = false;
    const r = (run = { waiting: [], accepted: false, live: false });
    button.setAttribute("aria-label", "Stop dictation");
    button.querySelector("use").setAttribute("href", "#i-stop");
    button.classList.add("preparing");
    say("Connecting…", "Allow the microphone if asked.");
    try {
      // Start permission and the audio context from the direct user gesture.
      const ctx = (r.context = new AudioContext({ latencyHint: "interactive" }));
      const version = document.querySelector('meta[name="aircontrol-revision"]').content;
      const mic = navigator.mediaDevices
        .getUserMedia({
          audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true },
          video: false,
        })
        .then((stream) => {
          if (run !== r) {
            stream.getTracks().forEach((t) => t.stop());
            return;
          }
          r.stream = stream;
          stream.getAudioTracks()[0].onended = () => {
            if (run === r) reset("Microphone stopped", ready);
          };
        });
      r.timeout = setTimeout(() => {
        if (run === r)
          reset("Still waiting for the mic", "Allow microphone access in Safari, then tap to try again.");
      }, 30000);
      const [target] = await Promise.all([
        send("keyboardTarget"),
        mic,
        ctx.resume(),
        ctx.audioWorklet.addModule("/mic-worklet.js?v=" + version),
      ]);
      if (run !== r) return;
      if (!target?.target || target.editable === false)
        return reset(
          "Choose a text field",
          target?.error || "Click a regular text field on the Mac and tap the mic again.",
        );
      if (document.hidden) return reset();
      r.input = ctx.createMediaStreamSource(r.stream);
      r.node = new AudioWorkletNode(ctx, "aircontrol-input", {
        numberOfInputs: 1,
        numberOfOutputs: 1,
        outputChannelCount: [1],
        channelCount: 1,
        channelCountMode: "explicit",
      });
      r.node.onprocessorerror = () => {
        if (run === r) reset("Audio stopped", "Tap the mic to retry.");
      };
      const ws = (r.socket = new WebSocket("wss://" + location.host + "/voice"));
      ws.binaryType = "arraybuffer";
      const fail = () => {
        if (run === r) reset("Voice disconnected", "Check your Mac and tap the mic again.");
      };
      ws.onopen = () => {
        if (run !== r) {
          ws.close();
          return;
        }
        say("Starting Wispr Flow…", "Wait for the red microphone.");
        push(r, "voiceStart", { target: target.target, ...(manual ? { confirmation: "manualInput" } : {}) });
        manual = false;
      };
      ws.onclose = ws.onerror = fail;
      clearTimeout(r.timeout);
      r.timeout = setTimeout(fail, 4500);
      ws.onmessage = ({ data }) => {
        if (run !== r) return;
        const request = r.waiting.shift();
        let reply;
        try {
          reply = channel.unpack(data, request);
        } catch {
          return fail();
        }
        if (reply.error) {
          reset("Voice stopped", reply.error);
          if (reply.manualInput || reply.checkInput) {
            check.hidden = false;
            say(
              "Check Wispr Flow",
              reply.error + " You can also select AirControl Mic (Virtual) manually in Flow.",
            );
          }
          return;
        }
        if (request.op === "voiceEnd") {
          clearTimeout(r.timeout);
          r.timeout = setTimeout(() => {
            if (run === r) reset("Stopped", "Check the text on your Mac. Tap to dictate again.");
          }, 125);
          return;
        }
        if (r.finishing) return;
        if (request.op === "voiceStart") {
          r.accepted = true;
          r.input.connect(r.node);
          r.node.connect(ctx.destination);
          r.monitor = setInterval(() => {
            if (r.waiting.length && performance.now() - r.waiting[0].at > 850) fail();
            else if (r.since && performance.now() - r.since > 117000) finish();
          }, 200);
        }
        if (reply.listening && !r.live) {
          clearTimeout(r.timeout);
          r.live = true;
          r.since = performance.now();
          button.classList.remove("preparing");
          button.classList.add("listening");
          say("Listening…", "Speaking into " + target.targetName + " · Tap to stop");
        }
      };
      r.node.port.onmessage = ({ data }) => {
        if (run !== r || r.finishing || !r.accepted) return;
        if (document.hidden) return finish();
        if (r.live) button.style.setProperty("--peak", Math.min(1, data.peak * 4).toFixed(2));
        if (r.waiting.length >= 6 || ws.bufferedAmount > 8000) return;
        const pcm = r.live ? new Uint8Array(data.pcm) : new Uint8Array(data.pcm.byteLength);
        push(r, "voiceAudio", { audio: btoa(String.fromCharCode(...pcm)) });
      };
    } catch (error) {
      if (run !== r) return;
      if (["NotAllowedError", "PermissionDeniedError", "SecurityError", "AbortError"].includes(error.name)) {
        reset(
          "Tap to try again",
          "Tap the mic again and choose Allow. If iOS stopped asking, open this address in Safari. In Page Menu → Website Settings → Microphone, choose Ask or Allow, then reopen the remote.",
        );
        button.setAttribute("aria-label", "Retry microphone access");
      } else
        reset(
          "Microphone unavailable",
          "Check your audio input and the secure connection, then tap to retry.",
        );
    }
  }
  button.onclick = () => (run ? finish() : void begin());
  return () => {
    disposed = true;
    cancelClear();
    reset();
  };
}
