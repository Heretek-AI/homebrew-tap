"""Regression tests for the Docker Compose launcher in Formula/m3u-editor.rb.

M3U Editor (m3ue/m3u-editor v0.14.9) is Docker-only upstream (zero release
assets): this tap package is a text-keg wrapper whose generated shell
launcher drives upstream's pinned images with adapted compose files. The
tests extract the formula heredocs into a temporary package layout and
exercise the launcher behavior without requiring Docker:

* --help/--version/print-compose work without Docker;
* init-env seeds a mode-0600 env file from the packaged sample with
  generated secrets, never prints secret values, honours validated
  host/port/mode overrides, fails closed on malformed values, and preserves
  the file verbatim on later runs;
* up invokes docker compose with the pinned project/env/compose arguments
  and creates the persistent data/storage dirs, while respecting process
  environment overrides (e.g. APP_PORT) over file values.
"""

from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "m3u-editor.rb"


def extract_heredoc(marker: str) -> str:
    source = FORMULA.read_text(encoding="utf-8")
    pattern = re.compile(
        re.escape(marker) + r"\s+<<~'?([A-Za-z0-9_]+)'?\n(.*?)\n\s*\1\n",
        re.DOTALL,
    )
    match = pattern.search(source)
    assert match, f"heredoc not found for marker: {marker}"
    lines = match.group(2).splitlines()
    nonempty = [line for line in lines if line.strip()]
    indent = min(len(line) - len(line.lstrip()) for line in nonempty)
    return "\n".join(line[indent:] if line.strip() else "" for line in lines) + "\n"


def extract_launcher() -> str:
    body = extract_heredoc('(libexec/"m3u-editor").write')
    return (
        body.replace("__VERSION__", "0.14.9")
        .replace("__PROXY_VERSION__", "0.5.3")
        .replace("__VAR_DEFAULT__", "__TEMP_VAR__")
    )


