// POST /api/alpha -- takes a request for the closed alpha (KV namespace bound as ALPHA).
// A new address is not on the list yet: it gets a mail with a link, and the request counts once
// the person confirms it on the page behind that link (functions/api/confirm.js). So a mistyped
// address never reaches the list, and nobody is put on it with someone else's address.
//
// Keys:  pending:<token>        a request waiting for its confirmation, 48 hours (expires by itself)
//        pending-email:<email>  the token of that request, so an address gets one mail per 48 hours
//        alpha:<email>          a confirmed request: email, the optional answers, times, number
//        meta:count             {n, day, today}: confirmed requests in total, new requests on `day`
//        rl:<hash>              new requests from one IP address in the last hour (expires by itself)
//
// What one anonymous request can cost is fixed: four reads, and for a new address four writes and
// one mail. Nothing here lists the store, so the cost does not grow with the number of requests.
// Without the secret RESEND_API_KEY no mail can go out; then a request is stored at once, as
// before the confirmation existed.
//
// The answer is the same for a new address and for one that is already stored, and the limits
// are checked before the lookup, so the form cannot be used to find out who is on the list.

// Seats in the first round of invitations. Requests after that are stored the same way and are
// told that they are on the waiting list.
const ROUND_SEATS = 50;
// New requests per day (confirmation mails included). Four writes each stays under the 1000
// writes a day of the free KV plan, with room for the confirmations.
const DAILY_CAP = 200;
// How long a confirmation link works, and how long an address waits before it can get another.
const PENDING_SECONDS = 48 * 3600;
// New requests per hour from one IP address.
const IP_CAP = 3;
const MAX_BODY = 4096;
// More than BURST requests within BURST_MS from one IP address are refused. Counted in the memory
// of this running instance only: Cloudflare runs many instances and replaces them at will, so
// this slows a simple script down and promises nothing more. A rate limiting rule in the
// Cloudflare dashboard is the real one (see site/README.md).
const BURST = 2;
const BURST_MS = 5000;
const recent = new Map();

function tooFast(ip, now) {
  if (recent.size > 5000) recent.clear();
  const times = (recent.get(ip) || []).filter((t) => now - t < BURST_MS);
  times.push(now);
  recent.set(ip, times);
  return times.length > BURST;
}

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

const text = (v, max) => String(v ?? "").replace(/[\u0000-\u001f]/g, " ").trim().slice(0, max);

// The body as text, or null once it is longer than `max` bytes. Content-Length is not trusted:
// a sender can leave it out.
async function readLimited(request, max) {
  if (Number(request.headers.get("Content-Length") || 0) > max) return null;
  if (!request.body) return "";
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  return new TextDecoder().decode(all);
}

// Requests stored so far, by listing. Only used once, when meta:count does not exist yet.
async function countByListing(kv) {
  let n = 0, cursor;
  do {
    const page = await kv.list({ prefix: "alpha:", cursor });
    n += page.keys.length;
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);
  return n;
}

// Key for the hourly limit of one IP address. The day is part of the hash, so the same address
// gives a different key tomorrow, and the address cannot be read back from the key.
async function limitKey(ip, day) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(day + "|" + ip));
  return "rl:" + [...new Uint8Array(bytes)].slice(0, 16).map((b) => b.toString(16).padStart(2, "0")).join("");
}

import { send, OWNER } from "../../lib/resend.js";

// Tells the owner that a request is on the list. The mail carries the number in the queue and
// nothing else: no address, no answers, no IP.
export async function notify(env, n) {
  const seats = n <= ROUND_SEATS ? `Seat ${n} of ${ROUND_SEATS} in the first round.` : `Waiting list, the first ${ROUND_SEATS} seats are taken.`;
  await send(env, {
    to: OWNER,
    subject: `Lean alpha: request ${n}`,
    text: `Request ${n} for the closed alpha came in and its address is confirmed. ${seats}\n\n`
      + `Who it is, from the folder site/ of the repository:\n\n`
      + `  npx wrangler kv key list --binding ALPHA --remote --prefix "alpha:"\n`,
  }, `notice ${n}`);
}

export { ROUND_SEATS };

// 26 random base32 characters (130 bits): the link cannot be guessed.
function token() {
  const bytes = crypto.getRandomValues(new Uint8Array(17));
  const abc = "abcdefghijklmnopqrstuvwxyz234567";
  let bits = 0, value = 0, out = "";
  for (const b of bytes) {
    value = (value << 8) | b; bits += 8;
    while (bits >= 5) { out += abc[(value >>> (bits - 5)) & 31]; bits -= 5; }
  }
  return out.slice(0, 26);
}

