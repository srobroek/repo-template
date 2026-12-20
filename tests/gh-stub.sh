#!/usr/bin/env bash
# A stand-in for gh in the settings-script test. It logs each call to
# $GH_LOG as "<method> <path>", refuses the auto-merge PATCH as a GitHub Free
# private repository does, reports no Pages site, and lists the ruleset id in
# $GH_RULESET_ID as the repository's own "main" ruleset. Immutable releases
# read from the JSON in $GH_IMMUTABLE_JSON (default: both fields false) with
# the caller's --jq filter, and the PUT is refused when $GH_IMMUTABLE_REFUSE
# is set.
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
  "GET repos/"*/rulesets*) if [ -n "${GH_RULESET_ID:-}" ]; then echo "$GH_RULESET_ID"; fi ;;
  "GET repos/"*) echo "${path#repos/}" ;;
esac
