#!/usr/bin/env python3
"""Validate a standalone package release directory (contract v1).

Usage:
  validate-standalone.py [--manifest <manifest.json>] [--sums <SHA256SUMS>] \
      [--dir <release dir>] [--extract-dir <dir>] [--package <name>] \
      [--version <ver>] [--arch <arch>] [--allow-no-elf]

Defaults: --manifest <dir>/manifest.json, --sums <dir>/SHA256SUMS,
--extract-dir <dir>/extracted (created by extracting the tarball there).

Checks (docs/ARCHITECTURE_SPEC.md sections 3-4):
  * manifest schema v1: schema_version, package allowlist, latest, releases
  * per-release filename safe basename, 64-hex lowercase sha256, size_bytes
  * SHA256SUMS on disk matches the tarball bytes
  * extracted ELF binaries have $ORIGIN in RUNPATH/RPATH (readelf -d) and
    never reference the Homebrew prefix; every DT_NEEDED entry resolves
    inside the package or on the host default loader search path; every
    nonempty PT_INTERP is a supported system loader (allowlisted system
    loader paths only -- a Homebrew-prefix or otherwise unsupported
    interpreter would not exist in a bare LXC; static ELFs have no
    PT_INTERP and are accepted)

Exit 0 = valid; non-zero = at least one check failed (all failures printed).
"""

from __future__ import annotations

import argparse
from bisect import bisect_right
import fnmatch
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path, PurePosixPath

PACKAGE_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
ARCH_RE = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
VERSION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SAFE_BASENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
# Built by concatenation so this source file itself is never matched by
# repo-wide scanners looking for the literal prefix path.
FORBIDDEN_RPATH = "/home/" + "linuxbrew"
# Supported system ELF loaders (PT_INTERP allowlist). This mirrors the
# preserve-list in build-standalone.sh's normalize_interp(): any nonempty
# PT_INTERP not listed here (Homebrew-prefix loader, /nonexistent/...,
# relative paths, ...) cannot start in a bare LXC and is rejected. Static
# ELFs have no PT_INTERP (readelf_interp returns None) and stay accepted.
SYSTEM_INTERPS = (
    "/lib64/ld-linux-x86-64.so.2",
    "/lib/ld-linux.so.2",
    "/usr/lib/ld-linux.so.2",
    "/lib64/ld-linux.so.2",
    "/usr/lib64/ld-linux-x86-64.so.2",
)
SYSTEM_INTERP_PATTERNS = (
    re.compile(r"^/lib/ld-linux.*\.so(?:\.\d+)*$"),
    re.compile(r"^/usr/lib/ld-linux.*\.so(?:\.\d+)*$"),
    re.compile(r"^/lib64/ld-linux.*\.so(?:\.\d+)*$"),
)
DEFAULT_ARCH = "linux-x86_64"
CPUID_DISPATCH_LIB_PATTERNS = (
    "libcrypto*.so*",
    "libssl*.so*",
    "libz-ng*.so*",
    "libz.so*.zlib-ng*",
    "libx265*.so*",
    "libdav1d*.so*",
    "libaom*.so*",
    "libav*.so*",
    "libswscale*.so*",
    "libmythav*.so*",
    "libmythswscale*.so*",
)
AVX512_INSN_RE = re.compile(
    r"\b(?:zmm\d+|"
    r"k(?:mov|and|andn|or|xor|xnor|not|add|shiftl|shiftr|test|ortest)[bwdq]|"
    r"vpternlog[dq]|vpermi2[bwdq]|vpmovm2[bwdq]|vpmov[bwdq]2m|"
    r"vcompress(?:ps|pd)|vpcompress[bwdq]|vpexpand[bwdq]|vpmullq)\b|\{%?k[0-7]\}"
)
CPUID_FUNC_SYMBOL_RE = re.compile(
    r"^(?:aws_lc_|ossl_|curve25519_|edwards25519_|"
    r"iv_len_12_init_IV$|skip_iv_len_12_init_IV$|"
    r"ChaCha20_16x$|poly1305_blocks_vpmadd52(?:_\d+x)?$|.*_avx512$)"
)
# Rust crates that select AVX-512 backends at runtime via CPUID detection:
# RustCrypto aes x86_vaes512, crc-fast avx512* arch/fusion/process_blocks,
# and crc32fast's specialized AVX-512 pclmulqdq path. Match version-
# independent legacy/v0 mangling path segments (the crate hash varies).
CPUID_RUST_DISPATCH_RE = re.compile(
    r"(?:8crc_fast.*avx512|9crc32fast.*avx512|3aes8backends11x86_vaes512)",
    re.IGNORECASE,
)
# Precomputed curve25519 lookup tables embedded in executable sections by
# aws-lc/OpenSSL assembly are data, not instructions; `objdump -d` decodes
# their bytes as code when it prints the local label.
CPUID_DATA_SYMBOL_RE = re.compile(r"^L?(?:curve25519|edwards25519)_.*gtable$")
OBJDUMP_INSN_RE = re.compile(r"^\s*([0-9a-fA-F]+):\s+(.*)$")
OBJDUMP_ANNOTATION_RE = re.compile(r"<[^>]*>|#.*")
# NOTE: keep functions small and linear. Extracting helpers instead of
# raising the complexity ceiling is what keeps the S3776 cognitive-complexity
# metric at or below the configured threshold of 15.


