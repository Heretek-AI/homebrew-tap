"""Runtime and registration tests for Formula/cloudflare-mesh.rb.

Cloudflare Mesh is a proprietary, apt-only Cloudflare One Client
(authored as a text-keg wrapper with no ELF of its own). These tests
exercise the generated launcher against a stub warp-cli (registration
flow, token handling, env-file permission/injection guards, pass-through
commands), prove the standalone relocation rewrites the baked var path,
and assert the tap registry/pins/publish-shape metadata agrees.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "cloudflare-mesh.rb"
BUILD_STANDALONE = REPO_ROOT / "pkg" / "build-standalone.sh"
PACKAGES_JSON = REPO_ROOT / "pkg" / "packages.json"
PINS_JSON = REPO_ROOT / ".github" / "upstream-pins.json"
SPECS_JSON = REPO_ROOT / ".github" / "validation-specs.json"
PORTS_JSON = REPO_ROOT / "scripts" / "port_registry.json"
ACTION = REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
README = REPO_ROOT / "README.md"
TEST_TOKEN = "eyJhIjoi_dummy_TestToken123"


def extract_launcher() -> str:
    source = FORMULA.read_text(encoding="utf-8")
    match = re.search(
        r'\(libexec/"cloudflare-mesh"\)\.write <<~\'EOS\'\n(.*?)\n\s*EOS\n',
        source,
        re.DOTALL,
    )
    assert match, "missing cloudflare-mesh launcher heredoc"
    body = textwrap.dedent(match.group(1))
    body = body.replace("__CLOUDFLARE_MESH_VERSION__", "2026.9.3927.0")
    body = body.replace("__CLOUDFLARE_MESH_VAR__", "/opt/brew/var/cloudflare-mesh")
    return body + "\n"


class TestCloudflareMeshLauncher(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.launcher = cls.root / "cloudflare-mesh"
        cls.launcher.write_text(extract_launcher(), encoding="utf-8")
        cls.launcher.chmod(0o755)
        cls.stub_dir = cls.root / "stub-bin"
        cls.stub_dir.mkdir()
        cls.log = cls.root / "warp-cli.log"
        cls.stub = cls.stub_dir / "warp-cli"
        cls.stub.write_text(
            textwrap.dedent(
                """\
                #!/bin/bash
                printf '%s\\n' "$*" >>"${WARP_STUB_LOG}"
                case "$*" in
                  *"registration show"*) exit "${WARP_STUB_REGISTERED:-1}" ;;
                  *"connector new"*) exit "${WARP_STUB_CONNECTOR_RC:-0}" ;;
                  *) exit 0 ;;
                esac
                """
            ),
            encoding="utf-8",
        )
        cls.stub.chmod(0o755)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temp.cleanup()

    def setUp(self) -> None:
        if self.log.exists():
            self.log.unlink()

    def run_launcher(
        self, *args: str, env: dict[str, str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        run_env = {
            "PATH": f"{self.stub_dir}:{os.environ.get('PATH', '/usr/bin:/bin')}",
            "WARP_STUB_LOG": str(self.log),
            "HOME": str(self.root),
        }
        run_env.update(env or {})
        return subprocess.run(
            [str(self.launcher), *args],
            env=run_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
            timeout=30,
        )

    def write_env(self, name: str, content: str, mode: int = 0o600) -> Path:
        path = self.root / name
        path.write_text(content, encoding="utf-8")
        path.chmod(mode)
        return path

    def calls(self) -> list[str]:
        if not self.log.exists():
            return []
        return self.log.read_text(encoding="utf-8").splitlines()

    def test_help_and_version_need_no_warp_cli_or_token(self) -> None:
        for flag, expected in (
            ("--help", "Usage: cloudflare-mesh"),
            ("--version", "cloudflare-mesh 2026.9.3927.0"),
        ):
            with self.subTest(flag=flag):
                result = self.run_launcher(flag)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(expected, result.stdout)
                self.assertEqual(self.calls(), [])
        help_result = self.run_launcher("--help")
        self.assertIn("MESH_NODE_TOKEN", help_result.stdout)

    def test_missing_warp_cli_fails_closed(self) -> None:
        env_file = self.write_env("valid.env", f"MESH_NODE_TOKEN={TEST_TOKEN}\n")
        result = self.run_launcher(
            "start",
            env={
                "PATH": "/nonexistent",
                "CLOUDFLARE_MESH_ENV_FILE": str(env_file),
            },
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("warp-cli not found", result.stderr)

    def test_missing_env_file_and_token_fails_closed(self) -> None:
        result = self.run_launcher(
            "start",
            env={"CLOUDFLARE_MESH_ENV_FILE": str(self.root / "missing.env")},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MESH_NODE_TOKEN is not set", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_group_world_accessible_env_file_refused(self) -> None:
        env_file = self.write_env(
            "loose.env", f"MESH_NODE_TOKEN={TEST_TOKEN}\n", mode=0o644
        )
        result = self.run_launcher(
            "start", env={"CLOUDFLARE_MESH_ENV_FILE": str(env_file)}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("chmod 600", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_placeholder_and_invalid_tokens_refused_without_echo(self) -> None:
        cases = {
            "placeholder.env": (
                "MESH_NODE_TOKEN=REPLACE_WITH_CLOUDFLARE_MESH_NODE_TOKEN\n",
                "placeholder",
            ),
            "unsupported.env": (
                f"MESH_NODE_TOKEN={TEST_TOKEN}\nLD_PRELOAD=/tmp/x.so\n",
                "unsupported variable",
            ),
            "badline.env": ("MESH_NODE_TOKEN\n", "invalid line"),
            "badtoken.env": (
                "MESH_NODE_TOKEN=bad token with spaces\n",
                "unexpected characters",
            ),
            "empty.env": ("MESH_NODE_TOKEN=\n", "empty"),
        }
        for name, (content, message) in cases.items():
            with self.subTest(env=name):
                env_file = self.write_env(name, content)
                result = self.run_launcher(
                    "start", env={"CLOUDFLARE_MESH_ENV_FILE": str(env_file)}
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertNotIn(TEST_TOKEN, result.stdout + result.stderr)
                self.assertEqual(self.calls(), [])

    def test_start_registers_connects_and_listens_without_leaking_token(self) -> None:
        env_file = self.write_env(
            "valid.env",
            f"# comment\n\nMESH_NODE_TOKEN={TEST_TOKEN}\n",
        )
        result = self.run_launcher(
            "start", env={"CLOUDFLARE_MESH_ENV_FILE": str(env_file)}
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(TEST_TOKEN, result.stdout + result.stderr)
        calls = self.calls()
        self.assertEqual(
            calls,
            [
                "--accept-tos registration show",
                f"--accept-tos connector new {TEST_TOKEN}",
                "--accept-tos connect",
                "--accept-tos --listen",
            ],
        )

    def test_start_reuses_existing_registration(self) -> None:
        env_file = self.write_env("valid.env", f"MESH_NODE_TOKEN={TEST_TOKEN}\n")
        result = self.run_launcher(
            "start",
            env={
                "CLOUDFLARE_MESH_ENV_FILE": str(env_file),
                "WARP_STUB_REGISTERED": "0",
            },
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertFalse(any("connector new" in call for call in calls), calls)
        self.assertEqual(
            calls,
            [
                "--accept-tos registration show",
                "--accept-tos connect",
                "--accept-tos --listen",
            ],
        )

    def test_direct_token_export_works_without_env_file(self) -> None:
        result = self.run_launcher(
            "start",
            env={
                "MESH_NODE_TOKEN": TEST_TOKEN,
                "CLOUDFLARE_MESH_ENV_FILE": str(self.root / "absent.env"),
            },
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"--accept-tos connector new {TEST_TOKEN}", self.calls())

    def test_command_passthroughs(self) -> None:
        for command, expected in (
            ("status", "--accept-tos status"),
            ("connect", "--accept-tos connect"),
            ("disconnect", "--accept-tos disconnect"),
            ("registration-show", "--accept-tos registration show"),
            ("registration-delete", "--accept-tos registration delete"),
        ):
            with self.subTest(command=command):
                if self.log.exists():
                    self.log.unlink()
                result = self.run_launcher(command, env={"WARP_STUB_REGISTERED": "0"})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.calls(), [expected])

    def test_unknown_command_rejected(self) -> None:
        result = self.run_launcher("bogus")
        self.assertEqual(result.returncode, 2)
        self.assertIn("unknown command", result.stderr)


class TestCloudflareMeshRelocation(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        source = BUILD_STANDALONE.read_text(encoding="utf-8")
        match = re.search(
            r"(?ms)^relocate_cloudflare_mesh\(\) \{.*?^\}\nrelocate_cloudflare_mesh$",
            source,
        )
        assert match, "missing relocate_cloudflare_mesh in build-standalone.sh"
        cls.function = match.group(0)

    def test_relocate_rewrites_var_default_and_stays_valid_bash(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            launcher = stage / "libexec" / "cloudflare-mesh"
            launcher.parent.mkdir(parents=True)
            launcher.write_text(
                "#!/bin/bash\n"
                'CLOUDFLARE_MESH_VERSION="2026.9.3927.0"\n'
                'CLOUDFLARE_MESH_VAR_DEFAULT="/opt/brew/var/cloudflare-mesh"\n'
                'case "${1:-}" in\n'
                "  *) exit 0 ;;\n"
                "esac\n",
                encoding="utf-8",
            )
            script = Path(td) / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n'
                'PACKAGE="cloudflare-mesh"\n' + self.function + "\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                ["bash", str(script)], capture_output=True, text=True, check=False
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            text = launcher.read_text(encoding="utf-8")
            self.assertIn("CLOUDFLARE_MESH_VAR_DEFAULT=", text)
            self.assertIn("CLOUDFLARE_MESH_VAR:-", text)
            self.assertIn("/../var/cloudflare-mesh}", text)
            self.assertNotIn("/opt/brew/var/cloudflare-mesh", text)
            check = subprocess.run(
                ["bash", "-n", str(launcher)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(check.returncode, 0, check.stderr)

    def test_relocate_ignores_other_packages(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            launcher = stage / "libexec" / "cloudflare-mesh"
            launcher.parent.mkdir(parents=True)
            original = 'CLOUDFLARE_MESH_VAR_DEFAULT="/opt/brew/var/cloudflare-mesh"\n'
            launcher.write_text(original, encoding="utf-8")
            script = Path(td) / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\nPACKAGE="other"\n' + self.function + "\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                ["bash", str(script)], capture_output=True, text=True, check=False
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)


class TestCloudflareMeshRegistration(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.formula = FORMULA.read_text(encoding="utf-8")
        cls.packages = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        cls.pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        cls.specs = json.loads(SPECS_JSON.read_text(encoding="utf-8"))
        cls.ports = json.loads(PORTS_JSON.read_text(encoding="utf-8"))
        cls.action = ACTION.read_text(encoding="utf-8")
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")

    def test_formula_text_keg_contract(self) -> None:
        self.assertIn(
            'url "https://pkg.cloudflareclient.com/pool/trixie/', self.formula
        )
        self.assertIn("cloudflare-mesh_2026.9.3927.0_amd64.deb", self.formula)
        self.assertIn("using: :nounzip", self.formula)
        self.assertIn('version "2026.9.3927.0"', self.formula)
        self.assertIn(
            'sha256 "0f3a9699190d48df2e65825c24883ec533a503bbc1fe978c64dd33215b3069dd"',
            self.formula,
        )
        self.assertIn("license :cannot_represent", self.formula)
        self.assertIn("depends_on :linux", self.formula)
        self.assertIn("livecheck do", self.formula)
        self.assertIn(
            "no listening socket; tap port = 18106 reserved only", self.formula
        )
        self.assertIn("MESH_NODE_TOKEN", self.formula)
        self.assertIn("CLOUDFLARE_MESH_ENV_FILE", self.formula)

    def test_formula_brew_test_matches_stub_connect_log(self) -> None:
        # The brew test stub logs "$*" and the launcher invokes
        # `warp-cli --accept-tos connect`, so the log line is
        # "--accept-tos connect", never a bare "connect".
        self.assertIn("assert_match(/^--accept-tos connect$/, calls)", self.formula)
        self.assertNotIn("assert_match(/^connect$/, calls)", self.formula)

    def test_registry_pins_specs_and_publish_shape(self) -> None:
        entry = self.packages["packages"]["cloudflare-mesh"]
        self.assertEqual(entry["formula"], "cloudflare-mesh")
        self.assertEqual(entry["repo"], "pkg.cloudflareclient.com")
        self.assertEqual(entry["version"], "2026.9.3927.0")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/cloudflare-mesh"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)

        pin = self.pins["packages"]["cloudflare-mesh"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(pin["track"], "runtime")
        self.assertIn("pkg.cloudflareclient.com", self.formula)

        spec = self.specs["formulas"]["cloudflare-mesh"]
        self.assertEqual(spec["binaries"], entry["binaries"])
        self.assertEqual(spec["cpu"]["required_libs"], [])

        service = self.ports["services"]["cloudflare-mesh"]
        self.assertEqual(service["port"], 18106)
        self.assertIs(service["configurable"], False)
        self.assertIn(
            "binds no socket",
            service["notes"].replace("opens no listening socket", "binds no socket"),
        )
        low, high = self.ports["reserved_range"]
        self.assertTrue(low <= service["port"] <= high)

        self.assertIn('[ "${PACKAGE}" = "cloudflare-mesh" ]', self.action)
        self.assertIn("- cloudflare-mesh", self.workflow)
        self.assertRegex(
            self.workflow,
            r"(?m)^(?=[^\n]*(?<![A-Za-z0-9_.-])cloudflare\-mesh(?![A-Za-z0-9_.-]))[^\n]*\)\s*script_only=1",
        )
        self.assertIn(
            "relocate_cloudflare_mesh", BUILD_STANDALONE.read_text(encoding="utf-8")
        )

    def test_readme_manual_section_present(self) -> None:
        text = README.read_text(encoding="utf-8")
        self.assertIn("### cloudflare-mesh", text)
        section = text.split("### cloudflare-mesh", 1)[1].split("\n### ", 1)[0]
        self.assertIn("cloudflareclient.com", section)
        self.assertIn("18106", section)
        self.assertIn("MESH_NODE_TOKEN", section)


if __name__ == "__main__":
    unittest.main()
