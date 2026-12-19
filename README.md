# repo-template

A [Copier](https://copier.readthedocs.io) template for new repositories in the
`srobroek` accounts and organizations. Copier runs it once at setup and records
the answers in `.copier-answers.yml`. Later, `copier update` carries template
changes into the repository.

A rendered repository has:

- Any subset of these languages, each with a working example and a test:
  - Rust
  - Python (uv)
  - TypeScript (pnpm or bun)
  - Go
  - shell
  - Terraform or OpenTofu
- The lockfiles of the package managers.
- `mise.toml` with every tool pinned.
- A `justfile`. Its `just ci` runs the same hooks, checks and tests as CI.
- prek hooks from remote hook repositories, pinned by tag.
- Thin GitHub Actions callers of
  [srobroek/ci-workflows](https://github.com/srobroek/ci-workflows):
  - `ci.yml`
  - `nightly.yml`
  - `release-please.yml`
  - `pr-title.yml`
  - `docs.yml`, with a docs site
- release-please through the release App.
- The Renovate preset.
- A license with REUSE data.
- `scripts/setup-repo.sh` for the GitHub settings.
- A Beads ledger and, on request, SpecKit.

## Create a repository

```sh
uvx copier copy --trust gh:srobroek/repo-template my-repo
cd my-repo
just setup                              # tools and git hooks
git add -A                              # the hooks check tracked files
just ci                                 # hooks, checks and tests
git commit -m "chore: start from srobroek/repo-template"
gh repo create OWNER/my-repo --public --source . --push
bash scripts/setup-repo.sh --dry-run    # review, then run without --dry-run
```

`--trust` lets the post-copy task run. The task initializes git, writes the
lockfiles and runs `bd init`. When you choose SpecKit, it also runs
`specify init`. When a step's tool is not installed, the task skips the step
and prints the command to run later.

## Questions

| Question | Choices | Default |
| --- | --- | --- |
| `project_name` | lowercase, digits and dashes | none |
| `github_owner`, `owner_type` | a user account or an organization | `srobroek`, user |
| `visibility` | public, private | public |
| `languages` | rust, python, ts, go, shell, terraform (any subset) | none |
| `ts_package_manager` | pnpm, bun | pnpm |
| `iac_tool` | OpenTofu, Terraform | OpenTofu |
| `license` | Apache-2.0, MIT, MPL-2.0, AGPL-3.0-only, GPL-3.0-only | Apache-2.0 |
| `docs_site` | a MkDocs site on GitHub Pages | no |
| `beads` | embedded (local Dolt), central (the fleet Dolt server) | embedded |
| `speckit` | run `specify init` | no |

The `license-picker` skill sets the license policy:

- MPL-2.0 for libraries.
- AGPL-3.0-only for applications.
- Apache-2.0 for templates and tooling.

A copyleft license adds `CONTRIBUTING.md` and a CLA through cla-assistant.io.

## CI in a rendered repository

Every workflow starts with the managed-CI header. It calls srobroek/ci-workflows
at one pinned commit, the one that the `v1.1.0` tag names. A template release
moves the pin, and `copier update` carries it into existing repositories.

- `ci.yml` runs these jobs on every ready pull request, in the merge queue and
  nightly:
  - `lint`: prek, then `just check`
  - `security`, `supply-chain` and `secrets`
  - one `test-<language>` job per language, and `docs` with a docs site

  The required check is `ci-gate / verdict`.
- The `changes` job plans the test jobs of a pull request. Each test job
  has a skip list:
  - docs, licence files, repository metadata and lint-only configs
  - the sources and manifests of the repository's other languages

  The plan skips a test job when every changed file is on its skip list. A file
  that the job owns still selects it. For example, a Go file under `docs/`
  selects `test-go`. Any other file runs every test job. The `docs` job runs
  when `docs/` or `mkdocs.yml` changed. A change to `mise.toml`, `mise.lock`,
  the `justfile` or `ci.yml` runs every job. The merge queue, nightly and manual
  runs also run every job. `ci-gate` passes a skipped job only when the plan
  left it out.
- In an organization repository, `select-runner` calls route jobs to the
  self-hosted pool. The routing is best-effort:
  - heavy jobs, one call each: `lint` and the Rust tests
  - light jobs, one call for all of them: `supply-chain` and the Python,
    TypeScript and Go tests
  - hosted: `security`, `secrets`, and the shell and Terraform tests

  Every call keeps `min-idle` at 1. A job goes to the pool when its selector
  sees an idle runner. Selectors that look at the same time can all see the
  same idle runner. Their jobs then wait in the pool for a slot.
- When the repository variable `POOL_FORCE` is `true`, the selectors skip and
  each routed job names its pool labels directly. When hosted capacity has no
  free runners, turn it on. A Dependabot run, a `pull_request_target` run and
  a pull request from another repository stay on `ubuntu-latest`.
- When the pool has no idle runner, a job uses the fallback. On odd run numbers
  the fallback is Blacksmith, if the organization variable `BLACKSMITH_ENABLED`
  is `true`. Otherwise it is `ubuntu-latest`.
- A personal repository runs on hosted runners only.
- `nightly.yml` runs the full supply-chain audit, the security scan and the
  history secret scan. In a public repository it also runs CodeQL and uploads
  every SARIF result to code scanning.
- `release-please.yml` runs as the release App, so the release pull request
  triggers CI. It reads `vars.RELEASE_APP_CLIENT_ID`,
  `secrets.RELEASE_APP_PRIVATE_KEY` and `vars.RELEASE_APP_BOT_LOGIN`.

### Caches

Only trusted runs write caches: the nightly and manual runs on `main`, and
the merge queue. A pull request restores caches and never saves one. Each
`actions/cache` key holds these parts:

- the OS and the architecture
- the toolchain version
- the lockfile hash

When the exact key misses, a restore key falls back to the newest entry for
the same toolchain.

| What | On a hosted runner | On a pool runner |
| --- | --- | --- |
| mise tools | `jdx/mise-action` cache, keyed on the mise config and the tools the job installs | the same |
| Shared workflows | `cache: true` on `lint`, `security`, `supply-chain` and `codeql` | the same |
| Rust | sccache in the GitHub cache (`mozilla-actions/sccache-action`, read-only on pull requests), and `Swatinem/rust-cache` for `target/` and the registry | sccache on the host (`SCCACHE_DIR` from the image), without rust-cache |
| Python | the uv cache, keyed on `uv.lock` | the host's uv cache, with `UV_LINK_MODE=copy` |
| TypeScript | the pnpm store (`pnpm-lock.yaml`) or `~/.bun/install/cache` (`bun.lock`) | the host's store |
| Go | `GOMODCACHE` and `GOCACHE`, keyed on `go.mod` and `go.sum` | the host's caches |
| Terraform, OpenTofu | `TF_PLUGIN_CACHE_DIR`, keyed on `.terraform.lock.hcl` | (the tests run hosted) |
| Docs site | the uv cache for `uvx mkdocs`, keyed on the `justfile` | (hosted) |

The Rust test job sets `CARGO_INCREMENTAL=0`, `CARGO_TERM_COLOR=always`,
`CARGO_NET_RETRY=10` and, to build without debug info,
`CARGO_PROFILE_DEV_DEBUG=0` and `CARGO_PROFILE_TEST_DEBUG=0`. It runs the tests
with `cargo nextest`. No file sets a cargo target directory: each repository
builds into its own `target/`.

A rendered Rust `Cargo.toml` sets `[profile.dev] debug = "line-tables-only"`.
The `test` profile inherits it, which can shrink test binaries compared with
full debug info. Backtraces keep file and line. To see locals in a debugger,
set `CARGO_PROFILE_DEV_DEBUG=true` or override the profile in your own
`.cargo/config.toml`.

CI overrides the profile and builds without debug info, which is smaller and
links faster than line tables. A panic message still names its file and line,
because that comes from the panic location. Only backtrace frames lose them. A
job that needs a symbolised backtrace, such as a crash triage job, sets both
variables to `line-tables-only`. The value needs Cargo 1.71 or newer. On older
Cargo, put `debug = 1` in the manifest and set both variables to `1` in that
job.

GitHub keeps 10 GB of cache per repository. Past that limit it evicts the
entries with the oldest last use. It also deletes any entry unused for 7
days.
`gh cache list` shows the entries, and `gh cache delete <key>` removes one.

### Local development

- `mise.toml` installs `sccache` and `cargo-nextest` with Rust, and sets
  `RUSTC_WRAPPER=sccache`.
- `.cargo/config.toml` sets `net.retry` and no target directory.
- `just python-install` runs `uv sync --frozen`. `just check-python` runs
  it, then `uv lock --check`, then pyright. `pyproject.toml` sets
  `python-downloads = "manual"`, so uv uses the Python that mise installs.
- `just ts-install` runs `pnpm install --frozen-lockfile --prefer-offline`.
  `tsconfig.json` writes incremental build info to `node_modules/.cache/tsc/`.

## Repository settings

`scripts/setup-repo.sh` applies the GitHub settings with `gh`. You can run it
again: it changes only what differs. `--dry-run` prints every call without
making one. The script never prints a secret value. It sets:

- Squash merges only, and branch deletion on merge.
- Auto-merge. A private repository on GitHub Free has no auto-merge, so the
  script reports the refusal and continues.
- Secret scanning, push protection and Dependabot alerts.
- SHA-pinned actions only.
- Approval for fork pull requests from outside contributors, in a public
  repository.
- In a public repository, a `main` ruleset that requires `ci-gate / verdict`.
  When an organization owns the repository, the ruleset adds a merge queue.
- For a copyleft license, the CLA status `license/cla` as a required check.
  cla-assistant.io also sets it on merge-group commits.
- Repository-level copies of the release App variables and secret, through
  fnox. The script copies them when no organization values reach the
  repository: a personal account, or a private repository.
- Pages from GitHub Actions, with a docs site.
- Links for the steps without an API: the Renovate App and cla-assistant.io.

## Shared configuration

Some tools can extend a base config. For these tools, `.config/ciwf/` holds a
base that `copier update` keeps in sync: Biome, ruff, gitleaks and
markdownlint. The root config file extends the base and holds the repository
settings.

`.editorconfig`, `rustfmt.toml` and `deny.toml` cannot extend a base, so Copier
syncs the whole file.

## Develop the template

`mise install` provides `just`, `prek` and `uv`. The tests run Copier through
`uvx`, at the version in `tests/lib.sh`.

```sh
just lint            # this repository's hooks
just test rust       # render tests/answers/rust.yml and run its `just ci`
just test-update     # copier update keeps settings, refreshes bases
just test-validators # unsafe answers are refused
just test-all        # every answer set, then the other tests
```

`tests/generate.sh` renders one answer set into a temporary directory and
checks:

- the managed-CI header and the default pin
- the expectations in `tests/expect/<set>.txt`: the settings dry run,
  `ci.yml`, the rendered files, and the parsed manifest values
- that every TOML and JSON file parses (`tests/manifests.py`)
- that each selector keeps `min-idle` at 1 and skips under `POOL_FORCE`
- that a heavy selector routes one job
- that each routed job names its pool labels under `POOL_FORCE`
- that every cache write needs a trusted run
- that no file sets a cargo target directory
- that the `changes` plan names the same jobs that `ci-gate` checks
- that the planner's path filters select the right jobs for sample paths
  (`tests/plan_paths.py`)
- `just --summary` and `just ci`
- that the staged-secret hook blocks a staged token
- the settings script against a stub `gh`: it continues after a refused
  setting, and a rerun updates the ruleset instead of adding one

The answer sets cover each language alone, plus one render with every
language.

The CI of this repository keeps one cache entry per answer set. The entry
holds what the rendered repository downloads:

- its mise tools and the Rust toolchain
- the hook environments
- the uv, cargo, sccache, Go, pnpm and bun caches

Runs on `main` save an entry at most once per week and set of tool pins,
hook pins and manifests. Pull requests restore it. The `generate`
job renders into a fixed path, so sccache finds the entries of the rendered
crate.
