#!/usr/bin/env python3
"""Check the heavy test tier and the release files of a rendered repository.

- heavy.yml: input `runs-on`, a `suites` job, and a plain `heavy-gate` leaf
  job (always(), needs every other job, no `uses`), so the gate job is named
  `heavy / heavy-gate` when a job with the id `heavy` calls the file.
- Every call of heavy.yml sits in a job with the id `heavy`, and passes `runs-on`
  exactly in a private repository (it reads CI_RUNNER there).
- ci.yml: no `labeled` or `edited` among the pull_request types, a `plan` and
  a `heavy` job, ci-gate needs both, the plan's heavy-label is empty and its
  release-pr-heavy follows require_rc. With the stages answer, `heavy` also
  needs `fast-gate` and its verdict, and ci-gate names `fast-gate` as its
  stage-gate. With the light profile: no schedule and merge-queue false.
- nightly.yml: since -> plan -> heavy, and no audit job waits for them. With
  the light profile: a weekly schedule and no since, plan or heavy job.
- release-families.yml: the heavy gate, and the component's require-rc.
- rc-gate.yml: lists `release` among the workflow_run workflows only with
  require_rc.
- With require_rc: release.yml runs on the RC tag only, its publish job needs
  the gate and heavy, and the families file, the asset list and the push
  filter agree with it. Without it: no asset list, and release.yml only with
  rust_binary.

Usage: tests/heavy_tier.py   (run in the render; needs PyYAML)
"""

import sys
from pathlib import Path

import yaml

WORKFLOWS = Path(".github/workflows")
HEAVY_CALL = "./.github/workflows/heavy.yml"
AUDITS = ("static-checks", "codeql")
errors: list[str] = []


def load(path: Path) -> dict:
    doc = yaml.safe_load(path.read_text(encoding="utf-8"))
    # YAML 1.1 reads the key `on` as true.
    if True in doc:
        doc["on"] = doc.pop(True)
    return doc


def need(cond: bool, message: str) -> None:
    if not cond:
        errors.append(message)


def needs_of(job: dict) -> list[str]:
    value = job.get("needs") or []
    return [value] if isinstance(value, str) else list(value)


answers = yaml.safe_load(Path(".copier-answers.yml").read_text(encoding="utf-8"))
require_rc = bool(answers.get("require_rc", False))
staged = bool(answers.get("stages", False))
light = answers.get("visibility") == "private" and answers.get("profile") == "light"
private = answers.get("visibility") == "private"
merge_queue = answers.get("visibility") == "public" and answers.get("owner_type") == "organization"

# heavy.yml
heavy = load(WORKFLOWS / "heavy.yml")
call = heavy["on"]["workflow_call"]
need(call["inputs"]["runs-on"].get("default") == '"ubuntu-latest"', "heavy.yml: runs-on defaults to '\"ubuntu-latest\"'")
jobs = heavy["jobs"]
need("suites" in jobs and "heavy-gate" in jobs, "heavy.yml: needs the jobs suites and heavy-gate")
gate = jobs.get("heavy-gate", {})
need("uses" not in gate, "heavy.yml: heavy-gate must be a plain job; a call to ci-gate.yml would nest its name")
need(gate.get("if") == "${{ always() }}", "heavy.yml: heavy-gate runs on always()")
need(sorted(needs_of(gate)) == sorted(j for j in jobs if j != "heavy-gate"), "heavy.yml: heavy-gate must need every other job")
need(gate.get("permissions") == {}, "heavy.yml: heavy-gate takes no permissions")
need("name" not in gate, "heavy.yml: heavy-gate keeps its id as its name")

# Every caller names its job `heavy`.
callers = []
for path in sorted(WORKFLOWS.glob("*.yml")):
    for job_id, job in load(path)["jobs"].items():
        if job.get("uses") == HEAVY_CALL:
            callers.append(path.name)
            need(job_id == "heavy", f"{path.name}: the job that calls heavy.yml is `{job_id}`, not `heavy`")
            need(("runs-on" in (job.get("with") or {})) is private, f"{path.name}: {job_id} passes runs-on exactly in a private repository")
