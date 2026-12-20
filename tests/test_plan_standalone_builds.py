#!/usr/bin/env python3
"""Tests for the standalone publish planner and daily upstream scheduling."""

from __future__ import annotations

import base64
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError, URLError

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

    def _complete_release(self, pkg: str, version: str) -> dict:
        asset = f"{pkg}-{version}-linux-x86_64.tar.zst"
        assets = frozenset({asset, "manifest.json", "SHA256SUMS"})
        return {f"{pkg}-{version}": assets}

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

    def test_resolve_version_rejects_traversal_formula_name(self):
        (self.root / "evil.rb").write_text(
            'class Evil < Formula\n  version "9.9.9"\nend\n',
            encoding="utf-8",
        )
        registry = {"pkg": {"formula": "../evil", "version": "1.0.0"}}
        self.assertEqual(
            self.planner.resolve_version("pkg", registry, self.formula_dir),
            "1.0.0",
        )

    def test_resolve_version_handles_revision_and_backward_compat(self):
        rev_url = self.formula_dir / "hickory-dns.rb"
        rev_url.write_text(
            'class HickoryDns < Formula\n'
            '  url "https://github.com/hickory-dns/hickory-dns/archive/refs/tags/v0.26.4.tar.gz"\n'
            '  revision 1\n'
            "end\n",
            encoding="utf-8",
        )
        rev_explicit = self.formula_dir / "mcaptcha.rb"
        rev_explicit.write_text(
            'class Mcaptcha < Formula\n'
            '  url "https://github.com/mCaptcha/mCaptcha/archive/abc.tar.gz"\n'
            '  version "0.1.0.20251007083441-gitb215a41"\n'
            '  revision 1\n'
            "end\n",
            encoding="utf-8",
        )
        rocm = self.formula_dir / "rocm-runtime.rb"
        rocm.write_text(
            'class RocmRuntime < Formula\n'
            '  url "https://nightly.repo.amd.com/rocm/core/tarball/therock-10.3.0a20261126.tar.gz"\n'
            '  revision 1\n'
            "end\n",
            encoding="utf-8",
        )
        kyojin = self.formula_dir / "kyojin.rb"
        kyojin.write_text(
            'class Kyojin < Formula\n'
            '  url "https://github.com/Yamz-Labs/kyojin/archive/abc.tar.gz"\n'
            '  version "1.8.7.20261123155549-git116a883"\n'
            '  revision 1\n'
            "end\n",
            encoding="utf-8",
        )
        registry = {
            "hickory-dns": {"formula": "hickory-dns", "version": "0.26.4_1"},
            "mcaptcha": {
                "formula": "mcaptcha",
                "version": "0.1.0.20251007083441-gitb215a41_1",
            },
            "rocm-runtime": {
                "formula": "rocm-runtime",
                "version": "10.3.0a20261126",
            },
            "kyojin": {
                "formula": "kyojin",
                "version": "1.8.7.20261123155549-git116a883",
            },
        }
        self.assertEqual(
            self.planner.resolve_version("hickory-dns", registry, self.formula_dir),
            "0.26.4_1",
        )
        self.assertEqual(
            self.planner.resolve_version("mcaptcha", registry, self.formula_dir),
            "0.1.0.20251007083441-gitb215a41_1",
        )
        # Backward compatibility: rocm-runtime and kyojin omit _1 in packages.json.
        self.assertEqual(
            self.planner.resolve_version("rocm-runtime", registry, self.formula_dir),
            "10.3.0a20261126",
        )
        self.assertEqual(
            self.planner.resolve_version("kyojin", registry, self.formula_dir),
            "1.8.7.20261123155549-git116a883",
        )

    def test_main_resolve_version_prints_revisioned_version(self):
        pkg_dir = self.root / "pkg"
        pkg_dir.mkdir()
        (self.formula_dir / "hickory-dns.rb").write_text(
            'class HickoryDns < Formula\n'
            '  url "https://github.com/hickory-dns/hickory-dns/archive/refs/tags/v0.26.4.tar.gz"\n'
            '  revision 1\n'
            "end\n",
            encoding="utf-8",
        )
        (pkg_dir / "packages.json").write_text(
            json.dumps(
                {
                    "packages": {
                        "hickory-dns": {
                            "formula": "hickory-dns",
                            "version": "0.26.4_1",
                        }
                    }
                }
            ),
            encoding="utf-8",
        )
        old_cwd = os.getcwd()
        os.chdir(self.root)
        stdout = io.StringIO()
        try:
            with redirect_stdout(stdout):
                code = self.planner.main(["--resolve-version", "hickory-dns"])
        finally:
            os.chdir(old_cwd)
        self.assertEqual(code, 0)
        self.assertEqual(stdout.getvalue().strip(), "0.26.4_1")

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

    def test_missing_and_incomplete_current_release_selection(self):
        releases = {
            **self._complete_release("alpha", "1.0.0"),
            **self._complete_release("beta", "2.0.0"),
            "gamma-3.0.0": frozenset(
                {"gamma-3.0.0-linux-x86_64.tar.zst", "manifest.json"}
            ),
        }
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir
            ),
            ["delta", "gamma"],
        )
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir, max_packages=1
            ),
            ["delta"],
        )

    def test_immutable_incomplete_release_is_not_rescheduled(self):
        releases = self.planner.ReleaseIndex(
            {
                **self._complete_release("alpha", "1.0.0"),
                **self._complete_release("beta", "2.0.0"),
                "gamma-3.0.0": frozenset(
                    {"gamma-3.0.0-linux-x86_64.tar.zst", "manifest.json"}
                ),
                "delta-4.0.0": frozenset(
                    {"delta-4.0.0-linux-x86_64.tar.zst", "manifest.json"}
                ),
            },
            immutable_tags={"gamma-3.0.0"},
        )
        with redirect_stderr(io.StringIO()) as stderr:
            missing = self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir
            )
        self.assertEqual(missing, ["delta"])
        self.assertIn("gamma 3.0.0", stderr.getvalue())
        self.assertIn("immutable", stderr.getvalue())

    def test_fetch_release_index_records_immutable_tags(self):
        pages = [
            [
                {
                    "tag_name": "alpha-1.0.0",
                    "immutable": True,
                    "assets": [{"name": "manifest.json"}],
                },
                {
                    "tag_name": "beta-2.0.0",
                    "immutable": False,
                    "assets": [{"name": "manifest.json"}],
                },
                {"tag_name": "gamma-3.0.0", "assets": []},
            ],
            [],
        ]
        with patch.object(self.planner, "_github_get_json", side_effect=pages):
            index = self.planner.fetch_release_index("Heretek-AI/homebrew-tap")
        self.assertEqual(index.immutable_tags, frozenset({"alpha-1.0.0"}))
        self.assertIn("gamma-3.0.0", index)

    def test_legacy_latest_tag_does_not_satisfy_current_version_release(self):
        releases = {
            **self._complete_release("alpha", "1.0.0"),
            **self._complete_release("beta", "2.0.0"),
            "gamma-latest": frozenset({"gamma-2.9.0-linux-x86_64.tar.zst"}),
            "gamma-2.9.0": frozenset(
                {
                    "gamma-2.9.0-linux-x86_64.tar.zst",
                    "manifest.json",
                    "SHA256SUMS",
                }
            ),
            **self._complete_release("delta", "4.0.0"),
        }
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir
            ),
            ["gamma"],
        )

    def test_capped_reconciliation_rotates_through_missing_packages(self):
        releases = {}
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir, max_packages=2, rotation=0
            ),
            ["alpha", "beta"],
        )
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir, max_packages=2, rotation=1
            ),
            ["beta", "delta"],
        )
        self.assertEqual(
            self.planner.missing_or_outdated_packages(
                self.registry, releases, self.formula_dir, max_packages=2, rotation=2
            ),
            ["delta", "gamma"],
        )

    def test_plan_event_schedule_reconciles_missing_or_outdated_capped(self):
        releases = self._complete_release("alpha", "1.0.0")
        items = self.planner.plan_event(
            "schedule",
            self.registry,
            formula_dir=self.formula_dir,
            max_packages=2,
            release_index=releases,
            rotation_seed=1,
        )
        self.assertEqual(
            [(i["package"], i["version"], i["tag"]) for i in items],
            [
                ("delta", "4.0.0", "delta-4.0.0"),
                ("gamma", "3.0.0", "gamma-3.0.0"),
            ],
        )
        items = self.planner.plan_event(
            "schedule",
            self.registry,
            formula_dir=self.formula_dir,
            max_packages=2,
            release_index=releases,
            rotation_seed=0,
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
            release_index={},
        )
        self.assertEqual([i["package"] for i in items], ["alpha"])

        releases = {
            **self._complete_release("alpha", "1.0.0"),
            **self._complete_release("beta", "2.0.0"),
        }
        items = self.planner.plan_event(
            "push",
            self.registry,
            formula_dir=self.formula_dir,
            changed_paths=[
                "Formula/alpha.rb",
                ".github/workflows/build-standalone.yml",
            ],
            old_registry=self.registry,
            release_index=releases,
            max_packages=2,
        )
        # alpha's changed formula keeps the already-published 1.0.0 release;
        # immutable releases cannot be overwritten, so only missing packages
        # (delta, gamma with rotation 0 and cap 2) are planned.
        self.assertEqual(
            [i["package"] for i in items],
            ["delta", "gamma"],
        )

    def test_plan_event_push_skips_changed_formula_with_complete_release(self):
        releases = {
            **self._complete_release("alpha", "1.0.0"),
            **self._complete_release("beta", "2.0.0"),
            **self._complete_release("gamma", "3.0.0"),
            **self._complete_release("delta", "4.0.0"),
        }
        items = self.planner.plan_event(
            "push",
            self.registry,
            formula_dir=self.formula_dir,
            changed_paths=["Formula/alpha.rb"],
            old_registry=self.registry,
            release_index=releases,
        )
        self.assertEqual(items, [])

    def test_plan_event_push_selects_changed_registry_version_when_release_missing(self):
        new_registry = {
            **self.registry,
            "alpha": {"formula": "alpha", "version": "1.1.0"},
        }
        (self.formula_dir / "alpha.rb").write_text(
            'class Alpha < Formula\n'
            '  url "https://github.com/acme/alpha/archive/refs/tags/v1.1.0.tar.gz"\n'
            "end\n",
            encoding="utf-8",
        )
        releases = {
            **self._complete_release("alpha", "1.0.0"),
            **self._complete_release("beta", "2.0.0"),
            **self._complete_release("gamma", "3.0.0"),
            **self._complete_release("delta", "4.0.0"),
        }
        items = self.planner.plan_event(
            "push",
            new_registry,
            formula_dir=self.formula_dir,
            changed_paths=["Formula/alpha.rb", "pkg/packages.json"],
            old_registry=self.registry,
            release_index=releases,
        )
        self.assertEqual(
            [(i["package"], i["version"]) for i in items],
            [("alpha", "1.1.0")],
        )

    def test_plan_event_dispatch_missing_and_override_validation(self):
        releases = self._complete_release("alpha", "1.0.0")
        items = self.planner.plan_event(
            "workflow_dispatch",
            self.registry,
            formula_dir=self.formula_dir,
            packages_input="missing",
            max_packages=1,
            release_index=releases,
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

    def test_fetch_release_index_rejects_invalid_repository(self):
        with self.assertRaisesRegex(ValueError, "invalid repository"):
            self.planner.fetch_release_index("bad repo")

    def test_fetch_release_index_retries_transient_errors(self):
        transient = HTTPError("https://api.github.com", 503, "Unavailable", {}, None)
        pages = [
            transient,
            URLError("temporary network failure"),
            [
                {
                    "tag_name": "alpha-1.0.0",
                    "immutable": True,
                    "assets": [{"name": "manifest.json"}],
                }
            ],
            [],
        ]
        with (
            patch.object(self.planner, "_github_get_json", side_effect=pages) as get_json,
            patch.object(self.planner.time, "sleep") as sleep,
        ):
            index = self.planner.fetch_release_index("Heretek-AI/homebrew-tap")
        self.assertEqual(index["alpha-1.0.0"], frozenset({"manifest.json"}))
        self.assertEqual(get_json.call_count, 4)
        self.assertEqual([c.args[0] for c in sleep.call_args_list], [1, 2])

    def test_fetch_release_index_does_not_retry_not_found(self):
        not_found = HTTPError("https://api.github.com", 404, "Not Found", {}, None)
        with (
            patch.object(self.planner, "_github_get_json", side_effect=not_found) as get_json,
            patch.object(self.planner.time, "sleep") as sleep,
        ):
            with self.assertRaises(HTTPError):
                self.planner.fetch_release_index("Heretek-AI/homebrew-tap")
        self.assertEqual(get_json.call_count, 1)
        sleep.assert_not_called()

    def test_fetch_release_index_parses_paginated_releases(self):
        pages = [
            [
                {
                    "tag_name": "alpha-1.0.0",
                    "assets": [{"name": "alpha-1.0.0-linux-x86_64.tar.zst"}],
                },
                {"tag_name": "", "assets": []},
            ],
            [{"tag_name": "alpha-0.9.0", "assets": []}],
            [],
        ]
        with patch.object(
            self.planner, "_github_get_json", side_effect=pages
        ) as get_json:
            index = self.planner.fetch_release_index("Heretek-AI/homebrew-tap")
        self.assertEqual(
            index,
            {
                "alpha-1.0.0": frozenset({"alpha-1.0.0-linux-x86_64.tar.zst"}),
                "alpha-0.9.0": frozenset(),
            },
        )
        self.assertEqual(get_json.call_count, 3)

    def test_fetch_release_index_reads_beyond_page_49_and_rejects_non_list(self):
        pages = [
            [{"tag_name": f"pkg-{page}", "assets": []}]
            for page in range(1, 52)
        ]
        pages.append([])
        with patch.object(
            self.planner, "_github_get_json", side_effect=pages
        ) as get_json:
            index = self.planner.fetch_release_index("Heretek-AI/homebrew-tap")
        self.assertIn("pkg-51", index)
        self.assertEqual(get_json.call_count, 52)
        with patch.object(
            self.planner, "_github_get_json", return_value={"message": "bad"}
        ):
            with self.assertRaisesRegex(ValueError, "unexpected releases"):
                self.planner.fetch_release_index("Heretek-AI/homebrew-tap")

    def test_default_rotation_seed_tracks_day_not_run_number(self):
        with patch.dict(os.environ, {"ROTATION_SEED": ""}, clear=False):
            with patch.object(
                self.planner.time, "time", return_value=86400 * 20000 + 1
            ):
                self.assertEqual(self.planner._default_rotation_seed(), 20000)
        with patch.dict(os.environ, {"ROTATION_SEED": "7"}, clear=False):
            self.assertEqual(self.planner._default_rotation_seed(), 7)

    def test_github_changed_paths_diffs_complete_trees(self):
        base_tree = {
            "tree": [
                {"path": "Formula/alpha.rb", "sha": "old-alpha", "type": "blob"},
                {"path": "Formula/beta.rb", "sha": "same-beta", "type": "blob"},
                {"path": "README.md", "sha": "same-readme", "type": "blob"},
                {"path": "removed.txt", "sha": "gone", "type": "blob"},
                {"path": "Formula", "sha": "dir-sha", "type": "tree"},
            ]
        }
        head_tree = {
            "tree": [
                {"path": "Formula/alpha.rb", "sha": "new-alpha", "type": "blob"},
                {"path": "Formula/beta.rb", "sha": "same-beta", "type": "blob"},
                {"path": "pkg/packages.json", "sha": "added-reg", "type": "blob"},
                {"path": "README.md", "sha": "same-readme", "type": "blob"},
                {"path": "Formula", "sha": "new-dir-sha", "type": "tree"},
            ]
        }
        with patch.object(
            self.planner, "_github_get_json", side_effect=[base_tree, head_tree]
        ) as get_json:
            changed = self.planner.github_changed_paths(
                "Heretek-AI/homebrew-tap", "a" * 40, "b" * 40
            )
        self.assertEqual(changed, ["Formula/alpha.rb", "pkg/packages.json"])
        self.assertEqual(get_json.call_count, 2)
        self.assertIn("/git/trees/" + "a" * 40, get_json.call_args_list[0][0][0])
        self.assertIn("/git/trees/" + "b" * 40, get_json.call_args_list[1][0][0])

        truncated = {"tree": [], "truncated": True}
        with patch.object(self.planner, "_github_get_json", return_value=truncated):
            with self.assertRaisesRegex(ValueError, "truncated"):
                self.planner.github_changed_paths(
                    "Heretek-AI/homebrew-tap", "a" * 40, "b" * 40
                )

        with patch.object(
            self.planner, "_github_get_json", side_effect=AssertionError("api ran")
        ) as get_json:
            for before in ("0" * 40, "not-a-sha"):
                with self.assertRaisesRegex(ValueError, "non-zero"):
                    self.planner.github_changed_paths(
                        "Heretek-AI/homebrew-tap", before, "b" * 40
                    )
            get_json.assert_not_called()

    def test_github_old_registry_decodes_contents_api(self):
        payload = json.dumps({"packages": self.registry}).encode("utf-8")
        data = {
            "encoding": "base64",
            "content": base64.b64encode(payload).decode("ascii"),
        }
        with patch.object(
            self.planner, "_github_get_json", return_value=data
        ) as get_json:
            old = self.planner.github_old_registry(
                "Heretek-AI/homebrew-tap", "a" * 40
            )
        self.assertEqual(old, self.registry)
        self.assertIn(
            "/contents/pkg/packages.json?ref=" + "a" * 40,
            get_json.call_args[0][0],
        )
        missing = HTTPError("https://api.github.com", 404, "Not Found", {}, None)
        with patch.object(self.planner, "_github_get_json", side_effect=missing):
            self.assertIsNone(
                self.planner.github_old_registry(
                    "Heretek-AI/homebrew-tap", "a" * 40
                )
            )
        with patch.object(
            self.planner, "_github_get_json", side_effect=AssertionError("api ran")
        ):
            with self.assertRaisesRegex(ValueError, "non-zero"):
                self.planner.github_old_registry(
                    "Heretek-AI/homebrew-tap", "0" * 40
                )

    def test_push_with_missing_historical_registry_skips_registry_diff(self):
        with patch.object(
            self.planner, "github_old_registry", return_value=None
        ), redirect_stderr(io.StringIO()) as stderr:
            items = self.planner.plan_event(
                "push",
                self.registry,
                formula_dir=self.formula_dir,
                before_sha="a" * 40,
                head_sha="b" * 40,
                changed_paths=["pkg/packages.json"],
                old_registry=None,
                release_index={},
                repository="Heretek-AI/homebrew-tap",
            )
        self.assertEqual(items, [])
        self.assertIn("skipping registry diff", stderr.getvalue())

    def test_main_writes_github_output_without_cli_path_escape(self):
        pkg_dir = self.root / "pkg"
        pkg_dir.mkdir()
        (pkg_dir / "packages.json").write_text(
            json.dumps({"packages": self.registry})
        )
        output_path = self.root / "github-output.txt"
        env = {
            "GITHUB_OUTPUT": str(output_path),
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "INPUT_PACKAGES": "alpha",
            "INPUT_VERSION": "",
            "MAX_PACKAGES": "10",
            "GITHUB_REPOSITORY": "Heretek-AI/homebrew-tap",
        }
        old_cwd = os.getcwd()
        os.chdir(self.root)
        try:
            with patch.dict(os.environ, env, clear=False), redirect_stdout(io.StringIO()):
                code = self.planner.main(
                    ["--event", "workflow_dispatch", "--packages", "alpha"]
                )
        finally:
            os.chdir(old_cwd)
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
        self.assertEqual(text.count("github.event.schedule == '17 6 * * *'"), 2)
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
        self.assertIn("HEAD_SHA: ${{ github.sha }}", text)
        self.assertIn("GITHUB_EVENT_NAME: ${{ github.event_name }}", text)


if __name__ == "__main__":
    unittest.main()
