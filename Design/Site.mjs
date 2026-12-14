import { createHash } from "node:crypto";
import { readFileSync, writeFileSync, readdirSync, unlinkSync } from "node:fs";
import { join } from "node:path";

const dir = process.argv[2];
const read = (name) => readFileSync(join(dir, name), "utf8");
const write = (name, data) => writeFileSync(join(dir, name), data);
const launch = read("launch.links");
unlinkSync(join(dir, "launch.links"));
const release = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")).version;
const hash = createHash("sha256").update(release);
for (const file of readdirSync(dir).sort()) {
  if (
    !/^(?:app\.js|worker\.js|mic-worklet\.js|style\.css|app\.webmanifest|index\.html|(?:icon|launch)-.+\.png)$/.test(file)
  )
    continue;
  hash.update(file).update(readFileSync(join(dir, file)));
}
const version = hash.update(launch).digest("hex").slice(0, 24);
const html = read("index.html")
  .replace("<!-- iOS launch screens -->", launch)
  .replace('content="AIRCONTROL_VERSION"', 'content="' + release + '"')
  .replace('content="AIRCONTROL_REVISION"', 'content="' + version + '"')
  .replace(
    /(href|src)="(\/(?:app\.js|mic-worklet\.js|style\.css|app\.webmanifest|(?:icon|launch)-[\dx]+\.png))"/g,
    '$1="$2?v=' + version + '"',
  );
const critical = html.match(/<style id="launchStyle">([\s\S]*?)<\/style>/)?.[1];
if (!critical || !html.includes("app.js?v=" + version) || !html.includes("apple-touch-startup-image"))
  throw Error("Incomplete launch page");
const policy = createHash("sha256").update(critical).digest("base64");
write("revision.txt", version + "\n" + policy);
write("index.html", html);
write("worker.js", read("worker.js").replaceAll("AIRCONTROL_REVISION", version));
const manifest = JSON.parse(read("app.webmanifest"));
for (const icon of manifest.icons) icon.src += "?v=" + version;
write("app.webmanifest", JSON.stringify(manifest));
