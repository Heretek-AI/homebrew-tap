"""Behavioral tests for the shell launcher embedded in Formula/wygiwyh.rb."""

from __future__ import annotations

import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import textwrap
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "wygiwyh.rb"
FORMULA_VERSION = "0.28.0"


def launcher_source() -> str:
    source = FORMULA.read_text(encoding="utf-8")
    match = re.search(
        r"\(libexec/\"wygiwyh\"\)\.write <<~'EOS'\n(.*?)\n    EOS\n",
        source,
        re.DOTALL,
    )
    assert match, "missing wygiwyh launcher heredoc in formula"
    return textwrap.dedent(match.group(1)) + "\n"


class TestWygiwyhLauncher(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.tmp = Path(self._temp.name)
        self.log = self.tmp / "python.log"
        self.var = self.tmp / "var" / "wygiwyh"
        self.fakebin = self.tmp / "fakebin"
        self.fakebin.mkdir()
        self.fake_python = self.fakebin / "python3.14"
        self.fake_python.write_text(
            "#!/usr/bin/env bash\n"
            'printf \'ARGS %s\\n\' "$*" >> "$FAKE_LOG"\n'
            'if [[ "${1:-}" == "-c" ]]; then\n'
            "  printf '%s\\n' \"${FAKE_PY_VERSION:-3.14}\"\n"
            "  exit 0\n"
            "fi\n"
            "printf 'ENV %s\\n' "
            '"APP_VERSION=${APP_VERSION:-} ATTACH=${WYGIWYH_ATTACHMENT_MEDIA_ROOT:-} '
            "TEMP=${IMPORT_TEMP_ROOT:-} CACHE=${CACHE_ROOT:-} "
            'PYTHONPATH=${PYTHONPATH:-} SQL_HOST=${SQL_HOST:-} SQL_PORT=${SQL_PORT:-}" '
            '>> "$FAKE_LOG"\n'
            'if [[ "${1:-}" == "-m" && "${2:-}" == "gunicorn" ]]; then\n'
            "  sleep 1\n"
            "  exit 0\n"
            "fi\n"
            'if [[ "${1:-}" == "manage.py" && "${2:-}" == "procrastinate" && "${3:-}" == "worker" ]]; then\n'
            "  sleep 5\n"
            "  exit 0\n"
            "fi\n"
            "exit 0\n",
            encoding="utf-8",
        )
        self.fake_python.chmod(0o755)
        self.launcher = self.tmp / "libexec" / "wygiwyh"
        self.launcher.parent.mkdir()
        (self.launcher.parent / "app").mkdir()
        body = launcher_source()
        replacements = {
            "__VERSION__": FORMULA_VERSION,
            "__PYTHON__": str(self.fake_python),
            "__VAR__": str(self.var),
        }
        for key, value in replacements.items():
            body = body.replace(key, value)
        self.launcher.write_text(body, encoding="utf-8")
        self.launcher.chmod(0o755)
        self.env = {
            **os.environ,
            "FAKE_LOG": str(self.log),
            "SECRET_KEY": "secret-key-value",
            "SQL_DATABASE": "wygiwyh",
            "SQL_USER": "wygiwyh",
            "SQL_PASSWORD": "db-password-value",
        }
        # Make the fake python discoverable for standalone relocation.
        self.env["PATH"] = f"{self.fakebin}:{self.env.get('PATH', '')}"

    def run_launcher(self, *args: str, env_extra: dict | None = None):
        env = dict(self.env)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            ["bash", str(self.launcher), *args],
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
        )

    def test_help_and_version_are_read_only(self) -> None:
        help_result = self.run_launcher("--help")
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn("Usage: wygiwyh", help_result.stdout)
        self.assertIn("SECRET_KEY", help_result.stdout)
        version_result = self.run_launcher("--version")
        self.assertEqual(version_result.returncode, 0, version_result.stderr)
        self.assertEqual(
            version_result.stdout.strip(),
            f"wygiwyh {FORMULA_VERSION} (upstream eitchtee/WYGIWYH {FORMULA_VERSION})",
        )
        self.assertFalse(self.log.exists(), "help/version must not run python")
        self.assertFalse(self.var.exists(), "help/version must not create state")

    def test_missing_required_environment_fails_closed(self) -> None:
        env = dict(self.env)
        for key in ("SECRET_KEY", "SQL_DATABASE", "SQL_USER", "SQL_PASSWORD"):
            env.pop(key, None)
        result = subprocess.run(
            ["bash", str(self.launcher)],
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
        )
        self.assertEqual(result.returncode, 1)
        for key in ("SECRET_KEY", "SQL_DATABASE", "SQL_USER", "SQL_PASSWORD"):
            self.assertIn(f"{key} is not set", result.stderr)
        self.assertNotIn("secret-key-value", result.stderr + result.stdout)
        self.assertNotIn("db-password-value", result.stderr + result.stdout)
        self.assertFalse(self.log.exists())

    def test_invalid_port_and_host_rejected(self) -> None:
        for port in ("0", "65536", "abc"):
            with self.subTest(port=port):
                result = self.run_launcher(env_extra={"WYGIWYH_PORT": port})
                self.assertEqual(result.returncode, 1)
                self.assertIn("invalid WYGIWYH_PORT", result.stderr)
        for host in ("bad host", "http://127.0.0.1", "127.0.0.1;id"):
            with self.subTest(host=host):
                result = self.run_launcher(env_extra={"WYGIWYH_HOST": host})
                self.assertEqual(result.returncode, 1)
                self.assertIn("invalid WYGIWYH_HOST", result.stderr)

    def test_wrong_cpython_minor_rejected(self) -> None:
        result = self.run_launcher(env_extra={"FAKE_PY_VERSION": "3.13"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("requires CPython 3.14", result.stderr)
        self.assertIn("found 3.13", result.stderr)
        if self.log.exists():
            self.assertNotIn("manage.py", self.log.read_text(encoding="utf-8"))

    def test_startup_migrates_and_supervises_web_and_worker(self) -> None:
        result = self.run_launcher()
        self.assertEqual(result.returncode, 0, result.stderr)
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("ARGS manage.py migrate --noinput", log)
        self.assertIn("ARGS manage.py setup_users", log)
        self.assertIn("ARGS manage.py setup_oauth", log)
        self.assertIn("ARGS manage.py procrastinate defer check_for_updates", log)
        self.assertIn(
            "ARGS -m gunicorn WYGIWYH.wsgi:application --bind 127.0.0.1:18116 --timeout 600",
            log,
        )
        self.assertIn("ARGS manage.py procrastinate worker", log)
        self.assertIn(f"ENV APP_VERSION={FORMULA_VERSION}", log)
        self.assertIn(f"ATTACH={self.var / 'attachments'}", log)
        self.assertIn(f"TEMP={self.var / 'temp'}", log)
        self.assertIn(f"CACHE={self.var / 'cache'}", log)
        self.assertIn(
            f"PYTHONPATH={self.launcher.parent / 'site-packages'}:{self.launcher.parent / 'app'}",
            log,
        )
        self.assertIn("SQL_HOST=127.0.0.1 SQL_PORT=5432", log)
        self.assertTrue((self.var / "attachments").is_dir())
        self.assertTrue((self.var / "temp").is_dir())
        self.assertTrue((self.var / "cache").is_dir())

    def test_threads_and_state_overrides(self) -> None:
        custom_var = self.tmp / "custom-var"
        result = self.run_launcher(
            env_extra={
                "WEB_THREADS": "2",
                "WYGIWYH_HOST": "127.0.0.2",
                "WYGIWYH_PORT": "18117",
                "WYGIWYH_VAR": str(custom_var),
            }
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("--bind 127.0.0.2:18117 --timeout 600 --threads 2", log)
        self.assertIn(f"ATTACH={custom_var / 'attachments'}", log)
        self.assertEqual(stat.S_IMODE(custom_var.stat().st_mode), 0o700)

    def test_state_root_is_owner_only_for_fresh_and_existing_dirs(self) -> None:
        # Fresh default state root at umask 022 must end up mode 0700.
        self.assertEqual(self.run_launcher().returncode, 0)
        self.assertEqual(stat.S_IMODE(self.var.stat().st_mode), 0o700)

        # A pre-existing permissive root must be repaired on launch.
        existing = self.tmp / "existing-var"
        existing.mkdir()
        existing.chmod(0o755)
        result = self.run_launcher(env_extra={"WYGIWYH_VAR": str(existing)})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(stat.S_IMODE(existing.stat().st_mode), 0o700)

    def test_formula_post_install_and_caveats_keep_state_private(self) -> None:
        source = FORMULA.read_text(encoding="utf-8")
        self.assertIn(
            'set_permissions "wygiwyh", "0700", recursive: false, base: :var',
            source,
        )
        self.assertIn("mode 0700", source)


if __name__ == "__main__":
    unittest.main()
