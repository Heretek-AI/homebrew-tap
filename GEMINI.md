# Gemini agent instructions

Canonical instructions live in [`AGENTS.md`](AGENTS.md) — read it first,
along with [`CONTRIBUTING.md`](CONTRIBUTING.md) and, for packaging work,
[`docs/ARCHITECTURE_SPEC.md`](docs/ARCHITECTURE_SPEC.md).

Quick reminders (AGENTS.md wins on any conflict):

- Dual-output pipeline: bottles stay; standalone `.tar.zst` + `manifest.json`
  v1 ship via `pkg/build-standalone.sh` with `$ORIGIN/../lib` RPATHs.
- Ruleset 26652457 on `main` requires zero approvals; bot auto-merge gates
  in `auto-merge-bottles.yml` are the merge policy — never relax them.
- `agent:ready` is BillyOutlast-only (id `172061051`); see
  `.agents/skills/standalone-pkg-pipeline/SKILL.md` for the full contract.
- Sonar S8707/S8705/S3776 shape `pkg/*.py`; S8482/S6506/S8541/S8544 shape
  the workflows. Never suppress findings or weaken tests.
- Never commit machine-local paths; use repo-relative paths or `owner/name`.
