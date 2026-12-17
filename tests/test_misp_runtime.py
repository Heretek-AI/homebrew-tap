"""Regression tests for the generated MISP launcher and config helper.

Covers the CodeRabbit review findings on the standalone MISP formula:
the database config helper rejects an explicit port 0, setup refreshes
the deployed app when the packaged build identity changes, exact-file
publication rejects directory destinations and cleans temporary files,
concurrent setup calls serialize per MISP_HOME, launcher port validation
normalizes decimal values before passing them to PHP, and the caveats /
README provisioning and service-env guidance stays safe.
"""

from __future__ import annotations

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "misp.rb"
README = REPO_ROOT / "README.md"

FAKE_PHP = textwrap.dedent(
    """\
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "${1:-}" == "-r" ]]; then
      printf '%s\\n' "${FAKE_PHP_VERSION:-8.3.15}"
      exit 0
    fi
    if [[ "${1:-}" == *misp-config.php ]]; then
      printf 'config\\n' >>"$FAKE_PHP_LOG"
      if [[ -n "${FAKE_PHP_MAKE_DB_DIR:-}" ]]; then
        mkdir -p -- "$FAKE_PHP_MAKE_DB_DIR"
      fi
      if [[ -n "${FAKE_PHP_DELAY:-}" ]]; then
        sleep "$FAKE_PHP_DELAY"
      fi
      printf '<?php\\n// password=%s\\n' "${MISP_DB_PASSWORD:-}"
      exit 0
    fi
    printf 'serve\\n' >>"$FAKE_PHP_LOG"
    prev=""
    for arg in "$@"; do
      if [[ "$prev" == "-S" ]]; then
        printf 'SERVE_BIND=%s\\n' "$arg" >>"$FAKE_PHP_LOG"
      fi
      prev="$arg"
    done
    exit 0
    """
)


def extract_heredoc(marker: str) -> str:
    source = FORMULA.read_text(encoding="utf-8")
    match = re.search(
        rf"<<~'?{marker}'?\n(.*?)\n\s*{marker}\n", source, re.DOTALL
    )
    assert match, f"missing {marker} heredoc"
    return textwrap.dedent(match.group(1)) + "\n"


def render_launcher(
    *, build_id: str, fake_php: Path, var_default: Path, version: str = "3.0.0"
) -> str:
    body = extract_heredoc("EOS")
    body = body.replace("__VERSION__", version)
    body = body.replace("__BUILD_ID__", build_id)
    body = body.replace("__PHP__", str(fake_php))
    body = body.replace("__VAR__", str(var_default))
    return body


def make_fixture(
    root: Path,
    *,
    fake_php: Path,
    build_id: str = "build-a",
    version: str = "3.0.0",
) -> Path:
    libexec = root / "libexec"
    src = libexec / "misp-src" / "app"
    for directory in ("Config", "Vendor", "Console", "tmp", "webroot"):
        (src / directory).mkdir(parents=True, exist_ok=True)
    for template in ("bootstrap", "core", "config"):
        (src / "Config" / f"{template}.default.php").write_text(
            f"<?php // {template} default\n", encoding="utf-8"
        )
    (src / "Vendor" / "autoload.php").write_text("packaged-v1\n", encoding="utf-8")
    (src / "Console" / "cake.php").write_text("<?php\n", encoding="utf-8")
    (src / "webroot" / "index.php").write_text("<?php\n", encoding="utf-8")
    for meta in ("VERSION.json", "describeTypes.json", "db_schema.json"):
        (libexec / "misp-src" / meta).write_text("{}\n", encoding="utf-8")
    # Write the extracted helper heredoc too so PHP-focused tests can use it.
    config_match = re.search(
        r"\(libexec/\"misp-config.php\"\)\.write <<~'PHP'\n(.*?)\n\s*PHP\n",
        FORMULA.read_text(encoding="utf-8"),
        re.DOTALL,
    )
    assert config_match, "missing misp-config.php heredoc"
    (libexec / "misp-config.php").write_text(
        textwrap.dedent(config_match.group(1)) + "\n", encoding="utf-8"
    )
    (libexec / "misp-router.php").write_text("<?php\n", encoding="utf-8")
    launcher = libexec / "misp"
    launcher.write_text(
        render_launcher(
            build_id=build_id,
            fake_php=fake_php,
            var_default=root / "var" / "misp",
            version=version,
        ),
        encoding="utf-8",
    )
    launcher.chmod(0o755)
    return launcher


def run_command(
    command: list[str],
    *,
    env: dict[str, str],
    timeout: int = 20,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
        timeout=timeout,
    )


