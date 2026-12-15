# Spoonfeeder Implementation Brief: `Heretek-AI/homebrew-tap` Standalone Packaging Pipeline

## 1. Mission

Add a dual-output standalone `.tar.zst` + `manifest.json` + `SHA256SUMS` packaging pipeline to `Heretek-AI/homebrew-tap` so heavy AI/ROCm binaries (`rocm-runtime`, `libosmos`, `gufo`, `kyojin`) install and upgrade atomically as `root` inside Proxmox LXCs with `$ORIGIN/../lib` RPATHs and zero `/home/linuxbrew` runtime dependency, while preserving existing Homebrew bottle workflows. Read this entire file before writing code; do not rely on training data for repo schemas, `patchelf` behavior, or workflow pins.

## 2. How to Work

1. Execute milestones strictly in order.
2. Every milestone's **Acceptance** check must pass before moving to the next milestone.
3. Commit after each milestone using explicit repo-relative paths (`git add <file>...`), never `git add -A` or `git add .`, and use `git commit --signoff`.
4. Never skip, delete, or weaken existing tests in `tests/`.
5. Never invent APIs or config keys; inspect `.github/upstream-pins.json`, `Formula/*.rb`, and `docs/ARCHITECTURE_SPEC.md`.
6. Log every discovery or discrepancy in `docs/NOTES.md` with exact command output.
7. Stop after 3 identical failures on the same error and document what was tried in `docs/NOTES.md`.
8. **Never** hardcode `/home/linuxbrew` RPATHs in standalone `.tar.zst` binaries, and **never** commit machine-local paths (`/root/...`, `/home/...`, `/Users/...`, `file:///...`).

## 3. Paths and Setup

- **Repo Root:** `<REPO_ROOT>` (`Heretek-AI/homebrew-tap`)
- **Branch:** `feat/standalone-pkg-pipeline`
- **Scratch Dir:** `<SCRATCH_DIR>` (e.g. `/tmp/tap-scratch`, never committed)
- **Required Toolchain:**
  - `python3` (`3.11+`), `pytest` (`python3 -m pytest`)
  - `bash` (`5.x`), `shellcheck`, `jq`, `zstd`, `patchelf`, `readelf` (`binutils`)
  - `docker` (optional for local container verification)

## 4. Verified Facts

### 4.1 Current Repo State (Phase 1)

- Existing formulae in `Formula/`: `gufo.rb`, `gufo-ds41.rb`, `hipfire.rb`, `kyojin.rb`, `libosmos.rb`, `nib.rb`, `project-maya.rb`, `rocm-runtime.rb`.
- `Formula/libosmos.rb:66-69` currently sets RPATH to `#{formula_opt_lib("rocm-runtime")}:#{HOMEBREW_PREFIX}/lib`, which points to `/home/linuxbrew/.linuxbrew/...` when built by Homebrew.
- Existing tests live in `tests/test_*.py` (`python3 -m unittest` / `pytest`).
- `lefthook.yml` enforces `no-local-paths`, `json-validate`, `shellcheck`, and `actionlint` (see `.github/actionlint.yaml`).

### 4.2 Captured Standalone Packaging Spike (Phase 3, Spike 3)

Verified inside `debian:bookworm-slim` with `patchelf`, `zstd`, and `jq`:

```text
=== BEFORE patchelf (simulating Linuxbrew RPATH) ===
 0x000000000000001d (RUNPATH)            Library runpath: [/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib]
=== AFTER patchelf (relocatable standalone RPATH) ===
 0x000000000000001d (RUNPATH)            Library runpath: [$ORIGIN/../lib]
=== INSTALL v1.0.0 AS ROOT ===
/repo/heretek-demo-1.0.0-linux-x86_64.tar.zst: OK
	linux-vdso.so.1
	libdemo.so => /opt/heretek-demo/current/bin/../lib/libdemo.so
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6
	/lib64/ld-linux-x86-64.so.2
heretek-demo 1.0.0
```

### 4.3 Target `manifest.json` Schema (Contract v1)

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

