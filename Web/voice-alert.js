// Reuse the context unlocked by the Speak tap. Callers stop forwarding
// mic audio before playing a warning.
let cancelTone;
export function silenceWarning() {
  cancelTone?.();
}

export function warnInterrupted(context, haptics, keepContext = false) {
  if (haptics && !document.hidden) {
    try {
      navigator.vibrate?.([90, 65, 150]);
    } catch {}
  }
  // A suspended PWA cannot reliably finish a sound. Ask the Mac instead.
  if (document.hidden || context?.state !== "running") return false;
  silenceWarning();
  try {
    const start = context.currentTime;
    const note = (offset, frequency, duration) => {
      const oscillator = context.createOscillator();
      const envelope = context.createGain();
      const at = start + offset;
      oscillator.frequency.value = frequency;
      envelope.gain.setValueAtTime(0, at);
      envelope.gain.linearRampToValueAtTime(0.27, at + 0.009);
      envelope.gain.exponentialRampToValueAtTime(0.001, at + duration);
      oscillator.connect(envelope).connect(context.destination);
      oscillator.start(at);
      oscillator.stop(at + duration);
      return oscillator;
    };
    const first = note(0, 880, 0.16);
    const last = note(0.17, 554, 0.26);
    const close = () => {
      clearTimeout(timeout);
      last.onended = null;
      if (cancelTone === close) cancelTone = undefined;
      if (keepContext) {
        first.stop();
        last.stop();
      } else if (context.state !== "closed") void context.close().catch(() => {});
    };
    // onended may never arrive if the phone locks during the warning.
    const timeout = setTimeout(close, 950);
    last.onended = cancelTone = close;
    return true;
  } catch {
    return false;
  }
}
