"""Repository-wide consistency and metadata invariant tests."""

from __future__ import annotations

import hashlib
import json
import re
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA_DIR = REPO_ROOT / "Formula"
PINS_PATH = REPO_ROOT / ".github" / "upstream-pins.json"
SPECS_PATH = REPO_ROOT / ".github" / "validation-specs.json"
PORTS_PATH = REPO_ROOT / "scripts" / "port_registry.json"
WORKFLOWS_DIR = REPO_ROOT / ".github" / "workflows"


# Formula-side port mentions that must agree with scripts/port_registry.json.
# Anchored patterns only, so URLs/caveats/prose that merely quote a port do
# not count as the binding declaration. Each pattern captures the port in
# group 1. The patterns cover every shape present in this tap:
#   * service env vars / flags:  PORT: "18026", --port 18001, -port 18023,
#     127.0.0.1:18011, PBW_LISTEN_PORT=... style env assignments
#   * shipped config templates:  port = 18018 (mcaptcha), port: 18136 (lemmy),
#     listen_port = 18053 (hickory), bindaddress = "127.0.0.1:18044" (kanidm)
def _load_yaml(path: Path):
    # Imported lazily so test_standalone_pkg can load the stdlib-only port
    # scanner helpers without requiring PyYAML in build-standalone.yml.
    import yaml

    return yaml.safe_load(path.read_text(encoding="utf-8"))


def load_workflow(name: str) -> dict:
    return _load_yaml(WORKFLOWS_DIR / name)


# Anchored declaration shapes for a formula's own tap-facing bind port.
# The tap reserves ports listed in scripts/port_registry.json
# ``reserved_range``; only ports in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range`` extended for the wave54c allocation); only ports in
# that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``, widened from 18099 for wave53c overflow); only ports
# in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``; wave54c assigned dedicated 181xx ports alongside
# the 180xx sequential block); only ports in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``; wave54c extends beyond the original 18000-18099
# block, which earlier waves exhausted); only ports in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``; extended from 18099 for wave54c's 181xx ports);
# ``reserved_range``; 18000-18099 plus the wave54c extension 18100-18199);
# only ports in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``, extended for the wave54 181xx assignments); only
# ports in that range count as tap-facing
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``; widened for the wave54c 18101-18158 leaf ports); only ports in that range count as tap-facing
# declarations. That keeps external-service ports (PostgreSQL 5432,
# The tap reserves 18000-18199 (scripts/port_registry.json
# ``reserved_range``; 18000-18099 was the original block and 18100-18199
# is the wave54c allocation block); only ports in that range count as
# tap-facing declarations. That keeps external-service ports (PostgreSQL 5432,
# Redis 6379, NUT upsd 3493, IPFS 5001), internal backend ports named
# ``*_BACKEND_PORT``, and quoted upstream defaults out of the check,
# while any formula accidentally binding another reserved-range port is
# still caught. Covers every shape present in this tap:
#   * service flags:  --port 18001, -port 18023, positional 127.0.0.1:18011
#   * service env:    PORT: "18026", PBW_LISTEN_PORT=..., STUMP_PORT=...
#   * config files:   port = 18018 (mcaptcha), port = 18036 (lemmy),
#     listen_port = 18053 (hickory), bindaddress = "127.0.0.1:18044" (kanidm)
#   * launcher default: ${PORT:-18026} (fider)
PORT_VALUE_PATTERNS = (
    re.compile(r'--port["\s,]*"?(\d{4,5})'),
    re.compile(r'(?<![\w-])-port["\s,]*"?(\d{4,5})'),
    re.compile(r"127\.0\.0\.1:(\d{4,5})"),
    re.compile(r'\b(?:[A-Z][A-Z0-9_]*?)?PORT\s*[:=]\s*"?(\d{4,5})'),
    re.compile(r'\bport\s*[:=]\s*"?(\d{4,5})'),
    re.compile(r"\blisten_port\s*=\s*(\d{4,5})"),
    re.compile(r"\bSERVER_PORT:?-(\d{4,5})"),
)


def load_reserved_range(path: Path = PORTS_PATH) -> tuple[int, int]:
    """Load the tap-facing reserved port bounds from the port registry."""
    bounds = json.loads(path.read_text(encoding="utf-8")).get(
        "reserved_range", [18000, 18099]
    )
    return (int(bounds[0]), int(bounds[1]))


