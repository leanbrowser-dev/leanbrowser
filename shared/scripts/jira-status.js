try {
    const r = await fetch("/rest/api/3/issue/" + encodeURIComponent(key) + "?fields=status", { credentials: "same-origin" });
    if (!r.ok) { return ""; }
    const j = await r.json();
    return j.fields.status.name + "|" + j.fields.status.statusCategory.key;
} catch (e) { return ""; }
