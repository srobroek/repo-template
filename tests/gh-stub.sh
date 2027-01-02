#!/usr/bin/env bash
# A stand-in for gh in the settings-script and release-after tests. It logs each
# call to $GH_LOG as "<method> <path>", refuses the auto-merge PATCH as a GitHub
# Free private repository does and reports no Pages site. Immutable releases
# read from the JSON in $GH_IMMUTABLE_JSON (default: both fields false) with
# the caller's --jq filter, and the PUT is refused when $GH_IMMUTABLE_REFUSE
# is set.
#
# The directory $GH_STATE (default: $GH_LOG.state) keeps what a rerun sees:
# rulesets (the main ruleset gets id 42, any other 101 and up), environments,
# policies ("env type name" lines; an environments line "NAME reviewers" has
# required reviewers and no branch policy), labels (the repository's), pr-labels (of the
# release PR, number 7, merge commit abc) and refs ("ref sha" lines). $GH_STATE/calls
# logs each POST and PUT with the ruleset name.
#
# A release ruleset or environment body that differs from the security settings
# below is refused; $GH_ENV_APP_ID (default 123456) is the one bypass actor. The
# App release-pr-bot has id 999 and client id Iv-release-pr. The organization
# variables RELEASE_APP_BOT_LOGIN and RELEASE_APP_CLIENT_ID name it
# ($GH_PR_BOT_LOGIN and $GH_PR_CLIENT_ID override them, empty: none); the
# repository variable RELEASE_APP_CLIENT_ID exists when $GH_REPO_CLIENT_ID is set.
#
# Failures: $GH_FAIL_RULESET_LOOKUP (a ruleset name) and $GH_FAIL_ENV_LOOKUP
# fail those reads, $GH_INACTIVE_RULES reports no rule on release-verify/, and
# $GH_DELETE_422 (kept | gone) answers a ref DELETE with HTTP 422.
set -euo pipefail
[ "${1:-}" = auth ] && exit 0
state=${GH_STATE:-${GH_LOG:?}.state}
mkdir -p "$state"
touch "$state/environments" "$state/policies" "$state/labels" "$state/pr-labels" "$state/refs"
[ -f "$state/rulesets" ] || echo '[]' >"$state/rulesets"

# names FILE: the lines of FILE as [{name}].
names() { jq -R '{name: .}' "$1" | jq -s .; }

if [ "${1:-} ${2:-}" = "pr edit" ]; then
  number=$3
  shift 3
  remove="" add=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --remove-label) remove=$2 ;;
      --add-label) add=$2 ;;
    esac
    shift 2
  done
  printf 'PR-EDIT %s\n' "$number" >>"$GH_LOG"
  # gh resolves a label to its id, ignoring case: a label the repository lacks
  # fails the edit.
  found=$(grep -m 1 -ixF -- "$add" "$state/labels") || {
    echo "gh stub: '$add' not found" >&2
    exit 1
  }
  {
    grep -vixF -e "$remove" -e "$add" "$state/pr-labels" || true
    printf '%s\n' "$found"
  } >"$state/pr-labels.new"
  mv "$state/pr-labels.new" "$state/pr-labels"
  exit 0
fi

[ "${1:-}" = api ] || {
  echo "gh stub: unexpected: $*" >&2
  exit 2
}
shift
method=GET path="" input=false filter=.
while [ $# -gt 0 ]; do
  case "$1" in
    --method | -X)
      method=$2
      shift
      ;;
    --input) input=true && shift ;;
    --jq | -q)
      filter=$2
      shift
      ;;
    --paginate) ;;
    -*) ;;
    *) path=$1 ;;
  esac
  shift
done
body=""
if [ "$input" = true ]; then body=$(cat); fi
printf '%s %s\n' "$method" "$path" >>"${GH_LOG:?}"

# reply JSON: JSON through the caller's --jq filter.
reply() { jq -r "$filter" <<<"$1"; }

# secure_ruleset: the body holds exactly the protection the release relies on.
secure_ruleset() {
  jq -e --argjson app "${GH_ENV_APP_ID:-123456}" '
    [{actor_id: $app, actor_type: "Integration", bypass_mode: "always"}] as $app_only
    | def holds($target; $ref; $rules; $bypass):
        .target == $target and .enforcement == "active"
        and .conditions == {ref_name: {include: [$ref], exclude: []}}
        and ([.rules[].type] | sort) == $rules and .bypass_actors == $bypass;
      if .name == "release-verify" then
        holds("branch"; "refs/heads/release-verify/v*"; ["creation", "deletion", "non_fast_forward", "update"]; $app_only)
      elif .name == "release-tag-creation" then holds("tag"; "refs/tags/v*"; ["creation"]; $app_only)
      elif .name == "release-tag-immutable" then
        holds("tag"; "refs/tags/v*"; ["deletion", "non_fast_forward", "update"]; [])
      else .name == "main" end' <<<"$body" >/dev/null
}

case "$method" in
  POST | PUT)
    name=$(jq -r '.name // empty' <<<"${body:-null}" 2>/dev/null || true)
    case "$path" in
      */rulesets | */rulesets/*)
        secure_ruleset || {
          echo "gh stub: refused the security payload of ruleset $name" >&2
          exit 1
        }
        ;;
      */environments/release | */environments/release-app)
        jq -e '. == {deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}}' <<<"$body" >/dev/null || {
          echo "gh stub: refused the security payload of $path" >&2
          exit 1
        }
        ;;
    esac
    case "$path" in
      */rulesets) printf '%s %s %s\n' "$method" "$path" "$name" >>"$state/calls" ;;
      *) printf '%s %s\n' "$method" "$path" >>"$state/calls" ;;
    esac
    ;;
