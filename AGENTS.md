# Agent Guide

> Canonical agent instructions for this repository. `CLAUDE.md` and
> `GEMINI.md` are thin pointers to this file; if any summary disagrees with
> this file, this file (and the project's own docs) wins.

## Start here

- Read [`CONTRIBUTING.md`](CONTRIBUTING.md) for branch, verification, workflow, and bottle-publication rules.
- Edit skills only in [`.agents/skills/`](.agents/skills/). `.opencode/skills` and `.claude/skills` are symlinks to that canonical directory.
- Use the `runtime-packaging-review` skill when a formula vendors a Python/GPU runtime, generates shell wrappers, bootstraps on first use, or changes bottle contents.
- Use the `standalone-pkg-pipeline` skill when touching `pkg/`, `.github/workflows/build-standalone.yml`, or the standalone release contract.

## Standalone packaging pipeline (dual output)

- **Dual output.** Homebrew bottles (`Formula/*.rb`, GHCR) stay the `brew tap`
  path. The standalone pipeline adds relocatable `.tar.zst` packages for
  root consumption inside LXCs: `pkg/build-standalone.sh` +
  `pkg/packages.json` + `.github/workflows/build-standalone.yml` publish
  `<pkg>-<version>-linux-x86_64.tar.zst`, `SHA256SUMS`, and `manifest.json`
  (contract v1, see [`docs/ARCHITECTURE_SPEC.md`](docs/ARCHITECTURE_SPEC.md))
  to GitHub Releases as both `<pkg>-<version>` and rolling `<pkg>-latest`.
- **RPATH contract.** Every ELF under `bin/` gets `patchelf --set-rpath
  '$ORIGIN/../lib'`; every ELF under `lib/` gets `'$ORIGIN'`. `'$ORIGIN'`
  must stay single-quoted in shell so bash never expands it. No standalone
  binary may reference the Homebrew prefix at runtime.
- **Co-install layout.** Packages that link ROCm libraries (libosmos, gufo)
  resolve `libamdhip64.so` via `$ORIGIN/../lib`, so the supported layout
  co-installs `rocm-runtime` into the same prefix (`--with-rocm-runtime`).
  The validator fails when any `DT_NEEDED` soname resolves from neither the
  package layout nor the host loader path.
- **Script-only packages.** Text-only packages (kyojin) build with
  `--script-only`, which forwards `--allow-no-elf`; ELF RPATH and DT_NEEDED
  checks stay enabled for any ELF entries present. Kyojin's keg stays
  text-only: its Python/ROCm runtime belongs under `var/kyojin/<variant>`,
  never in the tarball, and standalone wrappers must use package-relative
  helper paths (no absolute Homebrew libexec paths).
- **Manifest v1 invariants.** `schema_version` is 1; `package` matches
  `^[a-z0-9][a-z0-9-]*$`; `filename` is a safe basename; `sha256` is 64
  lowercase hex; every listed ELF has `$ORIGIN` in RUNPATH/RPATH and no
  Homebrew-prefix reference. Binaries inventory includes symlinked commands
  (`bin/<cmd>` -> `libexec/<cmd>`), relativized to stay inside the package.
- **Registry changes are auto-mergeable.** A bot PR changing only
  `pkg/packages.json` (label `pkg-bump`) passes the `auto-merge-bottles.yml`
  safe-paths gate, and `Build Hosted Bottles` / `Build ROCm Bottles` both
  trigger on `pkg/packages.json` so the required checks can complete.

## Auto-merge policy

- **Ruleset 26652457** ("keep summer safe") is active on `main` with **zero
  required approvals**: bot PRs merge without human review once every gate
  in [`auto-merge-bottles.yml`](.github/workflows/auto-merge-bottles.yml)
  passes (label, bot author, same-repo provenance, safe paths, required
  checks for the exact head SHA, re-verified at merge time with
  `--match-head-commit`). Do not relax any gate without a security review.
- Registry 26652457 details live in GitHub Settings; this file records only
  the zero-approval posture agents must assume when reasoning about merges.

## Agent label guard

- `agent:ready` may be applied **only** by BillyOutlast (immutable GitHub
  user id `172061051`); the login alone is never sufficient evidence.
  [`label-guard.yml`](.github/workflows/label-guard.yml) strips the label
  from any other actor. The guard re-reads the latest application before
  removal, so a delayed unauthorized-event run never strips a newer
  authorized application by BillyOutlast — both orderings leave the same
  label state.

## Sonar rules that shaped `pkg/`

- **S8707 (path traversal).** Every CLI/path input that joins onto a base
  directory goes through `resolve_under()` in `pkg/validate-standalone.py`
  and `pkg/generate-manifest.py`: reject absolute paths, `..` and `.`
  components, backslashes and NULs, then require the resolved target to
  stay inside the base. Archive extraction uses the `tarfile` `data`
  filter (rejects absolute members, escaping links, special files).
  Manifests supplied directly to the validator get the same checks as
  generated ones.
- **S8705 (argument injection).** External tools (`readelf`, `zstd`) are
  invoked with `--` before any path argument so a leading-dash filename
  can never be read as an option.
- **S3776 (cognitive complexity ≤ 15).** Keep functions small and linear;
  extract helpers (`select_entry`, `validate_entry`, `parse_sums`,
  `validate_one_binary`, `check_needed`, `read_existing_sums`, ...) instead
  of raising the ceiling. Never suppress with NOSONAR or skip comments.
- **S8482/S6506/S8541/S8544 (workflows).** Never execute a remotely fetched
  installer script (no download-and-run actionlint; use the pinned
  `go install ...@v1.7.12` path). `pip install` is pinned with
  `--only-binary :all:` so only wheels install and versions are locked
  (`pytest==8.3.5`, `pyyaml==6.0.2`).

## Repository-specific invariants

- Formula behavior, [`.github/upstream-pins.json`](.github/upstream-pins.json), `.github/validation-specs.json`, and generated README sections move together. Refresh `formula_sha256` after the final formula edit.
- Kyojin's keg is text-only. Its Python/ROCm runtime belongs under `var/kyojin/<variant>`, never in the bottle.
- Generated shell is production code. Test the actual heredocs/templates, including path quoting, glob characters, lock contention, reset races, failure state, and secret redaction.
- Readiness is a lifecycle contract: validated state, runtime identity, effective package pins, SDK, compiled extension, and commit-specific source must all agree. Preflight failure preserves a working runtime; mutation invalidates it.
- Launch commands take a shared variant lock through `exec`; setup/reset take the exclusive lock. Multiple launches may coexist, but repair waits for active commands to exit.
- `generate_readme.py` reads `brew info` from Homebrew's installed tap. If the local tap is stale, sync the formula into that tap or use `scripts/test_local_tap.sh` before trusting `--check`.
- Never commit machine-local paths (home-directory or scratch paths);
  use repo-relative paths or `owner/name`. Lefthook `no-local-paths` enforces this.

## Completion gates

- Run the relevant formula audit/test/linkage checks, both Python suites, README generation check, YAML parsing, and `git diff --check`.
- For standalone changes also run: `python3 -B -m unittest discover -s tests -p 'test_standalone_pkg.py' -v`, `shellcheck pkg/build-standalone.sh`, `jq empty pkg/packages.json`, `actionlint` (when installed), and `git diff --check`. The standalone suite is stdlib-only and must run without extra pip installs.
- Inspect every status check, including SonarCloud and CodeRabbit; green bottle builds alone are not merge-ready.
- Resolve both current and outdated review-agent threads after verifying each finding. If inline replies are forbidden, post one consolidated PR comment with commit and test evidence.
- Bottle publication is complete only after GHCR artifacts and the generated `bottle-bootstrap` PR are verified.
