#!/usr/bin/env python3
"""Plan the standalone package publish matrix for Heretek-AI/homebrew-tap.

Selects only packages that need a new standalone release:

* ``workflow_dispatch``: explicit comma-separated package list, or ``missing``
  for registered packages without a complete ``<pkg>-<version>`` release for
  the version currently pinned in the registry/formula.
* ``push`` to ``main``: packages whose ``Formula/<formula>.rb`` or
  ``pkg/packages.json`` entry changed AND whose current versioned release is
  missing or incomplete (complete immutable releases cannot be republished).
  Pushes that change the build workflow, build action, or this planner also
  pick up missing/incomplete packages (capped and rotated) so build fixes
  self-heal.
* ``schedule``: daily reconciliation of registered packages whose
  ``<pkg>-<version>`` release is missing or incomplete (any of the tarball,
  ``manifest.json`` or ``SHA256SUMS`` assets absent), capped and rotated so a
  failing package cannot starve the rest.

Writes ``matrix=<json>`` and ``has_packages=true|false`` to $GITHUB_OUTPUT.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path, PurePosixPath

VERSION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
FORMULA_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
FORMULA_PATH_RE = re.compile(r"^Formula/(.+)\.rb$")
OWNER_REPO_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9][A-Za-z0-9._-]*$")
SHA_RE = re.compile(r"^[0-9a-fA-F]{7,40}$")
ZERO_SHA_RE = re.compile(r"^0+$")
DEFAULT_REGISTRY_PATH = "pkg/packages.json"
DEFAULT_FORMULA_DIR = "Formula"
ACTION_PREFIX = ".github/actions/standalone-publish-shape/"
WORKFLOW_PATHS = (
    ".github/workflows/build-standalone.yml",
    "scripts/plan_standalone_builds.py",
)
MAX_RELEASE_PAGES = 1000


class ReleaseIndex(dict[str, frozenset[str]]):
    """Release tag -> asset-name set, with immutable tag metadata."""

    immutable_tags: frozenset[str]

    def __init__(
        self,
        *args: object,
        immutable_tags: frozenset[str] | set[str] = frozenset(),
        **kwargs: object,
    ) -> None:
        super().__init__(*args, **kwargs)
        self.immutable_tags = frozenset(
            tag for tag in immutable_tags if isinstance(tag, str)
        )


def resolve_under(base: Path, rel: str) -> Path | None:
    """Resolve tar/relative style *rel* under *base*; None if it escapes."""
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


def load_registry() -> dict:
    """Load pkg/packages.json from the repository root."""
    path = resolve_under(Path.cwd(), DEFAULT_REGISTRY_PATH)
    if path is None or not path.is_file():
        raise ValueError(f"registry not found inside repository: {DEFAULT_REGISTRY_PATH}")
    data = json.loads(path.read_text(encoding="utf-8"))
    packages = data.get("packages")
    if not isinstance(packages, dict):
        raise ValueError(f"{DEFAULT_REGISTRY_PATH} must contain a packages object")
    return packages


def _formula_file(formula_name: object, formula_dir: str | Path) -> Path | None:
    if (
        not isinstance(formula_name, str)
        or not FORMULA_NAME_RE.fullmatch(formula_name)
        or ".." in formula_name
    ):
        return None
    return resolve_under(Path(formula_dir), f"{formula_name}.rb")


def _formula_base_version(text: str) -> str:
    match = re.search(r'^\s*version\s+"([^"]+)"', text, re.M)
    if match:
        return match.group(1)
    match = re.search(
        r'^\s*url\s+"https://github\.com/[^/"]+/[^/"]+/'
        r'(?:archive/refs/tags|releases/download)/([^"/]+)',
        text,
        re.M,
    )
    if match:
        tag = re.sub(r"\.(?:tar\.gz|tgz|zip)$", "", match.group(1))
        if re.match(r"^v\d", tag):
            tag = tag[1:]
        if re.match(r"^\d", tag):
            return tag
    return ""


def resolve_version(
    pkg: str,
    registry: dict,
    formula_dir: str | Path = DEFAULT_FORMULA_DIR,
    override: str = "",
) -> str:
    """Resolve the version a standalone build should carry for *pkg*."""
    if override:
        return override
    entry = registry.get(pkg, {})
    registry_version = str(entry.get("version") or "")
    formula_name = entry.get("formula") or pkg
    formula_path = _formula_file(formula_name, formula_dir)
    if formula_path is not None and formula_path.is_file():
        text = formula_path.read_text(encoding="utf-8", errors="ignore")
        base_version = _formula_base_version(text)
        if base_version:
            rev_match = re.search(r"^\s*revision\s+(\d+)\b", text, re.M)
            if rev_match:
                revisioned = f"{base_version}_{rev_match.group(1)}"
                if registry_version == revisioned:
                    return revisioned
            return base_version
    return registry_version


def _github_headers() -> dict[str, str]:
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
    headers = {
        "User-Agent": "Heretek-Tap-Standalone-Planner",
        "Accept": "application/vnd.github+json",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def _github_get_json(url: str) -> object:
    request = urllib.request.Request(url, headers=_github_headers())
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


TRANSIENT_HTTP_CODES = frozenset({429, 500, 502, 503, 504})


def _github_get_json_retry(url: str, attempts: int = 3) -> object:
    """Fetch JSON with bounded retries for transient network/HTTP failures."""
    for attempt in range(attempts):
        try:
            return _github_get_json(url)
        except urllib.error.HTTPError as exc:
            if attempt + 1 >= attempts or exc.code not in TRANSIENT_HTTP_CODES:
                raise
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt + 1 >= attempts:
                raise
        time.sleep(min(2**attempt, 4))
    raise AssertionError("retry loop did not return or raise")


def _validated_repository(repository: str) -> str:
    if not OWNER_REPO_RE.fullmatch(repository):
        raise ValueError(f"invalid repository slug: {repository!r}")
    return repository


def _release_assets(item: object) -> tuple[str, frozenset[str], bool] | None:
    if not isinstance(item, dict):
        return None
    tag = item.get("tag_name")
    if not isinstance(tag, str) or not tag:
        return None
    assets = item.get("assets") or []
    names = frozenset(
        asset.get("name")
        for asset in assets
        if isinstance(asset, dict) and isinstance(asset.get("name"), str)
    )
    return tag, names, item.get("immutable") is True


def fetch_release_index(repository: str) -> ReleaseIndex:
    """Return release tag -> asset-name set from the GitHub Releases API."""
    repo = _validated_repository(repository)
    release_index: dict[str, frozenset[str]] = {}
    immutable_tags: set[str] = set()
    page = 1
    while True:
        data = _github_get_json_retry(
            f"https://api.github.com/repos/{repo}/releases"
            f"?per_page=100&page={page}"
        )
        if not isinstance(data, list):
            raise ValueError("unexpected releases response from GitHub API")
        if not data:
            return ReleaseIndex(release_index, immutable_tags=immutable_tags)
        for item in data:
            entry = _release_assets(item)
            if entry is not None:
                tag, names, immutable = entry
                release_index[tag] = names
                if immutable:
                    immutable_tags.add(tag)
        page += 1
        if page > MAX_RELEASE_PAGES:
            raise ValueError("release pagination exceeded safety limit")


def _cap_rotated(
    candidates: list[str], max_packages: int, rotation: int
) -> list[str]:
    if not candidates or not max_packages or len(candidates) <= max_packages:
        return list(candidates)
    start = rotation % len(candidates)
    rotated = candidates[start:] + candidates[:start]
    return rotated[:max_packages]


def _expected_arch(registry: dict, pkg: str) -> str:
    entry = registry.get(pkg)
    arch = entry.get("arch") if isinstance(entry, dict) else None
    return arch if isinstance(arch, str) and arch else "linux-x86_64"


def missing_or_outdated_packages(
    registry: dict,
    releases: ReleaseIndex,
    formula_dir: str | Path = DEFAULT_FORMULA_DIR,
    *,
    max_packages: int = 0,
    rotation: int = 0,
) -> list[str]:
    candidates = []
    immutable_tags = getattr(releases, "immutable_tags", frozenset())
    for pkg in sorted(registry):
        version = resolve_version(pkg, registry, formula_dir)
        tag = f"{pkg}-{version}"
        release_assets = releases.get(tag)
        if release_assets is not None:
            expected_asset = (
                f"{pkg}-{version}-{_expected_arch(registry, pkg)}.tar.zst"
            )
            if {"manifest.json", "SHA256SUMS", expected_asset} <= release_assets:
                continue
            if tag in immutable_tags:
                # Immutable releases cannot gain missing assets; retrying the
                # same tag only burns a capped reconciliation slot. Surface it
                # so operators bump the package version to rebuild.
                print(
                    f"::warning::{pkg} {version}: release {tag} is immutable "
                    "but incomplete; bump the version to rebuild.",
                    file=sys.stderr,
                )
                continue
        candidates.append(pkg)
    return _cap_rotated(candidates, max_packages, rotation)


def packages_from_changed_paths(
    changed_paths: list[str],
    registry: dict,
    old_registry: dict,
    formula_dir: str | Path = DEFAULT_FORMULA_DIR,
) -> list[str]:
    formula_to_pkgs: dict[str, list[str]] = {}
    for pkg, meta in registry.items():
        formula_name = meta.get("formula") or pkg
        formula_to_pkgs.setdefault(formula_name, []).append(pkg)

    selected: set[str] = set()
    for path in changed_paths:
        match = FORMULA_PATH_RE.fullmatch(path)
        if match and _formula_file(match.group(1), formula_dir) is not None:
            selected.update(formula_to_pkgs.get(match.group(1), []))

    if DEFAULT_REGISTRY_PATH in changed_paths:
        for pkg, meta in registry.items():
            if old_registry.get(pkg) != meta:
                selected.add(pkg)
    return sorted(selected)


def build_trigger_changed(changed_paths: list[str]) -> bool:
    return any(
        path in WORKFLOW_PATHS or path.startswith(ACTION_PREFIX)
        for path in changed_paths
    )


def _valid_sha(sha: str) -> bool:
    return bool(sha and SHA_RE.fullmatch(sha) and not ZERO_SHA_RE.fullmatch(sha))


def _tree_entries(repo: str, sha: str) -> dict[str, str]:
    data = _github_get_json(
        f"https://api.github.com/repos/{repo}/git/trees/{sha}?recursive=1"
    )
    if not isinstance(data, dict):
        raise ValueError("unexpected tree response from GitHub API")
    if data.get("truncated"):
        raise ValueError(f"repository tree at {sha} is truncated")
    tree = data.get("tree")
    if not isinstance(tree, list):
        raise ValueError("unexpected tree entries from GitHub API")
    entries: dict[str, str] = {}
    for item in tree:
        if (
            isinstance(item, dict)
            and item.get("type") != "tree"
            and isinstance(item.get("path"), str)
            and isinstance(item.get("sha"), str)
        ):
            entries[item["path"]] = item["sha"]
    return entries


def github_changed_paths(
    repository: str, before_sha: str, head_sha: str
) -> list[str]:
    """Return added/modified paths between two commits from their git trees."""
    if not _valid_sha(before_sha) or not _valid_sha(head_sha):
        raise ValueError("push diff requires non-zero 7-40 character hex SHAs")
    repo = _validated_repository(repository)
    base_tree = _tree_entries(repo, before_sha)
    head_tree = _tree_entries(repo, head_sha)
    return sorted(
        path
        for path, sha in head_tree.items()
        if base_tree.get(path) != sha
    )


def github_old_registry(repository: str, before_sha: str) -> dict | None:
    """Load pkg/packages.json at *before_sha*; None when absent."""
    if not _valid_sha(before_sha):
        raise ValueError("registry lookup requires a non-zero 7-40 character hex SHA")
    repo = _validated_repository(repository)
    try:
        data = _github_get_json(
            f"https://api.github.com/repos/{repo}/contents/"
            f"{DEFAULT_REGISTRY_PATH}?ref={before_sha}"
        )
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise
    if not isinstance(data, dict):
        raise ValueError("unexpected registry response from GitHub API")
    content = data.get("content")
    if not isinstance(content, str) or data.get("encoding") != "base64":
        raise ValueError("unsupported registry encoding from GitHub API")
    try:
        raw = base64.b64decode(content).decode("utf-8")
        parsed = json.loads(raw)
    except ValueError as exc:
        raise ValueError(
            f"invalid {DEFAULT_REGISTRY_PATH} response from GitHub API"
        ) from exc
    if not isinstance(parsed, dict):
        return {}
    packages = parsed.get("packages", {})
    return packages if isinstance(packages, dict) else {}


def _release_index(
    release_index: ReleaseIndex | None, repository: str
) -> ReleaseIndex:
    return (
        release_index
        if release_index is not None
        else fetch_release_index(repository)
    )


def _dispatch_selection(
    registry: dict,
    releases: ReleaseIndex | None,
    repository: str,
    packages_input: str,
    version_input: str,
    max_packages: int,
    formula_dir: str | Path,
) -> tuple[list[str], str]:
    raw = packages_input.strip()
    override_version = version_input.strip()
    if raw == "missing":
        index = _release_index(releases, repository)
        return missing_or_outdated_packages(
            registry,
            index,
            formula_dir,
            max_packages=max_packages,
        ), ""
    selected = []
    for item in [x.strip() for x in raw.split(",") if x.strip()]:
        if item not in registry:
            raise ValueError(
                f"Package '{item}' is not registered in {DEFAULT_REGISTRY_PATH}"
            )
        selected.append(item)
    if override_version and len(selected) > 1:
        raise ValueError(
            "version override is only valid when dispatching a single package."
        )
    return selected, override_version


def _push_selection(
    registry: dict,
    *,
    formula_dir: str | Path,
    before_sha: str,
    head_sha: str,
    changed_paths: list[str] | None,
    old_registry: dict | None,
    releases: ReleaseIndex | None,
    repository: str,
    max_packages: int,
    rotation: int,
) -> list[str]:
    changed = (
        changed_paths
        if changed_paths is not None
        else github_changed_paths(repository, before_sha, head_sha)
    )
    if old_registry is not None:
        old_reg = old_registry
    elif DEFAULT_REGISTRY_PATH in changed:
        old_reg = github_old_registry(repository, before_sha)
        if old_reg is None:
            print(
                "::warning::pkg/packages.json absent at base commit; "
                "skipping registry diff",
                file=sys.stderr,
            )
            old_reg = registry
    else:
        old_reg = {}
    selected = packages_from_changed_paths(
        changed, registry, old_reg, formula_dir
    )
    trigger = build_trigger_changed(changed)
    if not selected and not trigger:
        return []
    index = _release_index(releases, repository)
    missing = missing_or_outdated_packages(
        registry,
        index,
        formula_dir,
        max_packages=0,
    )
    missing_set = set(missing)
    # A changed formula/registry line whose versioned release is already
    # complete cannot be republished under immutable releases; skip it.
    selected = [pkg for pkg in selected if pkg in missing_set]
    if not trigger:
        return sorted(selected)
    for pkg in _cap_rotated(missing, max_packages, rotation):
        if pkg not in selected:
            selected.append(pkg)
    return sorted(selected)


def _matrix_items(
    selected: list[str],
    registry: dict,
    formula_dir: str | Path,
    override_version: str = "",
) -> list[dict]:
    items = []
    for pkg in selected:
        version = resolve_version(
            pkg,
            registry,
            formula_dir,
            override_version if len(selected) == 1 else "",
        )
        if not VERSION_RE.fullmatch(version):
            raise ValueError(
                f"Invalid resolved version '{version}' for package '{pkg}'"
            )
        items.append(
            {"package": pkg, "version": version, "tag": f"{pkg}-{version}"}
        )
    return items


def plan_event(
    event: str,
    registry: dict,
    *,
    formula_dir: str | Path = DEFAULT_FORMULA_DIR,
    before_sha: str = "",
    head_sha: str = "",
    packages_input: str = "",
    version_input: str = "",
    max_packages: int = 10,
    repository: str = "",
    release_index: ReleaseIndex | None = None,
    changed_paths: list[str] | None = None,
    old_registry: dict | None = None,
    rotation_seed: int = 0,
) -> list[dict]:
    cap = max(1, int(max_packages or 10))

    if event == "workflow_dispatch":
        selected, override_version = _dispatch_selection(
            registry,
            release_index,
            repository,
            packages_input,
            version_input,
            cap,
            formula_dir,
        )
    elif event == "schedule":
        index = _release_index(release_index, repository)
        selected = missing_or_outdated_packages(
            registry,
            index,
            formula_dir,
            max_packages=cap,
            rotation=rotation_seed,
        )
        override_version = ""
    elif event == "push":
        selected = _push_selection(
            registry,
            formula_dir=formula_dir,
            before_sha=before_sha,
            head_sha=head_sha,
            changed_paths=changed_paths,
            old_registry=old_registry,
            releases=release_index,
            repository=repository,
            max_packages=cap,
            rotation=rotation_seed,
        )
        override_version = ""
    else:
        raise ValueError(f"unsupported event: {event}")

    return _matrix_items(selected, registry, formula_dir, override_version)


def _default_rotation_seed() -> int:
    raw = os.environ.get("ROTATION_SEED", "").strip()
    if raw:
        return int(raw)
    return int(time.time() // 86400)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--event", default=os.environ.get("GITHUB_EVENT_NAME", "")
    )
    parser.add_argument(
        "--before-sha", default=os.environ.get("BEFORE_SHA", "")
    )
    parser.add_argument(
        "--head-sha",
        default=os.environ.get("HEAD_SHA", "") or os.environ.get("GITHUB_SHA", ""),
    )
    parser.add_argument(
        "--packages", default=os.environ.get("INPUT_PACKAGES", "")
    )
    parser.add_argument(
        "--version", default=os.environ.get("INPUT_VERSION", "")
    )
    parser.add_argument(
        "--max-packages",
        type=int,
        default=int(os.environ.get("MAX_PACKAGES", "10") or "10"),
    )
    parser.add_argument(
        "--repository", default=os.environ.get("GITHUB_REPOSITORY", "")
    )
    parser.add_argument(
        "--rotation-seed",
        type=int,
        default=_default_rotation_seed(),
    )
    parser.add_argument(
        "--resolve-version",
        default="",
        help="Resolve and print the standalone release version for one registered package",
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="Print matrix without writing GITHUB_OUTPUT"
    )
    args = parser.parse_args(argv)

    try:
        formula_dir = resolve_under(Path.cwd(), DEFAULT_FORMULA_DIR)
        if formula_dir is None or not formula_dir.is_dir():
            raise ValueError("Formula directory not found inside repository")
        registry = load_registry()
        if args.resolve_version:
            pkg = args.resolve_version.strip()
            if pkg not in registry:
                raise ValueError(
                    f"Package '{pkg}' is not registered in {DEFAULT_REGISTRY_PATH}"
                )
            version = resolve_version(pkg, registry, formula_dir=formula_dir)
            if not VERSION_RE.fullmatch(version):
                raise ValueError(
                    f"Invalid resolved version '{version}' for package '{pkg}'"
                )
            print(version)
            return 0
        items = plan_event(
            args.event,
            registry,
            formula_dir=formula_dir,
            before_sha=args.before_sha,
            head_sha=args.head_sha,
            packages_input=args.packages,
            version_input=args.version,
            max_packages=args.max_packages,
            repository=args.repository,
            rotation_seed=args.rotation_seed,
        )
    except (ValueError, OSError) as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1

    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path and not args.dry_run:
        with open(output_path, "a", encoding="utf-8") as handle:
            handle.write(f"matrix={json.dumps(items)}\n")
            handle.write(f"has_packages={'true' if items else 'false'}\n")
    print(
        f"Planned {len(items)} standalone package(s): "
        f"{[item['package'] for item in items]}"
    )
    if args.dry_run:
        print(json.dumps({"include": items}, indent=2))
        print(
            f"has_packages={'true' if items else 'false'} "
            f"matrix={json.dumps(items)}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
