---
name: evidence-pr
description: Prepare and verify an evidence-backed pull request following Heretek-AI conventions. Use whenever staging changes, running pre-PR verification, writing a pull request body, or checking CI status after a push.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: github-pr
  opencode/slash: "true"
---

# Evidence-Backed Pull Request Workflow

Every pull request in a `Heretek-AI` repository must prove its claims with executed command output and explicitly state what was not run.

## When to Use

- Preparing a branch to open or update a pull request
- Writing or updating a pull request description
- Verifying that a push passes all required status checks

## Steps

1. **Work on a topic branch.** Confirm you are not on `main`:

   ```bash
   git branch --show-current
   ```

2. **Stage explicit repo-relative paths.** Never run `git add .` or `git add -A`. Verify staged files contain no machine-local paths or untracked scratch files:

   ```bash
   git status --short
   git diff --cached --stat
   ```

   Scan the staged blobs using the repository's no-local-paths patterns (not just the working files). Run from the repository root so staged files outside the current subdirectory are included:

   ```bash
   cd "$(git rev-parse --show-toplevel)"   # or prefix each call with: git -C "$(git rev-parse --show-toplevel)"

   scan_staged_paths() {
     local pattern="$1" label="$2" scan_status
     if git grep --cached -nIE "$pattern" -- .; then
       echo "ERROR: $label found in staged content." >&2
       return 1
     else
       scan_status=$?
       # git grep: 0 = matches (fail), 1 = no matches (clean), >1 = scan error (bad regex, unreadable index).
       [ "$scan_status" -eq 1 ] || return "$scan_status"
     fi
   }

   # Pattern 1 (canonical, identical to .github/workflows/hygiene.yml): high-signal
   # directories only, so CI catches these.
   PATTERN_CANONICAL='file:///(home|Users|root)/|/(home|Users)/[^/[:space:]"'"'"'`<>]+/(Projects|Documents|Desktop|Downloads|\.gemini|\.claude|\.codex|\.cursor)(/|[^A-Za-z0-9_-]|$)'

   # Pattern 2 (stricter, local-only): ANY absolute home-directory reference, so a
   # path into another checkout such as /Users/<user>/src/other-repo is caught even
   # though "src" is not one of pattern 1's high-signal directories.
   PATTERN_HOME_DIR='file:///(home|Users|root)/|(^|[^A-Za-z0-9_.-])/(home|Users)/[^/[:space:]"'"'"'`<>]+/'

   scan_staged_paths "$PATTERN_CANONICAL" "Machine-local high-signal path" || exit $?
   scan_staged_paths "$PATTERN_HOME_DIR" "Absolute home-directory path" || exit $?
   ```

   Intent: pattern 1 mirrors the CI gate exactly — a match there means the `hygiene / No machine-local paths` check will fail, so it is the blocking signal. Pattern 2 is deliberately stricter than CI and is not enforced by any workflow; clear it locally so cross-checkout references (`/Users/<user>/src/other-repo`, `file:///<home>/notes.md`) never enter review, even though CI would pass them. Non-zero statuses are propagated on purpose: `git grep` returns 1 for "no match" (clean) and a larger code for a genuine scan error, so an error fails the check instead of being read as clean.

   Resolve any matches or scan errors before claiming the no-local-paths invariant is verified.

3. **Run local pre-commit and test gates.** Execute Lefthook and the repository's canonical test command, capturing the exact output:

   ```bash
   lefthook run pre-commit
   ```

4. **Draft the PR body using executed evidence.** Populate all three required sections from `.github/pull_request_template.md`:
   - `## What and why`: Concise summary of the behavior change and motivation.
   - `## Evidence`: Exact commands executed and their trimmed verbatim stdout/stderr. Explicitly list any check or integration that was **not** run and why.
   - `## Linked issues`: Closing or tracking references (`Closes #123` or `Part of Heretek-AI/<repo>#45`).

5. **Sign off commits and verify CI after push.** Organization governance requires commit sign-off (`git commit --signoff`). After pushing, inspect every triggered workflow run:

   ```bash
   gh pr checks --watch
   ```

   Before merge, run the `ocr-thread-resolution` skill: Tier 1 rulesets set
   `required_review_thread_resolution: true`, so any unresolved review thread
   (including OCR inline threads) blocks merge.

## Gotchas

- Never claim a test passed without executing it in the current working tree.
- Never bypass hooks with `--no-verify`, `LEFTHOOK=0`, `LEFTHOOK_EXCLUDE=...`, or `git -c core.hooksPath=...` (`pre-bash-guard.sh` blocks these).
- Never silence findings with `NOSONAR` or newly skipped/focused tests (`.skip(`, `.only(`, `xit(`, `@pytest.mark.skip`); fix the root cause and include a fail-before/pass-after regression test (`stop-verify-gate.sh` blocks newly added suppressions and skips).
- After any rewrite or deletion of symbols/files, grep across `agents/`, `docs/`, `skills/`, and `tests/` to remove stale references before pushing.
- Never reference another repository by local filesystem path (`../other-repo` or `/Users/...`); always use `Heretek-AI/<repo>`.
- Merging to `main` and cutting releases are human maintainer actions unless explicitly delegated.
