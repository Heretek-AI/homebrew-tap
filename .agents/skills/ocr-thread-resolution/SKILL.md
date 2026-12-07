---
name: ocr-thread-resolution
description: Clear unresolved PR review threads (including OCR inline threads) so Tier 1 branch protection lets the PR merge. Use when a PR is blocked on review threads, after pushing fixes to an OCR-reviewed PR, or before merging any PR in a Heretek-AI repository.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: github-pr
  opencode/slash: "true"
---

# OCR Thread Resolution

Tier 1 rulesets set `required_review_thread_resolution: true`
(`templates/rulesets/tier1-main.json`). GitHub blocks merge while **any**
review thread is unresolved — including OCR's inline threads. OCR runs with
`resolve_outdated: 'true'`, so it auto-resolves its own outdated threads, but
live findings still need a human or agent to fix the code or reply with a
reason.

## Steps

1. **List unresolved threads.** From the repository root:

   ```bash
   bash scripts/ocr/list-unresolved-threads.sh <owner/repo> <pr-number>
   ```

   When working in a fleet clone the script lives in the `.github` checkout;
   use its path there (e.g. `bash /path/to/.github/scripts/ocr/list-unresolved-threads.sh`).
   Stdout is one JSON object per unresolved thread (`id`, `path`, `line`,
   `isOutdated`, `author`, `body` truncated to 500 chars, `url`); the count
   goes to stderr. Exit status is always 0 in list mode, so piping to `jq`
   is safe.

2. **Fix or reply, per thread.** For each thread, do exactly one of:
   - Fix the code, commit, and push; or
   - Reply on the thread with a written justification (why the finding does
     not apply), then resolve.

3. **Resolve deliberately.** Resolve one thread at a time after its fix or
   reply is in place:

   ```bash
   bash scripts/ocr/list-unresolved-threads.sh --resolve <thread-id> --confirm
   ```

   The `--confirm` flag is mandatory; the script refuses without it.

4. **Re-run to zero.** Repeat step 1 until the stderr count reads
   `unresolved_threads=0`.

5. **Wait for all asynchronous review waves and re-check.** Pushing fixes
   triggers OCR again in incremental mode, and companion bots (CodeRabbit,
   Sourcery, CodeQL) may post new threads after initial CI checks turn green.
   Re-run step 1 once all review checks settle, and repeat until
   `unresolved_threads=0` holds after the final push.

## Gotchas

- Never resolve a thread without a code fix or a written reason on the thread.
- Never bulk-resolve: resolve one thread at a time so each fix-or-reason is
  auditable.
- Outdated OCR threads are auto-resolved by OCR in `resolve_outdated: 'true'`
  mode; do not hand-resolve a thread OCR is about to clear — re-run the
  list script after the OCR run instead.
- `required_review_thread_resolution` counts threads from every reviewer,
  not just OCR. Human threads need the same fix-or-reply treatment.
