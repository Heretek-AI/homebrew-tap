#!/usr/bin/env python3
"""Plan the standalone package publish matrix for Heretek-AI/homebrew-tap.

Selects only packages that need a new standalone release:

* ``workflow_dispatch``: explicit comma-separated package list, or ``missing``
  for registered packages without a ``<pkg>-latest`` release.
* ``push`` to ``main``: packages whose ``Formula/<formula>.rb`` changed or whose
  existing ``pkg/packages.json`` entry changed. Pushes that change the build
  workflow, build action, or this planner also pick up missing/outdated
  packages (capped) so build fixes self-heal.
* ``schedule``: daily reconciliation of registered packages whose
  ``<pkg>-latest`` release is missing or whose current version has no
  ``<pkg>-<version>`` release yet (capped).

Writes ``matrix=<json>`` and ``has_packages=true|false`` to $GITHUB_OUTPUT.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

VERSION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
FORMULA_PATH_RE = re.compile(r"^Formula/(.+)\.rb$")
WORKFLOW_PATHS = (
    ".github/workflows/build-standalone.yml",
    "scripts/plan_standalone_builds.py",
)
ACTION_PREFIX = ".github/actions/standalone-publish-shape/"


def load_registry(path: str | Path = "pkg/packages.json") -> dict:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    packages = data.get("packages", {})
    if not isinstance(packages, dict):
        raise ValueError(f"{path} must contain a packages object")
    return packages


def resolve_version(
    pkg: str,
    registry: dict,
    formula_dir: str | Path = "Formula",
    override: str = "",
) -> str:
    """Resolve the version a standalone build should carry for *pkg*."""
    if override:
        return override
    entry = registry.get(pkg, {})
    formula_name = entry.get("formula") or pkg
    formula_path = Path(formula_dir) / f"{formula_name}.rb"
    if formula_path.is_file():
        text = formula_path.read_text(encoding="utf-8", errors="ignore")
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
    return str(entry.get("version") or "")


def fetch_release_tags(repository: str) -> set[str]:
    if not repository:
        raise ValueError("GITHUB_REPOSITORY is required to query releases")
    output = subprocess.check_output(
        [
            "gh",
            "api",
            "--paginate",
            f"repos/{repository}/releases",
            "--jq",
            ".[].tag_name",
        ],
        text=True,
    )
    return set(output.splitlines())


def missing_latest_packages(
    registry: dict, release_tags: set[str], *, max_packages: int = 0
) -> list[str]:
    selected = []
    for pkg in sorted(registry):
        if f"{pkg}-latest" not in release_tags:
            selected.append(pkg)
            if max_packages and len(selected) >= max_packages:
                break
    return selected


def missing_or_outdated_packages(
    registry: dict,
    release_tags: set[str],
    formula_dir: str | Path = "Formula",
    *,
    max_packages: int = 0,
) -> list[str]:
    selected = []
    for pkg in sorted(registry):
        version = resolve_version(pkg, registry, formula_dir)
        if (
            f"{pkg}-latest" not in release_tags
            or f"{pkg}-{version}" not in release_tags
        ):
            selected.append(pkg)
            if max_packages and len(selected) >= max_packages:
                break
    return selected


def packages_from_changed_paths(
    changed_paths: list[str],
    registry: dict,
    old_registry: dict,
    formula_dir: str | Path = "Formula",
) -> list[str]:
    formula_to_pkgs: dict[str, list[str]] = {}
    for pkg, meta in registry.items():
        formula_name = meta.get("formula") or pkg
        formula_to_pkgs.setdefault(formula_name, []).append(pkg)

    selected: set[str] = set()
    for path in changed_paths:
        match = FORMULA_PATH_RE.fullmatch(path)
        if match and (Path(formula_dir) / f"{match.group(1)}.rb").is_file():
            selected.update(formula_to_pkgs.get(match.group(1), []))

    if "pkg/packages.json" in changed_paths:
        for pkg, meta in registry.items():
            if old_registry.get(pkg) != meta:
                selected.add(pkg)
    return sorted(selected)


def build_trigger_changed(changed_paths: list[str]) -> bool:
    return any(
        path in WORKFLOW_PATHS or path.startswith(ACTION_PREFIX)
        for path in changed_paths
    )


def git_changed_paths(before_sha: str, head: str = "HEAD") -> list[str]:
    if not before_sha or re.fullmatch(r"0+", before_sha):
        return []
    output = subprocess.check_output(
        ["git", "diff", "--name-only", "--diff-filter=AM", f"{before_sha}..{head}"],
        text=True,
    )
    return output.splitlines()


def git_old_registry(
    before_sha: str, registry_path: str = "pkg/packages.json"
) -> dict:
    if not before_sha or re.fullmatch(r"0+", before_sha):
        return {}
    try:
        raw = subprocess.check_output(
            ["git", "show", f"{before_sha}:{registry_path}"],
            text=True,
        )
    except subprocess.CalledProcessError:
        return {}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    packages = data.get("packages", {})
    return packages if isinstance(packages, dict) else {}


def plan_event(
    event: str,
    registry: dict,
    *,
    formula_dir: str | Path = "Formula",
    before_sha: str = "",
    packages_input: str = "",
    version_input: str = "",
    max_packages: int = 10,
    repository: str = "",
    release_tags: set[str] | None = None,
    changed_paths: list[str] | None = None,
    old_registry: dict | None = None,
) -> list[dict]:
    selected: list[str] = []
    override_version = version_input.strip()
    cap = max(1, int(max_packages or 10))

    if event == "workflow_dispatch":
        raw = packages_input.strip()
        if raw == "missing":
            tags = (
                release_tags
                if release_tags is not None
                else fetch_release_tags(repository)
            )
            selected = missing_latest_packages(registry, tags, max_packages=cap)
        else:
            for item in [x.strip() for x in raw.split(",") if x.strip()]:
                if item not in registry:
                    raise ValueError(
                        f"Package '{item}' is not registered in pkg/packages.json"
                    )
                selected.append(item)
            if override_version and len(selected) > 1:
                raise ValueError(
                    "version override is only valid when dispatching a single package."
                )
    elif event == "schedule":
        tags = (
            release_tags
            if release_tags is not None
            else fetch_release_tags(repository)
        )
        selected = missing_or_outdated_packages(
            registry, tags, formula_dir, max_packages=cap
        )
    elif event == "push":
        changed = (
            changed_paths
            if changed_paths is not None
            else git_changed_paths(before_sha)
        )
        old_reg = (
            old_registry
            if old_registry is not None
            else git_old_registry(before_sha)
        )
        selected = packages_from_changed_paths(
            changed, registry, old_reg, formula_dir
        )
        if build_trigger_changed(changed):
            tags = (
                release_tags
                if release_tags is not None
                else fetch_release_tags(repository)
            )
            for pkg in missing_or_outdated_packages(
                registry, tags, formula_dir, max_packages=cap
            ):
                if pkg not in selected:
                    selected.append(pkg)
            selected = sorted(selected)
    else:
        raise ValueError(f"unsupported event: {event}")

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


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--event", default=os.environ.get("GITHUB_EVENT_NAME", "")
    )
    parser.add_argument(
        "--before-sha", default=os.environ.get("BEFORE_SHA", "")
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
        "--registry", default="pkg/packages.json"
    )
    parser.add_argument(
        "--formula-dir", default="Formula"
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="Print matrix without writing GITHUB_OUTPUT"
    )
    args = parser.parse_args(argv)

    try:
        registry = load_registry(args.registry)
        items = plan_event(
            args.event,
            registry,
            formula_dir=args.formula_dir,
            before_sha=args.before_sha,
            packages_input=args.packages,
            version_input=args.version,
            max_packages=args.max_packages,
            repository=args.repository,
        )
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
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
