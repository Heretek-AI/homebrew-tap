---
name: standalone-pkg-pipeline
description: Build, validate, or review the dual-output standalone packaging pipeline (pkg/, build-standalone workflow, standalone-publish-shape action, manifest.json contract v1) for optional Heretek AI overlay consumption. Use when adding/updating packages in pkg/packages.json or touching standalone build/release workflows.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: standalone-packaging
  opencode/slash: "true"
---

# Standalone Packaging Pipeline

`Heretek-AI/homebrew-tap` builds Formulae into dual outputs: Homebrew
bottles (GHCR) and relocatable Linux `x86_64` `.tar.zst` packages consumed
by Heretek AI overlays in [`Heretek-AI/ProxmoxVE`](https://github.com/Heretek-AI/ProxmoxVE) via
`heretek/lib/tap-pkg.func`. Contract: `docs/ARCHITECTURE_SPEC.md`.

## Adding a new standalone package

1. Add `Formula/<pkg>.rb` and refresh `.github/upstream-pins.json`
   (`python3 scripts/pin_sync.py --write`).
2. Register `<pkg>` in `pkg/packages.json` with all declarative flags:
   - `formula`, `repo`, `version`, `arch: "linux-x86_64"`, `rpath_mode: "origin"`, `binaries`, `libraries`
   - `script_only: true` if `bin/*` are shell wrappers / text kegs
   - `rocm_coinstall: true` if binaries link `rocm-runtime`
   - `stage_brew_libs: [...]` if specific brew keg `.so*` files must be copied into `lib/`
   - `validator_brew_deps: [...]` if host distro libs are supplied on target LXCs and CI needs keg lib dirs on `LD_LIBRARY_PATH` during validation
   - `skip_shadow_reason: "..."` only if `ubuntu-latest` lacks required build SDK (e.g. ROCm SDK)
   - `boot_probe: { "bin": "bin/...", "args": ["--version"], "env": {...}, "expect_version": true }` if a stateless `--version` smoke exists
   - **Never edit `build-standalone.yml` or `standalone-publish-shape/action.yml` to hardcode package names.**
3. If the package needs path relocation in `pkg/build-standalone.sh`, add
   `relocate_<pkg>()` (check for duplicate function names first!).
4. Open a PR. `build-standalone.yml` automatically runs `validate` +
   `shadow-publish` (real non-publishing build).
5. Merge to `main`. `build-standalone.yml` automatically detects the
   changed package and publishes the immutable `<pkg>-<version>` GitHub
   Release (`manifest.json`, `SHA256SUMS`, `.tar.zst`). A daily schedule
   additionally reconciles only registered packages whose current
   `<pkg>-<version>` release is missing or incomplete.
6. Only **after** `<pkg>-<version>` is live with all 3 assets, open/merge the
   optional companion overlay update in `Heretek-AI/ProxmoxVE` calling `tap_pkg_install <pkg>`.
   Legacy `<pkg>-latest` tags are frozen by GitHub immutable releases;
   `tap-pkg.func` resolves the registry version to the versioned release.

## Pipeline invariants

- **Artifacts:** `<pkg>-<version>-linux-x86_64.tar.zst`, `SHA256SUMS`,
  `manifest.json` (schema v1) on `<pkg>-<version>`.
- **RPATH:** `bin/*` → `'$ORIGIN/../lib'`, `lib/*` → `'$ORIGIN'`. Zero
  `/home/linuxbrew` references at runtime.
- **Symlinks:** Relativized inside the package; dangling/escaping links fail.
- **Security (Sonar):** `resolve_under()` for S8707, `--` before paths for
  S8705, complexity ≤ 15 for S3776, pinned `go install` / `--only-binary :all:`
  for workflows.
- **Stdlib-only tests:** `tests/test_standalone_pkg.py` MUST NOT import
  `yaml` or any non-stdlib package at module import time.

## Verification

```bash
python3 -B -m unittest discover -s tests -p 'test_standalone_pkg.py' -v
shellcheck pkg/build-standalone.sh scripts/test_local_tap.sh
jq empty pkg/packages.json
actionlint .github/workflows/build-standalone.yml   # when installed
git diff --check
```
