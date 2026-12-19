#!/usr/bin/env python3
"""Tests for the standalone publish planner and daily upstream scheduling."""

from __future__ import annotations

import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parents[1]
PLANNER_PATH = REPO_ROOT / "scripts" / "plan_standalone_builds.py"
WORKFLOWS = REPO_ROOT / ".github" / "workflows"


def _load_planner():
    spec = importlib.util.spec_from_file_location("plan_standalone_builds", PLANNER_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PlanStandaloneBuildsTests(unittest.TestCase):
    def setUp(self):
        self.planner = _load_planner()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.formula_dir = self.root / "Formula"
        self.formula_dir.mkdir()
        self.registry = {
            "alpha": {"formula": "alpha", "version": "1.0.0"},
            "beta": {"formula": "beta", "version": "2.0.0"},
            "gamma": {"formula": "gamma", "version": "3.0.0"},
            "delta": {"formula": "delta", "version": "4.0.0"},
        }
        for pkg, meta in self.registry.items():
            (self.formula_dir / f"{meta['formula']}.rb").write_text(
                f'class {pkg.title()} < Formula\n'
                f'  url "https://github.com/acme/{pkg}/archive/refs/tags/v{meta["version"]}.tar.gz"\n'
                "end\n",
                encoding="utf-8",
            )

    def test_resolve_version_prefers_explicit_then_url_then_registry(self):
        explicit = self.formula_dir / "explicit.rb"
        explicit.write_text(
            'class Explicit < Formula\n'
            '  url "https://github.com/acme/x/releases/download/v9.9.9/x.tar.gz"\n'
            '  version "1.2.3"\n'
            "end\n",
            encoding="utf-8",
        )
        self.assertEqual(
            self.planner.resolve_version(
                "pkg",
                {"pkg": {"formula": "explicit", "version": "0.0.1"}},
                self.formula_dir,
            ),
            "1.2.3",
        )
        self.assertEqual(
            self.planner.resolve_version(
                "alpha", self.registry, self.formula_dir
            ),
            "1.0.0",
        )
        self.assertEqual(
            self.planner.resolve_version(
                "missing", {"missing": {"version": "7.7.7"}}, self.formula_dir
            ),
            "7.7.7",
        )

    def test_changed_paths_select_only_affected_packages(self):
        old_registry = {
            **self.registry,
            "beta": {"formula": "beta", "version": "1.9.0"},
        }
        registry = {
            **self.registry,
            "epsilon": {"formula": "epsilon", "version": "5.0.0"},
        }
        (self.formula_dir / "epsilon.rb").write_text(
            'class Epsilon < Formula\n'
            '  url "https://github.com/acme/epsilon/archive/refs/tags/v5.0.0.tar.gz"\n'
            "end\n",
            encoding="utf-8",
        )
        selected = self.planner.packages_from_changed_paths(
            ["Formula/alpha.rb", "pkg/packages.json", "README.md"],
            registry,
            old_registry,
            self.formula_dir,
        )
        self.assertIn("alpha", selected)
        self.assertIn("beta", selected)
        self.assertIn("epsilon", selected)
        self.assertNotIn("gamma", selected)
        self.assertNotIn("delta", selected)

    def test_build_trigger_changed_detects_workflow_action_and_planner(self):
        self.assertTrue(
            self.planner.build_trigger_changed(
                [".github/workflows/build-standalone.yml"]
            )
        )
        self.assertTrue(
            self.planner.build_trigger_changed(
                [".github/actions/standalone-publish-shape/action.yml"]
            )
        )
        self.assertTrue(
            self.planner.build_trigger_changed(["scripts/plan_standalone_builds.py"])
        )
        self.assertFalse(
            self.planner.build_trigger_changed(["Formula/alpha.rb"])
        )

    def test_missing_and_outdated_selection(self):
        tags = {
            "alpha-latest",
            "alpha-1.0.0",
            "beta-2.0.0",
            "gamma-latest",
            "gamma-2.9.0",
        }
        self.assertEqual(
            self.planner.missing_latest_packages(self.registry, tags),
            ["beta", "delta"],
        )
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, tags, self.formula_dir
            ),
            ["beta", "delta", "gamma"],
        )
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, tags, self.formula_dir, max_packages=2
            ),
            ["beta", "delta"],
        )

    def test_plan_event_schedule_reconciles_missing_or_outdated_capped(self):
        tags = {"alpha-latest", "alpha-1.0.0"}
        items = self.planner.plan_event(
            "schedule",
            self.registry,
            formula_dir=self.formula_dir,
            max_packages=2,
            release_tags=tags,
        )
        self.assertEqual(
            [(i["package"], i["version"], i["tag"]) for i in items],
            [
                ("beta", "2.0.0", "beta-2.0.0"),
                ("delta", "4.0.0", "delta-4.0.0"),
            ],
        )

    def test_plan_event_push_rebuilds_only_changed_then_self_heals_on_workflow(self):
        items = self.planner.plan_event(
            "push",
            self.registry,
            formula_dir=self.formula_dir,
            changed_paths=["Formula/alpha.rb"],
            old_registry=self.registry,
            release_tags=set(),
        )
        self.assertEqual([i["package"] for i in items], ["alpha"])

        items = self.planner.plan_event(
            "push",
            self.registry,
            formula_dir=self.formula_dir,
            changed_paths=["Formula/alpha.rb", ".github/workflows/build-standalone.yml"],
            old_registry=self.registry,
            release_tags={
                "alpha-latest",
                "alpha-1.0.0",
                "beta-latest",
                "beta-2.0.0",
            },
            max_packages=2,
        )
        self.assertEqual(
            [i["package"] for i in items],
            ["alpha", "delta", "gamma"],
        )

    def test_plan_event_dispatch_missing_and_override_validation(self):
        tags = {"alpha-latest"}
        items = self.planner.plan_event(
            "workflow_dispatch",
            self.registry,
            formula_dir=self.formula_dir,
            packages_input="missing",
            max_packages=1,
            release_tags=tags,
        )
        self.assertEqual([i["package"] for i in items], ["beta"])

        items = self.planner.plan_event(
            "workflow_dispatch",
            self.registry,
            formula_dir=self.formula_dir,
            packages_input="alpha",
            version_input="9.9.9",
        )
        self.assertEqual(
            items,
            [{"package": "alpha", "version": "9.9.9", "tag": "alpha-9.9.9"}],
        )
        with self.assertRaisesRegex(ValueError, "not registered"):
            self.planner.plan_event(
                "workflow_dispatch",
                self.registry,
                packages_input="nope",
            )
        with self.assertRaisesRegex(ValueError, "single package"):
            self.planner.plan_event(
                "workflow_dispatch",
                self.registry,
                packages_input="alpha,beta",
                version_input="9.9.9",
            )

    def test_main_writes_github_output(self):
        registry_path = self.root / "packages.json"
        registry_path.write_text(json.dumps({"packages": self.registry}))
        output_path = self.root / "github-output.txt"
        env = {
            "GITHUB_OUTPUT": str(output_path),
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "INPUT_PACKAGES": "alpha",
            "INPUT_VERSION": "",
            "MAX_PACKAGES": "10",
            "GITHUB_REPOSITORY": "Heretek-AI/homebrew-tap",
        }
        with patch.dict(os.environ, env, clear=False), redirect_stdout(io.StringIO()):
            code = self.planner.main(
                [
                    "--registry",
                    str(registry_path),
                    "--formula-dir",
                    str(self.formula_dir),
                ]
            )
        self.assertEqual(code, 0)
        output = output_path.read_text(encoding="utf-8")
        self.assertIn('"package": "alpha"', output)
        self.assertIn("has_packages=true", output)


