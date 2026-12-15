# Standalone Packaging Pipeline — Milestone Notes

Execution log for `feat/standalone-pkg-pipeline` (Milestones 1–7 of
`docs/IMPLEMENTATION_PROMPT.md`). Every entry quotes verbatim command output;
unrun checks are marked `not verified`.

## Milestone 1: Re-run Spike 3 & Verify Existing Test Baseline

Branch at start: `feat/standalone-pkg-pipeline` at `7b06dcc`
(`docs: add architecture spec and spoonfeeder implementation brief`), clean tree.

### Toolchain availability (before installs)

```text
jq: /usr/bin/jq
jq-1.7
python3: /usr/bin/python3
Python 3.13.5
zstd: /usr/bin/zstd
*** Zstandard CLI (64-bit) v1.5.7, by Yann Collet ***
patchelf: MISSING
shellcheck: MISSING
actionlint: MISSING
pytest: MISSING
```

Missing tools were installed into the environment (not vendored into the repo):
`patchelf`, `shellcheck`, `python3-pytest`, `python3-yaml` via apt;
`actionlint 1.7.7` and `lefthook 2.2.4` binaries into a scratch dir on `PATH`
(the lefthook asset name is `lefthook_2.2.4_Linux_x86_64.gz`; the first guessed
name returned HTTP 404). `go` and `gh` are present/absent as follows: `go`
MISSING, `gh` present, `gcc` present (all `/usr/bin`).

### Baseline test result

Before installing pytest, the brief's acceptance command failed only because
two test modules import pytest at module level:

```text
File ".../tests/test_check_upstreams.py", line 5, in <module>
    import pytest
ModuleNotFoundError: No module named 'pytest'
Ran 63 tests in 1.179s
FAILED (errors=2, skipped=7)
EXIT:1
```

After installing `python3-pytest` + `python3-yaml` (pytest 8.3.5):

```text
$ python3 -m unittest discover -s tests -p 'test_*.py'
EXIT:0
Ran 61 tests in 1.131s
OK (skipped=7)

$ python3 -m pytest tests/ -q
71 passed, 7 skipped in 2.78s
```

Acceptance: **PASS** — `python3 -m unittest discover -s tests -p 'test_*.py'`
exits 0. The 7 skips are pre-existing environment-dependent skips in the
existing suite (unchanged by this work).

### Spike 3 re-run (local, no container)

A two-file demo (`bin/heretek-demo` + `lib/libdemo.so`) was compiled with a
simulated Linuxbrew RUNPATH, rewritten with patchelf, packed as `.tar.zst`,
checksum-verified, extracted, and executed:

```text
=== BEFORE patchelf ===
 0x000000000000001d (RUNPATH)            Library runpath: [/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib]
=== AFTER patchelf ===
 0x000000000000001d (RUNPATH)            Library runpath: [$ORIGIN/../lib]
heretek-demo-1.0.0-linux-x86_64.tar.zst: OK
heretek-demo 1.0.0
EXIT:0
```

This matches the captured Spike 3 output in the brief exactly (BEFORE/AFTER
RUNPATH lines, `sha256sum -c` OK, binary prints its version). Note: the
brief's spike was captured inside `debian:bookworm-slim`; this re-run used the
host toolchain (Debian glibc, `gcc`, `patchelf`, `zstd 1.5.7`, `readelf 2.44`).
Containerized `debian:bookworm-slim` re-verification: **not verified**.

### Verified repo facts used by later milestones

- `Formula/libosmos.rb:66-69` sets RPATH to
  `#{formula_opt_lib("rocm-runtime")}:#{HOMEBREW_PREFIX}/lib`, which resolves
  under the Homebrew prefix on Linuxbrew builds — confirmed by reading the file.
- `.github/upstream-pins.json` pins `rocm.pinned_version = 10.3.0a20261126`
  and per-package `formula`, `repo`, `variants.rocm.last_built_commit`.
- Existing workflows pin `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`;
  no workflow currently uses `actions/upload-artifact`, so its SHA-pinned
  version was verified against the GitHub API (Milestone 6).
