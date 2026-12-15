"""Repository-wide consistency and metadata invariant tests."""

from __future__ import annotations

import hashlib
import json
import re
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA_DIR = REPO_ROOT / "Formula"
PINS_PATH = REPO_ROOT / ".github" / "upstream-pins.json"
SPECS_PATH = REPO_ROOT / ".github" / "validation-specs.json"
PORTS_PATH = REPO_ROOT / "scripts" / "port_registry.json"
WORKFLOWS_DIR = REPO_ROOT / ".github" / "workflows"


def load_workflow(name: str) -> dict:
    return yaml.safe_load((WORKFLOWS_DIR / name).read_text(encoding="utf-8"))


class TestRepoConsistency(unittest.TestCase):
    def setUp(self) -> None:
        self.formulae = sorted(p.stem for p in FORMULA_DIR.glob("*.rb"))
        self.pins = json.loads(PINS_PATH.read_text(encoding="utf-8"))
        self.specs = json.loads(SPECS_PATH.read_text(encoding="utf-8"))
        self.ports = json.loads(PORTS_PATH.read_text(encoding="utf-8"))

    def test_every_formula_tracked_in_upstream_pins_and_validation_specs(self) -> None:
        pinned = sorted(self.pins.get("packages", {}).keys())
        specced = sorted(self.specs.get("formulas", {}).keys())
        self.assertEqual(
            pinned,
            self.formulae,
            "Formula/*.rb and .github/upstream-pins.json packages must match 1:1",
        )
        self.assertEqual(
            specced,
            self.formulae,
            "Formula/*.rb and .github/validation-specs.json formulas must match 1:1",
        )

    def test_formula_sha256_matches_files(self) -> None:
        packages = self.pins.get("packages", {})
        self.assertTrue(packages, ".github/upstream-pins.json must define packages")
        for name, package in packages.items():
            with self.subTest(formula=name):
                formula_path = FORMULA_DIR / f"{name}.rb"
                self.assertTrue(
                    formula_path.is_file(),
                    f"Formula/{name}.rb is pinned in upstream-pins.json but missing",
                )
                actual = hashlib.sha256(formula_path.read_bytes()).hexdigest()
                self.assertEqual(
                    package["formula_sha256"],
                    actual,
                    f".github/upstream-pins.json formula_sha256 for {name} must equal "
                    f"sha256(Formula/{name}.rb); refresh formula_sha256 after editing the formula",
                )

    def test_service_ports_are_unique_and_registered(self) -> None:
        services = self.ports.get("services", {})
        seen_ports: dict[int, str] = {}
        for name, cfg in services.items():
            port = int(cfg["port"])
            self.assertNotIn(
                port,
                seen_ports,
                f"Port {port} duplicated between {seen_ports.get(port)} and {name}",
            )
            seen_ports[port] = name

        for name in self.formulae:
            source = (FORMULA_DIR / f"{name}.rb").read_text(encoding="utf-8")
            if re.search(r"^\s*service\s+do\b", source, re.MULTILINE):
                self.assertIn(
                    name,
                    services,
                    f"Formula/{name}.rb defines a service block but is missing from scripts/port_registry.json",
                )

    def test_standalone_packages_are_publishable_choices(self) -> None:
        # Every package registered in pkg/packages.json must be selectable
        # from the standalone workflow's workflow_dispatch choices, or it can
        # never be published via dispatch. Packages absent from
        # packages.json (e.g. kanidm, by design) are not demanded here, and
        # choices may list upcoming packages ahead of their registry entry.
        packages = json.loads(
            (REPO_ROOT / "pkg" / "packages.json").read_text(encoding="utf-8")
        )["packages"]
        workflow = load_workflow("build-standalone.yml")
        # PyYAML (YAML 1.1) parses the `on:` key as boolean True.
        triggers = workflow.get(True) or workflow.get("on")
        options = triggers["workflow_dispatch"]["inputs"]["package"]["options"]
        self.assertIsInstance(options, list)
        missing = sorted(set(packages) - set(options))
        self.assertEqual(
            missing,
            [],
            "pkg/packages.json packages missing from workflow_dispatch package "
            "options in .github/workflows/build-standalone.yml; add each "
            "registered package there so it can be published",
        )

    def test_toolchain_versions_match_dockerfiles_and_runtime_formulae(self) -> None:
        rocm_pin = self.pins["rocm"]["pinned_version"]
        rocm_sha = self.pins["rocm"]["pinned_sha256"]

        rocm_df = (REPO_ROOT / "docker" / "brew-rocm" / "Dockerfile").read_text(
            encoding="utf-8"
        )
        rocm_rb = (FORMULA_DIR / "rocm-runtime.rb").read_text(encoding="utf-8")

        self.assertIn(f"ARG ROCM_VERSION={rocm_pin}", rocm_df)
        self.assertIn(f"ARG ROCM_SHA256={rocm_sha}", rocm_df)
        self.assertIn(rocm_pin, rocm_rb)
        self.assertIn(rocm_sha, rocm_rb)

    def test_workflows_do_not_hardcode_toolchain_image_tags(self) -> None:
        for wf in (REPO_ROOT / ".github" / "workflows").glob("*.yml"):
            text = wf.read_text(encoding="utf-8")
            self.assertNotRegex(
                text,
                r"ghcr\.io/heretek-ai/brew-(?:rocm|cuda):[0-9]",
                f"{wf.name} should resolve toolchain tags from .github/upstream-pins.json",
            )

    def test_rocm_image_keeps_sdk_under_homebrew_prefix(self) -> None:
        dockerfile = (REPO_ROOT / "docker" / "brew-rocm" / "Dockerfile").read_text(
            encoding="utf-8"
        )
        self.assertIn("/home/linuxbrew/.linuxbrew/rocm-sdk", dockerfile)
        self.assertIn("ln -s /home/linuxbrew/.linuxbrew/rocm-sdk /opt/rocm", dockerfile)

    def test_builders_do_not_copy_the_action_onto_itself(self) -> None:
        for name in ("build-hosted.yml", "build-rocm.yml"):
            text = (WORKFLOWS_DIR / name).read_text(encoding="utf-8")
            self.assertIn(
                'src_real="$(cd "${src}" && pwd -P)"',
                text,
                f"{name} must guard against staging the action onto itself on macOS",
            )
            self.assertIn(
                'dst_real="$(cd "${dst}" 2>/dev/null && pwd -P || true)"',
                text,
            )

    def test_bottle_builders_trigger_on_registry_changes(self) -> None:
        # Thread 1: registry-only bot PRs (pkg/packages.json) must be able
        # to satisfy the auto-merge REQUIRED_WORKFLOWS gate. Both builders
        # require their pull_request run to complete+success for the head
        # SHA, so `pkg/packages.json` must trigger them on pull_request.
        for name in ("build-hosted.yml", "build-rocm.yml"):
            text = (WORKFLOWS_DIR / name).read_text(encoding="utf-8")
            with self.subTest(workflow=name):
                self.assertIn('"pkg/packages.json"', text)
                pr_section = text.split("pull_request:", 1)[1].split("\n  #", 1)[0]
                self.assertIn('"pkg/packages.json"', pr_section)

    def test_rocm_builds_use_the_prefix_sdk_path(self) -> None:
        workflow = load_workflow("build-rocm.yml")
        jobs = workflow["jobs"]
        for name in ("bottles-rocm-runtime", "bottles-rocm"):
            with self.subTest(job=name):
                job = jobs[name]
                env = job.get("env", {})
                self.assertEqual(
                    env.get("ROCM_PATH"),
                    "/home/linuxbrew/.linuxbrew/rocm-sdk",
                    f"{name} must use the prefix-root SDK path that superenv keeps",
                )
                self.assertEqual(
                    env.get("HOMEBREW_ROCM_PATH"),
                    "/home/linuxbrew/.linuxbrew/rocm-sdk",
                )
                action_steps = [
                    step
                    for step in job.get("steps", [])
                    if ".github/actions/brew-bottle-build" in step.get("uses", "")
                ]
                self.assertEqual(
                    len(action_steps), 1, f"{name} must call the builder once"
                )
                self.assertEqual(
                    action_steps[0].get("with", {}).get("cleanup-before"),
                    "false",
                    f"{name} must skip prefix pruning so the SDK survives",
                )

    def test_rocm_builds_skip_prefix_pruning(self) -> None:
        action = yaml.safe_load(
            (
                REPO_ROOT / ".github" / "actions" / "brew-bottle-build" / "action.yml"
            ).read_text(encoding="utf-8")
        )
        self.assertIn("cleanup-before", action["inputs"])
        self.assertEqual(action["inputs"]["cleanup-before"].get("default"), "true")

    def test_publish_workflow_serializes_pr_pull_runs(self) -> None:
        workflow = load_workflow("publish.yml")
        concurrency = workflow.get("concurrency")
        self.assertIsInstance(
            concurrency,
            dict,
            "publish.yml must define a workflow-level concurrency mapping",
        )
        self.assertEqual(concurrency["group"], "brew-pr-pull")
        self.assertIs(concurrency["cancel-in-progress"], False)

    def test_publish_workflow_skips_closed_pull_requests(self) -> None:
        workflow = load_workflow("publish.yml")
        jobs = workflow["jobs"]
        self.assertIn("preflight", jobs)
        self.assertEqual(
            jobs["preflight"]["outputs"]["open"], "${{ steps.state.outputs.open }}"
        )
        self.assertEqual(jobs["pr-pull"]["needs"], "preflight")
        self.assertEqual(
            jobs["pr-pull"]["if"], "needs.preflight.outputs.open == 'true'"
        )

    def test_auto_publish_leaves_casks_for_manual_merge(self) -> None:
        text = (WORKFLOWS_DIR / "auto-publish.yml").read_text(encoding="utf-8")
        self.assertIn(
            "only changes casks",
            text,
            "cask bumps have no bottle artifacts; auto-publish must not dispatch pr-pull",
        )

    def test_publish_uses_scoped_token_for_github_api(self) -> None:
        text = (WORKFLOWS_DIR / "publish.yml").read_text(encoding="utf-8")
        self.assertIn(
            "HOMEBREW_GITHUB_API_TOKEN: ${{ secrets.GITHUB_TOKEN }}",
            text,
            "brew pr-pull needs actions/checks read; the API token must be GITHUB_TOKEN",
        )
        self.assertIn(
            "token: ${{ steps.app-token.outputs.token || secrets.GITHUB_TOKEN }}",
            text,
            "the App token should still authenticate the setup/git push",
        )

    def test_app_token_workflows_use_client_id_not_deprecated_app_id(self) -> None:
        app_token_workflows = ("autobump.yml", "publish.yml", "publish-bottles.yml")
        for wf in WORKFLOWS_DIR.glob("*.yml"):
            text = wf.read_text(encoding="utf-8")
            self.assertNotIn(
                "app-id:",
                text,
                f"{wf.name} must not pass the deprecated app-id input; "
                "actions/create-github-app-token expects client-id",
            )
            self.assertNotIn(
                "vars.APP_ID",
                text,
                f"{wf.name} must read the App client ID from vars.APP_CLIENT_ID",
            )
        for name in app_token_workflows:
            text = (WORKFLOWS_DIR / name).read_text(encoding="utf-8")
            self.assertIn(
                "actions/create-github-app-token@",
                text,
                f"{name} is expected to mint a GitHub App token",
            )
            self.assertIn(
                "client-id: ${{ vars.APP_CLIENT_ID }}",
                text,
                f"{name} must pass vars.APP_CLIENT_ID to the token action",
            )
            self.assertIn(
                "APP_CONFIGURED: ${{ vars.APP_CLIENT_ID != '' }}",
                text,
                f"{name} must gate the App token on vars.APP_CLIENT_ID",
            )

    def test_pins_define_positive_build_timeouts(self) -> None:
        packages = json.loads(PINS_PATH.read_text(encoding="utf-8"))["packages"]
        for name, package in packages.items():
            self.assertIsInstance(
                package.get("timeout_minutes"),
                int,
                f"{name} must define an integer timeout_minutes in upstream-pins.json",
            )
            self.assertGreater(
                package["timeout_minutes"],
                0,
                f"{name} must have a positive timeout_minutes",
            )

    def test_build_workflows_use_pinned_timeouts(self) -> None:
        for name in ("build-hosted.yml", "build-rocm.yml"):
            workflow_text = (WORKFLOWS_DIR / name).read_text(encoding="utf-8")
            self.assertIn(
                "matrix.item.timeout_minutes",
                workflow_text,
                f"{name} must use matrix.item.timeout_minutes for job timeouts",
            )


if __name__ == "__main__":
    unittest.main()
