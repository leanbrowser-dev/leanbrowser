try {
    const r = await fetch("/api/v1/tickets/brief?keys=" + encodeURIComponent(key), { credentials: "same-origin" });
    if (!r.ok) { return ""; }
    const t = (await r.json()).find((x) => x.key === key);
    return t ? String(t.status) : "";
} catch (e) { return ""; }
