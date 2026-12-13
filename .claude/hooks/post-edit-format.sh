#!/usr/bin/env bash
# Managed by Heretek-AI/.github fleet-sync — Claude Code PostToolUse (Edit|Write) hook
# Runs fast, single-file auto-formatting/linting and checks for machine-local paths.
# Gracefully degrades (exit 0) when optional stack tools are not installed locally.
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
    pass'
  fi
}

target="$(extract_path)"
[ -z "$target" ] && exit 0
[ -f "$target" ] || exit 0

case "$target" in
  *.py | *.pyi)
    if command -v ruff >/dev/null 2>&1; then
      ruff check --fix --quiet "$target" 2>/dev/null || true
      ruff format --quiet "$target" 2>/dev/null || true
    elif command -v uv >/dev/null 2>&1; then
      uv run --quiet ruff check --fix --quiet "$target" 2>/dev/null || true
      uv run --quiet ruff format --quiet "$target" 2>/dev/null || true
    fi
    ;;
  *.php)
    if command -v mago >/dev/null 2>&1; then
      mago format "$target" >/dev/null 2>&1 || true
    fi
    if command -v php >/dev/null 2>&1; then
      php -l "$target" >/dev/null || true
    fi
    ;;
  *.js | *.jsx | *.ts | *.tsx | *.mjs | *.cjs | *.json | *.jsonc | *.css)
    if command -v biome >/dev/null 2>&1; then
      biome check --write --no-errors-on-unmatched "$target" >/dev/null 2>&1 || true
    elif command -v bunx >/dev/null 2>&1 && { [ -f "${CLAUDE_PROJECT_DIR:-.}/biome.jsonc" ] || [ -f "${CLAUDE_PROJECT_DIR:-.}/biome.json" ]; }; then
      bunx --bun @biomejs/biome check --write --no-errors-on-unmatched "$target" >/dev/null 2>&1 || true
    elif command -v oxlint >/dev/null 2>&1 && [[ "$target" != *.json && "$target" != *.jsonc && "$target" != *.css ]]; then
      oxlint "$target" >&2 || true
    elif command -v node >/dev/null 2>&1; then
      if [[ "$target" == *.json || "$target" == *.jsonc ]]; then
        node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" "$target" >/dev/null 2>&1 || true
      elif [[ "$target" == *.js || "$target" == *.mjs || "$target" == *.cjs ]]; then
        node --check "$target" >&2 || true
      fi
    fi
    ;;
  *.rs)
    if command -v rustfmt >/dev/null 2>&1; then
      rustfmt --quiet "$target" 2>/dev/null || true
    fi
    ;;
  *.c | *.cc | *.cpp | *.cxx | *.h | *.hh | *.hpp | *.hxx)
    if command -v clang-format >/dev/null 2>&1; then
      clang-format -i "$target" 2>/dev/null || true
    fi
    ;;
  *.gd)
    if command -v gdstyle >/dev/null 2>&1; then
      gdstyle fmt "$target" >/dev/null 2>&1 || true
    elif command -v gdformat >/dev/null 2>&1; then
      gdformat "$target" >/dev/null 2>&1 || true
    elif command -v gdscript-formatter >/dev/null 2>&1; then
      gdscript-formatter "$target" >/dev/null 2>&1 || true
    fi
    ;;
  *.sh)
    if command -v shfmt >/dev/null 2>&1; then
      shfmt -i 2 -ci -w "$target" 2>/dev/null || true
    fi
    if command -v shellcheck >/dev/null 2>&1; then
      shellcheck "$target" >&2 || true
    fi
    ;;
  *.toml)
    if command -v tombi >/dev/null 2>&1; then
      tombi format "$target" >/dev/null 2>&1 || true
    elif command -v taplo >/dev/null 2>&1; then
      taplo fmt "$target" >/dev/null 2>&1 || true
    fi
    ;;
  *.md)
    if command -v rumdl >/dev/null 2>&1; then
      rumdl check --fix "$target" >/dev/null 2>&1 || true
    fi
    ;;
esac

# Advisory machine-local path warning on the edited file
LOCAL_PATH_RE='file:///(home|Users|root)/|/(home|Users)/[^/[:space:]"'"'"'`<>]+/(Projects|Documents|Desktop|Downloads|\.gemini|\.claude|\.codex|\.cursor)(/|[^A-Za-z0-9_-]|$)'
if grep -nIE "$LOCAL_PATH_RE" "$target" >/dev/null 2>&1; then
  echo "WARN (Heretek-AI post-edit-format): Machine-local path detected in '$target'. Replace with a repo-relative path or owner/name." >&2
fi

exit 0
