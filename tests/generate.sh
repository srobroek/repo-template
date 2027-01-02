#!/usr/bin/env bash
# Renders a repository from one answer set and checks it the way its own CI
# would: `task ci` (every prek hook, `task check`, every test suite), the
# staged-secret hook, the default ci-workflows pin, the managed-CI header, and
# the expectations in tests/expect/<set>.txt.
#
# Usage: tests/generate.sh <set> [dest]   (set: a name in tests/answers/)
#
# CIWF_SOURCE=<dir>: a checkout of ci-workflows that has the pinned tag, for a
# pin that is not released yet. callers.py then reads the workflows and the tag
# from the checkout, not from GitHub.
set -euo pipefail

set_name=${1:?usage: tests/generate.sh <set> [dest]}
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib.sh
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

header='# Managed CI: do not edit job logic here. Change parameters, or the shared workflows in sjors-agentic/ci-workflows.'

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
  --data-file "$answers" "$root" "$dest"
cd "$dest"
[ -f .copier-answers.yml ] || fail "no .copier-answers.yml"

log "the prek config holds the ci-workflows baseline settings"
# presets/prek/base.yaml in ci-workflows: both hook types install, the exclude skips the generated files
# and keeps the sources, and the ciwf hooks appear only from the tag that has them.
uvx --quiet --with pyyaml python "$root/tests/prek_baseline.py" .pre-commit-config.yaml "$(grep -rhoE 'ci-workflows/\.github/workflows/[a-z-]+\.yml@[0-9a-f]{40} # v[0-9.]+' .github/workflows | head -n 1 | sed 's/.*# //')" ||
  fail ".pre-commit-config.yaml does not follow the ci-workflows baseline"
# The default pin (v3.0.0 or later) renders the ciwf hooks, as checked above. An earlier pin renders none. That
# branch does not depend on the answers, so one set renders it.
if [ "$set_name" = shell ]; then
  v2="$(mktemp -d)"
  copier_clean copy --trust --defaults --vcs-ref HEAD --quiet --skip-tasks \
    --data-file "$answers" --data ciwf_version=v2.1.0 "$root" "$v2/render" ||
    fail "the v2.1.0 render failed"
  uvx --quiet --with pyyaml python "$root/tests/prek_baseline.py" "$v2/render/.pre-commit-config.yaml" v2.1.0 ||
    fail "the v2.1.0 render holds ciwf hooks"
  rm -r "$v2/render"
  rmdir "$v2"
fi

log "the ci-workflows pin, its interface and the managed-CI header"
# The rendered callers pin a real ci-workflows release. Every call must match
# the interface of the workflow at that commit (inputs, required inputs,
# secrets and outputs read), pin one commit, and carry its tag as the comment.
# actionlint, zizmor and pinact check the rest in `task ci` below.
uvx --quiet --with pyyaml python "$root/tests/callers.py" .github/workflows ${CIWF_SOURCE:+--source "$CIWF_SOURCE"} ||
  fail "a ci-workflows call does not match the workflow it pins"
# cargo-dist generates release.yml of a Rust binary (dist-workspace.toml); the
# dist check below holds it to dist's output.
while IFS= read -r f; do
  if [ -f dist-workspace.toml ] && [ "$f" = .github/workflows/release.yml ]; then continue; fi
  [ "$(head -n 1 "$f")" = "$header" ] || fail "$f does not start with the managed-CI header"
done < <(find .github/workflows -name '*.yml')
# Jobs and steps (the composite actions) pin the same commit and tag as the
# calls above.
refs=$(grep -rhoE 'sjors-agentic/ci-workflows/[A-Za-z0-9_./-]+@[^ ]+( # [^ ]+)?' .github/workflows | wc -l)
pinned=$(grep -rhoE 'sjors-agentic/ci-workflows/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+' .github/workflows | wc -l)
[ "$refs" = "$pinned" ] || fail "a ci-workflows reference is not pinned to a commit with a vX.Y.Z comment"
[ "$(grep -rhoE 'sjors-agentic/ci-workflows/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+' .github/workflows | sed 's/^[^@]*//' | sort -u | wc -l)" = 1 ] ||
  fail "the ci-workflows references pin more than one commit"