need(sorted(callers) == sorted(["ci.yml"] + ([] if light else ["nightly.yml"]) + (["release.yml"] if require_rc else [])), f"heavy.yml is called from {callers}")

# ci.yml
ci = load(WORKFLOWS / "ci.yml")
need(ci["on"]["pull_request"]["types"] == ["opened", "synchronize", "reopened", "ready_for_review"], "ci.yml: pull_request types are opened, synchronize, reopened, ready_for_review")
need(("schedule" in ci["on"]) is not light, "ci.yml: a schedule exactly outside the light profile")
cijobs = ci["jobs"]
plan = cijobs["plan"]
need((plan["with"]["heavy-events"]) == '["workflow_dispatch"]', "ci.yml: the nightly owns the schedule, so heavy-events is the dispatch only")
need(plan["with"]["release-pr-heavy"] is (not require_rc), "ci.yml: release-pr-heavy is the opposite of require_rc")
need(plan["with"]["contracts"] == "none", "ci.yml: contracts none")
need(plan["with"]["release-pr-lanes"] == "[]", "ci.yml: release-pr-lanes names no lane that the lane file lacks")
need(plan["with"].get("heavy-label") == "", "ci.yml: no label starts the heavy tier, so heavy-label is empty")
if light:
    need(plan["with"].get("merge-queue") == "false", "ci.yml: the light profile sets merge-queue false")
need(needs_of(cijobs["heavy"]) == (["plan", "fast-gate"] if staged else ["plan"]), "ci.yml: heavy needs plan, and fast-gate when staged")
need("needs.plan.outputs.heavy == 'true'" in cijobs["heavy"]["if"], "ci.yml: heavy runs only when plan selects it")
need(("needs.fast-gate.outputs.verdict == 'pass'" in cijobs["heavy"]["if"]) is staged, "ci.yml: heavy tests the fast gate's verdict exactly when staged")
need({"plan", "heavy", "changes"} <= set(needs_of(cijobs["ci-gate"])), "ci.yml: ci-gate needs changes, plan and heavy")
need(("fast-gate" in cijobs) is staged, "ci.yml: a fast-gate job exactly when staged")
if staged:
    fast = cijobs["fast-gate"]
    need(fast["with"]["stage"] == "fast" and fast["with"]["planner"] == "changes", "ci.yml: fast-gate runs ci-gate.yml with stage fast")
    need(sorted(needs_of(fast)) == sorted(j for j in needs_of(cijobs["ci-gate"]) if j not in ("fast-gate", "heavy")), "ci.yml: fast-gate needs every fast job and nothing slow")
    need("fast-gate" in needs_of(cijobs["ci-gate"]) and cijobs["ci-gate"]["with"].get("stage-gate") == "fast-gate", "ci.yml: ci-gate names fast-gate as its stage-gate")
    need("stages" in cijobs["changes"]["outputs"], "ci.yml: changes outputs the stages")
for name, job in cijobs.items():
    if name.startswith("test-") and str(job.get("uses", "")).startswith("sjors-agentic/ci-workflows/.github/workflows/test.yml"):
        need((job["with"].get("fail-fast-events") == '["merge_group"]') is merge_queue, f"ci.yml: {name} fails fast in the merge queue exactly when there is one")
need("plan" in needs_of(cijobs["changes"]), "ci.yml: changes needs plan")

# nightly.yml
nightly_doc = load(WORKFLOWS / "nightly.yml")
nightly = nightly_doc["jobs"]
if light:
    need(not {"since", "plan", "heavy"} & set(nightly), "nightly.yml: the light profile has no since, plan or heavy job")
    need(nightly_doc["on"]["schedule"][0]["cron"].split()[-1] == "1", "nightly.yml: the light profile runs weekly")
