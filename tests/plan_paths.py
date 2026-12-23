#!/usr/bin/env python3
"""Check the `changes` planner's path filters in a rendered ci.yml.

Each sample path must select exactly the jobs listed for it, among the planned
jobs that the render has. The filters follow dorny/paths-filter with
`predicate-quantifier: some-with-excludes` and picomatch's dot option: a file
matches a filter when it matches one pattern and no '!' pattern. In a glob,
`**/` matches zero or more directories, `*` and `?` stay within one path
segment, and `{a,b}` is an alternative.

Usage: tests/plan_paths.py [.github/workflows/ci.yml]   (run in the render)
"""

import pathlib
import re
import sys

ALL = "all jobs"
TESTS = "every test job"
NONE = "no job"
DOCS = "docs"
# path -> the planned jobs it selects: ALL, TESTS, NONE, DOCS, or a language
# with an optional "+<job>" that also owns the path.
# A language's own file selects that language's test job when the render has
# it, and every test job when it does not.
CASES = {
    "mise.toml": ALL,
    "Taskfile.yml": ALL,
    ".taskrc.yml": ALL,
    ".github/workflows/ci.yml": ALL,
    "README.md": NONE,
    "SECURITY.md": NONE,
    ".config/ciwf/ruff.toml": NONE,
    ".github/workflows/nightly.yml": NONE,
    ".github/workflows/heavy.yml": NONE,
    ".github/workflows/release.yml": NONE,
    ".github/workflows/rc-gate.yml": NONE,
    ".github/release-families.yml": NONE,
    ".github/release-assets/demo.txt": NONE,
    "renovate.json": NONE,
    "docs/guide.md": DOCS,
    "docs/example_test.go": "go+docs",
    "infra/lambda/main_test.go": "go+test-terraform",
    "docs/tools/check.py": "python+docs",
    "tests/fixtures/notes.md": TESTS,
    "mkdocs.yml": DOCS,
    "src/lib.rs": "rust",
    "Cargo.lock": "rust",
    ".cargo/config.toml": "rust",
    "uv.lock": "python",
    "src/demo/__init__.py": "python",
    "package.json": "ts",
    "module.test.mts": "ts",
    "src/view.jsx": "ts",
    "greeting.go": "go",
    "go.sum": "go",
    "infra/main.tf": "terraform",
    "infra/tests/extra.tofutest.hcl": "terraform",
    # Files on no list run every test job.
    "pytest.ini": TESTS,
    "pytest.toml": TESTS,
    "vitest.config.json": TESTS,
    "src/__snapshots__/index.test.ts.snap": TESTS,
    "testdata/golden.txt": TESTS,
    "tests/fixtures/data.json": TESTS,
    "scripts/greeting.sh": TESTS,
    "tests/shell/greeting.bats": TESTS,
}


def glob_to_regex(glob: str) -> re.Pattern[str]:
    out, i = [], 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out.append("(?:.*/)?")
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
        elif glob[i] == "{":
            end = glob.index("}", i)
            out.append("(?:" + "|".join(re.escape(a) for a in glob[i + 1 : end].split(",")) + ")")
            i = end + 1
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


def matcher(globs: list[str]):
    include = [glob_to_regex(g) for g in globs if not g.startswith("!")]
    exclude = [glob_to_regex(g[1:]) for g in globs if g.startswith("!")]
    return lambda p: any(r.match(p) for r in include) and not any(r.match(p) for r in exclude)


def wanted_jobs(expected: str, planned: set[str], tests: set[str]) -> set[str]:
    """The planned jobs a sample path must select, from its entry in CASES."""
    if expected == ALL:
        return planned
    if expected == TESTS:
        return tests
    if expected == NONE:
        return set()
    if expected == DOCS:
        return {"docs"} & planned
    # "go+docs": a Go file that docs (or another job) also owns. A
    # file of a language the render lacks runs every test job, unless
    # it sits under docs/ (on the skip list).
    lang, _, extra = expected.partition("+")
    own = f"test-{lang}"
    if own in planned:
        want = {own}
    elif extra == "docs":
        want = set()
    else:
        want = set(tests)
    if extra:
        want |= {extra} & planned
    return want


def main() -> int:
    path = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".github/workflows/ci.yml")
    text = path.read_text(encoding="utf-8")
    if "dorny/paths-filter" not in text:
        print("no path filters: nothing to check")
        return 0
    if "predicate-quantifier: some-with-excludes" not in text:
        print("::error::the planner does not use predicate-quantifier: some-with-excludes", file=sys.stderr)
        return 1
    filters = read_filters(text)
    planned = {job for job in filters if job != "all" and not job.startswith("own-")}
    tests = {job for job in planned if job.startswith("test-")}
    matches = {job: matcher(globs) for job, globs in filters.items()}
    bad = []
    for sample, expected in CASES.items():
        hit = {job.removeprefix("own-") for job, match in matches.items() if match(sample)}
        got = planned if "all" in hit else hit
        want = wanted_jobs(expected, planned, tests)
        if got != want:
            bad.append(f"{sample}: selects {sorted(got)}, want {sorted(want)}")
    for line in bad:
        print(f"::error::{line}", file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
