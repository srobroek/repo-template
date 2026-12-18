#!/usr/bin/env bash
# Renders a repository from one answer set and checks it the way its own CI
# would: `just ci` (every prek hook, `just check`, every test suite), the
# staged-secret hook, the default ci-workflows pin, the managed-CI header, and
# the expectations in tests/expect/<set>.txt.
#
# Usage: tests/generate.sh <set> [dest]   (set: a name in tests/answers/)
set -euo pipefail

set_name=${1:?usage: tests/generate.sh <set> [dest]}
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib.sh
source "$root/tests/lib.sh"
answers="$root/tests/answers/$set_name.yml"
expect="$root/tests/expect/$set_name.txt"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
dest=${2:-$scratch/$set_name}
[ -f "$answers" ] || {
  echo "no answer set $answers" >&2
  exit 2
}
[ -f "$expect" ] || {
  echo "no expectations $expect" >&2
  exit 2
}

# srobroek/ci-workflows v1 is not tagged yet, so the template pins
# SHA_PENDING_V1. zizmor and pinact reject a pin that is not 40 hex
# characters, so the checked copy uses this stand-in. The default pin is
# asserted separately below.
test_sha=0000000000000000000000000000000000000000
header='# Managed CI: do not edit job logic here. Change parameters, or the shared workflows in srobroek/ci-workflows.'

log() { printf '\n### %s: %s\n' "$set_name" "$*"; }
fail() {
  printf '::error::%s: %s\n' "$set_name" "$*" >&2
  exit 1
}

# A fleet host exports the central Beads server's settings. A test render must
# never create a database there, so the post-copy task sees none of them.
copier_clean() (
  unset BEADS_DIR BEADS_DOLT_SERVER_MODE BEADS_DOLT_SERVER_HOST \
    BEADS_DOLT_SERVER_PORT BEADS_DOLT_SERVER_USER BEADS_DOLT_SERVER_SOCKET
  copier "$@"
)

log "copier copy into $dest"
copier_clean copy --trust --defaults --vcs-ref HEAD --quiet \
  --data-file "$answers" --data "ciwf_sha=$test_sha" "$root" "$dest"
cd "$dest"
[ -f .copier-answers.yml ] || fail "no .copier-answers.yml"

log "the ci-workflows pin and the managed-CI header"
copier_clean copy --defaults --vcs-ref HEAD --quiet --skip-tasks \
  --data-file "$answers" "$root" "$scratch/default"
pins=$(grep -rhoE 'srobroek/ci-workflows/[^ ]+ # v[0-9.]+' "$scratch/default/.github/workflows")
[ -n "$pins" ] || fail "no ci-workflows call found"
if grep -vE '@SHA_PENDING_V1 # v1\.0\.0$' <<<"$pins"; then
  fail "a ci-workflows call is not pinned to SHA_PENDING_V1 # v1.0.0"
fi
while IFS= read -r f; do
  [ "$(head -n 1 "$f")" = "$header" ] || fail "$f does not start with the managed-CI header"
done < <(find .github/workflows -name '*.yml')

log "expectations ($expect)"
out=$(bash scripts/setup-repo.sh --dry-run)
printf '%s\n' "$out"
ci=$(<.github/workflows/ci.yml)
while IFS= read -r line; do
  case "$line" in
    '' | '#'*) ;;
    ci+*) grep -qF -- "${line#ci+}" <<<"$ci" || fail "ci.yml lacks: ${line#ci+}" ;;
    ci-*) if grep -qF -- "${line#ci-}" <<<"$ci"; then fail "ci.yml has: ${line#ci-}"; fi ;;
    file+*) [ -e "${line#file+}" ] || fail "missing file: ${line#file+}" ;;
    file-*) if [ -e "${line#file-}" ]; then fail "unexpected file: ${line#file-}"; fi ;;
    +*) grep -qF -- "${line#+}" <<<"$out" || fail "dry run lacks: ${line#+}" ;;
    -*) if grep -qF -- "${line#-}" <<<"$out"; then fail "dry run has: ${line#-}"; fi ;;
    *) fail "bad line in $expect: $line" ;;
  esac
done <"$expect"

git add -A
log "mise install"
mise trust -q .
mise install --quiet

log "just --summary"
mise exec -- just --summary

log "just ci"
mise exec -- just ci

log "gitleaks-staged blocks a staged secret"
# A GitHub token shape with random characters, built at run time so that this
# file holds no secret-like string.
token="ghp_$(head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')"
printf 'token = "%s"\n' "$token" >leak.txt
git add leak.txt
if mise exec -- prek run gitleaks-staged >"$scratch/leak.log" 2>&1; then
  cat "$scratch/leak.log"
  fail "gitleaks-staged passed a staged GitHub token"
fi
git rm -q --cached leak.txt
rm leak.txt

log "passed"
