# leanbrowser.dev

The website of Lean: one page with the downloads, the docs, and a privacy page. Static files on
Cloudflare Pages, one Pages Function, one KV namespace. No build step, no dependencies.

## Files

- `public/index.html` -- the page
- `public/privacy.html` -- what the site and the alpha form store
- `public/imprint.html` -- name and place of the site's owner, required in Austria. Kept out of search
  engines (`noindex`) and out of the sitemap, but linked in every footer: it has to stay reachable.
- `public/docs/` -- the documentation, one plain HTML page per topic
- `public/shots/` -- screenshots of Lean, shown on `/docs/` and on the home page
- `public/card.png` -- the picture shown when a link to the site is shared (1200 x 630)
- `public/sitemap.xml`, `public/robots.txt`, `public/404.html` -- for search engines and wrong addresses
- `public/docs/docs.js` -- builds the docs navigation, "On this page", previous and next, copy buttons
- `public/style.css` -- layout and the nine themes (colours of the Ghostty themes of the same name)
- `public/app.js` -- the working demo window, theme switching, bar charts, the alpha form
- `public/fonts/` -- JetBrains Mono, served from the site itself (no font service)
- `public/_headers` -- security headers and font caching, read by Cloudflare Pages
- `functions/api/alpha.js` -- `POST /api/alpha`, stores an alpha request, sends a notice without personal data
- `wrangler.toml` -- Pages project name, output folder, KV binding
- `dev.mjs` -- local preview server
- `changes.py` -- writes the page of changes from the git history
- `deploy.sh` -- runs `changes.py`, then uploads the site

## Preview on this Mac

    node site/dev.mjs          # http://127.0.0.1:8787/

The form works in the preview. Requests go to a store in memory, are printed in the terminal and
are gone when the server stops.

## What must stay true

- Every number on the page comes from `bench/results/`. After a new benchmark run, update the bars
  in `index.html` (`data-v`) and the date in the note below them.
- The keys on the page and in the demo are Lean's default keys. If a default changes in
  `shared/defaults.json`, change it here too.
- The docs under `public/docs/` restate the main `README.md` for users: keys, commands, config
  keys and defaults, extensions and Proton Pass, limits. Change the page when the README section changes.
  To add a page, copy an existing one and add it to the `NAV` list at the top of `docs.js`.
- The "Left out" list mirrors "Not implemented" in the main `README.md`.
- The demo uses invented hosts and tickets (`tracker.example.com`, `WEB-214`). Never put real
  host names, tickets or projects on the site.
- `privacy.html` lists exactly what `functions/api/alpha.js` stores. Change both together.
- The site loads nothing from other hosts. `_headers` enforces that; do not loosen it for a
  tracker or a font service.

## Search engines and shared links

Every page has a title, a description, a canonical address on `www.leanbrowser.dev`, and the tags
that social networks and chat apps read for the preview (`og:` and `twitter:`), all pointing at
`card.png`. The home page also carries a `SoftwareApplication` description as JSON-LD.

- A new page needs the same block of tags in its `<head>` (copy it from a neighbour and change
  title, description and the two addresses) and a line in `sitemap.xml`.
- Addresses are written without `.html` (`/docs/keys`), as Cloudflare Pages serves them.
- `robots.txt` allows everything except `/api/`. To keep AI crawlers out, turn on "Block AI bots"
  for the domain in the Cloudflare dashboard, or add their user agents to `robots.txt`.
- After the first deployment, add the site in Google Search Console and Bing Webmaster Tools and
  submit `https://www.leanbrowser.dev/sitemap.xml`. Both verify ownership with a DNS TXT record.
- `/docs/` opens with screenshots; the install steps are in the release notes on GitHub, and the
  home page's "Get it" row links there. The alpha form (`functions/api/alpha.js`) is no longer on
  the page; its endpoint and the stored requests stay until the alpha data is deleted as promised.

## Screenshots

The pictures in `public/shots/` show a throwaway Lean with invented pages (a tracker, a shop, a
dashboard), never real tabs. Do not put a screenshot of real work on the site.

    ./build.sh && python3 site/shots/retake.py

