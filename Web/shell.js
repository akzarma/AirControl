// Shared by the foreground updater and the service worker. Only these
// public, versioned files and a clean index can enter the offline cache.
export const prefix = "aircontrol-shell-";
export const validRevision = (id) => typeof id === "string" && /^[a-f0-9]{24}$/.test(id);
const types = {
  "/app.js": "text/javascript",
  "/style.css": "text/css",
  "/mic-worklet.js": "text/javascript",
  "/app.webmanifest": "application/manifest+json",
  "/icon-180.png": "image/png",
  "/icon-192.png": "image/png",
  "/icon-512.png": "image/png",
  "/": "text/html",
};
export const fileURL = (path, id) => path === "/" ? path : path + "?v=" + id;
export const isAsset = (path) => path !== "/" && Object.hasOwn(types, path);
export function matches(response, id) {
  return response?.ok && (response.headers.get("X-AirControl-Revision") === id ||
    response.headers.get("ETag")?.replace(/^W\//, "") === '"' + id + '"');
}
async function asset(path, id, bundle) {
  const url = fileURL(path, id);
  let response;
  if (bundle) {
    // The normal installation address may be unreachable. In that case
    // the saved Mac can supply the shell inside its authenticated reply.
    if (bundle.revision !== id || !bundle.policy || !bundle.files?.[path]) throw Error("incomplete");
    const data = Uint8Array.from(atob(bundle.files[path]), (c) => c.charCodeAt(0));
    response = new Response(data, { headers: {
      "Content-Type": types[path] + (types[path] === "image/png" ? "" : "; charset=utf-8"),
      "Content-Security-Policy": bundle.policy,
      "Permissions-Policy": "camera=(), microphone=(self), geolocation=()",
      "Referrer-Policy": "no-referrer",
      "Cross-Origin-Resource-Policy": "same-origin",
      "X-Content-Type-Options": "nosniff",
      "X-Frame-Options": "DENY",
      "ETag": '"' + id + '"',
    } });
  } else {
    response = await fetch(url, {
      cache: "no-store", credentials: "omit", redirect: "error", signal: AbortSignal.timeout(12000),
    });
  }
  if (!matches(response, id) || response.headers.get("Content-Type")?.split(";")[0] !== types[path])
    throw Error("incomplete");
  const bytes = await response.clone().arrayBuffer();
  if (!bytes.byteLength) throw Error("incomplete");
  if (path === "/") {
    const html = new TextDecoder().decode(bytes);
    if (!html.includes('name="aircontrol-revision" content="' + id + '"') ||
        !html.includes(fileURL("/app.js", id)) || !html.includes(fileURL("/style.css", id)))
      throw Error("incomplete");
  }
  return [url, response];
}
export async function stage(id, bundle, persist = true) {
  if (!validRevision(id)) throw Error("invalid");
  const paths = persist ? Object.keys(types) : ["/app.js", "/style.css", "/"];
  const files = await Promise.all(paths.map((path) => asset(path, id, bundle)));
  if (!persist) return;
  const cache = await caches.open(prefix + id);
  const [index, html] = files.pop();
  await Promise.all(files.map(([url, response]) => cache.put(url, response)));
  // Commit the HTML last so a failed download never advertises a partial build.
  await cache.put(index, html);
}
export async function selectBuild(id) {
  const index = await caches.open("aircontrol-current");
  await index.put("/", new Response(id));
}
export async function selectedBuild() {
  const index = await caches.open("aircontrol-current");
  const id = await (await index.match("/"))?.text();
  return validRevision(id) ? id : null;
}
