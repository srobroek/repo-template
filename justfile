# Recipes for developing the template. A rendered repository has its own
# justfile (template/justfile.jinja).

set shell := ["bash", "-euo", "pipefail", "-c"]

sets := "rust python ts go shell terraform everything"

# List the recipes.
default:
    @just --list

# The template repository's own hooks.
lint:
    prek run --all-files --show-diff-on-failure

# Render one answer set (tests/answers/<set>.yml) and run its `just ci`.
test set:
    bash tests/generate.sh {{ set }}

# `copier update` keeps repository settings and refreshes the shared bases.
test-update:
    bash tests/update.sh

# Every answer set, one after another, then the update test.
test-all:
    for s in {{ sets }}; do bash tests/generate.sh "$s"; done
    bash tests/update.sh
