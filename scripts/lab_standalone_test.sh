#!/usr/bin/env bash
# Lab-side standalone tarball verification in a clean Debian 13 container
# (root, no Linuxbrew). Downloads the published release assets, verifies
# SHA256SUMS and manifest.json, extracts into /opt/<package>, runs ldd on all
# ELF binaries, and executes boot_probe from pkg/packages.json if configured.
#
# Inputs (via environment):
#   PACKAGE       Package key in pkg/packages.json (required)
#   VERSION       Package version (optional if WORK_DIR/pkg/packages.json exists)
#   RELEASE_TAG   GitHub release tag (default: ${PACKAGE}-${VERSION})
#   WORK_DIR      Tap checkout mount point (default: /work)
#   ARCH          Target arch suffix (default: linux-x86_64)
set -euo pipefail

PACKAGE="${PACKAGE:?PACKAGE is required}"
VERSION="${VERSION:-}"
WORK_DIR="${WORK_DIR:-/work}"
ARCH="${ARCH:-linux-x86_64}"

[[ "${PACKAGE}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || {
  echo "ERROR: invalid PACKAGE name: ${PACKAGE}" >&2
  exit 1
}
[[ "${ARCH}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || {
  echo "ERROR: invalid ARCH: ${ARCH}" >&2
  exit 1
}

if command -v brew >/dev/null 2>&1 || [ -d "/home/""linuxbrew/.linuxbrew" ]; then
  echo "ERROR: Linuxbrew detected; lab_standalone_test.sh must run without Linuxbrew" >&2
  exit 1
fi

install_deps_if_missing() {
  local need_install=0
  local cmd
  for cmd in curl jq zstd tar readelf sha256sum ldd wc readlink; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
      need_install=1
      break
    fi
  done
  if [ ! -f /etc/ssl/certs/ca-certificates.crt ]; then
    need_install=1
  fi
  if [ "${need_install}" -eq 1 ]; then
    echo "=== Installing minimal Debian 13 runtime tools ==="
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y --no-install-recommends \
      ca-certificates curl jq zstd tar binutils coreutils
    rm -rf /var/lib/apt/lists/*
  fi
}

install_deps_if_missing

PACKAGES_JSON="${WORK_DIR}/pkg/packages.json"
ROCM_COINSTALL=false
if [ -f "${PACKAGES_JSON}" ]; then
  if [ -z "${VERSION}" ]; then
    VERSION="$(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].version // empty' "${PACKAGES_JSON}")"
  fi
  pkg_arch="$(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].arch // empty' "${PACKAGES_JSON}")"
  if [ -n "${pkg_arch}" ]; then
    ARCH="${pkg_arch}"
  fi
  ROCM_COINSTALL="$(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].rocm_coinstall // false' "${PACKAGES_JSON}")"
fi

[ -n "${VERSION}" ] || {
  echo "ERROR: VERSION is required (and was not found in ${PACKAGES_JSON} for ${PACKAGE})" >&2
  exit 1
}
[[ "${VERSION}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [[ "${VERSION}" != *".."* ]] || {
  echo "ERROR: invalid VERSION: ${VERSION}" >&2
  exit 1
}

RELEASE_TAG="${RELEASE_TAG:-${PACKAGE}-${VERSION}}"
[[ "${RELEASE_TAG}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [[ "${RELEASE_TAG}" != *".."* ]] || {
  echo "ERROR: invalid RELEASE_TAG: ${RELEASE_TAG}" >&2
  exit 1
}

RELEASE_BASE_URL="${RELEASE_BASE_URL:-https://github.com/Heretek-AI/homebrew-tap/releases/download/${RELEASE_TAG}}"
TARBALL="${PACKAGE}-${VERSION}-${ARCH}.tar.zst"
INSTALL_DIR="/opt/${PACKAGE}"

DL_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "${DL_DIR}"
}
trap cleanup EXIT

download_asset() {
  local asset="$1"
  local url="${RELEASE_BASE_URL}/${asset}"
  echo "Downloading ${url}..."
  if ! curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --retry-delay 2 -o "${DL_DIR}/${asset}" "${url}"; then
    echo "ERROR: missing release asset '${asset}' at ${url} (release '${RELEASE_TAG}' may not exist yet)" >&2
    exit 1
  fi
}

echo "=== Downloading standalone release assets (${RELEASE_TAG}) ==="
download_asset "manifest.json"
download_asset "SHA256SUMS"
download_asset "${TARBALL}"

echo "=== Verifying SHA256SUMS ==="
if ! grep -qE "^[0-9a-f]{64}[[:space:]]+\*?${TARBALL}$" "${DL_DIR}/SHA256SUMS"; then
  echo "ERROR: SHA256SUMS does not contain an entry for ${TARBALL}" >&2
  exit 1
fi
(cd "${DL_DIR}" && sha256sum -c SHA256SUMS)

echo "=== Validating manifest.json ==="
jq empty "${DL_DIR}/manifest.json"

actual_sha256="$(sha256sum "${DL_DIR}/${TARBALL}" | awk '{print $1}')"
actual_size="$(wc -c < "${DL_DIR}/${TARBALL}" | tr -d '[:space:]')"

manifest_check="$(jq -r \
  --arg pkg "${PACKAGE}" \
  --arg ver "${VERSION}" \
  --arg arch "${ARCH}" \
  --arg tarball "${TARBALL}" \
  --arg sha "${actual_sha256}" \
  --argjson size "${actual_size}" '
  def safe_rel:
    type == "string" and length > 0 and
    (startswith("/") | not) and (contains("..") | not) and
    (contains("\\") | not) and (test("\\s") | not);
  if type != "object" then "top level must be an object"
  elif .schema_version != 1 then "schema_version must be 1"
  elif .package != $pkg then "package mismatch: \(.package)"
  elif (.latest | type != "string" or length == 0) then "invalid latest"
  elif (.releases | type != "object" or length == 0) then "releases must be non-empty object"
  elif (.releases[.latest] | type != "object") then "latest has no releases entry"
  elif (.releases[$ver][$arch] | type != "object") then "missing releases[\($ver)][\($arch)]"
  elif .releases[$ver][$arch].filename != $tarball then "filename mismatch: \(.releases[$ver][$arch].filename)"
  elif .releases[$ver][$arch].sha256 != $sha then "sha256 mismatch"
  elif .releases[$ver][$arch].size_bytes != $size then "size_bytes mismatch"
  elif (.releases[$ver][$arch].binaries | type != "array") then "binaries must be array"
  elif ([.releases[$ver][$arch].binaries[] | safe_rel] | all | not) then "unsafe binary path in manifest"
  else "ok"
  end
' "${DL_DIR}/manifest.json")"

if [ "${manifest_check}" != "ok" ]; then
  echo "ERROR: manifest.json validation failed: ${manifest_check}" >&2
  exit 1
fi

echo "=== Extracting ${TARBALL} into ${INSTALL_DIR} ==="
rm -rf "${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
zstd -d -c -- "${DL_DIR}/${TARBALL}" | tar -xf - -C "${INSTALL_DIR}"

check_safe_under_install_dir() {
  local target="$1"
  local resolved
  resolved="$(readlink -f -- "${target}")" || {
    echo "ERROR: failed to resolve path: ${target}" >&2
    exit 1
  }
  case "${resolved}" in
    "${INSTALL_DIR}"/*) ;;
    *)
      echo "ERROR: path escapes ${INSTALL_DIR}: ${target} -> ${resolved}" >&2
      exit 1
      ;;
  esac
  printf '%s' "${resolved}"
}

check_elf_ldd() {
  local display_path="$1"
  local bin_path
  bin_path="$(check_safe_under_install_dir "${display_path}")"

  if [ ! -f "${bin_path}" ]; then
    return 0
  fi
  if ! readelf -h -- "${bin_path}" >/dev/null 2>&1; then
    echo "  [skip non-ELF] ${display_path}"
    return 0
  fi

  local dynamic_out
  dynamic_out="$(readelf -d -- "${bin_path}" 2>&1 || true)"
  if printf '%s\n' "${dynamic_out}" | grep -qi "no dynamic section"; then
    echo "  [static ELF] ${display_path}"
    return 0
  fi

  if printf '%s\n' "${dynamic_out}" | grep -qF "/home/""linuxbrew"; then
    echo "ERROR: ${display_path} RUNPATH/RPATH references Homebrew prefix" >&2
    exit 1
  fi
  if [ "${ROCM_COINSTALL}" = "true" ]; then
    if ! printf '%s\n' "${dynamic_out}" | grep -qE '\((RUNPATH|RPATH)\).*[$]ORIGIN'; then
      echo "ERROR: rocm_coinstall binary ${display_path} lacks \$ORIGIN in RUNPATH/RPATH" >&2
      exit 1
    fi
  fi

  local interp_out
  interp_out="$(readelf -l -- "${bin_path}" 2>&1 || true)"
  if printf '%s\n' "${interp_out}" | grep -qF "/home/""linuxbrew"; then
    echo "ERROR: ${display_path} PT_INTERP references Homebrew prefix" >&2
    exit 1
  fi

  local ldd_out ldd_rc
  set +e
  ldd_out="$(ldd -- "${bin_path}" 2>&1)"
  ldd_rc=$?
  set -e
  echo "  [ldd] ${display_path}"
  printf '%s\n' "${ldd_out}" | sed 's/^/    /'

  if [ "${ldd_rc}" -ne 0 ]; then
    echo "ERROR: ldd failed for ${display_path} (exit ${ldd_rc})" >&2
    exit 1
  fi
  if printf '%s\n' "${ldd_out}" | grep -qE 'not found'; then
    echo "ERROR: missing shared library in ${display_path}" >&2
    exit 1
  fi
  if printf '%s\n' "${ldd_out}" | grep -qF "/home/""linuxbrew"; then
    echo "ERROR: ${display_path} resolved shared library into Homebrew prefix" >&2
    exit 1
  fi
  if [ "${ROCM_COINSTALL}" = "true" ]; then
    if printf '%s\n' "${ldd_out}" | grep -qF "/opt/rocm"; then
      echo "ERROR: ${display_path} resolved ROCm library from /opt/rocm instead of ${INSTALL_DIR}/lib" >&2
      exit 1
    fi
    if printf '%s\n' "${ldd_out}" | grep -E 'lib(amdhip64|hsa-runtime64|roc|hip)[^[:space:]]* => ' | grep -qvF "=> ${INSTALL_DIR}/"; then
      echo "ERROR: ${display_path} resolved ROCm/HIP library outside ${INSTALL_DIR}" >&2
      exit 1
    fi
  fi
}

echo "=== Checking shared library linkage (ldd) ==="
declare -A checked_resolved=()
while IFS= read -r rel; do
  [ -n "${rel}" ] || continue
  candidate="${INSTALL_DIR}/${rel}"
  if [ ! -f "${candidate}" ]; then
    echo "ERROR: manifest binary missing or not a regular file in extracted package: ${rel}" >&2
    exit 1
  fi
  resolved="$(check_safe_under_install_dir "${candidate}")"
  if [ -z "${checked_resolved[${resolved}]+x}" ]; then
    checked_resolved["${resolved}"]=1
    check_elf_ldd "${candidate}"
  fi
done < <(jq -r --arg ver "${VERSION}" --arg arch "${ARCH}" '.releases[$ver][$arch].binaries[]' "${DL_DIR}/manifest.json")

shopt -s nullglob
for candidate in "${INSTALL_DIR}"/bin/*; do
  if [ -L "${candidate}" ] && [ ! -e "${candidate}" ]; then
    echo "ERROR: broken symlink in ${INSTALL_DIR}/bin: ${candidate}" >&2
    exit 1
  fi
  [ -f "${candidate}" ] || continue
  resolved="$(check_safe_under_install_dir "${candidate}")"
  if [ -z "${checked_resolved[${resolved}]+x}" ]; then
    checked_resolved["${resolved}"]=1
    check_elf_ldd "${candidate}"
  fi
done
shopt -u nullglob

if [ -f "${PACKAGES_JSON}" ]; then
  probe_bin="$(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].boot_probe.bin // empty' "${PACKAGES_JSON}")"
  if [ -n "${probe_bin}" ]; then
    echo "=== Running boot_probe (${probe_bin}) ==="
    if [[ "${probe_bin}" == /* ]] || [[ "${probe_bin}" == *".."* ]] || [[ "${probe_bin}" == *"\\"* ]]; then
      echo "ERROR: unsafe boot_probe.bin path: ${probe_bin}" >&2
      exit 1
    fi
    probe_target="${INSTALL_DIR}/${probe_bin}"
    check_safe_under_install_dir "${probe_target}" >/dev/null
    if [ ! -x "${probe_target}" ]; then
      echo "ERROR: boot_probe binary is not executable: ${probe_target}" >&2
      exit 1
    fi

    env_args=(-i "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
    while IFS= read -r kv; do
      [ -n "${kv}" ] && env_args+=("${kv}")
    done < <(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].boot_probe.env // {} | to_entries[] | "\(.key)=\(.value)"' "${PACKAGES_JSON}")

    probe_args=()
    while IFS= read -r arg; do
      [ -n "${arg}" ] && probe_args+=("${arg}")
    done < <(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].boot_probe.args // [] | .[]' "${PACKAGES_JSON}")

    probe_stderr="${DL_DIR}/boot_probe.stderr"
    probe_rc=0
    probe_output="$(env "${env_args[@]}" "${probe_target}" "${probe_args[@]+"${probe_args[@]}"}" 2>"${probe_stderr}")" || probe_rc=$?
    if [ -n "${probe_output}" ]; then
      printf '%s\n' "${probe_output}"
    fi
    if [ -s "${probe_stderr}" ]; then
      cat "${probe_stderr}" >&2
    fi
    if [ "${probe_rc}" -ne 0 ]; then
      echo "ERROR: boot_probe ${probe_bin} failed (exit ${probe_rc})" >&2
      exit "${probe_rc}"
    fi
    expect_ver="$(jq -r --arg pkg "${PACKAGE}" '.packages[$pkg].boot_probe.expect_version // false' "${PACKAGES_JSON}")"
    if [ "${expect_ver}" = "true" ]; then
      escaped_ver="$(printf '%s' "${VERSION}" | sed 's/[.[\\*^()+?{|$]/\\&/g')"
      if ! printf '%s\n' "${probe_output}" | grep -Eq "(^|[^0-9A-Za-z.])v?${escaped_ver}([^0-9.]|\$)"; then
        echo "ERROR: boot_probe output did not contain version ${VERSION}" >&2
        exit 1
      fi
    fi
  fi
fi

echo "=== standalone Debian 13 lab test PASS: ${PACKAGE} ${VERSION} ==="
