#!/usr/bin/env bash
# `copier update` refreshes the shared bases and keeps the repository's own
# settings: render, customise the root config, change the template's base,
# update, then check both edits survive.
#
# Usage: tests/update.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib.sh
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
echo "update: passed"
