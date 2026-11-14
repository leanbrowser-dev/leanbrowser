# Making Lean public

The repository is private during the closed alpha. This lists what is still open before the
source is made public.

## Before the switch

Run both checks; later commits may have added something:

    git grep -nIiE "<employer name>|<employer domain>|<own name>"
    gitleaks detect            # secrets, across the whole history

- A licence file. Without one, nobody may legally use or change the code. MIT is the usual choice
  for a tool like this; GPL if changes by others must stay open.
- A way to report security problems (a `SECURITY.md` with the contact address), since Lean handles
  logins and runs a local server.
- The alpha page says "closed alpha / request access". If the source is public, change the page:
  the form then gives early builds and a direct line, not access.

## How people get the app

Building from source needs only the Command Line Tools. Handing out a built `Lean.app` without an
Apple Developer ID (99 USD a year) and notarisation means every tester sees a Gatekeeper warning
and has to allow the app by hand. The Developer ID also matters for Proton Pass: the Keychain ties
the session key to the app's signature, and an ad hoc signature changes with every build.

## The website

`site/` is self-contained and is deployed with `npx wrangler pages deploy`. It works the same from
a private or a public repository, and Cloudflare Pages can also build from a sub-folder of a
repository if deployment on push is wanted later.
