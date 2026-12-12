// Text stays inside this sheet until Send. No draft storage or automatic retry.
export function composer(box, send) {
  const create = (tag, parent, text, cls) => {
    const el = document.createElement(tag);
    if (text) el.textContent = text;
    if (cls) el.className = cls;
    parent.append(el);
    return el;
  };
  const destination = create("div", box, "Checking the active app…", "keyTarget");
  const field = create("div", box, null, "compose");
  const draft = create("textarea", field);
  draft.id = "draft";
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
  const summary = create("div", box, "Special keys", "specialHeading");
  const keys = create("div", box, null, "specialKeys");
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
    target;
  const keyButtons = choices.map(([id, label, name]) => {
    const b = create("button", keys, label);
    b.dataset.special = id;
    if (name) {
      b.setAttribute("aria-label", name);
      b.className = "symbolKey";
    }
    b.onclick = () => dispatch({ special: id }, name || label);
    return b;
  });
  function validate() {
    const size = new TextEncoder().encode(draft.value).length;
    submit.disabled = busy || !target || size === 0 || size > 4096;
    for (const k of keyButtons) k.disabled = busy || !target;
    if (size > 4096) status.textContent = "Text is too long. Send up to 4 KB at a time.";
  }
  draft.oninput = () => {
    status.textContent = "";
    validate();
  };
  async function dispatch(payload, label) {
    if (!target || busy || !box.contains(field)) return;
    busy = true;
    validate();
    const answer = await send("type", { target, ...payload });
    busy = false;
    if (!box.contains(field)) return;
    if (answer?.ok) {
      if (payload.text !== undefined && draft.value === payload.text) draft.value = "";
      status.textContent = label + " sent";
    } else {
      status.textContent = answer?.error || "Check the Mac before sending again.";
    }
    validate();
  }
  submit.onclick = () => {
    if (!submit.disabled) void dispatch({ text: draft.value }, "Text");
  };
  validate();
  send("keyboardTarget").then((answer) => {
    if (!box.contains(field)) return;
    target = answer?.target;
    destination.textContent = target ? "Send to " + answer.targetName : "No active text destination";
    if (!target)
      status.textContent = answer?.error || "Choose a text field on your Mac, then reopen the keyboard.";
    validate();
  });
  return draft;
}
