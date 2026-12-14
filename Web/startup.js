import { stage, selectBuild, validRevision } from "./shell.js";

// iOS can put the web app and a Safari tab in separate storage. Check
// launch context each time as well as the installation flag where shared.
const launch = new URLSearchParams(location.search).get("home") === "1";
const standalone = matchMedia("(display-mode: standalone)");
const fullscreen = matchMedia("(display-mode: fullscreen)");
const installedKey = "aircontrol.home.v1";
let installed = false;
export function isInstalled() {
  if (location.protocol === "file:" && globalThis.webkit?.messageHandlers?.airNearby) return true;
  if (launch || navigator.standalone === true || standalone.matches || fullscreen.matches) {
    rememberInstall();
  }
  try {
    return installed || localStorage.getItem(installedKey) === "1";
  } catch {
    return installed;
  }
}
function rememberInstall() {
  if (installed) return;
  installed = true;
  try {
    localStorage.setItem(installedKey, "1");
  } catch {}
}
export function watchInstallation(update) {
  const check = () => {
    if (isInstalled()) update();
  };
  addEventListener("appinstalled", () => {
    rememberInstall();
    check();
  });
  addEventListener("pageshow", check);
  addEventListener("storage", check);
  standalone.addEventListener("change", check);
  fullscreen.addEventListener("change", check);
  document.addEventListener("visibilitychange", check);
  check();
}

// The launch logo lives in the document so it can paint before the stylesheet
// finishes. Do not expose controls until their real layout is available.
export async function ready() {
  const css = document.getElementById("remoteStyle");
  if ("scrollRestoration" in history) history.scrollRestoration = "manual";
  if (!css.sheet) {
    const loaded = new Promise((resolve) => {
      css.onload = () => resolve(true);
      css.onerror = () => resolve(false);
    });
    css.media = "all";
    const ok =
      css.sheet ||
      (await Promise.race([loaded, new Promise((resolve) => setTimeout(() => resolve(false), 4800))]));
    if (!ok && !css.sheet) {
      document.querySelector("#loading p").textContent = "Check Wi-Fi and reload AirControl.";
      return false;
    }
  }
  css.media = "all";
  return true;
}

const current = document.querySelector('meta[name="aircontrol-revision"]').content;
const release = document.querySelector('meta[name="aircontrol-version"]').content;
const installing = new URL(location.href).searchParams.get("updated");
let updateReported = false;

export function updateNotice() {
  if (updateReported || !validRevision(installing)) return;
  updateReported = true;
  const url = new URL(location.href);
  url.searchParams.delete("updated");
  history.replaceState(null, "", url);
  return installing === current ? "Updated to " + release : "Waiting for the latest version";
}

