// Drafts never leave memory until Send. A reconnect never replays input.
export function keyDestination(answer) {
  const keystrokes = typeof answer?.keyTarget === "string";
  return {
    target: keystrokes ? answer.keyTarget : answer?.target,
    editable: keystrokes || answer?.editable !== false,
    keystrokes,
    error: (keystrokes ? answer.keyError : answer?.error) || "Check the active app on your Mac.",
  };
}

export function composer(box, send, recovered = "") {
  const create = (tag, parent, text, cls) => {
    const el = document.createElement(tag);
    if (text) el.textContent = text;
    if (cls) el.className = cls;
    parent.append(el);
    return el;
  };
  const destination = create("div", box, "Checking the active app…", "keyTarget");
  destination.setAttribute("role", "status");
  const field = create("div", box, null, "compose");
  const draft = create("textarea", field);
  draft.id = "draft";
  draft.value = recovered;
  draft.rows = 3;
  draft.setAttribute("aria-label", "Text to send");
  draft.placeholder = "Type or paste text";
  draft.autocomplete = "off";
  draft.autocapitalize = "off";
  draft.spellcheck = false;
  const submit = create("button", field);
  submit.id = "sendText";
  submit.setAttribute("aria-label", "Send text");
  submit.innerHTML = '<svg><use href="#i-send"/></svg>';
  const status = create("div", box, "Tap Send to insert text. Return sends a separate key.", "keyStatus");
  status.setAttribute("role", "status");
  const disclosure = create("details", box, null, "keyDisclosure");
  const summary = create("summary", disclosure, "Special keys", "specialHeading");
  summary.insertAdjacentHTML("beforeend", '<svg aria-hidden="true"><use href="#i-chevron"/></svg>');
  const actions = create("div", disclosure, null, "editActions");
  const keys = create("div", disclosure, null, "specialKeys");
  const hint = create(
    "p",
    disclosure,
    "Copy and Paste use the Mac clipboard. Keys act immediately.",
    "clipboardHint",
  );
  disclosure.addEventListener("toggle", () => {
    if (disclosure.open) draft.blur();
  });
  const edits = [
    ["copy", "Copy", "⌘C"],
    ["paste", "Paste", "⌘V"],
    ["cut", "Cut", "⌘X"],
    ["selectAll", "Select All", "⌘A"],
    ["undo", "Undo", "⌘Z"],
    ["redo", "Redo", "⇧⌘Z"],
  ];
  const choices = [
    ["escape", "Esc"],
    ["tab", "Tab"],
    ["backspace", "⌫", "Backspace"],
    ["return", "Return"],
    ["left", "←", "Left arrow"],
    ["up", "↑", "Up arrow"],
    ["down", "↓", "Down arrow"],
    ["right", "→", "Right arrow"],
    ["home", "Home"],
    ["end", "End"],
    ["delete", "⌦", "Forward delete"],
    ["space", "Space"],
  ];
  let busy = false,
    probing = false,
    target,
    editable,
    keystrokes = false,
    timer;
  const fieldKeys = new Set(["paste", "cut", "undo", "redo", "backspace", "return", "delete", "space"]);
  const keyButtons = [...edits, ...choices].map(([id, label, name], index) => {
    const command = index < edits.length;
    const b = create("button", command ? actions : keys, label);
    b.dataset.special = id;
    if (command) {
      create("span", b, name).setAttribute("aria-hidden", "true");
    } else if (name) {
      b.setAttribute("aria-label", name);
      b.className = "symbolKey";
    }
    b.onclick = () => dispatch({ special: id }, command ? label : name || label);
    return b;
  });
  const alive = () => box.contains(field) && box.closest("dialog")?.open;
  const description = "Tap Send to insert text. Return sends a separate key.";
  let message = "";
  function validate() {
    const size = new TextEncoder().encode(draft.value).length;
    submit.disabled = busy || !target || !editable || size === 0 || size > 4096;
    for (const k of keyButtons)
      k.disabled = busy || !target || (!editable && fieldKeys.has(k.dataset.special));
    status.textContent =
      size > 4096
        ? "Text is too long. Send up to 4 KB at a time."
        : message || (target && !editable ? "Click a text field on your Mac to insert text." : description);
  }
  draft.oninput = () => {
    if (target) message = "";
    validate();
  };
  async function refresh() {
    if (!alive() || busy || probing || document.hidden) return;
    probing = true;
    const answer = await send("keyboardTarget");
    probing = false;
    if (!alive() || busy || !answer) return;
    const next = keyDestination(answer);
    const changed = target !== next.target || editable !== next.editable;
    ({ target, editable, keystrokes } = next);
    const name = answer.targetName;
    const text = name ? (target && editable ? "Send to " : "Active app · ") + name : "Waiting for a Mac app";
    if (destination.textContent !== text) destination.textContent = text;
    if (!target) message = next.error;
    else if (changed) message = draft.value ? "Check your Mac before sending." : "";
    validate();
  }
  async function dispatch(payload, label) {
    if (!target || busy || !alive()) return;
    busy = true;
    const inserting = payload.text !== undefined;
    if (inserting) message = "Inserting…";
    validate();
    const answer = await send("type", { target, keystrokes, ...payload });
    busy = false;
    if (!alive()) return;
    if (answer?.ok) {
      if (inserting && draft.value === payload.text) draft.value = "";
      message = inserting ? (keystrokes ? "Text sent" : "Text inserted") : label + " sent";
    } else {
      message = answer?.error || "Check the Mac before sending again.";
      void refresh();
    }
    validate();
  }
  submit.onclick = () => {
    if (!submit.disabled) void dispatch({ text: draft.value }, "Text");
  };
  validate();
  // A field may become focused after the sheet opened or while reconnecting.
  // Poll only while it is visible. A target change never submits the draft.
  async function watch() {
    if (!alive()) return;
    await refresh();
    if (alive()) timer = setTimeout(watch, target && editable ? 1150 : 650);
  }
  queueMicrotask(watch);
  box.closest("dialog").addEventListener("close", () => clearTimeout(timer), { once: true });
  return draft;
}