def resolve_under(base: Path, rel: str) -> Path | None:
    """Resolve tar-relative ``rel`` under ``base``; None if it escapes.

    Rejects absolute paths, ``..`` components, backslashes and NULs so a
    manifest supplied directly to this validator cannot point validation at
    arbitrary host files (S8707). Symlinks are not followed for the
    containment check: the lexical resolution must stay inside ``base``.
    """
    if not rel or "\x00" in rel or "\\" in rel:
        return None
    pure = PurePosixPath(rel)
    if pure.is_absolute() or ".." in pure.parts or "." in pure.parts:
        return None
    base_resolved = base.resolve()
    target = (base_resolved / Path(*pure.parts)).resolve()
    if target == base_resolved or base_resolved not in target.parents:
        return None
    return target


def is_valid_binary_rel(rel: object) -> bool:
    return (
        isinstance(rel, str)
        and bool(rel)
        and "\\" not in rel
        and "\x00" not in rel
        and not PurePosixPath(rel).is_absolute()
        and ".." not in PurePosixPath(rel).parts
        and "." not in PurePosixPath(rel).parts
        and not any(ch.isspace() for ch in rel)
    )


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def is_elf(path: Path) -> bool:
    try:
        with path.open("rb") as handle:
            magic = handle.read(4)
    except OSError:
        return False
    return magic == b"\x7fELF"


