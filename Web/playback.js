// Only animate a fresh, confirmed playing session. The Mac validates the
// timeline's identity again on release, before moving the playhead.
export function timeline(send) {
  const $ = (id) => document.getElementById(id);
  const bar = $("scrubber"),
    field = $("seek");
  let active, held, pending, interval, pointer;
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
    active = held = pending = pointer = undefined;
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
  // Mobile WebKit can finish a tap on the range track without a native
  // change event. Preview taps and drags ourselves and commit once on lift.
  function preview(event) {
    const rect = field.getBoundingClientRect();
    const fraction = Math.min(1, Math.max(0, (event.clientX - rect.left) / rect.width));
    render(Math.round(fraction * Number(field.max)));
  }
  async function commit() {
    if (!held || held !== active?.id || pending) return;
    const target = held;
    held = undefined;
    pending = target;
    try {
      await send("seek", { value: Number(field.value), target });
    } finally {
      if (pending === target) pending = undefined;
      tick();
    }
  }
  // Let the surrounding hit area capture the gesture. On WebKit the native
  // range widget can issue pointercancel before the finger has lifted.
  bar.onpointerdown = (event) => {
    event.preventDefault();
    if (!active || pending || !event.isPrimary || event.button !== 0) return;
    pointer = event.pointerId;
    held = active.id;
    bar.setPointerCapture(pointer);
    preview(event);
  };
  bar.onpointermove = (event) => {
    if (event.pointerId === pointer) preview(event);
  };
  bar.onpointerup = (event) => {
    if (event.pointerId !== pointer) return;
    preview(event);
    pointer = undefined;
    void commit();
  };
  bar.onpointercancel =
    bar.onlostpointercapture =
    field.onblur =
      (event) => {
        if (event.type !== "blur" && event.pointerId !== pointer) return;
        pointer = held = undefined;
        tick();
      };
  // Keep native keyboard and assistive-technology changes accessible.
  field.oninput = () => {
    if (!active || pending || pointer !== undefined) return;
    held = active.id;
    render(Number(field.value));
  };
  field.onchange = () => {
    if (pointer === undefined) void commit();
  };
  return { update, clear, visible: () => !bar.hidden };
}
