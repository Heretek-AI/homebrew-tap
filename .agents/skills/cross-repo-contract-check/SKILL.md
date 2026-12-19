---
name: cross-repo-contract-check
description: Verify the standalone package contract between Heretek-AI/homebrew-tap (producer) and Heretek-AI/ProxmoxVE (consumer) before merging installer or packaging changes. Use whenever adding, renaming, updating, or reviewing a tap_pkg_install / tap_pkg_update package or touching pkg/packages.json, manifest.json, or tap-pkg.func.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: cross-repo
  opencode/slash: "true"
---

# Cross-Repository Contract Verification (`homebrew-tap` ↔ `ProxmoxVE`)

`Heretek-AI/homebrew-tap` (producer) and `Heretek-AI/ProxmoxVE` (consumer)
integrate strictly over versioned GitHub Release artifacts — never by
installing Linuxbrew inside LXCs and never by importing files across repos.

## Producer → Consumer Contract (Schema v1)

| Contract Element | Producer (`Heretek-AI/homebrew-tap`) | Consumer (`Heretek-AI/ProxmoxVE`) |
| --- | --- | --- |
| **Package identity** | Key in `pkg/packages.json` (`^[a-z0-9][a-z0-9-]*$`) backed by `Formula/<formula>.rb` | First arg to `tap_pkg_install <pkg>` / `tap_pkg_update <pkg>` |
| **Release tags** | Immutable `<pkg>-<version>` GitHub Releases | Legacy `<pkg>-latest` bases are translated by `tap-pkg.func` using the registry version in `pkg/packages.json` |
| **Release assets** | `<pkg>-<version>-linux-x86_64.tar.zst`, `SHA256SUMS`, `manifest.json` | Verified by `heretek/lib/tap-pkg.func` and `heretek/scripts/check_tap_manifest.py` |
| **Manifest schema** | `schema_version: 1` (or `schema: 1`), 64-hex lowercase `sha256`, safe basename `filename`/`file` | Rejects missing/mismatched checksums, path traversal, or invalid names |
| **Relocatability** | `$ORIGIN/../lib` (`bin/`), `$ORIGIN` (`lib/`), zero `/home/linuxbrew` paths | Extracts into `/opt/<pkg>/versions/<ver>-<arch>` and swaps `/opt/<pkg>/current` |

## Verification Checklist

1. **Producer readiness (`Heretek-AI/homebrew-tap`):**
   - `Formula/<formula>.rb` exists and passes `brew audit --strict` + `pin_sync.py --check`.
   - `<pkg>` is registered in `pkg/packages.json` with accurate `script_only`, `rocm_coinstall`, `stage_brew_libs`, and `validator_brew_deps` metadata.
   - `build-standalone.yml` has completed on `main` and published `<pkg>-<version>` with all 3 assets (`manifest.json`, `SHA256SUMS`, `.tar.zst`).
2. **Consumer alignment (`Heretek-AI/ProxmoxVE`):**
   - `install/<app>-install.sh` and `ct/<app>.sh` pass the **exact** `pkg/packages.json` key to `tap_pkg_install` / `tap_pkg_update`.
   - Any host runtime dependencies not bundled in the tarball (e.g., `nginx`, `python3`, `libvips42`, `nodejs`) are installed via `apt-get` in `install/<app>-install.sh` before invoking the binary.
   - `heretek/scripts/check_tap_manifest.py` passes on the published `manifest.json`.
3. **PR traceability:**
   - Apply the `cross-repo` label when both repos change.
   - Reference companion PRs/commits explicitly: `Heretek-AI/ProxmoxVE#<pr>` or `Heretek-AI/ProxmoxVE@<sha>` (and vice versa).

## Gotchas

- **Never merge a `ProxmoxVE` installer calling `tap_pkg_install <pkg>` before `<pkg>` is registered in `pkg/packages.json` and its current `<pkg>-<version>` release is published with all 3 assets.** Otherwise the LXC installer will 404 immediately for users.
- Breaking changes to manifest v1 are forbidden; introduce schema v2 and update `check_tap_manifest.py` + `tap-pkg.func` in lockstep.
