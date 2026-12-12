// One controller per output. Render the slider only when requested. The
// gesture owns its pending values even if a state poll arrives mid-drag.
export function levels(op, send, feedback, used) {
  const light = op === "brightness";
  const mini = document.getElementById(light ? "lightLevel" : "soundLevel");
  const opener = mini.parentElement;
  const minimum = light ? 1 : 0;
  let panel, range, note, output, row, left, right;
  let queued,
    busy = false,
    dragging = false,
    timer,
    version = 0,
    gesture;
  let model = {};
  function display(value) {
    range.value = String(value);
    range.style.setProperty("--fill", ((value - minimum) / (100 - minimum)) * 100 + "%");
    output.textContent = value + "%";
  }
  function cancel() {
    version++;
    clearTimeout(timer);
    timer = queued = undefined;
    dragging = false;
  }
  function update(state) {
    model = state;
    const value = state[op],
      available = Number.isInteger(value) && !state.locked;
    if (!available) cancel();
    mini.textContent = !available ? "" : !light && state.muted ? "Muted" : value + "%";
    opener.setAttribute(
      "aria-label",
      (light ? "Brightness" : "Volume") + (mini.textContent ? ", " + mini.textContent : ""),
    );
    if (!light) opener.querySelector("use").setAttribute("href", state.muted ? "#i-muted" : "#i-speaker");
    if (!panel?.isConnected) return;
    row.hidden = output.hidden = !available;
    note.textContent = state.locked
      ? "Unlock your Mac first."
      : !available
        ? light
          ? "Use your TV or monitor controls. This display doesn’t report adjustable brightness."
          : "Volume controlled by output. Use your TV or speaker remote."
        : light
          ? state.displayName || "Mac display"
          : state.muted
            ? "Muted · Tap the left speaker to unmute."
            : "Tap the left speaker to mute.";
    if (!light) {
      left.disabled = typeof state.muted !== "boolean";
      if (left.disabled && available) note.textContent = "Adjust the current audio output.";
      left.setAttribute("aria-label", state.muted ? "Unmute" : "Mute");
      left.setAttribute("aria-pressed", String(Boolean(state.muted)));
      left.querySelector("use").setAttribute("href", state.muted ? "#i-muted" : "#i-low");
    }
    if (available && !dragging && !busy && !queued) display(value);
    feedback.sync();
  }
  async function flush() {
    clearTimeout(timer);
    timer = undefined;
    if (!queued || busy) return;
    if (document.hidden || model.locked || !Number.isInteger(model[op])) return cancel();
    const current = queued,
      generation = version;
    queued = undefined;
    busy = true;
    const result = await send(op, { value: current.value });
    busy = false;
    if (generation === version) {
      if (result?.error) {
        cancel();
        update(model);
        if (panel?.isConnected) note.textContent = result.error;
      } else if (result?.name && !current.gesture.counted) {
        current.gesture.counted = true;
        used();
      }
    }
    if (queued) timer = setTimeout(flush, 75);
    else if (!result?.error) update(model);
  }
  function mount(box) {
    panel = document.createElement("div");
    panel.className = "levelPanel";
    panel.innerHTML =
      '<div class="lightHeader"><strong></strong><output></output></div>' +
      '<div class="levelBar"><button><svg><use/></svg></button><input type="range"><button><svg><use/></svg></button></div><p class="levelNote"></p>';
    box.append(panel);
    panel.querySelector("strong").textContent = light ? "Display" : "Mac audio";
    output = panel.querySelector("output");
    output.id = light ? "brightnessValue" : "level";
    output.setAttribute("for", op);
    row = panel.querySelector(".levelBar");
    row.id = op + "Bar";
    note = panel.querySelector("p");
    note.id = light ? "brightnessNote" : "fixed";
    range = panel.querySelector("input");
    Object.assign(range, { id: op, min: String(minimum), max: "100", step: "1" });
    range.setAttribute("aria-label", light ? "Display brightness" : "Mac volume");
    [left, right] = panel.querySelectorAll("button");
    left.id = light ? "dimmer" : "mute";
    right.id = light ? "brighter" : "louder";
    left.setAttribute("aria-label", light ? "Lower brightness" : "Mute");
    right.setAttribute("aria-label", light ? "Raise brightness" : "Raise volume");
    left.querySelector("use").setAttribute("href", light ? "#i-awake" : "#i-low");
    right.querySelector("use").setAttribute("href", light ? "#i-awake" : "#i-speaker");
    for (const button of [left, right]) {
      const target = () => Math.max(minimum, Math.min(100, Number(range.value) + (button === left ? -5 : 5)));
      if (!light && button === left) {
        feedback.step(button, () => (model.muted ? model.volume : 0));
        button.onclick = async () => {
          const result = await send("mute");
          if (result?.error && panel.isConnected) note.textContent = result.error;
        };
      } else {
        feedback.step(button, target);
        button.onclick = () => {
          queued = { value: target(), gesture: {} };
          display(queued.value);
          void flush();
        };
      }
    }
    range.onfocus = () => feedback.levelStart(range);
    range.onpointerdown = () => {
      dragging = true;
      gesture = {};
      feedback.levelStart(range);
    };
    range.oninput = () => {
      feedback.level(range);
      queued = { value: Number(range.value), gesture: dragging ? gesture : {} };
      display(queued.value);
      if (!busy && !timer) timer = setTimeout(flush, 75);
    };
    range.onpointerup = range.onchange = () => {
      dragging = false;
      void flush();
    };
    range.onpointercancel = () => {
      cancel();
      update(model);
    };
    update(model);
  }
  return { mount, update, cancel };
}
