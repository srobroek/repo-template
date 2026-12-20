#!/usr/bin/env python3
"""Checks that a rendered rc-gate caller and the workflow it pins agree.

The caller's `on:` block names the events that start it. The called rc-gate.yml
decides, per event, which of its jobs runs. A caller that starts on
`pull_request` while its pin is a release whose rc-gate only knows
`pull_request_target` posts no status on ordinary pull requests; the old
callee sends them to reconciliation instead. So the pin and the trigger are
checked together: the callee at the pinned commit must have a job whose `if:`
accepts each pull-request event the caller declares.

Usage: rc_gate_pin.py <workflows dir> [--source DIR]
  --source DIR  a checkout of ci-workflows to read the called workflow from,
                instead of GitHub (as in callers.py).
Needs PyYAML (the test runner supplies it through uvx).
"""

import sys
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
import callers  # noqa: E402  (the sibling script, for its pin parser and reader)

PULL_REQUEST_EVENTS = ("pull_request", "pull_request_target")


def accepted_events(callee_text):
    """The pull-request events that some job `if:` of the callee tests for."""
    jobs = (yaml.safe_load(callee_text) or {}).get("jobs") or {}
    conditions = " ".join(str(job.get("if", "")) for job in jobs.values())
    return {e for e in PULL_REQUEST_EVENTS if f"github.event_name == '{e}'" in conditions}


def check(caller_text, read_callee):
    """The errors of one rendered rc-gate caller; read_callee(name, sha) gives the callee text."""
    doc = yaml.safe_load(caller_text) or {}
    # YAML 1.1 reads the key `on` as true.
    triggers = doc.get("on", doc.get(True)) or {}
    declared = [e for e in PULL_REQUEST_EVENTS if e in triggers]
    errors = []
    if "pull_request" not in declared:
        errors.append("rc-gate.yml does not run on pull_request")
    matches = [callers.USES.match(job.get("uses") or "") for job in (doc.get("jobs") or {}).values()]
    pins = {m.groups() for m in matches if m}
    if len(pins) != 1:
        return errors + [f"rc-gate.yml calls {len(pins)} ci-workflows pins, not 1"]
    ((name, sha),) = pins
    accepted = accepted_events(read_callee(name, sha))
    errors += [
        f"rc-gate.yml runs on {event}, but {name} at {sha} has no job for it"
        for event in declared
        if event not in accepted
    ]
    return errors


# The `if:` of the `pr` job in v1.6.0 (pull_request_target only) and in v1.9.1.
OLD_IF = "github.event_name == 'pull_request_target' && !(github.event.pull_request.user.login == inputs.bot-login)"
NEW_IF = (
    "(github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && "
    "(github.event_name == 'pull_request' || github.event_name == 'pull_request_target')"
)


def callee(condition):
    return yaml.safe_dump({"jobs": {"pr": {"if": condition}, "reconcile": {"if": "true"}}})


def self_test():
    """The checker itself: an old callee is refused for a pull_request caller, a new one is not."""
    sha = "0" * 40
    uses = f"{callers.REPO}/.github/workflows/rc-gate.yml@{sha}"
    caller = yaml.safe_dump({"on": {"pull_request": {}}, "jobs": {"rc-gate": {"uses": uses}}})
    target = yaml.safe_dump({"on": {"pull_request_target": {}}, "jobs": {"rc-gate": {"uses": uses}}})
    assert check(caller, lambda n, s: callee(OLD_IF)), "a pull_request caller must be refused with an old callee"
    assert not check(caller, lambda n, s: callee(NEW_IF)), "a pull_request caller must pass with a new callee"
    assert check(target, lambda n, s: callee(NEW_IF)), "a caller without pull_request must be refused"


def main(argv):
    args = argv[1:]
    source = None
    if "--source" in args:
        i = args.index("--source")
        source = args[i + 1]
        del args[i : i + 2]
    if len(args) != 1:
        raise SystemExit(__doc__)
    self_test()
    caller_text = (Path(args[0]) / "rc-gate.yml").read_text()
    errors = check(caller_text, lambda name, sha: callers.read_workflow(name, sha, source))
    for e in errors:
        print(f"::error::{e}", file=sys.stderr)
    print("checked the rc-gate trigger against the callee at its pin")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
