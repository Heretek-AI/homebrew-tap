#!/usr/bin/env python3
"""Generate SHA256SUMS + manifest.json (contract v1) for a standalone tarball.

Usage:
  generate-manifest.py --package <name> --version <ver> --arch linux-x86_64 \
      --tarball <path.tar.zst> --binaries bin/foo,bin/bar \
      [--rocm-version <ver>] [--rpath-mode origin] \
      [--out-dir <dir>] [--merge-manifest <existing manifest.json>]

Writes <out-dir>/SHA256SUMS and <out-dir>/manifest.json. Validation follows
docs/ARCHITECTURE_SPEC.md section 3: schema_version 1, package name
allowlist, safe tarball basename, lowercase 64-hex SHA256.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

PACKAGE_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
# Arch identifiers contain an underscore (linux-x86_64); the package-name
# allowlist in the spec does not, so they need separate patterns.
ARCH_RE = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
VERSION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SAFE_BASENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def die(message: str) -> int:
    print(f"generate-manifest: error: {message}", file=sys.stderr)
    return 1


def validate_package(package: str) -> None:
    if not PACKAGE_RE.fullmatch(package):
        raise ValueError(
            f"invalid --package {package!r}: must match ^[a-z0-9][a-z0-9-]*$"
        )


def validate_arch(arch: str) -> None:
    if not ARCH_RE.fullmatch(arch):
        raise ValueError(f"invalid --arch {arch!r}: must match ^[a-z0-9][a-z0-9_-]*$")


def validate_version(version: str) -> None:
    if not VERSION_RE.fullmatch(version) or ".." in version:
        raise ValueError(f"invalid --version {version!r}")


def validate_safe_basename(name: str) -> None:
    if (
        "/" in name
        or "\\" in name
        or ".." in name
        or any(ch.isspace() for ch in name)
        or not SAFE_BASENAME_RE.fullmatch(name)
    ):
        raise ValueError(f"unsafe tarball basename {name!r}")


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def existing_entry(manifest: dict, package: str, version: str, arch: str) -> dict | None:
    """Return the merged release entry for (package, version, arch), if any."""
    if manifest.get("package") != package:
        return None
    releases = manifest.get("releases") or {}
    by_arch = releases.get(version) or {}
    return by_arch.get(arch)


def build_manifest(
    *,
    package: str,
    version: str,
    arch: str,
    filename: str,
    sha256: str,
    size_bytes: int,
    binaries: list[str],
    rocm_version: str | None,
    rpath_mode: str,
    merge_manifest: dict | None,
) -> dict:
    entry: dict = {
        "filename": filename,
        "sha256": sha256,
        "size_bytes": size_bytes,
    }
    if rocm_version is not None:
        entry["rocm_version"] = rocm_version
    entry["rpath_mode"] = rpath_mode
    entry["binaries"] = binaries

    if merge_manifest is not None and merge_manifest.get("package") == package:
        releases = dict(merge_manifest.get("releases") or {})
        by_version = dict(releases.get(version) or {})
        by_version[arch] = entry
        releases[version] = by_version
        return {
            "schema_version": 1,
            "package": package,
            "latest": version,
            "releases": releases,
        }
    if merge_manifest is not None:
        # A manifest for a different package was supplied; start fresh rather
        # than silently mixing packages in one contract document.
        print(
            "generate-manifest: warning: --merge-manifest is for package "
            f"{merge_manifest.get('package')!r}, not {package!r}; "
            "starting a fresh manifest",
            file=sys.stderr,
        )
    return {
        "schema_version": 1,
        "package": package,
        "latest": version,
        "releases": {version: {arch: entry}},
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--arch", required=True)
    parser.add_argument("--tarball", required=True)
    parser.add_argument("--binaries", default="", help="comma-separated tar-relative paths")
    parser.add_argument("--rocm-version", default=None)
    parser.add_argument("--rpath-mode", default="origin")
    parser.add_argument("--out-dir", default=".")
    parser.add_argument("--merge-manifest", default=None)
    args = parser.parse_args(argv)

    try:
        validate_package(args.package)
        validate_arch(args.arch)
        validate_version(args.version)
    except ValueError as exc:
        return die(str(exc))

    tarball = Path(args.tarball)
    if not tarball.is_file():
        return die(f"tarball not found: {tarball}")
    try:
        validate_safe_basename(tarball.name)
    except ValueError as exc:
        return die(str(exc))

    expected = f"{args.package}-{args.version}-{args.arch}.tar.zst"
    if tarball.name != expected:
        return die(
            f"tarball basename {tarball.name!r} does not match "
            f"expected {expected!r} for --package/--version/--arch"
        )

    binaries = [b.strip() for b in args.binaries.split(",") if b.strip()]
    for binary in binaries:
        if binary.startswith("/") or ".." in binary.split("/") or any(
            ch.isspace() for ch in binary
        ):
            return die(f"unsafe --binaries entry {binary!r}")

    merge_manifest: dict | None = None
    if args.merge_manifest:
        merge_path = Path(args.merge_manifest)
        if not merge_path.is_file():
            return die(f"--merge-manifest not found: {merge_path}")
        try:
            merge_manifest = json.loads(merge_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            return die(f"cannot read --merge-manifest {merge_path}: {exc}")
        if not isinstance(merge_manifest, dict) or merge_manifest.get("schema_version") != 1:
            return die("--merge-manifest is not a contract v1 manifest")

    digest = sha256_of(tarball)
    if not SHA256_RE.fullmatch(digest):  # pragma: no cover - hashlib guarantees this
        return die("internal error: computed non-canonical SHA256")

    manifest = build_manifest(
        package=args.package,
        version=args.version,
        arch=args.arch,
        filename=tarball.name,
        sha256=digest,
        size_bytes=tarball.stat().st_size,
        binaries=binaries,
        rocm_version=args.rocm_version,
        rpath_mode=args.rpath_mode,
        merge_manifest=merge_manifest,
    )

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    sums_path = out_dir / "SHA256SUMS"
    sums_path.write_text(f"{digest}  {tarball.name}\n", encoding="utf-8")
    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8"
    )
    print(f"wrote {manifest_path}")
    print(f"wrote {sums_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
