---
name: standalone-pkg-pipeline
description: Build, validate, or review the dual-output standalone packaging pipeline (pkg/, build-standalone workflow, manifest.json contract v1). Use when touching standalone tarballs, RPATH rewrites, manifest generation/validation, registry-only auto-merge, or Sonar path-traversal/complexity findings in pkg/.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: standalone-packaging
  opencode/slash: "true"
---

# Standalone Packaging Pipeline

Dual-output packaging: Homebrew bottles remain the `brew tap` path; the
standalone pipeline additionally publishes relocatable `.tar.zst` packages
for root consumption inside LXCs. Contract: `docs/ARCHITECTURE_SPEC.md`.

## When to Use

- Changing `pkg/build-standalone.sh`, `pkg/generate-manifest.py`,
  `pkg/validate-standalone.py`, `pkg/packages.json`, or
  `.github/workflows/build-standalone.yml`
- Debugging RPATH, DT_NEEDED, symlink, or Kyojin wrapper relocatability
- Reasoning about registry-only bot PRs, `agent:ready`, or Sonar findings
  in the pipeline files

## Pipeline invariants

1. **Artifacts.** Each publish produces
   `<pkg>-<version>-linux-x86_64.tar.zst`, `SHA256SUMS`, and
   `manifest.json` (schema v1) on both `<pkg>-<version>` and rolling
   `<pkg>-latest` GitHub Releases.
2. **RPATH.** ELF under `bin/` -> `$ORIGIN/../lib`; ELF under `lib/` ->
   `$ORIGIN` (the literal dollar-origin string; never let the shell expand
   it). No standalone ELF may reference the Homebrew prefix.
3. **DT_NEEDED resolution.** ROCm consumers (libosmos, gufo) link
   `libamdhip64.so`; the supported layout co-installs `rocm-runtime` into
   the same prefix (`--with-rocm-runtime`). The validator fails when a
   needed soname resolves from neither the package layout nor the host
   loader path.
4. **Script-only packages.** Text-only packages (kyojin) build with
   `--script-only` (forwards `--allow-no-elf`); ELF checks stay enabled
   for any ELF present. Kyojin's keg stays text-only: wrappers and
   `kyojin-version` are relativized to package-relative paths, and the
   Python/ROCm runtime stays under `var/kyojin/<variant>`, never baked in.
5. **Symlinks.** Inventory includes symlinked commands
   (`bin/<cmd>` -> `libexec/<cmd>`). The builder relativizes absolute
   in-package links and dies on dangling or escaping links; the validator
   resolves in-package links to their ELF targets and rejects escapes.
6. **Manifest v1.** `schema_version` 1; package allowlist
   `^[a-z0-9][a-z0-9-]*$`; safe-basename filename; 64-hex lowercase
   sha256; every listed ELF has `$ORIGIN` in RUNPATH/RPATH.
   `--version`/`--arch` select the validated release; defaults apply only
   when omitted. Extraction always uses a fresh directory.

## Security shaping (Sonar)

- **S8707 path traversal:** every path joining a base goes through
  `resolve_under()` (reject absolute, `..`/`.` parts, backslashes, NULs;
  resolved target must stay inside the base). Extraction uses the
  `tarfile` data filter. Direct-to-validator manifests get the same
  checks as generated ones.
- **S8705 argument injection:** `readelf`/`zstd` get `--` before paths.
- **S3776 complexity <= 15:** small linear helpers; never raise the
  ceiling or suppress.
- **S8482/S6506/S8541/S8544 workflows:** no executing remotely fetched
  installers (pinned `go install` for actionlint); `pip install` pinned
  with `--only-binary :all:`.

## Merge & label policy context

- Ruleset 26652457 on `main` requires zero approvals; bot auto-merge
  safety lives entirely in `auto-merge-bottles.yml` gates. Registry-only
  PRs (`pkg/packages.json`, label `pkg-bump`) require the bottle builders
  to trigger on that path so required checks can complete.
- `agent:ready` is BillyOutlast-only (immutable id 172061051);
  `label-guard.yml` re-reads the latest application before removal so a
  delayed unauthorized event never strips a newer authorized one.

## Verification

```bash
python3 -B -m unittest discover -s tests -p 'test_standalone_pkg.py' -v
shellcheck pkg/build-standalone.sh
jq empty pkg/packages.json
actionlint .github/workflows/build-standalone.yml   # when installed
git diff --check
```

The standalone suite is stdlib-only: it must pass without extra pip
installs (no PyYAML import). Never commit machine-local paths; use
repo-relative paths or `owner/name`.

## Gotchas

- Python `tarfile` has no zstd backend on every supported version:
  stream `zstd -d` output into `tarfile` instead of assuming `r:*` works.
- `SHA256SUMS` must accumulate every merged release entry, or
  `--version`-selected validation of older releases fails.
- Homebrew keg command links are absolute; copying the keg verbatim
  preserves host paths the data filter will (correctly) reject.
- A reused extraction directory can mask a missing declared binary with
  a stale file from a prior validation — always extract fresh.
