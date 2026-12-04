#!/usr/bin/env bash
# Managed by Heretek-AI/.github fleet-sync — Claude Code PreToolUse (Bash) guard
# Blocks destructive shell/git commands and hook-bypass flags (exit 2 + stderr).
set -euo pipefail

payload="$(cat)"

extract_command() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -r '.tool_input.command // empty'
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$payload" | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    print((d.get("tool_input") or {}).get("command") or "")
except Exception:
    sys.exit(1)'
  else
    echo "BLOCKED: Neither jq nor python3 is available to inspect Bash tool input (fail-closed)." >&2
    exit 2
  fi
}

cmd="$(extract_command)" || {
  echo "BLOCKED: Failed to parse PreToolUse JSON payload (fail-closed)." >&2
  exit 2
}

[ -z "$cmd" ] && exit 0

block() {
  echo "BLOCKED by Heretek-AI pre-bash-guard: $1" >&2
  exit 2
}

# 1. Destructive recursive deletions targeting root, home, cwd, parent, or wildcard
# shellcheck disable=SC2016
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])rm[[:space:]]+-[A-Za-z]*([rR][A-Za-z]*f|f[A-Za-z]*[rR])[A-Za-z]*[[:space:]]+(/([[:space:]]|$)|~|\.\.?([[:space:]/]|$)|\*|\$HOME)'; then
  block "Destructive 'rm -rf' targeting root, home, current/parent directory, or wildcard is prohibited."
fi

# 2. Force-pushing to git (allow --force-with-lease on non-default branches only)
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])git[[:space:]]+push([[:space:]]|$)'; then
  if printf '%s' "$cmd" | grep -Eq '([[:space:]]|^)(--force|-f)([[:space:]]|$)'; then
    block "Force-pushing with 'git push --force' / '-f' is prohibited. Use '--force-with-lease' on a feature branch."
  fi
  if printf '%s' "$cmd" | grep -Eq -- '--force-with-lease' &&
    printf '%s' "$cmd" | grep -Eq '([[:space:]])(main|master)([[:space:]]|$)'; then
    block "Force-pushing to 'main' or 'master' is prohibited."
  fi
fi

# 3. Destructive git history/worktree resets and clean
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])git[[:space:]]+reset[[:space:]]+--hard([[:space:]]|$)'; then
  block "'git reset --hard' can destroy uncommitted work. Confirm manually or stash changes first."
fi
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])git[[:space:]]+clean[[:space:]]+-[A-Za-z]*f[A-Za-z]*d|git[[:space:]]+clean[[:space:]]+-[A-Za-z]*d[A-Za-z]*f'; then
  block "'git clean -fd' permanently deletes untracked files and directories."
fi

# 4. Bypassing git/lefthook quality gates
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])git[[:space:]]+(commit|push|merge)([[:space:]].*)?[[:space:]]--no-verify([[:space:]]|$)'; then
  block "Bypassing git/Lefthook checks with '--no-verify' is prohibited."
fi

# 5. Unsafe permissions or remote-pipe shell execution
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])chmod[[:space:]]+(-R[[:space:]]+)?0?777([[:space:]]|$)'; then
  block "'chmod 777' creates world-writable files and is prohibited."
fi
if printf '%s' "$cmd" | grep -Eq '(curl|wget)[[:space:]].*\|[[:space:]]*(ba|z|da)?sh([[:space:]]|$)'; then
  block "Piping remote downloads directly to a shell ('curl|sh') is prohibited."
fi

# 6. Privileged PR merges bypassing branch protection and required reviews.
# (Deliberately no resolveReviewThread justification detection: too fragile.)
if printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' &&
  printf '%s' "$cmd" | grep -Eq '(^|[[:space:]])--admin([[:space:]=]|$)'; then
  block "'gh pr merge --admin' bypasses required reviews and branch protection and is prohibited."
fi

exit 0
