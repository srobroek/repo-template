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
# An existing Python project. Template v0 has no sample tests, none of the new
# test dependencies and an old hatchling pin; v1 (the working tree) adds them
# and the tests, and moves the pin, as the test-defaults release does. The
# update must change neither pyproject.toml nor uv.lock, so `uv lock --check`
# still passes.
py_tpl=$scratch/py-template
py_dest=$scratch/py-repo
mkdir -p "$py_tpl"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" init -q -b main
rm -r "$py_tpl"/template/tests/*test_snapshots.py* "$py_tpl"/template/tests/*__snapshots__*
sed -i -e 's/hatchling==1\.33\.0/hatchling==1.0.0/' \
  -e '/"\(inline-snapshot\|pytest-\(randomly\|socket\|timeout\|xdist\)\|syrupy\|time-machine\)==/d' \
  "$py_tpl"/template/*pyproject.toml*
git -C "$py_tpl" add -A
commit "$py_tpl" "template v0"

copier copy --trust --defaults --skip-tasks --quiet \
  --data-file "$root/tests/answers/python.yml" "$py_tpl" "$py_dest"
git -C "$py_dest" init -q -b main
grep -qF 'hatchling==1.0.0' "$py_dest/pyproject.toml" || fail "the v0 render has no old pin"
! grep -qF 'pytest-xdist==' "$py_dest/pyproject.toml" || fail "the v0 render has the new test dependencies"
# Skipped with a notice when uv is missing, as the copy task does.
have_uv=false
if command -v uv >/dev/null 2>&1; then
  have_uv=true
  (cd "$py_dest" && uv lock --quiet)
else
  echo "update: uv is not installed; skipped the lockfile check" >&2
fi
git -C "$py_dest" add -A
commit "$py_dest" "render"

git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" add -A
commit "$py_tpl" "template v1"

(cd "$py_dest" && copier update --trust --defaults --skip-tasks --quiet)

grep -qF 'hatchling==1.0.0' "$py_dest/pyproject.toml" || fail "update changed the project's pyproject.toml"
[ ! -e "$py_dest/tests/test_snapshots.py" ] || fail "update added a sample test"
[ ! -e "$py_dest/tests/__snapshots__" ] || fail "update added a snapshot"
if $have_uv; then
  ! grep -qF 'pytest-xdist==' "$py_dest/pyproject.toml" || fail "update added the test dependencies"
  (cd "$py_dest" && uv lock --check --quiet) || fail "uv.lock is stale after the update"
fi
echo "update: passed"
