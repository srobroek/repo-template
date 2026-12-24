#!/usr/bin/env python3
"""Check a rendered .pre-commit-config.yaml against the ci-workflows prek baseline (presets/prek/base.yaml).

usage: prek_baseline.py CONFIG [CIWF_VERSION]

The ciwf hooks (not ciwf-header) render only when the callers pin ci-workflows 3.0.0 or later. A caller of an earlier tag must
render none of them. The exclude is compiled and matched against root and nested generated files, the lock
files and near misses.
"""

import re
import sys

import yaml

GENERATED = ["CHANGELOG.md", "pkg/CHANGELOG.md", ".release-please-manifest.json", "pkg/.release-please-manifest.json", "package-lock.json", "web/pnpm-lock.yaml", "Cargo.lock", "go.sum", "uv.lock"]
KEPT = ["README.md", "MYCHANGELOG.md", "CHANGELOG.md.bak", "package.json", "Cargo.toml"]
CIWF = "https://github.com/sjors-agentic/ci-workflows"
# ciwf-header is not rendered: it needs a manifest that lists the managed workflows (see the template).
CIWF_HOOKS = {"ciwf-presets-drift", "close-keywords", "no-ai-attribution"}


def main(argv: list[str]) -> int:
    cfg = yaml.safe_load(open(argv[1], encoding="utf-8"))
    version = argv[2] if len(argv) > 2 else ""
    errors = []
    # The base preset lists pre-commit and commit-msg. pre-push is added for the hygiene-deps hook, so a plain `prek install` installs it.
    if cfg.get("default_install_hook_types") != ["pre-commit", "commit-msg", "pre-push"]:
        errors.append("default_install_hook_types must be [pre-commit, commit-msg, pre-push]")
    exclude = re.compile(cfg.get("exclude", "(?!)"))
    errors += [f"exclude does not skip {p}" for p in GENERATED if not exclude.search(p)]
    errors += [f"exclude skips {p}, which stays in scope" for p in KEPT if exclude.search(p)]
    ciwf = [r for r in cfg["repos"] if r["repo"] == CIWF]
    major = int(re.match(r"v?(\d+)", version).group(1)) if re.match(r"v?\d+", version) else 0
    if major >= 3:
        ids = {h["id"] for r in ciwf for h in r["hooks"]}
        if ids != CIWF_HOOKS or any(r["rev"] != version for r in ciwf):
            errors.append(f"ciwf hooks must be {sorted(CIWF_HOOKS)} at {version}, found {sorted(ids)}")
    elif ciwf:
        errors.append(f"ciwf hooks render at {version}, which has no commit-msg hooks")
    for e in errors:
        print(f"::error::{e}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
