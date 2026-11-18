// GET /get/<code>          a tester's download page: the newest build, with install steps
// GET /get/<code>/<file>   one file of that build
//
// Everything lives in the KV namespace bound as DOWNLOADS; site/testers.py writes it.
//
//   code:<code>          {name, created, revoked}   one tester's link
//   use:<code>           {downloads, last, version} written on every file download
//   build:latest         {version, date, files: [{name, size, sha256, parts}]}
//   file:<version>/<name>:<i>   part i of a file (KV holds at most 25 MiB per value)
//
// A code is 26 random base32 characters (130 bits): it cannot be guessed, so no rate limit is
// needed. A wrong or revoked code gets the same answer as a page that does not exist.

const CODE = /^[a-z2-7]{26}$/;

const security = {
  "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "X-Content-Type-Options": "nosniff",
  // The code is in the address: never send it on to another site.
  "Referrer-Policy": "no-referrer",
  "X-Robots-Tag": "noindex, nofollow",
  "Cache-Control": "private, no-store",
};

const notFound = () =>
  new Response("Not found\n", { status: 404, headers: { ...security, "Content-Type": "text/plain; charset=utf-8" } });

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

const mb = (n) => (n / 1e6).toFixed(1) + " MB";

function label(name) {
  if (name.endsWith("-macos.zip")) return "macOS 13 or later, Apple silicon and Intel";
  if (name.endsWith(".pkg.tar.zst")) return "Arch and Omarchy package, x86_64 (pacman)";
  if (name.includes("linux-x86_64")) return "Linux, x86_64 (Omarchy, Arch, Ubuntu 24.04+)";
  if (name.includes("linux-aarch64")) return "Linux, arm64";
  if (name === "SHA256SUMS") return "Checksums of the files above";
  return "";
}