`shots/retake.py` serves the invented pages, starts a Lean with its own config folder
(`LEAN_CONFIG_DIR`, `LEAN_EPHEMERAL=1`), puts it into each state with key presses and photographs
the window with `screencapture -l`. The terminal it runs in needs the macOS permissions
Accessibility and Screen Recording. The script has not yet completed a full run: look at every
picture before deploying.

## First deployment

Done once. `wrangler` is run through `npx`, nothing is installed.

    cd site
    npx wrangler login                          # opens Cloudflare in the browser
    npx wrangler kv namespace create ALPHA      # prints an id

Put the printed id into `wrangler.toml` in place of `REPLACE_WITH_NAMESPACE_ID`, then:

    npx wrangler pages deploy                   # first run asks to create the project "leanbrowser"

Then in the Cloudflare dashboard: Workers & Pages -> leanbrowser -> Custom domains -> add
`www.leanbrowser.dev` and `leanbrowser.dev`. The domain is on the same Cloudflare account, so the
DNS records are created for you. Redirect one name to the other with a redirect rule (Rules ->
Redirect Rules) so the site has a single address; the page's metadata uses `www.leanbrowser.dev`.

## Later deployments

    ./site/deploy.sh

It runs `changes.py` and then `npx wrangler pages deploy`. Commit before deploying, so the newest
change is on the page of changes.

