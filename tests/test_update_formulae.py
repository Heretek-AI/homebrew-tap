#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Heretek AI
"""
Unit tests for update_formulae.py on the latest-main formula set.
"""

import base64
import hashlib
import io
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import textwrap
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import patch

# Add scripts directory to path
sys.path.insert(0, str(Path(__file__).parent.parent / "scripts"))
import update_formulae
from update_formulae import (
    asset_role,
    find_latest_release_with_assets,
    find_matching_asset,
    generic_asset_role,
    is_asset_allowed,
    sd_asset_role,
)


SAMPLE_ROCMFPX_FORMULA = """class Rocmfpx < Formula
  desc "High-Performance AMD ROCm llama.cpp Inference Stack (Upstream)"
  homepage "https://github.com/charlie12345/ROCmFPX"
  url "https://github.com/Heretek-AI/homebrew-tap/releases/download/b1136/rocmfpx-b1136-ubuntu-rocm-gfx1151-x64.zip"
  version "1136"
  sha256 "4e6fab169b35d6337b1f7a874fd630dc06c4d98d58ff85ad2bdbcf799f508b2f"
  license "MIT"

  on_linux do
    if build.with? "multi-arch"
      url "https://github.com/Heretek-AI/homebrew-tap/releases/download/b1136/rocmfpx-b1136-ubuntu-rocm-multiarch-x64.zip"
      sha256 "4dcca64792e20d4d3d79132da09bb43a3d8ab971c319fbac9661598af85783c8"
    elsif build.with? "gfx1150"
      url "https://github.com/Heretek-AI/homebrew-tap/releases/download/b1136/rocmfpx-b1136-ubuntu-rocm-gfx1150-x64.zip"
      sha256 "30d4da89565d53c98e21c7cf6f28d6151e4c3ec5dbee5e2e08d3815e14363149"
    end
  end
end
"""

SAMPLE_COMMIT_FORMULA = """class CrucibleStrixHalo < Formula
  desc "AMD Strix Halo kernel harness"
  homepage "https://github.com/jaedync/crucible-strix-halo"
  url "https://github.com/jaedync/crucible-strix-halo/archive/aac3e4894a695fbf0db10c2de5607c9c2e6906f5.tar.gz"
  version "0.33.1-gitaac3e48"
  sha256 "bf2495495e09e6613a096177d3a300643a412336fc225ce8daaa35e65b4585f3"
  license "Apache-2.0"
end
"""


def _commit_payload(sha: str, date: str) -> dict:
    return {
        "sha": sha,
        "commit": {"committer": {"date": date}},
    }


SAMPLE_SD_FORMULA = """class StableDiffusionCpp < Formula
  desc "Fast Stable Diffusion, SDXL, Flux, SD3 & Wan inference in C/C++"
  homepage "https://github.com/leejet/stable-diffusion.cpp"
  url "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-975-95b3090/sd-master-95b3090-bin-Linux-Ubuntu-24.04-x86_64-vulkan.zip"
  version "975"
  sha256 "703f547a0bbe254979940ec6142a87b4af6acbc01d34e37358f4feabb430a225"
  license "MIT"

  on_macos do
    on_arm do
      url "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-975-95b3090/sd-master-95b3090-bin-Darwin-macOS-26.6.2-arm64.zip"
      sha256 "2edf5a21c4b73f448c3a02c87925283b77aa94f1859c0d8e649134da68b40813"
    end
  end

  on_linux do
    if build.with? "rocm"
      url "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-975-95b3090/sd-master-95b3090-bin-Linux-Ubuntu-24.04-x86_64-rocm-10.1.0.zip"
      sha256 "b0deb148e8f0c05c75b5c8b54876ff97f819e80f57fcf1398ebb5dbb727c7a16"
    elsif build.with? "cpu"
      url "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-975-95b3090/sd-master-95b3090-bin-Linux-Ubuntu-24.04-x86_64.zip"
      sha256 "23757b2d46edd68ec59ad252e6e3d6c1854ab01d6be5d47a06e0bc751c2eee2a"
    end
  end
end
"""


SAMPLE_TAGGARR_FORMULA = """class Taggarr < Formula
  desc "Scan media libraries and tag shows by dub language in Sonarr"
  homepage "https://github.com/BassHous3/taggarr"
  url "https://github.com/BassHous3/taggarr/archive/refs/tags/0.4.23.tar.gz"
  sha256 "c5d7c1159d679f437b54f86463d2f451131db67d2901ae8fb386758f392e2573"
  license "GPL-3.0-only"

  livecheck do
    skip "Tracks the latest stable X.Y.Z tag; upstream 0.6.1b is a beta UI release"
  end
end
"""


SAMPLE_PHANPY_FORMULA = """class Phanpy < Formula
  desc "Minimalistic opinionated Mastodon web client (PWA)"
  homepage "https://phanpy.social"
  url "https://github.com/cheeaun/phanpy/archive/refs/tags/2026.11.30.d173716.tar.gz"
  version "2026.11.30.d173716"
  sha256 "fa3c0722ec91446f649a1c4a8003d01ab027aaebafea7630adec451b164cfe96"
  license "MIT"

  def install
    ENV["PHANPY_COMMIT_HASH"] = "d173716"
    ENV["PHANPY_COMMIT_TIME"] = "2026-11-30T09:38:05Z"
  end
end
"""

SAMPLE_MUSICBRAINZ_FORMULA = """class MusicbrainzServer < Formula
  desc "Web frontend and API for the MusicBrainz Database (Docker Compose wrapper)"
  homepage "https://github.com/metabrainz/musicbrainz-server"
  url "https://github.com/metabrainz/musicbrainz-docker/archive/refs/tags/v-2025-11-01.0.tar.gz"
  version "2025-11-01.0"
  sha256 "1111111111111111111111111111111111111111111111111111111111111111"
  license "GPL-2.0-or-later"
end
"""

SAMPLE_PREFETCHARR_FORMULA = """class Prefetcharr < Formula
  desc "Prefetch upcoming Sonarr episodes from Jellyfin/Emby/Plex playback"
  homepage "https://github.com/p-hueber/prefetcharr"
  url "https://github.com/p-hueber/prefetcharr/archive/refs/tags/v1.7.1.tar.gz"
  sha256 "89b45e3025bca437f015e6f1685391c19cd320ec926db0cf7979123ff6eac6d3"
  license any_of: ["MIT", "Apache-2.0"]
end
"""

SAMPLE_MYTHTV_FORMULA = """class Mythtv < Formula
  desc "Open source digital video recorder"
  homepage "https://www.mythtv.org/"
  url "https://github.com/MythTV/mythtv/archive/refs/tags/v36.0.tar.gz"
  sha256 "0ff71418a9754e66edfba1eab6796aa62f2f773990840d85cc2f76f93273ca99"
  license "GPL-2.0-only"
end
"""


SAMPLE_BUNDLE_FORMULA = """class StremioService < Formula
  desc "Stremio streaming server (server.js/EngineFS) for Stremio clients"
  homepage "https://github.com/Stremio/server-docker"
  url "https://dl.strem.io/server/v4.23.0/desktop/server.js"
  sha256 "0a69dfdac6e08845bac3c33fe89c25f14c8c299d8f2bb2744576495a60dc43e8"
  license "GPL-2.0-only"

  livecheck do
    url "https://hub.docker.com/v2/repositories/stremio/server/tags?page_size=100"
    regex(/^v?(\\d+(?:\\.\\d+)+)$/i)
  end
end
"""

SAMPLE_MOJANG_FORMULA = """class MinecraftServer < Formula
  desc "Official Minecraft: Java Edition multiplayer server"
  homepage "https://www.minecraft.net/en-us/download/server"
  url "https://piston-data.mojang.com/v1/objects/61082a6d523bb729ae1e775a0c3c74bdee576c27/server.jar"
  version "26.4"
  sha256 "1b7108022d738aa558ae4834cc361f9fc0082f63b9d4962f21b191866e62465d"
  license :cannot_represent

  livecheck do
    url "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
    strategy :page_match
    regex(/"latest"\\s*:\\s*\\{\\s*"release"\\s*:\\s*"(\\d+(?:\\.\\d+)*)"/i)
  end
end
"""


SAMPLE_MANTISBT_FORMULA = """class Mantisbt < Formula
  desc "PHP-based bug tracker with MySQL, MariaDB or PostgreSQL database"
  homepage "https://mantisbt.org"
  url "https://github.com/mantisbt/mantisbt/archive/refs/tags/release-2.29.0.tar.gz"
  sha256 "add7abd6322914832c5b3c0f534c42078663e54594f994f8d6c7594f6d627cb2"
  license "GPL-2.0-or-later"
end
"""


MISP_OLD_CAKEPHP_GITLINK = "aa9da1e7068a3b57bf252ab77147377b8e6b90f9"
MISP_OLD_TAXONOMIES_GITLINK = "bd9d844796c13a12397e645156aeb55e2f1e6192"
MISP_MAIN_SHA256 = "a" * 64
MISP_OLD_CAKEPHP_SHA256 = "b" * 64
MISP_OLD_TAXONOMIES_SHA256 = "c" * 64

SAMPLE_MISP_FORMULA = f"""class Misp < Formula
  desc "Threat intelligence sharing platform"
  homepage "https://www.misp-project.org/"
  url "https://github.com/MISP/MISP/archive/refs/tags/v3.0.0.tar.gz"
  sha256 "{MISP_MAIN_SHA256}"
  license "AGPL-3.0-only"

  resource "cakephp" do
    url "https://github.com/MISP/sachertortephp/archive/{MISP_OLD_CAKEPHP_GITLINK}.tar.gz"
    sha256 "{MISP_OLD_CAKEPHP_SHA256}"
  end

  resource "taxonomies" do
    url "https://github.com/MISP/misp-taxonomies/archive/{MISP_OLD_TAXONOMIES_GITLINK}.tar.gz"
    sha256 "{MISP_OLD_TAXONOMIES_SHA256}"
  end

  SUBMODULES = {{
    "app/Lib/cakephp"        => "cakephp",
    "app/files/taxonomies"   => "taxonomies",
  }}.freeze
end
"""