class TestM3uEditorLauncher(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("bash") is None:
            raise unittest.SkipTest("requires bash")
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.prefix = cls.root / "prefix"
        (cls.prefix / "bin").mkdir(parents=True)
        (cls.prefix / "libexec" / "compose").mkdir(parents=True)
        (cls.prefix / "share" / "m3u-editor").mkdir(parents=True)
        cls.launcher = cls.prefix / "libexec" / "m3u-editor"
        launcher_text = extract_launcher().replace(
            "__TEMP_VAR__", str(cls.prefix / "var" / "m3u-editor")
        )
        cls.launcher.write_text(launcher_text, encoding="utf-8")
        cls.launcher.chmod(0o755)
        (cls.prefix / "bin" / "m3u-editor").symlink_to("../libexec/m3u-editor")
        (cls.prefix / "share" / "m3u-editor" / "m3u-editor.env.example").write_text(
            extract_heredoc('(pkgshare/"m3u-editor.env.example").write'),
            encoding="utf-8",
        )
        (cls.prefix / "libexec" / "compose" / "proxy.yml").write_text(
            extract_heredoc('(libexec/"compose/proxy.yml").write')
            .replace("__EDITOR_VERSION__", "0.14.9")
            .replace("__PROXY_VERSION__", "0.5.3"),
            encoding="utf-8",
        )
        (cls.prefix / "libexec" / "compose" / "aio.yml").write_text(
            extract_heredoc('(libexec/"compose/aio.yml").write').replace(
                "__EDITOR_VERSION__", "0.14.9"
            ),
            encoding="utf-8",
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temp.cleanup()

    def run_launcher(self, *args: str, env: dict[str, str] | None = None):
        full_env = {
            k: v
            for k, v in os.environ.items()
            if not k.startswith("M3U_EDITOR_")
            and k not in {"APP_PORT", "APP_URL", "TZ", "PG_DATABASE", "PG_USER"}
        }
        if env:
            full_env.update(env)
        return subprocess.run(
            [str(self.prefix / "bin" / "m3u-editor"), *args],
            env=full_env,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    def test_help_and_version_without_docker(self) -> None:
        help_result = self.run_launcher("--help")
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn("Usage: m3u-editor", help_result.stdout)
        self.assertIn("docker compose", help_result.stdout)
        self.assertIn("18154", help_result.stdout)
        version = self.run_launcher("--version")
        self.assertEqual(version.returncode, 0, version.stderr)
        self.assertIn(
            "m3u-editor 0.14.9 (upstream m3ue/m3u-editor 0.14.9", version.stdout
        )
        self.assertIn("sparkison/m3u-editor:0.14.9", version.stdout)
        self.assertIn("sparkison/m3u-proxy:0.5.3", version.stdout)

    def test_print_compose_modes(self) -> None:
        proxy = self.run_launcher("print-compose", "proxy")
        self.assertEqual(proxy.returncode, 0, proxy.stderr)
        self.assertIn("sparkison/m3u-editor:0.14.9", proxy.stdout)
        self.assertIn("sparkison/m3u-proxy:0.5.3", proxy.stdout)
        self.assertIn("redis:alpine3.22", proxy.stdout)
        self.assertIn(
            "M3U_EDITOR_BIND_HOST:?M3U_EDITOR_BIND_HOST is required", proxy.stdout
        )
        self.assertNotIn("changeme", proxy.stdout)
        aio = self.run_launcher("print-compose", "aio")
        self.assertEqual(aio.returncode, 0, aio.stderr)
        self.assertIn("sparkison/m3u-editor:0.14.9", aio.stdout)
        self.assertNotIn("sparkison/m3u-proxy", aio.stdout)
        self.assertNotIn("changeme", aio.stdout)
        bad = self.run_launcher("print-compose", "bogus")
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("invalid M3U_EDITOR_MODE", bad.stderr)

    def test_init_env_seeds_once_mode600_and_hides_secrets(self) -> None:
        work = self.root / "seed"
        env_file = work / "m3u-editor.env"
        env = {
            "M3U_EDITOR_VAR": str(work / "var"),
            "M3U_EDITOR_ENV_FILE": str(env_file),
        }
        first = self.run_launcher("init-env", env=env)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn(str(env_file), first.stdout)
        self.assertEqual(stat.S_IMODE(env_file.stat().st_mode), 0o600)
        content = env_file.read_text(encoding="utf-8")
        for line in (
            "M3U_EDITOR_MODE=proxy",
            "M3U_EDITOR_BIND_HOST=127.0.0.1",
            "APP_PORT=18154",
            "APP_URL=http://localhost:18154",
            "TZ=Etc/UTC",
            "PG_DATABASE=m3ue",
            "PG_USER=m3ue",
        ):
            self.assertIn(line, content)
        self.assertNotRegex(content, r"__[A-Z_]+__")
        for key in ("M3U_PROXY_TOKEN", "PG_PASSWORD", "REDIS_PASSWORD"):
            match = re.search(rf"^{key}=([0-9a-f]{{64}})$", content, re.MULTILINE)
            self.assertIsNotNone(match, key)
            self.assertNotIn(match.group(1), first.stdout)
            self.assertNotIn(match.group(1), first.stderr)
        second = self.run_launcher("init-env", env=env)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(content, env_file.read_text(encoding="utf-8"))

    def test_init_env_honors_validated_overrides(self) -> None:
        work = self.root / "overrides"
        env_file = work / "m3u-editor.env"
        env = {
            "M3U_EDITOR_VAR": str(work / "var"),
            "M3U_EDITOR_ENV_FILE": str(env_file),
            "M3U_EDITOR_BIND_HOST": "192.168.31.10",
            "APP_PORT": "18160",
            "M3U_EDITOR_MODE": "aio",
        }
        result = self.run_launcher("init-env", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        content = env_file.read_text(encoding="utf-8")
        self.assertIn("M3U_EDITOR_MODE=aio", content)
        self.assertIn("M3U_EDITOR_BIND_HOST=192.168.31.10", content)
        self.assertIn("APP_PORT=18160", content)
        self.assertIn("APP_URL=http://localhost:18160", content)
        self.assertEqual(stat.S_IMODE(env_file.stat().st_mode), 0o600)

    def test_init_env_rejects_malformed_values_before_writing(self) -> None:
        for index, (key, value, message) in enumerate(
            (
                ("M3U_EDITOR_BIND_HOST", "999.1.1.1", "invalid M3U_EDITOR_BIND_HOST"),
                ("M3U_EDITOR_BIND_HOST", "example.com", "invalid M3U_EDITOR_BIND_HOST"),
                ("APP_PORT", "70000", "invalid APP_PORT"),
                ("APP_PORT", "abc", "invalid APP_PORT"),
                ("M3U_EDITOR_MODE", "compose", "invalid M3U_EDITOR_MODE"),
            )
        ):
            with self.subTest(key=key, value=value):
                work = self.root / f"bad-{index}"
                env_file = work / "m3u-editor.env"
                env = {
                    "M3U_EDITOR_VAR": str(work / "var"),
                    "M3U_EDITOR_ENV_FILE": str(env_file),
                    key: value,
                }
                result = self.run_launcher("init-env", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertFalse(env_file.exists())

    def test_up_calls_docker_compose_and_creates_state(self) -> None:
        work = self.root / "up"
        fake_bin = work / "bin"
        fake_bin.mkdir(parents=True)
        log = work / "docker.log"
        fake_docker = fake_bin / "docker"
        fake_docker.write_text(
            "#!/usr/bin/env bash\n"
            'if [[ "${1:-}" == "compose" && "${2:-}" == "version" ]]; then exit 0; fi\n'
            "{\n"
            '  printf "ARGS:"\n'
            '  printf " %s" "$@"\n'
            '  printf "\\n"\n'
            '  printf "M3U_EDITOR_MODE=%s\\n" "${M3U_EDITOR_MODE:-}"\n'
            '  printf "APP_PORT=%s\\n" "${APP_PORT:-}"\n'
            '  printf "M3U_EDITOR_BIND_HOST=%s\\n" "${M3U_EDITOR_BIND_HOST:-}"\n'
            '  printf "TOKEN_SET=%s\\n" "${M3U_PROXY_TOKEN:+yes}"\n'
            '} >> "${FAKE_DOCKER_LOG}"\n'
            "exit 0\n",
            encoding="utf-8",
        )
        fake_docker.chmod(0o755)
        env_file = work / "m3u-editor.env"
        env = {
            "PATH": f"{fake_bin}:{os.environ.get('PATH', '')}",
            "FAKE_DOCKER_LOG": str(log),
            "M3U_EDITOR_VAR": str(work / "var"),
            "M3U_EDITOR_ENV_FILE": str(env_file),
            "APP_PORT": "18161",
        }
        result = self.run_launcher("up", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((work / "var" / "data").is_dir())
        self.assertTrue((work / "var" / "storage").is_dir())
        self.assertEqual(stat.S_IMODE(env_file.stat().st_mode), 0o600)
        logged = log.read_text(encoding="utf-8")
        self.assertIn("ARGS: compose", logged)
        self.assertIn("--project-name m3u-editor", logged)
        self.assertIn(f"--env-file {env_file}", logged)
        self.assertIn("proxy.yml", logged)
        self.assertIn("up -d --remove-orphans", logged)
        self.assertIn("M3U_EDITOR_MODE=proxy", logged)
        self.assertIn("APP_PORT=18161", logged)
        self.assertIn("M3U_EDITOR_BIND_HOST=127.0.0.1", logged)
        self.assertIn("TOKEN_SET=yes", logged)


if __name__ == "__main__":
    unittest.main()
