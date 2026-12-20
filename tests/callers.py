#!/usr/bin/env python3
"""Checks every sjors-agentic/ci-workflows call in a rendered repository against the
workflow it pins: each `with:` key is an input of the called workflow, every
required input is passed, each `secrets:` key is a declared secret, and each
`needs.<job>.outputs.<name>` read from a called job is an output it declares.
All calls pin one commit, and the `# vX.Y.Z` comment is the tag of that commit.

Usage: callers.py <workflows dir> [--source DIR]
  --source DIR  a checkout of ci-workflows to read the called workflows and
                tags from, instead of GitHub.
Needs PyYAML (the test runner supplies it through uvx).
"""

import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import yaml

REPO = "sjors-agentic/ci-workflows"
USES = re.compile(rf"^{REPO}/\.github/workflows/([\w-]+\.yml)@([0-9a-f]{{40}})$")
# `uses:` of one job block, with its optional version comment.
USES_LINE = re.compile(r"^    uses: (\S+)(?: # (v\d+\.\d+\.\d+))?\s*$", re.M)
# needs.<job>.outputs.<name>, or needs.<job>.outputs['<name>'].
NEEDS_OUT = re.compile(r"needs\.([\w-]+)\.outputs(?:\.([\w-]+)|\[\s*['\"]([\w-]+)['\"]\s*\])")
RETRIES = 3


def fetch(url):
    """The body of a URL, retrying a transient failure a bounded number of times."""
    for attempt in range(RETRIES):
        try:
            with urllib.request.urlopen(url, timeout=30) as r:  # noqa: S310 (fixed https host)
                return r.read().decode()
        except urllib.error.HTTPError as e:
            # 404 and the like are final; only a server error is worth another try.
            if e.code < 500 or attempt == RETRIES - 1:
                raise
        except OSError:
            if attempt == RETRIES - 1:
                raise
        time.sleep(2 * (attempt + 1))
    raise AssertionError("unreachable")


def read_workflow(name, sha, source):
    """The text of a called workflow at the pinned commit."""
    path = f".github/workflows/{name}"
    if source:
        # The blob at the pinned commit, never the checkout's working tree.
        cmd = ["git", "-C", source, "show", f"{sha}:{path}"]
        done = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if done.returncode:
            raise OSError(done.stderr.strip() or f"no {path} at {sha}")
        return done.stdout
    return fetch(f"https://raw.githubusercontent.com/{REPO}/{sha}/{path}")


def load_called(name, sha, source):
    """The workflow_call interface of one called workflow, or an error string."""
    try:
        text = read_workflow(name, sha, source)
    except OSError as e:
        return f"cannot read {name} at {sha}: {e}"
    doc = yaml.safe_load(text)
    # YAML 1.1 reads the key `on` as true.
    trigger = doc.get("on", doc.get(True))
    call = trigger.get("workflow_call") if isinstance(trigger, dict) else None
    if call is None:
        return f"{name} at {sha} has no workflow_call trigger"
    return {k: call.get(k) or {} for k in ("inputs", "secrets", "outputs")}


def ls_remote(tag):
    """The `git ls-remote` listing of a tag, with a timeout and bounded retries."""
    cmd = ["git", "ls-remote", f"https://github.com/{REPO}", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}"]
    reason = ""
    for attempt in range(RETRIES):
        try:
            done = subprocess.run(cmd, capture_output=True, text=True, check=False, timeout=60)
        except subprocess.TimeoutExpired:
            reason = "timed out"
        else:
            if not done.returncode:
                return done.stdout
            reason = done.stderr.strip()
        time.sleep(2 * (attempt + 1))
    raise OSError(f"git ls-remote failed for {tag}: {reason}")