### 4.4 Not Verified, Be Careful

- Full GPU/ROCm compilation of `gufo` and `kyojin` inside GitHub Actions `hosted-rocm` runners was not executed in Phase 3; ensure `pkg/build-standalone.sh` supports `--dry-run` / mock binary mode for unit/CI testing without requiring a ROCm SDK on standard `ubuntu-latest` runners.

## 5. Target Layout

```text
<REPO_ROOT>/
├── docs/
│   ├── ARCHITECTURE_SPEC.md        # Cross-repo contract & decisions log
│   ├── IMPLEMENTATION_PROMPT.md    # This brief
│   └── NOTES.md                    # Milestone discoveries & verification log
├── pkg/
│   ├── packages.json               # Standalone package registry (rocm-runtime, libosmos, gufo, kyojin)
│   ├── build-standalone.sh         # Builds/extracts tarball, rewrites $ORIGIN/../lib RPATH, packs .tar.zst
│   ├── generate-manifest.py        # Emits & validates manifest.json + SHA256SUMS (contract v1)
│   └── validate-standalone.py      # Verifies ELF $ORIGIN RPATHs, no /home/linuxbrew, SHA256SUMS, manifest schema
├── tests/
│   └── test_standalone_pkg.py      # Unit & fixture tests for manifest, RPATH, and packaging scripts
└── .github/
    └── workflows/
        └── build-standalone.yml    # GitHub Actions workflow to build & publish standalone releases
```

## 6. Milestones

### Milestone 1: Re-run Spike 3 & Verify Existing Test Baseline

- **Do:**
  1. Run existing Python tests (`python3 -m unittest discover -s tests -p 'test_*.py'`) and record the baseline result in `docs/NOTES.md`.
  2. Verify `jq`, `python3`, `zstd`, and `patchelf` availability (note any missing tools in `docs/NOTES.md`).
- **Acceptance:**
  - `python3 -m unittest discover -s tests -p 'test_*.py'` exits 0 (or baseline recorded if environment lacks optional deps).

### Milestone 2: Create `pkg/packages.json` Registry

- **Do:**
  1. Create `pkg/packages.json` defining `schema_version: 1` and package entries for `rocm-runtime`, `libosmos`, `gufo`, and `kyojin` (pulling repo/version metadata matching `.github/upstream-pins.json`).
  2. Include `binaries`, `arch` (`linux-x86_64`), `rpath_mode` (`origin`), and `rocm_version` fields.
- **Acceptance:**
  - `jq empty pkg/packages.json` exits 0.
  - `python3 -c 'import json; d=json.load(open("pkg/packages.json")); assert set(["rocm-runtime","libosmos","gufo","kyojin"]).issubset(d["packages"])'` exits 0.

### Milestone 3: Implement `pkg/generate-manifest.py`

- **Do:**
  1. Write `pkg/generate-manifest.py` with CLI args `--package`, `--version`, `--arch`, `--tarball`, `--binaries`, `--rocm-version`, `--out-dir`, and optional `--merge-manifest`.
  2. Validate `--package` (`^[a-z0-9][a-z0-9-]*$`), safe tarball basename, compute SHA256 + `size_bytes`, write `SHA256SUMS` and `manifest.json` conforming to Contract v1.
- **Acceptance:**
  - `python3 -B -m py_compile pkg/generate-manifest.py` exits 0.
  - Running `pkg/generate-manifest.py` on a dummy `.tar.zst` produces valid `manifest.json` and `SHA256SUMS` where `sha256sum -c SHA256SUMS` exits 0.

### Milestone 4: Implement `pkg/validate-standalone.py`

- **Do:**
  1. Write `pkg/validate-standalone.py` to validate:
     - `manifest.json` schema v1, `sha256` format (`64` hex), safe `filename`.
     - `SHA256SUMS` matches tarball on disk.
     - Extracted ELF binaries have `$ORIGIN` in `RUNPATH`/`RPATH` (via `readelf -d`) and zero `/home/linuxbrew` references.
