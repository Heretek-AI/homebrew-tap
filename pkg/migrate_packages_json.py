#!/usr/bin/env python3
"""Migrate pkg/packages.json to the declarative standalone schema and audit pkg/.

Stdlib-only, idempotent. Populates the declarative fields consumed by the
rewritten build-standalone.yml and standalone-publish-shape/action.yml:
  - script_only (bool)
  - rocm_coinstall (bool)
  - stage_brew_libs (list[str])
  - validator_brew_deps (list[str])
  - skip_shadow_reason (str)
  - boot_probe (dict)

Also checks pkg/build-standalone.sh for duplicate shell function definitions.

Usage:
    python3 pkg/migrate_packages_json.py --check
    python3 pkg/migrate_packages_json.py --write
"""

from __future__ import annotations

import argparse
import json
import re
from collections import Counter
from pathlib import Path, PurePosixPath

SCRIPT_ONLY_PACKAGES = {
    "adsb-feeder-image", "alexandrie", "apache-superset", "artlite",
    "artwork-uploader-for-plex", "bigbluebutton", "bluesky-pds", "cal-com",
    "claper", "cloudflare-mesh", "dasharr", "deepdetect", "diskover-ce",
    "ente-io", "farmos", "gamevault", "get-iplayer", "glass-keep", "grimmory",
    "huly", "hypermind", "inbox-zero", "invokeai", "janitorr", "jellyfin-vue",
    "jellyplex-watched", "keila", "koha", "koito", "kyojin", "lampa",
    "librebooking", "linuxgsm", "m3u-editor", "mantisbt", "mermaid-live-editor",
    "minecraft-server", "misp", "moodle", "musicbrainz-server", "nutify",
    "ocs-inventory-ng", "opencti", "openhands", "openregex", "ory-dockertest",
    "peergos", "phanpy", "pipped", "plausible", "proxmenux", "psono",
    "sillytavern", "surfsense", "thirteen-footladder", "tldraw", "vert",
    "web-opendronemap", "whishper", "whisper-asr-webservice", "wygiwyh",
    "xwiki",
}

ROCM_COINSTALL_PACKAGES = {"libosmos", "gufo", "crucible"}

OPENSSL4 = "openssl@4"

STAGE_BREW_LIBS = {
    "keila": [OPENSSL4, "ncurses", "zlib-ng-compat"],
}

VALIDATOR_BREW_DEPS = {
    "claper": [OPENSSL4, "ncurses", "zlib-ng-compat"],
    "koito": ["vips", "glib"],
    "mythtv": [
        "qtbase", "qt-mariadb", "mariadb-connector-c", "exiv2", "fontconfig",
        "freetype", "gnutls", "lame", "libass", "libbluray", "libsamplerate",
        "libxml2", "libudfread", "libzip", "mesa", OPENSSL4, "sound-touch",
        "taglib", "vulkan-loader", "xz", "zlib-ng-compat", "aom", "bzip2",
        "dav1d", "x264", "x265",
    ],
    "ocs-inventory-ng": ["openldap", "cyrus-sasl"],
    "opencti": ["python@3.13"],
    "owntone": [
        "avahi", "confuse", "curl", "ffmpeg@7", "json-c", "libevent",
        "libgcrypt", "libgpg-error", "libplist", "libsodium", "libunistring",
        "libwebsockets", "libxml2", "protobuf-c", "sqlite", "zlib",
    ],
    "plausible": [OPENSSL4, "ncurses", "zlib-ng-compat"],
    "readur": ["openssl@3", "tesseract", "leptonica"],
    "surfsense": ["openssl@3", "vulkan-loader"],
    "yac-reader-library": ["qtbase", "qt5compat", "poppler-qt6", "mesa", "libarchive"],
}

SKIP_SHADOW_REASON = {
    "crucible": "Requires host ROCm 10.2+ SDK (hipcc/hip_runtime.h), unavailable on ubuntu-latest",
}

BOOT_PROBES = {
    "stump": {"bin": "bin/stump_server", "args": ["--version"], "expect_version": True},
    "deepdetect": {
        "bin": "bin/deepdetect",
        "args": ["--version"],
        "env": {"DEEPDETECT_NO_BOOTSTRAP": "1"},
        "expect_version": True,
    },
}


def resolve_under(base: Path, rel: str) -> Path:
    """Resolve a repo-relative CLI path under ``base`` (S8707)."""
    if not rel or "\x00" in rel or "\\" in rel:
        raise ValueError(f"unsafe path: {rel!r}")
    pure = PurePosixPath(rel)
    if pure.is_absolute() or ".." in pure.parts or "." in pure.parts:
        raise ValueError(f"unsafe path: {rel!r}")
    base_resolved = base.resolve()
    target = (base_resolved / Path(*pure.parts)).resolve()
    if target == base_resolved or base_resolved not in target.parents:
        raise ValueError(f"path escapes repository: {rel!r}")
    return target


def with_defaults(name: str, meta: dict) -> dict:
    updated = dict(meta)
    if name in SCRIPT_ONLY_PACKAGES:
        updated["script_only"] = True
    if name in ROCM_COINSTALL_PACKAGES:
        updated["rocm_coinstall"] = True
    for field, mapping in (
        ("stage_brew_libs", STAGE_BREW_LIBS),
        ("validator_brew_deps", VALIDATOR_BREW_DEPS),
        ("skip_shadow_reason", SKIP_SHADOW_REASON),
        ("boot_probe", BOOT_PROBES),
    ):
        if name in mapping:
            updated[field] = mapping[name]
    return updated


def migrate(base: Path, rel: str, write: bool) -> int:
    packages_path = resolve_under(base, rel)
    data = json.loads(packages_path.read_text(encoding="utf-8"))
    packages = data.get("packages", {})
    changed = 0
    for name, meta in packages.items():
        updated = with_defaults(name, meta)
        if updated != meta:
            packages[name] = updated
            changed += 1

    if write and changed:
        packages_path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        print(f"Updated {changed} package entries in {packages_path}.")
    else:
        print(f"{changed} package entries would be updated in {packages_path}.")
    return changed


def check_duplicate_relocators(base: Path, rel: str) -> list[str]:
    builder_path = resolve_under(base, rel)
    if not builder_path.is_file():
        return []
    funcs = re.findall(r"^([a-z_][a-z0-9_]*)\(\)\s*\{", builder_path.read_text(encoding="utf-8"), re.M)
    dups = sorted(fn for fn, count in Counter(funcs).items() if count > 1)
    if dups:
        print(f"WARNING: Duplicate function(s) in {builder_path}: {', '.join(dups)}")
    return dups


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--packages", default="pkg/packages.json")
    parser.add_argument("--builder", default="pkg/build-standalone.sh")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--write", action="store_true")
    args = parser.parse_args()
    base = Path.cwd()
    try:
        changed = migrate(base, args.packages, write=args.write)
        dups = check_duplicate_relocators(base, args.builder)
    except ValueError as exc:
        parser.error(str(exc))
    if args.check and (changed > 0 or dups):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
