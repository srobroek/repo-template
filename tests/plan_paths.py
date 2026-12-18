#!/usr/bin/env python3
"""Check the `changes` planner's path filters in a rendered ci.yml.

Each sample path must select exactly the jobs listed for it, among the planned
jobs that the render has. The globs follow dorny/paths-filter (picomatch with
dot files): `**/` matches zero or more directories, `*` and `?` stay within
one path segment.

Usage: tests/plan_paths.py [.github/workflows/ci.yml]   (run in the render)
"""

import pathlib
import re
import sys

ALL = "*"
# path -> the planned jobs it selects (ALL: every job).
CASES = {
    "mise.toml": ALL,
    "justfile": ALL,
    ".github/workflows/ci.yml": ALL,
    "README.md": set(),
    ".config/ciwf/ruff.toml": set(),
    "src/lib.rs": {"test-rust", "test-python", "test-ts"},
    "Cargo.lock": {"test-rust"},
    ".cargo/config.toml": {"test-rust"},
    "uv.lock": {"test-python"},
    "pyproject.toml": {"test-python"},
    "bun.lock": {"test-ts"},
    "pnpm-lock.yaml": {"test-ts"},
    "src/__snapshots__/index.test.ts.snap": {"test-rust", "test-python", "test-ts"},
    "lib/__snapshots__/a.snap": {"test-ts"},
    "tests/fixtures/data.json": {"test-rust", "test-python", "test-ts"},
    "greeting.go": {"test-go"},
    "go.sum": {"test-go"},
    "testdata/golden.txt": {"test-go"},
    "internal/x/testdata/in.json": {"test-go"},
    "scripts/greeting.sh": {"test-shell"},
    "tests/shell/fixtures/input.txt": {"test-rust", "test-python", "test-ts", "test-shell"},
    "infra/main.tf": {"test-terraform"},
    "infra/tests/extra.tofutest.hcl": {"test-terraform"},
    "infra/modules/net/vars.tfvars": {"test-terraform"},
    "docs/guide.md": {"docs"},
    "mkdocs.yml": {"docs"},
}


def glob_to_regex(glob: str) -> re.Pattern[str]:
    out, i = [], 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif glob.startswith("/**", i) and i + 3 == len(glob):
            out.append("(?:/.*)?")
            i += 3
        elif glob.startswith("**", i):
            out.append(".*")
            i += 2
        elif glob[i] == "*":
            out.append("[^/]*")
            i += 1
        elif glob[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(glob[i]))
            i += 1
    return re.compile("".join(out) + r"\Z")


def read_filters(text: str) -> dict[str, list[str]]:
    lines = text.splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "filters: |")
    filters: dict[str, list[str]] = {}
    name = None
    for line in lines[start + 1 :]:
        if not line.startswith(" " * 12):
            break
        item = line.strip()
        if item.endswith(":") and not item.startswith("-"):
            name = item[:-1]
            filters[name] = []
        elif item.startswith("- ") and name:
            filters[name].append(item[2:].strip("'\""))
    return filters


def main() -> int:
    path = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".github/workflows/ci.yml")
    text = path.read_text(encoding="utf-8")
    if "\n  changes:\n" not in text:
        print("no changes planner: nothing to check")
        return 0
    filters = read_filters(text)
    planned = set(filters) - {"all"}
    compiled = {job: [glob_to_regex(g) for g in globs] for job, globs in filters.items()}
    bad = []
    for sample, expected in CASES.items():
        hit = {job for job, regexes in compiled.items() if any(r.match(sample) for r in regexes)}
        got = planned if "all" in hit else hit
        want = planned if expected == ALL else expected & planned
        if got != want:
            bad.append(f"{sample}: selects {sorted(got)}, want {sorted(want)}")
    for line in bad:
        print(f"::error::{line}", file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
