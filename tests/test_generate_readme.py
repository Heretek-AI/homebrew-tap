"""Tests for scripts/generate_readme.py isolated-tap metadata.

Regression: with HERETEK_TAP_PATH set, test_local_tap.sh syncs an isolated
tap copy but generate_readme.py still queried the registered
heretek-ai/tap for descriptions, so a formula/cask description changed
only in the isolated copy passed the README check against stale metadata.
"""

from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "generate_readme",
    REPO_ROOT / "scripts" / "generate_readme.py",
)
assert SPEC and SPEC.loader
generate_readme = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(generate_readme)

STUB_BREW = """#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
qualified = args[-1]
tap, _, name = qualified.rpartition("/")
desc = "ISOLATED DESC" if tap.endswith("tap-cr173test") else "REGISTERED DESC"
log = os.environ.get("BREW_STUB_LOG")
if log:
    with open(log, "a", encoding="utf-8") as handle:
        handle.write(
            qualified + " trust=" + str(os.environ.get("HOMEBREW_NO_REQUIRE_TAP_TRUST")) + "\\n"
        )
if "--cask" in args:
    print(json.dumps({"casks": [{
        "token": name,
        "full_token": qualified,
        "desc": desc,
        "homepage": "https://example.invalid/",
        "depends_on": {},
    }]}))
else:
    print(json.dumps({"formulae": [{
        "name": name,
        "full_name": qualified,
        "desc": desc,
        "homepage": "https://example.invalid/",
        "dependencies": [],
        "options": [],
        "requirements": [],
    }]}))
"""


