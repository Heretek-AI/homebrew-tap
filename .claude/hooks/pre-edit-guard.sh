#!/usr/bin/env bash
# Managed by Heretek-AI/.github fleet-sync — Claude Code PreToolUse (Edit|Write) guard
# Protects secrets, .env files, private keys, .git internals, and fleet-managed files (exit 2).
set -euo pipefail

payload="$(cat)"

extract_path() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -r '.tool_input.file_path // .tool_input.path // empty'
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$payload" | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    ti = d.get("tool_input") or {}
    print(ti.get("file_path") or ti.get("path") or "")
except Exception:
    sys.exit(1)'
  else
    echo "BLOCKED: Neither jq nor python3 is available to inspect Edit/Write tool input (fail-closed)." >&2
    exit 2
  fi
}

target="$(extract_path)" || {
  echo "BLOCKED: Failed to parse PreToolUse JSON payload (fail-closed)." >&2
  exit 2
}

[ -z "$target" ] && exit 0

block() {
  echo "BLOCKED by Heretek-AI pre-edit-guard: $1" >&2
  exit 2
}

base="$(basename "$target")"

# 1. Protect .env files (allow example/sample/template files)
if [[ "$base" == ".env" || "$base" == .env.* ]]; then
  case "$base" in
    .env.example | .env.sample | .env.template | .env.dist) ;;
    *) block "Direct edits to environment secret file '$target' are prohibited. Edit '.env.example' instead." ;;
  esac
fi

# 2. Protect private keys and credential files
case "$base" in
  *.pem | *.key | *.p12 | *.pfx | id_rsa | id_ed25519 | id_ecdsa | *credentials*.json | *secrets*.yaml | *secrets*.yml)
    block "Direct edits to key/credential file '$target' are prohibited."
    ;;
esac

# 3. Protect .git internals
if [[ "$target" == *"/.git/"* || "$target" == ".git/"* || "$base" == ".git" ]]; then
  block "Direct edits inside '.git/' are prohibited."
fi

# 4. Protect fleet-managed read-only configs in downstream repos (allowed in Heretek-AI/.github itself)
project_dir="${CLAUDE_PROJECT_DIR:-.}"
if [ ! -f "$project_dir/fleet-manifest.json" ]; then
  if [[ "$base" == "lefthook.yml" || "$base" == ".editorconfig" || "$base" == ".gitattributes" || "$target" == *".claude/settings.json" || "$target" == *".claude/hooks/"* ]]; then
    if [ -f "$target" ] && grep -qF "Managed by Heretek-AI/.github fleet-sync" "$target" 2>/dev/null; then
      block "'$target' is managed by Heretek-AI/.github fleet-sync. Put local overrides in 'lefthook-local.yml' or '.claude/settings.local.json'."
    fi
  fi
fi

exit 0