else:
    need(needs_of(nightly["plan"]) == ["since"], "nightly.yml: plan needs since")
    need(needs_of(nightly["heavy"]) == ["plan"], "nightly.yml: heavy needs plan")
    need(nightly["plan"]["with"]["nightly-changed"] == "${{ needs.since.outputs.changed }}", "nightly.yml: plan gets nightly-changed")
for name in AUDITS:
    if name in nightly:
        need(not {"since", "plan", "heavy"} & set(needs_of(nightly[name])), f"nightly.yml: {name} must run every night, whatever `since` says")

# release-families.yml
families = yaml.safe_load(Path(".github/release-families.yml").read_text(encoding="utf-8"))
component = families["components"][0]
need(families["version"] == 1 and len(families["components"]) == 1, "release-families.yml: version 1, one component")
need(component["name"] == answers["project_name"], "release-families.yml: the component is the project")
need(component["require-rc"] is require_rc, "release-families.yml: require-rc follows the require_rc answer")
need(families["heavy"] == {"job": "heavy / heavy-gate", "workflow": ".github/workflows/ci.yml"}, "release-families.yml: the heavy gate")
kinds = [f["kind"] for f in component["families"]]
need(kinds == (["stable", "rc"] if require_rc else ["stable"]), f"release-families.yml: families {kinds}")

# rc-gate.yml
rc_gate = load(WORKFLOWS / "rc-gate.yml")
need(rc_gate["on"]["workflow_run"]["workflows"] == (["release", "ci"] if require_rc else ["ci"]), "rc-gate.yml: workflow_run workflows")
need("pull_request" in rc_gate["on"] and "workflow_dispatch" in rc_gate["on"], "rc-gate.yml: triggers")

# release.yml and its files
release = WORKFLOWS / "release.yml"
assets = Path(".github/release-assets") / f"{answers['project_name']}.txt"
# With rust_binary, release.yml is cargo-dist's generated workflow (generate.sh checks it).
rust_binary = bool(answers.get("rust_binary", False))
need(release.exists() is (require_rc or rust_binary), "release.yml exists exactly with require_rc or rust_binary")
need(assets.exists() is require_rc, "the asset list exists exactly when require_rc is true")
if require_rc:
    rel = load(release)
    rc_family = component["families"][1]
    need(rel["on"] == {"push": {"tags": [rc_family["push"]]}}, "release.yml: runs on the push filter of the rc family only")
    need(rc_family.get("cut") is True, "release-families.yml: the rc family is the one to cut")
    rjobs = rel["jobs"]
    need({"gate", "heavy"} <= set(needs_of(rjobs["publish"])), "release.yml: publish needs gate and heavy")
    required = component["gates"]["required"]
    need(len(required) == 1 and required[0]["evidence"] is True, "release-families.yml: one required gate with evidence")
    need(rjobs["gate"].get("name") == required[0]["name"], "release.yml: the gate job's name is the families file's gate name")
    need(any(step.get("with", {}).get("gate") == required[0]["id"] for step in rjobs["gate"]["steps"]), "release.yml: the gate job verifies with the gate id")
    need(needs_of(rjobs["classify"]) == [], "release.yml: classify runs first, before any secret")
    secret_jobs = [j for j, body in rjobs.items() if "secrets.RELEASE_APP_PRIVATE_KEY" in yaml.safe_dump(body)]
    need(all("classify" in needs_of(rjobs[j]) or j in {"stage", "gate", "publish"} for j in secret_jobs), f"release.yml: a secret job does not follow classify: {secret_jobs}")
    cut = load(WORKFLOWS / "release-please.yml")["jobs"]["cut"]
    need(cut["with"]["component"] == answers["project_name"], "release-please.yml: the cut job names the component")
    text = assets.read_text(encoding="utf-8")
    need(f"{answers['project_name']}-{{version}}.tar.gz" in text, "the asset list names the source tarball")
else:
    need("cut" not in load(WORKFLOWS / "release-please.yml")["jobs"], "release-please.yml: a cut job without require_rc")

for line in errors:
    print(f"::error::{line}", file=sys.stderr)
sys.exit(1 if errors else 0)
