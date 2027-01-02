#!/usr/bin/env bash
# A stand-in for gh in the settings-script test. It logs each call to
# $GH_LOG as "<method> <path>", refuses the auto-merge PATCH as a GitHub Free
# private repository does and reports no Pages site. Immutable releases
# read from the JSON in $GH_IMMUTABLE_JSON (default: both fields false) with
# the caller's --jq filter, and the PUT is refused when $GH_IMMUTABLE_REFUSE
# is set.
#
# Rulesets, environments and deployment branch policies are kept in the
# directory $GH_STATE (default: $GH_LOG.state), so a rerun with the same
# directory sees what the first run created. The main
# ruleset gets id 42, any other 101 and up. $GH_RELEASE_REFS is the branch list
# under release-verify/ (default: none). $GH_STATE/calls logs each POST and PUT
# with the ruleset name.
set -euo pipefail
[ "${1:-}" = auth ] && exit 0
[ "${1:-}" = api ] || {
  echo "gh stub: unexpected: $*" >&2
  exit 2
}
shift
method=GET path="" input=false filter=.
while [ $# -gt 0 ]; do
  case "$1" in
    --method)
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
state=${GH_STATE:-$GH_LOG.state}
mkdir -p "$state"
[ -f "$state/rulesets" ] || echo '[]' >"$state/rulesets"
case "$method" in
  POST | PUT)
    name=$(jq -r '.name // empty' <<<"${body:-null}" 2>/dev/null || true)
    case "$path" in
      */rulesets) printf '%s %s %s\n' "$method" "$path" "$name" >>"$state/calls" ;;
      *) printf '%s %s\n' "$method" "$path" >>"$state/calls" ;;
    esac
    ;;
esac
case "$method $path" in
  "POST repos/"*/rulesets)
    jq --argjson new "$body" '. + [$new + {id: (if $new.name == "main" then 42 else 101 + length - ([.[] | select(.name == "main")] | length) end),
        source_type: "Repository", updated_at: "2027-01-01T00:00:00Z"}]' "$state/rulesets" >"$state/rulesets.new"
    mv "$state/rulesets.new" "$state/rulesets"
    exit 0
    ;;
  "GET repos/"*/rulesets/[0-9]*)
    jq --argjson id "${path##*/}" '.[] | select(.id == $id)' "$state/rulesets" | jq -c "$filter"
    exit 0
    ;;
  "GET repos/"*/rulesets\?*)
    jq -r "$filter" "$state/rulesets"
    exit 0
    ;;
  "GET repos/"*/rules/branches/*)
    jq '[.[] | select(.name == "release-verify") | .rules[]]' "$state/rulesets" | jq -r "$filter"
    exit 0
    ;;
  "GET repos/"*/git/matching-refs/*)
    printf '%s' "${GH_RELEASE_REFS:-}"
    exit 0
    ;;
  "GET repos/"*/environments)
    touch "$state/environments"
    jq -R '{name: ., deployment_branch_policy: {custom_branch_policies: true}, protection_rules: []}' \
      "$state/environments" | jq -s '{environments: .}' | jq -r "$filter"
    exit 0
    ;;
  "PUT repos/"*/environments/*)
    echo "${path##*/}" >>"$state/environments"
    exit 0
    ;;
  "GET repos/"*/deployment-branch-policies)
    env=${path%/deployment-branch-policies}
    touch "$state/policies"
    sed -n "s/^${env##*/} //p" "$state/policies" | jq -R '{name: ., type: "branch"}' |
      jq -s '{branch_policies: .}' | jq -r "$filter"
    exit 0
    ;;
  "POST repos/"*/deployment-branch-policies)
    env=${path%/deployment-branch-policies}
    printf '%s %s\n' "${env##*/}" "$(jq -r .name <<<"$body")" >>"$state/policies"
    exit 0
    ;;
esac
if [ "$method $filter" = "GET .default_branch" ]; then
  echo main
  exit 0
fi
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
    jq -r "$filter" <<<"${GH_IMMUTABLE_JSON:-$default}"
    ;;
  "PUT repos/"*/immutable-releases)
    if [ -n "${GH_IMMUTABLE_REFUSE:-}" ]; then
      echo "gh stub: immutable releases are not available on this plan" >&2
      exit 1
    fi
    ;;
  "GET repos/"*) echo "${path#repos/}" ;;
esac
