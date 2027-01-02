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
- A `Taskfile.yml` that includes the shared tasks of ci-workflows, pinned by tag,
  and `.taskrc.yml`. Its `task ci` runs the same hooks, checks and tests as CI.
- prek hooks from remote hook repositories, pinned by tag. `task hooks`
  installs the pre-commit, commit-msg and pre-push hooks (the pre-push hook
  is the hygiene dependency check). The config follows the base
  fragment of the ci-workflows baseline (`presets/prek`). From ci-workflows
  v3.0.0 on it adds the ciwf hooks, and the commit-msg ones check the message.
  `ciwf-presets-drift` enforces the baseline only when
  `.config/ciwf/MANIFEST.json` lists the config as verified. `ciwf-header` is not
  rendered: without a manifest it fails every workflow that starts with the
  managed-CI header.
- Thin GitHub Actions callers of
  [sjors-agentic/ci-workflows](https://github.com/sjors-agentic/ci-workflows):
  - `ci.yml`
  - `nightly.yml`
  - `heavy.yml`, the heavy test tier
  - `release-please.yml`
  - `rc-gate.yml`
  - `release.yml`, with `require_rc`
  - `pr-title.yml`
  - `docs.yml`, with a docs site
- `.github/release-families.yml`, the tag families that `rc-gate.yml` reads.
- release-please through the release App.
- The Renovate preset.
- A license with REUSE data.
- `scripts/setup-repo.sh` for the GitHub settings.
- A Beads ledger and, on request, SpecKit.

## Create a repository

```sh
uvx copier copy --trust gh:srobroek/repo-template my-repo
cd my-repo
task setup                              # tools and git hooks
git add -A                              # the hooks check tracked files
task ci                                 # hooks, checks and tests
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
| `profile` | light, standard. Asked for private repositories only; the light profile suits GitHub Free (see [The light profile](#the-light-profile)) | light for a user account, standard for an organization |
| `stages` | fast jobs first, slow jobs only when the fast stage passes (see [Stages](#stages)) | no |
| `hygiene` | `off`, `report` or `gate`: a `hygiene` job (dead code, unused dependencies, duplication, complexity: [hygiene.md](https://github.com/sjors-agentic/ci-workflows/blob/v3.7.0/docs/hygiene.md)) in `ci.yml` and `nightly.yml`. `report` fails on nothing. `gate` enforces `shear`, `vulture`, `deptry` and `knip` for the languages present (`knip` with pnpm only: the shared workflow installs no Bun, so with a `bun.lock` it would error before it looks at the code) and adds the job to the `ci-gate` needs. A pull request from a fork skips `knip` and `deptry`, and a skipped check does not fail the verdict: a public personal repository has no merge queue to run them again before merge. `deadcode` is never enforced, because it flags a library's exported functions: the callers leave `checks` at the shared default (`all`), so a full run (nightly) still executes it and only reports | report |
| `docs_site` | a MkDocs site on GitHub Pages | no |
| `containerfile` | a hadolint baseline: `.hadolint.yaml` and the hook. It renders no Containerfile | no |
| `require_rc` | release candidates gate every release; the heavy tier runs in the candidate's run, not on the release PR | no (public repositories only) |
| `rust_binary` (Rust only) | the crate ships a binary, released with cargo-dist ([Rust binary releases](#rust-binary-releases-rust_binary)). Needs a public organization repository and `require_rc` off | no |
| `beads` | embedded (local Dolt), central (the fleet Dolt server) | embedded |
| `speckit` | run `specify init` | no |

The `license-picker` skill sets the license policy:

- MPL-2.0 for libraries.
- AGPL-3.0-only for applications.
- Apache-2.0 for templates and tooling.

A copyleft license adds `CONTRIBUTING.md` and a CLA through cla-assistant.io.

## CI in a rendered repository

Every workflow starts with the managed-CI header. It calls sjors-agentic/ci-workflows
at one pinned commit, the one that the `v3.16.0` tag names. A template release
moves the pin, and `copier update` carries it into existing repositories.

- `ci.yml` runs these jobs on every ready pull request, in the merge queue and
  nightly:
  - `lint`: prek, then `task check`
  - `static-checks`: the supply-chain audit, the security checks and the
    secrets scan in one job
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
  the `Taskfile.yml` or `ci.yml` runs every job. The merge queue, nightly and manual
  runs also run every job. `ci-gate` passes a skipped job only when the plan
  left it out.
- The `plan` job calls `plan.yml` to decide whether the heavy test tier runs
  (see [Test tiers](#test-tiers)). `ci-gate` also needs `plan` and `heavy`. It
  accepts the skipped `heavy` job when the plan left it out.
- A public repository's jobs run on `ubuntu-latest`. In a private repository,
  `lint`, `static-checks`, the heavy tier and the Rust, Python, TypeScript and Go
  tests take their runner from the repository variable `CI_RUNNER` (a JSON
  label list) and run on `ubuntu-latest` while it is unset. The shell and Terraform
  tests and the docs build stay hosted.
  Set `CI_RUNNER` on the repository, never on an organization that also holds
  public repositories.
- `ci.yml` runs on `pull_request` types `opened`, `synchronize`, `reopened` and
  `ready_for_review`: a label or an edit never restarts it. A new push cancels
  the pull request's older run; other runs have their own group and finish.
- `pr-title.yml` checks the title on its own, so a retitle re-runs only that
  check. The ruleset requires `pr-title / check` next to `ci-gate / verdict`.
- `nightly.yml` runs the full supply-chain audit, the security scan and the
  history secret scan. In a public repository it also runs CodeQL and uploads
  every SARIF result to code scanning. It also runs the heavy tier on a night
  with a commit since the last successful nightly. The audits never wait for
  that check.
- `release-please.yml` runs as the release App, so the release pull request
  triggers CI. It reads `vars.RELEASE_APP_CLIENT_ID`,
  `secrets.RELEASE_APP_PRIVATE_KEY` and `vars.RELEASE_APP_BOT_LOGIN`.

### Rust binary releases (`rust_binary`)

`rust_binary` adds `src/main.rs` and replaces the release with the
[cargo-dist flow of ci-workflows](https://github.com/sjors-agentic/ci-workflows/blob/main/docs/cargo-dist.md):

- `dist-workspace.toml` and dist's generated `release.yml`, unedited. No
  `allow-dirty`.
- A `dist-plan` job in `ci.yml`, which `ci-gate` requires.
- `release-dispatch.yml` creates `release-verify/vX.Y.Z` at the release PR's
  merge commit and dispatches `release.yml` on it. The merge queue merges one
  pull request at a time, because the dispatcher compares only the pushed head
  with its parent.
- `release-evidence.yml` requires a successful `merge_group` run of `ci.yml` at
  that commit. `release-publish.yml` signs with minisign and creates the tag.
  `release-after.yml` relabels the PR and deletes the branch.
- release-please keeps the release PR only (`skip-github-release`).

The answer needs a public organization repository and `require_rc` off. A
user-owned or private repository has no merge queue, so the evidence job would
find no `merge_group` run. A Rust repository without `rust_binary` is a library
(`publish = false`) and keeps the release-please release: cargo-dist releases
binaries, so the ci-workflows flow does not apply to it.

Releasing takes a second GitHub App, whose key only the `release-app`
environment holds. It is the one bypass actor of the rulesets. The release-PR
App's key is an organization secret that every branch can read, and an
environment copy does not narrow it.

The maintainer sets up, in this order: the `release-verify/v*` branch ruleset,
the `release` and `release-app` environments, the two `v*` tag rulesets and their
pin, then the secrets and `keys/release.pub`.
`env RELEASE_ENV_APP_ID=<id> bash scripts/setup-repo.sh` does the GitHub settings
in that order. The rendered `docs/releasing.md` has the full steps.

### Test tiers

A rendered repository follows the
[test tiers](https://github.com/sjors-agentic/ci-workflows/blob/main/docs/test-tiers.md)
of ci-workflows:

- T1 runs on a pull request: lint, the type checkers, the build and the unit
  tests.
- T2 runs in the merge queue. A repository without a queue runs T2 together
  with T1. Lint stays in the queue run, because `task check` holds the type
  checkers.
- T3, the heavy tier, holds the suites that a pull request cannot afford.
  `task test-heavy` is a stub that prints that no heavy suite exists. Put the
  commands of the suites there. `heavy.yml` runs it, and its gate job is
  `heavy / heavy-gate`.

The heavy tier runs on a manual run of `ci.yml` and on a night with new
commits. With `require_rc` off, it also runs on a release PR. A scheduled run
of `ci.yml` does not start it, so the tier runs once a night.

`require_rc` decides how a release meets the heavy tier:

- **Off (default):** the heavy tier runs on the release PR. `rc-gate.yml` posts
  `release/rc-gate` on that PR. The status turns green when the heavy run
  passes.
- **On:** the release PR does not run the heavy tier. A release candidate gates
  the release. Run `release-please.yml` with `rc` ticked. It tags the head of
  the release PR as `vX.Y.Z-rc.N`. `release.yml` runs on that tag only. It builds
  the assets with `task dist`, which makes a source tarball until you replace
  it. It then attests them, stages a prerelease, verifies it and runs the heavy
  tier. The publish job waits for both. `.github/release-assets/<name>.txt`
  lists the assets. release-please keeps the stable release.

`scripts/setup-repo.sh` does not require `release/rc-gate` in the ruleset. Add
it after the first passing verdict.

### Stages

With `stages` on, `ci.yml` runs its fast jobs first, and a `fast-gate` job
(`ci-gate.yml` with `stage: fast`) judges them. The heavy tier is the slow
stage: it needs `fast-gate` and its `pass` verdict, so a failed fast stage
skips it. `ci-gate` names `fast-gate` as its `stage-gate`. The `changes` job
writes a `stages` output with one entry per plan key. Lint, the audits and the
unit tests stay fast.

New repositories start small, so `stages` defaults to off. The design rule
([test-tiers.md](https://github.com/sjors-agentic/ci-workflows/blob/main/docs/test-tiers.md#stages))
stages a repository only when the slow stage takes 10 minutes or more and at
least three times as long as the fast one. To stage an integration, sharded or
end-to-end job, add it to the slow list of the `stages` step in `changes`, add
`fast-gate` to its `needs`, test `needs.fast-gate.outputs.verdict == 'pass'` in
its `if:`, and remove it from the `needs` of `fast-gate`. `ci-gate` keeps it.

In an organization repository with a merge queue, each `test-<language>` call
passes `fail-fast-events: '["merge_group"]'`. It matters once the call sets
`shards` above 1: one failed shard ejects the merge group, so the other shards
stop.

### The light profile

A private repository on GitHub Free draws its hosted minutes from the account's
monthly allowance and has no rulesets and no merge queue. With `profile: light`:

- `ci.yml` has no schedule and no merge queue. The plan call sets
  `merge-queue: "false"`.
- The heavy tier runs on a manual run and on a release PR only.
- `nightly.yml` runs weekly (Mondays) and holds the audits only: no `since`,
  `plan` or `heavy` job.
- No `ci.yml` run saves test caches: the workflow has no schedule and no queue,
  and a pull request or a manual run only restores. The weekly nightly run
  saves the audit caches.
- The profile changes `ci.yml` and `nightly.yml`. It does not remove the
  `ci.yml` jobs of a repository without code, and `task test-heavy` stays a
  stub until you fill it in.

The profile is described in
[test-tiers.md](https://github.com/sjors-agentic/ci-workflows/blob/main/docs/test-tiers.md#the-light-profile).

### Caches

The shared `test` workflow runs `actions/setup-ci`, which owns the test jobs'
caches. Only trusted runs write caches: the nightly run and the merge queue. A
pull request or a manual run restores caches and never saves one. A key holds
the OS, the architecture, the toolchain version and the lockfile hash. When the
exact key misses, a restore key falls back to the newest entry for the same
toolchain.

| What | On a hosted runner | On a pool runner |
| --- | --- | --- |
| mise tools | `jdx/mise-action` cache, keyed on the mise config and the tools the job installs | the same |
| Shared workflows | `cache: true` on `lint` and `static-checks`; `codeql` in the nightly run | the same |
| Rust | `Swatinem/rust-cache` for `target/` and the registry | sccache on the host (`SCCACHE_DIR` from the image), without rust-cache |
| Python, TypeScript, Go | the uv cache, the pnpm store or bun cache, and the Go module and build caches, keyed on the lockfiles | the host's caches |
| Shell, Terraform, docs site | the tools only (these jobs run hosted) | (hosted) |

A test job installs the tools of its own language. A Python or TypeScript job
also installs the package managers of the other languages that have a
lockfile, because `setup-ci` installs the project of every lockfile at the
root. The Rust, Go, shell and Terraform jobs install no project.

The Rust tests run with `cargo nextest` and `cargo test --doc`. A rendered
`.config/nextest.toml` holds the `default` and `ci` profiles. Each has a
`slow-timeout` and no retries. `ci` inherits `default` and mirrors the
ci-workflows nextest preset. The rendered `Taskfile.yml` sets `NEXTEST_PROFILE`
to `ci` when the `CI` variable is present, so the `ci` profile writes a JUnit
report to `target/nextest/ci/junit.xml` (`[profile.ci.junit]` configures it).
The report stays on the runner: ci-workflows v3.7.0 reads a `custom` runner's
report only when given `junit-path`, and `test.yml` has no such input for the
`custom` runner that calls `task test-rust`, so the CI test summary and the
`junit-*` artifacts hold no Rust results. A runner that passes `--retries`
could add merge queue retries. The pinned custom runner does not. Tests use `insta`
for snapshots (`cargo insta review` blesses a change, see Local development).
No file sets a cargo target directory: each repository builds into its own
`target/`.

A rendered Rust `Cargo.toml` sets `[profile.dev] debug = "line-tables-only"`.
`[profile.dev.package."*"]` sets `debug = false`, so dependencies carry no
debug info. The `test` profile inherits both, which can shrink test binaries
compared with full debug info. Backtraces keep file and line. To see locals in
a debugger, set `CARGO_PROFILE_DEV_DEBUG=true` or override the profile in your
own `.cargo/config.toml`.

GitHub keeps 10 GB of cache per repository. Past that limit it evicts the
entries with the oldest last use. It also deletes any entry unused for 7
days.
`gh cache list` shows the entries, and `gh cache delete <key>` removes one.

### Local development

- `mise.toml` installs `sccache` and `cargo-nextest` with Rust, and sets
  `RUSTC_WRAPPER=sccache`. It also installs `cargo-insta` with the `cargo:`
  backend, which builds it from source (the aqua package has no linux/arm64
  build), so the first `mise install` takes longer.
- `.cargo/config.toml` sets `net.retry` and no target directory.
- `mise.toml` sets `UV_COMPILE_BYTECODE=1` for a Python project, so
  pytest starts faster.
- `task python-install` runs `uv sync --frozen`. `task check-python` runs
  it, then `uv lock --check`, then pyright. `pyproject.toml` sets
  `python-downloads = "manual"`, so uv uses the Python that mise installs.
- A new Python project gets these pytest defaults, pinned in `pyproject.toml`
  (answer `python_test_defaults`, default yes on a copy). **`copier update` of
  a project made before them defaults the answer to no**: it adds no
  dependencies, settings or sample tests, while answer-derived values such as
  the package path in `pyproject.toml` still update. To adopt them, answer yes
  (`copier update --trust --data python_test_defaults=true`), then run
  `uv lock` and commit `uv.lock`. An ordinary `_tasks` entry cannot refresh
  `uv.lock` safely: copier runs it before it re-applies the project's own
  edits. The defaults:
  - pytest-xdist, opt-in with `-n auto --dist loadgroup`.
  - pytest-randomly.
  - pytest-timeout (60 s, thread method).
  - pytest-socket, which blocks the network and allows unix sockets
    (`@pytest.mark.enable_socket` opts out).
  - time-machine, inline-snapshot and syrupy.
  - the `quarantine` marker, with `--strict-markers` on.
- `task ts-install` runs `pnpm install --frozen-lockfile --prefer-offline`.
  `tsconfig.json` writes incremental build info to `node_modules/.cache/tsc/`.
- `copier update` changes `package.json` but never the lockfile (the post-copy
  task writes lockfiles on `copier copy` only), and `ts-install` uses
  `--frozen-lockfile`. When an update adds a dependency (`fast-check`,
  `@fast-check/vitest`), CI fails until the project refreshes its lock: run
  `pnpm install --lockfile-only` (pnpm) or `bun install --lockfile-only`
  (Bun), and commit the lockfile with the update. `tests/update.sh` covers this
  update path for both package managers.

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
- Immutable releases, through `gh api -X PUT repos/OWNER/NAME/immutable-releases`.
  The script skips the call when the repository already reports `enabled` or
  `enforced_by_owner`. When the call fails (a private repository on GitHub Free
  can refuse it), the script warns with the command and continues.
- Pages from GitHub Actions, with a docs site.
- Links for the steps without an API: the Renovate App and cla-assistant.io.

### Immutable releases

A rendered repository documents the setting in its README, in
`docs/engineering.md` and in `AGENTS.md`. Once a release is published, its
assets cannot be added, replaced or deleted, and its tag cannot be moved or
deleted while the release exists. The setting covers only releases published
after it is on, so run the script before the first release. To check the state:

```sh
gh api repos/OWNER/NAME/immutable-releases   # {"enabled":..,"enforced_by_owner":..}
```

An organization can enforce the setting for every repository with
`gh api -X PUT orgs/ORG/settings/immutable-releases -f enforced_repositories=all`.
A repository then reports `enforced_by_owner: true`.

## Shared configuration

Some tools can extend a base config. For these tools, `.config/ciwf/` holds a
base that `copier update` keeps in sync: Biome, ruff, gitleaks and
markdownlint. The root config file extends the base and holds the repository
settings.

`.editorconfig`, `rustfmt.toml` and `deny.toml` cannot extend a base, so Copier
syncs the whole file.

## Update an existing repository

`copier update --trust` changes the manifests but not the lockfiles, because
the post-copy task writes lockfiles only on `copier copy`. When an update adds
a dependency, the old lockfile is stale and CI fails until you refresh it.

For Rust, the update that adds `insta` needs one step. Run `mise install`.
Then run `mise exec -- cargo check --tests`, which adds the new entries to
`Cargo.lock`. Commit the lockfile with the template update. Clippy and nextest
run with `--locked`, so keep `--locked` in CI: it is what reports the stale
lockfile.

`tests/update.sh` covers the base sync with a shell project. No test updates a
Rust project, so none covers `Cargo.lock`.

## Develop the template

`mise install` provides `task`, `prek` and `uv`. The tests run Copier through
`uvx`, at the version in `tests/lib.sh`.

The tests check each ci-workflows call against the workflow at the pinned
commit and tag, read from GitHub. To test a pin without a release, clone
ci-workflows, tag the pinned commit there and set `CIWF_SOURCE` to the clone:

```sh
CIWF_SOURCE=/path/to/ci-workflows task test SET=rust
```

```sh
task lint            # this repository's hooks
task test SET=rust   # render tests/answers/rust.yml and run its `task ci`
task test-update     # copier update keeps settings, refreshes bases
task test-validators # unsafe answers are refused
task test-all        # every answer set, then the other tests
```

`tests/generate.sh` renders one answer set into a temporary directory and
checks:

- the managed-CI header and the default pin
- the expectations in `tests/expect/<set>.txt`: the settings dry run,
  `ci.yml`, the rendered files, and the parsed manifest values
- that every TOML and JSON file parses (`tests/manifests.py`)
- that no selector or pool variable remains, and that the jobs that read
  `CI_RUNNER` are the routed jobs of the expectations
- that every cache write needs a trusted run
- that no file sets a cargo target directory
- that the `changes` plan names the same jobs that `ci-gate` checks, and the
  `heavy` key
- that the planner's path filters select the right jobs for sample paths
  (`tests/plan_paths.py`)
- `task --list` and `task ci`
- that the staged-secret hook blocks a staged token
- the settings script against a stub `gh`: it continues after a refused
  setting, and a rerun updates the ruleset instead of adding one. It enables
  immutable releases once, makes no PUT when the setting is `enabled` or
  only `enforced_by_owner`, and warns and finishes when the call is refused

The answer sets cover each language alone, plus one render with every
language. The `shell` set also renders once with a ci-workflows pin before v3.0.0,
to check that the ciwf hooks are left out there.

On a pull request, `.github/ci-lanes.yml` (the shared `plan.yml`) selects the
answer sets to render, one job each (`render.yml`):

- a change to one of the seven known fixtures (`tests/answers/<set>.yml`,
  `tests/expect/<set>.txt`) renders that set, and `update` also runs for
  `tests/answers/shell.yml`, which `tests/update.sh` renders. A new answer or
  expectation file that no lane names is an input, so it runs every lane;
- a change to the shared Jinja, `copier.yml`, `includes/`, `tasks/`,
  `tests/lib.sh` or the CI files renders all seven sets;
- `tests/update.sh` and `tests/validators.sh` run only `update`;
  `tests/generate.sh` and its helpers (`callers.py`, `plan_paths.py` and the
  other helper scripts) render the seven sets and skip `update`;
- the root README, the changelog and the release files render none, and only
  `lint` runs;
- a change to `.pre-commit-config.yaml`, `.markdownlint-cli2.yaml`, `mise.toml`
  or `Taskfile.yml` also runs `lint-all`, which lints every file (`task lint`),
  because the changed-file `lint` would not recheck the files that the new
  rules cover;
- any other path is an input, so it runs every lane.

A release PR that changes only the root `CHANGELOG.md` and
`.release-please-manifest.json` runs `lint` alone. One that also changes
`template/CHANGELOG.md` follows the paths above.

Push, the weekly run, a manual run and the merge queue run every lane.

The CI of this repository keeps one cache entry per answer set. The entry
holds what the rendered repository downloads:

- its mise tools and the Rust toolchain
- the hook environments
- the uv, cargo, sccache, Go, pnpm and bun caches

Runs on `main` save an entry at most once per week and set of tool pins,
hook pins and manifests. Pull requests restore it. The `render.yml`
job renders into a fixed path, so sccache finds the entries of the rendered
crate.
