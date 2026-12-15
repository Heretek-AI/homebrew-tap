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
    never reference the Homebrew prefix

Exit 0 = valid; non-zero = at least one check failed (all failures printed).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

PACKAGE_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
ARCH_RE = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
VERSION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SAFE_BASENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
# Built by concatenation so this source file itself is never matched by
# repo-wide scanners looking for the literal prefix path.
FORBIDDEN_RPATH = "/home/" + "linuxbrew"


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


def readelf_rpath(path: Path) -> str | None:
    """Return the RUNPATH/RPATH string from readelf -d, or None if absent."""
    result = subprocess.run(
        ["readelf", "-d", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        match = re.search(r"\((?:RUNPATH|RPATH)\)\s+Library (?:runpath|rpath): \[(.*)\]", line)
        if match:
            return match.group(1)
    return None


def validate_manifest(manifest: dict, errors: list[str]) -> dict | None:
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
        if not VERSION_RE.fullmatch(str(version)) or ".." in str(version):
            errors.append(f"manifest.json: invalid release version key {version!r}")
        if not isinstance(by_arch, dict) or not by_arch:
            errors.append(f"manifest.json: releases[{version!r}] must be a non-empty object")
            continue
        for arch, entry in by_arch.items():
            if not ARCH_RE.fullmatch(str(arch)):
                errors.append(f"manifest.json: invalid arch key {arch!r}")
            validate_entry(entry, errors, version, arch)
    if isinstance(latest, str) and latest not in releases:
        errors.append(f"manifest.json: latest {latest!r} has no releases entry")
        return None
    if not isinstance(latest, str):
        return None
    by_arch = releases.get(latest) or {}
    preferred = by_arch.get("linux-x86_64") or next(iter(by_arch.values()), None)
    return preferred if isinstance(preferred, dict) else None


def validate_entry(entry: object, errors: list[str], version: str, arch: str) -> None:
    where = f"releases[{version!r}][{arch!r}]"
    if not isinstance(entry, dict):
        errors.append(f"manifest.json: {where} must be an object")
        return
    filename = entry.get("filename")
    if (
        not isinstance(filename, str)
        or "/" in filename
        or "\\" in filename
        or ".." in filename
        or any(ch.isspace() for ch in filename)
        or not SAFE_BASENAME_RE.fullmatch(filename)
    ):
        errors.append(f"manifest.json: {where}.filename is not a safe basename: {filename!r}")
    sha256 = entry.get("sha256")
    if not isinstance(sha256, str) or not SHA256_RE.fullmatch(sha256):
        errors.append(f"manifest.json: {where}.sha256 must be 64 lowercase hex: {sha256!r}")
    size = entry.get("size_bytes")
    if not isinstance(size, int) or isinstance(size, bool) or size < 0:
        errors.append(f"manifest.json: {where}.size_bytes must be a non-negative int: {size!r}")
    binaries = entry.get("binaries")
    if not isinstance(binaries, list) or not all(isinstance(b, str) for b in binaries):
        errors.append(f"manifest.json: {where}.binaries must be a list of strings")


def validate_sums(sums_path: Path, release_dir: Path, entry: dict, errors: list[str]) -> None:
    if not sums_path.is_file():
        errors.append(f"SHA256SUMS not found: {sums_path}")
        return
    filename = entry.get("filename", "")
    tarball = release_dir / str(filename)
    if not tarball.is_file():
        errors.append(f"tarball not found next to manifest: {tarball}")
        return
    expected_sha = entry.get("sha256")
    seen: dict[str, str] = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2 or not SHA256_RE.fullmatch(parts[0]):
            errors.append(f"SHA256SUMS: malformed line {line!r}")
            continue
        seen[parts[1].lstrip("*")] = parts[0]
    if filename not in seen:
        errors.append(f"SHA256SUMS: no entry for {filename!r}")
    actual = sha256_of(tarball)
    if seen.get(filename) != actual:
        errors.append(
            f"SHA256SUMS: entry for {filename!r} is {seen.get(filename)!r}, "
            f"tarball hashes to {actual!r}"
        )
    if expected_sha != actual:
        errors.append(
            f"manifest.json: sha256 {expected_sha!r} does not match tarball {actual!r}"
        )
    if tarball.stat().st_size != entry.get("size_bytes"):
        errors.append(
            f"manifest.json: size_bytes {entry.get('size_bytes')!r} != "
            f"tarball size {tarball.stat().st_size}"
        )


def extract(tarball: Path, dest: Path, errors: list[str]) -> bool:
    dest.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        ["tar", "--zstd", "-x", "-f", str(tarball), "-C", str(dest)],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        errors.append(f"failed to extract {tarball}: {result.stderr.strip()}")
        return False
    return True


def validate_binaries(
    extract_dir: Path, entry: dict, errors: list[str], allow_no_elf: bool
) -> None:
    binaries = entry.get("binaries") or []
    checked = 0
    for rel in binaries:
        target = extract_dir / rel
        if not target.is_file():
            errors.append(f"manifest binary missing from extracted tarball: {rel}")
            continue
        if target.is_symlink() or not is_elf(target):
            # Shell wrappers (e.g. kyojin) are scripts, not ELF; their
            # relocatability does not depend on RPATH.
            continue
        checked += 1
        rpath = readelf_rpath(target)
        if rpath is None:
            errors.append(f"{rel}: ELF has no RUNPATH/RPATH (expected $ORIGIN...)")
            continue
        if FORBIDDEN_RPATH in rpath:
            errors.append(f"{rel}: RUNPATH/RPATH references the Homebrew prefix: {rpath!r}")
        if "$ORIGIN" not in rpath:
            errors.append(f"{rel}: RUNPATH/RPATH lacks $ORIGIN: {rpath!r}")
    if checked == 0 and not allow_no_elf and binaries:
        errors.append(
            "no ELF binaries were checked; pass --allow-no-elf for script-only packages"
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", default=None, help="path to manifest.json")
    parser.add_argument("--sums", default=None, help="path to SHA256SUMS")
    parser.add_argument("--dir", default=".", help="release directory")
    parser.add_argument(
        "--extract-dir",
        default=None,
        help="where to extract the tarball (default: <dir>/extracted)",
    )
    parser.add_argument("--package", default=None)
    parser.add_argument("--version", default=None)
    parser.add_argument("--arch", default=None)
    parser.add_argument(
        "--allow-no-elf",
        action="store_true",
        help="accept packages whose binaries are all scripts (no ELF checked)",
    )
    args = parser.parse_args(argv)

    if shutil.which("readelf") is None and not args.allow_no_elf:
        print("validate-standalone: error: readelf not found on PATH", file=sys.stderr)
        return 2

    release_dir = Path(args.dir)
    manifest_path = Path(args.manifest) if args.manifest else release_dir / "manifest.json"
    sums_path = Path(args.sums) if args.sums else release_dir / "SHA256SUMS"

    errors: list[str] = []
    if not manifest_path.is_file():
        print(f"validate-standalone: error: manifest not found: {manifest_path}", file=sys.stderr)
        return 1
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"validate-standalone: error: cannot parse {manifest_path}: {exc}", file=sys.stderr)
        return 1

    entry = validate_manifest(manifest, errors)
    if args.package is not None and manifest.get("package") != args.package:
        errors.append(
            f"manifest.json: package {manifest.get('package')!r} != --package {args.package!r}"
        )
    if entry is None:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1

    validate_sums(sums_path, release_dir, entry, errors)
    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1

    tarball = release_dir / str(entry.get("filename", ""))
    extract_dir = Path(args.extract_dir) if args.extract_dir else release_dir / "extracted"
    if extract(tarball, extract_dir, errors):
        validate_binaries(extract_dir, entry, errors, args.allow_no_elf)

    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(f"OK: {manifest_path} ({entry.get('filename')})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
