"""Regression tests for the Crucible standalone package and shadow policy.

Covers CodeRabbit PR #264 findings:
* plugin RPATH keeps both ``$ORIGIN`` and ``$ORIGIN/..`` so loading a
  plugin through upstream's ``lib/crucible/`` discovery symlink resolves
  co-installed ROCm libraries in ``lib/``;
* the PR shadow job must not select crucible on ubuntu-latest because it
  needs a host ROCm SDK that the runner does not provide.
"""

from __future__ import annotations

import ctypes
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
FORMULA = REPO_ROOT / "Formula" / "crucible.rb"
BUILD = REPO_ROOT / "pkg" / "build-standalone.sh"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"

CC = shutil.which("gcc") or shutil.which("cc")
PATCHELF = shutil.which("patchelf")
READELF = shutil.which("readelf")
ZSTD = shutil.which("zstd")
TAR = shutil.which("tar")

FAKE_RPATH = "/home/" + "linuxbrew/.linuxbrew/opt/rocm-runtime/lib"


def run(cmd, **kwargs):
    kwargs.setdefault("encoding", "utf-8")
    kwargs.setdefault("errors", "replace")
    return subprocess.run(cmd, capture_output=True, text=True, check=False, **kwargs)


class TestCruciblePluginRpath(unittest.TestCase):
    def test_formula_plugin_rpath_keeps_origin_and_parent(self):
        formula = FORMULA.read_text(encoding="utf-8")
        match = re.search(r'(?m)^\s*runtime_rpath\s*=\s*"(?P<rpath>.+)"\s*$', formula)
        self.assertIsNotNone(match, "runtime_rpath assignment not found")
        rpath = match.group("rpath")
        self.assertIn("$ORIGIN", rpath)
        self.assertIn("$ORIGIN/..", rpath)
        # All five plugins get this patchelf RPATH, and the discovery
        # symlinks point at the real plugin files in lib/.
        self.assertIn('"patchelf", "--set-rpath", runtime_rpath', formula)
        self.assertIn('(lib/"crucible").install_symlink', formula)

    def test_shadow_selector_skips_crucible_without_rocm_sdk(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        match = re.search(
            r"(?ms)^\s*- name: Resolve shadow package\n.*?^\s*run: \|\n(?P<script>.*?)(?=^\s*- name:|\Z)",
            workflow,
        )
        self.assertIsNotNone(match, "Resolve shadow package step not found")
        script = match.group("script")
        self.assertIn('if [ "${detected}" = "crucible" ]; then', script)
        skip = re.search(
            r'(?ms)if \[ "\$\{detected\}" = "crucible" \]; then\n(.*?)\n\s*fi\n',
            script,
        )
        self.assertIsNotNone(skip)
        self.assertIn('detected=""', skip.group(1))
        self.assertIn("host ROCm SDK", skip.group(1))
        self.assertIn('detected="stump"', script)


class TestCrucibleManifestProvenance(unittest.TestCase):
    def test_manifest_commit_follows_source_archive_url(self):
        # CodeRabbit PR #268: update_upstream_commit_formula rewrites the
        # commit-archive URL/version/sha256 but not a literal manifest
        # commit. Derive upstream_commit from active_spec.url so a bump
        # keeps the manifest provenance aligned with the tarball.
        formula = FORMULA.read_text(encoding="utf-8")
        url_match = re.search(
            r'(?m)^\s*url\s+"(https://github\.com/jaedync/crucible-strix-halo/'
            r'archive/([0-9a-f]{40})\.tar\.gz)"',
            formula,
        )
        self.assertIsNotNone(url_match)
        initial_url, initial_commit = url_match.group(1), url_match.group(2)
        self.assertNotRegex(formula, r'upstream_commit:\s*"[0-9a-f]{40}"')
        self.assertIn("upstream_commit: upstream_commit,", formula)
        derivation = re.search(
            r"(?ms)^    upstream_commit = active_spec\.url.*?"
            r"^    odie .*? if upstream_commit\.nil\?$",
            formula,
        )
        self.assertIsNotNone(
            derivation, "formula must derive upstream_commit from active_spec.url"
        )
        bumped_commit = "0123456789abcdef0123456789abcdef01234567"
        bumped_url = initial_url.replace(initial_commit, bumped_commit)
        indented = "\n".join(line[4:] for line in derivation.group(0).splitlines())
        ruby = (
            "class StubSpec\n"
            f'  def url; "{bumped_url}"; end\n'
            "end\n"
            "class StubFormula\n"
            "  def active_spec; StubSpec.new; end\n"
            "  def odie(message); raise message; end\n"
            "  def install\n"
            f"{indented}\n"
            "    puts upstream_commit\n"
            "  end\n"
            "end\n"
            "StubFormula.new.install\n"
        )
        result = run(["ruby", "-e", ruby])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), bumped_commit)
        self.assertNotEqual(bumped_commit, initial_commit)