log "expectations ($expect)"
out=$(bash scripts/setup-repo.sh --dry-run)
printf '%s\n' "$out"
ci=$(<.github/workflows/ci.yml)
manifest_args=()
routes=()
while IFS= read -r line; do
  case "$line" in
    '' | '#'*) ;;
    has:*)
      rest=${line#has:}
      grep -qF -- "${rest#*:}" "${rest%%:*}" || fail "${rest%%:*} lacks: ${rest#*:}"
      ;;
    desc:*) manifest_args+=(--desc "${line#desc:}") ;;
    holder:*) manifest_args+=(--holder "${line#holder:}") ;;
    route:*) routes+=("${line#route:}") ;;
    ci+*) grep -qF -- "${line#ci+}" <<<"$ci" || fail "ci.yml lacks: ${line#ci+}" ;;
    ci-*) if grep -qF -- "${line#ci-}" <<<"$ci"; then fail "ci.yml has: ${line#ci-}"; fi ;;
    file+*) [ -e "${line#file+}" ] || fail "missing file: ${line#file+}" ;;
    file-*) if [ -e "${line#file-}" ]; then fail "unexpected file: ${line#file-}"; fi ;;
    +*) grep -qF -- "${line#+}" <<<"$out" || fail "dry run lacks: ${line#+}" ;;
    -*) if grep -qF -- "${line#-}" <<<"$out"; then fail "dry run has: ${line#-}"; fi ;;
    *) fail "bad line in $expect: $line" ;;
  esac
done <"$expect"
python3 "$root/tests/manifests.py" "${manifest_args[@]}" || fail "a manifest does not parse or match"

log "runner routing: no selectors, and CI_RUNNER only in a private repository's routed jobs"
# select-runner and its pool variables went in ci-workflows v2. A routed job passes the repository
# variable CI_RUNNER as runs-on (ci-workflows docs/plan.md#runners); a public repository has none. The
# route: lines of the expectations list every routed job.
if grep -rnE 'select-runner|POOL_FORCE|BLACKSMITH|RUNNER_SELECT_APP_KEY|runs-on-(light|heavy)' .github scripts; then
  fail "a runner selector or a pool variable is still referenced"
fi
found=()
while IFS= read -r job; do
  body=$(sed -n "/^  $job:\$/,/^  [a-z]/p" <<<"$ci")
  if grep -qxF "      runs-on: \${{ vars.CI_RUNNER || '\"ubuntu-latest\"' }}" <<<"$body"; then found+=("$job"); fi
done < <(sed -n 's/^  \([a-z0-9-]*\):$/\1/p' <<<"$ci")
want=$(printf '%s\n' "${routes[@]}" | sed '/^$/d' | sort)
got=$(printf '%s\n' "${found[@]}" | sed '/^$/d' | sort)
[ "$want" = "$got" ] || fail "routed jobs differ from the route: expectations: got [${got//$'\n'/ }], want [${want//$'\n'/ }]"

log "caches: pull requests restore only, and no shared target directory"
# Every cache write is gated on a trusted run: main or the merge queue.
trusted="github.ref == 'refs/heads/main'"
while IFS= read -r f; do
  if grep -qE 'uses: actions/cache@' "$f"; then fail "$f: actions/cache saves on every event; use cache/restore and cache/save"; fi
  if grep -E '^ *(cache_save|save-if):' "$f" | grep -vF "$trusted" >/dev/null; then
    fail "$f: a cache_save or save-if is not gated on a trusted run"
  fi
  [ "$(grep -c 'uses: jdx/mise-action@' "$f")" = "$(($(grep -c '^ *cache_save:' "$f") + $(grep -c '^ *cache: false$' "$f")))" ] ||
    fail "$f: a mise-action step without cache_save or cache: false"
  before_save=$(grep -B1 'uses: actions/cache/save@' "$f" || true)
  if grep -E '^ *- if:' <<<"$before_save" | grep -vF "$trusted" >/dev/null; then
    fail "$f: an actions/cache/save step is not gated on a trusted run"
  fi
  if grep -vE '^ *- if:|uses: actions/cache/save@|^--$|^$' <<<"$before_save" >/dev/null; then
    fail "$f: an actions/cache/save step without its if"
  fi
done < <(find .github/workflows -name '*.yml')
if grep -rnE 'CARGO_TARGET_DIR|^ *target-dir *=' --exclude-dir=.git .; then
  fail "a target directory override; each repository keeps its own target/"
fi
if [ -f Cargo.toml ]; then
  grep -qx 'RUSTC_WRAPPER = "sccache"' mise.toml || fail "mise.toml does not route cargo through sccache"
fi

