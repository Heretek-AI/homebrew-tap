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
from pathlib import Path, PurePosixPath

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


def resolve_under(base: Path, rel: str) -> Path | None:
    """Resolve tar-relative ``rel`` under ``base``; None if it escapes."""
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


def validate_binary_rel(binary: str) -> None:
    pure = PurePosixPath(binary)
    if (
        not binary
        or "\\" in binary
        or "\x00" in binary
        or pure.is_absolute()
        or ".." in pure.parts
        or "." in pure.parts
        or any(ch.isspace() for ch in binary)
    ):
        raise ValueError(f"unsafe --binaries entry {binary!r}")


def sha256_of(path: Path) -> str:
    resolved = resolve_under(path.parent.resolve(), path.name)
    if resolved is None:
        raise ValueError(f"tarball escapes its directory: {path}")
    digest = hashlib.sha256()
    with resolved.open("rb") as handle:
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


def make_entry(
    *,
    filename: str,
    sha256: str,
    size_bytes: int,
    binaries: list[str],
    rocm_version: str | None,
    rpath_mode: str,
) -> dict:
    entry: dict = {"filename": filename, "sha256": sha256, "size_bytes": size_bytes}
    if rocm_version is not None:
        entry["rocm_version"] = rocm_version
    entry["rpath_mode"] = rpath_mode
    entry["binaries"] = binaries
    return entry


def merged_manifest(
    *, package: str, version: str, arch: str, entry: dict, merge_manifest: dict
) -> dict:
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
    entry = make_entry(
        filename=filename,
        sha256=sha256,
        size_bytes=size_bytes,
        binaries=binaries,
        rocm_version=rocm_version,
        rpath_mode=rpath_mode,
    )
    if merge_manifest is not None and merge_manifest.get("package") == package:
        return merged_manifest(
            package=package, version=version, arch=arch, entry=entry, merge_manifest=merge_manifest
        )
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


def build_parser() -> argparse.ArgumentParser:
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
    return parser


def load_merge_manifest(path_text: str) -> dict | None:
    """Load and validate a --merge-manifest file; None on any error."""
    try:
        resolved = Path(path_text).resolve(strict=True)
    except OSError:
        return None
    if not resolved.is_file():
        return None
    try:
        data = json.loads(resolved.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict) or data.get("schema_version") != 1:
        return None
    return data


def resolve_tarball(batch: dict) -> Path | None:
    tarball = Path(batch["tarball"])
    if not tarball.is_file():
        return None
    return tarball


def check_tarball_name(tarball: Path, batch: dict) -> str | None:
    """Return an error message when the tarball basename is unsafe/wrong."""
    try:
        validate_safe_basename(tarball.name)
    except ValueError as exc:
        return str(exc)
    expected = f"{batch['package']}-{batch['version']}-{batch['arch']}.tar.zst"
    if tarball.name != expected:
        return (
            f"tarball basename {tarball.name!r} does not match "
            f"expected {expected!r} for --package/--version/--arch"
        )
    return None


def parse_binaries(text: str) -> list[str]:
    binaries = [b.strip() for b in text.split(",") if b.strip()]
    for binary in binaries:
        validate_binary_rel(binary)
    return binaries


def read_existing_sums(sums_path: Path) -> dict[str, str]:
    entries: dict[str, str] = {}
    if not sums_path.is_file():
        return entries
    for raw in sums_path.read_text(encoding="utf-8").splitlines():
        parts = raw.strip().split(None, 1)
        if len(parts) == 2 and SHA256_RE.fullmatch(parts[0]):
            entries[parts[1].lstrip("*")] = parts[0]
    return entries


def collect_sums_entries(manifest: dict, existing: dict[str, str]) -> dict[str, str]:
    entries = dict(existing)
    for release in (manifest.get("releases") or {}).values():
        if not isinstance(release, dict):
            continue
        for entry in release.values():
            if isinstance(entry, dict) and isinstance(entry.get("filename"), str) and isinstance(entry.get("sha256"), str):
                entries[entry["filename"]] = entry["sha256"]
    return entries


def render_sums(entries: dict[str, str]) -> str:
    return "".join(f"{entries[name]}  {name}\n" for name in sorted(entries))


def write_outputs(out_dir: Path, digest: str, tarball_name: str, manifest: dict) -> int:
    resolved_dir = resolve_under(Path(".").resolve(), out_dir.as_posix()) or out_dir.resolve()
    resolved_dir.mkdir(parents=True, exist_ok=True)
    sums_path = resolved_dir / "SHA256SUMS"
    # Accumulate every merged release's entry so validating any selected
    # version (--version) finds its SHA256SUMS line (Thread 14).
    entries = collect_sums_entries(manifest, read_existing_sums(sums_path))
    entries[tarball_name] = digest
    sums_path.write_text(render_sums(entries), encoding="utf-8")
    manifest_path = resolved_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8"
    )
    print(f"wrote {manifest_path}")
    print(f"wrote {sums_path}")
    return 0


def run(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        validate_package(args.package)
        validate_arch(args.arch)
        validate_version(args.version)
    except ValueError as exc:
        return die(str(exc))
    tarball = resolve_tarball({"tarball": args.tarball})
    if tarball is None:
        return die(f"tarball not found: {args.tarball}")
    batch = {"package": args.package, "version": args.version, "arch": args.arch}
    name_error = check_tarball_name(tarball, batch)
    if name_error is not None:
        return die(name_error)
    try:
        binaries = parse_binaries(args.binaries)
    except ValueError as exc:
        return die(str(exc))
    merge_manifest: dict | None = None
    if args.merge_manifest:
        merge_manifest = load_merge_manifest(args.merge_manifest)
        if merge_manifest is None:
            return die(f"cannot read --merge-manifest {args.merge_manifest}")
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
    return write_outputs(Path(args.out_dir), digest, tarball.name, manifest)


def main(argv: list[str] | None = None) -> int:
    return run(argv)


if __name__ == "__main__":
    raise SystemExit(main())
