# Agent Guide

## Start here

- Read [`CONTRIBUTING.md`](CONTRIBUTING.md) for branch, verification, workflow, and bottle-publication rules.
- Edit skills only in [`.agents/skills/`](.agents/skills/). `.opencode/skills` and `.claude/skills` are symlinks to that canonical directory.
- Use the `runtime-packaging-review` skill when a formula vendors a Python/GPU runtime, generates shell wrappers, bootstraps on first use, or changes bottle contents.

## Repository-specific invariants

- Formula behavior, [`.github/upstream-pins.json`](.github/upstream-pins.json), `.github/validation-specs.json`, and generated README sections move together. Refresh `formula_sha256` after the final formula edit.
- Kyojin's keg is text-only. Its Python/ROCm runtime belongs under `var/kyojin/<variant>`, never in the bottle.
- Generated shell is production code. Test the actual heredocs/templates, including path quoting, glob characters, lock contention, reset races, failure state, and secret redaction.
- Readiness is a lifecycle contract: validated state, runtime identity, effective package pins, SDK, compiled extension, and commit-specific source must all agree. Preflight failure preserves a working runtime; mutation invalidates it.
- Launch commands take a shared variant lock through `exec`; setup/reset take the exclusive lock. Multiple launches may coexist, but repair waits for active commands to exit.
- `generate_readme.py` reads `brew info` from Homebrew's installed tap. If the local tap is stale, sync the formula into that tap or use `scripts/test_local_tap.sh` before trusting `--check`.

## Completion gates

- Run the relevant formula audit/test/linkage checks, both Python suites, README generation check, YAML parsing, and `git diff --check`.
- Inspect every status check, including SonarCloud and CodeRabbit; green bottle builds alone are not merge-ready.
- Resolve both current and outdated review-agent threads after verifying each finding. If inline replies are forbidden, post one consolidated PR comment with commit and test evidence.
- Bottle publication is complete only after GHCR artifacts and the generated `bottle-bootstrap` PR are verified.
