#!/usr/bin/env bash
# Managed by Heretek-AI/.github fleet-sync — Claude Code Stop verification gate
# Performs a fast diff-only hygiene check before Claude finishes responding.
# Respects stop_hook_active to prevent infinite Stop hook loops.
set -euo pipefail

payload="$(cat)"

# Prevent infinite Stop hook loops per Claude Code specification
stop_active="false"
if [ -n "$payload" ]; then
  if command -v jq >/dev/null 2>&1; then
    stop_active="$(printf '%s' "$payload" | jq -r '.stop_hook_active // false' 2>/dev/null || echo "false")"
  elif command -v python3 >/dev/null 2>&1; then
    stop_active="$(printf '%s' "$payload" | python3 -c 'import json,sys
try:
    print("true" if json.load(sys.stdin).get("stop_hook_active") else "false")
except Exception:
    print("false")')"
  fi
fi
[ "$stop_active" = "true" ] && exit 0

project_dir="${CLAUDE_PROJECT_DIR:-.}"
if ! git -C "$project_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  exit 0
fi

# Collect modified/staged files (fast, no untracked scan)
mapfile -t changed_files < <(
  {
    git -C "$project_dir" diff --name-only --diff-filter=ACMR 2>/dev/null || true
    git -C "$project_dir" diff --cached --name-only --diff-filter=ACMR 2>/dev/null || true
  } | sort -u
)

# --- Advisory thread reminder (never blocks) -------------------------------
# 1. Unresolved review-thread reminder. Runs even when no files changed,
# but only when `gh` and `timeout` are present and the branch has an open
# PR. Uses an inline GraphQL call mirroring
# scripts/ocr/list-unresolved-threads.sh (the fleet does not sync scripts/,
# so synced hooks cannot call that script). Capped with `timeout 5`; any
# failure skips silently.
if command -v gh >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
  (
    pr_number="$(timeout 5 gh pr view --json number --jq '.number' 2>/dev/null)" || exit 0
    case "$pr_number" in
      '' | null | *[!0-9]*) exit 0 ;;
      *) : ;;
    esac
    repo_full="$(timeout 5 gh repo view --json nameWithOwner --jq '.nameWithOwner' 2>/dev/null)" || exit 0
    case "$repo_full" in
      */*) : ;;
      *) exit 0 ;;
    esac
    owner="${repo_full%%/*}"
    name="${repo_full#*/}"
    # shellcheck disable=SC2016 # GraphQL $variables are expanded by gh, not the shell.
    threads_query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100){nodes{id isResolved isOutdated path line comments(first:1){nodes{author{login} body url}}}}}}}'
    threads_json="$(timeout 5 gh api graphql -F owner="$owner" -F name="$name" -F number="$pr_number" -f query="$threads_query" 2>/dev/null)" || exit 0
    [[ -n "$threads_json" ]] || exit 0
    if command -v jq >/dev/null 2>&1; then
      unresolved="$(printf '%s' "$threads_json" | jq '[.data.repository.pullRequest.reviewThreads.nodes[]? | select(.isResolved == false)] | length' 2>/dev/null)" || exit 0
    elif command -v python3 >/dev/null 2>&1; then
      unresolved="$(printf '%s' "$threads_json" | python3 -c 'import json,sys
try:
    nodes = json.load(sys.stdin)["data"]["repository"]["pullRequest"]["reviewThreads"]["nodes"]
    print(sum(1 for t in nodes if not t.get("isResolved")))
except Exception:
    print(0)')" || exit 0
    else
      exit 0
    fi
    case "$unresolved" in
      '' | *[!0-9]* | 0) exit 0 ;;
      *) : ;;
    esac
    echo "REMINDER (advisory, non-blocking) from Heretek-AI stop-verify-gate: PR #${pr_number} has ${unresolved} unresolved review thread(s); Tier 1 requires review-thread resolution before merge." >&2
  ) || true
fi

[ "${#changed_files[@]}" -eq 0 ] && exit 0

LOCAL_PATH_RE='file:///(home|Users|root)/|/(home|Users)/[^/[:space:]"'"'"'`<>]+/(Projects|Documents|Desktop|Downloads|\.gemini|\.claude|\.codex|\.cursor)(/|[^A-Za-z0-9_-]|$)'
DEBUG_RE='(^|[[:space:];])(breakpoint\(\)|pdb\.set_trace\(\)|debugger;)([[:space:];]|$)'
NOSONAR_RE='NOSONAR'
TEST_SKIP_RE='(\b(test|it|describe|suite)\.(skip|only)[[:space:]]*\(|\b(xit|xdescribe)[[:space:]]*\(|@(pytest\.mark\.skip|unittest\.skip)\b)'

