import { silenceWarning, warnInterrupted } from "./voice-alert.js";
import { voiceSetup } from "./voice-setup.js";

const normal = "Tap to speak";
const ready = "Click a text field on your Mac.";
const secure = location.protocol === "https:" && window.isSecureContext;
const supportsMic = () => !!(navigator.mediaDevices?.getUserMedia && window.AudioWorkletNode);
export function canDictate(model) {
  return (
    secure &&
    supportsMic() &&
    model.voiceEnabled &&
    model.flowRunning &&
    model.permission &&
    model.pointer &&
    !model.locked
  );
}

export function microphone(box, model, channel, send, direct = false) {
  if (location.protocol === "http:" && model.voiceEnabled && model.voiceHost) {
    return voiceSetup(box, model.voiceHost, null, null, channel.host);
  }
  const view = document.createElement("div");
  view.className = "voicePanel";
  view.innerHTML =
    '<div class="voiceApp">Wispr Flow on Mac</div>' +
    '<button id="talk" aria-label="Start dictation"><svg><use href="#i-mic"/></svg></button>' +
    '<div id="voiceState" role="status"></div><p id="voiceDescription"></p>' +
    '<div class="voiceActions" role="group" aria-label="Edit on Mac">' +
    '<button data-edit="selectAll">Select All</button><button data-edit="clearAll">Clear All</button>' +
    '<button data-edit="pasteLast">Paste Last Dictation</button><button data-edit="return">Return <span aria-hidden="true">↵</span></button></div>' +
    '<button class="primary" id="micReady" hidden>I selected AirControl Mic</button>';
  box.append(view);
  const button = view.querySelector("#talk"),
    status = view.querySelector("#voiceState");
  const description = view.querySelector("#voiceDescription");
  function say(title, note, interrupted = false) {
    view.classList.toggle("interrupted", interrupted);
    status.setAttribute("aria-live", interrupted ? "assertive" : "polite");
    status.textContent = title;
    description.textContent = note;
  }
  const check = view.querySelector("#micReady");
  const actions = [...view.querySelectorAll("[data-edit]")];
  const clear = view.querySelector('[data-edit="clearAll"]');
  let pending,
    cancelTimer,
    busy = false,
    speech,
    disposed = false,
    manual = false;
  function setEditButtons(lock) {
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
      if (disposed || speech?.active() || busy || document.hidden) return;
      const special = action.dataset.edit;
      const second = special === "clearAll" && pending;
      cancelClear();
      busy = true;
      setEditButtons(true);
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
              ? "Check your Mac for the last dictation."
              : "Sent to " + dest.targetName + ".",
          );
        } else say("Check your Mac", answer?.error || "Couldn’t confirm the action.");
      } finally {
        busy = false;
        setEditButtons(false);
      }
    };
  if (!secure || !model.voiceEnabled || !supportsMic()) {
    button.disabled = true;
    say(
      !model.voiceEnabled ? "Set up Voice on your Mac" : "Microphone unavailable",
      !model.voiceEnabled
        ? "AirControl → Voice → Enable Voice."
        : "Check microphone access on this iPhone, then reopen the secure AirControl icon.",
    );
    return () => {
      disposed = true;
      cancelClear();
    };
  }
  if (!model.flowRunning) say("Open Wispr Flow", "Open Flow on your Mac. Set Push to talk to Fn.");
  else say(normal, ready);

  check.onclick = () => {
    if (disposed || speech?.active() || busy) return;
    check.hidden = true;
    manual = true;
    say(normal, ready);
  };
  speech = dictation(button, channel, send, {
    say,
    blockEdits(lock) {
      if (lock) {
        cancelClear();
        check.hidden = true;
      }
      setEditButtons(lock);
    },
    needsInput: () => {
      check.hidden = false;
    },
    takeManual() {
      const use = manual;
      manual = false;
      return use;
    },
  });
  button.onclick = () => {
    if (!busy) speech.toggle();
  };
  // Request access in the original trusted tap, before any network work.
  if (direct && canDictate(model)) speech.toggle();
  return (forced = false) => {
    disposed = true;
    cancelClear();
    const warned = view.classList.contains("interrupted");
    return speech.dispose(forced) || (forced && warned);
  };
}

