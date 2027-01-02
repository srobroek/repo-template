#!/usr/bin/env bash
# The cargo-dist release settings of a rust_binary render: scripts/setup-repo.sh
# and the two scripts of release-after.yml, against the stub gh. Every case runs;
# the exit code is 1 when any of them failed. The render is only read: the cases
# run on a scratch copy of those two files, so its pin file stays as it is.
#
# Usage: tests/release_setup.sh <rendered repository>
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
render=${1:?usage: tests/release_setup.sh <rendered repository>}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
for file in scripts/setup-repo.sh .github/workflows/release-after.yml; do
  mkdir -p "$(dirname "$scratch/render/$file")"
  cp "$render/$file" "$scratch/render/$file"
done
cd "$scratch/render"
mkdir "$scratch/bin"
ln -s "$root/tests/gh-stub.sh" "$scratch/bin/gh"
printf '#!/bin/sh\nexit 1\n' >"$scratch/bin/fnox"
chmod +x "$scratch/bin/fnox"
export RELEASE_ENV_APP_ID=123456
repo=$(sed -n "s/^REPO='\\(.*\\)'\$/\\1/p" scripts/setup-repo.sh)

failures=0
bad() {
  printf '::error::release_setup: %s: %s\n' "$case_name" "$*" >&2
  failures=$((failures + 1))
}

# new_case NAME: a fresh repository state for the stub.
new_case() {
  case_name=$1
  state=$scratch/$case_name/state
  log=$scratch/$case_name/log
  out=$scratch/$case_name/out
  mkdir -p "$state"
  : >"$log"
  touch "$state/environments" "$state/policies" "$state/labels" "$state/pr-labels" "$state/refs"
}

# with_stub [VAR=VALUE...] COMMAND...: run COMMAND on this case's state.
with_stub() {
  env GH_LOG="$log" GH_STATE="$state" PATH="$scratch/bin:$PATH" "$@" >"$out" 2>&1
}
setup() { with_stub "$@" bash scripts/setup-repo.sh; }

# configured: both environments exist and admit what setup-repo.sh sets.
configured() {
  printf '%s\n' release release-app >"$state/environments"
  printf '%s\n' 'release branch release-verify/v*' 'release-app branch release-verify/v*' \
    'release-app branch main' >"$state/policies"
}

no_release_change() {
  if grep -qE "^(POST|PUT) repos/$repo/environments/" "$log"; then bad "an environment was changed"; fi
}

# ---- a fresh repository, then a rerun ----
new_case first-run
setup || bad "setup-repo.sh failed: $(tail -n 3 "$out")"
ruleset_post=$(grep -nx "POST repos/$repo/rulesets release-verify" "$state/calls" | head -n 1 | cut -d: -f1)
env_put=$(grep -n "^PUT repos/$repo/environments/" "$state/calls" | head -n 1 | cut -d: -f1)
if [ -z "$ruleset_post" ] || [ -z "$env_put" ] || [ "$ruleset_post" -ge "$env_put" ]; then
  bad "the release-verify ruleset was not created before the first environment"
fi
grep -qx "GET repos/$repo/git/matching-refs/heads/release-verify/" "$log" || bad "the namespace was not checked"
want='release branch release-verify/v*
release-app branch main
release-app branch release-verify/v*'
[ "$(sort "$state/policies")" = "$want" ] || bad "the environments admit: $(cat "$state/policies")"
: >"$log"
setup || bad "setup-repo.sh failed on the rerun: $(tail -n 3 "$out")"
if grep -E "^POST |^PUT repos/$repo/environments/" "$log"; then
  bad "the rerun created a ruleset, an environment, a policy or a label again"
fi
if grep -qx "PUT repos/$repo/rulesets/103" "$log"; then bad "the rerun updated the pinned ruleset"; fi
jq -e --arg repo "$repo" '.repo == $repo and (.rulesets["103"].name == "release-tag-immutable")' \
  .github/release-tag-rulesets.json >/dev/null || bad "no pin of the immutable tag ruleset"