RESERVED_RANGE = load_reserved_range()
# A token is an internal backend port when BACKEND appears in its own
# identifier (APP_BACKEND_PORT), in the env key directly attached to
# the value, or in the sentence immediately introducing `127.0.0.1:<port>`
# (caveats: "internal loopback port 127.0.0.1:<port>").
BACKEND_PORT_RE = re.compile(r"BACKEND|\binternal\b[^.]*?$", re.IGNORECASE)


def formula_declared_ports(source: str) -> set[int]:
    """Tap-facing ports (reserved range) a formula declares as its bind port.

    Only anchored declaration shapes are extracted (see
    ``PORT_VALUE_PATTERNS``); ports outside the reserved range and
    ``*_BACKEND_PORT`` internal ports are ignored. Matches are filtered
    per-token on their own line so a tap-facing declaration sharing a
    line with a backend one still counts.
    """
    ports: set[int] = set()
    for line in source.splitlines():
        for pattern in PORT_VALUE_PATTERNS:
            for match in pattern.finditer(line):
                # Skip matches that belong to a *_BACKEND_PORT declaration:
                # BACKEND in the identifier attached to this value, which
                # for `APP_BACKEND_PORT: "18022"` is the text just before
                # the port, and for the caveat sentence is the
                # "internal ... 127.0.0.1:<port>" phrasing on the same line.
                prefix = line[max(0, match.start() - 48) : match.start()]
                # The identifier attached to this value: for
                # `APP_BACKEND_PORT: "18022"` it is in *beginning*
                # of the match itself (the env pattern consumes it), so
                # check the matched text as well as the prefix.
                attached = match.group(0)
                if "BACKEND" in attached or BACKEND_PORT_RE.search(prefix):
                    continue
                port = int(match.group(1))
                if RESERVED_RANGE[0] <= port <= RESERVED_RANGE[1]:
                    ports.add(port)
    return ports


def port_mismatches(source: str, registered_port: int) -> list[int]:
    """Declared tap-facing ports in *source* disagreeing with the registry."""
    return sorted(
        port for port in formula_declared_ports(source) if port != registered_port
    )


# npm fetch-hardening standard (D3: cache+retry+serialize, no vendoring).
# Every `npm ci`/`npm install` statement in Formula/*.rb must carry the
# four flags, in either `"--flag", "value"` or `"--flag=value"` spelling.
NPM_INSTALL_RE = re.compile(r'system\s+"npm",\s+"(?:ci|install)"')


def npm_install_statements(source: str) -> list[str]:
    """Each ``system "npm", "ci"|"install", ...`` statement (may span lines)."""
    statements = []
    lines = source.splitlines()
    for index, line in enumerate(lines):
        if NPM_INSTALL_RE.search(line):
            statement = line
            # Gather continuation lines (the call does not end with a
            # trailing comma) up to the end of the Ruby statement.
            lookahead = index + 1
            while statement.rstrip().endswith(",") and lookahead < len(lines):
                statement += "\n" + lines[lookahead]
                lookahead += 1
            statements.append(statement)
    return statements


