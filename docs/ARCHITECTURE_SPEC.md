# Standalone Package Architecture Spec: `Heretek-AI/homebrew-tap`

## 1. Goals

1. **Dual-Output Packaging Pipeline (`Heretek-AI/homebrew-tap`):**
   - Preserve existing Homebrew bottle builds (`Formula/*.rb`, GHCR `ghcr.io/v2/heretek-ai/tap`) for `brew tap` users.
   - Add a first-class **standalone root-friendly `.tar.zst` package builder** (`pkg/build-standalone.sh` + `pkg/packages.json` + `.github/workflows/build-standalone.yml`) that compiles/packages heavy AI & ROCm projects (`rocm-runtime`, `libosmos`, `gufo`, `kyojin`, plus reusable template for `llamacpp`, `gsqhalo`) for `linux-x86_64` (Debian/Ubuntu glibc) with `$ORIGIN/../lib` RPATHs (`patchelf --set-rpath '$ORIGIN/../lib'`) and **zero `/home/linuxbrew/.linuxbrew` coupling**.
   - Publish each package version `<pkg>-<version>` to immutable GitHub Releases with:
     - `<pkg>-<version>-linux-x86_64.tar.zst`
     - `SHA256SUMS`
     - `manifest.json` (contract v1)
2. **Optional Safe Root Consumption (Heretek AI overlays):**
   - `heretek/lib/tap-pkg.func` in `Heretek-AI/ProxmoxVE` is sourced only by Heretek AI overlays (`gufo`, `chandra-ocr`, `airconnect`, `strix-inference`) — standard upstream-tracked apps do not depend on this tap:
     - Downloads `manifest.json` + tarball from `Heretek-AI/homebrew-tap` GitHub Releases.
     - Verifies SHA256 via `sha256sum --check` before extraction.
     - Installs into `/opt/<pkg>/releases/<version>/`, atomically swaps `/opt/<pkg>/current` (`ln -s` + `mv -Tf`), records `/opt/<pkg>/.previous`, and provides `tap_pkg_rollback <pkg>`.
     - Holds `flock -n` on `/opt/<pkg>/.update.lock` during upgrades.

## 2. Non-Goals

- Replacing Homebrew bottles for macOS (`arm64_tahoe`) or existing `brew` CLI users.
- Supporting Alpine/musl or `arm64` Linux standalone tarballs in v1 (deferred to v2 per-package matrix expansion).
- Compiling models or downloading GGUF weights inside `homebrew-tap` (weights remain runtime-fetched by LXC services).

## 3. Standalone Consumption Contract (`manifest.json` Schema v1)

Published at `https://github.com/Heretek-AI/homebrew-tap/releases/download/<pkg>-<version>/manifest.json`. Legacy `<pkg>-latest` tags are immutable and no longer updated; `heretek/lib/tap-pkg.func` resolves the version pinned in `pkg/packages.json` to `<pkg>-<version>`.

```json
{
  "schema_version": 1,
  "package": "libosmos",
  "latest": "0.21.1",
  "releases": {
    "0.21.1": {
      "linux-x86_64": {
        "filename": "libosmos-0.21.1-linux-x86_64.tar.zst",
        "sha256": "<64-hex-lowercase>",
        "size_bytes": 12345678,
        "rocm_version": "10.3.0a20261126",
        "rpath_mode": "origin",
        "binaries": ["bin/osmos-api", "bin/osmos-serve"]
      }
    }
  }
}
```

### Validation Invariants

- `schema_version` MUST equal `1`.
- `package` MUST match `^[a-z0-9][a-z0-9-]*$`.
- `filename` MUST be a safe basename (no `/`, no `..`, no whitespace).
- `sha256` MUST match `^[0-9a-f]{64}$`.
- Every ELF binary listed in `binaries` MUST have `RUNPATH`/`RPATH` containing `$ORIGIN` and MUST NOT reference `/home/linuxbrew`.
- Every ELF binary's `PT_INTERP` MUST be the system loader (e.g. `/lib64/ld-linux-x86-64.so.2`), never the Homebrew-prefix loader retained by source builds on brew hosts; `build-standalone.sh` rewrites it and the validator rejects any remaining Homebrew-prefix interpreter.

## 4. Security Model

- All untrusted inputs (`package`, `version`, `arch`) are strictly allowlisted before constructing URLs or filesystem paths.
- `sha256sum --check` runs on downloaded tarballs before `tar --zstd -xf` into a staging directory; staging is never promoted to `/opt/<pkg>/current` on checksum or `ldd` failure.
- No secrets are baked into tarballs or manifests. GitHub Release publication uses `GITHUB_TOKEN` with `contents: write` only.

## 5. Decisions Log

| # | Decision | Choice | Rationale |
| :--- | :--- | :--- | :--- |
| D1 | Artifact format | Dual output: keep Homebrew bottles + emit standalone `.tar.zst` (`$ORIGIN/../lib`) + `manifest.json` + `SHA256SUMS` | Zero Linuxbrew overhead inside LXCs while preserving `brew tap` compatibility |
| D2 | Initial OS/arch scope | `linux-x86_64` (Debian 12/13 & Ubuntu 24.04 glibc) for `rocm-runtime`, `libosmos`, `gufo`, `kyojin` | Covers all heavy Strix Halo / AI LXC targets immediately; Alpine/arm64 can be added per-package later |
| D3 | Upgrade & rollback | Atomic symlink swap `/opt/<pkg>/current` with `.previous` rollback and `flock` lock | Matches `tests/libosmos` atomic contract and prevents partial-upgrade breakage |