// The authenticated state carries the UI revision on every reconnect and
// poll. One download serves both automatic checks and the optional menu.
export function updates(getChannel, idle) {
  let target, ready, task, timer, navigating = false, attempts = 0, after = 0;
  const rollbackUntil = installing && current !== installing ? Date.now() + 30000 : 0;
  function reconnected() {
    // iOS can freeze an old download and its timeout while the app is
    // backgrounded. A verified reconnect can try immediately on its new
    // route. A late result from the old route must not delay the new one.
    task = undefined;
    attempts = after = 0;
  }
  const valid = (channel, id) =>
    channel === getChannel() && channel.savedHost === channel.host && channel.trusted &&
    channel.persistent && target === id;
  function apply() {
    clearTimeout(timer);
    if (!ready || navigating || !valid(ready.channel, ready.id) || document.hidden) return;
    if (!idle()) {
      timer = setTimeout(apply, 600);
      return;
    }
    const url = new URL(location.href);
    url.hash = "";
    url.searchParams.set("updated", ready.id);
    navigating = true;
    location.replace(url);
  }
  async function download(work) {
    const { channel, id } = work;
    const active = () => task === work && valid(channel, id);
    const controlled = location.protocol === "https:" && !!navigator.serviceWorker?.controller && !!window.caches;
    // A Tailscale icon can be running entirely over its paired Wi-Fi route.
    // No redirect, origin change, or additional approval on a route change.
    if (controlled) {
      try {
        const bundle = await channel.call("uiPackage", { target: id });
        if (!active()) return;
        await stage(id, bundle);
        if (!active()) return;
        await selectBuild(id);
        return;
      } catch {
        if (!active()) return;
      }
    }
    // A browser without offline storage can still update over the
    // installation address. Check its identity before fetching any files.
    const result = await channel.hello(channel.host, location.origin);
    if (!active()) return;
    if (result.h.ui !== id) throw Error("changed");
    await stage(id, null, controlled);
    if (controlled && active()) await selectBuild(id);
  }
  async function check(id, manual = false) {
    if (!validRevision(id)) return "Check connection";
    const channel = getChannel();
    if (target !== id || (ready && ready.channel !== channel)) {
      ready = undefined;
      target = id;
      reconnected();
    }
    if (id === current) return "Up to date";
    if (!valid(channel, id)) return "Save connection first";
    if (!manual && (document.hidden || navigating || Date.now() < after ||
        (id === installing && Date.now() < rollbackUntil))) return;
    if (task?.id === id && task.channel === channel) return task.promise;
    const work = { id, channel };
    task = work;
    work.promise = (async () => {
      try {
        if (!ready) await download(work);
        if (task !== work || !valid(channel, id)) return "Checking…";
        ready = { channel, id };
        apply();
        return "Ready";
      } catch (error) {
        if (task !== work || !valid(channel, id)) return "Checking…";
        after = Date.now() + Math.min(30000, 2500 * 2 ** attempts++);
        return error.message === "changed" ? "Mac changed" : "Retrying automatically";
      }
    })().finally(() => {
      if (task === work) task = undefined;
    });
    return work.promise;
  }
  function button(node) {
    node.id = "updateVersion";
    const status = document.createElement("span");
    status.setAttribute("role", "status");
    status.textContent = "v" + release;
    node.append(status);
    node.onclick = async () => {
      node.disabled = true;
      status.textContent = "Checking…";
      try {
        const channel = getChannel();
        let id;
        try {
          id = (await channel.hello(channel.host)).h.ui;
        } catch (error) {
          if (error.message === "changed") throw error;
          id = (await channel.call("state")).ui;
        }
        if (channel !== getChannel()) return;
        if (id !== current) status.textContent = "Updating…";
        status.textContent = await check(id, true);
      } catch (error) {
        status.textContent = error.message === "changed" ? "Mac changed" : "Check connection";
      } finally {
        node.disabled = false;
      }
    };
    return node;
  }
  return { check, button, reconnected };
}

let scheduled;
export function warmAssets(revision) {
  if (revision !== current || scheduled === revision) return;
  scheduled = revision;
  const task = async () => {
    if (scheduled !== revision) return;
    const paths = ["/mic-worklet.js", "/app.webmanifest", "/icon-180.png", "/icon-192.png", "/icon-512.png"];
    for (const link of document.querySelectorAll('link[rel="apple-touch-startup-image"]')) {
      if (matchMedia(link.media).matches) paths.push(new URL(link.href).pathname);
    }
    for (const path of paths) {
      if (scheduled !== revision) return;
      try {
        const response = await fetch(path + "?v=" + revision, {
          cache: "force-cache",
          priority: "low",
          redirect: "error",
          signal: AbortSignal.timeout(4500),
        });
        if (!response.ok) throw Error();
        await response.arrayBuffer();
      } catch {
        scheduled = undefined;
        return;
      }
    }
  };
  if (window.requestIdleCallback) window.requestIdleCallback(task, { timeout: 2500 });
  else setTimeout(task, 950);
}

// Some Home Screen windows already reserve a strip below the web view.
// Never extend interactive content past the layout viewport. Only remove
// redundant bottom padding when iOS also reports the top inset inside it.
export function sizeStandalone() {
  const root = document.documentElement;
  const edge = document.getElementById("statusSurface");
  function fit() {
    const app = standalone.matches || navigator.standalone === true;
    const top = edge.getBoundingClientRect().height;
    const reserved =
      app &&
      screen.height > screen.width &&
      Math.abs(screen.width - root.clientWidth) <= 1 &&
      top >= 20 &&
      top <= 80 &&
      Math.abs(screen.height - root.clientHeight - top) <= 2;
    root.classList.toggle("homeWindow", app);
    root.classList.toggle("reservedBottom", reserved);
  }
  fit();
  addEventListener("pageshow", fit);
  addEventListener("resize", fit);
  standalone.addEventListener("change", fit);
  if (window.ResizeObserver) {
    const observer = new ResizeObserver(fit);
    observer.observe(root);
    observer.observe(edge);
  }
}