log "the changes plan covers exactly the jobs ci-gate gates"
if grep -q '^  changes:' <<<"$ci"; then
  planned=$(sed -n "s/^ *--argjson \(always\|planned\) '\([^']*\)'.*/\2/p" <<<"$ci" | jq -sc 'add | sort')
  # The plan also holds `heavy`, which the plan job decides (not the paths).
  planned=$(jq -c '. + ["heavy"] | sort' <<<"$planned")
  # fast-gate is no plan key: it is the stage gate, not a lane.
  gated=$(sed -n '/^  ci-gate:/,$s/^    needs: \[\(.*\)\]$/\1/p' <<<"$ci" | tr -d ' ' | tr ',' '\n' |
    grep -vx -e changes -e fast-gate | jq -Rsc 'split("\n") | map(select(. != "")) | sort')
  [ "$planned" = "$gated" ] || fail "plan keys $planned differ from the gated jobs $gated"
fi
# The hygiene answer renders the job in ci.yml and nightly.yml, or in neither.
if grep -q '^  hygiene:' <<<"$ci"; then ci_hygiene=true; else ci_hygiene=false; fi
if grep -q '^  hygiene:' .github/workflows/nightly.yml; then nightly_hygiene=true; else nightly_hygiene=false; fi
[ "$ci_hygiene" = "$nightly_hygiene" ] || fail "the hygiene job is in one of ci.yml and nightly.yml only"
# ci-gate waits for the hygiene job if and only if the answer is `gate`.
hygiene_answer=$(sed -n 's/^hygiene: *//p' .copier-answers.yml | tr -d "'\"")
gate_needs=$(sed -n '/^  ci-gate:/,$s/^    needs: \[\(.*\)\]$/\1/p' <<<"$ci" | tr -d ' ' | tr ',' '\n')
case "$hygiene_answer" in
  gate)
    $ci_hygiene || fail "hygiene: gate renders no hygiene job"
    grep -qx hygiene <<<"$gate_needs" || fail "hygiene: gate, but ci-gate does not wait for the hygiene job"
    ;;
  report)
    $ci_hygiene || fail "hygiene: report renders no hygiene job"
    ! grep -qx hygiene <<<"$gate_needs" || fail "hygiene: report, but ci-gate waits for the hygiene job"
    ;;
  off)
    ! $ci_hygiene || fail "hygiene: off, but ci.yml has a hygiene job"
    ;;
  *) fail "no hygiene answer in .copier-answers.yml: '$hygiene_answer'" ;;
esac
uvx --quiet --with pyyaml python "$root/tests/heavy_tier.py" || fail "the heavy tier or the release workflows are inconsistent"
python3 "$root/tests/plan_paths.py" .github/workflows/ci.yml || fail "a planner path filter selects the wrong jobs"
# mise.toml routes cargo through sccache, so the test job must install it.
if grep -q '^sccache = ' mise.toml; then
  grep -qF '"tools": "task rust sccache cargo-nextest"' .github/workflows/ci.yml || fail "ci.yml's test-rust does not install sccache (mise.toml)"
fi

log "setup-repo.sh against a stub gh"
# A refused setting must not stop the run, and a rerun must update the
# repository's own ruleset instead of adding a second one.
repo=$(sed -n "s/^REPO='\\(.*\\)'\$/\\1/p" scripts/setup-repo.sh)
mkdir -p "$scratch/bin"
ln -s "$root/tests/gh-stub.sh" "$scratch/bin/gh"
printf '#!/bin/sh\nexit 1\n' >"$scratch/bin/fnox"
chmod +x "$scratch/bin/fnox"
# The cargo-dist release setup needs the release App's id; other renders ignore it.
export RELEASE_APP_ID=123456
mkdir "$scratch/gh-state"
cp scripts/setup-repo.sh "$scratch/setup-repo.sh.orig"
for run in first rerun; do
  : >"$scratch/gh-$run.log"
  if ! GH_LOG=$scratch/gh-$run.log GH_STATE=$scratch/gh-state PATH="$scratch/bin:$PATH" \
    bash scripts/setup-repo.sh >"$scratch/setup-$run.out" 2>&1; then
    cat "$scratch/setup-$run.out"
    fail "setup-repo.sh failed on the $run run"
  fi
