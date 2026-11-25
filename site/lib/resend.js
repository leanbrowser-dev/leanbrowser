// Sends one mail through Resend (resend.com), if the secret RESEND_API_KEY is set. Used by the
// alpha form: the confirmation mail to the person who asked, and the notice to the owner.
// Returns true if Resend took the mail. A failure is logged (without addresses) and swallowed.
export const FROM = "Lean alpha <alpha@leanbrowser.dev>";
export const OWNER = "hello@leanbrowser.dev";

export async function send(env, { to, subject, text, replyTo }, label) {
  // The log lines hold the label and Resend's answer, never an address. Read them with
  //   npx wrangler pages deployment tail --project-name leanbrowser
  if (!env.RESEND_API_KEY) {
    console.log(`${label}: not sent, the secret RESEND_API_KEY is not set in this deployment`);
    return false;
  }
  // A pasted key can carry a space, a line end or quotes around it.
  const key = String(env.RESEND_API_KEY).trim().replace(/^["']|["']$/g, "");
  try {
    const answer = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": "Bearer " + key, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM, to: [to], subject, text, ...(replyTo ? { reply_to: replyTo } : {}) }),
      signal: AbortSignal.timeout(5000),
    });
    const said = (await answer.text()).slice(0, 300);
    console.log(`${label}: Resend answered ${answer.status} ${answer.ok ? "" : said}`);
    // Enough to see a wrong paste, without showing the key: its length and whether it looks like one.
    if (answer.status === 401) {
      console.log(`${label}: the stored key has ${key.length} characters, `
        + `${/^re_[A-Za-z0-9_]+$/.test(key) ? "and the form of a Resend key" : "and not the form of a Resend key (re_...)"}`
        + `${key.length !== String(env.RESEND_API_KEY).length ? "; spaces or quotes around it were removed" : ""}`);
    }
    return answer.ok;
  } catch (e) {
    console.log(`${label}: Resend was not reached (${e && e.name})`);
    return false;
  }
}
