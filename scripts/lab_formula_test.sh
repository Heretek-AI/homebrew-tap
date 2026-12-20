#!/usr/bin/env bash
# Lab-side per-formula validation. Intended to run inside the disposable
# Linux Homebrew container on the isolated lab runner:
#   FORMULA=<name> FORMULA_PATH=Formula/<name>.rb [IS_ROCM=true|false] bash scripts/lab_formula_test.sh
#
# It copies the checked-out tap into Homebrew's Taps directory, then runs
# style and strict audit. For non-ROCm formulae it builds from source with
# portable x86-64 flags and runs brew test + brew linkage --test. For ROCm
# formulae on non-GPU VM 140 it skips hardware install/test cleanly.
# Nothing is published and no repository token is required.
set -euo pipefail

FORMULA="${FORMULA:?FORMULA is required}"
FORMULA_PATH="${FORMULA_PATH:-Formula/${FORMULA}.rb}"
IS_ROCM="${IS_ROCM:-false}"
[[ "${FORMULA}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "invalid formula name: ${FORMULA}" >&2; exit 1; }
[[ "${FORMULA_PATH}" == "Formula/${FORMULA}.rb" ]] || { echo "invalid FORMULA_PATH: ${FORMULA_PATH}" >&2; exit 1; }
[[ -f "${FORMULA_PATH}" ]] || { echo "formula not found: ${FORMULA_PATH}" >&2; exit 1; }
case "${IS_ROCM}" in
  true|false) ;;
  *) echo "invalid IS_ROCM: ${IS_ROCM} (expected true or false)" >&2; exit 1 ;;
esac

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

if [ "${IS_ROCM}" = "true" ]; then
  echo "=== brew test ${FORMULA}: skipped (no ROCm GPU on lab VM 140) ==="
  exit 0
fi

export HOMEBREW_OPTFLAGS="${HOMEBREW_OPTFLAGS:--march=x86-64 -mtune=generic}"
export CFLAGS="${CFLAGS:--march=x86-64 -mtune=generic}"
export CXXFLAGS="${CXXFLAGS:--march=x86-64 -mtune=generic}"
export RUSTFLAGS="${RUSTFLAGS:--C target-cpu=x86-64}"
export GOAMD64="${GOAMD64:-v1}"
export CGO_CFLAGS="${CGO_CFLAGS:--march=x86-64 -mtune=generic}"

echo "=== brew install --build-from-source --build-bottle ${FORMULA} ==="
brew install --build-from-source --build-bottle "heretek-ai/tap/${FORMULA}"

echo "=== brew test ${FORMULA} ==="
brew test "heretek-ai/tap/${FORMULA}"

echo "=== brew linkage --test ${FORMULA} ==="
brew linkage --test "heretek-ai/tap/${FORMULA}"

echo "=== formula lab test PASS: ${FORMULA} ==="
