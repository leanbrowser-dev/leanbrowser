// /confirm?t=<token> -- the link in the confirmation mail of the alpha form (functions/api/alpha.js).
// GET shows a page with a button; only POST (the button) confirms. Mail services open links in mails
// to scan them, and a GET that confirmed would put addresses on the list that nobody checked.
//
// Confirming moves pending:<token> to alpha:<email> with the next number, and removes the pending keys.
import { notify, ROUND_SEATS } from "./api/alpha.js";

const TOKEN = /^[a-z2-7]{26}$/;

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

function page(title, body, status = 200) {
  return new Response(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lean | ${esc(title)}</title><meta name="robots" content="noindex, nofollow">
<link rel="icon" type="image/png" sizes="96x96" href="/favicon.png"><link rel="stylesheet" href="/style.css">
<script>(function(){var t=null;try{t=localStorage.getItem("lean-theme")}catch(e){}if(!t)t=matchMedia("(prefers-color-scheme: light)").matches?"gruvbox-light":"gruvbox-dark";document.documentElement.dataset.theme=t})();</script>
</head><body><div class="col">
<header class="top"><a class="brand" href="/"><img src="/icon.png" alt="" width="22" height="22">LEAN</a>
<nav><a href="/">Home</a><a href="/docs/">Docs</a></nav></header>
<main class="doc"><h1>${esc(title)}</h1>
${body}
</main>
<footer><span>Built in Austria by one person <a class="quiet-link" href="/imprint" rel="nofollow">Imprint</a></span><a href="/">Home</a></footer>
</div></body></html>`, {
    status,
    headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow", "Referrer-Policy": "no-referrer" },
  });
}

const gone = () => page("Link no longer valid",
  `<p>This link has expired or was used already. Links work for 48 hours, once.</p>
<p>If you have not confirmed yet, <a href="/#get">download Lean</a>; the alpha is open to everyone now.</p>`, 404);

function tokenOf(request) {
  const t = new URL(request.url).searchParams.get("t") || "";
  return TOKEN.test(t) ? t : null;
}

export async function onRequestGet({ request, env }) {
  const t = tokenOf(request);
  if (!t || !env.ALPHA) return gone();
  const pending = await env.ALPHA.get("pending:" + t, "json");
  if (!pending) return gone();
  return page("Confirm your request",
    `<p>Confirm the request for the closed alpha of Lean with the address <b>${esc(pending.email)}</b>.</p>
<form method="post" action="/confirm?t=${t}"><p><button type="submit">Confirm my request</button></p></form>
<p class="dim">If you did not ask for this, close the page: without the confirmation the request is deleted by itself within 48 hours.</p>`);
}

export async function onRequestPost({ request, env, waitUntil }) {
  const t = tokenOf(request);
  if (!t || !env.ALPHA) return gone();
  const kv = env.ALPHA;
  const pending = await kv.get("pending:" + t, "json");
  if (!pending) return gone();
  const key = "alpha:" + pending.email;
  const [existing, meta] = await Promise.all([kv.get(key, "json"), kv.get("meta:count", "json")]);
  let n = existing && existing.n;
  if (!existing) {
    // Not atomic: two confirmations in the same instant can get the same number. The date decides then.
    n = ((meta && Number(meta.n)) || 0) + 1;
    await Promise.all([
      kv.put(key, JSON.stringify({ ...pending, n, confirmed: new Date().toISOString() })),
      kv.put("meta:count", JSON.stringify({ ...(meta || {}), n })),
    ]);
    const notice = notify(env, n);
    if (waitUntil) waitUntil(notice);
  }
  await Promise.all([kv.delete("pending:" + t), kv.delete("pending-email:" + pending.email)]);
  const place = n <= ROUND_SEATS
    ? `You are on the list for the first round of ${ROUND_SEATS} seats. Invitations go out in small batches, in the order the requests came in.`
    : `The first round of ${ROUND_SEATS} seats is taken, so you are on the waiting list. Seats open up in later rounds, in the order the requests came in.`;
  return page("Request confirmed", `<p>Thank you. Your address is confirmed.</p><p>${place}</p><p><a href="/">Back to the home page</a></p>`);
}

export const onRequest = () => new Response("Method not allowed\n", { status: 405 });
