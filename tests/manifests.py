"""Parse every tracked TOML and JSON file of a rendered repository.

Usage: python3 manifests.py [--desc TEXT] [--holder TEXT]

--desc checks the description in Cargo.toml, pyproject.toml and package.json,
--holder the copyright holder in REUSE.toml. Exits 1 on the first mismatch.
"""

import argparse
import json
import subprocess
import sys
import tomllib
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--desc")
    parser.add_argument("--holder")
    args = parser.parse_args()

    files = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "*.toml", "*.json"],
        check=True,
        capture_output=True,
    ).stdout.decode().split("\0")
    parsed = {}
    for name in filter(None, files):
        text = Path(name).read_text(encoding="utf-8")
        try:
            parsed[name] = tomllib.loads(text) if name.endswith(".toml") else json.loads(text)
        except ValueError as err:
            print(f"{name} does not parse: {err}", file=sys.stderr)
            return 1

    checks = []
    if args.desc is not None:
        for name, get in (
            ("Cargo.toml", lambda d: d["package"]["description"]),
            ("pyproject.toml", lambda d: d["project"]["description"]),
            ("package.json", lambda d: d["description"]),
        ):
            if name in parsed:
                checks.append((name, get(parsed[name]), args.desc))
    if args.holder is not None:
        checks.append(("REUSE.toml", parsed["REUSE.toml"]["annotations"][0]["SPDX-FileCopyrightText"], args.holder))
    for name, got, want in checks:
        if got != want:
            print(f"{name}: {got!r} != {want!r}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