class TestUpdateFormulae(unittest.TestCase):
    def _write_formula(self, tmpdir: str, name: str, content: str) -> Path:
        formula_file = Path(tmpdir) / name
        formula_file.write_text(content, encoding="utf-8")
        return formula_file

    def test_update_rocmfpx_formula(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )

            asset_shas = {
                "rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip": "e" * 64,
                "rocmfpx-b1137-ubuntu-rocm-multiarch-x64.zip": "f" * 64,
                "rocmfpx-b1137-ubuntu-rocm-gfx1150-x64.zip": "a" * 64,
            }

            changed = update_formulae.update_builder_formula_content(
                str(formula_file),
                "b1137",
                asset_shas,
                repo_name="Heretek-AI/homebrew-tap",
                dry_run=False,
            )
            self.assertTrue(changed)

            updated_content = formula_file.read_text(encoding="utf-8")
            self.assertIn('version "1137"', updated_content)
            self.assertIn(
                "b1137/rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip", updated_content
            )
            self.assertIn(f'sha256 "{"e" * 64}"', updated_content)
            self.assertIn(
                "b1137/rocmfpx-b1137-ubuntu-rocm-multiarch-x64.zip", updated_content
            )
            self.assertIn(f'sha256 "{"f" * 64}"', updated_content)
            self.assertIn(
                "b1137/rocmfpx-b1137-ubuntu-rocm-gfx1150-x64.zip", updated_content
            )
            self.assertIn(f'sha256 "{"a" * 64}"', updated_content)

    def test_version_not_bumped_without_matching_assets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")

            changed = update_formulae.update_builder_formula_content(
                str(formula_file),
                "b9999",
                {},
                dry_run=False,
            )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_kingjones_assets_never_update_rocmfpx(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")

            asset_shas = {
                "kingjones-rocmfpx-b1134-ubuntu-rocm-gfx1151-x64.zip": "3" * 64,
            }

            changed = update_formulae.update_builder_formula_content(
                str(formula_file),
                "b1134",
                asset_shas,
                dry_run=False,
            )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_q38_and_profile_assets_rejected(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")

            asset_shas = {
                "rocmfpx-b1132-ubuntu-rocm-gfx1151-q38rocm-x64.zip": "3" * 64,
                "rocmfpx-b1006-ubuntu-rocm-gfx1151-kairic-edge-x64.zip": "4" * 64,
                "rocmfpx-b1007-ubuntu-rocm-gfx1151-promptforge-x64.zip": "5" * 64,
            }

            changed = update_formulae.update_builder_formula_content(
                str(formula_file),
                "b1132",
                asset_shas,
                dry_run=False,
            )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_update_sd_formula(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stable-diffusion-cpp.rb", SAMPLE_SD_FORMULA
            )

            fake_release = {
                "tag_name": "master-1141-e637c7b",
                "name": "master-1141-e637c7b",
                "assets": [
                    {
                        "name": "sd-master-e637c7b-bin-Darwin-macOS-26.7.2-arm64.zip",
                        "browser_download_url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1141-e637c7b/sd-master-e637c7b-bin-Darwin-macOS-26.7.2-arm64.zip",
                        "digest": "sha256:" + "1" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-24.04-x86_64-rocm-10.1.0.zip",
                        "browser_download_url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-24.04-x86_64-rocm-10.1.0.zip",
                        "digest": "sha256:" + "2" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64.zip",
                        "browser_download_url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64.zip",
                        "digest": "sha256:" + "3" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64-vulkan.zip",
                        "browser_download_url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64-vulkan.zip",
                        "digest": "sha256:" + "4" * 64,
                    },
                ],
            }

            with patch("update_formulae.get_latest_release", return_value=fake_release):
                changed = update_formulae.update_rolling_release_formula(
                    str(formula_file),
                    "leejet/stable-diffusion.cpp",
                    dry_run=False,
                )

            self.assertTrue(changed)

            updated_content = formula_file.read_text(encoding="utf-8")
            self.assertIn('version "1141"', updated_content)
            self.assertIn(
                "master-1141-e637c7b/sd-master-e637c7b-bin-Darwin-macOS-26.7.2-arm64.zip",
                updated_content,
            )
            self.assertIn(f'sha256 "{"1" * 64}"', updated_content)
            self.assertIn(
                "master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-24.04-x86_64-rocm-10.1.0.zip",
                updated_content,
            )
            self.assertIn(f'sha256 "{"2" * 64}"', updated_content)
            self.assertIn(
                "master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64.zip",
                updated_content,
            )
            self.assertIn(f'sha256 "{"3" * 64}"', updated_content)
            self.assertIn(
                "master-1141-e637c7b/sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64-vulkan.zip",
                updated_content,
            )
            self.assertIn(f'sha256 "{"4" * 64}"', updated_content)

    def test_sd_no_version_bump_without_matching_assets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stable-diffusion-cpp.rb", SAMPLE_SD_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")

            fake_release = {
                "tag_name": "master-1142-deadbee",
                "name": "master-1142-deadbee",
                "assets": [
                    {
                        "name": "sd-master-deadbee-bin-win-cpu-x64.zip",
                        "browser_download_url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1142-deadbee/sd-master-deadbee-bin-win-cpu-x64.zip",
                        "digest": "sha256:" + "9" * 64,
                    },
                ],
            }

            with patch("update_formulae.get_latest_release", return_value=fake_release):
                changed = update_formulae.update_rolling_release_formula(
                    str(formula_file),
                    "leejet/stable-diffusion.cpp",
                    dry_run=False,
                )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_no_changes_on_same_content(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )

            changed = update_formulae.update_builder_formula_content(
                str(formula_file),
                "b1136",
                {},
                dry_run=False,
            )
            self.assertFalse(changed)

    def test_asset_roles_are_tag_independent(self):
        self.assertEqual(
            asset_role("rocmfpx-b1136-ubuntu-rocm-gfx1151-x64.zip"),
            asset_role("rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip"),
        )
        self.assertEqual(
            asset_role("rocmfpx-b1132-ubuntu-rocm-gfx1151-q38rocm-x64.zip"),
            asset_role("q38rocm-b1132-ubuntu-rocm-gfx1151-x64.zip"),
        )
        self.assertEqual(
            sd_asset_role("sd-master-0000000-bin-Darwin-macOS-26.5.2-arm64.zip"),
            sd_asset_role("sd-master-6b3edaa-bin-Darwin-macOS-26.7.2-arm64.zip"),
        )

    def test_generic_asset_role_strips_itop_build_number(self):
        self.assertEqual(
            generic_asset_role("iTop-3.3.0-1-21956.zip"),
            generic_asset_role("iTop-3.3.0-2-21957.zip"),
        )

    def test_replace_release_assets_matches_itop_build_change(self):
        content = (
            '  url "https://github.com/Combodo/iTop/releases/download/'
            '3.3.0-1/iTop-3.3.0-1-21956.zip"\n'
            '  version "3.3.0-1"\n'
            f'  sha256 "{"a" * 64}"\n'
        )
        updated, matched = update_formulae._replace_release_assets_for_repo(
            content,
            "Combodo/iTop",
            "3.3.0-2",
            {"iTop-3.3.0-2-21957.zip": "b" * 64},
        )
        self.assertEqual(matched, 1)
        self.assertIn("releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip", updated)
        self.assertIn(f'sha256 "{"b" * 64}"', updated)
        # The matched replacement must also advance the pinned explicit
        # version: URL+sha alone would leave version "3.3.0-1" claiming
        # the old release while serving the new asset.
        self.assertIn('version "3.3.0-2"', updated)
        self.assertNotIn('version "3.3.0-1"', updated)

    def test_replace_release_assets_preserves_versionless_formula(self):
        content = (
            '  url "https://github.com/Combodo/iTop/releases/download/'
            '3.3.0-1/iTop-3.3.0-1-21956.zip"\n'
            f'  sha256 "{"a" * 64}"\n'
        )
        updated, matched = update_formulae._replace_release_assets_for_repo(
            content,
            "Combodo/iTop",
            "3.3.0-2",
            {"iTop-3.3.0-2-21957.zip": "b" * 64},
        )
        self.assertEqual(matched, 1)
        self.assertIn("releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip", updated)
        self.assertNotIn("version ", updated)

    def test_find_matching_asset_respects_rules(self):
        rules = update_formulae.get_asset_rules("rocmfpx.rb")
        asset_shas = {
            "rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip": "aaaa",
            "kingjones-rocmfpx-b1134-ubuntu-rocm-gfx1151-x64.zip": "bbbb",
        }

        matched = find_matching_asset(
            "rocmfpx-b1136-ubuntu-rocm-gfx1151-x64.zip",
            asset_shas,
            rules,
        )
        self.assertEqual(matched, ("rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip", "aaaa"))
        self.assertFalse(
            is_asset_allowed(
                "kingjones-rocmfpx-b1134-ubuntu-rocm-gfx1151-x64.zip", rules
            )
        )
        self.assertFalse(
            is_asset_allowed("rocmfpx-b1132-ubuntu-rocm-gfx1151-q38rocm-x64.zip", rules)
        )

    def test_find_latest_release_with_assets_skips_nightly_releases(self):
        releases = [
            {
                "tag_name": "nightly-20261126",
                "draft": False,
                "prerelease": False,
                "assets": [
                    {"name": "heretek-shimmy-2.6.5.x86_64_linux.bottle.1.tar.gz"}
                ],
            },
            {
                "tag_name": "b1136",
                "draft": False,
                "prerelease": False,
                "assets": [{"name": "rocmfpx-b1136-ubuntu-rocm-gfx1151-x64.zip"}],
            },
        ]

        with patch("update_formulae.fetch_json", side_effect=[releases, []]):
            release = find_latest_release_with_assets(
                "Heretek-AI/homebrew-tap",
                "rocmfpx.rb",
            )

        self.assertIsNotNone(release)
        self.assertEqual(release["tag_name"], "b1136")

    def test_config_has_no_builder_fallback_repo(self):
        config = update_formulae.load_config_from_ledger()
        for name, entry in config.items():
            self.assertNotIn(
                "fallback_repo", entry, f"{name} still defines fallback_repo"
            )

        with patch("update_formulae.os.path.exists", return_value=False):
            fallback_config = update_formulae.load_config_from_ledger()
        for name, entry in fallback_config.items():
            self.assertNotIn(
                "fallback_repo", entry, f"{name} still defines fallback_repo"
            )

    def test_update_multi_asset_release_formula(self):
        sample_colibri = """class Colibri < Formula
  homepage "https://github.com/JustVugg/colibri"
  on_macos do
    url "https://github.com/JustVugg/colibri/releases/download/v2.2.0/colibri-v2.2.0-macos-arm64.tar.gz"
    sha256 "0000000000000000000000000000000000000000000000000000000000000001"
  end
  on_linux do
    url "https://github.com/JustVugg/colibri/releases/download/v2.2.0/colibri-v2.2.0-linux-x86_64.tar.gz"
    sha256 "0000000000000000000000000000000000000000000000000000000000000002"
  end
end
"""
        fake_release = {
            "tag_name": "v2.3.0",
            "assets": [
                {
                    "name": "colibri-v2.3.0-macos-arm64.tar.gz",
                    "browser_download_url": "https://example.com/mac",
                    "digest": "sha256:" + "a" * 64,
                },
                {
                    "name": "colibri-v2.3.0-linux-x86_64.tar.gz",
                    "browser_download_url": "https://example.com/lin",
                    "digest": "sha256:" + "b" * 64,
                },
            ],
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "colibri.rb", sample_colibri)
            with patch("update_formulae.get_latest_release", return_value=fake_release):
                changed = update_formulae.update_multi_asset_release_formula(
                    str(formula_file),
                    "JustVugg/colibri",
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("v2.3.0/colibri-v2.3.0-macos-arm64.tar.gz", updated)
            self.assertIn("a" * 64, updated)
            self.assertIn("v2.3.0/colibri-v2.3.0-linux-x86_64.tar.gz", updated)
            self.assertIn("b" * 64, updated)

    def test_update_multi_asset_release_formula_advances_explicit_version(self):
        # Thread 40E0 (CodeRabbit PR #228): the multi-asset caller shares
        # _replace_release_assets_for_repo with the upstream-release asset
        # fallback, so when the matched-release replacement advances an
        # explicit version line to the release version, a versioned
        # multi-asset formula must end up on the new tag too — not keep
        # serving the new assets while claiming the old version.
        sample_itop = (
            '  url "https://github.com/Combodo/iTop/releases/download/'
            '3.3.0-1/iTop-3.3.0-1-21956.zip"\n'
            '  version "3.3.0-1"\n'
            f'  sha256 "{"a" * 64}"\n'
        )
        fake_release = {
            "tag_name": "3.3.0-2",
            "assets": [
                {
                    "name": "iTop-3.3.0-2-21957.zip",
                    "browser_download_url": "https://github.com/Combodo/iTop/releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip",
                    "digest": "sha256:" + "b" * 64,
                },
            ],
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "itop.rb", sample_itop)
            with patch("update_formulae.get_latest_release", return_value=fake_release):
                changed = update_formulae.update_multi_asset_release_formula(
                    str(formula_file),
                    "Combodo/iTop",
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip", updated)
            self.assertIn(f'sha256 "{"b" * 64}"', updated)
            self.assertIn('version "3.3.0-2"', updated)
            self.assertNotIn('version "3.3.0-1"', updated)

    def test_update_upstream_release_formula_advances_explicit_asset_version(self):
        # Thread 40E0 (CodeRabbit PR #228): the upstream-release fallback
        # also routes release-asset pairs for the same repo through
        # _replace_release_assets_for_repo, so a versioned formula whose
        # only change is a release asset must still advance its explicit
        # version line to the matched release (here 3.3.0-1 -> 3.3.0-2).
        sample_itop = (
            '  url "https://github.com/Combodo/iTop/releases/download/'
            '3.3.0-1/iTop-3.3.0-1-21956.zip"\n'
            '  version "3.3.0-1"\n'
            f'  sha256 "{"a" * 64}"\n'
        )
        fake_release = {
            "tag_name": "3.3.0-2",
            "name": "3.3.0-2",
            "assets": [
                {
                    "name": "iTop-3.3.0-2-21957.zip",
                    "browser_download_url": "https://github.com/Combodo/iTop/releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip",
                    "digest": "sha256:" + "b" * 64,
                },
            ],
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "itop.rb", sample_itop)
            with (
                patch("update_formulae.get_latest_release", return_value=fake_release),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value="c" * 64,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file),
                    "Combodo/iTop",
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("releases/download/3.3.0-2/iTop-3.3.0-2-21957.zip", updated)
            self.assertIn(f'sha256 "{"b" * 64}"', updated)
            self.assertIn('version "3.3.0-2"', updated)
            self.assertNotIn('version "3.3.0-1"', updated)

    def test_update_upstream_release_formula_phanpy_version_between_url_and_sha(self):
        # CodeRabbit PR #198: phanpy carries an explicit version line
        # between url and sha256 (Homebrew cannot derive a sane
        # version from the 2026.11.30.<short> tag), so the
        # url+sha256-immediately-after match missed it and the
        # updater reported "already at <tag>". The complete pin must
        # advance: version, URL, checksum, the baked
        # PHANPY_COMMIT_HASH/TIME identity, and (via sync_pin_entry,
        # as main() does) the formula_sha256 ledger entry.
        new_tag = "2026.12.01.abcdef1"
        new_sha = "abcdef1234567890abcdef1234567890abcdef12"
        new_digest = "b" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "phanpy.rb", SAMPLE_PHANPY_FORMULA
            )
            pins = Path(tmpdir) / "upstream-pins.json"
            pins.write_text(
                json.dumps({"packages": {"phanpy": {"formula_sha256": "0" * 64}}}),
                encoding="utf-8",
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": new_tag, "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
                patch(
                    "update_formulae.get_commit",
                    return_value=_commit_payload(new_sha, "2026-12-01T10:11:12Z"),
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "cheeaun/phanpy", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(f"/tags/{new_tag}.tar.gz", updated)
            self.assertIn(f'version "{new_tag}"', updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertIn('ENV["PHANPY_COMMIT_HASH"] = "abcdef1"', updated)
            self.assertIn('ENV["PHANPY_COMMIT_TIME"] = "2026-12-01T10:11:12Z"', updated)
            self.assertNotIn("2026.11.30.d173716", updated)
            self.assertNotIn("d173716", updated)
            update_formulae.sync_pin_entry(str(pins), "phanpy", str(formula_file))
            ledger = json.loads(pins.read_text(encoding="utf-8"))
            self.assertEqual(
                ledger["packages"]["phanpy"]["formula_sha256"],
                hashlib.sha256(formula_file.read_bytes()).hexdigest(),
            )
            self.assertNotEqual(
                ledger["packages"]["phanpy"]["formula_sha256"], "0" * 64
            )

    def test_release_version_normalizes_musicbrainz_v_dash_prefix(self):
        # CodeRabbit PR #278: MusicBrainz tags use v-YYYY-MM-DD.N; the
        # old lstrip("v") left a leading hyphen ("-2026-12-03.0"), which
        # the formula version rewrite then wrote into Formula/*.rb.
        self.assertEqual(
            update_formulae._release_version("v-2026-12-03.0"), "2026-12-03.0"
        )
        self.assertEqual(update_formulae._release_version("v1.7.2"), "1.7.2")
        self.assertEqual(
            update_formulae._release_version("v-2026-12-03.0"),
            update_formulae._url_derived_version(
                SAMPLE_MUSICBRAINZ_FORMULA.replace(
                    "2025-11-01.0", "2026-12-03.0"
                )
            ),
        )

    def test_update_upstream_release_formula_musicbrainz_v_dash_tag(self):
        # Both a targeted tag dispatch (--tag v-2026-12-03.0) and the
        # generic latest-release path must advance the url, explicit
        # version and sha256 without ever writing a leading "-".
        new_tag = "v-2026-12-03.0"
        new_digest = "c" * 64
        for dispatch_tag in ("latest", new_tag):
            with self.subTest(tag=dispatch_tag), tempfile.TemporaryDirectory() as tmpdir:
                formula_file = self._write_formula(
                    tmpdir, "musicbrainz-server.rb", SAMPLE_MUSICBRAINZ_FORMULA
                )
                with (
                    patch(
                        "update_formulae.get_latest_release",
                        return_value={"tag_name": new_tag, "assets": []},
                    ) as mock_release,
                    patch(
                        "update_formulae.download_and_compute_sha256",
                        return_value=new_digest,
                    ),
                ):
                    changed = update_formulae.update_upstream_release_formula(
                        str(formula_file),
                        "metabrainz/musicbrainz-docker",
                        tag=dispatch_tag,
                        dry_run=False,
                    )
                self.assertTrue(changed)
                mock_release.assert_called_once()
                self.assertEqual(mock_release.call_args.args[2], dispatch_tag)
                updated = formula_file.read_text(encoding="utf-8")
                self.assertIn(f"/tags/{new_tag}.tar.gz", updated)
                self.assertIn('version "2026-12-03.0"', updated)
                self.assertNotIn('version "-2026-12-03.0"', updated)
                self.assertNotIn("2025-11-01.0", updated)
                self.assertIn(f'sha256 "{new_digest}"', updated)

    def test_update_upstream_release_formula_skips_stale_release_downgrade(self):
        # prefetcharr stopped publishing GitHub releases after 0.10.0
        # while its v1.x tags continue, so /releases/latest resolves
        # to the stale 0.10.0. The release updater must not rewrite
        # the v1.7.1 tag pin backwards to it (and must not even
        # download the stale tarball).
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "prefetcharr.rb", SAMPLE_PREFETCHARR_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "0.10.0", "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                ) as mock_download,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "p-hueber/prefetcharr", dry_run=False
                )
            self.assertFalse(changed)
            mock_download.assert_not_called()
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"),
                SAMPLE_PREFETCHARR_FORMULA,
            )

    def test_update_upstream_release_formula_advances_newer_tag(self):
        # The stale-release guard must not block a genuine advance:
        # a newer dotted-numeric release tag rewrites url + sha256.
        new_digest = "c" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "prefetcharr.rb", SAMPLE_PREFETCHARR_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v1.7.2", "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "p-hueber/prefetcharr", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/v1.7.2.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("v1.7.1", updated)

    def test_update_upstream_release_formula_falls_back_to_tags_without_release(self):
        # CodeRabbit PR #317: MythTV publishes tags (v36.0) but no GitHub
        # release objects, so both /releases/latest and /releases/tags
        # return HTTP 404. The release updater must fall back to the tags
        # API instead of propagating the 404 and blocking updates.
        new_digest = "e" * 64
        seen_urls = []

        def fake_fetch_json(url, token=None):
            seen_urls.append(url)
            if "/releases/latest" in url:
                raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
            if url.endswith("/tags?per_page=1"):
                return [{"name": "v36.1"}]
            raise AssertionError(f"unexpected URL: {url}")

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "mythtv.rb", SAMPLE_MYTHTV_FORMULA
            )
            with (
                patch("update_formulae.fetch_json", side_effect=fake_fetch_json),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "MythTV/mythtv", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/v36.1.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("v36.0", updated)
            self.assertEqual(
                seen_urls,
                [
                    "https://api.github.com/repos/MythTV/mythtv/releases/latest",
                    "https://api.github.com/repos/MythTV/mythtv/tags?per_page=1",
                ],
            )

    def test_stable_release_tag_accepts_only_plain_xyz_tags(self):
        self.assertTrue(update_formulae.is_stable_release_tag("0.4.23"))
        self.assertTrue(update_formulae.is_stable_release_tag("v0.4.23"))
        self.assertFalse(update_formulae.is_stable_release_tag("0.6.1b"))
        self.assertFalse(update_formulae.is_stable_release_tag("0.6.1-beta"))
        self.assertFalse(update_formulae.is_stable_release_tag(""))

    def test_update_upstream_release_rejects_taggarr_beta_tag(self):
        # CodeRabbit PR #208: a dispatched taggarr update fetched
        # releases/latest (0.6.1b, a beta published as an ordinary
        # release with prerelease=False) and rewrote the formula URL
        # and SHA-256 to it. The stable-only guard must refuse before
        # any download or rewrite.
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "taggarr.rb", SAMPLE_TAGGARR_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")

            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "0.6.1b", "assets": []},
                ),
                patch("update_formulae.download_and_compute_sha256") as download,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "BassHous3/taggarr", dry_run=False
                )

            self.assertFalse(changed)
            download.assert_not_called()
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_update_upstream_release_allows_taggarr_stable_tag(self):
        new_digest = "d" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "taggarr.rb", SAMPLE_TAGGARR_FORMULA
            )

            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "0.4.24", "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "BassHous3/taggarr", dry_run=False
                )

            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/0.4.24.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("0.4.23.tar.gz", updated)

    def test_stremio_service_pins_track_selects_bundle_strategy(self):
        # The ledger track must resolve to the bundle updater, not the
        # GitHub release updater (which cannot rewrite dl.strem.io URLs).
        self.assertEqual(
            update_formulae.CONFIG["stremio-service"]["type"], "bundle_release"
        )

    def test_scheduled_all_targets_keep_bundle_release_for_pin_sync(self):
        # --skip-upstream-releases only hands upstream_release formulae to
        # brew bump; bundle_release must stay on the per-formula updater so
        # --sync-pins refreshes formula_sha256 after a bundle bump.
        targets = update_formulae.select_targets("all", skip_upstream_releases=True)
        self.assertIn("stremio-service", targets)
        self.assertNotIn("hickory-dns", targets)  # upstream_release
        self.assertNotIn("rocm-runtime", targets)  # runtime

    def test_scheduled_all_targets_keep_misp_for_companion_sync(self):
        # CodeRabbit PR #312: MISP's release update must change the formula,
        # formula_sha256 ledger entry, pkg/packages.json version and tests
        # together. All kept formulae (including misp) now run through the
        # unified update_formulae.py path in autobump.yml.
        self.assertEqual(update_formulae.CONFIG["misp"]["type"], "upstream_release")
        targets_all = update_formulae.select_targets("all", skip_upstream_releases=False)
        self.assertIn("misp", targets_all)
        targets_skip = update_formulae.select_targets("all", skip_upstream_releases=True)
        self.assertIn("misp", targets_skip)
        workflow = (
            Path(__file__).resolve().parent.parent
            / ".github"
            / "workflows"
            / "autobump.yml"
        ).read_text(encoding="utf-8")
        self.assertNotIn("release-bump", workflow)
        self.assertNotIn("brew bump --formula", workflow)
        self.assertNotIn("--skip-upstream-releases", workflow)

    def test_autobump_unified_workflow_uses_signoff_errors_json_and_single_alert(self):
        # Phase 2A: unified autobump.yml removes brew bump, runs
        # update_formulae.py for all targets with --errors-json, signs off
        # commits, and tracks failures in a single <!-- autobump-alert --> issue.
        workflow = (
            Path(__file__).resolve().parent.parent
            / ".github"
            / "workflows"
            / "autobump.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("scripts/update_formulae.py", workflow)
        self.assertIn("--errors-json", workflow)
        self.assertIn("git commit --signoff", workflow)
        self.assertIn('git add -- "Formula/${formula}.rb" .github/upstream-pins.json pkg/packages.json', workflow)
        self.assertIn("git reset -q", workflow)
        self.assertIn("gh api --paginate --slurp", workflow)
        self.assertIn("group: autobump", workflow)
        self.assertIn("cancel-in-progress: false", workflow)
        self.assertIn('MAX_PRS}" == "0"', workflow)
        self.assertIn("<!-- autobump-alert -->", workflow)
        self.assertIn("autobump-failed", workflow)
        self.assertIn("gh issue close", workflow)

    def test_misp_release_update_syncs_formula_pin_and_registry(self):
        # Self-contained fixture pinned below the mocked v3.1.0 release, so
        # future bumps of Formula/misp.rb cannot make this test stop advancing.
        new_digest = "d" * 64
        new_cakephp_gitlink = "1234567890abcdef1234567890abcdef12345678"
        new_cakephp_digest = "e" * 64
        gitmodules_text = (
            '[submodule "app/Lib/cakephp"]\n'
            "\tpath = app/Lib/cakephp\n"
            "\turl = https://github.com/MISP/sachertortephp.git\n"
            "\tbranch = main\n"
            '[submodule "app/files/taxonomies"]\n'
            "\tpath = app/files/taxonomies\n"
            "\turl = https://github.com/MISP/misp-taxonomies.git\n"
            "\tbranch = main\n"
        )
        gitmodules_payload = {
            "encoding": "base64",
            "content": base64.b64encode(gitmodules_text.encode("utf-8")).decode(
                "ascii"
            ),
        }
        tree_payload = {
            "sha": "f" * 40,
            "truncated": False,
            "tree": [
                {
                    "path": "app/Lib/cakephp",
                    "mode": "160000",
                    "type": "commit",
                    "sha": new_cakephp_gitlink,
                },
                {
                    "path": "app/files/taxonomies",
                    "mode": "160000",
                    "type": "commit",
                    "sha": MISP_OLD_TAXONOMIES_GITLINK,
                },
            ],
        }

        def fake_fetch(url, token=None):
            if url.endswith("/contents/.gitmodules?ref=v3.1.0"):
                return gitmodules_payload
            if url.endswith("/git/trees/v3.1.0?recursive=1"):
                return tree_payload
            raise AssertionError(f"unexpected fetch: {url}")

        def fake_sha(url, token=None):
            if url == "https://github.com/MISP/MISP/archive/refs/tags/v3.1.0.tar.gz":
                return new_digest
            if url == (
                "https://github.com/MISP/sachertortephp/archive/"
                f"{new_cakephp_gitlink}.tar.gz"
            ):
                return new_cakephp_digest
            raise AssertionError(f"unexpected digest URL: {url}")

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "Formula").mkdir()
            (root / "pkg").mkdir()
            (root / ".github").mkdir()
            formula_file = root / "Formula" / "misp.rb"
            formula_file.write_text(SAMPLE_MISP_FORMULA, encoding="utf-8")
            pins = root / ".github" / "upstream-pins.json"
            pins.write_text(
                json.dumps({"packages": {"misp": {"formula_sha256": "0" * 64}}}),
                encoding="utf-8",
            )
            packages = root / "pkg" / "packages.json"
            packages.write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "packages": {"misp": {"formula": "misp", "version": "3.0.0"}},
                    },
                    indent=2,
                )
                + "\n",
                encoding="utf-8",
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v3.1.0", "assets": []},
                ),
                patch("update_formulae.fetch_json", side_effect=fake_fetch),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=fake_sha,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "MISP/MISP", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                "https://github.com/MISP/MISP/archive/refs/tags/v3.1.0.tar.gz",
                updated,
            )
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertIn(
                "https://github.com/MISP/sachertortephp/archive/"
                f"{new_cakephp_gitlink}.tar.gz",
                updated,
            )
            self.assertIn(f'sha256 "{new_cakephp_digest}"', updated)
            self.assertNotIn(MISP_OLD_CAKEPHP_GITLINK, updated)
            self.assertNotIn(MISP_OLD_CAKEPHP_SHA256, updated)
            self.assertIn(MISP_OLD_TAXONOMIES_GITLINK, updated)
            self.assertIn(MISP_OLD_TAXONOMIES_SHA256, updated)
            self.assertEqual(update_formulae._url_derived_version(updated), "3.1.0")
            update_formulae.sync_pin_entry(str(pins), "misp", str(formula_file))
            update_formulae.sync_packages_entry(str(packages), str(formula_file))
            ledger = json.loads(pins.read_text(encoding="utf-8"))
            self.assertEqual(
                ledger["packages"]["misp"]["formula_sha256"],
                hashlib.sha256(formula_file.read_bytes()).hexdigest(),
            )
            registry = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(registry["packages"]["misp"]["version"], "3.1.0")

    def test_misp_release_update_fails_closed_when_gitlink_missing(self):
        # A partial release tree must never save only the main archive bump
        # with stale submodule resources.
        new_digest = "d" * 64
        gitmodules_text = (
            '[submodule "app/Lib/cakephp"]\n'
            "\tpath = app/Lib/cakephp\n"
            "\turl = https://github.com/MISP/sachertortephp.git\n"
            '[submodule "app/files/taxonomies"]\n'
            "\tpath = app/files/taxonomies\n"
            "\turl = https://github.com/MISP/misp-taxonomies.git\n"
        )
        gitmodules_payload = {
            "encoding": "base64",
            "content": base64.b64encode(gitmodules_text.encode("utf-8")).decode(
                "ascii"
            ),
        }
        tree_payload = {
            "sha": "f" * 40,
            "truncated": False,
            "tree": [
                {
                    "path": "app/files/taxonomies",
                    "mode": "160000",
                    "type": "commit",
                    "sha": MISP_OLD_TAXONOMIES_GITLINK,
                },
            ],
        }

        def fake_fetch(url, token=None):
            if url.endswith("/contents/.gitmodules?ref=v3.1.0"):
                return gitmodules_payload
            if url.endswith("/git/trees/v3.1.0?recursive=1"):
                return tree_payload
            raise AssertionError(f"unexpected fetch: {url}")

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "misp.rb", SAMPLE_MISP_FORMULA)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v3.1.0", "assets": []},
                ),
                patch("update_formulae.fetch_json", side_effect=fake_fetch),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "MISP/MISP", dry_run=False
                )
            self.assertFalse(changed)
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"), SAMPLE_MISP_FORMULA
            )

    def test_bundle_version_parser_picks_newest_livecheck_tag(self):
        data = {
            "results": [
                {"name": "latest"},
                {"name": "v4.23.0"},
                {"name": "v4.24.1"},
                {"name": "4.24.0"},
                {"name": "not-a-version"},
            ]
        }
        self.assertEqual(
            update_formulae._bundle_version_from_livecheck_json(data), "4.24.1"
        )
        self.assertIsNone(update_formulae._bundle_version_from_livecheck_json({}))
        self.assertIsNone(
            update_formulae._bundle_version_from_livecheck_json({"results": []})
        )

    def test_update_bundle_release_formula_rewrites_vendor_url_and_sha(self):
        # Regression for stremio-service: the GitHub release updater can
        # only rewrite github.com tag-archive URLs, so the dl.strem.io
        # bundle URL never advanced. The bundle strategy must select
        # the newest livecheck version, substitute it into the vendor
        # URL, and hash the published bundle (without sending the
        # GitHub token to the vendor host).
        new_digest = "d" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stremio-service.rb", SAMPLE_BUNDLE_FORMULA
            )
            with (
                patch(
                    "update_formulae.fetch_json",
                    return_value={
                        "results": [
                            {"name": "latest"},
                            {"name": "v4.24.0"},
                            {"name": "v4.23.0"},
                        ]
                    },
                ) as fetch,
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ) as download,
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                'url "https://dl.strem.io/server/v4.24.0/desktop/server.js"',
                updated,
            )
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("v4.23.0/desktop/server.js", updated)
            fetch.assert_called_once_with(
                "https://hub.docker.com/v2/repositories/stremio/server/tags?page_size=100"
            )
            download.assert_called_once_with(
                "https://dl.strem.io/server/v4.24.0/desktop/server.js"
            )

    def test_update_bundle_release_formula_no_advance_leaves_unchanged(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stremio-service.rb", SAMPLE_BUNDLE_FORMULA
            )
            with (
                patch(
                    "update_formulae.fetch_json",
                    return_value={"results": [{"name": "v4.23.0"}]},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                ) as download,
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertFalse(changed)
            download.assert_not_called()
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"), SAMPLE_BUNDLE_FORMULA
            )

    def test_update_bundle_release_formula_explicit_tag_wins(self):
        new_digest = "e" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stremio-service.rb", SAMPLE_BUNDLE_FORMULA
            )
            with (
                patch("update_formulae.fetch_json") as fetch,
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), tag="v4.25.0", dry_run=False, base_dir=tmpdir
                )
            self.assertTrue(changed)
            fetch.assert_not_called()
            self.assertIn(
                "https://dl.strem.io/server/v4.25.0/desktop/server.js",
                formula_file.read_text(encoding="utf-8"),
            )

    def test_update_bundle_release_formula_resolves_mojang_release_artifact(self):
        # Mojang's server.jar URL is content-addressed by SHA1 and does
        # not embed the release version, so the bundle updater must
        # resolve latest.release -> version metadata -> downloads.server
        # .url and rewrite url/version/sha256 together.
        manifest_url = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
        new_sha1 = "a" * 40
        new_url = f"https://piston-data.mojang.com/v1/objects/{new_sha1}/server.jar"
        metadata_url = (
            f"https://piston-meta.mojang.com/v1/packages/{'b' * 40}/26.5.json"
        )
        manifest = {
            "latest": {"release": "26.5", "snapshot": "26.5.1-rc-1"},
            "versions": [
                {
                    "id": "26.4",
                    "url": "https://piston-meta.mojang.com/v1/packages/"
                    f"{'c' * 40}/26.4.json",
                },
                {"id": "26.5", "url": metadata_url},
            ],
        }
        metadata = {
            "downloads": {"server": {"url": new_url, "sha1": new_sha1, "size": 12345}}
        }
        new_digest = "d" * 64

        def fake_fetch(url, token=None):
            if url == manifest_url:
                return manifest
            if url == metadata_url:
                return metadata
            raise AssertionError(f"unexpected fetch: {url}")

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "minecraft-server.rb", SAMPLE_MOJANG_FORMULA
            )
            with (
                patch("update_formulae.fetch_json", side_effect=fake_fetch) as fetch,
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ) as download,
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn('version "26.5"', updated)
            self.assertIn(f'url "{new_url}"', updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("61082a6d523bb729ae1e775a0c3c74bdee576c27", updated)
            self.assertNotIn(
                "1b7108022d738aa558ae4834cc361f9fc0082f63b9d4962f21b191866e62465d",
                updated,
            )
            self.assertEqual(
                [call.args for call in fetch.call_args_list],
                [(manifest_url,), (metadata_url,)],
            )
            download.assert_called_once_with(
                new_url,
                expected_sha1=new_sha1,
                expected_size=12345,
            )

    def test_update_bundle_release_formula_mojang_rejects_mismatched_download(self):
        # CodeRabbit PR #268/#269/#271/#286/#291: the URL object id and
        # metadata SHA-1 must agree with each other AND with the actual
        # response bytes/size. Reject before rewriting the formula so a
        # later retry can still repair the pin.
        import urllib.request

        manifest_url = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
        metadata_url = (
            f"https://piston-meta.mojang.com/v1/packages/{'b' * 40}/26.5.json"
        )
        body = b"wrong but internally consistent response bytes\n"

        class FakeResponse:
            def __init__(self, payload, content_length):
                self._payload = payload
                self._content_length = content_length
                self._sent = False

            def getheader(self, name, default=None):
                if name == "Content-Length" and self._content_length is not None:
                    return str(self._content_length)
                return default

            def read(self, _n=-1):
                if self._sent:
                    return b""
                self._sent = True
                return self._payload

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        cases = (
            (
                "sha1-mismatch",
                "a" * 40,
                len(body),
                len(body),
            ),
            (
                "size-mismatch",
                hashlib.sha1(body).hexdigest(),
                len(body),
                len(body) + 5,
            ),
            (
                "missing-content-length-sha1-mismatch",
                "a" * 40,
                len(body),
                None,
            ),
        )
        for name, expected_sha1, content_length, metadata_size in cases:
            with self.subTest(case=name):
                artifact_url = (
                    f"https://piston-data.mojang.com/v1/objects/"
                    f"{expected_sha1}/server.jar"
                )
                manifest = {
                    "latest": {"release": "26.5"},
                    "versions": [{"id": "26.5", "url": metadata_url}],
                }
                metadata = {
                    "downloads": {
                        "server": {
                            "url": artifact_url,
                            "sha1": expected_sha1,
                            "size": metadata_size,
                        }
                    }
                }

                def fake_fetch(url, token=None):
                    if url == manifest_url:
                        return manifest
                    if url == metadata_url:
                        return metadata
                    raise AssertionError(f"unexpected fetch: {url}")

                def fake_urlopen(_req, *args, **kwargs):
                    return FakeResponse(body, content_length)

                with tempfile.TemporaryDirectory() as tmpdir:
                    formula_file = self._write_formula(
                        tmpdir, "minecraft-server.rb", SAMPLE_MOJANG_FORMULA
                    )
                    with (
                        patch("update_formulae.fetch_json", side_effect=fake_fetch),
                        patch.object(
                            urllib.request, "urlopen", side_effect=fake_urlopen
                        ),
                    ):
                        changed = update_formulae.update_bundle_release_formula(
                            str(formula_file), dry_run=False, base_dir=tmpdir
                        )
                    self.assertFalse(changed)
                    self.assertEqual(
                        formula_file.read_text(encoding="utf-8"),
                        SAMPLE_MOJANG_FORMULA,
                    )

    def test_update_bundle_release_formula_mojang_no_advance_unchanged(self):
        manifest_url = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
        manifest = {
            "latest": {"release": "26.4"},
            "versions": [
                {
                    "id": "26.4",
                    "url": "https://piston-meta.mojang.com/v1/packages/"
                    f"{'c' * 40}/26.4.json",
                }
            ],
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "minecraft-server.rb", SAMPLE_MOJANG_FORMULA
            )
            with (
                patch("update_formulae.fetch_json", return_value=manifest) as fetch,
                patch(
                    "update_formulae.download_and_compute_sha256",
                ) as download,
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertFalse(changed)
            fetch.assert_called_once_with(manifest_url)
            download.assert_not_called()
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"), SAMPLE_MOJANG_FORMULA
            )

    def test_update_bundle_release_formula_mojang_refuses_unsafe_artifact(self):
        manifest_url = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
        new_sha1 = "a" * 40
        metadata_url = (
            f"https://piston-meta.mojang.com/v1/packages/{'b' * 40}/26.5.json"
        )
        manifest = {
            "latest": {"release": "26.5"},
            "versions": [{"id": "26.5", "url": metadata_url}],
        }
        unsafe_urls = (
            f"https://evil.example/v1/objects/{new_sha1}/server.jar",
            f"https://piston-data.mojang.com.evil.example/v1/objects/{new_sha1}/server.jar",
        )
        for unsafe_url in unsafe_urls:
            with self.subTest(unsafe_url=unsafe_url):
                metadata = {
                    "downloads": {"server": {"url": unsafe_url, "sha1": new_sha1}}
                }

                def fake_fetch(url, token=None):
                    if url == manifest_url:
                        return manifest
                    if url == metadata_url:
                        return metadata
                    raise AssertionError(f"unexpected fetch: {url}")

                with tempfile.TemporaryDirectory() as tmpdir:
                    formula_file = self._write_formula(
                        tmpdir, "minecraft-server.rb", SAMPLE_MOJANG_FORMULA
                    )
                    with (
                        patch("update_formulae.fetch_json", side_effect=fake_fetch),
                        patch(
                            "update_formulae.download_and_compute_sha256",
                        ) as download,
                    ):
                        changed = update_formulae.update_bundle_release_formula(
                            str(formula_file), dry_run=False, base_dir=tmpdir
                        )
                    self.assertFalse(changed)
                    download.assert_not_called()
                    self.assertEqual(
                        formula_file.read_text(encoding="utf-8"),
                        SAMPLE_MOJANG_FORMULA,
                    )

    def test_update_bundle_release_formula_mojang_refuses_sha1_mismatch(self):
        manifest_url = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
        new_sha1 = "a" * 40
        artifact_url = (
            f"https://piston-data.mojang.com/v1/objects/{new_sha1}/server.jar"
        )
        metadata_url = (
            f"https://piston-meta.mojang.com/v1/packages/{'b' * 40}/26.5.json"
        )
        manifest = {
            "latest": {"release": "26.5"},
            "versions": [{"id": "26.5", "url": metadata_url}],
        }
        metadata = {"downloads": {"server": {"url": artifact_url, "sha1": "f" * 40}}}

        def fake_fetch(url, token=None):
            if url == manifest_url:
                return manifest
            if url == metadata_url:
                return metadata
            raise AssertionError(f"unexpected fetch: {url}")

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "minecraft-server.rb", SAMPLE_MOJANG_FORMULA
            )
            with (
                patch("update_formulae.fetch_json", side_effect=fake_fetch),
                patch(
                    "update_formulae.download_and_compute_sha256",
                ) as download,
            ):
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertFalse(changed)
            download.assert_not_called()
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"), SAMPLE_MOJANG_FORMULA
            )

    def test_update_upstream_release_formula_updates_xiph_tarball(self):
        # Icecast's source URL is downloads.xiph.org, not a GitHub
        # archive. A targeted release update must refresh that URL
        # and its paired sha256 from the new tag (regression: the
        # URL was never matched, so the update falsely reported
        # "No changes needed"). The GitHub archive and Xiph tarball
        # digests differ per URL (side_effect routes by URL); the
        # updated Xiph pair must carry the Xiph digest, proving the
        # rewrite used the Xiph download and not the GitHub one.
        sample_icecast = """class Icecast < Formula
  homepage "https://icecast.org/"
  url "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz"
  sha256 "d9aa07c7429aec19d950ff6fd425c371f77158cd34ff220fc191b2c186c67c7a"
  license "GPL-2.0-only"
end
"""
        github_sha = "f" * 64
        xiph_sha = "e" * 64
        assert github_sha != xiph_sha

        def _sha_for_url(url, token=None):
            if update_formulae.is_xiph_tarball_url(url):
                return xiph_sha
            return github_sha

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "icecast.rb", sample_icecast)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "2.6.0"},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=_sha_for_url,
                ) as mock_sha,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "xiph/icecast-server", dry_run=False
                )
            mock_sha.assert_any_call(
                "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz"
            )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("icecast-2.6.0.tar.gz", updated)
            self.assertIn(
                f'url "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz"\n'
                f'  sha256 "{xiph_sha}"',
                updated,
            )
            self.assertNotIn(github_sha, updated)
            self.assertNotIn("2.5.0", updated)

    def test_update_upstream_release_formula_syncs_xiph_registry_version(self):
        # CodeRabbit PR #197: an Icecast bump rewrites only the Xiph
        # tarball URL + sha256; the standalone registry sync must
        # follow that validated URL's version so the shadow build asks
        # for 2.6.0 instead of the stale 2.5.0.
        sample_icecast = """class Icecast < Formula
  homepage "https://icecast.org/"
  url "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz"
  sha256 "d9aa07c7429aec19d950ff6fd425c371f77158cd34ff220fc191b2c186c67c7a"
  license "GPL-2.0-only"
end
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "icecast.rb", sample_icecast)
            packages_file = Path(tmpdir) / "packages.json"
            packages_file.write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "packages": {
                            "icecast": {"formula": "icecast", "version": "2.5.0"},
                            "other": {"formula": "other", "version": "9.9.9"},
                        },
                    },
                    indent=2,
                )
                + "\n",
                encoding="utf-8",
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "2.6.0"},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value="e" * 64,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "xiph/icecast-server", dry_run=False
                )
                update_formulae.sync_packages_entry(
                    str(packages_file), str(formula_file)
                )
            self.assertTrue(changed)
            updated = json.loads(packages_file.read_text(encoding="utf-8"))
            self.assertEqual(updated["packages"]["icecast"]["version"], "2.6.0")
            self.assertEqual(updated["packages"]["other"]["version"], "9.9.9")

    def test_is_xiph_tarball_url_accepts_only_exact_xiph_host(self):
        # CodeQL py/incomplete-url-substring-sanitization: substring
        # containment of "https://downloads.xiph.org/" anywhere in a
        # URL must not qualify it as a Xiph tarball URL. Only an exact
        # scheme + hostname + expected tarball path shape does.
        accepted = (
            "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz",
        )
        rejected = (
            # substring in the path of an attacker's host
            "https://evil.example/https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            # userinfo trick: real host is evil.example
            "https://downloads.xiph.org@evil.example/releases/icecast/icecast-2.5.0.tar.gz",
            # lookalike suffix/prefix hosts
            "https://downloads.xiph.org.evil.example/releases/icecast/icecast-2.5.0.tar.gz",
            "https://evil-downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.orgevil/releases/icecast/icecast-2.5.0.tar.gz",
            # plain http, port, credentials, query, fragment
            "http://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org:8443/releases/icecast/icecast-2.5.0.tar.gz",
            "https://user:pass@downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz?next=evil",
            "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz#frag",
            # unexpected path shapes on the real host
            "https://downloads.xiph.org/releases/icecast/../icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz/extra",
            "https://downloads.xiph.org/releases/icecast/icecast-evil.tar.gz",
            "https://downloads.xiph.org/other/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org/releases/icecast/",
            # not even a URL
            "downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "",
        )
        for url in accepted:
            self.assertTrue(
                update_formulae.is_xiph_tarball_url(url), f"should accept: {url}"
            )
        for url in rejected:
            self.assertFalse(
                update_formulae.is_xiph_tarball_url(url), f"should reject: {url}"
            )

    def test_update_upstream_release_formula_rejects_lookalike_xiph_url(self):
        # Regression (CodeQL py/incomplete-url-substring-sanitization):
        # a formula whose source URL merely *contains* the Xiph prefix
        # as a substring (userinfo trick, evil host, or substring in
        # the path) must not enter the Xiph path: no Xiph download is
        # attempted for it and the update fails explicitly without
        # rewriting the URL.
        evil_urls = (
            "https://downloads.xiph.org@evil.example/releases/icecast/icecast-2.5.0.tar.gz",
            "https://downloads.xiph.org.evil.example/releases/icecast/icecast-2.5.0.tar.gz",
            "https://evil.example/https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
            "http://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz",
        )
        for evil_url in evil_urls:
            sample_evil = f"""class Evil < Formula
  homepage "https://evil.example/"
  url "{evil_url}"
  sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  license "GPL-2.0-only"
