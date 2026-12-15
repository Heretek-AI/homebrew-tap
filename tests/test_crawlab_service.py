"""Regression tests for the crawlab formula's service configuration.

Covers three CodeRabbit findings on PR #168, verified against the
pinned crawlab-core (25ed70356f13) and Homebrew's service.rb:

* Secrets must not be directed into the `brew services` env file,
  which Homebrew merges into the generated plist/systemd unit
  (installed mode 0644). They belong in the private
  ``var/conf/config.yml`` (mode 600) the node reads itself.
* The master's filer client URL (`fs.filer.url`) must align with
  the API endpoint the service actually binds, not upstream's
  ``http://localhost:8000/filer`` default.
* Task/spider storage must use the `fs.workspace.path` /
  `fs.repo.path` keys the pinned core reads, not the unread
  `spider.*` keys.
* Task logs must not default to the pinned core's unwritable
  `/var/log/crawlab`: the task-log file driver (writer in
  `task/stats`, reader in `controllers/task`, both passing nil
  options) must honour `log.dir` / `CRAWLAB_LOG_DIR`, and the
  service must point it under `var/crawlab/logs`.
* The YAML filer-proxy key is `fs.filer.proxy` (the pinned core
  reads it via viper); `CRAWLAB_FS_FILER_PROXY` is only the
  environment-variable spelling, not a YAML key.
* YAML `log.dir` applies only when `CRAWLAB_LOG_DIR` is unset:
  the service sets the env var, and env outranks YAML in viper.
* Direct and standalone launches read `./conf/config.yml`
  relative to the working directory (only the brew service,
  with working directory `var`, reads `var/conf/config.yml`)
  and get no loopback binds or non-default auth keys unless
  the operator cds to the config directory and exports them.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

import json

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "crawlab.rb"
README = REPO_ROOT / "README.md"
PACKAGES_JSON = REPO_ROOT / "pkg" / "packages.json"

SECRET_KEYS = (
    "CRAWLAB_MONGO_USERNAME",
    "CRAWLAB_MONGO_PASSWORD",
    "CRAWLAB_GRPC_AUTHKEY",
    "CRAWLAB_FS_FILER_AUTHKEY",
)
DEAD_SPIDER_KEYS = (
    "CRAWLAB_SPIDER_FS",
    "CRAWLAB_SPIDER_WORKSPACE",
    "CRAWLAB_SPIDER_REPO",
)


def _section(source: str, start_marker: str, end_marker: str) -> str:
    start = source.index(start_marker)
    end = source.index(end_marker, start)
    return source[start:end]


def _normalized(text: str) -> str:
    return " ".join(text.split())


class TestCrawlabService(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.source = FORMULA.read_text(encoding="utf-8")
        cls.service_block = _section(cls.source, "  service do\n", "\n  test do")
        cls.caveats = _section(cls.source, "  def caveats\n", "\n  service do")
        cls.post_install = _section(
            cls.source, "  post_install_steps do\n", "\n  def caveats"
        )
        cls.install = _section(
            cls.source, "  def install\n", "\n  post_install_steps do"
        )
        cls.env = dict(re.findall(r'(CRAWLAB_[A-Z_]+):\s+"([^"]*)"', cls.service_block))
        readme = README.read_text(encoding="utf-8")
        cls.readme_section = _section(readme, "### crawlab\n", "\n### ")
        packages = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        cls.standalone_note = packages["packages"]["crawlab"]["note"]

    def test_secret_keys_absent_from_service_environment(self) -> None:
        for key in SECRET_KEYS:
            with self.subTest(key=key):
                self.assertNotIn(key, self.env)
                self.assertNotIn(key, self.service_block)
        # Simulate Homebrew's systemd serialization
        # (Environment="KEY=value" lines in the generated unit):
        # no secret key or dummy secret value may appear in it.
        generated = "\n".join(
            f'Environment="{key}={value}"' for key, value in self.env.items()
        )
        for key in SECRET_KEYS:
            self.assertNotIn(key, generated)
        self.assertNotIn("dummy-secret-do-not-leak", generated)

    def test_secrets_directed_to_private_config_not_env_file(self) -> None:
        caveats = _normalized(self.caveats)
        self.assertIn("conf/config.yml", caveats)
        self.assertIn("chmod 600", caveats)
        self.assertIn("0644", caveats)
        self.assertIn("never put secrets in that env file", caveats)
        self.assertIn("password: <mongo password>", caveats)
        self.assertIn("authKey: <strong random token>", caveats)
        # The old env-file examples must not come back.
        for example in (
            "CRAWLAB_MONGO_PASSWORD=<mongo password>",
            "CRAWLAB_GRPC_AUTHKEY=<strong random token>",
            "CRAWLAB_FS_FILER_AUTHKEY=<strong random token>",
        ):
            self.assertNotIn(example, self.caveats)
        readme = _normalized(self.readme_section)
        self.assertIn("var/conf/config.yml", readme)
        self.assertIn("never in the `brew services` env file", readme)
        # The formula's own brew test guards the generated unit.
        self.assertIn("service.to_systemd_unit", self.source)
        self.assertIn("service.to_plist", self.source)
        self.assertIn(
            "refute_match(/CRAWLAB_MONGO_PASSWORD|"
            "CRAWLAB_GRPC_AUTHKEY|CRAWLAB_FS_FILER_AUTHKEY/, generated)",
            self.source,
        )

    def test_filer_url_aligned_with_api_endpoint(self) -> None:
        self.assertEqual(self.env.get("CRAWLAB_SERVER_HOST"), "127.0.0.1")
        self.assertEqual(self.env.get("CRAWLAB_SERVER_PORT"), "18019")
        self.assertEqual(
            self.env.get("CRAWLAB_FS_FILER_URL"),
            "http://127.0.0.1:18019/filer",
        )
        caveats = _normalized(self.caveats)
        self.assertIn("CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer", caveats)
        self.assertIn(
            "also set CRAWLAB_FS_FILER_URL to http://<host>:<port>/filer to match",
            caveats,
        )
        self.assertIn(
            "Changing CRAWLAB_FS_FILER_PROXY does not change that client URL",
            caveats,
        )
        self.assertIn(
            "CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer",
            _normalized(self.readme_section),
        )

    def test_workspace_and_repo_use_effective_core_keys(self) -> None:
        self.assertEqual(
            self.env.get("CRAWLAB_FS_WORKSPACE_PATH"),
            "#{var}/crawlab/workspace",
        )
        self.assertEqual(self.env.get("CRAWLAB_FS_REPO_PATH"), "#{var}/crawlab/repo")
        for key in DEAD_SPIDER_KEYS:
            with self.subTest(key=key):
                self.assertNotIn(key, self.service_block)
                self.assertNotIn(key, self.caveats)
                self.assertNotIn(key, self.post_install)
                self.assertNotIn(key, self.readme_section)
        self.assertIn('mkdir_p "crawlab/workspace", base: :var', self.post_install)
        self.assertIn('mkdir_p "crawlab/repo", base: :var', self.post_install)
        self.assertNotIn("crawlab/spiders", self.post_install)
        self.assertIn("fs.workspace.path/fs.repo.path", _normalized(self.caveats))

    def test_task_logs_redirected_under_var(self) -> None:
        # The pinned core's file log driver defaults BaseDir to
        # /var/log/crawlab when callers pass nil options (both the
        # task-stats writer and the task controller reader do), and
        # no config key redirects it. The build must patch the
        # driver to honour log.dir (the same viper pattern it
        # already uses for log.ttl), keeping /var/log/crawlab only
        # as the unset fallback.
        self.assertIn("task/log/file_driver.go", self.install)
        self.assertIn('viper.GetString("log.dir")', self.install)
        self.assertIn('"/var/log/crawlab"', self.install)
        # The service (not the 0644 generated unit's secrets, and
        # not log_path, which only covers daemon output) points
        # both writer and reader at a writable dir under var via
        # the env mapping for log.dir: CRAWLAB_LOG_DIR.
        self.assertEqual(
            self.env.get("CRAWLAB_LOG_DIR"),
            "#{var}/crawlab/logs",
        )
        self.assertIn('mkdir_p "crawlab/logs", base: :var', self.post_install)
        caveats = _normalized(self.caveats)
        self.assertIn("CRAWLAB_LOG_DIR=#{var}/crawlab/logs", caveats)
        self.assertIn("/var/log/crawlab", caveats)
        self.assertIn("CRAWLAB_LOG_DIR", _normalized(self.readme_section))
        self.assertIn("var/crawlab/logs", _normalized(self.readme_section))
        # The formula's own brew test guards the generated unit.
        self.assertIn('assert_match "CRAWLAB_LOG_DIR", generated', self.source)
        self.assertIn('assert_match "crawlab/logs", generated', self.source)

    def test_filer_proxy_yaml_key_documented(self) -> None:
        # The pinned core reads fs.filer.proxy (controllers/filer.go
        # via viper); CRAWLAB_FS_FILER_PROXY is the env spelling
        # (prefix CRAWLAB, "." -> "_"), not a YAML key.
        caveats = _normalized(self.caveats)
        self.assertIn("set fs.filer.proxy in the private config file", caveats)
        self.assertIn("proxy: http://localhost:8888", caveats)
        self.assertIn("equivalent environment variable CRAWLAB_FS_FILER_PROXY", caveats)
        self.assertNotIn(
            "set CRAWLAB_FS_FILER_PROXY in the config file", _normalized(self.source)
        )
        self.assertIn("`fs.filer.proxy` YAML key", _normalized(self.readme_section))
        self.assertIn("fs.filer.proxy YAML key", self.standalone_note)

    def test_task_log_yaml_applies_only_when_env_unset(self) -> None:
        caveats = _normalized(self.caveats)
        self.assertIn("applies only when CRAWLAB_LOG_DIR is unset", caveats)
        self.assertIn("override CRAWLAB_LOG_DIR in the env file", caveats)
        readme = _normalized(self.readme_section)
        self.assertIn("applies only when `CRAWLAB_LOG_DIR` is unset", readme)

    def test_direct_and_standalone_launch_path(self) -> None:
        # The pinned core loads ./conf/config.yml relative to the
        # working directory (config/config.go: AddConfigPath
        # "./conf"); only the brew service (working_dir var)
        # therefore reads var/conf/config.yml. Direct/standalone
        # launches must cd to their config dir and export the
        # loopback binds, or they fall back to upstream defaults
        # (0.0.0.0 binds, Crawlab2021! auth keys).
        caveats = _normalized(self.caveats)
        self.assertIn("./conf/config.yml relative to its working directory", caveats)
        self.assertIn("CRAWLAB_SERVER_HOST=127.0.0.1", caveats)
        self.assertIn("CRAWLAB_SERVER_PORT=18019", caveats)
        self.assertIn("CRAWLAB_GRPC_SERVER_ADDRESS=127.0.0.1:9666", caveats)
        self.assertIn("standalone archive has no", caveats)
        readme = _normalized(self.readme_section)
        self.assertIn("only read when launched from `var`", readme)
        self.assertIn(
            "it has no brew service, service env file, or `var/conf/config.yml`", readme
        )
        self.assertIn("`./conf/config.yml` (mode 600", readme)
        self.assertIn("`CRAWLAB_SERVER_PORT=18019`", readme)
        self.assertIn("falls back to upstream defaults", readme)
        note = _normalized(self.standalone_note)
        self.assertIn("no brew service or var/conf/config.yml", note)
        self.assertIn("./conf/config.yml relative to its working directory", note)
        self.assertIn("cd there, export loopback binds", note)
        self.assertIn("CRAWLAB_SERVER_PORT=18019", note)
        self.assertIn("Crawlab2021! auth keys) apply", note)


if __name__ == "__main__":
    unittest.main()