The upload is a copy of `public/` (`.dist`, removed afterwards) in which every page asks for
`style.css`, `app.js` and `docs.js` with a version in the address (`/style.css?v=043b654d71`). The
version is taken from the file's content. Reason: on the domain, Cloudflare tells browsers to keep
`.css` and `.js` files for four hours (the zone's "Browser Cache TTL"), so without it visitors see
new pages with the old stylesheet. Do not deploy with plain `wrangler pages deploy`; it skips this.

## The page of changes

`/changes` shows the git history as a graph with two lanes, app and website, and the home page
shows the newest six. `changes.py` writes both (`public/changes.html`, `public/changes-latest.html`)
from `git log`; the two files are not committed. They change only when the site is deployed: a
commit or a push alone does not update the page.

- Public are a commit's first line, short hash, date and version. Never the body.
- Listed are the types `feat`, `fix`, `perf`, `refactor` and the first commit. `docs`, `chore`,
  `build`, `test` and the like are left out.
- Lanes come from the files a commit touches (`lane()` in `changes.py`): only `site/` files go on
  the website lane; `linux/` files go on the Linux lane when no macOS files are touched or the
  subject names Linux; everything else (the Mac and the shared code) on the app lane. A scope
  such as `(site)` or `(linux)` overrides that. The Linux lane stays after a merge, since it is
  decided by files, not by branch.
- An unmerged branch named like a lane (`LANES` in `changes.py`) shows on that lane as well.
  Merge commits are never listed.
- `[private]` anywhere in a subject keeps that commit off the page.
- The script stops if a subject contains an email address, a link or an IP address.
- The version is the commit's number plus the same offset as in `build.sh` (`OFFSET`).

So: write the first line of a commit as something a stranger may read.

## Alpha requests

Each request is one KV entry with the key `alpha:<email>` and the value

    {"email": "...", "n": 12, "browser": "Arc", "vim": "daily", "note": "...", "at": "2026-11-14T08:30:00.000Z"}

The first round has 50 seats (`ROUND_SEATS` in `alpha.js`, and the same number in the form's header in
`index.html` and in the message in `app.js`). Later requests are stored the same way and are told
they are on the waiting list.

`n` is the place in the queue; invite in that order. It is not shown to the sender. A second
request from the same address changes nothing and gets the same answer as a first one, so the
form cannot be used to find out whether an address is on the list.

    cd site
    npx wrangler kv key list --binding ALPHA --remote --prefix "alpha:"    # all requests
    npx wrangler kv key get --binding ALPHA --remote "alpha:you@example.com"
    npx wrangler kv key delete --binding ALPHA --remote "alpha:you@example.com"   # a removal request

Two kinds of other keys sit in the same namespace: `meta:count` (`{n, day, today}`, the running
total and how many requests came in on `day`) and `rl:<hash>` (new requests from one IP address in
the last hour; they expire by themselves). Deleting a request does not lower `meta:count`, so
queue numbers are never given twice. Deleting `meta:count` makes the next request count the
stored requests once and start from there.

Guards: a hidden field that only bots fill in, a check that the request comes from the site's own
form, a 4 KB limit on the body, at most 3 new requests an hour from one IP address and 300 new
requests a day in total (`IP_CAP` and `DAILY_CAP` in `alpha.js`). One request costs three KV reads
and, for a new address, three writes, whatever the size of the list; 300 a day stays inside the
free KV plan. Over a limit the form says to try again later.

The function also refuses more than 2 requests within 5 seconds from one IP address. That count
lives in the memory of one running instance, and Cloudflare runs many and replaces them at will,
so it only slows a simple script down.

These limits bound what the store and the account can be made to do. They do not stop someone
from using up the day's 300 with made-up addresses, which closes the form for real people until
midnight UTC. There is no confirmation email, so an address is not proven to belong to the sender.

### The rate limiting rule (set on 14 November 2026)

The limit that holds is Cloudflare's own, which counts before the function runs. It is set on a
zone, so it covers the site on its own domain (leanbrowser.dev). Cloudflare's documentation does
not say whether it also covers the `*.pages.dev` address; assume it does not.

Dashboard → the zone → Security → WAF → Rate limiting rules → Create rule:

- If incoming requests match: URI Path equals `/api/alpha`
- With the same characteristics: IP
- When rate exceeds: 2 requests per 10 seconds
- Then take action: Block, for 10 seconds

The free plan allows one such rule, a period of 10 seconds, a block of 10 seconds, counting by IP
and matching on the path. A 5 second period is not offered there. The counters lag by up to a few seconds, so a burst can get a few requests through
before the block starts. If junk still arrives, add Cloudflare Turnstile to the form and verify
its token in `alpha.js`.

### Confirmation mail and the notice for each request

With the secret `RESEND_API_KEY`, the form confirms an address before the request counts
(since 25.11.2026; a mistyped address had bounced):

1. `alpha.js` stores the request as `pending:<token>` (and `pending-email:<email>`) for 48 hours
   and sends one mail with the link `/confirm?t=<token>` to the address, through Resend.
   An address gets at most one such mail in 48 hours, so the form cannot flood someone's inbox.
2. `functions/confirm.js`: opening the link shows a page with a button and changes nothing, as
   mail services open links to scan them. The button moves the request to `alpha:<email>` with
   the next number and removes the pending keys.
3. Then one notice goes to hello@leanbrowser.dev: the number in the queue and nothing a person
   typed.

The confirmation mail gives Resend the address; `privacy.html` says so. Unconfirmed requests
expire by themselves. Without the secret, a request is stored at once, as before, and no mail
goes out. `lib/resend.js` sends both mails; a failure is logged and swallowed.

Set up once:

1. Create an account at resend.com and add the domain `leanbrowser.dev` there.
2. Create the DNS records Resend shows, in the Cloudflare dashboard, set to "DNS only". They sit
   on `resend._domainkey` and on the subdomain `send`. Do not change the domain's own MX and SPF
   records: those are Proton's.
3. When Resend shows the domain as verified, create an API key with "Sending access" only.
4. Store it as a secret and deploy:

       cd site
       npx wrangler pages secret put RESEND_API_KEY     # paste the key when asked
       npx wrangler pages deploy

Pasting the key at wrangler's hidden prompt stored a wrong value once (Resend answered 401).
Piping it in is reliable: `printf '%s' "$KEY" | npx wrangler pages secret put RESEND_API_KEY`.
A secret reaches only deployments made after it was set, so deploy again after changing it.

If no mail comes, read the function's log while a request with a new address is sent. The
function logs one line per notice, with the number and Resend's answer, never an address:

    npx wrangler pages deployment list --project-name leanbrowser      # the newest id
    npx wrangler pages deployment tail <id> --project-name leanbrowser

`Resend answered 200` means sent (then look in the spam folder and in Resend under Emails),
401 a wrong key, 403 a domain Resend has not verified. No line at all: the address was already
stored, or a limit refused the request.

To stop the mails: `npx wrangler pages secret delete RESEND_API_KEY`. Resend's free plan sends
100 mails a day; the form can take 300 requests a day, so on a busy day some notices are missing.

The privacy page promises: the data is used for the invitation only, is deleted on request, and
all of it is deleted when the alpha ends. Keep those promises or change the page first.

## Downloads for testers

Since 08.12.2026 the repository is public and anyone can download its releases, so these links are
no longer needed; they keep working until they are retired. Before that, each tester got a link
of their own, `https://www.leanbrowser.dev/get/<code>`: a page with the newest build, the
install steps for macOS and Linux, and the checksums. No GitHub account, no source.

    python3 site/testers.py add "Name"      # a new link; send it to the tester
    python3 site/testers.py list            # who has a link, downloads, last download
    python3 site/testers.py revoke CODE     # the link stops working (restore CODE undoes it)
    python3 site/testers.py upload [TAG]    # put a release (default: the newest) behind all links
    python3 site/testers.py build           # which build the links lead to

The usual round: `gh workflow run release.yml`, wait for the release, `testers.py upload`. Every
link then leads to it; testers do not need a new link.

Everything is in the KV namespace `DOWNLOADS` (binding in `wrangler.toml`): `code:<code>` per
tester, `use:<code>` with the download count, `build:latest`, and the files in parts of 20 MiB
(`file:<tag>/<name>:<i>`; KV takes at most 25 MiB per value, R2 is not enabled on the account).
`functions/get/[[path]].js` serves them. A code is 130 random bits, so it cannot be guessed; a wrong
or revoked one gets a plain 404. The page sends `Referrer-Policy: no-referrer` and `noindex`, and
`robots.txt` keeps `/get/` out of search engines.

A file download costs one KV write (`use:`); the free plan allows 1000 writes a day. An upload of
a release is about seven writes. After an upload the parts of the previous build stay stored;
`python3 site/testers.py prune`, run by hand, removes the parts of every build except the one
the links serve; wrangler asks before it deletes.

## Email: hello@leanbrowser.dev

The address is on the page, on the privacy page and in the form's error message. It must exist
before the site goes public. Two ways; they exclude each other, because a domain's mail (its MX
records) can point to one provider only.