// The voice sheet and Screen View use the same mic lifecycle. Each instance
// owns its audio tracks and socket, including a pending permission request.
export function dictation(button, channel, send, { say, blockEdits, needsInput, takeManual, skydive = false }) {
  let run,
    disposed = false;
  const startLabel = button.getAttribute("aria-label");
  const startIcon = button.querySelector("use").getAttribute("href");
  function release(r, interrupted = false) {
    r.awake?.release().catch(() => {});
    clearTimeout(r.timeout);
    clearInterval(r.monitor);
    if (r.node) {
      r.node.onprocessorerror = null;
      r.node.port.onmessage = null;
      r.node.disconnect();
    }
    r.input?.disconnect();
    for (const track of r.stream?.getTracks() || []) {
      track.onended = null;
      track.stop();
    }
    const context = r.context;
    r.context = undefined;
    if (interrupted) {
      const played = warnInterrupted(context, channel.haptics);
      // If the phone is suspended, request a system alert on this session's
      // Mac before closing. A broken link must never prevent local cleanup.
      try {
        push(r, "voiceEnd", played ? {} : { confirmation: "interrupted" });
      } catch {}
      if (played) return; // The last note closes the context.
    }
    if (context && context.state !== "closed") void context.close().catch(() => {});
  }
  function reset(title = normal, note = ready) {
    const r = run;
    // Only a session that reached Listening can be interrupted. Clear run
    // before cleanup so simultaneous track and socket errors warn only once.
    const interrupted = !!((r?.live || r?.hadLive) && !r.finishing);
    run = undefined;
    if (r) {
      release(r, interrupted);
      r.socket?.close();
    }
    button.classList.remove("listening", "preparing");
    button.setAttribute("aria-label", startLabel);
    button.querySelector("use").setAttribute("href", startIcon);
    button.disabled = false;
    blockEdits(false);
    if (!disposed) say(interrupted ? (skydive ? "Skydive mic stopped" : "Dictation stopped") : title, note, interrupted);
  }
  function push(r, op, extra) {
    if (r.socket?.readyState !== WebSocket.OPEN) return false;
    const packet = channel.pack(op, extra);
    r.waiting.push({ nonce: packet.nonce, key: packet.key, op, at: performance.now() });
    r.socket.send(new TextEncoder().encode(packet.body));
    return true;
  }
  function sendAudio(r, bytes) {
    return push(r, "voiceAudio", { audio: btoa(String.fromCharCode(...bytes)) });
  }
  function finish() {
    const r = run;
    if (!r || r.finishing) return;
    r.finishing = true;
    if (skydive && r.live && r.audioSize) sendAudio(r, r.audio.subarray(0, r.audioSize));
    release(r);
    if (!r.accepted || !push(r, "voiceEnd")) return skydive ? reset("Mic off", "") : reset();
    button.disabled = true;
    say("Finishing…", "Waiting for the Mac.");
    r.timeout = setTimeout(() => {
      if (run === r) reset("Connection lost", "Check the Mac before trying again.");
    }, 1600);
  }
  async function begin() {
    if (run || disposed || document.hidden || button.disabled) return;
    silenceWarning();
    const r = (run = { waiting: [], accepted: false, live: false, audioSize: 0 });
    const origin = channel.origin, replyKey = channel.incoming;
    blockEdits(true);
    button.setAttribute("aria-label", skydive ? "Stop Skydive mic" : "Stop dictation");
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
          r.track = stream.getAudioTracks()[0];
          r.track.onended = () => {
            if (run === r) reset("Microphone stopped", "Mic disconnected. Tap to retry.");
          };
        });
      r.timeout = setTimeout(() => {
        if (run === r) reset("Still waiting for the mic", "Allow microphone access, then tap to try again.");
      }, 30000);
      const [target] = await Promise.all([
        skydive ? null : send("keyboardTarget"),
        mic,
        ctx.resume(),
        ctx.audioWorklet.addModule("/mic-worklet.js?v=" + version),
      ]);
      if (run !== r) return;
      if (!skydive && (!target?.target || target.editable === false))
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
      function warnAudioGap() {
        if (!r.live || performance.now() < (r.nextGapNotice || 0)) return;
        r.nextGapNotice = performance.now() + 2000;
        say("Skydive audio interrupted briefly", "");
      }
      function recover(reason) {
        if (run !== r) return;
        if (!skydive || !r.hadLive || r.finishing || document.hidden ||
            !r.track || r.track.readyState !== "live" || channel.origin !== origin || channel.incoming !== replyKey)
          return reset("Voice disconnected", "Check your Mac and tap the mic again.");
        const starting = !r.recoveryDeadline;
        if (starting) console.debug("AirControl Skydive reconnect:", reason);
        r.recoveryDeadline ??= performance.now() + 3600;
        if (performance.now() >= r.recoveryDeadline)
          return reset("Voice disconnected", "Audio connection lost. Tap to retry.");

        // Preserve the foreground microphone grant, but never replay audio
        // recorded while its route was unavailable.
        clearTimeout(r.timeout);
        clearInterval(r.monitor);
        const old = r.socket;
        r.socket = undefined;
        old?.close();
        r.waiting.length = r.audioSize = 0;
        r.accepted = r.live = false;
        button.classList.remove("listening");
        button.classList.add("preparing");
        say("Reconnecting Skydive mic…", "");
        if (starting) warnInterrupted(r.context, channel.haptics, true);
        r.timeout = setTimeout(connectVoice, starting ? 500 : 400);
      }
      function connectVoice() {
        if (run !== r || r.finishing) return;
        if (r.recoveryDeadline && (document.hidden || performance.now() >= r.recoveryDeadline ||
            channel.origin !== origin || channel.incoming !== replyKey))
          return reset("Voice disconnected", "Audio connection lost. Tap to retry.");
        let ws;
        try {
          ws = r.socket = channel.socket("/voice");
        } catch {
          return recover("socket could not open");
        }
        ws.binaryType = "arraybuffer";
        const currentSocket = () => run === r && r.socket === ws;
        const fail = (reason = "socket closed") => {
          if (currentSocket()) recover(reason);
        };
        ws.onopen = () => {
          if (!currentSocket()) {
            ws.close();
            return;
          }
          say(skydive ? "Connecting to Skydive…" : "Starting Wispr Flow…", "Wait for the red microphone.");
          push(r, "voiceStart", skydive ? { voiceMode: "skydive" } : {
            target: target.target,
            ...(takeManual?.() ? { confirmation: "manualInput" } : {}),
          });
        };
        ws.onclose = ws.onerror = () => fail();
        clearTimeout(r.timeout);
        r.timeout = setTimeout(fail, r.recoveryDeadline
          ? Math.max(1, r.recoveryDeadline - performance.now()) : skydive ? 6500 : 4500);
        ws.onmessage = ({ data }) => {
          if (!currentSocket()) return;
          const request = r.waiting.shift();
          let reply;
          try {
            reply = channel.unpack(data, request);
            r.lastReply = performance.now();
          } catch {
            return fail("audio reply could not be verified");
          }
          if (reply.error) {
            if (skydive && r.hadLive && (reply.voiceBusy || reply.voiceRetry)) return recover("Mac input busy");
            reset(
              "Voice stopped",
              r.live && reply.checkInput ? "Flow stopped listening. Tap the mic to retry." : reply.error,
            );
            if (!r.live && needsInput && (reply.manualInput || reply.checkInput)) {
              needsInput();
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
              if (run === r) reset("Stopped", skydive ? "Phone mic off. Skydive may still hear your Mac." : "Tap to dictate again.");
            }, skydive ? Math.min(500, Math.max(125, (reply.drainMs || 0) + 35)) : 125);
            return;
          }
          if (r.finishing) return;
          if (request.op === "voiceStart") {
            if (skydive && reply.voiceMode !== "skydive") return reset("Update AirControl", "Update AirControl on your Mac.");
            if (skydive) {
              // An older Mac accepts one 480-byte block per packet.
              const blocks = reply.audioBlocks === 4 ? 4 : 1;
              r.audio = new Uint8Array(480 * blocks);
              r.replyLimit = blocks === 4 ? 16 : 36;
            }
            r.accepted = true;
            if (!r.connectedAudio) {
              r.input.connect(r.node);
              r.node.connect(ctx.destination);
              r.connectedAudio = true;
            }
            r.lastAudio = performance.now();
            r.monitor = setInterval(() => {
              if (run !== r || r.finishing) return;
              const now = performance.now();
              if (r.waiting.length && now - r.waiting[0].at > (skydive ? 1150 : 850))
                return fail("audio replies stopped");
              if (r.track.readyState === "ended" || now - r.lastAudio > 850)
                return reset("Audio stopped", "Mic interrupted. Tap the mic to retry.");
              if (!skydive && r.live && now - r.since >= 117000)
                reset("Time limit reached", "Time limit reached. Tap the mic to continue.");
            }, 150);
          }
          if (skydive && reply.audioGap) warnAudioGap();
          if (r.live && reply.listening === false)
            return reset("Voice stopped", skydive ? "Check Skydive on the Mac." : "Flow stopped listening. Tap the mic to retry.");
          if (reply.listening && !r.live) {
            clearTimeout(r.timeout);
            r.live = true;
            r.hadLive = true;
            r.recoveryDeadline = undefined;
            r.since = performance.now();
            button.classList.remove("preparing");
            button.classList.add("listening");
            if (skydive) {
              say("Skydive mic on", "Tap to stop");
              if (!r.awake) navigator.wakeLock?.request("screen").then((lock) => {
                if (run === r && !r.finishing && !document.hidden) r.awake = lock;
                else return lock.release();
              }).catch(() => {});
            } else say("Listening…", "Speaking into " + target.targetName + " · Tap to stop");
          }
        };
      }
      r.node.port.onmessage = ({ data }) => {
        if (run !== r || r.finishing || !r.accepted) return;
        const ws = r.socket;
        if (document.hidden) return reset("Voice stopped", "Keep AirControl open while speaking.");
        if (r.live) button.style.setProperty("--peak", Math.min(1, data.peak * 4).toFixed(2));
        const pcm = r.live ? new Uint8Array(data.pcm) : new Uint8Array(data.pcm.byteLength);
        if (skydive) {
          r.audio.set(pcm, r.audioSize);
          r.audioSize += pcm.length;
          if (r.audioSize < r.audio.length) return;
          r.audioSize = 0;
          // A full reply window can be temporary. Keep the existing socket
          // and let its reply watchdog distinguish congestion from an outage.
          if (!r.track.muted && ctx.state === "running") r.lastAudio = performance.now();
          if (r.waiting.length >= r.replyLimit || ws.bufferedAmount > 32768) return warnAudioGap();
          sendAudio(r, r.audio);
        } else {
          if (r.waiting.length >= 6 || ws.bufferedAmount > 8000) return;
          if (sendAudio(r, pcm) && !r.track.muted && ctx.state === "running") r.lastAudio = performance.now();
        }
      };
      connectVoice();
    } catch (error) {
      if (run !== r) return;
      if (["NotAllowedError", "PermissionDeniedError", "SecurityError", "AbortError"].includes(error.name)) {
        reset(
          "Tap to try again",
          navigator.standalone || matchMedia("(display-mode: standalone)").matches
            ? "Tap the mic and choose Allow. If blocked, check microphone access for AirControl in iPhone Settings."
            : "Tap again and allow access. Still blocked? Safari → Website Settings → Microphone → Allow.",
        );
        button.setAttribute("aria-label", "Retry microphone access");
      } else
        reset(
          "Microphone unavailable",
          "Check your audio input and the secure connection, then tap to retry.",
        );
    }
  }
  return {
    active: () => !!run,
    healthy: () => !!run?.live && performance.now() - run.lastReply < 1500,
    toggle() {
      if (run) finish();
      else void begin();
    },
    dispose(forced = false) {
      disposed = true;
      const interrupted = !!(forced && run?.live && !run.finishing);
      if (run && !forced) run.finishing = true;
      reset();
      return interrupted;
    },
  };
}
