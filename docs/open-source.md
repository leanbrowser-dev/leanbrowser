# Lean in public

The repository (`leanbrowser-dev/leanbrowser`) is public since 08.12.2026, under the MIT licence
(`LICENSE`); `SECURITY.md` says how to report a weakness. Before the switch the history was checked:
no secrets (gitleaks), no work addresses, every commit authored as `Lean <hello@leanbrowser.dev>`.
Keep it that way: run `gitleaks detect` before pushing larger changes.

Still to decide in the repository settings: Issues and pull requests (on, off, or Issues only), and
private vulnerability reporting (Security -> Advisories), which `SECURITY.md` can then name besides
the mail address.

The testers' own links (`/get/<code>`, see `site/README.md`) keep working; with public releases
they are no longer needed, and `site/testers.py` can be retired later.

## How people get the app

Releases come from the release workflow (`.github/workflows/release.yml`, see "Releases" in the
README): ad hoc signed, not notarised. Anyone can download them, and GitHub Actions minutes for a
public repository are free (macOS runners included).

Without an Apple Developer ID (99 USD a year, enrolled with a personal Apple ID, not an
employer's team) and notarisation, a build downloaded with a browser is blocked by Gatekeeper and
has to be allowed by hand (`xattr -dr com.apple.quarantine Lean.app`). This is the biggest hurdle
for strangers.

## Extensions (Proton Pass): open before more people use it

- Extensions get every permission they ask for, on every site, once listed. Consider showing
  what an extension asks for when it is added, as Safari does.
- Build with the hardened runtime (`codesign -o runtime`), and check that extensions still load.
- Only Proton Pass has been used with a real vault, and only by the maintainer. Tell testers
  that other Safari extensions are untested.
- WebKit keeps extension storage (the Proton sign-in) in `~/Library/WebKit/local.lean.browser`.
  Check the modes of the folder (not its contents), as for `~/.config/lean`.

## Linux

Done since 18.11.2026 (GTK 4, WebKitGTK; see "Linux (early)" in the README). Each release has
tar files for x86_64 and arm64 and a pacman package; `linux/arch/aur` is ready for the AUR.
Flatpak and a Debian package do not exist yet.

## The website

`site/` is self-contained and is deployed with `./site/deploy.sh`. It works the same from a
private or a public repository.