end
"""
            with tempfile.TemporaryDirectory() as tmpdir:
                formula_file = self._write_formula(tmpdir, "evil.rb", sample_evil)
                with (
                    patch(
                        "update_formulae.get_latest_release",
                        return_value={"tag_name": "2.6.0"},
                    ),
                    patch(
                        "update_formulae.download_and_compute_sha256",
                        return_value="c" * 64,
                    ) as mock_sha,
                ):
                    changed = update_formulae.update_upstream_release_formula(
                        str(formula_file), "xiph/icecast-server", dry_run=False
                    )
                # Only the always-computed GitHub tarball download may
                # run; the Xiph URL must never be derived/followed.
                mock_sha.assert_called_once_with(
                    "https://github.com/xiph/icecast-server/archive/refs/tags/2.6.0.tar.gz",
                    None,
                )
                self.assertFalse(changed)
                updated = formula_file.read_text(encoding="utf-8")
                self.assertEqual(updated, sample_evil)

    def test_update_upstream_release_formula_mixed_lookalike_and_real_url(self):
        # A lookalike url+sha pair earlier in the file must not steal
        # the one Xiph rewrite from the real exact-host pair. Digests
        # differ per URL (side_effect routes by URL); the rewritten
        # Xiph pair must carry the Xiph digest, proving the replacer
        # did not write the GitHub digest into the Xiph slot.
        sample_mixed = """class Mixed < Formula
  homepage "https://example.com/mixed"
  url "https://downloads.xiph.org@evil.example/releases/icecast/icecast-2.5.0.tar.gz"
  sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  url "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz"
  sha256 "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  license "GPL-2.0-only"
