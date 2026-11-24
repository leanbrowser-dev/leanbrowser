try {
    const r = await fetch("/rest/api/3/issue/" + encodeURIComponent(key) + "?fields=status,resolution", { credentials: "same-origin" });
    if (!r.ok) { return ""; }
    const j = await r.json();
    const res = j.fields.resolution && j.fields.resolution.name ? String(j.fields.resolution.name).replace(/\|/g, "/") : "";
    return j.fields.status.name + "|" + j.fields.status.statusCategory.key + "|" + res;
} catch (e) { return ""; }
