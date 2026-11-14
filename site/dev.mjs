// Local preview of the site: the static files plus the alpha function, with a store that lives
// in memory and is gone when the server stops. Node standard library only.
//
//     node site/dev.mjs          # http://127.0.0.1:8787/
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { onRequestPost } from "./functions/api/alpha.js";

const port = Number(process.env.PORT || 8787);
const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "public");

const store = new Map();
const env = {
  ALPHA: {
    get: async (key, type) => {
      const v = store.get(key);
      return v == null ? null : type === "json" ? JSON.parse(v) : v;
    },
    // The third argument (expirationTtl) is ignored: this store is gone when the server stops.
    put: async (key, value) => void store.set(key, value),
    list: async ({ prefix = "" } = {}) =>
      ({ keys: [...store.keys()].filter((k) => k.startsWith(prefix)).map((name) => ({ name })), list_complete: true }),
  },
};

const types = {
  ".html": "text/html; charset=utf-8", ".css": "text/css", ".js": "text/javascript",
  ".png": "image/png", ".woff2": "font/woff2", ".xml": "application/xml", ".txt": "text/plain",
};

http.createServer(async (req, res) => {
  if (req.url === "/api/alpha" && req.method === "POST") {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const answer = await onRequestPost({
      env,
      request: new Request(`http://127.0.0.1:${port}/api/alpha`, { method: "POST", headers: req.headers, body: Buffer.concat(chunks) }),
    });
    res.writeHead(answer.status, { "Content-Type": "application/json" });
    res.end(await answer.text());
    console.log("alpha requests in memory:",
      [...store].filter(([k]) => k.startsWith("alpha:")).map(([, v]) => v).join("\n  "));
    return;
  }
  let p = path.normalize(decodeURIComponent(req.url.split("?")[0]));
  if (p.endsWith("/")) p += "index.html";
  let file = path.join(root, p);
  // As on Cloudflare Pages: /docs/keys serves docs/keys.html.
  if (!path.extname(file) && fs.existsSync(file + ".html")) file += ".html";
  if (!file.startsWith(root + path.sep) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    res.writeHead(404, { "Content-Type": "text/html; charset=utf-8" });
    res.end(fs.readFileSync(path.join(root, "404.html")));
    return;
  }
  res.writeHead(200, { "Content-Type": types[path.extname(file)] || "application/octet-stream" });
  fs.createReadStream(file).pipe(res);
}).listen(port, "127.0.0.1", () => console.log(`http://127.0.0.1:${port}/`));
