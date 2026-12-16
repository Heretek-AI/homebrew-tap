"""Behavioral tests for the shell launcher embedded in Formula/wygiwyh.rb."""

from __future__ import annotations

import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import textwrap
import time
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
            'PYTHONPATH=${PYTHONPATH:-} SQL_HOST=${SQL_HOST:-} SQL_PORT=${SQL_PORT:-} '
            'SECRET=${SECRET_KEY:-} DBPASS=${SQL_PASSWORD:-} ADMINPASS=${ADMIN_PASSWORD:-}" '
            '>> "$FAKE_LOG"\n'
            'if [[ "${1:-}" == "-m" && "${2:-}" == "gunicorn" ]]; then\n'
            '  sleep "${FAKE_GUNICORN_SLEEP:-1}" &\n'
            "  fake_sleep=$!\n"
            '  trap \'kill "$fake_sleep" 2>/dev/null || true; exit 143\' TERM\n'
            '  wait "$fake_sleep" || true\n'
            '  exit "${FAKE_GUNICORN_EXIT:-0}"\n'
            "fi\n"
            'if [[ "${1:-}" == "manage.py" && "${2:-}" == "procrastinate" && "${3:-}" == "worker" ]]; then\n'
            '  if [[ -n "${FAKE_WORKER_EXIT:-}" ]]; then\n'
            "    sleep 1\n"
            '    exit "${FAKE_WORKER_EXIT}"\n'
            "  fi\n"
            '  exec sleep "${FAKE_WORKER_SLEEP:-5}"\n'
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
        # Make the fake python discoverable for standalone relocation and
        # keep the developer's real Homebrew config out of test runs.
        self.env["PATH"] = f"{self.fakebin}:{self.env.get('PATH', '')}"
        self.env["HOME"] = str(self.tmp / "home")
        self.env.pop("XDG_CONFIG_HOME", None)
        self.env.pop("HOMEBREW_XDG_CONFIG_HOME", None)
        self.env.pop("WYGIWYH_SECRETS_FILE", None)

    def run_launcher(
        self,
        *args: str,
        env_extra: dict | None = None,
        env_unset: tuple[str, ...] = (),
        measure: bool = False,
    ):
        env = dict(self.env)
        if env_extra:
            env.update(env_extra)
        for key in env_unset:
            env.pop(key, None)
        started = time.monotonic()
        result = subprocess.run(
            ["bash", str(self.launcher), *args],
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
        )
        if measure:
            self.last_elapsed = time.monotonic() - started
        return result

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
        # The stub web child exits 0 unexpectedly, which must be reported as
        # a failure rather than a clean stop (see the dedicated test below).
        self.assertEqual(result.returncode, 1, result.stderr)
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
        self.assertEqual(result.returncode, 1, result.stderr)
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("--bind 127.0.0.2:18117 --timeout 600 --threads 2", log)
        self.assertIn(f"ATTACH={custom_var / 'attachments'}", log)
        self.assertEqual(stat.S_IMODE(custom_var.stat().st_mode), 0o700)

    def test_state_root_is_owner_only_for_fresh_and_existing_dirs(self) -> None:
        # Fresh default state root at umask 022 must end up mode 0700.
        self.assertEqual(self.run_launcher().returncode, 1)
        self.assertEqual(stat.S_IMODE(self.var.stat().st_mode), 0o700)

        # A pre-existing permissive root must be repaired on launch.
        existing = self.tmp / "existing-var"
        existing.mkdir()
        existing.chmod(0o755)
        result = self.run_launcher(env_extra={"WYGIWYH_VAR": str(existing)})
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(stat.S_IMODE(existing.stat().st_mode), 0o700)

    def test_unexpected_zero_child_exit_fails_and_kills_peer(self) -> None:
        result = self.run_launcher(
            env_extra={"FAKE_GUNICORN_SLEEP": "1", "FAKE_GUNICORN_EXIT": "0"},
            measure=True,
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("exited unexpectedly with status 0", result.stderr)
        self.assertLess(
            self.last_elapsed,
            4,
            "peer worker was not terminated promptly after the web child exited",
        )
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("ARGS manage.py procrastinate worker", log)

    def test_nonzero_child_exit_status_is_preserved(self) -> None:
        result = self.run_launcher(
            env_extra={"FAKE_GUNICORN_SLEEP": "1", "FAKE_GUNICORN_EXIT": "7"},
            measure=True,
        )
        self.assertEqual(result.returncode, 7, result.stderr)
        self.assertNotIn("exited unexpectedly", result.stderr)
        self.assertLess(
            self.last_elapsed,
            4,
            "peer worker was not terminated promptly after the web child failed",
        )

    def test_unexpected_zero_worker_exit_fails_and_kills_web(self) -> None:
        result = self.run_launcher(
            env_extra={
                "FAKE_GUNICORN_SLEEP": "30",
                "FAKE_WORKER_EXIT": "0",
            },
            measure=True,
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("exited unexpectedly with status 0", result.stderr)
        self.assertLess(
            self.last_elapsed,
            4,
            "web child was not terminated promptly after the worker exited",
        )

    def test_explicit_term_stop_path_is_separate(self) -> None:
        env = dict(self.env)
        env.update({"FAKE_GUNICORN_SLEEP": "30"})
        proc = subprocess.Popen(
            ["bash", str(self.launcher)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        try:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if self.log.exists() and "procrastinate worker" in self.log.read_text(
                    encoding="utf-8"
                ):
                    break
                time.sleep(0.05)
            else:
                self.fail("launcher did not start both children")
            started = time.monotonic()
            proc.terminate()
            stdout, stderr = proc.communicate(timeout=10)
            elapsed = time.monotonic() - started
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=10)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertNotIn("exited unexpectedly", stderr)
        self.assertLess(elapsed, 4, "explicit TERM stop did not clean up children promptly")

    def _write_secrets(self, path: Path, content: str, mode: int = 0o600) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        path.chmod(mode)

    def test_service_secrets_load_from_owner_only_file(self) -> None:
        secrets = (
            self.tmp
            / "config"
            / "homebrew"
            / "services"
            / "wygiwyh.secrets"
        )
        self._write_secrets(
            secrets,
            "# dummy service secrets\n"
            "SECRET_KEY=secret-from-file\n"
            "SQL_PASSWORD=password-from-file\n"
            "ADMIN_PASSWORD=admin-password-from-file\n",
        )
        # Simulate Homebrew's wygiwyh.env merge: only non-secret settings
        # arrive in the process environment; secrets come from the file.
        result = self.run_launcher(
            env_extra={"XDG_CONFIG_HOME": str(self.tmp / "config")},
            env_unset=("SECRET_KEY", "SQL_PASSWORD"),
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("SECRET=secret-from-file", log)
        self.assertIn("DBPASS=password-from-file", log)
        self.assertIn("ADMINPASS=admin-password-from-file", log)
        self.assertNotIn("secret-from-file", result.stdout + result.stderr)
        self.assertNotIn("password-from-file", result.stdout + result.stderr)

    def test_explicit_secrets_file_override_works(self) -> None:
        secrets = self.tmp / "override" / "custom.secrets"
        self._write_secrets(
            secrets,
            "SECRET_KEY=override-secret\nSQL_PASSWORD=override-password\n",
        )
        result = self.run_launcher(
            env_extra={"WYGIWYH_SECRETS_FILE": str(secrets)},
            env_unset=("SECRET_KEY", "SQL_PASSWORD"),
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("SECRET=override-secret", log)
        self.assertIn("DBPASS=override-password", log)

    def test_secrets_file_wider_than_owner_only_is_rejected(self) -> None:
        secrets = self.tmp / "config" / "homebrew" / "services" / "wygiwyh.secrets"
        self._write_secrets(
            secrets,
            "SECRET_KEY=leaked-secret\nSQL_PASSWORD=leaked-password\n",
            mode=0o644,
        )
        result = self.run_launcher(
            env_extra={"XDG_CONFIG_HOME": str(self.tmp / "config")},
            env_unset=("SECRET_KEY", "SQL_PASSWORD"),
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("must be owner-only", result.stderr)
        self.assertNotIn("leaked-secret", result.stdout + result.stderr)
        self.assertNotIn("leaked-password", result.stdout + result.stderr)
        self.assertFalse(self.log.exists(), "insecure secrets file must not start python")

    def test_formula_service_docs_keep_secrets_out_of_unit(self) -> None:
        source = FORMULA.read_text(encoding="utf-8")
        service_block = re.search(r"\n  service do\n(.*?)\n  end\n", source, re.S)
        self.assertIsNotNone(service_block, "missing service block")
        for secret_key in ("SECRET_KEY", "SQL_PASSWORD", "ADMIN_PASSWORD"):
            self.assertNotIn(secret_key, service_block.group(1))
        caveats = re.search(
            r"  def caveats\n    <<~EOS\n(.*?)\n    EOS\n  end\n", source, re.S
        )
        self.assertIsNotNone(caveats, "missing caveats block")
        caveats_text = caveats.group(1)
        self.assertIn("wygiwyh.secrets", caveats_text)
        self.assertIn("wygiwyh.env", caveats_text)
        self.assertIn("chmod 600", caveats_text)
        self.assertIn("mode 0644", caveats_text)
        self.assertIn("WYGIWYH_SECRETS_FILE", caveats_text)

    def test_formula_post_install_and_caveats_keep_state_private(self) -> None:
        source = FORMULA.read_text(encoding="utf-8")
        self.assertIn(
            'set_permissions "wygiwyh", "0700", recursive: false, base: :var',
            source,
        )
        self.assertIn("mode 0700", source)


if __name__ == "__main__":
    unittest.main()
