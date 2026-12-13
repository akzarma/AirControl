// Cache one complete, versioned remote for cold starts away from Wi-Fi.
// Never store connection data, API responses, setup URLs, or media.
const revision = "AIRCONTROL_REVISION";
const prefix = "aircontrol-shell-";
const cacheName = prefix + revision;
const files = [
  "/app.js", "/style.css", "/mic-worklet.js", "/app.webmanifest",
  "/icon-180.png", "/icon-192.png", "/icon-512.png",
].map((file) => file + "?v=" + revision);
self.addEventListener("install", (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    for (const file of [...files, "/"]) {
      const request = new Request(file, { cache: "no-store", redirect: "error", credentials: "omit" });
      const response = await fetch(request);
      if (!response.ok || response.headers.get("ETag") !== '"' + revision + '"')
        throw Error("App changed while saving");
      await cache.put(request, response);
    }
    await self.skipWaiting();
  })());
});
self.addEventListener("activate", (event) => {
  event.waitUntil((async () => {
    const old = (await caches.keys()).filter((key) => key.startsWith(prefix) && key !== cacheName);
    // Keep the previous version for an already-open app using its mic worklet.
    await Promise.all(old.slice(0, -1).map((key) => caches.delete(key)));
    await self.clients.claim();
  })());
});
self.addEventListener("fetch", (event) => {
  const r = event.request;
  const url = new URL(r.url);
  if (url.origin !== self.location.origin || r.method !== "GET") return;
  if (r.mode === "navigate" && url.pathname === "/" &&
      (url.search === "" || url.search === "?home=1" || url.search === "?setup=away")) {
    event.respondWith((async () => {
      const cache = await caches.open(cacheName);
      const cached = await cache.match("/");
      if (!cached) return fetch(r);
      // Give a newer local build a chance to load. A sleeping router must
      // not stall opening the installed remote on cellular.
      const live = fetch(r).then((res) => res.ok ? res : cached, () => cached);
      return Promise.race([live, new Promise((resolve) => setTimeout(() => resolve(cached), 500))]);
    })());
  } else if (files.includes(url.pathname + url.search)) {
    event.respondWith(caches.open(cacheName).then(async (c) => (await c.match(r)) || fetch(r)));
  }
});