esac

case "$method $path" in
  "PATCH repos/"*)
    if [[ "$body" == *allow_auto_merge* ]]; then
      echo "gh stub: auto-merge is not available on this plan" >&2
      exit 1
    fi
    ;;
  "GET repos/"*/pages) exit 1 ;;
  "GET repos/"*/immutable-releases)
    default='{"enabled":false,"enforced_by_owner":false}'
    reply "${GH_IMMUTABLE_JSON:-$default}"
    ;;
  "PUT repos/"*/immutable-releases)
    if [ -n "${GH_IMMUTABLE_REFUSE:-}" ]; then
      echo "gh stub: immutable releases are not available on this plan" >&2
      exit 1
    fi
    ;;
  "POST repos/"*/rulesets)
    jq --argjson new "$body" '. + [$new + {id: (if $new.name == "main" then 42 else 101 + length - ([.[] | select(.name == "main")] | length) end),
        source_type: "Repository", updated_at: "2027-01-01T00:00:00Z"}]' "$state/rulesets" >"$state/rulesets.new"
    mv "$state/rulesets.new" "$state/rulesets"
    ;;
  "GET repos/"*/rulesets/[0-9]*)
    jq --argjson id "${path##*/}" '.[] | select(.id == $id)' "$state/rulesets" | jq -c "$filter"
    ;;
  "GET repos/"*/rulesets\?*)
    if [ -n "${GH_FAIL_RULESET_LOOKUP:-}" ] && [[ "$filter" == *"\"$GH_FAIL_RULESET_LOOKUP\""* ]]; then
      echo "gh stub: HTTP 502" >&2
      exit 1
    fi
    reply "$(cat "$state/rulesets")"
    ;;
  "GET repos/"*/rules/branches/*)
    rules=$(jq '[.[] | select(.name == "release-verify" and .enforcement == "active") | .rules[]]' "$state/rulesets")
    if [ -n "${GH_INACTIVE_RULES:-}" ]; then rules='[]'; fi
    reply "$rules"
    ;;
  "GET repos/"*/git/matching-refs/*)
    reply "$(jq -R --arg prefix "refs/${path#*matching-refs/}" 'split(" ") | select(.[0] | startswith($prefix))
      | {ref: .[0], object: {sha: .[1]}}' "$state/refs" | jq -s .)"
    ;;
  "DELETE repos/"*/git/refs/*)
    if [ "${GH_DELETE_422:-}" != kept ]; then
      grep -v "^refs/${path#*git/refs/} " "$state/refs" >"$state/refs.new" || true
      mv "$state/refs.new" "$state/refs"
    fi
    if [ -n "${GH_DELETE_422:-}" ]; then
      echo "gh: Reference does not exist (HTTP 422)" >&2
      exit 1
    fi
    ;;
  "GET repos/"*/environments)
    if [ -n "${GH_FAIL_ENV_LOOKUP:-}" ]; then
      echo "gh stub: HTTP 502" >&2
      exit 1
    fi
    reply "$(jq -R 'split(" ") | {name: .[0]} + if .[1] == "reviewers"
      then {deployment_branch_policy: null, protection_rules: [{type: "required_reviewers"}]}
      else {deployment_branch_policy: {custom_branch_policies: true}, protection_rules: []} end' "$state/environments" |
      jq -s '{environments: .}')"
    ;;
  "PUT repos/"*/environments/*)
    # GitHub ignores case in environment names.
    grep -qiE "^${path##*/}( |\$)" "$state/environments" || echo "${path##*/}" >>"$state/environments"
    ;;
  "GET repos/"*/deployment-branch-policies)
    env=${path%/deployment-branch-policies}
    reply "$(jq -R --arg env "${env##*/}" 'split(" ") | select(.[0] == $env) | {type: .[1], name: .[2]}' "$state/policies" |
      jq -s '{branch_policies: .}')"
    ;;
  "POST repos/"*/deployment-branch-policies)
    env=${path%/deployment-branch-policies}
    printf '%s %s\n' "${env##*/}" "$(jq -r '"\(.type) \(.name)"' <<<"$body")" >>"$state/policies"
    ;;
  "GET repos/"*/labels) reply "$(names "$state/labels")" ;;
  "POST repos/"*/labels) jq -r .name <<<"$body" >>"$state/labels" ;;
  "GET repos/"*/actions/variables)
    reply "$(jq -n --arg client "${GH_REPO_CLIENT_ID:-}" \
      '{variables: (if $client == "" then [] else [{name: "RELEASE_APP_CLIENT_ID", value: $client}] end)}')"
    ;;
  "GET repos/"*/actions/organization-variables)
    reply "$(jq -n --arg login "${GH_PR_BOT_LOGIN-release-pr-bot[bot]}" --arg client "${GH_PR_CLIENT_ID-Iv-release-pr}" \
      '{variables: ([{name: "RELEASE_APP_BOT_LOGIN", value: $login}, {name: "RELEASE_APP_CLIENT_ID", value: $client}]
        | map(select(.value != "")))}')"
    ;;
  "GET apps/release-pr-bot") reply '{"id": 999, "client_id": "Iv-release-pr"}' ;;
  "GET repos/"*/commits/*/pulls)
    reply "$(names "$state/pr-labels" |
      jq '[{number: 7, merged_at: "2027-01-01T00:00:00Z", merge_commit_sha: "abc", labels: .}]')"
    ;;
  "GET repos/"*)
    if [ "$filter" = .default_branch ]; then echo main; else echo "${path#repos/}"; fi
    ;;
esac