class TestMispRuntime(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.fake_php = cls.root / "fake-php"
        cls.fake_php.write_text(FAKE_PHP, encoding="utf-8")
        cls.fake_php.chmod(0o755)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temp.cleanup()

    def setUp(self) -> None:
        self.work = self.root / self.id().rsplit(".", 1)[-1]
        self.work.mkdir()
        self.log = self.work / "fake-php.log"

    def env(
        self,
        *,
        home: Path | None = None,
        extra: dict[str, str] | None = None,
    ) -> dict[str, str]:
        env = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith(("MISP_", "FAKE_PHP_"))
        }
        env["FAKE_PHP_LOG"] = str(self.log)
        if home is not None:
            env["MISP_HOME"] = str(home)
        if extra:
            env.update(extra)
        return env

    def setup_env(
        self,
        home: Path,
        *,
        password: str = "test-db-secret",
        extra: dict[str, str] | None = None,
    ) -> dict[str, str]:
        env_extra = {
            "MISP_DB_DRIVER": "postgresql",
            "MISP_DB_HOST": "db.example.test",
            "MISP_DB_PORT": "55432",
            "MISP_DB_NAME": "mispdb",
            "MISP_DB_USER": "mispuser",
            "MISP_DB_PASSWORD": password,
        }
        env_extra.update(extra or {})
        return self.env(home=home, extra=env_extra)

    def test_build_identity_refreshes_deployed_app_without_version_bump(self) -> None:
        root = self.work / "keg"
        launcher = make_fixture(root, fake_php=self.fake_php, build_id="build-a")
        state = self.work / "state"

        result = run_command(
            [str(launcher), "setup"], env=self.setup_env(state)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        marker = state / "app" / ".misp-version"
        self.assertEqual(marker.read_text(encoding="utf-8"), "3.0.0 build-a\n")

        # Matching packaged/deployed identities keep the fast path and do
        # not overwrite operator-modified app files.
        deployed = state / "app" / "Vendor" / "autoload.php"
        deployed.write_text("operator-modified\n", encoding="utf-8")
        result = run_command(
            [str(launcher), "setup"], env=self.setup_env(state)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(deployed.read_text(encoding="utf-8"), "operator-modified\n")

        # A rebuilt keg for the same upstream version (new build identity)
        # must refresh the deployed vendor tree.
        (root / "libexec" / "misp-src" / "app" / "Vendor" / "autoload.php").write_text(
            "packaged-v2\n", encoding="utf-8"
        )
        launcher.write_text(
            render_launcher(
                build_id="build-b",
                fake_php=self.fake_php,
                var_default=root / "var" / "misp",
            ),
            encoding="utf-8",
        )
        launcher.chmod(0o755)
        result = run_command(
            [str(launcher), "setup"], env=self.setup_env(state)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(deployed.read_text(encoding="utf-8"), "packaged-v2\n")
        self.assertEqual(marker.read_text(encoding="utf-8"), "3.0.0 build-b\n")

    def test_directory_destination_fails_and_cleans_temporary_database_file(self) -> None:
        targets = (
            "VERSION.json",
            "app/Config/bootstrap.php",
            "app/Config/core.php",
            "app/Config/config.php",
            "app/Config/database.php",
        )
        for index, relative in enumerate(targets):
            with self.subTest(target=relative):
                root = self.work / f"keg-{index}"
                launcher = make_fixture(root, fake_php=self.fake_php)
                state = self.work / f"state-{index}"
                conflict = state / relative
                conflict.mkdir(parents=True)
                result = run_command(
                    [str(launcher), "setup"], env=self.setup_env(state)
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(conflict), result.stderr)
                self.assertIn("directory", result.stderr)
                leftover = list((state / "app" / "Config").glob(".database.php.*"))
                self.assertEqual(leftover, [])

        # Publication can fail after the helper rendered the temporary file
        # (e.g. the destination turns into a directory concurrently): the
        # temporary file must still be removed and the path reported.
        root = self.work / "keg-race"
        launcher = make_fixture(root, fake_php=self.fake_php)
        state = self.work / "state-race"
        conflict = state / "app" / "Config" / "database.php"
        env = self.setup_env(state, extra={"FAKE_PHP_MAKE_DB_DIR": str(conflict)})
        result = run_command([str(launcher), "setup"], env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(conflict), result.stderr)
        self.assertTrue(conflict.is_dir())
        self.assertEqual(
            list((state / "app" / "Config").glob(".database.php.*")), []
        )

    def test_concurrent_setup_serializes_database_config_creation(self) -> None:
        root = self.work / "keg"
        launcher = make_fixture(root, fake_php=self.fake_php)
        state = self.work / "state"
        log_a = self.work / "php-a.log"
        log_b = self.work / "php-b.log"
        env_a = self.setup_env(
            state,
            password="first-secret",
            extra={"FAKE_PHP_LOG": str(log_a), "FAKE_PHP_DELAY": "1"},
        )
        env_b = self.setup_env(
            state,
            password="second-secret",
            extra={"FAKE_PHP_LOG": str(log_b), "FAKE_PHP_DELAY": "1"},
        )
        proc_a = subprocess.Popen(
            [str(launcher), "setup"],
            env=env_a,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        proc_b = subprocess.Popen(
            [str(launcher), "setup"],
            env=env_b,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        out_a, err_a = proc_a.communicate(timeout=20)
        out_b, err_b = proc_b.communicate(timeout=20)
        self.assertEqual(proc_a.returncode, 0, out_a + err_a)
        self.assertEqual(proc_b.returncode, 0, out_b + err_b)
        calls = sum(
            path.read_text(encoding="utf-8").count("config")
            for path in (log_a, log_b)
            if path.exists()
        )
        self.assertEqual(calls, 1)
        db = (state / "app" / "Config" / "database.php").read_text(encoding="utf-8")
        self.assertRegex(db, r"password=(first-secret|second-secret)")
        mode = (state / "app" / "Config" / "database.php").stat().st_mode & 0o777
        self.assertEqual(mode, 0o600)

    def test_launcher_normalizes_and_validates_port_before_php(self) -> None:
        cases = (
            ("018141", 0, "127.0.0.1:18141"),
            ("00080", 0, "127.0.0.1:80"),
            ("65535", 0, "127.0.0.1:65535"),
            ("18446744073709551617", 1, None),
            ("99999", 1, None),
            ("0", 1, None),
            ("65536", 1, None),
            ("12x", 1, None),
        )
        for index, (port, expected_rc, bind) in enumerate(cases):
            with self.subTest(port=port):
                root = self.work / f"keg-{index}"
                launcher = make_fixture(root, fake_php=self.fake_php)
                state = self.work / f"state-{index}"
                log = self.work / f"port-{index}.log"
                env = self.setup_env(
                    state,
                    extra={"MISP_PORT": port, "FAKE_PHP_LOG": str(log)},
                )
                result = run_command([str(launcher)], env=env)
                if expected_rc:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("invalid MISP_PORT", result.stderr)
                    text = log.read_text(encoding="utf-8") if log.exists() else ""
                    self.assertNotIn("SERVE_BIND=", text)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    text = log.read_text(encoding="utf-8")
                    self.assertIn(f"SERVE_BIND={bind}", text)
                    self.assertNotIn("value too great for base", result.stderr)

    def test_config_helper_rejects_explicit_zero_port(self) -> None:
        source = FORMULA.read_text(encoding="utf-8")
        self.assertIn("$portEnv = getenv('MISP_DB_PORT');", source)
        self.assertIn(
            "$port = ($portEnv === false || $portEnv === '') "
            "? (string) $defaultPort : $portEnv;",
            source,
        )
        php = shutil.which("php")
        if php is None:
            return
        root = self.work / "keg-php"
        make_fixture(root, fake_php=self.fake_php)
        helper = root / "libexec" / "misp-config.php"
        base = self.env(
            extra={
                "MISP_DB_DRIVER": "postgresql",
                "MISP_DB_PASSWORD": "secret",
            }
        )
        zero = run_command(
            [php, str(helper)], env={**base, "MISP_DB_PORT": "0"}
        )
        self.assertNotEqual(zero.returncode, 0)
        self.assertIn("MISP_DB_PORT", zero.stderr)
        self.assertEqual(zero.stdout, "")
        for port, expected in (
            (None, "5432"),
            ("", "5432"),
            ("018141", "18141"),
            ("55432", "55432"),
        ):
            with self.subTest(port=port):
                env = dict(base)
                env.pop("MISP_DB_PORT", None)
                if port is not None:
                    env["MISP_DB_PORT"] = port
                result = run_command([php, str(helper)], env=env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"'port' => {expected},", result.stdout)
        mariadb = run_command(
            [php, str(helper)],
            env={
                **base,
                "MISP_DB_DRIVER": "mariadb",
                "MISP_DB_PORT": "0",
            },
        )
        self.assertNotEqual(mariadb.returncode, 0)
        self.assertIn("MISP_DB_PORT", mariadb.stderr)

    def test_caveats_readme_and_formula_test_keep_secret_and_db_order_guidance(self) -> None:
        source = FORMULA.read_text(encoding="utf-8")
        caveat_match = re.search(r"def caveats\n(.*?)\n  end\n", source, re.DOTALL)
        self.assertIsNotNone(caveat_match)
        caveats = caveat_match.group(1)
        self.assertIn("createuser --pwprompt misp", caveats)
        self.assertIn("createdb --encoding=UTF8 --owner=misp misp", caveats)
        self.assertLess(
            caveats.index("createuser --pwprompt misp"),
            caveats.index("createdb --encoding=UTF8 --owner=misp misp"),
        )
        self.assertNotIn("createdb misp && createuser misp", source)
        self.assertIn("Do not put MISP_DB_PASSWORD", caveats)
        self.assertIn("mode 0600", caveats)
        self.assertIn('assert_match "mode 0600", caveats', source)
        self.assertNotIn('assert_match "chmod 600", caveats', source)

        readme = README.read_text(encoding="utf-8")
        section = readme.split("### misp", 1)[1].split("\n### ", 1)[0]
        self.assertIn("createuser --pwprompt misp", section)
        self.assertIn("createdb --encoding=UTF8 --owner=misp misp", section)
        self.assertLess(
            section.index("createuser --pwprompt misp"),
            section.index("createdb --encoding=UTF8 --owner=misp misp"),
        )
        self.assertIn("keep `MISP_DB_PASSWORD` out of the per-service `misp.env`", section)
        self.assertIn("mode-0600 `database.php`", section)
        self.assertIn("mode-0644 systemd unit", section)
        self.assertNotIn("supply `MISP_DB_DRIVER`", section)


if __name__ == "__main__":
    unittest.main()