class DailyUpstreamSchedulingTests(unittest.TestCase):
    def test_autobump_runs_once_daily_with_unlimited_scheduled_updates(self):
        text = (WORKFLOWS / "autobump.yml").read_text(encoding="utf-8")
        self.assertIn('cron: "17 6 * * *"', text)
        self.assertNotIn("*/6", text)
        self.assertNotIn("*/12", text)
        self.assertEqual(text.count("github.event.schedule == '17 6 * * *'"), 3)
        self.assertIn("MAX_PRS: ${{ inputs.max_prs || '0' }}", text)
        self.assertIn("0 = unlimited", text)

    def test_bottle_workflows_build_only_on_changes(self):
        for name in ("build-hosted.yml", "build-rocm.yml"):
            text = (WORKFLOWS / name).read_text(encoding="utf-8")
            self.assertNotRegex(text, r"(?m)^  schedule:")
            self.assertNotIn("0 6 * * 0", text)

    def test_auto_publish_gates_on_standalone_shadow(self):
        text = (WORKFLOWS / "auto-publish.yml").read_text(encoding="utf-8")
        trigger = text.split("types: [completed]", 1)[0]
        self.assertIn('"Build Standalone Packages"', trigger)
        self.assertIn('"Build Standalone Packages"', text.split("status_report=", 1)[1])

    def test_standalone_workflow_has_daily_reconciliation(self):
        text = (WORKFLOWS / "build-standalone.yml").read_text(encoding="utf-8")
        self.assertIn('cron: "47 6 * * *"', text)
        self.assertIn("'schedule'", text)
        self.assertIn("python3 scripts/plan_standalone_builds.py", text)
        self.assertIn("BEFORE_SHA: ${{ github.event.before }}", text)
        self.assertIn("GITHUB_EVENT_NAME: ${{ github.event_name }}", text)


if __name__ == "__main__":
    unittest.main()
