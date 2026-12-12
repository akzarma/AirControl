// Only animate a fresh, confirmed playing session. The Mac validates the
// timeline's identity again on release, before moving the playhead.
export function timeline(send) {
  const $ = (id) => document.getElementById(id);
  const bar = $("scrubber"),
    field = $("seek");
  let active, held, pending, interval;
  function time(seconds) {
    const n = Math.max(0, Math.floor(seconds)),
      hours = Math.floor(n / 3600);
    const pad = (v) => String(v).padStart(2, "0");
    return (
      (hours ? hours + ":" : "") +
      (hours ? pad(Math.floor(n / 60) % 60) : Math.floor(n / 60)) +
      ":" +
      pad(n % 60)
    );
  }
  function render(position) {
    field.value = String(Math.floor(position));
    field.style.setProperty("--fill", (position / active.duration) * 100 + "%");
    $("elapsed").textContent = time(position);
    $("remaining").textContent = "−" + time(active.duration - Math.floor(position));
    field.setAttribute("aria-valuetext", time(position) + " of " + time(active.duration));
  }
  function clear() {
    active = held = pending = undefined;
    clearInterval(interval);
    interval = undefined;
    bar.hidden = true;
  }
  function tick() {
    if (!active) return;
    const elapsed = (performance.now() - active.at) / 1000;
    if (elapsed > 5 || document.hidden) return clear();
    if (held || pending) return;
    const position = active.position + elapsed * active.rate;
    if (position >= active.duration) return clear();
    render(position);
  }
  function update(state) {
    const item = state.playback;
    if (
      !state.permission ||
      state.locked ||
      !item?.id ||
      !Number.isFinite(item.duration) ||
      !Number.isFinite(item.position) ||
      !(
        item.duration > 1 &&
        item.position >= 0 &&
        item.position < item.duration &&
        item.rate > 0 &&
        item.rate <= 5
      )
    )
      return clear();
    if (active?.id !== item.id) clear();
    active = { ...item, at: performance.now() };
    field.max = String(Math.floor(item.duration));
    bar.hidden = false;
    if (!interval) interval = setInterval(tick, 250);
    tick();
  }
  field.onpointerdown = () => {
    held = active?.id;
  };
  field.oninput = () => {
    if (!active || pending) return;
    held ||= active.id;
    render(Number(field.value));
  };
  field.onchange = async () => {
    if (!held || held !== active?.id || pending) return;
    const target = held;
    held = undefined;
    pending = target;
    await send("seek", { value: Number(field.value), target });
    if (pending === target) pending = undefined;
    tick();
  };
  field.onpointerup = () => {
    // A tap at the existing playhead emits no change.
    setTimeout(() => {
      held = undefined;
      tick();
    }, 0);
  };
  field.onpointercancel = field.onblur = () => {
    held = undefined;
    tick();
  };
  return { update, clear, visible: () => !bar.hidden };
}
