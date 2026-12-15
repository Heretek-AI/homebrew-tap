#!/usr/bin/env bash
# check_staged_validation_inputs.sh: reject unstaged validation inputs.
#
# Lefthook's port-uniqueness and pin-sync guards run validators that read
# the working tree (Formula/*.rb plus a companion ledger/registry). If a
# companion file is synchronized on disk but its change is not staged, the
# disk check passes while the commit that will be created still contains
# the stale companion. The same gap applies to further unstaged edits to
# a staged formula and to untracked files under a scanned directory: the
# validator sees bytes that will not be committed.
#
# This guard closes that gap by failing when any named validation input
# differs between the working tree and the index, or exists in the working
# tree without being in the index. Callers pass repo-relative files or
# directories; all given inputs must match the index exactly.
#
# Usage: scripts/check_staged_validation_inputs.sh <input> [<input>...]
set -euo pipefail

if [[ "$#" -eq 0 ]]; then
  echo "usage: $0 <input> [<input>...]" >&2
  exit 2
fi

repo_root="$(git rev-parse --show-toplevel)"
cd "${repo_root}"

status=0

unstaged="$(git diff --name-only -- "$@")"
if [[ -n "${unstaged}" ]]; then
  echo "ERROR: validation inputs have unstaged changes (working tree differs from the index)." >&2
  echo "Stage each input below, or revert it, before committing:" >&2
  printf '%s\n' "${unstaged}" >&2
  status=1
fi

# Untracked files never appear in `git diff`, but a validator globbing a
# directory (e.g. Formula/*.rb) would still read them.
untracked="$(git ls-files --others -- "$@")"
if [[ -n "${untracked}" ]]; then
  echo "ERROR: validation inputs exist on disk but are absent from the index (untracked)." >&2
  echo "Stage each input below, or remove it, before committing:" >&2
  printf '%s\n' "${untracked}" >&2
  status=1
fi

exit "${status}"
