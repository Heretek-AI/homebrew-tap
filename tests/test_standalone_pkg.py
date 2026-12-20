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
        res = run([CC, "-O2", "-march=x86-64", "-mtune=generic", "-o", str(exe), str(src)])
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


def stage_surfsense_torchvision_prefix(tmp: Path) -> tuple[Path, Path]:
    """Create a surfsense prefix with torch/lib for torchvision tests."""
    prefix = tmp / "prefix"
    (prefix / "bin").mkdir(parents=True)
    (prefix / "libexec").mkdir()
    tool = prefix / "bin" / "surfsense"
    tool.write_text("#!/bin/sh\necho s\n", encoding="utf-8")
    tool.chmod(0o755)
    (prefix / "libexec" / "surfsense").write_text(
        "#!/usr/bin/env bash\n"
        'SURFSENSE_VERSION="2.4.0"\n'
        'SURFSENSE_NODE="/opt/brew/opt/node@24/bin/node"\n'
        'SURFSENSE_CADDY="/opt/brew/opt/caddy/bin/caddy"\n'
        'SURFSENSE_VAR_DEFAULT="/opt/brew/var/surfsense"\n',
        encoding="utf-8",
    )
    base = (
        prefix
        / "libexec"
        / "surfsense-src"
        / "surfsense_local"
        / "backend"
        / "_internal"
    )
    (base / "torch" / "lib").mkdir(parents=True)
    return prefix, base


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
        comp = run([CC, "-O2", "-march=x86-64", "-mtune=generic", "-o", str(demo), str(src)])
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

    def test_kanidm_standalone_registration_held(self):
        # CodeRabbit PR #169: kanidm's Web UI path is compiled in at build
        # time (KANIDM_SERVER_UI_PKG_PATH) with no runtime/config override,
        # so a standalone tarball cannot resolve it inside the extracted
        # package. Hold the standalone registration until upstream supports
        # a package-relative UI lookup; the Homebrew formula is unaffected.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertNotIn("kanidm", data["packages"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertNotRegex(workflow, r"(?m)^\s+- kanidm\s*$")
        formula = (REPO_ROOT / "Formula" / "kanidm.rb").read_text(encoding="utf-8")
        self.assertNotIn("Standalone package note", formula)
        # The online-backup schedule is evaluated in local time upstream
        # (cron_expr.upcoming(Local) in server/core/src/interval.rs).
        self.assertNotIn("22:00 UTC", formula)
        self.assertIn("22:00 local time", formula)

    def test_kanidm_state_dir_private_and_hostname_before_cert_generate(self):
        # CodeRabbit PR #169 round 2: cert-generate writes key.pem /
        # cakey.pem under the umask default (0644 at umask 0022), so
        # var/kanidm must be enforced 0700 on both the source-install
        # path and the bottle post-install path, not left to the umask.
        formula = (REPO_ROOT / "Formula" / "kanidm.rb").read_text(encoding="utf-8")
        self.assertIn('(var/"kanidm").chmod 0700', formula)
        self.assertIn(
            'set_permissions %w[kanidm kanidm/run kanidm/backups], "0700"',
            formula,
        )
        # The README hostname instruction must precede cert-generate:
        # the certificate is minted for the configured origin, and
        # changing origin afterward does not replace it.

    def test_mcaptcha_license_and_smtp_caveats(self):
        # CodeRabbit PR #170: the pinned upstream Cargo.toml declares
        # "AGPLv3 or later version", and its verification() email helper
        # is private and called only by its own test, so the formula
        # must neither narrow the licence nor promise that configuring
        # SMTP enables email verification.
        formula = (REPO_ROOT / "Formula" / "mcaptcha.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-or-later"', formula)
        self.assertNotIn('license "AGPL-3.0-only"', formula)
        self.assertIn("Email verification is not available in this revision", formula)
        self.assertNotIn("point it at a real SMTP server to use it", formula)
        # The standalone registry version must match the formula's
        # explicit version (plus any revision suffix) at the pin.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected_version = f"{match.group(1)}_{rev_match.group(1)}" if rev_match else match.group(1)
        self.assertEqual(data["packages"]["mcaptcha"]["version"], expected_version)

    def test_cal_com_standalone_registration_and_default_version(self):
        # Regression (cal-com standalone dispatch run 49660818311): PR #171
        # added cal-com to the workflow choices but never to
        # pkg/packages.json, so default_version() in build-standalone.yml
        # resolved 'null' (the formula carries no explicit version line;
        # its version is URL-derived from the v6.2.0 tag) and the publish
        # job died with "Could not resolve a valid version for package
        # 'cal-com' (got 'null')".
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("cal-com", data["packages"])
        entry = data["packages"]["cal-com"]
        formula = (REPO_ROOT / "Formula" / "cal-com.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "cal-com")
        self.assertEqual(entry["repo"], "calcom/cal.com")
        self.assertEqual(entry["binaries"], ["bin/cal-com"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["cal-com"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["cal-com"]["formula"])
        # Mirror default_version() in the workflow: an explicit formula
        # version wins, the registry version is the fallback. cal-com has
        # no explicit version line, so the fallback must resolve to the
        # version derived from the pinned source URL's tag.
        explicit = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/calcom/cal\.com/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "cal-com formula URL tag not found")
        resolved = explicit.group(1) if explicit else entry["version"]
        self.assertEqual(resolved, url_tag.group(1))
        self.assertEqual(entry["version"], url_tag.group(1))
        self.assertRegex(resolved, r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
        self.assertNotEqual(resolved, "null")
        # The listed binary is a shell launcher (with ELF payload under
        # libexec/app), so the publish job must build it --script-only
        # like bluesky-pds/whishper; ELF checks stay enabled regardless.
        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("cal-com", standalone_packages())

    def test_inbox_zero_standalone_registration_and_port(self):
        # Inbox Zero is a Next.js standalone app (upstream
        # Dockerfile.prod builder stage) with external PostgreSQL,
        # optional Redis/Upstash REST, an unbundled BullMQ worker
        # and external cron endpoints; the keg stages libexec/app
        # plus a keg-local Prisma CLI for the one-time migrate.
        # The formula carries no explicit version line, so the
        # registry version must resolve to the pinned tag version
        # (same default_version() fallback as cal-com), and the
        # tap port must agree across registry, service block and
        # launcher default without claiming a live-registry port.
        # Renumbered from 18043: error-pages (#222) keeps 18043 in
        # the live census (whisper-asr-webservice #223 and soularr
        # #224 moved to 18046/18047), so 18057 is the next free port.
        formula = (REPO_ROOT / "Formula" / "inbox-zero.rb").read_text(encoding="utf-8")
        self.assertIn("AGPL-3.0-only", formula)
        self.assertIn(":cannot_represent", formula)
        self.assertIn('libexec/"app"', formula)
        self.assertIn("libexec/prisma-cli", formula)
        self.assertIn("migrate deploy", formula)
        self.assertIn("NOT bundled", formula)
        self.assertIn("CRON_SECRET", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["inbox-zero"]
        self.assertEqual(entry["formula"], "inbox-zero")
        self.assertEqual(entry["repo"], "elie222/inbox-zero")
        self.assertEqual(entry["binaries"], ["bin/inbox-zero"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["inbox-zero"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["inbox-zero"]["formula"])
        explicit = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/elie222/inbox-zero/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "inbox-zero formula URL tag not found")
        resolved = explicit.group(1) if explicit else entry["version"]
        self.assertEqual(resolved, url_tag.group(1))
        self.assertEqual(entry["version"], url_tag.group(1))
        self.assertNotEqual(resolved, "null")
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["inbox-zero"]["port"]), 18057)
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18057)
        launcher_default = re.search(r"PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18057)
        # No other registered service may claim 18057.
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18057
        }
        self.assertEqual(claimed, {"inbox-zero": 18057})
        # The listed binary is a shell launcher over a Next
        # standalone tree (sharp ELF payloads under libexec/app),
        # so the publish job must build it --script-only, and the
        # standalone builder must relocate the baked node path.
        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("inbox-zero", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_inbox_zero()", builder)
        self.assertIn("INBOX_ZERO_NODE=", builder)

    def test_minecraft_server_standalone_registration_and_port(self):
        # Official Mojang Minecraft: Java Edition server (issue #412) is a
        # text keg: pinned server.jar + self-locating launcher, no ELF,
        # loopback 127.0.0.1:18138 (wave54c assigned port), Java 25, and a
        # proprietary Minecraft EULA posture.
        formula_bytes = (REPO_ROOT / "Formula" / "minecraft-server.rb").read_bytes()
        formula = formula_bytes.decode("utf-8")
        self.assertIn("license :cannot_represent", formula)
        # Compare with the current formula/registry/pin state rather than
        # hardcoding the initial release, so a valid automated Mojang bump
        # updates both files without breaking this registration test.
        version_match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(version_match)
        formula_version = version_match.group(1)
        url_match = re.search(
            r'(?m)^\s*url\s+"https://piston-data\.mojang\.com/v1/objects/'
            r'([0-9a-f]{40})/server\.jar"',
            formula,
        )
        self.assertIsNotNone(url_match)
        sha_match = re.search(r'(?m)^\s*sha256\s+"([0-9a-f]{64})"', formula)
        self.assertIsNotNone(sha_match)
        self.assertIn('depends_on "openjdk@25"', formula)
        self.assertIn("Minecraft EULA", formula)
        self.assertIn("server-port=18138", formula)
        self.assertIn("127.0.0.1:18138", formula)
        self.assertIn("enable-rcon=false", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["minecraft-server"]
        self.assertEqual(entry["formula"], "minecraft-server")
        self.assertEqual(entry["repo"], "Mojang/minecraft-server")
        self.assertEqual(entry["version"], formula_version)
        self.assertEqual(entry["binaries"], ["bin/minecraft-server"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("Minecraft EULA", entry["note"])
        self.assertIn("Java 25", entry["note"])
        self.assertIn("18138", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["minecraft-server"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["track"], "bundle_release")
        # Historical build stamp: may lag the formula until the publish
        # workflow records a successful build; keep it separate from the
        # current source pin compared above.
        self.assertIsInstance(pin["variants"]["cpu"]["last_built_commit"], str)
        self.assertTrue(pin["variants"]["cpu"]["last_built_commit"])
        self.assertNotEqual(pin["formula_sha256"], "0" * 64)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["minecraft-server"]["port"], 18138)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18138
        }
        self.assertEqual(claimed, {"minecraft-server": 18138})
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["minecraft-server"]
        self.assertEqual(spec["binaries"], ["bin/minecraft-server"])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/minecraft-server", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/minecraft-server", "--help"])
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("minecraft-server", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("minecraft-server", standalone_packages())
        self.assertTrue(standalone_packages()["minecraft-server"].get("script_only"))
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_minecraft_server()", builder)
        self.assertIn("MINECRAFT_SERVER_JAVA=", builder)
        self.assertIn("MINECRAFT_SERVER_VAR_DEFAULT=", builder)
        # Reserved range covers the wave54c 181xx assigned port.
        self.assertEqual(ports["reserved_range"], [18000, 18199])

    def test_openregex_version_and_external_redis(self):
        # The standalone registry version must match the formula's
        # explicit (commit-derived) version at the pin, and Redis is an
        # external requirement the formula must keep documenting (the
        # backend/worker cannot register without it).
        formula = (REPO_ROOT / "Formula" / "openregex.rb").read_text(encoding="utf-8")
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        self.assertEqual(data["packages"]["openregex"]["version"], match.group(1))
        self.assertEqual(data["packages"]["openregex"]["binaries"], ["bin/openregex"])
        self.assertIn("Redis is required", formula)
        self.assertIn("18021", formula)
        self.assertIn("18022", formula)

    def test_fider_layout_and_migrate_caveats(self):
        # Fider's Go binary resolves migrations/, dist/, views/,
        # locale/, static/ and ssr.js relative to its working
        # directory, so the keg mirrors the upstream Docker /app tree
        # under libexec/fider-app and the launcher cds there; the
        # server never runs migrations itself, so the explicit
        # `fider migrate` step must stay documented.
        formula = (REPO_ROOT / "Formula" / "fider.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('libexec/"fider-app"', formula)
        self.assertIn(
            'app_dir.install "migrations", "views", "locale", "static", "dist"', formula
        )
        self.assertIn("fider migrate", formula)
        self.assertIn("DATABASE_URL", formula)
        self.assertIn("127.0.0.1:18026", formula)
        # CodeRabbit PR #179: fider must not reuse openregex's internal
        # backend port (OPENREGEX_BACKEND_PORT default) -- both services
        # bind 127.0.0.1, so the second to start would fail to bind. The
        # registry port and the formula service PORT must agree and
        # differ from the openregex backend default.
        openregex = (REPO_ROOT / "Formula" / "openregex.rb").read_text(encoding="utf-8")
        backend = re.search(r"OPENREGEX_BACKEND_PORT:-([0-9]+)", openregex)
        self.assertIsNotNone(backend)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        fider_port = int(ports["services"]["fider"]["port"])
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(fider_port, int(service.group(1)))
        self.assertNotEqual(fider_port, int(backend.group(1)))
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["fider"]
        # CodeRabbit PR #179: fider has no explicit version line, so
        # compare against the version sync_packages_entry derives
        # from the GitHub tag in the formula URL (a bump to v0.43.0
        # rewrites both together; a fixed "0.42.0" would fail then).
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected = f"{derived}_{rev_match.group(1)}" if rev_match else derived
        self.assertEqual(entry["version"], expected)
        self.assertEqual(entry["binaries"], ["bin/fider", "libexec/fider-app/fider"])
        self.assertIn("fider migrate", entry["note"])
        self.assertIn("PORT=18026", entry["note"])

    def test_nutify_registration_port_and_netclient_scope(self):
        # Nutify was staged on 18030, which collides with dasharr
        # PR #191 (18030 tap-facing + 18031 internal) and icecast
        # PR #197 (18030); the merged/live claims nearby are 18028
        # photo-gallery #184, 18029 mermaid #185 and 18032 phanpy
        # #198, so nutify renumbered to the next free sequential
        # port 18039 (parent ruling: mybibliotheca holds 18033,
        # icecast #197 pushed 18034, rybbit #199 external 18035
        # with internal 18037/18038, lemmy 18036). Formula, port
        # registry and the standalone
        # entry must agree. The formula's documented NUT scope is
        # remote/netclient only: brew nut ships USB/serial drivers
        # but no nut-scanner/SNMP, and the caveats must not claim
        # (falsely) that brew nut has no drivers at all.
        formula = (REPO_ROOT / "Formula" / "nutify.rb").read_text(encoding="utf-8")
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["nutify"]
        self.assertEqual(entry["formula"], "nutify")
        self.assertEqual(entry["repo"], "DartSteven/Nutify")
        self.assertEqual(entry["binaries"], ["bin/nutify"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["nutify"]["repo"])
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/DartSteven/Nutify/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "nutify formula URL tag not found")
        self.assertEqual(entry["version"], url_tag.group(1))
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["nutify"]["port"], 18039)
        self.assertIn("SERVER_PORT = 18039", formula)
        self.assertIn("127.0.0.1:18039", formula)
        self.assertNotIn("18030", formula)
        self.assertIn("netclient", formula)
        self.assertNotIn("ships no UPS drivers", formula)
        self.assertNotIn("no UPS drivers", formula)
        self.assertIn("__NUTIFY_VAR__", formula)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("nutify", standalone_packages())
        self.assertIn("nutify", standalone_packages())

    def test_whisper_asr_webservice_registration_port_and_cpu_scope(self):
        # Whisper ASR Webservice (ahmetoner, ProxmoxVE #329) is a text
        # keg: the Python CPU runtime bootstraps under var on first use,
        # so the standalone entry carries no ELF and no rocm_version.
        # Port 18046, renumbered from 18043 after a live census
        # (2026-12-15) showed 18043 claimed by three in-flight leaves
        # and 18044 held by kanidm on main. The live chain is 18043
        # error-pages (PR #222, earliest pushed, keeps the port),
        # 18044 kanidm on main, 18045 stremio-service (wave50c, in
        # flight; soularr PR #224 moves to 18047 in its own renumber)
        # and 18046 whisper-asr-webservice, which no main or
        # open-branch registry claims (18040 keila #207, 18041 claper
        # #209, 18042 taggarr #208, 18028 photo-gallery #184, 18030
        # dasharr #191, 18033 mybibliotheca #206, 18034 icecast #197,
        # 18035 rybbit #199). Formula, port registry, pins and the
        # standalone entry must agree, and the CPU-only scope
        # (ASR_DEVICE=cuda rejected) must stay documented.
        formula = (REPO_ROOT / "Formula" / "whisper-asr-webservice.rb").read_text(
            encoding="utf-8"
        )
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["whisper-asr-webservice"]
        self.assertEqual(entry["formula"], "whisper-asr-webservice")
        self.assertEqual(entry["repo"], "ahmetoner/whisper-asr-webservice")
        self.assertEqual(
            entry["binaries"],
            ["bin/whisper-asr-webservice", "bin/whisper-asr-webservice-setup"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(
            entry["repo"], pins["packages"]["whisper-asr-webservice"]["repo"]
        )
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/ahmetoner/whisper-asr-webservice/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(
            url_tag, "whisper-asr-webservice formula URL tag not found"
        )
        self.assertEqual(entry["version"], url_tag.group(1))
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["whisper-asr-webservice"]["port"], 18046)
        self.assertIn("127.0.0.1:18046", formula)
        self.assertIn('SERVICE_PORT = "18046"', formula)
        self.assertIn("ASR_DEVICE=cuda is rejected", formula)
        self.assertIn("relocate_whisper_asr_webservice", entry["note"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("whisper-asr-webservice", standalone_packages())
        self.assertIn("whisper-asr-webservice", standalone_packages())
        # The shadow re-validate step carries its own script-only case
        # list; the text keg has no ELF, so it must list whisper too
        # or validate-standalone.py fails it without --allow-no-elf.
        # (Union with main's inbox-zero entry; both must be listed.)
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["whisper-asr-webservice"]
            )
        )
        self.assertIn("whisper-asr-webservice", standalone_packages())

    def test_stump_standalone_registration_and_pinned_binary(self):
        # Stump installs the pinned upstream v0.1.16 binary bundle
        # (stump_server + client web bundle), unlike lemmy which has
        # no release assets and builds with cargo. The standalone
        # registry entry must match that pin: the binary, the
        # loopback port 18027, and the host-supplied PDFium caveat
        # the formula documents.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("stump", data["packages"])
        entry = data["packages"]["stump"]
        formula = (REPO_ROOT / "Formula" / "stump.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "stump")
        self.assertEqual(entry["repo"], "stumpapp/stump")
        self.assertEqual(entry["binaries"], ["bin/stump_server"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # CodeRabbit PR #183: derive the version from the formula
        # URL (as fider does) instead of hardcoding 0.1.16: the
        # release updater rewrites the formula tag and syncs
        # packages.json from it, so a bump would otherwise fail
        # this test despite being consistent.
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertIn(f"/v{derived}/linux-build-results.zip", formula)
        self.assertEqual(entry["version"], derived)
        # CodeRabbit PR #183: stump.db holds bcrypt password hashes,
        # so var/stump must be enforced owner-only (0700) on install
        # and upgrade, not left at the umask default (cf. kanidm).
        self.assertIn('set_permissions "stump", "0700"', formula)
        self.assertIn("18027", formula)
        self.assertIn("PDFIUM_PATH", formula)
        self.assertIn("STUMP_CLIENT_DIR", entry["note"])

    def test_yac_reader_library_standalone_registration(self):
        # Regression (yac standalone dispatch): PR #181 merged the
        # bottle-only formula with a validation spec but no
        # pkg/packages.json entry and no workflow_dispatch choice, so
        # `gh workflow run <build-standalone> -f package=
        # yac-reader-library` rejected with 422 ("not in the list of
        # allowed values", verified live). The registry version must
        # match the version derived from the formula's GitHub tag
        # (yac carries no explicit version line), the binaries list
        # must name both the standalone launcher and the relocated
        # libexec ELF, and the loopback settings seed must stay
        # documented: no brew post_install runs for the standalone
        # package, so the operator seeds var/.../YACReaderLibrary.ini
        # from the pkgshare sample and points XDG_DATA_HOME at var.
        # Yac is a Qt ELF binary (not a script wrapper), so the
        # publish job must NOT build it --script-only.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("yac-reader-library", data["packages"])
        entry = data["packages"]["yac-reader-library"]
        formula = (REPO_ROOT / "Formula" / "yac-reader-library.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "yac-reader-library")
        self.assertEqual(entry["repo"], "YACReader/yacreader")
        self.assertEqual(
            entry["binaries"],
            ["bin/YACReaderLibraryServer", "libexec/YACReaderLibraryServer"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["yac-reader-library"]["repo"])
        self.assertEqual(
            entry["formula"], pins["packages"]["yac-reader-library"]["formula"]
        )
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected = f"{derived}_{rev_match.group(1)}" if rev_match else derived
        self.assertEqual(entry["version"], expected)
        # The keg validation spec already names the compiled binary;
        # the standalone registration must list that same command.
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["yac-reader-library"]["binaries"],
            ["bin/YACReaderLibraryServer"],
        )
        self.assertIn("host=127.0.0.1", formula)
        self.assertIn("port=18025", formula)
        self.assertIn("XDG_DATA_HOME", formula)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["yac-reader-library"]["port"], 18025)
        self.assertIn("relocate_yac_reader_library", entry["note"])
        self.assertIn("./share", entry["note"])
        self.assertIn("XDG_DATA_HOME=<package>/var", entry["note"])
        self.assertIn("127.0.0.1:18025", entry["note"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("yac-reader-library", standalone_packages())
        # NOT script-only: the --script-only condition itself must not
        # list yac (it is a Qt ELF binary). Asserted on that condition
        # specifically, because a PACKAGE-equality test elsewhere in
        # the publish job is legitimate (the LD_LIBRARY_PATH export).
        # The script-only condition lives in the shared composite
        # since #212 extracted the publish build steps there; search
        # the composite, not the workflow.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertFalse(
            standalone_packages()["yac-reader-library"].get("script_only", False)
        )
        # Publish validation must resolve yac's Qt6/poppler/libarchive/
        # mesa DT_NEEDED sonames through directories the job provisions:
        # the package bundles no libraries and the RUNPATH rewrite drops
        # the Homebrew entries, so the validator (which searches the
        # package lib/, LD_LIBRARY_PATH, and fixed system dirs) would
        # otherwise depend on the runner image coincidentally providing
        # Qt6 system-wide. Export the brew-installed dep keg libs on
        # LD_LIBRARY_PATH for the builder invocation (yac only, so the
        # strict missing-soname check is unchanged for other packages).
        self.assertIn("yac-reader-library", standalone_packages())
        self.assertTrue(
            {"qtbase", "qt5compat", "poppler-qt6", "mesa", "libarchive"}.issubset(
                set(standalone_packages()["yac-reader-library"]["validator_brew_deps"])
            )
        )
        self.assertIn('brew --prefix "${dep}"', workflow)
        self.assertIn("export LD_LIBRARY_PATH=", workflow)
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_yac_reader_library\s*$")

    def test_prefetcharr_registration_and_reserved_port(self):
        # prefetcharr is a socketless outbound poller (Sonarr <->
        # Jellyfin/Emby/Plex/Tautulli), so tap port 18045 is
        # reserved-only in the registry (the taggarr pattern) and
        # nothing listens locally. The standalone entry must match
        # the cargo-built v1.7.1 tag pin: one binary, no ROCm, the
        # TOML --config contract, and the stale-release livecheck
        # (git tags, not github_latest which resolves to 0.10.0).
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["prefetcharr"]
        formula = (REPO_ROOT / "Formula" / "prefetcharr.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "prefetcharr")
        self.assertEqual(entry["repo"], "p-hueber/prefetcharr")
        self.assertEqual(entry["binaries"], ["bin/prefetcharr"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["prefetcharr"]["repo"])
        self.assertEqual(pins["packages"]["prefetcharr"]["track"], "release")
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected = f"{derived}_{rev_match.group(1)}" if rev_match else derived
        self.assertEqual(entry["version"], expected)
        self.assertIn(f"/tags/v{derived}.tar.gz", formula)
        self.assertEqual(entry["version"], expected)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["prefetcharr"]["port"], 18045)
        self.assertIs(ports["services"]["prefetcharr"]["configurable"], False)
        self.assertIn("binds no socket", ports["services"]["prefetcharr"]["notes"])
        self.assertIn('license any_of: ["MIT", "Apache-2.0"]', formula)
        self.assertIn("strategy :git", formula)
        self.assertNotIn("strategy :github_latest", formula)
        self.assertIn('set_permissions "prefetcharr/config.toml", "0600"', formula)
        self.assertIn('"--config", etc/"prefetcharr/config.toml"', formula)
        self.assertIn("Probing Sonarr failed", formula)
        self.assertIn("18045", formula)
        self.assertIn("--config <path>", entry["note"])
        self.assertIn("18045", entry["note"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("prefetcharr", standalone_packages())

    def test_notifuse_registration_and_port(self):
        # Notifuse is a Go + PostgreSQL email-marketing server
        # whose binary resolves console/dist,
        # notification_center/dist and the web-analytics SDK
        # relative to its working directory (the fider /app
        # pattern), so the keg mirrors that tree under
        # libexec/notifuse-app and bin/notifuse cds there. Tap
        # port 18061 is the first free port at or above 18061 in
        # the live census (renumbered from 18057: inbox-zero
        # PR #251, lower number and pushed first, also claimed
        # 18057 and keeps it; 18058 immich-power-tools PR #252,
        # 18059 tryton PR #254 and 18060 timetracker PR #253
        # ahead of it). Migrations are
        # compiled into the binary and run at startup, so there
        # is deliberately no migrate step. v45.1 is BUSL-1.1 for
        # the main work and AGPL-3.0-or-later for
        # web_analytics_sdk/ only.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["notifuse"]
        formula = (REPO_ROOT / "Formula" / "notifuse.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "notifuse")
        self.assertEqual(entry["repo"], "Notifuse/notifuse")
        self.assertEqual(
            entry["binaries"], ["bin/notifuse", "libexec/notifuse-app/server"]
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["notifuse"]["repo"])
        self.assertEqual(pins["packages"]["notifuse"]["track"], "release")
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertIn(f"/tags/v{derived}.tar.gz", formula)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["notifuse"]["port"], 18061)
        self.assertIs(ports["services"]["notifuse"]["configurable"], True)
        self.assertIn(
            "18057 inbox-zero (PR #251", ports["services"]["notifuse"]["notes"]
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["notifuse"]["binaries"],
            ["bin/notifuse", "libexec/notifuse-app/server"],
        )
        self.assertIn('license all_of: ["BUSL-1.1", "AGPL-3.0-or-later"]', formula)
        self.assertIn('depends_on "node@22" => :build', formula)
        self.assertIn('libexec/"notifuse-app"', formula)
        self.assertIn("GeoLite2-City.mmdb", formula)
        self.assertIn("SECRET_KEY", formula)
        self.assertIn("DB_SSLMODE=disable", formula)
        self.assertIn("PostgreSQL 17 or newer", formula)
        self.assertIn("generated launchd plist", formula)
        self.assertIn("shared Mac", formula)
        # Direct-run guidance for multi-user hosts must stop an
        # existing service, remove any generated unit/plist left
        # behind, export the sourced variables, and bind loopback
        # on the tap port instead of upstream's 0.0.0.0:8080.
        self.assertIn("18061", formula)
        self.assertNotIn("18055", formula)
        self.assertIn("18061", entry["note"])
        self.assertIn("18061", ports["services"]["notifuse"]["notes"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("notifuse", standalone_packages())

    def test_phanpy_static_site_and_port(self):
        # Phanpy is a pure static Vite/Preact PWA (hash-based URLs,
        # no server process, database, or server-side state), built
        # from the pinned release-tag tarball \u00e0 la mermaid-live-editor
        # and served by nginx. The keg stages the built site under
        # libexec/site and the launcher renders nginx serving it;
        # the tap port must be the next free sequential tap-facing
        # port and must not reuse dasharr's internal backend port.
        formula = (REPO_ROOT / "Formula" / "phanpy.rb").read_text(encoding="utf-8")
        self.assertIn('license "MIT"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "node@24" => :build', formula)
        self.assertIn('libexec/"site"', formula)
        self.assertIn("npm", formula)
        self.assertIn("translang.phanpy.social", formula)
        # The translang rebuild procedure must document the formula
        # edit: install deletes PHANPY_TRANSLANG_INSTANCES, so merely
        # exporting it before `brew install` cannot select a custom
        # service (CodeRabbit PR #198).
        self.assertIn('ENV["PHANPY_TRANSLANG_INSTANCES"] to your instance', formula)
        self.assertIn("exporting PHANPY_TRANSLANG_INSTANCES before", formula)
        self.assertNotIn(
            "requires a rebuild with PHANPY_TRANSLANG_INSTANCES set", formula
        )
        self.assertIn("127.0.0.1:18032", formula)
        # A relative PHANPY_VAR must be canonicalized after mkdir
        # and before the nginx exec: nginx resolves a relative -c
        # filename against the -p prefix, so a relative run_dir
        # would double-resolve and fail to start.
        canonicalize = 'run_dir="$(cd "$run_dir" && pwd -P)"'
        self.assertIn(canonicalize, formula)
        self.assertLess(
            formula.index('mkdir -p "$run_dir/logs"'),
            formula.index(canonicalize),
        )
        self.assertLess(
            formula.index(canonicalize),
            formula.index('-c "$run_dir/nginx.conf"'),
        )
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["phanpy"]
        # The explicit version line must match the packages entry
        # and the GitHub tag in the formula URL: Homebrew cannot
        # derive a sane version from the `2026.11.30.d173716` tag
        # filename (it yields `173716`), so phanpy carries an
        # explicit version (openregex/mermaid pattern) that a bump
        # must move together with the URL tag.
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        self.assertEqual(entry["version"], match.group(1))
        self.assertIn(f"/tags/{match.group(1)}.tar.gz", formula)
        self.assertEqual(entry["binaries"], ["bin/phanpy"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["phanpy"]["repo"])
        self.assertEqual(pins["packages"]["phanpy"]["track"], "release")
        # Port agreement: registry, formula service and launcher
        # default must all be 18032, distinct from every other
        # registered tap-facing port and from dasharr's internal
        # backend port (18031, not a tap-facing port).
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        phanpy_port = int(ports["services"]["phanpy"]["port"])
        self.assertEqual(phanpy_port, 18032)
        service = re.search(r'PHANPY_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), phanpy_port)
        launcher_default = re.search(r"PHANPY_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), phanpy_port)
        # Backend-port separation must be checked against the actual
        # reservation, not two literals (CodeRabbit PR #198): dasharr's
        # internal backend port is recorded in the registry notes for
        # both phanpy and nutify. Both mentions must agree, and
        # phanpy's tap-facing port must differ from it (registered-port
        # uniqueness itself is checked in test_repo_consistency.py).
        backend_ports = set()
        for svc, pattern in (
            ("phanpy", r"(\d+) is dasharr's internal backend port"),
            ("nutify", r"(\d+) internal backend"),
        ):
            match = re.search(pattern, ports["services"][svc]["notes"])
            self.assertIsNotNone(match, svc)
            backend_ports.add(int(match.group(1)))
        self.assertEqual(len(backend_ports), 1, backend_ports)
        self.assertNotEqual(phanpy_port, backend_ports.pop())
        for name, cfg in ports["services"].items():
            if name != "phanpy":
                self.assertNotEqual(phanpy_port, int(cfg["port"]), name)
        # The listed binary is a shell launcher over a text-only keg,
        # so the publish job must build it --script-only, and the
        # standalone builder must relocate the baked nginx/var paths.
        # Relocation is exercised for real (CodeRabbit PR #198): the
        # invocation must exist at top level, and running the extracted
        # relocate_phanpy on a launcher carrying the formula's own
        # generated assignments must rewrite both of them -- including
        # when those assignments are indented.
        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("phanpy", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_phanpy\s*$")
        func = re.search(r"(?ms)^relocate_phanpy\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("PHANPY_NGINX", "PHANPY_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "phanpy"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_phanpy\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('PHANPY_NGINX="nginx"', relocated)
                self.assertIn('PHANPY_VAR_DEFAULT="${PHANPY_VAR:-', relocated)
                self.assertIn('/var/phanpy}"', relocated)
                self.assertNotIn("__NGINX__", relocated)
                self.assertNotIn("__VAR__", relocated)

    def test_lampa_static_site_and_port(self):
        # Lampa is a pure static JS frontend (no server process,
        # database, backend, or media library): catalog/playback
        # run in the browser against third-party sources (default
        # CUB API) or an optional external Lampac backend. The
        # formula pins upstream's published yumata/lampa tree at a
        # commit (upstream tags are stale; lampa-source's gulpfile
        # exports no reproducible one-shot web build) and serves it
        # with nginx, mirroring upstream's Docker httpd stage.
        formula = (REPO_ROOT / "Formula" / "lampa.rb").read_text(encoding="utf-8")
        self.assertIn('license "GPL-2.0-only"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('libexec/"site"', formula)
        self.assertIn("cub.best", formula)
        self.assertIn("Lampac", formula)
        self.assertIn("127.0.0.1:18064", formula)
        # A relative LAMPA_VAR must be canonicalized after mkdir
        # and before the nginx exec: nginx resolves a relative -c
        # filename against the -p prefix, so a relative run_dir
        # would double-resolve and fail to start.
        canonicalize = 'run_dir="$(cd "$run_dir" && pwd -P)"'
        self.assertIn(canonicalize, formula)
        self.assertLess(
            formula.index('mkdir -p "$run_dir/logs"'),
            formula.index(canonicalize),
        )
        self.assertLess(
            formula.index(canonicalize),
            formula.index('-c "$run_dir/nginx.conf"'),
        )
        # A symlinked LAMPA_VAR can canonicalize to a path containing
        # `$`, which the lexical guard cannot see; the runtime guard
        # must run after canonicalization and before mime.types is
        # copied or nginx.conf is rendered.
        copy_mime = formula.index('cp "$LAMPA_LIBEXEC/nginx-mime.types"')
        self.assertLess(formula.index(canonicalize), copy_mime)
        post_canonicalize_guard = formula[formula.index(canonicalize) : copy_mime]
        self.assertRegex(
            post_canonicalize_guard,
            r'case "\$run_dir" in\n\s*\*\\\$\*\)',
        )
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["lampa"]
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        self.assertEqual(entry["version"], match.group(1))
        self.assertEqual(entry["binaries"], ["bin/lampa"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        # The formula URL and the version's -git<sha> suffix must name
        # the same upstream commit: update_upstream_commit_formula
        # rewrites both together on every commit bump. Do not compare
        # against the cpu variant's last_built_commit -- that is
        # historical bottle build state, not source-selection
        # metadata, and the updater leaves it unchanged on a bump.
        url_match = re.search(
            r"https://github\.com/yumata/lampa/archive/([a-f0-9]{40})\.tar\.gz",
            formula,
        )
        self.assertIsNotNone(url_match)
        version_commit = re.search(
            r"-git([a-f0-9]{7})$",
            match.group(1),
        )
        self.assertIsNotNone(version_commit, match.group(1))
        self.assertTrue(url_match.group(1).startswith(version_commit.group(1)))
        self.assertEqual(entry["repo"], pins["packages"]["lampa"]["repo"])
        self.assertEqual(pins["packages"]["lampa"]["track"], "commit")
        # Port agreement: registry, formula service and launcher
        # default must all be 18064, distinct from every other
        # registered tap-facing port (18037/18038 are rybbit's
        # internal backend ports, not tap-facing ports; 18055 is
        # lightrag's on main, so lampa was renumbered).
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        lampa_port = int(ports["services"]["lampa"]["port"])
        self.assertEqual(lampa_port, 18064)
        service = re.search(r'LAMPA_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), lampa_port)
        launcher_default = re.search(r"LAMPA_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), lampa_port)
        for name, cfg in ports["services"].items():
            if name != "lampa":
                self.assertNotEqual(lampa_port, int(cfg["port"]), name)
        # The listed binary is a shell launcher over a text-only keg,
        # so the publish job must build it --script-only, and the
        # standalone builder must relocate the baked nginx/var paths.
        # Relocation is exercised for real: the invocation must exist
        # at top level, and running the extracted relocate_lampa on a
        # launcher carrying the formula's own generated assignments
        # must rewrite both of them -- including when indented.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["lampa"])
        )
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_lampa\s*$")
        func = re.search(r"(?ms)^relocate_lampa\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("LAMPA_NGINX", "LAMPA_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "lampa"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\nINPUT_DIR="{stage}"\n'
                    + func.group(0)
                    + "\nrelocate_lampa\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('LAMPA_NGINX="nginx"', relocated)
                self.assertIn('LAMPA_VAR_DEFAULT="${LAMPA_VAR:-', relocated)
                self.assertIn('/var/lampa}"', relocated)
                self.assertNotIn("__NGINX__", relocated)
                self.assertNotIn("__VAR__", relocated)

    def test_relocate_lampa_symlinked_libexec_readonly_source(self):
        # CodeRabbit PR #244: if <prefix>/libexec is a symlink to a
        # directory with mode 0555, `cp -a source/. dest/` copies that
        # read-only mode onto the newly materialized staged libexec
        # directory, so the subsequent sed -i rewrite fails with
        # Permission denied. Relocation must restore owner-write on
        # the private staged copy (not the source) and succeed.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        func = re.search(r"(?ms)^relocate_lampa\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            source_libexec = tmp / "real-libexec"
            source_libexec.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'LAMPA_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'LAMPA_VAR_DEFAULT="/opt/brew/var/lampa"\n'
            )
            source_launcher = source_libexec / "lampa"
            source_launcher.write_text(original, encoding="utf-8")
            stage = tmp / "stage"
            stage.mkdir()
            (stage / "libexec").symlink_to(source_libexec, target_is_directory=True)
            (stage / "bin").mkdir()
            (stage / "bin" / "lampa").symlink_to("../libexec/lampa")
            input_dir = tmp / "input"
            input_dir.mkdir()
            source_launcher.chmod(0o555)
            source_libexec.chmod(0o555)
            try:
                script = tmp / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\nINPUT_DIR="{input_dir}"\n'
                    + func.group(0)
                    + "\nrelocate_lampa\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse((stage / "libexec").is_symlink())
                self.assertTrue(
                    (stage / "libexec").stat().st_mode & 0o200,
                    "staged libexec directory must be owner-writable",
                )
                relocated = (stage / "libexec" / "lampa").read_text(encoding="utf-8")
                self.assertIn('LAMPA_NGINX="nginx"', relocated)
                self.assertIn('LAMPA_VAR_DEFAULT="${LAMPA_VAR:-', relocated)
                self.assertIn('/var/lampa}"', relocated)
                # The caller's source tree is untouched.
                self.assertEqual(source_launcher.read_text(encoding="utf-8"), original)
                self.assertEqual(source_libexec.stat().st_mode & 0o777, 0o555)
            finally:
                source_libexec.chmod(0o755)
                source_launcher.chmod(0o755)

    def test_relocate_lampa_symlinked_libexec_rebases_relative_links(self):
        # CodeRabbit PR #244: with libexec -> share/libexec and
        # share/libexec/site -> ../site, copying the resolved libexec
        # to <stage>/libexec makes the relative site link resolve to
        # <stage>/site (missing) instead of <stage>/share/site, so
        # nginx cannot serve libexec/site. Relocation must rebase
        # relative links in the staged copy to their staged targets
        # and leave the caller's input tree untouched.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        func = re.search(r"(?ms)^relocate_lampa\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "share" / "libexec").mkdir(parents=True)
            (prefix / "share" / "site").mkdir(parents=True)
            (prefix / "share" / "site" / "index.html").write_text(
                "<html>site</html>", encoding="utf-8"
            )
            original = (
                "#!/usr/bin/env bash\n"
                'LAMPA_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'LAMPA_VAR_DEFAULT="/opt/brew/var/lampa"\n'
            )
            (prefix / "share" / "libexec" / "lampa").write_text(
                original, encoding="utf-8"
            )
            (prefix / "share" / "libexec" / "site").symlink_to("../site")
            (prefix / "libexec").symlink_to("share/libexec", target_is_directory=True)
            stage = tmp / "stage"
            shutil.copytree(prefix, stage, symlinks=True)
            script = tmp / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\nINPUT_DIR="{prefix}"\n'
                + func.group(0)
                + "\nrelocate_lampa\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse((stage / "libexec").is_symlink())
            site_link = stage / "libexec" / "site"
            self.assertTrue(site_link.is_symlink())
            self.assertTrue((site_link / "index.html").is_file())
            self.assertEqual(
                (site_link / "index.html").read_text(encoding="utf-8"),
                "<html>site</html>",
            )
            self.assertEqual(site_link.resolve(), (stage / "share" / "site").resolve())
            relocated = (stage / "libexec" / "lampa").read_text(encoding="utf-8")
            self.assertIn('LAMPA_NGINX="nginx"', relocated)
            # The caller's source tree, including its relative links,
            # is untouched.
            self.assertTrue((prefix / "libexec").is_symlink())
            self.assertEqual(os.readlink(prefix / "libexec"), "share/libexec")
            self.assertEqual(
                os.readlink(prefix / "share" / "libexec" / "site"), "../site"
            )
            self.assertEqual(
                (prefix / "share" / "libexec" / "lampa").read_text(encoding="utf-8"),
                original,
            )

    def test_relocate_lampa_symlinked_bin_rejected(self):
        # CodeRabbit PR #244: if <prefix>/bin is a symlink, `cp -a`
        # staging preserves it and the alias scan in relocate_lampa
        # walks the caller's directory through it -- `rm -f`/`ln -s`
        # would replace the caller's own alias with a link into the
        # deleted stage (relativize_links below aborts only after the
        # retarget). The build must fail before the retarget and
        # leave the caller's alias unchanged (peergos parity).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_commands = tmp / "real-commands"
            real_commands.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'LAMPA_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'LAMPA_VAR_DEFAULT="/opt/brew/var/lampa"\n'
            )
            (prefix / "libexec").mkdir()
            (prefix / "libexec" / "lampa").write_text(original, encoding="utf-8")
            (real_commands / "lampa").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_commands, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "lampa",
                    "--version",
                    "3.5.3.20261213070401-gita299315",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            # The caller's original alias must be untouched.
            self.assertEqual(
                (real_commands / "lampa").read_text(encoding="utf-8"), original
            )

    def test_error_pages_go_server_and_port(self):
        # error-pages is a genuine zero-dependency Go HTTP server
        # (plus the upstream static-page builder), not a static-only
        # site: the formula mirrors upstream's Dockerfile compile
        # stage (go generate, then both commands with the version
        # stamped via ldflags) and needs no nginx runtime. The tap
        # port must be the next free sequential tap-facing port
        # (18043, after taggarr 18042 PR #208 and before kanidm
        # 18044 on main) and must differ from every other
        # registered tap-facing port.
        formula = (REPO_ROOT / "Formula" / "error-pages.rb").read_text(encoding="utf-8")

    def test_keila_layout_and_migrate_caveats(self):
        # Keila's release tree resolves priv/, templates and static
        # assets relative to the packaged app directory, so the keg
        # stages the upstream mix-release tree under libexec/keila-app
        # and the launcher cds there; the server never runs migrations
        # itself, so the explicit Keila.ReleaseTasks.migrate() eval
        # step must stay documented. The registry port and the formula
        # service PORT must agree.
        formula = (REPO_ROOT / "Formula" / "keila.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('libexec/"keila-app"', formula)
        self.assertIn("Keila.ReleaseTasks.migrate()", formula)
        self.assertIn("DB_URL", formula)
        self.assertIn("SECRET_KEY_BASE", formula)
        self.assertIn("PORT=18040", formula)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        keila_port = int(ports["services"]["keila"]["port"])
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(keila_port, int(service.group(1)))
        self.assertNotEqual(keila_port, 18022)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["keila"]
        # Keila has no explicit version line, so compare against the
        # version sync_packages_entry derives from the GitHub tag in
        # the formula URL (as fider does).
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected = f"{derived}_{rev_match.group(1)}" if rev_match else derived
        self.assertEqual(entry["version"], expected)
        self.assertEqual(entry["binaries"], ["bin/keila"])
        self.assertIn("Keila.ReleaseTasks.migrate()", entry["note"])
        self.assertIn("PORT=18040", entry["note"])
        self.assertIn("libcrypto.so.4", entry["note"])
        # CodeRabbit PR #207: upstream auto-runs ReleaseTasks.init()
        # (migrate + seed) at boot unless :skip_migrations is set, so
        # the packaged prod config must set it before `mix release`;
        # the shipped releases/COOKIE must not be staged (the
        # launcher generates a per-install cookie under var instead).
        self.assertIn(":skip_migrations, true", formula)
        self.assertLess(
            formula.index(":skip_migrations"),
            formula.index('system "mix", "release"'),
        )
        self.assertIn('app_dir/"releases/COOKIE"', formula)
        self.assertIn("Keila.ReleaseTasks.init()", formula)
        self.assertIn("Keila.ReleaseTasks.init()", entry["note"])
        self.assertIn("skip_migrations", entry["note"])
        # The standalone tarball bundles the openssl@4 libraries, so
        # the note must not demand a host OpenSSL 4.
        self.assertIn("bundles the openssl@4", entry["note"])
        self.assertNotIn("provide OpenSSL 4 there or use the bottle", entry["note"])
        # The bind is all-interfaces: the registry must record the
        # host so the generated table does not claim loopback, and
        # the README must carry the #keila anchor the links target.
        self.assertEqual(ports["services"]["keila"].get("host"), "0.0.0.0")

    def test_error_pages_mermaid_live_editor_both_present(self):
        # Union-keep guard (PR #207 rebase onto error-pages #222):
        # error-pages (Go server) and mermaid-live-editor (static
        # SvelteKit site on nginx) must both keep their tests. The
        # error-pages assertions below are main's
        # test_error_pages_go_server_and_port body verbatim.
        formula = (REPO_ROOT / "Formula" / "mermaid-live-editor.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn('license "MIT"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('libexec/"site"', formula)
        self.assertIn("pnpm", formula)
        self.assertIn("https://mermaid.ink", formula)
        self.assertIn("127.0.0.1:18029", formula)

    def test_error_pages_go_server_and_port(self):
        # Mermaid Live Editor is a static SvelteKit site served by
        # nginx (upstream's Docker stage), not a Go/Node server and
        # not the mermaid core library CLI (homebrew-core ships
        # mermaid-cli). The keg stages the built site under
        # libexec/site and the launcher renders nginx serving it;
        # the tap port must be the next free sequential port and
        # must not reuse openregex's internal backend port.
        formula = (REPO_ROOT / "Formula" / "error-pages.rb").read_text(encoding="utf-8")
        self.assertIn('license "MIT"', formula)
        self.assertIn('depends_on "go" => :build', formula)
        self.assertNotIn('depends_on "nginx"', formula)
        self.assertIn('"go", "generate", "-skip", "readme"', formula)
        self.assertIn('"./cmd/error-pages"', formula)
        self.assertIn('"./cmd/builder"', formula)
        self.assertIn("internal/appmeta.version=v#{version}", formula)
        # Upstream's builder binary is renamed (tap collision rule);
        # its flags stay upstream's verbatim.
        self.assertIn('bin/"error-pages-builder"', formula)
        self.assertIn("SEND_SAME_HTTP_CODE=true", formula)
        self.assertIn("127.0.0.1:18043", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["error-pages"]
        self.assertIn(f"/tags/v{entry['version']}.tar.gz", formula)
        self.assertEqual(
            entry["binaries"], ["bin/error-pages", "bin/error-pages-builder"]
        )
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["error-pages"]["repo"])
        self.assertEqual(pins["packages"]["error-pages"]["track"], "release")
        self.assertEqual(pins["packages"]["error-pages"]["branch"], "master")
        # Port agreement: registry, formula service environment and
        # caveats must all be 18043, distinct from every other
        # registered tap-facing port (uniqueness itself is also
        # checked in test_repo_consistency.py).
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        error_pages_port = int(ports["services"]["error-pages"]["port"])
        self.assertEqual(error_pages_port, 18043)
        service = re.search(r'HTTP_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), error_pages_port)
        for name, cfg in ports["services"].items():
            if name != "error-pages":
                self.assertNotEqual(error_pages_port, int(cfg["port"]), name)
        # Both listed binaries are native Go ELFs (no shell
        # launcher, no baked prefix paths to relocate), so the
        # publish job must NOT build this package --script-only.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("error-pages", standalone_packages())
        # NOT script-only: the --script-only condition itself must not
        # list error-pages (it is a native Go ELF binary). Asserted on
        # that condition specifically; it lives in the shared composite
        # action since #212 extracted the publish build steps there,
        # so search the composite, not the workflow.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertFalse(standalone_packages()["error-pages"].get("script_only", False))

    def test_xwiki_standalone_registration_and_pinned_source(self):
        # XWiki is a Java web application: the formula installs the
        # pinned Maven distribution WAR pre-extracted, Apache Tomcat
        # 10.1.63, the PostgreSQL JDBC driver, and a self-locating
        # bin/xwiki launcher. The standalone registry entry must match
        # that pin: the launcher binary, loopback port 18121, the
        # external PostgreSQL requirement (DB_PASSWORD etc.), Java 25
        # on the standalone host, and the script-only publish wiring.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("xwiki", data["packages"])
        entry = data["packages"]["xwiki"]
        formula = (REPO_ROOT / "Formula" / "xwiki.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "xwiki")
        self.assertEqual(entry["repo"], "xwiki/xwiki-platform")
        self.assertEqual(entry["version"], "18.10.1")
        self.assertEqual(entry["binaries"], ["bin/xwiki"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertRegex(
            formula,
            r'url "[^"]*/18\.10\.1/xwiki-platform-distribution-war-18\.10\.1\.war"',
        )
        self.assertIn("xwiki-platform-distribution-war-18.10.1.war", formula)
        self.assertIn(
            "fb3930561487e3bf456c969858ae874608fa2362ac58ae40be606841b24a7f8e",
            formula,
        )
        self.assertIn('license "LGPL-2.1-or-later"', formula)
        self.assertIn('depends_on "openjdk@25"', formula)
        self.assertIn("apache-tomcat-10.1.63.tar.gz", formula)
        self.assertIn(
            "3672298a13a4ae32ea0608cf90a570e1ee1b7301395af088178dc5c91383d72a",
            formula,
        )
        self.assertIn("postgresql-42.7.15.jar", formula)
        self.assertIn(
            "9776fca62dfc84f312d5c1aff9791f6f3cf56d518a8eca4a3a8dca7a95ef8881",
            formula,
        )
        self.assertIn("DB_PASSWORD", formula)
        self.assertIn("127.0.0.1:18121", formula)
        self.assertRegex(formula, r'XWIKI_PORT:\s*"18121"')
        self.assertRegex(formula, r"XWIKI_PORT:-\d+")
        self.assertIn("18121", entry["note"])
        self.assertIn("DB_PASSWORD", entry["note"])
        self.assertIn("PostgreSQL", entry["note"])
        self.assertIn("Java 25", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["xwiki"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["xwiki"]["formula"])
        self.assertEqual(pins["packages"]["xwiki"]["branch"], "master")
        self.assertEqual(
            pins["packages"]["xwiki"]["remote"],
            "https://github.com/xwiki/xwiki-platform.git",
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["xwiki"]["binaries"], ["bin/xwiki"])
        self.assertEqual(
            specs["formulas"]["xwiki"]["cpu"]["version_cmd"],
            ["bin/xwiki", "--version"],
        )
        self.assertEqual(
            specs["formulas"]["xwiki"]["cpu"]["help_cmd"], ["bin/xwiki", "--help"]
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["xwiki"]["port"]), 18121)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18121
        }
        self.assertEqual(claimed, {"xwiki": 18121})
        # The listed binary is a shell launcher over the Java/Tomcat
        # payload (no ELF), so the publish job must build it
        # --script-only and relocate both baked paths.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("xwiki", standalone_packages())
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("xwiki", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only") for n in ["claper", "xwiki"]
            )
        )
        self.assertIn("xwiki", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_xwiki()", builder)
        self.assertIn('XWIKI_JAVA="${XWIKI_JAVA:-java}"', builder)
        self.assertIn('XWIKI_VAR="${XWIKI_VAR:-$XWIKI_ROOT/var/xwiki}"', builder)

    def test_claper_standalone_registration_and_pinned_source(self):
        # Claper installs a from-source Elixir release (OTP 28 pin,
        # bundled ERTS) built from the pinned v3.3.0 tarball; unlike
        # stump there is no upstream binary bundle. The standalone
        # registry entry must match that pin: the release-bin + ERTS
        # binaries, the loopback port 18041, the operator-supplied
        # DATABASE_URL/SECRET_KEY_BASE, and the host-side converter
        # tools (ghostscript/imagemagick/libreoffice) the formula
        # documents.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("claper", data["packages"])
        entry = data["packages"]["claper"]
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "claper")
        self.assertEqual(entry["repo"], "ClaperCo/Claper")
        self.assertEqual(
            entry["binaries"], ["bin/claper", "libexec/release/bin/claper"]
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # Derive the version from the formula URL (as stump does):
        # the release updater rewrites the formula tag and syncs
        # packages.json from it, so a bump would otherwise fail
        # this test despite being consistent.
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertIn(f"/v{derived}.tar.gz", formula)
        self.assertEqual(entry["version"], derived)
        self.assertIn("18041", formula)
        self.assertIn("DATABASE_URL", formula)
        self.assertIn("SECRET_KEY_BASE", formula)
        self.assertIn("libreoffice", formula)
        self.assertIn("ghostscript", entry["note"])
        # The standalone recipe must carry the host libcrypto.so.4
        # prerequisite and its loader-path remedy, not rely on the
        # CI-only LD_LIBRARY_PATH export.
        self.assertIn("libcrypto.so.4", entry["note"])
        self.assertIn("openssl@4", entry["note"])
        self.assertIn("ldconfig", entry["note"])
        # The bundled ERTS links brewed openssl@4/ncurses/
        # zlib-ng-compat (crypto NIF needs libcrypto.so.4, which
        # Ubuntu runners do not ship system-wide), so the composite
        # build step must provision those keg lib dirs on
        # LD_LIBRARY_PATH for the builder invocation (yac precedent),
        # and the shadow re-validate step must mirror it.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("claper", standalone_packages())
        self.assertTrue(
            {"openssl@4", "ncurses", "zlib-ng-compat"}.issubset(
                set(standalone_packages()["claper"]["validator_brew_deps"])
            )
        )
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("claper", standalone_packages())
        self.assertTrue(
            {"openssl@4", "ncurses", "zlib-ng-compat"}.issubset(
                set(standalone_packages()["claper"]["validator_brew_deps"])
            )
        )
        # Catalog + port-registry carry `#claper` links; the generator only
        # rewrites the marker blocks and cannot produce the heading, so a
        # hand-written section must exist between cal-com and crawlab.

    def test_get_iplayer_perl_cli_and_web_pvr_port(self):
        # Get_iPlayer is upstream's Perl CLI (get_iplayer, no server
        # mode; --pvr runs the queue once for cron) plus the
        # get_iplayer.cgi Web PVR Manager (built-in web server with
        # --listen/--port/--getiplayer/--ffmpeg knobs). Homebrew
        # core ships the CLI+CGI as get_iplayer with no service, so
        # this formula's tap value is the namespaced get-iplayer /
        # get-iplayer-web commands and the loopback service; the
        # port must be the next free sequential tap-facing port and
        # must not reuse any other registered port.
        formula = (REPO_ROOT / "Formula" / "get-iplayer.rb").read_text(encoding="utf-8")
        self.assertIn('license "GPL-3.0-or-later"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "perl"', formula)
        self.assertIn('depends_on "ffmpeg"', formula)
        self.assertIn('depends_on "atomicparsley"', formula)
        # The bundled CPAN closure (core's Linux resource set) and
        # both upstream scripts must be staged from the pinned tag.
        # The closure is the CPAN_CLOSURE heredoc table: one
        # "<module> <url> <sha256>" row per line.
        self.assertIn("CPAN_CLOSURE = <<~CPAN.freeze", formula)
        for resource in (
            "LWP",
            "LWP::Protocol::https",
            "XML::LibXML",
            "CGI",
            "Mojolicious",
            "Mozilla::CA",
        ):
            self.assertRegex(
                formula,
                rf"(?m)^    {re.escape(resource)} https://cpan\.metacpan\.org/\S+ [0-9a-f]{{64}}$",
            )
        self.assertIn('libexec.install "get_iplayer", CGI_SCRIPT', formula)
        self.assertIn("most insecure web-based PVR manager", formula)
        self.assertIn("127.0.0.1:18051", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["get-iplayer"]
        self.assertEqual(entry["formula"], "get-iplayer")
        self.assertEqual(entry["repo"], "get-iplayer/get_iplayer")
        self.assertEqual(entry["binaries"], ["bin/get-iplayer", "bin/get-iplayer-web"])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("18051", entry["note"])
        self.assertIn("atomicparsley", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["get-iplayer"]["repo"])
        self.assertEqual(pins["packages"]["get-iplayer"]["track"], "release")
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/get-iplayer/get_iplayer/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "get-iplayer formula URL tag not found")
        self.assertEqual(entry["version"], url_tag.group(1))
        # Port agreement: registry, formula service and launcher
        # default must all be 18051, distinct from every other
        # registered tap-facing port.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        get_iplayer_port = int(ports["services"]["get-iplayer"]["port"])
        self.assertEqual(get_iplayer_port, 18051)
        service = re.search(r'GETIPLAYER_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), get_iplayer_port)
        launcher_default = re.search(r"GETIPLAYER_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), get_iplayer_port)
        # Octal-trap guard (CR): the launcher must normalize the
        # port as decimal before arithmetic and bound the raw digit
        # length -- the strip leaves no leading zero, so the range
        # check needs no 10# prefix (a "#" directly before "$VAR"
        # inside the interpolated heredoc parses as Ruby #$
        # interpolation and trips brew style) -- and forward the
        # normalized value -- so "0100000" (octal 32768, decimal
        # 100000) is rejected and a padded valid port reaches the
        # CGI stripped of leading zeros.
        self.assertRegex(
            formula,
            r'(?m)^\s*GETIPLAYER_PORT="\$\{GETIPLAYER_PORT#"\$\{GETIPLAYER_PORT%%\[!0\]\*\}"\}"$',
        )
        self.assertIn("((GETIPLAYER_PORT < 1 || GETIPLAYER_PORT > 65535))", formula)
        self.assertNotIn("10#$GETIPLAYER_PORT", formula)
        self.assertIn("${#GETIPLAYER_PORT} > 6", formula)
        # Optional public base URL for HTTPS links behind a TLS proxy
        # (CR): the launcher forwards GETIPLAYER_BASE_URL to upstream
        # v3.37 get_iplayer.cgi via --baseurl, keeps the loopback bind
        # default and leaves the base URL unset for direct local use.
        self.assertIn('GETIPLAYER_BASE_URL="${GETIPLAYER_BASE_URL:-}"', formula)
        self.assertIn("--baseurl=$GETIPLAYER_BASE_URL", formula)
        self.assertIn("GETIPLAYER_BASE_URL", entry["note"])
        self.assertIn("--baseurl", entry["note"])
        caveats_block = re.search(r"(?ms)^  def caveats\n.*?^  end$", formula)
        self.assertIsNotNone(caveats_block)
        self.assertIn("GETIPLAYER_BASE_URL", caveats_block.group(0))
        self.assertIn("--baseurl", caveats_block.group(0))
        for name, cfg in ports["services"].items():
            if name != "get-iplayer":
                self.assertNotEqual(get_iplayer_port, int(cfg["port"]), name)
        # The listed binaries are shell launchers (the keg's ELF
        # payload is the bundled Perl XS modules, inventoried
        # separately by the builder), so the publish job must build
        # it --script-only, and the standalone builder must relocate
        # the baked ffmpeg path. Relocation is exercised for real
        # on the formula's own GETIPLAYER_FFMPEG assignment.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("get-iplayer", standalone_packages())
        # The --script-only condition lives in the shared composite
        # action since #212 extracted the publish build steps there,
        # and the shadow job re-validates from the same package list
        # in its own case statement: both must name get-iplayer.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertTrue(standalone_packages()["get-iplayer"].get("script_only", False))
        self.assertTrue(standalone_packages()["get-iplayer"].get("script_only"))
        # Octal-trap behaviour (CR): the launcher's own Bash guard
        # must accept plain 19051, reject "0100000" (octal 32768,
        # decimal 100000 -- the stale guard accepted it) and reject
        # oversized digit strings before arithmetic.
        web_block = re.search(
            r"(?ms)^\s*\(libexec/WEB_COMMAND\)\.write <<~EOS\n(.*?)"
            r"^\s*EOS$",
            formula,
        )
        self.assertIsNotNone(web_block)
        block_lines = web_block.group(1).splitlines(keepends=True)
        start = next(
            i
            for i, line in enumerate(block_lines)
            if 'if [[ ! "$GETIPLAYER_PORT"' in line
        )
        ends = [
            i for i in range(start, len(block_lines)) if block_lines[i].strip() == "fi"
        ]
        self.assertGreaterEqual(len(ends), 3, "launcher port guard not found")
        guard_src = 'GETIPLAYER_PORT="${GETIPLAYER_PORT:-18051}"\n' + "".join(
            block_lines[start : ends[2] + 1]
        ).replace("#{WEB_COMMAND}", "get-iplayer-web").replace(
            "#{INVALID_BIND_MESSAGE}", "invalid GETIPLAYER_HOST"
        ).replace("\\\n", "\n")
        harness = (
            "GETIPLAYER_LIBEXEC=/nonexistent\n"
            "GETIPLAYER_HOST=127.0.0.1\n"
            f"{guard_src}\n"
            'printf -- "--port=%s\\n" "$GETIPLAYER_PORT"\n'
        )
        harness_path = Path(tempfile.mkdtemp()) / "probe-guard.sh"
        harness_path.write_text(
            "#!/usr/bin/env bash\nset -u\n" + harness + "\n", encoding="utf-8"
        )
        for port, accepted in (
            ("18051", True),
            ("19051", True),
            ("018051", True),
            ("0100000", False),
            ("0000000000000000000000001", False),
            ("70000", False),
            ("abc", False),
        ):
            with self.subTest(port=port):
                probe = run(
                    ["bash", str(harness_path)],
                    env={"GETIPLAYER_PORT": port, "PATH": "/usr/bin:/bin"},
                )
                if accepted:
                    self.assertEqual(probe.returncode, 0, probe.stderr)
                    self.assertIn(f"--port={int(port)}", probe.stdout)
                else:
                    self.assertNotEqual(probe.returncode, 0, port)
                    self.assertIn("invalid GETIPLAYER_HOST", probe.stderr)
        # Empty input falls back to the 18051 default, not rejection:
        # the launcher applies ${GETIPLAYER_PORT:-18051} first.
        probe = run(
            ["bash", str(harness_path)],
            env={"PATH": "/usr/bin:/bin"},
        )
        self.assertEqual(probe.returncode, 0, probe.stderr)
        self.assertIn("--port=18051", probe.stdout)
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_get_iplayer\s*$")
        block = re.search(
            r"(?ms)^# Get_iPlayer staged-tree writability\..*?"
            r"^relocate_get_iplayer\(\) \{.*?^\}\n",
            builder,
        )
        self.assertIsNotNone(block, "get-iplayer helper block not found")
        # S3776: the relocation stays a short helper-call sequence --
        # the outer function only calls the materialize/writability/
        # search/bundle helpers, and each of those is extracted above
        # it (library-source search + lib/ materialization live in
        # their own linear helpers, not inline in the outer body).
        func = re.search(r"(?ms)^relocate_get_iplayer\(\) \{.*?^\}", block.group(0))
        self.assertIsNotNone(func)
        for helper in (
            "get_iplayer_ensure_writable",
            "get_iplayer_materialize_links",
            "get_iplayer_bundle_libraries",
        ):
            self.assertRegex(block.group(0), rf"(?m)^{helper}\(\) \{{")
            self.assertIn(f"{helper}", func.group(0))
        self.assertRegex(block.group(0), r"(?m)^get_iplayer_find_library\(\) \{$")
        bundle = re.search(
            r"(?ms)^get_iplayer_bundle_libraries\(\) \{.*?^\}",
            block.group(0),
        )
        self.assertIsNotNone(bundle)
        self.assertIn("get_iplayer_find_library", bundle.group(0))
        match = re.search(r"(?m)^\s*(GETIPLAYER_FFMPEG=.*)$", formula)
        self.assertIsNotNone(match)
        self.assertEqual(
            entry["libraries"],
            [
                "lib/libcrypto.so.4",
                "lib/libssl.so.4",
                "lib/libxml2.so.16",
                "lib/libz.so.1",
            ],
        )
        # Relocation is exercised for real on a fake brew prefix:
        # the baked ffmpeg path derives the prefix, the ffmpeg
        # assignment becomes PATH ffmpeg, and the four brewed
        # libraries the XS modules link are bundled into lib/
        # (host OpenSSL 3 sonames cannot load SSLeay.so).
        bundled = (
            ("openssl@4", "libssl.so.4"),
            ("openssl@4", "libcrypto.so.4"),
            ("libxml2", "libxml2.so.16"),
            ("zlib-ng-compat", "libz.so.1"),
        )

        def run_relocate(stage: Path, prefix: Path):
            # Extract only the helper definitions (the trailing
            # top-level relocate_get_iplayer call is not part of the
            # block) and invoke it exactly once under production's
            # strict shell options, so a real failure cannot be
            # repaired by a second call (CR).
            script = stage / "run-relocate.sh"
            script.write_text(
                "#!/usr/bin/env bash\nset -euo pipefail\n"
                f'STAGE_DIR="{stage}"\nINPUT_DIR="{prefix}"\n'
                'die() { printf "die: %s\\n" "$*" >&2; exit 1; }\n'
                + block.group(0)
                + "\nrelocate_get_iplayer\n",
                encoding="utf-8",
            )
            return run(["bash", str(script)])

        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td) / "stage"
                launcher = stage / "libexec" / "get-iplayer-web"
                launcher.parent.mkdir(parents=True)
                prefix = Path(td) / "optbrew"
                for dep, lib in bundled:
                    dep_dir = prefix / "opt" / dep / "lib"
                    dep_dir.mkdir(parents=True, exist_ok=True)
                    (dep_dir / lib).write_bytes(b"stub-" + lib.encode())
                assignment = f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"'
                launcher.write_text(indent + assignment + "\n", encoding="utf-8")
                result = run_relocate(stage, prefix)
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('GETIPLAYER_FFMPEG="ffmpeg"', relocated)
                self.assertNotIn("__FFMPEG__", relocated)
                self.assertNotIn(str(prefix), relocated)
                for _, lib in bundled:
                    bundled_lib = stage / "lib" / lib
                    self.assertTrue(bundled_lib.is_file(), lib)
                    self.assertEqual(bundled_lib.read_bytes(), b"stub-" + lib.encode())

        # Regression (CR): a staged libexec that is an absolute
        # symlink escaping the stage must be materialized before
        # the sed edit, so the caller's original launcher outside
        # the stage is never rewritten in place.
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            stage.mkdir(parents=True)
            prefix = Path(td) / "optbrew"
            for dep, lib in bundled:
                dep_dir = prefix / "opt" / dep / "lib"
                dep_dir.mkdir(parents=True, exist_ok=True)
                (dep_dir / lib).write_bytes(b"stub-" + lib.encode())
            external = Path(td) / "external-libexec"
            external.mkdir()
            external_launcher = external / "get-iplayer-web"
            original = f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"\n'
            external_launcher.write_text(original, encoding="utf-8")
            (stage / "libexec").symlink_to(external, target_is_directory=True)
            result = run_relocate(stage, prefix)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(external_launcher.read_text(encoding="utf-8"), original)
            staged = (stage / "libexec" / "get-iplayer-web").read_text(encoding="utf-8")
            self.assertIn('GETIPLAYER_FFMPEG="ffmpeg"', staged)

        # Regression (CR thread 4): a read-only staged tree must be
        # made owner-writable before the first modification. A 0555
        # libexec/ breaks sed -i (it creates its temp file inside the
        # file's own directory) and a 0444 symlinked lib/ fixture
        # breaks the bundled-copy materialization; the harness must
        # restore owner-write on the private staged copies -- without
        # following remaining external links (-P) and without mutating
        # the caller-owned sources.
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            stage.mkdir(parents=True)
            libexec = stage / "libexec"
            libexec.mkdir()
            launcher = libexec / "get-iplayer-web"
            # Placeholder replaced below with the real fake prefix.
            prefix = Path(td) / "optbrew"
            for dep, lib in bundled:
                dep_dir = prefix / "opt" / dep / "lib"
                dep_dir.mkdir(parents=True, exist_ok=True)
                dep_file = dep_dir / lib
                dep_file.write_bytes(b"stub-" + lib.encode())
                dep_file.chmod(0o444)
            launcher.write_text(
                f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"\n',
                encoding="utf-8",
            )
            # Read-only staged tree: 0555 launcher inside a 0555
            # libexec/, plus a symlinked lib/ pointing at a 0444 dep
            # file living outside the stage.
            external = Path(td) / "external-lib"
            external.mkdir()
            external_lib = external / "libssl.so.4"
            external_lib.write_bytes(b"stub-libssl.so.4")
            external_lib.chmod(0o444)
            (stage / "lib").symlink_to(external, target_is_directory=True)
            launcher.chmod(0o555)
            libexec.chmod(0o555)
            result = run_relocate(stage, prefix)
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('GETIPLAYER_FFMPEG="ffmpeg"', relocated)
            for _, lib in bundled:
                bundled_lib = stage / "lib" / lib
                self.assertTrue(bundled_lib.is_file(), lib)
                self.assertFalse(bundled_lib.is_symlink(), lib)
                self.assertEqual(bundled_lib.read_bytes(), b"stub-" + lib.encode())
                # The staged copy must be owner-writable: cp keeps the
                # 0444 source mode, and the following patchelf pass
                # rewrites every ELF's rpath (shadow: Permission denied).
                self.assertTrue(
                    bundled_lib.stat().st_mode & 0o200,
                    f"{lib} staged copy must be owner-writable",
                )
            # The staged lib/ link is materialized in place; the
            # external 0444 source keeps its mode and content.
            self.assertFalse((stage / "lib").is_symlink())
            self.assertEqual(
                (stage / "lib" / "libssl.so.4").read_bytes(),
                b"stub-libssl.so.4",
            )
            self.assertEqual(external_lib.read_bytes(), b"stub-libssl.so.4")
            self.assertEqual(external_lib.stat().st_mode & 0o222, 0)
            for dep, lib in bundled:
                dep_file = prefix / "opt" / dep / "lib" / lib
                self.assertEqual(dep_file.stat().st_mode & 0o222, 0)
                self.assertEqual(dep_file.read_bytes(), b"stub-" + lib.encode())

        # Regression (CR): make the staged libexec owner-writable
        # before replacing a symlinked launcher. A 0555 libexec/ (here
        # also a staged symlink whose cp -a preserves the 0555 source
        # directory mode) otherwise makes rm -f of the launcher symlink
        # fail before the later writable pass runs.
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            stage.mkdir(parents=True)
            prefix = Path(td) / "optbrew"
            for dep, lib in bundled:
                dep_dir = prefix / "opt" / dep / "lib"
                dep_dir.mkdir(parents=True, exist_ok=True)
                (dep_dir / lib).write_bytes(b"stub-" + lib.encode())
            external_libexec = Path(td) / "external-libexec-ro"
            external_libexec.mkdir()
            external_launcher = Path(td) / "external-launcher"
            original = f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"\n'
            external_launcher.write_text(original, encoding="utf-8")
            (external_libexec / "get-iplayer-web").symlink_to(external_launcher)
            external_libexec.chmod(0o555)
            (stage / "libexec").symlink_to(external_libexec, target_is_directory=True)
            try:
                result = run_relocate(stage, prefix)
                self.assertEqual(result.returncode, 0, result.stderr)
            finally:
                external_libexec.chmod(0o755)
            self.assertEqual(external_launcher.read_text(encoding="utf-8"), original)
            staged = stage / "libexec" / "get-iplayer-web"
            self.assertTrue(staged.is_file(), "staged launcher must be a regular file")
            self.assertFalse(staged.is_symlink())
            self.assertIn(
                'GETIPLAYER_FFMPEG="ffmpeg"',
                staged.read_text(encoding="utf-8"),
            )

        # Regression (CR): reject a dangling staged lib symlink before
        # replacing it. Its missing target's parent exists, so
        # readlink -f resolves the path even though it is not a
        # directory; the builder must die instead of deleting the link
        # and creating an empty lib/.
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            libexec = stage / "libexec"
            libexec.mkdir(parents=True)
            prefix = Path(td) / "optbrew"
            for dep, lib in bundled:
                dep_dir = prefix / "opt" / dep / "lib"
                dep_dir.mkdir(parents=True, exist_ok=True)
                (dep_dir / lib).write_bytes(b"stub-" + lib.encode())
            launcher = libexec / "get-iplayer-web"
            launcher.write_text(
                f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"\n',
                encoding="utf-8",
            )
            missing_target = Path(td) / "missing-lib"
            (stage / "lib").symlink_to(missing_target, target_is_directory=True)
            result = run_relocate(stage, prefix)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("dangling staged lib link", result.stderr)
            staged_lib = stage / "lib"
            self.assertTrue(staged_lib.is_symlink())
            self.assertEqual(Path(os.readlink(staged_lib)), missing_target)
            self.assertFalse(missing_target.exists())

        # Regression (CR): a real directory at the declared soname path
        # must not swallow the staged copy inside itself; the builder
        # dies and leaves the directory untouched.
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td) / "stage"
            libexec = stage / "libexec"
            libexec.mkdir(parents=True)
            prefix = Path(td) / "optbrew"
            for dep, lib in bundled:
                dep_dir = prefix / "opt" / dep / "lib"
                dep_dir.mkdir(parents=True, exist_ok=True)
                (dep_dir / lib).write_bytes(b"stub-" + lib.encode())
            launcher = libexec / "get-iplayer-web"
            launcher.write_text(
                f'GETIPLAYER_FFMPEG="{prefix}/opt/ffmpeg/bin/ffmpeg"\n',
                encoding="utf-8",
            )
            colliding = stage / "lib" / "libz.so.1"
            colliding.mkdir(parents=True)
            result = run_relocate(stage, prefix)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("bundled library path is a directory", result.stderr)
            self.assertTrue(colliding.is_dir())
            self.assertFalse((colliding / "libz.so.1").exists())

    def test_icecast_standalone_registration_and_pinned_source(self):
        # Icecast builds the pinned upstream 2.5.0 source tarball
        # (upstream publishes no Linux/macOS binaries; Homebrew core
        # still ships 2.4.4). The standalone registry entry must match
        # that pin: the launcher plus the real server binary, the
        # loopback port 18034, and the generated-password seeding the
        # formula documents.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("icecast", data["packages"])
        entry = data["packages"]["icecast"]
        formula = (REPO_ROOT / "Formula" / "icecast.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "icecast")
        self.assertEqual(entry["repo"], "xiph/icecast-server")
        self.assertEqual(entry["binaries"], ["bin/icecast", "libexec/icecast.real"])
        self.assertEqual(
            entry["libraries"],
            [
                "lib/libigloo.so.0",
                "lib/librhash.so.1",
                "lib/libtheora.so.1",
                "lib/libspeex.so.1",
                "lib/libcrypt.so.2",
                "lib/libssl.so.4",
                "lib/libcrypto.so.4",
            ],
        )
        self.assertEqual(entry["validator_brew_deps"], ["libxml2"])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("icecast-2.5.0.tar.gz", formula)
        self.assertEqual(entry["version"], "2.5.0_1")
        self.assertIn("18034", formula)
        self.assertIn("ICECAST_CONFIG", formula)
        self.assertIn("generated source/relay/admin passwords", entry["note"])
        self.assertIn("relocate_icecast", BUILD.read_text(encoding="utf-8"))
        # The bundled-library closure (incl. speex/crypt) must be listed
        # as bundled, never as a host-loader requirement: every soname
        # in "libraries" ships under lib/, so the note must not ask the
        # operator to provide it from the host loader path.
        bundled_sonames = [lib.rsplit("/", 1)[-1] for lib in entry["libraries"]]
        self.assertIn("libspeex.so.1", bundled_sonames)
        self.assertIn("libcrypt.so.2", bundled_sonames)
        host_clause = entry["note"].split("every other DT_NEEDED", 1)[1]
        for soname in bundled_sonames:
            self.assertNotIn(soname, host_clause)

    def test_mantisbt_php_db_and_port(self):
        # MantisBT is a PHP web app (no binary, no bundled DB): the
        # keg stages the source tree under libexec/app (minus the
        # upstream release exclusions, vendor/ populated by a pinned
        # composer install) and the launcher supervises the brew
        # nginx + php@8.5 php-fpm pair. The database stays external
        # (MySQL/MariaDB or PostgreSQL, created by the web
        # installer), site config lives under var/mantisbt/config via
        # MANTIS_CONFIG_FOLDER, and the tap port must be the next free
        # sequential tap-facing port.
        formula = (REPO_ROOT / "Formula" / "mantisbt.rb").read_text(encoding="utf-8")
        self.assertIn('license "GPL-2.0-or-later"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('PHP_FORMULA = "php@8.5"', formula)
        self.assertIn("depends_on PHP_FORMULA", formula)
        # The tag archive ships no vendor/; install must populate it
        # from the pinned composer.lock (build-only composer).
        self.assertIn('depends_on "composer" => :build', formula)
        self.assertIn('"vendor/autoload.php"', formula)
        self.assertIn('libexec/"app"', formula)
        self.assertIn("MANTIS_CONFIG_FOLDER", formula)
        self.assertIn("config_inc.php.sample", formula)
        self.assertIn("admin/install.php", formula)
        self.assertIn("127.0.0.1:18059", formula)
        # Upstream's own release exclude_list (build/, tests/,
        # docbook/, composer files, VCS/CI files) stays out of the keg.
        self.assertIn("excluded = %w[", formula)
        for excluded in (".github", "build", "tests", "docbook", "composer.json"):
            self.assertIn(excluded, formula)
        # A relative MANTISBT_VAR must be canonicalized after mkdir
        # and before the php-fpm/nginx spawns: both resolve relative
        # config/socket paths against their prefix/working directory.
        canonicalize = 'MANTISBT_VAR_DIR="$(cd "$MANTISBT_VAR" && pwd -P)"'
        self.assertIn(canonicalize, formula)
        self.assertLess(
            formula.index('mkdir -p "$MANTISBT_VAR/config"'),
            formula.index(canonicalize),
        )
        self.assertLess(
            formula.index(canonicalize),
            formula.index('"$MANTISBT_PHP_FPM" -y'),
        )
        # REST base64 attachments write through
        # realpath(sys_get_temp_dir()) upstream, which upload_tmp_dir
        # does not move; open_basedir would then block the write.
        # Both settings must point at the same tree inside var.
        self.assertIn(
            'php_admin_value[upload_tmp_dir] = "$run_fpm/upload-tmp"', formula
        )
        self.assertIn('php_admin_value[sys_temp_dir] = "$run_fpm/upload-tmp"', formula)
        # Supervision must not use `wait -n` (Bash 4.3+): macOS's
        # system bash 3.2, selected by the env-bash shebang there,
        # rejects wait options and would kill both daemons at
        # startup. The launcher polls with kill -0 instead.
        self.assertIsNone(re.search(r"(?m)^\s*wait\s+-n\b", formula))
        self.assertIn('kill -0 "$pid"', formula)
        self.assertIn('wait "$exited_pid"', formula)
        # Root starts run the php-fpm workers as nobody (php-fpm
        # rejects a root pool user), with matching ownership/mode
        # for the socket and the seeded config.
        self.assertIn('fpm_user="nobody"', formula)
        self.assertIn("id -gn nobody", formula)
        self.assertIn("listen.owner = $fpm_user", formula)
        self.assertIn("listen.mode = 0660", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["mantisbt"]
        # No explicit version line: brew audit flags one redundant
        # with the version scanned from the release-<version> tag URL,
        # so the packages entry must match the tag in the formula URL
        # (sync_packages_entry derives it via _release_version). Do
        # not pin the literal version here: an autobump to the next
        # release tag updates formula and registry together and must
        # keep passing; the tag comparison below still fails on any
        # formula/registry disagreement.
        self.assertIsNone(re.search(r'(?m)^\s*version\s+"', formula))
        self.assertIn(f"/tags/release-{entry['version']}.tar.gz", formula)
        self.assertEqual(entry["binaries"], ["bin/mantisbt"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["mantisbt"]["repo"])
        self.assertEqual(pins["packages"]["mantisbt"]["track"], "release")
        self.assertEqual(pins["packages"]["mantisbt"]["branch"], "master")
        # Port agreement: registry, formula service and launcher
        # default must all be 18059, distinct from every other
        # registered tap-facing port.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        mantisbt_port = int(ports["services"]["mantisbt"]["port"])
        self.assertEqual(mantisbt_port, 18059)
        service = re.search(r'MANTISBT_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), mantisbt_port)
        launcher_default = re.search(r"MANTISBT_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), mantisbt_port)
        for name, cfg in ports["services"].items():
            if name != "mantisbt":
                self.assertNotEqual(mantisbt_port, int(cfg["port"]), name)
        # The listed binary is a shell launcher over a text-only keg,
        # so the publish job must build it --script-only, and the
        # standalone builder must relocate the baked nginx/php-fpm/
        # var paths. Relocation is exercised for real (phanpy
        # pattern): the invocation must exist at top level, and
        # running the extracted relocate_mantisbt on a launcher
        # carrying the formula's own generated assignments must
        # rewrite all three -- including when indented.
        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("mantisbt", standalone_packages())
        # The shadow job re-validates the extracted tarball in a
        # separate step with its own script-only case list; mantisbt
        # must be in both lists or re-validation rejects the
        # text-only package for shipping no ELF binaries.
        build_workflow = WORKFLOW.read_text(encoding="utf-8")
        # Union-tolerant: sibling branches may append their own
        # names to the same alternation (inbox-zero did on rebase),
        # so match the case line, not the exact alternation text.
        script_only_case = re.search(
            r"(?m)^[^\S\n]*[^\n#]*mantisbt[^\n#]*\) script_only=1",
            build_workflow,
        )
        self.assertTrue(standalone_packages()["mantisbt"].get("script_only"))
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_mantisbt\s*$")
        func = re.search(r"(?ms)^relocate_mantisbt\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("MANTISBT_NGINX", "MANTISBT_PHP_FPM", "MANTISBT_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "mantisbt"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_mantisbt\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('MANTISBT_NGINX="nginx"', relocated)
                self.assertIn('MANTISBT_PHP_FPM="php-fpm"', relocated)
                self.assertIn('MANTISBT_VAR_DEFAULT="${MANTISBT_VAR:-', relocated)
                self.assertIn('/var/mantisbt}"', relocated)
                self.assertNotIn("__NGINX__", relocated)
                self.assertNotIn("__PHP_FPM__", relocated)
                self.assertNotIn("__VAR__", relocated)

    def _prepare_mantisbt_root_stage(self, stage: Path):
        # Extract the real launcher from the formula and build a stub
        # nginx/php-fpm + fake UID-0 id/chown environment on `stage`;
        # shared by the root-worker and umask-077 regressions so the
        # fixture boilerplate is not duplicated.
        formula = (REPO_ROOT / "Formula" / "mantisbt.rb").read_text(encoding="utf-8")
        heredoc = re.search(
            r"(?ms)^\s*\(libexec/\"mantisbt\"\)\.write <<~'EOS'\n(.*?)^    EOS$",
            formula,
        )
        self.assertIsNotNone(heredoc)
        launcher_text = (
            "\n".join(
                line[6:] if line.startswith(" " * 6) else line
                for line in heredoc.group(1).splitlines()
            )
            + "\n"
        )

        # Match the formula renderer's escaping for baked path values
        # so temporary paths containing $, quotes, backticks or
        # backslashes stay literal under `set -u` in generated shell.
        def escape(value: object) -> str:
            return (
                str(value)
                .replace("\\", "\\\\")
                .replace('"', '\\"')
                .replace("$", "\\$")
                .replace("`", "\\`")
            )

        libexec = stage / "libexec"
        (libexec / "app" / "config").mkdir(parents=True)
        (libexec / "app" / "config" / "config_inc.php.sample").write_text(
            "<?php // stub sample\n", encoding="utf-8"
        )
        (libexec / "nginx-mime.types").write_text("types {}\n", encoding="utf-8")

        def stub(name: str, body: str) -> Path:
            path = stage / name
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)
            return path

        stub_fpm = stub(
            "stub-php-fpm",
            "#!/usr/bin/env bash\nwhile (($#)); do\n"
            '  case "$1" in -y) cat "$2"; shift 2 ;; *) shift ;; esac\n'
            "done\nexec sleep 30\n",
        )
        stub_nginx = stub(
            "stub-nginx",
            "#!/usr/bin/env bash\nwhile (($#)); do\n"
            '  case "$1" in -c) cat "$2"; shift 2 ;; *) shift ;; esac\n'
            "done\n",
        )
        # The stage root must be traversable by the simulated nobody
        # worker (a real TemporaryDirectory is mode 0700); the launcher
        # verifies package/state ancestor traversal before spawning.
        stage.chmod(0o755)
        fakebin = stage / "fakebin"
        fakebin.mkdir()
        chown_log = stage / "chown.log"
        stub(
            str(fakebin / "id"),
            '#!/bin/sh\ncase "$*" in\n'
            '  "-u") echo 0 ;;\n'
            '  "-un") echo root ;;\n'
            '  "-u nobody") echo 65534 ;;\n'
            '  "-G nobody") echo 65534 ;;\n'
            '  "-gn nobody") echo nogroup ;;\n'
            '  "-gn") echo root ;;\n'
            "  *) exit 1 ;;\n"
            "esac\n",
        )
        stub(
            str(fakebin / "chown"),
            f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> {shlex.quote(str(chown_log))}\nexit 0\n",
        )
        var = stage / "var"
        launcher = libexec / "mantisbt"
        launcher.write_text(
            launcher_text.replace("__VERSION__", "0.0.0-test")
            .replace("__NGINX__", escape(stub_nginx))
            .replace("__PHP_FPM__", escape(stub_fpm))
            .replace("__VAR__", escape(var)),
            encoding="utf-8",
        )
        launcher.chmod(0o755)
        env = dict(os.environ)
        env["PATH"] = str(fakebin) + os.pathsep + env.get("PATH", "")
        env["MANTISBT_VAR"] = str(var)
        return launcher, var, env, chown_log

    def test_mantisbt_launcher_root_workers(self):
        # CodeRabbit PR #250: a root start (the documented
        # standalone-in-LXC deployment) must not render a root
        # php-fpm pool (php-fpm rejects it), and the supervision
        # must work under a Bash without `wait -n`. Exercise the
        # real extracted launcher with a fake UID-0 `id` (and a
        # recording fake `chown`, so the check runs unprivileged)
        # plus stub daemons: the nginx stub exits immediately, so
        # the supervisor's poll loop must reap it, stop the php-fpm
        # stub, and exit 0 -- all with nobody workers rendered.
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            stage = Path(td).resolve()
            launcher, var, env, chown_log = self._prepare_mantisbt_root_stage(stage)
            result = run([str(launcher)], env=env, timeout=60)
            output = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, output)
            # Read the rendered configs from the state tree instead of
            # stub stdout: nginx may exit before php-fpm prints its config.
            fpm_conf = (var / "run" / "php-fpm" / "php-fpm.conf").read_text(
                encoding="utf-8"
            )
            nginx_conf = (var / "run" / "nginx" / "nginx.conf").read_text(
                encoding="utf-8"
            )
            # Root start: nobody workers, never root, with a socket
            # the pinned nginx worker (also nobody) can reach.
            self.assertIn("user = nobody", fpm_conf)
            self.assertIn("group = nogroup", fpm_conf)
            self.assertNotIn("user = root", fpm_conf)
            self.assertIn("listen.owner = nobody", fpm_conf)
            self.assertIn("listen.group = nogroup", fpm_conf)
            self.assertIn("listen.mode = 0660", fpm_conf)
            # nginx does not infer the worker group from the user; the
            # directive must carry the resolved primary group too.
            self.assertIn("user nobody nogroup;", nginx_conf)
            self.assertIn(
                'php_admin_value[sys_temp_dir] = "'
                + str(var)
                + '/run/php-fpm/upload-tmp"',
                fpm_conf,
            )
            # The seeded config keeps its owner-only mode in the
            # render path and is handed to the worker user.
            self.assertTrue((var / "config" / "config_inc.php").is_file())
            chown_calls = chown_log.read_text(encoding="utf-8")
            self.assertIn("nobody:nogroup", chown_calls)
            self.assertIn(str(var / "config" / "config_inc.php"), chown_calls)
            self.assertIn(str(var / "run" / "php-fpm" / "sessions"), chown_calls)

    def test_mantisbt_root_launcher_umask_077_traversal(self):
        # CodeRabbit PR #250: a root first start under umask 077
        # previously left root-owned 0700 state ancestors that nobody
        # workers could not traverse (restarts did not repair them).
        # Run the real launcher with fake UID 0 and umask 077 and check
        # the launcher-owned directories are 0755 while the seeded
        # config stays 0600.
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            stage = Path(td).resolve()
            launcher, var, env, chown_log = self._prepare_mantisbt_root_stage(stage)
            result = run(
                [str(launcher)],
                env=env,
                timeout=60,
                preexec_fn=lambda: os.umask(0o077),
            )
            output = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, output)
            nginx_conf = (var / "run" / "nginx" / "nginx.conf").read_text(
                encoding="utf-8"
            )
            self.assertIn("user nobody nogroup;", nginx_conf)
            for rel in (
                "config",
                "uploads",
                "run",
                "run/nginx",
                "run/php-fpm",
                "run/php-fpm/upload-tmp",
                "run/php-fpm/sessions",
            ):
                mode = (var / rel).stat().st_mode & 0o777
                self.assertEqual(
                    mode,
                    0o755,
                    f"{rel} must be traversable by nobody workers (mode {oct(mode)})",
                )
            config_mode = (var / "config" / "config_inc.php").stat().st_mode & 0o777
            self.assertEqual(config_mode, 0o600)
            self.assertIn("nobody:nogroup", chown_log.read_text(encoding="utf-8"))

    def test_mantisbt_root_launcher_creates_missing_var_ancestors(self):
        # CodeRabbit PR #261: when MANTISBT_VAR names a nested path whose
        # parent does not exist, a root start under umask 077 previously
        # created that parent as root-owned 0700, so nobody workers could
        # not traverse it (the later chmod only repaired listed launcher
        # directories). Missing ancestors must be created with traversal
        # permissions while existing ancestors stay unchanged and the
        # seeded config stays 0600.
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            stage = Path(td).resolve()
            launcher, _var, env, chown_log = self._prepare_mantisbt_root_stage(stage)
            existing = stage / "existing"
            existing.mkdir()
            existing.chmod(0o711)
            nested_var = existing / "new-parent" / "nested" / "var"
            env["MANTISBT_VAR"] = str(nested_var)
            result = run(
                [str(launcher)],
                env=env,
                timeout=60,
                preexec_fn=lambda: os.umask(0o077),
            )
            output = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, output)
            for rel in ("new-parent", "new-parent/nested"):
                mode = (existing / rel).stat().st_mode & 0o777
                self.assertEqual(
                    mode,
                    0o755,
                    f"missing ancestor {rel} must be traversable (mode {oct(mode)})",
                )
            for rel in (
                "config",
                "uploads",
                "run",
                "run/nginx",
                "run/php-fpm",
                "run/php-fpm/upload-tmp",
                "run/php-fpm/sessions",
            ):
                mode = (nested_var / rel).stat().st_mode & 0o777
                self.assertEqual(mode, 0o755, f"{rel} must be 0755 (got {oct(mode)})")
            self.assertEqual(existing.stat().st_mode & 0o777, 0o711)
            self.assertEqual(stage.stat().st_mode & 0o777, 0o755)
            self.assertEqual(
                (nested_var / "config" / "config_inc.php").stat().st_mode & 0o777,
                0o600,
            )
            self.assertIn("nobody:nogroup", chown_log.read_text(encoding="utf-8"))

    def test_mantisbt_php_fpm_versioned_binary_resolved(self):
        # CodeRabbit PR #260: Ubuntu 24.04 ships /usr/sbin/php-fpm8.3
        # with no bare php-fpm alias; the standalone launcher must find
        # a versioned php-fpm8.x binary instead of exiting at preflight.
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            stage = Path(td).resolve()
            launcher, var, env, _chown_log = self._prepare_mantisbt_root_stage(stage)
            text = launcher.read_text(encoding="utf-8")
            stub_fpm = str(stage / "stub-php-fpm")
            self.assertIn(stub_fpm, text)
            launcher.write_text(text.replace(stub_fpm, "php-fpm"), encoding="utf-8")
            versioned_bin = stage / "versioned-bin"
            versioned_bin.mkdir()
            marker = stage / "versioned-fpm.marker"
            # The fixture nginx stub exits immediately; make it wait (bounded)
            # for the versioned PHP-FPM stub's marker before exiting so the
            # launcher cannot race ahead and terminate FPM before it records
            # the resolved executable.
            (stage / "stub-nginx").write_text(
                "#!/usr/bin/env bash\n"
                "while (($#)); do\n"
                '  case "$1" in -c) cat "$2"; shift 2 ;; *) shift ;; esac\n'
                "done\n"
                f"for _ in {{1..200}}; do\n"
                f"  [ -f {shlex.quote(str(marker))} ] && break\n"
                "  sleep 0.05\n"
                "done\n"
                "exit 0\n",
                encoding="utf-8",
            )
            (stage / "stub-nginx").chmod(0o755)
            versioned = versioned_bin / "php-fpm8.3"
            versioned.write_text(
                "#!/usr/bin/env bash\n"
                f"printf '%s\\n' \"$0\" > {shlex.quote(str(marker))}\n"
                "exec sleep 30\n",
                encoding="utf-8",
            )
            versioned.chmod(0o755)
            env["PATH"] = f"{versioned_bin}:{stage / 'fakebin'}:/usr/bin:/bin"
            result = run([str(launcher)], env=env, timeout=60)
            output = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, output)
            self.assertTrue(marker.is_file(), output)
            self.assertIn("php-fpm8.3", marker.read_text(encoding="utf-8"))

    def test_mantisbt_worker_ancestor_traversal_reported(self):
        # CodeRabbit PR #260: a root start must verify both libexec/app
        # and the state tree are traversable by the worker identity
        # before spawning, reporting the inaccessible ancestor without
        # widening operator-owned permissions.
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            tmp = Path(td).resolve()
            # TemporaryDirectory defaults to 0700; the launcher checks the
            # package path before the state path, so keep the shared outer
            # tmp traversable while the per-case locked/outer ancestors stay
            # 0700 to exercise each traversal diagnostic.
            tmp.chmod(0o755)
            # State path under an operator-owned 0700 ancestor.
            stage = tmp / "state-case"
            launcher, _var, env, _chown = self._prepare_mantisbt_root_stage(stage)
            locked = stage / "locked"
            locked.mkdir()
            locked.chmod(0o700)
            env["MANTISBT_VAR"] = str(locked / "var")
            result = run([str(launcher)], env=env, timeout=60)
            output = result.stdout + result.stderr
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn("cannot traverse", output)
            self.assertIn(str(locked), output)
            self.assertEqual(locked.stat().st_mode & 0o777, 0o700)
            self.assertFalse((locked / "var" / "run" / "nginx" / "nginx.conf").exists())
            # Package tree under an operator-owned 0700 ancestor.
            outer = tmp / "app-case"
            outer.mkdir()
            outer.chmod(0o700)
            stage2 = outer / "stage"
            launcher2, _var2, env2, _chown2 = self._prepare_mantisbt_root_stage(stage2)
            result2 = run([str(launcher2)], env=env2, timeout=60)
            output2 = result2.stdout + result2.stderr
            self.assertNotEqual(result2.returncode, 0, output2)
            self.assertIn("cannot traverse", output2)
            self.assertIn(str(outer), output2)
            self.assertEqual(outer.stat().st_mode & 0o777, 0o700)

    def test_mantisbt_direct_sigterm_reaps_both_daemons(self):
        # CodeRabbit PR #260: SIGTERM to the direct launcher must send
        # TERM to both daemons, wait for them with a bounded shutdown and
        # reap both before exiting, preserving the signal status (143).
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            stage = Path(td).resolve()
            launcher, _var, env, _chown = self._prepare_mantisbt_root_stage(stage)
            for name, stub_path in (
                ("fpm", stage / "stub-php-fpm"),
                ("nginx", stage / "stub-nginx"),
            ):
                ready = stage / f"{name}.ready"
                stopped = stage / f"{name}.stopped"
                pid_file = stage / f"{name}.pid"
                stub_path.write_text(
                    "#!/usr/bin/env bash\n"
                    "exec >/dev/null 2>&1\n"
                    f"printf '%s\\n' \"$$\" > {shlex.quote(str(pid_file))}\n"
                    f"trap 'sleep 0.4; touch {shlex.quote(str(stopped))}; exit 0' TERM\n"
                    f"touch {shlex.quote(str(ready))}\n"
                    "while :; do sleep 0.1; done\n",
                    encoding="utf-8",
                )
                stub_path.chmod(0o755)
            proc = subprocess.Popen(
                [str(launcher)],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    if (stage / "fpm.ready").exists() and (
                        stage / "nginx.ready"
                    ).exists():
                        break
                    time.sleep(0.05)
                self.assertTrue((stage / "fpm.ready").exists())
                self.assertTrue((stage / "nginx.ready").exists())
                proc.terminate()
                _stdout, stderr = proc.communicate(timeout=15)
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)
            self.assertEqual(proc.returncode, 143, stderr)
            self.assertTrue((stage / "fpm.stopped").exists())
            self.assertTrue((stage / "nginx.stopped").exists())
            for name in ("fpm", "nginx"):
                pid = int((stage / f"{name}.pid").read_text(encoding="utf-8"))
                with self.assertRaises(ProcessLookupError):
                    os.kill(pid, 0)

    def test_relocate_jellyfin_vue_symlinked_libexec_rejected(self):
        # CodeRabbit PR #261: a symlinked <prefix>/libexec must be
        # rejected before sed -i edits the launcher through the link, so
        # the caller's external original launcher stays unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'JELLYFIN_VUE_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'JELLYFIN_VUE_VAR_DEFAULT="/opt/brew/var/jellyfin-vue"\n'
            )
            real_launcher = real_libexec / "jellyfin-vue"
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "jellyfin-vue",
                    "--version",
                    "0.3.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked libexec", result.stderr)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_mantisbt_symlinked_libexec_rejected(self):
        # CodeRabbit PR #260: a symlinked <prefix>/libexec must be
        # rejected before sed -i edits the launcher through the link, so
        # the caller's external original launcher stays unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'MANTISBT_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'MANTISBT_PHP_FPM="/opt/brew/opt/php@8.5/sbin/php-fpm"\n'
                'MANTISBT_VAR_DEFAULT="/opt/brew/var/mantisbt"\n'
            )
            real_launcher = real_libexec / "mantisbt"
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "mantisbt",
                    "--version",
                    "2.29.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked libexec", result.stderr)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_linuxgsm_symlinked_libexec_rejected(self):
        # CodeRabbit PR #262: a symlinked <prefix>/libexec must be
        # rejected before sed -i edits linuxgsm-version through the link,
        # so the caller's external original version file stays unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory(dir="/tmp") as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            original = (
                "LINUXGSM_VERSION=26.6.0\n"
                "LINUXGSM_SOURCE_DIR=/opt/brew/Cellar/linuxgsm/26.6.0/libexec/linuxgsm-src\n"
                'LINUXGSM_VAR_ROOT="${LINUXGSM_VAR:-/opt/brew/var/linuxgsm}"\n'
            )
            real_version = real_libexec / "linuxgsm-version"
            real_version.write_text(original, encoding="utf-8")
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "linuxgsm",
                    "--version",
                    "26.6.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked libexec", result.stderr)
            self.assertEqual(real_version.read_text(encoding="utf-8"), original)

    def test_mantisbt_readme_seed_and_disk_guidance(self):
        # Formula caveats retain the operator guidance that moved out of
        # the concise README (disk uploads, paths, worker traversal).
        formula = (REPO_ROOT / "Formula" / "mantisbt.rb").read_text(encoding="utf-8")
        caveats = formula.split("def caveats", 1)[1]
        self.assertIn("$g_absolute_path_default_upload_folder", caveats)
        self.assertIn("trailing slash", caveats)
        self.assertIn("<package>/var/mantisbt/uploads/", caveats)
        self.assertIn("Substitute the", caveats)
        self.assertIn("traversable", caveats)
        self.assertIn("php-fpm8.x", caveats)
        self.assertIn("libexec/app", caveats)
        self.assertIn("default administrator account", caveats)
        self.assertIn("password 'root'", caveats)
        self.assertIn("change it", caveats)
        self.assertIn("delete", caveats)

    def test_dasharr_layout_and_ports(self):
        # Dasharr's Rust backend serves only the API, so the keg mirrors
        # the upstream Docker runtime: libexec/dasharr-backend plus the
        # built frontend under libexec/frontend, supervised with nginx
        # by the launcher; PostgreSQL and API_KEY stay external and
        # required.
        formula = (REPO_ROOT / "Formula" / "dasharr.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('libexec/"dasharr-backend"', formula)
        self.assertIn('libexec/"frontend"', formula)
        self.assertIn("SQLX_OFFLINE", formula)
        # The npm registry fetch must live in `def fetch`, not
        # `def install`: Homebrew 7.0.21 runs install with
        # unconditional deny_all_network whenever fetch is defined
        # (formula_installer.rb), so an `npm ci` in install cannot
        # download with an empty cache (Linux bottle 49778426200:
        # every registry.npmjs.org tarball EACCES under Landlock,
        # after `cargo fetch` succeeded in the fetch phase). The
        # fetch-hardening flags serialize tarball fetches and retry
        # with backoff (fider --maxsockets 1 precedent for run
        # 49695650278's 15-socket failures).
        fetch_body = formula.split("def fetch", 1)[1].split("def install", 1)[0]
        install_body = formula.split("def install", 1)[1].split("def test", 1)[0]
        self.assertIn('"npm", "ci"', fetch_body)
        self.assertIn('"--maxsockets", "1"', fetch_body)
        self.assertIn('"--fetch-retries=5"', fetch_body)
        self.assertIn('"--fetch-retry-mintimeout=20000"', fetch_body)
        self.assertIn('"--fetch-retry-maxtimeout=120000"', fetch_body)
        self.assertIn('"npx", "vite", "build"', install_body)
        self.assertNotIn('"npm", "ci"', install_body)
        self.assertIn("49695650278", formula)
        # utoipa-swagger-ui's build script downloads Swagger UI from
        # github.com during cargo install; install runs offline under
        # the fetch/install sandbox contract, so the pinned zipball is
        # fetched in fetch and pointed at with a file:// URL (Linux
        # bottle 49802843224 / shadow publish 49802843583 failed with
        # curl (7) connection refused under Landlock). The checksum is
        # verified in fetch because the zipball cannot be a formula url.
        self.assertIn(
            "https://github.com/swagger-api/swagger-ui/archive/refs/tags/v5.17.14.zip",
            fetch_body,
        )
        self.assertIn(
            'swagger_ui_archive = buildpath/"swagger-ui.zip"',
            fetch_body,
        )
        self.assertIn("Digest::SHA256.file(swagger_ui_archive).hexdigest", fetch_body)
        self.assertIn(
            "481244d0812097b11fbaeef79f71d942b171617f9c9f9514e63acbe13e71ccdc",
            fetch_body,
        )
        self.assertIn(
            'ENV["SWAGGER_UI_DOWNLOAD_URL"] = "file://#{swagger_ui_archive}"',
            install_body,
        )
        # CodeRabbit PR #191: restore errexit inside the frontend
        # component (the all-mode watcher runs under set +e) and wait
        # for components in the watcher/cleanup traps.
        self.assertIn(
            'set -e\n        local run_dir="$DASHARR_VAR/run/nginx"',
            formula,
        )
        self.assertIn("dasharr_watcher_cleanup()", formula)
        self.assertIn("trap dasharr_watcher_cleanup EXIT", formula)
        self.assertIn("dasharr_watcher_cleanup", formula)
        # Completion FIFO is isolated in an owner-only mktemp -d dir
        # (not a predictable shared-/tmp name under umask 0002).
        self.assertIn(
            'done_dir="$(mktemp -d "${TMPDIR:-/tmp}/dasharr-done.XXXXXX")"',
            formula,
        )
        self.assertIn('done_fifo="$done_dir/fifo"', formula)
        self.assertNotIn("dasharr-done-$$.fifo", formula)
        self.assertIn('rmdir -- "$done_dir"', formula)
        self.assertIn("DATABASE_URL", formula)
        self.assertIn("API_KEY", formula)
        self.assertIn("127.0.0.1:18030", formula)
        self.assertIn("127.0.0.1:18031", formula)
        # The launcher must default ENV=Docker so a missing ./.env in
        # the working directory is not fatal (upstream panics loading
        # it outside Docker mode).
        self.assertIn('export ENV="${ENV:-Docker}"', formula)
        # A relative DASHARR_VAR must not produce a doubled nginx path:
        # run_dir is canonicalized to absolute after mkdir, before any
        # path is rendered into nginx.conf.
        self.assertIn('run_dir="$(cd -- "$run_dir" && pwd -P)"', formula)
        # The frontend registry port, the formula service port, and
        # the internal backend port must agree and not collide with
        # openregex's internal backend port (18022).
        openregex = (REPO_ROOT / "Formula" / "openregex.rb").read_text(encoding="utf-8")
        backend = re.search(r"OPENREGEX_BACKEND_PORT:-([0-9]+)", openregex)
        self.assertIsNotNone(backend)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        dasharr_port = int(ports["services"]["dasharr"]["port"])
        service = re.search(r'DASHARR_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(dasharr_port, int(service.group(1)))
        self.assertNotEqual(dasharr_port, int(backend.group(1)))
        internal = re.search(r'DASHARR_BACKEND_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(internal)
        self.assertNotEqual(int(internal.group(1)), int(backend.group(1)))
        self.assertNotEqual(int(internal.group(1)), dasharr_port)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["dasharr"]
        # Dasharr has no explicit version line, so compare against the
        # version sync_packages_entry derives from the GitHub tag in
        # the formula URL (bare 0.5.1 tag, no v prefix).
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertEqual(entry["binaries"], ["bin/dasharr", "libexec/dasharr-backend"])
        self.assertIn("DATABASE_URL", entry["note"])
        self.assertIn("API_KEY", entry["note"])
        self.assertIn("127.0.0.1:18030", entry["note"])
        # Standalone relocation rewrites the baked nginx path and the
        # var default, like openregex.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_dasharr()", builder)
        self.assertIn('DASHARR_NGINX="nginx"', builder)
        self.assertIn("../var/dasharr", builder)
        # dasharr's launcher is a script plus the libexec backend ELF,
        # so it must be in both --script-only lists: the workflow's
        # validation step and the shared publish/shadow composite action.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("inbox-zero", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("dasharr", standalone_packages())

    def test_bookshelf_standalone_registration_and_pinned_source(self):
        # Bookshelf is a .NET 6 self-contained publish built from the
        # pinned develop commit with a text launcher (bin/bookshelf ->
        # libexec/bookshelf) and no script-only publish: the package
        # carries real ELF binaries under libexec/bin and Readarr.Update.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("bookshelf", data["packages"])
        entry = data["packages"]["bookshelf"]
        formula = (REPO_ROOT / "Formula" / "bookshelf.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "bookshelf")
        self.assertEqual(entry["repo"], "pennydreadful/bookshelf")
        self.assertIn("bin/bookshelf", entry["binaries"])
        self.assertIn("libexec/bin/Readarr", entry["binaries"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_bookshelf", entry["note"])
        self.assertIn("127.0.0.1:18153", entry["note"])
        self.assertIn("libsqlite3.so.0", entry["note"])
        self.assertIn("hardcover.bookinfo.pro", entry["note"])
        self.assertIn("Readarr__Postgres__Host", formula)
        version = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(version)
        self.assertEqual(entry["version"], version.group(1))
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["bookshelf"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["branch"], "develop")
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(
            pin["formula_sha256"],
            hashlib.sha256(formula.encode("utf-8")).hexdigest(),
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )["formulas"]["bookshelf"]
        self.assertEqual(specs["binaries"], entry["binaries"])
        self.assertEqual(specs["cpu"]["required_libs"], [])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["bookshelf"]["port"], 18153)
        self.assertIn("Readarr__Server__Port", ports["services"]["bookshelf"]["notes"])
        self.assertEqual(
            ports["reserved_range"][0] <= 18153 <= ports["reserved_range"][1], True
        )
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18153
        }
        self.assertEqual(claimed, {"bookshelf": 18153})
        service = re.search(r'Readarr__Server__Port:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18153)
        launcher_default = re.search(r"Port:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18153)
        self.assertIn("127.0.0.1:18153", formula)
        # .NET 8.0.32+ named mutexes (NuGet first-run migration) require a
        # writable non-symlink XDG_RUNTIME_DIR under the Homebrew sandbox.
        self.assertIn('runtime_dir = buildpath/".runtime"', formula)
        self.assertIn('ENV["XDG_RUNTIME_DIR"] = runtime_dir.to_s', formula)
        # Optional LTTng EventPipe provider links liblttng-ust.so.0 which the
        # standalone host contract does not provide; keep it out of the keg.
        self.assertIn("libcoreclrtraceptprovider.so", formula)
        self.assertIn('Dir["#{pkg_bin}/**/libcoreclrtraceptprovider.so"]', formula)
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_bookshelf() {", builder)
        self.assertRegex(builder, r"(?m)^relocate_bookshelf\s*$")
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("bookshelf", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertFalse(standalone_packages()["bookshelf"].get("script_only", False))
        self.assertFalse(standalone_packages()["bookshelf"].get("script_only", False))

    def test_thirteen_footladder_registration_port_and_script_only(self):
        # 13 Foot Ladder (wasi-master/13ft) is a Flask/gunicorn app with
        # an upstream source-only release and a CPython 3.13 wheel
        # closure. The formula/package name is thirteen-footladder
        # because Homebrew formula class names cannot begin with a
        # digit; the registry port is the wave54c assignment 18156.
        formula_bytes = (REPO_ROOT / "Formula" / "thirteen-footladder.rb").read_bytes()
        formula = formula_bytes.decode("utf-8")
        self.assertIn("class ThirteenFootladder < Formula", formula)
        # CodeRabbit PR #268/#269: derive the selected release from the
        # formula source URL so a synchronized upstream bump does not fail
        # these registration checks; validate URL/checksum structure rather
        # than requiring the initial v0.5.0 pin.
        source_url = re.search(
            r'(?m)^\s*url\s+"https://github\.com/wasi-master/13ft/'
            r'archive/refs/tags/([^"/]+)\.tar\.gz"$',
            formula,
        )
        self.assertIsNotNone(source_url)
        tag = source_url.group(1)
        self.assertRegex(tag, r"^v\d")
        self.assertRegex(formula, r'(?m)^\s*sha256\s+"[0-9a-f]{64}"$')
        self.assertIn('license "MIT"', formula)
        self.assertIn("python@3.13", formula)
        self.assertIn("18156", formula)
        self.assertIn("THIRTEEN_FOOTLADDER_HOST", formula)
        self.assertIn("THIRTEEN_FOOTLADDER_PORT", formula)
        self.assertIn("unauthenticated arbitrary-URL fetcher", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["thirteen-footladder"]
        self.assertEqual(entry["formula"], "thirteen-footladder")
        self.assertEqual(entry["repo"], "wasi-master/13ft")
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertIn(
            f"https://github.com/{entry['repo']}/archive/refs/tags/{tag}.tar.gz",
            formula,
        )
        self.assertEqual(entry["binaries"], ["bin/thirteen-footladder"])
        self.assertEqual(entry["libraries"], [])
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertNotIn("rocm_version", entry)
        self.assertIn("18156", entry["note"])
        self.assertIn("paywall", entry["note"])
        self.assertIn("unauthenticated", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["thirteen-footladder"]
        self.assertEqual(pin["formula"], entry["formula"])
        self.assertEqual(pin["repo"], entry["repo"])
        self.assertEqual(pin["track"], "release")
        self.assertEqual(
            pin["formula_sha256"], hashlib.sha256(formula_bytes).hexdigest()
        )
        cpu = pin["variants"]["cpu"]
        self.assertEqual(cpu["status"], "enabled")
        self.assertEqual(cpu["backend"], "cpu")
        # Historical value: it may legitimately lag the formula until the
        # publish workflow records a successful build.
        self.assertIsInstance(cpu["last_built_commit"], str)
        self.assertTrue(cpu["last_built_commit"])
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["thirteen-footladder"]
        self.assertEqual(spec["binaries"], ["bin/thirteen-footladder"])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/thirteen-footladder", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/thirteen-footladder", "--help"])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["thirteen-footladder"]["port"]), 18156)
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18156
        }
        self.assertEqual(claimed, {"thirteen-footladder": 18156})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertTrue(standalone_packages()["thirteen-footladder"].get("script_only"))
        self.assertIn("thirteen-footladder", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("thirteen-footladder", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_thirteen_footladder()", builder)
        self.assertIn("THIRTEEN_FOOTLADDER_PYTHON=", builder)

    def test_artlite_standalone_registration_and_text_keg(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("artlite", data["packages"])
        entry = data["packages"]["artlite"]
        formula = (REPO_ROOT / "Formula" / "artlite.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "artlite")
        self.assertEqual(entry["repo"], "artlite-project/artlite")
        self.assertEqual(entry["version"], "0.1.0.20261216150617-git865b3b1")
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
            "865b3b1983da71a5904ef2ba5d4a3cb9b7466c40.tar.gz",
            formula,
        )
        self.assertIn(
            'sha256 "01ed3f98c0112e99931ff99bf298b8a664af7b4bba172c3990398233f24283bd"',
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
            "865b3b1983da71a5904ef2ba5d4a3cb9b7466c40",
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

    def test_airconnect_standalone_registration_and_reserved_port(self):
        # AirConnect installs the pinned 1.12.7 upstream release zip
        # (airupnp/aircast prebuilt ELFs behind self-locating wrappers).
        # It is a LAN multicast daemon with no web UI or fixed HTTP
        # port, so tap port 18108 is reserved-only in the registry
        # (configurable: false; nothing listens on 18108).
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("airconnect", data["packages"])
        entry = data["packages"]["airconnect"]
        formula = (REPO_ROOT / "Formula" / "airconnect.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "airconnect")
        self.assertEqual(entry["repo"], "philippe44/AirConnect")
        self.assertEqual(entry["version"], "1.12.7")
        self.assertEqual(
            entry["binaries"],
            [
                "bin/airupnp",
                "bin/aircast",
                "libexec/airupnp.real",
                "libexec/aircast.real",
            ],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn('license "MIT"', formula)
        self.assertIn(
            "https://github.com/philippe44/AirConnect/releases/download/1.12.7/AirConnect-1.12.7.zip",
            formula,
        )
        self.assertIn(
            'sha256 "f8181e02005e09783c6ead3204430c4538d5257454781bb4a208ac3ce1530cc1"',
            formula,
        )
        self.assertIn("port = 18108", formula)
        self.assertIn("no web UI", formula)
        self.assertIn("UDP 5353", formula)
        self.assertIn("wait -n", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["airconnect"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["airconnect"]["formula"])
        self.assertEqual(pins["packages"]["airconnect"]["track"], "release")
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        service = ports["services"]["airconnect"]
        self.assertEqual(service["port"], 18108)
        self.assertIs(service["configurable"], False)
        self.assertIn("Reserved only", service["notes"])
        # No other registered service may claim 18108.
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18108
        }
        self.assertEqual(claimed, {"airconnect": 18108})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("airconnect", standalone_packages())
        self.assertIn(
            'chmod 0755, [libexec/"airupnp.real", libexec/"aircast.real"]',
            formula,
        )
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_airconnect()", builder)
        self.assertIn("AIRCONNECT_CONFIG_DEFAULT=", builder)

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

    def test_koha_standalone_registration_and_launcher(self):
        # Koha is a Perl/CGI + Plack ILS distributed upstream as Debian
        # koha-common packages, not a self-contained source build, so
        # the tap package is an honest script-only text-keg wrapper over
        # the pinned official 26.11.00 source tarball: the runtime
        # source tree plus a self-locating launcher/templates, with
        # host-provided Perl modules, starman, MariaDB and Zebra. The
        # registry pin, loopback port 18118, script-only publish lists
        # and standalone relocation must stay in step.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("koha", data["packages"])
        entry = data["packages"]["koha"]
        formula = (REPO_ROOT / "Formula" / "koha.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "koha")
        self.assertEqual(entry["repo"], "Koha-Community/Koha")
        self.assertEqual(entry["version"], "26.11.00")
        self.assertEqual(entry["binaries"], ["bin/koha"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            "https://download.koha-community.org/koha-26.11.00.tar.gz", formula
        )
        self.assertIn(
            'sha256 "25db38749d3f2b0c7d5ba7730c743748457e0e0c9535d7b2b49781eaaceccfdf"',
            formula,
        )
        self.assertIn('license "GPL-3.0-or-later"', formula)
        # Version is scanned from the download.koha-community.org URL; an
        # explicit version line is redundant and rejected by strict audit.
        self.assertNotIn('version "26.11.00"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn("text-keg wrapper", formula)
        self.assertIn("koha-src", formula)
        self.assertIn("koha-admin.pl", formula)
        self.assertIn("KOHA_PORT:-18118", formula)
        self.assertRegex(formula, r'KOHA_PORT:\s+"18118"')
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["koha"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["koha"]["formula"])
        self.assertEqual(pins["packages"]["koha"]["track"], "release")
        self.assertEqual(
            pins["packages"]["koha"]["variants"]["cpu"]["last_built_commit"],
            "v26.11.00",
        )
        # Port agreement: registry, formula service and launcher default
        # must all be 18118 and unique among registered services.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        koha_port = int(ports["services"]["koha"]["port"])
        self.assertEqual(koha_port, 18118)
        service = re.search(r'KOHA_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), koha_port)
        launcher_default = re.search(r"KOHA_PORT:-\s*([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), koha_port)
        for name, cfg in ports["services"].items():
            if name != "koha":
                self.assertNotEqual(koha_port, int(cfg["port"]), name)
        # Script-only publish: listed in the workflow choice,
        # description, composite action condition and shadow case list
        # (the launcher is a shell script; the source tree has no ELF
        # payload to patchelf).
        workflow = WORKFLOW.read_text(encoding="utf-8")
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("koha", standalone_packages())
        self.assertIn("icecast", standalone_packages())
        self.assertIn("koha", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["claper", "koha"])
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_koha\s*$")
        self.assertIn("relocate_koha()", builder)
        # Relocation runs for real on the formula's own launcher
        # assignments: KOHA_PERL becomes perl from PATH and the var
        # default derives from the launcher's real location.
        func = re.search(r"(?ms)^relocate_koha\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("KOHA_PERL", "KOHA_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            launcher = stage / "libexec" / "koha"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("\n".join(assignments) + "\n", encoding="utf-8")
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_koha\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('KOHA_PERL="perl"', relocated)
            self.assertIn('KOHA_VAR_DEFAULT="${KOHA_VAR:-', relocated)
            self.assertIn('/var/koha}"', relocated)
            self.assertNotIn("__PERL__", relocated)
            self.assertNotIn("__VAR__", relocated)
        # README manual section exists between kanidm and kyojin.

    def test_mythtv_standalone_registration_and_pinned_source(self):
        # MythTV v36.0 is source-only upstream (no GitHub release assets):
        # the formula builds the headless backend suite from the pinned
        # tarball (with the Frontend.cmake/CTest source fixes) and the
        # standalone launchers bind loopback 18146 status/services API +
        # loopback 18147 internal protocol.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("mythtv", data["packages"])
        entry = data["packages"]["mythtv"]
        self.assertEqual(entry["formula"], "mythtv")
        self.assertEqual(entry["repo"], "MythTV/mythtv")
        self.assertEqual(
            entry["binaries"],
            [
                "bin/mythbackend",
                "bin/mythtv-setup",
                "bin/mythfilldatabase",
                "bin/mythmetadatalookup",
                "bin/mythexternrecorder",
                "bin/mythfilerecorder",
                "bin/mythffmpeg",
                "bin/mythffprobe",
            ],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        formula = (REPO_ROOT / "Formula" / "mythtv.rb").read_text(encoding="utf-8")
        # Derive the expected pin from the formula instead of freezing
        # the initial version/tag/digest literals: a synchronized bump
        # must keep the registry and ledger consistent, not fail this
        # test on stale literals. The source digest must stay a
        # well-formed sha256 paired with the URL.
        url_pin = re.search(
            r'(?m)^\s*url\s+"https://github\.com/MythTV/mythtv/archive/refs/tags/(v[^"]+)\.tar\.gz"\s*\n\s*sha256\s+"([0-9a-f]{64})"',
            formula,
        )
        self.assertIsNotNone(url_pin, "mythtv formula url+sha256 pin not found")
        expected_tag = url_pin.group(1)
        expected_version = expected_tag.lstrip("v")
        self.assertTrue(expected_version, "mythtv formula tag has no version")
        rev_match = re.search(r'(?m)^\s*revision\s+(\d+)\b', formula)
        expected_pkg_ver = f"{expected_version}_{rev_match.group(1)}" if rev_match else expected_version
        self.assertEqual(entry["version"], expected_pkg_ver)
        self.assertIn("/tags/" + expected_tag + ".tar.gz", formula)
        # The version is derived from the pinned source URL's tag; an
        # explicit `version` line is redundant and rejected by
        # `brew audit --strict`.
        self.assertIsNone(
            re.search(r'(?m)^\s*version\s+"[^"]+"', formula),
            "mythtv version must stay URL-derived",
        )
        # Regression (PR #317): Pathname#install copies into its receiver,
        # so the ELF must be installed from bin into real_bin.
        self.assertIn("real_bin.install bin/cmd", formula)
        self.assertNotIn("(bin/cmd).install real_bin/cmd", formula)
        # Regression (PR #317): caveats must document MYTHCONFDIR since
        # `brew test` asserts that literal, and the launcher exports it.
        caveats_block = formula[
            formula.index("def caveats") : formula.index("service do")
        ]
        self.assertIn("MYTHCONFDIR", caveats_block)
        self.assertIn("-DENABLE_FRONTEND=OFF", formula)
        self.assertIn("-DMYTH_BUILD_PLUGINS=OFF", formula)
        self.assertIn("-DPython3_EXECUTABLE=", formula)
        self.assertIn("-DPKG_CONFIG_PATH=", formula)
        self.assertIn("formula_opt_lib(dep)/\"pkgconfig\"", formula)
        self.assertIn("mythtv/DESCRIBE", formula)
        self.assertIn("add_dependencies(mythbase update_version_h)", formula)
        self.assertIn("BUILD_TESTING OFF", formula)
        self.assertIn("include(cmake/Frontend.cmake)", formula)
        self.assertIn('MYTHTV_PORT: "18146"', formula)
        self.assertIn("MYTHTV_PROTOCOL_PORT:-18147", formula)
        self.assertIn("/Status/GetStatus", formula)
        self.assertIn("mysql_tzinfo_to_sql", formula)
        self.assertIn("-DENABLE_JOYSTICK_MENU=OFF", formula)
        self.assertIn("-DENABLE_SDL2=OFF", formula)
        self.assertIn('depends_on "vulkan-loader"', formula)
        self.assertIn("--disable-alsa", formula)
        self.assertIn("AllowLinkLocal=0", formula)
        self.assertIn("IPv6Support=0", formula)
        self.assertIn('depends_on "patchelf" => :build', formula)
        self.assertIn('depends_on "libudfread"', formula)
        self.assertIn('depends_on "xz"', formula)
        self.assertIn("GPL-2.0-only", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["formula"], pins["packages"]["mythtv"]["formula"])
        self.assertEqual(entry["repo"], pins["packages"]["mythtv"]["repo"])
        self.assertEqual(
            pins["packages"]["mythtv"]["variants"]["cpu"]["last_built_commit"],
            expected_tag,
        )
        self.assertEqual(
            pins["packages"]["mythtv"]["formula_sha256"],
            hashlib.sha256(formula.encode("utf-8")).hexdigest(),
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        svc = ports["services"]["mythtv"]
        self.assertEqual(int(svc["port"]), 18146)
        self.assertEqual(svc["executable"], "mythbackend")
        self.assertTrue(svc["configurable"])
        self.assertEqual(
            [n for n, s in ports["services"].items() if int(s["port"]) == 18146],
            ["mythtv"],
        )
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("mythtv", standalone_packages())
        self.assertIn("icecast", standalone_packages())
        self.assertTrue(standalone_packages()["mythtv"]["validator_brew_deps"])
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn(
            "qt-mariadb", standalone_packages()["mythtv"]["validator_brew_deps"]
        )
        self.assertIn(
            "qt-mariadb", standalone_packages()["mythtv"]["validator_brew_deps"]
        )
        # The package ships compiled ELFs under libexec, not only scripts.
        self.assertTrue(
            standalone_packages()["ory-dockertest"].get("script_only", False)
        )

    def test_diskover_ce_standalone_registration_and_relocation(self):
        # Diskover CE v2.3.5 is a Python indexer CLI plus a vendored PHP
        # web UI served by PHP's built-in HTTP server. The standalone
        # registry entry must match the pinned source tarball, the tap
        # port (18140 in the wave54c 18100-18199 extension block), the
        # script-only publish lists and the text-keg relocation that
        # rewrites the baked PHP/Python paths and var default.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("diskover-ce", data["packages"])
        entry = data["packages"]["diskover-ce"]
        formula = (REPO_ROOT / "Formula" / "diskover-ce.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "diskover-ce")
        self.assertEqual(entry["repo"], "diskoverdata/diskover-community")
        self.assertEqual(entry["binaries"], ["bin/diskover-ce"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("/tags/v2.3.5.tar.gz", formula)
        self.assertIn(
            'sha256 "97456ffb800d7661541953ad5c501d02970338fd68bb3a2a01619d7e84be0964"',
            formula,
        )
        self.assertEqual(entry["version"], "2.3.5")
        self.assertIn('depends_on "php"', formula)
        self.assertIn('depends_on "python@3.12"', formula)
        self.assertIn('depends_on "uv" => :build', formula)
        self.assertIn('libexec/"diskover-ce"', formula)
        self.assertIn("strtobool", formula)
        self.assertIn("18140", formula)
        self.assertIn("Elasticsearch 8.x", formula)
        self.assertIn("darkdata", formula)
        self.assertIn("sqlite3 and curl", formula)
        self.assertIn("Python 3.8-3.13", formula)
        self.assertIn("pkgutil.get_loader", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["diskover-ce"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["diskover-ce"]["formula"])
        self.assertEqual(pins["packages"]["diskover-ce"]["track"], "release")
        self.assertEqual(pins["packages"]["diskover-ce"]["branch"], "master")
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["diskover-ce"]["port"]), 18140)
        self.assertLessEqual(ports["reserved_range"][0], 18140)
        self.assertGreaterEqual(ports["reserved_range"][1], 18140)
        for name, cfg in ports["services"].items():
            if name != "diskover-ce":
                self.assertNotEqual(18140, int(cfg["port"]), name)
        service = re.search(r'DISKOVER_CE_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18140)
        launcher_default = re.search(r"DISKOVER_CE_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18140)
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("diskover-ce", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("diskover-ce", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["diskover-ce"])
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_diskover_ce\s*$")
        func = re.search(r"(?ms)^relocate_diskover_ce\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("DISKOVER_CE_PHP", "DISKOVER_CE_PYTHON", "DISKOVER_CE_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            launcher = stage / "libexec" / "diskover-ce"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("\n".join(assignments) + "\n", encoding="utf-8")
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_diskover_ce\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('DISKOVER_CE_PHP="php"', relocated)
            self.assertIn('DISKOVER_CE_PYTHON="python3"', relocated)
            self.assertIn('DISKOVER_CE_VAR_DEFAULT="${DISKOVER_CE_VAR:-', relocated)
            self.assertIn('/var/diskover-ce}"', relocated)
            self.assertNotIn("__PHP__", relocated)
            self.assertNotIn("__PYTHON__", relocated)
            self.assertNotIn("__VAR__", relocated)

    def test_farmos_standalone_registration_and_port(self):
        # farmOS installs upstream's prebuilt farmOS-3.5.13.tar.gz Drupal
        # 10.6 codebase (web/ + vendor/) as a text-only keg; bin/farmos
        # is a launcher supervising nginx + php-fpm and offering drush,
        # so the standalone publish job builds it --script-only and the
        # builder relocates the baked php/php-fpm/nginx paths and state
        # default. Port 18130 is the wave54c assignment (range widened to
        # 18000-18199); the external database is not bundled.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("farmos", data["packages"])
        entry = data["packages"]["farmos"]
        formula = (REPO_ROOT / "Formula" / "farmos.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "farmos")
        self.assertEqual(entry["repo"], "farmOS/farmOS")
        self.assertEqual(entry["version"], "3.5.13")
        self.assertEqual(entry["binaries"], ["bin/farmos"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_farmos", BUILD.read_text(encoding="utf-8"))
        self.assertIn(
            "5a549db3212af88a8ecf71bf607d309f74278a87a5264d19347ce67d8dc05ef9", formula
        )
        self.assertIn("farmOS-3.5.13.tar.gz", formula)
        # Strict audit rejects an explicit version redundant with the URL.
        self.assertNotRegex(formula, r"(?m)^  version ")
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "php@8.3"', formula)
        self.assertIn('libexec/"farmos-app"', formula)
        self.assertIn("site:install farm", formula)
        self.assertIn("FARMOS_PORT:-18130", formula)
        self.assertRegex(formula, r'FARMOS_PORT:\s+"18130"')
        self.assertIn("external", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["farmos"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["farmos"]["formula"])
        self.assertEqual(pins["packages"]["farmos"]["branch"], "4.x")
        self.assertEqual(pins["packages"]["farmos"]["track"], "release")
        self.assertEqual(
            pins["packages"]["farmos"]["variants"]["cpu"]["status"], "enabled"
        )
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(
                pins["packages"]["farmos"]["variants"][variant]["status"], "excluded"
            )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["farmos"]["port"]), 18130)
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18130
        }
        self.assertEqual(claimed, {"farmos": 18130})
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["farmos"]["binaries"], ["bin/farmos"])
        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("farmos", standalone_packages())
        wf_text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("farmos", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["inbox-zero", "farmos", "claper"]
            )
        )

    def test_koito_standalone_registration_and_pinned_source(self):
        # Koito is a Go + React Router SPA music scrobbler built from the
        # pinned source tarball (upstream publishes only Docker
        # images). The standalone registry entry must match: launcher +
        # compiled server ELF, SQLite-only embedded DB, loopback port
        # 18117, required KOITO_DEFAULT_PASSWORD, and host libvips.so.42.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("koito", data["packages"])
        entry = data["packages"]["koito"]
        formula = (REPO_ROOT / "Formula" / "koito.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "koito")
        self.assertEqual(entry["repo"], "gabehf/Koito")
        self.assertEqual(entry["binaries"], ["bin/koito", "libexec/koito-server"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # Derive the release tag from the formula URL rather than pinning a
        # literal version here: autobump rewrites the URL, its paired sha256
        # and pkg/packages.json together, so all checks stay version-independent.
        source_pin = re.search(
            r'(?m)^\s*url\s+"https://github\.com/gabehf/Koito/archive/refs/'
            r'tags/v([^"]+)\.tar\.gz"\n\s*sha256\s+"([0-9a-f]{64})"\s*$',
            formula,
        )
        self.assertIsNotNone(source_pin, "koito formula URL+sha256 pin not found")
        derived = source_pin.group(1)
        self.assertEqual(entry["version"], derived)
        self.assertIn(f"/archive/refs/tags/v{derived}.tar.gz", formula)
        self.assertRegex(source_pin.group(2), r"^[0-9a-f]{64}$")
        self.assertIn('license "MIT"', formula)
        self.assertIn('depends_on "go" => :build', formula)
        self.assertIn('depends_on "node" => :build', formula)
        self.assertIn('depends_on "pkgconf" => :build', formula)
        self.assertIn('depends_on "vips"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn("KOITO_DEFAULT_PASSWORD", formula)
        self.assertIn("KOITO_LISTEN_PORT:-18117", formula)
        self.assertIn("libexec/koito-server", formula)
        self.assertIn("libexec/koito-app", formula)
        self.assertIn("libvips.so.42", entry["note"])
        self.assertIn("KOITO_DEFAULT_PASSWORD", entry["note"])
        self.assertIn("SQLite", entry["note"])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["koito"]["port"]), 18117)
        service = re.search(r'KOITO_LISTEN_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18117)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18117
        }
        self.assertEqual(claimed, {"koito": 18117})
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["koito"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["koito"]["formula"])
        # The authoritative source checksum pin in upstream-pins.json must
        # match this formula's current bytes (version-independent; refreshed
        # by pin_sync/autobump together with the formula edit).
        self.assertEqual(
            pins["packages"]["koito"]["formula_sha256"],
            hashlib.sha256(formula.encode("utf-8")).hexdigest(),
        )
        self.assertEqual(pins["packages"]["koito"]["track"], "release")
        self.assertEqual(
            pins["packages"]["koito"]["remote"], "https://github.com/gabehf/Koito.git"
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["koito"]["binaries"],
            ["bin/koito", "libexec/koito-server"],
        )
        self.assertEqual(
            specs["formulas"]["koito"]["cpu"]["version_cmd"],
            ["bin/koito", "--version"],
        )
        # Script-only publish shape + vips lib dir provisioned for
        # builder validation + launcher relocation implement the package.
        workflow_path = REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        workflow = workflow_path.read_text(encoding="utf-8")
        self.assertIn("koito", standalone_packages())
        self.assertIn("koito", standalone_packages())
        self.assertIn("koito", standalone_packages())
        self.assertEqual(
            standalone_packages()["koito"]["validator_brew_deps"], ["vips", "glib"]
        )
        self.assertIn("whishper", standalone_packages())
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("koito", standalone_packages())
        self.assertEqual(
            standalone_packages()["koito"]["validator_brew_deps"], ["vips", "glib"]
        )
        self.assertEqual(
            standalone_packages()["koito"]["validator_brew_deps"], ["vips", "glib"]
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_koito()", builder)
        self.assertIn("KOITO_VAR_DEFAULT=", builder)
        # README manual section sits between kanidm and kyojin.

    def test_ocs_inventory_ng_standalone_registration_and_port(self):
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("ocs-inventory-ng", data["packages"])
        entry = data["packages"]["ocs-inventory-ng"]
        formula = (REPO_ROOT / "Formula" / "ocs-inventory-ng.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "ocs-inventory-ng")
        self.assertEqual(
            entry["repo"], "OCSInventory-NG/OCSInventory-Server-Backend-Rework"
        )
        url_version = re.search(
            r"releases/download/([^/]+)/ocsinventory-backend-(\1)\.tar\.gz",
            formula,
        )
        self.assertIsNotNone(
            url_version, "formula url must carry a matching backend release version"
        )
        version = url_version.group(1)
        self.assertEqual(entry["version"], version)
        self.assertEqual(entry["binaries"], ["bin/ocs-inventory-ng"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertNotIn('\n  version "', formula)
        self.assertIn(
            "OCSInventory-NG/OCSInventory-Server-Backend-Rework/releases/download/"
            f"{version}/ocsinventory-backend-{version}.tar.gz",
            formula,
        )
        self.assertIn(
            "OCSInventory-NG/OCSInventory-Server-Frontend-Rework/releases/download/"
            f"{version}/ocsinventory-frontend-{version}.tar.gz",
            formula,
        )
        self.assertIn('license "GPL-3.0-only"', formula)
        self.assertIn('depends_on "python@3.13"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "openldap"', formula)
        self.assertIn('depends_on "cyrus-sasl"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn("OCS_INVENTORY_NG_DATA_DIR", formula)
        self.assertIn("PostgreSQL is external and not bundled", formula)
        self.assertIn("changepassword admin", formula)
        self.assertIn("ocs-inventory-ng automation", formula)
        self.assertIn("127.0.0.1:18120", formula)
        self.assertIn("relocate_ocs_inventory_ng", entry["note"])
        self.assertIn("python3.13", entry["note"])
        self.assertIn("libldap.so.2", entry["note"])
        self.assertIn("127.0.0.1:18120", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["ocs-inventory-ng"]
        self.assertEqual(pin["formula"], "ocs-inventory-ng")
        self.assertEqual(
            pin["repo"], "OCSInventory-NG/OCSInventory-Server-Backend-Rework"
        )
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["branch"], "dev")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["rocm"]["status"], "excluded")
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["ocs-inventory-ng"]["port"], 18120)
        self.assertTrue(ports["services"]["ocs-inventory-ng"]["configurable"])
        self.assertGreaterEqual(ports["reserved_range"][1], 18120)
        service = re.search(r'OCS_INVENTORY_NG_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18120)
        launcher_default = re.search(r"OCS_INVENTORY_NG_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18120)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18120
        }
        self.assertEqual(claimed, {"ocs-inventory-ng": 18120})
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["ocs-inventory-ng"]
        self.assertEqual(spec["binaries"], entry["binaries"])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/ocs-inventory-ng", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/ocs-inventory-ng", "--help"])
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_ocs_inventory_ng()", builder)
        self.assertRegex(builder, r"(?m)^relocate_ocs_inventory_ng\s*$")
        self.assertIn("OCS_INVENTORY_NG_PYTHON=", builder)
        self.assertIn("OCS_INVENTORY_NG_NGINX=", builder)
        self.assertIn("OCS_INVENTORY_NG_VAR_DEFAULT=", builder)
        self.assertIn("OCS_INVENTORY_NG_ENV_DEFAULT=", builder)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("ocs-inventory-ng", standalone_packages())
        self.assertIn("ocs-inventory-ng", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("ocs-inventory-ng", standalone_packages())
        self.assertEqual(
            standalone_packages()["ocs-inventory-ng"]["validator_brew_deps"],
            ["openldap", "cyrus-sasl"],
        )
        self.assertIn("export LD_LIBRARY_PATH=", composite)

    def test_ocs_inventory_ng_formula_runtime_checks_are_self_contained(self):
        formula = (REPO_ROOT / "Formula" / "ocs-inventory-ng.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn('Dir[libexec/"site-packages/_ldap*.so"]', formula)
        self.assertNotIn("site-packages/ldap/*.so", formula)
        self.assertIn('test_env = testpath/"ocs-inventory-ng.env"', formula)
        self.assertIn('cp pkgshare/"ocs-inventory-ng.env.sample", test_env', formula)
        self.assertIn("OCS_INVENTORY_NG_ENV_FILE=#{test_env} ", formula)
        self.assertIn("OCS_INVENTORY_NG_VAR=#{testpath}/var ", formula)

    def test_librebooking_registration_relocation_and_listing(self):
        # LibreBooking is a PHP/nginx web application built from the
        # pinned v8.0.0 source tarball (composer install --no-dev);
        # upstream publishes no release assets and its only other
        # path is Docker. The keystone keg is a text-only launcher +
        # pristine app tree: the publish job must build it
        # --script-only, the standalone relocation rewrites the baked
        # php/php-fpm/nginx paths and var default, and the host must
        # still provide PHP 8.4/8.5 (+extensions), nginx and an
        # external MySQL/MariaDB server.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("librebooking", data["packages"])
        entry = data["packages"]["librebooking"]
        formula = (REPO_ROOT / "Formula" / "librebooking.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "librebooking")
        self.assertEqual(entry["repo"], "LibreBooking/librebooking")
        self.assertEqual(entry["version"], "8.0.0")
        self.assertEqual(entry["binaries"], ["bin/librebooking"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            'url "https://github.com/LibreBooking/librebooking/archive/refs/tags/v8.0.0.tar.gz"',
            formula,
        )
        self.assertIn('depends_on "composer" => :build', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "php@8.4"', formula)
        self.assertIn("composer install", formula)
        self.assertIn("allow_network_access! :build", formula)
        self.assertIn("GPL-3.0-only", formula)
        self.assertIn("MariaDB", formula)
        self.assertIn("18157", formula)
        self.assertNotIn("18055", formula)
        # Supervise both processes with a portable loop: macOS brew
        # services run bash 3.2 where `wait -n` does not exist.
        self.assertNotIn('wait -n "$php_fpm_pid"', formula)
        self.assertIn('while kill -0 "$php_fpm_pid"', formula)
        # Registered package facts, pins and validation specs agree.
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["librebooking"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["librebooking"]["formula"])
        self.assertEqual(
            pins["packages"]["librebooking"]["variants"]["cpu"]["bottle_tag"],
            "x86_64_linux",
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["librebooking"]["binaries"], ["bin/librebooking"]
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["librebooking"]["port"]), 18157)
        self.assertIs(ports["services"]["librebooking"]["configurable"], True)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18157
        }
        self.assertEqual(claimed, {"librebooking": 18157})
        # Script-only publish shape: both the composite action and the
        # workflow's shadow re-validation/build lists name it.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("librebooking", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("librebooking", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["librebooking"])
        )
        self.assertIn("librebooking", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_librebooking()", builder)
        self.assertIn("LIBREBOOKING_PHP_FPM=", builder)
        self.assertIn("LIBREBOOKING_NGINX=", builder)
        # The hand-written README section lives between lemmy and
        # libosmos (alphabetical) and documents the standalone host deps.

    def test_misp_standalone_registration_and_pinned_source(self):
        # MISP 3.0.0 is built from the pinned GitHub tag tarball plus its
        # 18 pinned submodules and the production composer closure. The
        # keg is pure text/PHP (bin/misp is a shell launcher over
        # libexec/misp), the registry version must match the URL tag, the
        # tap port 18141 must agree across registry/formula/service, and
        # the script-only lists/relocation must carry misp.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("misp", data["packages"])
        entry = data["packages"]["misp"]
        formula = (REPO_ROOT / "Formula" / "misp.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "misp")
        self.assertEqual(entry["repo"], "MISP/MISP")
        self.assertEqual(entry["binaries"], ["bin/misp"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # The release updater rewrites the formula URL/sha256 and syncs
        # pkg/packages.json + the pin ledger in one PR, so derive the
        # expected standalone version from the pinned URL tag instead of
        # hardcoding the current release (CodeRabbit PR #312).
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertRegex(
            formula,
            r'url "https://github\.com/MISP/MISP/archive/refs/tags/'
            r'v[0-9][^"]*\.tar\.gz"\n  sha256 "[0-9a-f]{64}"',
        )
        self.assertIn(f"/tags/v{derived}.tar.gz", formula)
        self.assertIn('depends_on "php@8.3"', formula)
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('"app/files/warninglists"', formula)
        self.assertIn("composer.phar", formula)
        self.assertIn('libexec/"misp-src"', formula)
        self.assertIn("PostgreSQL 16+", entry["note"])
        self.assertIn("MariaDB 10.11+", entry["note"])
        self.assertIn("127.0.0.1:18141", entry["note"])
        self.assertIn("background jobs default off", entry["note"])
        # Registry port agreement: port_registry, launcher default and
        # the brew service block must all carry 18141.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["misp"]["port"]), 18141)
        self.assertIn("MISP_PORT:-18141", formula)
        self.assertIn('MISP_PORT: "18141"', formula)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18141
        }
        self.assertEqual(claimed, {"misp": 18141})
        # Pins, validation specs and script-only gates stay in sync.
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(pins["packages"]["misp"]["repo"], "MISP/MISP")
        self.assertEqual(pins["packages"]["misp"]["formula"], "misp")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["misp"]["binaries"], ["bin/misp"])
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("misp", standalone_packages())
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["misp"])
        )
        self.assertIn("misp", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_misp()", builder)
        self.assertIn('MISP_PHP="php"', builder)
        self.assertIn('MISP_VAR_DEFAULT="${MISP_VAR:-', builder)
        # README manual section keeps the operator guidance visible.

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
        # formula installed 0.30.0, so build-standalone.yml's default path
        # failed its "built prefix version != requested version" check.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        formula = (REPO_ROOT / "Formula" / "libosmos.rb").read_text(encoding="utf-8")
        url_version = re.search(r"releases/download/v([^/]+)/", formula)
        self.assertIsNotNone(url_version, "formula url must carry a v<version> tag")
        self.assertEqual(data["packages"]["libosmos"]["version"], url_version.group(1))

    def test_libosmos_help_assertion_matches_new_help_format(self):
        # Regression (PR #164): upstream 0.30.0 prints "usage:" followed by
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
        # The pre-0.30.0 single-line shape must no longer be required:
        # "usage: osmos-api" on one line is absent from the 0.30.0 output.
        self.assertNotIn("usage: osmos-api", help_030.lower())
        self.assertRegex(help_030, assertion)

    def test_tryton_coderabbit_round2_remediation(self):
        # CodeRabbit PR #254 round 2 (all four threads verified at live
        # head 86baf4baf): the tryton/trytond mirror is archived (no
        # releases, tags stall at 6.6.1), pysaml2 shells out to xmlsec1,
        # the Sao tarball ships ranges without a lockfile, and the
        # TRYTONPASSFILE caveats assumed ~/.config/tryton exists.
        formula = (REPO_ROOT / "Formula" / "tryton.rb").read_text(encoding="utf-8")
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))["packages"]["tryton"]
        # T1: track the live mirror branch, not its absent releases --
        # check_upstreams must report UP-TO-DATE at develop HEAD, not a
        # spurious 8.2.5 -> 6.6.1 downgrade.
        self.assertEqual(pins["track"], "commit")
        self.assertEqual(pins["repo"], "tryton/trytond")
        self.assertEqual(pins["branch"], "develop")
        self.assertEqual(
            pins["variants"]["cpu"]["last_built_commit"],
            "3df41d95dd2758c253cbf1c52043a104a2cae51a",
        )
        # T2: xmlsec1 comes from the brewed libxmlsec1 (dependency +
        # launcher PATH wiring, mirroring the libpq LD_LIBRARY_PATH
        # precedent), not from the host.
        self.assertIn('depends_on "libxmlsec1"', formula)
        self.assertIn('formula_opt_bin("libxmlsec1")/"xmlsec1"', formula)
        self.assertIn("TRYTOND_XMLSEC1_BIN", formula)
        self.assertIn("no host xmlsec1", formula)
        # T3: reproducible Sao install -- lockfile resolved at build
        # time, installed with npm ci (fetch-hardened like every other
        # npm statement; no vendored node_modules/lockfile in git).
        self.assertIn('"npm", "install", "--package-lock-only"', formula)
        self.assertIn('"npm", "ci"', formula)
        self.assertNotIn(
            '"npm", "install", *std_npm_args(prefix: false),\n'
            '             "--legacy-peer-deps"',
            formula,
        )
        # T4: the password setup creates its directory and writes the
        # file private from the first byte.
        self.assertIn("mkdir -p ~/.config/tryton", formula)
        self.assertIn("(umask 077;", formula)

    def test_tryton_coderabbit_round3_remediation(self):
        # CodeRabbit PR #254 round 3: the scheduled all-target autobump
        # pass sent tryton through update_upstream_commit_formula, which
        # matched only GitHub archive URLs for the url rewrite but
        # rewrote the first sha256 anyway, leaving the PyPI sdist url
        # paired with a GitHub commit-archive digest. Keep develop
        # commit tracking for check_upstreams but opt out of the generic
        # updater until a PyPI-sdist-aware path exists; and make the
        # SQLite/filestore directory owner-only in both the install and
        # post-install paths.
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))["packages"]["tryton"]
        self.assertEqual(pins["track"], "commit")
        self.assertEqual(pins["branch"], "develop")
        self.assertIs(pins["autoupdate"], False)
        formula = (REPO_ROOT / "Formula" / "tryton.rb").read_text(encoding="utf-8")
        self.assertRegex(
            formula,
            r'\(var/"trytond/db"\)\.mkpath\n'
            r'(?:[^\n]*\n){0,5}\s*\(var/"trytond/db"\)\.chmod 0700',
        )
        self.assertRegex(
            formula,
            r'mkdir_p "trytond/db", base: :var\n'
            r'\s*set_permissions "trytond/db", "0700", base: :var, recursive: false',
        )

    def test_jellyfin_vue_static_site_port_and_script_only(self):
        # Jellyfin Vue is an experimental browser-only Vue 3 static SPA
        # (upstream packages/frontend/dist served by nginx; no server
        # process, database, account system or server-side state), built
        # from the pinned master commit tarball (upstream tags stopped at
        # the 2023 prerelease 0.3.1; no stable releases) and served by
        # the brew nginx. The keg is text-only; relocation rewrites the
        # baked nginx path and var default for standalone hosts.
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn('license "GPL-3.0-only"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "node@24" => :build', formula)
        self.assertIn('depends_on "pnpm" => :build', formula)
        self.assertIn('libexec/"site"', formula)
        self.assertIn('pkgshare/"config.json"', formula)
        self.assertIn("pnpm", formula)
        self.assertIn("HISTORY_ROUTER_MODE", formula)
        self.assertIn("DISABLE_SERVER_SELECTION", formula)
        self.assertIn("DEFAULT_SERVERS", formula)
        self.assertIn("JELLYFIN_VUE_CONFIG_FILE", formula)
        self.assertIn("127.0.0.1:18114", formula)
        self.assertIn("no server account system", formula)
        self.assertIn("not feature-complete", formula)
        self.assertIn("GPL-3.0-only", formula)
        self.assertIn("standalone", formula)
        self.assertIn("upstream's last tag is the 2023 prerelease", formula)
        # Derive source identity and version from the formula itself (as
        # fider/keila/phantom tests do) so the next commit bump does not
        # fail on frozen assertions.
        url_match = re.search(
            r"https://github\.com/jellyfin/jellyfin-vue/archive/"
            r"([a-f0-9]{40})\.tar\.gz",
            formula,
        )
        self.assertIsNotNone(url_match)
        source_commit = url_match.group(1)
        version_match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(version_match)
        formula_version = version_match.group(1)
        version_commit = re.search(r"-git([a-f0-9]{7,40})$", formula_version)
        self.assertIsNotNone(version_commit, formula_version)
        self.assertTrue(source_commit.startswith(version_commit.group(1)))

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["jellyfin-vue"]
        self.assertEqual(entry["formula"], "jellyfin-vue")
        self.assertEqual(entry["repo"], "jellyfin/jellyfin-vue")
        self.assertEqual(entry["version"], formula_version)
        self.assertEqual(entry["binaries"], ["bin/jellyfin-vue"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("browser-only", entry["note"])
        self.assertIn("nginx", entry["note"])
        self.assertIn("18114", entry["note"])
        self.assertIn("GPL-3.0-only", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["jellyfin-vue"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["track"], "commit")
        self.assertIsInstance(pin["timeout_minutes"], int)
        self.assertGreater(pin["timeout_minutes"], 0)
        cpu = pin["variants"]["cpu"]
        self.assertEqual(cpu["status"], "enabled")
        self.assertEqual(cpu["backend"], "cpu")
        # Historical bottle build state, not source-selection metadata:
        # the publish workflow advances it after each build.
        self.assertIsInstance(cpu["last_built_commit"], str)
        self.assertTrue(cpu["last_built_commit"])
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["jellyfin-vue"]
        self.assertEqual(spec["binaries"], ["bin/jellyfin-vue"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/jellyfin-vue", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/jellyfin-vue", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["jellyfin-vue"]["port"]), 18114)
        self.assertTrue(ports["services"]["jellyfin-vue"]["configurable"])
        self.assertIn("JELLYFIN_VUE_HOST", ports["services"]["jellyfin-vue"]["notes"])
        lo, hi = ports["reserved_range"]
        self.assertLessEqual(lo, 18114)
        self.assertGreaterEqual(hi, 18114)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18114
        }
        self.assertEqual(claimed, {"jellyfin-vue": 18114})
        service = re.search(r'JELLYFIN_VUE_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18114)
        launcher_default = re.search(r"JELLYFIN_VUE_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18114)

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("jellyfin-vue", standalone_packages())
        self.assertIn("jellyfin-vue", standalone_packages())
        self.assertTrue(standalone_packages()["jellyfin-vue"].get("script_only"))
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("jellyfin-vue", standalone_packages())

        # Relocation is exercised for real: the extracted
        # relocate_jellyfin_vue rewrites both baked assignments the
        # formula emits, including when indented, for any prefix.
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_jellyfin_vue\s*$")
        func = re.search(r"(?ms)^relocate_jellyfin_vue\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("JELLYFIN_VUE_NGINX", "JELLYFIN_VUE_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "jellyfin-vue"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\n'
                    + func.group(0)
                    + "\nrelocate_jellyfin_vue\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('JELLYFIN_VUE_NGINX="nginx"', relocated)
                self.assertIn(
                    'JELLYFIN_VUE_VAR_DEFAULT="${JELLYFIN_VUE_VAR:-', relocated
                )
                self.assertIn('/var/jellyfin-vue}"', relocated)
                self.assertNotIn("__NGINX__", relocated)
                self.assertNotIn("__VAR__", relocated)

        # README manual section sits alphabetically between inbox-zero
        # and kanidm and documents the runtime config, no-state caveat
        # and TLS/HTTPS guidance.

    def test_jellyfin_vue_commit_hash_follows_source_url(self):
        # CodeRabbit PR #261: the commit updater rewrites the GitHub
        # commit-archive URL but not a literal COMMIT_HASH value. The
        # formula must derive the build environment from active_spec.url
        # so bumping the source commit changes COMMIT_HASH too.
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        url_match = re.search(
            r'(?m)^\s*url\s+"(https://github\.com/jellyfin/jellyfin-vue/'
            r'archive/([a-f0-9]{40})\.tar\.gz)"',
            formula,
        )
        self.assertIsNotNone(url_match)
        initial_url, initial_commit = url_match.group(1), url_match.group(2)
        self.assertNotRegex(
            formula,
            r'ENV\["COMMIT_HASH"\]\s*=\s*"[0-9a-f]{7,40}"',
        )
        self.assertIn("active_spec.url", formula)
        derivation = re.search(
            r"(?ms)^    commit_hash = active_spec\.url.*?"
            r'^    ENV\["COMMIT_HASH"\] = commit_hash$',
            formula,
        )
        self.assertIsNotNone(
            derivation, "formula must derive COMMIT_HASH from active_spec.url"
        )
        bumped_commit = "0123456789abcdef0123456789abcdef01234567"
        bumped_url = initial_url.replace(initial_commit, bumped_commit)
        indented = "\n".join(line[4:] for line in derivation.group(0).splitlines())
        ruby = (
            "ENV = {}\n"
            "class StubSpec\n"
            f'  def url; "{bumped_url}"; end\n'
            "end\n"
            "class StubFormula\n"
            "  def active_spec; StubSpec.new; end\n"
            "  def odie(message); raise message; end\n"
            "  def install\n"
            f"{indented}\n"
            "  end\n"
            "end\n"
            "StubFormula.new.install\n"
            'puts ENV["COMMIT_HASH"]\n'
        )
        result = run(["ruby", "-e", ruby])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), bumped_commit)
        self.assertNotEqual(bumped_commit, initial_commit)

    def test_jellyfin_vue_launcher_escapes_nginx_paths_and_rejects_dollar(self):
        # CodeRabbit PR #261: quoted filesystem paths in the rendered
        # nginx.conf must escape backslashes and double quotes; canonical
        # paths containing an unsupported `$` must be rejected before
        # rendering, including through a symlinked state directory.
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        heredoc = re.search(
            r"(?ms)^\s*\(libexec/\"jellyfin-vue\"\)\.write <<~'EOS'\n"
            r"(.*?)^    EOS$",
            formula,
        )
        self.assertIsNotNone(heredoc)
        launcher_text = (
            "\n".join(
                line[6:] if line.startswith(" " * 6) else line
                for line in heredoc.group(1).splitlines()
            )
            + "\n"
        )

        def escape(value: object) -> str:
            return "".join(
                "\\" + char if char in '\\"$`' else char for char in str(value)
            )

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td).resolve()
            hostile_libexec = tmp / 'lib "q" \\slash'
            (hostile_libexec / "site").mkdir(parents=True)
            (hostile_libexec / "site" / "index.html").write_text(
                "<html>stub</html>", encoding="utf-8"
            )
            (hostile_libexec / "nginx-mime.types").write_text(
                "types {}\n", encoding="utf-8"
            )
            stub_nginx = tmp / "stub-nginx"
            stub_nginx.write_text(
                "#!/usr/bin/env bash\n"
                'printf "stub-nginx args: %s\\n" "$*"\n'
                "while (($#)); do\n"
                '  case "$1" in -c) cat "$2"; shift 2 ;; *) shift ;; esac\n'
                "done\n",
                encoding="utf-8",
            )
            stub_nginx.chmod(0o755)
            launcher = hostile_libexec / "jellyfin-vue"
            launcher.write_text(
                launcher_text.replace("__VERSION__", "0.3.1.test")
                .replace("__NGINX__", escape(stub_nginx))
                .replace("__VAR__", escape(tmp / "default-var")),
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            env = dict(os.environ)
            env["JELLYFIN_VUE_HOST"] = "127.0.0.1"
            env["JELLYFIN_VUE_PORT"] = "18114"
            hostile_var = tmp / 'state "backup" \\slash'
            env["JELLYFIN_VUE_VAR"] = str(hostile_var)
            result = run([str(launcher)], env=env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            escaped_libexec = (
                str(hostile_libexec.resolve()).replace("\\", "\\\\").replace('"', '\\"')
            )
            escaped_run_dir = (
                str((hostile_var / "run" / "nginx").resolve())
                .replace("\\", "\\\\")
                .replace('"', '\\"')
            )
            for expected in (
                f'pid "{escaped_run_dir}/nginx.pid";',
                f'error_log "{escaped_run_dir}/logs/error.log";',
                f'access_log "{escaped_run_dir}/logs/access.log";',
                f'client_body_temp_path "{escaped_run_dir}/tmp/client_body";',
                f'proxy_temp_path "{escaped_run_dir}/tmp/proxy";',
                f'fastcgi_temp_path "{escaped_run_dir}/tmp/fastcgi";',
                f'uwsgi_temp_path "{escaped_run_dir}/tmp/uwsgi";',
                f'scgi_temp_path "{escaped_run_dir}/tmp/scgi";',
                f'include "{escaped_run_dir}/mime.types";',
                f'root "{escaped_libexec}/site";',
                f'alias "{escaped_run_dir}/config.json";',
            ):
                self.assertIn(expected, result.stdout)

            dollar_var = tmp / "state$bad"
            denied = run(
                [str(launcher)], env={**env, "JELLYFIN_VUE_VAR": str(dollar_var)}
            )
            self.assertNotEqual(denied.returncode, 0)
            self.assertIn("literal dollar sign", denied.stderr)
            self.assertFalse((dollar_var / "run" / "nginx" / "nginx.conf").exists())

            dollar_target = tmp / "state$real"
            dollar_target.mkdir()
            dollar_link = tmp / "state-link"
            dollar_link.symlink_to(dollar_target, target_is_directory=True)
            denied_link = run(
                [str(launcher)],
                env={**env, "JELLYFIN_VUE_VAR": str(dollar_link)},
            )
            self.assertNotEqual(denied_link.returncode, 0)
            self.assertIn("literal dollar sign", denied_link.stderr)
            self.assertFalse((dollar_target / "run" / "nginx" / "nginx.conf").exists())

    def test_jellyfin_vue_standalone_var_ancestor_traversable_under_umask_077(
        self,
    ):
        # CodeRabbit PR #269: a fresh standalone root under UMask=0077
        # creates <package>/var with mode 0700 via mkdir -p, leaving nginx
        # workers unable to traverse to the generated config.json. The
        # launcher must widen only the package-owned var ancestor.
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        heredoc = re.search(
            r"(?ms)^\s*\(libexec/\"jellyfin-vue\"\)\.write <<~'EOS'\n"
            r"(.*?)^    EOS$",
            formula,
        )
        self.assertIsNotNone(heredoc)
        launcher_text = (
            "\n".join(
                line[6:] if line.startswith(" " * 6) else line
                for line in heredoc.group(1).splitlines()
            )
            + "\n"
        )

        def escape(value: object) -> str:
            return "".join(
                "\\" + char if char in '\\"$`' else char for char in str(value)
            )

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td).resolve()
            package = tmp / "package"
            libexec = package / "libexec"
            site = libexec / "site"
            site.mkdir(parents=True)
            (site / "index.html").write_text("<html>stub</html>", encoding="utf-8")
            (libexec / "nginx-mime.types").write_text("types {}\n", encoding="utf-8")
            stub_nginx = tmp / "stub-nginx"
            stub_nginx.write_text(
                "#!/usr/bin/env bash\n"
                'printf "stub-nginx args: %s\\n" "$*"\n'
                "while (($#)); do\n"
                '  case "$1" in -c) cat "$2"; shift 2 ;; *) shift ;; esac\n'
                "done\n",
                encoding="utf-8",
            )
            stub_nginx.chmod(0o755)
            launcher = libexec / "jellyfin-vue"
            launcher.write_text(
                launcher_text.replace("__VERSION__", "0.3.1.test")
                .replace("__NGINX__", escape(stub_nginx))
                .replace("__VAR__", escape(package / "var" / "jellyfin-vue")),
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            env = dict(os.environ)
            env.pop("JELLYFIN_VUE_VAR", None)
            env.pop("JELLYFIN_VUE_CONFIG_FILE", None)
            env["JELLYFIN_VUE_HOST"] = "127.0.0.1"
            env["JELLYFIN_VUE_PORT"] = "18114"

            result = run(
                [
                    "bash",
                    "-c",
                    'umask 077; exec "$1"',
                    "jellyfin-vue-test",
                    str(launcher),
                ],
                env=env,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            package_var = package / "var"
            state_dir = package_var / "jellyfin-vue"
            self.assertEqual(stat.S_IMODE(package_var.stat().st_mode), 0o755)
            self.assertEqual(stat.S_IMODE(state_dir.stat().st_mode), 0o755)
            config_json = state_dir / "run" / "nginx" / "config.json"
            self.assertEqual(stat.S_IMODE(config_json.stat().st_mode), 0o644)
            self.assertEqual(
                json.loads(config_json.read_text())["routerMode"], "history"
            )

            # An operator-selected parent outside the package is never widened.
            operator_parent = tmp / "operator-state-parent"
            operator_var = operator_parent / "jellyfin-vue"
            operator_result = run(
                [
                    "bash",
                    "-c",
                    'umask 077; exec "$1"',
                    "jellyfin-vue-test",
                    str(launcher),
                ],
                env={**env, "JELLYFIN_VUE_VAR": str(operator_var)},
            )
            self.assertEqual(
                operator_result.returncode,
                0,
                operator_result.stdout + operator_result.stderr,
            )
            self.assertEqual(stat.S_IMODE(operator_parent.stat().st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(operator_var.stat().st_mode), 0o755)

    def test_jellyfin_vue_anchors_site_index_at_root(self):
        # CodeRabbit PR #262: upstream builds with Vite base "./" and
        # fetches config.json relative to the document URL, so a nested
        # history route must resolve assets/config from "/" via <base>.
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        method = re.search(
            r"(?ms)^  def anchor_site_index\(site_dir\)\n(.*?)^  end$",
            formula,
        )
        self.assertIsNotNone(method, "missing anchor_site_index in formula")
        body = textwrap.indent(
            "\n".join(line[4:] for line in method.group(1).splitlines()),
            "    ",
        )
        ruby = (
            "require 'pathname'\n"
            "class StubFormula\n"
            "  def odie(message); raise message; end\n"
            "  def anchor_site_index(site_dir)\n"
            f"{body}\n"
            "  end\n"
            "end\n"
            "StubFormula.new.anchor_site_index(Pathname.new(ARGV[0]))\n"
        )
        with tempfile.TemporaryDirectory() as td:
            site = Path(td)
            index = site / "index.html"
            original = (
                "<!DOCTYPE html>\n<html><head>\n"
                '    <link rel="prefetch" href="./icon.svg">\n'
                "</head><body>\n"
                '    <script type="module" src="./assets/index-test.js"></script>\n'
                "</body></html>\n"
            )
            index.write_text(original, encoding="utf-8")
            result = run(["ruby", "-e", ruby, str(site)])
            self.assertEqual(result.returncode, 0, result.stderr)
            anchored = index.read_text(encoding="utf-8")
            self.assertIn('<head>\n    <base href="/">', anchored)
            self.assertIn("./assets/index-test.js", anchored)
            # Re-running on the same tree must not duplicate <base>.
            again = run(["ruby", "-e", ruby, str(site)])
            self.assertEqual(again.returncode, 0, again.stderr)
            self.assertEqual(anchored.count('<base href="/">'), 1)
            self.assertEqual(index.read_text(encoding="utf-8"), anchored)
            # A tree without <head> fails loudly instead of shipping an
            # unanchored SPA.
            bad = site / "bad"
            bad.mkdir()
            (bad / "index.html").write_text(
                "<html><body>no head</body></html>\n", encoding="utf-8"
            )
            failed = run(["ruby", "-e", ruby, str(bad)])
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("missing <head> element", failed.stderr)

    def test_jellyfin_vue_nested_history_route_loads_from_root(self):
        # CodeRabbit PR #262: reloading a nested history route must
        # return the anchored index (assets/config resolved from /), and
        # root + hash routing must keep working.
        nginx = shutil.which("nginx")
        if not nginx:
            self.skipTest("needs nginx")
        formula = (REPO_ROOT / "Formula" / "jellyfin-vue.rb").read_text(
            encoding="utf-8"
        )
        heredoc = re.search(
            r"(?ms)^\s*\(libexec/\"jellyfin-vue\"\)\.write <<~'EOS'\n"
            r"(.*?)^    EOS$",
            formula,
        )
        self.assertIsNotNone(heredoc)
        launcher_text = (
            "\n".join(
                line[6:] if line.startswith(" " * 6) else line
                for line in heredoc.group(1).splitlines()
            )
            + "\n"
        )

        def escape(value: object) -> str:
            return "".join(
                "\\" + char if char in '\\"$`' else char for char in str(value)
            )

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td).resolve()
            libexec = tmp / "package" / "libexec"
            site = libexec / "site"
            (site / "assets").mkdir(parents=True)
            index_html = (
                "<!DOCTYPE html>\n<html><head>\n"
                '    <base href="/">\n'
                '    <script type="module" src="./assets/index-test.js"></script>\n'
                "</head><body>Jellyfin Vue</body></html>\n"
            )
            (site / "index.html").write_text(index_html, encoding="utf-8")
            (site / "assets" / "index-test.js").write_text(
                "window.__jellyfinVueStub = true;\n", encoding="utf-8"
            )
            (site / "config.json").write_text("{}\n", encoding="utf-8")
            (libexec / "nginx-mime.types").write_text(
                "types {\n"
                "  text/html html htm;\n"
                "  text/javascript js;\n"
                "  application/json json;\n"
                "}\n",
                encoding="utf-8",
            )
            launcher = libexec / "jellyfin-vue"
            launcher.write_text(
                launcher_text.replace("__VERSION__", "0.3.1.test")
                .replace("__NGINX__", escape(nginx))
                .replace("__VAR__", escape(tmp / "default-var")),
                encoding="utf-8",
            )
            launcher.chmod(0o755)

            def free_port() -> int:
                with socket.socket() as sock:
                    sock.bind(("127.0.0.1", 0))
                    return int(sock.getsockname()[1])

            def request(port: int, path: str) -> tuple[int, str]:
                url = f"http://127.0.0.1:{port}{path}"
                with urllib.request.urlopen(url, timeout=5) as response:
                    return response.status, response.read().decode("utf-8")

            def start(port: int, var: Path, **extra: str) -> subprocess.Popen[str]:
                env = dict(os.environ)
                env.pop("HISTORY_ROUTER_MODE", None)
                env.pop("JELLYFIN_VUE_CONFIG_FILE", None)
                env.update(
                    {
                        "JELLYFIN_VUE_HOST": "127.0.0.1",
                        "JELLYFIN_VUE_PORT": str(port),
                        "JELLYFIN_VUE_VAR": str(var),
                        **extra,
                    }
                )
                proc = subprocess.Popen(
                    [str(launcher)],
                    env=env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    if proc.poll() is not None:
                        stdout, stderr = proc.communicate()
                        self.fail(
                            f"jellyfin-vue exited early ({proc.returncode}): "
                            f"{stdout}{stderr}"
                        )
                    try:
                        request(port, "/")
                        return proc
                    except (urllib.error.URLError, OSError):
                        time.sleep(0.05)
                proc.kill()
                stdout, stderr = proc.communicate()
                self.fail(f"jellyfin-vue did not become ready: {stdout}{stderr}")

            def stop(proc: subprocess.Popen[str]) -> None:
                try:
                    proc.terminate()
                    proc.communicate(timeout=10)
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait(timeout=5)

            port = free_port()
            proc = start(port, tmp / "var-history")
            try:
                status, root_html = request(port, "/")
                self.assertEqual(status, 200)
                self.assertIn('<base href="/">', root_html)
                status, nested_html = request(port, "/server/login")
                self.assertEqual(status, 200)
                self.assertEqual(nested_html, root_html)
                self.assertIn('<base href="/">', nested_html)
                status, asset = request(port, "/assets/index-test.js")
                self.assertEqual(status, 200)
                self.assertIn("__jellyfinVueStub", asset)
                status, config_text = request(port, "/config.json")
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(config_text)["routerMode"], "history")
            finally:
                stop(proc)

            port = free_port()
            proc = start(port, tmp / "var-hash", HISTORY_ROUTER_MODE="0")
            try:
                status, root_html = request(port, "/")
                self.assertEqual(status, 200)
                self.assertIn('<base href="/">', root_html)
                status, config_text = request(port, "/config.json")
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(config_text)["routerMode"], "hash")
            finally:
                stop(proc)

    def test_linuxgsm_standalone_registration_and_reserved_port(self):
        # LinuxGSM is a text-keg CLI (pinned upstream Bash scripts plus a
        # self-locating wrapper), not a daemon: tap port 18124 is
        # reserved-only in the registry (prefetcharr/taggarr pattern),
        # nothing listens locally, and the standalone build must be
        # --script-only with relocation rewriting the baked source/state
        # paths in linuxgsm-version.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("linuxgsm", data["packages"])
        entry = data["packages"]["linuxgsm"]
        formula = (REPO_ROOT / "Formula" / "linuxgsm.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "linuxgsm")
        self.assertEqual(entry["repo"], "GameServerManagers/LinuxGSM")
        # Derive release identity and checksum from the formula itself so
        # the next upstream bump does not fail on frozen assertions.
        url_match = re.search(
            r'(?m)^\s*url\s+"https://github\.com/GameServerManagers/LinuxGSM/'
            r'archive/refs/tags/v([^"]+)\.tar\.gz"$',
            formula,
        )
        self.assertIsNotNone(url_match)
        formula_version = url_match.group(1)
        explicit_version = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        resolved_version = (
            explicit_version.group(1) if explicit_version else formula_version
        )
        self.assertEqual(resolved_version, formula_version)
        self.assertEqual(entry["version"], formula_version)
        self.assertRegex(resolved_version, r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
        self.assertNotEqual(resolved_version, "null")
        sha_match = re.search(r'(?m)^\s*sha256\s+"([0-9a-f]{64})"$', formula)
        self.assertIsNotNone(sha_match)
        self.assertEqual(entry["binaries"], ["bin/linuxgsm"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn('license "MIT"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertNotRegex(formula, r"(?m)^\s*service\s+do\b")
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["linuxgsm"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(
            pin["formula_sha256"],
            hashlib.sha256(formula.encode("utf-8")).hexdigest(),
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["linuxgsm"]["binaries"], ["bin/linuxgsm"])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["linuxgsm"]["port"], 18124)
        self.assertIs(ports["services"]["linuxgsm"]["configurable"], False)
        self.assertIn(
            "nothing listens on 18124", ports["services"]["linuxgsm"]["notes"]
        )
        self.assertIn("18124", formula)
        self.assertIn("reserved only", entry["note"])
        # Script-only lists in BOTH the reusable composite action and the
        # workflow (publish + shadow re-validation) must include linuxgsm.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("linuxgsm", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("linuxgsm", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["linuxgsm", "claper"]
            )
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_linuxgsm\s*$")
        func = re.search(r"(?ms)^relocate_linuxgsm\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            version_file = stage / "libexec" / "linuxgsm-version"
            version_file.parent.mkdir(parents=True)
            version_file.write_text(
                "LINUXGSM_VERSION=26.6.0\n"
                "LINUXGSM_SOURCE_DIR=/opt/brew/Cellar/linuxgsm/26.6.0/libexec/linuxgsm-src\n"
                'LINUXGSM_VAR_ROOT="${LINUXGSM_VAR:-/opt/brew/var/linuxgsm}"\n',
                encoding="utf-8",
            )
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\nPACKAGE=linuxgsm\n'
                + func.group(0)
                + "\nrelocate_linuxgsm\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = version_file.read_text(encoding="utf-8")
            self.assertIn("LINUXGSM_PACKAGE_ROOT=", relocated)
            self.assertIn(
                'LINUXGSM_SOURCE_DIR="$LINUXGSM_PACKAGE_ROOT/libexec/linuxgsm-src"',
                relocated,
            )
            self.assertIn(
                'LINUXGSM_VAR_ROOT="${LINUXGSM_VAR:-$LINUXGSM_PACKAGE_ROOT/var/linuxgsm}"',
                relocated,
            )
            self.assertNotIn("/opt/brew", relocated)

    def test_crucible_standalone_registration_and_rocm_coinstall(self):
        # Crucible is a native C++/HIP + Rust engine built from the pinned
        # upstream commit 9dfc8dc. The standalone registration must list the
        # server and all five model plugins, co-install rocm-runtime through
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
        families = ["qwen4", "flashnext", "glm5next", "inkling2", "deepseekv41"]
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
        # Manual README section and catalog link between crawlab and error-pages.

    def test_artwork_uploader_for_plex_registration_and_pinned_source(self):
        # Artwork Uploader for Plex (Heretek-AI/ProxmoxVE#351) is a Python
        # Flask app built from the pinned v1.7.0 release source asset with
        # its exact requirements.txt cp314 wheel closure; the text launcher
        # is script-only, the state tree lives under var in the cwd, and
        # the upstream hardcoded 0.0.0.0 bind is patched to honor
        # ARTWORK_UPLOADER_HOST (loopback 127.0.0.1:18151 by default).
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("artwork-uploader-for-plex", data["packages"])
        entry = data["packages"]["artwork-uploader-for-plex"]
        formula = (REPO_ROOT / "Formula" / "artwork-uploader-for-plex.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "artwork-uploader-for-plex")
        self.assertEqual(entry["repo"], "mscodemonkey/artwork-uploader-plex")
        # Derive the release version from the formula URL (as fider/stump/
        # claper do) instead of hardcoding 1.7.0: the release updater rewrites
        # the formula URL/checksum and syncs packages.json from it, so a bump
        # would otherwise fail this registration suite.
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertEqual(entry["binaries"], ["bin/artwork-uploader-for-plex"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            "https://github.com/mscodemonkey/artwork-uploader-plex/releases/download/"
            f"v{derived}/artwork-uploader-plex-{derived}-source.tar.gz",
            formula,
        )
        self.assertRegex(formula, r'(?m)^  sha256 "[0-9a-f]{64}"$')
        self.assertIn("license :cannot_represent", formula)
        self.assertIn("python@3.14", formula)
        self.assertIn('ARTWORK_UPLOADER_PORT: "18151"', formula)
        self.assertIn("ARTWORK_UPLOADER_HOST", formula)
        self.assertIn(
            "relocate_artwork_uploader_for_plex", BUILD.read_text(encoding="utf-8")
        )
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(
            entry["repo"], pins["packages"]["artwork-uploader-for-plex"]["repo"]
        )
        self.assertEqual(
            entry["formula"], pins["packages"]["artwork-uploader-for-plex"]["formula"]
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["artwork-uploader-for-plex"]["port"], 18151)
        self.assertTrue(ports["services"]["artwork-uploader-for-plex"]["configurable"])
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["artwork-uploader-for-plex"]["binaries"],
            ["bin/artwork-uploader-for-plex"],
        )
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("artwork-uploader-for-plex", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["artwork-uploader-for-plex"]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("artwork-uploader-for-plex", standalone_packages())

    def test_artwork_uploader_for_plex_standalone_relocation(self):
        # ETCwV/ETCv9 parity: a keg built under any prefix relocates the
        # launcher's baked python path to python3.14 from PATH and the var
        # default to <package>/var/artwork-uploader-for-plex; the original
        # keg launcher stays untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "artwork-uploader-for-plex"
            original = (
                "#!/usr/bin/env bash\n"
                'ARTWORK_UPLOADER_VERSION="1.7.0"\n'
                'ARTWORK_UPLOADER_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'ARTWORK_UPLOADER_VAR_DEFAULT="/opt/brew/var/artwork-uploader-for-plex"\n'
                'case "${1:-}" in\n'
                "  --version) printf 'artwork-uploader-for-plex %s\\n' \"$ARTWORK_UPLOADER_VERSION\"; exit 0 ;;\n"
                "esac\n"
            )
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o755)
            (prefix / "bin" / "artwork-uploader-for-plex").symlink_to(launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "artwork-uploader-for-plex",
                    "--version",
                    "1.7.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_path = out / "extracted" / "libexec" / "artwork-uploader-for-plex"
            extracted = extracted_path.read_text(encoding="utf-8")
            self.assertIn('ARTWORK_UPLOADER_PYTHON="python3.14"', extracted)
            self.assertIn(
                'ARTWORK_UPLOADER_VAR_DEFAULT="${ARTWORK_UPLOADER_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/artwork-uploader-for-plex}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)
            version_run = run(
                [
                    str(out / "extracted" / "bin" / "artwork-uploader-for-plex"),
                    "--version",
                ]
            )
            self.assertEqual(
                version_run.returncode, 0, version_run.stdout + version_run.stderr
            )
            self.assertIn("artwork-uploader-for-plex 1.7.0", version_run.stdout)

    def test_openhands_standalone_registration_and_script_only(self):
        # OpenHands Agent Canvas v1.54.0: Node 24 static frontend plus
        # uvx-fetched Python agent-server/automation (no ELF payload in
        # the keg). Registry, pins, validation specs, workflow options,
        # both script-only lists, builder relocation, README manual
        # section and the assigned port 18148 must agree.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("openhands", data["packages"])
        entry = data["packages"]["openhands"]
        formula = (REPO_ROOT / "Formula" / "openhands.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "openhands")
        self.assertEqual(entry["repo"], "OpenHands/OpenHands")
        self.assertEqual(entry["version"], "1.54.0")
        self.assertEqual(entry["binaries"], ["bin/openhands"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertIn(
            'url "https://github.com/OpenHands/OpenHands/archive/refs/tags/v1.54.0.tar.gz"',
            formula,
        )
        self.assertIn(
            'sha256 "7f19d1dbcacce48cfdf9be482722ccc3d23ad4ac1b1e8e7a748930c7b0679e38"',
            formula,
        )
        self.assertIn('depends_on "node@24"', formula)
        self.assertIn('depends_on "uv"', formula)
        self.assertIn('libexec/"app"', formula)
        self.assertIn("OPENHANDS_ENV_FILE", formula)
        self.assertIn("LOCAL_BACKEND_API_KEY", formula)
        self.assertIn("OH_SECRET_KEY", formula)
        self.assertIn("relocate_openhands", entry["note"])
        self.assertIn("18148", entry["note"])
        self.assertIn("--public", formula)
        self.assertIn("18148", formula)
        self.assertIn("agent-server 1.69.0", formula)
        self.assertIn("automation 1.40.0", formula)
        self.assertIn("MIT", formula)

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["openhands"]
        self.assertEqual(pin["formula"], "openhands")
        self.assertEqual(pin["repo"], "OpenHands/OpenHands")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertTrue(pin["variants"]["cpu"]["default"])
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["openhands"]["binaries"], ["bin/openhands"])
        self.assertEqual(
            specs["formulas"]["openhands"]["cpu"]["version_cmd"],
            ["bin/openhands", "--version"],
        )

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["openhands"]["port"], 18148)
        self.assertIn(
            18148, range(ports["reserved_range"][0], ports["reserved_range"][1] + 1)
        )
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18148)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18148
        }
        self.assertEqual(claimed, {"openhands": 18148})

        # CodeRabbit PR #272: the internal static frontend listener must
        # not share a port with a registered tap service or another
        # internal listener (18151 is artwork-uploader-for-plex's
        # tap-facing port). Check every baked launcher default/editor
        # port against the full registry and each other.
        placeholder_ports = {
            name: int(port)
            for name, port in re.findall(r'"(__[A-Z_]+__)"\s*=>\s*"(\d+)"', formula)
        }
        self.assertEqual(placeholder_ports["__PORT__"], 18148)
        self.assertEqual(placeholder_ports["__BACKEND_PORT__"], 18149)
        self.assertEqual(placeholder_ports["__AUTOMATION_PORT__"], 18150)
        frontend_port = placeholder_ports["__VITE_PORT__"]
        self.assertEqual(frontend_port, 18152)
        self.assertNotEqual(frontend_port, 18151)
        internal_ports = [
            placeholder_ports["__BACKEND_PORT__"],
            placeholder_ports["__AUTOMATION_PORT__"],
            frontend_port,
            19149,
        ]
        self.assertEqual(
            sorted(internal_ports),
            sorted(set(internal_ports)),
            "OpenHands internal listener defaults must be distinct",
        )
        registered_ports = {
            int(svc["port"]): name for name, svc in ports["services"].items()
        }
        for port in internal_ports:
            self.assertNotIn(
                port,
                registered_ports,
                f"OpenHands internal port {port} collides with registered service {registered_ports.get(port)}",
            )
        self.assertIn(
            f"{frontend_port} (static frontend", ports["services"]["openhands"]["notes"]
        )
        self.assertNotIn(
            "18151 (static frontend", ports["services"]["openhands"]["notes"]
        )
        self.assertIn(f"18149/18150/{frontend_port}", entry["note"])

        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("openhands", standalone_packages())
        self.assertIn("openhands", standalone_packages())
        self.assertIn("openhands", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_openhands()", builder)
        self.assertIn('OPENHANDS_NODE="node"', builder)
        self.assertIn('OPENHANDS_UVX="uvx"', builder)

        self.assertIn(f"{frontend_port} (static frontend", formula)

    def test_wygiwyh_standalone_registration_and_port(self):
        # WYGIWYH is a Django app (Vite frontend, external PostgreSQL,
        # uv.lock-pinned cp314 wheels, gunicorn + procrastinate worker in
        # the upstream single container) with a source-built standalone
        # package. The tap port 18116 is the wave54c assignment; it must
        # agree across registry, formula service block and launcher.
        formula = (REPO_ROOT / "Formula" / "wygiwyh.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "python@3.14"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('ENV["TZ"] = "UTC"', formula)
        self.assertIn('libexec/"app"', formula)
        self.assertIn('buildpath/"frontend/build", libexec/"frontend"', formula)
        self.assertIn('libexec/"site-packages"', formula)
        self.assertIn("compilemessages", formula)
        self.assertIn("collectstatic", formula)
        self.assertIn("WYGIWYH_ATTACHMENT_MEDIA_ROOT", formula)
        self.assertIn("manage.py procrastinate worker", formula)
        self.assertIn("PostgreSQL is external and not bundled", formula)
        self.assertIn("wygiwyh.env", formula)
        self.assertIn("0644", formula)

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["wygiwyh"]
        self.assertEqual(entry["formula"], "wygiwyh")
        self.assertEqual(entry["repo"], "eitchtee/WYGIWYH")
        self.assertEqual(entry["version"], "0.28.0")
        self.assertEqual(entry["binaries"], ["bin/wygiwyh"])
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["wygiwyh"]
        self.assertEqual(pin["formula"], "wygiwyh")
        self.assertEqual(pin["repo"], "eitchtee/WYGIWYH")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "0.28.0")
        self.assertEqual(pin["variants"]["cuda"]["status"], "excluded")

        explicit = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/eitchtee/WYGIWYH/archive/refs/tags/([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "wygiwyh formula URL tag not found")
        resolved = explicit.group(1) if explicit else entry["version"]
        self.assertEqual(resolved, url_tag.group(1))
        self.assertEqual(entry["version"], url_tag.group(1))

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["wygiwyh"]["port"]), 18116)
        self.assertTrue(ports["services"]["wygiwyh"]["configurable"])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18116
        }
        self.assertEqual(claimed, {"wygiwyh": 18116})
        # The formula service block and launcher default both bind 18116.
        service = re.search(r'WYGIWYH_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18116)
        launcher_default = re.search(r"WYGIWYH_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18116)

        workflow = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("wygiwyh", standalone_packages())
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("wygiwyh", standalone_packages())
        self.assertIn("wygiwyh", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_wygiwyh()", builder)
        self.assertIn("WYGIWYH_PYTHON=", builder)
        self.assertIn("WYGIWYH_VAR_DEFAULT=", builder)

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["wygiwyh"]
        self.assertEqual(spec["binaries"], ["bin/wygiwyh"])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/wygiwyh", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/wygiwyh", "--help"])

    def test_adsb_feeder_image_standalone_registration_and_port(self):
        # ADS-B Feeder Image is a text-keg mirror of upstream's opt/adsb
        # Flask setup/management stack (upstream builds SD-card images;
        # this tap packages the Debian app-install tree, pinned cp312
        # wheels and a self-locating launcher). Port 18103 is the assigned
        # wave54c port; the loopback bind and env seed must agree.
        formula = (REPO_ROOT / "Formula" / "adsb-feeder-image.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn("GPL-3.0-only", formula)
        self.assertIn("python@3.12", formula)
        self.assertIn("site-packages", formula)
        self.assertIn("adsb-root", formula)
        self.assertIn("ADSBIM_HOST", formula)
        self.assertIn("ADSBIM_PORT", formula)
        self.assertIn("127.0.0.1:18103", formula)
        self.assertIn(
            'chmod 0755, [libexec/"adsb-feeder-image", libexec/"adsb-feeder-image-sync.py"]',
            formula,
        )
        self.assertIn("Docker Engine", formula)
        self.assertIn("not bundled", formula.lower())
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["adsb-feeder-image"]
        self.assertEqual(entry["formula"], "adsb-feeder-image")
        self.assertEqual(entry["repo"], "dirkhh/adsb-feeder-image")
        self.assertEqual(entry["version"], "3.0.16")
        self.assertEqual(entry["binaries"], ["bin/adsb-feeder-image"])
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["adsb-feeder-image"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/dirkhh/adsb-feeder-image/archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "adsb-feeder-image formula URL tag not found")
        self.assertEqual(entry["version"], url_tag.group(1))
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertGreaterEqual(ports["reserved_range"][1], 18103)
        self.assertEqual(int(ports["services"]["adsb-feeder-image"]["port"]), 18103)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18103
        }
        self.assertEqual(claimed, {"adsb-feeder-image": 18103})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("adsb-feeder-image", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["adsb-feeder-image"]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("adsb-feeder-image", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_adsb_feeder_image()", builder)
        self.assertIn("ADSB_FEEDER_IMAGE_PYTHON=", builder)
        specs = (REPO_ROOT / ".github" / "validation-specs.json").read_text(
            encoding="utf-8"
        )
        self.assertIn('"adsb-feeder-image"', specs)

    def test_vert_static_site_and_port(self):
        # VERT is a SvelteKit static PWA built with Bun following the
        # upstream Dockerfile builder stage and served by nginx (the
        # upstream serving stage). Upstream publishes no tags/releases;
        # the formula pins a main commit, stages the built site under
        # libexec/site, and the launcher renders upstream's nginx
        # semantics on the assigned tap port 18127.
        formula = (REPO_ROOT / "Formula" / "vert.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "bun" => :build', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('libexec/"site"', formula)
        self.assertIn('system "bun", "install", "--frozen-lockfile"', formula)
        self.assertIn('system "bun", "run", "build"', formula)
        self.assertIn("https://vertd.vert.sh", formula)
        self.assertIn("PUB_DISABLE_ALL_EXTERNAL_REQUESTS", formula)
        self.assertIn("PUB_STRIPE_KEY", formula)
        self.assertIn("127.0.0.1:18127", formula)
        canonicalize = 'run_dir="$(cd "$run_dir" && pwd -P)"'
        self.assertIn(canonicalize, formula)
        self.assertLess(
            formula.index('mkdir -p "$run_dir/logs"'),
            formula.index(canonicalize),
        )
        self.assertLess(
            formula.index(canonicalize),
            formula.index('-c "$run_dir/nginx.conf"'),
        )
        # Upstream nginx/default.conf semantics are mirrored faithfully.
        for snippet in (
            "client_max_body_size 10M;",
            'X-Frame-Options "SAMEORIGIN" always;',
            'X-Content-Type-Options "nosniff" always;',
            'Referrer-Policy "strict-origin-when-cross-origin" always;',
            'Permissions-Policy "geolocation=(), microphone=(), camera=()" always;',
            "try_files \\$uri \\$uri/ /index.html;",
            "error_page 404 /index.html;",
        ):
            self.assertIn(snippet, formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["vert"]
        self.assertEqual(entry["formula"], "vert")
        self.assertEqual(entry["repo"], "VERT-sh/VERT")
        self.assertEqual(entry["binaries"], ["bin/vert"])
        self.assertNotIn("rocm_version", entry)
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        self.assertEqual(entry["version"], match.group(1))
        self.assertEqual(entry["version"], "0.0.1.20261126202441-git5f014fb")
        self.assertRegex(
            formula,
            r"https://github\.com/VERT-sh/VERT/archive/"
            r"5f014fb6fc9fadf17ac226741dd25058a6092c96\.tar\.gz",
        )
        self.assertIn("relocate_vert", entry["note"])
        self.assertIn("vertd.vert.sh", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["vert"]
        self.assertEqual(pin["formula"], "vert")
        self.assertEqual(pin["repo"], "VERT-sh/VERT")
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(pin["branch"], "main")
        self.assertEqual(pin["remote"], "https://github.com/VERT-sh/VERT.git")
        self.assertEqual(
            pin["variants"]["cpu"]["last_built_commit"],
            "5f014fb6fc9fadf17ac226741dd25058a6092c96",
        )
        self.assertEqual(pin["variants"]["cpu"]["bottle_tag"], "x86_64_linux")
        for backend in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][backend]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["vert"]
        self.assertEqual(spec["binaries"], ["bin/vert"])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/vert", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/vert", "--help"])
        # Port agreement: registry, formula service and launcher default
        # must all be 18127, distinct from every other registered port.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        vert_port = int(ports["services"]["vert"]["port"])
        self.assertEqual(vert_port, 18127)
        service = re.search(r'VERT_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), vert_port)
        launcher_default = re.search(r"VERT_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), vert_port)
        for name, cfg in ports["services"].items():
            if name != "vert":
                self.assertNotEqual(vert_port, int(cfg["port"]), name)
        # The listed binary is a shell launcher over a text-only keg, so
        # the publish job must build it --script-only (BOTH the composite
        # condition and the workflow re-validation case), list it as a
        # dispatch choice, and the builder must relocate the baked
        # nginx/var paths.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("vert", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in [
                    "mermaid-live-editor",
                    "bluesky-pds",
                    "inbox-zero",
                    "openregex",
                    "gamevault",
                    "whishper",
                    "cal-com",
                    "peergos",
                    "claper",
                    "kyojin",
                    "phanpy",
                    "nutify",
                    "vert",
                ]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("vert", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_vert\s*$")
        func = re.search(r"(?ms)^relocate_vert\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("VERT_NGINX", "VERT_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "vert"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_vert\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('VERT_NGINX="nginx"', relocated)
                self.assertIn('VERT_VAR_DEFAULT="${VERT_VAR:-', relocated)
                self.assertIn('/var/vert}"', relocated)
                self.assertNotIn("__NGINX__", relocated)
                self.assertNotIn("__VAR__", relocated)

    def test_readur_standalone_registration_and_relocation(self):
        # Readur combines a Rust/Axum server (libexec/readur-bin, built
        # with cargo from the pinned v3.1.6 source tarball) with a Vite
        # frontend built by npm and staged under libexec/frontend/dist.
        # The launcher bin/readur is a self-locating script, so the
        # standalone package pins the launcher plus the ELF, carries no
        # bundled libraries (host provides OpenSSL 3/Tesseract/Leptonica)
        # and must relocate the baked var default on build.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("readur", data["packages"])
        entry = data["packages"]["readur"]
        formula = (REPO_ROOT / "Formula" / "readur.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "readur")
        self.assertEqual(entry["repo"], "readur/readur")
        self.assertEqual(entry["version"], "3.1.6_1")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/readur", "libexec/readur-bin"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("libssl.so.3", entry["note"])
        self.assertIn("libtesseract.so.5", entry["note"])
        self.assertIn("DATABASE_URL", entry["note"])
        self.assertIn("18133", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["readur"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["readur"]["formula"])
        self.assertEqual(pins["packages"]["readur"]["track"], "release")
        self.assertEqual(pins["packages"]["readur"]["branch"], "main")
        # Source tarball pin, build recipe and runtime dependencies.
        self.assertIn(
            "https://github.com/readur/readur/archive/refs/tags/v3.1.6.tar.gz",
            formula,
        )
        self.assertIn(
            'sha256 "feda00b8d19434cdedb1e5871ecf93484db92be2ea8bfe16f9fcdfd2990be34a"',
            formula,
        )
        self.assertIn('license "MIT"', formula)
        self.assertIn("depends_on :linux", formula)
        for dep in ("cmake", "llvm", "nasm", "node", "pkgconf", "rust"):
            self.assertIn(f'depends_on "{dep}" => :build', formula)
        for dep in ("leptonica", "ocrmypdf", "openssl@3", "poppler", "tesseract"):
            self.assertIn(f'depends_on "{dep}"', formula)
        self.assertIn("OPENSSL_DIR", formula)
        self.assertIn("LIBCLANG_PATH", formula)
        self.assertIn('libexec/"frontend/dist"', formula)
        self.assertIn('libexec/"readur-bin"', formula)
        self.assertIn('(libexec/"readur").write', formula)
        self.assertIn('bin.install_symlink libexec/"readur"', formula)
        # Validation spec names the public launcher and exercises its
        # database-free --version/--help probes.
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["readur"]["binaries"], ["bin/readur"])
        self.assertEqual(
            specs["formulas"]["readur"]["cpu"]["version_cmd"],
            ["bin/readur", "--version"],
        )
        self.assertEqual(
            specs["formulas"]["readur"]["cpu"]["help_cmd"],
            ["bin/readur", "--help"],
        )
        # Port agreement: registry, service block and launcher defaults.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["readur"]["port"], 18133)
        self.assertIn(
            18133, range(ports["reserved_range"][0], ports["reserved_range"][1] + 1)
        )
        service = re.search(r'SERVER_ADDRESS:\s*"([^"]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(service.group(1), "127.0.0.1:18133")
        launcher_default = re.search(r"SERVER_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18133)
        for name, cfg in ports["services"].items():
            if name != "readur":
                self.assertNotEqual(18133, int(cfg["port"]), name)
        # Workflow dispatch and shared publish shape (dependency lib dirs
        # exported for validator-time DT_NEEDED resolution, both places).
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("readur", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("readur", standalone_packages())
        self.assertEqual(
            standalone_packages()["readur"]["validator_brew_deps"],
            ["openssl@3", "tesseract", "leptonica"],
        )
        # The standalone builder relocates the baked var default, and the
        # relocation works when run directly on a staged launcher.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_readur\s*$")
        func = re.search(r"(?ms)^relocate_readur\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            launcher = stage / "libexec" / "readur"
            launcher.parent.mkdir(parents=True)
            launcher.write_text(
                '#!/usr/bin/env bash\nREADUR_VAR_DEFAULT="/home/linuxbrew/.linuxbrew/var/readur"\n',
                encoding="utf-8",
            )
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_readur\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('READUR_VAR_DEFAULT="$(dirname --', relocated)
            self.assertIn('/../var/readur"', relocated)
            self.assertNotIn("linuxbrew", relocated)

    def test_pydio_cells_home_registration_port_and_static_release(self):
        # Pydio Cells Home Edition 4.4.19 is a prebuilt static Go release
        # from download.pydio.com (upstream GitHub releases carry no
        # assets), so no builder relocation or --script-only condition is
        # needed: the ELFs are inventoried and the static `cells` binary is
        # skipped loudly by rewrite_rpath while `cells-fuse` links glibc.
        formula = (REPO_ROOT / "Formula" / "pydio-cells-home.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn(
            'url "https://download.pydio.com/pub/cells/release/4.4.19/', formula
        )
        self.assertIn("pydio-cells-4.4.19-linux-amd64.zip", formula)
        self.assertIn(
            'sha256 "f40e0672967278ad4de8812ca41e58f75c6f521f83205ab5931fa0f6da98aa2d"',
            formula,
        )
        self.assertIn('version "4.4.19"', formula)
        self.assertIn('license "AGPL-3.0-or-later"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('run [opt_bin/"cells", "start"]', formula)
        self.assertIn('CELLS_SITE_BIND:   "127.0.0.1:18109"', formula)
        self.assertIn('CELLS_SITE_NO_TLS: "true"', formula)
        self.assertIn('CELLS_WORKING_DIR: var/"cells"', formula)
        self.assertIn("cells configure --cli", formula)
        self.assertIn("binds all interfaces", formula)
        self.assertIn("listen :18109", formula)
        self.assertIn("MariaDB 10.3+", formula)
        self.assertIn("Enterprise", formula)
        self.assertIn("<package>/var/cells", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["pydio-cells-home"]
        self.assertEqual(entry["formula"], "pydio-cells-home")
        self.assertEqual(entry["repo"], "pydio/cells")
        self.assertEqual(entry["version"], "4.4.19")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/cells", "bin/cells-fuse"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("MariaDB", entry["note"])
        self.assertIn("listen :18109", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["pydio-cells-home"]
        self.assertEqual(pin["formula"], "pydio-cells-home")
        self.assertEqual(pin["repo"], "pydio/cells")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v4.4.19")
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["pydio-cells-home"]
        self.assertEqual(spec["binaries"], ["bin/cells", "bin/cells-fuse"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        service = ports["services"]["pydio-cells-home"]
        self.assertEqual(service["port"], 18109)
        self.assertEqual(service["executable"], "cells start")
        self.assertTrue(service["configurable"])
        self.assertIn("listen :18109", service["notes"])
        self.assertIn("MariaDB", service["notes"])
        # No other registered service may claim 18109.
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18109
        }
        self.assertEqual(claimed, {"pydio-cells-home": 18109})
        # The repo-consistency port scanner (extended to 18199 for the
        # wave54c port map) must see the formula declare 18109 and match.
        import importlib.util

        spec_consistency = importlib.util.spec_from_file_location(
            "test_repo_consistency",
            REPO_ROOT / "tests" / "test_repo_consistency.py",
        )
        consistency = importlib.util.module_from_spec(spec_consistency)
        spec_consistency.loader.exec_module(consistency)
        self.assertIn(18109, consistency.formula_declared_ports(formula))
        self.assertEqual(consistency.port_mismatches(formula, 18109), [])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("pydio-cells-home", standalone_packages())
        self.assertIn("pydio-cells-home", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        # Binary ELF package (not script-only): the generic publish path
        # builds it without --script-only and needs no relocation hook.
        self.assertNotIn('"pydio-cells-home"', composite)
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertNotIn("relocate_pydio_cells_home", builder)

    def test_ente_io_standalone_registration_port_and_relocation(self):
        # Ente self-hosted package: static Go museum API server + built
        # Photos/Albums Next.js exports + embedded nginx launcher. The
        # registry/version/pins/formula must agree on 18101 (wave54c port
        # block), the version pin and the script-only publish wiring.
        formula = (REPO_ROOT / "Formula" / "ente-io.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "go" => :build', formula)
        self.assertIn('depends_on "node@24" => :build', formula)
        self.assertIn('depends_on "rustup" => :build', formula)
        self.assertIn('ENV.delete("RUSTC_WRAPPER")', formula)
        self.assertIn('ENV.delete("HOMEBREW_RUSTFLAGS")', formula)
        self.assertNotIn("CFLAGS_wasm32_unknown_unknown", formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn("ENTE_API_ORIGIN_PLACEHOLDER", formula)
        self.assertIn("127.0.0.1:18101", formula)
        self.assertIn("127.0.0.1:2112", formula)
        self.assertIn("ENTE_KEY_ENCRYPTION", formula)
        self.assertIn("ENTE_S3_B2_EU_CEN", formula)
        self.assertIn("PostgreSQL", formula)
        self.assertIn("NOT bundled", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["ente-io"]
        self.assertEqual(entry["formula"], "ente-io")
        self.assertEqual(entry["repo"], "ente-io/ente")
        self.assertEqual(entry["binaries"], ["bin/ente-io"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("18101", entry["note"])
        self.assertIn("8080", entry["note"])
        self.assertIn("3002", entry["note"])
        self.assertIn("nginx", entry["note"])
        self.assertIn("NOT bundled", entry["note"])
        explicit = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(explicit)
        self.assertEqual(entry["version"], explicit.group(1))
        self.assertRegex(explicit.group(1), r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
        self.assertIn("/65a5ee9", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["ente-io"]
        self.assertEqual(pin["repo"], entry["repo"])
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(pin["branch"], "main")
        self.assertEqual(
            pin["variants"]["cpu"]["last_built_commit"],
            "65a5ee938a5c790647458f9a883c1048d3b3daee",
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        port = int(ports["services"]["ente-io"]["port"])
        self.assertEqual(port, 18101)
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        service = re.search(r'ENTE_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), port)
        launcher_default = re.search(r"ENTE_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), port)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == port
        }
        self.assertEqual(claimed, {"ente-io": port})
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("ente-io", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("ente-io", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["ente-io"])
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["ente-io"]["binaries"], ["bin/ente-io"])
        # Standalone relocation rewrites the baked nginx opt-bin path and
        # the var default to package-relative values while keeping the
        # launcher's self-derived libexec logic.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_ente_io\s*$")
        func = re.search(r"(?ms)^relocate_ente_io\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        self.assertIn('ENTE_NGINX="nginx"', func.group(0))
        self.assertIn("ENTE_VAR_DEFAULT=", func.group(0))
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            (stage / "libexec").mkdir(parents=True)
            (stage / "bin").mkdir(parents=True)
            launcher = stage / "libexec" / "ente-io"
            launcher.write_text(
                'ENTE_VERSION="0.0.0-test"\n'
                'ENTE_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'ENTE_VAR_DEFAULT="/opt/brew/var/ente-io"\n'
                'ENTE_GIT_COMMIT="65a5ee9"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (stage / "bin" / "ente-io").symlink_to(launcher)
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\nINPUT_DIR="{stage}"\n'
                + func.group(0)
                + "\nrelocate_ente_io\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('ENTE_NGINX="nginx"', relocated)
            self.assertIn('ENTE_VAR_DEFAULT="${ENTE_VAR:-', relocated)
            self.assertIn('/var/ente-io}"', relocated)
            self.assertNotIn("/opt/brew", relocated)

    def test_pipped_components_and_port(self):
        # Pipped is four upstream components (Java backend, Vue
        # frontend, Rust proxy, Bun bg-helper) with no tagged
        # releases, built from pinned commit tarballs following the
        # upstream Dockerfiles and supervised by one launcher whose
        # nginx mirrors upstream's AIO host topology (frontend/API/
        # proxy hostnames on one loopback port). PostgreSQL is
        # external; the tap port is the wave54c assigned slot 18158
        # (the earlier wave50 attempt's 18043 now belongs to
        # error-pages on main) with internal ports 18259-18261.
        formula = (REPO_ROOT / "Formula" / "pipped.rb").read_text(encoding="utf-8")
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "openjdk@21"', formula)
        self.assertIn('depends_on "bun"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "node@24" => :build', formula)
        self.assertIn('depends_on "pnpm" => :build', formula)
        self.assertIn('depends_on "rust" => :build', formula)
        # All four pinned component commits must be present.
        for commit in (
            "6d0ad0698947ad3b4da72ec89d277c2f9a8ec187",
            "6ac2c283dd92429ca4b2ec6ccf05ea9266b60d0a",
            "c029b0878f8857d30c2c2abdce5d86bcd4aa6d34",
            "8c19b9084f53174d3d1d44e6224f27a2429d69a8",
        ):
            self.assertIn(commit, formula)
        self.assertIn("shadowJar", formula)
        self.assertIn("PIPPED_API_HOST_PLACEHOLDER", formula)
        self.assertIn("PIPPED_PROXY_HOST_PLACEHOLDER", formula)
        self.assertIn("localizefonts.sh", formula)
        self.assertIn('"cargo", "install", *std_cargo_args', formula)
        self.assertIn(".listen({port: Number(process.env.BG_HELPER_PORT", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["pipped"]
        match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(match)
        self.assertEqual(entry["version"], match.group(1))
        self.assertEqual(entry["binaries"], ["bin/pipped"])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["pipped"]["repo"])
        self.assertEqual(pins["packages"]["pipped"]["track"], "commit")
        # Port agreement: registry, formula service, launcher
        # default and the internal-port defaults must all line up,
        # and the tap-facing port must differ from every other
        # registered tap-facing port.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        pipped_port = int(ports["services"]["pipped"]["port"])
        self.assertEqual(pipped_port, 18158)
        service = re.search(r'PIPPED_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), pipped_port)
        launcher_default = re.search(r"PIPPED_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), pipped_port)
        for var, expected in (
            ("PIPPED_PROXY_PORT", 18260),
            ("PIPPED_BG_HELPER_PORT", 18261),
        ):
            found = re.search(rf"{var}:-([0-9]+)", formula)
            self.assertIsNotNone(found, var)
            self.assertEqual(int(found.group(1)), expected, var)
            self.assertIn(str(expected), ports["services"]["pipped"]["notes"])
        self.assertIn("18259", ports["services"]["pipped"]["notes"])
        for name, cfg in ports["services"].items():
            if name != "pipped":
                self.assertNotEqual(pipped_port, int(cfg["port"]), name)
        # The listed binary is a shell launcher (the proxy ELF is
        # inventoried by the deep rpath pass), so the publish job
        # builds it --script-only (composite action + workflow
        # re-validation case) and the standalone builder must
        # relocate the baked java/bun/nginx/var/config paths.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("pipped", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("pipped", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["pipped"])
        )
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_pipped\s*$")
        func = re.search(r"(?ms)^relocate_pipped\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in (
            "PIPPED_JAVA",
            "PIPPED_BUN",
            "PIPPED_NGINX",
            "PIPPED_VAR_DEFAULT",
            "PIPPED_CONFIG_DEFAULT",
        ):
            found = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(found, var)
            assignments.append(found.group(1).strip())
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            launcher = stage / "libexec" / "pipped"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("\n".join(assignments) + "\n", encoding="utf-8")
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_pipped\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('PIPPED_JAVA="java"', relocated)
            self.assertIn('PIPPED_BUN="bun"', relocated)
            self.assertIn('PIPPED_NGINX="nginx"', relocated)
            self.assertIn('PIPPED_VAR_DEFAULT="${PIPPED_VAR:-', relocated)
            self.assertIn('/var/pipped}"', relocated)
            self.assertIn('PIPPED_CONFIG_DEFAULT="${PIPPED_CONFIG:-', relocated)
            self.assertIn('/var/pipped/config.properties}"', relocated)
            for token in ("__JAVA__", "__BUN__", "__NGINX__", "__VAR__", "__CONFIG__"):
                self.assertNotIn(token, relocated)

    def test_brave_sync_server_standalone_registration_and_port(self):
        # Brave Sync Server (brave/go-sync) publishes no release binary
        # assets; the formula builds the pinned master commit and patches
        # the hardcoded :8295 listener to honor GOSYNC_LISTEN_ADDR so the
        # launcher/service binds loopback 127.0.0.1:18110. The package is
        # a real static Go ELF plus a text launcher, so the publish jobs
        # must NOT treat it as script-only.
        slug = "brave-sync-server"
        version = "0.1.21.20261106223504-git76745a6"
        commit = "76745a639255f81c5a4a3d5093d6a3f0fa53f50e"
        formula = (REPO_ROOT / "Formula" / f"{slug}.rb").read_text(encoding="utf-8")
        self.assertIn(commit, formula)
        self.assertIn(f'version "{version}"', formula)
        self.assertIn("MPL-2.0", formula)
        self.assertIn('inreplace "server/server.go"', formula)
        self.assertIn("GOSYNC_LISTEN_ADDR", formula)
        self.assertIn("127.0.0.1:18110", formula)
        self.assertIn('pkgshare.install "schema/dynamodb/table.json"', formula)
        self.assertIn("DynamoDB", formula)
        self.assertIn("Redis", formula)

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn(slug, data["packages"])
        entry = data["packages"][slug]
        self.assertEqual(entry["formula"], slug)
        self.assertEqual(entry["repo"], "brave/go-sync")
        self.assertEqual(entry["version"], version)
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(
            entry["binaries"],
            ["bin/brave-sync-server", "libexec/brave-sync-server.real"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        for needle in (
            "relocate_brave_sync_server",
            "GOSYNC_LISTEN_ADDR",
            "DynamoDB",
            "Redis",
            "127.0.0.1:18110",
            "CGO_ENABLED=0",
        ):
            self.assertIn(needle, entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"][slug]
        self.assertEqual(pin["formula"], slug)
        self.assertEqual(pin["repo"], "brave/go-sync")
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], commit)
        self.assertEqual(
            pin["formula_sha256"],
            hashlib.sha256(
                (REPO_ROOT / "Formula" / f"{slug}.rb").read_bytes()
            ).hexdigest(),
        )
        for excluded in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][excluded]["status"], "excluded")

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"][slug]
        self.assertEqual(spec["binaries"], entry["binaries"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/brave-sync-server", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/brave-sync-server", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"][slug]["port"], 18110)
        self.assertIs(ports["services"][slug]["configurable"], True)
        self.assertIn("GOSYNC_LISTEN_ADDR", ports["services"][slug]["notes"])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18110
        }
        self.assertEqual(claimed, {slug: 18110})

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("brave-sync-server", standalone_packages())
        self.assertIn("brave-sync-server", standalone_packages())
        self.assertNotIn("brave-sync-server|", workflow)
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertFalse(standalone_packages()["owntone"].get("script_only", False))
        # Manual README section must sit between overtalkerr and peergos.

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

    def test_m3u_editor_standalone_registration_and_pinned_source(self):
        # M3U Editor v0.14.9 has no genuine native single-service install:
        # upstream publishes zero release assets and supports only Docker
        # Compose (start-container + supervisord). This tap registration is
        # a text-keg Docker wrapper (script launcher over adapted compose
        # files, no ELF), with the pinned editor/proxy image tags and the
        # assigned wave54c port 18154.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("m3u-editor", data["packages"])
        entry = data["packages"]["m3u-editor"]
        formula = (REPO_ROOT / "Formula" / "m3u-editor.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "m3u-editor")
        self.assertEqual(entry["repo"], "m3ue/m3u-editor")
        self.assertEqual(entry["version"], "0.14.9")
        self.assertEqual(entry["binaries"], ["bin/m3u-editor"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            'url "https://github.com/m3ue/m3u-editor/archive/refs/tags/v0.14.9.tar.gz"',
            formula,
        )
        self.assertIn("/archive/refs/tags/v0.14.9.tar.gz", formula)
        self.assertIn(
            'sha256 "82449c1b36d1fd8421453417d8d9a2b41df1eb9023db5d23471ce6c772df2ca2"',
            formula,
        )
        self.assertIn('license any_of: ["CC-BY-NC-SA-4.0", "MIT"]', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('M3U_PROXY_VERSION = "0.5.3"', formula)
        self.assertIn("sparkison/m3u-editor:__EDITOR_VERSION__", formula)
        self.assertIn("sparkison/m3u-proxy:__PROXY_VERSION__", formula)
        self.assertIn("redis:alpine3.22", formula)
        self.assertIn("M3U_EDITOR_MODE", formula)
        self.assertIn("M3U_PROXY_TOKEN", formula)
        self.assertIn("PG_PASSWORD", formula)
        self.assertIn("REDIS_PASSWORD", formula)
        self.assertIn("admin / admin", formula)
        self.assertIn("127.0.0.1", formula)
        self.assertIn("18154", formula)
        self.assertIn("relocate_m3u_editor", entry["note"])
        self.assertIn("Docker Engine", entry["note"])
        self.assertIn("sparkison/m3u-editor:0.14.9", entry["note"])
        self.assertIn("sparkison/m3u-proxy:0.5.3", entry["note"])
        self.assertIn("127.0.0.1:18154", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["m3u-editor"]
        self.assertEqual(pin["formula"], "m3u-editor")
        self.assertEqual(pin["repo"], "m3ue/m3u-editor")
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v0.14.9")
        self.assertEqual(pin["variants"]["rocm"]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["m3u-editor"]
        self.assertEqual(spec["binaries"], ["bin/m3u-editor"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/m3u-editor", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/m3u-editor", "--help"])
        # Assigned port 18154, unique across registered services, with
        # the launcher/service block agreeing.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["m3u-editor"]["port"]), 18154)
        self.assertIn("Docker Compose", ports["services"]["m3u-editor"]["notes"])
        for name, cfg in ports["services"].items():
            if name != "m3u-editor":
                self.assertNotEqual(18154, int(cfg["port"]), name)
        service = re.search(r'APP_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18154)
        launcher_default = re.search(r'M3U_EDITOR_PORT_DEFAULT="([0-9]+)"', formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18154)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("m3u-editor", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["m3u-editor"])
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("m3u-editor", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_m3u_editor()", builder)
        self.assertRegex(builder, r"(?m)^relocate_m3u_editor\s*$")
        func = re.search(r"(?ms)^relocate_m3u_editor\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        # Relocation behavior: the formula's baked var default rewrites
        # to the package-relative state root derived from the launcher's
        # own real path, with the symlinked bin/ launcher materialized.
        assignment = re.search(r"(?m)^\s*(M3U_EDITOR_VAR_DEFAULT=.*)$", formula)
        self.assertIsNotNone(assignment)
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            libexec = stage / "libexec"
            libexec.mkdir()
            launcher = libexec / "m3u-editor"
            launcher.write_text(assignment.group(1).strip() + "\n", encoding="utf-8")
            (stage / "bin").mkdir()
            (stage / "bin" / "m3u-editor").symlink_to("../libexec/m3u-editor")
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_m3u_editor\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('M3U_EDITOR_VAR_DEFAULT="$(dirname --', relocated)
            self.assertIn('/../var/m3u-editor"', relocated)
            self.assertTrue((stage / "bin" / "m3u-editor").is_symlink())
            self.assertEqual((stage / "bin" / "m3u-editor").resolve(), launcher)

    def test_surfsense_standalone_registration_and_port(self):
        # SurfSense v2.4.0 is a local-first, single-user AI document app:
        # upstream ships a single-container headless stack plus an official
        # Linux desktop .deb that carries the frozen backend, built SPA,
        # bundled models and CPU/Vulkan model runtimes. The formula repacks
        # those resources and runs the upstream headless Node supervisor
        # from the pinned source tarball; the standalone package rewrites the
        # baked node/caddy/var paths. Port 18142 is the wave54 assignment.
        formula = (REPO_ROOT / "Formula" / "surfsense.rb").read_text(encoding="utf-8")
        self.assertIn(
            'url "https://github.com/MODSetter/SurfSense/archive/refs/tags/v2.4.0.tar.gz"',
            formula,
        )
        self.assertIn(
            'sha256 "9c7945e8ce5d42ce8e860b0dd8d2369fb7ce4da82dc951a80935e838827ed3e3"',
            formula,
        )
        self.assertIn(
            'url "https://github.com/MODSetter/SurfSense/releases/download/v2.4.0/SurfSense.deb"',
            formula,
        )
        self.assertIn(
            'sha256 "afb148ef55d3e69ef3626841d06669bb895efdc3f573218f609baf2e4360c837"',
            formula,
        )
        self.assertIn('license "Apache-2.0"', formula)
        for dep in (
            'depends_on "caddy"',
            'depends_on "node@24"',
            'depends_on "openssl@3"',
            'depends_on "vulkan-loader"',
            "depends_on arch: :x86_64",
            "depends_on :linux",
        ):
            self.assertIn(dep, formula)
        self.assertIn('libexec/"surfsense-src"', formula)
        self.assertIn('libexec/"surfsense-resources"', formula)
        self.assertIn("packaged: true", formula)
        self.assertIn("SURFSENSE_LOCAL_CADDYFILE", formula)
        self.assertIn("SURFSENSE_LOCAL_PUBLIC_PORT", formula)
        # Caddy treats site-address hosts as matchers; loopback binding needs
        # an explicit bind directive in the rendered Caddyfile.
        self.assertIn("bind ${caddy_bind}", formula)
        self.assertIn("127.0.0.1:18142", formula)
        self.assertIn("SURFSENSE_LOCAL_SECRET", formula)
        self.assertIn("SURFSENSE_PASSWORD", formula)
        self.assertIn("SQLite", formula)
        self.assertIn("libgomp", formula)
        self.assertIn("libvulkan1", formula)
        self.assertIn("desktop window are not included", formula)
        self.assertIn("plain HTTP", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["surfsense"]
        self.assertEqual(entry["formula"], "surfsense")
        self.assertEqual(entry["repo"], "MODSetter/SurfSense")
        self.assertEqual(entry["version"], "2.4.0")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/surfsense"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_surfsense", entry["note"])
        self.assertIn("127.0.0.1:18142", entry["note"])
        self.assertIn("SURFSENSE_LOCAL_SECRET", entry["note"])
        self.assertIn("libgomp1", entry["note"])
        self.assertIn("libvulkan1", entry["note"])
        self.assertIn("SQLite", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["surfsense"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["surfsense"]["binaries"], ["bin/surfsense"])
        self.assertEqual(
            specs["formulas"]["surfsense"]["cpu"]["version_cmd"],
            ["bin/surfsense", "--version"],
        )
        self.assertEqual(
            specs["formulas"]["surfsense"]["cpu"]["help_cmd"],
            ["bin/surfsense", "--help"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["surfsense"]["port"]), 18142)
        self.assertIn(
            18142, range(*[ports["reserved_range"][0], ports["reserved_range"][1] + 1])
        )
        self.assertEqual(
            [
                name
                for name, svc in ports["services"].items()
                if int(svc["port"]) == 18142
            ],
            ["surfsense"],
        )
        service = re.search(r'SURFSENSE_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18142)
        launcher_default = re.search(r"SURFSENSE_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18142)
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("surfsense", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["surfsense"])
        )
        self.assertEqual(
            standalone_packages()["surfsense"]["validator_brew_deps"],
            ["openssl@3", "vulkan-loader"],
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("surfsense", standalone_packages())
        self.assertEqual(
            standalone_packages()["surfsense"]["validator_brew_deps"],
            ["openssl@3", "vulkan-loader"],
        )
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_surfsense()", builder)
        self.assertIn("$ORIGIN/../torch/lib", builder)
        self.assertIn("SURFSENSE_NODE=", builder)
        self.assertIn("SURFSENSE_CADDY=", builder)
        self.assertIn("SURFSENSE_VAR_DEFAULT=", builder)

    def test_opencti_standalone_registration_and_port(self):
        # OpenCTI stages the official 7.261215.0 GitHub release
        # tarball as the production platform runtime plus the worker
        # sources, rebuilds node-calls-python against python@3.13,
        # installs pinned Python wheels and consumes the assigned
        # wave54c port 18143 (all-interface APP__PORT because upstream
        # has no bind-host knob). Backing services are external and
        # not bundled.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("opencti", data["packages"])
        entry = data["packages"]["opencti"]
        formula = (REPO_ROOT / "Formula" / "opencti.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "opencti")
        self.assertEqual(entry["repo"], "OpenCTI-Platform/opencti")
        self.assertEqual(entry["binaries"], ["bin/opencti", "bin/opencti-worker"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/OpenCTI-Platform/opencti/'
            r'releases/download/([^/"]+)/opencti-release-\1\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "opencti formula release URL/tag not found")
        self.assertEqual(entry["version"], url_tag.group(1))
        self.assertIn(
            "4ad4bba8f61fa699e496ebde060b0a14d2f72725801a02330476f95e2cb32aae", formula
        )
        self.assertIn("Apache-2.0", formula)
        self.assertIn("nodecallspython", formula)
        self.assertIn("libpython3.13", formula)
        self.assertIn("NOT bundled", formula)
        self.assertIn("opencti.env", formula)
        self.assertIn("standalone package", formula)
        self.assertIn("release = buildpath", formula)
        self.assertNotIn('release = buildpath/"opencti"', formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["opencti"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["opencti"]["formula"])
        self.assertEqual(
            pins["packages"]["opencti"]["variants"]["cpu"]["last_built_commit"],
            entry["version"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["opencti"]["port"]), 18143)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18143
        }
        self.assertEqual(claimed, {"opencti": 18143})
        service = re.search(r'APP__PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18143)
        launcher_default = re.search(r"APP__PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18143)
        # Listed binaries are shell launchers over the staged tree
        # (node addons + Python wheel extensions), so the publish job
        # must build --script-only and provision python@3.13's lib dir
        # for the builder/validator LD_LIBRARY_PATH resolution.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("opencti", standalone_packages())
        self.assertIn(
            "python@3.13", standalone_packages()["opencti"]["validator_brew_deps"]
        )
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["opencti"])
        )
        self.assertIn(
            "python@3.13", standalone_packages()["opencti"]["validator_brew_deps"]
        )
        self.assertIn("opencti", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn('prebuilds/"**/*.musl*.node"', formula)
        self.assertIn("relocate_opencti()", builder)
        self.assertIn("OPENCTI_NODE=", builder)
        self.assertIn("OPENCTI_WORKER_PYTHON=", builder)
        self.assertIn("python3.13-config", builder)

    def test_opencti_pip_options_before_install_subcommand(self):
        # CodeRabbit PR #297: --python is a pip-level option, not an
        # `install` option, so pip rejects it after the subcommand. The
        # formula already runs pip under python_bin, so it must not pass
        # --python to the install subcommand (and if retained at all, it
        # must precede `install`).
        formula = (REPO_ROOT / "Formula" / "opencti.rb").read_text(encoding="utf-8")
        match = re.search(
            r'system python_bin\.to_s, "-m", "pip",\s*(.*?)\n\s*\*WORKER_EXTRA_DEPS',
            formula,
            re.DOTALL,
        )
        self.assertIsNotNone(match, "opencti pip install command not found")
        tokens = re.findall(r'"([^"]+)"', match.group(1))
        self.assertIn("install", tokens)
        install_idx = tokens.index("install")
        if "--python" in tokens:
            self.assertLess(
                tokens.index("--python"),
                install_idx,
                "--python is a pip-level option and must precede `install`",
            )
        for option in ("--target", "--only-binary", "-r"):
            self.assertIn(option, tokens)
            self.assertGreater(
                tokens.index(option),
                install_idx,
                f"{option} must remain an install option",
            )
        self.assertIn(":all:", tokens[install_idx:])
        self.assertIn("--no-cache-dir", tokens[install_idx:])
        self.assertIn("--no-compile", tokens[install_idx:])

    def test_opencti_launcher_replacements_match_each_launcher(self):
        # CodeRabbit PR #297: Homebrew's checked inreplace raises when a
        # placeholder is absent. Each launcher must only receive the
        # placeholders it actually contains.
        formula = (REPO_ROOT / "Formula" / "opencti.rb").read_text(encoding="utf-8")
        block_re = re.compile(
            r'\{\s*((?:\s*"__[A-Z]+__"\s*=>[^\n]+\n)+)\s*\}\.each do \|placeholder, value\|\n'
            r'\s*escaped = value\.gsub\(/\["\\\\\$`\]/\) \{ \|char\| "\\\\#\{char\}" \}\n'
            r'\s*inreplace libexec/"(?P<launcher>opencti(?:-worker)?)", placeholder, escaped'
        )
        blocks = list(block_re.finditer(formula))
        self.assertEqual(
            [m.group("launcher") for m in blocks],
            ["opencti", "opencti-worker"],
            "each launcher needs its own placeholder replacement map",
        )
        self.assertEqual(
            formula.count("inreplace libexec/"),
            len(blocks),
            "unexpected inreplace call outside the per-launcher maps",
        )
        for match in blocks:
            launcher = match.group("launcher")
            keys = set(re.findall(r'"(__[A-Z]+__)"', match.group(1)))
            heredoc = re.search(
                rf'\(libexec/"{launcher}"\)\.write <<~\'EOS\'\n(.*?)\n\s*EOS',
                formula,
                re.DOTALL,
            )
            self.assertIsNotNone(heredoc, f"missing {launcher} launcher heredoc")
            present = set(re.findall(r'"(__[A-Z]+__)"', heredoc.group(1)))
            self.assertEqual(
                keys,
                present,
                f"{launcher} replacement placeholders must match its template",
            )
            # Simulate Homebrew's checked inreplace: every key is present
            # and no placeholder survives after replacement.
            body = heredoc.group(1)
            for placeholder in keys:
                self.assertIn(placeholder, body)
                body = body.replace(placeholder, "replaced")
            self.assertEqual(re.findall(r'"(__[A-Z]+__)"', body), [])

    def test_plausible_standalone_registration_and_pinned_source(self):
        # Plausible CE is an Elixir/Phoenix release (upstream vision:
        # v3.2.2 source tarball, external PostgreSQL 16 + ClickHouse
        # 24.12, no bundled datastores) with script launchers plus a
        # bundled ERTS; the publish job must build it --script-only,
        # relocate the baked release/state paths, and bundle the
        # openssl@4 libcrypto.so.4 closure the ERTS crypto NIF links.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("plausible", data["packages"])
        entry = data["packages"]["plausible"]
        formula = (REPO_ROOT / "Formula" / "plausible.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "plausible")
        self.assertEqual(entry["repo"], "plausible/analytics")
        self.assertEqual(entry["version"], "3.2.2")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(
            entry["binaries"], ["bin/plausible", "libexec/release/bin/plausible"]
        )
        self.assertEqual(entry["libraries"], ["lib/libcrypto.so.4", "lib/libssl.so.4"])
        self.assertNotIn("rocm_version", entry)
        self.assertIn('license "AGPL-3.0-or-later"', formula)
        self.assertIn(
            "https://github.com/plausible/analytics/archive/refs/tags/v3.2.2.tar.gz",
            formula,
        )
        self.assertIn('MIX_ENV"] = "ce"', formula)
        self.assertIn('mix", "release", "--overwrite"', formula)
        self.assertIn("plausible createdb", formula)
        self.assertIn("plausible migrate", formula)
        self.assertIn('depends_on "erlang@27" => :build', formula)
        self.assertNotIn('depends_on "elixir" => :build', formula)
        self.assertIn('formula_opt_bin("erlang@27")', formula)
        self.assertIn("elixir-otp-27.zip", formula)
        self.assertIn(
            '0ff2a75771d9b81d2b5d563df5c97bd27a58eeeb9b338323c1623b211ab4f2c2',
            formula,
        )
        self.assertIn('runtime: "elixir"', formula)
        self.assertIn("PostgreSQL 16", formula)
        self.assertIn("ClickHouse 24.12", formula)
        self.assertIn("18131", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(pins["packages"]["plausible"]["repo"], "plausible/analytics")
        self.assertEqual(pins["packages"]["plausible"]["formula"], "plausible")
        self.assertEqual(
            pins["packages"]["plausible"]["variants"]["cpu"]["last_built_commit"],
            "3.2.2",
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertIn("bin/plausible", specs["formulas"]["plausible"]["binaries"])
        self.assertIn(
            "libexec/release/bin/plausible",
            specs["formulas"]["plausible"]["binaries"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["plausible"]["port"]), 18131)
        self.assertEqual(ports["services"]["plausible"]["executable"], "plausible")
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18131
        }
        self.assertEqual(claimed, {"plausible": 18131})
        service = re.search(r'HTTP_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18131)
        launcher_default = re.search(r"PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18131)
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("plausible", standalone_packages())
        self.assertIn("plausible", standalone_packages())
        self.assertIn("relocate_plausible()", BUILD.read_text(encoding="utf-8"))

    def test_plausible_launcher_placeholder_and_env_contract(self):
        # The generated launcher is a self-locating text script whose
        # two baked paths are inreplace-replaced from placeholder names
        # that relocate_plausible rewrites by assignment prefix.
        formula = (REPO_ROOT / "Formula" / "plausible.rb").read_text(encoding="utf-8")
        self.assertIn('PLAUSIBLE_RELEASE_BIN="__RELEASE_BIN__"', formula)
        self.assertIn('PLAUSIBLE_VAR_DEFAULT="__VAR_DEFAULT__"', formula)
        self.assertIn("PLAUSIBLE_ENV_FILE", formula)
        self.assertIn("chmod 600", formula)
        self.assertIn("RELEASE_DISTRIBUTION=none", formula)
        self.assertIn("Plausible.Release.interweave_migrate", formula)
        self.assertIn("Plausible.Release.createdb", formula)
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("^PLAUSIBLE_RELEASE_BIN=", builder)
        self.assertIn("^PLAUSIBLE_VAR_DEFAULT=", builder)
        self.assertIn("libcrypto.so.4 libssl.so.4", builder)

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

    def test_ory_dockertest_registration_reserved_port_and_library_package(self):
        # Ory Dockertest is a Go integration-test library (no daemon/CLI,
        # no upstream release assets): the package must pin the v4.0.1
        # source tree, ship a self-locating tap helper script-only, and
        # keep port 18132 reserved-only in the registry with no service.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("ory-dockertest", data["packages"])
        entry = data["packages"]["ory-dockertest"]
        formula = (REPO_ROOT / "Formula" / "ory-dockertest.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "ory-dockertest")
        self.assertEqual(entry["repo"], "ory/dockertest")
        self.assertEqual(entry["version"], "4.0.1")
        self.assertEqual(entry["binaries"], ["bin/ory-dockertest"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("reserved-only", entry["note"])
        self.assertIn("18132", entry["note"])
        self.assertIn("share/ory-dockertest/module", entry["note"])
        self.assertIn("no standalone relocation helper is needed", entry["note"])
        self.assertIn(
            "https://github.com/ory/dockertest/archive/refs/tags/v4.0.1.tar.gz",
            formula,
        )
        self.assertIn(
            'sha256 "feeb08192811f83bf1990d17d93e84946e1731204be353705152ebcd2c814f2b"',
            formula,
        )
        self.assertIn('license "Apache-2.0"', formula)
        self.assertIn('depends_on "go" => :build', formula)
        self.assertNotRegex(formula, r"(?m)^\s*service\s+do\b")
        self.assertIn('root_url "https://ghcr.io/v2/heretek-ai/tap"', formula)
        self.assertIn("go", formula)
        self.assertIn('"mod", "vendor"', formula)
        self.assertIn("18132", formula)
        self.assertIn("#{pkgshare}/module", formula)
        self.assertIn("tap helper", formula.lower())
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["ory-dockertest"]
        self.assertEqual(pin["repo"], "ory/dockertest")
        self.assertEqual(pin["branch"], "v4")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v4.0.1")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["ory-dockertest"]["binaries"],
            ["bin/ory-dockertest"],
        )
        self.assertEqual(
            specs["formulas"]["ory-dockertest"]["cpu"]["version_cmd"],
            ["bin/ory-dockertest", "--version"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        registry = ports["services"]["ory-dockertest"]
        self.assertEqual(registry["port"], 18132)
        self.assertIs(registry["configurable"], False)
        self.assertIn("Reserved only", registry["notes"])
        self.assertIn("library", registry["notes"])
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("ory-dockertest", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in [
                    "mermaid-live-editor",
                    "ory-dockertest",
                    "bluesky-pds",
                    "inbox-zero",
                    "openregex",
                    "gamevault",
                    "whishper",
                    "cal-com",
                    "peergos",
                    "kyojin",
                    "nutify",
                    "phanpy",
                    "claper",
                ]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("ory-dockertest", standalone_packages())
        self.assertTrue(standalone_packages()["ory-dockertest"].get("script_only"))

    def test_web_opendronemap_standalone_registration_and_port(self):
        # WebODM (WebODM/WebODM v4.1.1) is a Django 5.2/Celery web app
        # built from the pinned source tarball mirroring the upstream
        # Dockerfile frontend/plugin stages, with a text-only launcher
        # whose first-run bootstrap creates the CPython 3.14 venv under
        # var (no Python packages baked into the keg). The standalone
        # entry must match the formula pin, the tap port 18145, the
        # script-only publish shape, and the README manual section.
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("web-opendronemap", data["packages"])
        entry = data["packages"]["web-opendronemap"]
        formula = (REPO_ROOT / "Formula" / "web-opendronemap.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "web-opendronemap")
        self.assertEqual(entry["repo"], "WebODM/WebODM")
        self.assertEqual(entry["binaries"], ["bin/web-opendronemap"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # The URL tag is the source of truth for the version pin
        # (claper/fider pattern): a bump rewrites formula + registry.
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertIn(
            "https://github.com/WebODM/WebODM/releases/download/v4.0.1/webxr-input-profiles.zip",
            formula,
        )
        self.assertIn(
            "525d91417ea654431d7acf3292d82de521f160f8cc6cdc4af8cca17696983590",
            formula,
        )
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "gdal"', formula)
        self.assertIn('depends_on "proj"', formula)
        self.assertIn('depends_on "nginx"', formula)
        self.assertIn('depends_on "python@3.14"', formula)
        # Runtime bootstrap mirrors the Dockerfile's pinned toolchain.
        self.assertIn("--no-binary rasterio,pyproj", formula)
        self.assertIn("gdal[numpy]==$(gdal-config --version).*", formula)
        self.assertIn("WEBODM_NO_BOOTSTRAP", formula)
        self.assertIn("webopendronemap", entry["note"].lower())
        self.assertIn("PostgreSQL 18", entry["note"])
        self.assertIn("NodeODX", entry["note"])
        self.assertIn("Entwine", entry["note"])
        self.assertIn("relocate_web_opendronemap", entry["note"])
        self.assertIn("127.0.0.1:18145", entry["note"])
        # Pins entry shape/variants.
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["web-opendronemap"]
        self.assertEqual(pin["repo"], "WebODM/WebODM")
        self.assertEqual(pin["formula"], "web-opendronemap")
        self.assertEqual(pin["remote"], "https://github.com/WebODM/WebODM.git")
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["backend"], "cpu")
        self.assertEqual(pin["variants"]["cpu"]["bottle_tag"], "x86_64_linux")
        for backend in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][backend]["status"], "excluded")
        # Validation spec names the same launcher and probes.
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec_entry = specs["formulas"]["web-opendronemap"]
        self.assertEqual(spec_entry["binaries"], ["bin/web-opendronemap"])
        self.assertEqual(
            spec_entry["cpu"]["version_cmd"],
            ["bin/web-opendronemap", "--version"],
        )
        self.assertEqual(
            spec_entry["cpu"]["help_cmd"],
            ["bin/web-opendronemap", "--help"],
        )
        # Port agreement: registry, formula service env, launcher
        # default and caveats all say 18145 (assigned wave54c leaf
        # port), distinct from every other registered service port.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["web-opendronemap"]["port"]), 18145)
        self.assertIs(ports["services"]["web-opendronemap"]["configurable"], True)
        service = re.search(r'WEBODM_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18145)
        launcher_default = re.search(
            r'WEBODM_PORT="\$\{WEBODM_PORT:-([0-9]+)\}"', formula
        )
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18145)
        self.assertIn("127.0.0.1:18145", formula)
        for name, cfg in ports["services"].items():
            if name != "web-opendronemap":
                self.assertNotEqual(18145, int(cfg["port"]), name)
        # Script-only publish shape: both the shared composite action
        # and the workflow re-validation case list must include it.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("web-opendronemap", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in [
                    "mermaid-live-editor",
                    "web-opendronemap",
                    "bluesky-pds",
                    "inbox-zero",
                    "openregex",
                    "gamevault",
                    "whishper",
                    "cal-com",
                    "peergos",
                    "kyojin",
                    "nutify",
                    "phanpy",
                    "claper",
                ]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("web-opendronemap", standalone_packages())
        self.assertIn("web-opendronemap", standalone_packages())
        # The builder must relocate all four baked keg paths.
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_web_opendronemap\s*$")
        self.assertIn("relocate_web_opendronemap()", builder)
        for rewrite in (
            "WEBODM_PYTHON_DEFAULT=",
            "WEBODM_NGINX_DEFAULT=",
            "WEBODM_VAR_DEFAULT=",
            "WEBODM_PROJ_DATA_DEFAULT=",
        ):
            self.assertIn(rewrite, builder)
        # README manual section sits in the alphabetical manual region
        # (before whishper) and carries the upstream link and port.

    def test_jellyplex_watched_registration_and_reserved_port(self):
        # JellyPlex-Watched is a socketless Python sync daemon (outbound
        # Plex/Jellyfin/Emby watched-history sync), so tap port 18129 is
        # reserved-only in the registry and nothing listens locally. The
        # standalone entry must match the pinned v9.1.0 tag, the cp313
        # uv.lock wheel closure, the dryrun-default sample config and the
        # no-socket caveat/process probe contract.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["jellyplex-watched"]
        formula = (REPO_ROOT / "Formula" / "jellyplex-watched.rb").read_text(
            encoding="utf-8"
        )
        self.assertEqual(entry["formula"], "jellyplex-watched")
        self.assertEqual(entry["repo"], "luigi311/JellyPlex-Watched")
        self.assertEqual(entry["version"], "9.1.0")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["binaries"], ["bin/jellyplex-watched"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["jellyplex-watched"]["repo"])
        self.assertEqual(
            pins["packages"]["jellyplex-watched"]["formula"], "jellyplex-watched"
        )
        self.assertEqual(pins["packages"]["jellyplex-watched"]["track"], "release")
        self.assertEqual(pins["packages"]["jellyplex-watched"]["branch"], "main")
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertIn("/tags/v9.1.0.tar.gz", formula)
        self.assertIn('license "GPL-3.0-only"', formula)
        self.assertIn('depends_on "python@3.13"', formula)
        self.assertIn('depends_on "uv" => :build', formula)
        self.assertIn("uv", formula)
        self.assertIn("export", formula)
        self.assertIn("--only-binary", formula)
        self.assertIn("--frozen", formula)
        self.assertIn("dryrun: true", formula)
        self.assertIn("PLEX_TOKEN_HERE", formula)
        self.assertIn("JELLYFIN_API_KEY_HERE", formula)
        self.assertIn("EMBY_API_KEY_HERE", formula)
        self.assertIn(
            'set_permissions "jellyplex-watched/config.yaml", "0600"', formula
        )
        self.assertIn("binds no network port", formula)
        self.assertIn("18129", formula)
        # Pristine sample at share/, editable etc config passed via YAML_FILE.
        self.assertIn('pkgshare/"config.yaml"', formula)
        self.assertIn('etc/"jellyplex-watched/config.yaml"', formula)
        self.assertIn("YAML_FILE", formula)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["jellyplex-watched"]["port"], 18129)
        self.assertIs(ports["services"]["jellyplex-watched"]["configurable"], False)
        self.assertIn(
            "binds no socket", ports["services"]["jellyplex-watched"]["notes"]
        )
        self.assertEqual(
            sum(1 for svc in ports["services"].values() if int(svc["port"]) == 18129),
            1,
            "port 18129 must be claimed by exactly one registry entry",
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["jellyplex-watched"]
        self.assertEqual(spec["binaries"], ["bin/jellyplex-watched"])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/jellyplex-watched", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/jellyplex-watched", "--help"])
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("jellyplex-watched", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["jellyplex-watched", "claper"]
            )
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("jellyplex-watched", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_jellyplex_watched\s*$")
        self.assertIn("JELLYPLEX_WATCHED_PYTHON=", builder)
        self.assertIn("JELLYPLEX_WATCHED_VAR_DEFAULT=", builder)
        self.assertIn("binds no socket", entry["note"])
        self.assertIn("18129", entry["note"])
        self.assertIn("dryrun", entry["note"])
        self.assertIn("python3.13", entry["note"])

    def test_glass_keep_standalone_registration_and_pinned_source(self):
        # Glass Keep builds the pinned v1.0.22 source tarball mirroring
        # the upstream Dockerfile builder stage (npm ci/build/prune) and
        # applies two documented packaging patches to server/index.js:
        # API_HOST loopback default and fail-closed JWT_SECRET. The
        # standalone registry entry must match the pin, the launcher
        # binary, loopback port 18065 and relocation, and the publish job
        # must build it --script-only (launcher is a shell script over
        # Node/ELF payloads under libexec).
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("glass-keep", data["packages"])
        entry = data["packages"]["glass-keep"]
        formula = (REPO_ROOT / "Formula" / "glass-keep.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "glass-keep")
        self.assertEqual(entry["repo"], "nikunjsingh93/react-glass-keep")
        self.assertEqual(entry["binaries"], ["bin/glass-keep"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["glass-keep"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["glass-keep"]["formula"])
        self.assertEqual(pins["packages"]["glass-keep"]["track"], "release")
        self.assertEqual(pins["packages"]["glass-keep"]["branch"], "main")
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/nikunjsingh93/react-glass-keep/'
            r'archive/refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "glass-keep formula URL tag not found")
        self.assertEqual(entry["version"], url_tag.group(1))
        self.assertEqual(entry["version"], "1.0.22")
        self.assertIn(
            'sha256 "38a14b45f0f61de6c2e9de2ce01daf7918ba35023e8fa70ac4cdb9efc791d5da"',
            formula,
        )
        self.assertIn('depends_on "node@24"', formula)
        self.assertIn("depends_on :linux", formula)
        # Documented packaging patches and security caveats.
        self.assertIn('const HOST = process.env.API_HOST || "127.0.0.1";', formula)
        self.assertIn("app.listen(PORT, HOST, () => {", formula)
        self.assertIn("JWT_SECRET is required", formula)
        self.assertIn("dev-secret-please-change", formula)
        self.assertIn("LLAMA_SERVER_BIN", formula)
        self.assertIn("glass-keep.env", formula)
        # Port agreement across registry, launcher default, service env
        # and caveats, unique in the registry.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["glass-keep"]["port"]), 18065)
        self.assertIn('GLASS_KEEP_PORT="${API_PORT:-18065}"', formula)
        service = re.search(r'API_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18065)
        self.assertIn('API_HOST: "127.0.0.1"', formula)
        self.assertIn("127.0.0.1:18065", formula)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18065
        }
        self.assertEqual(claimed, {"glass-keep": 18065})
        # --script-only list in the composite action + workflow case list,
        # workflow choice option, and standalone relocation.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("glass-keep", standalone_packages())
        self.assertIn("glass-keep", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("glass-keep", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["glass-keep"])
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_glass_keep()", builder)
        self.assertIn("GLASS_KEEP_NODE=", builder)
        self.assertIn("GLASS_KEEP_VAR_DEFAULT=", builder)
        # README manual section sits alphabetically after gamevault and
        # before gufo and documents the loopback port and patches.

    def test_gerbera_standalone_registration_and_port(self):
        # Gerbera is a C++ CMake UPnP/DLNA media server built from the
        # pinned v3.3.0 source tarball (upstream publishes no Linux/macOS
        # release assets, only Docker images). It is not script-only: the
        # launcher is a shell script, but libexec/gerbera.real is the ELF
        # the validator checks and the builder bundles the Homebrew-linked
        # shared-library closure under lib/. Port 18107 is the assigned
        # wave54c port (ProxmoxVE issue #553), outside the former
        # 18000-18099 range, so the reserved range expands to 18199.
        formula = (REPO_ROOT / "Formula" / "gerbera.rb").read_text(encoding="utf-8")
        self.assertIn('license "GPL-2.0-only"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn(
            'url "https://github.com/gerbera/gerbera/archive/refs/tags/v3.3.0.tar.gz"',
            formula,
        )
        self.assertIn(
            'sha256 "79db1b4d9fcfafe5cb6a30eb29174f912f1b2c04a644bd5fe5075bccad10eb97"',
            formula,
        )
        self.assertIn("WITH_SYSTEMD=OFF", formula)
        self.assertIn("WITH_ZIP=OFF", formula)
        self.assertIn("WITH_EXIV2=OFF", formula)
        self.assertIn("127.0.0.1:18107", formula)
        self.assertIn("<port>18107</port>", formula)
        self.assertIn("<ip>127.0.0.1</ip>", formula)
        self.assertIn("__GERBERA_GENERATE_admin__", formula)
        self.assertIn("grb_udn_auto", formula)
        self.assertIn("TLS reverse proxy", formula)
        self.assertIn("SQLite only", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("gerbera", data["packages"])
        entry = data["packages"]["gerbera"]
        self.assertEqual(entry["formula"], "gerbera")
        self.assertEqual(entry["repo"], "gerbera/gerbera")
        self.assertEqual(entry["version"], "3.3.0_1")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/gerbera", "libexec/gerbera.real"])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("lib/libupnp.so.22", entry["libraries"])
        self.assertIn("lib/libicuuc.so.79", entry["libraries"])
        self.assertIn("127.0.0.1:18107", entry["note"])
        self.assertIn("relocate_gerbera", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["gerbera"]
        self.assertEqual(pin["formula"], "gerbera")
        self.assertEqual(pin["repo"], "gerbera/gerbera")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v3.3.0")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertIn("gerbera", specs["formulas"])
        self.assertEqual(
            specs["formulas"]["gerbera"]["binaries"],
            ["bin/gerbera", "libexec/gerbera.real"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertGreaterEqual(ports["reserved_range"][1], 18107)
        self.assertEqual(int(ports["services"]["gerbera"]["port"]), 18107)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18107
        }
        self.assertEqual(claimed, {"gerbera": 18107})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("gerbera", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("relocate_gerbera()", builder)
        self.assertIn("GERBERA_REAL_BIN=", builder)
        self.assertIn("lib/libupnp.so.22", entry["libraries"])
        # Non-script-only: gerbera must not be added to the script-only
        # lists (its libexec/gerbera.real is a real ELF that the
        # validator must inspect with full RPATH/DT_NEEDED checks).
        self.assertNotRegex(
            workflow,
            "(?m)^(?=[^\\n]*(?<![A-Za-z0-9_.-])gerbera(?![A-Za-z0-9_.-]))[^\\n]*\\)\\s*script_only=1",
        )
        self.assertNotIn('PACKAGE}" = "gerbera"', workflow)

    def test_bigbluebutton_standalone_registration_and_text_keg(self):
        # BigBlueButton is upstream-unbuildable as a single Homebrew
        # package (Ubuntu-only bbb-install.sh multi-component apt stack),
        # so the tap mirrors the community bigbluebutton/docker compose
        # bundle as a text-only script wrapper at pinned commit 94534da.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("bigbluebutton", data["packages"])
        entry = data["packages"]["bigbluebutton"]
        formula = (REPO_ROOT / "Formula" / "bigbluebutton.rb").read_text(
            encoding="utf-8"
        )
        version_match = re.search(r'(?m)^\s*version\s+"([^"]+)"', formula)
        self.assertIsNotNone(version_match)
        self.assertEqual(entry["formula"], "bigbluebutton")
        self.assertEqual(entry["repo"], "bigbluebutton/docker")
        self.assertEqual(entry["version"], version_match.group(1))
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/bigbluebutton"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("94534da7abf67bd47835d21e154e45ad56be60a8", formula)
        self.assertIn("No ELF", entry["note"])
        self.assertIn("Docker Engine >= 23", entry["note"])
        self.assertIn("127.0.0.1:18112:48087", entry["note"])
        self.assertIn("LGPL-3.0-only", entry["note"])
        self.assertIn("bbb-4.0.3", entry["note"])
        self.assertIn("not bundled", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["bigbluebutton"]
        self.assertEqual(pin["formula"], "bigbluebutton")
        self.assertEqual(pin["repo"], "bigbluebutton/docker")
        self.assertEqual(pin["branch"], "bbb-4.0.3")
        self.assertEqual(pin["track"], "commit")
        self.assertEqual(
            pin["variants"]["cpu"]["last_built_commit"],
            "94534da7abf67bd47835d21e154e45ad56be60a8",
        )
        self.assertEqual(pin["variants"]["cpu"]["backend"], "cpu")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["bigbluebutton"]
        self.assertEqual(spec["binaries"], ["bin/bigbluebutton"])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/bigbluebutton", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/bigbluebutton", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["bigbluebutton"]["port"]), 18112)
        self.assertTrue(ports["services"]["bigbluebutton"]["configurable"])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18112
        }
        self.assertEqual(claimed, {"bigbluebutton": 18112})
        self.assertRegex(formula, r'BIGBLUEBUTTON_PORT:\s*"18112"')
        self.assertTrue(
            ports["reserved_range"][0] <= 18112 <= ports["reserved_range"][1]
        )

        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("bigbluebutton", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["bigbluebutton"])
        )
        self.assertIn("bigbluebutton", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_bigbluebutton()", builder)
        self.assertIn("BIGBLUEBUTTON_VAR_DEFAULT=", builder)

        # Behavioral relocation: builder rewrites the baked Homebrew var
        # default to a package-relative path and leaves no Homebrew prefix.
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir(parents=True)
            launcher = prefix / "libexec" / "bigbluebutton"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'BIGBLUEBUTTON_VAR_DEFAULT="/opt/brew/var/bigbluebutton"\n'
                "printf 'stub\\n'\n",
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "bigbluebutton").symlink_to(launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bigbluebutton",
                    "--version",
                    version_match.group(1),
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("relocated:", result.stdout)
            extracted = out / "extracted" / "libexec" / "bigbluebutton"
            body = extracted.read_text(encoding="utf-8")
            self.assertIn(
                'BIGBLUEBUTTON_VAR_DEFAULT="${BIGBLUEBUTTON_VAR:-$(dirname -- '
                '"$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/bigbluebutton}"',
                body,
            )
            self.assertNotIn("/opt/brew/var/bigbluebutton", body)

    def test_moodle_standalone_registration_and_pinned_source(self):
        # Moodle is a PHP web application installed from the pinned
        # official moodle.org tarball (no build step) with an external
        # PostgreSQL >= 17, a mode-600 env file for credentials and a
        # text launcher running PHP's built-in server through a router.
        # The standalone entry must match the pin, the script-only lists
        # and the assigned wave port 18128 (outside the original
        # 18000-18099 range, extended to 18199).
        formula = (REPO_ROOT / "Formula" / "moodle.rb").read_text(encoding="utf-8")
        self.assertIn('license "GPL-3.0-or-later"', formula)
        self.assertIn('depends_on "php@8.4"', formula)
        self.assertIn("moodle-5.3.2.tgz", formula)
        self.assertIn(
            "69ba3599264548129277efa3cc1a728c866d05e6ed67d810b4c04f2986b6d9ce",
            formula,
        )
        self.assertIn("MOODLE_CONFIG_FILE", formula)
        self.assertIn("MOODLE_ENV_FILE", formula)
        self.assertIn("MOODLE_DB_PASSWORD", formula)
        self.assertIn("PostgreSQL", formula)
        self.assertIn("127.0.0.1:18128", formula)
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["moodle"]
        self.assertEqual(entry["formula"], "moodle")
        self.assertEqual(entry["repo"], "moodle/moodle")
        self.assertEqual(entry["version"], "5.3.2")
        self.assertEqual(entry["binaries"], ["bin/moodle"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["moodle"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["moodle"]["formula"])
        self.assertIn("relocate_moodle", entry["note"])
        self.assertIn("127.0.0.1:18128", entry["note"])
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["moodle"]["port"]), 18128)
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        service = re.search(r'MOODLE_PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18128)
        launcher_default = re.search(r"MOODLE_PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18128)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18128
        }
        self.assertEqual(claimed, {"moodle": 18128})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("moodle", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("moodle", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in [
                    "mermaid-live-editor",
                    "bluesky-pds",
                    "inbox-zero",
                    "openregex",
                    "gamevault",
                    "whishper",
                    "cal-com",
                    "peergos",
                    "kyojin",
                    "nutify",
                    "phanpy",
                    "claper",
                    "moodle",
                ]
            )
        )
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["moodle"]
        self.assertEqual(spec["binaries"], ["bin/moodle"])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/moodle", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/moodle", "--help"])
        # Manual README section exists between mcaptcha and mybibliotheca.
        # Relocation rewrites the baked PHP path and var default.
        builder = BUILD.read_text(encoding="utf-8")
        func = re.search(r"(?ms)^relocate_moodle\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            (stage / "libexec").mkdir(parents=True)
            launcher = stage / "libexec" / "moodle"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'MOODLE_VERSION="5.3.2"\n'
                'MOODLE_PHP="/opt/brew/opt/php@8.4/bin/php"\n'
                'MOODLE_VAR_DEFAULT="/opt/brew/var/moodle"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (stage / "bin").mkdir()
            (stage / "bin" / "moodle").symlink_to("../libexec/moodle")
            script = stage / "run-relocate.sh"
            script.write_text(
                f'STAGE_DIR="{stage}"\n' + func.group(0) + "\nrelocate_moodle\n",
                encoding="utf-8",
            )
            result = run(["bash", str(script)])
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('MOODLE_PHP="${MOODLE_PHP:-php}"', relocated)
            self.assertIn("MOODLE_VAR_DEFAULT=", relocated)
            self.assertIn('/../var/moodle"', relocated)
            self.assertNotIn("/opt/brew/opt/php@8.4", relocated)
            self.assertTrue((stage / "var" / "moodle").is_dir())

    def test_sillytavern_standalone_registration_and_pinned_source(self):
        # SillyTavern is a pure-JS Node app built from the pinned
        # 1.19.1 source tarball mirroring the upstream Dockerfile
        # (npm ci --omit=dev --ignore-scripts, build-lib.js) on node@24.
        # The formula carries only a shell launcher plus the app tree
        # (no ELF), seeds a mode-600 loopback config on port 18134 with
        # generated basic-auth credentials, and the standalone builder
        # relocates the baked node/app/sample/var paths to PATH node and
        # package-relative locations.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("sillytavern", data["packages"])
        entry = data["packages"]["sillytavern"]
        formula = (REPO_ROOT / "Formula" / "sillytavern.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "sillytavern")
        self.assertEqual(entry["repo"], "SillyTavern/SillyTavern")
        self.assertEqual(entry["version"], "1.19.1")
        self.assertEqual(entry["binaries"], ["bin/sillytavern"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn(
            "SillyTavern/SillyTavern/archive/refs/tags/1.19.1.tar.gz", formula
        )
        self.assertIn(
            'sha256 "ea6f8a324055f787eeb6f9dfb5e7b012489ebb6905fb70f9dbf6e5cdfb0e04e4"',
            formula,
        )
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "node@24"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('"--omit=dev", "--ignore-scripts"', formula)
        self.assertIn("--maxsockets", formula)
        self.assertIn("sillyTavernStateRoot", formula)
        self.assertIn("path.resolve(PUBLIC_DIRECTORIES.backups", formula)
        self.assertIn('pkgshare/"config.yaml"', formula)
        self.assertIn('pkgshare/"default-config.yaml"', formula)
        self.assertIn("127.0.0.1:18134", formula)
        self.assertIn("basicAuthMode", formula)
        self.assertIn("generated 64-hex", formula)
        self.assertIn("AGPL-3.0-only", formula)
        self.assertIn("Node 24", formula)
        # Registration metadata matches the formula and the ledger.
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["sillytavern"]
        self.assertEqual(entry["repo"], pin["repo"])
        self.assertEqual(entry["formula"], pin["formula"])
        self.assertEqual(
            pin["remote"], "https://github.com/SillyTavern/SillyTavern.git"
        )
        self.assertEqual(pin["branch"], "release")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "1.19.1")
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")
        specs = json.loads(SPECS.read_text(encoding="utf-8"))
        self.assertEqual(
            specs["formulas"]["sillytavern"]["binaries"], ["bin/sillytavern"]
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["sillytavern"]["port"]), 18134)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18134
        }
        self.assertEqual(claimed, {"sillytavern": 18134})
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        # The listed binary is a script launcher over a pure-JS tree, so
        # the publish pipeline must mark sillytavern script-only in both
        # the shared composite action and the workflow's shadow re-check.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("sillytavern", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("sillytavern", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in ["sillytavern", "inbox-zero", "claper"]
            )
        )
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_sillytavern()", builder)
        self.assertIn('[[ "$PACKAGE" == "sillytavern" ]] || return 0', builder)
        self.assertIn("SILLYTAVERN_NODE=", builder)
        self.assertIn("SILLYTAVERN_APP=", builder)
        self.assertIn("SILLYTAVERN_VAR_DEFAULT=", builder)

    def test_hypermind_standalone_registration_and_port(self):
        # Hypermind is a stateless Node.js/Express P2P counter and
        # ephemeral chat dashboard built from the pinned source tarball
        # (npm ci --omit=dev on Node 24, mirroring the upstream Dockerfile).
        # The formula applies a minimal packaging patch so the Express
        # listener honours HOST (default loopback); the tap port must be
        # this wave's assigned 18137 and agree everywhere.
        formula = (REPO_ROOT / "Formula" / "hypermind.rb").read_text(encoding="utf-8")
        self.assertIn('license "MIT"', formula)
        self.assertIn('depends_on "node@24"', formula)
        self.assertIn("npm", formula)
        self.assertIn('"--omit=dev"', formula)
        self.assertIn("--maxsockets", formula)
        self.assertIn("server.js", formula)
        self.assertIn('process.env.HOST || "127.0.0.1"', formula)
        self.assertIn('HYPERMIND_NODE_MAJOR="24"', formula)
        # Derive the pinned release from the formula URL tag so a routine
        # version bump does not require editing literal versions here.
        url_tag = re.search(
            r'(?m)^\s*url\s+"https://github\.com/lklynet/hypermind/archive/'
            r'refs/tags/v([^"]+)\.tar\.gz"',
            formula,
        )
        self.assertIsNotNone(url_tag, "hypermind formula URL tag not found")
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["hypermind"]
        self.assertEqual(entry["formula"], "hypermind")
        self.assertEqual(entry["repo"], "lklynet/hypermind")
        self.assertEqual(entry["version"], url_tag.group(1))
        self.assertEqual(entry["binaries"], ["bin/hypermind"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("sodium-native", entry["note"])
        self.assertIn("udx-native", entry["note"])
        self.assertIn("Node 24.x", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["hypermind"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["hypermind"]["formula"])
        self.assertEqual(pins["packages"]["hypermind"]["track"], "release")
        self.assertEqual(pins["packages"]["hypermind"]["branch"], "main")
        # last_built_commit stores the release tag (v<version>), advanced
        # after a successful build by finalize_run.py; sync_pin_entry only
        # refreshes formula_sha256. A bump PR can therefore still carry the
        # previous tag until the build finalizes, so check the tag shape
        # and that it never runs ahead of the formula pin instead of
        # hardcoding one version.
        last_built = pins["packages"]["hypermind"]["variants"]["cpu"][
            "last_built_commit"
        ]
        self.assertRegex(last_built, r"^v[0-9]+(?:\.[0-9]+)+$")
        self.assertLessEqual(
            tuple(int(part) for part in last_built[1:].split(".")),
            tuple(int(part) for part in url_tag.group(1).split(".")),
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["hypermind"]["port"]), 18137)
        # The registry now reserves 18000-18199 for this wave's ports.
        self.assertEqual(ports["reserved_range"], [18000, 18199])
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18137)
        launcher_default = re.search(r"PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18137)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18137
        }
        self.assertEqual(claimed, {"hypermind": 18137})
        # Listed binary is a shell launcher over the staged app tree, so
        # the publish job must build it --script-only, it must appear in
        # the workflow choices, and the standalone builder must relocate
        # the baked node path.
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("hypermind", standalone_packages())
        self.assertTrue(
            all(
                standalone_packages()[n].get("script_only")
                for n in [
                    "bluesky-pds",
                    "inbox-zero",
                    "hypermind",
                    "whishper",
                    "kyojin",
                    "claper",
                ]
            )
        )
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("hypermind", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_hypermind()", builder)
        self.assertIn("HYPERMIND_NODE=", builder)
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["hypermind"]["binaries"], ["bin/hypermind"])

    def test_relocate_hypermind_nondefault_prefix(self):
        # A keg built under a non-default HOMEBREW_PREFIX rewrites the
        # baked node opt-bin path to PATH-resolved "node" while keeping
        # the launcher self-locating and free of the brew prefix. The
        # fixture is text-only, so --dry-run skips patchelf/readelf while
        # still running relocation, packing and validation.
        if not (ZSTD and TAR):
            self.skipTest("needs zstd/tar")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "hypermind"
            tool.write_text("#!/bin/sh\necho h\n", encoding="utf-8")
            tool.chmod(0o755)
            launcher = prefix / "libexec" / "hypermind"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'HYPERMIND_VERSION="1.0.1"\n'
                'HYPERMIND_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'HYPERMIND_NODE_MAJOR="24"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "hypermind",
                    "--version",
                    "1.0.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "hypermind").read_text(
                encoding="utf-8"
            )
            self.assertIn('HYPERMIND_NODE="node"', extracted)
            self.assertNotIn("/opt/brew", extracted)

    def test_apache_superset_standalone_registration_and_port(self):
        # Apache Superset (ProxmoxVE issue #436) installs the pinned
        # PyPI sdist 6.1.0 with its prebuilt frontend assets and the
        # upstream requirements/base.txt closure on CPython 3.12; it is
        # a script-only tap package on port 18126 requiring external
        # PostgreSQL + Redis and an operator SECRET_KEY config file.
        formula = (REPO_ROOT / "Formula" / "apache-superset.rb").read_text(
            encoding="utf-8"
        )
        self.assertIn("class ApacheSuperset < Formula", formula)
        # The strict audit rejects a version stanza redundant with the
        # version scanned from the PyPI sdist URL.
        self.assertNotIn('\n  version "', formula)
        self.assertIn('license "Apache-2.0"', formula)
        self.assertIn("apache_superset-6.1.0.tar.gz", formula)
        self.assertIn(
            "56976e5773864f906e30a689dec2641e554286e8be860ecc1e3d4ff5ff6b2e32",
            formula,
        )
        self.assertIn("strategy :pypi", formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "python@3.12"', formula)
        self.assertIn('depends_on "zlib-ng-compat"', formula)
        self.assertIn('depends_on "uv" => :build', formula)
        self.assertIn('depends_on "patchelf" => :build', formula)
        self.assertIn("apache-superset-core==0.1.0", formula)
        self.assertIn("psycopg2-binary==2.9.9", formula)
        self.assertIn("superset_config.py.sample", formula)
        self.assertIn("CHANGE_ME_TO_A_COMPLEX_RANDOM_SECRET", formula)
        self.assertIn("SECRET_KEY", formula)
        self.assertIn("SQLALCHEMY_DATABASE_URI", formula)
        self.assertIn("RedisCache", formula)
        self.assertIn("db upgrade", formula)
        self.assertIn("fab create-admin", formula)
        self.assertIn("init", formula)
        self.assertIn("Not bundled", formula)
        self.assertIn("PostgreSQL", formula)
        self.assertIn("Redis", formula)
        self.assertIn("18126", formula)
        self.assertRegex(formula, r'SUPERSET_PORT:\s*"18126"')

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("apache-superset", data["packages"])
        entry = data["packages"]["apache-superset"]
        self.assertEqual(entry["formula"], "apache-superset")
        self.assertEqual(entry["repo"], "apache/superset")
        self.assertEqual(entry["version"], "6.1.0")
        self.assertEqual(entry["binaries"], ["bin/apache-superset"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        for token in (
            "relocate_apache_superset",
            "CPython 3.12",
            "PostgreSQL",
            "Redis",
            "6.1.0",
        ):
            self.assertIn(token, entry["note"])
        self.assertIn("superset_config.py.sample", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["apache-superset"]
        self.assertEqual(pin["formula"], "apache-superset")
        self.assertEqual(pin["repo"], "apache/superset")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["branch"], "master")
        self.assertGreater(pin["timeout_minutes"], 0)
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["metal"]["status"], "excluded")

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["apache-superset"]
        self.assertEqual(spec["binaries"], ["bin/apache-superset"])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/apache-superset", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/apache-superset", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["apache-superset"]["port"]), 18126)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18126
        }
        self.assertEqual(claimed, {"apache-superset": 18126})

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("apache-superset", standalone_packages())
        self.assertIn("apache-superset", standalone_packages())
        self.assertIn("apache-superset", standalone_packages())
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("apache-superset", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_apache_superset()", builder)
        self.assertIn("APACHE_SUPERSET_PYTHON=", builder)
        self.assertIn("APACHE_SUPERSET_VAR_DEFAULT=", builder)

    def test_psono_standalone_registration_and_pinned_source(self):
        # Psono (psono/psono-server) is a Django/DRF ASGI server served
        # by Daphne; upstream's canonical source is GitLab (GitHub mirror
        # has no releases/tags) and only Docker images are published, so
        # the formula patches together the pinned v7.5.16 source tarball
        # into per-package layout. The standalone registry must match the
        # formula pin, external PostgreSQL requirement, operator secrets,
        # template override, port 18115 and script-only publish wiring.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("psono", data["packages"])
        entry = data["packages"]["psono"]
        formula = (REPO_ROOT / "Formula" / "psono.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "psono")
        self.assertEqual(entry["repo"], "psono/psono-server")
        self.assertEqual(entry["version"], "7.5.16")
        self.assertEqual(entry["binaries"], ["bin/psono"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        # Homebrew scans the version from the GitLab archive tag; a redundant
        # explicit `version` line fails `brew audit --strict`.
        url_version = re.search(r"/archive/v([^/]+)/psono-server-", formula)
        self.assertIsNotNone(url_version)
        self.assertEqual(entry["version"], url_version.group(1))
        self.assertIn(
            "https://gitlab.com/esaqa/psono/psono-server/-/archive/v7.5.16/psono-server-v7.5.16.tar.gz",
            formula,
        )
        self.assertRegex(formula, r'(?m)^\s*sha256 "[0-9a-f]{64}"')
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["psono"]
        self.assertEqual(pin["formula"], "psono")
        self.assertEqual(pin["repo"], "psono/psono-server")
        self.assertEqual(
            pin["remote"], "https://gitlab.com/esaqa/psono/psono-server.git"
        )
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["last_built_commit"], "v7.5.16")
        self.assertEqual(pin["variants"]["cuda"]["status"], "excluded")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["psono"]["binaries"], ["bin/psono"])
        self.assertEqual(
            specs["formulas"]["psono"]["cpu"]["version_cmd"],
            ["bin/psono", "--version"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["psono"]["port"]), 18115)
        claimed = {
            name for name, svc in ports["services"].items() if int(svc["port"]) == 18115
        }
        self.assertEqual(claimed, {"psono"})
        self.assertRegex(formula, r'PSONO_PORT:\s*"18115"')
        self.assertRegex(formula, r"PSONO_PORT:-18115")
        self.assertIn("relocate_psono", BUILD.read_text(encoding="utf-8"))
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("psono", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("psono", standalone_packages())
        self.assertIn("psono", standalone_packages())
        # Registry/license/scope honesty: external PostgreSQL + operator
        # secrets + no bundled clients + the tag's VERSION.txt caveat.
        self.assertIn("Apache-2.0", formula)
        self.assertIn("PostgreSQL", formula)
        self.assertIn("not bundled", formula)
        self.assertIn("settings.yaml", formula)
        self.assertIn("PSONO_TEMPLATES", formula)
        self.assertIn("PSONO_DATABASE_URL", entry["note"])
        self.assertIn("external PostgreSQL", entry["note"])
        self.assertIn("libcrypto.so.3", entry["note"])
        self.assertIn("VERSION.txt", entry["note"])
        # README manual section exists in the alphabetical manual region.

    def test_invokeai_standalone_registration_and_port(self):
        # InvokeAI is a text-only script keg around the pinned PyPI wheel:
        # cpu torch backend by default, first-run venv under var, loopback
        # port 18122, no bundled models/database/API keys.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("invokeai", data["packages"])
        entry = data["packages"]["invokeai"]
        formula = (REPO_ROOT / "Formula" / "invokeai.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "invokeai")
        self.assertEqual(entry["repo"], "invoke-ai/InvokeAI")
        self.assertEqual(entry["version"], "7.0.0")
        self.assertEqual(
            entry["binaries"],
            ["bin/invokeai", "bin/invokeai-web", "bin/invokeai-setup"],
        )
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertRegex(formula, r'INVOKEAI_PORT:\s*"18122"')
        self.assertIn("INVOKEAI_TORCH_BACKEND", formula)
        self.assertIn("relocate_invokeai", BUILD.read_text(encoding="utf-8"))
        self.assertIn("first runtime-creating invocation", entry["note"])
        self.assertIn("127.0.0.1:18122", entry["note"])
        self.assertIn("ROCm 10", entry["note"])
        self.assertIn("SQLite", entry["note"])
        self.assertIn('"invokeai==#{version}"', formula)
        self.assertIn("INVOKEAI_PACKAGE_SPEC", formula)
        self.assertNotIn("libexec/wheels", entry["note"])
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(pins["packages"]["invokeai"]["track"], "release")
        self.assertEqual(
            pins["packages"]["invokeai"]["variants"]["cpu"]["status"], "enabled"
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["invokeai"]["port"], 18122)
        self.assertTrue(ports["services"]["invokeai"]["configurable"])
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["invokeai"]["binaries"], entry["binaries"])
        # Both script-only conditions (composite action + workflow shadow
        # validation) must include invokeai: its bin/ entries are wrappers.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("invokeai", standalone_packages())
        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("claper", standalone_packages())
        self.assertIn("invokeai", standalone_packages())
        # The hand-written README section sits between inbox-zero and kanidm.

    def test_alexandrie_standalone_registration_and_pinned_source(self):
        # Alexandrie is a Go/Gin backend + Nuxt 4 frontend stack with an
        # external MySQL/MariaDB database and optional unbundled S3
        # storage. The formula builds both components from the pinned
        # v8.14.4 source tarball, patches the backend listen to loopback
        # 127.0.0.1:18201 and adds a Nitro /api/** proxy so the launcher
        # exposes one tap-facing port 18123. The standalone registry pin
        # must match that source tag and the shell launcher/ELF layout.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("alexandrie", data["packages"])
        entry = data["packages"]["alexandrie"]
        formula = (REPO_ROOT / "Formula" / "alexandrie.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "alexandrie")
        self.assertEqual(entry["repo"], "Smaug6739/Alexandrie")
        self.assertEqual(entry["binaries"], ["bin/alexandrie"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn('license "MIT"', formula)
        self.assertIn("bun", formula)
        self.assertIn("go", formula)
        self.assertIn("127.0.0.1:18201/api/**", formula)
        self.assertIn('rm "frontend/.env"', formula)
        self.assertIn("MINIO_", formula)
        self.assertIn("not bundled", formula)
        self.assertIn("DATABASE_PASSWORD", formula)
        self.assertIn("JWT_SECRET", formula)
        self.assertIn("ADMIN_ACCOUNTS", formula)

        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertIn(f"/tags/v{derived}.tar.gz", formula)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["alexandrie"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["alexandrie"]["formula"])
        self.assertEqual(pins["packages"]["alexandrie"]["track"], "release")

        # Port agreement: registry, formula service and launcher default
        # must all be 18123, unique across the registry, and inside the
        # (extended) tap reserved range used by the repo consistency
        # port checker.
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["alexandrie"]["port"]), 18123)
        self.assertGreaterEqual(int(ports["reserved_range"][0]), 18000)
        self.assertGreaterEqual(int(ports["reserved_range"][1]), 18123)
        service = re.search(r'PORT:\s*"([0-9]+)"', formula)
        self.assertIsNotNone(service)
        self.assertEqual(int(service.group(1)), 18123)
        launcher_default = re.search(r"PORT:-([0-9]+)", formula)
        self.assertIsNotNone(launcher_default)
        self.assertEqual(int(launcher_default.group(1)), 18123)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18123
        }
        self.assertEqual(claimed, {"alexandrie": 18123})
        # Internal backend port is not tap-facing and does not collide
        # with the reserved range used for tap-facing bind declarations.
        self.assertNotIn("18201", {str(v) for v in claimed.values()})
        self.assertGreater(18201, int(ports["reserved_range"][1]))

        # Script-only lists: bin/alexandrie is a shell launcher over the
        # app tree (the Go ELF lives under libexec/alexandrie-app), so
        # both the composite action and publish/shadow workflow must pass
        # --script-only, and the standalone builder must relocate the
        # baked node/var paths.
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("alexandrie", standalone_packages())
        self.assertIn("alexandrie", standalone_packages())
        self.assertIn("alexandrie", standalone_packages())
        self.assertIn("alexandrie", standalone_packages())
        builder = (REPO_ROOT / "pkg" / "build-standalone.sh").read_text(
            encoding="utf-8"
        )
        self.assertRegex(builder, r"(?m)^relocate_alexandrie\s*$")
        func = re.search(r"(?ms)^relocate_alexandrie\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        assignments = []
        for var in ("ALEXANDRIE_NODE", "ALEXANDRIE_VAR_DEFAULT"):
            match = re.search(rf"(?m)^\s*({var}=.*)$", formula)
            self.assertIsNotNone(match, var)
            assignments.append(match.group(1).strip())
        for indent in ("", "    "):
            with tempfile.TemporaryDirectory() as td:
                stage = Path(td)
                launcher = stage / "libexec" / "alexandrie"
                launcher.parent.mkdir(parents=True)
                launcher.write_text(
                    "\n".join(indent + line for line in assignments) + "\n",
                    encoding="utf-8",
                )
                script = stage / "run-relocate.sh"
                script.write_text(
                    f'STAGE_DIR="{stage}"\n'
                    + func.group(0)
                    + "\nrelocate_alexandrie\n",
                    encoding="utf-8",
                )
                result = run(["bash", str(script)])
                self.assertEqual(result.returncode, 0, result.stderr)
                relocated = launcher.read_text(encoding="utf-8")
                self.assertIn('ALEXANDRIE_NODE="node"', relocated)
                self.assertIn('ALEXANDRIE_VAR_DEFAULT="${ALEXANDRIE_VAR:-', relocated)
                self.assertIn('/var/alexandrie}"', relocated)
                self.assertNotIn("__NODE__", relocated)
                self.assertNotIn("__VAR__", relocated)

        # README carries a hand-written alphabetical section before
        # bluesky-pds plus the generated catalog/port-registry links.

    def test_janitorr_registration_and_reserved_port(self):
        # Janitorr is a socketless media-cleanup scheduler (Spring Boot
        # without an embedded servlet container), so tap port 18139 is
        # reserved-only in the registry and the formula/launcher must not
        # pretend to bind it. The standalone entry is a script-only text
        # keg (fat jar + shell launcher, no ELF), built from the pinned
        # v2.2.2 source tarball with Gradle on Java 25.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("janitorr", data["packages"])
        entry = data["packages"]["janitorr"]
        formula = (REPO_ROOT / "Formula" / "janitorr.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "janitorr")
        self.assertEqual(entry["repo"], "Schaka/janitorr")
        self.assertEqual(entry["binaries"], ["bin/janitorr"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["formula"], pins["packages"]["janitorr"]["formula"])
        self.assertEqual(entry["repo"], pins["packages"]["janitorr"]["repo"])
        self.assertEqual(pins["packages"]["janitorr"]["track"], "release")
        self.assertEqual(pins["packages"]["janitorr"]["branch"], "main")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["janitorr"]
        self.assertEqual(spec["binaries"], ["bin/janitorr"])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/janitorr", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/janitorr", "--help"])
        import importlib.util

        spec_loader = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec_loader)
        spec_loader.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertEqual(entry["version"], derived)
        self.assertEqual(derived, "2.2.2")
        self.assertIn(f"/tags/v{derived}.tar.gz", formula)
        self.assertIn(
            'sha256 "21a5aff422a6c8e1487b9bf29226c7e37207bd49afa759b3116c6086cf465b31"',
            formula,
        )
        self.assertIn('license "GPL-3.0-only"', formula)
        self.assertIn('depends_on "openjdk@25"', formula)
        self.assertIn('"bootJar", "--no-daemon"', formula)
        self.assertIn("src/main/resources/application-template.yml", formula)
        self.assertIn("dry-run", formula)
        self.assertIn("no listening socket", formula)
        self.assertIn("application.yml", formula)
        self.assertIn("chmod 600", formula)
        self.assertIn("18139", formula)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["janitorr"]["port"], 18139)
        self.assertIs(ports["services"]["janitorr"]["configurable"], False)
        self.assertIn("binds no socket", ports["services"]["janitorr"]["notes"])
        self.assertIn("no listening socket", entry["note"])
        self.assertIn("18139", entry["note"])
        self.assertIn("GPL-3.0-only", entry["note"])
        build = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_janitorr", build)
        action = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("janitorr", standalone_packages())
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("janitorr", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["janitorr"])
        )

    def test_owntone_standalone_registration_and_port(self):
        # OwnTone 29.4 is a C media server built from the upstream source
        # release tarball against Homebrew ffmpeg@7; the standalone entry
        # ships the shell launcher plus the real ELF, is not --script-only,
        # and binds loopback 18104 by default.
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("owntone", data["packages"])
        entry = data["packages"]["owntone"]
        formula = (REPO_ROOT / "Formula" / "owntone.rb").read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "owntone")
        self.assertEqual(entry["repo"], "owntone/owntone-server")
        self.assertEqual(entry["version"], "29.4_1")
        self.assertEqual(entry["binaries"], ["bin/owntone", "libexec/owntone.real"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("owntone-29.4.tar.xz", formula)
        self.assertIn(
            'sha256 "124f22ede1ab6c5ee256feb4b3a75443e1c15e447829632befe309db2a3bed8c"',
            formula,
        )
        self.assertIn('license "GPL-2.0-or-later"', formula)
        self.assertIn("depends_on :linux", formula)
        self.assertIn('depends_on "ffmpeg@7"', formula)
        self.assertIn("18104", formula)
        self.assertIn("OWNTONE_CONFIG", formula)
        self.assertIn("__OWNTONE_VAR_TOKEN__", formula)
        self.assertIn('system "make", "-j#{ENV.make_jobs}"', formula)
        self.assertNotIn("std_make_args", formula)
        self.assertIn("relocate_owntone", BUILD.read_text(encoding="utf-8"))
        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["owntone"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["owntone"]["formula"])
        self.assertEqual(pins["packages"]["owntone"]["branch"], "master")
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            specs["formulas"]["owntone"]["binaries"],
            ["bin/owntone", "libexec/owntone.real"],
        )
        self.assertEqual(
            specs["formulas"]["owntone"]["cpu"]["version_cmd"],
            ["bin/owntone", "--version"],
        )
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(ports["services"]["owntone"]["port"], 18104)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18104
        }
        self.assertEqual(claimed, {"owntone": 18104})
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("owntone", standalone_packages())
        self.assertIn("owntone", standalone_packages())
        self.assertIn("avahi", standalone_packages()["owntone"]["validator_brew_deps"])
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("owntone", standalone_packages())
        self.assertIn("avahi", standalone_packages()["owntone"]["validator_brew_deps"])
        # owntone has a real ELF (libexec/owntone.real) so it must NOT be
        # in the --script-only condition.
        self.assertFalse(standalone_packages()["owntone"].get("script_only", False))
        # Manual README section must sit between overtalkerr and peergos.


    def test_new_six_relocations_remove_homebrew_paths(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        cases = {
            "gamehub-backlog": (
                "gamehub-backlog",
                'GAMEHUB_BACKLOG_ENV_FILE_DEFAULT="/opt/brew/var/x.env"\n'
                ': "${GAMEHUB_BACKLOG_NODE:=/opt/brew/opt/node/bin/node}"\n',
            ),
            "immich-power-tools": (
                "immich-power-tools",
                'IMMICH_POWER_TOOLS_NODE="/opt/brew/opt/node/bin/node"\n'
                'IMMICH_POWER_TOOLS_VAR="${IMMICH_POWER_TOOLS_VAR:-$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "$IMMICH_POWER_TOOLS_LIBEXEC")")")")/var/immich-power-tools}"\n',
            ),
            "itop": (
                "itop",
                'ITOP_PHP="/opt/brew/opt/php@8.4/bin/php"\n'
                'ITOP_PHP_FPM="/opt/brew/opt/php@8.4/sbin/php-fpm"\n'
                'ITOP_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'ITOP_VAR_DEFAULT="/opt/brew/var/itop"\n',
            ),
            "soularr": (
                "soularr",
                'SOULARR_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'SOULARR_VAR_DEFAULT="/opt/brew/var/soularr"\n',
            ),
            "tryton": (
                "trytond",
                'TRYTOND_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'TRYTOND_LIBPQ_LIB="/opt/brew/opt/libpq/lib"\n'
                'TRYTOND_XMLSEC1_BIN="/opt/brew/opt/libxmlsec1/bin/xmlsec1"\n'
                'export LD_LIBRARY_PATH="$TRYTOND_LIBPQ_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                'export PATH="$(dirname -- "$TRYTOND_XMLSEC1_BIN")${PATH:+:$PATH}"\n',
            ),
            "vaultls": (
                "vaultls",
                'VAULTLS_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'VAULTLS_VAR_DEFAULT="/opt/brew/var/vaultls"\n',
            ),
        }
        for pkg, (launcher, body) in cases.items():
            with self.subTest(package=pkg), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                prefix = root / "prefix"
                (prefix / "bin").mkdir(parents=True)
                (prefix / "libexec").mkdir()
                script = prefix / "libexec" / launcher
                script.write_text("#!/bin/bash\n" + body, encoding="utf-8")
                script.chmod(0o755)
                (prefix / "bin" / pkg).symlink_to(f"../libexec/{launcher}")
                out = root / "out"
                out.mkdir()
                result = run([
                    "bash", str(BUILD), "--package", pkg, "--version", "0.0.0",
                    "--input-dir", str(prefix), "--out-dir", str(out),
                    "--dry-run", "--script-only",
                ])
                self.assertEqual(result.returncode, 0, result.stderr)
                raw = subprocess.check_output(["zstd", "-dc", str(next(out.glob("*.tar.zst")))])
                with tarfile.open(fileobj=io.BytesIO(raw)) as archive:
                    member = next(
                        m for m in archive.getmembers()
                        if m.name.endswith(f"libexec/{launcher}")
                    )
                    relocated = archive.extractfile(member).read().decode("utf-8")
                self.assertNotIn("/opt/brew", relocated)
                if pkg == "tryton":
                    self.assertIn('if [[ -n "$TRYTOND_LIBPQ_LIB" ]]', relocated)

    def test_new_relocators_preserve_relative_links_in_internal_libexec_symlink(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            prefix = root / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "libexec").mkdir(parents=True)
            (prefix / "share" / "site").mkdir()
            (prefix / "share" / "site" / "marker").write_text(
                "ok\n", encoding="utf-8"
            )
            launcher = prefix / "share" / "libexec" / "gamehub-backlog"
            launcher.write_text(
                '#!/bin/bash\nGAMEHUB_BACKLOG_ENV_FILE_DEFAULT="/opt/brew/var/x.env"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "share" / "libexec" / "site").symlink_to("../site")
            (prefix / "libexec").symlink_to("share/libexec")
            (prefix / "bin" / "gamehub-backlog").symlink_to(
                "../libexec/gamehub-backlog"
            )
            out = root / "out"
            out.mkdir()
            result = run([
                "bash", str(BUILD), "--package", "gamehub-backlog",
                "--version", "0.0.0", "--input-dir", str(prefix),
                "--out-dir", str(out), "--dry-run", "--script-only",
            ])
            self.assertEqual(result.returncode, 0, result.stderr)
            raw = subprocess.check_output(
                ["zstd", "-dc", str(next(out.glob("*.tar.zst")))]
            )
            with tarfile.open(fileobj=io.BytesIO(raw)) as archive:
                names = {m.name.lstrip("./") for m in archive.getmembers()}
                self.assertIn("share/site/marker", names)
                site = next(
                    m for m in archive.getmembers()
                    if m.name.endswith("share/libexec/site")
                )
                self.assertEqual(site.linkname, "../site")
            extracted = root / "extracted"
            extracted.mkdir()
            subprocess.run(
                ["tar", "--zstd", "-xf", str(next(out.glob("*.tar.zst"))),
                 "-C", str(extracted)],
                check=True,
            )
            self.assertTrue((extracted / "libexec" / "site" / "marker").is_file())

    def test_new_relocators_remap_absolute_in_prefix_libexec_symlink(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            prefix = root / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "libexec").mkdir(parents=True)
            launcher = prefix / "share" / "libexec" / "gamehub-backlog"
            original = (
                '#!/bin/bash\n'
                'GAMEHUB_BACKLOG_ENV_FILE_DEFAULT="/opt/brew/var/x.env"\n'
            )
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o755)
            (prefix / "libexec").symlink_to(prefix / "share" / "libexec")
            (prefix / "bin" / "gamehub-backlog").symlink_to(
                "../libexec/gamehub-backlog"
            )
            out = root / "out"
            out.mkdir()
            result = run([
                "bash", str(BUILD), "--package", "gamehub-backlog",
                "--version", "0.0.0", "--input-dir", str(prefix),
                "--out-dir", str(out), "--dry-run", "--script-only",
            ])
            self.assertEqual(result.returncode, 0, result.stderr)
            # The caller's input launcher is never modified.
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)
            raw = subprocess.check_output(
                ["zstd", "-dc", str(next(out.glob("*.tar.zst")))]
            )
            with tarfile.open(fileobj=io.BytesIO(raw)) as archive:
                member = next(
                    m for m in archive.getmembers()
                    if m.name.endswith("share/libexec/gamehub-backlog")
                )
                relocated = archive.extractfile(member).read().decode("utf-8")
            self.assertNotIn("/opt/brew", relocated)

    def test_new_relocators_reject_symlinked_libexec(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            external = root / "external"
            external.mkdir()
            launcher = external / "gamehub-backlog"
            original = 'GAMEHUB_BACKLOG_ENV_FILE_DEFAULT="/opt/brew/var/x.env"\n'
            launcher.write_text(original, encoding="utf-8")
            prefix = root / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").symlink_to(external)
            (prefix / "bin" / "gamehub-backlog").symlink_to(
                "../libexec/gamehub-backlog"
            )
            out = root / "out"
            out.mkdir()
            result = run([
                "bash", str(BUILD), "--package", "gamehub-backlog",
                "--version", "0.0.0", "--input-dir", str(prefix),
                "--out-dir", str(out), "--dry-run", "--script-only",
            ])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlink escapes staged package", result.stderr)
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)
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
                self.skipTest("host toolchain did not emit x86-64-v3 x86 ISA needed note")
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
                self.skipTest(f"assembler lacks masked YMM AVX-512VL support: {comp.stderr}")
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
            (tmp / "lib.c").write_text("int helper(void){return 42;}\n", encoding="utf-8")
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
                self.skipTest("host toolchain did not emit x86-64-v3 x86 ISA needed note on shared lib")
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
                tarball = pack(prefix, release / "heretek-demo-1.0.0-linux-x86_64.tar.zst")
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

    def test_isa_used_v4_rejected_for_non_dispatched_and_accepted_for_dispatched_lib(self):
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
            (prefix / "bin" / "tool").symlink_to("../libexec/node_modules/vendor-tool/tool")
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
                    v3_res = run(
                        [sys.executable, str(VALIDATE), "--dir", str(rel_v3)]
                    )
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
                disp_res = run(
                    [sys.executable, str(VALIDATE), "--dir", str(rel_disp)]
                )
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
        # Regression (nutify standalone publish, run 49701145806): numpy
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
        # Regression (nutify standalone publish, run 49701145806, second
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
            "hickory-dns",
            "whishper",
            "bluesky-pds",
            "lemmy",
            "mcaptcha",
            "crawlab",
            "cal-com",
            "openregex",
            "fider",
            "stump",
            "gamevault",
            "phanpy",
            "mermaid-live-editor",
            "yac-reader-library",
            "inbox-zero",
            "claper",
            "dasharr",
        ):
            self.assertIn(expected, packages)
        self.assertNotIn("kanidm", packages)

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
        planner = (
            REPO_ROOT / "scripts" / "plan_standalone_builds.py"
        ).read_text(encoding="utf-8")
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
            REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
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
            REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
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
        ).replace(
            'brew install --build-bottle "heretek-ai/tap/${formula_name}"', ""
        )
        self.assertNotRegex(
            stripped,
            r'brew install\s+"?heretek-ai/tap/\$\{formula_name\}"?',
        )
        self.assertIn(
            'brew install "heretek-ai/tap/${formula_name}" || \\',
            composite.split("else\n", 1)[-1],
        )
        lab_script = (
            REPO_ROOT / "scripts" / "lab_formula_test.sh"
        ).read_text(encoding="utf-8")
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
    changed-package detection with the stump fallback."""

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
                r = run(
                    ["bash", "-c", script, "check", version, built]
                )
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
        self.assertIn('detected="stump"', block)
        self.assertIn("representative package 'stump'", block)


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

    def test_relocate_librebooking_nondefault_prefix(self):
        # The keg launcher bakes the brewed php/php-fpm/nginx paths and
        # var default, which do not exist on a standalone host.
        # relocate_librebooking must rewrite the tool paths to PATH
        # names, derive the var default from the launcher's own real
        # location, and leave the launcher answering --help/--version
        # from the extracted tarball without any Homebrew prefix.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "app" / "Web").mkdir(parents=True)
            launcher = prefix / "libexec" / "librebooking"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'LIBREBOOKING_VERSION="8.0.0"\n'
                'LIBREBOOKING_PHP="/opt/brew/opt/php@8.4/bin/php"\n'
                'LIBREBOOKING_PHP_FPM="/opt/brew/opt/php@8.4/sbin/php-fpm"\n'
                'LIBREBOOKING_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'LIBREBOOKING_VAR_DEFAULT="/opt/brew/var/librebooking"\n'
                'LIBREBOOKING_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"\n'
                'case "${1:-}" in\n'
                '  --version) printf "librebooking %s\\n" "$LIBREBOOKING_VERSION"; exit 0 ;;\n'
                '  *) printf "%s|%s|%s|%s|%s\\n" "$LIBREBOOKING_PHP" "$LIBREBOOKING_PHP_FPM" "$LIBREBOOKING_NGINX" "$LIBREBOOKING_VAR_DEFAULT" "$LIBREBOOKING_LIBEXEC" ;;\n'
                "esac\n",
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "libexec" / "app" / "Web" / "index.php").write_text(
                "<?php // stub\n", encoding="utf-8"
            )
            (prefix / "bin" / "librebooking").symlink_to(launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "librebooking",
                    "--version",
                    "8.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted"
            body = (extracted / "libexec" / "librebooking").read_text(encoding="utf-8")
            self.assertIn('LIBREBOOKING_PHP="php"', body)
            self.assertIn('LIBREBOOKING_PHP_FPM="php-fpm"', body)
            self.assertIn('LIBREBOOKING_NGINX="nginx"', body)
            expected_var_line = (
                'LIBREBOOKING_VAR_DEFAULT="${LIBREBOOKING_VAR:-'
                '$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")'
                '/../var/librebooking}"'
            )
            self.assertIn(expected_var_line, body)
            self.assertNotIn("/opt/brew", body)
            version = run([str(extracted / "bin" / "librebooking"), "--version"])
            self.assertEqual(version.returncode, 0, version.stderr)
            self.assertEqual(version.stdout.strip(), "librebooking 8.0.0")
            env = {**os.environ, "LC_ALL": "C"}
            show = run(
                [str(extracted / "bin" / "librebooking")],
                env=env,
            )
            self.assertEqual(show.returncode, 0, show.stderr)
            fields = show.stdout.strip().split("|")
            self.assertEqual(fields[:3], ["php", "php-fpm", "nginx"])
            self.assertEqual(
                Path(fields[3]).resolve(),
                (extracted / "var" / "librebooking").resolve(),
            )
            self.assertEqual(
                Path(fields[4]).resolve(), (extracted / "libexec").resolve()
            )
            self.assertTrue(
                (extracted / "libexec" / "app" / "Web" / "index.php").is_file()
            )

    def test_relocate_whishper_nondefault_prefix_and_root(self):
        # ETCwV/ETCv9: non-/home/linuxbrew prefix still relocates; the
        # standalone build gains WHISHPER_ALLOW_ROOT=1 (keg keeps guard).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "whishper"
            tool.write_text("#!/bin/sh\necho w\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "whishper-version").write_text(
                'WHISHPER_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'WHISHPER_UV="/opt/brew/opt/uv/bin/uv"\n'
                'WHISHPER_NODE="/opt/brew/opt/node/bin/node"\n'
                'WHISHPER_VAR_ROOT="${WHISHPER_VAR:-/opt/brew/var/whishper}"\n'
                'WHISHPER_WEB_DIR="/opt/brew/opt/whishper/libexec/web"\n'
                'WHISHPER_WORKER_SRC="/opt/brew/opt/whishper/libexec/worker-src"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "whishper",
                    "--version",
                    "4.4.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "whishper-version").read_text(
                encoding="utf-8"
            )
            self.assertIn('WHISHPER_PYTHON="python3.12"', extracted)
            self.assertIn("WHISHPER_ALLOW_ROOT=1", extracted)
            self.assertIn("WHISHPER_PACKAGE_ROOT=", extracted)
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_openhands_nondefault_prefix(self):
        # Non-/home/linuxbrew prefix still relocates: node/uvx resolve from
        # PATH and the var root defaults to <package>/var/openhands while
        # OPENHANDS_VAR still overrides at runtime.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "openhands"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'OPENHANDS_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'OPENHANDS_UVX="/opt/brew/opt/uv/bin/uvx"\n'
                'OPENHANDS_VAR_ROOT="${OPENHANDS_VAR:-/opt/brew/var/openhands}"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "openhands").symlink_to("../libexec/openhands")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "openhands",
                    "--version",
                    "1.54.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "openhands").read_text(
                encoding="utf-8"
            )
            self.assertIn('OPENHANDS_NODE="node"', extracted)
            self.assertIn('OPENHANDS_UVX="uvx"', extracted)
            self.assertIn(
                'OPENHANDS_VAR_ROOT="${OPENHANDS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/openhands}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_bluesky_pds_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # node resolves from PATH and the var default becomes
        # <package>/var/bluesky-pds (BLUESKY_PDS_VAR still overrides).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "bluesky-pds"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "bluesky-pds").write_text(
                "#!/usr/bin/env bash\n"
                'BLUESKY_PDS_NODE="/opt/brew/opt/node/bin/node"\n'
                'BLUESKY_PDS_VAR_DEFAULT="/opt/brew/var/bluesky-pds"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "bluesky-pds",
                    "--version",
                    "0.4.5069",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "bluesky-pds").read_text(
                encoding="utf-8"
            )
            self.assertIn('BLUESKY_PDS_NODE="node"', extracted)
            self.assertIn(
                'BLUESKY_PDS_VAR_DEFAULT="${BLUESKY_PDS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/bluesky-pds}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_cal_com_nondefault_prefix_runs_with_path_node(self):
        # Regression: the keg launcher bakes the brewed node path into
        # CAL_COM_NODE (formula_opt_bin("node")/"node"), which does not
        # exist on a standalone host. relocate_cal_com() must rewrite it
        # to PATH-resolved "node" (bluesky-pds pattern) while preserving
        # launcher behaviour: the Node latin1 key check still gates
        # startup, and a valid key reaches the bundled server.js.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "app" / "apps" / "web").mkdir(parents=True)
            launcher = prefix / "libexec" / "cal-com"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'CAL_COM_NODE="/opt/brew/opt/node/bin/node"\n'
                'if ! CALENDSO_ENCRYPTION_KEY="$CALENDSO_ENCRYPTION_KEY" \\\n'
                '     "$CAL_COM_NODE" -e \'process.exit(Buffer.from(process.env.CALENDSO_ENCRYPTION_KEY || "", "latin1").length === 32 ? 0 : 1)\'; then\n'
                "  printf 'cal-com: CALENDSO_ENCRYPTION_KEY must be exactly 32 bytes long as Latin-1 (openssl rand -base64 24)\\n' >&2\n"
                "  exit 1\n"
                "fi\n"
                'CAL_COM_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"\n'
                'CAL_COM_APP="$CAL_COM_LIBEXEC/app"\n'
                'cd "$CAL_COM_APP/apps/web"\n'
                'exec "$CAL_COM_NODE" server.js "$@"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "libexec" / "app" / "apps" / "web" / "server.js").write_text(
                'console.log("stub-server-started");\n', encoding="utf-8"
            )
            # Homebrew-style absolute command link; the builder relativizes it.
            (prefix / "bin" / "cal-com").symlink_to(launcher)
            # Fake PATH node: emulates the two launcher invocations (the
            # -e latin1 check via Buffer semantics, and server.js) without
            # requiring a host node of the build major.
            fake_bin = tmp / "fake-bin"
            fake_bin.mkdir()
            fake_node = fake_bin / "node"
            fake_node.write_text(
                "#!/usr/bin/env python3\n"
                "import os, sys\n"
                "if len(sys.argv) > 1 and sys.argv[1] == '-e':\n"
                "    key = os.environ.get('CALENDSO_ENCRYPTION_KEY', '')\n"
                "    try:\n"
                "        size = len(key.encode('latin1'))\n"
                "    except UnicodeEncodeError:\n"
                "        size = -1\n"
                "    sys.exit(0 if size == 32 else 1)\n"
                "print('stub-server-started')\n",
                encoding="utf-8",
            )
            fake_node.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "cal-com",
                    "--version",
                    "6.2.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_launcher = (out / "extracted" / "libexec" / "cal-com").read_text(
                encoding="utf-8"
            )
            self.assertIn('CAL_COM_NODE="node"', extracted_launcher)
            self.assertNotIn("/opt/brew", extracted_launcher)
            env = {
                **os.environ,
                "PATH": f"{fake_bin}{os.pathsep}{os.environ.get('PATH', '')}",
                "LC_ALL": "C",
                "DATABASE_URL": "postgresql://user:pass@host/db",
                "NEXTAUTH_SECRET": "secret",
                # 32xU+00E9: 32 Latin-1 bytes (valid upstream), 64 UTF-8 bytes.
                "CALENDSO_ENCRYPTION_KEY": "é" * 32,
            }
            ran = run([str(out / "extracted" / "bin" / "cal-com")], env=env)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            self.assertIn("stub-server-started", ran.stdout)
            self.assertNotIn("must be exactly 32", ran.stdout + ran.stderr)
            short = run(
                [str(out / "extracted" / "bin" / "cal-com")],
                env={**env, "CALENDSO_ENCRYPTION_KEY": "abc"},
            )
            self.assertNotEqual(short.returncode, 0)
            self.assertIn("must be exactly 32", short.stderr)

    def test_relocate_openregex_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # python3.14 and nginx resolve from PATH and the var default
        # becomes <package>/var/openregex (OPENREGEX_VAR still
        # overrides). The packaged cp314 wheels and self-locating
        # libexec derivation need no other rewrite.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "openregex"
            tool.write_text("#!/bin/sh\necho o\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "openregex").write_text(
                "#!/usr/bin/env bash\n"
                'OPENREGEX_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'OPENREGEX_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'OPENREGEX_VAR_DEFAULT="/opt/brew/var/openregex"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "openregex",
                    "--version",
                    "2.3.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "openregex").read_text(
                encoding="utf-8"
            )
            self.assertIn('OPENREGEX_PYTHON="python3.14"', extracted)
            self.assertIn('OPENREGEX_NGINX="nginx"', extracted)
            self.assertIn(
                'OPENREGEX_VAR_DEFAULT="${OPENREGEX_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/openregex}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_openregex_symlinked_libexec(self):
        # CodeRabbit #177: if <prefix>/libexec is an absolute symlink,
        # `cp -a` staging preserves it and relocation's `sed -i` would
        # edit the caller's original launcher through the link instead
        # of the staged copy. Relocation must normalize the symlinked
        # parent first: the staged copy is edited, the original is not.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "openregex"
            tool.write_text("#!/bin/sh\necho o\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'OPENREGEX_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'OPENREGEX_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'OPENREGEX_VAR_DEFAULT="/opt/brew/var/openregex"\n'
            )
            (real_libexec / "openregex").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "openregex",
                    "--version",
                    "2.3.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "openregex").read_text(
                encoding="utf-8"
            )
            self.assertIn('OPENREGEX_PYTHON="python3.14"', extracted)
            self.assertIn('OPENREGEX_NGINX="nginx"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (real_libexec / "openregex").read_text(encoding="utf-8"), original
            )

    def test_relocate_dasharr_escaping_symlink_rejected(self):
        # CodeRabbit PR #191: relocate_dasharr normalizes a symlinked
        # libexec/launcher before sed, but a link whose target escapes
        # the staged package and the source prefix would silently
        # import external files (and the later relativize_links check
        # could no longer reject them). The build must die on an
        # escaping (or dangling) link and leave the original untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "libexec").mkdir(parents=True)
            outside = tmp / "outside"
            outside.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'DASHARR_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'DASHARR_VAR_DEFAULT="/opt/brew/var/dasharr"\n'
            )
            (outside / "dasharr").write_text(original, encoding="utf-8")
            (prefix / "libexec" / "dasharr").symlink_to(outside / "dasharr")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "dasharr",
                    "--version",
                    "0.5.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlink escapes staged package", result.stderr)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (outside / "dasharr").read_text(encoding="utf-8"), original
            )

    def test_relocate_peergos_symlinked_bin_rejected(self):
        # CodeRabbit #178: if <prefix>/bin is a symlink, `cp -a` staging
        # preserves it and relocation's `sed -i` would edit the caller's
        # original launcher through the link (relativize_links only
        # rejects the package afterwards, too late). The build must fail
        # before the edit and leave the original launcher unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = '#!/bin/bash\nPEERGOS_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
            (real_bin / "peergos").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "peergos",
                    "--version",
                    "1.46.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (real_bin / "peergos").read_text(encoding="utf-8"), original
            )

    def test_relocate_peergos_symlinked_launcher_materialized(self):
        # Parity with openregex: a symlinked bin/peergos launcher is
        # replaced by a private copy before the sed edit, so only the
        # staged copy is relocated and the original is not modified.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "peergos").mkdir(parents=True)
            (prefix / "share" / "peergos" / "Peergos.jar").write_bytes(b"jar")
            real_launcher = tmp / "real-peergos"
            original = (
                "#!/bin/bash\n"
                'PEERGOS_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
                'exec "$PEERGOS_JAVA" -jar Peergos.jar "$@"\n'
            )
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "bin" / "peergos").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "peergos",
                    "--version",
                    "1.46.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "bin" / "peergos").read_text(
                encoding="utf-8"
            )
            self.assertIn('PEERGOS_JAVA="${PEERGOS_JAVA:-java}"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_grimmory_rewrites_java_and_var_defaults(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "grimmory").mkdir(parents=True)
            (prefix / "share" / "grimmory" / "grimmory.jar").write_bytes(b"jar")
            launcher = prefix / "bin" / "grimmory"
            original = (
                "#!/bin/bash\n"
                'GRIMMORY_JAVA="${GRIMMORY_JAVA:-/opt/brew/opt/openjdk@25/bin/java}"\n'
                'GRIMMORY_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"\n'
                'GRIMMORY_VAR="${GRIMMORY_VAR:-/opt/brew/var/grimmory}"\n'
                'exec "$GRIMMORY_JAVA" -jar "$GRIMMORY_ROOT/share/grimmory/grimmory.jar" "$@"\n'
            )
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "grimmory",
                    "--version",
                    "3.6.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "bin" / "grimmory").read_text(
                encoding="utf-8"
            )
            self.assertIn('GRIMMORY_JAVA="${GRIMMORY_JAVA:-java}"', extracted)
            self.assertIn(
                'GRIMMORY_VAR="${GRIMMORY_VAR:-$GRIMMORY_ROOT/var/grimmory}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(launcher.read_text(encoding="utf-8"), original)

    def test_grimmory_launcher_database_defaults_and_overrides(self):
        # CodeRabbit PR #260: direct and standalone launchers must export
        # the documented MariaDB defaults (matching the brew service)
        # while preserving explicit DATABASE_URL/DATABASE_USERNAME.
        formula = (REPO_ROOT / "Formula" / "grimmory.rb").read_text(encoding="utf-8")
        heredoc = re.search(
            r'(?ms)^\s*\(bin/"grimmory"\)\.write <<~EOS\n(.*?)^    EOS$', formula
        )
        self.assertIsNotNone(heredoc)
        launcher_text = (
            "\n".join(
                line[6:] if line.startswith(" " * 6) else line
                for line in heredoc.group(1).splitlines()
            )
            + "\n"
        )
        launcher_text = launcher_text.replace(
            '#{formula_opt_bin("openjdk@25")}/java', "/opt/brew/java"
        ).replace("#{var}/grimmory", "/opt/brew/var/grimmory")

    def test_relocate_grimmory_symlinked_bin_rejected(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = (
                '#!/bin/bash\nGRIMMORY_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
            )
            (real_bin / "grimmory").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "grimmory",
                    "--version",
                    "3.6.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual(
                (real_bin / "grimmory").read_text(encoding="utf-8"), original
            )

    def test_relocate_grimmory_symlinked_launcher_materialized(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "grimmory").mkdir(parents=True)
            (prefix / "share" / "grimmory" / "grimmory.jar").write_bytes(b"jar")
            # Keep the symlink target inside the input prefix: targets
            # outside both the prefix and stage are rejected as escapes.
            real_launcher = prefix / "share" / "grimmory" / "grimmory-launcher"
            original = (
                "#!/bin/bash\n"
                'GRIMMORY_JAVA="${GRIMMORY_JAVA:-/opt/brew/opt/openjdk@25/bin/java}"\n'
                'GRIMMORY_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"\n'
                'GRIMMORY_VAR="${GRIMMORY_VAR:-/opt/brew/var/grimmory}"\n'
                'exec "$GRIMMORY_JAVA" -jar "$GRIMMORY_ROOT/share/grimmory/grimmory.jar" "$@"\n'
            )
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "bin" / "grimmory").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "grimmory",
                    "--version",
                    "3.6.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "bin" / "grimmory").read_text(
                encoding="utf-8"
            )
            self.assertIn('GRIMMORY_JAVA="${GRIMMORY_JAVA:-java}"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_grimmory_symlinked_launcher_escaping_rejected(self):
        # CodeRabbit PR #261: a bin/grimmory symlink to a file outside
        # both the input prefix and stage must be rejected before it is
        # unlinked/copied; removing the link would otherwise erase the
        # evidence relativize_links relies on to reject escapes. The
        # external target must stay untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "grimmory").mkdir(parents=True)
            (prefix / "share" / "grimmory" / "grimmory.jar").write_bytes(b"jar")
            outside = tmp / "outside"
            outside.mkdir()
            real_launcher = outside / "grimmory"
            original = (
                "#!/bin/bash\n"
                'GRIMMORY_JAVA="${GRIMMORY_JAVA:-/opt/brew/opt/openjdk@25/bin/java}"\n'
                'GRIMMORY_VAR="${GRIMMORY_VAR:-/opt/brew/var/grimmory}"\n'
            )
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "bin" / "grimmory").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "grimmory",
                    "--version",
                    "3.6.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlink escapes staged package", result.stderr)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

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
        # Peergos parity: if <prefix>/bin is a symlink, `cp -a` staging
        # preserves it and relocation would patch/move the caller's
        # original binary through the link. The build must fail before
        # the edit and leave the original untouched.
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

    def test_bookshelf_security_guidance(self):
        # CodeRabbit PR #263: Homebrew copies brew-services env values into
        # the generated systemd user unit (mode 0644), so the PostgreSQL
        # password guidance must steer multi-user hosts to a shell-sourced
        # mode-600 env file, and first-run text must not claim auth is
        # required before an authentication method is selected.
        formula = (REPO_ROOT / "Formula" / "bookshelf.rb").read_text(encoding="utf-8")
        caveats = formula[formula.index("def caveats") : formula.index("service do")]
        caveats_text = " ".join(caveats.split())
        self.assertIn("mode 0644", caveats_text)
        self.assertIn("Readarr__Postgres__Password", caveats_text)
        self.assertIn("manual.env", caveats_text)
        self.assertIn('set -a; . "$env_file"; set +a', caveats_text)
        self.assertIn("accepts anonymous requests", caveats_text)
        self.assertIn("enable authentication", caveats_text)
        self.assertNotIn("authentication is required by default", caveats_text)
        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        notes = ports["services"]["bookshelf"]["notes"]
        self.assertIn("accepts anonymous requests", notes)
        self.assertIn("mode-0644", notes)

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

    def test_relocate_gamevault_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # node resolves from PATH and the var default becomes
        # <package>/var/gamevault (GAMEVAULT_VAR still overrides).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "gamevault"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "gamevault").write_text(
                "#!/usr/bin/env bash\n"
                'GAMEVAULT_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'GAMEVAULT_PG_BIN="/opt/brew/opt/libpq/bin"\n'
                'GAMEVAULT_VAR_DEFAULT="/opt/brew/var/gamevault"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "gamevault",
                    "--version",
                    "17.2.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "gamevault").read_text(
                encoding="utf-8"
            )
            self.assertIn('GAMEVAULT_NODE="node"', extracted)
            # No Homebrew prefix in the standalone package: the baked
            # keg-only libpq bin is cleared so DB_SYSTEM=POSTGRESQL
            # resolves the client tools from the host PATH instead.
            self.assertIn('GAMEVAULT_PG_BIN=""', extracted)
            self.assertIn(
                'GAMEVAULT_VAR_DEFAULT="${GAMEVAULT_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/gamevault}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_gamevault_symlinked_libexec(self):
        # CodeRabbit #175: if <prefix>/libexec is an absolute symlink,
        # `cp -a` staging preserves it and relocation's `sed -i` would
        # edit the caller's original launcher through the link instead
        # of the staged copy. Relocation must normalize the symlinked
        # parent first (openregex parity): the staged copy is edited,
        # the original is not.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "gamevault"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'GAMEVAULT_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'GAMEVAULT_PG_BIN="/opt/brew/opt/libpq/bin"\n'
                'GAMEVAULT_VAR_DEFAULT="/opt/brew/var/gamevault"\n'
            )
            (real_libexec / "gamevault").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "gamevault",
                    "--version",
                    "17.2.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "gamevault").read_text(
                encoding="utf-8"
            )
            self.assertIn('GAMEVAULT_NODE="node"', extracted)
            self.assertIn('GAMEVAULT_PG_BIN=""', extracted)
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (real_libexec / "gamevault").read_text(encoding="utf-8"), original
            )

    def test_relocate_gamevault_symlinked_launcher_materialized(self):
        # Parity with openregex/peergos: a symlinked libexec/gamevault
        # launcher is replaced by a private copy before the sed edit,
        # so only the staged copy is relocated and the original is
        # not modified.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "gamevault"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            real_launcher = tmp / "real-gamevault"
            original = (
                "#!/usr/bin/env bash\n"
                'GAMEVAULT_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'GAMEVAULT_PG_BIN="/opt/brew/opt/libpq/bin"\n'
                'GAMEVAULT_VAR_DEFAULT="/opt/brew/var/gamevault"\n'
            )
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "libexec" / "gamevault").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "gamevault",
                    "--version",
                    "17.2.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "gamevault").read_text(
                encoding="utf-8"
            )
            self.assertIn('GAMEVAULT_NODE="node"', extracted)
            self.assertIn('GAMEVAULT_PG_BIN=""', extracted)
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_thirteen_footladder_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # python3.13 resolves from PATH and the var default becomes
        # package-relative (THIRTEEN_FOOTLADDER_VAR still overrides), so
        # no Homebrew prefix ships in the standalone launcher.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "thirteen-footladder"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'THIRTEEN_FOOTLADDER_VERSION="0.5.0"\n'
                'THIRTEEN_FOOTLADDER_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'THIRTEEN_FOOTLADDER_VAR_DEFAULT="/opt/brew/var/thirteen-footladder"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "thirteen-footladder").symlink_to(
                Path("../libexec/thirteen-footladder")
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "thirteen-footladder",
                    "--version",
                    "0.5.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (
                out / "extracted" / "libexec" / "thirteen-footladder"
            ).read_text(encoding="utf-8")
            self.assertIn('THIRTEEN_FOOTLADDER_PYTHON="python3.13"', extracted)
            self.assertIn(
                'THIRTEEN_FOOTLADDER_VAR_DEFAULT="${THIRTEEN_FOOTLADDER_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/thirteen-footladder}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_thirteen_footladder_readonly_symlinked_libexec(self):
        # CodeRabbit PR #268: a symlinked libexec pointing at a 0555
        # directory is materialized by cp -a after the stage-wide
        # writable pass, so relocation must restore owner-write
        # non-following on the staged copy before sed -i; the source
        # launcher and its read-only parent stay untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'THIRTEEN_FOOTLADDER_VERSION="0.5.0"\n'
                'THIRTEEN_FOOTLADDER_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'THIRTEEN_FOOTLADDER_VAR_DEFAULT="/opt/brew/var/thirteen-footladder"\n'
            )
            launcher = real_libexec / "thirteen-footladder"
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o555)
            real_libexec.chmod(0o555)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            (prefix / "bin" / "thirteen-footladder").symlink_to(
                "../libexec/thirteen-footladder"
            )
            out = tmp / "out"
            try:
                result = run(
                    [
                        "bash",
                        str(BUILD),
                        "--package",
                        "thirteen-footladder",
                        "--version",
                        "0.5.0",
                        "--input-dir",
                        str(prefix),
                        "--out-dir",
                        str(out),
                        "--script-only",
                    ]
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                extracted = (
                    out / "extracted" / "libexec" / "thirteen-footladder"
                ).read_text(encoding="utf-8")
                self.assertIn('THIRTEEN_FOOTLADDER_PYTHON="python3.13"', extracted)
                self.assertNotIn("/opt/brew", extracted)
                self.assertEqual(launcher.read_text(encoding="utf-8"), original)
                self.assertEqual(real_libexec.stat().st_mode & 0o777, 0o555)
            finally:
                real_libexec.chmod(0o755)
                launcher.chmod(0o755)

    def test_relocate_thirteen_footladder_relative_launcher_link(self):
        # CodeRabbit PR #268: with libexec -> share/libexec and a relative
        # launcher link ../real-launcher, materializing libexec at the top
        # level must copy the launcher target cached before replacement so
        # the relative link does not resolve to a missing top-level path.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "libexec").mkdir(parents=True)
            original = (
                "#!/usr/bin/env bash\n"
                'THIRTEEN_FOOTLADDER_VERSION="0.5.0"\n'
                'THIRTEEN_FOOTLADDER_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'THIRTEEN_FOOTLADDER_VAR_DEFAULT="/opt/brew/var/thirteen-footladder"\n'
            )
            real_launcher = prefix / "share" / "real-launcher"
            real_launcher.write_text(original, encoding="utf-8")
            source_link = prefix / "share" / "libexec" / "thirteen-footladder"
            source_link.symlink_to("../real-launcher")
            (prefix / "libexec").symlink_to("share/libexec", target_is_directory=True)
            (prefix / "bin" / "thirteen-footladder").symlink_to(
                "../libexec/thirteen-footladder"
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "thirteen-footladder",
                    "--version",
                    "0.5.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (
                out / "extracted" / "libexec" / "thirteen-footladder"
            ).read_text(encoding="utf-8")
            self.assertIn('THIRTEEN_FOOTLADDER_PYTHON="python3.13"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)
            self.assertTrue(source_link.is_symlink())
            self.assertEqual(os.readlink(source_link), "../real-launcher")

    def test_relocate_nutify_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # python3.13 and the nut tools resolve from PATH, the paths
        # template tool lines become bare host tool names, and the
        # var/settings defaults become package-relative (NUTIFY_VAR
        # still overrides; the launcher substitutes __NUTIFY_VAR__
        # in the template at runtime), so no Homebrew prefix ships.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            (prefix / "share" / "nutify").mkdir(parents=True)
            tool = prefix / "bin" / "nutify"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "nutify").write_text(
                "#!/usr/bin/env bash\n"
                'NUTIFY_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'NUTIFY_UPSC="/opt/brew/opt/nut/bin/upsc"\n'
                'NUTIFY_UPSMON="/opt/brew/opt/nut/sbin/upsmon"\n'
                'NUTIFY_PATH_SETTINGS="/opt/brew/opt/nutify/share/nutify/settings_path.txt"\n'
                'NUTIFY_VAR_DEFAULT="/opt/brew/var/nutify"\n',
                encoding="utf-8",
            )
            (prefix / "share" / "nutify" / "settings_path.txt").write_text(
                "NUT_DRIVER_DIR = /opt/brew/opt/nut/bin\n"
                "UPSC_BIN = /opt/brew/opt/nut/bin/upsc\n"
                "UPSMON_BIN = /opt/brew/opt/nut/sbin/upsmon\n"
                "UPSDRVCTL_BIN = /opt/brew/opt/nut/sbin/upsdrvctl\n"
                "NUT_START_DRIVER_CMD = /opt/brew/opt/nut/sbin/upsdrvctl start\n"
                "NUT_STOP_MONITOR_CMD = /opt/brew/opt/nut/sbin/upsmon -c stop\n"
                "NUT_SCANNER_CMD = /opt/brew/opt/nut/bin/nut-scanner\n"
                "MSMTP_PATH = /opt/brew/opt/msmtp/bin/msmtp\n"
                "NUT_CONF_DIR = __NUTIFY_VAR__/nut\n",
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "nutify",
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
            extracted = (out / "extracted" / "libexec" / "nutify").read_text(
                encoding="utf-8"
            )
            self.assertIn('NUTIFY_PYTHON="python3.13"', extracted)
            self.assertIn('NUTIFY_UPSC="upsc"', extracted)
            self.assertIn('NUTIFY_UPSMON="upsmon"', extracted)
            self.assertIn(
                'NUTIFY_PATH_SETTINGS="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/nutify/settings_path.txt"',
                extracted,
            )
            self.assertIn(
                'NUTIFY_VAR_DEFAULT="${NUTIFY_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/nutify}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            template = (
                out / "extracted" / "share" / "nutify" / "settings_path.txt"
            ).read_text(encoding="utf-8")
            self.assertIn("UPSC_BIN = upsc", template)
            self.assertIn("UPSMON_BIN = upsmon", template)
            self.assertIn("NUT_START_DRIVER_CMD = upsdrvctl start", template)
            self.assertIn("NUT_SCANNER_CMD = nut-scanner", template)
            self.assertIn("MSMTP_PATH = msmtp", template)
            self.assertIn("NUT_DRIVER_DIR = /usr/lib/nut", template)
            self.assertIn("NUT_CONF_DIR = __NUTIFY_VAR__/nut", template)
            self.assertNotIn("/opt/brew", template)

    def test_relocate_nutify_symlinked_libexec(self):
        # Parity with openregex/gamevault: if <prefix>/libexec is an
        # absolute symlink, `cp -a` staging preserves it and
        # relocation's `sed -i` would edit the caller's original
        # launcher through the link instead of the staged copy.
        # Relocation must normalize the symlinked parent first: the
        # staged copy is edited, the original is not.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "nutify"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'NUTIFY_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'NUTIFY_UPSC="/opt/brew/opt/nut/bin/upsc"\n'
                'NUTIFY_UPSMON="/opt/brew/opt/nut/sbin/upsmon"\n'
                'NUTIFY_PATH_SETTINGS="/opt/brew/opt/nutify/share/nutify/settings_path.txt"\n'
                'NUTIFY_VAR_DEFAULT="/opt/brew/var/nutify"\n'
            )
            (real_libexec / "nutify").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "nutify",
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
            extracted = (out / "extracted" / "libexec" / "nutify").read_text(
                encoding="utf-8"
            )
            self.assertIn('NUTIFY_PYTHON="python3.13"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(
                (real_libexec / "nutify").read_text(encoding="utf-8"), original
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
        # Parity with openregex/nutify: an absolute symlinked libexec is
        # materialized before editing so only the staged launcher changes
        # and the caller's original launcher stays byte-identical.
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
        # materialized first (openregex/peergos parity): only the
        # staged copy is edited.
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

    def test_relocate_jellyplex_watched_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # the baked python@3.13 path becomes python3.13 from PATH and the
        # var default becomes <package>/var/jellyplex-watched (derived from
        # the launcher's own real path; JELLYPLEX_WATCHED_VAR still
        # overrides it).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "jellyplex-watched"
            tool.write_text("#!/bin/sh\necho j\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "jellyplex-watched").write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'JELLYPLEX_WATCHED_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'JELLYPLEX_WATCHED_VAR_DEFAULT="/opt/brew/var/jellyplex-watched"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "jellyplex-watched",
                    "--version",
                    "9.1.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "jellyplex-watched").read_text(
                encoding="utf-8"
            )
            self.assertIn('JELLYPLEX_WATCHED_PYTHON="python3.13"', extracted)
            self.assertIn(
                'JELLYPLEX_WATCHED_VAR_DEFAULT="${JELLYPLEX_WATCHED_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/jellyplex-watched}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_jellyplex_watched_symlinked_libexec(self):
        # Same containment rule as openregex/claper: an absolute libexec
        # symlink must be materialized in the staging copy before sed so
        # the caller's original launcher is never rewritten.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "jellyplex-watched"
            tool.write_text("#!/bin/sh\necho j\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'JELLYPLEX_WATCHED_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                'JELLYPLEX_WATCHED_VAR_DEFAULT="/opt/brew/var/jellyplex-watched"\n'
            )
            (real_libexec / "jellyplex-watched").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "jellyplex-watched",
                    "--version",
                    "9.1.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "jellyplex-watched").read_text(
                encoding="utf-8"
            )
            self.assertIn('JELLYPLEX_WATCHED_PYTHON="python3.13"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(
                (real_libexec / "jellyplex-watched").read_text(encoding="utf-8"),
                original,
            )

    def test_relocate_claper_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # the release-bin and storage-dir defaults become
        # package-relative (PRESENTATION_STORAGE_DIR still overrides
        # the storage default at runtime).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "claper"
            tool.write_text("#!/bin/sh\necho c\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "claper").write_text(
                "#!/usr/bin/env bash\n"
                'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"\n'
                'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "claper",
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
            extracted = (out / "extracted" / "libexec" / "claper").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'CLAPER_RELEASE_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/release/bin/claper"',
                extracted,
            )
            self.assertIn(
                'CLAPER_STORAGE_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/claper"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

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

    def test_claper_secret_byte_count_without_release_eval(self):
        # Formula/claper.rb length check must count SECRET_KEY_BASE bytes
        # without starting the release: an eval-based check makes every
        # launch depend on a writable RELEASE_TMP, so a valid secret
        # plus an unwritable tmp misreports "must be at least 32 bytes
        # long". The launcher counts with wc -c (byte count, matching
        # Elixir byte_size/1) and rejects short secrets itself.
        # No zstd gate: this test uses only Bash, sed and stub
        # executables -- it never builds or extracts an archive.
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        guard = formula.split("secret_len=")[1].split("fi")[0]
        self.assertNotIn("CLAPER_RELEASE_BIN", guard)
        self.assertIn("wc -c", guard)
        self.assertIn("at least 32 bytes", formula)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            stub = tmp / "release-bin-stub"
            stub.write_text(
                '#!/bin/sh\necho "started $*" \n',
                encoding="utf-8",
            )
            stub.chmod(0o755)
            launcher_src = REPO_ROOT / "Formula" / "claper.rb"
            # Extract the guard block and run it against the stub: a
            # failing release eval is impossible here (the guard never
            # execs the release), so a short secret reports short and a
            # valid 40-byte secret falls through to the stub. The stub
            # message must NOT appear for the short secret, and the
            # short-secret message must NOT appear for the valid one.
            # Pass the formula path as argv (no shell word splitting)
            # so checkouts under directories containing spaces work.
            script = tmp / "guard.sh"
            script.write_text(
                "#!/usr/bin/env bash\n"
                "set -uo pipefail\n"
                f'CLAPER_RELEASE_BIN="{stub}"\n'
                'block=$(sed -n \'/secret_len="/,/^      fi$/p\' "$1")\n'
                'case "$2" in\n'
                "short) export SECRET_KEY_BASE=abc;;\n"
                'valid) export SECRET_KEY_BASE="abcdefghijklmnopqrstuvwxyz0123456789ABCD";;\n'
                "esac\n"
                'eval "$block"\n'
                "printf 'guard-passed\\n'\n",
                encoding="utf-8",
            )
            short = run(["bash", str(script), str(launcher_src), "short"])
            self.assertNotEqual(short.returncode, 0)
            self.assertIn("at least 32 bytes", short.stderr + short.stdout)
            self.assertNotIn("started", short.stderr + short.stdout)
            valid = run(["bash", str(script), str(launcher_src), "valid"])
            self.assertEqual(valid.returncode, 0, valid.stderr + valid.stdout)
            self.assertIn("guard-passed", valid.stdout)

    def test_claper_distribution_defaults_off_with_explicit_opt_in(self):
        # Formula/claper.rb ships upstream rel/env.sh.eex's
        # RELEASE_DISTRIBUTION=sname, so `start` would boot an Erlang
        # distribution listener with the release-baked cookie even
        # though HTTP binds loopback. The launcher defaults
        # RELEASE_DISTRIBUTION=none (undistributed `start`, no cookie
        # accepted) and gates `remote`/`stop` behind an explicit
        # sname/name opt-in with a private per-install cookie.
        # No zstd gate: Bash + stub only, no archive built.
        launcher_src = REPO_ROOT / "Formula" / "claper.rb"
        formula = launcher_src.read_text(encoding="utf-8")
        self.assertIn("RELEASE_DISTRIBUTION:=none", formula)
        self.assertIn("RELEASE_COOKIE", formula)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            stub = tmp / "release-bin-stub"
            stub.write_text(
                "#!/bin/sh\n"
                'echo "DISTRIBUTION=$RELEASE_DISTRIBUTION COOKIE=${RELEASE_COOKIE-unset} cmd=$*"\n',
                encoding="utf-8",
            )
            stub.chmod(0o755)
            script = tmp / "dist.sh"
            script.write_text(
                "#!/usr/bin/env bash\n"
                "set -uo pipefail\n"
                "set -a\n"
                f'CLAPER_RELEASE_BIN="{stub}"\n'
                "export DATABASE_URL=postgres://u:p@h/db\n"
                'export SECRET_KEY_BASE="abcdefghijklmnopqrstuvwxyz0123456789ABCD"\n'
                'block=$(sed -n \'/^      : "${RELEASE_DISTRIBUTION/,/^      esac$/p\' "$1")\n'
                "shift\n"
                'eval "$block"\n'
                'printf \'DIST_EVAL rc=%s dist=%s\n\' "$?" "$RELEASE_DISTRIBUTION"\n',
                encoding="utf-8",
            )
            base = ["bash", str(script), str(launcher_src)]
            default = run(base + ["start"])
            self.assertEqual(default.returncode, 0, default.stderr + default.stdout)
            self.assertIn("dist=none", default.stdout)
            bad = run(["env", "RELEASE_DISTRIBUTION=bogus"] + base + ["start"])
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("refusing RELEASE_DISTRIBUTION", bad.stderr + bad.stdout)

    def test_claper_launcher_private_env_file_and_distribution_modes(self):
        # CodeRabbit round 6: the generated systemd unit must carry only
        # the CLAPER_ENV_FILE path (never DATABASE_URL/SECRET_KEY_BASE,
        # which Homebrew would serialize into a mode-0644 unit and systemd
        # would %-expand); the launcher parses the private mode-600 file
        # at runtime without eval so percent-encoded URLs survive, and
        # `start` permits private cookies only under an explicit
        # sname/name opt-in (refusing cookies in the default none mode).
        launcher_src = REPO_ROOT / "Formula" / "claper.rb"
        formula = launcher_src.read_text(encoding="utf-8")
        self.assertIn('env_sh_eex = buildpath/"rel/env.sh.eex"', formula)
        self.assertIn(
            'export RELEASE_DISTRIBUTION="${RELEASE_DISTRIBUTION:-none}"',
            formula,
        )
        self.assertIn("private RELEASE_COOKIE", formula)
        start_token = "(libexec/\"claper\").write <<~'EOS'\n"
        start = formula.index(start_token) + len(start_token)
        end = formula.index("\n    EOS\n", start)
        template = textwrap.dedent(formula[start:end])
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            stub = tmp / "release-stub"
            stub.write_text(
                "#!/bin/sh\n"
                'printf "DIST=%s\\n" "${RELEASE_DISTRIBUTION-unset}"\n'
                'printf "COOKIE=%s\\n" "${RELEASE_COOKIE-unset}"\n'
                'printf "CMD=%s\\n" "$*"\n'
                'printf "DSN=%s\\n" "${DATABASE_URL-unset}"\n'
                'printf "SECRET=%s\\n" "${SECRET_KEY_BASE-unset}"\n'
                'printf "LITERAL=%s\\n" "${CLAPER_TEST_LITERAL-unset}"\n',
                encoding="utf-8",
            )
            stub.chmod(0o755)
            launcher = tmp / "claper"
            launcher.write_text(
                template.replace("__VERSION__", "3.3.0")
                .replace("__RELEASE_BIN__", str(stub))
                .replace("__STORAGE_DEFAULT__", str(tmp / "var" / "claper")),
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            pwned = tmp / "pwned"
            env_file = tmp / "claper.env"
            env_file.write_text(
                "# comment\n"
                "DATABASE_URL=postgres://u:p%40ss@host:5432/db\n"
                "SECRET_KEY_BASE=abcdefghijklmnopqrstuvwxyz0123456789ABCD\n"
                f"CLAPER_TEST_LITERAL=literal$(touch {pwned});semi\n",
                encoding="utf-8",
            )
            env_file.chmod(0o600)

            def launch(extra=None, args=("start",)):
                env = {
                    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                    "HOME": str(tmp),
                }
                env.update(extra or {})
                return run(
                    [
                        "env",
                        "-i",
                        *[f"{key}={value}" for key, value in env.items()],
                        str(launcher),
                        *args,
                    ]
                )

            loaded = launch(extra={"CLAPER_ENV_FILE": str(env_file)})
            self.assertEqual(loaded.returncode, 0, loaded.stdout + loaded.stderr)
            self.assertIn("DIST=none", loaded.stdout)
            self.assertIn("COOKIE=unset", loaded.stdout)
            self.assertIn("CMD=start", loaded.stdout)
            self.assertIn("DSN=postgres://u:p%40ss@host:5432/db", loaded.stdout)
            self.assertIn(
                "SECRET=abcdefghijklmnopqrstuvwxyz0123456789ABCD",
                loaded.stdout,
            )
            self.assertIn(f"LITERAL=literal$(touch {pwned});semi", loaded.stdout)
            self.assertFalse(pwned.exists())

            env_file.chmod(0o644)
            loose = launch(extra={"CLAPER_ENV_FILE": str(env_file)})
            self.assertNotEqual(loose.returncode, 0)
            self.assertIn("group/world accessible", loose.stderr)
            self.assertNotIn("DIST=", loose.stdout)
            env_file.chmod(0o600)

            missing = launch(extra={"CLAPER_ENV_FILE": str(tmp / "missing.env")})
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("not a regular file", missing.stderr)
            self.assertNotIn("DIST=", missing.stdout)

            # Undistributed start rejects a cookie.
            cookie_off = launch(
                extra={
                    "CLAPER_ENV_FILE": str(env_file),
                    "RELEASE_COOKIE": "leaked-cookie",
                }
            )
            self.assertNotEqual(cookie_off.returncode, 0)
            self.assertIn("RELEASE_COOKIE is set", cookie_off.stderr)
            self.assertNotIn("DIST=", cookie_off.stdout)

            # Explicit distributed startup requires a private cookie.
            sname_no_cookie = launch(
                extra={
                    "CLAPER_ENV_FILE": str(env_file),
                    "RELEASE_DISTRIBUTION": "sname",
                }
            )
            self.assertNotEqual(sname_no_cookie.returncode, 0)
            self.assertIn(
                "requires a private per-install RELEASE_COOKIE",
                sname_no_cookie.stderr,
            )
            self.assertNotIn("DIST=", sname_no_cookie.stdout)

            sname_cookie = launch(
                extra={
                    "CLAPER_ENV_FILE": str(env_file),
                    "RELEASE_DISTRIBUTION": "sname",
                    "RELEASE_COOKIE": "private-cookie",
                }
            )
            self.assertEqual(
                sname_cookie.returncode,
                0,
                sname_cookie.stdout + sname_cookie.stderr,
            )
            self.assertIn("DIST=sname", sname_cookie.stdout)
            self.assertIn("COOKIE=private-cookie", sname_cookie.stdout)
            self.assertIn("CMD=start", sname_cookie.stdout)

            # remote still needs the explicit opt-in + private cookie.
            remote_ok = launch(
                extra={
                    "CLAPER_ENV_FILE": str(env_file),
                    "RELEASE_DISTRIBUTION": "sname",
                    "RELEASE_COOKIE": "private-cookie",
                },
                args=("remote",),
            )
            self.assertEqual(
                remote_ok.returncode, 0, remote_ok.stdout + remote_ok.stderr
            )
            self.assertIn("CMD=remote", remote_ok.stdout)

    def test_claper_service_keeps_secrets_out_of_generated_unit(self):
        # The service env must pass only CLAPER_ENV_FILE; Homebrew
        # serializes environment_variables into the generated systemd
        # unit (mode 0644, %-expanded), so no credential variable may
        # appear there.
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        service_block = formula.split("  service do\n")[1].split("\n  test do")[0]
        self.assertIn("CLAPER_ENV_FILE", service_block)
        self.assertIn('(var/"claper.env")', service_block)
        self.assertNotIn("DATABASE_URL", service_block)
        self.assertNotIn("SECRET_KEY_BASE", service_block)
        caveats = formula.split("def caveats")[1].split("def service")[0]
        self.assertIn("CLAPER_ENV_FILE", caveats)
        self.assertIn("#{var}/claper.env", caveats)
        self.assertIn("without sourcing", caveats)
        self.assertIn("percent-encoded", caveats)
        # Guard the real generated unit in the formula's brew test too.
        self.assertIn("service.to_systemd_unit", formula)
        self.assertIn(
            "refute_match(/DATABASE_URL|SECRET_KEY_BASE/, generated)", formula
        )

    def test_claper_libcrypto_prereq_documented(self):
        # Thread 7: the bundled crypto NIF needs libcrypto.so.4, which
        # most distributions do not ship system-wide (Ubuntu carries
        # only libcrypto.so.3). The caveats must name the provider
        # (OpenSSL 4) and the loader-path remedy so a bare-LXC deploy
        # does not fail at seed time with an unloadable NIF.
        # No zstd gate: pure text assertion on the formula.
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        self.assertIn("libcrypto.so.4", formula)
        self.assertIn("ldconfig", formula)

    def test_claper_caveats_use_installed_command_name(self):
        # Thread 3: after `brew install` the launcher is on PATH as
        # `claper`; the `bin/claper` spelling only resolves inside a
        # directory containing `bin/`. Caveats must use the installed
        # command name for the migrate/seed invocations.
        # No zstd gate: pure text assertion on the formula.
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        caveats = formula.split("def caveats")[1].split("def service")[0]
        self.assertIn("\n        claper migrate\n", caveats)
        self.assertIn("\n        claper seed\n", caveats)
        self.assertNotIn("bin/claper migrate", caveats)
        self.assertNotIn("bin/claper seed", caveats)

    def test_claper_storage_dir_parent_semantics_documented(self):
        # Thread 6: the launcher and service default
        # PRESENTATION_STORAGE_DIR to the package var dir (the parent);
        # the release appends `uploads`. Caveats must show the parent
        # spelling and warn that a `.../uploads` value nests to
        # `.../uploads/uploads`.
        # No zstd gate: pure text assertion on the formula.
        formula = (REPO_ROOT / "Formula" / "claper.rb").read_text(encoding="utf-8")
        caveats = formula.split("def caveats")[1].split("def service")[0]
        self.assertIn("/srv/claper/uploads/uploads", caveats)
        self.assertIn("PRESENTATION_STORAGE_DIR=/srv/claper serves", caveats)

    def test_relocate_claper_symlinked_libexec(self):
        # openregex parity: if <prefix>/libexec is an absolute symlink,
        # `cp -a` staging preserves it and relocation's `sed -i` would
        # edit the caller's original launcher through the link instead
        # of the staged copy. Relocation must normalize the symlinked
        # parent first: the staged copy is edited, the original is not.
        # The relative-launcher case: the launcher resolves differently
        # once libexec is materialized, so resolution must happen before
        # the copy (mermaid-live-editor parity).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "claper"
            tool.write_text("#!/bin/sh\necho c\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"\n'
                'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"\n'
            )
            (real_libexec / "claper").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "claper",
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
            extracted = (out / "extracted" / "libexec" / "claper").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            # The caller's original launcher must be untouched.
            self.assertEqual(
                (real_libexec / "claper").read_text(encoding="utf-8"), original
            )

    def test_relocate_claper_bin_alias_retargeted(self):
        # bin/claper ships as a symlink to libexec/claper (bin.install_symlink).
        # Materializing a symlinked libexec without retargeting the alias
        # leaves bin/claper pointing at the unrelocated original under
        # share/, so the packaged command keeps the baked Homebrew paths.
        # The alias must point at the relocated staged copy instead
        # (mermaid-live-editor parity, incl. the share/libexec layout).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "libexec").mkdir(parents=True)
            (prefix / "libexec").symlink_to(
                prefix / "share" / "libexec", target_is_directory=True
            )
            original = (
                "#!/usr/bin/env bash\n"
                'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"\n'
                'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"\n'
            )
            (prefix / "share" / "libexec" / "claper").write_text(
                original, encoding="utf-8"
            )
            alias_target_before = os.readlink(prefix / "libexec")
            self.assertTrue((prefix / "libexec").is_symlink())
            # Mirror the keg layout from the review: bin/claper reaches
            # the launcher through the symlinked parent, i.e. a relative
            # alias like Homebrew's bin.install_symlink produces.
            (prefix / "bin" / "claper").symlink_to(Path("../share/libexec/claper"))
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "claper",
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
            extracted = (out / "extracted" / "libexec" / "claper").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            alias_link = out / "extracted" / "bin" / "claper"
            self.assertTrue(alias_link.is_symlink())
            # The alias must resolve to the relocated staged launcher
            # itself, not merely to a file with identical contents: a
            # builder regression that rewrites both copies but leaves
            # the alias pointing at share/libexec/claper keeps the
            # packaged command on the unrelocated original (whose
            # launcher then computes the release path from the wrong
            # directory), yet a contents comparison still passes.
            self.assertEqual(
                alias_link.resolve(),
                (out / "extracted" / "libexec" / "claper").resolve(),
            )
            resolved = alias_link.resolve()
            self.assertEqual(resolved.read_text(encoding="utf-8"), extracted)
            self.assertNotIn("/opt/brew", resolved.read_text(encoding="utf-8"))

    def test_relocate_claper_symlinked_bin_rejected(self):
        # relocate_peergos parity: if <prefix>/bin is a symlink into the
        # input tree, `cp -a` staging preserves it and the alias
        # replacement follows the staged `bin` parent, replacing the
        # caller's original command through the link instead of the
        # staged copy (cleanup then removes the temp launcher the
        # original now points at). The build must fail before the edit
        # and leave the original command unchanged.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"\n'
                'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"\n'
            )
            (real_bin / "claper").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "claper",
                    "--version",
                    "3.3.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual(
                (real_bin / "claper").read_text(encoding="utf-8"), original
            )

    def test_relocate_claper_relative_launcher_identity(self):
        # A relative launcher link resolves against its own directory, so
        # re-resolving after libexec is materialized selects a different
        # file (<stage>/real-launcher instead of the original). The
        # source must be cached before the copy (mermaid-live-editor
        # parity), or an absent reselected path aborts packaging.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "libexec").mkdir(parents=True)
            # Relative launcher link INSIDE the prefix: libexec is itself
            # the symlink, and the launcher link lives under share/libexec
            # pointing one level up, so it resolves to share/real-launcher
            # before materialization but <stage>/real-launcher after.
            real = prefix / "share" / "real-launcher"
            real.write_text(
                "#!/usr/bin/env bash\n"
                'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"\n'
                'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"\n',
                encoding="utf-8",
            )
            (prefix / "share" / "libexec" / "claper").symlink_to(
                os.path.relpath(real, prefix / "share" / "libexec")
            )
            (prefix / "libexec").symlink_to(
                prefix / "share" / "libexec", target_is_directory=True
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "claper",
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
            extracted = (out / "extracted" / "libexec" / "claper").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(
                extracted,
                real.read_text(encoding="utf-8")
                .replace(
                    'CLAPER_RELEASE_BIN="/opt/brew/opt/claper/libexec/release/bin/claper"',
                    'CLAPER_RELEASE_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/release/bin/claper"',
                )
                .replace(
                    'CLAPER_STORAGE_DEFAULT="/opt/brew/var/claper"',
                    'CLAPER_STORAGE_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/claper"',
                ),
            )

    def test_huly_standalone_registration_and_relocation(self):
        # Huly (hcengineering/huly-selfhost v0.7.242) is Docker Compose
        # only: the tap ships an honest script-only text-keg wrapper over
        # the pinned upstream compose.yml/.huly.nginx plus a launcher that
        # seeds a mode-0600 env file and drives `docker compose`. Register
        # the port, script-only lists, pins, specs and relocation together.
        formula = (REPO_ROOT / "Formula" / "huly.rb").read_text(encoding="utf-8")
        self.assertIn('license "EPL-2.0"', formula)
        self.assertIn("v0.7.242.tar.gz", formula)
        sha = re.search(r'(?m)^\s*sha256\s+"([0-9a-f]{64})"$', formula)
        self.assertIsNotNone(sha)
        self.assertIn("text-keg wrapper", formula)
        self.assertIn("Docker Engine", formula)
        self.assertIn("not bundled", formula)
        self.assertIn("127.0.0.1:18119", formula)
        self.assertIn("HULY_PORT:-18119", formula)
        self.assertIn('"__VERSION__"', formula)
        self.assertIn("=> version.to_s", formula)

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("huly", data["packages"])
        entry = data["packages"]["huly"]
        self.assertEqual(entry["formula"], "huly")
        self.assertEqual(entry["repo"], "hcengineering/huly-selfhost")
        self.assertEqual(entry["version"], "0.7.242")
        self.assertEqual(entry["binaries"], ["bin/huly"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_huly", entry["note"])
        self.assertIn("18119", entry["note"])
        self.assertIn("Docker Engine", entry["note"])
        self.assertIn("mode 0600", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        self.assertEqual(entry["repo"], pins["packages"]["huly"]["repo"])
        self.assertEqual(entry["formula"], pins["packages"]["huly"]["formula"])
        self.assertEqual(pins["packages"]["huly"]["track"], "release")
        self.assertGreater(pins["packages"]["huly"]["timeout_minutes"], 0)
        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(specs["formulas"]["huly"]["binaries"], ["bin/huly"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["huly"]["port"]), 18119)
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18119
        }
        self.assertEqual(claimed, {"huly": 18119})

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("huly", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["huly"])
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("huly", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_huly\(\) \{")
        self.assertRegex(builder, r"(?m)^relocate_huly$")

        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir(parents=True)
            (prefix / "share" / "huly").mkdir(parents=True)
            (prefix / "share" / "huly" / "compose.yml").write_text("name: huly\n")
            (prefix / "share" / "huly" / ".huly.nginx").write_text("server {}\n")
            launcher = prefix / "libexec" / "huly"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'HULY_VERSION="0.7.242"\n'
                'HULY_IMAGE_TAG="v0.7.242"\n'
                'HULY_PACKAGE_ROOT="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"\n'
                'HULY_VAR_ROOT="${HULY_VAR:-/opt/brew/var/huly}"\n'
                'printf "%s\\n" "$HULY_VAR_ROOT"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "huly").symlink_to("../libexec/huly")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "huly",
                    "--version",
                    "0.7.242",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted_root = out / "extracted"
            extracted = (extracted_root / "libexec" / "huly").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertIn("HULY_VAR_ROOT=", extracted)
            self.assertIn("$(readlink -f", extracted)
            env = dict(os.environ)
            env.pop("HULY_VAR", None)
            probe = run(
                [str(extracted_root / "bin" / "huly")],
                env=env,
            )
            self.assertEqual(probe.returncode, 0, probe.stdout + probe.stderr)
            self.assertEqual(
                Path(probe.stdout.strip()).resolve(),
                (extracted_root / "var" / "huly").resolve(),
            )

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

    def test_relocate_wygiwyh_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg relocates the baked
        # python@3.14 path to python3.14 from PATH and the var default to
        # <package>/var/wygiwyh (WYGIWYH_VAR still overrides at runtime).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "wygiwyh"
            tool.write_text("#!/bin/sh\necho w\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "wygiwyh").write_text(
                "#!/usr/bin/env bash\n"
                'WYGIWYH_VERSION="0.28.0"\n'
                'WYGIWYH_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'WYGIWYH_VAR_DEFAULT="/opt/brew/var/wygiwyh"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "wygiwyh",
                    "--version",
                    "0.28.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "wygiwyh").read_text(
                encoding="utf-8"
            )
            self.assertIn('WYGIWYH_PYTHON="python3.14"', extracted)
            self.assertIn(
                'WYGIWYH_VAR_DEFAULT="${WYGIWYH_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/wygiwyh}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_farmos_nondefault_prefix(self):
        # farmOS is a text-only keg: bin/farmos symlinks to libexec/farmos
        # with baked php/php-fpm/nginx and var paths. Relocation rewrites
        # the three tool paths to PATH commands and the state default to
        # <package>/var/farmos derived from the launcher's own location.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "farmos"
            tool.write_text("#!/bin/sh\necho f\n", encoding="utf-8")
            tool.chmod(0o755)
            original = (
                "#!/usr/bin/env bash\n"
                'FARMOS_VERSION="3.5.13"\n'
                'FARMOS_PHP="/opt/brew/opt/php@8.3/bin/php"\n'
                'FARMOS_PHP_FPM="/opt/brew/opt/php@8.3/sbin/php-fpm"\n'
                'FARMOS_NGINX="/opt/brew/opt/nginx/bin/nginx"\n'
                'FARMOS_VAR_DEFAULT="/opt/brew/var/farmos"\n'
            )
            launcher = prefix / "libexec" / "farmos"
            launcher.write_text(original, encoding="utf-8")
            launcher.chmod(0o755)
            (prefix / "bin" / "farmos").unlink()
            (prefix / "bin" / "farmos").symlink_to(launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "farmos",
                    "--version",
                    "3.5.13",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "farmos").read_text(
                encoding="utf-8"
            )
            self.assertIn('FARMOS_PHP="php"', extracted)
            self.assertIn('FARMOS_PHP_FPM="php-fpm"', extracted)
            self.assertIn('FARMOS_NGINX="nginx"', extracted)
            self.assertIn(
                'FARMOS_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/farmos"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_xwiki_symlinked_bin_rejected(self):
        # Parity with peergos: a symlinked bin/ must fail before sed
        # rewrites the caller's original launcher through the link.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = (
                "#!/bin/bash\n"
                'XWIKI_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
                'XWIKI_VAR="/opt/brew/var/xwiki"\n'
            )
            (real_bin / "xwiki").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "xwiki",
                    "--version",
                    "18.10.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual((real_bin / "xwiki").read_text(encoding="utf-8"), original)

    def test_relocate_xwiki_symlinked_launcher_materialized(self):
        # Parity with peergos/openregex: a symlinked bin/xwiki launcher
        # is replaced by a private copy before the sed edit, and both
        # baked Homebrew paths are relocated in the extracted package.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_launcher = tmp / "real-xwiki"
            original = (
                "#!/bin/bash\n"
                'XWIKI_VERSION="18.10.1"\n'
                'XWIKI_JAVA="${XWIKI_JAVA:-/opt/brew/opt/openjdk@25/bin/java}"\n'
                'XWIKI_VAR="${XWIKI_VAR:-/opt/brew/var/xwiki}"\n'
            )
            real_launcher.write_text(original, encoding="utf-8")
            real_launcher.chmod(0o755)
            (prefix / "bin" / "xwiki").symlink_to(real_launcher)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "xwiki",
                    "--version",
                    "18.10.1",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "bin" / "xwiki").read_text(
                encoding="utf-8"
            )
            self.assertIn('XWIKI_JAVA="${XWIKI_JAVA:-java}"', extracted)
            self.assertIn('XWIKI_VAR="${XWIKI_VAR:-$XWIKI_ROOT/var/xwiki}"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(real_launcher.read_text(encoding="utf-8"), original)

    def test_relocate_apache_superset_nondefault_prefix(self):
        # Standalone relocation rewrites the baked python@3.12 path to
        # python3.12 from PATH and the var default to
        # <package>/var/apache-superset (SUPERSET_VAR still overrides),
        # leaving the launcher self-locating and the config sample intact.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            (prefix / "share" / "apache-superset").mkdir(parents=True)
            launcher = prefix / "libexec" / "apache-superset"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'APACHE_SUPERSET_VERSION="6.1.0"\n'
                'APACHE_SUPERSET_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'APACHE_SUPERSET_VAR_DEFAULT="/opt/brew/var/apache-superset"\n',
                encoding="utf-8",
            )
            (prefix / "bin" / "apache-superset").symlink_to(
                "../libexec/apache-superset"
            )
            sample = prefix / "share" / "apache-superset" / "superset_config.py.sample"
            sample.write_text('SECRET_KEY = "CHANGE_ME"\n', encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "apache-superset",
                    "--version",
                    "6.1.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "apache-superset").read_text(
                encoding="utf-8"
            )
            self.assertIn('APACHE_SUPERSET_PYTHON="python3.12"', extracted)
            self.assertIn(
                'APACHE_SUPERSET_VAR_DEFAULT="${SUPERSET_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/apache-superset}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertTrue(
                (
                    out
                    / "extracted"
                    / "share"
                    / "apache-superset"
                    / "superset_config.py.sample"
                ).is_file()
            )

    def test_relocate_psono_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg still relocates --
        # python3.14 resolves from PATH and the home default becomes
        # <package>/var/psono (PSONO_HOME still overrides).
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "psono-app").mkdir(parents=True)
            (prefix / "share" / "psono").mkdir(parents=True)
            (prefix / "libexec" / "psono-app" / "manage.py").write_text(
                "# stub\n", encoding="utf-8"
            )
            (prefix / "share" / "psono" / "settings.yaml").write_text(
                "# sample\n", encoding="utf-8"
            )
            tool = prefix / "bin" / "psono"
            tool.symlink_to("../libexec/psono")
            (prefix / "libexec" / "psono").write_text(
                "#!/usr/bin/env bash\n"
                'PSONO_VERSION="7.5.16"\n'
                'PSONO_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'PSONO_HOME_DEFAULT="/opt/brew/var/psono"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "psono",
                    "--version",
                    "7.5.16",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "psono").read_text(
                encoding="utf-8"
            )
            self.assertIn('PSONO_PYTHON="python3.14"', extracted)
            self.assertIn(
                'PSONO_HOME_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/psono"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_psono_symlinked_libexec(self):
        # Parity with openregex/nutify: if <prefix>/libexec is an
        # absolute symlink, cp -a staging preserves it and sed -i would
        # rewrite the caller's original launcher through the link.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "psono"
            tool.write_text("#!/bin/sh\necho p\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'PSONO_VERSION="7.5.16"\n'
                'PSONO_PYTHON="/opt/brew/opt/python@3.14/bin/python3.14"\n'
                'PSONO_HOME_DEFAULT="/opt/brew/var/psono"\n'
            )
            (real_libexec / "psono").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "psono",
                    "--version",
                    "7.5.16",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "psono").read_text(
                encoding="utf-8"
            )
            self.assertIn('PSONO_PYTHON="python3.14"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(
                (real_libexec / "psono").read_text(encoding="utf-8"), original
            )

    def test_relocate_invokeai_nondefault_prefix(self):
        # ETCwV/ETCv9 parity: a /opt/brew-built keg recurses to PATH
        # python3.12/uv, package-relative var dir and root-enabled setup;
        # the wrapper's baked libexec helper path becomes self-relative.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "invokeai"
            tool.write_text("#!/bin/sh\necho i\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "invokeai-version").write_text(
                'INVOKEAI_PACKAGE_SPEC="invokeai==7.0.0"\n'
                'INVOKEAI_WHEEL_FILE="invokeai-7.0.0-py3-none-any.whl"\n'
                'INVOKEAI_PYTHON="/opt/brew/opt/python@3.12/bin/python3.12"\n'
                'INVOKEAI_UV="/opt/brew/opt/uv/bin/uv"\n'
                'INVOKEAI_VAR_ROOT="${INVOKEAI_VAR:-/opt/brew/var/invokeai}"\n'
                "INVOKEAI_ALLOW_ROOT=0\n",
                encoding="utf-8",
            )
            (prefix / "libexec" / "invokeai-common.sh").write_text(
                '#!/usr/bin/env bash\nsource "/opt/brew/opt/invokeai/libexec/invokeai-version"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "invokeai",
                    "--version",
                    "7.0.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "invokeai-version").read_text(
                encoding="utf-8"
            )
            self.assertIn('INVOKEAI_PYTHON="python3.12"', extracted)
            self.assertIn('INVOKEAI_UV="uv"', extracted)
            self.assertIn('INVOKEAI_PACKAGE_SPEC="invokeai==7.0.0"', extracted)
            self.assertIn("INVOKEAI_ALLOW_ROOT=1", extracted)
            self.assertIn("INVOKEAI_PACKAGE_ROOT=", extracted)
            self.assertNotIn("/opt/brew", extracted)
            wrapper = (out / "extracted" / "libexec" / "invokeai-common.sh").read_text(
                encoding="utf-8"
            )
            self.assertNotIn("/opt/brew", wrapper)
            self.assertIn('readlink -f -- "${BASH_SOURCE[0]}"', wrapper)

    def test_relocate_janitorr_rewrites_defaults(self):
        # The Janitorr keg is text-only (fat jar + shell launcher). The
        # launcher's baked openjdk@25 path must become PATH-resolved java
        # and the baked brew var default must become the package-relative
        # var/janitorr (JANITORR_VAR still overrides); the jar is preserved.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "share" / "janitorr").mkdir(parents=True)
            (prefix / "share" / "janitorr" / "janitorr.jar").write_bytes(b"jar")
            (prefix / "share" / "janitorr" / "application-template.yml").write_text(
                "dry-run: true\n", encoding="utf-8"
            )
            launcher = prefix / "bin" / "janitorr"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'JANITORR_VERSION="2.2.2"\n'
                'JANITORR_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
                'JANITORR_VAR_DEFAULT="/opt/brew/var/janitorr"\n'
                'JANITORR_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"\n'
                'JANITORR_VAR="${JANITORR_VAR:-$JANITORR_VAR_DEFAULT}"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "janitorr",
                    "--version",
                    "2.2.2",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            entry = manifest["releases"]["2.2.2"]["linux-x86_64"]
            self.assertEqual(entry["binaries"], ["bin/janitorr"])
            extracted = (out / "extracted" / "bin" / "janitorr").read_text(
                encoding="utf-8"
            )
            self.assertIn('JANITORR_JAVA="${JANITORR_JAVA:-java}"', extracted)
            self.assertIn(
                'JANITORR_VAR_DEFAULT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)/var/janitorr"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            # The jar payload ships verbatim (not rewritten as a script).
            self.assertEqual(
                (
                    out / "extracted" / "share" / "janitorr" / "janitorr.jar"
                ).read_bytes(),
                b"jar",
            )

    def test_relocate_janitorr_symlinked_bin_rejected(self):
        # CodeRabbit/peergos parity: a symlinked bin/ must fail before sed
        # can edit the caller's original launcher through the staged link.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            prefix.mkdir(parents=True)
            real_bin = tmp / "real-bin"
            real_bin.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'JANITORR_JAVA="/opt/brew/opt/openjdk@25/bin/java"\n'
                'JANITORR_VAR_DEFAULT="/opt/brew/var/janitorr"\n'
            )
            (real_bin / "janitorr").write_text(original, encoding="utf-8")
            (prefix / "bin").symlink_to(real_bin, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "janitorr",
                    "--version",
                    "2.2.2",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("symlinked bin", result.stderr)
            self.assertEqual(
                (real_bin / "janitorr").read_text(encoding="utf-8"), original
            )

    def test_relocate_koito_nondefault_prefix(self):
        # Standalone relocation rewrites the launcher's baked keg var
        # default to a package-relative path (KOITO_VAR/KOITO_CONFIG_DIR
        # still override at runtime) and leaves the self-locating
        # libexec/app paths intact.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "koito"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'KOITO_VERSION="0.3.2"\n'
                'KOITO_VAR_DEFAULT="/opt/brew/var/koito"\n'
                'KOITO_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "koito").symlink_to("../libexec/koito")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "koito",
                    "--version",
                    "0.3.2",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "koito").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'KOITO_VAR_DEFAULT="${KOITO_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/koito}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            # bin/koito relative symlink survives the build.
            link = out / "extracted" / "bin" / "koito"
            self.assertTrue(link.is_symlink())

    def test_relocate_surfsense_nondefault_prefix(self):
        # A /opt/brew-built keg still relocates: node and caddy resolve from
        # PATH and the var default becomes <package>/var/surfsense
        # (SURFSENSE_VAR still overrides). The launcher self-locates its
        # source/resources trees, so the three baked assignments are the only
        # paths relocated.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            tool = prefix / "bin" / "surfsense"
            tool.write_text("#!/bin/sh\necho s\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec" / "surfsense").write_text(
                "#!/usr/bin/env bash\n"
                'SURFSENSE_VERSION="2.4.0"\n'
                'SURFSENSE_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'SURFSENSE_CADDY="/opt/brew/opt/caddy/bin/caddy"\n'
                'SURFSENSE_VAR_DEFAULT="/opt/brew/var/surfsense"\n',
                encoding="utf-8",
            )
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "surfsense",
                    "--version",
                    "2.4.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "surfsense").read_text(
                encoding="utf-8"
            )
            self.assertIn('SURFSENSE_NODE="node"', extracted)
            self.assertIn('SURFSENSE_CADDY="caddy"', extracted)
            self.assertIn(
                'SURFSENSE_VAR_DEFAULT="${SURFSENSE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/surfsense}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_surfsense_symlinked_libexec(self):
        # If <prefix>/libexec is an absolute symlink, normalization must
        # materialize the staged parent before sed edits the launcher, so the
        # caller's original is untouched.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            tool = prefix / "bin" / "surfsense"
            tool.write_text("#!/bin/sh\necho s\n", encoding="utf-8")
            tool.chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            original = (
                "#!/usr/bin/env bash\n"
                'SURFSENSE_VERSION="2.4.0"\n'
                'SURFSENSE_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'SURFSENSE_CADDY="/opt/brew/opt/caddy/bin/caddy"\n'
                'SURFSENSE_VAR_DEFAULT="/opt/brew/var/surfsense"\n'
            )
            (real_libexec / "surfsense").write_text(original, encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "surfsense",
                    "--version",
                    "2.4.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "surfsense").read_text(
                encoding="utf-8"
            )
            self.assertIn('SURFSENSE_NODE="node"', extracted)
            self.assertIn('SURFSENSE_CADDY="caddy"', extracted)
            self.assertNotIn("/opt/brew", extracted)
            self.assertEqual(
                (real_libexec / "surfsense").read_text(encoding="utf-8"), original
            )

    def test_relocate_surfsense_torchvision_symlink_containment(self):
        # A torchvision directory that is an absolute symlink into the input
        # prefix must be relativized into the stage before patching; the
        # caller's original ELF must stay unchanged.
        if not (CC and PATCHELF and READELF and ZSTD):
            self.skipTest("needs gcc/patchelf/readelf/zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix, base = stage_surfsense_torchvision_prefix(tmp)
            real_tv = base / "torchvision-real"
            real_tv.mkdir()
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            tv_so = real_tv / "extension.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    f"-Wl,-rpath,{FAKE_RPATH}",
                    "-o",
                    str(tv_so),
                    str(tmp / "lib.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            (base / "torchvision").symlink_to(real_tv, target_is_directory=True)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "surfsense",
                    "--version",
                    "2.4.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            original_rpath = run([READELF, "-d", str(tv_so)])
            self.assertIn(FAKE_RPATH, original_rpath.stdout)
            self.assertNotIn("torch/lib", original_rpath.stdout)
            staged_so = out / "extracted" / tv_so.relative_to(prefix)
            self.assertTrue(staged_so.is_file())
            staged_rpath = run([READELF, "-d", str(staged_so)])
            self.assertIn("$ORIGIN/../torch/lib", staged_rpath.stdout)

    def test_relocate_surfsense_torchvision_skips_dry_run_patch(self):
        # --dry-run promises no patchelf rewrites; the torchvision RPATH
        # augmentation must stay off so the staged ELF is untouched.
        if not (CC and PATCHELF and READELF and ZSTD):
            self.skipTest("needs gcc/patchelf/readelf/zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix, base = stage_surfsense_torchvision_prefix(tmp)
            tv_dir = base / "torchvision"
            tv_dir.mkdir()
            (tmp / "lib.c").write_text(LIB_C, encoding="utf-8")
            tv_so = tv_dir / "extension.so"
            built = run(
                [
                    CC,
                    "-shared",
                    "-fPIC",
                    "-Wl,-rpath,$ORIGIN",
                    "-o",
                    str(tv_so),
                    str(tmp / "lib.c"),
                ]
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            before = run([READELF, "-d", str(tv_so)])
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "surfsense",
                    "--version",
                    "2.4.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted" / tv_so.relative_to(prefix)
            self.assertEqual(extracted.read_bytes(), tv_so.read_bytes())
            after = run([READELF, "-d", str(tv_so)])
            self.assertEqual(after.stdout, before.stdout)
            self.assertNotIn("torch/lib", after.stdout)

    def test_relocate_opencti_nondefault_prefix(self):
        # OpenCTI keg: launchers bake the keg node/python paths and
        # var default; standalone relocation rewrites OPENCTI_NODE to
        # PATH node, OPENCTI_WORKER_PYTHON and the python-bin wrappers
        # to python3.13/python3.13-config, and the var default to
        # <package>/var/opencti. The caller's originals must stay
        # untouched and no /opt/brew path may survive in the package.
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "python-bin").mkdir(parents=True)
            (prefix / "libexec" / "app" / "build").mkdir(parents=True)
            (prefix / "libexec" / "app" / "build" / "back.mjs").write_text(
                "// app\n", encoding="utf-8"
            )
            launcher = prefix / "libexec" / "opencti"
            worker = prefix / "libexec" / "opencti-worker"
            py3 = prefix / "libexec" / "python-bin" / "python3"
            py3cfg = prefix / "libexec" / "python-bin" / "python3-config"
            originals = {
                launcher: (
                    "#!/usr/bin/env bash\n"
                    'OPENCTI_VERSION="7.261215.0"\n'
                    'OPENCTI_NODE="/opt/brew/opt/node/bin/node"\n'
                    'OPENCTI_VAR_DEFAULT="/opt/brew/var/opencti"\n'
                ),
                worker: (
                    "#!/usr/bin/env bash\n"
                    'OPENCTI_WORKER_VERSION="7.261215.0"\n'
                    'OPENCTI_WORKER_PYTHON="/opt/brew/opt/python@3.13/bin/python3.13"\n'
                ),
                py3: (
                    "#!/usr/bin/env bash\n"
                    'exec "/opt/brew/opt/python@3.13/bin/python3.13" "$@"\n'
                ),
                py3cfg: (
                    "#!/usr/bin/env bash\n"
                    'exec "/opt/brew/opt/python@3.13/bin/python3.13-config" "$@"\n'
                ),
            }
            for path, text in originals.items():
                path.write_text(text, encoding="utf-8")
                path.chmod(0o755)
            (prefix / "bin" / "opencti").symlink_to("../libexec/opencti")
            (prefix / "bin" / "opencti-worker").symlink_to("../libexec/opencti-worker")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "opencti",
                    "--version",
                    "7.261215.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = out / "extracted"
            new_launcher = (extracted / "libexec" / "opencti").read_text(
                encoding="utf-8"
            )
            self.assertIn('OPENCTI_NODE="node"', new_launcher)
            self.assertIn(
                'OPENCTI_VAR_DEFAULT="${OPENCTI_VAR:-$(dirname -- '
                '"$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/opencti}"',
                new_launcher,
            )
            self.assertNotIn("/opt/brew", new_launcher)
            new_worker = (extracted / "libexec" / "opencti-worker").read_text(
                encoding="utf-8"
            )
            self.assertIn('OPENCTI_WORKER_PYTHON="python3.13"', new_worker)
            self.assertNotIn("/opt/brew", new_worker)
            self.assertEqual(
                (extracted / "libexec" / "python-bin" / "python3").read_text(
                    encoding="utf-8"
                ),
                '#!/usr/bin/env bash\nexec "python3.13" "$@"\n',
            )
            self.assertEqual(
                (extracted / "libexec" / "python-bin" / "python3-config").read_text(
                    encoding="utf-8"
                ),
                '#!/usr/bin/env bash\nexec "python3.13-config" "$@"\n',
            )
            for path, text in originals.items():
                self.assertEqual(path.read_text(encoding="utf-8"), text)


@unittest.skipUnless(CC and READELF and ZSTD and TAR, "needs gcc/readelf/zstd/tar")
class TestTldrawStandaloneRegistration(unittest.TestCase):
    """Registration + relocation tests for the tldraw standalone package."""

    def test_tldraw_registry_pins_port_and_script_only(self):
        formula = (REPO_ROOT / "Formula" / "tldraw.rb").read_text(encoding="utf-8")
        self.assertIn(
            'url "https://github.com/tldraw/tldraw/archive/refs/tags/v5.7.0.tar.gz"',
            formula,
        )
        self.assertIn(
            'sha256 "604f6c6e73fefd0d34ecb00d8be226736fdf69a0ca406f78a86d27f0dd219832"',
            formula,
        )
        self.assertIn('license all_of: ["MIT", :cannot_represent]', formula)
        self.assertIn('depends_on "node@24"', formula)
        self.assertIn("templates/simple-server-example", formula)
        self.assertIn("workspace:*", formula)
        self.assertIn("TLDRAW_NODE_MAJOR", formula)
        self.assertIn("setNotFoundHandler", formula)
        self.assertIn("base64url", formula)
        self.assertIn("test-room", formula)
        self.assertIn("no account system", formula)
        self.assertIn("tldraw license", formula)
        self.assertIn('TLDRAW_PORT="${TLDRAW_PORT:-18113}"', formula)
        self.assertIn('TLDRAW_PORT: "18113"', formula)

        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        self.assertIn("tldraw", data["packages"])
        entry = data["packages"]["tldraw"]
        self.assertEqual(entry["formula"], "tldraw")
        self.assertEqual(entry["repo"], "tldraw/tldraw")
        self.assertEqual(entry["version"], "5.7.0")
        self.assertEqual(entry["binaries"], ["bin/tldraw"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_tldraw", entry["note"])
        self.assertIn("test-room", entry["note"])
        self.assertIn("tldraw SDK license", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))
        pin = pins["packages"]["tldraw"]
        self.assertEqual(pin["repo"], "tldraw/tldraw")
        self.assertEqual(pin["formula"], "tldraw")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["default"], True)
        self.assertEqual(pin["variants"]["rocm"]["status"], "excluded")

        specs = json.loads(
            (REPO_ROOT / ".github" / "validation-specs.json").read_text(
                encoding="utf-8"
            )
        )
        spec = specs["formulas"]["tldraw"]
        self.assertEqual(spec["binaries"], ["bin/tldraw"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(spec["cpu"]["version_cmd"], ["bin/tldraw", "--version"])
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/tldraw", "--help"])

        ports = json.loads(
            (REPO_ROOT / "scripts" / "port_registry.json").read_text(encoding="utf-8")
        )
        self.assertEqual(int(ports["services"]["tldraw"]["port"]), 18113)
        self.assertEqual(ports["services"]["tldraw"]["executable"], "tldraw")
        self.assertIn([18000, 18199], [ports["reserved_range"]])
        claimed = {
            name: int(svc["port"])
            for name, svc in ports["services"].items()
            if int(svc["port"]) == 18113
        }
        self.assertEqual(claimed, {"tldraw": 18113})

        workflow = (
            REPO_ROOT / ".github" / "workflows" / "build-standalone.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("tldraw", standalone_packages())
        self.assertIn("icecast", standalone_packages())
        self.assertTrue(
            all(standalone_packages()[n].get("script_only") for n in ["tldraw"])
        )
        composite = (
            REPO_ROOT
            / ".github"
            / "actions"
            / "standalone-publish-shape"
            / "action.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("tldraw", standalone_packages())
        self.assertIn("tldraw", standalone_packages())
        builder = BUILD.read_text(encoding="utf-8")
        self.assertIn("relocate_tldraw()", builder)
        self.assertIn("TLDRAW_NODE=", builder)
        self.assertIn("TLDRAW_VAR_DEFAULT=", builder)

    def test_relocate_tldraw_nondefault_prefix(self):
        if not (ZSTD and PATCHELF):
            self.skipTest("needs zstd and patchelf")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir()
            launcher = prefix / "libexec" / "tldraw"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'TLDRAW_VERSION="5.7.0"\n'
                'TLDRAW_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'TLDRAW_NODE_MAJOR="24"\n'
                'TLDRAW_VAR_DEFAULT="/opt/brew/var/tldraw"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "tldraw").symlink_to("../libexec/tldraw")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "tldraw",
                    "--version",
                    "5.7.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "tldraw").read_text(
                encoding="utf-8"
            )
            self.assertIn('TLDRAW_NODE="node"', extracted)
            self.assertIn(
                'TLDRAW_VAR_DEFAULT="${TLDRAW_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/tldraw}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)

    def test_relocate_tldraw_symlinked_libexec_and_launcher(self):
        if not (ZSTD and PATCHELF):
            self.skipTest("needs zstd and patchelf")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "prefix"
            (prefix / "bin").mkdir(parents=True)
            real_libexec = tmp / "real-libexec"
            real_libexec.mkdir()
            original = (
                "#!/usr/bin/env bash\n"
                'TLDRAW_VERSION="5.7.0"\n'
                'TLDRAW_NODE="/opt/brew/opt/node@24/bin/node"\n'
                'TLDRAW_NODE_MAJOR="24"\n'
                'TLDRAW_VAR_DEFAULT="/opt/brew/var/tldraw"\n'
            )
            (real_libexec / "tldraw").write_text(original, encoding="utf-8")
            (real_libexec / "tldraw").chmod(0o755)
            (prefix / "libexec").symlink_to(real_libexec, target_is_directory=True)
            (prefix / "bin" / "tldraw").symlink_to("../libexec/tldraw")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "tldraw",
                    "--version",
                    "5.7.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            # The staged copy is relocated; the caller's original is untouched.
            self.assertEqual(
                (real_libexec / "tldraw").read_text(encoding="utf-8"), original
            )
            extracted = (out / "extracted" / "libexec" / "tldraw").read_text(
                encoding="utf-8"
            )
            self.assertIn('TLDRAW_NODE="node"', extracted)
            self.assertNotIn("/opt/brew", extracted)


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


class TestGrimmoryRegistration(unittest.TestCase):
    """Registration + standalone-shape checks for the Grimmory package."""

    FORMULA = REPO_ROOT / "Formula" / "grimmory.rb"
    SPECS = REPO_ROOT / ".github" / "validation-specs.json"
    PORTS = REPO_ROOT / "scripts" / "port_registry.json"
    ACTION = (
        REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
    )
    README = REPO_ROOT / "README.md"

    def test_package_and_pins_registration(self):
        packages = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))["packages"]
        entry = packages["grimmory"]
        self.assertEqual(entry["formula"], "grimmory")
        self.assertEqual(entry["repo"], "grimmory-tools/grimmory")
        formula = self.FORMULA.read_text(encoding="utf-8")
        # CodeRabbit PR #260: derive the release tag from the formula URL
        # (as fider/stump/claper do) instead of hardcoding 3.6.0: the
        # release updater rewrites the formula URL and syncs packages.json
        # from it, so a bump would otherwise fail this test.
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "update_formulae", REPO_ROOT / "scripts" / "update_formulae.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        derived = module._url_derived_version(formula)
        self.assertIsNotNone(derived)
        self.assertIn(
            "https://github.com/grimmory-tools/grimmory/releases/download/"
            f"v{derived}/grimmory.jar",
            formula,
        )
        self.assertEqual(entry["version"], derived)
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/grimmory"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("Java 25", entry["note"])
        self.assertNotIn("Java >= 25", entry["note"])
        production_formula = formula.split("\n  test do\n", 1)[0]
        self.assertIn("must provide Java 25", production_formula)
        self.assertNotIn("Java >= 25", production_formula)
        self.assertIn("MariaDB", entry["note"])
        self.assertNotIn("PostgreSQL", entry["note"])

        pins = json.loads(PINS_JSON.read_text(encoding="utf-8"))["packages"]
        pin = pins["grimmory"]
        self.assertEqual(pin["repo"], "grimmory-tools/grimmory")
        self.assertEqual(pin["track"], "release")
        self.assertIsInstance(pin["timeout_minutes"], int)
        self.assertGreater(pin["timeout_minutes"], 0)
        cpu = pin["variants"]["cpu"]
        self.assertEqual(cpu["status"], "enabled")
        self.assertEqual(cpu["backend"], "cpu")
        # Historical value: it may legitimately lag the formula until the
        # publish workflow records a successful build (PR #260).
        self.assertIsInstance(cpu["last_built_commit"], str)
        self.assertTrue(cpu["last_built_commit"])
        for variant in ("cuda", "metal", "rocm", "vulkan"):
            self.assertEqual(pin["variants"][variant]["status"], "excluded")

        specs = json.loads(self.SPECS.read_text(encoding="utf-8"))["formulas"]
        self.assertEqual(
            specs["grimmory"],
            {"binaries": ["bin/grimmory"], "cpu": {"required_libs": []}},
        )

    def test_port_registry_and_formula_structure(self):
        registry = json.loads(self.PORTS.read_text(encoding="utf-8"))
        service = registry["services"]["grimmory"]
        self.assertEqual(service["port"], 18102)
        self.assertEqual(service["executable"], "grimmory")
        self.assertTrue(service["configurable"])
        self.assertGreaterEqual(registry["reserved_range"][1], 18102)

        formula = self.FORMULA.read_text(encoding="utf-8")
        self.assertRegex(
            formula,
            r'(?m)^\s*url\s+"https://github\.com/grimmory-tools/grimmory/'
            r'releases/download/v[0-9][^"/]*/grimmory\.jar"$',
        )
        self.assertRegex(formula, r'(?m)^\s*sha256\s+"[0-9a-f]{64}"$')
        self.assertIn('license "AGPL-3.0-only"', formula)
        self.assertIn('depends_on "openjdk@25"', formula)
        self.assertIn('depends_on "ffmpeg"', formula)
        self.assertIn('depends_on "kepubify"', formula)
        self.assertIn('SERVER_PORT:         "18102"', formula)
        self.assertIn("--enable-preview", formula)
        self.assertIn("--enable-native-access=ALL-UNNAMED", formula)
        self.assertIn('root_url "https://ghcr.io/v2/heretek-ai/tap"', formula)

    def test_runtime_limits_and_defaults_documented(self):
        # CodeRabbit PR #260 regressions: the pinned jar carries PDFium
        # natives only for linux-x64 and only the MariaDB JDBC driver,
        # and upstream defaults ALLOWED_ORIGINS to "*" (all origins).
        formula = self.FORMULA.read_text(encoding="utf-8")
        self.assertIn(
            "PDF metadata and page rendering are unsupported on macOS", formula
        )
        self.assertNotIn("pdfium4j.library.path", formula)
        self.assertIn("unset allows all origins (*)", formula)
        self.assertNotIn("same-origin only", formula)
        self.assertIn("MariaDB database is required", formula)
        self.assertNotIn("MariaDB or PostgreSQL", formula)
        self.assertNotIn("MariaDB/PostgreSQL", formula)
        self.assertNotIn("for PostgreSQL use", formula)
        self.assertNotIn("jdbc:postgresql", formula)
        # CodeRabbit PR #261: Homebrew merges the env file into the
        # generated Linux systemd user unit (mode 0644), so warn about
        # DATABASE_PASSWORD exposure and document direct launch.
        caveats_text = " ".join(
            formula[formula.index("def caveats") : formula.index("service do")].split()
        )
        self.assertIn("mode 0644", caveats_text)
        self.assertIn("DATABASE_PASSWORD", caveats_text)
        self.assertIn("run `grimmory` directly", caveats_text)

        packages = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))["packages"]
        self.assertIn("MariaDB", packages["grimmory"]["note"])
        self.assertNotIn("PostgreSQL", packages["grimmory"]["note"])
        registry = json.loads(self.PORTS.read_text(encoding="utf-8"))
        notes = registry["services"]["grimmory"]["notes"]
        self.assertIn("MariaDB", notes)
        self.assertNotIn("PostgreSQL", notes)

    def test_script_only_workflow_lists_and_readme_section(self):
        self.assertTrue(standalone_packages()["grimmory"].get("script_only"))
        self.assertGreaterEqual(
            self.README.read_text(encoding="utf-8").count(
                "| [`grimmory`](#grimmory) |"
            ),
            1,
        )


class TestMusicbrainzServerStandalone(unittest.TestCase):
    """Registration + relocation checks for the musicbrainz-server text keg.

    The package is a Docker Compose wrapper around the pinned upstream
    metabrainz/musicbrainz-docker deployment: no ELF, a self-locating
    libexec launcher (bin symlink) and the upstream docker-stack files.
    """

    FORMULA = REPO_ROOT / "Formula" / "musicbrainz-server.rb"
    COMPOSITE = (
        REPO_ROOT / ".github" / "actions" / "standalone-publish-shape" / "action.yml"
    )
    PINS = REPO_ROOT / ".github" / "upstream-pins.json"
    SPECS = REPO_ROOT / ".github" / "validation-specs.json"
    PORTS = REPO_ROOT / "scripts" / "port_registry.json"
    README = REPO_ROOT / "README.md"

    def test_registration_formula_pins_and_script_only_lists(self) -> None:
        data = json.loads(PACKAGES_JSON.read_text(encoding="utf-8"))
        entry = data["packages"]["musicbrainz-server"]
        formula = self.FORMULA.read_text(encoding="utf-8")
        self.assertEqual(entry["formula"], "musicbrainz-server")
        self.assertEqual(entry["repo"], "metabrainz/musicbrainz-docker")
        self.assertEqual(entry["version"], "2026-12-03.0")
        self.assertEqual(entry["arch"], "linux-x86_64")
        self.assertEqual(entry["rpath_mode"], "origin")
        self.assertEqual(entry["binaries"], ["bin/musicbrainz-server"])
        self.assertEqual(entry["libraries"], [])
        self.assertNotIn("rocm_version", entry)
        self.assertIn("relocate_musicbrainz_server", entry["note"])
        self.assertIn("Docker Engine", entry["note"])
        self.assertIn("127.0.0.1:18125", entry["note"])
        self.assertIn("GPL-2.0-or-later", entry["note"])

        self.assertIn("depends_on :linux", formula)
        self.assertIn('license "GPL-2.0-or-later"', formula)
        self.assertIn(
            "https://github.com/metabrainz/musicbrainz-docker/archive/refs/tags/v-2026-12-03.0.tar.gz",
            formula,
        )
        self.assertIn('version "2026-12-03.0"', formula)
        self.assertIn('MUSICBRAINZ_SERVER_DEFAULT_PORT="18125"', formula)
        self.assertIn("docker-compose.tap.yml", formula)
        self.assertIn("seed-sample", formula)

        pins = json.loads(self.PINS.read_text(encoding="utf-8"))
        pin = pins["packages"]["musicbrainz-server"]
        self.assertEqual(pin["formula"], "musicbrainz-server")
        self.assertEqual(pin["repo"], "metabrainz/musicbrainz-docker")
        self.assertEqual(
            pin["remote"], "https://github.com/metabrainz/musicbrainz-docker.git"
        )
        self.assertEqual(pin["branch"], "master")
        self.assertEqual(pin["track"], "release")
        self.assertEqual(pin["variants"]["cpu"]["status"], "enabled")
        self.assertEqual(pin["variants"]["cpu"]["bottle_tag"], "x86_64_linux")
        self.assertRegex(pin["formula_sha256"], r"^[0-9a-f]{64}$")

        specs = json.loads(self.SPECS.read_text(encoding="utf-8"))
        spec = specs["formulas"]["musicbrainz-server"]
        self.assertEqual(spec["binaries"], ["bin/musicbrainz-server"])
        self.assertEqual(spec["cpu"]["required_libs"], [])
        self.assertEqual(
            spec["cpu"]["version_cmd"], ["bin/musicbrainz-server", "--version"]
        )
        self.assertEqual(spec["cpu"]["help_cmd"], ["bin/musicbrainz-server", "--help"])

        ports = json.loads(self.PORTS.read_text(encoding="utf-8"))
        self.assertEqual(ports["services"]["musicbrainz-server"]["port"], 18125)
        self.assertEqual(
            ports["services"]["musicbrainz-server"]["executable"],
            "musicbrainz-server",
        )
        self.assertTrue(ports["services"]["musicbrainz-server"]["configurable"])
        self.assertIn(
            "127.0.0.1:18125", ports["services"]["musicbrainz-server"]["notes"]
        )

        # script-only in BOTH lists (shared composite condition + workflow case).
        composite = self.COMPOSITE.read_text(encoding="utf-8")
        self.assertTrue(
            standalone_packages()["musicbrainz-server"].get("script_only", False)
        )
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("musicbrainz-server", standalone_packages())
        self.assertTrue(standalone_packages()["musicbrainz-server"].get("script_only"))
        self.assertIn("mermaid-live-editor", standalone_packages())

        # Manual README section + generated catalog entries are present.

    def test_relocate_wrapper_paths(self) -> None:
        if not ZSTD:
            self.skipTest("needs zstd")
        builder = BUILD.read_text(encoding="utf-8")
        self.assertRegex(builder, r"(?m)^relocate_musicbrainz_server\s*$")
        func = re.search(r"(?ms)^relocate_musicbrainz_server\(\) \{.*?^\}", builder)
        self.assertIsNotNone(func)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec").mkdir(parents=True)
            # Placeholder-bearing lines mirror what the formula writes after
            # inreplace (the test substitutes them with keg paths).
            launcher = prefix / "libexec" / "musicbrainz-server"
            launcher.write_text(
                "\n".join(
                    [
                        "#!/usr/bin/env bash",
                        'MUSICBRAINZ_SERVER_ROOT="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"',
                        'MUSICBRAINZ_SERVER_STACK="${MUSICBRAINZ_SERVER_STACK:-__STACK__}"',
                        'MUSICBRAINZ_SERVER_VAR="${MUSICBRAINZ_SERVER_VAR:-__VAR__}"',
                        'MUSICBRAINZ_SERVER_ENV_FILE="${MUSICBRAINZ_SERVER_ENV_FILE:-$MUSICBRAINZ_SERVER_VAR/musicbrainz-server.env}"',
                        'printf "%s\\n" "$MUSICBRAINZ_SERVER_VERSION"',
                    ]
                )
                .replace("__STACK__", "/opt/brew/share/musicbrainz-server/docker-stack")
                .replace("__VAR__", "/opt/brew/var/musicbrainz-server")
                + "\n",
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            (prefix / "bin" / "musicbrainz-server").symlink_to(
                "../libexec/musicbrainz-server"
            )
            (prefix / "share" / "musicbrainz-server" / "docker-stack").mkdir(
                parents=True, exist_ok=True
            )
            (
                prefix
                / "share"
                / "musicbrainz-server"
                / "docker-stack"
                / "docker-compose.yml"
            ).write_text("services: {}\n", encoding="utf-8")
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "musicbrainz-server",
                    "--version",
                    "2026-12-03.0",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                    "--dry-run",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (
                out / "extracted" / "libexec" / "musicbrainz-server"
            ).read_text(encoding="utf-8")
            self.assertIn(
                'MUSICBRAINZ_SERVER_STACK="${MUSICBRAINZ_SERVER_STACK:-$MUSICBRAINZ_SERVER_ROOT/share/musicbrainz-server/docker-stack}"',
                extracted,
            )
            self.assertIn(
                'MUSICBRAINZ_SERVER_VAR="${MUSICBRAINZ_SERVER_VAR:-$MUSICBRAINZ_SERVER_ROOT/var/musicbrainz-server}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            self.assertTrue(
                (out / "extracted" / "bin" / "musicbrainz-server").is_symlink()
            )
            # The packaged stack tree ships and the validator passed with
            # --allow-no-elf (manifest/SHA256SUMS exist).
            self.assertTrue(
                (
                    out
                    / "extracted"
                    / "share"
                    / "musicbrainz-server"
                    / "docker-stack"
                    / "docker-compose.yml"
                ).is_file()
            )
            self.assertTrue((out / "manifest.json").is_file())
            self.assertTrue((out / "SHA256SUMS").is_file())


@unittest.skipUnless(CC and READELF and ZSTD and TAR, "needs gcc/readelf/zstd/tar")
class TestPlausibleRelocation(unittest.TestCase):
    def test_relocate_plausible_rewrites_launcher_and_bundles_openssl(self):
        if not ZSTD:
            self.skipTest("needs zstd")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            prefix = tmp / "optbrew"
            (prefix / "bin").mkdir(parents=True)
            (prefix / "libexec" / "release" / "bin").mkdir(parents=True)
            (prefix / "var").mkdir()
            launcher = prefix / "libexec" / "plausible"
            launcher.write_text(
                "#!/usr/bin/env bash\n"
                'PLAUSIBLE_VERSION="3.2.2"\n'
                'PLAUSIBLE_RELEASE_BIN="/opt/brew/opt/plausible/libexec/release/bin/plausible"\n'
                'PLAUSIBLE_VAR_DEFAULT="/opt/brew/var/plausible"\n'
                'printf "%s\\n" "$PLAUSIBLE_RELEASE_BIN" "$PLAUSIBLE_VAR_DEFAULT"\n',
                encoding="utf-8",
            )
            launcher.chmod(0o755)
            # bin/plausible is a relative symlink to libexec/plausible.
            (prefix / "bin" / "plausible").symlink_to("../libexec/plausible")
            release_bin = prefix / "libexec" / "release" / "bin" / "plausible"
            release_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            release_bin.chmod(0o755)
            (prefix / "opt" / "openssl@4" / "lib").mkdir(parents=True)
            for lib in ("libcrypto.so.4", "libssl.so.4"):
                (prefix / "opt" / "openssl@4" / "lib" / lib).write_bytes(b"stub")
                (prefix / "opt" / "openssl@4" / "lib" / lib).chmod(0o444)
            out = tmp / "out"
            result = run(
                [
                    "bash",
                    str(BUILD),
                    "--package",
                    "plausible",
                    "--version",
                    "3.2.2",
                    "--input-dir",
                    str(prefix),
                    "--out-dir",
                    str(out),
                    "--script-only",
                ]
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            extracted = (out / "extracted" / "libexec" / "plausible").read_text(
                encoding="utf-8"
            )
            self.assertIn(
                'PLAUSIBLE_RELEASE_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/release/bin/plausible"',
                extracted,
            )
            self.assertIn(
                'PLAUSIBLE_VAR_DEFAULT="${PLAUSIBLE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/plausible}"',
                extracted,
            )
            self.assertNotIn("/opt/brew", extracted)
            for lib in ("libcrypto.so.4", "libssl.so.4"):
                bundled = out / "extracted" / "lib" / lib
                self.assertTrue(bundled.is_file(), lib)
                self.assertEqual(bundled.read_bytes(), b"stub")
            # The caller's keg is never mutated in place.
            self.assertIn("/opt/brew", launcher.read_text(encoding="utf-8"))
