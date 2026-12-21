#!/usr/bin/env bash
# Renders a repository from one answer set and checks it the way its own CI
# would: `just ci` (every prek hook, `just check`, every test suite), the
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
# The default pin renders no ciwf hooks. A second render pins v3.0.0, where the four hooks must appear.
v3="$(mktemp -d)"
copier_clean copy --trust --defaults --vcs-ref HEAD --quiet --skip-tasks \
  --data-file "$answers" --data ciwf_version=v3.0.0 "$root" "$v3/render" ||
  fail "the v3.0.0 render failed"
uvx --quiet --with pyyaml python "$root/tests/prek_baseline.py" "$v3/render/.pre-commit-config.yaml" v3.0.0 ||
  fail "the v3.0.0 render does not hold the ciwf hooks"
rm -r "$v3/render"
rmdir "$v3"

log "the ci-workflows pin, its interface and the managed-CI header"
# The rendered callers pin a real ci-workflows release. Every call must match
# the interface of the workflow at that commit (inputs, required inputs,
# secrets and outputs read), pin one commit, and carry its tag as the comment.
# actionlint, zizmor and pinact check the rest in `just ci` below.
uvx --quiet --with pyyaml python "$root/tests/callers.py" .github/workflows ${CIWF_SOURCE:+--source "$CIWF_SOURCE"} ||
  fail "a ci-workflows call does not match the workflow it pins"
while IFS= read -r f; do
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

log "pool routing: one selector per heavy job, min-idle 1, and POOL_FORCE"
# Every selector asks for one idle runner and skips under POOL_FORCE. A heavy
# selector routes exactly one job; select-light routes every light job. Each
# routed job reads its own selector and, under POOL_FORCE, names the pool
# labels of that selector's class.
selectors=$(sed -n 's/^  \(select-[a-z0-9-]*\):$/\1/p' <<<"$ci")
for sel in $selectors; do
  body=$(sed -n "/^  $sel:/,/^  [a-z]/p" <<<"$ci")
  idle=$(sed -n 's/^ *min-idle: \([0-9]*\).*/\1/p' <<<"$body")
  [ "$idle" = 1 ] || fail "$sel min-idle ${idle:-none}, not 1"
  grep -qF "if: \${{ vars.POOL_FORCE != 'true' && " <<<"$body" || fail "$sel does not skip under POOL_FORCE"
  routed=$(grep -cE "^    needs: ($sel|\[changes, $sel\])\$" <<<"$ci" || true)
  [ "$routed" -ge 1 ] || fail "$sel routes no job"
  if [ "$sel" != select-light ]; then
    [ "$routed" = 1 ] || fail "$sel routes $routed jobs; a heavy selector routes one"
    grep -qF 'class: heavy' <<<"$body" || fail "$sel is not a heavy selector"
  fi
done
found=()
while IFS= read -r job; do
  body=$(sed -n "/^  $job:\$/,/^  [a-z]/p" <<<"$ci")
  sel=$(sed -nE 's/^    needs: (\[changes, )?(select-[a-z0-9-]+)\]?$/\2/p' <<<"$body")
  [ -n "$sel" ] || continue
  found+=("$job:$sel")
  label=pool-x86-large
  if [ "$sel" = select-light ]; then label=pool-x86; fi
  forced=$(grep -cE "^ *&& (fromJSON\()?'\[\"self-hosted\",\"linux\",\"x64\",\"$label\"\]'\)?$" <<<"$body" || true)
  [ "$forced" = 1 ] || fail "$job does not name $label under POOL_FORCE"
  grep -qF "|| needs.$sel.outputs.runs-on" <<<"$body" || grep -qF "|| fromJSON(needs.$sel.outputs.runs-on" <<<"$body" ||
    fail "$job does not read the output of $sel"
  others=$(grep -oE "needs\.select-[a-z0-9-]+\.outputs" <<<"$body" | grep -vxF "needs.$sel.outputs" || true)
  [ -z "$others" ] || fail "$job reads another selector: $others"
done < <(sed -n 's/^  \([a-z0-9-]*\):$/\1/p' <<<"$ci")
# The route: lines of the expectations list every routed job and its selector.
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
uvx --quiet --with pyyaml python "$root/tests/heavy_tier.py" || fail "the heavy tier or the release workflows are inconsistent"
python3 "$root/tests/plan_paths.py" .github/workflows/ci.yml || fail "a planner path filter selects the wrong jobs"
# mise.toml routes cargo through sccache, so the test job must install it.
if grep -q '^sccache = ' mise.toml; then
  grep -qF '"tools": "just rust sccache cargo-nextest"' .github/workflows/ci.yml || fail "ci.yml's test-rust does not install sccache (mise.toml)"
fi

log "setup-repo.sh against a stub gh"
# A refused setting must not stop the run, and a rerun must update the
# repository's own ruleset instead of adding a second one.
repo=$(sed -n "s/^REPO='\\(.*\\)'\$/\\1/p" scripts/setup-repo.sh)
mkdir -p "$scratch/bin"
ln -s "$root/tests/gh-stub.sh" "$scratch/bin/gh"
printf '#!/bin/sh\nexit 1\n' >"$scratch/bin/fnox"
chmod +x "$scratch/bin/fnox"
for run in first rerun; do
  : >"$scratch/gh-$run.log"
  ruleset_id=""
  if [ "$run" = rerun ]; then ruleset_id=42; fi
  if ! GH_LOG=$scratch/gh-$run.log GH_RULESET_ID=$ruleset_id PATH="$scratch/bin:$PATH" \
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

git add -A
log "mise install"
mise trust -q .
mise install --quiet

log "just --summary"
mise exec -- just --summary

log "just ci"
mise exec -- just ci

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
