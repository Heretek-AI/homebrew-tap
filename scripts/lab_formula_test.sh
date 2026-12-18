#!/usr/bin/env bash
# Lab-side per-formula validation. Intended to run inside the disposable
# Linux Homebrew container on the isolated lab runner:
#   FORMULA=<name> FORMULA_PATH=Formula/<name>.rb bash scripts/lab_formula_test.sh
#
# It copies the checked-out tap into Homebrew's Taps directory, then runs
# style, strict audit, install and the formula's own test block. Nothing is
# published and no repository token is required.
set -euo pipefail

FORMULA="${FORMULA:?FORMULA is required}"
FORMULA_PATH="${FORMULA_PATH:-Formula/${FORMULA}.rb}"
[[ "${FORMULA}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "invalid formula name: ${FORMULA}" >&2; exit 1; }
[[ "${FORMULA_PATH}" == "Formula/${FORMULA}.rb" ]] || { echo "invalid FORMULA_PATH: ${FORMULA_PATH}" >&2; exit 1; }
[[ -f "${FORMULA_PATH}" ]] || { echo "formula not found: ${FORMULA_PATH}" >&2; exit 1; }

if ! command -v brew >/dev/null 2>&1; then
  echo "brew not found in PATH" >&2
  exit 1
fi

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
export HOMEBREW_NO_ANALYTICS=1
export HOMEBREW_NO_ENV_HINTS=1

SCRATCH="$(mktemp -d)"
cleanup() { rm -rf "${SCRATCH}"; }
trap cleanup EXIT

export HOME="${SCRATCH}/home"
export XDG_CONFIG_HOME="${HOME}/.config"
mkdir -p "${HOME}" "${XDG_CONFIG_HOME}"
git config --file "${HOME}/.gitconfig" --add safe.directory '*'

tap_root="$(brew --repository)/Library/Taps/heretek-ai"
tap_dir="${tap_root}/homebrew-tap"
rm -rf "${tap_dir}"
mkdir -p "${tap_root}"
cp -a . "${tap_dir}"
cd "${tap_dir}"
brew trust heretek-ai/tap

echo "=== brew style ${FORMULA_PATH} ==="
brew style "${FORMULA_PATH}"

echo "=== brew audit --strict ${FORMULA} ==="
brew audit --strict "heretek-ai/tap/${FORMULA}"

echo "=== brew install --build-from-source ${FORMULA} ==="
brew install --build-from-source "heretek-ai/tap/${FORMULA}" || brew install "heretek-ai/tap/${FORMULA}"

echo "=== brew test ${FORMULA} ==="
brew test "heretek-ai/tap/${FORMULA}"

echo "=== brew linkage --test ${FORMULA} ==="
brew linkage --test "heretek-ai/tap/${FORMULA}"

echo "=== formula lab test PASS: ${FORMULA} ==="
