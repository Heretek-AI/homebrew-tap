# Heretek-AI/homebrew-tap — Agent Guide

> Canonical agent instructions for this repository. `CLAUDE.md` and
> `GEMINI.md` are thin pointers to this file; if any summary disagrees with
> this file, this file (and the project's own docs) wins.

## Scope: Linux `x86_64` compiled / AI / ROCm factory

Phase 3B restored the tap to a **Linux `x86_64`-only compiled, AI/ROCm build
factory** with 39 kept formulae: compiled/binary/AI/ROCm packages plus the
three allowlisted `script_only` AI/Elixir wrappers (`artlite`, `kyojin`,
`keila`). Migrated self-hosted web/interpreted apps are purged here and use
native installers in [`Heretek-AI/ProxmoxVE`](https://github.com/Heretek-AI/ProxmoxVE).

- **Policy:** Do not add a new `script_only: true` web/interpreted app unless
  it is explicitly allowlisted for AI/Elixir packaging (`artlite`, `kyojin`,
  `keila`).
- **CI gate:**
  `tests/test_standalone_pkg.py::TestPackagesJson::test_no_unallowlisted_script_only_packages`
  asserts the registered `script_only` set is a subset of
  `{"artlite", "kyojin", "keila"}`.

## Two-repo architecture (`homebrew-tap` ↔ `ProxmoxVE`)

`Heretek-AI/homebrew-tap` is the **automated build factory** paired with
[`Heretek-AI/ProxmoxVE`](https://github.com/Heretek-AI/ProxmoxVE). Its job
is to compile heavy source-only projects once in GitHub Actions so Proxmox
users never have to compile Rust, Go, C/C++, Elixir, or large Node/Python
stacks inside LXCs.

```text
Formula/<pkg>.rb + pkg/packages.json
  ├─► Homebrew Bottle (GHCR)          → `brew install heretek-ai/tap/<pkg>`
  └─► Standalone .tar.zst + SHA256SUMS
      + manifest.json (schema v1)     → GitHub Releases (<pkg>-<version>)
                                      → Consumed by Heretek-AI/ProxmoxVE via tap-pkg.func
```

> **Terminology note:** CLI and server apps are **Homebrew Formulae**
> (`Formula/<pkg>.rb`), not Casks (Casks are macOS GUI `.app` bundles;
> this repo has no `Casks/`). Every Proxmox-targeted package is a Formula
> registered in `pkg/packages.json` that produces a standalone `.tar.zst`
> tarball on GitHub Releases.

### Cross-repo order of operations

1. **Always land & publish here first** before opening or merging a
   `Heretek-AI/ProxmoxVE` PR that calls `tap_pkg_install <pkg>`.
2. Merging a PR that adds/updates `Formula/<pkg>.rb` or `pkg/packages.json`
   **automatically builds and publishes** the immutable `<pkg>-<version>`
   release via `.github/workflows/build-standalone.yml` (no manual `pub-*`
   branches needed).
3. Verify `<pkg>-<version>` carries all 3 assets (`manifest.json`,
   `SHA256SUMS`, `<pkg>-<version>-linux-x86_64.tar.zst`) before referencing
   `<pkg>` in `Heretek-AI/ProxmoxVE`. Legacy `<pkg>-latest` tags are frozen
   by GitHub immutable releases; `tap-pkg.func` resolves the registry version
   to the versioned release.

## Start here

- Read [`CONTRIBUTING.md`](CONTRIBUTING.md) for branch, verification,
  workflow, and bottle-publication rules.
- Edit skills only in [`.agents/skills/`](.agents/skills/). `.opencode/skills`,
  `.claude/skills`, and `.github/skills` symlink there.
- Load `standalone-pkg-pipeline` when touching `pkg/`,
  `.github/workflows/build-standalone.yml`, or
  `.github/actions/standalone-publish-shape/`.
- Load `cross-repo-contract-check` whenever a package is consumed by
  `Heretek-AI/ProxmoxVE`.
- Load `runtime-packaging-review` when a formula vendors a Python/GPU
  runtime, generates shell wrappers, or bootstraps on first use.

## Standalone packaging pipeline (data-driven)

All standalone build metadata lives **declaratively in `pkg/packages.json`**
— **never** hardcode package names in `.github/workflows/build-standalone.yml`
or `.github/actions/standalone-publish-shape/action.yml`.

| `pkg/packages.json` field | Type | Purpose |
| --- | --- | --- |
| `formula` | string | Backing `Formula/<name>.rb` (defaults to package key). |
| `version` | string | Fallback release version (formula version/tag takes precedence). |
| `arch` | string | Target arch (`linux-x86_64`). |
| `script_only` | bool | Pass `--script-only` (`--allow-no-elf`) for shell-wrapper / text-keg packages. ELF checks still run on any ELFs present. Only `artlite`, `kyojin`, and `keila` are allowlisted; new web/interpreted `script_only` packages are rejected by the CI gate. |
| `rocm_coinstall` | bool | Stage `rocm-runtime` keg and pass `--with-rocm-runtime` (`libosmos`, `gufo`, `crucible`). |
| `stage_brew_libs` | string[] | Brew kegs whose `lib/*.so*` must be copied into `<prefix>/lib/` before packaging (e.g. `keila`). |
| `validator_brew_deps` | string[] | Brew dep kegs whose `lib/` dirs are added to `LD_LIBRARY_PATH` during CI validation only (when the host LXC supplies distro libs). |
| `skip_shadow_reason` | string | Non-empty if PR shadow-build on `ubuntu-latest` cannot compile this package (e.g. `crucible` needs host ROCm SDK); shadow job falls back to `stump`. |
| `boot_probe` | object | Optional `{ "bin": "bin/...", "args": ["--version"], "env": {...}, "expect_version": true }` for extract-and-boot smoke tests. |

### Workflow triggers (`build-standalone.yml`)

- **`pull_request`**: runs `validate` (stdlib-only unit tests, ShellCheck,
  `jq`, dry-run smoke) + `shadow-publish` (non-publishing real build of one
  changed registered package, or `stump` fallback, with `permissions: {}`).
- **`push` to `main` only** (`branches: [main]`): runs `validate`, computes
  changed registered packages from `github.event.before..HEAD` (changed
  `Formula/*.rb` or existing `pkg/packages.json` entries), and automatically
  publishes their standalone releases (`max-parallel: 4`, `fail-fast: false`).
  Pushes changing the workflow/action/planner also pick up missing or outdated
  standalone releases (capped) to self-heal. Feature/bot branches never trigger
  `push` runs.
- **`schedule`**: daily (06:47 UTC) reconciliation publishes only registered
  packages whose current `<pkg>-<version>` release is missing or incomplete
  (any of tarball, `manifest.json`, `SHA256SUMS` absent), capped by
  `max_packages` (default 10) and rotated daily.
- **`workflow_dispatch`**: accepts a `string` input `packages` (single
  package name, comma-separated list, or `missing` to publish registered
  packages lacking a complete current release) — never a `choice` dropdown
  (GitHub caps `choice` at 100 items).

### Packaging invariants

- **RPATH contract:** Every ELF under `bin/` gets `patchelf --set-rpath '$ORIGIN/../lib'`;
  every ELF under `lib/` gets `'$ORIGIN'` (single-quoted in shell). Zero
  references to `/home/linuxbrew` at runtime.
- **Manifest v1 contract:** `schema_version == 1`, `package` matches
  `^[a-z0-9][a-z0-9-]*$`, safe basename `filename`, 64-hex lowercase
  `sha256`, every listed ELF has `$ORIGIN` in RPATH/RUNPATH.
- **Keep `README.md` concise:** Never append per-formula manual prose
  sections to `README.md`; put operator notes in `Formula/<pkg>.rb`
  `caveats` or `docs/<pkg>.md`. Only generated tables belong in `README.md`.
- **Keep `pkg/build-standalone.sh` clean:** Check for duplicate `relocate_*`
  functions before adding a new one.

## Auto-merge & label policies

- **Ruleset 26652457** on `main` has **zero required approvals**: bot PRs
  merge without human review once every gate in `auto-merge-bottles.yml`
  passes (label, bot author, same-repo provenance, safe paths, required
  checks for exact head SHA, `--match-head-commit`). Never relax any gate
  without a security review.
- **`agent:ready` guard:** `label-guard.yml` strips `agent:ready` unless
  applied by `BillyOutlast` (immutable GitHub user id `172061051`).

## Sonar rules that shaped `pkg/` and workflows

- **S8707 (path traversal):** Every CLI/path join goes through
  `resolve_under()` in `pkg/validate-standalone.py` and
  `pkg/generate-manifest.py`; tar extraction uses `tarfile` `data` filter.
- **S8705 (argument injection):** Pass `--` before paths to `readelf`/`zstd`.
- **S3776 (cognitive complexity ≤ 15):** Keep helpers small and linear;
  never suppress with `NOSONAR`.
- **S8482/S6506/S8541/S8544 (workflows):** No remote curl-pipe installers
  (use pinned `go install ...@v1.7.12` for `actionlint`); pin `pip install`
  with `--only-binary :all:`.

## Repository-specific invariants

- Formula edits, `.github/upstream-pins.json` (`formula_sha256`),
  `.github/validation-specs.json`, `pkg/packages.json`, and generated
  `README.md` tables move together (`python3 scripts/pin_sync.py --check`,
  `python3 scripts/generate_readme.py --check`).
- The standalone test suite (`tests/test_standalone_pkg.py`) MUST stay
  **stdlib-only** (never add top-level `import yaml` or other non-stdlib
  imports) so `build-standalone.yml` runs without pip installs.
- The `script_only` allowlist (`artlite`, `kyojin`, `keila`) is enforced by
  `test_no_unallowlisted_script_only_packages`; purge migrated
  web/interpreted formulae instead of re-adding them here.
- Never commit machine-local paths; lefthook `no-local-paths` enforces this.

## Completion gates

```bash
python3 -B -m unittest discover -s tests -p 'test_standalone_pkg.py' -v
python3 -B -m unittest discover -s tests -v
python3 scripts/pin_sync.py --check
python3 scripts/generate_readme.py --check
shellcheck pkg/build-standalone.sh scripts/test_local_tap.sh scripts/lab_standalone_test.sh scripts/lab_formula_test.sh
jq empty pkg/packages.json .github/upstream-pins.json .github/validation-specs.json scripts/port_registry.json
git diff --check
```

Inspect every status check (including SonarCloud and CodeRabbit) and
resolve review threads after verifying each finding.
