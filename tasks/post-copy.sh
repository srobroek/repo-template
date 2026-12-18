#!/usr/bin/env bash
# Runs once after `copier copy`, inside the new repository (copier.yml _tasks).
# Each step needs a tool. A missing tool skips its step with a notice, so the
# copy never fails on a laptop or runner that lacks it.
#
# Inputs (environment, set by copier.yml): LANGUAGES (space-separated),
# TS_PACKAGE_MANAGER, BEADS (embedded | central), BEADS_PREFIX, SPECKIT
# (true | false), SPECKIT_INTEGRATION.
set -euo pipefail

LANGUAGES=" ${LANGUAGES:-} "

has() { command -v "$1" >/dev/null 2>&1; }
step() { printf '\n[post-copy] %s\n' "$*"; }
skip() { printf '[post-copy] skipped: %s\n' "$*"; }
uses() { [[ "$LANGUAGES" == *" $1 "* ]]; }

# lock TOOL COMMAND...: write a lockfile with TOOL at the version mise.toml
# pins. Without mise or TOOL, print the command for later instead. A tool that
# runs and fails still fails the copy.
lock() {
  local tool=$1
  shift
  if has mise; then
    mise exec -- "$@"
  elif has "$tool"; then
    "$@"
  else
    skip "$tool is not installed; later run: $*"
  fi
}

git_init() {
  if [ -d .git ]; then return 0; fi
  step "git init"
  if has git; then git init -q -b main; else skip "git is not installed"; fi
}

mise_trust() {
  if has mise; then mise trust -q .; fi
}

lockfiles() {
  if uses rust; then
    step "Cargo.lock"
    lock cargo cargo generate-lockfile
  fi
  if uses python; then
    step "uv.lock"
    lock uv uv lock
  fi
  if uses ts; then
    if [ "${TS_PACKAGE_MANAGER:-pnpm}" = bun ]; then
      step "bun.lock"
      lock bun bun install --lockfile-only
    else
      step "pnpm-lock.yaml"
      lock pnpm pnpm install --lockfile-only
    fi
  fi
}

beads_init() {
  local prefix=${BEADS_PREFIX:?}
  if [ -d .beads ]; then return 0; fi
  if ! has bd; then
    skip "bd is not installed; later run: bd init -p $prefix"
    return 0
  fi
  # prek owns .git/hooks, and AGENTS.md already carries the Beads section.
  local common=(--non-interactive --quiet --skip-hooks --skip-agents -p "$prefix")
  if [ "${BEADS:-embedded}" = central ]; then
    step "bd init (central fleet Dolt server)"
    local creds="$HOME/.config/beads/credentials"
    if [ -z "${BEADS_DOLT_SERVER_HOST:-}" ] || [ -z "${BEADS_DOLT_SERVER_USER:-}" ] || [ ! -r "$creds" ]; then
      skip "central mode needs BEADS_DOLT_SERVER_HOST, BEADS_DOLT_SERVER_USER and $creds (a ledger-enabled fleet host)."
      # shellcheck disable=SC2016 # the variables are for the reader's shell
      printf '[post-copy] On such a host run: bd init --server --server-host "$BEADS_DOLT_SERVER_HOST" --server-user "$BEADS_DOLT_SERVER_USER" %s\n' "${common[*]}"
      return 0
    fi
    # bd init ignores the credentials file (later commands read it), so the
    # password goes through the environment. It is never printed.
    BEADS_DOLT_PASSWORD=$(sed -n 's/^password = //p' "$creds") \
      bd init --server --server-host "$BEADS_DOLT_SERVER_HOST" \
      --server-port "${BEADS_DOLT_SERVER_PORT:-3307}" \
      --server-user "$BEADS_DOLT_SERVER_USER" "${common[@]}"
  else
    step "bd init (embedded Dolt)"
    # A fleet host exports the central server's settings; embedded mode must
    # not inherit them.
    env -u BEADS_DOLT_SERVER_MODE -u BEADS_DOLT_SERVER_HOST \
      -u BEADS_DOLT_SERVER_PORT -u BEADS_DOLT_SERVER_USER \
      -u BEADS_DOLT_SERVER_SOCKET -u BEADS_DIR \
      bd init "${common[@]}"
  fi
}

speckit_init() {
  if [ "${SPECKIT:-false}" != true ]; then return 0; fi
  if ! has specify; then
    skip "specify is not installed; later run: specify init --here --integration ${SPECKIT_INTEGRATION:-claude}"
    return 0
  fi
  step "specify init"
  specify init --here --force --non-interactive --ignore-agent-tools \
    --integration "${SPECKIT_INTEGRATION:-claude}" --script sh
}

git_init
mise_trust
lockfiles
beads_init
speckit_init