end
"""
        github_sha = "c" * 64
        xiph_sha = "d" * 64
        assert github_sha != xiph_sha

        def _sha_for_url(url, token=None):
            if update_formulae.is_xiph_tarball_url(url):
                return xiph_sha
            return github_sha

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "mixed.rb", sample_mixed)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "2.6.0"},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=_sha_for_url,
                ) as mock_sha,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "xiph/icecast-server", dry_run=False
                )
            mock_sha.assert_any_call(
                "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz"
            )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                'url "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz"\n'
                f'  sha256 "{xiph_sha}"',
                updated,
            )
            self.assertNotIn(github_sha, updated)
            # The lookalike pair is untouched.
            self.assertIn(
                'url "https://downloads.xiph.org@evil.example/releases/icecast/icecast-2.5.0.tar.gz"',
                updated,
            )
            self.assertIn('sha256 "' + "a" * 64 + '"', updated)

    def test_update_upstream_release_formula_unmatched_url_fails_explicitly(self):
        # A formula whose source URL matches neither the GitHub
        # tag-archive nor the Xiph pattern was never checked; the
        # update must fail explicitly, not report "already at". Both
        # paths return False, so the test captures stdout and asserts
        # the explicit "URL was not checked" diagnostic is present and
        # the "already at" clean message is absent.
        sample_other = """class Other < Formula
  homepage "https://example.com/other"
  url "https://example.com/other-1.0.0.tar.gz"
  sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  license "MIT"
