#!/usr/bin/env python3
"""Behavioral tests for the adsb-feeder-image text-keg launcher and sync helper.

Extracts the generated shell launcher and Python sync helper from
Formula/adsb-feeder-image.rb (so the tests exercise the same text the
formula writes) and runs them against a temporary keg/package layout.
Stdlib-only; requires bash and python3.
"""

from __future__ import annotations

import importlib.util
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
FORMULA = (REPO_ROOT / "Formula" / "adsb-feeder-image.rb").read_text(encoding="utf-8")


def extract_heredoc(delimiter: str) -> str:
    pattern = re.compile(
        r"\.write <<~'"
        + re.escape(delimiter)
        + r"'\n(.*?)\n    "
        + re.escape(delimiter)
        + r"\n",
        re.DOTALL,
    )
    match = pattern.search(FORMULA)
    if not match:
        raise AssertionError(f"formula heredoc {delimiter} not found")
    return textwrap.dedent(match.group(1)) + "\n"


def make_launcher(version: str = "3.0.16", python_bin: str = "python3") -> str:
    script = extract_heredoc("EOS")
    return (
        script.replace("__VERSION__", version)
        .replace("__PYTHON__", python_bin)
        .replace("__VAR_DEFAULT__", "/tmp/unused-var-default")
    )


class AdsbFeederImageRuntimeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("bash") is None or shutil.which("python3") is None:
            raise unittest.SkipTest("requires bash and python3")
        cls.sync_helper = extract_heredoc("SYNC")
        cls.launcher = make_launcher()

    def build_layout(self, root: Path) -> Path:
        pkg = root / "pkg"
        libexec = pkg / "libexec"
        app_root = libexec / "adsb-root"
        (app_root / "adsb-setup" / "utils").mkdir(parents=True)
        (app_root / "adsb-setup" / "app.py").write_text(
            'host="0.0.0.0", port=self._d.env_by_tags("webport").valueint\n'
        )
        (app_root / "adsb-setup" / "utils" / "paths.py").write_text(
            "BASE = '/opt/adsb'\n"
        )
        (app_root / "docker.image.versions").write_text(
            "ULTRAFEEDER_CONTAINER=ghcr.io/sdr-enthusiasts/docker-adsb-ultrafeeder:latest\n"
        )
        (app_root / "alpha.yml").write_text("services: {}\n")
        (app_root / "scripts").mkdir()
        (app_root / "scripts" / "helper.sh").write_text("#!/bin/bash\necho v1\n")
        (app_root / "extras").mkdir()
        (app_root / "extras" / "adsb-temperature.default").write_text("PIN=4\n")
        (app_root / "hfdlobserver" / "compose").mkdir(parents=True)
        (app_root / "hfdlobserver" / "compose" / "settings.yaml").write_text("sample\n")
        (app_root / "state").mkdir()
        (app_root / "state" / ".placeholder").write_text("")
        (libexec / "site-packages").mkdir()
        (libexec / "adsb-feeder-image-sync.py").write_text(self.sync_helper)
        (libexec / "adsb-feeder-image").write_text(self.launcher)
        (libexec / "adsb-feeder-image").chmod(0o755)
        (pkg / "share" / "adsb-feeder-image").mkdir(parents=True)
        (pkg / "share" / "adsb-feeder-image" / "env.sample").write_text(
            "# sample\n"
            "ULTRAFEEDER_CONTAINER=ghcr.io/sdr-enthusiasts/docker-adsb-ultrafeeder:latest\n"
            "_ADSBIM_BASE_VERSION=0.0.0\n"
            "_ADSBIM_CONTAINER_VERSION=0.0.0\n"
            "AF_WEBPORT=18003\n"
            "AF_APP_INIT_DONE=True\n"
        )
        (pkg / "bin").mkdir()
        (pkg / "bin" / "adsb-feeder-image").symlink_to(libexec / "adsb-feeder-image")
        return pkg

    def run_cmd(self, cmd, env=None):
        return subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            env=env,
            timeout=60,
        )

    def test_launcher_syntax_and_version_help(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = self.build_layout(Path(tmp))
            syntax = self.run_cmd(
                ["bash", "-n", str(pkg / "libexec" / "adsb-feeder-image")]
            )
            self.assertEqual(syntax.returncode, 0, syntax.stderr)
            version = self.run_cmd(
                [str(pkg / "bin" / "adsb-feeder-image"), "--version"]
            )
            self.assertEqual(version.returncode, 0, version.stderr)
            self.assertEqual(
                version.stdout.strip(),
                "adsb-feeder-image 3.0.16 (upstream v3.0.16 setup stack)",
            )
            help_out = self.run_cmd([str(pkg / "bin" / "adsb-feeder-image"), "--help"])
            self.assertEqual(help_out.returncode, 0, help_out.stderr)
            self.assertIn("Usage: adsb-feeder-image", help_out.stdout)
            self.assertIn("--prepare", help_out.stdout)

    def test_launcher_prepare_syncs_then_preserves_config(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pkg = self.build_layout(root)
            base = root / "runtime"
            launcher = str(pkg / "bin" / "adsb-feeder-image")
            env = {
                "PATH": "/usr/local/bin:/usr/bin:/bin",
                "ADSB_FEEDER_IMAGE_BASE": str(base),
                "ADSB_FEEDER_IMAGE_PORT": "18103",
            }
            first = self.run_cmd([launcher, "--prepare"], env=env)
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(first.stdout.strip(), str(base))
            self.assertTrue((base / "adsb-setup" / "app.py").is_file())
            self.assertEqual((base / "adsb.im.version").read_text().strip(), "3.0.16")
            self.assertTrue((base / "app.adsb.feeder.image").is_file())
            self.assertEqual(
                (base / "adsb.im.previous-version").read_text().strip(), "app-install"
            )
            # Top-level yml templates move into config (upstream app mode)
            self.assertTrue((base / "config" / "alpha.yml").is_file())
            self.assertFalse((base / "alpha.yml").exists())
            env_file = base / "config" / ".env"
            text = env_file.read_text()
            self.assertIn("AF_WEBPORT=18103", text)
            self.assertIn("_ADSBIM_BASE_VERSION=3.0.16", text)
            self.assertIn("_ADSBIM_CONTAINER_VERSION=3.0.16", text)
            self.assertIn("AF_APP_INIT_DONE=True", text)
            self.assertEqual(env_file.stat().st_mode & 0o777, 0o600)

            # Operator edits and generated files survive a later sync; new
            # program files from an upgraded keg are refreshed.
            env_file.write_text("CUSTOM=keep\n")
            (base / "config" / "config.json").write_text('{"secret": "keep"}\n')
            (base / "config" / "alpha.yml").write_text("edited: true\n")
            (base / "extras" / "adsb-temperature.default").write_text("PIN=9\n")
            (base / "hfdlobserver" / "compose" / "settings.yaml").write_text("custom\n")
            (base / "scripts" / "helper.sh").write_text("#!/bin/bash\necho old\n")

            app_root = pkg / "libexec" / "adsb-root"
            (app_root / "scripts" / "helper.sh").write_text("#!/bin/bash\necho v2\n")
            second = self.run_cmd([launcher, "--prepare"], env=env)
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertEqual(env_file.read_text(), "CUSTOM=keep\n")
            self.assertEqual(
                (base / "config" / "config.json").read_text(),
                '{"secret": "keep"}\n',
            )
            self.assertEqual(
                (base / "config" / "alpha.yml").read_text(), "edited: true\n"
            )
            self.assertEqual(
                (base / "extras" / "adsb-temperature.default").read_text(),
                "PIN=9\n",
            )
            self.assertEqual(
                (base / "hfdlobserver" / "compose" / "settings.yaml").read_text(),
                "custom\n",
            )
            self.assertIn("echo v2", (base / "scripts" / "helper.sh").read_text())

    def test_launcher_rejects_invalid_bind_and_unsafe_base(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pkg = self.build_layout(root)
            launcher = str(pkg / "bin" / "adsb-feeder-image")
            bad_cases = (
                (
                    {
                        "ADSB_FEEDER_IMAGE_BASE": str(root / "b"),
                        "ADSB_FEEDER_IMAGE_PORT": "99999",
                    },
                    "invalid ADSB_FEEDER_IMAGE_PORT",
                ),
                (
                    {
                        "ADSB_FEEDER_IMAGE_BASE": str(root / "b"),
                        "ADSB_FEEDER_IMAGE_PORT": "abc",
                    },
                    "invalid ADSB_FEEDER_IMAGE_PORT",
                ),
                (
                    {
                        "ADSB_FEEDER_IMAGE_BASE": str(root / "b"),
                        "ADSB_FEEDER_IMAGE_HOST": "bad host",
                    },
                    "invalid ADSB_FEEDER_IMAGE_HOST",
                ),
                ({"ADSB_FEEDER_IMAGE_BASE": "/"}, "refusing unsafe runtime base"),
            )
            for extra, message in bad_cases:
                with self.subTest(extra=extra):
                    env = {"PATH": "/usr/local/bin:/usr/bin:/bin"}
                    env.update(extra)
                    result = self.run_cmd([launcher, "--prepare"], env=env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(message, result.stderr)

    def test_sync_helper_library_behavior(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src"
            (src / "adsb-setup").mkdir(parents=True)
            (src / "adsb-setup" / "app.py").write_text("app\n")
            (src / "config").mkdir()
            (src / "config" / ".env").write_text("SHOULD_NOT_COPY=1\n")
            dst = root / "dst"
            helper = root / "sync.py"
            helper.write_text(self.sync_helper)
            env = {"PATH": "/usr/local/bin:/usr/bin:/bin"}
            result = self.run_cmd(
                [
                    "python3",
                    str(helper),
                    "--source",
                    str(src),
                    "--dest",
                    str(dst),
                    "--version",
                    "9.9.9",
                    "--port",
                    "18103",
                ],
                env=env,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((dst / "adsb.im.version").read_text(), "9.9.9\n")
            self.assertTrue((dst / "config" / ".env").is_file())
            self.assertNotIn("SHOULD_NOT_COPY", (dst / "config" / ".env").read_text())
            # Source tree itself is refused as dest.
            bad = self.run_cmd(
                [
                    "python3",
                    str(helper),
                    "--source",
                    str(src),
                    "--dest",
                    str(src / "nested"),
                    "--version",
                    "9.9.9",
                    "--port",
                    "18103",
                ],
                env=env,
            )
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("refusing unsafe dest", bad.stderr)

    def test_sync_helper_refuses_filesystem_root_dest(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src"
            (src / "adsb-setup").mkdir(parents=True)
            (src / "adsb-setup" / "app.py").write_text("app\n")
            helper = root / "sync.py"
            helper.write_text(self.sync_helper)
            spec = importlib.util.spec_from_file_location("adsb_sync_helper", helper)
            self.assertIsNotNone(spec)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)

            def fail_mutation(*_args, **_kwargs):
                raise AssertionError("mutation attempted before dest validation")

            for bad_dest in ("/", "/."):
                with self.subTest(dest=bad_dest):
                    argv = [
                        "adsb-feeder-image-sync.py",
                        "--source",
                        str(src),
                        "--dest",
                        bad_dest,
                        "--version",
                        "9.9.9",
                        "--port",
                        "18103",
                    ]
                    with (
                        mock.patch.object(
                            module.os, "mkdir", side_effect=fail_mutation
                        ),
                        mock.patch.object(
                            module.os, "chmod", side_effect=fail_mutation
                        ),
                        mock.patch.object(sys, "argv", argv),
                    ):
                        with self.assertRaises(SystemExit) as ctx:
                            module.main()
                    self.assertIn("refusing unsafe dest", str(ctx.exception))

    def test_formula_wires_pinned_versions_and_relocation(self) -> None:
        self.assertIn(
            'url "https://github.com/dirkhh/adsb-feeder-image/archive/refs/tags/v3.0.16.tar.gz"',
            FORMULA,
        )
        self.assertIn(
            'sha256 "85810757ffa7e9a77c750457aebe75d2e2fce3274c4f69ab02f8e82af7c55480"',
            FORMULA,
        )
        self.assertIn('depends_on "python@3.12"', FORMULA)
        self.assertIn("depends_on :linux", FORMULA)
        self.assertIn("ADSB_FEEDER_IMAGE_PORT_DEFAULT=18103", FORMULA)
        self.assertIn("ADSB_FEEDER_IMAGE_HOST_DEFAULT=127.0.0.1", FORMULA)
        self.assertIn('host=os.environ.get("ADSBIM_HOST", "127.0.0.1")', FORMULA)
        self.assertIn(
            'int(os.environ.get("ADSBIM_PORT") or self._d.env_by_tags("webport").valueint)',
            FORMULA,
        )
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn('ADSB_FEEDER_IMAGE_PYTHON="python3.12"', builder)
        self.assertIn("relocate_adsb_feeder_image", builder)


if __name__ == "__main__":
    unittest.main()
