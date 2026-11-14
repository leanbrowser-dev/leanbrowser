// POST /api/alpha -- stores a request for the closed alpha in the KV namespace bound as ALPHA.
// Stored with a request: email, the optional answers, the time, the number in the queue.
// Stored apart from it, for one hour: a one-way hash of the sender's IP address, to limit abuse.
//
// Keys:  alpha:<email>   one request
//        meta:count      {n, day, today}: requests in total, and how many on `day`
//        rl:<hash>       new requests from one address in the last hour (expires by itself)
//
// What one anonymous request can cost is fixed: three reads, and for a new address three writes.
// Nothing here lists the store, so the cost does not grow with the number of requests.
//
// The answer is the same for a new address and for one that is already stored, and the limits
// are checked before the lookup, so the form cannot be used to find out who is on the list.

// Seats in the first round of invitations. Requests after that are stored the same way and are
// told that they are on the waiting list.
const ROUND_SEATS = 50;
// New requests per day. Three writes each stays under the 1000 writes a day of the free KV plan.
const DAILY_CAP = 300;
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

const sameHost = (origin, url) => {
  try {
    return new URL(origin).host === new URL(url).host;
  } catch {
    return false; // "null" and other values that are not a URL
  }
};

export async function onRequestPost({ request, env }) {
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
  if (existing) return json({ ok: true, full });

  // Not atomic: two requests in the same instant can get the same number. The date decides then.
  const n = meta.n + 1;
  await Promise.all([
    kv.put(key, JSON.stringify({
      email, n,
      browser: text(data.browser, 40),
      vim: text(data.vim, 20),
      note: text(data.note, 300),
      at: new Date().toISOString(),
    })),
    kv.put("meta:count", JSON.stringify({ n, day, today: today + 1 })),
    kv.put(ipKey, JSON.stringify(sent + 1), { expirationTtl: 3600 }),
  ]);
  return json({ ok: true, full });
}

export const onRequest = () => json({ ok: false }, 405);
