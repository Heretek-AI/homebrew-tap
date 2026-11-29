---
name: runtime-packaging-review
description: Review and verify Homebrew formulae that vendor Python/GPU runtimes, generate shell wrappers, bootstrap on first use, or change bottle contents. Use when moving runtimes out of a keg, changing runtime lifecycle/state handling, or diagnosing brew linkage failures.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: homebrew-runtime-packaging
  opencode/slash: "true"
---

# Runtime Packaging Review

Treat generated shell, runtime state, and bottle boundaries as one lifecycle. A green `brew install` is not enough: `brew linkage` scans every ELF in the keg, and first-run code can fail later on paths, locks, credentials, or upgrades that CI never exercises.

## When to Use

- Moving a virtualenv, SDK, compiler, or native extension out of a Homebrew keg
- Adding first-run bootstrap, repair, reset, status, or device-probe commands
- Changing generated wrappers, runtime identity, package pins, or state files
- Investigating missing-library bottle failures or review findings in runtime packaging

## Steps

1. **Draw the runtime boundary.**
   - List what enters the keg and what stays under `var/<formula>/<variant>`.
   - Keep heavyweight Python/GPU payloads outside the bottle when Homebrew linkage would otherwise scan them.
   - Completion: the expected keg file classes are explicit, and the formula comment/caveats match them.

2. **Render the real generated code.**
   - Extract the actual Ruby heredocs or templates; do not validate a hand-written approximation.
   - Run `bash -n` and ShellCheck on every generated script.
   - Exercise paths containing spaces, quotes, dollar signs, backticks, and glob characters.
   - Completion: every generated entrypoint parses, and the path/glob regressions fail before the fix and pass after it.

3. **Audit the lifecycle contract.**
   - Normalize the runtime root once for setup and wrappers; reject relative or unsafe destructive paths before early returns.
   - Allowlist variants and derive architecture/SDK settings from the installed variant.
   - Validate state schema, status, runtime identity, effective package pins, SDK root, extension, and commit-specific source before reporting readiness.
   - Preserve a ready runtime when preflight fails; invalidate readiness immediately before the first mutation.
   - Use an external per-variant lock: launches hold a shared lock through `exec`, setup/reset hold the exclusive lock, and waiters recheck readiness after acquiring it.
   - Completion: tests cover cold start, ready fast path, repair, reset, lock contention, upgrade/migration, and each failure boundary.

4. **Trace secrets and untrusted values.**
   - Shell-escape every dynamic value written into sourced shell files.
   - Keep credential-bearing URLs out of state files, logs, manifests, and metadata-helper arguments; persist a non-secret hash when identity is needed.
   - Validate reset targets and managed-state metadata before deletion.
   - Completion: a controlled failure record contains the expected non-secret identifier and no credential material.

5. **Verify the bottle and runtime interface.**
   - Install from source in a disposable tap, then run `brew test`, `brew linkage --test`, and `brew audit --strict`.
   - Inspect the keg for unexpected ELF files when the design calls for a text-only bottle.
   - Confirm read-only commands (`--help`, `--version`, status/log/probe as designed) create no runtime directory.
   - Completion: all commands exit as expected, linkage is clean, and the artifact contents match the declared boundary.

6. **Close the evidence loop.**
   - Update formula hash ledger, validation specs, README, and regression tests together.
   - Run both Python suites, YAML/JSON parsing, README generation, and `git diff --check`.
   - Resolve current and outdated review threads only after verifying each finding; record skipped findings with a concrete reason.
   - Completion: required status checks are green and no review-agent thread remains unresolved.

## Reference: failure modes worth testing

- Setup ignores `KYOJIN_VARIANT` while launch honors it.
- Reset deletes a relative or forged state path, or races setup through a lock inside the deleted directory.
- Status reports ready while launch rejects the same runtime.
- A failed repair leaves `.ready`, or a preflight failure incorrectly marks a working runtime failed.
- A ready `--check` exits before checking the GPU.
- Wrappers launch from a mutable source symlink instead of the validated commit directory.
- Bootstrap output pollutes programmatic stdout, or direct setup never writes its advertised log.
- Package/index credentials leak through `state.json` or process arguments.
- Tests create a real venv or reach the network while trying to verify a failure path.

## Gotchas

- Bash disables `errexit` inside functions called in `||` contexts; return failures explicitly from lock/acquisition helpers.
- Quote the directory separately from wildcard expansion; `compgen -G` treats glob characters in the whole path as pattern syntax.
- `/dev/kfd` proves a kernel interface exists, not that an initialized runtime is device-ready. Use an explicit skipped state for uninitialized validation.
- Sonar duplication gates count generated-template and test duplication too; factor shared helpers rather than weakening the gate.
