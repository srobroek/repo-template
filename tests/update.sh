#!/usr/bin/env bash
# `copier update` refreshes the shared bases and keeps the repository's own
# settings: render, customise the root config, change the template's base,
# update, then check both edits survive.
#
# Usage: tests/update.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib.sh
source "$root/tests/lib.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tpl=$scratch/template
dest=$scratch/repo

fail() {
  printf '::error::update: %s\n' "$*" >&2
  exit 1
}
commit() { git -C "$1" -c user.name=test -c user.email=test@example.invalid commit -qm "$2"; }

# An existing TypeScript project, made before the fast-check dependencies.
# `copier update` adds them to package.json and never writes the lockfile, so
# the frozen install that `task ts-install` runs fails until the project
# refreshes its lock with the command that the README gives. Template v0 is the
# working tree without the fast-check lines in package.json.
ts_update() {
  local pm=$1 frozen=$2 refresh=$3
  local ts_tpl=$scratch/ts-$pm-template ts_dest=$scratch/ts-$pm-repo
  if ! command -v "$pm" >/dev/null 2>&1; then
    echo "update: $pm is not installed; skipped its lockfile check" >&2
    return 0
  fi
  mkdir -p "$ts_tpl"
  git -C "$root" ls-files -z --cached --others --exclude-standard |
    (cd "$root" && xargs -0 cp --parents -t "$ts_tpl")
  git -C "$ts_tpl" init -q -b main
  sed -i.bak '/"fast-check"\|"@fast-check\/vitest"/d' "$ts_tpl"/template/*package.json*
  rm "$ts_tpl"/template/*package.json*.bak
  ! grep -qF 'fast-check' "$ts_tpl"/template/*package.json* || fail "template v0 still lists fast-check"
  git -C "$ts_tpl" add -A
  commit "$ts_tpl" "template v0"

  copier copy --trust --defaults --skip-tasks --quiet --data "ts_package_manager=$pm" \
    --data-file "$root/tests/answers/ts.yml" "$ts_tpl" "$ts_dest"
  git -C "$ts_dest" init -q -b main
  ! grep -qF 'fast-check' "$ts_dest/package.json" || fail "the $pm v0 render lists fast-check"
  (cd "$ts_dest" && $refresh >/dev/null) || fail "$pm could not write the lockfile"
  (cd "$ts_dest" && $frozen >/dev/null 2>&1) || fail "the $pm lock is stale before the update"
  git -C "$ts_dest" add -A
  commit "$ts_dest" "render"

  git -C "$root" ls-files -z --cached --others --exclude-standard |
    (cd "$root" && xargs -0 cp --parents -t "$ts_tpl")
  git -C "$ts_tpl" add -A
  commit "$ts_tpl" "template v1"
  (cd "$ts_dest" && copier update --trust --defaults --skip-tasks --quiet)

  grep -qF 'fast-check' "$ts_dest/package.json" || fail "the $pm update did not add fast-check"
  if (cd "$ts_dest" && $frozen >/dev/null 2>&1); then
    fail "the $pm update left a lockfile that passes the frozen install"
  fi
  (cd "$ts_dest" && $refresh >/dev/null) || fail "the documented $pm refresh failed"
  (cd "$ts_dest" && $frozen >/dev/null 2>&1) || fail "the documented $pm refresh left a stale lockfile"
}
ts_update pnpm "pnpm install --frozen-lockfile --lockfile-only" "pnpm install --lockfile-only"
ts_update bun "bun install --frozen-lockfile --lockfile-only" "bun install --lockfile-only"

# The template as it is in the working tree, as a repository of its own, so
# the test also covers uncommitted changes.
mkdir -p "$tpl"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$tpl")
git -C "$tpl" init -q -b main
git -C "$tpl" add -A
commit "$tpl" "template v1"

copier copy --trust --defaults --skip-tasks --quiet \
  --data-file "$root/tests/answers/shell.yml" "$tpl" "$dest"
git -C "$dest" init -q -b main
git -C "$dest" add -A
commit "$dest" "render"

# The repository's own setting, in the root file that extends the base.
cat >>"$dest/.gitleaks.toml" <<'EOF'

[[allowlists]]
description = "repository fixture"
paths = ['''^fixtures/''']
EOF
git -C "$dest" add -A
commit "$dest" "repository allowlist"

# A new template release changes the base.
cat >>"$tpl/template/.config/ciwf/gitleaks.toml" <<'EOF'

[[allowlists]]
description = "Tool caches"
paths = ['''(^|/)\.cache/''']
EOF
git -C "$tpl" add -A
commit "$tpl" "template v1.1"

(cd "$dest" && copier update --trust --defaults --skip-tasks --quiet)

grep -qF '.cache/' "$dest/.config/ciwf/gitleaks.toml" || fail "the base was not refreshed"
grep -qF 'repository fixture' "$dest/.gitleaks.toml" || fail "the repository's allowlist was lost"
if grep -q '\.rej$' < <(git -C "$dest" ls-files -mo --exclude-standard); then
  fail "copier update left conflicts"
fi
echo "update: passed"