end
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "other.rb", sample_other)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "1.1.0"},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256", return_value="b" * 64
                ),
            ):
                with patch("sys.stdout", new_callable=io.StringIO) as captured:
                    changed = update_formulae.update_upstream_release_formula(
                        str(formula_file), "example/other", dry_run=False
                    )
            self.assertFalse(changed)
            output = captured.getvalue()
            self.assertIn("the formula URL was not checked", output)
            self.assertNotIn("already at", output)

    def test_config_excludes_autoupdate_false_packages(self):
        # CodeRabbit PR #254: tryton tracks the develop branch for
        # check_upstreams change detection but must not be scheduled
        # through the generic GitHub commit-archive updater (it would
        # pair the PyPI sdist url with a GitHub archive sha256).
        config = update_formulae.load_config_from_ledger()
        self.assertNotIn("tryton", config)
        pins = json.loads(
            (
                Path(__file__).resolve().parent.parent
                / ".github"
                / "upstream-pins.json"
            ).read_text(encoding="utf-8")
        )
        self.assertEqual(pins["packages"]["tryton"]["track"], "commit")
        self.assertEqual(pins["packages"]["tryton"]["branch"], "develop")
        self.assertIs(pins["packages"]["tryton"]["autoupdate"], False)

    def test_config_empty_when_all_packages_opt_out(self):
        # An all-disabled ledger is still a successfully parsed ledger:
        # returning an empty config must not fall back to hardcoded
        # entries (which would re-enable opted-out packages).
        ledger = json.dumps(
            {"packages": {"disabled": {"autoupdate": False, "repo": "x/y"}}}
        )
        with (
            patch("update_formulae.os.path.exists", return_value=True),
            patch("builtins.open", return_value=io.StringIO(ledger)),
        ):
            config = update_formulae.load_config_from_ledger()
        self.assertEqual(config, {})

    def test_update_upstream_commit_formula_refuses_non_github_archive_url(self):
        # A PyPI sdist formula has no GitHub commit-archive url to
        # replace; rewriting only its first sha256 would leave url and
        # checksum describing different archives.
        sha = "98e9870a8efb96f1a7f026764ccd6309f1fde465"
        pypi_formula = """class Tryton < Formula
  url "https://files.pythonhosted.org/packages/ab/ee/8020e85fd1cf695e9aac4b7d66fbe504ca2ff0ac23bbf819c5af1cba4186/trytond-8.2.5.tar.gz"
  sha256 "6e7f9fbe8745bc51c9de66d397a2abb346457152c9df1596e79f61aa32e4d704"
  license "GPL-3.0-or-later"
end
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "tryton.rb", pypi_formula)
            commit = _commit_payload(sha, "2026-11-26T08:46:36Z")
            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "tryton/trytond",
                    branch="develop",
                    commit_sha=sha,
                    sha256_digest="a" * 64,
                    dry_run=False,
                )
            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), pypi_formula)

    def test_update_upstream_release_formula_mantisbt_release_tag(self):
        # MantisBT tags are release-<version> (no GitHub Release
        # objects) and brew derives the version from the tag URL (an
        # explicit version line is audit-redundant), so the bump must
        # strip the release- prefix via _release_version (which
        # sync_packages_entry relies on to derive the version) and
        # advance url and checksum together.
        new_tag = "release-2.29.1"
        new_digest = "c" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "mantisbt.rb", SAMPLE_MANTISBT_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": new_tag, "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "mantisbt/mantisbt", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(f"/tags/{new_tag}.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("2.29.0", updated)
            self.assertEqual(update_formulae._url_derived_version(updated), "2.29.1")
        self.assertEqual(update_formulae._release_version(new_tag), "2.29.1")

    def test_update_upstream_release_formula_tag_only_fallback(self):
        # CodeRabbit PR #250: mantisbt/mantisbt publishes release-*
        # tags with no Release objects, so /releases/latest 404s and
        # a targeted autobump would record no change. The updater must
        # fall back to the tags API (the same source the formula
        # livecheck tracks) and record the discovered tag as an
        # update. urllib raises HTTPError (code 404) for the 404.
        import urllib.error

        new_tag = "release-2.29.1"
        new_digest = "d" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "mantisbt.rb", SAMPLE_MANTISBT_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    side_effect=urllib.error.HTTPError(
                        "https://api.github.com/repos/mantisbt/mantisbt/releases/latest",
                        404,
                        "Not Found",
                        {},
                        None,
                    ),
                ),
                patch(
                    "update_formulae.get_repo_tags",
                    return_value=[
                        {"name": new_tag},
                        {"name": "release-2.29.0"},
                    ],
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "mantisbt/mantisbt", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(f"/tags/{new_tag}.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)
            self.assertNotIn("2.29.0", updated)
            self.assertEqual(update_formulae._url_derived_version(updated), "2.29.1")

    def test_update_upstream_release_formula_tag_only_fallback_picks_newest(self):
        # Tags-API order is newest-first but not contractual; the
        # fallback must order numeric tags itself so an unsorted page
        # still selects the newest tag.
        import urllib.error

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "mantisbt.rb", SAMPLE_MANTISBT_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    side_effect=urllib.error.HTTPError(
                        "https://api.github.com/repos/mantisbt/mantisbt/releases/latest",
                        404,
                        "Not Found",
                        {},
                        None,
                    ),
                ),
                patch(
                    "update_formulae.get_repo_tags",
                    return_value=[
                        {"name": "release-2.28.0"},
                        {"name": "release-2.30.0"},
                        {"name": "release-2.29.1"},
                    ],
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value="e" * 64,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "mantisbt/mantisbt", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/release-2.30.0.tar.gz", updated)

    def test_get_repo_tags_paginates_to_find_newer_tag_beyond_page_one(self):
        # CodeRabbit PR #264: the tags endpoint has no sort contract; a
        # newer tag can be on page 2 after a full first page of 100 older
        # tags. Reading only page 1 selected the older tag and the
        # downgrade guard skipped a valid update.
        page_one = [{"name": f"release-1.{i}.0"} for i in range(100)]
        page_two = [{"name": "release-2.30.0"}, {"name": "release-2.29.0"}]
        calls = []

        def fake_fetch(url, token=None):
            calls.append(url)
            page = int(url.rsplit("page=", 1)[1])
            if page == 1:
                return page_one
            if page == 2:
                return page_two
            raise AssertionError(f"unexpected tags page: {url}")

        with patch("update_formulae.fetch_json", side_effect=fake_fetch):
            resolved = update_formulae.resolve_tag_release("mantisbt/mantisbt")
        self.assertEqual(resolved, "release-2.30.0")
        self.assertTrue(calls[0].endswith("?per_page=100&page=1"), calls[0])
        self.assertTrue(calls[1].endswith("?per_page=100&page=2"), calls[1])
        self.assertEqual(len(calls), 2, calls)

    def test_get_repo_tags_respects_documented_page_limit(self):
        calls = []

        def fake_fetch(url, token=None):
            calls.append(url)
            return [{"name": f"t{i}"} for i in range(2)]

        with patch("update_formulae.fetch_json", side_effect=fake_fetch):
            tags = update_formulae.get_repo_tags(
                "example/repo", per_page=2, max_pages=2
            )
        self.assertEqual(len(calls), 2, calls)
        self.assertEqual(len(tags), 4)
        self.assertIn("page=1", calls[0])
        self.assertIn("page=2", calls[1])

    def test_update_upstream_release_formula_tag_only_no_tags_means_no_change(self):
        # A tag-only upstream with no tags at all still records no
        # change (and must not download anything).
        import urllib.error

        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "mantisbt.rb", SAMPLE_MANTISBT_FORMULA
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    side_effect=urllib.error.HTTPError(
                        "https://api.github.com/repos/mantisbt/mantisbt/releases/latest",
                        404,
                        "Not Found",
                        {},
                        None,
                    ),
                ),
                patch("update_formulae.get_repo_tags", return_value=[]),
                patch(
                    "update_formulae.download_and_compute_sha256",
                ) as mock_download,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "mantisbt/mantisbt", dry_run=False
                )
            self.assertFalse(changed)
            mock_download.assert_not_called()
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"),
                SAMPLE_MANTISBT_FORMULA,
            )

    def test_update_upstream_commit_formula_uses_monotonic_version(self):
        sha = "98e9870a8efb96f1a7f026764ccd6309f1fde465"
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", SAMPLE_COMMIT_FORMULA
            )
            commit = _commit_payload(sha, "2026-11-26T08:46:36Z")

            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    commit_sha=sha,
                    sha256_digest="a" * 64,
                    dry_run=False,
                )

            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn('version "0.33.1.20261126084636-git98e9870"', updated)
            self.assertIn(f"/archive/{sha}.tar.gz", updated)
            self.assertIn(f'sha256 "{"a" * 64}"', updated)

    def test_update_upstream_commit_formula_preserves_resource_archive(self):
        sha = "fc4a64c6b1f991ec0e9cfb7eeb6cb47ca5a8b32b"
        resource_sha = "3cf03257f219afbe7334045ff7c6a06ac68c627d"
        formula = f'''class ProjectMaya < Formula
  url "https://github.com/mw00/project-maya/archive/05cb382670ff8cd2f8eb122aecb9b4caaa89d9f0.tar.gz"
  version "1.1.84"
  sha256 "{"e" * 64}"

  resource "llama.cpp" do
    url "https://github.com/ggml-org/llama.cpp/archive/{resource_sha}.tar.gz"
    sha256 "{"c" * 64}"
  end
end
'''
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "project-maya.rb", formula)
            commit = _commit_payload(sha, "2026-11-29T00:58:46Z")
            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "mw00/project-maya",
                    commit_sha=sha,
                    sha256_digest="a" * 64,
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                f'url "https://github.com/mw00/project-maya/archive/{sha}.tar.gz"',
                updated,
            )
            self.assertIn(
                f'url "https://github.com/ggml-org/llama.cpp/archive/{resource_sha}.tar.gz"',
                updated,
            )
            self.assertIn(f'sha256 "{"a" * 64}"', updated)
            self.assertIn(f'sha256 "{"c" * 64}"', updated)

    def test_update_upstream_commit_formula_uses_branch_head(self):
        sha = "0123456789abcdef0123456789abcdef01234567"
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", SAMPLE_COMMIT_FORMULA
            )
            commit = _commit_payload(sha, "2026-11-27T10:11:12Z")

            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    sha256_digest="b" * 64,
                    dry_run=False,
                )

            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn('version "0.33.1.20261127101112-git0123456"', updated)

    def test_update_upstream_commit_formula_does_not_migrate_same_commit(self):
        sha = "aac3e4894a695fbf0db10c2de5607c9c2e6906f5"
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", SAMPLE_COMMIT_FORMULA
            )
            original = formula_file.read_text(encoding="utf-8")
            commit = _commit_payload(sha, "2026-11-05T12:00:00Z")

            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    commit_sha=sha,
                    sha256_digest="e" * 64,
                    dry_run=False,
                )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_update_upstream_commit_formula_skips_older_commit(self):
        sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        older_formula = SAMPLE_COMMIT_FORMULA.replace(
            'version "0.33.1-gitaac3e48"',
            'version "0.33.1.20261126084636-git98e9870"',
        )
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", older_formula
            )
            original = formula_file.read_text(encoding="utf-8")
            commit = _commit_payload(sha, "2026-11-25T23:59:59Z")

            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    commit_sha=sha,
                    sha256_digest="c" * 64,
                    dry_run=False,
                )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_update_upstream_commit_formula_skips_same_timestamp_lower_sha(self):
        sha = "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        newer_formula = SAMPLE_COMMIT_FORMULA.replace(
            'version "0.33.1-gitaac3e48"',
            'version "0.33.1.20261126084636-git98e9870"',
        )
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", newer_formula
            )
            original = formula_file.read_text(encoding="utf-8")
            commit = _commit_payload(sha, "2026-11-26T08:46:36Z")

            with patch("update_formulae.get_commit", return_value=commit):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    commit_sha=sha,
                    sha256_digest="d" * 64,
                    dry_run=False,
                )

            self.assertFalse(changed)
            self.assertEqual(formula_file.read_text(encoding="utf-8"), original)

    def test_commit_version_ordering(self):
        self.assertTrue(
            update_formulae._is_monotonic_bump(
                "0.33.1.20261126084636-git98e9870", "0.33.1-gitaac3e48"
            )
        )
        self.assertTrue(
            update_formulae._is_monotonic_bump(
                "0.33.1.20261127000000-git0000000",
                "0.33.1.20261126084636-git98e9870",
            )
        )
        self.assertFalse(
            update_formulae._is_monotonic_bump(
                "0.33.1.20261126084636-git98e9870",
                "0.33.1.20261126084636-git98e9870",
            )
        )
        self.assertFalse(
            update_formulae._is_monotonic_bump(
                "0.33.1.20261125000000-gitfffffff",
                "0.33.1.20261126084636-git98e9870",
            )
        )
        self.assertFalse(
            update_formulae._is_monotonic_bump(
                "0.33.1.20261105000000-gitaac3e48",
                "0.33.1-gitaac3e48",
            )
        )

    def test_update_bundle_release_formula_refuses_path_outside_base(self):
        # S8707: a formula path escaping --formula-dir (or a symlink
        # target outside it) must be refused untouched.
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "stremio-service.rb", SAMPLE_BUNDLE_FORMULA
            )
            other = Path(tmpdir) / "elsewhere"
            other.mkdir()
            changed = update_formulae.update_bundle_release_formula(
                str(formula_file), dry_run=False, base_dir=str(other)
            )
            self.assertFalse(changed)
            self.assertEqual(
                formula_file.read_text(encoding="utf-8"), SAMPLE_BUNDLE_FORMULA
            )

    def test_update_bundle_release_formula_rejects_unlisted_livecheck_host(self):
        # The livecheck URL comes from formula content: only https
        # listings on allowlisted registries may be fetched (SSRF guard).
        formula = SAMPLE_BUNDLE_FORMULA.replace(
            "https://hub.docker.com/v2/repositories/stremio/server/tags?page_size=100",
            "https://example.com/tags.json",
        )
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "stremio-service.rb", formula)
            with patch("update_formulae.fetch_json") as fetch:
                changed = update_formulae.update_bundle_release_formula(
                    str(formula_file), dry_run=False, base_dir=tmpdir
                )
            self.assertFalse(changed)
            fetch.assert_not_called()
            self.assertEqual(formula_file.read_text(encoding="utf-8"), formula)

    def test_bundle_network_helpers_use_explicit_timeouts(self):
        # CodeRabbit PR #229 (69E3): both bundle network operations
        # must bound their urlopen calls so a stalled response cannot
        # block the CLI indefinitely.
        import urllib.request

        class _Resp:
            def __init__(self, body: bytes):
                self._body = body
                self._sent = False

            def getheader(self, _name, _default=None):
                return None

            def read(self, _n=-1):
                if self._sent:
                    return b""
                self._sent = True
                return self._body

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        cases = (
            (update_formulae.fetch_json, b"{}"),
            (update_formulae.download_and_compute_sha256, b""),
        )
        for helper, body in cases:
            seen = {}

            def fake_urlopen(req, *args, **kwargs):
                seen.update(kwargs)
                return _Resp(body)

            with (
                patch.object(urllib.request, "urlopen", side_effect=fake_urlopen),
                patch.object(json, "loads", return_value={}),
            ):
                helper("https://example.com/x")
            self.assertEqual(
                seen.get("timeout"),
                update_formulae._BUNDLE_NETWORK_TIMEOUT,
                f"{helper.__name__} must pass an explicit timeout to urlopen",
            )

    def test_download_rejects_truncated_body(self):
        # CodeRabbit PR #229 (69FD): a premature EOF must raise before
        # the bundle checksum is written, so the no-advance guard can
        # still repair the formula on retry.
        import urllib.request

        class _TruncatedResp:
            def getheader(self, name, default=None):
                if name == "Content-Length":
                    return "10"
                return default

            def read(self, _n=-1):
                return b""

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        def fake_urlopen(req, *args, **kwargs):
            return _TruncatedResp()

        with patch.object(urllib.request, "urlopen", side_effect=fake_urlopen):
            with self.assertRaises(ValueError):
                update_formulae.download_and_compute_sha256("https://example.com/x")

    def test_download_accepts_complete_body(self):
        # The Content-Length guard must not reject a body whose byte
        # count matches the advertised length.
        import hashlib
        import urllib.request

        body = b"abc"

        class _CompleteResp:
            def getheader(self, name, default=None):
                if name == "Content-Length":
                    return str(len(body))
                return default

            def __init__(self):
                self._sent = False

            def read(self, _n=-1):
                if self._sent:
                    return b""
                self._sent = True
                return body

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        def fake_urlopen(req, *args, **kwargs):
            return _CompleteResp()

        with patch.object(urllib.request, "urlopen", side_effect=fake_urlopen):
            digest = update_formulae.download_and_compute_sha256(
                "https://example.com/x"
            )
        self.assertEqual(digest, hashlib.sha256(body).hexdigest())

    def test_download_verifies_expected_sha1_and_size(self):
        # Both SHA-1 and SHA-256 are computed from the same response
        # stream; Mojang metadata SHA-1/size mismatches raise before a
        # checksum can be returned or pinned.
        import urllib.request

        class _Resp:
            def getheader(self, _name, _default=None):
                return None

            def __init__(self, payload):
                self._payload = payload
                self._sent = False

            def read(self, _n=-1):
                if self._sent:
                    return b""
                self._sent = True
                return self._payload

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        body = b"authentic mojang server bytes"
        good_sha1 = hashlib.sha1(body).hexdigest()
        with patch.object(urllib.request, "urlopen", return_value=_Resp(body)):
            digest = update_formulae.download_and_compute_sha256(
                "https://example.com/server.jar",
                expected_sha1=good_sha1,
                expected_size=len(body),
            )
        self.assertEqual(digest, hashlib.sha256(body).hexdigest())

        with patch.object(urllib.request, "urlopen", return_value=_Resp(body)):
            with self.assertRaises(ValueError):
                update_formulae.download_and_compute_sha256(
                    "https://example.com/server.jar",
                    expected_sha1="0" * 40,
                    expected_size=len(body),
                )

        with patch.object(urllib.request, "urlopen", return_value=_Resp(body)):
            with self.assertRaises(ValueError):
                update_formulae.download_and_compute_sha256(
                    "https://example.com/server.jar",
                    expected_sha1=good_sha1,
                    expected_size=len(body) + 1,
                )


class TestSyncPackagesEntry(unittest.TestCase):
    """pkg/packages.json version sync on formula bumps (CodeRabbit PR #170)."""

    def _write_formula(self, tmpdir: str, name: str, content: str) -> Path:
        formula_file = Path(tmpdir) / name
        formula_file.write_text(content, encoding="utf-8")
        return formula_file

    def _write(
        self, td: Path, formula_text: str, registry_version: str
    ) -> tuple[Path, Path]:
        formula = td / "mcaptcha.rb"
        formula.write_text(formula_text, encoding="utf-8")
        packages = td / "packages.json"
        packages.write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "packages": {
                        "mcaptcha": {
                            "formula": "mcaptcha",
                            "version": registry_version,
                        },
                        "other": {"formula": "other", "version": "9.9.9"},
                    },
                },
                indent=2,
            )
            + "\n",
            encoding="utf-8",
        )
        return formula, packages

    def test_syncs_registry_version_from_explicit_formula_version(self):
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                'class Mcaptcha < Formula\n  version "0.2.0.20260101000000-gitabc1234"\nend\n',
                "0.1.0.20251007083441-gitb215a41",
            )
            update_formulae.sync_packages_entry(str(packages), str(formula))
            data = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(
                data["packages"]["mcaptcha"]["version"],
                "0.2.0.20260101000000-gitabc1234",
            )
            self.assertEqual(data["packages"]["other"]["version"], "9.9.9")

    def test_formula_outside_packages_root_is_not_synced(self):
        # S8707 regression: a CLI-supplied formula path (--formula-dir)
        # that resolves outside the tap root anchored by packages.json
        # must be refused, not opened and synced into the registry.
        with (
            tempfile.TemporaryDirectory() as td,
            tempfile.TemporaryDirectory() as outside,
        ):
            _, packages = self._write(
                Path(td),
                'class Mcaptcha < Formula\n  version "0.1.0"\nend\n',
                "0.1.0.20251007083441-gitb215a41",
            )
            outside_formula = Path(outside) / "mcaptcha.rb"
            outside_formula.write_text(
                'class Mcaptcha < Formula\n  version "9.9.9"\nend\n',
                encoding="utf-8",
            )
            before = packages.read_text(encoding="utf-8")
            update_formulae.sync_packages_entry(str(packages), str(outside_formula))
            self.assertEqual(packages.read_text(encoding="utf-8"), before)

    def test_syncs_registry_version_from_github_release_url(self):
        # Peergos regression (PR #178): the formula has no explicit
        # version; its version is derived from the GitHub release-asset
        # jar URL (releases/download/v<version>/...), so a release bump
        # that only rewrites that URL must still sync the registry.
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Peergos < Formula\n"
                '  url "https://github.com/Peergos/web-ui/releases/download/'
                'v1.47.0/Peergos.jar"\n'
                '  sha256 "35be6854eac1282b9e057967b45c6eff44ddeb1e1ec0cd508fc566e49efe5bb4"\n'
                "end\n",
                "1.46.0",
            )
            update_formulae.sync_packages_entry(str(packages), str(formula))
            data = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(data["packages"]["mcaptcha"]["version"], "1.47.0")

    def test_syncs_registry_version_from_github_tag_archive_url(self):
        # CodeRabbit PR #179: URL-only formulae (fider) have no explicit
        # version line and the upstream-release updater only rewrites the
        # tag-archive URL + sha256, so the registry version must be
        # derived from the GitHub tag in the URL (leading v stripped).
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Mcaptcha < Formula\n"
                '  url "https://github.com/getfider/fider/archive/refs/tags/v0.43.0.tar.gz"\n'
                '  sha256 "abc"\n'
                "end\n",
                "0.42.0",
            )
            update_formulae.sync_packages_entry(str(packages), str(formula))
            data = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(data["packages"]["mcaptcha"]["version"], "0.43.0")
            self.assertEqual(data["packages"]["other"]["version"], "9.9.9")

    def test_syncs_registry_version_from_unprefixed_tag_and_download_url(self):
        cases = [
            (
                'url "https://github.com/LemmyNet/lemmy/archive/refs/tags/0.19.23.tar.gz"',
                "0.19.23",
            ),
            (
                'url "https://github.com/mrsirg97-rgb/libosmos/releases/download/v0.22.0/osmos-0.22.0.tar.gz"',
                "0.22.0",
            ),
        ]
        for url_line, expected in cases:
            with self.subTest(url_line=url_line), tempfile.TemporaryDirectory() as td:
                formula, packages = self._write(
                    Path(td),
                    f"class Mcaptcha < Formula\n  {url_line}\nend\n",
                    "0.42.0",
                )
                update_formulae.sync_packages_entry(str(packages), str(formula))
                data = json.loads(packages.read_text(encoding="utf-8"))
                self.assertEqual(data["packages"]["mcaptcha"]["version"], expected)

    def test_explicit_version_wins_over_url_tag(self):
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Mcaptcha < Formula\n"
                '  url "https://github.com/getfider/fider/archive/refs/tags/v0.43.0.tar.gz"\n'
                '  version "9.9.9-explicit"\n'
                "end\n",
                "0.42.0",
            )
            update_formulae.sync_packages_entry(str(packages), str(formula))
            data = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(data["packages"]["mcaptcha"]["version"], "9.9.9-explicit")

    def test_nonnumeric_github_tag_leaves_registry_unchanged(self):
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Mcaptcha < Formula\n"
                '  url "https://github.com/getfider/fider/archive/refs/tags/stable.tar.gz"\n'
                "end\n",
                "0.42.0",
            )
            before = packages.read_text(encoding="utf-8")
            update_formulae.sync_packages_entry(str(packages), str(formula))
            self.assertEqual(packages.read_text(encoding="utf-8"), before)

    def test_no_explicit_version_leaves_registry_unchanged(self):
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                'class X < Formula\n  url "https://example.com/x-1.2.3.tar.gz"\nend\n',
                "0.1.0.20251007083441-gitb215a41",
            )
            before = packages.read_text(encoding="utf-8")
            update_formulae.sync_packages_entry(str(packages), str(formula))
            self.assertEqual(packages.read_text(encoding="utf-8"), before)
            self.assertEqual(
                json.loads(before)["packages"]["mcaptcha"]["version"],
                "0.1.0.20251007083441-gitb215a41",
            )

    def test_syncs_registry_version_from_xiph_tarball_url(self):
        # CodeRabbit PR #197: a Xiph-source formula (icecast) has no
        # explicit version line and its bump rewrites only the
        # downloads.xiph.org URL + sha256, so the registry entry must
        # follow the tarball's version (or the shadow build keeps
        # requesting the stale one). A lookalike attacker-host URL
        # must never set the registry version.
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Mcaptcha < Formula\n"
                '  url "https://downloads.xiph.org/releases/icecast/icecast-2.6.0.tar.gz"\n'
                '  sha256 "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"\n'
                "end\n",
                "2.5.0",
            )
            update_formulae.sync_packages_entry(str(packages), str(formula))
            data = json.loads(packages.read_text(encoding="utf-8"))
            self.assertEqual(data["packages"]["mcaptcha"]["version"], "2.6.0")
            self.assertEqual(data["packages"]["other"]["version"], "9.9.9")
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                "class Mcaptcha < Formula\n"
                '  url "https://downloads.xiph.org@evil.example/releases/icecast/icecast-9.9.9.tar.gz"\n'
                "end\n",
                "2.5.0",
            )
            before = packages.read_text(encoding="utf-8")
            update_formulae.sync_packages_entry(str(packages), str(formula))
            self.assertEqual(packages.read_text(encoding="utf-8"), before)

    def test_matching_registry_version_is_not_rewritten(self):
        # Preservation for the S3776 helper extraction: when the first
        # matching entry already carries the formula version, the
        # registry file must be left byte-identical (no write).
        with tempfile.TemporaryDirectory() as td:
            formula, packages = self._write(
                Path(td),
                'class Mcaptcha < Formula\n  version "0.2.0"\nend\n',
                "0.2.0",
            )
            before = packages.read_text(encoding="utf-8")
            update_formulae.sync_packages_entry(str(packages), str(formula))
            self.assertEqual(packages.read_text(encoding="utf-8"), before)

    def test_gufo_and_gufo_ds41_are_wired_into_per_formula_autobump(self):
        # Issue #132: gufo tracks release tags with pin/pkg sync and
        # gufo-ds41 tracks the extension release tag plus its flake.lock
        # Gufo commit through the per-formula updater (not brew bump, which
        # does not refresh formula_sha256/pkg versions or the commit pin).
        self.assertEqual(update_formulae.CONFIG["gufo"]["type"], "upstream_release")
        self.assertTrue(update_formulae.CONFIG["gufo"].get("keep_in_all"))
        self.assertEqual(update_formulae.CONFIG["gufo-ds41"]["type"], "release_lock")
        self.assertTrue(update_formulae.CONFIG["gufo-ds41"].get("keep_in_all"))
        targets = update_formulae.select_targets("all", skip_upstream_releases=True)
        self.assertIn("gufo", targets)
        self.assertIn("gufo-ds41", targets)

    def test_update_upstream_release_formula_rewrites_gufo_tag_pin(self):
        # Issue #132: gufo's url, version and sha256 are adjacent in that
        # order; the release updater must refresh all three from the tag.
        repo_root = Path(__file__).resolve().parent.parent
        content = (repo_root / "Formula" / "gufo.rb").read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "gufo.rb", content)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v99.0.0", "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value="f" * 64,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "gufo-org/gufo", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                "https://github.com/gufo-org/gufo/archive/refs/tags/v99.0.0.tar.gz",
                updated,
            )
            self.assertNotIn("v0.40.0.tar.gz", updated)
            self.assertIn(f'sha256 "{"f" * 64}"', updated)

    def test_parse_flake_lock_gufo_revision(self):
        rev = "f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21"
        text = json.dumps(
            {
                "nodes": {
                    "gufo": {
                        "locked": {
                            "owner": "gufo-org",
                            "repo": "gufo",
                            "rev": rev,
                        }
                    }
                }
            }
        )
        self.assertEqual(update_formulae.parse_flake_lock_gufo_revision(text), rev)
        bad_cases = [
            "not json",
            json.dumps({"nodes": {}}),
            json.dumps(
                {
                    "nodes": {
                        "gufo": {
                            "locked": {
                                "owner": "evil",
                                "repo": "gufo",
                                "rev": rev,
                            }
                        }
                    }
                }
            ),
            json.dumps(
                {
                    "nodes": {
                        "gufo": {
                            "locked": {
                                "owner": "gufo-org",
                                "repo": "gufo",
                                "rev": "short",
                            }
                        }
                    }
                }
            ),
        ]
        for bad in bad_cases:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                update_formulae.parse_flake_lock_gufo_revision(bad)

    def test_update_release_lock_formula_moves_tag_and_gufo_commit(self):
        old_rev = "60c48924a040edc0f025e8d27e6236fcaecc22fd"
        new_rev = "f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21"
        formula = f'''class GufoDs41 < Formula
  url "https://github.com/gufo-org/gufo/archive/{old_rev}.tar.gz"
  version "0.5.1-gufo60c4892"
  sha256 "{"a" * 64}"

  resource "ds41-gufo-extension" do
    url "https://github.com/franzmoca/ds41-gufo-extension/archive/refs/tags/v0.5.1.tar.gz"
    sha256 "{"b" * 64}"
  end
end
'''
        flake = json.dumps(
            {
                "nodes": {
                    "gufo": {
                        "locked": {
                            "owner": "gufo-org",
                            "repo": "gufo",
                            "rev": new_rev,
                        }
                    }
                }
            }
        )
        gufo_sha = "c" * 64
        ext_sha = "d" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "gufo-ds41.rb", formula)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v0.7.0", "assets": []},
                ),
                patch("update_formulae.fetch_raw_text", return_value=flake) as fetch,
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=[gufo_sha, ext_sha],
                ),
            ):
                changed = update_formulae.update_release_lock_formula(
                    str(formula_file),
                    "franzmoca/ds41-gufo-extension",
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                f"https://github.com/gufo-org/gufo/archive/{new_rev}.tar.gz", updated
            )
            self.assertIn('version "0.7.0-gufof816a9b"', updated)
            self.assertIn(
                "https://github.com/franzmoca/ds41-gufo-extension/archive/refs/tags/v0.7.0.tar.gz",
                updated,
            )
            self.assertIn(f'sha256 "{gufo_sha}"', updated)
            self.assertIn(f'sha256 "{ext_sha}"', updated)
            self.assertNotIn(old_rev, updated)
            self.assertNotIn("v0.5.1", updated)
            fetch.assert_called_once_with(
                "https://raw.githubusercontent.com/franzmoca/ds41-gufo-extension/v0.7.0/flake.lock",
                None,
            )

    def test_update_release_lock_formula_skips_unchanged(self):
        rev = "f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21"
        formula = f'''class GufoDs41 < Formula
  url "https://github.com/gufo-org/gufo/archive/{rev}.tar.gz"
  version "0.7.0-gufof816a9b"
  sha256 "{"a" * 64}"

  resource "ds41-gufo-extension" do
    url "https://github.com/franzmoca/ds41-gufo-extension/archive/refs/tags/v0.7.0.tar.gz"
    sha256 "{"b" * 64}"
  end
end
'''
        flake = json.dumps(
            {
                "nodes": {
                    "gufo": {
                        "locked": {
                            "owner": "gufo-org",
                            "repo": "gufo",
                            "rev": rev,
                        }
                    }
                }
            }
        )
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "gufo-ds41.rb", formula)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v0.7.0", "assets": []},
                ),
                patch("update_formulae.fetch_raw_text", return_value=flake),
                patch("update_formulae.download_and_compute_sha256") as download,
            ):
                changed = update_formulae.update_release_lock_formula(
                    str(formula_file),
                    "franzmoca/ds41-gufo-extension",
                    dry_run=False,
                )
            self.assertFalse(changed)
            download.assert_not_called()
            self.assertEqual(formula_file.read_text(encoding="utf-8"), formula)

    def test_update_release_lock_formula_fails_closed_on_missing_anchor(self):
        formula = 'class GufoDs41 < Formula\n  url "https://github.com/gufo-org/gufo/archive/abc.tar.gz"\nend\n'
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "gufo-ds41.rb", formula)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v0.7.0", "assets": []},
                ),
                patch("update_formulae.fetch_raw_text") as fetch,
            ):
                changed = update_formulae.update_release_lock_formula(
                    str(formula_file),
                    "franzmoca/ds41-gufo-extension",
                    dry_run=False,
                )
            self.assertFalse(changed)
            fetch.assert_not_called()
            self.assertEqual(formula_file.read_text(encoding="utf-8"), formula)


