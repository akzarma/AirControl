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
let scheduled;
export function warmAssets(revision) {
  if (!/^[a-f0-9]{24}$/.test(revision) || scheduled === revision) return;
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

// Some Home Screen installs lay the viewport out from y=0, subtract the
// status bar from its height, AND still report its top inset. Recover that
// missing strip only in this exact configuration. Safari tabs, split views,
// the software keyboard and devices with a separately reserved bar are left alone.
export function sizeStandalone() {
  const root = document.documentElement;
  const edge = document.getElementById("statusSurface");
  function fit() {
    const h = root.clientHeight;
    const top = edge.getBoundingClientRect().height;
    const missing = screen.height - h;
    const full =
      (standalone.matches || navigator.standalone === true) &&
      screen.height > screen.width &&
      Math.abs(screen.width - root.clientWidth) <= 1 &&
      top >= 20 &&
      top <= 80 &&
      Math.abs(missing - top) <= 2;
    if (full) root.style.setProperty("--app-height", screen.height + "px");
    else root.style.removeProperty("--app-height");
  }
  fit();
  requestAnimationFrame(fit);
  addEventListener("pageshow", fit);
  addEventListener("resize", fit);
  standalone.addEventListener("change", fit);
  if (window.ResizeObserver) new ResizeObserver(fit).observe(edge);
}