added_diff_lines() {
  local rel="$1"
  {
    git -C "$project_dir" diff --unified=0 -- "$rel" 2>/dev/null || true
    git -C "$project_dir" diff --cached --unified=0 -- "$rel" 2>/dev/null || true
  } | grep -E '^\+[^+]' | sed 's/^+//' || true
}

issues=()
for rel in "${changed_files[@]}"; do
  [ -f "$project_dir/$rel" ] || continue
  # Skip evidence/report directories, docs, and hook/test-harness scripts themselves
  case "$rel" in
    docs/evidence/* | docs/reports/* | .omo/* | .claude/hooks/* | templates/claude/hooks/* | scripts/test/*)
      continue
      ;;
  esac
  if grep -nIE "$LOCAL_PATH_RE" "$project_dir/$rel" >/dev/null 2>&1; then
    issues+=("machine-local path in $rel")
  fi
  case "$rel" in
    *.py | *.js | *.ts | *.jsx | *.tsx | *.mjs | *.cjs)
      if grep -nE "$DEBUG_RE" "$project_dir/$rel" >/dev/null 2>&1; then
        issues+=("leftover debug breakpoint in $rel")
      fi
      ;;
  esac
  # Diff-only checks on newly added lines (never trip on pre-existing lines)
  case "$rel" in
    *.md | docs/*) ;;
    *)
      added="$(added_diff_lines "$rel")"
      if [ -n "$added" ]; then
        if printf '%s\n' "$added" | grep -qE "$NOSONAR_RE"; then
          issues+=("newly added NOSONAR suppression in $rel (fix root cause instead)")
        fi
        case "$rel" in
          *test* | *.spec.*)
            if printf '%s\n' "$added" | grep -qE "$TEST_SKIP_RE"; then
              issues+=("newly added skipped/focused test in $rel")
            fi
            ;;
        esac
      fi
      ;;
  esac
done

if [ "${#issues[@]}" -gt 0 ]; then
  echo "BLOCKED by Heretek-AI stop-verify-gate: Clean up these hygiene issues before finishing:" >&2
  for item in "${issues[@]}"; do
    echo "  - $item" >&2
  done
  exit 2
fi

# --- Advisory changed-file checks (never block) ----------------------------
# 2. Advisory changed-file checks: `gdstyle check` for changed *.gd files
# and `fallow dead-code --changed-since HEAD` for changed JS/TS files.
# Each capped with `timeout 8`, output trimmed to 20 lines to keep agent
# context small. Findings print a reminder; never block.
if command -v timeout >/dev/null 2>&1; then
  gd_files=()
  js_files=()
  for rel in "${changed_files[@]}"; do
    case "$rel" in
      *.gd) gd_files+=("$rel") ;;
      *.js | *.ts | *.jsx | *.tsx | *.mjs | *.cjs) js_files+=("$rel") ;;
      *) : ;;
    esac
  done
  if [[ "${#gd_files[@]}" -gt 0 ]] && command -v gdstyle >/dev/null 2>&1; then
    gd_out="$(cd "$project_dir" && timeout 8 gdstyle check -- "${gd_files[@]}" 2>&1 | head -20)" || true
    if printf '%s' "$gd_out" | grep -Eq '[0-9]+:[0-9]+ (warning|error)'; then
      echo "REMINDER (advisory, non-blocking) from Heretek-AI stop-verify-gate: gdstyle reported findings in changed GDScript files (first 20 lines):" >&2 || true
      printf '%s\n' "$gd_out" >&2 || true
    fi
  fi
  if [[ "${#js_files[@]}" -gt 0 ]] && command -v fallow >/dev/null 2>&1; then
    fallow_tmp="$(mktemp 2>/dev/null)" || fallow_tmp=""
    if [[ -n "$fallow_tmp" ]]; then
      if (cd "$project_dir" && timeout 8 fallow dead-code --no-cache --changed-since HEAD >"$fallow_tmp" 2>&1); then
        : # clean: stay silent
      else
        echo "REMINDER (advisory, non-blocking) from Heretek-AI stop-verify-gate: fallow dead-code exited non-zero for changes since HEAD — findings or tool error (first 20 lines):" >&2 || true
        head -20 "$fallow_tmp" >&2 || true
      fi
      rm -f "$fallow_tmp"
    fi
  fi
fi

exit 0