@unittest.skipUnless(
    CC and PATCHELF and READELF and ZSTD and TAR,
    "needs gcc/patchelf/readelf/zstd/tar",
)
class TestCrucibleDiscoveryAliasLoad(unittest.TestCase):
    def test_plugin_loads_through_discovery_symlink_after_standalone_relocation(self):
        # Probe the loader distinction from CodeRabbit's finding: the real
        # plugin gets $ORIGIN:$ORIGIN/.. after standalone relocation, the
        # discovery symlink lives in lib/crucible/, so its $ORIGIN/.. is
        # lib/ where the co-installed ROCm libraries live.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            lib = prefix / "lib"
            alias = lib / "crucible"
            alias.mkdir(parents=True)
            dep_c = tmp / "dep.c"
            plugin_c = tmp / "plugin.c"
            dep_c.write_text(
                "int crucible_dep_answer(void){return 42;}\n", encoding="utf-8"
            )
            plugin_c.write_text(
                "extern int crucible_dep_answer(void);\n"
                "int crucible_plugin_answer(void){return crucible_dep_answer();}\n",
                encoding="utf-8",
            )
            dep = lib / "libcrucible_test_dep.so"
            plugin = lib / "libcrucible_qwen4.so"
            built_dep = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-Wl,-soname,libcrucible_test_dep.so",
                    "-o",
                    str(dep),
                    str(dep_c),
                ]
            )
            self.assertEqual(built_dep.returncode, 0, built_dep.stderr)
            built_plugin = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(plugin),
                    str(plugin_c),
                    f"-L{lib}",
                    "-l:libcrucible_test_dep.so",
                ]
            )
            self.assertEqual(built_plugin.returncode, 0, built_plugin.stderr)
            # Simulate the formula's patchelf step before standalone
            # relocation: both relocatable entries plus Homebrew fallbacks.
            set_rpath = run(
                [
                    PATCHELF,
                    "--set-rpath",
                    f"$ORIGIN:$ORIGIN/..:{FAKE_RPATH}",
                    str(plugin),
                ]
            )
            self.assertEqual(set_rpath.returncode, 0, set_rpath.stderr)
            (alias / "libcrucible_qwen4.so").symlink_to("../libcrucible_qwen4.so")
            # The co-installed runtime parent would be lib/libamdhip64.so:
            # a matching dependency resolves only via the alias's $ORIGIN/..
            # (the plugin's own $ORIGIN is lib/crucible/).
            out = tmp / "out"
            built = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "crucible",
                    "--version",
                    "0.0.0-test",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            extract = tmp / "extract"
            extract.mkdir()
            unpack = run(
                [
                    "bash",
                    "-c",
                    f'zstd -d -c -- "{out}/crucible-0.0.0-test-linux-x86_64.tar.zst" | tar -xf - -C "{extract}"',
                ]
            )
            self.assertEqual(unpack.returncode, 0, unpack.stderr)
            extracted_plugin = extract / "lib" / "libcrucible_qwen4.so"
            rpath = run([READELF, "-d", str(extracted_plugin)])
            self.assertIn("$ORIGIN/..", rpath.stdout)
            self.assertNotIn("linuxbrew", rpath.stdout)
            # Load through the discovery alias: the loader expands $ORIGIN
            # from lib/crucible, so only $ORIGIN/.. finds lib/libcrucible_test_dep.so.
            loaded = ctypes.CDLL(
                str(extract / "lib" / "crucible" / "libcrucible_qwen4.so")
            )
            loaded.crucible_plugin_answer.restype = ctypes.c_int
            self.assertEqual(loaded.crucible_plugin_answer(), 42)


if __name__ == "__main__":
    unittest.main()
