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
# An existing Python project, made before the test defaults. Template v0 is
# the working tree with the pre-change pyproject.toml (no new dependencies, no
# pytest addopts, timeout or marker) and without the sample tests; v1 is the
# working tree. The project adds a dependency of its own and commits its
# uv.lock. The update must leave pyproject.toml and uv.lock byte-identical,
# add no sample tests, and leave the project's tests passing.
py_tpl=$scratch/py-template
py_dest=$scratch/py-repo
mkdir -p "$py_tpl"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" init -q -b main
rm -r "$py_tpl"/template/tests/*samples*
python3 - "$py_tpl"/template/*pyproject.toml* <<'PY'
import re
import sys

path = sys.argv[1]
text = open(path).read()
text = re.sub(r"dev = \[\n.*?\n\]\n", 'dev = ["pyright[nodejs]==1.1.414", "pytest==9.2.0"]\n', text, flags=re.S)
text = re.sub(r"# Test defaults.*?(?=\[tool\.pytest\.ini_options\])", "", text, flags=re.S)
keep = 'testpaths = ["tests"]\n'
text = text[: text.index(keep) + len(keep)]
open(path, "w").write(text)
PY
git -C "$py_tpl" add -A
commit "$py_tpl" "template v0"

copier copy --trust --defaults --skip-tasks --quiet \
  --data-file "$root/tests/answers/python.yml" "$py_tpl" "$py_dest"
git -C "$py_dest" init -q -b main
! grep -qF 'pytest-xdist' "$py_dest/pyproject.toml" || fail "the v0 render has the new test dependencies"
! grep -qF -e '--disable-socket' -e 'timeout' "$py_dest/pyproject.toml" || fail "the v0 render has the new pytest settings"
sed -i 's/^dependencies = \[\]$/dependencies = ["tomli-w==1.2.0"]/' "$py_dest/pyproject.toml"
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
cp "$py_dest/pyproject.toml" "$scratch/pyproject.committed"
if $have_uv; then
  cp "$py_dest/uv.lock" "$scratch/uv.lock.committed"
fi

git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 cp --parents -t "$py_tpl")
git -C "$py_tpl" add -A
commit "$py_tpl" "template v1"

(cd "$py_dest" && copier update --trust --defaults --skip-tasks --quiet)

cmp -s "$scratch/pyproject.committed" "$py_dest/pyproject.toml" || fail "update changed the project's pyproject.toml"
[ ! -e "$py_dest/tests/samples" ] || fail "update added the sample tests"
if grep -q '\.rej$' < <(git -C "$py_dest" ls-files -mo --exclude-standard); then
  fail "copier update left conflicts in the Python project"
fi
if $have_uv; then
  cmp -s "$scratch/uv.lock.committed" "$py_dest/uv.lock" || fail "update changed the project's uv.lock"
  (cd "$py_dest" && uv run --frozen --quiet pytest -q) || fail "the project's tests fail after the update"
fi
echo "update: passed"
