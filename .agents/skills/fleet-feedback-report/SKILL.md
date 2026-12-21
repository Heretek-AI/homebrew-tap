---
name: fleet-feedback-report
description: Report issues, workflow gaps, skill defects, Lefthook/hook bugs, or repeated SonarQube/linter findings in shared Heretek-AI CI or skills to Heretek-AI/.github/issues. Use when encountering broken reusable workflows, missing fleet tooling, stale skill instructions, or recurring SonarQube findings across repositories.
license: MIT
compatibility: opencode claude codex copilot
metadata:
  audience: maintainers-and-agents
  workflow: fleet-feedback
  opencode/slash: "true"
---

# Fleet CI, Skills & SonarQube Feedback Reporter

Reports defects, missing capabilities, and recurring static-analysis noise in shared `Heretek-AI/.github` assets (reusable workflows, Lefthook templates, Claude hooks, shared skills, and org-wide SonarQube/linter rules) to [`Heretek-AI/.github/issues`](https://github.com/Heretek-AI/.github/issues) so fixes land once across the entire fleet.

## When to Use

Autoload and follow this skill whenever you encounter any of the following in any `Heretek-AI` repository:

- A shared reusable workflow (`Heretek-AI/.github/.github/workflows/*.yml`) fails due to a bug, broken action version, wrong runner assumption, or missing stack support.
- A fleet-synced `lefthook.yml`, `.claude/hooks/*.sh`, or `.claude/settings.json` rule misfires, blocks valid work, or misses a real failure.
- A shared skill under `.agents/skills/*/SKILL.md` contains stale flags, inaccurate commands, or missing steps.
- **Repeated SonarQube findings** (or repeated `fallow`, `cargo-deny`, `zizmor`, `actionlint`, or CodeQL findings) that appear across PRs/repos due to missing org-wide config, rule misconfiguration, or template defaults — rather than a one-off bug in the current PR.

## Steps

1. **Deduplicate first.** Search open issues in `Heretek-AI/.github` before creating a new one:

   ```bash
   gh issue list --repo Heretek-AI/.github --state open --search "<rule-id or workflow/skill name>"
   ```

   If a matching open issue already exists, append your new repo/PR evidence with `gh issue comment <number> --repo Heretek-AI/.github --body "..."` instead of opening a duplicate.

2. **Collect minimal, sanitized evidence.** Gather:
   - Origin repository, PR/issue link, and failing workflow run URL (if applicable).
   - Exact shared asset path (e.g., `.github/workflows/dead-code-and-deps.yml`, `templates/lefthook/rust-bun.yml`, `skills/<name>/SKILL.md`) or exact SonarQube rule key (e.g., `rust:S1234`, `python:S3776`).
   - Trimmed verbatim error output or finding count.
   - **Never** include secrets, tokens, or machine-local paths (`/home/<user>/...`, `/Users/<user>/...`, `file:///...`).

3. **File the issue in `Heretek-AI/.github`.** Use a clear prefix (`ci:`, `skills:`, `lefthook:`, or `sonarqube:`):

   ````bash
   gh issue create --repo Heretek-AI/.github \
     --title "<area>: <concise summary>" \
     --body "$(cat <<'EOF'
   ## Origin
   - Repository / PR: `<owner/repo>#<pr>`
   - Workflow Run / SonarQube Link: `<url>`

   ## Affected Shared Asset or Rule
   - `<path in Heretek-AI/.github or SonarQube rule key>`

   ## Observed Issue / Repeated Finding
   ```text
   <trimmed verbatim output>
   ```

   ## Expected Behavior / Suggested Fix
   <concise root-cause fix for Heretek-AI/.github>
   EOF
   )"
   ````

4. **Do not bypass gates locally.** Continue working on your current repository without suppressing findings (`NOSONAR`, `@ts-ignore`, `--no-verify`, `LEFTHOOK=0`). Reference the filed `Heretek-AI/.github#<N>` issue in your PR description or `docs/NOTES.md` if the gap affects your PR.

## Gotchas

- Only report **shared** CI, skill, hook, or recurring SonarQube/template issues to `Heretek-AI/.github/issues` — ordinary bugs in a single repository's application code belong in that repository's own issue tracker.
- If `gh` is unavailable or lacks write access to `Heretek-AI/.github`, record the exact issue draft in `docs/NOTES.md` and surface it to the user so it is not lost.
