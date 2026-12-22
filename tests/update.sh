#!/usr/bin/env bash
# `copier update` refreshes the shared bases and keeps the repository's own
# settings: render, customise the root config, change the template's base,
# update, then check both edits survive. A Python project made before the
# test defaults gets neither the new pyproject.toml nor the sample tests.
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
# An existing Python project, made before the test defaults. Template v0 is
# the working tree without the `python_test_defaults` question (its pyproject.toml
# then renders without the new dependencies and pytest settings, and no sample
# tests are rendered); v1 is the working tree. The project adds a dependency of
# its own and commits its uv.lock. The update also renames the import package.
# It must keep the project's dependencies, uv.lock and tests, add neither the
# defaults nor the sample tests, and still move the package path in
# pyproject.toml. A second update then adopts the defaults on request.
py_tpl=$scratch/py-template
py_dest=$scratch/py-repo
mkdir -p "$py_tpl"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" init -q -b main
python3 - "$py_tpl/copier.yml" <<'PY'
import re
import sys

path = sys.argv[1]
text = open(path).read()
text, n = re.subn(r"python_test_defaults:\n.*?(?=\nlicense:)", "", text, flags=re.S)
assert n == 1
open(path, "w").write(text)
PY
! grep -qF 'python_test_defaults' "$py_tpl/copier.yml" || fail "template v0 still asks python_test_defaults"
git -C "$py_tpl" add -A
commit "$py_tpl" "template v0"

copier copy --trust --defaults --skip-tasks --quiet \
  --data-file "$root/tests/answers/python.yml" "$py_tpl" "$py_dest"
git -C "$py_dest" init -q -b main
! grep -qF 'pytest-xdist' "$py_dest/pyproject.toml" || fail "the v0 render has the new test dependencies"
! grep -qF -e '--disable-socket' -e 'timeout' "$py_dest/pyproject.toml" || fail "the v0 render has the new pytest settings"
[ ! -e "$py_dest/tests/samples" ] || fail "the v0 render has the sample tests"
sed -i.bak 's/^dependencies = \[\]$/dependencies = ["tomli-w==1.2.0"]/' "$py_dest/pyproject.toml"
rm "$py_dest/pyproject.toml.bak"
grep -qF 'tomli-w==1.2.0' "$py_dest/pyproject.toml" || fail "the project dependency was not added"
# Skipped with a notice when uv is missing, as the copy task does.
have_uv=false
if command -v uv >/dev/null 2>&1; then
  have_uv=true
  (cd "$py_dest" && uv lock --quiet)
else
  echo "update: uv is not installed; skipped the Python lockfile and test checks" >&2
fi
git -C "$py_dest" add -A
commit "$py_dest" "render"
if $have_uv; then
  cp "$py_dest/uv.lock" "$scratch/uv.lock.committed"
fi

git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" add -A
commit "$py_tpl" "template v1"

(cd "$py_dest" && copier update --trust --defaults --skip-tasks --quiet --data python_package=renamed_pkg)

grep -qF 'python_test_defaults: false' "$py_dest/.copier-answers.yml" || fail "an existing project did not default to no test defaults"
! grep -qF 'pytest-xdist' "$py_dest/pyproject.toml" || fail "update added the test dependencies"
! grep -qF -e '--disable-socket' -e 'timeout' "$py_dest/pyproject.toml" || fail "update added the pytest settings"
grep -qF 'tomli-w==1.2.0' "$py_dest/pyproject.toml" || fail "update dropped the project's dependency"
[ "$(grep -cF 'src/renamed_pkg' "$py_dest/pyproject.toml")" = 2 ] || fail "update did not move the package path in pyproject.toml"
! grep -qF 'demo_lib' "$py_dest/pyproject.toml" || fail "pyproject.toml still names the old package"
[ -f "$py_dest/src/renamed_pkg/__init__.py" ] || fail "update did not rename the package"
[ ! -e "$py_dest/tests/samples" ] || fail "update added the sample tests"
if grep -q '\.rej$' < <(git -C "$py_dest" ls-files -mo --exclude-standard); then
  fail "copier update left conflicts in the Python project"
fi
if $have_uv; then
  cmp -s "$scratch/uv.lock.committed" "$py_dest/uv.lock" || fail "update changed the project's uv.lock"
  (cd "$py_dest" && uv run --frozen --quiet pytest -q) || fail "the project's tests fail after the update"
fi

# The project asks for the defaults: they arrive with the sample tests, and the
# project refreshes uv.lock itself.
git -C "$py_dest" add -A
commit "$py_dest" "update"
(cd "$py_dest" && copier update --trust --defaults --skip-tasks --quiet --vcs-ref HEAD --data python_test_defaults=true)
grep -qF 'pytest-xdist' "$py_dest/pyproject.toml" || fail "the opt-in update did not add the test dependencies"
grep -qF 'tomli-w==1.2.0' "$py_dest/pyproject.toml" || fail "the opt-in update dropped the project's dependency"
[ -f "$py_dest/tests/samples/snapshot_samples_test.py" ] || fail "the opt-in update did not add the sample tests"
if $have_uv; then
  (cd "$py_dest" && uv lock --quiet && uv run --frozen --quiet pytest -q) || fail "the project's tests fail after it adopts the defaults"
fi
echo "update: passed"