function confirmationMail(link) {
  return "Hello,\n\n"
    + "someone, probably you, asked for a seat in the closed alpha of Lean, the keyboard browser, with\n"
    + "this address. To confirm it, open this link and press the button there:\n\n"
    + link + "\n\n"
    + "The link works for 48 hours. If you did not ask, ignore this mail: without the confirmation\n"
    + "the request is deleted by itself and you will not hear from us again.\n\n"
    + "Lean - https://www.leanbrowser.dev\n";
}

const sameHost = (origin, url) => {
  try {
    return new URL(origin).host === new URL(url).host;
  } catch {
    return false; // "null" and other values that are not a URL
  }
};

export async function onRequestPost({ request, env, waitUntil }) {
  // Only the site's own form may post here. Programs that send no Origin get past this; the
  // limits below are what holds them.
  const origin = request.headers.get("Origin");
  if (origin && !sameHost(origin, request.url)) return json({ ok: false }, 403);

  const busy = "The list takes no more requests right now. Try again later, or write to hello@leanbrowser.dev.";
  const ip = request.headers.get("CF-Connecting-IP") || "unknown";
  if (tooFast(ip, Date.now())) return json({ ok: false, error: busy }, 429);

  const raw = await readLimited(request, MAX_BODY);
  if (raw === null) return json({ ok: false }, 413);
  let data;
  try {
    data = JSON.parse(raw);
  } catch {
    return json({ ok: false, error: "The request could not be read." }, 400);
  }
  if (!data || typeof data !== "object") return json({ ok: false, error: "The request could not be read." }, 400);

  // The hidden field is filled by bots only. Answer as if it worked and store nothing.
  if (typeof data.website === "string" && data.website !== "") return json({ ok: true });

  const email = text(data.email, 255).toLowerCase();
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    return json({ ok: false, error: "Enter an email address, such as you@example.com." }, 400);
  }

  const kv = env.ALPHA;
  if (!kv) return json({ ok: false }, 500);
  const key = "alpha:" + email;
  const day = new Date().toISOString().slice(0, 10);
  const ipKey = await limitKey(ip, day);

  const [existing, storedMeta, fromThisIp] = await Promise.all([
    kv.get(key, "json"),
    kv.get("meta:count", "json"),
    kv.get(ipKey, "json"),
  ]);
  // The limits come before the lookup: an address that is stored and one that is not get the
  // same refusal.
  const sent = Number(fromThisIp) || 0;
  if (sent >= IP_CAP) return json({ ok: false, error: busy }, 429);
  const meta = storedMeta && Number.isInteger(storedMeta.n)
    ? storedMeta
    : { n: await countByListing(kv), day, today: 0 };
  const today = meta.day === day ? Number(meta.today) || 0 : 0;
  if (today >= DAILY_CAP) return json({ ok: false, error: busy }, 429);

  // Whether the first round is taken. It depends on the total alone, never on the address, so
  // the answer stays the same for an address that is stored and one that is not.
  const full = meta.n >= ROUND_SEATS;

  // A second request from the same address keeps the first date and number, and is answered
  // like a first one.
  const confirm = Boolean(env.RESEND_API_KEY);
  if (existing) return json({ ok: true, full, confirm });

  const answers = {
    email,
    browser: text(data.browser, 40),
    vim: text(data.vim, 20),
    note: text(data.note, 300),
    at: new Date().toISOString(),
  };
  if (confirm) {
    // One mail per address and 48 hours, so the form cannot be used to flood someone's inbox.
    if (await kv.get("pending-email:" + email)) return json({ ok: true, full, confirm });
    const t = token();
    await Promise.all([
      kv.put("pending:" + t, JSON.stringify(answers), { expirationTtl: PENDING_SECONDS }),
      kv.put("pending-email:" + email, t, { expirationTtl: PENDING_SECONDS }),
      kv.put("meta:count", JSON.stringify({ n: meta.n, day, today: today + 1 })),
      kv.put(ipKey, JSON.stringify(sent + 1), { expirationTtl: 3600 }),
    ]);
    const link = new URL("/confirm?t=" + t, request.url).toString();
    const mail = send(env, { to: email, subject: "Confirm your request for the Lean alpha", text: confirmationMail(link), replyTo: OWNER }, "confirmation");
    if (waitUntil) waitUntil(mail);
    return json({ ok: true, full, confirm });
  }

  // Not atomic: two requests in the same instant can get the same number. The date decides then.
  const n = meta.n + 1;
  await Promise.all([
    kv.put(key, JSON.stringify({ ...answers, n })),
    kv.put("meta:count", JSON.stringify({ n, day, today: today + 1 })),
    kv.put(ipKey, JSON.stringify(sent + 1), { expirationTtl: 3600 }),
  ]);
  // After the answer, so a slow mail service does not keep the sender waiting.
  const notice = notify(env, n);
  if (waitUntil) waitUntil(notice);
  return json({ ok: true, full, confirm });
}

export const onRequest = () => json({ ok: false }, 405);