class TestGenerateReadmeTapPath(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.root = Path(self._temp.name)
        self.formula_dir = self.root / "Formula"
        self.cask_dir = self.root / "Casks"
        self.formula_dir.mkdir()
        self.cask_dir.mkdir()
        (self.formula_dir / "foo.rb").write_text(
            'class Foo < Formula\n  desc "ISOLATED DESC"\nend\n', encoding="utf-8"
        )
        (self.cask_dir / "bar.rb").write_text(
            'cask "bar" do\n  desc "ISOLATED CASK DESC"\nend\n', encoding="utf-8"
        )
        self.brew = self.root / "brew"
        self.brew.write_text(STUB_BREW, encoding="utf-8")
        self.brew.chmod(0o755)
        taps = self.root / "Library" / "Taps" / "heretek-ai"
        self.registered_tap = taps / "homebrew-tap"
        self.isolated_tap = taps / "homebrew-tap-cr173test"
        self.log = self.root / "brew-stub.log"

    def test_tap_name_for_path(self) -> None:
        self.assertEqual(
            generate_readme.tap_name_for_path(self.registered_tap),
            "heretek-ai/tap",
        )
        self.assertEqual(
            generate_readme.tap_name_for_path(self.isolated_tap),
            "heretek-ai/tap-cr173test",
        )
        self.assertEqual(
            generate_readme.tap_name_for_path(
                self.root / "Library" / "Taps" / "someone" / "homebrew-custom"
            ),
            "someone/custom",
        )
        # Homebrew resolves someone/custom to .../Taps/someone/homebrew-custom,
        # so a plain "custom" directory is not that tap's directory.
        with self.assertRaises(generate_readme.GenerateError):
            generate_readme.tap_name_for_path(
                self.root / "Library" / "Taps" / "someone" / "custom"
            )
        with self.assertRaises(generate_readme.GenerateError):
            generate_readme.tap_name_for_path(self.root / "elsewhere" / "tap")
        with self.assertRaises(generate_readme.GenerateError):
            generate_readme.tap_name_for_path(self.isolated_tap / "Formula")

    def test_noncanonical_tap_path_rejected_before_query(self) -> None:
        # Regression: .../Taps/heretek-ai/tap derives the tap name
        # heretek-ai/tap, which Homebrew resolves to the registered
        # .../Taps/heretek-ai/homebrew-tap. Querying it could pass the
        # supplied directory against the registered copy's stale
        # description (the stub returns REGISTERED DESC for that name).
        mismatched = self.root / "Library" / "Taps" / "heretek-ai" / "tap"
        for directory in (mismatched, self.registered_tap):
            directory.mkdir(parents=True, exist_ok=True)
        with (
            mock.patch.object(generate_readme, "FORMULA_DIR", self.formula_dir),
            mock.patch.dict(os.environ, {"BREW_STUB_LOG": str(self.log)}),
            self.assertRaises(generate_readme.GenerateError),
        ):
            generate_readme.load_formulae(self.brew, tap_path=mismatched)
        self.assertFalse(self.log.exists())

    def test_formula_metadata_comes_from_isolated_tap(self) -> None:
        with (
            mock.patch.object(generate_readme, "FORMULA_DIR", self.formula_dir),
            mock.patch.dict(os.environ, {"BREW_STUB_LOG": str(self.log)}),
        ):
            # An inherited HOMEBREW_NO_REQUIRE_TAP_TRUST from the invoking
            # shell must not leak into the default (registered) query.
            os.environ.pop("HOMEBREW_NO_REQUIRE_TAP_TRUST", None)
            isolated = generate_readme.load_formulae(
                self.brew, tap_path=self.isolated_tap
            )
            registered = generate_readme.load_formulae(self.brew)
        self.assertEqual(isolated[0]["desc"], "ISOLATED DESC")
        self.assertEqual(registered[0]["desc"], "REGISTERED DESC")
        logged = self.log.read_text(encoding="utf-8")
        self.assertIn("heretek-ai/tap-cr173test/foo trust=1", logged)
        self.assertIn("heretek-ai/tap/foo trust=None", logged)

    def test_cask_metadata_comes_from_isolated_tap(self) -> None:
        with mock.patch.object(generate_readme, "CASK_DIR", self.cask_dir):
            isolated = generate_readme.load_casks(self.brew, tap_path=self.isolated_tap)
            registered = generate_readme.load_casks(self.brew)
        self.assertEqual(isolated[0]["desc"], "ISOLATED DESC")
        self.assertEqual(registered[0]["desc"], "REGISTERED DESC")

    def test_resolve_tap_path_argument_beats_env(self) -> None:
        env_value = str(
            self.root / "Library" / "Taps" / "heretek-ai" / "homebrew-tap-env"
        )
        with mock.patch.dict(os.environ, {"HERETEK_TAP_PATH": env_value}):
            self.assertEqual(
                generate_readme.resolve_tap_path(self.isolated_tap),
                self.isolated_tap,
            )
            self.assertEqual(generate_readme.resolve_tap_path(None), Path(env_value))
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertIsNone(generate_readme.resolve_tap_path(None))
            self.assertEqual(
                generate_readme.resolve_tap_path(Path("relative/tap")),
                REPO_ROOT / "relative/tap",
            )
        args = generate_readme.parse_args(
            ["--check", "--tap-path", str(self.isolated_tap)]
        )
        self.assertEqual(args.tap_path, self.isolated_tap)

    def test_test_local_tap_passes_isolated_tap_path(self) -> None:
        text = (REPO_ROOT / "scripts" / "test_local_tap.sh").read_text(encoding="utf-8")
        self.assertIn(
            'python3 scripts/generate_readme.py --check --tap-path "${TAP_INSTALL_PATH}"',
            text,
        )
        self.assertIn("HERETEK_TAP_PATH:-", text)

    def test_port_registry_table_honours_per_service_host(self) -> None:
        # Per-service host override regression (PR #178): a service may
        # bind the localhost name (an IP-literal listen host can break
        # its web UI), so its generated endpoint must use localhost while
        # other services keep the registry-wide bind host and the
        # documented always-binds-0.0.0.0 exception still wins.
        table = generate_readme.port_registry_table(
            {
                "bind_host": "127.0.0.1",
                "services": {
                    "named-service": {
                        "port": 18023,
                        "executable": "named-service daemon",
                        "host": "localhost",
                        "notes": "Set with -listen-host localhost.",
                    },
                    "plain": {
                        "port": 18099,
                        "executable": "plain",
                        "notes": "plain notes",
                    },
                    "wild": {
                        "port": 18098,
                        "executable": "wild",
                        "notes": "upstream always binds 0.0.0.0",
                    },
                },
            }
        )
        self.assertIn("`localhost:18023`", table)
        self.assertIn("`127.0.0.1:18099`", table)
        self.assertIn("`0.0.0.0:18098`", table)

    def test_port_registry_table_uses_registry_reserved_range(self) -> None:
        # CodeRabbit PR #260: classification must use the registry's
        # reserved_range bounds, not a hardcoded 18000-18199 window.
        table = generate_readme.port_registry_table(
            {
                "reserved_range": [18100, 18199],
                "services": {
                    "outside": {
                        "port": 18001,
                        "executable": "outside",
                        "notes": "outside configured reserved range",
                    },
                    "inside": {
                        "port": 18102,
                        "executable": "inside",
                        "notes": "inside configured reserved range",
                    },
                },
            }
        )
        self.assertLess(
            table.index("[`inside`]"),
            table.index("[`outside`]"),
            "registry-derived reserved_range must order reserved ports first",
        )

    def test_stub_brew_json_shape(self) -> None:
        # Guard against the stub drifting from brew_info_json's contract.
        document = generate_readme.brew_info_json(
            self.brew, "foo", tap_path=self.isolated_tap
        )
        self.assertIn("formulae", document)
        self.assertEqual(
            document["formulae"][0]["full_name"], "heretek-ai/tap-cr173test/foo"
        )
        json.loads(json.dumps(document))


if __name__ == "__main__":
    unittest.main()
