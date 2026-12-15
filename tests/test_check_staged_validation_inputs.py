"""Tests for scripts/check_staged_validation_inputs.sh.

Regression: the lefthook port/pin guards validate working-tree bytes, so a
companion file (port registry / pin ledger) that is synchronized on disk
but absent from the index (unstaged) must not let a staged change pass.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
GUARD = REPO_ROOT / "scripts" / "check_staged_validation_inputs.sh"
PORT_INPUTS = [
    "Formula/*.rb",
    "scripts/port_registry.json",
    ".github/upstream-pins.json",
    ".github/validation-specs.json",
]
PIN_INPUTS = ["Formula/*.rb", ".github/upstream-pins.json"]


def _git(cwd: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-c", "commit.gpgsign=false", *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=True,
    )


@unittest.skipUnless(shutil.which("git"), "git not installed")
@unittest.skipUnless(shutil.which("bash"), "bash not installed")
class TestCheckStagedValidationInputs(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.repo = Path(self._temp.name)
        (self.repo / "Formula").mkdir()
        (self.repo / "scripts").mkdir()
        (self.repo / ".github").mkdir()
        (self.repo / "Formula" / "foo.rb").write_text(
            'class Foo < Formula\n  desc "v1"\nend\n', encoding="utf-8"
        )
        (self.repo / "scripts" / "port_registry.json").write_text(
            json.dumps({"services": {}}) + "\n", encoding="utf-8"
        )
        (self.repo / ".github" / "upstream-pins.json").write_text(
            json.dumps({"packages": {"foo": {"formula_sha256": "0" * 64}}}) + "\n",
            encoding="utf-8",
        )
        (self.repo / ".github" / "validation-specs.json").write_text(
            json.dumps({"formulas": {"foo": {}}}) + "\n", encoding="utf-8"
        )
        _git(self.repo, "init", "-q")
        _git(self.repo, "config", "user.email", "test@example.invalid")
        _git(self.repo, "config", "user.name", "Test")
        _git(self.repo, "add", "-A")
        _git(self.repo, "commit", "-qm", "base")

    def run_guard(self, inputs: list[str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(GUARD), *inputs],
            cwd=self.repo,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_clean_committed_inputs_pass(self) -> None:
        for inputs in (PORT_INPUTS, PIN_INPUTS):
            with self.subTest(inputs=inputs):
                result = self.run_guard(inputs)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_unstaged_port_registry_rejected(self) -> None:
        # Staged formula edit + registry synchronized on disk only.
        formula = self.repo / "Formula" / "foo.rb"
        formula.write_text(formula.read_text(encoding="utf-8").replace("v1", "v2"))
        _git(self.repo, "add", "Formula/foo.rb")
        (self.repo / "scripts" / "port_registry.json").write_text(
            json.dumps({"services": {"foo": {"port": 19001}}}) + "\n",
            encoding="utf-8",
        )
        result = self.run_guard(PORT_INPUTS)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("scripts/port_registry.json", result.stdout + result.stderr)
        # Staging the synchronized registry makes the same inputs pass.
        _git(self.repo, "add", "scripts/port_registry.json")
        result = self.run_guard(PORT_INPUTS)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_unstaged_pin_ledger_rejected(self) -> None:
        formula = self.repo / "Formula" / "foo.rb"
        formula.write_text(formula.read_text(encoding="utf-8").replace("v1", "v2"))
        _git(self.repo, "add", "Formula/foo.rb")
        (self.repo / ".github" / "upstream-pins.json").write_text(
            json.dumps({"packages": {"foo": {"formula_sha256": "1" * 64}}}) + "\n",
            encoding="utf-8",
        )
        result = self.run_guard(PIN_INPUTS)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(".github/upstream-pins.json", result.stdout + result.stderr)
        _git(self.repo, "add", ".github/upstream-pins.json")
        result = self.run_guard(PIN_INPUTS)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_unstaged_formula_edit_rejected(self) -> None:
        formula = self.repo / "Formula" / "foo.rb"
        formula.write_text(formula.read_text(encoding="utf-8").replace("v1", "v2"))
        _git(self.repo, "add", "Formula/foo.rb")
        formula.write_text(formula.read_text(encoding="utf-8").replace("v2", "v3"))
        result = self.run_guard(PIN_INPUTS)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Formula/foo.rb", result.stdout + result.stderr)

    def test_untracked_formula_absent_from_index_rejected(self) -> None:
        (self.repo / "Formula" / "bar.rb").write_text(
            "class Bar < Formula\nend\n", encoding="utf-8"
        )
        result = self.run_guard(PIN_INPUTS)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Formula/bar.rb", result.stdout + result.stderr)
        _git(self.repo, "add", "Formula/bar.rb")
        result = self.run_guard(PIN_INPUTS)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_ignored_non_ruby_ignored_but_ignored_ruby_rejected(self) -> None:
        (self.repo / ".gitignore").write_text(
            ".DS_Store\nFormula/ignored.rb\n", encoding="utf-8"
        )
        _git(self.repo, "add", ".gitignore")
        _git(self.repo, "commit", "-qm", "ignore finder junk and a formula")
        # Neither validator reads Formula/.DS_Store (both glob *.rb), so an
        # ignored non-Ruby file must not reject an otherwise valid commit.
        (self.repo / "Formula" / ".DS_Store").write_bytes(b"junk")
        _git(self.repo, "check-ignore", "Formula/.DS_Store")
        for inputs in (PORT_INPUTS, PIN_INPUTS):
            with self.subTest(inputs=inputs):
                result = self.run_guard(inputs)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # An ignored .rb file would still be read by the validators, so it
        # must still reject until staged (no --exclude-standard shortcut).
        (self.repo / "Formula" / "ignored.rb").write_text(
            "class Ignored < Formula\nend\n", encoding="utf-8"
        )
        _git(self.repo, "check-ignore", "Formula/ignored.rb")
        for inputs in (PORT_INPUTS, PIN_INPUTS):
            with self.subTest(inputs=inputs):
                result = self.run_guard(inputs)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("Formula/ignored.rb", result.stdout + result.stderr)
        _git(self.repo, "add", "-f", "Formula/ignored.rb")
        for inputs in (PORT_INPUTS, PIN_INPUTS):
            with self.subTest(inputs=inputs):
                result = self.run_guard(inputs)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_no_inputs_is_usage_error(self) -> None:
        result = self.run_guard([])
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)

    def test_lefthook_jobs_invoke_guard_with_companions(self) -> None:
        text = (REPO_ROOT / "lefthook.yml").read_text(encoding="utf-8")
        jobs = {}
        for chunk in text.split("\n    - name: ")[1:]:
            name = chunk.splitlines()[0].strip()
            jobs[name] = chunk
        self.assertIn("port-uniqueness", jobs)
        self.assertIn(
            "check_staged_validation_inputs.sh 'Formula/*.rb' "
            "scripts/port_registry.json",
            jobs["port-uniqueness"],
        )
        self.assertIn("pin-sync-check", jobs)
        self.assertIn(
            "check_staged_validation_inputs.sh 'Formula/*.rb' "
            ".github/upstream-pins.json",
            jobs["pin-sync-check"],
        )
        # A ledger-only staging must also trigger the pin guard.
        self.assertIn(".github/upstream-pins.json", jobs["pin-sync-check"])
        # Lefthook runs a job's lines without set -e, so a failing guard
        # must abort the job explicitly or the later validator passes it.
        for job in ("port-uniqueness", "pin-sync-check"):
            self.assertIn("|| exit 1", jobs[job], job)


if __name__ == "__main__":
    unittest.main()
