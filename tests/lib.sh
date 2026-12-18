# shellcheck shell=bash
# Shared by the tests. Copier runs through uvx at one pinned version (mise
# backends stay aqua and core).
COPIER_VERSION=9.19.1
copier() { uvx --quiet --from "copier==$COPIER_VERSION" copier "$@"; }