rm -f .github/release-tag-rulesets.json

# ---- P1-1: the bypass actor is never the release-PR App ----
new_case release-pr-app-as-bypass
if setup RELEASE_ENV_APP_ID=999 GH_ENV_APP_ID=999; then bad "accepted the release-PR App's id as the bypass actor"; fi
if grep -q "rulesets release-" "$state/calls"; then bad "a release ruleset was written with the release-PR App"; fi
no_release_change
new_case release-pr-app-unknown
if setup GH_PR_BOT_LOGIN=; then bad "went on without knowing the release-PR App"; fi
no_release_change
# release-please mints its token from RELEASE_APP_CLIENT_ID; the bot login only
# signs its commits. Here the login names App B (release-pr-bot) and the client id
# is App A's, which RELEASE_ENV_APP_ID names too.
no_release_ruleset() {
  if grep -q "rulesets release-" "$state/calls"; then bad "a release ruleset was written"; fi
}
new_case login-of-another-app
if setup GH_PR_CLIENT_ID=Iv-env-app; then bad "trusted the bot login of an App that does not have the release client id"; fi
no_release_ruleset
no_release_change
new_case no-release-client-id
if setup GH_PR_CLIENT_ID=; then bad "went on without RELEASE_APP_CLIENT_ID"; fi
no_release_ruleset
new_case repository-client-id-mismatch
if setup GH_REPO_CLIENT_ID=Iv-env-app; then bad "the repository variable, which the workflow reads first, was ignored"; fi
no_release_ruleset
new_case repository-client-id-match
setup GH_PR_CLIENT_ID=Iv-other GH_REPO_CLIENT_ID=Iv-release-pr ||
  bad "the repository variable did not override the organization's: $(tail -n 3 "$out")"
new_case no-environment-app-id
if setup RELEASE_ENV_APP_ID=; then bad "set up the release without RELEASE_ENV_APP_ID"; fi
no_release_change

# ---- P1-2: an environment that admits more than the allowlist ----
for extra in 'release branch main' 'release tag release-verify/v*' 'release-app tag v*'; do
  new_case "extra-policy-${extra// /-}"
  case_name="extra policy '$extra'"
  configured
  printf '%s\n' "$extra" >>"$state/policies"
  if setup; then bad "setup-repo.sh succeeded"; fi
  if grep -q 'gh secret set' "$out"; then bad "it printed the secret instructions"; fi
  grep -qxF -- "$extra" "$state/policies" || bad "it removed the administrator's policy"
  if grep -q '^DELETE ' "$log"; then bad "it deleted a setting"; fi
done

# ---- an existing environment whose name differs only in case ----
for env in Release Release-App; do
  new_case "protected-environment-$env"
  echo "$env reviewers" >"$state/environments"
  if setup; then bad "setup-repo.sh went on past the protected environment '$env'"; fi
  if grep -E '^(POST|PUT|PATCH|DELETE) ' "$log"; then bad "a setting was changed before the refusal"; fi
  grep -qF "environment ${env,,} has protection rules" "$out" || bad "not refused for its protection: $(tail -n 3 "$out")"
done