function page(code, tester, build) {
  const v = esc(build.version);
  const rows = build.files
    .map((f) => `<tr><td><a href="/get/${code}/${encodeURIComponent(f.name)}" download>${esc(f.name)}</a></td><td>${esc(label(f.name))}</td><td class="n">${mb(f.size)}</td></tr>`)
    .join("\n");
  const linux = (build.files.find((f) => f.name.includes("linux-x86_64")) || {}).name || "lean-VERSION-linux-x86_64.tar.gz";
  const dir = esc(linux.replace(/\.tar\.gz$/, ""));
  const pkg = (build.files.find((f) => f.name.endsWith(".pkg.tar.zst")) || {}).name;
  const arch = pkg
    ? `<h2>Arch and Omarchy</h2>
<p>The package installs Lean with its launcher entry; pacman pulls in GTK 4 and WebKitGTK and can remove it all again:</p>
<pre>sudo pacman -U ${esc(pkg)}
sudo pacman -R lean-browser     # to remove it</pre>
`
    : "";
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow"><title>Lean ${v} for ${esc(tester.name)}</title>
<link rel="icon" href="/favicon.png">
<style>
:root{--bg:#f6f5f1;--fg:#1d1d1b;--dim:#6b6a65;--line:#dcdad3;--accent:#2f6f4f;--code:#ecebe5}
@media (prefers-color-scheme:dark){:root{--bg:#16161a;--fg:#e4e2dc;--dim:#8d8b85;--line:#2c2c31;--accent:#7cc79a;--code:#202026}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}
main{max-width:46rem;margin:0 auto;padding:3rem 16px 4rem}h1{font-size:1.4rem;margin:0 0 .3rem}h2{font-size:1rem;margin:2.2rem 0 .6rem}
p{margin:.5rem 0}.dim{color:var(--dim)}a{color:var(--accent)}
table{width:100%;border-collapse:collapse;margin:1rem 0}td{padding:.55rem .4rem;border-top:1px solid var(--line);vertical-align:top}
td.n{text-align:right;white-space:nowrap;color:var(--dim)}
pre{background:var(--code);padding:.8rem 1rem;border-radius:6px;overflow-x:auto;font-size:13px;line-height:1.5}
@media (max-width:560px){td:nth-child(2){display:none}}
</style></head><body><main>
<h1>Lean ${v}</h1>
<p class="dim">For ${esc(tester.name)}. Built ${esc(build.date)}. This link is yours: please don't pass it on. It always leads to the newest build.</p>
<table>${rows}</table>

<h2>macOS</h2>
<p>Unzip, move Lean to Applications, then run this once. The app is not notarised by Apple yet, so macOS blocks a copy that came through a browser:</p>
<pre>xattr -dr com.apple.quarantine /Applications/Lean.app</pre>

${arch}<h2>${pkg ? "Other Linux" : "Linux"}</h2>
<p>Needs GTK 4 and WebKitGTK 6: <code>sudo pacman -S --needed gtk4 webkitgtk-6.0</code> on Omarchy and Arch,
<code>sudo apt install libgtk-4-1 libwebkitgtk-6.0-4</code> on Ubuntu and Debian.</p>
<pre>tar xzf ${esc(linux)} &amp;&amp; cd ${dir}
install -Dm755 lean ~/.local/bin/lean
sed "s|^Exec=.*|Exec=$HOME/.local/bin/lean %u|" dev.leanbrowser.Lean.desktop \\
  | install -Dm644 /dev/stdin ~/.local/share/applications/dev.leanbrowser.Lean.desktop</pre>
<p>Ubuntu 24.04 and later also need the AppArmor profile from the same folder, or Lean closes at start:</p>
<pre>sudo cp apparmor-lean /etc/apparmor.d/lean &amp;&amp; sudo apparmor_parser -r /etc/apparmor.d/lean</pre>

<h2>Check the download</h2>
<pre>shasum -a 256 -c SHA256SUMS --ignore-missing     # Linux: sha256sum -c ...</pre>

<p class="dim">Docs: <a href="/docs/">leanbrowser.dev/docs</a>. Problems, ideas: <a href="mailto:hello@leanbrowser.dev">hello@leanbrowser.dev</a>.</p>
</main></body></html>`;
}

async function stream(env, context, build, file) {
  const { readable, writable } = new FixedLengthStream(file.size);
  const pump = (async () => {
    for (let i = 0; i < file.parts; i++) {
      const part = await env.DOWNLOADS.get(`file:${build.version}/${file.name}:${i}`, { type: "stream" });
      if (!part) throw new Error(`missing part ${i} of ${file.name}`);
      await part.pipeTo(writable, { preventClose: true });
    }
    await writable.close();
  })().catch((e) => writable.abort(e));
  context.waitUntil(pump);
  return readable;
}

export async function onRequestGet(context) {
  const { env, params } = context;
  const path = params.path || [];
  const code = (path[0] || "").toLowerCase();
  if (!CODE.test(code) || path.length > 2) return notFound();

  const tester = await env.DOWNLOADS.get(`code:${code}`, { type: "json" });
  if (!tester || tester.revoked) return notFound();
  const build = await env.DOWNLOADS.get("build:latest", { type: "json" });
  if (!build) {
    return new Response("No build is uploaded yet. Try again later.\n", {
      status: 503, headers: { ...security, "Content-Type": "text/plain; charset=utf-8" },
    });
  }

  if (path.length === 1) {
    return new Response(page(code, tester, build), { headers: { ...security, "Content-Type": "text/html; charset=utf-8" } });
  }

  const file = build.files.find((f) => f.name === path[1]);
  if (!file) return notFound();

  // Who downloaded what, and when: one write per file, for testers.py list.
  const use = (await env.DOWNLOADS.get(`use:${code}`, { type: "json" })) || { downloads: 0 };
  context.waitUntil(env.DOWNLOADS.put(`use:${code}`, JSON.stringify({
    downloads: use.downloads + 1, last: new Date().toISOString(), version: build.version, file: file.name,
  })));

  const body = await stream(env, context, build, file);
  return new Response(body, {
    headers: {
      ...security,
      "Content-Type": file.name === "SHA256SUMS" ? "text/plain; charset=utf-8" : "application/octet-stream",
      "Content-Disposition": `attachment; filename="${file.name}"`,
      "Content-Length": String(file.size),
    },
  });
}
