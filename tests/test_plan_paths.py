#!/usr/bin/env python3
"""Characterisation tests for plan_paths.py: its verdict on rendered ci.yml files.

The fixtures are the ci.yml files `copier copy` renders from tests/answers/everything.yml,
python.yml and go.yml. Mutated copies check that a wrong filter is reported, in every branch.

Run: python3 tests/test_plan_paths.py
"""

import contextlib
import importlib.util
import io
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("plan_paths", HERE / "plan_paths.py")
assert spec is not None and spec.loader is not None
plan_paths = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plan_paths)


def fixture(name: str) -> str:
    return (HERE / "fixtures" / f"plan_paths_{name}.ci.yml").read_text(encoding="utf-8")


def run(text: str | None):
    """(exit code, stdout, stderr) of plan_paths.main() over `text`; None runs with the default path missing."""
    out, err = io.StringIO(), io.StringIO()
    with tempfile.TemporaryDirectory() as temporary:
        path = Path(temporary) / "ci.yml"
        path.write_text(text or "", encoding="utf-8")
        argv = ["plan_paths.py", str(path)]
        with unittest.mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = plan_paths.main()
    return code, out.getvalue(), err.getvalue()


def without(text: str, *lines: str) -> str:
    kept = [line for line in text.splitlines() if line.strip() not in lines]
    return "\n".join(kept) + "\n"


import unittest.mock  # noqa: E402  (after `unittest`, used by run)


class PlanPathsTest(unittest.TestCase):
    maxDiff = None

    def test_every_rendered_planner_passes(self):
        for name in ("everything", "python", "go"):
            self.assertEqual(run(fixture(name)), (0, "", ""), name)

    def test_a_workflow_without_path_filters_has_nothing_to_check(self):
        self.assertEqual(run("name: ci\njobs: {}\n"), (0, "no path filters: nothing to check\n", ""))

    def test_a_planner_without_the_some_with_excludes_quantifier_is_an_error(self):
        text = without(fixture("everything"), "predicate-quantifier: some-with-excludes")
        self.assertEqual(run(text), (1, "", "::error::the planner does not use predicate-quantifier: some-with-excludes\n"))

    def test_removing_a_filter_line_reports_exactly_the_files_it_misroutes(self):
        for removed, expected in EXPECTED_BAD.items():
            code, out, err = run(without(fixture("everything"), *removed))
            self.assertEqual(((code, err), out), (expected, ""), removed)

    def test_removing_a_python_lock_filter_from_a_python_only_render(self):
        code, _, err = run(without(fixture("python"), "- 'uv.lock'"))
        self.assertEqual((code, err), EXPECTED_PYTHON_ONLY)




EXPECTED_BAD = {
    ("- '**/*.go'",): (1, "::error::docs/example_test.go: selects ['docs'], want ['docs', 'test-go']\n::error::infra/lambda/main_test.go: selects ['test-terraform'], want ['test-go', 'test-terraform']\n"),
    ("- 'go.sum'", "- 'go.mod'"): (0, ''),
    ("- '**/*.rs'", "- 'Cargo.lock'"): (0, ''),
    ("- 'package.json'",): (0, ''),
    ("- '!**/*.py'",): (1, "::error::src/demo/__init__.py: selects ['test-go', 'test-python', 'test-rust', 'test-shell', 'test-terraform', 'test-ts'], want ['test-python']\n"),
    ("- 'infra/**'", "- '**/*.tf'"): (1, "::error::infra/lambda/main_test.go: selects ['test-go'], want ['test-go', 'test-terraform']\n"),
    ("- 'docs/**'",): (1, "::error::docs/guide.md: selects [], want ['docs']\n::error::docs/example_test.go: selects ['test-go'], want ['docs', 'test-go']\n::error::docs/tools/check.py: selects ['test-python'], want ['docs', 'test-python']\n"),
    ('- .taskrc.yml',): (1, "::error::.taskrc.yml: selects ['test-go', 'test-python', 'test-rust', 'test-shell', 'test-terraform', 'test-ts'], want ['docs', 'test-go', 'test-python', 'test-rust', 'test-shell', 'test-terraform', 'test-ts']\n"),
}
EXPECTED_PYTHON_ONLY = (0, '')

if __name__ == "__main__":
    unittest.main()
