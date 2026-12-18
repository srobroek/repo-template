#!/usr/bin/env bash
# Generates a repository from one answer set and checks it the way its own CI
# would: every prek hook, `just check test`, actionlint, zizmor, the default
# ci-workflows pin, and the settings script's dry run against tests/expect/.
#
# Usage: tests/generate.sh <set> [dest]   (set: a name in tests/answers/)
set -euo pipefail

set_name=${1:?usage: tests/generate.sh <set> [dest]}
root=$(cd "$(dirname "$0")/.." && pwd)
answers="$root/tests/answers/$set_name.yml"
expect="$root/tests/expect/$set_name.txt"
dest=${2:-$(mktemp -d)/$set_name}
[ -f "$answers" ] || {
  echo "no answer set $answers" >&2
  exit 2
}

# srobroek/ci-workflows v1 is not tagged yet, so the template pins
# SHA_PENDING_V1. zizmor and pinact reject a pin that is not 40 hex
# characters, so the checked copy uses this stand-in. The default pin is
# asserted separately below.
test_sha=0000000000000000000000000000000000000000

log() { printf '\n### %s: %s\n' "$set_name" "$*"; }
fail() {
  printf '::error::%s: %s\n' "$set_name" "$*" >&2
  exit 1
}

log "copier copy into $dest"
copier copy --trust --defaults --vcs-ref HEAD --quiet \
  --data-file "$answers" --data "ciwf_sha=$test_sha" "$root" "$dest"
cd "$dest"
[ -f .copier-answers.yml ] || fail "no .copier-answers.yml"

log "the ci-workflows pin"
defaults=$(mktemp -d)
copier copy --defaults --vcs-ref HEAD --quiet --skip-tasks \
  --data-file "$answers" "$root" "$defaults/repo"
pins=$(grep -rhoE 'srobroek/ci-workflows/[^ ]+ # v[0-9.]+' "$defaults/repo/.github/workflows")
[ -n "$pins" ] || fail "no ci-workflows call found"
if grep -vE '@SHA_PENDING_V1 # v1\.0\.0$' <<<"$pins"; then
  fail "a ci-workflows call is not pinned to SHA_PENDING_V1 # v1.0.0"
fi
rm -rf "$defaults"
while IFS= read -r f; do
  head -n 1 "$f" | grep -qx '# Managed CI: do not edit job logic here. Change parameters, or the shared workflows in srobroek/ci-workflows.' ||
    fail "$f does not start with the managed-CI header"
done < <(find .github/workflows -name '*.yml')

git add -A
log "mise install"
mise trust -q .
mise install --quiet

log "prek run --all-files"
SKIP=gitleaks-staged mise exec -- prek run --all-files --show-diff-on-failure

log "just check test"
mise exec -- just check test

log "actionlint and zizmor"
mise exec -- actionlint
mise exec -- zizmor --offline --min-severity low .github/workflows

log "setup-repo.sh --dry-run"
out=$(bash scripts/setup-repo.sh --dry-run)
printf '%s\n' "$out"
while IFS= read -r line; do
  case "$line" in
    '' | '#'*) ;;
    +*) grep -qF -- "${line#+}" <<<"$out" || fail "dry run lacks: ${line#+}" ;;
    -*) if grep -qF -- "${line#-}" <<<"$out"; then fail "dry run has: ${line#-}"; fi ;;
    *) fail "bad line in $expect: $line" ;;
  esac
done <"$expect"

log "passed"
