"""Regression tests for the proxmenux standalone package registration.

Covers the tap-side contract for issue Heretek-AI/ProxmoxVE#521:
  * Formula/proxmenux.rb pins upstream MacRimi/ProxMenux v1.2.9 with the
    verified source tarball sha256, builds the Monitor from source, patches
    the hardcoded port/host and state paths, and declares the expected
    runtime/build dependencies;
  * port 18111 is registered consistently across the formula service, the
    launcher default and scripts/port_registry.json, and is unique;
  * pkg/packages.json, .github/upstream-pins.json and
    .github/validation-specs.json register the package consistently;
  * the script-only lists in the composite action and standalone workflow
    include proxmenux, and build-standalone.sh relocates the launcher's
    baked python/var/tools paths;
  * the embedded Python path-rewrite helper transforms plain strings and
    f-strings to PROXMENUX_BASE while leaving docstrings untouched;
  * the README carries a manual ### proxmenux section.

Stdlib-only; subprocess runs bash/python3 where available.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
FORMULA = REPO_ROOT / "Formula" / "proxmenux.rb"
BUILD = REPO_ROOT / "pkg" / "build-standalone.sh"
PACKAGES = REPO_ROOT / "pkg" / "packages.json"
PINS = REPO_ROOT / ".github" / "upstream-pins.json"
SPECS = REPO_ROOT / ".github" / "validation-specs.json"
PORTS = REPO_ROOT / "scripts" / "port_registry.json"
ACTION = REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
README = REPO_ROOT / "README.md"
ZSTD = shutil.which("zstd")


def run(cmd, **kwargs):
    kwargs.setdefault("encoding", "utf-8")
    kwargs.setdefault("errors", "replace")
    return subprocess.run(cmd, capture_output=True, text=True, check=False, **kwargs)


class ProxmenuxRegistrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.formula = FORMULA.read_text(encoding="utf-8")
        cls.packages = json.loads(PACKAGES.read_text(encoding="utf-8"))
        cls.pins = json.loads(PINS.read_text(encoding="utf-8"))
        cls.specs = json.loads(SPECS.read_text(encoding="utf-8"))
        cls.ports = json.loads(PORTS.read_text(encoding="utf-8"))
        cls.action = ACTION.read_text(encoding="utf-8")
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")
        cls.builder = BUILD.read_text(encoding="utf-8")

    def test_formula_pins_verified_upstream_source(self) -> None:
        self.assertIn(
            'url "https://github.com/MacRimi/ProxMenux/archive/refs/tags/v1.2.9.tar.gz"',
            self.formula,
        )
        self.assertIn(
            'sha256 "593a91aaca7dffcc1eb5e96c8ec2d44c6508fa4c4580e3a0931c28a69f195836"',
            self.formula,
        )
        self.assertIn('license "GPL-3.0-only"', self.formula)
        self.assertIn("depends_on :linux", self.formula)
        self.assertIn('depends_on "python@3.13"', self.formula)
        self.assertIn('depends_on "node" => :build', self.formula)
        self.assertIn('depends_on "uv" => :build', self.formula)
        self.assertIn('depends_on "patchelf" => :build', self.formula)
        self.assertIn('depends_on "zlib-ng-compat"', self.formula)
        for tool in ("borgbackup", "ipmitool", "lm-sensors", "nut"):
            self.assertIn(f'depends_on "{tool}"', self.formula)
        # Monitor built from source, not by repacking the checked-in AppImage.
        self.assertIn("npm", self.formula)
        self.assertIn('system "npm", "run", "export"', self.formula)
        self.assertIn("uv", self.formula)
        self.assertIn("Flask==3.1.3", self.formula)
        self.assertIn("gevent==26.8.0", self.formula)
        self.assertIn("cryptography==50.0.2", self.formula)
        self.assertIn("pillow==12.3.0", self.formula)
        # Hardcoded upstream binds and paths are patched.
        self.assertIn("host='::', port=8008", self.formula)
        self.assertIn("PROXMENUX_MONITOR_HOST", self.formula)
        self.assertIn("PROXMENUX_MONITOR_PORT", self.formula)
        self.assertIn("/usr/local/share/proxmenux", self.formula)
        self.assertIn("PROXMENUX_BASE", self.formula)
        self.assertIn("sitecustomize.py", self.formula)
        self.assertIn("relocate_proxmenux", self.formula)
        # Honest caveats: scope, loopback/TLS, setup code, update policy.
        self.assertIn("Proxmox VE host", self.formula)
        self.assertIn("plain HTTP", self.formula)
        self.assertIn("monitor-setup-code", self.formula)
        self.assertIn("brew upgrade proxmenux", self.formula)
        self.assertIn("GPL-3.0", self.formula)

    def test_port_registry_formula_and_launcher_agree(self) -> None:
        service = self.ports["services"]["proxmenux"]
        self.assertEqual(int(service["port"]), 18111)
        self.assertIs(service["configurable"], True)
        self.assertIn("PROXMENUX_MONITOR_HOST=127.0.0.1", service["notes"])
        self.assertIn("8008", service["notes"])
        self.assertIn('PROXMENUX_MONITOR_PORT: "18111"', self.formula)
        self.assertIn('PROXMENUX_MONITOR_PORT_DEFAULT="18111"', self.formula)
        self.assertIn("127.0.0.1:18111", self.formula)
        for name, cfg in self.ports["services"].items():
            if name != "proxmenux":
                self.assertNotEqual(int(cfg["port"]), 18111, name)

    def test_packages_pins_specs_and_workflow_registration(self) -> None:
        entry = self.packages["packages"]["proxmenux"]
        self.assertEqual(entry["formula"], "proxmenux")
        self.assertEqual(entry["repo"], "MacRimi/ProxMenux")
        self.assertEqual(entry["version"], "1.2.9")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/proxmenux"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_proxmenux", entry["note"])
        self.assertIn("18111", entry["note"])
        self.assertIn("python3.13", entry["note"])
        self.assertIn("Proxmox VE host", entry["note"])

        pin = self.pins["packages"]["proxmenux"]
        self.assertEqual(pin["formula"], "proxmenux")
        self.assertEqual(pin["repo"], "MacRimi/ProxMenux")
        self.assertEqual(pin["branch"], "main")
        self.assertEqual(pin["track"], "release")
        self.assertGreater(int(pin["timeout_minutes"]), 0)
        # formula_sha256 must match the current formula bytes.
        self.assertEqual(
            pin["formula_sha256"],
            hashlib.sha256(FORMULA.read_bytes()).hexdigest(),
        )
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["backend"], "cpu")
        self.assertEqual(pin["variants"]["cpu"]["runner"], "hosted-linux")
        self.assertEqual(pin["variants"]["cpu"]["bottle_tag"], "x86_64_linux")
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")

        spec = self.specs["formulas"]["proxmenux"]
        self.assertEqual(spec["binaries"], ["bin/proxmenux"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/proxmenux", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/proxmenux", "--help"])

        self.assertIn("- proxmenux", self.workflow)
        self.assertIn("proxmenux", self.action)
        self.assertRegex(re.sub(r"[ \t]+", " ", self.action), '(?m)^(?=[^\\n]*(?<![A-Za-z0-9_.-])kyojin(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])whishper(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])bluesky\\-pds(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])cal\\-com(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])openregex(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])peergos(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])gamevault(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])nutify(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])phanpy(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])mermaid\\-live\\-editor(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])inbox\\-zero(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])claper(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])proxmenux(?![A-Za-z0-9_.-]))\\s*if \\[ "\\$\\{PACKAGE\\}" = "[^"]+" \\].*; then\\s+extra_args\\+=\\(--script-only\\)')
        case_line = re.search('(?m)^(?=[^\\n]*(?<![A-Za-z0-9_.-])kyojin(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])whishper(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])bluesky\\-pds(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])cal\\-com(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])openregex(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])peergos(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])gamevault(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])nutify(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])phanpy(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])mermaid\\-live\\-editor(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])inbox\\-zero(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])claper(?![A-Za-z0-9_.-]))(?=[^\\n]*(?<![A-Za-z0-9_.-])proxmenux(?![A-Za-z0-9_.-]))[^\\n]*\\)\\s*script_only=1', self.workflow)
        self.assertIsNotNone(case_line)
        self.assertRegex(self.builder, r"(?m)^relocate_proxmenux\s*$")
        self.assertIn("relocate_proxmenux()", self.builder)

    def test_readme_manual_section(self) -> None:
        text = README.read_text(encoding="utf-8")
        self.assertIn("| [`proxmenux`](#proxmenux) |", text)
        self.assertIn("\n### proxmenux\n", text)
        start = text.index("\n### proxmenux\n")
        end = text.find("\n### ", start + 5)
        section = text[start:end]
        self.assertIn("MacRimi/ProxMenux", section)
        self.assertIn("127.0.0.1:18111", section)
        self.assertIn("proxmenux-1.2.9-linux-x86_64.tar.zst", section)
        self.assertIn("relocate_proxmenux", section)
        self.assertIn("python3.13", section)
        self.assertIn("monitor-setup-code", section)
        self.assertIn("GPL-3.0", section)
        self.assertIn("Proxmox VE host", section)

    def test_embedded_path_patch_helper_rewrites_python(self) -> None:
        match = re.search(
            r"path_patch\.write <<~'PYTHON_PATCH'\n(.*?)\n    PYTHON_PATCH\n",
            self.formula,
            re.S,
        )
        self.assertIsNotNone(match)
        script = textwrap.dedent(match.group(1))
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            sample = root / "sample.py"
            sample.write_text(
                '"""Docstring /usr/local/share/proxmenux stays prose."""\n'
                'A = "/usr/local/share/proxmenux/config.json"\n'
                'B = "/var/log/proxmenux/scripts"\n'
                'L = "/var/lib/proxmenux/backup-jobs"\n'
                'E = "/etc/proxmenux/apps"\n'
                'R = "/run/proxmenux/oci"\n'
                'V = "/var/run/proxmenux-update"\n'
                'NAME = "disk"\n'
                'C = f"/usr/local/share/proxmenux/oci/{NAME}"\n'
                'D = "prefix /var/log/proxmenux/oci/1.log suffix"\n',
                encoding="utf-8",
            )
            helper = root / "helper.py"
            helper.write_text(script, encoding="utf-8")
            result = run([sys.executable, str(helper), str(root)])
            self.assertEqual(result.returncode, 0, result.stderr)
            transformed = sample.read_text(encoding="utf-8")
            compile(transformed, str(sample), "exec")
            # Docstring untouched.
            self.assertIn(
                '"""Docstring /usr/local/share/proxmenux stays prose."""', transformed
            )
            self.assertNotIn('"/usr/local/share/proxmenux/config.json"', transformed)
            namespace = {}
            exec(
                "import builtins\nbuiltins.PROXMENUX_BASE='/state/root'\n"
                + transformed,
                namespace,
            )
            self.assertEqual(namespace["A"], "/state/root/config.json")
            self.assertEqual(namespace["B"], "/state/root/logs/proxmenux/scripts")
            self.assertEqual(namespace["L"], "/state/root/state/proxmenux/backup-jobs")
            self.assertEqual(namespace["E"], "/state/root/etc/proxmenux/apps")
            self.assertEqual(namespace["R"], "/state/root/run/proxmenux/oci")
            self.assertEqual(namespace["V"], "/state/root/run/proxmenux-update")
            self.assertEqual(namespace["C"], "/state/root/oci/disk")
            self.assertEqual(
                namespace["D"], "prefix /state/root/logs/proxmenux/oci/1.log suffix"
            )

    @unittest.skipUnless(ZSTD, "needs zstd")
    def test_relocate_proxmenux_standalone_launcher(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "proxmenux"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'PROXMENUX_VERSION="1.2.9"\n'
                'PROXMENUX_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'PROXMENUX_VAR_DEFAULT="/opt/brew/var/proxmenux"\n'
                'PROXMENUX_EXTRA_PATH="/opt/brew/opt/borgbackup/bin:/opt/brew/opt/nut/bin"\n'
                'PROXMENUX_MONITOR_HOST_DEFAULT="127.0.0.1"\n'
                'PROXMENUX_MONITOR_PORT_DEFAULT="18111"\n'
                'case "${1:-}" in --version) printf "proxmenux %s\\n" "$PROXMENUX_VERSION"; exit 0 ;; esac\n'
                'printf "%s\\n" "$PROXMENUX_PYTHON" "$PROXMENUX_VAR_DEFAULT" "$PROXMENUX_EXTRA_PATH"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "libexec" / "proxmenux-app").mkdir()
            (prefix / "libexec" / "proxmenux-app" / "version.txt").write_text(
                "1.2.9\n", encoding="utf-8"
            )
            (prefix / "bin" / "proxmenux").symlink_to(launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "proxmenux",
                    "--version",
                    "1.2.9",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted"
            relocated = (extracted / "libexec" / "proxmenux").read_text(
                encoding="utf-8"
            )
            self.assertIn('PROXMENUX_PYTHON="python3.13"', relocated)
            self.assertIn(
                'PROXMENUX_VAR_DEFAULT="${PROXMENUX_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/proxmenux}"',
                relocated,
            )
            self.assertIn('PROXMENUX_EXTRA_PATH=""', relocated)
            self.assertNotIn("/opt/brew", relocated)
            # Launcher self-locates and still answers --version.
            version = run([str(extracted / "bin" / "proxmenux"), "--version"])
            self.assertEqual(version.returncode, 0, version.stderr)
            self.assertIn("proxmenux 1.2.9", version.stdout)


if __name__ == "__main__":
    unittest.main()