def tag_commit(tag, source):
    """The commit a ci-workflows tag names, or None."""
    if source:
        cmd = ["git", "-C", source, "rev-parse", "--verify", "--quiet", f"refs/tags/{tag}^{{commit}}"]
        out = subprocess.run(cmd, capture_output=True, text=True, check=False).stdout.split()
        return out[0] if out else None
    refs = {}
    for line in ls_remote(tag).splitlines():
        sha, ref = line.split()
        refs[ref] = sha
    # An annotated tag lists its commit under the peeled ref.
    return refs.get(f"refs/tags/{tag}^{{}}") or refs.get(f"refs/tags/{tag}")


def check_call(where, job, spec):
    errors = []
    passed = job.get("with") or {}
    secrets = job.get("secrets") or {}
    errors += [f"{where}: unknown input `{k}`" for k in passed if k not in spec["inputs"]]
    errors += [f"{where}: required input `{k}` is not passed" for k, d in spec["inputs"].items() if d.get("required") and k not in passed]
    errors += [f"{where}: unknown secret `{k}`" for k in secrets if k not in spec["secrets"]]
    errors += [f"{where}: required secret `{k}` is not passed" for k, d in spec["secrets"].items() if d.get("required") and k not in secrets]
    return errors


def check_file(path, source, interfaces, pins):
    """Checks the calls in one workflow file; fills interfaces and pins."""
    text = path.read_text()
    jobs = (yaml.safe_load(text) or {}).get("jobs") or {}
    # Each job's own `uses:` line, split on the two-space job keys.
    blocks = {}
    for block in re.split(r"(?m)^(?=  [\w-]+:\s*$)", text):
        m = re.match(r"  ([\w-]+):", block)
        if m:
            blocks[m.group(1)] = USES_LINE.search(block)
    errors = []
    outputs = {}
    for job_id, job in jobs.items():
        uses = job.get("uses") or ""
        if not uses.startswith(f"{REPO}/"):
            continue
        m = USES.match(uses)
        line = blocks.get(job_id)
        if not m or not line or not line.group(2):
            errors.append(f"{path.name}:{job_id}: `{uses}` is not a 40-hex pin with a # vX.Y.Z comment")
            continue
        name, sha = m.groups()
        pins.add((sha, line.group(2)))
        if (name, sha) not in interfaces:
            interfaces[name, sha] = load_called(name, sha, source)
        spec = interfaces[name, sha]
        if isinstance(spec, str):
            errors.append(f"{path.name}:{job_id}: {spec}")
            continue
        outputs[job_id] = set(spec["outputs"])
        errors += check_call(f"{path.name}:{job_id} -> {name}", job, spec)
    # Reads of a called job's outputs, anywhere in the file.
    reads = {(j, dotted or bracket) for j, dotted, bracket in NEEDS_OUT.findall(text)}
    for job_id, out in sorted(reads):
        if job_id in outputs and out not in outputs[job_id]:
            errors.append(f"{path.name}: needs.{job_id}.outputs.{out} is not an output of that workflow")
    return errors, len(outputs)


def main(argv):
    args = argv[1:]
    source = None
    if "--source" in args:
        i = args.index("--source")
        source = args[i + 1]
        del args[i : i + 2]
    if len(args) != 1:
        raise SystemExit(__doc__)
    errors, calls, interfaces, pins = [], 0, {}, set()
    for path in sorted(Path(args[0]).glob("*.yml")):
        e, n = check_file(path, source, interfaces, pins)
        errors += e
        calls += n
    # One pin everywhere, and its version comment names the pinned commit.
    if len(pins) > 1:
        errors.append(f"the calls pin {len(pins)} different commits or versions: {sorted(pins)}")
    for sha, tag in sorted(pins):
        try:
            commit = tag_commit(tag, source)
        except OSError as e:
            errors.append(f"cannot resolve the tag {tag}: {e}")
            continue
        if commit != sha:
            errors.append(f"the pin {sha} is not the commit of the tag {tag}")
    if not calls:
        errors.append("no ci-workflows call found")
    for e in errors:
        print(f"::error::{e}", file=sys.stderr)
    print(f"checked {calls} ci-workflows calls against {len(interfaces)} pinned workflows")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
