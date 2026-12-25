"""Tests for the standalone packaging pipeline (pkg/).

Covers pkg/packages.json, pkg/generate-manifest.py, pkg/validate-standalone.py
(pass + tampered SHA + Linuxbrew RPATH rejection), and pkg/build-standalone.sh.

Stdlib-only (unittest/tempfile/subprocess/json) plus gcc/patchelf/readelf/zstd
when available; ELF-dependent tests skip cleanly without a compiler.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import shlex
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import textwrap
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = REPO_ROOT / "pkg"
GENERATE = PKG_DIR / "generate-manifest.py"
VALIDATE = PKG_DIR / "validate-standalone.py"
BUILD = PKG_DIR / "build-standalone.sh"
PACKAGES_JSON = PKG_DIR / "packages.json"
PINS_JSON = REPO_ROOT / ".github" / "upstream-pins.json"
SPECS = REPO_ROOT / ".github" / "validation-specs.json"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"


def standalone_packages():
    return json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))["packages"]


CC = shutil.which("gcc") or shutil.which("cc")
PATCHELF = shutil.which("patchelf")
READELF = shutil.which("readelf")
OBJDUMP = shutil.which("objdump")
OBJCOPY = shutil.which("objcopy")
ZSTD = shutil.which("zstd")
TAR = shutil.which("tar")

MAIN_C = (
    "int demo_answer(void){return 42;}\nint main(void){return demo_answer()==42?0:1;}\n"
)
LIB_C = "int demo_answer(void){return 42;}\n"
FAKE_RPATH = "/home/" + "linuxbrew/.linuxbrew/opt/rocm-runtime/lib"
ICECAST_BUNDLED_LIBS = (
    ("libigloo", "libigloo.so.0"),
    ("rhash", "librhash.so.1"),
    ("theora", "libtheora.so.1"),
    ("speex", "libspeex.so.1"),
    ("libxcrypt", "libcrypt.so.2"),
    ("openssl@4", "libssl.so.4"),
    ("openssl@4", "libcrypto.so.4"),
)
ICECAST_LIBRARY_SONAMES = tuple(lib for _, lib in ICECAST_BUNDLED_LIBS)
ICECAST_LAUNCHER_TEMPLATE = (
    "#!/bin/bash\n"
    'ICECAST_REAL_BIN="{prefix}/opt/icecast/libexec/icecast.real"\n'
    'ICECAST_SAMPLE="{prefix}/opt/icecast/share/icecast/icecast.xml"\n'
    'ICECAST_VAR_DEFAULT="{prefix}/var/icecast"\n'
)


def run(cmd, **kwargs):
    kwargs.setdefault("encoding", "utf-8")
    kwargs.setdefault("errors", "replace")
    return subprocess.run(cmd, capture_output=True, text=True, check=False, **kwargs)


def stage_icecast_keg(
    keg: Path,
    *,
    baked_prefix: str = "/opt/brew",
    deps_root: Path | None = None,
    create_sample_dir: bool = True,
    launcher_target: Path | None = None,
) -> Path:
    """Create the Icecast keg fixture stages shared by relocation tests."""
    (keg / "bin").mkdir(parents=True, exist_ok=True)
    (keg / "libexec").mkdir(parents=True, exist_ok=True)
    if create_sample_dir:
        (keg / "share" / "icecast").mkdir(parents=True, exist_ok=True)
    launcher = keg / "libexec" / "icecast"
    if launcher_target is not None:
        launcher.symlink_to(launcher_target)
    else:
        launcher.write_text(
            ICECAST_LAUNCHER_TEMPLATE.format(prefix=baked_prefix),
            encoding="utf-8",
        )
        launcher.chmod(0o755)
    (keg / "bin" / "icecast").symlink_to(launcher)
    deps = deps_root if deps_root is not None else keg
    for dep, lib in ICECAST_BUNDLED_LIBS:
        dep_dir = deps / "opt" / dep / "lib"
        dep_dir.mkdir(parents=True, exist_ok=True)
        (dep_dir / lib).write_bytes(b"stub")
    return launcher


def run_icecast_build(input_dir: Path, out: Path, *, timeout: int | None = None):
    """Run the standalone builder on an Icecast fixture in dry-run mode."""
    return run(
        [
            "bash",
            str(BUILD),
            "--package",
            "icecast",
            "--version",
            "2.5.0",
            "--input-dir",
            str(input_dir),
            "--out-dir",
            str(out),
            "--script-only",
            "--dry-run",
        ],
        timeout=timeout,
    )


_HOST_CRT_INJECTS_V3: bool | None = None


def host_crt_injects_v3() -> bool:
    """True when host Scrt1.o injects x86-64-v3 even for -march=x86-64 links (Ubuntu 26.04)."""
    global _HOST_CRT_INJECTS_V3
    if _HOST_CRT_INJECTS_V3 is not None:
        return _HOST_CRT_INJECTS_V3
    if not (CC and READELF):
        _HOST_CRT_INJECTS_V3 = False
        return False
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        src = tmp / "probe.c"
        exe = tmp / "probe"
        src.write_text("int main(void){return 0;}\n", encoding="utf-8")
        res = run(
            [CC, "-O2", "-march=x86-64", "-mtune=generic", "-o", str(exe), str(src)]
        )
        if res.returncode != 0:
            _HOST_CRT_INJECTS_V3 = False
            return False
        notes = run([READELF, "-n", "--", str(exe)])
        _HOST_CRT_INJECTS_V3 = "x86-64-v3" in notes.stdout
        return _HOST_CRT_INJECTS_V3


def strip_host_crt_v3_note(path: Path) -> None:
    """Remove host CRT x86-64-v3 property note from baseline test fixtures on Ubuntu 26.04."""
    if OBJCOPY and host_crt_injects_v3():
        res = run([OBJCOPY, "--remove-section=.note.gnu.property", str(path)])
        assert res.returncode == 0, res.stderr


def compile_fixture(tmp: Path, *, rpath: str) -> Path:
    """Compile bin/heretek-demo + lib/libdemo.so with the given RUNPATH."""
    prefix = tmp / "prefix"
    (prefix / "bin").mkdir(parents=True)
    (prefix / "lib").mkdir(parents=True)
    (tmp / "main.c").write_text(MAIN_C, encoding="utf-8")
    (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
    demo = prefix / "bin" / "heretek-demo"
    exe = run(
        [
            CC,
            "-march=x86-64",
            "-mtune=generic",
            f"-Wl,-rpath,{rpath}",
            "-o",
            str(demo),
            str(tmp / "main.c"),
        ]
    )
    assert exe.returncode == 0, exe.stderr
    strip_host_crt_v3_note(demo)
    lib_path = prefix / "lib" / "libdemo.so"
    lib = run(
        [
            CC,
            "-shared",
            "-fPIC",
            "-march=x86-64",
            "-mtune=generic",
            f"-Wl,-rpath,{rpath}",
            "-o",
            str(lib_path),
            str(tmp / "lib.c"),
        ]
    )
    assert lib.returncode == 0, lib.stderr
    strip_host_crt_v3_note(lib_path)
    return prefix


def homebrew_interp_prefix(tmp: Path, interp: str | None = None) -> Path:
    """Prefix whose bin/heretek-demo carries ``interp`` as PT_INTERP.

    Defaults to the Homebrew loader; pass an explicit loader (e.g.
    ``/nonexistent/ld-linux-x86-64.so.2``) for allowlist regressions.
    """
    prefix = tmp / "prefix"
    (prefix / "bin").mkdir(parents=True)
    (prefix / "lib").mkdir(parents=True)
    demo = prefix / "bin" / "heretek-demo"
    if CC:
        src = tmp / "interp-fixture.c"
        src.write_text("int main(void){return 0;}\n", encoding="utf-8")
        comp = run(
            [CC, "-O2", "-march=x86-64", "-mtune=generic", "-o", str(demo), str(src)]
        )
        assert comp.returncode == 0, comp.stderr
        strip_host_crt_v3_note(demo)
    else:
        shutil.copy(Path("/bin/true"), demo)
        strip_host_crt_v3_note(demo)
    demo.chmod(0o755)
    fake_loader = (
        interp if interp is not None else "/home/" + "linuxbrew/.linuxbrew/lib/ld.so"
    )
    rewrite = run([PATCHELF, "--set-interpreter", fake_loader, str(demo)])
    assert rewrite.returncode == 0, rewrite.stderr
    return prefix


STATIC_NOLIBC_C = '__asm__(".globl _start\\n_start:\\n mov $60,%rax\\n xor %rdi,%rdi\\n syscall\\n");\n'


def compile_static_prefix(tmp: Path) -> Path | None:
    """Prefix whose bin/static-tool is a fully static EXEC, or None.

    Mirrors notifuse's CGO_ENABLED=0 Go server: an EXEC with no .dynamic
    section, which patchelf rejects with "cannot find section
    '.dynamic'". Built with -nostdlib/-nostartfiles so no static libc
    is needed; returns None when the toolchain cannot link it (callers
    skipTest then) instead of failing the suite on such hosts.
    """
    prefix = tmp / "prefix"
    (prefix / "bin").mkdir(parents=True)
    (tmp / "static-nolibc.c").write_text(STATIC_NOLIBC_C, encoding="utf-8")
    linked = run(
        [
            CC,
            "-static",
            "-nostdlib",
            "-nostartfiles",
            "-o",
            str(prefix / "bin" / "static-tool"),
            str(tmp / "static-nolibc.c"),
        ]
    )
    if linked.returncode != 0:
        return None
    tool = prefix / "bin" / "static-tool"
    probe = run([READELF, "-d", str(tool)])
    if "There is no dynamic section" not in probe.stdout:
        return None
    if run([str(tool)]).returncode != 0:
        return None
    return prefix


def write_minimal_static_elf(path: Path, interp: str | bytes | None) -> None:
    """Write a minimal EXEC with no .dynamic section and optional PT_INTERP.

    Models a statically linked EXEC that still carries a PT_INTERP header,
    which check_elf_rpath's static exemption must not let bypass the
    interpreter allowlist.
    """
    phnum = 2 if interp else 1
    phoff = 64
    phentsize = 56
    data_off = phoff + phentsize * phnum
    if isinstance(interp, bytes):
        interp_bytes = interp + b"\x00"
    else:
        interp_bytes = interp.encode("utf-8") + b"\x00" if interp else b""
    e_ident = b"\x7fELF" + bytes([2, 1, 1, 0]) + b"\x00" * 8
    ehdr = e_ident + struct.pack(
        "<HHIQQQIHHHHHH",
        2,
        62,
        1,
        0x400000,
        phoff,
        0,
        0,
        64,
        phentsize,
        phnum,
        0,
        0,
        0,
    )
    load = struct.pack(
        "<IIQQQQQQ", 1, 5, 0, 0x400000, 0x400000, data_off, data_off, 0x1000
    )
    headers = ehdr + load
    if interp:
        headers += struct.pack(
            "<IIQQQQQQ",
            3,
            4,
            data_off,
            0x400000 + data_off,
            0x400000 + data_off,
            len(interp_bytes),
            len(interp_bytes),
            1,
        )
    path.write_bytes(headers + interp_bytes)


def pack(prefix: Path, dest: Path, dirs: tuple[str, ...] = ("bin", "lib")) -> Path:
    # Pack via a file (not stdout text) so binary tar bytes survive intact.
    tar_path = dest.with_suffix(".tar")
    packed = run([TAR, "-C", str(prefix), "-cf", str(tar_path), *dirs])
    assert packed.returncode == 0, packed.stderr
    zstd = run([ZSTD, "-q", "-T0", "-19", "-o", str(dest), str(tar_path)])
    assert zstd.returncode == 0, zstd.stderr
    tar_path.unlink()
    return dest


def generate(
    tarball: Path,
    out: Path,
    *,
    binaries="bin/heretek-demo",
    package="heretek-demo",
    version="1.0.0",
):
    result = run(
        [
            sys.executable,
            str(GENERATE),
            "--package",
            package,
            "--version",
            version,
            "--arch",
            "linux-x86_64",
            "--tarball",
            str(tarball),
            "--binaries",
            binaries,
            "--rocm-version",
            "10.3.0a20261126",
            "--out-dir",
            str(out),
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
        self.assertTrue(
            {"rocm-runtime", "libosmos", "gufo", "kyojin"}.issubset(packages)
        )
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        rocm = pins["rocm"]["pinned_version"]
        # ROCm packages are identified independently of the packages.json
        # field itself: an enabled upstream-pins "rocm" variant means the
        # package must carry rocm_version (CodeRabbit #160 OLp). Keying off
        # field presence would silently pass a ROCm package that lost it.
        rocm_packages = {
            name
            for name, pin in pins["packages"].items()
            if (pin.get("variants") or {}).get("rocm", {}).get("status") == "enabled"
        }
        for name, entry in packages.items():
            with self.subTest(package=name):
                self.assertEqual(entry["arch"], "linux-x86_64")
                self.assertEqual(entry["rpath_mode"], "origin")
                if name in rocm_packages:
                    self.assertIn("rocm_version", entry)
                    self.assertEqual(entry["rocm_version"], rocm)
                self.assertEqual(entry["repo"], pins["packages"][name]["repo"])
                self.assertEqual(entry["formula"], pins["packages"][name]["formula"])
                self.assertIsInstance(entry["binaries"], list)

    def test_no_unallowlisted_script_only_packages(self):
        # Phase 3B scope gate: the tap is a Linux x86_64 compiled/AI/ROCm
        # build factory. script_only remains only for the two explicitly
        # allowlisted AI wrappers (artlite, kyojin); standard web apps were
        # pruned in feat/decouple-proxmoxve.
        script_only = {
            name
            for name, entry in standalone_packages().items()
            if entry.get("script_only")
        }
        self.assertLessEqual(script_only, {"artlite", "kyojin"})

    def test_artlite_standalone_registration_and_text_keg(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("artlite", data["packages"])
        entry = data["packages"]["artlite"]
        formula = (REPO_ROOT / "Formula" / "artlite.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "artlite")
        self.assertEqual(entry["repo"], "artlite-project/artlite")
        self.assertEqual(entry["version"], "0.1.0.20261219074115-gitc39d48c")
        self.assertEqual(
            entry["binaries"],
            [
                "bin/artlite-server",
                "bin/artlite-cli",
                "bin/artlite-bench",
                "bin/artlite-probe",
            ],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            "https://github.com/artlite-project/artlite/archive/"
            "c39d48c0a9cb8b107a060b29b98de989c3b7c6cc.tar.gz",
            formula,
        )
        self.assertIn(
            'sha256 "a98dd97bd15d83a2e7428004582097d34ab0597f4211035ba19f10fc7d354677"',
            formula,
        )
        for fragment in (
            "depends_on arch: :x86_64",
            "depends_on :linux",
            'depends_on "python@3.12"',
            'depends_on "uv"',
            "artlite-server",
            "artlite-cli",
            "artlite-bench",
            "artlite-probe",
            "uv sync --locked --no-dev",
            "18160",
        ):
            self.assertIn(fragment, formula)
        # The note must carry the text-keg boundary, host prerequisites,
        # loopback port and the XDNA 2 NPU requirement.
        for fragment in (
            "Text keg",
            "var/artlite/xdna",
            "Python 3.12-3.14",
            "uv",
            "cmake >= 3.20",
            "C++23 compiler",
            "libdrm",
            "18160",
            "XDNA 2",
            "ARTLITE_ALLOW_ROOT=1",
            "relocate_artlite",
        ):
            self.assertIn(fragment, entry["note"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["artlite"]["port"]), 18160)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18160
        }
        self.assertEqual(claimed, {"artlite": 18160})
        service = re.search(r"service do\n(.*?)\n  end", formula, re.DOTALL)
        self.assertIsNotNone(service)
        self.assertIn('"--port", "18160"', service.group(1))
        self.assertIn("ARTLITE_PORT", service.group(1))

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["artlite"]
        self.assertEqual(pin["repo"], "artlite-project/artlite")
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(pin["branch"], "main")
        self.assertEqual(
            pin["variants"]["cpu"]["last_built_commit"],
            "c39d48c0a9cb8b107a060b29b98de989c3b7c6cc",
        )
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )["formulas"]["artlite"]
        self.assertEqual(specs["binaries"], entry["binaries"])
        self.assertEqual(specs["cpu"]["required_libs"], [])
        self.assertEqual(
            specs["cpu"]["version_cmd"], ["bin/artlite-server", "--version"]
        )
        self.assertEqual(specs["cpu"]["help_cmd"], ["bin/artlite-server", "--help"])

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("artlite", standalone_packages())
        self.assertIn("artlite", standalone_packages())
        self.assertTrue(standalone_packages()["artlite"].get("script_only"))
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        script_only_composite = re.search(
            r"if \[ \"\$\{PACKAGE\}\" = \"kyojin\" \][^\n]*\n[^\n]*extra_args\+=\(--script-only\)",
            composite,
        )
        self.assertTrue(standalone_packages()["artlite"].get("script_only"))

        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_artlite()", builder)
        self.assertIn('ARTLITE_PYTHON="python3"', builder)
        self.assertIn("ARTLITE_ALLOW_ROOT=1", builder)

    def test_relocate_artlite_nondefault_prefix_and_root(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            libexec = prefix / "libexec"
            libexec.mkdir()
            (libexec / "artlite-version").write_text(
                'ARTLITE_VERSION="0.1.0.test"\n'
                'ARTLITE_SOURCE_DIR="/opt/brew/opt/artlite/libexec/artlite-src"\n'
                'ARTLITE_VAR_ROOT="/opt/brew/var/artlite"\n'
                'ARTLITE_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'ARTLITE_UV="/opt/brew/opt/uv/bin/uv"\n',
                encoding="utf-8",
            )
            (libexec / "artlite-common.sh").write_text(
                '#!/usr/bin/env bash\nsource "/opt/brew/opt/artlite/libexec/artlite-version"\n',
                encoding="utf-8",
            )
            (libexec / "artlite-bootstrap").write_text(
                "#!/usr/bin/env bash\n"
                'source "/opt/brew/opt/artlite/libexec/artlite-common.sh"\n'
                'exec "/opt/brew/opt/artlite/libexec/artlite-state-current.py"\n',
                encoding="utf-8",
            )
            wrapper = libexec / "artlite-server"
            wrapper.write_text(
                "#!/usr/bin/env bash\n"
                'source "/opt/brew/opt/artlite/libexec/artlite-common.sh"\n',
                encoding="utf-8",
            )
            for path in (
                libexec / "artlite-common.sh",
                libexec / "artlite-bootstrap",
                wrapper,
            ):
                path.chmod(0o755)
            (prefix / "bin" / "artlite-server").symlink_to(wrapper)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "artlite",
                    "--version",
                    "0.1.0.test",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_version = (
                out / "extracted" / "libexec" / "artlite-version"
            ).read_text(encoding="utf-8")
            self.assertIn("ARTLITE_PACKAGE_ROOT=", extracted_version)
            self.assertIn('ARTLITE_PYTHON="python3"', extracted_version)
            self.assertIn('ARTLITE_UV="uv"', extracted_version)
            self.assertIn(
                'ARTLITE_SOURCE_DIR="$ARTLITE_PACKAGE_ROOT/libexec/artlite-src"',
                extracted_version,
            )
            self.assertIn(
                'ARTLITE_VAR_ROOT="${ARTLITE_VAR:-$ARTLITE_PACKAGE_ROOT/var/artlite}"',
                extracted_version,
            )
            self.assertIn("ARTLITE_ALLOW_ROOT=1", extracted_version)
            self.assertNotIn("/opt/brew", extracted_version)
            for name in ("artlite-common.sh", "artlite-bootstrap", "artlite-server"):
                text = (out / "extracted" / "libexec" / name).read_text(
                    encoding="utf-8"
                )
                self.assertNotIn("/opt/brew", text)
                self.assertIn("readlink -f", text)

    def test_distributed_llama_registration_and_pinned_source(self):
        # distributed-llama builds the upstream C++11 Makefile targets from
        # the pinned v0.17.1 source tarball (upstream publishes no release
        # binary assets; -march=native patched to portable AVX2 baseline).
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("distributed-llama", data["packages"])
        entry = data["packages"]["distributed-llama"]
        formula = (REPO_ROOT / "Formula" / "distributed-llama.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "distributed-llama")
        self.assertEqual(entry["repo"], "b4rtaz/distributed-llama")
        self.assertEqual(entry["version"], "0.17.1_1")
        self.assertTrue(entry.get("allow_avx2"))
        self.assertEqual(
            entry["binaries"],
            ["bin/distributed-llama", "bin/dllama", "bin/dllama-api"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_distributed_llama", entry["note"])
        self.assertIn("AVX2", entry["note"])
        self.assertIn("not bundled", entry["note"].lower())
        self.assertIn("18135", entry["note"])
        self.assertIn("Vulkan", entry["note"])
        self.assertIn("no authentication", entry["note"].lower())
        self.assertIn("archive/refs/tags/v0.17.1.tar.gz", formula)
        self.assertIn(
            "4f37f917e8525ccbe404010a29c4897db4a5a520d838b36c0ef16eb2963bb094",
            formula,
        )
        self.assertIn('license "MIT"', formula)
        self.assertIn("CXXFLAGS += -march=native -mtune=native", formula)
        self.assertIn("CXXFLAGS += -mavx2 -mfma -mf16c -mtune=generic", formula)
        self.assertIn('bin.install "dllama", "dllama-api"', formula)
        self.assertIn('(bin/"distributed-llama")', formula)
        self.assertIn('DLLAMA_HOST: "127.0.0.1"', formula)
        self.assertIn('DLLAMA_PORT: "18135"', formula)
        self.assertIn('pkgshare/"distributed-llama.env.example"', formula)
        self.assertIn("TLS reverse proxy", formula)
        self.assertIn("not bundled", formula)
        self.assertIn("model", formula.lower())

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["distributed-llama"]
        self.assertEqual(pin["repo"], "b4rtaz/distributed-llama")
        self.assertEqual(pin["branch"], "main")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["timeout_minutes"], 60)
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v0.17.1")
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["distributed-llama"]
        self.assertEqual(
            spec["binaries"],
            ["bin/distributed-llama", "bin/dllama", "bin/dllama-api"],
        )
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/distributed-llama", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/distributed-llama", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        port_cfg = ports["services"]["distributed-llama"]
        self.assertEqual(port_cfg["port"], 18135)
        self.assertEqual(port_cfg["executable"], "distributed-llama")
        self.assertTrue(port_cfg["configurable"])
        for name, cfg in ports["services"].items():
            if name != "distributed-llama":
                self.assertNotEqual(18135, int(cfg["port"]), name)

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("distributed-llama", standalone_packages())
        self.assertIn("distributed-llama", standalone_packages())
        # Native ELF binaries are present, so the publish job must NOT
        # force --script-only for this package.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertFalse(
            standalone_packages()["distributed-llama"].get("script_only", False)
        )

        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_distributed_llama()", builder)
        self.assertIn("\nrelocate_distributed_llama\n", builder)
        self.assertIn("DLLAMA_VAR_DEFAULT:", builder)

    def test_chandra_ocr_standalone_registration_and_port(self):
        # Chandra OCR 2 (datalab-to/chandra v0.3.0) is a Python base
        # install (no hf extra, no vLLM server/model weights bundled):
        # the standalone registry must match the pinned source tag, the
        # three upstream-named text launchers, the tap port 18147, and
        # the honest external-inference/licence/no-auth caveats.
        formula = (REPO_ROOT / "Formula" / "chandra-ocr.rb").read_text(encoding="utf-8")
        self.assertIn('license "Apache-2.0"', formula)
        self.assertIn(
            'url "https://github.com/datalab-to/chandra/archive/refs/tags/v0.3.0.tar.gz"',
            formula,
        )
        self.assertIn(
            'sha256 "6ec8ecf764fbeb815793209190bd402d274f85967af89bd750fa0d348a731a1b"',
            formula,
        )
        self.assertIn("OpenRAIL-M", formula)
        self.assertIn("VLLM_API_BASE", formula)
        self.assertIn("NO authentication", formula)
        self.assertRegex(formula, r"NOT\s+bundled")
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "python@3.12"', formula)
        self.assertIn('depends_on "zlib-ng-compat"', formula)
        self.assertIn("18147", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("chandra-ocr", data["packages"])
        entry = data["packages"]["chandra-ocr"]
        self.assertEqual(entry["formula"], "chandra-ocr")
        self.assertEqual(entry["repo"], "datalab-to/chandra")
        self.assertEqual(entry["version"], "0.3.0")
        self.assertEqual(
            entry["binaries"],
            ["bin/chandra", "bin/chandra_app", "bin/chandra_vllm"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_chandra", entry["note"])
        self.assertIn("18147", entry["note"])
        self.assertIn("OpenRAIL-M", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["chandra-ocr"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cuda"]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["chandra-ocr"]["binaries"], entry["binaries"]
        )
        self.assertEqual(
            specs["formulas"]["chandra-ocr"]["cpu"]["version_cmd"],
            ["bin/chandra", "--version"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["chandra-ocr"]["port"]), 18147)
        low, high = ports["reserved_range"]
        self.assertTrue(low <= 18147 <= high)
        self.assertEqual(ports["services"]["chandra-ocr"]["executable"], "chandra_app")
        # The port-binding declaration must be visible to the repo
        # consistency checker (whose reserved range now covers 181xx).
        self.assertIn('CHANDRA_PORT: "18147"', formula)
        self.assertIn('CHANDRA_PORT_DEFAULT="18147"', formula)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("chandra-ocr", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_chandra\s*$")
        self.assertIn("CHANDRA_PYTHON=", builder)

    def test_libosmos_binaries_match_formula(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        formula = (REPO_ROOT / "Formula" / "libosmos.rb").read_text(encoding="utf-8")
        self.assertIn('bin.install "bin/osmos-api", "bin/osmos-serve"', formula)
        self.assertEqual(
            data["packages"]["libosmos"]["binaries"],
            ["bin/osmos-api", "bin/osmos-serve"],
        )

    def test_libosmos_registry_version_matches_formula(self):
        # Regression (PR #164): pkg/packages.json pinned 0.21.1 while the
        # formula installed 0.34.1, so build-standalone.yml's default path
        # failed its "built prefix version != requested version" check.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        formula = (REPO_ROOT / "Formula" / "libosmos.rb").read_text(encoding="utf-8")
        url_version = re.search(r"releases/download/v([^/]+)/", formula)
        self.assertIsNotNone(url_version, "formula url must carry a v<version> tag")
        self.assertEqual(data["packages"]["libosmos"]["version"], url_version.group(1))

    def test_libosmos_help_assertion_matches_new_help_format(self):
        # Regression (PR #164): upstream 0.34.1 prints "usage:" followed by
        # a newline ("usage:\n  osmos-api ..."), so the old
        # /usage: osmos-api/ assertion failed `brew test` on the ROCm bottle.
        # The formula's assertion must accept the newline-separated format.
        formula = (REPO_ROOT / "Formula" / "libosmos.rb").read_text(encoding="utf-8")
        match = re.search(
            r'assert_match\(/(.+?)/i,\s*pipe_output\("#\{bin\}/osmos-api --help',
            formula,
        )
        self.assertIsNotNone(match, "formula must assert on osmos-api --help output")
        assertion = re.compile(match.group(1), re.IGNORECASE)
        help_030 = (
            "usage:\n"
            "  osmos-api --config <pack-dir|osmos.json> [--port N] [--port-file <path>] [--host A]\n"
            "  osmos-api --tokenize --model <first shard>\n"
            "  osmos-api --version | --help | -h\n"
        )
        # The pre-0.34.1 single-line shape must no longer be required:
        # "usage: osmos-api" on one line is absent from the 0.34.1 output.
        self.assertNotIn("usage: osmos-api", help_030.lower())
        self.assertRegex(help_030, assertion)

    def test_crucible_standalone_registration_and_rocm_coinstall(self):
        # Crucible is a native C++/HIP + Rust engine built from the pinned
        # upstream commit 700d9f1. The standalone registration must list the
        # server and all six model plugins, co-install rocm-runtime through
        # the composite action (its plugins NEED libamdhip64.so), and keep
        # upstream's <exe_dir>/../lib/crucible/ plugin discovery working via
        # the relative lib/crucible symlinks under the standalone layout.
        formula = (REPO_ROOT / "Formula" / "crucible.rb").read_text(encoding="utf-8")
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("crucible", data["packages"])
        entry = data["packages"]["crucible"]
        self.assertEqual(entry["formula"], "crucible")
        self.assertEqual(entry["repo"], "jaedync/crucible-strix-halo")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["crucible"]["repo"])
        self.assertEqual(pins["packages"]["crucible"]["track"], "commit")
        self.assertEqual(pins["packages"]["crucible"]["branch"], "main")
        self.assertEqual(entry["rocm_version"], pins["rocm"]["pinned_version"])
        # Derive version and source commit from the live formula so a
        # consistent commit bump (formula + registry + pins) still passes;
        # never freeze the current pin or compare source selection with
        # historical last_built_commit.
        explicit = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(explicit)
        formula_version = explicit.group(1)
        self.assertEqual(entry["version"], formula_version)
        url_match = re.search(
            r'(?m)^\s*url\s+"https://github\.com/jaedync/crucible-strix-halo/archive/'
            r'([0-9a-f]{40})\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_match, "formula must pin a commit archive URL")
        source_commit = url_match.group(1)
        version_commit = re.search(r"-git([0-9a-f]{7,40})$", formula_version)
        self.assertIsNotNone(version_commit, formula_version)
        self.assertTrue(source_commit.startswith(version_commit.group(1)))
        self.assertIn(f"/archive/{source_commit}.tar.gz", formula)
        families = ["qwen4", "flashnext", "glm5next", "inkling2", "deepseekv41", "nemochonk"]
        self.assertEqual(entry["binaries"], ["bin/crucible"])
        self.assertEqual(
            entry["libraries"], [f"lib/libcrucible_{family}.so" for family in families]
        )
        self.assertIn("rocm-runtime", entry["note"])
        self.assertIn("lib/crucible", entry["note"])
        self.assertIn("18159", entry["note"])
        # Formula build contract: CMake/Ninja portable plugin targets with
        # embedded RPATH off, static codec Rust server, patchelf to the
        # shared rocm-runtime keg, and the lib/crucible discovery symlinks.
        self.assertIn('depends_on "heretek-ai/tap/rocm-runtime"', formula)
        self.assertIn("-DCRUCIBLE_EMBED_RPATH=OFF", formula)
        self.assertIn("-DROCM_PATH=#{rocm}", formula)
        self.assertIn("-DHIPCC=#{hipcc}", formula)
        self.assertIn("-DGPU_ARCH=gfx1151", formula)
        self.assertIn("-DQWEN4_MODEL_TARGET=ON", formula)
        self.assertIn("-DQWEN4_MODEL_TARGET=OFF", formula)
        for target in (
            "crucible_plugin",
            "crucible_plugin_glm5next",
            "crucible_plugin_inkling2",
            "crucible_plugin_deepseekv41",
            "crucible_plugin_nemochonk",
        ):
            self.assertIn(target, formula)
        self.assertIn("CRUCIBLE_STATIC_CODECS", formula)
        self.assertIn("CRUCIBLE_STATIC_CODECS_DIR", formula)
        self.assertIn('std_cargo_args(path: "rust/crucible-server")', formula)
        self.assertIn('"patchelf", "--set-rpath", runtime_rpath', formula)
        self.assertIn('(lib/"crucible").install_symlink', formula)
        # Port agreement: registry, service block and upstream default note.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["crucible"]["port"], 18159)
        service_port = re.search(r'"--port", "([0-9]+)"', formula)
        self.assertIsNotNone(service_port)
        self.assertEqual(int(service_port.group(1)), 18159)
        for name, cfg in ports["services"].items():
            if name != "crucible":
                self.assertNotEqual(18159, int(cfg["port"]), name)
        # Validation spec must name the unified CLI and require libamdhip64.
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["crucible"]
        self.assertEqual(spec["binaries"], ["bin/crucible"])
        self.assertEqual(spec["rocm"]["required_libs"], ["libamdhip64.so"])
        self.assertEqual(spec["rocm"]["version_cmd"], ["bin/crucible", "--version"])
        self.assertEqual(spec["rocm"]["help_cmd"], ["bin/crucible", "--help"])
        # Standalone dispatch, co-install condition and script-only exclusion.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("crucible", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertTrue(standalone_packages()["crucible"].get("rocm_coinstall"))
        self.assertFalse(standalone_packages()["crucible"].get("script_only", False))

    def test_relocate_owntone_rewrites_launcher_and_sample(self):
        # Behavioral: run the extracted relocate_owntone on a fixture keg
        # built under a non-default prefix (the layout the formula emits),
        # verifying launcher assignments become self-locating, the sample's
        # baked var paths become the seed token, and staged var dirs exist.
        builder = BUILD.read_text(encoding="utf-8")
        func = re.search(r"(?ms)^relocate_owntone\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        launcher_template = (
            "#!/usr/bin/env bash\n"
            'OWNTONE_REAL_BIN="{prefix}/opt/owntone/libexec/owntone.real"\n'
            'OWNTONE_SAMPLE="{prefix}/opt/owntone/share/owntone/owntone.conf"\n'
            'OWNTONE_PKG_SHARE="{prefix}/opt/owntone/share/owntone"\n'
            'OWNTONE_VAR_DEFAULT="{prefix}/var/owntone"\n'
            'OWNTONE_SQLITE_EXT="{prefix}/opt/owntone/lib/owntone/owntone-sqlext.so"\n'
        )
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            (stage / "libexec").mkdir(parents=True)
            (stage / "share" / "owntone").mkdir(parents=True)
            (stage / "lib" / "owntone").mkdir(parents=True)
            launcher = stage / "libexec" / "owntone"
            launcher.write_text(
                launcher_template.format(prefix="/opt/brew"), encoding="utf-8"
            )
            launcher.chmod(0o755)
            sample = stage / "share" / "owntone" / "owntone.conf"
            sample.write_text(
                'general {\n  uid = "nobody"\n'
                '  db_path = "/opt/brew/var/owntone/songs3.db"\n'
                '  bind_address = "127.0.0.1"\n}\n'
                "library {\n  port = 18104\n"
                '  directories = { "/opt/brew/var/owntone/music" }\n}\n',
                encoding="utf-8",
            )
            script = Path(td) / "run.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n'
                'PACKAGE="owntone"\n' + func.group(0) + "\nrelocate_owntone\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertNotIn("/opt/brew", relocated)
            self.assertIn(
                'OWNTONE_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/owntone.real"',
                relocated,
            )
            self.assertIn(
                'OWNTONE_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/owntone"',
                relocated,
            )
            self.assertIn(
                'OWNTONE_SQLITE_EXT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/owntone/owntone-sqlext.so"',
                relocated,
            )
            relocated_sample = sample.read_text(encoding="utf-8")
            self.assertNotIn("/opt/brew", relocated_sample)
            self.assertIn("__OWNTONE_VAR_TOKEN__/songs3.db", relocated_sample)
            self.assertIn("__OWNTONE_VAR_TOKEN__/music", relocated_sample)
            self.assertTrue((stage / "var" / "owntone" / "music").is_dir())
            self.assertTrue((stage / "var" / "owntone" / "cache").is_dir())
            # Foreign package gate: another package name is a no-op.
            other_launcher = stage / "libexec" / "owntone"
            other_launcher.write_text(
                launcher_template.format(prefix="/opt/brew"), encoding="utf-8"
            )
            other_script = Path(td) / "run-other.sh"
            other_script.write_text(
                f'STAGE_DIR="{stage}"\n'
                'PACKAGE="not-owntone"\n' + func.group(0) + "\nrelocate_owntone\n",
                encoding="utf-8",
            )
            other = run(["bash", str(other_script)])
            self.assertEqual(other.returncode, 0, other.stderr)
            self.assertIn("/opt/brew", other_launcher.read_text(encoding="utf-8"))

    def test_relocate_mythtv_standalone_launchers(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            for cmd in ("mythbackend", "mythtv-setup"):
                launcher = prefix / "bin" / cmd
                launcher.write_text(
                    "#!/usr/bin/env bash\n"
                    'MYTHTV_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"\n'
                    'MYTHTV_CONFDIR_DEFAULT="/opt/brew/etc/mythtv"\n'
                    'MYTHTV_VAR_DEFAULT="/opt/brew/var/mythtv"\n'
                    'export MYTHCONFDIR="${MYTHCONFDIR:-$MYTHTV_CONFDIR_DEFAULT}"\n'
                    'exec "$MYTHTV_ROOT/libexec/mythtv/bin/' + cmd + '" "$@"\n',
                    encoding="utf-8",
                )
                launcher.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "mythtv",
                    "--version",
                    "36.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for cmd in ("mythbackend", "mythtv-setup"):
                extracted = (out / "extracted" / "bin" / cmd).read_text(
                    encoding="utf-8"
                )
                self.assertIn(
                    'MYTHTV_CONFDIR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../etc/mythtv"',
                    extracted,
                )
                self.assertIn(
                    'MYTHTV_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/mythtv"',
                    extracted,
                )
                self.assertNotIn("/opt/brew", extracted)
            self.assertTrue((out / "extracted" / "etc" / "mythtv").is_dir())
            self.assertTrue((out / "extracted" / "var" / "mythtv").is_dir())
            self.assertTrue((out / "extracted" / "var" / "log").is_dir())

    def test_relocate_mythtv_rejects_external_launcher_symlink(self):
        # CodeRabbit PR #317: an external bin/mythffprobe symlink must be
        # rejected before relocation copies its target into the package.
        if not ZSTD:
            self.skipTest("needs zstd")
        launcher_text = (
            "#!/usr/bin/env bash\n"
            'MYTHTV_CONFDIR_DEFAULT="/opt/brew/etc/mythtv"\n'
            'MYTHTV_VAR_DEFAULT="/opt/brew/var/mythtv"\n'
        )
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            valid = prefix / "bin" / "mythbackend"
            valid.write_text(launcher_text, encoding="utf-8")
            valid.chmod(0o755)
            external = tmp / "external-launcher"
            external.write_text(launcher_text, encoding="utf-8")
            external.chmod(0o755)
            (prefix / "bin" / "mythffprobe").symlink_to(external)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "mythtv",
                    "--version",
                    "36.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("launcher symlink escapes", result.stderr)
            self.assertEqual(external.read_text(encoding="utf-8"), launcher_text)

    def test_relocate_mythtv_normalizes_input_prefix_launcher_symlink(self):
        # A legitimate absolute launcher link into the input prefix is
        # normalized to the staged copy before relocation, leaving the
        # original launcher untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        original = (
            "#!/usr/bin/env bash\n"
            'MYTHTV_CONFDIR_DEFAULT="/opt/brew/etc/mythtv"\n'
            'MYTHTV_VAR_DEFAULT="/opt/brew/var/mythtv"\n'
        )
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            real_launcher = prefix / "libexec" / "mythtv-setup-real"
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "bin" / "mythtv-setup").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "mythtv",
                    "--version",
                    "36.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "bin" / "mythtv-setup").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'MYTHTV_CONFDIR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../etc/mythtv"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_mythtv_rejects_escaping_config_dirs(self):
        # CodeRabbit PR #317: etc/var symlinks (including linked leaf
        # directories) escaping the stage must be rejected before mkdir
        # or chmod can create/change external directories.
        if not ZSTD:
            self.skipTest("needs zstd")
        launcher_text = (
            "#!/usr/bin/env bash\n"
            'MYTHTV_CONFDIR_DEFAULT="/opt/brew/etc/mythtv"\n'
            'MYTHTV_VAR_DEFAULT="/opt/brew/var/mythtv"\n'
        )
        cases = (
            ("etc", 0o755),
            ("etc/mythtv", 0o555),
            ("var", 0o755),
            ("var/mythtv", 0o555),
            ("var/log", 0o555),
        )
        for rel, mode in cases:
            with self.subTest(dir_link=rel), tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                prefix = tmp / "prefix"
                (prefix / "bin").mkdir(parents=True)
                launcher = prefix / "bin" / "mythbackend"
                launcher.write_text(launcher_text, encoding="utf-8")
                launcher.chmod(0o755)
                external = tmp / "external"
                external.mkdir()
                external.chmod(mode)
                link_path = prefix / rel
                link_path.parent.mkdir(parents=True, exist_ok=True)
                link_path.symlink_to(external, target_is_directory=True)
                out = tmp / "out"
                result = run(
                    [
                        "bash",
                        str(BUILD),
                        "--package",
                        "mythtv",
                        "--version",
                        "36.0",
                        "--input-dir",
                        str(prefix),
                        "--out-dir",
                        str(out),
                        "--dry-run",
                        "--script-only",
                    ]
                )
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("directory symlink escapes", result.stderr)
                self.assertEqual(list(external.iterdir()), [])
                self.assertEqual(stat.S_IMODE(external.stat().st_mode), mode)

    def test_gufo_standalone_stages_icu_and_opus_with_server_binary(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["gufo"]
        self.assertEqual(entry["binaries"], ["bin/gufo", "bin/gufo-server"])
        self.assertEqual(entry["stage_brew_libs"], ["icu4c@79", "opus"])
        self.assertTrue(entry["rocm_coinstall"])
        formula = (REPO_ROOT / "Formula" / "gufo.rb").read_text(encoding="utf-8")
        self.assertIn('depends_on "icu4c@79"', formula)
        self.assertIn('depends_on "opus"', formula)
        self.assertIn('depends_on "heretek-ai/tap/rocm-runtime"', formula)
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["gufo"]["binaries"],
            ["bin/gufo", "bin/gufo-server"],
        )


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
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--binaries",
                    "bin/osmos-api,bin/osmos-serve",
                    "--rocm-version",
                    "10.3.0a20261126",
                    "--out-dir",
                    str(out),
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
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--out-dir",
                    str(tmp / "out"),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_invalid_package_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = self._dummy(tmp)
            result = run(
                [
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "Bad_Pkg",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--out-dir",
                    str(tmp / "out"),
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
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--out-dir",
                    str(tmp / "out"),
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
            r1 = run(
                [
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(first),
                    "--out-dir",
                    str(out1),
                ]
            )
            self.assertEqual(r1.returncode, 0, r1.stderr)
            r2 = run(
                [
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.22.0",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(second),
                    "--out-dir",
                    str(out2),
                    "--merge-manifest",
                    str(out1 / "manifest.json"),
                ]
            )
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

    def test_host_library_dirs_include_lib64_loader_paths(self):
        # better-sqlite3's shipped linux-x64.node DT_NEEDEDs
        # ld-linux-x86-64.so.2, which on Fedora/RHEL lives in /lib64
        # (already an allowlisted system interp) rather than the
        # Debian multiarch dirs; host resolution must search it.
        import importlib.util

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        dirs = module.host_library_dirs()
        self.assertIn(Path("/lib64"), dirs)
        self.assertIn(Path("/usr/lib64"), dirs)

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

    def test_homebrew_interp_fixture_rejected(self):
        # OLl: a binary whose PT_INTERP is the Homebrew loader (as baked in
        # by source builds on a brew host) must fail validation even with a
        # valid $ORIGIN RPATH -- it cannot start in a bare LXC.
        if not (
            CC and PATCHELF and READELF and ZSTD and TAR and Path("/bin/true").is_file()
        ):
            self.skipTest("needs /bin/true + gcc/patchelf/readelf/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = homebrew_interp_prefix(tmp)
            demo = prefix / "bin" / "heretek-demo"
            rewrite_rpath = run([PATCHELF, "--set-rpath", "$ORIGIN/../lib", str(demo)])
            self.assertEqual(rewrite_rpath.returncode, 0, rewrite_rpath.stderr)
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("PT_INTERP", result.stderr)

    def test_nonexistent_interp_fixture_rejected(self):
        # CodeRabbit #160: a directly supplied archive whose PT_INTERP is
        # /nonexistent/ld-linux-x86-64.so.2 -- valid $ORIGIN RUNPATH,
        # resolvable deps, but no Homebrew prefix -- must fail validation.
        # A nonempty PT_INTERP must be a supported system loader; only
        # static ELFs (no PT_INTERP) pass without one.
        if not (
            CC and PATCHELF and READELF and ZSTD and TAR and Path("/bin/true").is_file()
        ):
            self.skipTest("needs /bin/true + gcc/patchelf/readelf/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = homebrew_interp_prefix(tmp, "/nonexistent/ld-linux-x86-64.so.2")
            demo = prefix / "bin" / "heretek-demo"
            rewrite_rpath = run([PATCHELF, "--set-rpath", "$ORIGIN/../lib", str(demo)])
            self.assertEqual(rewrite_rpath.returncode, 0, rewrite_rpath.stderr)
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("PT_INTERP", result.stderr)
            self.assertIn("/nonexistent/ld-linux-x86-64.so.2", result.stderr)

    def test_tampered_tarball_rejected_by_sums(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_dir(Path(td), rpath="$ORIGIN/../lib")
            tarball = release / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
            tarball.write_bytes(tarball.read_bytes() + b"tamper")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)

    def test_static_executable_passes_without_origin_rpath(self):
        # Regression (notifuse standalone publish, run 49738275852):
        # a statically linked EXEC (notifuse's CGO_ENABLED=0 Go server)
        # has no .dynamic section, hence no RUNPATH slot and nothing to
        # relocate. The validator must accept it without $ORIGIN; only
        # non-EXEC/DYN types without a dynamic section (ET_REL strays)
        # are rejected.
        if not (CC and READELF and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_static_prefix(tmp)
            if prefix is None:
                self.skipTest("toolchain cannot link -static -nostdlib")
            release = tmp / "release"
            release.mkdir()
            tar_path = release / "static-demo-1.0.0.tar"
            packed = run([TAR, "-C", str(prefix), "-cf", str(tar_path), "bin"])
            self.assertEqual(packed.returncode, 0, packed.stderr)
            tarball = release / "static-demo-1.0.0-linux-x86_64.tar.zst"
            zstd = run([ZSTD, "-q", "-T0", "-19", "-o", str(tarball), str(tar_path)])
            self.assertEqual(zstd.returncode, 0, zstd.stderr)
            tar_path.unlink()
            generate(
                tarball,
                release,
                binaries="bin/static-tool",
                package="static-demo",
            )
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_unlisted_elf_bad_interp_rejected_and_no_interp_accepted(self):
        # CodeRabbit PR #255: a no-dynamic-section EXEC can still carry
        # PT_INTERP. scan_all_elfs must run check_elf_interp on unlisted
        # ELFs instead of relying on check_elf_rpath to reject them; files
        # without PT_INTERP must remain accepted.
        for interp, expect_ok in (
            ("/nonexistent/ld-linux-x86-64.so.2", False),
            (None, True),
        ):
            with self.subTest(interp=interp), tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                prefix = tmp / "prefix"
                (prefix / "bin").mkdir(parents=True)
                tool = prefix / "bin" / "tool"
                tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
                tool.chmod(0o755)
                hidden = prefix / "libexec" / "hidden-static"
                hidden.parent.mkdir(parents=True)
                write_minimal_static_elf(hidden, interp)
                release = tmp / "release"
                release.mkdir()
                raw = tmp / "full.tar"
                packed = run([TAR, "-C", str(prefix), "-cf", str(raw), "."])
                self.assertEqual(packed.returncode, 0, packed.stderr)
                tarball = release / "tool-pkg-1.0.0-linux-x86_64.tar.zst"
                comp = run([ZSTD, "-q", "-T0", "-19", "-o", str(tarball), str(raw)])
                self.assertEqual(comp.returncode, 0, comp.stderr)
                generate(tarball, release, binaries="bin/tool", package="tool-pkg")
                result = run(
                    [
                        sys.executable,
                        str(VALIDATE),
                        "--dir",
                        str(release),
                        "--allow-no-elf",
                    ]
                )
                if expect_ok:
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn("PT_INTERP", result.stderr)
                    self.assertIn(interp, result.stderr)

    def test_non_utf8_interp_rejected_without_crashing(self):
        # CodeRabbit PR #255: readelf can emit raw non-UTF-8 PT_INTERP bytes
        # (older GNU readelf, whereas newer versions print <FF><FE>). The
        # validator must report an invalid interpreter instead of raising
        # UnicodeDecodeError and aborting the whole validation.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            hidden = prefix / "libexec" / "hidden-static"
            hidden.parent.mkdir(parents=True)
            write_minimal_static_elf(hidden, b"/lib/\xff\xfe-ld.so")
            fake_bin = tmp / "fake-bin"
            fake_bin.mkdir()
            fake_readelf = fake_bin / "readelf"
            fake_readelf.write_bytes(
                b"#!/bin/sh\n"
                b'case " $* " in\n'
                b"  *\" -h \"*) printf '  Type: EXEC (Executable file)\\n' ;;\n"
                b"  *\" -d \"*) printf 'There is no dynamic section in this file.\\n' ;;\n"
                b"  *\" -l \"*) printf '[Requesting program interpreter: /lib/\\377\\376-ld.so]\\n' ;;\n"
                b"esac\n"
            )
            fake_readelf.chmod(0o755)
            release = tmp / "release"
            release.mkdir()
            raw = tmp / "full.tar"
            packed = run([TAR, "-C", str(prefix), "-cf", str(raw), "."])
            self.assertEqual(packed.returncode, 0, packed.stderr)
            tarball = release / "tool-pkg-1.0.0-linux-x86_64.tar.zst"
            comp = run([ZSTD, "-q", "-T0", "-19", "-o", str(tarball), str(raw)])
            self.assertEqual(comp.returncode, 0, comp.stderr)
            generate(tarball, release, binaries="bin/tool", package="tool-pkg")
            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}{os.pathsep}{env.get('PATH', '')}"
            result = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--allow-no-elf",
                ],
                env=env,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn("PT_INTERP", result.stderr)
            self.assertNotIn("Traceback", result.stderr)
            self.assertNotIn("UnicodeDecodeError", result.stderr)

    def test_avx512_elf_rejected_unless_allow_avx512(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            src = tmp / "avx512.c"
            src.write_text(
                "#include <immintrin.h>\n"
                "int main(void) {\n"
                "  volatile __m512i a = _mm512_setzero_si512();\n"
                "  volatile __m512i b = _mm512_add_epi64(a, a);\n"
                "  return (int)_mm_cvtsi128_si32(_mm512_castsi512_si128(b));\n"
                "}\n",
                encoding="utf-8",
            )
            comp = run(
                [
                    CC,
                    "-O2",
                    "-mavx512f",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(prefix / "bin" / "heretek-demo"),
                    str(src),
                ]
            )
            if comp.returncode != 0:
                self.skipTest(f"compiler lacks -mavx512f support: {comp.stderr}")
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            rejected = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(rejected.returncode, 0, rejected.stdout)
            self.assertIn("AVX-512", rejected.stderr)
            allowed = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--allow-avx512",
                ]
            )
            self.assertEqual(allowed.returncode, 0, allowed.stderr)

    def test_avx2_v3_elf_rejected_unless_allow_avx2(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            src = tmp / "avx2.c"
            src.write_text(
                "#include <immintrin.h>\n"
                "int main(void) {\n"
                "  volatile __m256i a = _mm256_setzero_si256();\n"
                "  volatile __m256i b = _mm256_add_epi64(a, a);\n"
                "  return (int)_mm256_extract_epi32(b, 0);\n"
                "}\n",
                encoding="utf-8",
            )
            demo = prefix / "bin" / "heretek-demo"
            comp = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64-v3",
                    "-Wl,-z,x86-64-v3",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(demo),
                    str(src),
                ]
            )
            if comp.returncode != 0:
                self.skipTest(f"compiler lacks -march=x86-64-v3: {comp.stderr}")
            notes = run([READELF, "-n", "--", str(demo)])
            if not any(
                "x86 ISA needed:" in line and "x86-64-v3" in line
                for line in notes.stdout.splitlines()
            ):
                self.skipTest(
                    "host toolchain did not emit x86-64-v3 x86 ISA needed note"
                )
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            rejected = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(rejected.returncode, 0, rejected.stdout)
            self.assertIn("x86-64-v3", rejected.stderr)
            allowed = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--allow-avx2",
                ]
            )
            self.assertEqual(allowed.returncode, 0, allowed.stderr)

    def test_cpuid_dispatched_lib_with_avx512_allowed(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            (tmp / "main.c").write_text("int main(void){return 0;}\n", encoding="utf-8")
            (tmp / "lib.c").write_text(
                "#include <immintrin.h>\n"
                "int helper(void) {\n"
                "  volatile __m512i a = _mm512_setzero_si512();\n"
                "  return (int)_mm_cvtsi128_si32(_mm512_castsi512_si128(a));\n"
                "}\n",
                encoding="utf-8",
            )
            exe = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(prefix / "bin" / "heretek-demo"),
                    str(tmp / "main.c"),
                ]
            )
            self.assertEqual(exe.returncode, 0, exe.stderr)
            strip_host_crt_v3_note(prefix / "bin" / "heretek-demo")
            lib = run(
                [
                    CC,
                    "-O2",
                    "-shared",
                    "-fPIC",
                    "-mavx512f",
                    "-Wl,-rpath,$ORIGIN",
                    "-o",
                    str(prefix / "lib" / "libcrypto.so.3"),
                    str(tmp / "lib.c"),
                ]
            )
            if lib.returncode != 0:
                self.skipTest(f"compiler lacks -mavx512f support: {lib.stderr}")
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release, binaries="bin/heretek-demo,lib/libcrypto.so.3")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_avx512_masked_ymm_elf_rejected(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            src = tmp / "masked_ymm.c"
            src.write_text(
                "int main(void) {\n"
                '  __asm__ volatile("kxorw %k1, %k1, %k1\\n\\tvaddps %ymm0, %ymm1, %ymm2{%k1}");\n'
                "  return 0;\n"
                "}\n",
                encoding="utf-8",
            )
            demo = prefix / "bin" / "heretek-demo"
            comp = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(demo),
                    str(src),
                ]
            )
            if comp.returncode != 0:
                self.skipTest(
                    f"assembler lacks masked YMM AVX-512VL support: {comp.stderr}"
                )
            strip_host_crt_v3_note(demo)
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            rejected = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(rejected.returncode, 0, rejected.stdout)
            self.assertIn("AVX-512", rejected.stderr)

    def test_cpuid_dispatched_lib_v3_notes_still_checked(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            (tmp / "main.c").write_text("int main(void){return 0;}\n", encoding="utf-8")
            (tmp / "lib.c").write_text(
                "int helper(void){return 42;}\n", encoding="utf-8"
            )
            demo = prefix / "bin" / "heretek-demo"
            exe = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(demo),
                    str(tmp / "main.c"),
                ]
            )
            self.assertEqual(exe.returncode, 0, exe.stderr)
            strip_host_crt_v3_note(demo)
            lib_path = prefix / "lib" / "libcrypto.so.4"
            lib = run(
                [
                    CC,
                    "-O2",
                    "-shared",
                    "-fPIC",
                    "-march=x86-64-v3",
                    "-Wl,-z,x86-64-v3",
                    "-Wl,-rpath,$ORIGIN",
                    "-o",
                    str(lib_path),
                    str(tmp / "lib.c"),
                ]
            )
            if lib.returncode != 0:
                self.skipTest(f"compiler lacks -march=x86-64-v3: {lib.stderr}")
            notes = run([READELF, "-n", "--", str(lib_path)])
            if not any(
                "x86 ISA needed:" in line and "x86-64-v3" in line
                for line in notes.stdout.splitlines()
            ):
                self.skipTest(
                    "host toolchain did not emit x86-64-v3 x86 ISA needed note on shared lib"
                )
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release, binaries="bin/heretek-demo,lib/libcrypto.so.4")
            rejected = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(rejected.returncode, 0, rejected.stdout)
            self.assertIn("x86-64-v3", rejected.stderr)
            allowed = run(
                [sys.executable, str(VALIDATE), "--dir", str(release), "--allow-avx2"]
            )
            self.assertEqual(allowed.returncode, 0, allowed.stderr)

    def test_avx512_kxor_and_vpmullq_rejected_while_vpmuludq_passes(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        for label, asm, expect_reject in (
            ("kxorw", "kxorw %k1, %k1, %k1", True),
            ("vpmullq", "vpmullq %ymm0, %ymm1, %ymm2", True),
            ("vpmuludq", "vpmuludq %ymm0, %ymm1, %ymm2", False),
        ):
            with self.subTest(insn=label), tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                prefix = tmp / "prefix"
                (prefix / "bin").mkdir(parents=True)
                (prefix / "lib").mkdir(parents=True)
                src = tmp / "insn.c"
                src.write_text(
                    "int main(void) {\n"
                    f'  __asm__ volatile("{asm}");\n'
                    "  return 0;\n"
                    "}\n",
                    encoding="utf-8",
                )
                demo = prefix / "bin" / "heretek-demo"
                comp = run(
                    [
                        CC,
                        "-O2",
                        "-march=x86-64",
                        "-mtune=generic",
                        "-Wl,-rpath,$ORIGIN/../lib",
                        "-o",
                        str(demo),
                        str(src),
                    ]
                )
                if comp.returncode != 0:
                    self.skipTest(f"assembler lacks {label}: {comp.stderr}")
                strip_host_crt_v3_note(demo)
                release = tmp / "release"
                release.mkdir()
                tarball = pack(
                    prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
                )
                generate(tarball, release)
                validate_cmd = [sys.executable, str(VALIDATE), "--dir", str(release)]
                if label == "vpmuludq":
                    # vpmuludq %ymm is AVX2 (x86-64-v3), legal under --allow-avx2.
                    validate_cmd.append("--allow-avx2")
                result = run(validate_cmd)
                if expect_reject:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn("AVX-512", result.stderr)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)

    def test_isa_used_v4_rejected_for_non_dispatched_and_accepted_for_dispatched_lib(
        self,
    ):
        import importlib.util
        from unittest.mock import patch

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        fake_readelf = subprocess.CompletedProcess(
            ["readelf", "-n"],
            0,
            stdout=(
                "  Properties: x86 ISA needed: x86-64-baseline\n"
                "\tx86 ISA used: x86-64-baseline, x86-64-v3, x86-64-v4\n"
            ),
            stderr="",
        )
        fake_objdump = subprocess.CompletedProcess(
            ["objdump", "-d"], 0, stdout="", stderr=""
        )
        fake_sections = subprocess.CompletedProcess(
            ["readelf", "-S"], 0, stdout="", stderr=""
        )

        def fake_run(cmd, **_kwargs):
            if cmd[0] == "readelf" and cmd[1] == "-n":
                return fake_readelf
            if cmd[0] == "readelf" and cmd[1] == "-S":
                return fake_sections
            return fake_objdump

        with (
            patch.object(module.subprocess, "run", side_effect=fake_run),
            patch.object(module.shutil, "which", return_value="/usr/bin/objdump"),
        ):
            non_dispatched_errors: list[str] = []
            module.check_elf_isa(
                Path("/tmp/bin/tool"), "bin/tool", non_dispatched_errors, False
            )
            self.assertTrue(
                any("x86-64-v4" in err for err in non_dispatched_errors),
                non_dispatched_errors,
            )

            dispatched_errors: list[str] = []
            module.check_elf_isa(
                Path("/tmp/lib/libcrypto.so.3"),
                "lib/libcrypto.so.3",
                dispatched_errors,
                False,
            )
            self.assertEqual(dispatched_errors, [])

    def test_baseline_symbol_named_vpmullq_and_kxorw_not_flagged(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        import importlib.util

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            src = tmp / "sym_names.c"
            src.write_text(
                "__attribute__((noinline)) int vpmullq(void) { return 42; }\n"
                "__attribute__((noinline)) int kxorw(void) { return 1; }\n"
                "int main(void) { return (vpmullq() + kxorw()) == 43 ? 0 : 1; }\n",
                encoding="utf-8",
            )
            demo = prefix / "bin" / "heretek-demo"
            comp = run(
                [
                    CC,
                    "-O0",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-rpath,$ORIGIN/../lib",
                    "-o",
                    str(demo),
                    str(src),
                ]
            )
            self.assertEqual(comp.returncode, 0, comp.stderr)
            strip_host_crt_v3_note(demo)
            disasm = run([OBJDUMP, "-d", "--no-show-raw-insn", "--", str(demo)])
            self.assertEqual(disasm.returncode, 0, disasm.stderr)
            self.assertIn("<vpmullq>", disasm.stdout)
            self.assertIn("<kxorw>", disasm.stdout)
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release)
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertEqual(result.returncode, 0, result.stderr)

        # Also verify comment (# ...) and symbol (<...>) annotations are ignored
        # while actual instructions on the same disassembly lines are still caught.
        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        clean_hits, _ = module._scan_objdump_avx512(
            "0000000000401116 <vpmullq>:\n"
            "  401125:\tcall   401116 <vpmullq>\n"
            "  40112a:\tlea    0x2ec0(%rip),%rax # 404000 <kmovw>\n"
        )
        self.assertEqual(clean_hits, 0)
        real_hits, sample = module._scan_objdump_avx512(
            "0000000000401130 <main>:\n"
            "  401134:\tvpmullq %ymm0,%ymm1,%ymm2 # real insn\n"
        )
        self.assertEqual(real_hits, 1)
        self.assertIn("vpmullq", sample)

    def test_objdump_scanner_skips_cpuid_dispatched_openssl_asm_symbols(self):
        # Statically linked vendored OpenSSL (e.g. mcaptcha's openssl crate)
        # contains AVX-512 asm routines selected at runtime via OPENSSL_ia32cap
        # CPUID checks. Some legacy perlasm symbol names (ChaCha20_16x and
        # poly1305_blocks_vpmadd52*) do not carry the ossl_/_avx512 prefix, so
        # the scanner must exempt them explicitly without hiding ordinary
        # functions that unconditionally contain AVX-512 instructions.
        import importlib.util

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        ranges = [
            (0x401130, 0x401180),
            (0x402000, 0x402100),
            (0x403000, 0x403200),
            (0x404000, 0x404200),
        ]
        clean_hits, sample = module._scan_objdump_avx512(
            "0000000000401130 <ChaCha20_16x>:\n"
            "  401134:\tvbroadcasti32x4 (%r10),%zmm3\n"
            "0000000000402000 <poly1305_blocks_vpmadd52>:\n"
            "  402004:\tvpmadd52huq %zmm1,%zmm2,%zmm3\n"
            "0000000000403000 <poly1305_blocks_vpmadd52_4x>:\n"
            "  403004:\tvpmadd52huq %zmm1,%zmm2,%zmm3\n"
            "0000000000404000 <poly1305_blocks_vpmadd52_8x>:\n"
            "  404004:\tvpmadd52huq %zmm1,%zmm2,%zmm3\n",
            ranges,
        )
        self.assertEqual(clean_hits, 0, sample)
        for shared_prefix in (
            "ChaCha20_16x_fallback",
            "poly1305_blocks_vpmadd52_foo",
        ):
            with self.subTest(symbol=shared_prefix):
                hits, _ = module._scan_objdump_avx512(
                    f"0000000000405000 <{shared_prefix}>:\n"
                    "  405004:\tvbroadcasti32x4 (%r10),%zmm3\n",
                    ranges,
                )
                self.assertEqual(hits, 1)
        # Code emitted under an exempt symbol header but outside its declared
        # FUNC address range (unnamed tail code) must still be scanned.
        tail_hits, tail_sample = module._scan_objdump_avx512(
            "0000000000401130 <ChaCha20_16x>:\n"
            "  401134:\tvbroadcasti32x4 (%r10),%zmm3\n"
            "  401184:\tvbroadcasti32x4 (%r10),%zmm4\n",
            ranges,
        )
        self.assertEqual(tail_hits, 1)
        self.assertIn("401184", tail_sample)
        real_hits, real_sample = module._scan_objdump_avx512(
            "0000000000405000 <translate>:\n"
            "  405004:\tvbroadcasti32x4 (%r10),%zmm3\n",
            ranges,
        )
        self.assertEqual(real_hits, 1)
        self.assertIn("vbroadcasti32x4", real_sample)

    def test_cpuid_dispatched_symbol_exemptions_cover_runtime_rust_backends(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for symbol in (
            "aws_lc_0_44_0_aes_gcm_encrypt_avx512",
            "ossl_aes_gcm_encrypt_avx512",
            "iv_len_12_init_IV",
            "ChaCha20_16x",
            "poly1305_blocks_vpmadd52_4x",
            "_RINvMs1_NtNtNtCs4phNCSARiHY_8crc_fast4arch6x86_6417avx512_vpclmulqdqNtB6_25X86_64Avx512VpclmulqdqOps14process_blocksNtBc_7structs7Width16E",
            "_RNvNtCs4phNCSARiHY_8crc_fast4arch31update_x86_64_avx512_vpclmulqdq",
            "_RNvNtNtCsjsV4nrBB0j9_9crc32fast11specialized9pclmulqdq16calculate_avx512",
            "_RINvMNtNtCs1KyT4Kw3YFx_3aes8backends11x86_vaes512INtB3_3AesKjf_E7encrypt",
        ):
            with self.subTest(symbol=symbol):
                self.assertTrue(module.is_cpuid_dispatched_symbol(symbol))
        for symbol in (
            "ChaCha20_16x_fallback",
            "poly1305_blocks_vpmadd52_foo",
            "_RNvNtCs4phNCSARiHY_8crc_fast4arch27update_x86_64_avx2_pclmulqdq",
            "translate",
        ):
            with self.subTest(symbol=symbol):
                self.assertFalse(module.is_cpuid_dispatched_symbol(symbol))

    def test_readelf_exempt_ranges_uses_positive_table_size(self):
        if not CC:
            self.skipTest("needs a C compiler")
        import importlib.util

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            asm = tmp / "table.s"
            asm.write_text(
                ".text\n"
                ".globl curve25519_x25519base_edwards25519_gtable\n"
                ".type curve25519_x25519base_edwards25519_gtable, @object\n"
                "curve25519_x25519base_edwards25519_gtable:\n"
                ".byte 0x62,0xf1,0x7d,0x48,0xef,0xc0\n"
                ".size curve25519_x25519base_edwards25519_gtable, 6\n"
                ".globl main\n"
                ".type main, @function\n"
                "main:\n"
                "xor %eax,%eax\n"
                "ret\n"
                ".size main, .-main\n",
                encoding="utf-8",
            )
            exe = tmp / "table"
            comp = run([CC, str(asm), "-o", str(exe)])
            self.assertEqual(comp.returncode, 0, comp.stderr)
            spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            ranges = module.readelf_exempt_ranges(exe)
            self.assertEqual(len(ranges), 1, ranges)
            self.assertEqual(ranges[0][1] - ranges[0][0], 6, ranges)

    def test_objdump_scanner_ignores_undecoded_data_table_bytes(self):
        # objdump -d also decodes precomputed data tables placed in
        # executable sections (e.g. aws-lc curve25519 gtable symbols); its
        # `(bad)` placeholder can carry EVEX-looking mask suffixes. Only
        # decoded instructions should be scanned.
        import importlib.util

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        table_ranges = [(0x584808, 0x584808 + 0xBD00)]
        for label in (
            "Lcurve25519_x25519base_edwards25519_gtable",
            "curve25519_x25519base_edwards25519_gtable",
        ):
            with self.subTest(label=label):
                clean_hits, sample = module._scan_objdump_avx512(
                    f"0000000000584808 <{label}>:\n"
                    "  584808:\t(bad) {%k7}\n"
                    "  584810:\t(bad) {bad-nf},{%k3}\n"
                    "  584820:\tvpackssdw 0x7482c8d0(%r25),%zmm1,%zmm31{%k4}\n",
                    table_ranges,
                )
                self.assertEqual(clean_hits, 0, sample)
                # Unnamed code beyond the bounded table extent is scanned.
                tail_hits, tail_sample = module._scan_objdump_avx512(
                    f"0000000000584808 <{label}>:\n"
                    "  59050c:\tvpackssdw 0x7482c8d0(%r25),%zmm1,%zmm31{%k4}\n",
                    table_ranges,
                )
                self.assertEqual(tail_hits, 1)
                self.assertIn("59050c", tail_sample)
        annotated_hits, annotated_sample = module._scan_objdump_avx512(
            "0000000000405000 <translate>:\n"
            '  405004:\tvmovdqu64 "table(bad)"(%rip), %zmm0 # 404000 <table(bad)>\n'
        )
        self.assertEqual(annotated_hits, 1)
        self.assertIn("vmovdqu64", annotated_sample)
        real_hits, real_sample = module._scan_objdump_avx512(
            "0000000000405000 <translate>:\n"
            "  405004:\tvbroadcasti32x4 (%r10),%zmm3\n"
        )
        self.assertEqual(real_hits, 1)
        self.assertIn("vbroadcasti32x4", real_sample)

    def test_avx512_unmasked_vcompressps_and_vcompresspd_rejected(self):
        if not (CC and READELF and OBJDUMP and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/zstd/tar")
        for label, asm in (
            ("vcompressps", "vcompressps %ymm0, %ymm1"),
            ("vcompresspd", "vcompresspd %xmm0, %xmm1"),
        ):
            with self.subTest(insn=label), tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                prefix = tmp / "prefix"
                (prefix / "bin").mkdir(parents=True)
                (prefix / "lib").mkdir(parents=True)
                src = tmp / "vcompress.c"
                src.write_text(
                    "int main(void) {\n"
                    f'  __asm__ volatile("{asm}");\n'
                    "  return 0;\n"
                    "}\n",
                    encoding="utf-8",
                )
                demo = prefix / "bin" / "heretek-demo"
                comp = run(
                    [
                        CC,
                        "-O2",
                        "-march=x86-64",
                        "-mtune=generic",
                        "-Wl,-rpath,$ORIGIN/../lib",
                        "-o",
                        str(demo),
                        str(src),
                    ]
                )
                if comp.returncode != 0:
                    self.skipTest(f"assembler lacks {label}: {comp.stderr}")
                # Primary gate (with ISA note intact) must reject.
                release_noted = tmp / "release_noted"
                release_noted.mkdir()
                tarball_noted = pack(
                    prefix, release_noted / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
                )
                generate(tarball_noted, release_noted)
                noted_res = run(
                    [sys.executable, str(VALIDATE), "--dir", str(release_noted)]
                )
                self.assertNotEqual(noted_res.returncode, 0, noted_res.stdout)
                # Also strip .note.gnu.property to verify objdump fallback catches
                # unmasked vcompressps/vcompresspd without relying on ISA notes.
                if OBJCOPY:
                    stripped = run(
                        [OBJCOPY, "--remove-section=.note.gnu.property", str(demo)]
                    )
                    self.assertEqual(stripped.returncode, 0, stripped.stderr)
                    release_stripped = tmp / "release_stripped"
                    release_stripped.mkdir()
                    tarball_stripped = pack(
                        prefix,
                        release_stripped / "heretek-demo-1.0.0-linux-x86_64.tar.zst",
                    )
                    generate(tarball_stripped, release_stripped)
                    objdump_res = run(
                        [sys.executable, str(VALIDATE), "--dir", str(release_stripped)]
                    )
                    self.assertNotEqual(objdump_res.returncode, 0, objdump_res.stdout)
                    self.assertIn("AVX-512", objdump_res.stderr)

    def test_vendor_and_dispatched_symlink_alias_classified_by_resolved_target(self):
        if not (CC and READELF and OBJDUMP and OBJCOPY and ZSTD and TAR):
            self.skipTest("needs gcc/readelf/objdump/objcopy/zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir(parents=True)
            vendor_dir = prefix / "libexec" / "node_modules" / "vendor-tool"
            vendor_dir.mkdir(parents=True)
            src = tmp / "vendor_kxor.c"
            src.write_text(
                "int main(void) {\n"
                '  __asm__ volatile("kxorw %k1, %k1, %k1");\n'
                "  return 0;\n"
                "}\n",
                encoding="utf-8",
            )
            vendor_tool = vendor_dir / "tool"
            comp = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-rpath,$ORIGIN/../../../lib",
                    "-o",
                    str(vendor_tool),
                    str(src),
                ]
            )
            if comp.returncode != 0:
                self.skipTest(f"assembler lacks kxorw: {comp.stderr}")
            stripped = run(
                [OBJCOPY, "--remove-section=.note.gnu.property", str(vendor_tool)]
            )
            self.assertEqual(stripped.returncode, 0, stripped.stderr)

            # Canonical vendor entry passes.
            rel_canon = tmp / "rel_canon"
            rel_canon.mkdir()
            tb_canon = pack(
                prefix,
                rel_canon / "heretek-demo-1.0.0-linux-x86_64.tar.zst",
                ("bin", "lib", "libexec"),
            )
            generate(
                tb_canon,
                rel_canon,
                binaries="libexec/node_modules/vendor-tool/tool",
            )
            canon_res = run([sys.executable, str(VALIDATE), "--dir", str(rel_canon)])
            self.assertEqual(canon_res.returncode, 0, canon_res.stderr)

            # Symlink alias bin/tool -> ../libexec/node_modules/vendor-tool/tool
            # must also receive the vendor exemption (both alone and alongside canonical).
            (prefix / "bin" / "tool").symlink_to(
                "../libexec/node_modules/vendor-tool/tool"
            )
            rel_alias = tmp / "rel_alias"
            rel_alias.mkdir()
            tb_alias = pack(
                prefix,
                rel_alias / "heretek-demo-1.0.0-linux-x86_64.tar.zst",
                ("bin", "lib", "libexec"),
            )
            for listed in (
                "bin/tool",
                "bin/tool,libexec/node_modules/vendor-tool/tool",
            ):
                with self.subTest(binaries=listed):
                    generate(tb_alias, rel_alias, binaries=listed)
                    alias_res = run(
                        [sys.executable, str(VALIDATE), "--dir", str(rel_alias)]
                    )
                    self.assertEqual(alias_res.returncode, 0, alias_res.stderr)

            # ISA-note checking must stay enabled for the alias and report the
            # alias path (bin/tool:) in diagnostics.
            v3_src = tmp / "vendor_v3.c"
            v3_src.write_text("int main(void){return 0;}\n", encoding="utf-8")
            v3_comp = run(
                [
                    CC,
                    "-O2",
                    "-march=x86-64-v3",
                    "-Wl,-z,x86-64-v3",
                    "-Wl,-rpath,$ORIGIN/../../../lib",
                    "-o",
                    str(vendor_tool),
                    str(v3_src),
                ]
            )
            if v3_comp.returncode == 0:
                notes = run([READELF, "-n", "--", str(vendor_tool)])
                if any(
                    "x86 ISA needed:" in line and "x86-64-v3" in line
                    for line in notes.stdout.splitlines()
                ):
                    rel_v3 = tmp / "rel_v3"
                    rel_v3.mkdir()
                    tb_v3 = pack(
                        prefix,
                        rel_v3 / "heretek-demo-1.0.0-linux-x86_64.tar.zst",
                        ("bin", "lib", "libexec"),
                    )
                    generate(tb_v3, rel_v3, binaries="bin/tool")
                    v3_res = run([sys.executable, str(VALIDATE), "--dir", str(rel_v3)])
                    self.assertNotEqual(v3_res.returncode, 0, v3_res.stdout)
                    self.assertIn("bin/tool:", v3_res.stderr)
                    self.assertIn("x86-64-v3", v3_res.stderr)

            # Also confirm CPUID-dispatched lib/libcrypto.so.3 classification
            # applies when invoked through a symlink alias.
            avx512_lib_src = tmp / "dispatched.c"
            avx512_lib_src.write_text(
                "#include <immintrin.h>\n"
                "int helper(void) {\n"
                "  volatile __m512i a = _mm512_setzero_si512();\n"
                "  return (int)_mm_cvtsi128_si32(_mm512_castsi512_si128(a));\n"
                "}\n",
                encoding="utf-8",
            )
            crypto = prefix / "lib" / "libcrypto.so.3"
            lib_comp = run(
                [
                    CC,
                    "-O2",
                    "-shared",
                    "-fPIC",
                    "-mavx512f",
                    "-Wl,-rpath,$ORIGIN",
                    "-o",
                    str(crypto),
                    str(avx512_lib_src),
                ]
            )
            if lib_comp.returncode == 0:
                (prefix / "bin" / "crypto-alias").symlink_to("../lib/libcrypto.so.3")
                rel_disp = tmp / "rel_disp"
                rel_disp.mkdir()
                tb_disp = pack(
                    prefix,
                    rel_disp / "heretek-demo-1.0.0-linux-x86_64.tar.zst",
                    ("bin", "lib"),
                )
                generate(tb_disp, rel_disp, binaries="bin/crypto-alias")
                disp_res = run([sys.executable, str(VALIDATE), "--dir", str(rel_disp)])
                self.assertEqual(disp_res.returncode, 0, disp_res.stderr)


@unittest.skipUnless(
    CC and PATCHELF and READELF and ZSTD and TAR, "needs gcc/patchelf/readelf/zstd/tar"
)
class TestBuildStandalone(unittest.TestCase):
    def test_end_to_end_build_rewrites_and_validates(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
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

    def test_readonly_keg_elf_build_rewrites_rpath(self):
        # Regression (crawlab standalone publish, run 49643557476): Homebrew
        # kegs install regular files read-only (0555 binaries / 0444 libs),
        # and `cp -a` preserves those modes into the stage, so patchelf's
        # in-place rewrite failed with "patchelf: open: Permission denied"
        # on the first keg ELF. The builder must make its private staged
        # copy owner-writable without mutating the caller's prefix.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            (prefix / "bin" / "heretek-demo").chmod(0o555)
            (prefix / "lib" / "libdemo.so").chmod(0o444)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_bin = out / "extracted" / "bin" / "heretek-demo"
            self.assertTrue(extracted_bin.is_file())
            rpath = run([READELF, "-d", str(extracted_bin)])
            self.assertIn("$ORIGIN/../lib", rpath.stdout)
            self.assertNotIn("linuxbrew", rpath.stdout)
            ran = run([str(extracted_bin)])
            self.assertEqual(ran.returncode, 0, ran.stderr)
            # The caller's prefix is never mutated in place.
            self.assertEqual(
                (prefix / "bin" / "heretek-demo").stat().st_mode & 0o222, 0
            )

    def test_ar_archive_in_prefix_does_not_break_rpath_rewrite(self):
        # Regression (standalone publish, run 49701145806): numpy
        # wheels ship `ar` archives (numpy/_core/lib/libnpymath.a,
        # numpy/random/lib/libnpyrandom.a) inside site-packages.
        # `readelf -h` iterates archive members and exits 0, so the
        # archive passed the rewrite gate and patchelf died with
        # "not an ELF executable", aborting the build before later ELFs
        # in find|sort order were rewritten. Archives carry no RPATH and
        # are not ELFs (the inventory and the validator both gate on ELF
        # magic), so the builder must ship them untouched and keep
        # rewriting the real EXEC/DYN objects around them.
        ar_cmd = shutil.which("ar")
        if not ar_cmd:
            self.skipTest("needs ar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            fake_c = tmp / "fake.c"
            fake_c.write_text(LIB_C, encoding="utf-8")
            obj = run([CC, "-c", "-fPIC", "-o", str(tmp / "fake.o"), str(fake_c)])
            self.assertEqual(obj.returncode, 0, obj.stderr)
            site = prefix / "libexec" / "site-packages" / "numpy"
            archives = {}
            for rel in ("_core/lib/libnpymath.a", "random/lib/libnpyrandom.a"):
                archive = site / rel
                archive.parent.mkdir(parents=True, exist_ok=True)
                packed = run([ar_cmd, "rcs", str(archive), str(tmp / "fake.o")])
                self.assertEqual(packed.returncode, 0, packed.stderr)
                archives[rel] = archive.read_bytes()
            # A real shared object that sorts BETWEEN the two archives:
            # proves the rewrite pass continues past the first archive.
            fft_dir = site / "fft"
            fft_dir.mkdir(parents=True, exist_ok=True)
            later_so = fft_dir / "_pocketfft_fake.cpython-313-x86_64-linux-gnu.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(later_so),
                    str(fake_c),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn("not an ELF", result.stdout + result.stderr)
            extracted = out / "extracted"
            for rel, original in archives.items():
                shipped = extracted / "libexec" / "site-packages" / "numpy" / rel
                self.assertTrue(shipped.is_file(), rel)
                self.assertEqual(shipped.read_bytes(), original, rel)
            rpath = run(
                [
                    READELF,
                    "-d",
                    str(
                        extracted
                        / "libexec"
                        / "site-packages"
                        / "numpy"
                        / "fft"
                        / "_pocketfft_fake.cpython-313-x86_64-linux-gnu.so"
                    ),
                ]
            )
            self.assertIn("$ORIGIN/", rpath.stdout)
            self.assertNotIn("linuxbrew", rpath.stdout)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            binaries = manifest["releases"]["1.0.0"]["linux-x86_64"]["binaries"]
            self.assertFalse(any(str(b).endswith(".a") for b in binaries), binaries)
            ran = run([str(extracted / "bin" / "heretek-demo")])
            self.assertEqual(ran.returncode, 0, ran.stderr)

    def test_relocatable_object_skipped_by_builder_rejected_by_validator(self):
        # An ET_REL .o has ELF magic (so it is inventoried and must not
        # ship unchecked) but no dynamic section for patchelf to rewrite.
        # The builder must skip it with a warning instead of dying inside
        # patchelf; the validator then rejects the unrewritten ELF loudly.
        # This locks in that skipping ET_REL here does not weaken the
        # validator backstop for genuine ELF payloads.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            fake_c = tmp / "fake.c"
            fake_c.write_text(LIB_C, encoding="utf-8")
            stray_dir = prefix / "libexec" / "site-packages" / "numpy" / "_core" / "lib"
            stray_dir.mkdir(parents=True, exist_ok=True)
            obj = run(
                [CC, "-c", "-fPIC", "-o", str(stray_dir / "stray.o"), str(fake_c)]
            )
            self.assertEqual(obj.returncode, 0, obj.stderr)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            combined = result.stdout + result.stderr
            self.assertNotEqual(result.returncode, 0, combined)
            self.assertNotIn("not an ELF", combined)
            self.assertNotIn("wrong ELF type", combined)
            self.assertIn("stray.o", combined)
            self.assertIn("ELF has no RUNPATH/RPATH", combined)

    def test_static_executable_skipped_by_builder_accepted_by_validator(self):
        # Regression (rybbit standalone shadow, run 49741646911): Go-built
        # helpers vendored inside dependency trees (e.g. esbuild in
        # node_modules) are EXEC objects with no dynamic section, so
        # patchelf dies with "cannot find section '.dynamic' ... most
        # likely statically linked" and -- pre-fix -- the validator also
        # demanded a RUNPATH it can never carry. The builder must skip
        # such objects with a warning (not abort), and the validator
        # must accept them (no DT_NEEDED to resolve, no PT_INTERP).
        # ET_REL objects must still be rejected (covered above), so this
        # test uses a real static EXEC built with -nostdlib -static.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            helper_c = tmp / "helper.c"
            helper_c.write_text(
                "void _start(void){__asm__ volatile("
                '"mov $60, %%rax; xor %%rdi, %%rdi; syscall" ::: "rax","rdi");}\n',
                encoding="utf-8",
            )
            helper_dir = prefix / "libexec" / "node_modules" / "esbuild" / "bin"
            helper_dir.mkdir(parents=True, exist_ok=True)
            helper = helper_dir / "esbuild"
            built = run([CC, "-nostdlib", "-static", "-o", str(helper), str(helper_c)])
            if built.returncode != 0:
                self.skipTest(f"toolchain cannot build static EXEC: {built.stderr}")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            combined = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, combined)
            self.assertIn("statically linked", combined)
            self.assertIn("esbuild", combined)
            extracted = out / "extracted"
            shipped = (
                extracted / "libexec" / "node_modules" / "esbuild" / "bin" / "esbuild"
            )
            self.assertTrue(shipped.is_file())
            inspected = run([READELF, "-d", "--", str(shipped)])
            self.assertIn("no dynamic section", inspected.stdout.lower())
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            binaries = manifest["releases"]["1.0.0"]["linux-x86_64"]["binaries"]
            self.assertIn("libexec/node_modules/esbuild/bin/esbuild", binaries)
            ran = run([str(extracted / "bin" / "heretek-demo")])
            self.assertEqual(ran.returncode, 0, ran.stderr)

    def test_static_executable_build_skips_patchelf_and_validates(self):
        # Regression (notifuse standalone publish, run 49738275852):
        # notifuse's CGO_ENABLED=0 Go server is a statically linked
        # EXEC with no .dynamic section, so patchelf --set-rpath dies
        # with "cannot find section '.dynamic'". The builder must skip
        # it loudly (no RUNPATH needed: no DT_NEEDED, no PT_INTERP)
        # and the in-builder validation must accept it.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_static_prefix(tmp)
            if prefix is None:
                self.skipTest("toolchain cannot link -static -nostdlib")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "static-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            combined = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, combined)
            self.assertNotIn("cannot find section", combined)
            self.assertIn("statically linked", combined)
            extracted_bin = out / "extracted" / "bin" / "static-tool"
            self.assertTrue(extracted_bin.is_file())
            ran = run([str(extracted_bin)])
            self.assertEqual(ran.returncode, 0, ran.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            self.assertIn(
                "bin/static-tool",
                manifest["releases"]["1.0.0"]["linux-x86_64"]["binaries"],
            )

    def test_existing_origin_rpath_entries_are_preserved(self):
        # Regression (standalone publish, run 49701145806, second
        # failure behind the archive abort): numpy wheels locate their
        # bundled libraries through the extension's own RPATH
        # ($ORIGIN/../numpy.libs, or $ORIGIN on the bundled lib itself).
        # The builder's deep pass used to overwrite that RPATH with the
        # package lib/ entry, so bundled DT_NEEDED sonames stopped
        # resolving. The rewrite must keep existing $ORIGIN-relative
        # entries (dropping non-relocatable ones such as Homebrew-prefix
        # paths) and append the package lib/ entry.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            # Bundled lib in numpy.libs with a self-relative RPATH, as
            # the real wheel ships libscipy_openblas...so ($ORIGIN).
            bundled_dir = prefix / "libexec" / "site-packages" / "numpy.libs"
            bundled_dir.mkdir(parents=True)
            bundled = bundled_dir / "libbundled.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-march=x86-64",
                    "-mtune=generic",
                    f"-Wl,-rpath,{FAKE_RPATH}:$ORIGIN",
                    "-o",
                    str(bundled),
                    str(tmp / "lib.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            strip_host_crt_v3_note(bundled)
            # Extension .so with a bundled-libs RPATH and a DT_NEEDED on
            # the bundled soname, mirroring _multiarray_umath.
            ext_dir = prefix / "libexec" / "site-packages" / "numpy" / "_core"
            ext_dir.mkdir(parents=True)
            (tmp / "ext.c").write_text(
                "extern int demo_answer(void);\nint ext_answer(void){return demo_answer();}\n",
                encoding="utf-8",
            )
            ext = ext_dir / "_fake_ext.cpython-313-x86_64-linux-gnu.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-march=x86-64",
                    "-mtune=generic",
                    str(tmp / "ext.c"),
                    f"-L{bundled_dir}",
                    "-Wl,--no-as-needed",
                    "-l:libbundled.so",
                    f"-Wl,-rpath,{FAKE_RPATH}:$ORIGIN/../../numpy.libs",
                    "-o",
                    str(ext),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            strip_host_crt_v3_note(ext)
            before = run([READELF, "-d", str(ext)])
            self.assertIn("libbundled.so", before.stdout)
            self.assertIn("$ORIGIN/../../numpy.libs", before.stdout)
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted"
            ext_rpath = run(
                [
                    READELF,
                    "-d",
                    str(
                        extracted
                        / "libexec"
                        / "site-packages"
                        / "numpy"
                        / "_core"
                        / "_fake_ext.cpython-313-x86_64-linux-gnu.so"
                    ),
                ]
            )
            self.assertIn("$ORIGIN/../../numpy.libs", ext_rpath.stdout)
            self.assertIn("$ORIGIN/../../../../lib", ext_rpath.stdout)
            self.assertNotIn("linuxbrew", ext_rpath.stdout)
            self.assertNotIn(FAKE_RPATH, ext_rpath.stdout)
            bundled_rpath = run(
                [
                    READELF,
                    "-d",
                    str(
                        extracted
                        / "libexec"
                        / "site-packages"
                        / "numpy.libs"
                        / "libbundled.so"
                    ),
                ]
            )
            self.assertIn("$ORIGIN", bundled_rpath.stdout)
            self.assertIn("$ORIGIN/../../../lib", bundled_rpath.stdout)
            self.assertNotIn("linuxbrew", bundled_rpath.stdout)
            # Runtime smoke: the extracted extension must actually load
            # its bundled library through the preserved RPATH entry.
            probe = tmp / "probe.c"
            probe.write_text(
                "#include <dlfcn.h>\n"
                "int main(void){void *h=dlopen("
                '"'
                + str(
                    extracted
                    / "libexec"
                    / "site-packages"
                    / "numpy"
                    / "_core"
                    / "_fake_ext.cpython-313-x86_64-linux-gnu.so"
                )
                + '"'
                ", RTLD_NOW); return h?0:1;}\n",
                encoding="utf-8",
            )
            probe_bin = tmp / "probe"
            built = run([CC, "-o", str(probe_bin), str(probe), "-ldl"])
            self.assertEqual(built.returncode, 0, built.stderr)
            loaded = run([str(probe_bin)])
            self.assertEqual(loaded.returncode, 0, loaded.stderr)

    def test_nested_elf_without_rpath_resolves_same_dir_bundled_libs(self):
        # numpy 1.26.4's manylinux numpy.libs libraries ship with no RUNPATH
        # of their own; they rely on the extension RPATH for discovery and
        # then resolve sibling sonames from their own directory. The deep
        # rewrite must add $ORIGIN so bundled libraries resolve same-dir
        # DT_NEEDED entries and validation succeeds.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            (tmp / "sibling.c").write_text(
                "int sibling_answer(void){return 42;}\n", encoding="utf-8"
            )
            bundled_dir = prefix / "libexec" / "site-packages" / "numpy.libs"
            bundled_dir.mkdir(parents=True)
            sibling = bundled_dir / "libsibling.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-Wl,-soname,libsibling.so",
                    "-o",
                    str(sibling),
                    str(tmp / "sibling.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            strip_host_crt_v3_note(sibling)
            (tmp / "bundled.c").write_text(
                "extern int sibling_answer(void);\n"
                "int bundled_answer(void){return sibling_answer();}\n",
                encoding="utf-8",
            )
            bundled = bundled_dir / "libbundled.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-march=x86-64",
                    "-mtune=generic",
                    str(tmp / "bundled.c"),
                    f"-L{bundled_dir}",
                    "-Wl,--no-as-needed",
                    "-l:libsibling.so",
                    "-o",
                    str(bundled),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            strip_host_crt_v3_note(bundled)
            before = run([READELF, "-d", str(bundled)])
            self.assertNotIn("RUNPATH", before.stdout)
            self.assertNotIn("RPATH", before.stdout)
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted"
            rpath = run(
                [
                    READELF,
                    "-d",
                    str(
                        extracted
                        / "libexec"
                        / "site-packages"
                        / "numpy.libs"
                        / "libbundled.so"
                    ),
                ]
            )
            self.assertIn("$ORIGIN", rpath.stdout)
            self.assertIn("$ORIGIN/../../../lib", rpath.stdout)

    def test_build_rewrites_homebrew_interp_to_system_loader(self):
        # OLl: a prefix built against the Homebrew loader must come out of
        # build-standalone.sh with the system loader as PT_INTERP (and
        # $ORIGIN RPATH), and the result must validate.
        if not Path("/bin/true").is_file():
            self.skipTest("needs /bin/true")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = homebrew_interp_prefix(tmp)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_bin = out / "extracted" / "bin" / "heretek-demo"
            interp = run([READELF, "-l", str(extracted_bin)])
            self.assertIn("/lib64/ld-linux-x86-64.so.2", interp.stdout)
            self.assertNotIn("linuxbrew", interp.stdout)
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
                    "bash",
                    str(BUILD),
                    "--package",
                    "smoke-tool",
                    "--version",
                    "0.0.0-smoke",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            check = run(["sha256sum", "-c", "SHA256SUMS"], cwd=str(out))
            self.assertEqual(check.returncode, 0, check.stdout + check.stderr)

    def test_symlinked_tmpdir_rewrites_rpath(self):
        # EUEN_: with TMPDIR through a symlink (absolute or relative),
        # mktemp's lexical STAGE_DIR differs from readlink -f targets;
        # the builder must canonicalize STAGE_DIR or every ELF is
        # silently skipped and validation rejects the Homebrew RPATH.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            real_tmp = tmp / "real-tmp"
            real_tmp.mkdir()
            (tmp / "link-tmp").symlink_to(real_tmp, target_is_directory=True)
            for label, tmpdir_value, cwd in (
                ("abs-link", str(tmp / "link-tmp"), None),
                ("rel-link", "link-tmp", str(tmp)),
            ):
                with self.subTest(tmpdir=label):
                    out = tmp / f"out-{label}"
                    result = run(
                        [
                            "bash",
                            str(BUILD),
                            "--package",
                            "heretek-demo",
                            "--version",
                            "1.0.0",
                            "--input-dir",
                            str(prefix),
                            "--out-dir",
                            str(out),
                        ],
                        env={**os.environ, "TMPDIR": tmpdir_value},
                        cwd=cwd,
                    )
                    self.assertEqual(
                        result.returncode, 0, result.stdout + result.stderr
                    )
                    extracted_bin = out / "extracted" / "bin" / "heretek-demo"
                    rpath = run([READELF, "-d", str(extracted_bin)])
                    self.assertIn("$ORIGIN/../lib", rpath.stdout)
                    self.assertNotIn("linuxbrew", rpath.stdout)

    def test_nested_elf_needed_resolves_via_runpath(self):
        # EUEOY: a nested ELF (libexec/web/addon.node) whose DT_NEEDED
        # soname ships only in the package lib/ must resolve via its
        # $ORIGIN/../../lib RUNPATH, not via ../lib from its own dir.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            (prefix / "libexec" / "web").mkdir(parents=True)
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            lib = prefix / "lib" / "libheretekdemo.so"
            built_lib = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-Wl,-soname,libheretekdemo.so",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(lib),
                    str(tmp / "lib.c"),
                ]
            )
            self.assertEqual(built_lib.returncode, 0, built_lib.stderr)
            (tmp / "addon.c").write_text(
                "extern int demo_answer(void);\n"
                "int addon_answer(void){return demo_answer();}\n",
                encoding="utf-8",
            )
            addon = prefix / "libexec" / "web" / "addon.node"
            built_addon = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    str(tmp / "addon.c"),
                    f"-L{prefix / 'lib'}",
                    "-lheretekdemo",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(addon),
                ]
            )
            self.assertEqual(built_addon.returncode, 0, built_addon.stderr)
            needed = run([READELF, "-d", str(addon)])
            self.assertIn("libheretekdemo.so", needed.stdout)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "nested-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted" / "libexec" / "web" / "addon.node"
            rpath = run([READELF, "-d", str(extracted)])
            self.assertIn("$ORIGIN/../../lib", rpath.stdout)

    def test_elf_needing_loader_soname_resolves_via_lib64(self):
        # A wheel ELF may carry DT_NEEDED ld-linux-x86-64.so.2 (the
        # loader soname itself, as pydantic-core does). It resolves via
        # the host loader path, where the loader lives in /lib64 -- a
        # directory distinct from /lib on Debian/Ubuntu -- so the
        # validator's host search must include the /lib64 dirs.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            lib = prefix / "lib" / "libheretekdemo.so"
            built_lib = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-Wl,--no-as-needed",
                    "-Wl,-soname,libheretekdemo.so",
                    "-o",
                    str(lib),
                    str(tmp / "lib.c"),
                    "-l:ld-linux-x86-64.so.2",
                ]
            )
            self.assertEqual(built_lib.returncode, 0, built_lib.stderr)
            needed = run([READELF, "-d", str(lib)])
            self.assertIn("ld-linux-x86-64.so.2", needed.stdout)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "loader-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_root_level_elf_gets_package_lib_rpath(self):
        # CodeRabbit #161: a root-level ELF (depth has no "/") must get
        # $ORIGIN/lib, not $ORIGIN/../lib -- the latter resolves outside
        # the package and validation rejects a lib/ only SONAME.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            lib = prefix / "lib" / "libheretekdemo.so"
            built_lib = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-Wl,-soname,libheretekdemo.so",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(lib),
                    str(tmp / "lib.c"),
                ]
            )
            self.assertEqual(built_lib.returncode, 0, built_lib.stderr)
            (tmp / "addon.c").write_text(
                "extern int demo_answer(void);\n"
                "int addon_answer(void){return demo_answer();}\n",
                encoding="utf-8",
            )
            addon = prefix / "addon.node"
            built_addon = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    str(tmp / "addon.c"),
                    f"-L{prefix / 'lib'}",
                    "-lheretekdemo",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(addon),
                ]
            )
            self.assertEqual(built_addon.returncode, 0, built_addon.stderr)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "root-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted" / "addon.node"
            rpath = run([READELF, "-d", str(extracted)])
            self.assertIn("$ORIGIN/lib", rpath.stdout)
            self.assertNotIn("$ORIGIN/../lib", rpath.stdout)

    def test_refuses_overwrite(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath="$ORIGIN/../lib")
            out = tmp / "out"
            first = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            second = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "heretek-demo",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertNotEqual(second.returncode, 0)
            self.assertIn("already exists", second.stderr)


class TestWorkflow(unittest.TestCase):
    """Stdlib-only workflow checks (Thread 15).

    The standalone suite must run without extra pip installs, so this class
    parses the workflow with plain text/regex assertions instead of PyYAML.
    Full YAML parsing stays in lint-and-test.yml, which installs PyYAML
    (pinned, --only-binary) for its own `yaml.safe_load` sweep.
    """

    def test_workflow_yaml_and_permissions(self):
        self.assertTrue(WORKFLOW.is_file())
        text = WORKFLOW.read_text(encoding="utf-8")
        # Top-level permissions must stay empty ({}); each job scopes its own.
        self.assertIn("\npermissions: {}\n", text)
        self.assertIn("name: Validate standalone pipeline", text)
        self.assertIn("name: Plan standalone publish matrix", text)
        self.assertRegex(text, r"validate:\n\s+name: Validate standalone pipeline")
        self.assertRegex(
            text, r"publish:\n\s+name: Publish \(\$\{\{ matrix\.item\.package \}\}"
        )
        self.assertIn("contents: read", text)
        self.assertIn("contents: write", text)
        self.assertIn("needs: validate", text)
        for pin in (
            "actions/checkout@",
            "actions/upload-artifact@",
            "actions/setup-python@",
        ):
            self.assertIn(pin, text)
        # setup-homebrew moved into the shared publish-shape composite
        # (D5); the pin must stay full-SHA pinned there instead.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("Homebrew/actions/setup-homebrew@", composite)
        self.assertRegex(composite, r"Homebrew/actions/setup-homebrew@[0-9a-f]{40}")
        # Pins must be full SHAs (40 hex), never floating tags like @v4.
        self.assertNotRegex(
            text, r"actions/(?:checkout|upload-artifact|setup-python)@v\d"
        )
        self.assertRegex(
            text, r"actions/(?:checkout|upload-artifact|setup-python)@[0-9a-f]{40}"
        )
        self.assertIn("gh release", text)
        # Remote-script installers, unpinned pip, and unpinned go install are
        # banned (S8482/S6506/S8541/S8544/S8545); Hygiene workflow runs actionlint.
        self.assertNotIn("go install", text)
        self.assertNotIn("pip install", text)
        self.assertNotIn("download-actionlint", text)

    def test_standalone_jobs_pin_ubuntu_24_04_runner(self):
        # Build on glibc 2.39 (Ubuntu 24.04), compatible with Debian 13 and
        # Ubuntu 24.04 LXC guests; ubuntu-latest moved to Ubuntu 26.04
        # (glibc 2.43) and produced binaries that fail on the lab LXCs.
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertNotIn("runs-on: ubuntu-latest", text)
        self.assertEqual(text.count("runs-on: ubuntu-24.04"), 4)

    def test_workflow_dispatch_package_choices(self):
        # workflow_dispatch accepts a free-form string so any registered
        # package is selectable without a GitHub 100-choice cap.
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("packages:", text)
        self.assertIn("type: string", text)
        self.assertIn("single name, comma-separated list, or 'missing'", text)
        packages = standalone_packages()
        for expected in (
            "libosmos",
            "gufo",
            "kyojin",
            "rocm-runtime",
            "artlite",
            "crucible",
            "lightrag",
            "chandra-ocr",
            "distributed-llama",
        ):
            self.assertIn(expected, packages)
        for pruned in (
            "kanidm",
            "hickory-dns",
            "keila",
            "lemmy",
            "mcaptcha",
            "crawlab",
            "fider",
            "stump",
            "bookshelf",
            "yac-reader-library",
            "readur",
            "gerbera",
            "mythtv",
        ):
            self.assertNotIn(pruned, packages)

    def test_default_version_derived_from_formula_and_autobump_syncs_registry(self):
        # CodeRabbit PR #170: a default standalone dispatch must not
        # read a stale pkg/packages.json version after autobump advances
        # the formula. The resolve step derives the default from the
        # formula's explicit version (or, for URL-only formulae such as
        # fider, the GitHub tag in its URL; registry as last-resort
        # fallback), and the autobump per-formula loop stages
        # pkg/packages.json so the registry is bumped together with the
        # formula and pin.
        text = WORKFLOW.read_text(encoding="utf-8")
        planner = (REPO_ROOT / "scripts" / "plan_standalone_builds.py").read_text(
            encoding="utf-8"
        )
        self.assertIn("python3 scripts/plan_standalone_builds.py", text)
        self.assertIn("def resolve_version(", planner)
        self.assertIn("def _formula_file(", planner)
        self.assertIn("resolve_under(", planner)
        # CodeRabbit PR #179: URL-only formulae (fider) have no explicit
        # version line, so default_version must also derive the version
        # from the GitHub tag in the formula URL (leading v stripped for
        # numeric tags) before falling back to the registry.
        self.assertIn("archive/refs/tags", planner)
        self.assertIn("releases/download", planner)
        self.assertIn("^v", planner)
        autobump = (REPO_ROOT / ".github" / "workflows" / "autobump.yml").read_text(
            encoding="utf-8"
        )
        self.assertIn(
            'git add -- "Formula/${formula}.rb" .github/upstream-pins.json pkg/packages.json',
            autobump,
        )

    def test_portable_x86_64_baseline_flags_and_ubuntu_24_04(self):
        hosted = (REPO_ROOT / ".github" / "workflows" / "build-hosted.yml").read_text(
            encoding="utf-8"
        )
        self.assertNotIn("runs-on: ubuntu-latest", hosted)
        self.assertEqual(hosted.count("runs-on: ubuntu-24.04"), 2)
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        bottle_action = (
            REPO_ROOT / ".github" / "actions" / "brew-bottle-build" / "action.yml"
        ).read_text(encoding="utf-8")
        for text in (composite, bottle_action):
            self.assertIn('HOMEBREW_OPTFLAGS="-march=x86-64 -mtune=generic"', text)
            self.assertIn('RUSTFLAGS="-C target-cpu=x86-64"', text)
            self.assertIn("GOAMD64=v1", text)
            self.assertIn('CGO_CFLAGS="-march=x86-64 -mtune=generic"', text)
        self.assertIn(
            'brew install --build-bottle "heretek-ai/tap/${formula_name}"',
            composite,
        )
        self.assertNotIn("--build-from-source --build-bottle", composite)
        self.assertIn("--allow-avx512", composite)
        self.assertIn("--allow-avx2", composite)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn(
            'python3 scripts/plan_standalone_builds.py --resolve-version "${detected}"',
            workflow,
        )
        self.assertIn("--allow-avx512", workflow)
        self.assertIn("--allow-avx2", workflow)

    def test_composite_checks_linux_bottle_before_source_fallback(self):
        # Homebrew's plain `brew install` falls back to a native-arch source
        # build (build_bottle=false) when no x86_64_linux bottle exists, which
        # emitted AVX-512 instructions on GitHub runners. Non-AVX-512 packages
        # must probe bottle metadata and force either --force-bottle or a
        # --build-bottle source build, never a bare install. Homebrew treats
        # --build-bottle as implying build-from-source and rejects combining
        # it with --build-from-source.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        match = re.search(
            r'(?ms)^        if \[ "\$\{allow_avx512\}" != "true" \]; then\n'
            r"(.*?)^        else\n",
            composite,
        )
        self.assertIsNotNone(match)
        portable_branch = match.group(1)
        self.assertIn(
            'has_linux_bottle="$(brew info --json=v2 "heretek-ai/tap/${formula_name}"',
            portable_branch,
        )
        self.assertIn('has("x86_64_linux")', portable_branch)
        self.assertIn('|| has_linux_bottle="false"', portable_branch)
        arms = re.search(
            r'(?ms)^          if \[ "\$\{has_linux_bottle\}" = "true" \]; then\n'
            r"(?P<bottle>.*?)^          else\n"
            r"(?P<source>.*?)^          fi\n",
            portable_branch,
        )
        self.assertIsNotNone(arms)
        bottle_arm = arms.group("bottle")
        source_arm = arms.group("source")
        self.assertIn(
            'brew install --force-bottle "heretek-ai/tap/${formula_name}" || \\',
            bottle_arm,
        )
        self.assertIn(
            'brew install --build-bottle "heretek-ai/tap/${formula_name}"',
            bottle_arm,
        )
        self.assertEqual(
            source_arm.strip(),
            'brew install --build-bottle "heretek-ai/tap/${formula_name}"',
        )
        self.assertNotIn("--build-from-source --build-bottle", composite)
        stripped = portable_branch.replace(
            'brew install --force-bottle "heretek-ai/tap/${formula_name}"', ""
        ).replace('brew install --build-bottle "heretek-ai/tap/${formula_name}"', "")
        self.assertNotRegex(
            stripped,
            r'brew install\s+"?heretek-ai/tap/\$\{formula_name\}"?',
        )
        self.assertIn(
            'brew install "heretek-ai/tap/${formula_name}" || \\',
            composite.split("else\n", 1)[-1],
        )
        lab_script = (REPO_ROOT / "scripts" / "lab_formula_test.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn(
            'brew install --build-bottle "heretek-ai/tap/${FORMULA}"',
            lab_script,
        )
        self.assertNotIn("--build-from-source --build-bottle", lab_script)


class TestShadowPublish(unittest.TestCase):
    """D5 Phase 1.1: the PR shadow job runs the publish shape but can
    never publish. Stdlib-only text assertions, same style as
    TestWorkflow. Guards: pull_request-only, contents: none (job-level
    ``permissions: {}``), no token (empty), no release step inside
    the shadow job, shared composite action with the publish job, and
    changed-package detection with the distributed-llama fallback."""

    ACTION = (
        REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
    )

    def _job_block(self, job: str) -> str:
        text = WORKFLOW.read_text(encoding="utf-8")
        match = re.search(rf"(?ms)^  {job}:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\Z)", text)
        self.assertIsNotNone(match, f"job '{job}' not found in workflow")
        return match.group(1)

    def test_shadow_job_exists_pr_only_and_holds_no_permissions(self):
        block = self._job_block("shadow-publish")
        self.assertIn("name: Shadow publish (dry-run)", block)
        self.assertIn("github.event_name == 'pull_request'", block)
        self.assertIn("permissions: {}", block)
        self.assertIn("timeout-minutes: 45", block)
        self.assertNotIn("contents: write", block)
        self.assertNotIn("secrets.GITHUB_TOKEN", block)
        self.assertIn('github-token: ""', block)
        self.assertNotIn("dummy-shadow-token", block)

    def test_shadow_job_cannot_publish_and_uses_shared_composite(self):
        block = self._job_block("shadow-publish")
        # The hard guard: no release creation/upload can hide in the
        # shadow job; the publish step lives only in the publish job.
        self.assertNotIn("gh release", block)
        self.assertNotIn("Publish GitHub Release", block)
        self.assertIn("uses: ./.github/actions/standalone-publish-shape", block)
        self.assertIn("pkg/validate-standalone.py", block)
        self.assertIn("sha256sum -c SHA256SUMS", block)
        publish = self._job_block("publish")
        self.assertIn("uses: ./.github/actions/standalone-publish-shape", publish)
        self.assertIn("contents: write", publish)
        self.assertIn("gh release", publish)

    def test_composite_holds_bootstrap_and_real_build_only(self):
        self.assertTrue(self.ACTION.is_file())
        text = self.ACTION.read_text(encoding="utf-8")
        # Landlock-exercising bootstrap stays identical to publish:
        # HOME redirect under RUNNER_TEMP, unsandboxed homebrew/core
        # pre-tap, sandboxed brew install from the checkout's tap.
        self.assertIn('export HOME="${RUNNER_TEMP}/brew-home"', text)
        self.assertIn("brew tap homebrew/core", text)
        self.assertIn('brew install "heretek-ai/tap/${formula_name}"', text)
        self.assertIn("HOMEBREW_NO_INSTALL_FROM_API=1", text)
        # Real (non-dry-run) builder pass; --dry-run must never appear
        # in a run step (the failure mode this job exists to prevent).
        self.assertIn("bash pkg/build-standalone.sh", text)
        self.assertNotIn("--dry-run", text)
        # The composite never publishes either.
        self.assertNotIn("gh release", text)
        self.assertNotIn("contents: write", text)
        # Regression (run 49712147232): GitHub templates every
        # expression in a composite manifest, including prose such as
        # input descriptions, and the secrets context is unavailable
        # there — a literal secrets reference in a description made
        # the runner reject the whole action ("Unrecognized
        # named-value: 'secrets'") before any step ran. Callers pass
        # the token at the uses: site instead (publish: real secret,
        # shadow: empty token); the composite may only ever
        # reference inputs.*.
        self.assertNotIn("secrets.", text)
        self.assertNotIn("${{ secrets", text)
        publish = self._job_block("publish")
        self.assertIn("github-token: ${{ secrets.GITHUB_TOKEN }}", publish)

    def test_composite_accepts_homebrew_formula_revision_suffix(self):
        # Homebrew reports versions built from `revision N` formulae as
        # `<version>_N`; kyojin/rocm-runtime set revision 1, so the exact
        # comparison rejected valid builds. Allow only the numeric revision
        # suffix and keep rejecting any other mismatch. Run the actual
        # composite condition under bash so `[ ... ]` glob bugs fail here.
        text = self.ACTION.read_text(encoding="utf-8")
        self.assertIn('built_revision="${built_version#"${VERSION}"}"', text)
        self.assertIn('[[ ! "${built_revision}" =~ ^_[0-9]+$ ]]', text)
        match = re.search(
            r'(?ms)^        if \[ -n "\$\{built_version\}" \].*?^        fi\n',
            text,
        )
        self.assertIsNotNone(match)
        condition = match.group(0).replace("exit 1", "return 1")
        script = (
            "set -u\n"
            "check() {\n"
            '  local VERSION="$1" built_version="$2" PACKAGE=demo\n'
            '  built_revision="${built_version#"${VERSION}"}"\n'
            f"{condition}"
            "  return 0\n"
            "}\n"
            'check "$1" "$2"\n'
        )
        for version, built, want_ok in (
            ("1.2", "1.2_1", True),
            ("1.2", "1.2_10", True),
            ("1.2", "1.2", True),
            ("1.2", "1.20", False),
            ("1.2", "1.2.1", False),
            ("1.2", "1.2_x", False),
            ("1.2", "1.3", False),
        ):
            with self.subTest(version=version, built=built):
                r = run(["bash", "-c", script, "check", version, built])
                self.assertEqual(r.returncode == 0, want_ok, r.stdout + r.stderr)

    def test_pr_trigger_covers_formula_and_shadow_inputs(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        trigger = text.split("release:", 1)[0]
        self.assertIn('"Formula/**"', trigger)
        self.assertIn('".github/actions/standalone-publish-shape/**"', trigger)
        self.assertIn('".github/workflows/build-standalone.yml"', trigger)

    def test_shadow_package_detection_fallback(self):
        block = self._job_block("shadow-publish")
        self.assertIn("git diff --name-only", block)
        self.assertIn('detected="distributed-llama"', block)
        self.assertIn("representative package 'distributed-llama'", block)


class TestScriptOnlyAndTraversal(unittest.TestCase):
    """Regression tests for Threads 10/11/12/13/14 and Sonar S8707/S8705."""

    def test_script_only_real_build_passes(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho script-only\n", encoding="utf-8")
            tool.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "tool-pkg",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            entry = manifest["releases"]["1.0.0"]["linux-x86_64"]
            self.assertEqual(entry["binaries"], ["bin/tool"])

    def test_symlink_inventory_includes_commands(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir(parents=True)
            real = prefix / "libexec" / "tool-cmd"
            real.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            real.chmod(0o755)
            # Homebrew-style absolute link: the builder must relativize it
            # to an in-package target before packing (Thread 8).
            (prefix / "bin" / "tool-cmd").symlink_to(real)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "tool-pkg",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            entry = manifest["releases"]["1.0.0"]["linux-x86_64"]
            self.assertIn("bin/tool-cmd", entry["binaries"])

    def test_libexec_elf_is_inventoried_and_validated(self):
        # ETCv5: a better-sqlite3-style .node ELF under libexec/web must be
        # listed in the manifest, $ORIGIN-rewritten, and checked -- even
        # with --script-only for the shell wrappers.
        if not (CC and PATCHELF and READELF):
            self.skipTest("needs gcc/patchelf/readelf")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            (tmp / "addon.c").write_text(LIB_C, encoding="utf-8")
            addon = (
                prefix
                / "libexec"
                / "web"
                / "node_modules"
                / "better-sqlite3"
                / "prebuilds"
                / "linux-x64.node"
            )
            addon.parent.mkdir(parents=True)
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(addon),
                    str(tmp / "addon.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "tool-pkg",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            entry = manifest["releases"]["1.0.0"]["linux-x86_64"]
            rel = "libexec/web/node_modules/better-sqlite3/prebuilds/linux-x64.node"
            self.assertIn(rel, entry["binaries"])
            extracted = out / "extracted" / rel
            rpath = run([READELF, "-d", str(extracted)])
            self.assertIn("$ORIGIN/", rpath.stdout)
            self.assertNotIn("linuxbrew", rpath.stdout)

    def test_unlisted_bad_elf_rejected_even_script_only(self):
        # ETCv5 backstop: an ELF absent from the manifest inventory must
        # fail validation even under --allow-no-elf.
        if not (CC and READELF and ZSTD):
            self.skipTest("needs gcc/readelf/zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "lib").mkdir()
            tool = prefix / "bin" / "tool"
            tool.write_text("#!/bin/sh\necho tool\n", encoding="utf-8")
            tool.chmod(0o755)
            (tmp / "addon.c").write_text(LIB_C, encoding="utf-8")
            addon = prefix / "libexec" / "evil.node"
            addon.parent.mkdir(parents=True, exist_ok=True)
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(addon),
                    str(tmp / "addon.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            release = tmp / "release"
            release.mkdir()
            # Tar the whole prefix (as build-standalone.sh does), not just
            # bin/+lib/: the point is an ELF the manifest never lists.
            raw = tmp / "full.tar"
            packed = run([TAR, "-C", str(prefix), "-cf", str(raw), "."])
            self.assertEqual(packed.returncode, 0, packed.stderr)
            tarball = release / "tool-pkg-1.0.0-linux-x86_64.tar.zst"
            comp = run([ZSTD, "-q", "-T0", "-19", "-o", str(tarball), str(raw)])
            self.assertEqual(comp.returncode, 0, comp.stderr)
            generate(tarball, release, binaries="bin/tool", package="tool-pkg")
            result = run(
                [sys.executable, str(VALIDATE), "--dir", str(release), "--allow-no-elf"]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn("evil.node", result.stderr)

    def test_relocate_yac_reader_library_patches_datadir(self):
        # The keg ELF bakes DATADIR=<keg>/share and resolves its web-UI
        # docroot from it (DATADIR/yacreader/server/docroot) with no
        # runtime override, so the generic $ORIGIN RPATH + interp
        # normalization alone would ship a Web UI pointing at the build
        # machine's Cellar. Relocation must patch that one string to
        # ./share, move the ELF to libexec/, and leave a launcher that
        # cds to the package root only for `start` (so the docroot
        # resolves from any cwd) while other subcommands keep the
        # caller's cwd. Exercised for real on a compiled fixture under
        # both the canonical linuxbrew prefix and a non-default
        # /opt/brew-style prefix (ETCwV parity); the caller's original
        # binary must stay byte-identical.
        if not (CC and PATCHELF and READELF and ZSTD):
            self.skipTest("needs gcc/patchelf/readelf/zstd")
        datadirs = (
            "/home/" + "linuxbrew/.linuxbrew/Cellar/yac-reader-library/10.5.1/share",
            "/opt/brew/Cellar/yac-reader-library/10.5.1/share",
        )
        for datadir in datadirs:
            with self.subTest(datadir=datadir):
                with tempfile.TemporaryDirectory() as td:
                    tmp = Path(td)
                    prefix = tmp / "prefix"
                    (prefix / "bin").mkdir(parents=True)
                    (prefix / "share" / "yacreader" / "server" / "docroot").mkdir(
                        parents=True
                    )
                    sample_dir = prefix / "share" / "yac-reader-library"
                    sample_dir.mkdir(parents=True)
                    (sample_dir / "YACReaderLibrary.ini").write_text(
                        "[listener]\nhost=127.0.0.1\nport=18025\n", encoding="utf-8"
                    )
                    (tmp / "main.c").write_text(
                        "#include <stdio.h>\n"
                        "#include <unistd.h>\n"
                        f'static const char datadir[] = "{datadir}";\n'
                        "int main(int argc, char **argv) {\n"
                        "    char cwd[4096];\n"
                        "    if (!getcwd(cwd, sizeof cwd)) return 2;\n"
                        '    printf("arg=%s datadir=%s cwd=%s\\n",'
                        ' argc > 1 ? argv[1] : "", datadir, cwd);\n'
                        "    return 0;\n"
                        "}\n",
                        encoding="utf-8",
                    )
                    elf = prefix / "bin" / "YACReaderLibraryServer"
                    built = run(
                        [
                            CC,
                            "-O0",
                            "-march=x86-64",
                            "-mtune=generic",
                            "-o",
                            str(elf),
                            str(tmp / "main.c"),
                        ]
                    )
                    self.assertEqual(built.returncode, 0, built.stderr)
                    strip_host_crt_v3_note(elf)
                    original_bytes = elf.read_bytes()
                    self.assertIn(datadir.encode(), original_bytes)
                    out = tmp / "out"
                    result = run(
                        [
                            "bash",
                            str(BUILD),
                            "--package",
                            "yac-reader-library",
                            "--version",
                            "10.5.1",
                            "--input-dir",
                            str(prefix),
                            "--out-dir",
                            str(out),
                        ]
                    )
                    self.assertEqual(
                        result.returncode, 0, result.stdout + result.stderr
                    )
                    manifest = json.loads(
                        (out / "manifest.json").read_text(encoding="utf-8")
                    )
                    entry = manifest["releases"]["10.5.1"]["linux-x86_64"]
                    self.assertEqual(
                        entry["binaries"],
                        [
                            "bin/YACReaderLibraryServer",
                            "libexec/YACReaderLibraryServer",
                        ],
                    )
                    extracted_root = (out / "extracted").resolve()
                    launcher = extracted_root / "bin" / "YACReaderLibraryServer"
                    launcher_text = launcher.read_text(encoding="utf-8")
                    self.assertTrue(launcher_text.startswith("#!/usr/bin/env bash"))
                    self.assertIn("libexec/YACReaderLibraryServer", launcher_text)
                    patched = (
                        extracted_root / "libexec" / "YACReaderLibraryServer"
                    ).read_bytes()
                    self.assertNotIn(b"Cellar/yac-reader-library", patched)
                    self.assertIn(b"./share\x00", patched)
                    # `start` runs from the package root even when the
                    # caller launches from elsewhere; other subcommands
                    # keep the caller's cwd (relative library paths).
                    elsewhere = tmp / "elsewhere"
                    elsewhere.mkdir()
                    started = run([str(launcher), "start"], cwd=str(elsewhere))
                    self.assertEqual(started.returncode, 0, started.stderr)
                    self.assertIn("arg=start", started.stdout)
                    self.assertIn("datadir=./share", started.stdout)
                    self.assertIn(f"cwd={extracted_root}", started.stdout)
                    listed = run([str(launcher), "list-libraries"], cwd=str(elsewhere))
                    self.assertEqual(listed.returncode, 0, listed.stderr)
                    self.assertIn(f"cwd={elsewhere.resolve()}", listed.stdout)
                    # The server accepts leading options before the
                    # command (`[options] command`; --help), so `start`
                    # after a value-taking option -- or after the `--`
                    # terminator -- must still cd to the package root.
                    started_late = run(
                        [str(launcher), "--port", "18025", "start"],
                        cwd=str(elsewhere),
                    )
                    self.assertEqual(started_late.returncode, 0, started_late.stderr)
                    self.assertIn("datadir=./share", started_late.stdout)
                    self.assertIn(f"cwd={extracted_root}", started_late.stdout)
                    started_terminated = run(
                        [str(launcher), "--", "start"], cwd=str(elsewhere)
                    )
                    self.assertEqual(
                        started_terminated.returncode, 0, started_terminated.stderr
                    )
                    self.assertIn(f"cwd={extracted_root}", started_terminated.stdout)
                    # A `start` consumed as --port's value is not the
                    # command: the caller's directory is kept.
                    value_only = run(
                        [str(launcher), "--port", "start"], cwd=str(elsewhere)
                    )
                    self.assertEqual(value_only.returncode, 0, value_only.stderr)
                    self.assertIn(f"cwd={elsewhere.resolve()}", value_only.stdout)
                    # The caller's original keg binary is untouched and
                    # no libexec/ appears in the caller's prefix.
                    self.assertEqual(elf.read_bytes(), original_bytes)
                    self.assertFalse((prefix / "libexec").exists())

    def test_relocate_yac_reader_library_symlinked_bin_rejected(self):
        # If <prefix>/bin is a symlink, `cp -a` staging preserves it and
        # relocation would patch/move the caller's original binary
        # through the link. The build must fail before the edit and leave
        # the original untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = "not-a-real-elf"
            (real_bin / "YACReaderLibraryServer").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "yac-reader-library",
                    "--version",
                    "10.5.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual(
                (real_bin / "YACReaderLibraryServer").read_text(encoding="utf-8"),
                original,
            )

    def test_relocate_yac_reader_library_readonly_symlinked_elf(self):
        # CodeRabbit PR #213: if bin/YACReaderLibraryServer is an
        # absolute symlink to a 0555 keg ELF, materializing it with
        # `cp -a` preserves 0555 and the writable-stage chmod has
        # already run, so the in-place DATADIR patch raises
        # PermissionError for a non-root builder. The staged copy must
        # be made owner-writable (the source ELF left unchanged).
        if not (CC and PATCHELF and READELF and ZSTD):
            self.skipTest("needs gcc/patchelf/readelf/zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "yacreader" / "server" / "docroot").mkdir(parents=True)
            datadir = (
                "/home/" + "linuxbrew/.linuxbrew/Cellar/yac-reader-library/10.5.1/share"
            )
            (tmp / "main.c").write_text(
                "#include <stdio.h>\n"
                f'static const char datadir[] = "{datadir}";\n'
                'int main(void) { printf("%s\\n", datadir); return 0; }\n',
                encoding="utf-8",
            )
            real_dir = tmp / "real"
            real_dir.mkdir()
            real_elf = real_dir / "YACReaderLibraryServer"
            built = run(
                [
                    CC,
                    "-O0",
                    "-march=x86-64",
                    "-mtune=generic",
                    "-o",
                    str(real_elf),
                    str(tmp / "main.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            strip_host_crt_v3_note(real_elf)
            real_elf.chmod(0o555)
            original_bytes = real_elf.read_bytes()
            (prefix / "bin" / "YACReaderLibraryServer").symlink_to(real_elf)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "yac-reader-library",
                    "--version",
                    "10.5.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            patched = (
                out / "extracted" / "libexec" / "YACReaderLibraryServer"
            ).read_bytes()
            self.assertNotIn(b"Cellar/yac-reader-library", patched)
            self.assertIn(b"./share\x00", patched)
            # The source ELF is unchanged and stays read-only.
            self.assertEqual(real_elf.read_bytes(), original_bytes)
            self.assertEqual(real_elf.stat().st_mode & 0o222, 0)

    def test_relocate_yac_reader_library_symlinked_libexec_rejected(self):
        # CodeRabbit PR #213: if <prefix>/libexec symlinks to an empty
        # external directory, `cp -a` staging preserves the link and
        # the `mv` into libexec/ would write the patched ELF outside
        # the private stage (the later containment check aborts, but
        # its cleanup removes only STAGE_DIR, leaving the external
        # file behind). Relocation must reject the symlinked libexec
        # before patching/moving and leave the external dir unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            elf = prefix / "bin" / "YACReaderLibraryServer"
            original = (
                b"\x00/home/"
                b"linuxbrew/.linuxbrew/Cellar/yac-reader-library/10.5.1/share\x00payload"
            )
            elf.write_bytes(original)
            elf.chmod(0o755)
            external = tmp / "external-libexec"
            external.mkdir()
            (prefix / "libexec").symlink_to(external, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "yac-reader-library",
                    "--version",
                    "10.5.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked libexec", result.stderr)
            # Rejected before patching: staged input untouched too.
            self.assertEqual(elf.read_bytes(), original)
            # The failed build must not write outside the stage.
            self.assertEqual(list(external.iterdir()), [])

    def test_relocate_bookshelf_nondefault_prefix(self):
        # The keg launcher bakes the brew sqlite/ICU lib dirs, libexec/bin
        # and var/bookshelf paths; a /opt/brew-built keg must still
        # relocate to package-relative paths with no Homebrew prefix and
        # create <package>/var/bookshelf (0700) for the standalone state.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "bin").mkdir(parents=True)
            launcher = prefix / "libexec" / "bookshelf"
            launcher.write_text(
                "#!/bin/bash\n"
                "# Generated by the bookshelf Homebrew formula. Do not edit.\n"
                "set -euo pipefail\n"
                'export LD_LIBRARY_PATH="/opt/brew/opt/sqlite/lib:/opt/brew/opt/icu4c@79/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                'export Readarr__Server__BindAddress="${Readarr__Server__BindAddress:-127.0.0.1}"\n'
                'export Readarr__Server__Port="${Readarr__Server__Port:-18153}"\n'
                'export METADATA_URL="${METADATA_URL:-https://hardcover.bookinfo.pro}"\n'
                'export HARDCOVER="${HARDCOVER:-true}"\n'
                'cd -- "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin"\n'
                'BOOKSHELF_DATA_DIR="${BOOKSHELF_DATA_DIR:-/opt/brew/var/bookshelf}"\n'
                'exec "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin/Readarr" -nobrowser -data="$BOOKSHELF_DATA_DIR" "$@"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "bookshelf").symlink_to("../libexec/bookshelf")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bookshelf",
                    "--version",
                    "0.4.21.20260911032746-git3ac41f7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "bookshelf").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertIn('export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"', extracted)
            self.assertIn(
                'BOOKSHELF_KEG_ROOT="$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")"; cd -- "$BOOKSHELF_KEG_ROOT/libexec/bin"',
                extracted,
            )
            self.assertIn(
                'BOOKSHELF_DATA_DIR="${BOOKSHELF_DATA_DIR:-$BOOKSHELF_KEG_ROOT/var/bookshelf}"',
                extracted,
            )
            self.assertIn(
                'exec "$BOOKSHELF_KEG_ROOT/libexec/bin/Readarr" -nobrowser -data="${BOOKSHELF_DATA_DIR:-$BOOKSHELF_KEG_ROOT/var/bookshelf}" "$@"',
                extracted,
            )
            var_dir = out / "extracted" / "var" / "bookshelf"
            self.assertTrue(var_dir.is_dir())
            alias = out / "extracted" / "bin" / "bookshelf"
            self.assertTrue(alias.is_symlink())
            self.assertEqual(
                alias.resolve(), (out / "extracted" / "libexec" / "bookshelf").resolve()
            )

    def test_relocate_bookshelf_symlinked_libexec_preserves_original(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            (real_libexec / "bin").mkdir(parents=True)
            original = (
                "#!/bin/bash\n"
                "set -euo pipefail\n"
                'export LD_LIBRARY_PATH="/opt/brew/opt/sqlite/lib:/opt/brew/opt/icu4c@79/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                'export Readarr__Server__Port="${Readarr__Server__Port:-18153}"\n'
                'cd -- "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin"\n'
                'exec "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin/Readarr" -nobrowser -data="${BOOKSHELF_DATA_DIR:-/opt/brew/var/bookshelf}" "$@"\n'
            )
            (real_libexec / "bookshelf").write_text(original, encoding="utf-8")
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            (prefix / "bin" / "bookshelf").symlink_to("../libexec/bookshelf")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bookshelf",
                    "--version",
                    "0.4.21.20260911032746-git3ac41f7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "bookshelf").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (real_libexec / "bookshelf").read_text(encoding="utf-8"), original
            )

    def test_relocate_bookshelf_readonly_symlinked_libexec(self):
        # CodeRabbit PR #263: a symlinked libexec pointing at a read-only
        # (0555 dir / 0444 file) keg tree is materialized by `cp -a` after
        # the stage-wide writable pass, so relocation must restore owner
        # writability on the staged copy (non-following) or `sed -i` and
        # the ELF RPATH rewrites fail and the source tree stays untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            (real_libexec / "bin").mkdir(parents=True)
            original = (
                "#!/bin/bash\n"
                "set -euo pipefail\n"
                'export LD_LIBRARY_PATH="/opt/brew/opt/sqlite/lib:/opt/brew/opt/icu4c@79/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                'export Readarr__Server__Port="${Readarr__Server__Port:-18153}"\n'
                'cd -- "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin"\n'
                'exec "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin/Readarr" -nobrowser -data="${BOOKSHELF_DATA_DIR:-/opt/brew/var/bookshelf}" "$@"\n'
            )
            launcher = real_libexec / "bookshelf"
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o444)
            payload = real_libexec / "bin" / "payload.dat"
            payload.write_bytes(b"readonly payload")
            payload.chmod(0o444)
            (real_libexec / "bin").chmod(0o555)
            real_libexec.chmod(0o555)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            (prefix / "bin" / "bookshelf").symlink_to("../libexec/bookshelf")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bookshelf",
                    "--version",
                    "0.4.21.20260911032746-git3ac41f7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            # Restore the fixture directories before leaving the tempdir
            # context (addCleanup runs after TemporaryDirectory cleanup).
            real_libexec.chmod(0o755)
            (real_libexec / "bin").chmod(0o755)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "bookshelf").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)
            self.assertEqual(stat.S_IMODE(launcher.stat().st_mode), 0o444)
            extracted_payload = out / "extracted" / "libexec" / "bin" / "payload.dat"
            self.assertEqual(extracted_payload.read_bytes(), b"readonly payload")
            self.assertNotEqual(
                stat.S_IMODE(extracted_payload.stat().st_mode) & stat.S_IWUSR, 0
            )

    def test_relocate_bookshelf_symlinked_var_bookshelf_rejected(self):
        # CodeRabbit PR #263: a real var/ containing a var/bookshelf symlink
        # to an external directory passes the parent guard; reject the
        # child before `mkdir -p`/`chmod 700` follows the link and changes
        # the external directory's mode (which cleanup cannot restore).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "bookshelf"
            launcher.write_text(
                "#!/bin/bash\n"
                "set -euo pipefail\n"
                'export Readarr__Server__Port="${Readarr__Server__Port:-18153}"\n'
                'cd -- "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin"\n'
                'exec "/opt/brew/Cellar/bookshelf/0.4.21/libexec/bin/Readarr" -nobrowser -data="${BOOKSHELF_DATA_DIR:-/opt/brew/var/bookshelf}" "$@"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "bookshelf").symlink_to("../libexec/bookshelf")
            (prefix / "var").mkdir()
            external = tmp / "external-state"
            external.mkdir()
            external.chmod(0o755)
            (prefix / "var" / "bookshelf").symlink_to(
                external, target_is_directory=True
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bookshelf",
                    "--version",
                    "0.4.21.20260911032746-git3ac41f7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("unsafe var/bookshelf", result.stderr)
            self.assertEqual(stat.S_IMODE(external.stat().st_mode), 0o755)
            self.assertEqual(list(external.iterdir()), [])

    def test_relocate_bookshelf_symlinked_bin_rejected(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = "#!/bin/bash\necho bookshelf\n"
            (real_bin / "bookshelf").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            (prefix / "libexec").mkdir()
            (prefix / "libexec" / "bookshelf").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bookshelf",
                    "--version",
                    "0.4.21.20260911032746-git3ac41f7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--dry-run",
                    "--script-only",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual(
                (real_bin / "bookshelf").read_text(encoding="utf-8"), original
            )

    def test_relocate_airconnect_nondefault_prefix(self):
        # AirConnect's wrappers bake var/config defaults from the keg's
        # non-default build prefix; relocation must rewrite both launcher
        # defaults to the package-relative <root>/var/airconnect paths
        # (config and state), leave the source keg untouched, and keep the
        # bin/ symlinks relative inside the tarball.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir(parents=True)
            (prefix / "share" / "airconnect").mkdir(parents=True)
            originals = {}
            for name in ("airupnp", "aircast"):
                launcher = prefix / "libexec" / name
                text = (
                    "#!/usr/bin/env bash\n"
                    'AIRCONNECT_SELF="$(readlink -f -- "${BASH_SOURCE[0]}")"\n'
                    'AIRCONNECT_ROOT="$(cd "$(dirname -- "${AIRCONNECT_SELF}")/.." && pwd -P)"\n'
                    'AIRCONNECT_VAR_DEFAULT="/opt/brew/var/airconnect"\n'
                    f'AIRCONNECT_CONFIG_DEFAULT="/opt/brew/etc/airconnect/{name}.xml"\n'
                )
                launcher.write_text(text, encoding="utf-8")
                launcher.chmod(0o755)
                originals[name] = text
                (prefix / "bin" / name).symlink_to(Path("../libexec") / name)
                (prefix / "share" / "airconnect" / f"{name}.xml").write_text(
                    f"<{name}><common><enabled>1</enabled></common></{name}>\n",
                    encoding="utf-8",
                )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "airconnect",
                    "--version",
                    "1.12.7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for name in ("airupnp", "aircast"):
                extracted = (out / "extracted" / "libexec" / name).read_text(
                    encoding="utf-8"
                )
                self.assertIn(
                    'AIRCONNECT_VAR_DEFAULT="${AIRCONNECT_ROOT}/var/airconnect"',
                    extracted,
                )
                self.assertIn(
                    "AIRCONNECT_CONFIG_DEFAULT="
                    f'"${{AIRCONNECT_ROOT}}/var/airconnect/{name}.xml"',
                    extracted,
                )
                self.assertNotIn("/opt/brew", extracted)
                self.assertEqual(
                    (prefix / "libexec" / name).read_text(encoding="utf-8"),
                    originals[name],
                )
                self.assertEqual(
                    os.readlink(out / "extracted" / "bin" / name),
                    f"../libexec/{name}",
                )

    def test_relocate_airconnect_symlinked_libexec(self):
        # An absolute symlinked libexec is materialized before editing so
        # only the staged launcher changes and the caller's original
        # launcher stays byte-identical.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'AIRCONNECT_VAR_DEFAULT="/opt/brew/var/airconnect"\n'
                'AIRCONNECT_CONFIG_DEFAULT="/opt/brew/etc/airconnect/airupnp.xml"\n'
            )
            launcher = real_libexec / "airupnp"
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o755)
            (prefix / "bin" / "airupnp").symlink_to(prefix / "libexec" / "airupnp")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "airconnect",
                    "--version",
                    "1.12.7",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "airupnp").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'AIRCONNECT_VAR_DEFAULT="${AIRCONNECT_ROOT}/var/airconnect"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)

    def test_relocate_icecast_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # the launcher's baked libexec/share/var assignments become
        # package-relative, and the packaged sample's keg var/share
        # roots are rewritten to the staged package layout, so no
        # Homebrew prefix reference ships. A symlinked launcher is
        # materialized first: only the staged copy is edited.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            # Bundled dep libraries are copied from the opt kegs under
            # the baked prefix (derived from ICECAST_VAR_DEFAULT),
            # including the whole openssl@4 closure (libssl.so.4 needs
            # libcrypto.so.4; the validator resolves DT_NEEDED only
            # from the package $ORIGIN RUNPATH or host loader dirs).
            real_launcher = tmp / "real-icecast"
            original = ICECAST_LAUNCHER_TEMPLATE.format(prefix="/opt/brew")
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            stage_icecast_keg(prefix, launcher_target=real_launcher)
            (prefix / "share" / "icecast" / "icecast.xml").write_text(
                "<icecast>\n"
                "  <!-- seeded to /opt/brew/var/icecast/icecast.xml -->\n"
                "  <basedir>/opt/brew/opt/icecast/share/icecast</basedir>\n"
                "  <logdir>/opt/brew/var/log/icecast</logdir>\n"
                "  <webroot>/opt/brew/opt/icecast/share/icecast/web</webroot>\n"
                "</icecast>\n",
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run_icecast_build(prefix, out)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "icecast").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'ICECAST_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/icecast.real"',
                extracted,
            )
            self.assertIn(
                'ICECAST_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/icecast/icecast.xml"',
                extracted,
            )
            self.assertIn(
                'ICECAST_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/icecast"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            # The packaged sample's keg roots become the launcher's
            # package-root token (substituted at seed time on the
            # consuming host); the stage's absolute temp path must
            # never be baked into the tarball.
            extracted_sample = (
                out / "extracted" / "share" / "icecast" / "icecast.xml"
            ).read_text(encoding="utf-8")
            self.assertNotIn("/opt/brew", extracted_sample)
            self.assertNotIn(str(tmp), extracted_sample)
            self.assertIn("__ICECAST_PKG_ROOT__/share/icecast", extracted_sample)
            self.assertIn(
                "<logdir>__ICECAST_PKG_ROOT__/var/log/icecast</logdir>",
                extracted_sample,
            )
            # No post_install runs standalone: var/icecast (seed home)
            # and var/log/icecast (server <logdir>) ship pre-created.
            self.assertTrue((out / "extracted" / "var" / "icecast").is_dir())
            self.assertTrue((out / "extracted" / "var" / "log" / "icecast").is_dir())
            # Every bundled library (incl. speex/crypt and the openssl@4 pair) ships.
            for lib in ICECAST_LIBRARY_SONAMES:
                self.assertTrue((out / "extracted" / "lib" / lib).is_file(), lib)
            # The caller's original launcher must be untouched.
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_icecast_cellar_fallback(self):
        # When the prefix baked into the launcher is unavailable at
        # build time, the bundling loop must still find the dep kegs
        # via the Cellar-shaped input dir (<prefix>/Cellar/icecast/
        # <ver>): three dirname levels up (<ver>, <pkg>, Cellar) to
        # <prefix>/opt/... (regression: two levels searched
        # <prefix>/Cellar/opt/... and aborted despite the deps
        # being present).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            keg = tmp / "Cellar" / "icecast" / "2.5.0"
            # The launcher's baked prefix (/nonexistent) does not
            # exist at build time; deps live under the Cellar
            # prefix's opt/ tree instead.
            stage_icecast_keg(keg, baked_prefix="/nonexistent", deps_root=tmp)
            (keg / "share" / "icecast" / "icecast.xml").write_text(
                "<icecast>\n"
                "  <basedir>/nonexistent/opt/icecast/share/icecast</basedir>\n"
                "  <logdir>/nonexistent/var/log/icecast</logdir>\n"
                "</icecast>\n",
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run_icecast_build(keg, out)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for lib in ICECAST_LIBRARY_SONAMES:
                self.assertTrue((out / "extracted" / "lib" / lib).is_file(), lib)

    def test_relocate_icecast_symlink_containment(self):
        # Relocation writes must never follow a staged symlink out of
        # the package: share/icecast/icecast.xml (sed), var/icecast +
        # var/log/icecast (mkdir), and lib/<soname> (cp) are all
        # materialized as real entries inside the staged tree first.
        # External targets must remain byte-identical.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            stage_icecast_keg(prefix, create_sample_dir=False)
            (prefix / "share").mkdir()
            # External escape targets (outside the staged package).
            external = tmp / "external"
            external.mkdir()
            ext_sample = external / "icecast.xml"
            ext_sample.write_text("EXTERNAL-SAMPLE\n", encoding="utf-8")
            ext_var = external / "var"
            ext_var.mkdir()
            ext_lib = external / "lib"
            ext_lib.mkdir()
            ext_libfile = ext_lib / "libigloo.so.0"
            ext_libfile.write_bytes(b"EXTERNAL-LIB")
            # Read-only modes on the link targets: the staged copies
            # inherit them via `cp -a` and must still be owner-writable
            # afterwards, or the later relocation writes fail (a
            # regular mode-0444 library would break the bundling copy;
            # a mode-0555 directory would break later edits and state
            # directory creation).
            ext_sample.chmod(0o444)
            ext_var.chmod(0o555)
            ext_lib.chmod(0o555)
            ext_libfile.chmod(0o444)
            # Symlinks at every write destination: the sample file
            # itself, the var/ and lib/ parents, and an existing
            # lib/<soname> inside the real lib/ dir.
            (prefix / "share" / "icecast").mkdir()
            (prefix / "share" / "icecast" / "icecast.xml").symlink_to(ext_sample)
            (prefix / "var").symlink_to(ext_var, target_is_directory=True)
            (prefix / "lib").mkdir()
            (prefix / "lib" / "libigloo.so.0").symlink_to(ext_libfile)
            out = tmp / "out"
            result = run_icecast_build(prefix, out)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            # External files are unchanged...
            self.assertEqual(
                ext_sample.read_text(encoding="utf-8"), "EXTERNAL-SAMPLE\n"
            )
            self.assertEqual(ext_libfile.read_bytes(), b"EXTERNAL-LIB")
            self.assertFalse((ext_var / "icecast").exists())
            # ...and the package carries real files/dirs of its own.
            self.assertTrue(
                (out / "extracted" / "share" / "icecast" / "icecast.xml").is_file()
            )
            self.assertFalse(
                (out / "extracted" / "share" / "icecast" / "icecast.xml").is_symlink()
            )
            self.assertTrue((out / "extracted" / "var" / "icecast").is_dir())
            self.assertTrue((out / "extracted" / "var" / "log" / "icecast").is_dir())
            bundled = out / "extracted" / "lib" / "libigloo.so.0"
            self.assertTrue(bundled.is_file())
            self.assertFalse(bundled.is_symlink())
            self.assertEqual(bundled.read_bytes(), b"stub")
            # Read-only link targets were materialized owner-writable:
            # the staged copies accept writes (later relocation steps
            # edit the sample and overwrite lib/<soname> in place).
            staged_sample = out / "extracted" / "share" / "icecast" / "icecast.xml"
            staged_lib_dir = out / "extracted" / "lib"
            self.assertTrue(os.access(staged_sample, os.W_OK))
            self.assertTrue(os.access(staged_lib_dir, os.W_OK))
            self.assertTrue(os.access(bundled, os.W_OK))
            # The read-only sources are untouched.
            self.assertEqual(stat.S_IMODE(ext_sample.stat().st_mode), 0o444)
            self.assertEqual(stat.S_IMODE(ext_var.stat().st_mode), 0o555)
            self.assertEqual(stat.S_IMODE(ext_libfile.stat().st_mode), 0o444)

    def test_relocate_icecast_sample_alias_chain(self):
        # The sample must be resolved BEFORE either parent directory
        # is materialized: share/icecast -> assets/config with its
        # icecast.xml -> ../icecast.xml selects the chained target
        # (share/assets/icecast.xml), not share/icecast.xml. The
        # relative targets resolve from the directory containing each
        # link, not from share/.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            stage_icecast_keg(prefix, create_sample_dir=False)
            (prefix / "share" / "assets" / "config").mkdir(parents=True)
            (prefix / "share" / "assets" / "icecast.xml").write_text(
                "CHAINED-SAMPLE\n", encoding="utf-8"
            )
            (prefix / "share" / "assets" / "config" / "icecast.xml").symlink_to(
                "../icecast.xml"
            )
            (prefix / "share" / "icecast").symlink_to(
                "assets/config", target_is_directory=True
            )
            out = tmp / "out"
            result = run_icecast_build(prefix, out)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            staged = out / "extracted" / "share" / "icecast" / "icecast.xml"
            self.assertTrue(staged.is_file())
            self.assertFalse(staged.is_symlink())
            self.assertEqual(staged.read_text(encoding="utf-8"), "CHAINED-SAMPLE\n")

    def test_relocate_icecast_cyclic_sample_link_fails(self):
        # A cyclic sample chain (icecast.xml -> a.xml -> icecast.xml)
        # must fail promptly with a clear error instead of looping
        # forever; a valid relative link still resolves (control).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            stage_icecast_keg(prefix)
            (prefix / "share" / "icecast" / "icecast.xml").symlink_to("a.xml")
            (prefix / "share" / "icecast" / "a.xml").symlink_to("icecast.xml")
            out = tmp / "out"
            result = run_icecast_build(prefix, out, timeout=120)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("cyclic sample", result.stdout + result.stderr)

    def test_relocate_gerbera_nondefault_prefix(self):
        # A /opt/brew-built Gerbera keg relocates: the launcher's baked
        # libexec/opt_pkgshare/var assignments become package-relative,
        # the sample's opt share and var roots become seed-time tokens,
        # var/gerbera ships pre-created, and the bundled shared-library
        # closure is copied from the dep kegs under the baked prefix.
        if not ZSTD:
            self.skipTest("needs zstd")
        gerbera_libs = (
            ("libupnp", "libupnp.so.22"),
            ("libupnp", "libixml.so.22"),
            ("spdlog", "libspdlog.so.1.17"),
            ("fmt", "libfmt.so.12"),
            ("jsoncpp", "libjsoncpp.so.27"),
            ("pugixml", "libpugixml.so.1"),
            ("duktape", "libduktape.so.207"),
            ("taglib", "libtag.so.2"),
            ("libmagic", "libmagic.so.1"),
            ("libexif", "libexif.so.12"),
            ("libebml", "libebml.so.5"),
            ("libmatroska", "libmatroska.so.7"),
            ("icu4c@79", "libicui18n.so.79"),
            ("icu4c@79", "libicuio.so.79"),
            ("icu4c@79", "libicuuc.so.79"),
            ("icu4c@79", "libicudata.so.79"),
        )
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            (prefix / "share" / "gerbera").mkdir(parents=True)
            launcher = prefix / "libexec" / "gerbera"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'GERBERA_VERSION="3.3.0"\n'
                'GERBERA_REAL_BIN="/opt/brew/opt/gerbera/libexec/gerbera.real"\n'
                'GERBERA_SAMPLE="/opt/brew/opt/gerbera/share/gerbera/config.xml"\n'
                'GERBERA_VAR_DEFAULT="/opt/brew/var/gerbera"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "gerbera").symlink_to(launcher)
            real = prefix / "libexec" / "gerbera.real"
            real.write_text("#!/bin/sh\necho gerbera\n", encoding="utf-8")
            real.chmod(0o755)
            (prefix / "share" / "gerbera" / "config.xml").write_text(
                "<config>\n"
                '<home override="no">/opt/brew/var/gerbera</home>\n'
                "<webroot>/opt/brew/opt/gerbera/share/gerbera/web</webroot>\n"
                "<common>/opt/brew/opt/gerbera/share/gerbera/js</common>\n"
                "</config>\n",
                encoding="utf-8",
            )
            for dep, lib in gerbera_libs:
                d = prefix / "opt" / dep / "lib"
                d.mkdir(parents=True, exist_ok=True)
                (d / lib).write_bytes(b"stub")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "gerbera",
                    "--version",
                    "3.3.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "gerbera").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'GERBERA_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/gerbera.real"',
                extracted,
            )
            self.assertIn(
                'GERBERA_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/gerbera/config.xml"',
                extracted,
            )
            self.assertIn(
                'GERBERA_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/gerbera"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            sample = (out / "extracted" / "share" / "gerbera" / "config.xml").read_text(
                encoding="utf-8"
            )
            self.assertIn('<home override="no">__GERBERA_VAR_DIR__</home>', sample)
            self.assertIn(
                "<webroot>__GERBERA_PKG_ROOT__/share/gerbera/web</webroot>", sample
            )
            self.assertNotIn("/opt/brew", sample)
            self.assertTrue((out / "extracted" / "var" / "gerbera").is_dir())
            for _, lib in gerbera_libs:
                self.assertTrue((out / "extracted" / "lib" / lib).is_file(), lib)

    def test_relocate_kyojin_nondefault_prefix(self):
        # ETCwV: relocate_kyojin must not gate on the literal default
        # prefix either; a /opt/brew-built keg still relocates.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "kyojin-serve"
            tool.write_text("#!/bin/sh\necho k\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "kyojin-version").write_text(
                'KYOJIN_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'KYOJIN_SOURCE_DIR="/opt/brew/opt/kyojin/libexec/kyojin-src"\n'
                'KYOJIN_VAR_ROOT="${KYOJIN_VAR:-/opt/brew/var/kyojin}"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "kyojin",
                    "--version",
                    "1.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "kyojin-version").read_text(
                encoding="utf-8"
            )
            self.assertIn('KYOJIN_PYTHON="$(command -v python3.12)"', extracted)
            self.assertIn("KYOJIN_PACKAGE_ROOT=", extracted)
            self.assertNotIn("/opt/brew", extracted)
            # CodeRabbit #161: the KYOJIN_VAR override must survive relocation
            # (default stays package-local), and the relocated interpreter must
            # pass kyojin-bootstrap's [[ -x ]] gate as an absolute path.
            self.assertIn(
                'KYOJIN_VAR_ROOT="${KYOJIN_VAR:-$KYOJIN_PACKAGE_ROOT/var/kyojin}"',
                extracted,
            )
            # CodeRabbit #161: sourcing the relocated file resolves
            # python3.12 via command -v, so provide a synthetic
            # executable instead of requiring a host python3.12
            # (dev hosts may run 3.11/3.13+ only).
            fake_bin = tmp / "fake-bin"
            fake_bin.mkdir()
            fake_python = fake_bin / "python3.12"
            fake_python.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            fake_python.chmod(0o755)
            relaunched = run(
                [
                    "bash",
                    "-c",
                    'source "$1"; '
                    '[[ -x "$KYOJIN_PYTHON" ]] '
                    '|| { echo "KYOJIN_PYTHON fails bootstrap check: $KYOJIN_PYTHON" >&2; exit 1; }; '
                    '[[ "$KYOJIN_VAR_ROOT" == /srv/kyojin ]] || { echo "KYOJIN_VAR override lost: $KYOJIN_VAR_ROOT" >&2; exit 1; }',
                    "bash",
                    str(out / "extracted" / "libexec" / "kyojin-version"),
                ],
                env={
                    **os.environ,
                    "KYOJIN_VAR": "/srv/kyojin",
                    "PATH": f"{fake_bin}{os.pathsep}{os.environ.get('PATH', '')}",
                },
            )
            self.assertEqual(
                relaunched.returncode, 0, relaunched.stdout + relaunched.stderr
            )

    def test_relocate_chandra_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a non-default Homebrew prefix still
        # relocates all three chandra launchers (python3.12 from PATH,
        # package-relative var/chandra-ocr default, CHANDRA_VAR still
        # overrides), and no baked prefix remains in any launcher.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            template = (
                "#!/usr/bin/env bash\n"
                'CHANDRA_VERSION="0.3.0"\n'
                'CHANDRA_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'CHANDRA_VAR_DEFAULT="/opt/brew/var/chandra-ocr"\n'
                'PLACEHOLDER="__MARKER__"\n'
            )
            for name in ("chandra", "chandra_app", "chandra_vllm"):
                target = prefix / "libexec" / name
                target.write_text(
                    template.replace("__MARKER__", name), encoding="utf-8"
                )
                target.chmod(0o755)
                (prefix / "bin" / name).symlink_to(target)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "chandra-ocr",
                    "--version",
                    "0.3.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for name in ("chandra", "chandra_app", "chandra_vllm"):
                extracted = (out / "extracted" / "libexec" / name).read_text(
                    encoding="utf-8"
                )
                self.assertIn('CHANDRA_PYTHON="python3.12"', extracted)
                self.assertIn(
                    'CHANDRA_VAR_DEFAULT="${CHANDRA_VAR:-$(dirname -- '
                    '"$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/chandra-ocr}"',
                    extracted,
                )
                self.assertNotIn("/opt/brew", extracted)

    def test_traversal_binary_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = tmp / "libosmos-0.21.1-linux-x86_64.tar.zst"
            tarball.write_bytes(b"dummy\n")
            result = run(
                [
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--binaries",
                    "../etc/hosts",
                    "--out-dir",
                    str(tmp / "out"),
                ]
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("unsafe --binaries entry", result.stderr)

    def test_absolute_binary_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            tarball = tmp / "libosmos-0.21.1-linux-x86_64.tar.zst"
            tarball.write_bytes(b"dummy\n")
            result = run(
                [
                    sys.executable,
                    str(GENERATE),
                    "--package",
                    "libosmos",
                    "--version",
                    "0.21.1",
                    "--arch",
                    "linux-x86_64",
                    "--tarball",
                    str(tarball),
                    "--binaries",
                    "/etc/hosts",
                    "--out-dir",
                    str(tmp / "out"),
                ]
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("unsafe --binaries entry", result.stderr)


class TestValidatorSelection(unittest.TestCase):
    """Thread 12/13/14 validator regressions (fresh extract, symlink ELF, --version/--arch)."""

    def test_host_library_dirs_include_loader_lib64(self):
        # The validator allowlists /lib64/ld-linux-x86-64.so.2 as a
        # system PT_INTERP, so DT_NEEDED resolution must search /lib64
        # (and /usr/lib64) too: v8go-linked binaries (fider) carry an
        # explicit DT_NEEDED on the loader, which lives there on
        # Fedora-family hosts instead of the multiarch directories.
        import importlib.util

        spec = importlib.util.spec_from_file_location("validate_standalone", VALIDATE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        dirs = module.host_library_dirs()
        self.assertIn(Path("/lib64"), dirs)
        self.assertIn(Path("/usr/lib64"), dirs)
        loader = Path("/lib64/ld-linux-x86-64.so.2")
        if loader.is_file():
            with tempfile.TemporaryDirectory() as td:
                extract = Path(td)
                binary = extract / "demo"
                binary.write_bytes(b"")
                self.assertTrue(
                    module.needed_resolves(
                        "ld-linux-x86-64.so.2", binary, extract, dirs
                    )
                )

    def _release_with_two_versions(self, tmp: Path) -> Path:
        prefix = compile_fixture(tmp, rpath="$ORIGIN/../lib")
        release = tmp / "release"
        release.mkdir()
        tarball_v1 = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
        out1 = tmp / "out1"
        generate(tarball_v1, out1, version="1.0.0")
        tarball_v2 = pack(prefix, release / "heretek-demo-2.0.0-linux-x86_64.tar.zst")
        # Merge v1 into v2 so the final manifest carries both versions
        # (generate() overwrites manifest.json on every run otherwise).
        merged = tmp / "merged"
        result = run(
            [
                sys.executable,
                str(GENERATE),
                "--package",
                "heretek-demo",
                "--version",
                "2.0.0",
                "--arch",
                "linux-x86_64",
                "--tarball",
                str(tarball_v2),
                "--binaries",
                "bin/heretek-demo",
                "--merge-manifest",
                str(out1 / "manifest.json"),
                "--out-dir",
                str(merged),
            ]
        )
        assert result.returncode == 0, result.stderr
        shutil.copy(tarball_v1, merged / tarball_v1.name)
        shutil.copy(tarball_v2, merged / tarball_v2.name)
        return merged

    def test_version_and_arch_selection(self):
        with tempfile.TemporaryDirectory() as td:
            release = self._release_with_two_versions(Path(td))
            ok = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--version",
                    "1.0.0",
                ]
            )
            self.assertEqual(ok.returncode, 0, ok.stderr)
            missing = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--version",
                    "9.9.9",
                ]
            )
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("selected version", missing.stderr)

    def test_fresh_extract_rejects_stale_binary(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            release = self._release_with_two_versions(tmp)
            extract_dir = tmp / "extracted"
            first = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--extract-dir",
                    str(extract_dir),
                ]
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertTrue((extract_dir / "bin" / "heretek-demo").is_file())
            # Second archive omits the declared binary: a fresh extraction
            # must fail instead of passing on the stale file (Thread 12).
            empty = tmp / "empty"
            (empty / "bin").mkdir(parents=True)
            (empty / "lib").mkdir()
            packed = run(
                [TAR, "-C", str(empty), "-cf", str(tmp / "empty.tar"), "bin", "lib"]
            )
            self.assertEqual(packed.returncode, 0, packed.stderr)
            other = tmp / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
            comp = run(
                [ZSTD, "-q", "-T0", "-19", "-o", str(other), str(tmp / "empty.tar")]
            )
            self.assertEqual(comp.returncode, 0, comp.stderr)
            data = release / "heretek-demo-1.0.0-linux-x86_64.tar.zst"
            shutil.copy(other, data)
            manifest = json.loads(
                (release / "manifest.json").read_text(encoding="utf-8")
            )
            digest = hashlib.sha256(data.read_bytes()).hexdigest()
            manifest["releases"]["1.0.0"]["linux-x86_64"]["sha256"] = digest
            manifest["releases"]["1.0.0"]["linux-x86_64"]["size_bytes"] = (
                data.stat().st_size
            )
            (release / "manifest.json").write_text(
                json.dumps(manifest), encoding="utf-8"
            )
            (release / "SHA256SUMS").write_text(
                f"{digest}  heretek-demo-1.0.0-linux-x86_64.tar.zst\n", encoding="utf-8"
            )
            second = run(
                [
                    sys.executable,
                    str(VALIDATE),
                    "--dir",
                    str(release),
                    "--version",
                    "1.0.0",
                    "--extract-dir",
                    str(extract_dir),
                ]
            )
            self.assertNotEqual(second.returncode, 0)
            self.assertIn("missing from extracted", second.stderr)

    def test_symlink_to_bad_rpath_elf_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = compile_fixture(tmp, rpath=FAKE_RPATH)
            # In-package relative link to the bad-RPATH ELF (Thread 13):
            # the validator resolves it and must reject the ELF target.
            (prefix / "bin" / "linked-demo").symlink_to("heretek-demo")
            release = tmp / "release"
            release.mkdir()
            tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
            generate(tarball, release, binaries="bin/heretek-demo,bin/linked-demo")
            result = run([sys.executable, str(VALIDATE), "--dir", str(release)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Homebrew prefix", result.stderr)
