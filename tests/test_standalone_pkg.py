"""Tests for the standalone packaging pipeline (pkg/).

Covers pkg/packages.json, pkg/generate-manifest.py, pkg/validate-standalone.py
(pass + tampered SHA + Linuxbrew RPATH rejection), and pkg/build-standalone.sh.

Stdlib-only (unittest/tempfile/subprocess/json) plus gcc/patchelf/readelf/zstd
when available; ELF-dependent tests skip cleanly without a compiler.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = REPO_ROOT / "pkg"
GENERATE = PKG_DIR / "generate-manifest.py"
VALIDATE = PKG_DIR / "validate-standalone.py"
BUILD = PKG_DIR / "build-standalone.sh"
PACKAGES_JSON = PKG_DIR / "packages.json"
PINS_JSON = REPO_ROOT / ".github" / "upstream-pins.json"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"

CC = shutil.which("gcc") or shutil.which("cc")
PATCHELF = shutil.which("patchelf")
READELF = shutil.which("readelf")
ZSTD = shutil.which("zstd")
TAR = shutil.which("tar")

MAIN_C = "int demo_answer(void){return 42;}\nint main(void){return demo_answer()==42?0:1;}\n"
LIB_C = "int demo_answer(void){return 42;}\n"
FAKE_RPATH = "/home/" + "linuxbrew/.linuxbrew/opt/rocm-runtime/lib"


def run(cmd, **kwargs):
    kwargs.setdefault("encoding", "utf-8")
    kwargs.setdefault("errors", "replace")
    return subprocess.run(cmd, capture_output=True, text=True, check=False, **kwargs)


def compile_fixture(tmp: Path, *, rpath: str) -> Path:
    """Compile bin/heretek-demo + lib/libdemo.so with the given RUNPATH."""
    prefix = tmp / "prefix"
    (prefix / "bin").mkdir(parents=True)
    (prefix / "lib").mkdir(parents=True)
    (tmp / "main.c").write_text(MAIN_C, encoding="utf-8")
    (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
    exe = run([CC, f"-Wl,-rpath,{rpath}", "-o", str(prefix / "bin" / "heretek-demo"), str(tmp / "main.c")])
    assert exe.returncode == 0, exe.stderr
    lib = run([CC, "-shared", "-fPIC", f"-Wl,-rpath,{rpath}", "-o", str(prefix / "lib" / "libdemo.so"), str(tmp / "lib.c")])
    assert lib.returncode == 0, lib.stderr
    return prefix


def pack(prefix: Path, dest: Path) -> Path:
    # Pack via a file (not stdout text) so binary tar bytes survive intact.
    tar_path = dest.with_suffix(".tar")
    packed = run([TAR, "-C", str(prefix), "-cf", str(tar_path), "bin", "lib"])
    assert packed.returncode == 0, packed.stderr
    zstd = run([ZSTD, "-q", "-T0", "-19", "-o", str(dest), str(tar_path)])
    assert zstd.returncode == 0, zstd.stderr
    tar_path.unlink()
    return dest


def generate(tarball: Path, out: Path, *, binaries="bin/heretek-demo", package="heretek-demo", version="1.0.0"):
    result = run(
        [
            sys.executable, str(GENERATE),
            "--package", package, "--version", version, "--arch", "linux-x86_64",
            "--tarball", str(tarball), "--binaries", binaries,
            "--rocm-version", "10.3.0a20261126", "--out-dir", str(out),
        ]
    )
    assert result.returncode == 0, result.stderr
    return out


class TestPackagesJson(unittest.TestCase):
    def test_registry_shape_and_pins(self):
        self.assertTrue(PACKAGES_JSON.is_file())
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertEqual(data["schema_version"], 1)
        packages = data["packages"]
        self.assertTrue({"rocm-runtime", "libosmos", "gufo", "kyojin"}.issubset(packages))
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        rocm = pins["rocm"]["pinned_version"]
        for name, entry in packages.items():
            with self.subTest(package=name):
                self.assertEqual(entry["arch"], "linux-x86_64")
                self.assertEqual(entry["rpath_mode"], "origin")
                self.assertEqual(entry["rocm_version"], rocm)
                self.assertEqual(entry["repo"], pins["packages"][name]["repo"])
                self.assertEqual(entry["formula"], pins["packages"][name]["formula"])
                self.assertIsInstance(entry["binaries"], list)

    def test_libosmos_binaries_match_formula(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        formula = (REPO_ROOT / "Formula" / "libosmos.rb").read_text(encoding="utf-8")
        self.assertIn('bin.install "bin/osmos-api", "bin/osmos-serve"', formula)
        self.assertEqual(data["packages"]["libosmos"]["binaries"], ["bin/osmos-api", "bin/osmos-serve"])


class TestGenerateManifest(unittest.TestCase):
    def _dummy(self, tmp: Path) -> Path:
        tarball = tmp / "libosmos-0.21.1-linux-x86_64.tar.zst"
        tarball.write_bytes(b"dummy tarball payload\n")
        return tarball

    def test_dummy_tarball_produces_valid_manifest_and_sums(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = self._dummy(tmp)
            out = tmp / "out"
            result = run(
                [
                    sys.executable, str(GENERATE),
                    "--package", "libosmos", "--version", "0.21.1",
                    "--arch", "linux-x86_64", "--tarball", str(tarball),
                    "--binaries", "bin/osmos-api,bin/osmos-serve",
                    "--rocm-version", "10.3.0a20261126", "--out-dir", str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema_version"], 1)
            self.assertEqual(manifest["package"], "libosmos")
            self.assertEqual(manifest["latest"], "0.21.1")
            entry = manifest["releases"]["0.21.1"]["linux-x86_64"]
            self.assertEqual(entry["filename"], "libosmos-0.21.1-linux-x86_64.tar.zst")
            self.assertEqual(
                entry["sha256"], hashlib.sha256(tarball.read_bytes()).hexdigest()
            )
            self.assertEqual(entry["size_bytes"], tarball.stat().st_size)
            self.assertEqual(entry["binaries"], ["bin/osmos-api", "bin/osmos-serve"])
            shutil.copy(tarball, out / tarball.name)
            check = run(["sha256sum", "-c", "SHA256SUMS"], cwd=str(out))
            self.assertEqual(check.returncode, 0, check.stdout + check.stderr)

    def test_arch_with_underscore_accepted(self):
        # Regression: the arch allowlist must permit linux-x86_64.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = self._dummy(tmp)
            result = run(
                [
                    sys.executable, str(GENERATE),
                    "--package", "libosmos", "--version", "0.21.1",
                    "--arch", "linux-x86_64", "--tarball", str(tarball),
                    "--out-dir", str(tmp / "out"),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_invalid_package_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = self._dummy(tmp)
            result = run(
                [
                    sys.executable, str(GENERATE),
                    "--package", "Bad_Pkg", "--version", "0.21.1",
                    "--arch", "linux-x86_64", "--tarball", str(tarball),
                    "--out-dir", str(tmp / "out"),
                ]
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("invalid --package", result.stderr)

    def test_mismatched_tarball_name_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = tmp / "other-1.0-linux-x86_64.tar.zst"
            tarball.write_bytes(b"x")
            result = run(
                [
                    sys.executable, str(GENERATE),
                    "--package", "libosmos", "--version", "0.21.1",
                    "--arch", "linux-x86_64", "--tarball", str(tarball),
                    "--out-dir", str(tmp / "out"),
                ]
            )
            self.assertNotEqual(result.returncode, 0)

    def test_merge_preserves_prior_releases(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            first = tmp / "libosmos-0.21.1-linux-x86_64.tar.zst"
            first.write_bytes(b"v1")
            second = tmp / "libosmos-0.22.0-linux-x86_64.tar.zst"
            second.write_bytes(b"v2 longer")
            out1, out2 = tmp / "out1", tmp / "out2"
            r1 = run([
                sys.executable, str(GENERATE), "--package", "libosmos",
                "--version", "0.21.1", "--arch", "linux-x86_64",
                "--tarball", str(first), "--out-dir", str(out1),
            ])
            self.assertEqual(r1.returncode, 0, r1.stderr)
            r2 = run([
                sys.executable, str(GENERATE), "--package", "libosmos",
                "--version", "0.22.0", "--arch", "linux-x86_64",
                "--tarball", str(second), "--out-dir", str(out2),
                "--merge-manifest", str(out1 / "manifest.json"),
            ])
            self.assertEqual(r2.returncode, 0, r2.stderr)
            manifest = json.loads((out2 / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(sorted(manifest["releases"]), ["0.21.1", "0.22.0"])
            self.assertEqual(manifest["latest"], "0.22.0")


@unittest.skipUnless(CC and READELF and ZSTD and TAR, "needs gcc/readelf/zstd/tar")
class TestValidateStandalone(unittest.TestCase):
    def _release_dir(self, tmp: Path, *, rpath: str) -> Path:
        prefix = compile_fixture(tmp, rpath=rpath)
        release = tmp / "release"
        release.mkdir()
        tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
        generate(tarball, release)
        return release

    def test_valid_origin_fixture_passes(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_dir(Path(td), rpath="$ORIGIN/../lib")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_linuxbrew_rpath_fixture_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_dir(Path(td), rpath=FAKE_RPATH)
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Homebrew prefix", result.stderr)

    def test_tampered_sha_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_dir(Path(td), rpath="$ORIGIN/../lib")
            manifest_path = release / "manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            entry = manifest["releases"]["1.0.0"]["linux-x86_64"]
            entry["sha256"] = "0" * 64
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not match", result.stderr)

    def test_tampered_tarball_rejected_by_sums(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_dir(Path(td), rpath="$ORIGIN/../lib")
            tarball = release / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
            tarball.write_bytes(tarball.read_bytes() + b"tamper")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)


@unittest.skipUnless(CC and PATCHELF and READELF and ZSTD and TAR, "needs gcc/patchelf/readelf/zstd/tar")
class TestBuildStandalone(unittest.TestCase):
    def test_end_to_end_build_rewrites_and_validates(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            out = tmp / "out"
            result = run(
                [
                    "bash", str(BUILD),
                    "--package", "heretek-demo", "--version", "1.0.0",
                    "--input-dir", str(prefix), "--out-dir", str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            tarball = out / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
            self.assertTrue(tarball.is_file())
            self.assertTrue((out / "manifest.json").is_file())
            self.assertTrue((out / "SHA256SUMS").is_file())
            extracted_bin = out / "extracted" / "bin" / "heretek-demo"
            self.assertTrue(extracted_bin.is_file())
            rpath = run([READELF, "-d", str(extracted_bin)])
            self.assertIn("$ORIGIN/../lib", rpath.stdout)
            self.assertNotIn("linuxbrew", rpath.stdout)
            ran = run([str(extracted_bin)])
            self.assertEqual(ran.returncode, 0, ran.stderr)

    def test_dry_run_smoke_build(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            tool = prefix / "bin" / "smoke-tool"
            tool.write_text("#!/bin/sh\necho smoke\n", encoding="utf-8")
            tool.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash", str(BUILD),
                    "--package", "smoke-tool", "--version", "0.0.0-smoke",
                    "--input-dir", str(prefix), "--out-dir", str(out),
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            check = run(["sha256sum", "-c", "SHA256SUMS"], cwd=str(out))
            self.assertEqual(check.returncode, 0, check.stdout + check.stderr)

    def test_refuses_overwrite(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath="$ORIGIN/../lib")
            out = tmp / "out"
            first = run(
                [
                    "bash", str(BUILD),
                    "--package", "heretek-demo", "--version", "1.0.0",
                    "--input-dir", str(prefix), "--out-dir", str(out),
                ]
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            second = run(
                [
                    "bash", str(BUILD),
                    "--package", "heretek-demo", "--version", "1.0.0",
                    "--input-dir", str(prefix), "--out-dir", str(out),
                ]
            )
            self.assertNotEqual(second.returncode, 0)
            self.assertIn("already exists", second.stderr)


class TestWorkflow(unittest.TestCase):
    def test_workflow_yaml_and_permissions(self):
        import yaml

        self.assertTrue(WORKFLOW.is_file())
        workflow = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
        self.assertEqual(workflow["permissions"], {})
        jobs = workflow["jobs"]
        self.assertIn("validate", jobs)
        self.assertIn("publish", jobs)
        self.assertEqual(jobs["validate"]["permissions"], {"contents": "read"})
        self.assertEqual(jobs["publish"]["permissions"], {"contents": "write"})
        self.assertIn("validate", jobs["publish"]["needs"] if isinstance(jobs["publish"]["needs"], list) else [jobs["publish"]["needs"]])
        text = WORKFLOW.read_text(encoding="utf-8")
        for pin in ("actions/checkout@", "actions/upload-artifact@", "actions/setup-python@"):
            self.assertIn(pin, text)
        # Pins must be full SHAs (40 hex), never floating tags like @v4.
        self.assertNotRegex(text, r"actions/(?:checkout|upload-artifact|setup-python)@v\d")
        self.assertIn("gh release", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