- **Acceptance:**
  - `python3 -B -m py_compile pkg/validate-standalone.py` exits 0.
  - Validator passes on a valid `$ORIGIN/../lib` fixture and exits non-zero on a `/home/linuxbrew` RPATH fixture.

### Milestone 5: Implement `pkg/build-standalone.sh`

- **Do:**
  1. Write `pkg/build-standalone.sh` (`set -euo pipefail`) supporting `--package <name> --version <ver> --input-dir <prefix> --out-dir <dir>` (and `--dry-run` for CI smoke testing).
  2. Rewrite ELF `RPATH`/`RUNPATH` on all ELF files in `bin/` and `lib/` using `patchelf --set-rpath '$ORIGIN/../lib'` (for `bin/*`) and `patchelf --set-rpath '$ORIGIN'` (for `lib/*.so*`).
  3. Pack with `tar -cf - ... | zstd -T0 -19 -o ...` and invoke `pkg/generate-manifest.py` + `pkg/validate-standalone.py`.
- **Acceptance:**
  - `bash -n pkg/build-standalone.sh && shellcheck pkg/build-standalone.sh` exits 0.
  - End-to-end test in `tests/test_standalone_pkg.py` builds a sample `.tar.zst` from a compiled or fixture prefix and passes `pkg/validate-standalone.py`.

### Milestone 6: Add `.github/workflows/build-standalone.yml`

- **Do:**
  1. Create `.github/workflows/build-standalone.yml` (`workflow_dispatch` + `push` on `pkg/**` / `Formula/**` / `release` tags) with SHA-pinned actions (`actions/checkout`, `actions/upload-artifact`).
  2. Include a `validate` job on `ubuntu-latest` that runs `tests/test_standalone_pkg.py`, `shellcheck`, and `jq` validation, plus a `publish` job (tag/dispatch) that uploads `.tar.zst`, `SHA256SUMS`, and `manifest.json` to GitHub Releases (`contents: write`).
- **Acceptance:**
  - YAML parses cleanly (`python3 -c 'import yaml; yaml.safe_load(open(".github/workflows/build-standalone.yml"))'`).
  - `actionlint` (if installed) passes with 0 errors.

### Milestone 7: Write `tests/test_standalone_pkg.py` & Final Verification

- **Do:**
  1. Add comprehensive unit tests in `tests/test_standalone_pkg.py` covering `packages.json`, `generate-manifest.py`, `validate-standalone.py` (pass + tampered SHA + `/home/linuxbrew` RPATH rejection), and `build-standalone.sh`.
  2. Run full test suite, `shellcheck`, `git diff --check`, and update `docs/NOTES.md`.
- **Acceptance:**
  - `python3 -m unittest discover -s tests -p 'test_*.py' -v` exits 0.
  - `git diff --check` exits 0.

## 7. Gotchas

1. Never use unescaped `$ORIGIN` inside double-quoted bash strings (`"$ORIGIN/../lib"` expands `$ORIGIN` to empty!). Always single-quote `'$ORIGIN/../lib'`.
2. `patchelf` fails on shell scripts or static `.a` archives; filter ELF files first (`file -b "$f" | grep -q ELF` or `readelf -h "$f" >/dev/null 2>&1`).
3. Keep `tests/` stdlib-only (`unittest`, `tempfile`, `subprocess`, `json`) so tests run without extra pip installs.
4. Never commit machine-local paths (`/root/...`, `/home/...`); `lefthook.yml` `no-local-paths` will reject them.

## 8. Definition of Done

- [ ] `pkg/packages.json`, `pkg/build-standalone.sh`, `pkg/generate-manifest.py`, `pkg/validate-standalone.py` implemented and verified
- [ ] `.github/workflows/build-standalone.yml` added with SHA-pinned actions
- [ ] `tests/test_standalone_pkg.py` and all existing `tests/test_*.py` pass
- [ ] `shellcheck` and `git diff --check` pass
- [ ] `docs/NOTES.md` updated with real command outputs
