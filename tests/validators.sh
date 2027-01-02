#!/usr/bin/env bash
# The questions refuse answers that would break a rendered file, a rendered
# name stays valid for its language, and the post-copy task skips a lockfile
# whose tool is missing.
#
# Usage: tests/validators.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib.sh
source "$root/tests/lib.sh"
# A physical path: the question that reads the answers file (_external_data) refuses a
# destination that it reaches through a symlink (macOS /var is /private/var).
scratch=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$scratch"' EXIT

fail() {
  printf '::error::validators: %s\n' "$*" >&2
  exit 1
}
n=0
render() {
  n=$((n + 1))
  copier copy --defaults --skip-tasks --vcs-ref HEAD --quiet \
    --data project_name=demo "$@" "$root" "$scratch/r$n" >"$scratch/r$n.log" 2>&1
}
refuses() {
  local what=$1
  shift
  if render "$@"; then fail "copier accepted $what"; fi
  grep -qF 'Validation error for question' "$scratch/r$n.log" ||
    fail "copier refused $what, but not through a validator: $(tail -n 1 "$scratch/r$n.log")"
}

refuses "a tab in the description" --data "project_description=$(printf 'a\tb')"
refuses "a tab in the copyright holder" --data "copyright_holder=$(printf 'a\tb')"
# shellcheck disable=SC2016 # the literal is the point
refuses "shell syntax in the owner" --data 'github_owner=x$(id)'
refuses "a Python keyword as the import package" \
  --data 'languages=["python"]' --data python_package=async
refuses "an organization as the code owner without a team" --data code_owner=@
refuses "a malformed security contact" --data security_contact=nobody
refuses "release candidates in a private repository" \
  --data visibility=private --data require_rc=true
render --data visibility=private --data require_rc=false || fail "a private render without release candidates failed"

# rust_binary: a public organization repository without release candidates only.
bin=(--data 'languages=["rust"]' --data rust_binary=true --data github_owner=example-org --data owner_type=organization)
render "${bin[@]}" || fail "a public organization Rust binary render failed"
refuses "a Rust binary release in a user-owned repository" "${bin[@]}" --data owner_type=user
refuses "a Rust binary release in a private repository" "${bin[@]}" --data visibility=private
refuses "a Rust binary release with release candidates" "${bin[@]}" --data require_rc=true
# main.rs names the crate, so a binary's project name must be a usable identifier.
refuses "a Rust keyword as a binary's project name" "${bin[@]}" --data project_name=type
render --data project_name=type --data 'languages=["rust"]' || fail "a library named after a Rust keyword failed"

render --data project_name=range --data 'languages=["go"]' || fail "the Go render failed"
grep -qx 'package rangepkg' "$scratch/r$n/greeting.go" || fail "a Go keyword became the package name"

render --data project_name=pyproj --data 'languages=["python"]' || fail "the Python render failed"
grep -qx 'python_test_defaults: true' "$scratch/r$n/.copier-answers.yml" || fail "a fresh Python copy did not record python_test_defaults: true"
grep -qF 'pytest-xdist' "$scratch/r$n/pyproject.toml" || fail "a fresh Python copy has no test defaults"

# The post-copy task with git but neither mise nor cargo on PATH.
mkdir "$scratch/task"
if ! (cd "$scratch/task" && env -i HOME="$scratch" PATH=/usr/bin:/bin LANGUAGES=rust \
  BEADS_PREFIX=demo bash "$root/tasks/post-copy.sh") >"$scratch/task.log" 2>&1; then
  cat "$scratch/task.log"
  fail "the post-copy task failed without cargo"
fi
grep -qF 'cargo is not installed; later run: cargo generate-lockfile' "$scratch/task.log" ||
  fail "the post-copy task did not print the deferred lockfile command"
echo "validators: passed"
