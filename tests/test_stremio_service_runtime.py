"""Regression tests for the stremio-service launcher environment.

The pinned upstream bundle enables casting discovery only when
``CASTING_DISABLED`` is unset/empty (a JS presence check: any
non-empty string, including ``"0"``, disables it). The formula
caveats document ``CASTING_DISABLED=0`` as the casting opt-in, so
the launcher must translate ``"0"`` into an unset variable while
keeping casting disabled by default (unset, empty, or ``"1"``).
The previous ``export CASTING_DISABLED="${CASTING_DISABLED:-1}"``
exported the literal string ``"0"``, which left casting disabled.

The extracted launcher heredoc is executed against a fake ``node``
that records the environment it inherits, mirroring
test_gamevault_runtime.py.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "stremio-service.rb"
PORT_REGISTRY = REPO_ROOT / "scripts" / "port_registry.json"
AUTOBUMP_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "autobump.yml"

FAKE_NODE = textwrap.dedent(
    """\
    #!/usr/bin/env bash
    {
      if [ -n "${CASTING_DISABLED+x}" ]; then
        printf 'CASTING_DISABLED_SET=%s\\n' "$CASTING_DISABLED"
      else
        printf 'CASTING_DISABLED_UNSET=1\\n'
      fi
      printf 'NO_HTTPS_SERVER=%s\\n' "${NO_HTTPS_SERVER:-}"
      printf 'APP_PATH=%s\\n' "${APP_PATH:-}"
    } >>"$FAKE_NODE_MARKER"
    """
)

STRIPPED_PREFIXES = ("CASTING_", "NO_HTTPS_", "APP_PATH", "FFMPEG_", "FFPROBE_")


class TestStremioServiceRuntime(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        cls.libexec = cls.root / "libexec"
        cls.libexec.mkdir(parents=True)
        (cls.libexec / "server.js").write_text("// fake bundle\n", encoding="utf-8")
        cls.fake_node = cls.root / "fake-node"
        cls.fake_node.write_text(FAKE_NODE, encoding="utf-8")
        cls.fake_node.chmod(0o755)
        cls.var_default = cls.root / "var" / "stremio-service"
        source = FORMULA.read_text(encoding="utf-8")
        match = re.search(
            r"\(libexec/\"stremio-service\"\)\.write <<~'EOS'\n(.*?)\n\s*EOS\n",
            source,
            re.DOTALL,
        )
        assert match, "missing stremio-service launcher heredoc"
        body = textwrap.dedent(match.group(1))
        body = body.replace("__VERSION__", "4.23.0")
        body = body.replace("__NODE__", str(cls.fake_node))
        body = body.replace("__VAR__", str(cls.var_default))
        body = body.replace("__FFMPEG__", str(cls.root / "ffmpeg"))
        body = body.replace("__FFPROBE__", str(cls.root / "ffprobe"))
        launcher = cls.libexec / "stremio-service"
        launcher.write_text(body + "\n", encoding="utf-8")
        launcher.chmod(0o755)
        cls.launcher = launcher

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temp.cleanup()

    def run_launcher(self, env: dict[str, str] | None = None) -> dict[str, str]:
        marker = self.root / (self.id().rsplit(".", 1)[-1] + ".marker")
        run_env = {
            k: v for k, v in os.environ.items() if not k.startswith(STRIPPED_PREFIXES)
        }
        run_env["FAKE_NODE_MARKER"] = str(marker)
        run_env.update(env or {})
        result = subprocess.run(
            [str(self.launcher)],
            cwd=self.root,
            env=run_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        recorded = marker.read_text(encoding="utf-8")
        return dict(line.split("=", 1) for line in recorded.splitlines() if "=" in line)

    def test_casting_disabled_by_default_when_unset(self) -> None:
        recorded = self.run_launcher()
        self.assertEqual(recorded.get("CASTING_DISABLED_SET"), "1")
        self.assertEqual(recorded.get("NO_HTTPS_SERVER"), "1")
        self.assertEqual(recorded.get("APP_PATH"), str(self.var_default))

    def test_casting_disabled_zero_unsets_variable(self) -> None:
        # The documented opt-in: CASTING_DISABLED=0 must reach the
        # bundle as unset, not as the truthy string "0".
        recorded = self.run_launcher({"CASTING_DISABLED": "0"})
        self.assertEqual(recorded.get("CASTING_DISABLED_UNSET"), "1")
        self.assertNotIn("CASTING_DISABLED_SET", recorded)

    def test_casting_disabled_one_stays_disabled(self) -> None:
        recorded = self.run_launcher({"CASTING_DISABLED": "1"})
        self.assertEqual(recorded.get("CASTING_DISABLED_SET"), "1")

    def test_casting_disabled_empty_stays_disabled(self) -> None:
        recorded = self.run_launcher({"CASTING_DISABLED": ""})
        self.assertEqual(recorded.get("CASTING_DISABLED_SET"), "1")


class TestStremioServiceMetadataRegressions(unittest.TestCase):
    """Regressions for PR #229 review findings."""

    def test_formula_caveat_requires_proxy_access_control(self) -> None:
        # TLS alone does not restrict proxy users; the caveat must require
        # access control because an unauthenticated POST /settings persists.
        source = FORMULA.read_text(encoding="utf-8")
        caveat_match = re.search(r"def caveats\n(.*?)\n  end\n", source, re.DOTALL)
        self.assertIsNotNone(caveat_match, "missing caveats block")
        caveats = caveat_match.group(1)
        self.assertIn("enforce access control compatible with your clients", caveats)
        self.assertIn("TLS alone", caveats)
        self.assertIn("unauthenticated POST /settings", caveats)
        self.assertIn("must stay\n      loopback-only", caveats)
        self.assertIn("HTTPS listener disabled", caveats)

    def test_port_registry_marks_port_fixed_by_formula(self) -> None:
        registry = json.loads(PORT_REGISTRY.read_text(encoding="utf-8"))
        service = registry["services"]["stremio-service"]
        self.assertEqual(service["port"], 18049)
        self.assertIs(service["configurable"], False)
        self.assertIn("18049", service["notes"])
        self.assertIn("fixed by the formula", service["notes"])

    def test_autobump_release_job_excludes_stremio_service(self) -> None:
        # brew bump rewrites Formula/stremio-service.rb without syncing
        # formula_sha256, so the bundle_release formula must be left to the
        # per-formula syncing updater.
        workflow = yaml.safe_load(AUTOBUMP_WORKFLOW.read_text(encoding="utf-8"))
        steps = workflow["jobs"]["release-bump"]["steps"]
        bump_step = next(
            step for step in steps if step.get("name") == "Bump formulae and casks"
        )
        script = bump_step["run"]
        match = re.search(r"grep -vxE '([^']+)'", script)
        self.assertIsNotNone(match, "missing release-bump exclusion list")
        excluded = set(match.group(1).split("|"))
        self.assertIn("stremio-service", excluded)


if __name__ == "__main__":
    unittest.main()
