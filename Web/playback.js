// Only animate a fresh, confirmed playing session. The Mac validates the
// timeline's identity again on release, before moving the playhead.
export function timeline(send) {
  const $ = (id) => document.getElementById(id);
  const bar = $("scrubber"),
    field = $("seek");
  const row = document.querySelector(".transport");
  const quick = document.querySelector(".context");
  const toggle = row.querySelector('[data-op="play"]');
  const previous = row.querySelector('[data-op="previous"]');
  const next = row.querySelector('[data-op="next"]');
  let active, held, pending, interval, pointer, updatedAt, lastControls;
  function controls(media) {
    const playing = media?.status === "playing";
    const paused = media?.status === "paused";
    if (lastControls?.status === media?.status && lastControls?.previous === media?.previous &&
        lastControls?.next === media?.next) return;
    lastControls = media;
    previous.hidden = !playing || !media.previous;
    next.hidden = !playing || !media.next;
    row.hidden = previous.hidden && next.hidden;
    toggle.hidden = !playing && !paused;
    if (toggle.hidden) return;
    // Reuse one button so a pause never leaves a row of unusable skips.
    if (row.hidden && toggle.parentNode !== quick) quick.prepend(toggle);
    if (!row.hidden && toggle.parentNode !== row) row.insertBefore(toggle, next);
    toggle.setAttribute("aria-label", paused ? "Resume" : "Pause");
    toggle.querySelector("use").setAttribute("href", paused ? "#i-resume" : "#i-pause");
  }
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
  function clearTimeline() {
    active = held = pending = pointer = undefined;
    bar.hidden = true;
  }
  function clear() {
    clearTimeline();
    controls(null);
    clearInterval(interval);
    interval = undefined;
  }
  function tick() {
    const elapsed = (performance.now() - updatedAt) / 1000;
    if (elapsed > 5 || document.hidden) return clear();
    if (!active) return;
    if (held || pending) return;
    const position = active.position + elapsed * active.rate;
    if (position >= active.duration) return clear();
    render(position);
  }
  function update(state) {
    const item = state.playback;
    if (!state.permission || state.locked || document.hidden) return clear();
    const moving = item?.id && Number.isFinite(item.duration) && Number.isFinite(item.position) &&
      Number.isFinite(item.rate) && item.duration > 1 && item.position >= 0 &&
      item.position < item.duration && item.rate > 0 && item.rate <= 5;
    // An older Mac can still confirm motion through its timeline. A browser
    // name alone says nothing about whether there is media to control.
    const media = state.media ?? (moving ? { status: "playing" } : null);
    if (media?.status !== "playing" && media?.status !== "paused") return clear();
    controls(media);
    updatedAt = performance.now();
    if (!interval) interval = setInterval(tick, 250);
    if (!moving || media.status !== "playing") return clearTimeline();
    if (active?.id !== item.id) clearTimeline();
    active = item;
    field.max = String(Math.floor(item.duration));
    bar.hidden = false;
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
  return { update, clear, visible: () => !toggle.hidden };
}
