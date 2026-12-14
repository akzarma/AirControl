import { fileURL, isAsset, matches, prefix, selectBuild, selectedBuild, stage, validRevision } from "./shell.js";

const revision = "AIRCONTROL_REVISION";
self.addEventListener("install", (event) => {
  event.waitUntil(stage(revision).then(() => self.skipWaiting()));
});
self.addEventListener("activate", (event) => {
  event.waitUntil((async () => {
    const previous = await selectedBuild();
    await selectBuild(revision);
    const old = (await caches.keys()).filter((key) =>
      key.startsWith(prefix) && key !== prefix + revision && key !== prefix + previous);
    // Leave the last working shell available to pages with an active worklet.
    if (!previous || previous === revision) old.pop();
    await Promise.all(old.map((key) => caches.delete(key)));
    await self.clients.claim();
  })());
});
async function openApp(request, requested) {
  try {
    const selected = validRevision(requested) ? requested : await selectedBuild();
    for (const id of new Set([selected, revision])) {
      if (!id) continue;
      const cache = await caches.open(prefix + id);
      const shell = await cache.match("/");
      if (matches(shell, id) && (await Promise.all(["/app.js", "/style.css"]
        .map(async (path) => matches(await cache.match(fileURL(path, id)), id)))).every(Boolean))
        return shell;
    }
  } catch {}
  return fetch(request, { cache: "no-store" });
}
self.addEventListener("fetch", (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin || request.method !== "GET") return;
  if (request.mode === "navigate" && url.pathname === "/") {
    const requested = url.searchParams.get("updated");
    if (validRevision(requested)) url.searchParams.delete("updated");
    if (["", "?home=1", "?setup=away"].includes(url.search))
      event.respondWith(openApp(request, requested));
  } else if (isAsset(url.pathname)) {
    const id = url.searchParams.get("v");
    if (!validRevision(id) || url.search !== "?v=" + id) return;
    event.respondWith((async () => {
      const cached = await caches.match(request, { cacheName: prefix + id }).catch(() => null);
      return matches(cached, id) ? cached : fetch(request);
    })());
  }
});