class TestPhase2AUnifiedUpdater(unittest.TestCase):
    def _write_formula(self, tmpdir: str, name: str, content: str) -> Path:
        formula_file = Path(tmpdir) / name
        formula_file.write_text(content, encoding="utf-8")
        return formula_file

    def test_livecheck_skip_honored_on_latest_and_allows_explicit_tag(self):
        lightrag_formula = """class Lightrag < Formula
  homepage "https://github.com/HKUDS/LightRAG"
  url "https://github.com/HKUDS/LightRAG/archive/refs/tags/v1.5.8.tar.gz"
  sha256 "957cf58a08f321e67900828c8c0b7293829c7db191f0b25c5b8137709e45d8c4"
  license "MIT"

  livecheck do
    skip "Tracks pinned stable upstream release; upstream marks release candidates as full GitHub releases"
  end
end
"""
        new_digest = "a" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "lightrag.rb", lightrag_formula
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v1.5.9rc2", "prerelease": False, "assets": []},
                ) as mock_rel,
                patch("update_formulae.download_and_compute_sha256") as mock_dl,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "HKUDS/LightRAG", tag="latest", dry_run=False
                )
            self.assertFalse(changed)
            mock_rel.assert_not_called()
            mock_dl.assert_not_called()
            self.assertEqual(formula_file.read_text(encoding="utf-8"), lightrag_formula)

            # Explicit tag dispatch still updates the formula.
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v1.5.9", "prerelease": False, "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_digest,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "HKUDS/LightRAG", tag="v1.5.9", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/v1.5.9.tar.gz", updated)
            self.assertIn(f'sha256 "{new_digest}"', updated)

    def test_prerelease_and_rc_tags_skipped_when_tag_is_latest(self):
        stable_formula = """class Demo < Formula
  homepage "https://github.com/example/demo"
  url "https://github.com/example/demo/archive/refs/tags/v1.5.8.tar.gz"
  sha256 "957cf58a08f321e67900828c8c0b7293829c7db191f0b25c5b8137709e45d8c4"
  license "MIT"
end
"""
        cases = (
            ("api-prerelease", {"tag_name": "v1.5.9", "prerelease": True, "assets": []}),
            ("rc-suffix", {"tag_name": "v1.5.9rc2", "prerelease": False, "assets": []}),
            ("alpha-suffix", {"tag_name": "v1.5.9-alpha.1", "prerelease": False, "assets": []}),
            ("beta-suffix", {"tag_name": "v1.5.9-beta2", "prerelease": False, "assets": []}),
            ("pre-suffix", {"tag_name": "v1.5.9pre1", "prerelease": False, "assets": []}),
        )
        for label, payload in cases:
            with self.subTest(case=label), tempfile.TemporaryDirectory() as tmpdir:
                formula_file = self._write_formula(tmpdir, "demo.rb", stable_formula)
                with (
                    patch("update_formulae.get_latest_release", return_value=payload),
                    patch("update_formulae.download_and_compute_sha256") as mock_dl,
                ):
                    changed = update_formulae.update_upstream_release_formula(
                        str(formula_file), "example/demo", tag="latest", dry_run=False
                    )
                self.assertFalse(changed)
                mock_dl.assert_not_called()
                self.assertEqual(
                    formula_file.read_text(encoding="utf-8"), stable_formula
                )

    def test_direct_release_download_formulae_skip_tag_archive_fetch(self):
        cases = (
            (
                "airconnect.rb",
                "philippe44/AirConnect",
                'class Airconnect < Formula\n'
                '  url "https://github.com/philippe44/AirConnect/releases/download/1.12.7/AirConnect-1.12.7.zip"\n'
                f'  sha256 "{"1" * 64}"\n'
                'end\n',
                "1.12.8",
                [{"name": "AirConnect-1.12.8.zip", "digest": "sha256:" + "a" * 64}],
                "1.12.8/AirConnect-1.12.8.zip",
                "a" * 64,
            ),
            (
                "libosmos.rb",
                "mrsirg97-rgb/libosmos",
                'class Libosmos < Formula\n'
                '  url "https://github.com/mrsirg97-rgb/libosmos/releases/download/v0.30.0/osmos-0.30.0.tar.gz"\n'
                f'  sha256 "{"1" * 64}"\n'
                'end\n',
                "v0.31.0",
                [{"name": "osmos-0.31.0.tar.gz", "digest": "sha256:" + "b" * 64}],
                "v0.31.0/osmos-0.31.0.tar.gz",
                "b" * 64,
            ),
            (
                "owntone.rb",
                "owntone/owntone-server",
                'class Owntone < Formula\n'
                '  url "https://github.com/owntone/owntone-server/releases/download/29.4/owntone-29.4.tar.xz"\n'
                f'  sha256 "{"1" * 64}"\n'
                'end\n',
                "29.5",
                [{"name": "owntone-29.5.tar.xz", "digest": "sha256:" + "c" * 64}],
                "29.5/owntone-29.5.tar.xz",
                "c" * 64,
            ),
            (
                "rtorrent.rb",
                "rakshasa/rtorrent",
                'class Rtorrent < Formula\n'
                '  url "https://github.com/rakshasa/rtorrent/releases/download/v0.16.29/rtorrent-0.16.29.tar.gz"\n'
                f'  sha256 "{"1" * 64}"\n'
                'end\n',
                "v0.16.30",
                [{"name": "rtorrent-0.16.30.tar.gz", "digest": "sha256:" + "d" * 64}],
                "v0.16.30/rtorrent-0.16.30.tar.gz",
                "d" * 64,
            ),
            (
                "stump.rb",
                "stumpapp/stump",
                'class Stump < Formula\n'
                '  url "https://github.com/stumpapp/stump/releases/download/v0.1.16/linux-build-results.zip"\n'
                f'  sha256 "{"1" * 64}"\n'
                '  on_macos do\n'
                '    url "https://github.com/stumpapp/stump/releases/download/v0.1.16/macos-arm-build-results.zip"\n'
                f'    sha256 "{"2" * 64}"\n'
                '  end\n'
                'end\n',
                "v0.1.17",
                [
                    {"name": "linux-build-results.zip", "digest": "sha256:" + "e" * 64},
                    {"name": "macos-arm-build-results.zip", "digest": "sha256:" + "f" * 64},
                ],
                "v0.1.17/linux-build-results.zip",
                "e" * 64,
            ),
        )
        for fname, repo, content, new_tag, assets, expected_url_part, expected_sha in cases:
            with self.subTest(formula=fname), tempfile.TemporaryDirectory() as tmpdir:
                formula_file = self._write_formula(tmpdir, fname, content)
                with (
                    patch(
                        "update_formulae.get_latest_release",
                        return_value={"tag_name": new_tag, "prerelease": False, "assets": assets},
                    ),
                    patch("update_formulae.download_and_compute_sha256") as mock_dl,
                ):
                    changed = update_formulae.update_upstream_release_formula(
                        str(formula_file), repo, dry_run=False
                    )
                self.assertTrue(changed)
                mock_dl.assert_not_called()
                updated = formula_file.read_text(encoding="utf-8")
                self.assertIn(expected_url_part, updated)
                self.assertIn(f'sha256 "{expected_sha}"', updated)

    def test_pydio_cells_home_vendor_url_update_and_validation(self):
        self.assertTrue(
            update_formulae.is_pydio_zip_url(
                "https://download.pydio.com/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip"
            )
        )
        for bad_url in (
            "https://download.pydio.com@evil.example/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip",
            "https://download.pydio.com.evil.example/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip",
            "http://download.pydio.com/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip",
            "https://download.pydio.com/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip?x=1",
            "https://download.pydio.com/pub/cells/release/4.4.20/../linux-amd64/pydio-cells-4.4.20-linux-amd64.zip",
        ):
            self.assertFalse(update_formulae.is_pydio_zip_url(bad_url), bad_url)

        pydio_formula = """class PydioCellsHome < Formula
  homepage "https://pydio.com/"
  url "https://download.pydio.com/pub/cells/release/4.4.19/linux-amd64/pydio-cells-4.4.19-linux-amd64.zip"
  version "4.4.19"
  sha256 "f40e0672967278ad4de8812ca41e58f75c6f521f83205ab5931fa0f6da98aa2d"
  license "AGPL-3.0-or-later"
end
"""
        new_sha = "c" * 64
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "pydio-cells-home.rb", pydio_formula
            )
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v4.4.20", "prerelease": False, "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_sha,
                ) as mock_dl,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "pydio/cells", dry_run=False
                )
            self.assertTrue(changed)
            mock_dl.assert_called_once_with(
                "https://download.pydio.com/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip"
            )
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn(
                'url "https://download.pydio.com/pub/cells/release/4.4.20/linux-amd64/pydio-cells-4.4.20-linux-amd64.zip"',
                updated,
            )
            self.assertIn('version "4.4.20"', updated)
            self.assertIn(f'sha256 "{new_sha}"', updated)
            self.assertNotIn("4.4.19", updated)

    def test_revision_stripped_when_version_advances_and_kept_when_unchanged(self):
        hickory_with_rev = """class HickoryDns < Formula
  homepage "https://github.com/hickory-dns/hickory-dns"
  url "https://github.com/hickory-dns/hickory-dns/archive/refs/tags/v0.26.4.tar.gz"
  sha256 "deb0bb4ef15a373b517a235170796e1c876a9d1f4b12a122588b1baf02c00ba5"
  license any_of: ["MIT", "Apache-2.0"]
  revision 1
end
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "hickory-dns.rb", hickory_with_rev
            )
            # No-op release keeps revision 1 intact.
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v0.26.4", "prerelease": False, "assets": []},
                ),
                patch("update_formulae.download_and_compute_sha256") as mock_dl,
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "hickory-dns/hickory-dns", dry_run=False
                )
            self.assertFalse(changed)
            mock_dl.assert_not_called()
            self.assertIn("revision 1", formula_file.read_text(encoding="utf-8"))

            # Advancing to v0.26.5 strips stale revision 1.
            new_sha = "e" * 64
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={"tag_name": "v0.26.5", "prerelease": False, "assets": []},
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    return_value=new_sha,
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file), "hickory-dns/hickory-dns", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("/tags/v0.26.5.tar.gz", updated)
            self.assertNotIn("revision 1", updated)

        # Commit formula also strips stale revision when commit advances.
        commit_with_rev = SAMPLE_COMMIT_FORMULA.replace(
            '  license "Apache-2.0"\n',
            '  license "Apache-2.0"\n  revision 2\n',
        )
        new_commit = "98e9870a8efb96f1a7f026764ccd6309f1fde465"
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(
                tmpdir, "crucible-strix-halo.rb", commit_with_rev
            )
            with patch(
                "update_formulae.get_commit",
                return_value=_commit_payload(new_commit, "2026-11-26T08:46:36Z"),
            ):
                changed = update_formulae.update_upstream_commit_formula(
                    str(formula_file),
                    "jaedync/crucible-strix-halo",
                    commit_sha=new_commit,
                    sha256_digest="f" * 64,
                    dry_run=False,
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertNotIn("revision 2", updated)

    def test_cli_errors_json_records_failures_and_updates_healthy_targets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            formula_dir = tmp / "Formula"
            formula_dir.mkdir()
            (formula_dir / "alpha.rb").write_text(
                'class Alpha < Formula\n'
                '  url "https://github.com/org/alpha/archive/refs/tags/v1.0.0.tar.gz"\n'
                f'  sha256 "{"1" * 64}"\n'
                'end\n',
                encoding="utf-8",
            )
            (formula_dir / "broken.rb").write_text(
                'class Broken < Formula\n'
                '  url "https://github.com/org/broken/archive/refs/tags/v1.0.0.tar.gz"\n'
                f'  sha256 "{"2" * 64}"\n'
                'end\n',
                encoding="utf-8",
            )
            output_json = tmp / "updated.json"
            errors_json = tmp / "errors.json"
            fake_cfg = {
                "alpha": {
                    "type": "upstream_release",
                    "repo": "org/alpha",
                    "branch": "main",
                    "formulae": ["alpha.rb"],
                    "keep_in_all": False,
                },
                "broken": {
                    "type": "upstream_release",
                    "repo": "org/broken",
                    "branch": "main",
                    "formulae": ["broken.rb"],
                    "keep_in_all": False,
                },
            }

            def fake_get_latest_release(repo, token=None, tag="latest"):
                if repo == "org/broken":
                    raise urllib.error.HTTPError(
                        "https://api.github.com/repos/org/broken/releases/latest",
                        500,
                        "Internal Server Error",
                        {},
                        None,
                    )
                return {"tag_name": "v1.1.0", "prerelease": False, "assets": []}

            old_cwd = os.getcwd()
            os.chdir(tmp)
            try:
                with (
                    patch.object(update_formulae, "CONFIG", fake_cfg),
                    patch(
                        "update_formulae.get_latest_release",
                        side_effect=fake_get_latest_release,
                    ),
                    patch(
                        "update_formulae.download_and_compute_sha256",
                        return_value="a" * 64,
                    ),
                    patch.object(
                        sys,
                        "argv",
                        [
                            "update_formulae.py",
                            "--repo",
                            "all",
                            "--formula-dir",
                            str(formula_dir),
                            "--output-json",
                            str(output_json),
                            "--errors-json",
                            str(errors_json),
                        ],
                    ),
                ):
                    update_formulae.main()
            finally:
                os.chdir(old_cwd)

            updated = json.loads(output_json.read_text(encoding="utf-8"))
            errors = json.loads(errors_json.read_text(encoding="utf-8"))
            self.assertEqual([item["target"] for item in updated], ["alpha"])
            self.assertEqual(len(errors), 1)
            self.assertEqual(errors[0]["target"], "broken")
            self.assertEqual(errors[0]["formula"], "broken")
            self.assertIn("500", errors[0]["error"])

            # Path traversal / outside-root paths are rejected for --errors-json and --output-json.
            with (
                patch.object(update_formulae, "CONFIG", {}),
                patch.object(
                    sys,
                    "argv",
                    [
                        "update_formulae.py",
                        "--repo",
                        "all",
                        "--errors-json",
                        "/etc/homebrew-tap-traversal-test.json",
                    ],
                ),
            ):
                with self.assertRaises(ValueError):
                    update_formulae.main()

            # Existing and dangling in-root symlinks must be rejected before realpath.
            os.chdir(tmp)
            try:
                real_target = tmp / "real-target.json"
                real_target.write_text("[]\n", encoding="utf-8")
                existing_link = tmp / "existing-link.json"
                existing_link.symlink_to(real_target)
                dangling_link = tmp / "dangling-link.json"
                dangling_link.symlink_to(tmp / "does-not-exist.json")
                sub_dir = tmp / "real-sub"
                sub_dir.mkdir()
                dir_link = tmp / "dir-link"
                dir_link.symlink_to(sub_dir)
                for bad_link in (
                    existing_link,
                    dangling_link,
                    dir_link / "child.json",
                ):
                    with self.subTest(bad_link=bad_link.name):
                        with self.assertRaises(ValueError):
                            update_formulae._write_json_file(str(bad_link), [])
                self.assertEqual(real_target.read_text(encoding="utf-8"), "[]\n")
            finally:
                os.chdir(old_cwd)

    def test_checksum_only_change_preserves_revision(self):
        formula_with_rev = """class Colibri < Formula
  url "https://github.com/JustVugg/colibri/releases/download/v2.2.0/colibri-v2.2.0-linux-x86_64.tar.gz"
  sha256 "0000000000000000000000000000000000000000000000000000000000000001"
  revision 1