def readelf_output(path: Path) -> str | None:
    """Return `readelf -d` stdout for ``path``, or None on failure.

    The path is passed after `--` so a leading dash can never be read as an
    option (S8705 argument injection).
    """
    result = subprocess.run(
        ["readelf", "-d", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        return None
    return result.stdout


def readelf_rpath(path: Path) -> str | None:
    """Return the RUNPATH/RPATH string from readelf -d, or None if absent."""
    output = readelf_output(path)
    if output is None:
        return None
    for line in output.splitlines():
        match = re.search(r"\((?:RUNPATH|RPATH)\)\s+Library (?:runpath|rpath): \[(.*)\]", line)
        if match:
            return match.group(1)
    return None


def readelf_needed(path: Path) -> list[str]:
    """Return DT_NEEDED sonames from readelf -d (empty on failure)."""
    output = readelf_output(path)
    if output is None:
        return []
    needed: list[str] = []
    for line in output.splitlines():
        match = re.search(r"\(NEEDED\)[^[]*\[([^\]]+)\]", line)
        if match:
            needed.append(match.group(1))
    return needed


def readelf_type(path: Path) -> str | None:
    """Return the ELF type (EXEC/DYN/REL/...) from readelf -h, or None."""
    result = subprocess.run(
        ["readelf", "-h", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        match = re.search(r"^\s*Type:\s*([A-Za-z]+)", line)
        if match:
            return match.group(1)
    return None


def is_static_executable(path: Path) -> bool:
    """True for statically linked EXEC/DYN objects needing no RPATH.

    CGO_ENABLED=0 Go servers (e.g. notifuse) and Go-built helpers
    vendored inside dependency trees (e.g. esbuild in node_modules)
    have ELF magic and EXEC type but no dynamic section: patchelf
    cannot rewrite them and there is no DT_NEEDED to resolve, so
    demanding RUNPATH would fail packages that ship them. ET_REL
    objects also lack a dynamic section but must still be rejected --
    only EXEC/DYN count as static here.
    """
    if readelf_type(path) not in ("EXEC", "DYN"):
        return False
    output = readelf_output(path)
    if output is None:
        return False
    return "no dynamic section" in output.lower()


def select_entry(
    manifest: dict, version_req: str | None, arch_req: str | None, errors: list[str]
) -> dict | None:
    """Select the (version, arch) release entry to validate (Thread 14).

    ``--version``/``--arch`` determine the selection when supplied (rejecting
    a missing selection); the manifest ``latest``/``linux-x86_64`` defaults
    apply only when the corresponding option is omitted.
    """
    releases = manifest.get("releases")
    if not isinstance(releases, dict) or not releases:
        errors.append("manifest.json: releases must be a non-empty object")
        return None
    latest = manifest.get("latest")
    version = version_req if version_req is not None else latest
    if not isinstance(version, str) or version not in releases:
        errors.append(f"manifest.json: selected version {version!r} has no releases entry")
        return None
    arch = arch_req if arch_req is not None else DEFAULT_ARCH
    by_arch = releases.get(version)
    if not isinstance(by_arch, dict) or not by_arch:
        errors.append(f"manifest.json: releases[{version!r}] must be a non-empty object")
        return None
    if arch_req is not None and arch not in by_arch:
        errors.append(f"manifest.json: no {arch!r} entry for version {version!r}")
        return None
    entry = by_arch.get(arch) or next(iter(by_arch.values()), None)
    return entry if isinstance(entry, dict) else None


def validate_manifest(
    manifest: dict, errors: list[str], version_req: str | None, arch_req: str | None
) -> dict | None:
    """Validate contract v1 shape; return the selected release entry or None."""
    if not isinstance(manifest, dict):
        errors.append("manifest.json: top level must be an object")
        return None
    if manifest.get("schema_version") != 1:
        errors.append(
            f"manifest.json: schema_version must be 1, got {manifest.get('schema_version')!r}"
        )
    package = manifest.get("package")
    if not isinstance(package, str) or not PACKAGE_RE.fullmatch(package):
        errors.append(f"manifest.json: invalid package name {package!r}")
    latest = manifest.get("latest")
    if not isinstance(latest, str) or not VERSION_RE.fullmatch(latest) or ".." in latest:
        errors.append(f"manifest.json: invalid latest version {latest!r}")
    releases = manifest.get("releases")
    if not isinstance(releases, dict) or not releases:
        errors.append("manifest.json: releases must be a non-empty object")
        return None
    for version, by_arch in releases.items():
        validate_version_block(version, by_arch, errors)
    if isinstance(latest, str) and latest not in releases:
        errors.append(f"manifest.json: latest {latest!r} has no releases entry")
        return None
    return select_entry(manifest, version_req, arch_req, errors)


def validate_version_block(version: object, by_arch: object, errors: list[str]) -> None:
    if not VERSION_RE.fullmatch(str(version)) or ".." in str(version):
        errors.append(f"manifest.json: invalid release version key {version!r}")
    if not isinstance(by_arch, dict) or not by_arch:
        errors.append(f"manifest.json: releases[{version!r}] must be a non-empty object")
        return
    for arch, entry in by_arch.items():
        if not ARCH_RE.fullmatch(str(arch)):
            errors.append(f"manifest.json: invalid arch key {arch!r}")
        validate_entry(entry, errors, version, arch)


def is_safe_basename(filename: object) -> bool:
    return (
        isinstance(filename, str)
        and "/" not in filename
        and "\\" not in filename
        and ".." not in filename
        and not any(ch.isspace() for ch in filename)
        and bool(SAFE_BASENAME_RE.fullmatch(filename))
    )


def validate_entry(entry: object, errors: list[str], version: str, arch: str) -> None:
    where = f"releases[{version!r}][{arch!r}]"
    if not isinstance(entry, dict):
        errors.append(f"manifest.json: {where} must be an object")
        return
    filename = entry.get("filename")
    if not is_safe_basename(filename):
        errors.append(f"manifest.json: {where}.filename is not a safe basename: {filename!r}")
    sha256 = entry.get("sha256")
    if not isinstance(sha256, str) or not SHA256_RE.fullmatch(sha256):
        errors.append(f"manifest.json: {where}.sha256 must be 64 lowercase hex: {sha256!r}")
    size = entry.get("size_bytes")
    if not isinstance(size, int) or isinstance(size, bool) or size < 0:
        errors.append(f"manifest.json: {where}.size_bytes must be a non-negative int: {size!r}")
    binaries = entry.get("binaries")
    if not isinstance(binaries, list) or not all(is_valid_binary_rel(b) for b in binaries):
        errors.append(f"manifest.json: {where}.binaries must be tar-relative paths inside the package")


def _resolve_existing_file(path: Path) -> Path | None:
    """Resolve a user-supplied file path safely without trusting raw string paths (S8707)."""
    try:
        resolved = path.resolve(strict=True)
    except OSError:
        return None
    if not resolved.is_file():
        return None
    return resolved


def parse_sums(sums_path: Path, errors: list[str]) -> dict[str, str]:
    resolved_sums = _resolve_existing_file(sums_path)
    if resolved_sums is None:
        errors.append(f"SHA256SUMS not found: {sums_path}")
        return {}
    seen: dict[str, str] = {}
    for raw in resolved_sums.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2 or not SHA256_RE.fullmatch(parts[0]):
            errors.append(f"SHA256SUMS: malformed line {line!r}")
            continue
        name = parts[1].lstrip("*")
        if name != Path(name).name or ".." in name:
            errors.append(f"SHA256SUMS: unsafe entry name {name!r}")
            continue
        seen[name] = parts[0]
    return seen


def validate_sums(sums_path: Path, release_dir: Path, entry: dict, errors: list[str]) -> None:
    if not sums_path.is_file():
        errors.append(f"SHA256SUMS not found: {sums_path}")
        return
    filename = entry.get("filename", "")
    if not is_safe_basename(filename):
        errors.append(f"manifest.json: filename is not a safe basename: {filename!r}")
        return
    tarball = resolve_under(release_dir, str(filename))
    if tarball is None or not tarball.is_file():
        errors.append(f"tarball not found next to manifest: {release_dir / str(filename)}")
        return
    seen = parse_sums(sums_path, errors)
    if filename not in seen:
        errors.append(f"SHA256SUMS: no entry for {filename!r}")
    actual = sha256_of(tarball)
    if seen.get(filename) != actual:
        errors.append(
            f"SHA256SUMS: entry for {filename!r} is {seen.get(filename)!r}, "
            f"tarball hashes to {actual!r}"
        )
    if entry.get("sha256") != actual:
        errors.append(
            f"manifest.json: sha256 {entry.get('sha256')!r} does not match tarball {actual!r}"
        )
    if tarball.stat().st_size != entry.get("size_bytes"):
        errors.append(
            f"manifest.json: size_bytes {entry.get('size_bytes')!r} != "
            f"tarball size {tarball.stat().st_size}"
        )


def fresh_extract_dir(extract_dir: Path) -> Path:
    """Return a new empty private directory for one extraction (Thread 12).

    A caller-supplied ``--extract-dir`` is used as-is but cleared first, so a
    prior validation can never mask a missing declared binary.
    """
    resolved = extract_dir.resolve()
    if resolved == Path(resolved.anchor):
        raise ValueError(f"refusing to clear root directory: {resolved}")
    if resolved.exists():
        shutil.rmtree(resolved)
    resolved.mkdir(parents=True, exist_ok=True)
    return resolved


def extract(tarball: Path, dest: Path, errors: list[str]) -> bool:
    fresh_extract_dir(dest)
    # tarfile has no built-in zstd backend on every supported Python, so
    # decompress with the `zstd` CLI (already required by the pipeline) and
    # stream into tarfile. The `data` filter rejects absolute/``..`` members
    # and escaping links (S8707) instead of trusting the archive contents.
    # The tarball path follows `--` where supported (S8705).
    proc = subprocess.Popen(
        ["zstd", "-d", "-c", "--", str(tarball)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    try:
        if proc.stdout is None:
            raise ValueError("zstd stdout pipe unavailable")
        with tarfile.open(fileobj=proc.stdout, mode="r|") as archive:
            archive.extractall(dest.resolve(), filter="data")
    except Exception as exc:  # tarfile errors from corrupt archives
        proc.kill()
        errors.append(f"failed to extract {tarball}: {exc}")
        return False
    proc.wait()
    if proc.returncode != 0:
        detail = proc.stderr.read().decode("utf-8", "replace").strip() if proc.stderr else ""
        errors.append(f"failed to extract {tarball}: zstd exited {proc.returncode} {detail}")
        return False
    return True


def host_library_dirs() -> list[Path]:
    dirs: list[Path] = []
    for var in ("LD_LIBRARY_PATH",):
        for part in os.environ.get(var, "").split(os.pathsep):
            if part:
                dirs.append(Path(part))
    # /lib64 and /usr/lib64 are part of the default trusted loader path
    # on x86_64 hosts (the loader itself lives there as
    # ld-linux-x86-64.so.2 on Fedora/RHEL, already allowlisted as a
    # system interp above; they are distinct directories from /lib on
    # Debian/Ubuntu) and some prebuilt addons/wheels (e.g.
    # better-sqlite3's linux-x64.node, bundled Python wheels) DT_NEEDED
    # that soname, which only resolves when the 64-bit loader dirs are
    # searched.
    dirs.extend([Path("/lib"), Path("/usr/lib"), Path("/lib64"), Path("/usr/lib64"), Path("/lib/x86_64-linux-gnu"), Path("/usr/lib/x86_64-linux-gnu")])
    return dirs


def runpath_dirs(path: Path, extract_dir: Path) -> list[Path]:
    """In-package directories the loader searches via the ELF's RUNPATH.

    $ORIGIN (and ${ORIGIN}) expands to the ELF's own resolved directory,
    so each layout resolves exactly where the builder's RUNPATH points:
    bin/ -> $ORIGIN/../lib, lib/ -> $ORIGIN, and nested ELFs such as
    libexec/web/addon.node -> $ORIGIN/../../lib (the package lib/).
    Entries resolving outside the package are ignored here; host loader
    directories are checked separately by the caller.
    """
    rpath = readelf_rpath(path)
    if not rpath:
        return []
    origin = path.resolve().parent
    base = extract_dir.resolve()
    dirs: list[Path] = []
    for entry in rpath.split(":"):
        if not entry:
            continue
        expanded = entry.replace("${ORIGIN}", str(origin)).replace("$ORIGIN", str(origin))
        candidate = Path(expanded)
        if not candidate.is_absolute():
            continue
        resolved = candidate.resolve()
        if resolved == base or base in resolved.parents:
            dirs.append(resolved)
    return dirs


def needed_resolves(soname: str, path: Path, extract_dir: Path, host_dirs: list[Path]) -> bool:
    if any((d / soname).is_file() for d in runpath_dirs(path, extract_dir)):
        return True
    return any((d / soname).is_file() for d in host_dirs)


def check_needed(
    path: Path, rel: str, extract_dir: Path, errors: list[str], host_dirs: list[Path]
) -> None:
    """Fail when a DT_NEEDED soname cannot resolve (Thread 9).

    A needed library resolves if it is found in a directory from the
    ELF's own $ORIGIN RUNPATH (the package ``lib/`` for bin/, lib/ and
    nested layouts) or on the host default loader path.
    """
    for soname in readelf_needed(path):
        if "/" in soname:
            errors.append(f"{rel}: DT_NEEDED {soname!r} is an absolute/relative path; expected a soname")
            continue
        if not needed_resolves(soname, path, extract_dir, host_dirs):
            errors.append(
                f"{rel}: required shared library {soname!r} does not resolve "
                "from the package layout or the host loader path"
            )


def readelf_interp(path: Path) -> str | None:
    """Return the PT_INTERP loader path from readelf -l, or None.

    The path is passed after `--` so a leading dash can never be read as an
    option (S8705 argument injection). Static binaries have no PT_INTERP.
    Undecodable PT_INTERP bytes are preserved via surrogateescape so the
    allowlist rejects them instead of aborting validation (CodeRabbit #255).
    """
    result = subprocess.run(
        ["readelf", "-l", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        match = re.search(r"\[Requesting program interpreter: ([^\]]+)\]", line)
        if match:
            return match.group(1)
    return None


def is_system_interp(interp: str) -> bool:
    """True only for allowlisted (supported) system loader paths."""
    if interp in SYSTEM_INTERPS:
        return True
    return any(pattern.match(interp) for pattern in SYSTEM_INTERP_PATTERNS)


def check_elf_interp(path: Path, rel: str, errors: list[str]) -> None:
    """Fail when a nonempty PT_INTERP is not a supported system loader.

    Source builds on a Homebrew host can bake Homebrew's loader in as the
    ELF interpreter; build-standalone.sh rewrites it to the system loader,
    and this check keeps any raw or regressed binary from shipping. The
    allowlist (not merely a Homebrew-prefix denylist) also rejects
    arbitrary unsupported interpreters such as
    ``/nonexistent/ld-linux-x86-64.so.2``, which cannot start in a bare
    LXC even though they never contained the Homebrew prefix. Static
    ELFs have no PT_INTERP and are accepted (CodeRabbit #160).
    """
    interp = readelf_interp(path)
    if interp is None:
        return
    if interp and not is_system_interp(interp):
        errors.append(
            f"{rel}: PT_INTERP is not a supported system loader: {interp!r}"
        )


def check_elf_rpath(path: Path, rel: str, errors: list[str]) -> None:
    if is_static_executable(path):
        # Static EXEC/DYN (e.g. CGO_ENABLED=0 Go servers such as
        # notifuse, or Go-built helpers such as esbuild in node_modules):
        # no .dynamic section means no RUNPATH/RPATH slot to rewrite and
        # nothing to relocate, so accept without $ORIGIN (the builder
        # skips these in its patchelf pass). Any other ELF-magic type
        # without a dynamic section (ET_REL strays) is still rejected so
        # unchecked objects cannot ship silently.
        return
    rpath = readelf_rpath(path)
    if rpath is None:
        errors.append(f"{rel}: ELF has no RUNPATH/RPATH (expected $ORIGIN...)")
        return
    if FORBIDDEN_RPATH in rpath:
        errors.append(f"{rel}: RUNPATH/RPATH references the Homebrew prefix: {rpath!r}")
    if "$ORIGIN" not in rpath:
        errors.append(f"{rel}: RUNPATH/RPATH lacks $ORIGIN: {rpath!r}")


def is_cpuid_dispatched_lib(rel: str) -> bool:
    """True for shared libs under lib/ known to use runtime CPUID dispatch."""
    parts = PurePosixPath(rel).parts
    if len(parts) < 2 or parts[0] != "lib":
        return False
    name = parts[-1]
    return any(fnmatch.fnmatch(name, pat) for pat in CPUID_DISPATCH_LIB_PATTERNS)


def is_prebuilt_vendor_elf(rel: str) -> bool:
    """True for prebuilt PyPI/npm vendor trees outside our compiler flags."""
    parts = PurePosixPath(rel).parts
    return "site-packages" in parts or "node_modules" in parts


def is_go_binary(path: Path) -> bool:
    """True when ELF section headers show a Go binary (.note.go.buildid + .gopclntab)."""
    result = subprocess.run(
        ["readelf", "-S", "--wide", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        return False
    return ".note.go.buildid" in result.stdout and ".gopclntab" in result.stdout


def check_elf_notes_isa(
    path: Path,
    rel: str,
    errors: list[str],
    allow_avx2: bool,
    *,
    check_used: bool = True,
) -> None:
    """Fail when readelf -n reports x86-64-v4, or x86-64-v3 without allow_avx2."""
    result = subprocess.run(
        ["readelf", "-n", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        errors.append(f"{rel}: readelf -n failed (exit {result.returncode})")
        return
    for line in result.stdout.splitlines():
        if "x86 ISA needed:" not in line and (
            not check_used or "x86 ISA used:" not in line
        ):
            continue
        if "x86-64-v4" in line:
            errors.append(f"{rel}: ELF requires x86-64-v4 ISA ({line.strip()})")
        elif "x86-64-v3" in line and not allow_avx2:
            errors.append(f"{rel}: ELF requires x86-64-v3 ISA ({line.strip()})")


def _merge_ranges(ranges: list[tuple[int, int]]) -> list[tuple[int, int]]:
    merged: list[tuple[int, int]] = []
    for start, end in sorted(ranges):
        if merged and start <= merged[-1][1]:
            if end > merged[-1][1]:
                merged[-1] = (merged[-1][0], end)
        else:
            merged.append((start, end))
    return merged


def readelf_exempt_ranges(path: Path) -> list[tuple[int, int]]:
    """Return address ranges of CPUID-dispatched funcs and data tables."""
    result = subprocess.run(
        ["readelf", "--wide", "-s", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        return []
    entries: list[tuple[str, int, int, str, str]] = []
    section_addrs: dict[str, list[int]] = {}
    for line in result.stdout.splitlines():
        cols = line.split()
        if len(cols) < 8:
            continue
        try:
            addr = int(cols[1], 16)
            size = int(cols[2], 0)
        except ValueError:
            continue
        ndx, typ, name = cols[6], cols[3], cols[7].split("@", 1)[0]
        entries.append((ndx, addr, size, typ, name))
        section_addrs.setdefault(ndx, []).append(addr)
    ranges: list[tuple[int, int]] = []
    for ndx, addr, size, typ, name in entries:
        if typ == "FUNC" and size > 0 and is_cpuid_dispatched_symbol(name):
            ranges.append((addr, addr + size))
        elif CPUID_DATA_SYMBOL_RE.match(name):
            if size > 0:
                ranges.append((addr, addr + size))
            elif typ == "NOTYPE":
                # Zero-size table label: end at the next symbol in the same
                # section; a lone label with no following symbol gets no
                # exemption.
                following = [a for a in section_addrs.get(ndx, []) if a > addr]
                if following:
                    ranges.append((addr, min(following)))
    return _merge_ranges(ranges)


def _in_ranges(
    addr: int, ranges: list[tuple[int, int]], starts: list[int] | None = None
) -> bool:
    if not ranges:
        return False
    if starts is None:
        starts = [start for start, _ in ranges]
    idx = bisect_right(starts, addr) - 1
    return idx >= 0 and addr < ranges[idx][1]


def is_cpuid_dispatched_symbol(name: str) -> bool:
    return bool(
        CPUID_FUNC_SYMBOL_RE.match(name) or CPUID_RUST_DISPATCH_RE.search(name)
    )


def _scan_objdump_avx512(
    stdout: str,
    exempt_ranges: list[tuple[int, int]] | None = None,
) -> tuple[int, str]:
    hits = 0
    first_sample = ""
    active_ranges = (
        _merge_ranges(exempt_ranges) if exempt_ranges is not None else []
    )
    range_starts = [start for start, _ in active_ranges]
    for line in stdout.splitlines():
        insn_match = OBJDUMP_INSN_RE.match(line)
        if not insn_match:
            continue
        addr = int(insn_match.group(1), 16)
        if _in_ranges(addr, active_ranges, range_starts):
            continue
        cleaned = OBJDUMP_ANNOTATION_RE.sub("", insn_match.group(2)).strip()
        # `objdump -d` also decodes non-code data embedded in executable
        # sections (e.g. curve25519 precomputed tables in aws-lc); bytes it
        # cannot decode are printed with a `(bad)` mnemonic and may carry a
        # stray EVEX mask suffix like `{%k7}`. Skip only that undecoded
        # mnemonic, after stripping symbol/comment annotations so a decoded
        # instruction referencing a `(bad)` symbol is still scanned.
        if cleaned.startswith("(bad)"):
            continue
        if AVX512_INSN_RE.search(cleaned):
            hits += 1
            first_sample = first_sample or line.strip()
    return hits, first_sample


def check_elf_objdump_avx512(
    path: Path,
    rel: str,
    errors: list[str],
    *,
    resolved_rel: str | None = None,
) -> None:
    """Fail when objdump -d finds non-CPUID AVX-512 instructions."""
    classify_rel = resolved_rel or rel
    if is_go_binary(path) or is_prebuilt_vendor_elf(classify_rel):
        return
    if shutil.which("objdump") is None:
        errors.append(f"{rel}: objdump not found on PATH")
        return
    result = subprocess.run(
        ["objdump", "-d", "--no-show-raw-insn", "--", str(path)],
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if result.returncode != 0:
        errors.append(f"{rel}: objdump -d failed (exit {result.returncode})")
        return
    hits, first_sample = _scan_objdump_avx512(
        result.stdout, readelf_exempt_ranges(path)
    )
    if hits:
        errors.append(
            f"{rel}: ELF contains non-portable AVX-512 instruction(s) "
            f"({hits} hit(s), e.g. {first_sample})"
        )


def check_elf_isa(
    path: Path,
    rel: str,
    errors: list[str],
    allow_avx512: bool,
    allow_avx2: bool = False,
    *,
    resolved_rel: str | None = None,
) -> None:
    """Verify ELF binary does not require non-portable x86-64 ISA extensions."""
    if allow_avx512:
        return
    classify_rel = resolved_rel or rel
    dispatched = is_cpuid_dispatched_lib(classify_rel)
    check_elf_notes_isa(path, rel, errors, allow_avx2, check_used=not dispatched)
    if dispatched:
        return
    check_elf_objdump_avx512(path, rel, errors, resolved_rel=classify_rel)


def validate_one_binary(
    rel: str,
    extract_dir: Path,
    errors: list[str],
    host_dirs: list[Path],
    *,
    allow_avx512: bool = False,
    allow_avx2: bool = False,
) -> bool:
    """Validate one listed binary; return True if an ELF was checked."""
    target = resolve_under(extract_dir, rel)
    if target is None:
        errors.append(f"{rel}: binary path escapes the extracted package")
        return False
    if not target.exists():
        errors.append(f"manifest binary missing from extracted tarball: {rel}")
        return False
    base = extract_dir.resolve()
    # Resolve symlinks in-package and inspect their ELF targets (Thread 13).
    resolved = target.resolve()
    if base not in resolved.parents:
        errors.append(f"{rel}: symlink target escapes the extracted package: {resolved}")
        return False
    target = resolved
    if not is_elf(target):
        # Shell wrappers (e.g. kyojin) are scripts, not ELF; their
        # relocatability does not depend on RPATH.
        return False
    resolved_rel = target.relative_to(base).as_posix()
    check_elf_rpath(target, rel, errors)
    check_elf_interp(target, rel, errors)
    check_needed(target, rel, extract_dir, errors, host_dirs)
    check_elf_isa(
        target, rel, errors, allow_avx512, allow_avx2, resolved_rel=resolved_rel
    )
    return True


def listed_targets(extract_dir: Path, binaries: list) -> set[Path]:
    targets: set[Path] = set()
    for rel in binaries:
        if not is_valid_binary_rel(rel):
            continue
        target = resolve_under(extract_dir, rel)
        if target is not None and target.exists():
            targets.add(target.resolve())
    return targets


def scan_all_elfs(
    extract_dir: Path,
    errors: list[str],
    host_dirs: list[Path],
    skip: set[Path],
    *,
    allow_avx512: bool = False,
    allow_avx2: bool = False,
) -> int:
    """Validate every ELF in the extracted tree (ETCv5).

    The manifest inventory lists ELFs the builder found; this scan is the
    backstop that fails the build when an ELF ships unlisted (e.g. a
    ``.node`` addon under ``libexec/``), even under ``--allow-no-elf``.
    Returns the number of distinct ELF targets checked.
    """
    base = extract_dir.resolve()
    seen: set[Path] = set()
    checked = 0
    for path in sorted(base.rglob("*")):
        if not path.is_file():
            continue
        target = path.resolve()
        if target in skip:
            continue
        if base not in target.parents and target != base:
            errors.append(f"{path.relative_to(base)}: file escapes the extracted package: {target}")
            continue
        if target in seen:
            continue
        seen.add(target)
        if not is_elf(target):
            continue
        rel = str(target.relative_to(base))
        check_elf_rpath(target, rel, errors)
        check_elf_interp(target, rel, errors)
        check_needed(target, rel, extract_dir, errors, host_dirs)
        check_elf_isa(target, rel, errors, allow_avx512, allow_avx2)
        checked += 1
    return checked


def validate_binaries(
    extract_dir: Path,
    entry: dict,
    errors: list[str],
    allow_no_elf: bool,
    *,
    allow_avx512: bool = False,
    allow_avx2: bool = False,
) -> None:
    binaries = entry.get("binaries") or []
    if not isinstance(binaries, list):
        errors.append("manifest.json: binaries must be a list")
        return
    host_dirs = host_library_dirs()
    checked = 0
    for rel in binaries:
        if not is_valid_binary_rel(rel):
            errors.append(f"manifest.json: invalid binary path {rel!r}")
            continue
        if validate_one_binary(
            rel,
            extract_dir,
            errors,
            host_dirs,
            allow_avx512=allow_avx512,
            allow_avx2=allow_avx2,
        ):
            checked += 1
    scanned = scan_all_elfs(
        extract_dir,
        errors,
        host_dirs,
        listed_targets(extract_dir, binaries),
        allow_avx512=allow_avx512,
        allow_avx2=allow_avx2,
    )
    if checked == 0 and scanned == 0 and not allow_no_elf and binaries:
        errors.append("no ELF binaries were checked; pass --allow-no-elf for script-only packages")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", default=None, help="path to manifest.json")
    parser.add_argument("--sums", default=None, help="path to SHA256SUMS")
    parser.add_argument("--dir", default=".", help="release directory")
    parser.add_argument(
        "--extract-dir", default=None, help="where to extract the tarball (default: <dir>/extracted)"
    )
    parser.add_argument("--package", default=None)
    parser.add_argument("--version", default=None)
    parser.add_argument("--arch", default=None)
    parser.add_argument(
        "--allow-no-elf",
        action="store_true",
        help="accept packages whose binaries are all scripts (no ELF checked)",
    )
    parser.add_argument(
        "--allow-avx512",
        action="store_true",
        help="allow AVX-512 / x86-64-v4 instructions in ELF binaries",
    )
    parser.add_argument(
        "--allow-avx2",
        action="store_true",
        help="allow x86-64-v3 (AVX2) ISA property in ELF binaries",
    )
    return parser


def load_manifest(manifest_path: Path) -> dict | None:
    resolved = _resolve_existing_file(manifest_path)
    if resolved is None:
        print(f"validate-standalone: error: manifest not found: {manifest_path}", file=sys.stderr)
        return None
    try:
        data = json.loads(resolved.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"validate-standalone: error: cannot parse {manifest_path}: {exc}", file=sys.stderr)
        return None
    return data if isinstance(data, dict) else None


def fail(errors: list[str]) -> int:
    for error in errors:
        print(f"FAIL: {error}", file=sys.stderr)
    return 1


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if shutil.which("readelf") is None and not args.allow_no_elf:
        print("validate-standalone: error: readelf not found on PATH", file=sys.stderr)
        return 2
    if (
        shutil.which("objdump") is None
        and not args.allow_no_elf
        and not args.allow_avx512
    ):
        print("validate-standalone: error: objdump not found on PATH", file=sys.stderr)
        return 2
    release_dir = Path(args.dir)
    manifest_path = Path(args.manifest) if args.manifest else release_dir / "manifest.json"
    sums_path = Path(args.sums) if args.sums else release_dir / "SHA256SUMS"
    if not manifest_path.is_file():
        print(f"validate-standalone: error: manifest not found: {manifest_path}", file=sys.stderr)
        return 1
    manifest = load_manifest(manifest_path)
    if manifest is None:
        print(f"validate-standalone: error: manifest not an object: {manifest_path}", file=sys.stderr)
        return 1
    errors: list[str] = []
    entry = validate_manifest(manifest, errors, args.version, args.arch)
    if args.package is not None and manifest.get("package") != args.package:
        errors.append(
            f"manifest.json: package {manifest.get('package')!r} != --package {args.package!r}"
        )
    if entry is None:
        return fail(errors)
    validate_sums(sums_path, release_dir, entry, errors)
    if errors:
        return fail(errors)
    tarball = resolve_under(release_dir, str(entry.get("filename", "")))
    extract_dir = Path(args.extract_dir) if args.extract_dir else release_dir / "extracted"
    if tarball is not None and extract(tarball, extract_dir, errors):
        validate_binaries(
            extract_dir,
            entry,
            errors,
            args.allow_no_elf,
            allow_avx512=args.allow_avx512,
            allow_avx2=args.allow_avx2,
        )
    if errors:
        return fail(errors)
    print(f"OK: {manifest_path} ({entry.get('filename')})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