done
grep -qF 'was refused' "$scratch/setup-first.out" || fail "the auto-merge refusal was not reported"
grep -qx "GET repos/$repo/immutable-releases" "$scratch/gh-first.log" || fail "the first run did not read the immutable releases setting"
grep -qx "PUT repos/$repo/immutable-releases" "$scratch/gh-first.log" || fail "the first run did not enable immutable releases"
# Enabled, or enforced by the owner alone: the script makes no PUT.
for state in enabled owner-enforced; do
  case $state in
    enabled) state_json='{"enabled":true,"enforced_by_owner":false}' ;;
    owner-enforced) state_json='{"enabled":false,"enforced_by_owner":true}' ;;
  esac
  : >"$scratch/gh-$state.log"
  GH_LOG=$scratch/gh-$state.log GH_IMMUTABLE_JSON=$state_json PATH="$scratch/bin:$PATH" \
    bash scripts/setup-repo.sh >"$scratch/setup-$state.out" 2>&1 || fail "setup-repo.sh failed when immutable releases were $state"
  grep -qx "GET repos/$repo/immutable-releases" "$scratch/gh-$state.log" || fail "the $state run did not read the immutable releases setting"
  if grep -qx "PUT repos/$repo/immutable-releases" "$scratch/gh-$state.log"; then fail "setup-repo.sh set immutable releases that were $state"; fi
done
# A refused PUT warns with the command and the script goes on.
: >"$scratch/gh-refused.log"
GH_LOG=$scratch/gh-refused.log GH_IMMUTABLE_REFUSE=1 PATH="$scratch/bin:$PATH" \
  bash scripts/setup-repo.sh >"$scratch/setup-refused.out" 2>&1 || fail "setup-repo.sh stopped when immutable releases were refused"
grep -qF "warning: gh api --method PUT repos/$repo/immutable-releases failed" "$scratch/setup-refused.out" || fail "the immutable releases refusal was not reported"
grep -qx '==> Done' "$scratch/setup-refused.out" || fail "setup-repo.sh did not finish after the refused immutable releases setting"
grep -qx "PUT repos/$repo/actions/permissions" "$scratch/gh-first.log" ||
  fail "setup-repo.sh stopped after the refused auto-merge setting"
if grep -qF 'Ruleset: skipped' <<<"$out"; then
  if grep -q 'rulesets' "$scratch/gh-first.log"; then fail "a ruleset call without rulesets"; fi
else
  grep -qx "POST repos/$repo/rulesets" "$scratch/gh-first.log" || fail "the first run created no ruleset"
  grep -qx "PUT repos/$repo/rulesets/42" "$scratch/gh-rerun.log" || fail "the rerun did not update the ruleset"
  if grep -qx "POST repos/$repo/rulesets" "$scratch/gh-rerun.log"; then fail "the rerun created a second ruleset"; fi
fi

if [ -f dist-workspace.toml ]; then
  log "setup-repo.sh: the cargo-dist release setup, ruleset first, and idempotent"
  line() { grep -nxF -- "$1" "$scratch/gh-first.log" | head -n 1 | cut -d: -f1; }
  ruleset_post=$(grep -nx "POST repos/$repo/rulesets release-verify" "$scratch/gh-state/calls" | head -n 1 | cut -d: -f1)
  env_put=$(grep -n "^PUT repos/$repo/environments/" "$scratch/gh-state/calls" | head -n 1 | cut -d: -f1)
  [ -n "$ruleset_post" ] && [ -n "$env_put" ] && [ "$ruleset_post" -lt "$env_put" ] ||
    fail "the release-verify ruleset was not created before the first environment"
  [ -n "$(line "GET repos/$repo/git/matching-refs/heads/release-verify/")" ] || fail "the namespace was not checked"
  want_policies='release release-verify/v*
release-app main
release-app release-verify/v*'
  [ "$(sort "$scratch/gh-state/policies")" = "$want_policies" ] || fail "the environments admit: $(cat "$scratch/gh-state/policies")"
  if grep -E "^POST |^PUT repos/$repo/environments/" "$scratch/gh-rerun.log" | grep -v '/immutable-releases'; then
    fail "the rerun created a ruleset, an environment or a branch policy again"
  fi
  if grep -qx "PUT repos/$repo/rulesets/103" "$scratch/gh-rerun.log"; then fail "the rerun updated the pinned ruleset"; fi
  jq -e --arg repo "$repo" '.repo == $repo and (.rulesets["103"].name == "release-tag-immutable")' \
    .github/release-tag-rulesets.json >/dev/null || fail "no pin of the immutable tag ruleset"
  rm .github/release-tag-rulesets.json
  # A branch already in the namespace stops the run before any environment changes.
  : >"$scratch/gh-leftover.log"
  mkdir "$scratch/gh-leftover"
  if GH_LOG=$scratch/gh-leftover.log GH_STATE=$scratch/gh-leftover GH_RELEASE_REFS=refs/heads/release-verify/v0.1.0 \
    PATH="$scratch/bin:$PATH" bash scripts/setup-repo.sh >"$scratch/setup-leftover.out" 2>&1; then
    fail "setup-repo.sh went on with a branch under release-verify/"
  fi
  if grep -q '/environments' "$scratch/gh-leftover.log"; then fail "an environment call with a branch under release-verify/"; fi
  # Without the App id, no release setup call is made.
  : >"$scratch/gh-noapp.log"
  mkdir "$scratch/gh-noapp"
  if GH_LOG=$scratch/gh-noapp.log GH_STATE=$scratch/gh-noapp RELEASE_APP_ID='' PATH="$scratch/bin:$PATH" \
    bash scripts/setup-repo.sh >"$scratch/setup-noapp.out" 2>&1; then
    fail "setup-repo.sh set up the release without RELEASE_APP_ID"
  fi
  if grep -q '/environments' "$scratch/gh-noapp.log"; then fail "an environment call without RELEASE_APP_ID"; fi

  log "release.yml is what dist generates, and dist plans the release"
  # The version dist-workspace.toml pins.
  dist_version=$(sed -n 's/^cargo-dist-version = "\(.*\)"$/\1/p' dist-workspace.toml)
  mise exec "cargo-dist@$dist_version" -- dist generate --check || fail "release.yml differs from dist generate"
  mise exec "cargo-dist@$dist_version" -- dist plan --tag v0.1.0 || fail "dist plan failed"