def npm_hardening_gaps(source: str) -> list[str]:
    """Human-readable gaps for every npm install missing the tap standard."""
    gaps = []
    required = (
        (('"--maxsockets", "1"', "--maxsockets=1"), "--maxsockets 1"),
        (('"--fetch-retries=5"', "--fetch-retries=5"), "--fetch-retries=5"),
        (
            ('"--fetch-retry-mintimeout=20000"', "--fetch-retry-mintimeout=20000"),
            "--fetch-retry-mintimeout=20000",
        ),
        (
            ('"--fetch-retry-maxtimeout=120000"', "--fetch-retry-maxtimeout=120000"),
            "--fetch-retry-maxtimeout=120000",
        ),
    )
    for statement in npm_install_statements(source):
        missing = [
            label
            for spellings, label in required
            if not any(spelling in statement for spelling in spellings)
        ]
        if missing:
            snippet = " ".join(statement.split())[:120]
            gaps.append(f"npm install missing {missing}: {snippet}")
    return gaps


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

    def test_formula_ports_match_port_registry(self) -> None:
        # Every registered formula must declare exactly its registry port:
        # the test above only proved the port is unique within the registry,
        # never that the formula binds that value. A formula binding a
        # different (or additional) anchored port is drift.
        services = self.ports.get("services", {})
        for name, cfg in services.items():
            with self.subTest(formula=name):
                formula_path = FORMULA_DIR / f"{name}.rb"
                self.assertTrue(
                    formula_path.is_file(),
                    f"scripts/port_registry.json registers {name} but Formula/{name}.rb is missing",
                )
                source = formula_path.read_text(encoding="utf-8")
                registered = int(cfg["port"])
                mismatched = port_mismatches(source, registered)
                self.assertEqual(
                    mismatched,
                    [],
                    f"Formula/{name}.rb declares port(s) {mismatched} but "
                    f"scripts/port_registry.json reserves {registered} for {name}; "
                    "make the formula service/launcher/config port and the registry agree",
                )
                self.assertIn(
                    registered,
                    formula_declared_ports(source),
                    f"Formula/{name}.rb never declares its registered port {registered}; "
                    "the binding declaration must be visible for the registry check",
                )

    def test_reserved_range_docs_match_registry(self) -> None:
        # The registry widens the tap reservation with the 181xx assignments;
        # README and CONTRIBUTING must not keep the old 18000-18099 range.
        low, high = self.ports["reserved_range"]
        expected = f"{low}-{high}"
        readme = (REPO_ROOT / "README.md").read_text(encoding="utf-8")
        contributing = (REPO_ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
        self.assertIn(f"reserves ports `{expected}`", readme)
        self.assertIn(f"reserves `{expected}`", contributing)
        # Service notes legitimately mention the historical 18000-18099 block
        # as context for the extended range; reject stale range *claims* in the
        # manual docs/header instead of explanatory notes.
        self.assertNotIn("reserves ports `18000-18099`", readme)
        self.assertNotIn("reserves `18000-18099`", contributing)

    def test_documented_reserved_port_range_matches_registry(self) -> None:
        # README and CONTRIBUTING must document the same reserved range as
        # scripts/port_registry.json so contributors get one allocation rule.
        reserved = self.ports.get("reserved_range")
        self.assertEqual(reserved, [18000, 18199])
        low, high = reserved
        for rel_path in ("README.md", "CONTRIBUTING.md"):
            with self.subTest(path=rel_path):
                text = (REPO_ROOT / rel_path).read_text(encoding="utf-8")
                self.assertIn(f"{low}-{high}", text)

    def test_reserved_range_comes_from_port_registry(self) -> None:
        # CodeRabbit PR #260: RESERVED_RANGE must be loaded from
        # scripts/port_registry.json instead of hardcoded to today's
        # bounds, so an expanded registry range is honoured.
        global RESERVED_RANGE
        with tempfile.TemporaryDirectory() as td:
            registry = Path(td) / "port_registry.json"
            registry.write_text(
                json.dumps({"reserved_range": [18000, 18299]}), encoding="utf-8"
            )
            self.assertEqual(load_reserved_range(registry), (18000, 18299))
        self.assertEqual(RESERVED_RANGE, tuple(self.ports["reserved_range"]))
        original = RESERVED_RANGE
        try:
            RESERVED_RANGE = (18000, 18299)
            self.assertEqual(
                formula_declared_ports('environment_variables PORT: "18202"\n'),
                {18202},
            )
        finally:
            RESERVED_RANGE = original

    def test_port_checker_flags_synthetic_mismatch(self) -> None:
        # Unit-test the checker itself: a formula binding a port other than
        # the registered one must be reported, and an agreeing formula must
        # be clean. This is the fail-before proof for the test above.
        mismatched_source = (
            "service do\n"
            '  run [opt_bin/"demo", "--port", "18099"]\n'
            "end\n"
            "# caveats mention 127.0.0.1:18099 and upstream default 3000\n"
        )
        self.assertEqual(port_mismatches(mismatched_source, 18026), [18099])
        wave_mismatch = (
            'service do\n  run [opt_bin/"demo", "--bind", "127.0.0.1:18109"]\nend\n'
        )
        self.assertEqual(port_mismatches(wave_mismatch, 18026), [18109])
        self.assertIn(18109, formula_declared_ports(wave_mismatch))
        agreeing_source = (
            "service do\n"
            '  run [opt_bin/"demo"]\n'
            '  environment_variables PORT: "18026"\n'
            "end\n"
        )
        self.assertEqual(port_mismatches(agreeing_source, 18026), [])
        self.assertEqual(formula_declared_ports(agreeing_source), {18026})

    def test_every_npm_install_carries_fetch_hardening(self) -> None:
        # Tap standard (D3): every npm ci/install serializes fetches with
        # --maxsockets 1 and retries with backoff. An earlier run failed
        # all three attempts on registry egress with the default 15
        # sockets; that failure is the precedent.
        # Mitigation, not a cure for runner DNS/outages — see CONTRIBUTING.md.
        checked = 0
        for name in self.formulae:
            source = (FORMULA_DIR / f"{name}.rb").read_text(encoding="utf-8")
            statements = npm_install_statements(source)
            checked += len(statements)
            with self.subTest(formula=name):
                self.assertEqual(
                    npm_hardening_gaps(source),
                    [],
                    f"Formula/{name}.rb npm installs must add --maxsockets 1 "
                    "--fetch-retries=5 --fetch-retry-mintimeout=20000 "
                    "--fetch-retry-maxtimeout=120000 (CONTRIBUTING.md npm standard)",
                )
        # The AI/ROCm-only formula set no longer runs npm ci/install in any
        # Formula/*.rb; the synthetic checker tests below still prove the
        # hardening validator catches gaps whenever an npm formula is added.
        self.assertEqual(checked, 0)

    def test_npm_hardening_checker_flags_synthetic_gap(self) -> None:
        # Unit-test the checker itself (fail-before proof for the test above).
        bare = 'system "npm", "ci", "--ignore-scripts"\n'
        self.assertEqual(len(npm_install_statements(bare)), 1)
        self.assertTrue(npm_hardening_gaps(bare))
        hardened = (
            'system "npm", "ci", *std_npm_args(prefix: false),\n'
            '       "--maxsockets", "1",\n'
            '       "--fetch-retries=5",\n'
            '       "--fetch-retry-mintimeout=20000",\n'
            '       "--fetch-retry-maxtimeout=120000"\n'
        )
        self.assertEqual(npm_hardening_gaps(hardened), [])

    def test_standalone_packages_are_publishable_choices(self) -> None:
        # workflow_dispatch takes a free-form package string (single name,
        # comma-separated list, or 'missing') so every registered package is
        # selectable without a GitHub 100-choice input limit.
        workflow = load_workflow("build-standalone.yml")
        # PyYAML (YAML 1.1) parses the `on:` key as boolean True.
        triggers = workflow.get(True) or workflow.get("on")
        dispatch_inputs = triggers["workflow_dispatch"]["inputs"]
        packages_input = dispatch_inputs["packages"]
        self.assertEqual(packages_input["type"], "string")
        self.assertTrue(packages_input.get("required"))
        self.assertNotIn("options", packages_input)
        registry = json.loads(
            (REPO_ROOT / "pkg" / "packages.json").read_text(encoding="utf-8")
        )["packages"]
        self.assertNotIn("kanidm", registry)
        workflow_text = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("pkg/packages.json", workflow_text)
        self.assertIn("Package(s) to build", workflow_text)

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
        action = _load_yaml(
            REPO_ROOT / ".github" / "actions" / "brew-bottle-build" / "action.yml"
        )
        self.assertIn("cleanup-before", action["inputs"])
        self.assertEqual(action["inputs"]["cleanup-before"].get("default"), "true")

    def test_bottle_build_qualify_is_bash32_safe_on_empty_lists(self) -> None:
        # macOS runners ship /bin/bash 3.2, where "${arr[@]}" on an empty
        # array under `set -u` is an unbound-variable error (fixed in bash
        # 4.4, so Linux never hit it). PR #211's qualify() ran that expansion
        # on the empty ADDED_FORMULAE, killing every macOS bottle job with
        # `parts[@]: unbound variable`. The empty-list early return plus the
        # ${arr[@]+...} expansion keep the step safe on bash 3.2.
        action = _load_yaml(
            REPO_ROOT / ".github" / "actions" / "brew-bottle-build" / "action.yml"
        )
        build_steps = [
            step
            for step in action["runs"]["steps"]
            if step.get("name") == "Build bottle"
        ]
        self.assertEqual(len(build_steps), 1)
        script = build_steps[0]["run"]
        self.assertIn('if [[ -z "${list}" ]]', script)
        self.assertIn("${parts[@]+", script)
        self.assertIn("${added_names[@]+", script)
        self.assertNotIn('for name in "${parts[@]}"', script)
        self.assertNotIn('for candidate in "${added_names[@]}"', script)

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

    def test_auto_publish_restricts_to_safe_formula_paths(self) -> None:
        text = (WORKFLOWS_DIR / "auto-publish.yml").read_text(encoding="utf-8")
        self.assertNotIn("Casks/*.rb", text)
        self.assertNotIn("cask_only", text)
        self.assertIn(
            "Formula/*.rb|.github/upstream-pins.json|pkg/packages.json|README.md", text
        )

        workflow = load_workflow("auto-publish.yml")
        steps = workflow["jobs"]["handle-result"]["steps"]
        verify_step = next(
            step
            for step in steps
            if step.get("name") == "Verify autobump label and safe changed paths"
        )
        script = verify_step["run"]

        def run_verify(files_mode: str) -> str:
            import os
            import stat
            import subprocess

            with tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                bin_dir = tmp / "bin"
                bin_dir.mkdir()
                gh_stub = bin_dir / "gh"
                gh_stub.write_text(
                    "#!/usr/bin/env bash\n"
                    "set -euo pipefail\n"
                    'args="$*"\n'
                    'if [[ "$args" == *"issues/1/labels"* ]]; then\n'
                    '  printf "autobump\\n"\n'
                    "  exit 0\n"
                    "fi\n"
                    'if [[ "$args" == *".user.type"* ]]; then\n'
                    '  printf "Bot\\n"\n'
                    "  exit 0\n"
                    "fi\n"
                    'if [[ "$args" == *".head.repo.full_name"* ]]; then\n'
                    '  printf "Heretek-AI/homebrew-tap\\n"\n'
                    "  exit 0\n"
                    "fi\n"
                    'if [[ "$args" == *"pulls/1/files"* ]]; then\n'
                    f'  case "{files_mode}" in\n'
                    "    fail)\n"
                    '      echo "HTTP 500" >&2\n'
                    "      exit 1\n"
                    "      ;;\n"
                    "    empty)\n"
                    "      exit 0\n"
                    "      ;;\n"
                    "    allowed)\n"
                    '      printf "Formula/foo.rb\\n.github/upstream-pins.json\\npkg/packages.json\\nREADME.md\\n"\n'
                    "      exit 0\n"
                    "      ;;\n"
                    "    forbidden)\n"
                    '      printf "Formula/foo.rb\\n.github/workflows/evil.yml\\n"\n'
                    "      exit 0\n"
                    "      ;;\n"
                    "  esac\n"
                    "fi\n"
                    "exit 1\n",
                    encoding="utf-8",
                )
                gh_stub.chmod(gh_stub.stat().st_mode | stat.S_IXUSR)
                gh_output = tmp / "github_output.txt"
                gh_output.write_text("", encoding="utf-8")
                env = os.environ.copy()
                env.update(
                    {
                        "PATH": f"{bin_dir}:{env.get('PATH', '')}",
                        "GH_TOKEN": "stub",
                        "GITHUB_REPOSITORY": "Heretek-AI/homebrew-tap",
                        "GITHUB_OUTPUT": str(gh_output),
                        "PR_NUMBER": "1",
                    }
                )
                proc = subprocess.run(
                    ["bash", "-xeuo", "pipefail", "-c", script],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(
                    proc.returncode,
                    0,
                    f"verify step failed for mode={files_mode}: {proc.stderr}",
                )
                return gh_output.read_text(encoding="utf-8")

        self.assertEqual(run_verify("fail").strip(), "eligible=false")
        self.assertEqual(run_verify("empty").strip(), "eligible=false")
        self.assertEqual(run_verify("forbidden").strip(), "eligible=false")
        self.assertEqual(run_verify("allowed").strip(), "eligible=true")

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
        app_token_workflows = ("autobump.yml", "publish.yml")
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
