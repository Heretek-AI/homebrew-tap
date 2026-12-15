#!/usr/bin/env bash
set -euo pipefail

# test_local_tap.sh: Validate the tap against Homebrew style, audit and tests.
# Only tracked tap paths are synced into Homebrew's tap directory; untracked
# workspace directories are never copied or deleted.
#
# HERETEK_TAP_PATH: when set, it names an isolated tap directory to sync
# into (style and the README check then also run against that copy) instead
# of Homebrew's shared installed tap, so parallel agents can each validate
# against their own copy without rsync-warring over the shared one. Point
# it at a throwaway tap under brew's Taps dir, e.g.
# "$(brew --repository)/Library/Taps/heretek-ai/homebrew-tap-<agent>":
# brew style's RuboCop config anchors its tap exclusions to Taps/*/* and
# loads the styled tap's formulae, so a copy elsewhere (e.g. /tmp) fails
# style with false duplicate-method/constant offenses against the shared
# tap. The README check passes this copy as --tap-path so formula and
# cask metadata come from the isolated copy (via its derived tap name),
# not the registered tap. Note `brew audit --tap=heretek-ai/tap` still
# resolves the installed tap registration (brew audit by path is
# disabled), so the audit step is not isolated. When unset, behavior is
# exactly as before.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BREW_BIN="${HOMEBREW_PREFIX:-/home/linuxbrew/.linuxbrew}/bin/brew"

if [[ ! -x "${BREW_BIN}" ]]
then
  BREW_BIN="$(command -v brew || true)"
fi

if [[ -z "${BREW_BIN}" ]] || [[ ! -x "${BREW_BIN}" ]]
then
  echo "[-] Error: brew command not found in PATH or /home/linuxbrew/.linuxbrew/bin/brew" >&2
  exit 1
fi

if [[ -n "${HERETEK_TAP_PATH:-}" ]]
then
  TAP_INSTALL_PATH="${HERETEK_TAP_PATH}"
  mkdir -p "${TAP_INSTALL_PATH}"
  # Absolutize now, while still in the caller's directory: step 5 cd's
  # into the tap copy, where a relative --tap-path would resolve wrongly
  # (and could not be recognised as a .../Taps/<user>/<repo> tap).
  TAP_INSTALL_PATH="$(cd "${TAP_INSTALL_PATH}" && pwd)"
else
  TAP_INSTALL_PATH="$("${BREW_BIN}" --repository)/Library/Taps/heretek-ai/homebrew-tap"
  if [[ ! -d "${TAP_INSTALL_PATH}" ]]
  then
    "${BREW_BIN}" tap heretek-ai/tap
  fi
fi

echo "=========================================="
echo " 1. Syncing tracked tap files"
echo "=========================================="
TAP_PATHS=(
  ".github"
  "Brewfiles"
  "Casks"
  "Formula"
  "LICENSE"
  "README.md"
  ".gitignore"
  "cmd"
  "scripts"
  "tests"
  "utils"
)

for path in "${TAP_PATHS[@]}"
do
  [[ -e "${TAP_DIR}/${path}" ]] || continue
  mkdir -p "$(dirname "${TAP_INSTALL_PATH}/${path}")"
  if [[ -d "${TAP_DIR}/${path}" ]]
  then
    rsync -a --delete \
      --exclude='__pycache__' \
      --exclude='*.pyc' \
      --exclude='.pytest_cache' \
      --exclude='.ruff_cache' \
      "${TAP_DIR}/${path}/" "${TAP_INSTALL_PATH}/${path}/"
  else
    cp -a "${TAP_DIR}/${path}" "${TAP_INSTALL_PATH}/${path}"
  fi
done

echo ""
echo "=========================================="
echo " 2. Running Homebrew formula, cask and command style checks"
echo "=========================================="
shopt -s nullglob
formulae=("${TAP_DIR}"/Formula/*.rb)
casks=("${TAP_DIR}"/Casks/*.rb)
commands=("${TAP_DIR}"/cmd/*.rb)
shopt -u nullglob

if [[ "${#formulae[@]}" -eq 0 ]]
then
  echo "[-] Error: no Formula/*.rb files found" >&2
  exit 1
fi

if [[ "${#commands[@]}" -eq 0 ]]
then
  echo "[-] Error: no cmd/*.rb external commands found" >&2
  exit 1
fi

echo "Discovered ${#formulae[@]} formulae, ${#casks[@]} casks and ${#commands[@]} commands."
# Style the synced tap copy, not the checkout. When both a checkout and an
# installed copy exist, Homebrew's cross-file RuboCop cops see the same
# constants and methods twice and report false duplicate/reassignment errors.
"${BREW_BIN}" style "${TAP_INSTALL_PATH}/Formula/" "${TAP_INSTALL_PATH}/cmd/"
if [[ "${#casks[@]}" -gt 0 ]]
then
  "${BREW_BIN}" style "${TAP_INSTALL_PATH}/Casks/"
fi

echo ""
echo "=========================================="
echo " 3. Running Homebrew strict audit"
echo "=========================================="
# `--tap` audits both formulae and casks in the synced tap. Run the cask
# audit explicitly as well: Homebrew skips cask audits on non-macOS hosts.
"${BREW_BIN}" audit --strict --tap=heretek-ai/tap
if [[ "${#casks[@]}" -gt 0 ]]
then
  "${BREW_BIN}" audit --cask --strict --tap=heretek-ai/tap
fi

echo ""
echo "=========================================="
echo " 4. Running Python unit tests"
echo "=========================================="
(
  cd "${TAP_DIR}"
  python3 -m unittest discover -s tests/ -v
  if python3 -c 'import pytest' >/dev/null 2>&1
  then
    python3 -m pytest tests/ -q
  else
    echo "[*] pytest not installed; skipped pytest suite."
  fi
)

echo ""
echo "=========================================="
echo " 5. Verifying generated README against synced tap metadata"
echo "=========================================="
(
  cd "${TAP_INSTALL_PATH}"
  # With HERETEK_TAP_PATH set, query metadata from the isolated copy as
  # well; otherwise generate_readme.py would read descriptions from the
  # registered heretek-ai/tap and could pass against a stale README.
  if [[ -n "${HERETEK_TAP_PATH:-}" ]]
  then
    python3 scripts/generate_readme.py --check --tap-path "${TAP_INSTALL_PATH}"
  else
    python3 scripts/generate_readme.py --check
  fi
)

echo ""
echo "[✓] Local tap validation completed successfully!"
