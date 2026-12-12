// Put the instance ID on its own line so a long Mac name cannot hide it.
export function splitName(name) {
  const parts = /^(.*) · (Air Control [0-9A-F]{6}(?: \(\d+\))?)$/u.exec(name);
  return parts ? [parts[1], parts[2]] : [name, ""];
}

// Bonjour service labels are untrusted display text. Never copy URLs,
// port numbers or credentials from a network announcement.
export function macList(box, channel, connect, status) {
  box.replaceChildren();
  const row = (el, name, subtitle) => {
    el.innerHTML =
      '<svg aria-hidden="true"><use href="#i-mac"/></svg>' +
      '<span class="macInfo"><b></b><span></span></span>' +
      '<svg aria-hidden="true"><use href="#i-chevron"/></svg>';
    const [computer, suffix] = splitName(name);
    el.querySelector("b").textContent = computer;
    el.querySelector(".macInfo span").textContent = suffix
      ? status
        ? subtitle
        : [suffix, el.tagName === "A" ? "" : subtitle].filter(Boolean).join(" · ")
      : subtitle;
    box.append(el);
  };
  const here = document.createElement("button");
  here.disabled = !connect;
  if (connect) {
    here.id = "connect";
    here.onclick = connect;
  } else if (!status) here.className = "connected";
  row(
    here,
    channel.computer || channel.name || location.hostname,
    status || (connect ? "Connect" : "Connected"),
  );
  if (status) return;
  const seen = new Set([location.hostname]);
  for (const mac of channel.nearby) {
    if (
      typeof mac?.host !== "string" ||
      seen.has(mac.host) ||
      !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local$/.test(mac.host)
    )
      continue;
    seen.add(mac.host);
    const link = document.createElement("a");
    link.href = "http://" + mac.host + ":8427/";
    link.rel = "noreferrer noopener";
    row(link, mac.name || mac.host, mac.host);
  }
}
