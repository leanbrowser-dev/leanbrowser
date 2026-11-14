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

Building from source needs only the Command Line Tools. Built apps come from the release
workflow (`.github/workflows/release.yml`, see "Releases" in the README): ad hoc signed, not
notarised, as pre-releases of the private repository, so only invited people can download them.

Without an Apple Developer ID (99 USD a year, enrolled with a personal Apple ID, not an
employer's team) and notarisation, a build downloaded with a browser is blocked by Gatekeeper and
has to be allowed by hand. The Developer ID also matters for Proton Pass: the Keychain ties the
session key to the app's signature, and an ad hoc signature changes with every build, so every
update makes macOS ask for the login password again. Lean announces that window, but only a
stable signature removes it.

## Proton Pass: open before more people use it

- The session key reaches `pass-cli` through its environment, readable by other programs of
  the same user while it runs. Check whether the CLI takes the key another way.
- Build with the hardened runtime (`codesign -o runtime`), and check nothing breaks.
- An item saved for `example.com` fills on any subdomain without asking. Ask instead, or use a
  list of public suffixes.
- Idle sign-out is 60 minutes by default; consider less.
- The fill path has been used with a real vault only by the maintainer. Tell testers the
  integration is experimental; it is off by default.

## Linux

Not started. Lean is written against AppKit and WKWebView, so a Linux version is a second
program: a GTK4 + WebKitGTK shell in a folder of its own (`linux/`), sharing the injected page
scripts and the default keys and commands once those are moved out of the Swift sources into
plain files. Flatpak is the fitting bundle (its GNOME runtime ships WebKitGTK).

## The website

`site/` is self-contained and is deployed with `npx wrangler pages deploy`. It works the same from
a private or a public repository, and Cloudflare Pages can also build from a sub-folder of a
repository if deployment on push is wanted later.
