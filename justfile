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

# Render one answer set (tests/answers/<set>.yml) and run its `just ci`. dest
# (optional, must not exist) keeps the rendered repository at that path.
test set dest="":
    bash tests/generate.sh {{ set }} {{ quote(dest) }}

# `copier update` keeps repository settings and refreshes the shared bases.
test-update:
    bash tests/update.sh

# The questions refuse unsafe answers; names stay valid per language.
test-validators:
    bash tests/validators.sh

# Every answer set, one after another, then the other tests.
test-all:
    for s in {{ sets }}; do bash tests/generate.sh "$s"; done
    bash tests/update.sh
    bash tests/validators.sh
