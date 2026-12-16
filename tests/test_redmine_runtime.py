"""Regression tests for Formula/redmine.rb bottle-linkage layout (PR #230).

Covers the two genuine defects behind the macOS + Linux bottle
failures at head 9c72448:

1. The vendored bundle must be staged from *inside* buildpath.
   ``BUNDLE_PATH`` is absolute; an out-of-tree directory never reaches
   the keg, so ``libexec/redmine-app/vendor/bundle`` ships empty and
   the test's native-extension glob matches nothing (macOS failed
   with ``expected a vendored native gem extension in the keg``).
   The test also rediscovers nothing at all on Linux — the
   ``linkage --test`` gate fails before ``brew test`` there.

2. The extension glob must match macOS ``.bundle`` files as well as
   Linux ``.so`` files (macOS precompiled gems install
   ``pg_ext.bundle`` / ``puma_http11.bundle``).

3. Native extensions may only link kegs declared as runtime
   dependencies: test-bot uninstalls build-only kegs after bottling,
   and ``brew linkage --test`` fails on any stale reference (macOS
   broke on ``opt/xz/lib/liblzma.5.dylib``) or any linked-but-
   undeclared keg (``openssl@4``/``zlib-ng-compat`` flagged as
   indirect dependencies with linkage). ``llvm``/``rust``/``xz`` must
   stay ``=> :build`` while ``libpq``/``openssl@4`` are runtime.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "redmine.rb"


def source() -> str:
    return FORMULA.read_text(encoding="utf-8")


def runtime_depends(text: str) -> set[str]:
    """Names from bare ``depends_on "x"`` lines (no ``=> :build``)."""
    return set(re.findall(r'^\s*depends_on\s+"([^"]+)"\s*$', text, re.MULTILINE))


def build_depends(text: str) -> set[str]:
    """Names from ``depends_on "x" => :build`` lines (incl. on_* blocks)."""
    return set(
        re.findall(r'^\s*depends_on\s+"([^"]+)"\s*=>\s*:build', text, re.MULTILINE)
    )


class TestRedmineBundleLayout(unittest.TestCase):
    def test_bundle_path_is_inside_buildpath(self) -> None:
        text = source()
        match = re.search(r'ENV\["BUNDLE_PATH"\]\s*=\s*\(([^)]+)\)\.to_s', text)
        self.assertIsNotNone(
            match, "BUNDLE_PATH assignment not found in Formula/redmine.rb"
        )
        self.assertIn(
            'buildpath/"vendor/bundle"',
            match.group(1),
            "BUNDLE_PATH must live inside buildpath so the bundle can be "
            "staged into the keg (out-of-tree bundles never ship)",
        )

    def test_staged_vendor_tree_includes_the_bundle(self) -> None:
        text = source()
        # The install step copies the buildpath vendor tree into the keg;
        # the bundle installed above must travel with it.
        self.assertIn('"vendor/bundle"', text)
        self.assertIn("app_dir.install entry if (buildpath/entry).exist?", text)

    def test_extension_globs_match_so_and_bundle(self) -> None:
        text = source()
        for gem in ("puma_http11", "pg_ext"):
            pattern = re.search(
                rf'Dir\[libexec/"redmine-app/vendor/bundle/\*\*/{gem}\.([^"]+)"\]',
                text,
            )
            self.assertIsNotNone(pattern, f"{gem} glob not found in Formula/redmine.rb")
            alternatives = pattern.group(1)
            self.assertIn(
                "so",
                alternatives,
                f"{gem} glob must still match Linux .so extensions",
            )
            self.assertIn(
                "bundle",
                alternatives,
                f"{gem} glob must also match macOS .bundle extensions",
            )


class TestRedmineLinkageDeps(unittest.TestCase):
    RUNTIME_LINKED = {"libpq", "openssl@4"}
    BUILD_ONLY = {"llvm", "rust", "xz"}

    def test_build_toolchain_stays_build_only(self) -> None:
        text = source()
        self.assertTrue(
            self.BUILD_ONLY <= build_depends(text),
            f"{sorted(self.BUILD_ONLY)} must be declared => :build "
            "(test-bot uninstalls build kegs after bottling; any "
            "remaining reference fails brew linkage --test)",
        )
        self.assertTrue(
            not (self.BUILD_ONLY & runtime_depends(text)),
            "build-only toolchain kegs must not also be runtime deps",
        )

    def test_linked_libraries_are_runtime_deps(self) -> None:
        text = source()
        self.assertTrue(
            self.RUNTIME_LINKED <= runtime_depends(text),
            f"{sorted(self.RUNTIME_LINKED)} are linked by the vendored "
            "native extensions and must be runtime deps (else brew "
            "linkage --test reports indirect dependencies with linkage)",
        )