end
"""
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "colibri.rb", formula_with_rev)
            with patch(
                "update_formulae.get_latest_release",
                return_value={
                    "tag_name": "v2.2.0",
                    "assets": [
                        {
                            "name": "colibri-v2.2.0-linux-x86_64.tar.gz",
                            "digest": "sha256:" + "a" * 64,
                        }
                    ],
                },
            ):
                changed = update_formulae.update_multi_asset_release_formula(
                    str(formula_file), "JustVugg/colibri", dry_run=False
                )
            self.assertTrue(changed)
            updated = formula_file.read_text(encoding="utf-8")
            self.assertIn("revision 1", updated)
            self.assertIn(f'sha256 "{"a" * 64}"', updated)

    def test_partial_asset_download_failure_fails_closed(self):
        stump_formula = """class Stump < Formula
  url "https://github.com/stumpapp/stump/releases/download/v0.1.16/linux-build-results.zip"
  sha256 "1111111111111111111111111111111111111111111111111111111111111111"
  on_macos do
    url "https://github.com/stumpapp/stump/releases/download/v0.1.16/macos-arm-build-results.zip"
    sha256 "2222222222222222222222222222222222222222222222222222222222222222"
  end
end
"""
        errors = []
        with tempfile.TemporaryDirectory() as tmpdir:
            formula_file = self._write_formula(tmpdir, "stump.rb", stump_formula)
            with (
                patch(
                    "update_formulae.get_latest_release",
                    return_value={
                        "tag_name": "v0.1.17",
                        "prerelease": False,
                        "assets": [
                            {
                                "name": "linux-build-results.zip",
                                "digest": "sha256:" + "a" * 64,
                            },
                            {
                                "name": "macos-arm-build-results.zip",
                                "browser_download_url": "https://example.com/mac.zip",
                            },
                        ],
                    },
                ),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=RuntimeError("download failed"),
                ),
            ):
                changed = update_formulae.update_upstream_release_formula(
                    str(formula_file),
                    "stumpapp/stump",
                    dry_run=False,
                    errors=errors,
                )
            self.assertFalse(changed)
            self.assertEqual(len(errors), 1)
            self.assertIn("macos-arm-build-results.zip", errors[0])
            self.assertEqual(formula_file.read_text(encoding="utf-8"), stump_formula)

    def test_builder_and_rolling_fail_closed_on_partial_referenced_assets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            builder_file = self._write_formula(
                tmpdir, "rocmfpx.rb", SAMPLE_ROCMFPX_FORMULA
            )
            builder_errors = []
            changed = update_formulae.update_builder_formula_content(
                str(builder_file),
                "b1137",
                {
                    "rocmfpx-b1137-ubuntu-rocm-gfx1151-x64.zip": "e" * 64,
                    "rocmfpx-b1137-ubuntu-rocm-multiarch-x64.zip": "f" * 64,
                },
                repo_name="Heretek-AI/homebrew-tap",
                dry_run=False,
                errors=builder_errors,
                failed_assets={"rocmfpx-b1137-ubuntu-rocm-gfx1150-x64.zip"},
            )
            self.assertFalse(changed)
            self.assertEqual(len(builder_errors), 1)
            self.assertIn("rocmfpx-b1136-ubuntu-rocm-gfx1150-x64.zip", builder_errors[0])
            self.assertEqual(
                builder_file.read_text(encoding="utf-8"), SAMPLE_ROCMFPX_FORMULA
            )

            sd_file = self._write_formula(
                tmpdir, "stable-diffusion-cpp.rb", SAMPLE_SD_FORMULA
            )
            sd_errors = []
            fake_release = {
                "tag_name": "master-1141-e637c7b",
                "assets": [
                    {
                        "name": "sd-master-e637c7b-bin-Darwin-macOS-26.7.2-arm64.zip",
                        "digest": "sha256:" + "1" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-24.04-x86_64-rocm-10.1.0.zip",
                        "digest": "sha256:" + "2" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64.zip",
                        "digest": "sha256:" + "3" * 64,
                    },
                    {
                        "name": "sd-master-e637c7b-bin-Linux-Ubuntu-26.04-x86_64-vulkan.zip",
                        "browser_download_url": "https://example.com/vulkan.zip",
                    },
                ],
            }
            with (
                patch("update_formulae.get_latest_release", return_value=fake_release),
                patch(
                    "update_formulae.download_and_compute_sha256",
                    side_effect=RuntimeError("vulkan download failed"),
                ),
            ):
                changed = update_formulae.update_rolling_release_formula(
                    str(sd_file),
                    "leejet/stable-diffusion.cpp",
                    dry_run=False,
                    errors=sd_errors,
                )
            self.assertFalse(changed)
            self.assertEqual(len(sd_errors), 1)
            self.assertIn("vulkan", sd_errors[0])
            self.assertEqual(sd_file.read_text(encoding="utf-8"), SAMPLE_SD_FORMULA)


if __name__ == "__main__":
    unittest.main()