- `lefthook.yml` enforces `no-local-paths` (machine-local path pattern),
  `json-validate`, `shellcheck`, and `actionlint`+`zizmor` on workflows.
- `tests/test_repo_consistency.py` requires Formula/*.rb ↔ upstream-pins 1:1
  and `formula_sha256` freshness — untouched by this pipeline (no formula
  edits in Milestones 1–7).

## Milestone 2: Create `pkg/packages.json` Registry

Created `pkg/packages.json` with `schema_version: 1` and entries for
`rocm-runtime`, `libosmos`, `gufo`, `kyojin`, including `binaries`, `arch`
(`linux-x86_64`), `rpath_mode` (`origin`), and `rocm_version`
(`10.3.0a20261126`, from `rocm.pinned_version` in upstream-pins).

Metadata was taken from the formulae/pins, not invented:

- `libosmos` 0.21.1 — url `.../libosmos/releases/download/v0.21.1/osmos-0.21.1.tar.gz`, `bin.install "bin/osmos-api", "bin/osmos-serve"`.
- `gufo` `0.28.1.20261130163734-git9ed257a` — default install is `bin/gufo` (service block + `gufo version` test); `--with-tools` adds namespaced `gufo-*` binaries.
- `kyojin` `1.8.7.20261123155549-git116a883` — keg is text-only; `bin/` holds symlinks to shell wrappers (`kyojin-serve`, `-bench`, `-convert`, `-chat`, `-setup`). The Python/ROCm runtime is created on first use under `var/kyojin` and is deliberately not baked into standalone tarballs.
- `rocm-runtime` `10.3.0a20261126` — runtime-only shared libraries (`lib/lib*.so*` list from `def install`); no executables.

Acceptance:

```text
$ jq empty pkg/packages.json
JQ:0
$ python3 -c 'import json; d=json.load(open("pkg/packages.json")); assert set(["rocm-runtime","libosmos","gufo","kyojin"]).issubset(d["packages"])'
PY:0
registry cross-check OK: ['gufo', 'kyojin', 'libosmos', 'rocm-runtime']
```

The cross-check also verified every entry's `repo`/`formula` against
`.github/upstream-pins.json` and `rocm_version` against `rocm.pinned_version`.
Acceptance: **PASS**.

## Milestone 3: Implement `pkg/generate-manifest.py`

Wrote `pkg/generate-manifest.py` with `--package`, `--version`, `--arch`,
`--tarball`, `--binaries`, `--rocm-version`, `--out-dir`, `--merge-manifest`
(plus `--rpath-mode`, default `origin`). Validates the package allowlist
(`^[a-z0-9][a-z0-9-]*$`, per spec §3), safe tarball basename (no `/`, `..`,
whitespace), and that the basename matches
`<pkg>-<version>-<arch>.tar.zst`; computes SHA256 + `size_bytes`; writes
`SHA256SUMS` and contract-v1 `manifest.json`. `--merge-manifest` preserves
prior releases of the same package and refuses a manifest for a different
package (starts fresh with a warning instead of mixing packages).

**Bug found by running the acceptance check:** the arch allowlist initially
reused the package pattern `^[a-z0-9][a-z0-9-]*$`, which rejects
`linux-x86_64` (underscore):

```text
generate-manifest: error: invalid --arch 'linux-x86_64': must match ^[a-z0-9][a-z0-9-]*$
GEN:1
```

Fixed with a dedicated arch pattern `^[a-z0-9][a-z0-9_-]*$` (regression test
lands in Milestone 7). After the fix:

```text
$ python3 -B -m py_compile pkg/generate-manifest.py
PYCOMPILE:0
$ python3 pkg/generate-manifest.py --package libosmos --version 0.21.1 \
    --arch linux-x86_64 --tarball .../libosmos-0.21.1-linux-x86_64.tar.zst \
    --binaries bin/osmos-api,bin/osmos-serve \
    --rocm-version 10.3.0a20261126 --out-dir ...
wrote .../out/manifest.json
wrote .../out/SHA256SUMS
GEN:0
$ (cd out && sha256sum -c SHA256SUMS)
libosmos-0.21.1-linux-x86_64.tar.zst: OK
SUMCHECK:0
```

Merge/invalid-input spot checks:

```text
MERGE:0            # releases keys after merge: ["0.21.1", "0.22.0"]
generate-manifest: error: invalid --package 'Bad_Pkg': must match ^[a-z0-9][a-z0-9-]*$
BADPKG:1
generate-manifest: error: tarball not found: .../nope.tar.zst
MISSING:1
```

Acceptance: **PASS**.

## Milestone 4: Implement `pkg/validate-standalone.py`

Wrote `pkg/validate-standalone.py`: validates contract-v1 manifest shape
(schema_version, package allowlist, safe filename, 64-hex sha256,
size_bytes, binaries list), `SHA256SUMS` against tarball bytes, extracts the
tarball, and checks every listed ELF binary for `$ORIGIN` in `RUNPATH`/`RPATH`
(via `readelf -d`) with zero Homebrew-prefix references. Non-ELF entries
(scripts such as kyojin's wrappers, symlinks) are skipped for the RPATH check;
`--allow-no-elf` opts script-only packages in explicitly.

Acceptance (fixtures built with gcc + a simulated Linuxbrew RUNPATH):

```text
$ python3 -B -m py_compile pkg/validate-standalone.py
PYCOMPILE:0
--- good fixture ($ORIGIN/../lib) ---
OK: .../good/manifest.json (heretek-demo-1.0.0-linux-x86_64.tar.zst)
GOOD:0
--- bad fixture (/home/linuxbrew RPATH) ---
FAIL: bin/heretek-demo: RUNPATH/RPATH references the Homebrew prefix: '/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib'
FAIL: bin/heretek-demo: RUNPATH/RPATH lacks $ORIGIN: '/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib'
BAD:1
```

Acceptance: **PASS**.

## Milestone 5: Implement `pkg/build-standalone.sh`

Wrote `pkg/build-standalone.sh` (`set -euo pipefail`): copies the input
prefix to a private staging dir (caller's tree is never mutated), rewrites
ELF RPATHs with patchelf (`bin/` → `'$ORIGIN/../lib'`, `lib/` → `'$ORIGIN'`,
ELF-filtered via `readelf -h`), packs with `tar | zstd -T0 -19`, then runs
`generate-manifest.py` + `validate-standalone.py`. Supports `--dry-run`
(skip rewrites, still pack/generate/validate — for CI smoke fixtures) and
`--merge-manifest`. Refuses to overwrite an existing output tarball.
`$ORIGIN` is always single-quoted; ShellCheck SC2016 on those calls is
suppressed narrowly with a comment explaining why.

Acceptance (compiled fixture prefix with a simulated Linuxbrew RUNPATH):

```text
$ bash -n pkg/build-standalone.sh && shellcheck pkg/build-standalone.sh
SHELLCHECK:0
$ bash pkg/build-standalone.sh --package heretek-demo --version 1.0.0 \
    --input-dir <prefix> --out-dir <out>
rpath: $ORIGIN/../lib -> .../bin/heretek-demo
rpath: $ORIGIN -> .../lib/libdemo.so
built .../heretek-demo-1.0.0-linux-x86_64.tar.zst
wrote .../manifest.json
wrote .../SHA256SUMS
OK: .../manifest.json (heretek-demo-1.0.0-linux-x86_64.tar.zst)
BUILD:0
$ readelf -d <out>/extracted/bin/heretek-demo | grep RUNPATH
 0x000000000000001d (RUNPATH)            Library runpath: [$ORIGIN/../lib]
$ <out>/extracted/bin/heretek-demo
RUN:0
```

Dry-run against the same unrewritten fixture fails validation as designed
(`--allow-no-elf` only waives the no-ELF check, not RPATH failures):

```text
FAIL: bin/heretek-demo: RUNPATH/RPATH references the Homebrew prefix: '/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib'
FAIL: bin/heretek-demo: RUNPATH/RPATH lacks $ORIGIN: '/home/linuxbrew/.linuxbrew/opt/rocm-runtime/lib'
DRY:1
OVERWRITE_GUARD:1   # refused to overwrite an existing tarball
```

Acceptance: **PASS** (the end-to-end build lives in
`tests/test_standalone_pkg.py` from Milestone 7).

## Milestone 6: Add `.github/workflows/build-standalone.yml`

Created the workflow: `workflow_dispatch` (package choice + optional
version), `push` on `pkg/**`/`Formula/**`/workflow path, `pull_request` on
`pkg/**`/tests/workflow path, and `release: published`. Actions are
SHA-pinned: `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`
(repo convention), `actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0`
(repo convention), `actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4.6.2`
(verified via GitHub API; no prior use in this repo). Top-level
`permissions: {}`; `validate` job is `contents: read`, `publish` is
`contents: write` only.

- `validate` job (ubuntu-latest): checkout (`persist-credentials: false`),
  registry jq check, `tests/test_standalone_pkg.py` (lands in M7),
  shellcheck, actionlint, and a `--dry-run` smoke build + `sha256sum -c`.
- `publish` job (dispatch/release only, `needs: validate`): resolves
  package/version from inputs or `pkg/packages.json`, builds from a
  Homebrew prefix under `RUNNER_TEMP`, uploads artifacts, and publishes
  versioned + rolling `latest` GitHub Releases via `gh release`
  (`--clobber` on re-runs). **Bottle-prefix ingestion is not wired yet**: if
  no built prefix exists the job fails loudly rather than publishing an
  empty package. First live publish is `not verified`.

Acceptance:

```text
$ python3 -c 'import yaml; yaml.safe_load(open(".github/workflows/build-standalone.yml"))'
YAML OK
$ actionlint .github/workflows/build-standalone.yml
ACTIONLINT:0
jobs: ['publish', 'validate']
validate perms: {'contents': 'read'}
publish perms: {'contents': 'write'}
```

actionlint initially flagged SC2129 (style) in the resolve step; fixed by
grouping the `${GITHUB_OUTPUT}` appends. Acceptance: **PASS**.

## Milestone 7: Write `tests/test_standalone_pkg.py` & Final Verification

Added `tests/test_standalone_pkg.py` (15 tests): registry shape + pins
cross-check, libosmos binaries against the formula, manifest generation
(dummy tarball, `linux-x86_64` arch regression, invalid package, name
mismatch, merge), validator pass / Linuxbrew-RPATH rejection / tampered-SHA
rejection / tampered-tarball rejection, end-to-end build (patchelf rewrite,
manifest, extracted binary runs), dry-run smoke build, overwrite refusal,
and workflow YAML/permissions/pinning checks. ELF tests compile fixtures
with gcc and skip cleanly without a compiler/patchelf/readelf/zstd.

Two test-harness bugs were found and fixed while bringing the suite green
(product code unchanged): binary tar output must not pass through text
decoding (`pack()` now uses a file), and the workflow pin assertion must
forbid `@v<digit>` tags without matching SHA prefixes.

Final verification:

```text
$ python3 -m unittest discover -s tests -p 'test_*.py'
UNITTEST:0
Ran 76 tests in 1.845s
OK (skipped=7)

$ python3 -m pytest tests/ -q
86 passed, 7 skipped in 3.25s

$ shellcheck pkg/build-standalone.sh
SHELLCHECK:0
$ actionlint .github/workflows/build-standalone.yml
ACTIONLINT:0
$ git diff --check
DIFFCHECK:0
$ python3 -c 'import json; d=json.load(open("pkg/packages.json")); assert set(["rocm-runtime","libosmos","gufo","kyojin"]).issubset(d["packages"])'
M2:0
```

Acceptance: **PASS**. Definition of Done: `pkg/packages.json`,
`pkg/build-standalone.sh`, `pkg/generate-manifest.py`,
`pkg/validate-standalone.py`, `.github/workflows/build-standalone.yml`,
and `tests/test_standalone_pkg.py` are implemented and verified;
`shellcheck` and `git diff --check` pass; this file records real command
outputs. `not verified`: live GitHub Release publication (publish job's
bottle-prefix ingestion is unwired by design) and containerized
`debian:bookworm-slim` Spike 3.

