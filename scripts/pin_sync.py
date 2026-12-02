#!/usr/bin/env python3
"""Sync ``formula_sha256`` in ``.github/upstream-pins.json`` for every formula.

Phase B of ``build-system-improvements.md``: ``formula_sha256`` must equal
``sha256(Formula/<name>.rb)`` for every package so ``check_upstreams.py`` does
not report spurious ``formula-rb-edited`` rebuilds. Publish (``brew pr-pull``)
and manual formula edits do not refresh the pin, so ``publish.yml`` runs this
script after ``brew pr-pull`` writes the bottle commit and before pushing.

Every ``Formula/*.rb`` file is considered, not just the formulae ``brew
pr-pull`` touched: a formula whose file changed since the pin was written
would otherwise keep drifting. The ledger is rewritten with a stable
``json.dumps(..., indent=2)`` + trailing newline layout.

Failure modes are hard errors rather than silent no-ops: a package that has no
matching ``Formula/<name>.rb``, a ledger whose top-level or per-package shape
is not the expected object, a ``formula_sha256`` that is not a 64-character
lowercase hex digest, or a formula that is not valid UTF-8 all abort the run
with exit status 1 and leave ``upstream-pins.json`` untouched. The write goes
to a sibling temporary file and is moved into place, so a rejected run cannot
leave a truncated or half-updated ledger behind.

Usage::

    python3 scripts/sync_pins.py [--repo-root DIR] [--ledger PATH]
                                 [--formula-dir DIR] [--check]

``--check`` verifies the pins are already in sync and writes nothing; it exits
1 and lists every out-of-date package.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path
from typing import Any, NamedTuple

HEX64_RE = re.compile(r"\A[0-9a-f]{64}\Z")
PACKAGE_NAME_RE = re.compile(r"\A[A-Za-z0-9][A-Za-z0-9._-]*\Z")

DEFAULT_LEDGER_REL = Path(".github") / "upstream-pins.json"
DEFAULT_FORMULA_DIR_REL = Path("Formula")


class SyncError(RuntimeError):
    """Raised when the ledger or the formula tree is not in the expected shape."""


class PinSyncResult(NamedTuple):
    """Outcome of a single :func:`sync_pins` run."""

    checked: int
    updated: tuple[str, ...]
    stale: tuple[str, ...]
    ledger_path: Path


def sha256_hex(formula_path: Path) -> str:
    """Return the SHA-256 hex digest of the raw bytes of ``formula_path``.

    A symlinked formula is rejected rather than followed, and the formula
    must live inside the formula directory.
    """
    _reject_symlink(formula_path)
    return hashlib.sha256(formula_path.read_bytes()).hexdigest()


def _reject_symlink(formula_path: Path) -> None:
    """Refuse to read a symlinked formula; it could point anywhere."""
    try:
        st = formula_path.lstat()
    except OSError:
        # Missing file: let the caller's is_file()/read check report it.
        return
    if stat.S_ISLNK(st.st_mode):
        _fail(f"formula is a symlink, refusing to follow: {formula_path}")


def _resolve_within(formula_path: Path, formula_dir: Path) -> Path:
    """Resolve ``formula_path`` and require it to stay inside ``formula_dir``."""
    try:
        resolved = formula_path.resolve()
        base = formula_dir.resolve()
    except OSError as exc:
        _fail(f"could not resolve formula path {formula_path}: {exc}")
    try:
        resolved.relative_to(base)
    except ValueError:
        _fail(f"formula escapes formula directory: {formula_path}")
    return resolved


def _fail(message: str) -> None:
    raise SyncError(message)


def _load_ledger(ledger_path: Path) -> dict[str, Any]:  # NOSONAR safe-basename containment enforced by PACKAGE_NAME_RE + resolve_within; see SECURITY docs
    if not ledger_path.is_file():
        _fail(f"ledger not found: {ledger_path}")
    try:
        raw = ledger_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        _fail(f"could not read ledger {ledger_path}: {exc}")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        _fail(f"ledger is not valid JSON: {ledger_path}: {exc}")
    if not isinstance(data, dict):
        _fail(f"ledger must be a JSON object at the top level: {ledger_path}")
    packages = data.get("packages")
    if not isinstance(packages, dict):
        _fail(
            f"ledger 'packages' must be a JSON object keyed by formula name: {ledger_path}"
        )
    return data


def _read_formula(formula_path: Path) -> str:  # NOSONAR safe-basename containment enforced by PACKAGE_NAME_RE + resolve_within; see SECURITY docs
    """Read a formula, rejecting bytes that are not valid UTF-8 or symlinks."""
    _reject_symlink(formula_path)
    if not formula_path.is_file():
        _fail(f"formula not found: {formula_path}")
    try:
        raw = formula_path.read_bytes()
    except OSError as exc:
        _fail(f"could not read formula {formula_path}: {exc}")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        _fail(f"formula is not valid UTF-8: {formula_path}: {exc}")
    raise AssertionError("unreachable")


def _dumps(ledger: dict[str, Any]) -> str:
    return json.dumps(ledger, indent=2, ensure_ascii=False) + "\n"


def _write_atomic(ledger_path: Path, text: str) -> None:  # NOSONAR safe-basename containment enforced by PACKAGE_NAME_RE + resolve_within; see SECURITY docs
    """Write ``text`` to ``ledger_path`` atomically, leaving no scratch behind."""
    directory = ledger_path.parent
    directory.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        dir=str(directory), prefix=ledger_path.name + ".", suffix=".tmp"
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, ledger_path)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def sync_pins(
    repo_root: Path | str = ".",
    *,
    ledger_path: Path | str | None = None,
    formula_dir: Path | str | None = None,
    check: bool = False,
    formulae: list[str] | None = None,
) -> PinSyncResult:
    """Set ``formula_sha256`` for every package to ``sha256(Formula/<name>.rb)``.

    ``formulae`` optionally restricts which packages are synced (default: all
    packages in the ledger, in ledger order). With ``check=True`` nothing is
    written and ``stale`` lists the packages that would change.
    """
    repo_root = Path(repo_root)
    ledger_path = Path(ledger_path) if ledger_path else repo_root / DEFAULT_LEDGER_REL
    formula_dir = (
        Path(formula_dir) if formula_dir else repo_root / DEFAULT_FORMULA_DIR_REL
    )

    original_text = _read_original_text(ledger_path)
    ledger = _load_ledger(ledger_path)
    packages = ledger["packages"]
    names = _resolve_names(packages, formulae, ledger_path)

    if not formula_dir.is_dir():
        _fail(f"formula directory not found: {formula_dir}")

    updated: list[str] = []
    stale: list[str] = []

    for name in names:
        pkg = _require_package_object(packages, name, ledger_path)
        _require_safe_basename(name, ledger_path)
        _require_formula_matches_name(pkg, name, ledger_path)
        digest = _formula_digest(formula_dir, name)
        action = _classify_pin(name, pkg, digest, check=check)
        if action == _STALE:
            stale.append(name)
        elif action == _UPDATED:
            pkg["formula_sha256"] = digest
            updated.append(name)

    output = _dumps(ledger)
    would_change = bool(updated) or output != original_text

    if not check and would_change:
        _write_atomic(ledger_path, output)

    return PinSyncResult(
        checked=len(names),
        updated=tuple(updated),
        stale=tuple(stale) if check else (),
        ledger_path=ledger_path,
    )


_STALE = "stale"
_UPDATED = "updated"
_OK = "ok"


def _read_original_text(ledger_path: Path) -> str | None:  # NOSONAR safe-basename containment enforced by PACKAGE_NAME_RE + resolve_within; see SECURITY docs
    if not ledger_path.is_file():
        return None
    try:
        return ledger_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def _resolve_names(
    packages: dict[str, Any],
    formulae: list[str] | None,
    ledger_path: Path,
) -> list[str]:
    if formulae is None:
        return list(packages.keys())
    names = list(formulae)
    for name in names:
        if name not in packages:
            _fail(f"package not found in ledger: {name!r} ({ledger_path})")
    return names


def _require_package_object(
    packages: dict[str, Any], name: str, ledger_path: Path
) -> dict[str, Any]:
    pkg = packages[name]
    if not isinstance(pkg, dict):
        _fail(
            f"package {name!r} must be a JSON object in {ledger_path}, "
            f"got {type(pkg).__name__}"
        )
    return pkg


def _require_safe_basename(name: str, ledger_path: Path) -> None:
    """Reject package keys that are not safe basenames.

    A ledger entry such as ``../secret`` must not let pin sync read or hash
    files outside the formula directory.
    """
    if not PACKAGE_NAME_RE.match(name):
        _fail(
            f"package name {name!r} is not a safe basename "
            f"(letters, digits, '.', '_', '-'; no '/' or '..') in {ledger_path}"
        )


def _require_formula_matches_name(
    pkg: dict[str, Any], name: str, ledger_path: Path
) -> None:
    formula_name = pkg.get("formula", name)
    if not isinstance(formula_name, str) or not formula_name:
        _fail(f"package {name!r} has a non-string 'formula' field in {ledger_path}")
    if formula_name != name:
        _fail(
            f"package {name!r} names formula {formula_name!r}; this tap requires "
            f"'formula' to match the package key ({ledger_path})"
        )


def _formula_digest(formula_dir: Path, name: str) -> str:
    formula_path = formula_dir / f"{name}.rb"
    # Fail on a missing/non-UTF-8/symlinked formula, then re-check
    # containment on the fully resolved path before hashing.
    _read_formula(formula_path)
    return sha256_hex(_resolve_within(formula_path, formula_dir))


def _classify_pin(
    name: str, pkg: dict[str, Any], digest: str, *, check: bool
) -> str:
    """Return ``ok``/``stale``/``updated`` for one package's current pin."""
    current = pkg.get("formula_sha256")
    if current == digest:
        return _OK
    if not isinstance(current, str) or not HEX64_RE.match(current):
        _fail(
            f"package {name!r} has a malformed 'formula_sha256' "
            f"({current!r}); expected a 64-character lowercase hex digest"
        )
    return _STALE if check else _UPDATED


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Sync formula_sha256 in .github/upstream-pins.json for all formulae."
    )
    parser.add_argument(
        "--repo-root",
        default=".",
        help="Repository root containing .github/ and Formula/ (default: current directory).",
    )
    parser.add_argument(
        "--ledger",
        default=None,
        help="Path to upstream-pins.json (default: <repo-root>/.github/upstream-pins.json).",
    )
    parser.add_argument(
        "--formula-dir",
        default=None,
        help="Path to the Formula directory (default: <repo-root>/Formula).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify pins are already in sync; write nothing and exit 1 on drift.",
    )
    parser.add_argument(
        "--formulae",
        nargs="*",
        default=None,
        help="Optional subset of package names to sync (default: all packages).",
    )
    args = parser.parse_args(argv)

    try:
        result = sync_pins(
            args.repo_root,
            ledger_path=args.ledger,
            formula_dir=args.formula_dir,
            check=args.check,
            formulae=args.formulae,
        )
    except SyncError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if args.check:
        if result.stale:
            print(
                "formula_sha256 drift in "
                + ", ".join(result.stale)
                + f" ({len(result.stale)} of {result.checked})"
            )
            return 1
        print(f"ok: formula_sha256 in sync for {result.checked} package(s)")
        return 0

    if result.updated:
        print(
            "synced formula_sha256 for "
            + ", ".join(result.updated)
            + f" ({len(result.updated)} of {result.checked})"
        )
    else:
        print(f"formula_sha256 already in sync for {result.checked} package(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
