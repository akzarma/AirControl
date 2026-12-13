// iOS can put the web app and a Safari tab in separate storage. Check
// launch context each time as well as the installation flag where shared.
const launch = new URLSearchParams(location.search).get("home") === "1";
const standalone = matchMedia("(display-mode: standalone)");
const fullscreen = matchMedia("(display-mode: fullscreen)");
const installedKey = "aircontrol.home.v1";
let installed = false;
export function isInstalled() {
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
const validRevision = (id) => typeof id === "string" && /^[a-f0-9]{24}$/.test(id);

// Consume the revision once, after reconnecting, without changing the Home Screen URL.
export function updateNotice() {
  const url = new URL(location.href);
  const expected = url.searchParams.get("updated");
  if (!validRevision(expected)) return;
  url.searchParams.delete("updated");
  history.replaceState(null, "", url);
  return expected === current ? "Updated to " + release : "Version changed. Check again.";
}

export function updateButton(button, channel) {
  button.id = "updateVersion";
  const status = document.createElement("span");
  status.setAttribute("role", "status");
  status.textContent = "v" + release;
  button.append(status);
  button.onclick = async () => {
    button.disabled = true;
    status.textContent = "Checking…";
    try {
      // A read-only check must not replace the live channel’s keys or clock.
      const { h } = await channel.hello(channel.host);
      if (!validRevision(h.ui)) throw Error("invalid");
      if (h.ui === current) {
        status.textContent = "Up to date";
        return;
      }
      if (channel.origin !== location.origin && channel.awayOrigin !== location.origin) {
        status.textContent = "Update on home Wi-Fi";
        return;
      }
      status.textContent = "Updating…";
      // Get both critical assets before leaving the working remote. A failed
      // transfer or a Mac changing builds mid-download leaves this page intact.
      await Promise.all(
        ["/app.js", "/style.css"].map(async (path) => {
          const response = await fetch(path + "?v=" + h.ui, {
            cache: "reload",
            redirect: "error",
            signal: AbortSignal.timeout(6000),
          });
          if (
            !response.ok ||
            response.headers.get("etag") !== '"' + h.ui + '"' ||
            !(await response.arrayBuffer()).byteLength
          )
            throw Error("incomplete");
        }),
      );
      // Never reload over a different sheet, an unsent draft or a recording.
      if (!button.isConnected || !button.closest("dialog")?.open || document.hidden) {
        status.textContent = "Ready";
        return;
      }
      const url = new URL(location.href);
      url.hash = "";
      url.searchParams.set("updated", h.ui);
      location.replace(url);
    } catch (error) {
      status.textContent = error.message === "changed" ? "Mac changed" : "Try again";
    } finally {
      button.disabled = false;
    }
  };
  return button;
}

let scheduled;
export function warmAssets(revision) {
  if (!validRevision(revision) || scheduled === revision) return;
  scheduled = revision;
  // A restarted host can be newer than the running page. Cache that build
  // quietly, without reloading under a finger or destroying an unsent draft.
  const task = async () => {
    if (scheduled !== revision) return;
    const paths = ["/mic-worklet.js", "/app.webmanifest", "/icon-180.png", "/icon-192.png", "/icon-512.png"];
    if (revision !== current) paths.unshift("/style.css", "/app.js");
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