**A. Cloudflare Email Routing (free, receive only).** Dashboard -> leanbrowser.dev -> Email ->
Email Routing -> enable, add the address `hello` and the private mailbox it forwards to, confirm
the link Cloudflare sends there. Mail to hello@ then lands in the private mailbox. Answers go out
from the private address, unless the mailbox can send under another name (Gmail: "Send mail as"
with an SMTP service).

**B. Proton Mail with the domain (send and receive).** Needs a paid Proton plan. Proton Mail ->
Settings -> Domain names -> add `leanbrowser.dev`, then create the records Proton shows (one TXT
to verify, MX, SPF, DKIM, DMARC) under DNS in the Cloudflare dashboard, set to "DNS only". Then
add the address `hello`. Mail is sent and received as hello@leanbrowser.dev.

Decided on 14 November 2026: B, Proton Mail. Do not turn on Cloudflare Email Routing for this
domain; it would replace Proton's MX records.

## X and GitHub

The Links row of `index.html` links `https://x.com/leanbrowser` and shows "GitHub (soon)" as plain
text. When the source is public, turn that into a link to the repository. `twitter:site` in the
page's head names the same account.

## Ko-fi

The page is `https://ko-fi.com/leanbrowserdev`. It is linked in `index.html` twice: the Coffee row and
the Links row.

## Before the site goes public

- [x] `hello@leanbrowser.dev` receives mail (Proton; tested from Gmail and through Resend on 14 November 2026)
- [ ] `ko-fi.com/leanbrowserdev` opens the right page and has a payout method connected
- [x] Imprint page with name and place, linked in the footer. Add the full postal address if Lean is ever sold.
- [ ] `privacy.html` read and agreed with, word by word
- [x] KV namespace id in `wrangler.toml`
- [x] Custom domains added, one redirecting to the other (`leanbrowser.dev` to `www.leanbrowser.dev`)
- [x] The form tried once on the live site, and the entry found with `kv key list`
- [x] Rate limiting rule on `/api/alpha` (tested: the third quick request gets Cloudflare's error 1015)
- [x] Notice mail for a new request arrives at hello@
- [ ] Test requests removed from the store (`kv key delete`), and `meta:count` deleted if the queue should start at 1
