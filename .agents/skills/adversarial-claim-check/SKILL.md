---
name: adversarial-claim-check
description: Stress-test repository claims, version pins, packaging artifacts, and security invariants in a disposable git worktree before release or audit sign-off. Use when cutting a release, auditing shipped work, or proving an [S] invariant is guarded by tests.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: audit-verification
  opencode/slash: "true"
---

# Adversarial Claim & Release Verification

Proves that a repository's claims, dependency pins, and security invariants hold against real tools and sabotage testing in an isolated worktree without dirtying the working checkout.

## When to Use

- Verifying a repository before cutting a tagged release or publishing to npm/GHCR
- Auditing an issue labeled `audit` or `security`
- Confirming that a new test genuinely catches a broken invariant (sabotage check)

## Steps

1. **Create an isolated disposable worktree.** Never mutate the primary checkout for destructive or sabotage experiments:

   ```bash
   REPO="$(git rev-parse --show-toplevel)"
   AUDIT_TMP="$(mktemp -d -t heretek-check-XXXXXX)"
   WT_CREATED=0

   cleanup() {
     # Never `rm -rf` the worktree: Git keeps .git/worktrees/<name> metadata and the
     # path stays registered as a broken worktree until `git worktree prune` runs.
     if [ "$WT_CREATED" -eq 1 ] && ! git -C "$REPO" worktree remove --force "$AUDIT_TMP/wt"; then
       echo "ERROR: worktree cleanup failed; Git still tracks $AUDIT_TMP/wt." >&2
       echo "Recover manually: git -C '$REPO' worktree remove --force '$AUDIT_TMP/wt' && rm -rf '$AUDIT_TMP'" >&2
       echo "Then confirm with: git -C '$REPO' worktree list" >&2
       exit 1
     fi
     rm -rf "$AUDIT_TMP"
   }
   trap cleanup EXIT

   git -C "$REPO" worktree add --detach "$AUDIT_TMP/wt" HEAD && WT_CREATED=1
   ```

   The worktree is created with `-C "$REPO"` so the script works from any subdirectory. `WT_CREATED` is only set when `worktree add` succeeds, so a failed add cannot report a phantom cleanup failure. Remove the temp directory only after `git worktree remove` succeeds; a failed removal is reported with the exact recovery command instead of being suppressed with `|| :`.

2. **Verify package & lockfile truth.**
   - **Bun / Node**: Run `npm pack --dry-run` (or `bun pm pack --dry-run`) inside `"$AUDIT_TMP/wt"` and confirm every entry point (`main`, `exports`, `bin`, `files`) resolves to a built file that exists.
   - **Python (`uv`)**: Run `uv lock --check` and confirm `[tool.uv] exclude-newer = "7 days"` is respected.
   - **GitHub Actions (remote actions)**: Confirm each remote action `uses: owner/repo[/path]@ref` is pinned to a full 40-character commit SHA. Exclude local action paths (`./.github/actions/...`) and Docker references (`docker://...`) from this SHA check.
   - **GitHub Actions (reusable workflows)**: Separately confirm each remote workflow `uses: owner/repo/.github/workflows/file.yml@ref` is pinned to a full 40-character commit SHA. Exclude local workflow paths (`./.github/workflows/...`).

3. **Sabotage critical invariants (green -> red -> green).** For each security or correctness invariant changed in the PR:
   - **Baseline first.** Run the relevant test suite in the pristine worktree and require exit `0`: `git -C "$AUDIT_TMP/wt" status --porcelain` must be empty before this run. If the suite is already red, stop and fix the environment — a pre-existing or unrelated failure would otherwise satisfy the "fails after sabotage" step without proving anything.
   - Introduce a 1-line break in `"$AUDIT_TMP/wt"` (comment out the guard, invert the condition, or drop the validation check).
   - Re-run the same suite and require a non-zero exit. Confirm the failing test is the one that guards the sabotaged invariant, not an unrelated pre-existing failure.
   - Restore with `git -C "$AUDIT_TMP/wt" checkout -- .`.
   - Re-run the suite and require exit `0` again: this proves the guard is what the test observes and that the restore actually took effect.

4. **Confirm clean working tree.** Verify `git status --porcelain` on the main checkout is empty after cleanup.

## Gotchas

- A test that passes when the production guard is commented out is a lie; fix the test before merging.
- A red suite after sabotage proves nothing unless the same suite was green on the pristine worktree first; always record both runs.
- Deleting a worktree directory with `rm -rf` leaves stale metadata in `.git/worktrees/`; always go through `git worktree remove`, and surface a failed removal instead of swallowing it with `|| :`.
