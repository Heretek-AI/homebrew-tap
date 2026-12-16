"""Regression tests for issue #132: gufo/gufo-ds41 audit and upgrade."""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
GUFO = (REPO_ROOT / "Formula" / "gufo.rb").read_text(encoding="utf-8")
DS41 = (REPO_ROOT / "Formula" / "gufo-ds41.rb").read_text(encoding="utf-8")
PINS = json.loads(
    (REPO_ROOT / ".github" / "upstream-pins.json").read_text(encoding="utf-8")
)
PACKAGES = json.loads((REPO_ROOT / "pkg" / "packages.json").read_text(encoding="utf-8"))
PORTS = json.loads(
    (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
)


def _load_update_formulae():
    path = REPO_ROOT / "scripts" / "update_formulae.py"
    spec = importlib.util.spec_from_file_location("update_formulae_audit", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class TestGufoAudit(unittest.TestCase):
    def test_gufo_pins_release_v0_40_0_with_matching_archive(self):
        self.assertIn(
            "https://github.com/gufo-org/gufo/archive/refs/tags/v0.40.0.tar.gz",
            GUFO,
        )
        self.assertNotIn('version "0.40.0"', GUFO)
        self.assertIn(
            'sha256 "dbc70f3cdfc6fbfe1122db3cb3a7fa8a81be89cf7f28dc71217bf278907ef560"',
            GUFO,
        )
        self.assertIn("url :stable", GUFO)
        self.assertIn("strategy :github_latest", GUFO)

    def test_gufo_ds41_pins_extension_v0_7_0_and_flake_gufo_commit(self):
        rev = "f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21"
        self.assertIn(f"https://github.com/gufo-org/gufo/archive/{rev}.tar.gz", DS41)
        self.assertIn(
            'sha256 "18360d43019c3eb954e17af7b0a9d933be979c09d7fe7b1efe7265ef45232a02"',
            DS41,
        )
        self.assertIn('version "0.7.0-gufof816a9b"', DS41)
        self.assertIn(
            "https://github.com/franzmoca/ds41-gufo-extension/archive/refs/tags/v0.7.0.tar.gz",
            DS41,
        )
        self.assertIn(
            'sha256 "8f300f1821de34e980c1fd1084cbd1d3509947487241005be1acfbb420b11eaf"',
            DS41,
        )

    def test_ds41_extension_version_is_derived_not_hardcoded_in_docs(self):
        # Caveats and build-manifest must interpolate the staged resource
        # version instead of freezing a literal release string.
        self.assertIn("def extension_version", DS41)
        self.assertIn('resource("ds41-gufo-extension").version.to_s', DS41)
        self.assertIn("ds41-gufo-extension (v#{extension_version})", DS41)
        self.assertIn("ds41-gufo-extension@v#{extension_version}", DS41)
        self.assertNotIn("ds41-gufo-extension@v0.", DS41)
        self.assertNotIn("ds41-gufo-extension (v0.", DS41)

    def test_ds41_has_no_service_block_and_requires_manual_launch(self):
        # Issue #132 finding 2: `gufo-ds41 serve` without a model exits 2 and
        # crash-looped under brew services. Removal is the documented fix.
        self.assertNotIn("service do", DS41)
        self.assertIn("There is no brew service block", DS41)
        self.assertIn("gufo-ds41 serve llm", DS41)
        self.assertNotIn("gufo-ds41", PORTS["services"])

    def test_gufo_service_requires_model_path(self):
        self.assertIn("service do", GUFO)
        self.assertIn('"--model", var/"gufo/model.gguf"', GUFO)
        self.assertIn("gufo serve llm", GUFO)
        self.assertIn("#{var}/gufo/model.gguf", GUFO)

    def test_optional_xrt_patch_is_anchored_and_fails_closed(self):
        # Both formulae share the same targeted helper; the old whole-block
        # verbatim heredocs and fragile multi-line inreplace block are gone.
        for name, source in (("gufo", GUFO), ("gufo-ds41", DS41)):
            with self.subTest(formula=name):
                self.assertIn(
                    "find_path(GUFO_XRT_INCLUDE_DIR NAMES xrt/xrt_bo.h", source
                )
                self.assertIn(
                    "if(GUFO_XRT_INCLUDE_DIR AND GUFO_XRT_COREUTIL_LIBRARY)", source
                )
                self.assertIn("unset(_GUFO_XRT_CONFIG_PREFIX)", source)
                self.assertIn("refusing to disable the NPU backend", source)
                self.assertNotIn("upstream_xrt = <<~CMAKE", source)
                self.assertNotIn("guarded_module = <<~CMAKE", source)
                self.assertNotIn('inreplace "CMakeLists.txt" do |s|', source)

    def test_npu_option_parity_and_current_cmake_flags(self):
        for name, source in (("gufo", GUFO), ("gufo-ds41", DS41)):
            with self.subTest(formula=name):
                self.assertIn('option "with-npu"', source)
                self.assertIn("unless xrt_path", source)
                self.assertIn("-DGUFO_BUILD_TOOLS=#{tools_flag}", source)
                self.assertIn("-DGUFO_RELEASE_VERSION=", source)
                self.assertIn("-DGUFO_REVISION=", source)
                self.assertIn(
                    'revision = "v#{version}"'
                    if name == "gufo"
                    else 'version.to_s.split("-gufo").last',
                    source,
                )
                self.assertNotIn("-DGUFO_ENABLE_TOOLS=", source)
                self.assertNotIn("bench_q8_1", source)
                self.assertNotIn("simple_chat", source)

    def test_autobump_pins_track_release_tags_and_flake_lock(self):
        gufo_pin = PINS["packages"]["gufo"]
        ds41_pin = PINS["packages"]["gufo-ds41"]
        self.assertEqual(gufo_pin["track"], "release")
        self.assertEqual(gufo_pin.get("autobump"), "release")
        self.assertEqual(ds41_pin["track"], "release")
        self.assertEqual(ds41_pin.get("autobump"), "release_lock")
        self.assertEqual(PACKAGES["packages"]["gufo"]["version"], "0.40.0")

    def test_release_lock_regex_matches_live_ds41_formula(self):
        module = _load_update_formulae()
        resource_re, main_re = module._release_lock_patterns(
            "franzmoca/ds41-gufo-extension"
        )
        resource_match = resource_re.search(DS41)
        main_match = main_re.search(DS41)
        self.assertIsNotNone(resource_match)
        self.assertIsNotNone(main_match)
        self.assertEqual(resource_match.group(2), "v0.7.0")
        self.assertEqual(
            main_match.group(2), "f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21"
        )
        self.assertEqual(main_match.group(4), "0.7.0-gufof816a9b")


if __name__ == "__main__":
    unittest.main()