# ---- P1-4: the released PR gets 'autorelease: tagged', and a rerun passes ----
release_after_step() {
  uvx --quiet --with pyyaml python -c 'import sys, yaml
print(yaml.safe_load(open(".github/workflows/release-after.yml"))["jobs"][sys.argv[1]]["steps"][int(sys.argv[2])]["run"])' "$1" "$2"
}
release_after_step tagged 0 >"$scratch/tagged.sh"
release_after_step cleanup 1 >"$scratch/cleanup.sh"
tagged() { with_stub GH_TOKEN=x GITHUB_REPOSITORY="$repo" SHA=abc bash "$scratch/tagged.sh"; }
# relabel_twice: the transition, then a rerun of it.
relabel_twice() {
  local run
  for run in first second; do
    tagged || bad "the $run relabel failed: $(tail -n 2 "$out")"
    [ "$(cat "$state/pr-labels")" = 'autorelease: tagged' ] || bad "after the $run relabel the PR has: $(tr '\n' ',' <"$state/pr-labels")"
  done
}
new_case fresh-repository-label
setup || bad "setup-repo.sh failed: $(tail -n 3 "$out")"
rm -f .github/release-tag-rulesets.json
echo 'autorelease: pending' >"$state/pr-labels"
relabel_twice
new_case relabel-rerun
echo 'autorelease: tagged' >"$state/labels"
echo 'autorelease: pending' >"$state/pr-labels"
relabel_twice
new_case relabel-label-case
echo 'Autorelease: Tagged' >"$state/labels"
echo 'Autorelease: Pending' >"$state/pr-labels"
tagged || bad "a pending label in another case was not relabelled: $(tail -n 2 "$out")"
[ "$(cat "$state/pr-labels")" = 'Autorelease: Tagged' ] || bad "the PR has: $(tr '\n' ',' <"$state/pr-labels")"
tagged || bad "a tagged label in another case failed the rerun: $(tail -n 2 "$out")"
new_case relabel-unreleased-pr
if tagged; then bad "relabelled a PR with neither autorelease label"; fi

# ---- P1-5: a leftover release branch, with the environments configured ----
new_case leftover-branch
configured
echo 'refs/heads/release-verify/v0.1.0 abc' >"$state/refs"
if setup; then bad "setup-repo.sh went on with a branch under release-verify/"; fi
no_release_change
grep -qF 'while the release-verify ruleset stays active' "$out" || bad "no recovery that keeps the ruleset active: $(tail -n 3 "$out")"
if grep -qiE 'disable|disabling|setup step' "$out"; then bad "the recovery points at disabling the ruleset"; fi
jq -e '.[] | select(.name == "release-verify") | .enforcement == "active"' "$state/rulesets" >/dev/null ||
  bad "the release-verify ruleset is not active"

# ---- a refused or failed read is never 'not there' ----
new_case inactive-rules
if setup GH_INACTIVE_RULES=1; then bad "setup-repo.sh went on without the rules on release-verify/"; fi
no_release_change
for ruleset in release-verify release-tag-creation release-tag-immutable; do
  new_case "lookup-$ruleset"
  if setup GH_FAIL_RULESET_LOOKUP="$ruleset"; then bad "setup-repo.sh succeeded after a failed lookup"; fi
  if grep -qx "POST repos/$repo/rulesets $ruleset" "$state/calls"; then bad "a failed lookup was read as 'not found'"; fi
done
new_case lookup-environments
if setup GH_FAIL_ENV_LOOKUP=1; then bad "setup-repo.sh succeeded after a failed lookup"; fi
no_release_change

# ---- the cleanup of release-verify/vX.Y.Z ----
cleanup() {
  with_stub "$@" GH_TOKEN=x GITHUB_REPOSITORY="$repo" PLAN='{"announcement_tag":"v0.1.0"}' \
    RELEASE_REF=refs/heads/release-verify/v0.1.0 RELEASE_SHA=abc bash "$scratch/cleanup.sh"
}
new_case delete-422-branch-kept
echo 'refs/heads/release-verify/v0.1.0 abc' >"$state/refs"
if cleanup GH_DELETE_422=kept; then bad "a refused delete passed with the branch still there"; fi
new_case delete-422-branch-gone
echo 'refs/heads/release-verify/v0.1.0 abc' >"$state/refs"
cleanup GH_DELETE_422=gone || bad "failed although the branch is gone: $(tail -n 2 "$out")"
new_case delete
echo 'refs/heads/release-verify/v0.1.0 abc' >"$state/refs"
cleanup || bad "the delete failed: $(tail -n 2 "$out")"
[ ! -s "$state/refs" ] || bad "the branch is still there"

if [ "$failures" != 0 ]; then
  printf 'release_setup: %s failure(s)\n' "$failures" >&2
  exit 1
fi
echo "release_setup: passed"
