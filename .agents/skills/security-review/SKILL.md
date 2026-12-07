---
name: security-review
description: Perform a structured, evidence-grounded security review (threat model, attack surface mapping, vulnerability verification, and minimal safe patch) on a repository or pull request. Use when auditing auth, parsing, subprocess/shell execution, deserialization, secrets, or CI/supply-chain boundaries.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: security-review
  opencode/slash: "true"
---

# Structured Security Review

Conducts a disciplined, evidence-backed security review modeled on a threat-model-first methodology (scope -> attack surface -> sink/source tracing -> verification -> minimal fix). Never report speculative findings without exact file paths, line numbers, and a concrete exploit precondition.

## When to Use

- Auditing a pull request that touches authentication, authorization, cryptography, secrets, file I/O, network boundaries, subprocesses, or untrusted input parsing
- Running a periodic or pre-release security audit on a Tier 1 repository
- Triaging findings from `Trivy`, `secfoo`, `CodeQL`, or `zizmor`

## Steps

1. **Establish scope and trust boundaries.**
   - Identify the entry points that accept untrusted input (HTTP routes, CLI args, env vars, IPC, file uploads, GitHub Actions event payloads, webhooks).
   - Identify high-value assets (credentials, tokens, filesystem writes, subprocess execution, database queries, CI runner privileges).

2. **Run fast deterministic checks first (if available locally).**
   - Secrets & hygiene — pick the scanner mode that matches what you are reviewing:
     - Pre-commit or staged-change check: `gitleaks protect --staged --redact --no-banner`
     - PR branch or repository review (scans commits in range, including merge-resolution diffs, not just the index): `gitleaks detect --source . --log-opts="--diff-merges=separate $(git merge-base origin/main HEAD)..HEAD" --redact --no-banner`. Substitute the real upstream base ref (for example `origin/trunk`) and omit `--log-opts` only when you intend to scan the entire history. `--no-git` (directory mode) remains available for non-git artifacts such as release tarballs.
     - Both `protect --staged` and `detect --log-opts` are current `gitleaks` v8 flags (verified against 8.30.1). `--redact` already defaults to 100% but pass it explicitly so a future default change cannot leak secret material into the review log.
   - Dependencies & IaC: `trivy fs --scanners vuln,misconfig,secret --severity HIGH,CRITICAL .`
   - GitHub Actions: `actionlint` and `uvx zizmor@1.33.1 --format=plain .`

3. **Trace untrusted sources to dangerous sinks.**
   Check each changed or targeted component for:
   - **Injection:** shell/command (`exec`, `spawn`, `subprocess`, `eval`, template injection in GitHub Actions `run:` blocks), SQL, path traversal (`../`), SSRF, regex DoS.
   - **Path containment & symlink safety:** check for `existsSync` returning early before `lstatSync` (dangling-symlink write escape), lexical `path.resolve()` fallbacks on `ENOENT`, bare `!rel.startsWith("..")` rejecting valid `..foo` siblings (require `rel !== "" && rel !== ".." && !rel.startsWith(".." + sep) && !isAbsolute(rel)`), file opens/writes missing `O_NOFOLLOW` + `fstatSync`, and cross-OS canonicalization missing `realpathSync.native` (Windows 8.3 short paths / macOS `/var` -> `/private/var`).
   - **AuthN/AuthZ:** missing permission checks, IDOR, default-allow fallbacks, weak token comparison, overly broad `GITHUB_TOKEN` permissions.
   - **Secrets & data exposure:** hardcoded keys, secrets logged to stdout/stderr, unredacted error traces, `persist-credentials: true` on untrusted checkouts.
   - **Supply chain & deserialization:** unpinned third-party actions or downloads, unsafe YAML/pickle/JSON deserialization, prototype pollution.

4. **Verify before reporting.** The evidence bar differs by finding class:
   - **Code-execution, injection, and authentication/authorization findings** must have a reachable path from an untrusted source to the dangerous sink. No dead code, unreachable branches, or test-only fixtures; if you cannot show the path, downgrade it to an unverified observation rather than a finding.
   - **Exposed credentials and high-value secrets** are reported on exposure alone. A live credential in a readable file — tracked source, workflow `env:`, committed config, log or build artifact, PR comment — is a finding even if no application code path consumes it, because read access to the repository or artifact is enough to use it. Do not demand a source-to-sink trace here; instead prove the value is real (valid format, not an obvious placeholder or documented dummy, and not already public by design) and state the exposure surface and who can read it.
   - Document the exact file, symbol, line range, precondition, impact, and severity (`CRITICAL`, `HIGH`, `MEDIUM`, `LOW`).
   - Never run destructive exploits or execute untrusted payloads outside an isolated sandbox.

5. **Propose or apply minimal, testable fixes.**
   - Prefer structural fixes (parameterized queries, allowlists, `env:` binding, least-privilege scopes, SHA pinning) over ad-hoc regex sanitization.
   - Add or update a regression test that fails before the fix and passes after it.

## Output Format

For each verified finding, report:

- **Severity & Title:** `[HIGH] Command injection in <file>:<line>`
- **Evidence:** Exact file path and line range, plus the evidence required for the finding class — a source-to-sink trace for code-execution/injection/auth, or the exposure surface plus proof the value is live for credentials/secrets
- **Impact & Precondition:** Who can trigger it and what they gain; for an exposed secret, who can read it and what the credential grants
- **Fix:** Concrete patch or remediation step + verification test; for a secret, rotate first, then remove it from the tree and history

A live credential that grants production, CI, registry, or cloud access is at least `HIGH` even with no reachable code path; reserve `MEDIUM` for values whose exposure requires an already-privileged reader or grants no capability.
