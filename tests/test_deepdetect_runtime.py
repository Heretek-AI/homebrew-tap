"""Regression tests for the DeepDetect formula, wrappers, HTTP facade, and relocation."""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tarfile
import tempfile
import textwrap
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "deepdetect.rb"
VERSION = "0.30.2"
WHEEL_SHA256 = "70b2405b457df996a376e77b0fa809a0c14cc1b48068c26a65a90a755ff16027"
BUILD = REPO_ROOT / "pkg" / "build-standalone.sh"
ZSTD = shutil.which("zstd")


def heredoc(marker: str) -> str:
    source = FORMULA.read_text(encoding="utf-8")
    match = re.search(rf"<<~'?{marker}'?\n(.*?)\n\s*{marker}\n", source, re.DOTALL)
    assert match, f"missing {marker} heredoc"
    return textwrap.dedent(match.group(1)) + "\n"


def bash_n(path: Path) -> None:
    result = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True)
    assert result.returncode == 0, f"bash -n failed for {path}:\n{result.stderr}"


def render_version(
    *,
    python: str,
    uv: str,
    var_root: Path | str,
    wheel_uri: str = (
        "https://www.deepdetect.com/download/wheels/files/cpu/"
        "deepdetect_cpu-0.30.2-cp312-cp312-linux_x86_64.whl"
    ),
    wheel_sha256: str = WHEEL_SHA256,
    runtime_id: str = "runtime-id-test",
) -> str:
    source = FORMULA.read_text(encoding="utf-8")
    version_match = re.search(
        r'\(libexec/"deepdetect-version"\)\.write <<~EOS\n(.*?)\n\s*EOS\n',
        source,
        re.DOTALL,
    )
    assert version_match, "missing deepdetect-version heredoc"
    version_body = textwrap.dedent(version_match.group(1))
    replacements = {
        "#{Shellwords.escape(version)}": VERSION,
        "#{Shellwords.escape(WHEEL_URL)}": wheel_uri,
        "#{Shellwords.escape(WHEEL_SHA256)}": wheel_sha256,
        "#{Shellwords.escape(TORCH_VERSION)}": "2.12.1",
        "#{Shellwords.escape(TORCHVISION_VERSION)}": "0.27.1",
        "#{Shellwords.escape(TORCH_INDEX_URL)}": "https://download.pytorch.org/whl/cpu",
        "#{Shellwords.escape(WHEEL_INDEX_URL)}": "https://www.deepdetect.com/download/wheels/simple",
        "#{Shellwords.escape(runtime_id)}": runtime_id,
        "#{Shellwords.escape(python_bin.to_s)}": python,
        "#{Shellwords.escape(uv_bin.to_s)}": uv,
        "#{Shellwords.escape(var_root.to_s)}": str(var_root),
    }
    for placeholder, value in replacements.items():
        version_body = version_body.replace(placeholder, value)
    assert "#{Shellwords" not in version_body, version_body
    return version_body


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class TestDeepdetectFormulaStructure(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.source = FORMULA.read_text(encoding="utf-8")

    def test_formula_metadata_and_pins(self) -> None:
        self.assertIn(
            'url "https://github.com/jolibrain/deepdetect/archive/refs/tags/v0.30.2.tar.gz"',
            self.source,
        )
        self.assertIn(
            'sha256 "c0c04c15bd94f918c10e85880a37fd87ffaa0f8ed412c779d5034ab349ef291b"',
            self.source,
        )
        self.assertIn('license "LGPL-3.0-or-later"', self.source)
        self.assertIn('depends_on "python@3.12"', self.source)
        self.assertIn('depends_on "uv"', self.source)
        self.assertIn("depends_on :linux", self.source)
        self.assertIn("WHEEL_SHA256", self.source)
        self.assertIn(WHEEL_SHA256, self.source)
        self.assertIn('TORCH_VERSION = "2.12.1"', self.source)
        self.assertIn('TORCHVISION_VERSION = "0.27.1"', self.source)
        self.assertIn("https://download.pytorch.org/whl/cpu", self.source)

    def test_formula_honest_caveats_and_service_port(self) -> None:
        self.assertIn("not the upstream C++", self.source)
        self.assertIn("Docker", self.source)
        self.assertIn("127.0.0.1:18144", self.source)
        self.assertIn('DEEPDETECT_PORT: "18144"', self.source)
        self.assertIn("deepdetect-cpu", self.source)
        self.assertIn("no authentication", self.source)
        self.assertIn("no authentication or authorization", self.source)
        self.assertIn("authenticated and authorized", self.source)
        self.assertIn("private access boundary", self.source)
        self.assertIn("LGPL-3.0-or-later", self.source)

    def test_registry_pins_specs_and_script_only_lists(self) -> None:
        ports = json.loads((REPO_ROOT / "scripts" / "port_registry.json").read_text())
        service = ports["services"]["deepdetect"]
        self.assertEqual(service["port"], 18144)
        self.assertEqual(service["executable"], "deepdetect-serve")
        self.assertTrue(service["configurable"])
        packages = json.loads((REPO_ROOT / "pkg" / "packages.json").read_text())
        entry = packages["packages"]["deepdetect"]
        self.assertEqual(entry["version"], VERSION)
        self.assertEqual(entry["repo"], "jolibrain/deepdetect")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(
            entry["binaries"],
            ["bin/deepdetect", "bin/deepdetect-serve", "bin/deepdetect-setup"],
        )
        pins = json.loads((REPO_ROOT / ".github" / "upstream-pins.json").read_text())
        self.assertEqual(pins["packages"]["deepdetect"]["formula"], "deepdetect")
        self.assertEqual(pins["packages"]["deepdetect"]["repo"], "jolibrain/deepdetect")
        self.assertEqual(
            pins["packages"]["deepdetect"]["variants"]["cpu"]["status"], "enabled"
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text()
        )
        self.assertEqual(specs["formulas"]["deepdetect"]["binaries"], entry["binaries"])
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text()
        self.assertIn('"${PACKAGE}" = "deepdetect"', action)
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text()
        self.assertRegex(workflow, r"(?m)^\s+- deepdetect\s*$")
        self.assertRegex(workflow, r"(?m)^(?=[^\n]*(?<![A-Za-z0-9_.-])claper(?![A-Za-z0-9_.-]))(?=[^\n]*(?<![A-Za-z0-9_.-])deepdetect(?![A-Za-z0-9_.-]))[^\n]*\)\s*script_only=1")
        self.assertRegex(workflow, r"deepdetect[^\n)]*\)")

    def test_bootstrap_pins_and_fail_closed_guards(self) -> None:
        boot = heredoc("DBOOT")
        self.assertIn("--only-binary :all:", boot)
        self.assertIn("wheel_ok()", boot)
        self.assertIn('"$DEEPDETECT_WHEEL_SHA256"', boot)
        self.assertIn("--proto '=https' --proto-redir '=https' --tlsv1.2", boot)
        self.assertIn("UV_PYTHON_DOWNLOADS=never", boot)
        self.assertIn("UV_LINK_MODE=copy", boot)
        self.assertIn("flock -s 9", boot)
        self.assertIn("flock 9", boot)
        self.assertIn('rm -f -- "$READY"', boot)
        self.assertIn("DEEPDETECT_SKIP_DISK_CHECK", boot)
        self.assertIn("DEEPDETECT_WHEEL_INDEX_URL", boot)
        common = heredoc("DCOMMON")
        self.assertIn("DEEPDETECT_NO_BOOTSTRAP", common)
        self.assertIn("flock -s 9", common)
        self.assertIn("runtime changed while waiting for its lock", common)
        self.assertIn("deepdetect-setup", common)
        cli = heredoc("DCLI")
        self.assertIn("deepdetect_ensure_runtime", cli)
        self.assertIn('exec "$DEEPDETECT_VENV/bin/deepdetect" "$@"', cli)
        serve = heredoc("DSERVE")
        self.assertIn("DEEPDETECT_HOST", serve)
        self.assertIn("DEEPDETECT_PORT", serve)
        self.assertIn("deepdetect-httpd.py", serve)
        self.assertIn("deepdetect_ensure_runtime", serve)


class TestDeepdetectRuntimeScripts(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("bash") is None:
            raise unittest.SkipTest("bash required")
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.libexec = cls.root / "libexec"
        cls.libexec.mkdir()
        cls.bin = cls.root / "bin"
        cls.bin.mkdir()
        scripts = {
            "DCOMMON": "deepdetect-common.sh",
            "DBOOT": "deepdetect-bootstrap",
            "DSETUP": "deepdetect-setup",
            "DCLI": "deepdetect",
            "DSERVE": "deepdetect-serve",
        }
        cls.paths: dict[str, Path] = {}
        for marker, filename in scripts.items():
            body = heredoc(marker).replace("__LIBEXEC__", str(cls.libexec))
            path = cls.libexec / filename
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)
            cls.paths[filename] = path
            (cls.bin / filename).symlink_to(path)
        cls.paths["deepdetect-httpd.py"] = cls.libexec / "deepdetect-httpd.py"
        cls.paths["deepdetect-httpd.py"].write_text(heredoc("DPY"), encoding="utf-8")
        cls.paths["deepdetect-httpd.py"].chmod(0o755)

        python = shutil.which("python3.12") or shutil.which("python3")
        if python is None:
            raise unittest.SkipTest("python3 required")
        cls.python = python
        fakebin = cls.root / "fakebin"
        fakebin.mkdir()
        # Python 3 must be reachable as python3.12 (the standalone relocation
        # rewrites the baked Homebrew path to the bare command name).
        (fakebin / "python3.12").symlink_to(python)
        (fakebin / "uv").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        (fakebin / "uv").chmod(0o755)
        cls.fakebin = fakebin

        cls.var_root = cls.root / "var" / "deepdetect"
        version_body = render_version(
            python=python,
            uv=str(fakebin / "uv"),
            var_root=cls.var_root,
        )
        (cls.libexec / "deepdetect-version").write_text(version_body, encoding="utf-8")

        cls.env = {
            **os.environ,
            "PATH": f"{fakebin}:{os.environ.get('PATH', '')}",
            "DEEPDETECT_VAR": str(cls.var_root),
            "DEEPDETECT_NO_BOOTSTRAP": "1",
        }

    def run_cmd(
        self, *args: str, env_extra: dict | None = None
    ) -> subprocess.CompletedProcess:
        env = dict(self.env)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            ["bash", str(self.paths["deepdetect"]), *args]
            if args and args[0] != "setup"
            else ["bash", str(self.paths["deepdetect-setup"]), *args[1:]],
            capture_output=True,
            text=True,
            env=env,
        )

    def _runtime_tree(
        self,
        root: Path,
        *,
        uv_body: str,
        curl_body: str = "#!/bin/sh\nexit 1\n",
        wheel_uri: str = "https://example.invalid/wheel.whl",
        wheel_sha256: str = WHEEL_SHA256,
    ) -> tuple[dict[str, Path], Path, dict[str, str]]:
        libexec = root / "libexec"
        libexec.mkdir(parents=True, exist_ok=True)
        paths: dict[str, Path] = {}
        for marker, filename in {
            "DCOMMON": "deepdetect-common.sh",
            "DBOOT": "deepdetect-bootstrap",
            "DSETUP": "deepdetect-setup",
            "DCLI": "deepdetect",
            "DSERVE": "deepdetect-serve",
        }.items():
            body = heredoc(marker).replace("__LIBEXEC__", str(libexec))
            path = libexec / filename
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)
            paths[filename] = path
        paths["deepdetect-httpd.py"] = libexec / "deepdetect-httpd.py"
        paths["deepdetect-httpd.py"].write_text(heredoc("DPY"), encoding="utf-8")
        paths["deepdetect-httpd.py"].chmod(0o755)

        fakebin = root / "fakebin"
        fakebin.mkdir(parents=True, exist_ok=True)
        (fakebin / "python3.12").symlink_to(self.python)
        (fakebin / "uv").write_text(uv_body, encoding="utf-8")
        (fakebin / "uv").chmod(0o755)
        (fakebin / "curl").write_text(curl_body, encoding="utf-8")
        (fakebin / "curl").chmod(0o755)
        tmp = root / "tmp"
        tmp.mkdir()
        var_root = root / "var" / "deepdetect"
        (libexec / "deepdetect-version").write_text(
            render_version(
                python=self.python,
                uv=str(fakebin / "uv"),
                var_root=var_root,
                wheel_uri=wheel_uri,
                wheel_sha256=wheel_sha256,
            ),
            encoding="utf-8",
        )
        env = {
            **os.environ,
            "PATH": f"{fakebin}:{os.environ.get('PATH', '')}",
            "DEEPDETECT_VAR": str(var_root),
            "DEEPDETECT_NO_BOOTSTRAP": "1",
            "DEEPDETECT_SKIP_DISK_CHECK": "1",
            "TMPDIR": str(tmp),
        }
        return paths, var_root, env

    @staticmethod
    def _seed_ready_runtime(state: Path) -> None:
        (state / "venv" / "bin").mkdir(parents=True, exist_ok=True)
        for name in ("deepdetect", "python"):
            exe = state / "venv" / "bin" / name
            exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            exe.chmod(0o755)
        (state / "state.json").write_text(
            json.dumps(
                {
                    "schema": 1,
                    "formula_version": VERSION,
                    "runtime_id": "runtime-id-test",
                    "status": "ready",
                    "step": "",
                }
            ),
            encoding="utf-8",
        )
        (state / ".ready").write_text("runtime-id-test", encoding="utf-8")
        (state / ".managed").write_text("", encoding="utf-8")

    def test_repair_failed_verification_invalidates_readiness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wheel_content = b"fake deepdetect wheel\n"
            wheel_sha = hashlib.sha256(wheel_content).hexdigest()
            uv_body = textwrap.dedent(
                """\
                #!/usr/bin/env bash
                set -euo pipefail
                if [[ "${1:-}" == "venv" ]]; then
                  venv="${!#}"
                  mkdir -p "$venv/bin"
                  printf '#!/bin/sh\\nexit 0\\n' > "$venv/bin/deepdetect"
                  printf '#!/bin/sh\\nexit 1\\n' > "$venv/bin/python"
                  chmod 755 "$venv/bin/deepdetect" "$venv/bin/python"
                fi
                exit 0
                """
            )
            paths, var_root, env = self._runtime_tree(
                root, uv_body=uv_body, wheel_sha256=wheel_sha
            )
            state = var_root / "cpu"
            self._seed_ready_runtime(state)
            wheel = (
                state
                / "cache"
                / f"deepdetect_cpu-{VERSION}-cp312-cp312-linux_x86_64.whl"
            )
            wheel.parent.mkdir(parents=True, exist_ok=True)
            wheel.write_bytes(wheel_content)

            result = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--repair"],
                capture_output=True,
                text=True,
                env=env,
                timeout=30,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((state / ".ready").exists())
            state_data = json.loads((state / "state.json").read_text(encoding="utf-8"))
            self.assertEqual(state_data["status"], "failed")
            self.assertEqual(state_data["step"], "verify")
            status = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--status", "--json"],
                capture_output=True,
                text=True,
                env=env,
            )
            self.assertEqual(status.returncode, 0, status.stderr)
            payload = json.loads(status.stdout)
            self.assertFalse(payload["ready"])
            self.assertEqual(payload["status"], "failed")

    def test_repair_pre_replacement_failure_preserves_readiness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            paths, var_root, env = self._runtime_tree(
                Path(tmp),
                uv_body="#!/bin/sh\nexit 0\n",
                curl_body="#!/bin/sh\nexit 1\n",
            )
            state = var_root / "cpu"
            self._seed_ready_runtime(state)
            result = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--repair"],
                capture_output=True,
                text=True,
                env=env,
                timeout=30,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(
                (state / ".ready").read_text(encoding="utf-8"), "runtime-id-test"
            )
            state_data = json.loads((state / "state.json").read_text(encoding="utf-8"))
            self.assertEqual(state_data["status"], "ready")
            status = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--status", "--json"],
                capture_output=True,
                text=True,
                env=env,
            )
            self.assertEqual(status.returncode, 0, status.stderr)
            self.assertTrue(json.loads(status.stdout)["ready"])

    def test_readiness_requires_current_state_json_and_matches_launchers(self) -> None:
        state = self.var_root / "cpu"
        shutil.rmtree(state, ignore_errors=True)
        (state / "venv" / "bin").mkdir(parents=True)
        for name in ("deepdetect", "python"):
            exe = state / "venv" / "bin" / name
            exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            exe.chmod(0o755)
        (state / ".ready").write_text("runtime-id-test", encoding="utf-8")
        valid_state = {
            "schema": 1,
            "formula_version": VERSION,
            "runtime_id": "runtime-id-test",
            "status": "ready",
            "step": "",
        }

        def write_state(payload) -> None:
            state_json = state / "state.json"
            if payload is None:
                state_json.unlink(missing_ok=True)
            elif isinstance(payload, str):
                state_json.write_text(payload, encoding="utf-8")
            else:
                state_json.write_text(json.dumps(payload), encoding="utf-8")

        cases = [
            ("missing state.json", None),
            ("invalid JSON", "{not json"),
            ("mismatched runtime id", {**valid_state, "runtime_id": "other-runtime"}),
            ("stale status", {**valid_state, "status": "failed"}),
            ("unsupported schema", {**valid_state, "schema": 2}),
        ]
        try:
            for label, payload in cases:
                with self.subTest(label):
                    write_state(payload)
                    predicate = subprocess.run(
                        [
                            "bash",
                            "-c",
                            'source "$0"; deepdetect_is_ready && echo ready || echo not-ready',
                            str(self.paths["deepdetect-common.sh"]),
                        ],
                        capture_output=True,
                        text=True,
                        env=self.env,
                    )
                    self.assertEqual(predicate.returncode, 0, predicate.stderr)
                    self.assertEqual(predicate.stdout.strip(), "not-ready", label)

                    status = subprocess.run(
                        [
                            "bash",
                            str(self.paths["deepdetect-setup"]),
                            "--status",
                            "--json",
                        ],
                        capture_output=True,
                        text=True,
                        env=self.env,
                    )
                    self.assertEqual(status.returncode, 0, status.stderr)
                    self.assertFalse(json.loads(status.stdout)["ready"], label)

                    launch = subprocess.run(
                        ["bash", str(self.paths["deepdetect"]), "inspect", "models"],
                        capture_output=True,
                        text=True,
                        env=self.env,
                    )
                    self.assertEqual(launch.returncode, 2, label + ": " + launch.stderr)
                    self.assertIn(
                        "runtime not initialized. Run: deepdetect-setup",
                        launch.stderr,
                    )

            write_state(valid_state)
            predicate = subprocess.run(
                [
                    "bash",
                    "-c",
                    'source "$0"; deepdetect_is_ready && echo ready || echo not-ready',
                    str(self.paths["deepdetect-common.sh"]),
                ],
                capture_output=True,
                text=True,
                env=self.env,
            )
            self.assertEqual(predicate.stdout.strip(), "ready")
        finally:
            shutil.rmtree(state, ignore_errors=True)

    def test_check_does_not_install_missing_runtime(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            uv_marker = root / "uv-called"
            curl_marker = root / "curl-called"
            uv_body = f"#!/bin/sh\ntouch {shlex.quote(str(uv_marker))}\nexit 0\n"
            curl_body = f"#!/bin/sh\ntouch {shlex.quote(str(curl_marker))}\nexit 1\n"
            paths, var_root, env = self._runtime_tree(
                root, uv_body=uv_body, curl_body=curl_body
            )
            result = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--check"],
                capture_output=True,
                text=True,
                env=env,
                timeout=30,
            )
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn(
                "runtime not initialized. Run: deepdetect-setup", result.stderr
            )
            self.assertFalse((var_root / "cpu").exists())
            self.assertFalse(uv_marker.exists(), "uv was invoked by --check")
            self.assertFalse(curl_marker.exists(), "curl was invoked by --check")

    def test_check_verifies_existing_runtime_without_install(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            uv_marker = root / "uv-called"
            curl_marker = root / "curl-called"
            uv_body = f"#!/bin/sh\ntouch {shlex.quote(str(uv_marker))}\nexit 0\n"
            curl_body = f"#!/bin/sh\ntouch {shlex.quote(str(curl_marker))}\nexit 1\n"
            paths, var_root, env = self._runtime_tree(
                root, uv_body=uv_body, curl_body=curl_body
            )
            state = var_root / "cpu"
            self._seed_ready_runtime(state)
            probe_marker = root / "probe-called"
            probe = state / "venv" / "bin" / "python"
            probe.write_text(
                "#!/bin/sh\n"
                f"printf '%s' \"$*\" > {shlex.quote(str(probe_marker))}\n"
                "exit 0\n",
                encoding="utf-8",
            )
            probe.chmod(0o755)
            result = subprocess.run(
                ["bash", str(paths["deepdetect-setup"]), "--check"],
                capture_output=True,
                text=True,
                env=env,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(
                "import deepdetect, torch", probe_marker.read_text(encoding="utf-8")
            )
            self.assertFalse(uv_marker.exists(), "uv was invoked by --check")
            self.assertFalse(curl_marker.exists(), "curl was invoked by --check")

    def test_failed_wheel_download_removes_partial_temp_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            partial_path = root / "partial-path"
            curl_body = textwrap.dedent(
                f"""\
                #!/usr/bin/env bash
                out=""
                while (($#)); do
                  if [[ "$1" == "-o" ]]; then
                    out="$2"
                    shift 2
                  else
                    shift
                  fi
                done
                printf 'partial wheel bytes' > "$out"
                printf '%s' "$out" > {shlex.quote(str(partial_path))}
                exit 22
                """
            )
            paths, var_root, env = self._runtime_tree(
                root, uv_body="#!/bin/sh\nexit 0\n", curl_body=curl_body
            )
            result = subprocess.run(
                ["bash", str(paths["deepdetect-setup"])],
                capture_output=True,
                text=True,
                env=env,
                timeout=30,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            temp_wheel = Path(partial_path.read_text(encoding="utf-8"))
            self.assertIn(".tmp.", temp_wheel.name)
            self.assertFalse(
                temp_wheel.exists(), "partial wheel download was left behind"
            )
            leftovers = list(
                (var_root / "cpu" / "cache").glob("deepdetect_cpu-*.whl.tmp.*")
            )
            self.assertEqual(leftovers, [])

    def test_cancelled_wheel_download_removes_partial_temp_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            started = root / "curl-started"
            curl_body = textwrap.dedent(
                f"""\
                #!/usr/bin/env bash
                out=""
                while (($#)); do
                  if [[ "$1" == "-o" ]]; then
                    out="$2"
                    shift 2
                  else
                    shift
                  fi
                done
                printf 'partial wheel bytes' > "$out"
                : > {shlex.quote(str(started))}
                sleep 30
                """
            )
            paths, var_root, env = self._runtime_tree(
                root, uv_body="#!/bin/sh\nexit 0\n", curl_body=curl_body
            )
            proc = subprocess.Popen(
                ["bash", str(paths["deepdetect-setup"])],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
                start_new_session=True,
            )
            try:
                deadline = time.time() + 10
                while not started.exists():
                    if proc.poll() is not None:
                        stdout, stderr = proc.communicate()
                        self.fail(
                            f"setup exited before download started: {stdout} {stderr}"
                        )
                    if time.time() > deadline:
                        self.fail("setup never started the curl download")
                    time.sleep(0.05)
                os.killpg(proc.pid, signal.SIGTERM)
                proc.wait(timeout=10)
            finally:
                if proc.poll() is None:
                    os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()
            leftovers = list(
                (var_root / "cpu" / "cache").glob("deepdetect_cpu-*.whl.tmp.*")
            )
            self.assertEqual(leftovers, [])

    def test_reset_waits_for_runtime_lock(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            var_root = Path(tmp) / "var" / "deepdetect"
            state = var_root / "cpu"
            state.mkdir(parents=True)
            (state / ".managed").write_text("", encoding="utf-8")
            env = {**self.env, "DEEPDETECT_VAR": str(var_root)}
            proc = None
            try:
                with (var_root / ".cpu.lock").open("a+") as lock_handle:
                    fcntl.flock(lock_handle, fcntl.LOCK_SH)
                    proc = subprocess.Popen(
                        [
                            "bash",
                            str(self.paths["deepdetect-setup"]),
                            "--reset",
                            "--yes",
                        ],
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        text=True,
                        env=env,
                    )
                    time.sleep(0.5)
                    self.assertIsNone(
                        proc.poll(), "reset did not wait for the runtime lock"
                    )
                    self.assertTrue((state / ".managed").exists())
                    fcntl.flock(lock_handle, fcntl.LOCK_UN)
                stdout, stderr = proc.communicate(timeout=10)
            finally:
                if proc is not None and proc.poll() is None:
                    proc.kill()
                    proc.wait()
            self.assertEqual(proc.returncode, 0, stderr)
            self.assertIn("removed", stdout)
            self.assertFalse(state.exists())

    def test_generated_scripts_parse(self) -> None:
        for path in self.paths.values():
            if path.suffix == ".py":
                result = subprocess.run(
                    [
                        self.python,
                        "-B",
                        "-c",
                        "compile(open(__import__('sys').argv[1]).read(), 'x', 'exec')",
                        str(path),
                    ],
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
            else:
                bash_n(path)

    def test_help_and_version_are_read_only(self) -> None:
        for bin_name, expected in (
            (
                "deepdetect",
                f"deepdetect {VERSION} (upstream jolibrain/deepdetect {VERSION}",
            ),
            ("deepdetect-serve", f"deepdetect-serve {VERSION}"),
        ):
            result = subprocess.run(
                ["bash", str(self.paths[bin_name]), "--version"],
                capture_output=True,
                text=True,
                env=self.env,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(expected, result.stdout)
            self.assertFalse((self.var_root / "cpu").exists())
        help_result = subprocess.run(
            ["bash", str(self.paths["deepdetect"]), "--help"],
            capture_output=True,
            text=True,
            env=self.env,
        )
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn("Usage: deepdetect", help_result.stdout)
        self.assertIn("Docker-only", help_result.stdout)

    def test_no_bootstrap_fails_closed_without_creating_state(self) -> None:
        shutil.rmtree(self.var_root, ignore_errors=True)
        result = subprocess.run(
            ["bash", str(self.paths["deepdetect"]), "inspect", "models"],
            capture_output=True,
            text=True,
            env=self.env,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("runtime not initialized. Run: deepdetect-setup", result.stderr)
        self.assertFalse((self.var_root / "cpu").exists())

    def test_status_is_read_only_json(self) -> None:
        shutil.rmtree(self.var_root, ignore_errors=True)
        result = subprocess.run(
            ["bash", str(self.paths["deepdetect-setup"]), "--status", "--json"],
            capture_output=True,
            text=True,
            env=self.env,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        status = json.loads(result.stdout)
        self.assertEqual(
            status,
            {
                "variant": "cpu",
                "ready": False,
                "status": "absent",
                "state": str(self.var_root / "cpu"),
                "version": VERSION,
            },
        )
        self.assertFalse((self.var_root / "cpu").exists())

    def test_readiness_requires_runtime_identity(self) -> None:
        state = self.var_root / "cpu"
        shutil.rmtree(state, ignore_errors=True)
        (state / "venv" / "bin").mkdir(parents=True)
        for name in ("deepdetect", "python"):
            exe = state / "venv" / "bin" / name
            exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            exe.chmod(0o755)
        (state / "state.json").write_text(
            json.dumps(
                {
                    "schema": 1,
                    "formula_version": VERSION,
                    "runtime_id": "runtime-id-test",
                    "status": "ready",
                    "step": "",
                }
            ),
            encoding="utf-8",
        )
        (state / ".ready").write_text("runtime-id-test", encoding="utf-8")

        def check():  # returns "ready" or "not-ready"
            res = subprocess.run(
                [
                    "bash",
                    "-c",
                    'source "$0"; deepdetect_is_ready && echo ready || echo not-ready',
                    str(self.paths["deepdetect-common.sh"]),
                ],
                capture_output=True,
                text=True,
                env=self.env,
            )
            return res.stdout.strip()

        self.assertEqual(check(), "ready")
        (state / ".ready").write_text("stale-runtime", encoding="utf-8")
        self.assertEqual(check(), "not-ready")
        (state / ".ready").write_text("runtime-id-test", encoding="utf-8")
        (state / "venv" / "bin" / "deepdetect").chmod(0o644)
        self.assertEqual(check(), "not-ready")

    def test_repair_and_reset_guards(self) -> None:
        boot = self.paths["deepdetect-bootstrap"].read_text(encoding="utf-8")
        self.assertIn("--repair", boot)
        self.assertIn("PRESERVE_READY=1", boot)
        self.assertIn("--reset requires --yes", boot)
        # Reset refuses a root that escapes the allowlist and a non-managed dir.
        res = subprocess.run(
            ["bash", str(self.paths["deepdetect-setup"]), "--reset", "--yes"],
            capture_output=True,
            text=True,
            env={**self.env, "DEEPDETECT_VAR": "/"},
        )
        self.assertEqual(res.returncode, 1)
        self.assertIn("unsafe runtime root", res.stderr)

    def test_http_facade_routes_with_stub_runtime(self) -> None:
        stub_dir = self.root / "stub"
        pkg = stub_dir / "deepdetect"
        pkg.mkdir(parents=True, exist_ok=True)
        (pkg / "__init__.py").write_text(
            textwrap.dedent(
                """
                import json
                import os

                __version__ = "0.1.0"

                class DeepDetectError(RuntimeError):
                    def __init__(self, status_code, dd_code, message, response):
                        super().__init__(message)
                        self.status_code = status_code
                        self.dd_code = dd_code
                        self.message = message
                        self.response = response

                class TrainingJob:
                    def __init__(self, service, job):
                        self.service = service
                        self.job = int(job)
                    def status(self, output_parameters=None):
                        return {"job": self.job, "status": "finished", "service": self.service.name}
                    def cancel(self, wait=True, force=False):
                        self._cancelled = True

                class Service:
                    def __init__(self, client, name):
                        self._client = client
                        self.name = name
                    def info(self):
                        return {"name": self.name, "service": self.name}
                    def predict(self, data, input_parameters=None, mllib_parameters=None, output_parameters=None):
                        return {"predictions": [{"classes": [{"cat": "dog", "prob": 0.9}]}], "data": data}
                    def train(self, data, input_parameters=None, mllib_parameters=None, output_parameters=None, asynchronous=False):
                        if asynchronous:
                            return TrainingJob(self, 7)
                        return {"status": "finished"}
                    def delete(self, clear=None):
                        self._client.deleted.append((self.name, clear))
                        log_path = os.environ.get("DEEPDETECT_STUB_LOG")
                        if log_path:
                            with open(log_path, "a", encoding="utf-8") as handle:
                                handle.write(json.dumps([self.name, clear]) + "\\n")

                class DeepDetect:
                    def __init__(self):
                        self.services = {}
                        self.deleted = []
                        self.build_info = {"cpu": True, "cuda": False}
                    def info(self):
                        return {"method": "/info", "version": "0.1", "services": sorted(self.services)}
                    def service(self, name):
                        if name not in self.services:
                            raise DeepDetectError(404, 1001, "service not found", {"status": {"code": 404, "dd_msg": "service not found"}})
                        return self.services[name]
                    def create_service(self, name, *, model, mllib, input_parameters, mllib_parameters=None, output_parameters=None, service_type="supervised", description=None):
                        service = Service(self, name)
                        self.services[name] = service
                        return service
                """
            ).lstrip(),
            encoding="utf-8",
        )
        port = free_port()
        delete_log = self.root / "stub-delete-log.jsonl"
        delete_log.unlink(missing_ok=True)
        env = {
            **os.environ,
            "PYTHONPATH": str(stub_dir),
            "DEEPDETECT_STUB_LOG": str(delete_log),
        }
        proc = subprocess.Popen(
            [
                self.python,
                str(self.paths["deepdetect-httpd.py"]),
                "--host",
                "127.0.0.1",
                "--port",
                str(port),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        try:
            base = f"http://127.0.0.1:{port}"
            deadline = time.time() + 10
            while time.time() < deadline:
                try:
                    with urllib.request.urlopen(f"{base}/health", timeout=1) as resp:
                        if resp.status == 200:
                            break
                except (urllib.error.URLError, ConnectionError):
                    time.sleep(0.1)
            else:
                self.fail(
                    f"server did not start: {proc.stderr.read() if proc.poll() is not None else ''}"
                )

            def call(method, path, body=None, expected=200):
                data = None if body is None else json.dumps(body).encode()
                req = urllib.request.Request(
                    base + path,
                    data=data,
                    method=method,
                    headers={"Content-Type": "application/json"},
                )
                try:
                    with urllib.request.urlopen(req, timeout=5) as resp:
                        code = resp.status
                        payload = json.loads(resp.read().decode())
                except urllib.error.HTTPError as error:
                    code = error.code
                    payload = json.loads(error.read().decode())
                self.assertEqual(code, expected, payload)
                return payload

            health = call("GET", "/health")
            self.assertEqual(health["body"], {"status": "ok"})
            info = call("GET", "/info")
            self.assertEqual(info["status"]["code"], 200)
            self.assertEqual(info["head"]["method"], "/info")
            created = call(
                "PUT",
                "/services/img",
                {
                    "model": {"repository": "/models/img"},
                    "mllib": "torch",
                    "parameters": {
                        "input": {"connector": "image"},
                        "mllib": {"template": "resnet18"},
                    },
                },
                expected=201,
            )
            self.assertEqual(created["status"]["code"], 201)
            service = call("GET", "/services/img")
            self.assertEqual(service["body"]["name"], "img")
            prediction = call(
                "POST",
                "/predict",
                {
                    "service": "img",
                    "data": ["a.jpg"],
                    "parameters": {"output": {"best": 1}},
                },
            )
            self.assertEqual(prediction["body"]["data"], ["a.jpg"])
            train = call(
                "POST",
                "/train",
                {"service": "img", "data": ["a"], "async": True},
                expected=201,
            )
            self.assertEqual(train["head"]["job"], 7)
            job = call("GET", "/train?service=img&job=7")
            self.assertEqual(job["body"]["status"], "finished")
            call("DELETE", "/train", {"service": "img", "job": 7})
            call("DELETE", "/services/img", {"clear": "mem"})
            call("DELETE", "/services/img?clear=full")
            call("DELETE", "/services/img?clear=full", {"clear": "mem"})
            self.assertEqual(
                [
                    json.loads(line)
                    for line in delete_log.read_text(encoding="utf-8").splitlines()
                ],
                [["img", "mem"], ["img", "full"], ["img", "mem"]],
            )
            missing = call("GET", "/services/nope", expected=404)
            self.assertEqual(missing["status"]["code"], 404)
            bad = call("PUT", "/services/img", {"parameters": {}}, expected=400)
            self.assertEqual(bad["status"]["code"], 400)
            not_found = call("GET", "/nope", expected=404)
            self.assertEqual(not_found["status"]["code"], 404)

            def read_response(reader):
                status_line = reader.readline()
                headers = {}
                while True:
                    line = reader.readline()
                    if line in (b"\r\n", b"\n", b""):
                        break
                    key, value = line.split(b":", 1)
                    headers[key.strip().lower()] = value.strip()
                body = reader.read(int(headers.get(b"content-length", b"0")))
                return status_line, headers, body

            # A clean HTTP/1.1 connection stays reusable across requests.
            with socket.create_connection(("127.0.0.1", port), timeout=5) as conn:
                reader = conn.makefile("rb")
                for _ in range(2):
                    conn.sendall(b"GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n")
                    status_line, headers, body = read_response(reader)
                    self.assertIn(b" 200 ", status_line)
                    self.assertEqual(json.loads(body)["body"], {"status": "ok"})
                    self.assertNotIn(b"close", headers.get(b"connection", b"").lower())

            def assert_rejected_body_closes(
                method,
                path,
                *,
                expected_status,
                body=b"{}\n",
                headers=None,
                send_body=True,
            ):
                extra_headers = b""
                if headers is None:
                    extra_headers = f"Content-Length: {len(body)}\r\n".encode()
                else:
                    for key, value in headers.items():
                        extra_headers += f"{key}: {value}\r\n".encode()
                request = (
                    f"{method} {path} HTTP/1.1\r\nHost: localhost\r\n".encode()
                    + extra_headers
                    + b"\r\n"
                    + (body if send_body else b"")
                )
                with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
                    sock.sendall(request)
                    reader = sock.makefile("rb")
                    status_line, resp_headers, _resp_body = read_response(reader)
                    self.assertTrue(
                        status_line.startswith(f"HTTP/1.1 {expected_status} ".encode()),
                        status_line,
                    )
                    self.assertEqual(
                        resp_headers.get(b"connection", b"").lower(), b"close"
                    )
                    sock.settimeout(2)
                    trailing = reader.read(4096)
                    self.assertEqual(
                        trailing, b"", f"server did not close: {trailing!r}"
                    )

            assert_rejected_body_closes("GET", "/unknown", expected_status=404)
            assert_rejected_body_closes("PUT", "/unknown", expected_status=404)
            assert_rejected_body_closes("DELETE", "/unknown", expected_status=404)
            assert_rejected_body_closes(
                "PUT", "/services/bad/name", expected_status=400
            )
            assert_rejected_body_closes(
                "PUT",
                "/services/img",
                expected_status=400,
                body=b"",
                headers={"Content-Length": str(256 * 1024 * 1024 + 1)},
                send_body=False,
            )
            assert_rejected_body_closes(
                "PUT",
                "/services/img",
                expected_status=400,
                body=b"{}\n",
                headers={"Content-Length": "not-a-number"},
            )
            delete_count = len(delete_log.read_text(encoding="utf-8").splitlines())
            assert_rejected_body_closes(
                "DELETE",
                "/services/img",
                expected_status=400,
                body=b'1a\r\n{"clear":"full"}\r\n0\r\n\r\n',
                headers={"Transfer-Encoding": "chunked"},
            )
            assert_rejected_body_closes(
                "PUT",
                "/services/img",
                expected_status=400,
                body=b"2\r\n{}\r\n0\r\n\r\n",
                headers={"Transfer-Encoding": "chunked"},
            )
            assert_rejected_body_closes(
                "POST",
                "/predict",
                expected_status=400,
                body=b"0\r\n\r\n",
                headers={"Transfer-Encoding": "chunked"},
            )
            self.assertEqual(
                len(delete_log.read_text(encoding="utf-8").splitlines()),
                delete_count,
                "chunked DELETE mutated service state",
            )
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


class TestDeepdetectStandaloneRelocation(unittest.TestCase):
    BAKED = "/opt/brew/opt/deepdetect"

    def _write_libexec_files(self, libexec: Path, baked: str = BAKED) -> None:
        common = heredoc("DCOMMON").replace("__LIBEXEC__", f"{baked}/libexec")
        boot = heredoc("DBOOT").replace("__LIBEXEC__", f"{baked}/libexec")
        setup = heredoc("DSETUP").replace("__LIBEXEC__", f"{baked}/libexec")
        cli = heredoc("DCLI").replace("__LIBEXEC__", f"{baked}/libexec")
        serve = heredoc("DSERVE").replace("__LIBEXEC__", f"{baked}/libexec")
        version = (
            f"DEEPDETECT_VERSION={VERSION}\n"
            f"DEEPDETECT_WHEEL_URI=https://example.invalid/wheel.whl\n"
            f"DEEPDETECT_WHEEL_SHA256={WHEEL_SHA256}\n"
            "DEEPDETECT_TORCH_VERSION=2.12.1\n"
            "DEEPDETECT_TORCHVISION_VERSION=0.27.1\n"
            "DEEPDETECT_TORCH_INDEX_URL=https://download.pytorch.org/whl/cpu\n"
            "DEEPDETECT_WHEEL_INDEX_URL=https://www.deepdetect.com/download/wheels/simple\n"
            "DEEPDETECT_RUNTIME_ID=runtime-id-test\n"
            f'DEEPDETECT_PYTHON="{baked}/opt/python@3.12/bin/python3.12"\n'
            f'DEEPDETECT_UV="{baked}/opt/uv/bin/uv"\n'
            f'DEEPDETECT_VAR_ROOT="${{DEEPDETECT_VAR:-{baked}/var/deepdetect}}"\n'
            'if [[ "$DEEPDETECT_VAR_ROOT" == /* ]]; then\n'
            '  DEEPDETECT_VAR_ROOT="$(realpath -m -- "$DEEPDETECT_VAR_ROOT")"\n'
            "fi\n"
            'DEEPDETECT_HOST="${DEEPDETECT_HOST:-127.0.0.1}"\n'
            'DEEPDETECT_PORT="${DEEPDETECT_PORT:-18144}"\n'
        )
        files = {
            "deepdetect-common.sh": common,
            "deepdetect-bootstrap": boot,
            "deepdetect-setup": setup,
            "deepdetect": cli,
            "deepdetect-serve": serve,
            "deepdetect-httpd.py": heredoc("DPY"),
            "deepdetect-version": version,
        }
        for name, body in files.items():
            path = libexec / name
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)

    def _build(self, keg: Path, out: Path, env_extra: dict | None = None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [
                "bash",
                str(BUILD),
                "--package",
                "deepdetect",
                "--version",
                VERSION,
                "--input-dir",
                str(keg),
                "--out-dir",
                str(out),
                "--script-only",
                "--dry-run",
            ],
            capture_output=True,
            text=True,
            env=env,
        )

    def _extract(self, tarball: Path, extract: Path) -> None:
        compressed = subprocess.run(
            ["zstd", "-dq", "-c", str(tarball)], capture_output=True
        )
        self.assertEqual(
            compressed.returncode,
            0,
            compressed.stderr.decode(errors="replace"),
        )
        untar = subprocess.run(
            ["tar", "-xf", "-", "-C", str(extract)],
            input=compressed.stdout,
            capture_output=True,
        )
        self.assertEqual(untar.returncode, 0, untar.stderr.decode(errors="replace"))

    def _assert_relocated(self, extract: Path, tmpdir: Path) -> None:
        relocated_version = (extract / "libexec" / "deepdetect-version").read_text(
            encoding="utf-8"
        )
        self.assertNotIn("/opt/brew", relocated_version)
        self.assertIn('DEEPDETECT_PYTHON="python3.12"', relocated_version)
        self.assertIn('DEEPDETECT_UV="uv"', relocated_version)
        self.assertIn("DEEPDETECT_PACKAGE_ROOT", relocated_version)
        self.assertIn("$DEEPDETECT_PACKAGE_ROOT/var/deepdetect", relocated_version)
        for name in (
            "deepdetect-common.sh",
            "deepdetect-bootstrap",
            "deepdetect-setup",
            "deepdetect",
            "deepdetect-serve",
        ):
            text = (extract / "libexec" / name).read_text(encoding="utf-8")
            self.assertNotIn("/opt/brew", text, name)
            self.assertNotIn("/home/linuxbrew", text, name)
        # Version/help answer without Python or network after relocation.
        env = {"PATH": f"{self._fake_python(tmpdir)}:/usr/bin:/bin"}
        version_out = subprocess.run(
            [str(extract / "bin" / "deepdetect"), "--version"],
            capture_output=True,
            text=True,
            env={**env, "DEEPDETECT_NO_BOOTSTRAP": "1"},
        )
        self.assertEqual(version_out.returncode, 0, version_out.stderr)
        self.assertIn(f"deepdetect {VERSION}", version_out.stdout)
        status = subprocess.run(
            [str(extract / "bin" / "deepdetect-setup"), "--status", "--json"],
            capture_output=True,
            text=True,
            env={
                **env,
                "DEEPDETECT_NO_BOOTSTRAP": "1",
                "DEEPDETECT_VAR": str(tmpdir / "var"),
            },
        )
        self.assertEqual(status.returncode, 0, status.stderr)
        payload = json.loads(status.stdout)
        self.assertFalse(payload["ready"])
        self.assertEqual(payload["state"], str(tmpdir / "var" / "cpu"))

    def _write_keg(self, keg: Path) -> None:
        (keg / "bin").mkdir(parents=True)
        (keg / "libexec").mkdir()
        # Simulate the Homebrew keg installed by Formula/deepdetect.rb.
        self._write_libexec_files(keg / "libexec")
        for name in ("deepdetect", "deepdetect-serve", "deepdetect-setup"):
            (keg / "bin" / name).symlink_to(f"../libexec/{name}")

    def test_relocate_deepdetect_wrappers_and_version(self) -> None:
        if ZSTD is None or shutil.which("tar") is None:
            self.skipTest("zstd/tar required")
        with tempfile.TemporaryDirectory() as tmp:
            tmpdir = Path(tmp)
            keg = tmpdir / "keg"
            self._write_keg(keg)
            out = tmpdir / "out"
            result = self._build(keg, out)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            tarball = out / f"deepdetect-{VERSION}-linux-x86_64.tar.zst"
            self.assertTrue(tarball.is_file())
            extract = tmpdir / "extract"
            extract.mkdir()
            self._extract(tarball, extract)
            self._assert_relocated(extract, tmpdir)

    def test_relocate_deepdetect_spaced_tmpdir(self) -> None:
        if ZSTD is None or shutil.which("tar") is None:
            self.skipTest("zstd/tar required")
        with tempfile.TemporaryDirectory() as tmp:
            tmpdir = Path(tmp) / "path with spaces"
            tmpdir.mkdir()
            tmp = tmpdir / "tmp dir with spaces"
            tmp.mkdir()
            keg = tmpdir / "keg dir"
            self._write_keg(keg)
            out = tmpdir / "out dir"
            result = self._build(keg, out, env_extra={"TMPDIR": str(tmp)})
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            tarball = out / f"deepdetect-{VERSION}-linux-x86_64.tar.zst"
            self.assertTrue(tarball.is_file())
            extract = tmpdir / "extract dir"
            extract.mkdir()
            self._extract(tarball, extract)
            self._assert_relocated(extract, tmpdir)

    def test_relocate_deepdetect_symlinked_libexec_preserves_source(self) -> None:
        if ZSTD is None or shutil.which("tar") is None:
            self.skipTest("zstd/tar required")
        for label, read_only in (("writable", False), ("readonly", True)):
            with self.subTest(label), tempfile.TemporaryDirectory() as tmp:
                tmpdir = Path(tmp)
                keg = tmpdir / "keg"
                (keg / "bin").mkdir(parents=True)
                real_libexec = keg / "share" / "libexec"
                real_libexec.mkdir(parents=True)
                self._write_libexec_files(real_libexec)
                if read_only:
                    for path in real_libexec.iterdir():
                        path.chmod(0o555)
                    real_libexec.chmod(0o555)
                original_dir_mode = stat.S_IMODE(real_libexec.stat().st_mode)
                originals = {
                    path.name: (
                        path.read_bytes(),
                        stat.S_IMODE(path.stat().st_mode),
                    )
                    for path in real_libexec.iterdir()
                }
                (keg / "libexec").symlink_to(real_libexec, target_is_directory=True)
                for name in ("deepdetect", "deepdetect-serve", "deepdetect-setup"):
                    (keg / "bin" / name).symlink_to(f"../libexec/{name}")
                try:
                    out = tmpdir / "out"
                    result = self._build(keg, out)
                    self.assertEqual(
                        result.returncode, 0, result.stderr + result.stdout
                    )
                    self.assertEqual(
                        stat.S_IMODE(real_libexec.stat().st_mode),
                        original_dir_mode,
                    )
                    for name, (data, mode) in originals.items():
                        path = real_libexec / name
                        self.assertEqual(path.read_bytes(), data, name)
                        self.assertEqual(stat.S_IMODE(path.stat().st_mode), mode, name)
                    tarball = out / f"deepdetect-{VERSION}-linux-x86_64.tar.zst"
                    extract = tmpdir / "extract"
                    extract.mkdir()
                    self._extract(tarball, extract)
                    self._assert_relocated(extract, tmpdir)
                finally:
                    real_libexec.chmod(0o755)
                    for path in real_libexec.iterdir():
                        path.chmod(0o644)

    @staticmethod
    def _fake_python(tmpdir: Path) -> str:
        bindir = tmpdir / "pathbin"
        bindir.mkdir(exist_ok=True)
        python = shutil.which("python3.12") or shutil.which("python3")
        if python is None:
            raise unittest.SkipTest("python3 required")
        link = bindir / "python3.12"
        if not link.exists():
            link.symlink_to(python)
        return str(bindir)


if __name__ == "__main__":
    unittest.main()
