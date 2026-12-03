#!/usr/bin/env python3
"""Merge ci/build-release.sh fragments into a release's manifest.json and SHA256SUMS.

    ci/release-manifest.py --out DIR --tag TAG --version VER [--asset FILE]... FRAGMENT...

Each FRAGMENT is a fragment-<arch>.json with its package beside it. DIR gets every package, checked
against its fragment's sha256, plus manifest.json and SHA256SUMS (the packages and each --asset,
such as install.sh). Each CPU (x86_64, aarch64) must appear exactly once, and every package must
be the release's version.

manifest.json (format 1), what install.sh reads:
  {"format": 1, "name": "mac-remote", "tag": "v0.1.0", "version": "0.1.0-1",
   "created": "<UTC ISO 8601>",
   "packages": [
     {"name": "mac-remote", "version": "0.1.0-1", "arch": "x86_64",
      "file": "mac-remote-0.1.0-1-x86_64.pkg.tar.zst", "sha256": "...", "size": 123},
     {"name": "mac-remote", "version": "0.1.0-1", "arch": "aarch64", ...}]}
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import sys

FORMAT = 1
NAME = "mac-remote"
ARCHES = ("x86_64", "aarch64")
FILE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*\.pkg\.tar\.zst$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def fail(message):
    print(f"release-manifest: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--asset", action="append", default=[])
    parser.add_argument("fragments", nargs="+")
    args = parser.parse_args()

    created = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    manifest = {"format": FORMAT, "name": NAME, "tag": args.tag, "version": args.version,
                "created": created, "packages": []}
    os.makedirs(args.out, exist_ok=True)
    seen = set()
    for fragment_path in args.fragments:
        with open(fragment_path) as f:
            fragment = json.load(f)
        here = os.path.dirname(os.path.abspath(fragment_path))
        for pkg in fragment.get("packages", []):
            file = pkg.get("file", "")
            if not FILE_RE.match(file):
                fail(f"{fragment_path}: unexpected file name {file!r}")
            if pkg.get("name") != NAME:
                fail(f"{fragment_path}: {file} is {pkg.get('name')!r}, not {NAME}")
            if pkg.get("version") != args.version:
                fail(f"{fragment_path}: {file} is version {pkg.get('version')}, the release is {args.version}")
            if pkg.get("arch") not in ARCHES:
                fail(f"{fragment_path}: {file} is for {pkg.get('arch')!r}, not one of {', '.join(ARCHES)}")
            if pkg["arch"] in seen:
                fail(f"{fragment_path}: a second package for {pkg['arch']}")
            if not SHA_RE.match(pkg.get("sha256", "")) or not isinstance(pkg.get("size"), int):
                fail(f"{fragment_path}: {file} has no sha256 or size")
            path = os.path.join(here, file)
            if not os.path.isfile(path):
                fail(f"{fragment_path}: {file} isn't beside it")
            if sha256(path) != pkg["sha256"] or os.path.getsize(path) != pkg["size"]:
                fail(f"{file}: its sha256 or size isn't the fragment's")
            shutil.copyfile(path, os.path.join(args.out, file))
            seen.add(pkg["arch"])
            manifest["packages"].append({k: pkg[k] for k in ("name", "version", "arch", "file", "sha256", "size")})
            print(f"added {file}")

    missing = [a for a in ARCHES if a not in seen]
    if missing:
        fail(f"no package for {', '.join(missing)}: a release has one for each of {', '.join(ARCHES)}")
    manifest["packages"].sort(key=lambda p: ARCHES.index(p["arch"]))
    with open(os.path.join(args.out, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    sums = {p["file"]: p["sha256"] for p in manifest["packages"]}
    for asset in args.asset:
        sums[os.path.basename(asset)] = sha256(asset)
    with open(os.path.join(args.out, "SHA256SUMS"), "w") as f:
        for file in sorted(sums):
            f.write(f"{sums[file]}  {file}\n")
    print(f"{len(manifest['packages'])} packages in the manifest for {args.tag}")


if __name__ == "__main__":
    main()
