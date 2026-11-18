#!/usr/bin/env python3
"""Points the AUR package (linux/arch/aur) at a release of Lean.

    python3 linux/arch/update-aur.py            # the newest release
    python3 linux/arch/update-aur.py v0.112     # a given one

Reads the release's SHA256SUMS with `gh` and writes pkgver, pkgrel=1 and the checksums of both
Linux tarballs into PKGBUILD and .SRCINFO. It changes only those two files; publishing them to the
AUR (a git push to aur.archlinux.org) is a separate, manual step.
"""
import pathlib
import re
import subprocess
import sys

REPO = "leanbrowser-dev/leanbrowser"
ARCHES = ("x86_64", "aarch64")
HERE = pathlib.Path(__file__).resolve().parent / "aur"


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def newest_tag():
    # Releases are pre-releases, so `gh release view` without a tag (the "latest" one) finds none.
    lines = gh("release", "list", "-R", REPO, "-L", "1", "--json", "tagName", "-q", ".[].tagName").split()
    if not lines:
        sys.exit("no release found")
    return lines[0]


def checksums(tag):
    sums = {}
    for line in gh("release", "download", tag, "-R", REPO, "-p", "SHA256SUMS", "-O", "-").splitlines():
        digest, _, name = line.partition("  ")
        sums[name.strip().lstrip("*")] = digest
    out = {}
    for arch in ARCHES:
        name = f"lean-{tag}-linux-{arch}.tar.gz"
        if not re.fullmatch(r"[0-9a-f]{64}", sums.get(name, "")):
            sys.exit(f"{tag}: SHA256SUMS has no checksum for {name}")
        out[arch] = sums[name]
    return out


def replace(text, pattern, value, path):
    new, count = re.subn(pattern, value, text, flags=re.M)
    if count == 0:
        sys.exit(f"{path}: nothing matches {pattern}")
    return new


def main():
    tag = sys.argv[1] if len(sys.argv) > 1 else newest_tag()
    if not re.fullmatch(r"v\d+\.\d+", tag):
        sys.exit(f"not a Lean version: {tag}")
    ver = tag[1:]
    sums = checksums(tag)

    path = HERE / "PKGBUILD"
    text = path.read_text()
    text = replace(text, r"^pkgver=.*$", f"pkgver={ver}", path)
    text = replace(text, r"^pkgrel=.*$", "pkgrel=1", path)
    for arch in ARCHES:
        text = replace(text, rf"^sha256sums_{arch}=.*$", f"sha256sums_{arch}=('{sums[arch]}')", path)
    path.write_text(text)

    path = HERE / ".SRCINFO"
    text = path.read_text()
    text = replace(text, r"^\tpkgver = .*$", f"\tpkgver = {ver}", path)
    text = replace(text, r"^\tpkgrel = .*$", "\tpkgrel = 1", path)
    text = replace(text, r"^\tprovides = lean-browser=.*$", f"\tprovides = lean-browser={ver}", path)
    for arch in ARCHES:
        url = f"https://github.com/leanbrowser-dev/leanbrowser/releases/download/{tag}/lean-{tag}-linux-{arch}.tar.gz"
        text = replace(text, rf"^\tsource_{arch} = .*$", f"\tsource_{arch} = {url}", path)
        text = replace(text, rf"^\tsha256sums_{arch} = .*$", f"\tsha256sums_{arch} = {sums[arch]}", path)
    path.write_text(text)
    print(f"linux/arch/aur now packages Lean {tag}")


if __name__ == "__main__":
    main()
