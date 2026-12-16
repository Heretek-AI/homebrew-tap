"""Regression tests for Formula/redmine.rb bottle-linkage layout (PR #230).

Covers the defects behind the macOS + Linux bottle failures:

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
   and ``brew linkage --test`` fails on any stale reference or any
   linked-but-undeclared keg. Run 49766661067 proved the nokogiri
   source build (packaged libxml2) links liblzma + libz — readelf -d
   shows ``NEEDED liblzma.so.5`` (RUNPATH at the xz Cellar) and
   ``NEEDED libz.so.1`` (RUNPATH at the zlib-ng-compat opt prefix) —
   so ``xz`` is an unconditional runtime dep (ronn-ng precedent) and
   ``zlib-ng-compat`` is Linux-only (mikutter/rtorrent precedent;
   macOS satisfies libz from /usr/lib). ``llvm``/``rust`` stay
   ``=> :build`` while
   ``libpq``/``openssl@4``/``xz`` (+ Linux ``zlib-ng-compat``) are
   runtime.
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
    RUNTIME_LINKED = {"libpq", "openssl@4", "xz"}
    LINUX_RUNTIME_LINKED = {"zlib-ng-compat"}
    BUILD_ONLY = {"llvm", "rust"}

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
            "linkage --test reports indirect dependencies with linkage "
            "or broken references once build-only kegs are uninstalled)",
        )

    def test_xz_is_not_build_only(self) -> None:
        # The prior leaf kept xz => :build ("no vendored .so links
        # liblzma — readelf-verified"); run 49766661067 disproved it:
        # the nokogiri source build NEEDs liblzma.so.5, so a build-only
        # xz leaves a broken opt/xz reference after test-bot uninstalls
        # it (macOS) and an indirect-with-linkage hit (Linux).
        text = source()
        self.assertNotIn("xz", build_depends(text))
        self.assertIn("xz", runtime_depends(text))

    def test_zlib_ng_compat_is_linux_runtime_dep(self) -> None:
        # The nokogiri source build NEEDs libz.so.1, which resolves to
        # the brewed zlib-ng-compat on Linux (flagged as an indirect
        # dependency with linkage in run 49766661067). On macOS the
        # link is satisfied by the system /usr/lib/libz, so the dep is
        # on_linux only (mikutter/rtorrent precedent).
        text = source()
        linux_block = re.search(
            r"on_linux\s+do(.*?)^\s*end", text, re.DOTALL | re.MULTILINE
        )
        self.assertIsNotNone(linux_block, "on_linux block not found")
        self.assertIn(
            'depends_on "zlib-ng-compat"',
            linux_block.group(1),
            "zlib-ng-compat must be a Linux runtime dep",
        )
        self.assertNotIn("zlib-ng-compat", build_depends(text))