fi

git add -A
log "mise install"
mise trust -q .
mise install --quiet

log "task --list"
mise exec -- task --list

log "task ci"
mise exec -- task ci

if [ -f .hadolint.yaml ]; then
  log "hadolint hook: a clean Containerfile passes, USER root (DL3002) fails"
  # Fixtures live only in this test render, never in the template.
  printf 'FROM scratch\nUSER nobody\n' >Containerfile
  git add Containerfile
  mise exec -- prek run hadolint --files Containerfile >"$scratch/hadolint-clean.log" 2>&1 || {
    cat "$scratch/hadolint-clean.log"
    fail "hadolint rejected a clean Containerfile"
  }
  grep -qF 'Passed' "$scratch/hadolint-clean.log" || fail "hadolint did not run on a Containerfile"
  printf 'FROM scratch\nUSER root\n' >Containerfile
  if mise exec -- prek run hadolint --files Containerfile >"$scratch/hadolint-root.log" 2>&1; then
    cat "$scratch/hadolint-root.log"
    fail "hadolint passed USER root"
  fi
  grep -qF 'DL3002' "$scratch/hadolint-root.log" || fail "hadolint failed USER root without reporting DL3002"
  git rm -q -f --cached Containerfile
  rm Containerfile
fi

if [ -f Cargo.toml ]; then
  log "CI selects the nextest ci profile, which writes a JUnit report"
  mise exec -- cargo insta --version
  rm -f target/nextest/ci/junit.xml
  CI=true mise exec -- task test-rust
  grep -q '<testsuites' target/nextest/ci/junit.xml || fail "CI=true task test-rust wrote no JUnit report"
fi

if [ -f Cargo.toml ] || [ -f pyproject.toml ] || [ -f package.json ]; then
  log "package-check: task check runs it, and a committed agent directory in a package fails it"
  # PR-justified: 1 to 8 s per set (rust 1 s, ts 6 s, python 7 s, everything 8 s), most of it `uv build --sdist` and
  # `npm pack`. The behaviour under test is the real package listing of each packager (cargo, npm, hatch): a mocked
  # listing would not show that the allowlist or the deny-list matches what the tool ships, and the earlier source-text
  # check passed with the wiring deleted. It runs once per set, on the sets with a package manifest only.
  # Not the full `task check` (the compilers and type checkers ran in `task ci` above): the dry run proves
  # that `check` runs package-check, and the real run of package-check proves that it fails on a leak.
  dry=$(mise exec -- task --dry check 2>&1) || fail "task --dry check failed"
  grep -qF 'task: [package-check]' <<<"$dry" || fail "task check does not run package-check"
  mkdir -p src/.claude
  printf 'leak\n' >src/.claude/leak.md
  git add -f src/.claude/leak.md
  if mise exec -- task package-check >"$scratch/package-check.log" 2>&1; then
    cat "$scratch/package-check.log"
    fail "package-check passed a package with src/.claude/leak.md"
  fi
  grep -qF 'a package would ship these paths' "$scratch/package-check.log" || {
    cat "$scratch/package-check.log"
    fail "package-check failed without the deny message"
  }
  grep -qF 'src/.claude/leak.md' "$scratch/package-check.log" || fail "package-check did not name src/.claude/leak.md"
  git rm -q -f --cached src/.claude/leak.md
  rm -r src/.claude
fi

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
