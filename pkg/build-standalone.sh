#!/usr/bin/env bash
# Build a standalone .tar.zst package with relocatable $ORIGIN RPATHs.
#
#   build-standalone.sh --package <name> --version <ver> \
#       --input-dir <prefix> --out-dir <dir> [--arch linux-x86_64] \
#       [--rocm-version <ver>] [--dry-run] [--merge-manifest <manifest.json>] \
#       [--script-only] [--with-rocm-runtime <prefix>] [--allow-avx512] [--allow-avx2]
#
# Rewrites every ELF under bin/ to '$ORIGIN/../lib' and every ELF under lib/
# to '$ORIGIN', packs the prefix with zstd, then generates and validates
# SHA256SUMS + manifest.json (contract v1). --dry-run skips the patchelf
# rewrite and still packs, generates, and validates (CI smoke mode).
# PT_INTERP: source builds made on a host with Homebrew installed can carry
# Homebrew's loader (e.g. /home/linuxbrew/.linuxbrew/lib/ld.so) as the ELF
# interpreter, which does not exist inside a bare LXC. The RPATH rewrite
# normalizes any non-system interpreter to the build host's system loader
# (/lib64/ld-linux-x86-64.so.2 on linux-x86_64); the validator rejects any
# remaining Homebrew-prefix interpreter.
# NOTE: '$ORIGIN' must stay single-quoted below -- double quotes would let
# bash expand the empty $ORIGIN variable into the path string.
#
# Layout contract (Thread 9): standalone libosmos/gufo binaries link ROCm
# libraries such as libamdhip64.so. Their RUNPATH is $ORIGIN/../lib, so the
# supported install layout co-installs the rocm-runtime package into the
# SAME prefix (lib/ alongside bin/). Pass --with-rocm-runtime <prefix> to
# copy its lib/ into the staged package, or stage both packages into one
# prefix before calling this script. The validator enforces that every
# DT_NEEDED soname resolves from the package layout or the host loader path.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR"
GENERATE_MANIFEST="$PKG_DIR/generate-manifest.py"
VALIDATE_STANDALONE="$PKG_DIR/validate-standalone.py"

usage() {
  cat >&2 <<'EOF'
Usage: build-standalone.sh --package <name> --version <ver> \
           --input-dir <prefix> --out-dir <dir> [--arch linux-x86_64] \
           [--rocm-version <ver>] [--dry-run] [--merge-manifest <file>] \
           [--script-only] [--with-rocm-runtime <prefix>] \
           [--allow-avx512] [--allow-avx2]

  --package <name>        Package name (^[a-z0-9][a-z0-9-]*$)
  --version <ver>         Release version, e.g. 0.21.1
  --arch <arch>           Target arch (default: linux-x86_64)
  --input-dir <prefix>    Built prefix containing bin/ and/or lib/
  --out-dir <dir>         Directory for <pkg>-<ver>-<arch>.tar.zst + manifest
  --rocm-version <ver>    ROCm version recorded in the manifest
  --dry-run               Skip patchelf rewrites (pack, generate, validate)
  --merge-manifest <file> Merge into an existing manifest.json (same package)
  --script-only           Allow packages whose binaries are all scripts
                          (forwards --allow-no-elf; ELF RPATH checks and
                          DT_NEEDED resolution stay enabled for any ELF)
  --with-rocm-runtime <p> Co-install <p>/lib (rocm-runtime) into this package
                          so ROCm libraries resolve via $ORIGIN/../lib
  --allow-avx512          Allow AVX-512 / x86-64-v4 instructions in ELFs
  --allow-avx2            Allow x86-64-v3 (AVX2) ISA property in ELFs
  -h, --help              Show this help
EOF
}

die() {
  printf 'build-standalone: error: %s\n' "$*" >&2
  exit 1
}

PACKAGE=""
VERSION=""
ARCH="linux-x86_64"
INPUT_DIR=""
OUT_DIR=""
ROCM_VERSION=""
DRY_RUN=0
SCRIPT_ONLY=0
ALLOW_AVX512=0
ALLOW_AVX2=0
WITH_ROCM_RUNTIME=""
MERGE_MANIFEST=""

while (($#)); do
  case "$1" in
  --package)
    (($# >= 2)) || die "--package requires a value"
    PACKAGE="$2"; shift 2
    ;;
  --version)
    (($# >= 2)) || die "--version requires a value"
    VERSION="$2"; shift 2
    ;;
  --arch)
    (($# >= 2)) || die "--arch requires a value"
    ARCH="$2"; shift 2
    ;;
  --input-dir)
    (($# >= 2)) || die "--input-dir requires a value"
    INPUT_DIR="$2"; shift 2
    ;;
  --out-dir)
    (($# >= 2)) || die "--out-dir requires a value"
    OUT_DIR="$2"; shift 2
    ;;
  --rocm-version)
    (($# >= 2)) || die "--rocm-version requires a value"
    ROCM_VERSION="$2"; shift 2
    ;;
  --merge-manifest)
    (($# >= 2)) || die "--merge-manifest requires a value"
    MERGE_MANIFEST="$2"; shift 2
    ;;
  --with-rocm-runtime)
    (($# >= 2)) || die "--with-rocm-runtime requires a value"
    WITH_ROCM_RUNTIME="$2"; shift 2
    ;;
  --dry-run)
    DRY_RUN=1; shift
    ;;
  --script-only)
    SCRIPT_ONLY=1; shift
    ;;
  --allow-avx512)
    ALLOW_AVX512=1; shift
    ;;
  --allow-avx2)
    ALLOW_AVX2=1; shift
    ;;
  -h | --help)
    usage; exit 0
    ;;
  *)
    die "unknown argument: $1 (see --help)"
    ;;
  esac
done

[[ -n "$PACKAGE" ]] || die "--package is required"
[[ -n "$VERSION" ]] || die "--version is required"
[[ -n "$INPUT_DIR" ]] || die "--input-dir is required"
[[ -n "$OUT_DIR" ]] || die "--out-dir is required"
[[ -d "$INPUT_DIR" ]] || die "input dir not found: $INPUT_DIR"
[[ -f "$GENERATE_MANIFEST" ]] || die "missing generator: $GENERATE_MANIFEST"
[[ -f "$VALIDATE_STANDALONE" ]] || die "missing validator: $VALIDATE_STANDALONE"
if [[ -n "$WITH_ROCM_RUNTIME" ]]; then
  [[ -d "$WITH_ROCM_RUNTIME/lib" ]] || die "--with-rocm-runtime prefix has no lib/: $WITH_ROCM_RUNTIME"
fi

for tool in tar zstd python3; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
if ((DRY_RUN == 0)); then
  command -v patchelf >/dev/null 2>&1 || die "required tool not found: patchelf (or pass --dry-run)"
  command -v readelf >/dev/null 2>&1 || die "required tool not found: readelf (or pass --dry-run)"
fi

mkdir -p "$OUT_DIR"

is_elf_file() {
  local magic
  magic="$(head -c 4 -- "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  [[ "$magic" == "7f454c46" ]]
}

# Stage a private copy so the caller's prefix is never mutated in place.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
# Canonicalize the staging root once: with a symlinked or relative TMPDIR,
# mktemp's lexical path differs from the physical paths readlink -f
# returns in rewrite_rpath, whose containment compare would then skip
# every ELF. All later containment and relative derivations use this root.
STAGE_DIR="$(readlink -f -- "$STAGE_DIR")"
cp -a "$INPUT_DIR"/. "$STAGE_DIR"/

# Co-install layout (Thread 9): ROCm-consuming packages (libosmos, gufo)
# link libamdhip64.so etc. Copy the rocm-runtime libraries into the staged
# lib/ so $ORIGIN/../lib resolves them at runtime.
if [[ -n "$WITH_ROCM_RUNTIME" ]]; then
  mkdir -p "$STAGE_DIR/lib"
  cp -a "$WITH_ROCM_RUNTIME"/lib/. "$STAGE_DIR/lib"/
  printf 'co-install: copied ROCm libraries from %s into %s\n' "$WITH_ROCM_RUNTIME" "$STAGE_DIR/lib"
fi

# Homebrew kegs install regular files read-only (0555 binaries, 0444 libs),
# and `cp -a` preserves those modes into the stage; patchelf rewrites ELFs
# in place, so an unadjusted staged copy fails with "patchelf: open:
# Permission denied" on the first keg ELF (crawlab publish run 49643557476;
# script-only packages such as bluesky-pds never hit it because their ELF
# payloads are installed writable). Make the private staged copies
# owner-writable; the caller's prefix is left untouched. -P keeps the
# mode change on the staged tree when the input prefix contains
# symlinks: GNU find would otherwise pass each link target to chmod,
# and chmod dereferences links, so an outside target owned by the
# builder could be made owner-writable before any containment check.
# Directories are covered too: a real mode-0555 directory blocks
# `sed -i` (which creates its replacement inside that directory) and
# `mkdir -p` under it, not only symlinked ones.
find -P "$STAGE_DIR" \( -type d -o -type f \) -exec chmod u+w {} +

# Koha standalone relocation. The Homebrew keg is a text-only source
# tree under libexec/koha-src plus a self-locating launcher at
# libexec/koha (bin/koha -> libexec/koha) and pristine templates under
# share/koha/templates; there is no ELF in the keg. Two baked absolute
# paths in the launcher need rewriting for a standalone host:
#   * KOHA_PERL: the keg's perl opt-bin path -> "perl" from PATH (the
#     standalone host provides Perl 5 and the Koha module closure; the
#     launcher uses it for init-db/create-admin and starman runs from
#     PATH too). The rewrite runs whenever the launcher exists, for
#     kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
#   * KOHA_VAR_DEFAULT: the keg var path -> <package>/var/koha derived
#     from the launcher's own real location (KOHA_VAR still overrides
#     it, like WHISHPER_VAR / BLUESKY_PDS_VAR).
# The launcher already derives libexec/koha-src and share/koha from
# readlink -f of its own path, so no libexec rewrite is needed. The
# rewrites run before the bin symlink inventory and after the chmod
# u+w staging pass so sed -i can rewrite the staged launcher copy.
relocate_koha() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/koha"
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$keg/libexec" ]]; then
    die "symlinked libexec directory in staged package: $keg/libexec"
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^KOHA_PERL=.*|KOHA_PERL="perl"|' \
    -e 's|^KOHA_VAR_DEFAULT=.*|KOHA_VAR_DEFAULT="${KOHA_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/koha}"|' \
    "$launcher"
  printf 'relocated: %s (standalone perl/state paths)\n' "$launcher"
}
relocate_koha

# Kyojin standalone relocation (Thread 7). The Homebrew keg is text-only and
# embeds absolute libexec/var paths in kyojin-version and in the __LIBEXEC__
# helper-source statements of the wrappers. On a standalone host those
# paths do not exist, so rewrite them to package-relative locations before
# packing:
#   * <prefix>/libexec/kyojin-version: KYOJIN_PYTHON / KYOJIN_SOURCE_DIR /
#     KYOJIN_VAR_ROOT become standalone-relative (the runtime stays under
#     var/kyojin/<variant> next to the package; python3.12 is resolved from
#     PATH at runtime so no Homebrew prefix is required).
#   * libexec/{kyojin-common.sh,kyojin-bootstrap,kyojin-setup,kyojin-serve,
#     kyojin-bench,kyojin-convert,kyojin-chat}: "__LIBEXEC__" becomes the
#     package-relative libexec directory derived from the wrapper location.
# Only files that actually carry the Homebrew prefix are touched; the
# package stays text-only (no Python/ROCm runtime is baked in).
relocate_kyojin() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/kyojin-version"
  [[ -f "$version_file" ]] || return 0
  # Rewrite whenever the version file exists: a keg built under a
  # non-default HOMEBREW_PREFIX (e.g. /opt/brew) must relocate too, not
  # only the default /home/linuxbrew prefix (ETCwV).
  if true; then
    # Standalone config: derive the package root from this file's own
    # location, take python3.12 from PATH, keep the packaged source in
    # libexec/kyojin-src and state under var/kyojin next to the package.
    # shellcheck disable=SC2016 # $(...) must reach the file literally
    sed -i \
      -e '1i KYOJIN_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
      -e 's|^KYOJIN_PYTHON=.*|KYOJIN_PYTHON="$(command -v python3.12)"|' \
      -e 's|^KYOJIN_SOURCE_DIR=.*|KYOJIN_SOURCE_DIR="$KYOJIN_PACKAGE_ROOT/libexec/kyojin-src"|' \
      -e 's|^KYOJIN_VAR_ROOT=.*|KYOJIN_VAR_ROOT="${KYOJIN_VAR:-$KYOJIN_PACKAGE_ROOT/var/kyojin}"|' \
      "$version_file"
    printf 'relocated: %s (standalone Python/source/state paths)\n' "$version_file"
  fi
  local wrapper
  for wrapper in kyojin-common.sh kyojin-bootstrap kyojin-setup kyojin-serve kyojin-bench kyojin-convert kyojin-chat; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # Replace absolute libexec helper paths with paths derived from
      # the wrapper's own location at runtime (package-relative).
      # shellcheck disable=SC2016 # $() must reach sed literally, not expand in bash
      sed -i \
        -e 's|source "[^"]*/libexec/\([^"]*\)"|source "$(dirname -- "${BASH_SOURCE[0]}")/\1"|' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: kyojin wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_kyojin

# Whishper standalone relocation. The Homebrew keg is text plus the prebuilt
# web payload (libexec/web); whishper-version embeds absolute var/tool paths
# (WHISHPER_VAR_ROOT default, python3.12/uv/node opt bins). On a standalone
# host those paths do not exist, so rewrite them like kyojin:
#   * WHISHPER_PACKAGE_ROOT is derived from whishper-version's own location;
#     the var root defaults to <package>/var/whishper (WHISHPER_VAR still
#     overrides it via the ${WHISHPER_VAR:-...} expansion on the same line).
#   * python3.12/uv/node resolve from PATH at runtime.
#   * The wrappers bake the keg libexec path (__LIBEXEC__ inreplace) into
#     source/exec/helper invocations; relativize them to the wrapper's own
#     directory so the extracted package sources its siblings, not the keg
#     it was built from. bin/<cmd> are symlinks into libexec/, so resolve
#     BASH_SOURCE through readlink -f: dirname of the invoked bin/ path
#     would otherwise point at bin/ instead of libexec/.
# Only files that actually carry the Homebrew prefix are touched; the worker
# venv still bootstraps under var/whishper on first use and is never baked in.
# The standalone tarball is consumed as root inside LXCs, so relocation also
# sets WHISHPER_ALLOW_ROOT=1 in whishper-version: the bootstrap EUID guard
# then permits root only in the standalone build, while the Homebrew keg
# keeps the root refusal. The version-file rewrites run whenever the file
# exists, for kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9).
relocate_whishper() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/whishper-version"
  [[ -f "$version_file" ]] || return 0
  if true; then
    # shellcheck disable=SC2016 # $(...) must reach the file literally
    sed -i \
      -e '1i WHISHPER_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
      -e 's|^WHISHPER_VAR_ROOT=.*|WHISHPER_VAR_ROOT="${WHISHPER_VAR:-$WHISHPER_PACKAGE_ROOT/var/whishper}"|' \
      -e 's|^WHISHPER_WEB_DIR=.*|WHISHPER_WEB_DIR="$WHISHPER_PACKAGE_ROOT/libexec/web"|' \
      -e 's|^WHISHPER_WORKER_SRC=.*|WHISHPER_WORKER_SRC="$WHISHPER_PACKAGE_ROOT/libexec/worker-src"|' \
      -e 's|^WHISHPER_PYTHON=.*|WHISHPER_PYTHON="python3.12"|' \
      -e 's|^WHISHPER_UV=.*|WHISHPER_UV="uv"|' \
      -e 's|^WHISHPER_NODE=.*|WHISHPER_NODE="node"|' \
      -e 's|^WHISHPER_ALLOW_ROOT=.*|WHISHPER_ALLOW_ROOT=1|' \
      "$version_file"
    grep -q '^WHISHPER_ALLOW_ROOT=' "$version_file" || printf 'WHISHPER_ALLOW_ROOT=1\n' >>"$version_file"
    printf 'relocated: %s (standalone tool/state paths)\n' "$version_file"
  fi
  local wrapper
  for wrapper in whishper whishper-serve whishper-worker whishper-setup whishper-common.sh whishper-bootstrap; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # shellcheck disable=SC2016 # $() must reach sed literally, not expand in bash
      sed -i \
        -e 's|"/[^"]*/libexec/|"$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/|g' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: whishper wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_whishper

# Whisper ASR Webservice standalone relocation. The Homebrew keg is text
# only (upstream sources under libexec/src, no ELF); whisper-asr-version
# embeds absolute var/tool paths. On a standalone host those paths do not
# exist, so rewrite them like kyojin/whishper:
#   * WHISPER_ASR_PACKAGE_ROOT is derived from whisper-asr-version's own
#     location; the var root defaults to <package>/var/whisper-asr-webservice
#     (WHISPER_ASR_VAR still overrides it via the ${WHISPER_ASR_VAR:-...}
#     expansion on the same line), and the keg source dir becomes
#     package-relative under libexec/src.
#   * python3.12/uv resolve from PATH at runtime.
#   * The wrappers bake the keg libexec path (__LIBEXEC__ inreplace) into
#     source/exec/helper invocations; relativize them to the wrapper's own
#     directory so the extracted package sources its siblings, not the keg
#     it was built from. bin/<cmd> are symlinks into libexec/, so resolve
#     BASH_SOURCE through readlink -f, as in relocate_whishper.
# The standalone tarball is consumed as root inside LXCs, so relocation
# also sets WHISPER_ASR_ALLOW_ROOT=1 (appended when the version file has
# no such line): the bootstrap EUID guard then permits root only in the
# standalone build, while the Homebrew keg keeps the root refusal. The
# first-run venv still bootstraps under var/whisper-asr-webservice and is
# never baked in. The version-file rewrites run whenever the file exists,
# for kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
relocate_whisper_asr_webservice() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/whisper-asr-version"
  [[ -f "$version_file" ]] || return 0
  if true; then
    # shellcheck disable=SC2016 # $(...) must reach the file literally
    sed -i \
      -e '1i WHISPER_ASR_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
      -e 's|^WHISPER_ASR_VAR_ROOT=.*|WHISPER_ASR_VAR_ROOT="${WHISPER_ASR_VAR:-$WHISPER_ASR_PACKAGE_ROOT/var/whisper-asr-webservice}"|' \
      -e 's|^WHISPER_ASR_SRC_DIR=.*|WHISPER_ASR_SRC_DIR="$WHISPER_ASR_PACKAGE_ROOT/libexec/src"|' \
      -e 's|^WHISPER_ASR_PYTHON=.*|WHISPER_ASR_PYTHON="python3.12"|' \
      -e 's|^WHISPER_ASR_UV=.*|WHISPER_ASR_UV="uv"|' \
      -e 's|^WHISPER_ASR_ALLOW_ROOT=.*|WHISPER_ASR_ALLOW_ROOT=1|' \
      "$version_file"
    grep -q '^WHISPER_ASR_ALLOW_ROOT=' "$version_file" || printf 'WHISPER_ASR_ALLOW_ROOT=1\n' >>"$version_file"
    printf 'relocated: %s (standalone tool/state paths)\n' "$version_file"
  fi
  local wrapper
  for wrapper in whisper-asr-webservice whisper-asr-webservice-setup whisper-asr-common.sh whisper-asr-bootstrap; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # shellcheck disable=SC2016 # $() must reach the file literally
      sed -i \
        -e 's|"/[^"]*/libexec/|"$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/|g' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: whisper-asr-webservice wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_whisper_asr_webservice

# Bluesky PDS standalone relocation. The Homebrew keg is the upstream
# service/ tree plus production node_modules (better-sqlite3 .node addon
# under libexec/service) and a self-locating launcher; only two baked
# absolute paths need rewriting for a standalone host:
#   * BLUESKY_PDS_NODE: the keg's node opt-bin path -> "node" from PATH
#     (the standalone host must provide Node 24: the packaged
#     better-sqlite3 addon is a non-N-API module built for the
#     upstream Dockerfile's Node 24 major, and the launcher refuses
#     any other major before starting; no Homebrew prefix).
#   * BLUESKY_PDS_VAR_DEFAULT: the keg var path -> <package>/var/
#     bluesky-pds derived from the launcher's own real location
#     (BLUESKY_PDS_VAR still overrides it, like WHISHPER_VAR).
# The launcher already derives libexec/service from readlink -f of its
# own path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF incl. the better-sqlite3 addon. The
# rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).

# Artlite standalone relocation. The Homebrew keg is a text artifact: locked
# upstream source, shell wrappers and metadata. artlite-version embeds the
# brew python@3.12/uv opt bins and absolute libexec/var paths; on a standalone
# host those paths do not exist, so rewrite them like whishper/kyojin:
#   * ARTLITE_PACKAGE_ROOT is derived from artlite-version's own location;
#     the var root defaults to <package>/var/artlite (ARTLITE_VAR overrides).
#   * ARTLITE_SOURCE_DIR points at the packaged libexec/artlite-src tree.
#   * python3/uv resolve from PATH at runtime (the bootstrap accepts any
#     Python 3.12-3.14 from PATH, with uv-managed 3.13 fallback when the
#     system interpreter lacks Python.h, and needs cmake, a C++23 compiler,
#     pkg-config and libdrm headers from the host).
#   * The wrappers bake the keg libexec path (__LIBEXEC__); relativize every
#     quoted helper invocation to the wrapper's own resolved directory.
#   * The standalone tarball is consumed as root inside LXCs, so relocation
#     sets ARTLITE_ALLOW_ROOT=1 in artlite-version: the bootstrap EUID guard
#     then permits root only in the standalone build, while the Homebrew keg
#     keeps the root refusal. The rewrites run whenever the version file
#     exists, for kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
relocate_artlite() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/artlite-version"
  [[ -f "$version_file" ]] || return 0
  # shellcheck disable=SC2016 # $(...)/${...} must reach the file literally
  sed -i \
    -e '1i ARTLITE_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
    -e 's|^ARTLITE_SOURCE_DIR=.*|ARTLITE_SOURCE_DIR="$ARTLITE_PACKAGE_ROOT/libexec/artlite-src"|' \
    -e 's|^ARTLITE_VAR_ROOT=.*|ARTLITE_VAR_ROOT="${ARTLITE_VAR:-$ARTLITE_PACKAGE_ROOT/var/artlite}"|' \
    -e 's|^ARTLITE_PYTHON=.*|ARTLITE_PYTHON="python3"|' \
    -e 's|^ARTLITE_UV=.*|ARTLITE_UV="uv"|' \
    -e 's|^ARTLITE_ALLOW_ROOT=.*|ARTLITE_ALLOW_ROOT=1|' \
    "$version_file"
  grep -q '^ARTLITE_ALLOW_ROOT=' "$version_file" || printf 'ARTLITE_ALLOW_ROOT=1\n' >>"$version_file"
  printf 'relocated: %s (standalone Python/uv/source/state paths)\n' "$version_file"
  local wrapper
  for wrapper in artlite-common.sh artlite-bootstrap artlite-server artlite-cli artlite-bench artlite-probe; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # shellcheck disable=SC2016 # $() must reach sed literally, not expand in bash
      sed -i \
        -e 's|"/[^"]*/libexec/|"$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/|g' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: artlite wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_artlite

# InvokeAI standalone relocation. The Homebrew keg is text plus
# self-locating text launchers; invokeai-version bakes Homebrew opt-bin
# paths (python3.12, uv) and the var root. On a standalone host:
#   * INVOKEAI_PACKAGE_ROOT is derived from invokeai-version's own
#     location and the var root defaults to <package>/var/invokeai
#     (INVOKEAI_VAR still overrides it).
#   * python3.12 and uv resolve from PATH at runtime (the standalone host
#     must provide both; the Python/torch venv is still created under
#     var/invokeai/<backend> on first use and is never baked in, and the
#     bootstrap installs the pinned invokeai==7.0.0 PyPI distribution).
#   * the wrappers bake the keg libexec path (__LIBEXEC__ inreplace) into
#     source/exec/helper invocations; relativize them to the wrapper's
#     own real path (bin/<cmd> are symlinks into libexec/, so resolve
#     BASH_SOURCE through readlink -f).
# The standalone tarball is consumed as root inside LXCs, so relocation
# also sets INVOKEAI_ALLOW_ROOT=1: the bootstrap EUID guard then permits
# root only in the standalone build, while the Homebrew keg keeps the root
# refusal. The version-file rewrites run whenever the file exists, for
# kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with
# kyojin/whishper).
relocate_invokeai() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/invokeai-version"
  [[ -f "$version_file" ]] || return 0
  # shellcheck disable=SC2016 # $(...) must reach the file literally
  sed -i \
    -e '1i INVOKEAI_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
    -e 's|^INVOKEAI_PYTHON=.*|INVOKEAI_PYTHON="python3.12"|' \
    -e 's|^INVOKEAI_UV=.*|INVOKEAI_UV="uv"|' \
    -e 's|^INVOKEAI_VAR_ROOT=.*|INVOKEAI_VAR_ROOT="${INVOKEAI_VAR:-$INVOKEAI_PACKAGE_ROOT/var/invokeai}"|' \
    -e 's|^INVOKEAI_ALLOW_ROOT=.*|INVOKEAI_ALLOW_ROOT=1|' \
    "$version_file"
  grep -q '^INVOKEAI_ALLOW_ROOT=' "$version_file" || printf 'INVOKEAI_ALLOW_ROOT=1\n' >>"$version_file"
  printf 'relocated: %s (standalone tool/state paths)\n' "$version_file"
  local wrapper
  for wrapper in invokeai-common.sh invokeai-bootstrap invokeai-setup invokeai-web invokeai; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # shellcheck disable=SC2016 # $() must reach sed literally, not expand in bash
      sed -i \
        -e 's|"/[^"]*/libexec/|"$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/|g' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: invokeai wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_invokeai

relocate_bluesky_pds() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/bluesky-pds"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^BLUESKY_PDS_NODE=.*|BLUESKY_PDS_NODE="node"|' \
    -e 's|^BLUESKY_PDS_VAR_DEFAULT=.*|BLUESKY_PDS_VAR_DEFAULT="${BLUESKY_PDS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/bluesky-pds}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
}
relocate_bluesky_pds

# MusicBrainz Server standalone relocation. The Homebrew keg is a text-only
# Docker Compose wrapper: upstream musicbrainz-docker deployment files under
# share/musicbrainz-server/docker-stack plus a self-locating libexec launcher
# (bin/musicbrainz-server symlinks into it). Two baked absolute paths need
# rewriting for a standalone host:
#   * MUSICBRAINZ_SERVER_STACK: the keg pkgshare docker-stack path ->
#     <package>/share/musicbrainz-server/docker-stack derived from the
#     launcher's own real location.
#   * MUSICBRAINZ_SERVER_VAR: the keg var root -> <package>/var/
#     musicbrainz-server (MUSICBRAINZ_SERVER_VAR / MUSICBRAINZ_SERVER_ENV_FILE
#     still override it at runtime).
# There is no ELF anywhere in the keg; Docker Engine + Compose v2 (plus bash
# and openssl or od for secret generation, curl for the probe) are host
# requirements. The rewrites run whenever the launcher exists, for kegs built
# under any HOMEBREW_PREFIX (kyojin/whishper/bluesky-pds parity).
relocate_musicbrainz_server() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/musicbrainz-server"
  [[ -f "$launcher" ]] || return 0
  # Materialize a symlinked launcher before editing so only the staged copy
  # is ever modified (whishper/openregex parity).
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # ${...} must reach the file literally
  sed -i \
    -e 's|^MUSICBRAINZ_SERVER_STACK=.*|MUSICBRAINZ_SERVER_STACK="${MUSICBRAINZ_SERVER_STACK:-$MUSICBRAINZ_SERVER_ROOT/share/musicbrainz-server/docker-stack}"|' \
    -e 's|^MUSICBRAINZ_SERVER_VAR=.*|MUSICBRAINZ_SERVER_VAR="${MUSICBRAINZ_SERVER_VAR:-$MUSICBRAINZ_SERVER_ROOT/var/musicbrainz-server}"|' \
    "$launcher"
  printf 'relocated: %s (standalone stack/state paths)\n' "$launcher"
}
relocate_musicbrainz_server

# Cal.com standalone relocation. The Homebrew keg is the Next.js
# standalone tree under libexec/app plus a self-locating text launcher;
# only one baked absolute path needs rewriting for a standalone host:
#   * CAL_COM_NODE: the keg's node opt-bin path (formula_opt_bin("node"))
#     -> "node" from PATH (the standalone host must provide node; the
#     packaged deasync prebuild exists only for the build node's major,
#     so the PATH node must match that major). The launcher uses the
#     same variable for its latin1 encryption-key check and to exec
#     server.js, so rewriting the one assignment relocates both.
# The launcher already derives libexec/app from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF under libexec/app (incl. the deasync .node
# addon and the Prisma openssl-3.0.x engines, whose brewed openssl@3
# RPATH the rewrite replaces -- the host resolves libssl.so.3 via the
# system loader path). The rewrite runs whenever the launcher exists,
# for kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with
# kyojin/whishper/bluesky-pds), and after the chmod u+w staging pass
# above so sed -i can rewrite the staged launcher copy.

# SillyTavern standalone relocation. The Homebrew keg is a pure-JS
# Node app tree under libexec/sillytavern-app (no ELF payloads) plus a
# self-locating text launcher; four baked absolute assignments are
# rewritten for a standalone host:
#   * SILLYTAVERN_NODE: the keg's node@24 opt-bin path -> "node" from
#     PATH (the host must provide Node 24.x; the launcher enforces
#     major 24).
#   * SILLYTAVERN_APP / SILLYTAVERN_SAMPLE / SILLYTAVERN_VAR_DEFAULT:
#     the baked keg/libexec/share/var paths -> locations derived from
#     the launcher's own real path (libexec sibling app tree, ../share
#     seed template, ../var/sillytavern state root). SILLYTAVERN_VAR,
#     SILLYTAVERN_CONFIG and SILLYTAVERN_DATA environment overrides
#     still win at runtime (PVE pins stable state outside the version).
# The rewrite runs only for the sillytavern package and whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX.
relocate_sillytavern() {
  [[ "$PACKAGE" == "sillytavern" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/sillytavern"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^SILLYTAVERN_NODE=.*|SILLYTAVERN_NODE="node"|' \
    -e 's|^SILLYTAVERN_APP=.*|SILLYTAVERN_APP="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/sillytavern-app"|' \
    -e 's|^SILLYTAVERN_SAMPLE=.*|SILLYTAVERN_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/sillytavern/config.yaml"|' \
    -e 's|^SILLYTAVERN_VAR_DEFAULT=.*|SILLYTAVERN_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/sillytavern"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/app/sample/var paths)\n' "$launcher"
}
relocate_sillytavern

relocate_cal_com() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/cal-com"
  [[ -f "$launcher" ]] || return 0
  sed -i \
    -e 's|^CAL_COM_NODE=.*|CAL_COM_NODE="node"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH node)\n' "$launcher"
}
relocate_cal_com
# Inbox Zero standalone relocation. The Homebrew keg is the Next.js
# standalone tree under libexec/app (plus the keg-local Prisma CLI
# under libexec/prisma-cli) and a self-locating text launcher; only
# one baked absolute path needs rewriting for a standalone host:
#   * INBOX_ZERO_NODE: the keg's node opt-bin path (formula_opt_bin("node"))
#     -> "node" from PATH (the standalone host must provide node).
# The launcher already derives libexec/app from readlink -f of its
# own path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF in the package (sharp's addon and
# libvips under libexec/app keep their baked $ORIGIN libvips entries,
# and the Prisma schema-engine under libexec/prisma-cli gets the
# package lib/ entry appended while its brewed openssl@3 RPATH entry
# is dropped -- the host resolves libssl.so.3 via the system loader
# path). The rewrite runs whenever the launcher exists, for kegs
# built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with
# kyojin/whishper/bluesky-pds/cal-com).
relocate_inbox_zero() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/inbox-zero"
  [[ -f "$launcher" ]] || return 0
  sed -i \
    -e 's|^INBOX_ZERO_NODE=.*|INBOX_ZERO_NODE="node"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH node)\n' "$launcher"
}
relocate_inbox_zero
# DeepDetect standalone relocation. The Homebrew keg is a text-only
# Python-wheel wrapper (libexec/{deepdetect-version,deepdetect-common.sh,
# deepdetect-bootstrap,deepdetect-setup,deepdetect,deepdetect-serve,
# deepdetect-httpd.py}) whose first-run venv lives under var/deepdetect.
# On a standalone host the baked keg paths do not exist, so:
#   * deepdetect-version's PYTHON/UV paths become bare python3.12/uv from
#     PATH and the var root defaults to <package>/var/deepdetect derived
#     from the version file's own real location (DEEPDETECT_VAR still
#     overrides it via the ${DEEPDETECT_VAR:-...} expansion on the same
#     line). DEEPDETECT_PACKAGE_ROOT is prepended for that derivation.
#   * every absolute "<keg>/libexec/<helper>" reference in the wrappers
#     (source/exec/argv) becomes a path derived from the invoking
#     script's own readlink -f location, so bin/ symlinks resolve to the
#     package's libexec directory.
# No runtime is baked into the package: the first-run uv bootstrap under
# var/deepdetect still downloads the pinned wheel + PyTorch CPU wheels.
# Rewrites run whenever deepdetect-version exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_deepdetect() {
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/deepdetect-version"
  [[ -f "$version_file" ]] || return 0
  # Normalize a symlinked libexec parent before editing: `cp -a` staging
  # preserves an absolute libexec symlink verbatim, so `sed -i` through it
  # would rewrite the caller's source files instead of the staged copy.
  # Materialize a private copy, keep it writable (0555 targets copy their
  # read-only mode after the stage-wide writable pass), and preserve the
  # containment check (openregex/dasharr/bookshelf parity).
  local input_root resolved_libexec
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  if [[ -L "$keg/libexec" ]]; then
    resolved_libexec="$(readlink -f -- "$keg/libexec" 2>/dev/null || true)"
    [[ -n "$resolved_libexec" && -e "$resolved_libexec" ]] ||
      die "dangling symlink: $keg/libexec -> $(readlink -- "$keg/libexec")"
    case "$resolved_libexec" in
    "$keg" | "$keg"/* | "$input_root" | "$input_root"/*) ;;
    *) die "symlink escapes staged package: $keg/libexec -> $(readlink -- "$keg/libexec")" ;;
    esac
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  fi
  # shellcheck disable=SC2016 # $(...)/${...} must reach the file literally
  sed -i \
    -e '1i DEEPDETECT_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
    -e 's|^DEEPDETECT_PYTHON=.*|DEEPDETECT_PYTHON="python3.12"|' \
    -e 's|^DEEPDETECT_UV=.*|DEEPDETECT_UV="uv"|' \
    -e 's|^DEEPDETECT_VAR_ROOT=.*|DEEPDETECT_VAR_ROOT="${DEEPDETECT_VAR:-$DEEPDETECT_PACKAGE_ROOT/var/deepdetect}"|' \
    "$version_file"
  printf 'relocated: %s (standalone Python/uv/state paths)\n' "$version_file"
  local wrapper
  for wrapper in \
    deepdetect-common.sh \
    deepdetect-bootstrap \
    deepdetect-setup \
    deepdetect \
    deepdetect-serve; do
    if [[ -f "$keg/libexec/$wrapper" ]]; then
      # shellcheck disable=SC2016 # literal sed replacement with nested quoting
      sed -i -E \
        -e 's|"[^"]*/libexec/([A-Za-z0-9._-]+)"|"$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/\1"|g' \
        "$keg/libexec/$wrapper"
    fi
  done
  printf 'relocated: deepdetect wrappers under %s use package-relative helper paths\n' "$keg/libexec"
}
relocate_deepdetect
# OpenRegex standalone relocation. The keg carries the staged backend/
# worker-python/libs Python sources, the uv.lock-pinned wheels under
# libexec/site-packages, the built frontend under libexec/frontend, and a
# self-locating launcher; only three baked absolute paths need rewriting
# for a standalone host:
#   * OPENREGEX_PYTHON: the keg's python@3.14 opt-bin path -> "python3.14"
#     from PATH (the host must provide CPython 3.14: the packaged
#     pydantic-core/regex wheels are cp314 builds and the launcher
#     refuses other minors; no Homebrew prefix).
#   * OPENREGEX_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the frontend server).
#   * OPENREGEX_VAR_DEFAULT: the keg var path -> <package>/var/openregex
#     derived from the launcher's own real location (OPENREGEX_VAR still
#     overrides it, like BLUESKY_PDS_VAR).
# The launcher already derives libexec from readlink -f of its own path,
# so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF incl. the site-packages extension wheels.
# The rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).

# WYGIWYH standalone relocation. The keg carries the staged Django app
# (libexec/app), built Vite frontend (libexec/frontend/build), collected
# static files, compiled translations, pinned cp314 wheels
# (libexec/site-packages) and a self-locating text launcher; only two
# baked absolute paths need rewriting for a standalone host:
#   * WYGIWYH_PYTHON: the keg's python@3.14 opt-bin path -> "python3.14"
#     from PATH (the host must provide CPython 3.14; the launcher refuses
#     other minors because the packaged wheels are cp314 builds).
#   * WYGIWYH_VAR_DEFAULT: the keg var path -> <package>/var/wygiwyh
#     derived from the launcher's own real location (WYGIWYH_VAR still
#     overrides it).
# The launcher already derives libexec/app from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF in the package. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds/cal-com/openregex).
relocate_wygiwyh() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/wygiwyh"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy. Replace staged links with real copies so only the
  # staged tree is ever modified.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^WYGIWYH_PYTHON=.*|WYGIWYH_PYTHON="python3.14"|' \
    -e 's|^WYGIWYH_VAR_DEFAULT=.*|WYGIWYH_VAR_DEFAULT="${WYGIWYH_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/wygiwyh}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_wygiwyh

# Readur standalone relocation. The keg carries the self-locating text
# launcher (bin/readur -> libexec/readur), the Rust server binary
# (libexec/readur-bin), the built frontend under libexec/frontend/dist,
# and the pristine .env.example sample; only one baked absolute path
# needs rewriting for a standalone host:
#   * READUR_VAR_DEFAULT: the keg var path (var/readur) -> <package>/
#     var/readur derived from the launcher's own real location (READUR_VAR
#     still overrides it in the environment).
# The launcher already derives libexec from readlink -f of its own path
# (through the bin/readur symlink), so no libexec or interpreter rewrite
# is needed; the builder inventories and $ORIGIN-rewrites the server ELF
# (including the scratch cargo install metadata removed by the formula).
# The rewrite runs whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/
# bluesky-pds/cal-com/inbox-zero).
relocate_readur() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/readur"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^READUR_VAR_DEFAULT=.*|READUR_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/readur"|' \
    "$launcher"
  printf 'relocated: %s (standalone var default)\n' "$launcher"
}
relocate_readur

# Huly standalone relocation. The Homebrew keg is a text-keg Docker Compose
# wrapper: share/huly holds the pinned upstream compose.yml and .huly.nginx,
# and libexec/huly is a self-locating launcher (bin/huly is a symlink). The
# only baked absolute path is HULY_VAR_ROOT's default under the brew var
# directory; rewrite it to <package>/var/huly so a standalone extraction keeps
# its env file, rendered compose/nginx files and state beside the package
# (HULY_VAR still overrides the state root, and HULY_ENV_FILE still overrides
# the env file path). The launcher resolves share/huly from its own real path,
# so no libexec/share rewrite is needed; the package ships no ELF and no
# container images. The rewrite runs whenever the launcher exists, for kegs
# built under any HOMEBREW_PREFIX (kyojin/whishper/bluesky-pds parity).
relocate_huly() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/huly"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^HULY_VAR_ROOT=.*|HULY_VAR_ROOT="${HULY_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/huly}"|' \
    "$launcher"
  printf 'relocated: %s (standalone state path)\n' "$launcher"
}
relocate_huly

# JellyPlex-Watched standalone relocation. The Homebrew keg is the Python
# sources under libexec/app, the uv.lock-pinned cp313 wheels under
# libexec/site-packages, and a self-locating text launcher; only two baked
# absolute paths need rewriting for a standalone host:
#   * JELLYPLEX_WATCHED_PYTHON: the keg's python@3.13 opt-bin path ->
#     "python3.13" from PATH (the host must provide CPython 3.13: the
#     packaged pydantic-core/PyYAML/charset-normalizer extension wheels are
#     cp313 builds; no Homebrew prefix).
#   * JELLYPLEX_WATCHED_VAR_DEFAULT: the keg var path ->
#     <package>/var/jellyplex-watched derived from the launcher's own real
#     location (JELLYPLEX_WATCHED_VAR still overrides it; YAML_FILE and the
#     legacy dotenv/JPW_ environment still select the config).
# The launcher already derives libexec/site-packages and libexec/app from
# readlink -f of its own path, so no libexec rewrite is needed; the builder
# inventories and $ORIGIN-rewrites every ELF incl. the site-packages
# extension wheels. The rewrite runs whenever the launcher exists, for kegs
# built under any HOMEBREW_PREFIX (kyojin/openregex parity).
relocate_jellyplex_watched() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/jellyplex-watched"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute libexec (or launcher) symlink verbatim, and `sed -i` through
  # it would rewrite the caller's original launcher instead of the staged
  # copy (openregex pattern).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^JELLYPLEX_WATCHED_PYTHON=.*|JELLYPLEX_WATCHED_PYTHON="python3.13"|' \
    -e 's|^JELLYPLEX_WATCHED_VAR_DEFAULT=.*|JELLYPLEX_WATCHED_VAR_DEFAULT="${JELLYPLEX_WATCHED_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/jellyplex-watched}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python3.13/state paths)\n' "$launcher"
}
relocate_jellyplex_watched

# Glass Keep standalone relocation. The Homebrew keg is the built Vite
# dist/ + Express/better-sqlite3 server tree under libexec (with pruned
# production node_modules) and a self-locating text launcher; two baked
# absolute paths need rewriting for a standalone host:
#   * GLASS_KEEP_NODE: the keg's node@24 opt-bin path -> "node" from
#     PATH (the standalone host must provide Node 24: the packaged
#     better-sqlite3 prebuild is built for the Node 24 major, and the
#     launcher refuses any other major before starting; no Homebrew
#     prefix).
#   * GLASS_KEEP_VAR_DEFAULT: the keg var path -> <package>/var/
#     glass-keep derived from the launcher's own real location
#     (GLASS_KEEP_VAR still overrides it, like BLUESKY_PDS_VAR).
# The launcher already derives libexec/server and libexec/dist from
# readlink -f of its own path, so no libexec rewrite is needed; the
# builder inventories and $ORIGIN-rewrites every ELF incl. the
# better-sqlite3 prebuild and the optional production .node addons. The
# rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds/
# cal-com/inbox-zero).
relocate_glass_keep() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/glass-keep"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^GLASS_KEEP_NODE=.*|GLASS_KEEP_NODE="node"|' \
    -e 's|^GLASS_KEEP_VAR_DEFAULT=.*|GLASS_KEEP_VAR_DEFAULT="${GLASS_KEEP_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/glass-keep}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
}
relocate_glass_keep

# Hypermind standalone relocation. The Homebrew keg is the upstream
# Node.js/Express app tree under libexec/app plus a self-locating text
# launcher; only one baked absolute path needs rewriting for a
# standalone host:
#   * HYPERMIND_NODE: the keg's node opt-bin path
#     (formula_opt_bin("node@24")/"node") -> "node" from PATH (the
#     standalone host must provide Node 24.x: the packaged sodium-native
#     and udx-native prebuilds are shipped for the build node, and the
#     launcher refuses any other major before starting; no Homebrew
#     prefix).
# The launcher already derives libexec/app from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF in the package (including the prebuilt
# node_modules/*/prebuilds/linux-x64/*.node addons). The rewrite runs
# whenever the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds/cal-com).
relocate_hypermind() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/hypermind"
  [[ -f "$launcher" ]] || return 0
  sed -i \
    -e 's|^HYPERMIND_NODE=.*|HYPERMIND_NODE="node"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH node)\n' "$launcher"
}
relocate_hypermind

# Alexandrie standalone relocation. The Homebrew keg carries the Go API
# backend + emails + built Nuxt frontend tree under
# libexec/alexandrie-app plus a self-locating launcher; only two baked
# absolute paths need rewriting for a standalone host:
#   * ALEXANDRIE_NODE: the keg's node opt-bin path -> "node" from PATH
#     (the host must provide Node 26.x: the launcher refuses other
#     majors, matching the upstream Dockerfile runtime pin).
#   * ALEXANDRIE_VAR_DEFAULT: the keg var path ->
#     <package>/var/alexandrie derived from the launcher's own real
#     location (ALEXANDRIE_VAR still overrides it).
# The launcher already derives libexec/alexandrie-app from readlink -f of
# its own path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites the static CGO-disabled Go backend ELF under
# libexec/alexandrie-app (no runtime shared libraries are shipped). The
# rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (kyojin/whishper/bluesky-pds parity).
relocate_alexandrie() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/alexandrie"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (rybbit/lightrag parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*ALEXANDRIE_NODE=.*|ALEXANDRIE_NODE="node"|' \
    -e 's|^[[:space:]]*ALEXANDRIE_VAR_DEFAULT=.*|ALEXANDRIE_VAR_DEFAULT="${ALEXANDRIE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/alexandrie}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
}
relocate_alexandrie

relocate_openregex() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/openregex"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^OPENREGEX_PYTHON=.*|OPENREGEX_PYTHON="python3.14"|' \
    -e 's|^OPENREGEX_NGINX=.*|OPENREGEX_NGINX="nginx"|' \
    -e 's|^OPENREGEX_VAR_DEFAULT=.*|OPENREGEX_VAR_DEFAULT="${OPENREGEX_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/openregex}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/nginx/state paths)\n' "$launcher"
}
relocate_openregex

# Peergos standalone relocation. The Homebrew keg is the pinned
# Peergos.jar under share/peergos plus the self-locating bin/peergos
# shell wrapper; there is no ELF anywhere in the keg. The wrapper
# already derives the jar path from its own real location
# (<root>/share/peergos/Peergos.jar), which is identical in the keg
# and standalone layouts, so the only baked Homebrew path is the
# PEERGOS_JAVA default naming the keg-only openjdk@25 keg. Rewrite
# that default to "${PEERGOS_JAVA:-java}" so the standalone host's
# Java >= 25 on PATH is used (PEERGOS_JAVA still overrides it at
# runtime); no Homebrew prefix reference ships in the package. The
# rewrite runs whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_peergos() {
  local keg="$STAGE_DIR"
  local launcher="$keg/bin/peergos"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked bin/ before editing: `cp -a` staging preserves an
  # absolute bin link verbatim, and `sed -i` through it would rewrite the
  # caller's original launcher instead of the staged copy (the
  # relativize_links containment check below runs too late, after the
  # edit). Ordinary kegs install a real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Materialize a symlinked launcher before editing (openregex parity):
  # only the staged copy is ever modified.
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # ${...} must reach the file literally
  sed -i \
    -e 's|^PEERGOS_JAVA=.*|PEERGOS_JAVA="${PEERGOS_JAVA:-java}"|' \
    "$launcher"
  printf 'relocated: %s (standalone java default)\n' "$launcher"
}
relocate_peergos

# Grimmory standalone relocation. The Homebrew keg is the pinned
# grimmory.jar under share/grimmory plus the self-locating bin/grimmory
# shell wrapper; there is no ELF anywhere in the keg. The wrapper
# already derives the jar path from its own real location
# (<root>/share/grimmory/grimmory.jar), which is identical in the keg
# and standalone layouts, so the two baked Homebrew paths are the
# PEERGOS-style java default naming the keg-only openjdk@25 keg and the
# var root default. Rewrite GRIMMORY_JAVA to "${GRIMMORY_JAVA:-java}"
# so the standalone host's Java 25 on PATH is used (GRIMMORY_JAVA
# still overrides it at runtime) and GRIMMORY_VAR to
# "$GRIMMORY_ROOT/var/grimmory" so state lives inside the extracted
# package (GRIMMORY_VAR still overrides it); no Homebrew prefix
# reference ships in the package. The rewrite runs whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX (ETCwV/
# ETCv9 parity with kyojin/whishper/peergos).
relocate_grimmory() {
  local keg="$STAGE_DIR"
  local launcher="$keg/bin/grimmory"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked bin/ before editing: `cp -a` staging preserves an
  # absolute bin link verbatim, and `sed -i` through it would rewrite the
  # caller's original launcher instead of the staged copy (the
  # relativize_links containment check below runs too late, after the
  # edit). Ordinary kegs install a real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Materialize a symlinked launcher before editing (openregex/peergos
  # parity): only the staged copy is ever modified. Validate the link
  # target first: unlinking would remove the evidence that
  # relativize_links needs, and a link escaping both the stage and the
  # input prefix would import an external file into the package.
  if [[ -L "$launcher" ]]; then
    local resolved_launcher input_root
    resolved_launcher="$(readlink -f -- "$launcher" 2>/dev/null || true)"
    if [[ -z "$resolved_launcher" || ! -e "$resolved_launcher" ]]; then
      die "dangling symlink: $launcher -> $(readlink -- "$launcher")"
    fi
    input_root="$(cd "$INPUT_DIR" && pwd -P)"
    case "$resolved_launcher" in
    "$STAGE_DIR"/* | "$input_root"/*) ;;
    *) die "symlink escapes staged package: $launcher -> $(readlink -- "$launcher")" ;;
    esac
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^GRIMMORY_JAVA=.*|GRIMMORY_JAVA="${GRIMMORY_JAVA:-java}"|' \
    -e 's|^GRIMMORY_VAR=.*|GRIMMORY_VAR="${GRIMMORY_VAR:-$GRIMMORY_ROOT/var/grimmory}"|' \
    "$launcher"
  printf 'relocated: %s (standalone java/state paths)\n' "$launcher"
}
relocate_grimmory

# GameVault standalone relocation. The Homebrew keg is the built
# dist/ tree plus production node_modules (better-sqlite3/bcrypt .node
# addons under libexec/node_modules) and a self-locating launcher;
# only three baked absolute paths need rewriting for a standalone host:
#   * GAMEVAULT_NODE: the keg's node@24 opt-bin path -> "node" from
#     PATH (the standalone host must provide Node 24: the packaged
#     better-sqlite3/bcrypt addons are built for the Node 24 major,
#     and the launcher refuses any other major before starting; no
#     Homebrew prefix).
#   * GAMEVAULT_VAR_DEFAULT: the keg var path -> <package>/var/
#     gamevault derived from the launcher's own real location
#     (GAMEVAULT_VAR still overrides it, like WHISHPER_VAR /
#     BLUESKY_PDS_VAR).
#   * GAMEVAULT_PG_BIN: the keg-only libpq opt-bin path -> "" (no
#     Homebrew prefix; DB_SYSTEM=POSTGRESQL backup/restore then
#     resolves pg_dump/pg_restore/dropdb/createdb from the host's
#     own PATH, which the packaged build preserves in those
#     subprocesses).
# The launcher already derives dist/ from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF incl. the libexec .node addons.
# 7z resolves from PATH on the standalone host (host p7zip). The
# rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).

# XWiki standalone relocation. The Homebrew keg is the pre-extracted
# XWiki WAR under libexec/xwiki/webapps/ROOT, the pinned Apache Tomcat
# distribution under libexec/tomcat (no ELF anywhere) and a
# self-locating bin/xwiki shell launcher; the launcher already derives
# XWIKI_ROOT from its own real location, which is identical in the keg
# and standalone layouts. Only two baked Homebrew paths need rewriting
# for a standalone host:
#   * XWIKI_JAVA: the keg-only openjdk@25 opt-bin path -> "java" from
#     PATH (the host must provide Java 25, e.g. Debian
#     openjdk-25-jre-headless; XWIKI_JAVA still overrides it at runtime).
#   * XWIKI_VAR: the keg var path -> <package>/var/xwiki derived from
#     XWIKI_ROOT (XWIKI_VAR still overrides it; the ProxmoxVE installer
#     sets XWIKI_VAR outside the versioned keg).
# The rewrite runs whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/peergos).
relocate_xwiki() {
  local keg="$STAGE_DIR"
  local launcher="$keg/bin/xwiki"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked bin/ before editing (peergos parity): `cp -a`
  # staging preserves an absolute bin link verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Ordinary kegs install a real bin/ dir.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Materialize a symlinked launcher before editing (openregex/peergos
  # parity): only the staged copy is ever modified.
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # ${...} must reach the file literally
  sed -i \
    -e 's|^XWIKI_JAVA=.*|XWIKI_JAVA="${XWIKI_JAVA:-java}"|' \
    -e 's|^XWIKI_VAR=.*|XWIKI_VAR="${XWIKI_VAR:-$XWIKI_ROOT/var/xwiki}"|' \
    "$launcher"
  printf 'relocated: %s (standalone java/state paths)\n' "$launcher"
}
relocate_xwiki

# Janitorr standalone relocation. The Homebrew keg is the fat jar under
# share/janitorr plus the self-locating bin/janitorr launcher; there is no
# ELF anywhere in the keg (jar is a zip archive, launcher a shell script).
# The launcher derives the jar and sample from its own real path, which is
# identical in the keg and standalone layouts, so the two baked Homebrew
# paths are:
#   * JANITORR_JAVA: the keg-only openjdk@25 java -> "${JANITORR_JAVA:-java}"
#     so the standalone host provides Java >= 25 on PATH (override with
#     JANITORR_JAVA);
#   * JANITORR_VAR_DEFAULT: the brew var/janitorr -> a self-contained
#     package-relative expression derived from the launcher location at
#     runtime (JANITORR_VAR still overrides it, and the LXC installer points
#     it outside the versioned keg).
# No Homebrew prefix reference ships in the package. The rewrite runs
# whenever the launcher exists, for kegs built under any HOMEBREW_PREFIX.
relocate_janitorr() {
  local keg="$STAGE_DIR"
  local launcher="$keg/bin/janitorr"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked bin/ before editing (peergos parity): `cp -a`
  # staging preserves an absolute bin link verbatim, and `sed -i` through
  # it would rewrite the caller's original launcher instead of the staged
  # copy (relativize_links runs later).
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # ${...}/$() must reach the launcher literally
  sed -i \
    -e 's|^JANITORR_JAVA=.*|JANITORR_JAVA="${JANITORR_JAVA:-java}"|' \
    -e 's|^JANITORR_VAR_DEFAULT=.*|JANITORR_VAR_DEFAULT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." \&\& pwd -P)/var/janitorr"|' \
    "$launcher"
  printf 'relocated: %s (standalone java/var defaults)\n' "$launcher"
}
relocate_janitorr

relocate_gamevault() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/gamevault"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^GAMEVAULT_NODE=.*|GAMEVAULT_NODE="node"|' \
    -e 's|^GAMEVAULT_PG_BIN=.*|GAMEVAULT_PG_BIN=""|' \
    -e 's|^GAMEVAULT_VAR_DEFAULT=.*|GAMEVAULT_VAR_DEFAULT="${GAMEVAULT_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/gamevault}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
}
relocate_gamevault

# Nutify standalone relocation. The Homebrew keg carries the staged
# Flask sources plus the cp313 wheels under libexec/site-packages, the
# built frontend, a self-locating launcher, and the generated NUT
# paths template at share/nutify/settings_path.txt; the baked absolute
# paths needing a standalone host rewrite are:
#   * NUTIFY_PYTHON: the keg's python@3.13 opt-bin path -> "python3.13"
#     from PATH (the host must provide CPython 3.13: the packaged
#     numpy/pandas/cryptography wheels are cp313/abi3 builds and the
#     launcher refuses other minors; no Homebrew prefix).
#   * NUTIFY_UPSC / NUTIFY_UPSMON: the keg-only brew nut paths ->
#     "upsc" / "upsmon" from PATH (the host must provide the nut
#     client tools; the formula scope is remote/netclient against an
#     operator-run NUT server).
#   * NUTIFY_PATH_SETTINGS: the keg pkgshare path -> the package's
#     own share/nutify/settings_path.txt, derived from the launcher's
#     own real location.
#   * NUTIFY_VAR_DEFAULT: the keg var path -> <package>/var/nutify
#     derived from the launcher's own real location (NUTIFY_VAR
#     still overrides it, like GAMEVAULT_VAR).
# The paths template gets the same treatment for its tool lines:
# every brew-nut/msmtp absolute path becomes the bare PATH tool name
# and NUT_DRIVER_DIR becomes the host-standard /usr/lib/nut (the
# launcher substitutes __NUTIFY_VAR__ at runtime, so the var-derived
# lines need no rewrite). The launcher already derives libexec from
# readlink -f of its own path, so no libexec rewrite is needed; the
# builder inventories and $ORIGIN-rewrites every ELF incl. the
# site-packages extension wheels. The rewrites run whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_nutify() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/nutify"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^NUTIFY_PYTHON=.*|NUTIFY_PYTHON="python3.13"|' \
    -e 's|^NUTIFY_UPSC=.*|NUTIFY_UPSC="upsc"|' \
    -e 's|^NUTIFY_UPSMON=.*|NUTIFY_UPSMON="upsmon"|' \
    -e 's|^NUTIFY_PATH_SETTINGS=.*|NUTIFY_PATH_SETTINGS="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/nutify/settings_path.txt"|' \
    -e 's|^NUTIFY_VAR_DEFAULT=.*|NUTIFY_VAR_DEFAULT="${NUTIFY_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/nutify}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/nut/state paths)\n' "$launcher"
  local template="$keg/share/nutify/settings_path.txt"
  if [[ -f "$template" ]]; then
    if [[ -L "$template" ]]; then
      local resolved_template
      resolved_template="$(readlink -f -- "$template")"
      rm -f -- "$template"
      cp -a -- "$resolved_template" "$template"
    fi
    sed -i \
      -e 's|^NUT_DRIVER_DIR = .*|NUT_DRIVER_DIR = /usr/lib/nut|' \
      -e 's|^UPSC_BIN = .*|UPSC_BIN = upsc|' \
      -e 's|^UPSCMD_BIN = .*|UPSCMD_BIN = upscmd|' \
      -e 's|^UPSRW_BIN = .*|UPSRW_BIN = upsrw|' \
      -e 's|^UPSD_BIN = .*|UPSD_BIN = upsd|' \
      -e 's|^UPSMON_BIN = .*|UPSMON_BIN = upsmon|' \
      -e 's|^UPSDRVCTL_BIN = .*|UPSDRVCTL_BIN = upsdrvctl|' \
      -e 's|^NUT_START_DRIVER_CMD = .*|NUT_START_DRIVER_CMD = upsdrvctl start|' \
      -e 's|^NUT_START_SERVER_CMD = .*|NUT_START_SERVER_CMD = upsd|' \
      -e 's|^NUT_START_MONITOR_CMD = .*|NUT_START_MONITOR_CMD = upsmon|' \
      -e 's|^NUT_STOP_DRIVER_CMD = .*|NUT_STOP_DRIVER_CMD = upsdrvctl stop|' \
      -e 's|^NUT_STOP_SERVER_CMD = .*|NUT_STOP_SERVER_CMD = upsd -c stop|' \
      -e 's|^NUT_STOP_MONITOR_CMD = .*|NUT_STOP_MONITOR_CMD = upsmon -c stop|' \
      -e 's|^NUT_SCANNER_CMD = .*|NUT_SCANNER_CMD = nut-scanner|' \
      -e 's|^MSMTP_PATH = .*|MSMTP_PATH = msmtp|' \
      "$template"
    printf 'relocated: %s (standalone nut tool paths)\n' "$template"
  fi
}
relocate_nutify

# Phanpy standalone relocation. The Homebrew keg is the built static
# site under libexec/site plus a self-locating text launcher; there
# is no ELF anywhere in the keg. Only two baked absolute paths need
# rewriting for a standalone host:
#   * PHANPY_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the serving stage; no
#     Homebrew prefix).
#   * PHANPY_VAR_DEFAULT: the keg var path -> <package>/var/phanpy
#     derived from the launcher's own real location (PHANPY_VAR
#     still overrides it, like BLUESKY_PDS_VAR).
# The launcher already derives libexec/site from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).
relocate_phanpy() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/phanpy"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*PHANPY_NGINX=.*|PHANPY_NGINX="nginx"|' \
    -e 's|^[[:space:]]*PHANPY_VAR_DEFAULT=.*|PHANPY_VAR_DEFAULT="${PHANPY_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/phanpy}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_phanpy

# MantisBT standalone relocation. The Homebrew keg is the PHP source
# tree under libexec/app plus a self-locating text launcher; there
# is no ELF anywhere in the keg. Only three baked absolute paths
# need rewriting for a standalone host:
#   * MANTISBT_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx).
#   * MANTISBT_PHP_FPM: the keg's php@8.5 sbin path -> "php-fpm" from
#     PATH (the host must provide PHP 8.1-8.5 php-fpm with the mysqli
#     or pgsql, mbstring and fileinfo extensions).
#   * MANTISBT_VAR_DEFAULT: the keg var path -> <package>/var/mantisbt
#     derived from the launcher's own real location (MANTISBT_VAR
#     still overrides it, like PHANPY_VAR).
# The launcher already derives libexec/app from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).
relocate_mantisbt() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/mantisbt"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked libexec/ before editing: `cp -a` staging preserves
  # an absolute libexec link verbatim, and `sed -i` through it would edit
  # the caller's original launcher outside the stage (the relativize_links
  # containment check below runs too late, after the edit). Ordinary kegs
  # install a real libexec/ directory.
  if [[ -L "$keg/libexec" ]]; then
    die "symlinked libexec directory in staged package: $keg/libexec"
  fi
  # Materialize a symlinked launcher before editing (grimmory/openregex
  # parity): only the staged copy is ever modified.
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*MANTISBT_NGINX=.*|MANTISBT_NGINX="nginx"|' \
    -e 's|^[[:space:]]*MANTISBT_PHP_FPM=.*|MANTISBT_PHP_FPM="php-fpm"|' \
    -e 's|^[[:space:]]*MANTISBT_VAR_DEFAULT=.*|MANTISBT_VAR_DEFAULT="${MANTISBT_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/mantisbt}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/php-fpm/state paths)\n' "$launcher"
}
relocate_mantisbt

# Mermaid Live Editor standalone relocation. The Homebrew keg is the
# built static site under libexec/site plus a self-locating text
# launcher; there is no ELF anywhere in the keg. Only two baked
# absolute paths need rewriting for a standalone host:
#   * MERMAID_LIVE_EDITOR_NGINX: the keg's nginx opt-bin path ->
#     "nginx" from PATH (the host must provide nginx for the serving
#     stage; no Homebrew prefix).
#   * MERMAID_LIVE_EDITOR_VAR_DEFAULT: the keg var path ->
#     <package>/var/mermaid-live-editor derived from the launcher's
#     own real location (MERMAID_LIVE_EDITOR_VAR still overrides it,
#     like BLUESKY_PDS_VAR).
# The launcher already derives libexec/site from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).

# Jellyfin Vue standalone relocation. The Homebrew keg is the built
# static site under libexec/site plus a self-locating text launcher
# (upstream packages/frontend/dist SPA staged with nginx); there is no
# ELF anywhere in the keg. Only two baked absolute paths need
# rewriting for a standalone host:
#   * JELLYFIN_VUE_NGINX: the keg's nginx opt-bin path -> "nginx" from
#     PATH (the host must provide nginx for the serving stage; no
#     Homebrew prefix).
#   * JELLYFIN_VUE_VAR_DEFAULT: the keg var path -> <package>/var/jellyfin-vue
#     derived from the launcher's own real location (JELLYFIN_VUE_VAR
#     still overrides it, like PHANPY_VAR/BLUESKY_PDS_VAR).
# The launcher already derives libexec/site from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds/phanpy).
relocate_jellyfin_vue() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/jellyfin-vue"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked libexec/ before editing: `cp -a` staging preserves
  # an absolute libexec link verbatim, and `sed -i` through it would edit
  # the caller's original launcher outside the stage (the relativize_links
  # containment check below runs too late, after the edit). Ordinary kegs
  # install a real libexec/ directory.
  if [[ -L "$keg/libexec" ]]; then
    die "symlinked libexec directory in staged package: $keg/libexec"
  fi
  # Materialize a symlinked launcher before editing (mantisbt parity):
  # only the staged copy is ever modified.
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*JELLYFIN_VUE_NGINX=.*|JELLYFIN_VUE_NGINX="nginx"|' \
    -e 's|^[[:space:]]*JELLYFIN_VUE_VAR_DEFAULT=.*|JELLYFIN_VUE_VAR_DEFAULT="${JELLYFIN_VUE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/jellyfin-vue}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_jellyfin_vue

# OpenHands standalone relocation. The Homebrew keg is the built Agent
# Canvas frontend tree under libexec/app plus a self-locating text
# launcher; there is no ELF anywhere in the keg. Three baked absolute
# paths in the launcher need rewriting for a standalone host:
#   * OPENHANDS_NODE: the keg's node@24 opt-bin path -> "node" from PATH
#     (the host must provide Node 24: the launcher refuses any other
#     major before starting).
#   * OPENHANDS_UVX: the keg's uv opt-bin path -> "uvx" from PATH (the
#     host must provide uv/uvx; the pinned agent-server/automation
#     packages are fetched from PyPI on first launch).
#   * OPENHANDS_VAR_ROOT: the keg var path -> <package>/var/openhands
#     derived from the launcher's own real location (OPENHANDS_VAR still
#     overrides it, like WHISHPER_VAR / BLUESKY_PDS_VAR).
# The launcher already derives libexec/app from its own path, so no
# libexec rewrite is needed; no Python runtime or ELF is baked into the
# package. The rewrites run whenever the launcher exists, for kegs built
# under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_openhands() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/openhands"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (openregex parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # ${...} must reach the file literally
  sed -i \
    -e 's|^OPENHANDS_NODE=.*|OPENHANDS_NODE="node"|' \
    -e 's|^OPENHANDS_UVX=.*|OPENHANDS_UVX="uvx"|' \
    -e 's|^OPENHANDS_VAR_ROOT=.*|OPENHANDS_VAR_ROOT="${OPENHANDS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/openhands}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/uvx/state paths)\n' "$launcher"
}
relocate_openhands

relocate_mermaid_live_editor() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/mermaid-live-editor"
  [[ -f "$launcher" ]] || return 0
  # Cache the resolved launcher (and any bin/ command alias targeting
  # it) BEFORE replacing a symlinked libexec. A relative launcher link
  # such as `../real-launcher` inside a symlinked libexec
  # (-> share/libexec) resolves against the link's own directory;
  # re-resolving after the copy into <stage>/libexec would select
  # <stage>/real-launcher instead of <stage>/share/real-launcher.
  # Likewise a bin/ alias pointing at the resolved source must be
  # retargeted to the materialized copy below, or it keeps reaching
  # the unrelocated original under share/.
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^MERMAID_LIVE_EDITOR_NGINX=.*|MERMAID_LIVE_EDITOR_NGINX="nginx"|' \
    -e 's|^MERMAID_LIVE_EDITOR_VAR_DEFAULT=.*|MERMAID_LIVE_EDITOR_VAR_DEFAULT="${MERMAID_LIVE_EDITOR_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/mermaid-live-editor}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_mermaid_live_editor

# Lampa standalone relocation. The Homebrew keg is the pinned
# upstream static site under libexec/site plus a self-locating text
# launcher; there is no ELF anywhere in the keg. Only two baked
# absolute paths need rewriting for a standalone host:
#   * LAMPA_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the serving stage; no
#     Homebrew prefix).
#   * LAMPA_VAR_DEFAULT: the keg var path -> <package>/var/lampa
#     derived from the launcher's own real location (LAMPA_VAR
#     still overrides it, like BLUESKY_PDS_VAR).
# The launcher already derives libexec/site from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).
relocate_lampa() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/lampa"
  [[ -f "$launcher" ]] || return 0
  # Reject a symlinked bin/ before collecting or rewriting aliases
  # (peergos parity): `cp -a` staging preserves a bin symlink, and
  # the alias scan below would then walk the caller's directory
  # through it -- `rm -f`/`ln -s` would replace the caller's own
  # alias with a link into the deleted stage (relativize_links
  # below aborts only after the damage). Ordinary kegs install a
  # real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Cache the resolved launcher (and any bin/ command alias targeting
  # it) BEFORE replacing a symlinked libexec. A relative launcher link
  # such as `../real-launcher` inside a symlinked libexec
  # (-> share/libexec) resolves against the link's own directory;
  # re-resolving after the copy into <stage>/libexec would select
  # <stage>/real-launcher instead of <stage>/share/real-launcher.
  # Likewise a bin/ alias pointing at the resolved source must be
  # retargeted to the materialized copy below, or it keeps reaching
  # the unrelocated original under share/.
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    # cp -a copies the source directory's mode onto the staged
    # destination; a 0555 source directory would leave the private
    # copy read-only and make the sed -i rewrite below fail with
    # Permission denied. Restore owner-write on the staged copy only.
    chmod u+w -- "$keg/libexec"
    # Rebase relative symlinks copied out of a symlinked libexec:
    # a link like `site -> ../site` resolved against the original
    # parent (e.g. share/libexec -> share/site) no longer does at
    # the materialized top-level libexec/ (it would point at the
    # missing top-level site). Recompute each relative link against
    # its staged target, leaving the caller's tree untouched, and
    # die on dangling or escaping links.
    local new_link rel_link orig_link raw_target orig_target
    local mapped_target link_dir new_target
    while IFS= read -r -d '' new_link; do
      rel_link="${new_link#"$keg/libexec"/}"
      orig_link="$resolved_libexec/$rel_link"
      raw_target="$(readlink -- "$new_link")"
      # Absolute targets are relativized by relativize_links below.
      case "$raw_target" in
      /*) continue ;;
      esac
      if [[ ! -e "$orig_link" ]]; then
        die "dangling symlink: $new_link -> $raw_target"
      fi
      orig_target="$(readlink -f -- "$orig_link")"
      case "$orig_target" in
      "$resolved_libexec" | "$resolved_libexec"/*)
        mapped_target="$keg/libexec${orig_target#"$resolved_libexec"}"
        ;;
      "$keg" | "$keg"/*)
        mapped_target="$orig_target"
        ;;
      "$input_root" | "$input_root"/*)
        mapped_target="$keg${orig_target#"$input_root"}"
        ;;
      *)
        die "symlink escapes staged package: $new_link -> $orig_target"
        ;;
      esac
      if [[ ! -e "$mapped_target" ]]; then
        die "dangling symlink: $new_link -> $mapped_target"
      fi
      link_dir="$(dirname -- "$new_link")"
      new_target="$(realpath -ms --relative-to="$link_dir" -- "$mapped_target")"
      rm -f -- "$new_link"
      ln -s -- "$new_target" "$new_link"
    done < <(find "$keg/libexec" -type l -print0 | sort -z)
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*LAMPA_NGINX=.*|LAMPA_NGINX="nginx"|' \
    -e 's|^[[:space:]]*LAMPA_VAR_DEFAULT=.*|LAMPA_VAR_DEFAULT="${LAMPA_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/lampa}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_lampa

# YACReaderLibrary standalone relocation. The keg is a Qt6 C++ ELF
# (bin/YACReaderLibraryServer) plus the web-UI payload under
# share/yacreader/server/docroot and the pristine settings sample under
# share/yac-reader-library. The generic pass already rewrites the brewed
# RUNPATH to $ORIGIN entries and normalizes the Homebrew-loader PT_INTERP
# to the system loader, and the validator passes on that alone -- but the
# ELF also bakes DATADIR (the build keg's .../Cellar/yac-reader-library/
# <version>/share) as its only other Homebrew-prefix string. On Linux
# that macro is the web-UI docroot (DATADIR/yacreader + ./server/docroot,
# persisted unconditionally to the [docroot] path on every start, with no
# environment or config override), so a brew-less standalone host would
# serve a broken Web UI even though the binary starts. (The remaining
# DATADIR uses are inert here: the keg ships no .qm translations in
# either layout, and the config-dir search helper has no caller in the
# server binary. QT_ADDITIONAL_PACKAGES_PREFIX_PATH and the mesa libGL
# selection are build-time configure/link inputs only; the runtime
# DT_NEEDED sonames resolve from the host loader path.)
# Rewrite that one NUL-terminated string in place to ./share (same file
# size, NUL-padded, so the QString(const char*) read stops at the new
# terminator), move the ELF to libexec/, and leave a self-locating
# bin/ launcher: it cds to the package root for `start` (also when
# leading options precede it, e.g. `--port 18025 start`) so
# ./share/yacreader/server/docroot resolves from any working directory,
# while every other subcommand keeps the caller's working directory so
# relative library paths resolve as invoked. Fail the build if the
# baked string is not present exactly once, so a future keg/upstream
# change cannot silently ship the broken docroot again. The loopback
# settings seed (share/yac-reader-library/YACReaderLibrary.ini into
# var/ under an operator-set XDG_DATA_HOME) stays an operator step
# documented in pkg/packages.json; no brew post_install runs here.

# VERT standalone relocation. The Homebrew keg is the built static
# SvelteKit site under libexec/site plus a self-locating text launcher;
# there is no ELF anywhere in the keg. Only two baked absolute paths
# need rewriting for a standalone host:
#   * VERT_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the serving stage; no Homebrew
#     prefix).
#   * VERT_VAR_DEFAULT: the keg var path -> <package>/var/vert derived
#     from the launcher's own real location (VERT_VAR still overrides
#     it, like BLUESKY_PDS_VAR).
# The launcher already derives libexec/site from readlink -f of its
# own path, so no libexec rewrite is needed. The rewrites run whenever
# the launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds) and match
# indented assignments too (phanpy pattern).
relocate_vert() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/vert"
  [[ -f "$launcher" ]] || return 0
  # Cache the resolved launcher (and any bin/ command alias targeting
  # it) BEFORE replacing a symlinked libexec. A relative launcher link
  # such as `../real-launcher` inside a symlinked libexec
  # (-> share/libexec) resolves against the link's own directory;
  # re-resolving after the copy into <stage>/libexec would select
  # <stage>/real-launcher instead of <stage>/share/real-launcher.
  # Likewise a bin/ alias pointing at the resolved source must be
  # retargeted to the materialized copy below, or it keeps reaching
  # the unrelocated original under share/.
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*VERT_NGINX=.*|VERT_NGINX="nginx"|' \
    -e 's|^[[:space:]]*VERT_VAR_DEFAULT=.*|VERT_VAR_DEFAULT="${VERT_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/vert}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_vert

# Ente.io standalone relocation. The Homebrew keg carries the static Go
# museum binary (no Homebrew prefix) plus its runtime trees, the two
# built Next.js static web exports and a self-locating text launcher;
# only two baked absolute paths need rewriting for a standalone host:
#   * ENTE_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx runtime).
#   * ENTE_VAR_DEFAULT: the keg var path -> <package>/var/ente-io
#     derived from the launcher's own real location (ENTE_VAR still
#     overrides it, like PHANPY_VAR/BLUESKY_PDS_VAR).
# The launcher already derives libexec from readlink -f of its own path,
# so museum/ and web/ need no rewrite. Normalize symlinked parents before
# editing (openregex/mermaid parity) so only the staged copy is touched,
# and retarget bin aliases pointing at the launcher.
relocate_ente_io() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/ente-io"
  [[ -f "$launcher" || -L "$launcher" ]] || return 0
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^ENTE_NGINX=.*|ENTE_NGINX="nginx"|' \
    -e 's|^ENTE_VAR_DEFAULT=.*|ENTE_VAR_DEFAULT="${ENTE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/ente-io}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_ente_io

relocate_yac_reader_library() {
  local keg="$STAGE_DIR"
  local elf="$keg/bin/YACReaderLibraryServer"
  [[ -f "$elf" ]] || return 0
  # Reject a symlinked bin/ before editing (peergos parity): `cp -a`
  # staging preserves an absolute bin link verbatim, and editing through
  # it would rewrite the caller's original binary instead of the staged
  # copy (relativize_links below runs too late). Ordinary kegs install
  # a real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Reject a symlinked libexec/ before patching or moving (path
  # containment): `cp -a` staging preserves an absolute libexec link
  # verbatim, so the `mkdir -p` + `mv` below would write the patched
  # ELF into the link target outside the private stage; the later
  # relativize_links containment check aborts, but its cleanup removes
  # only STAGE_DIR and cannot undo that external write. Ordinary kegs
  # ship no libexec/ at all (this relocation creates it), so reject
  # rather than materialize foreign content into the stage.
  if [[ -L "$keg/libexec" ]]; then
    die "symlinked libexec/ directory in staged package: $keg/libexec"
  fi
  # Materialize a symlinked binary before patching (openregex parity):
  # only the staged copy is ever modified.
  if [[ -L "$elf" ]]; then
    local resolved_elf
    resolved_elf="$(readlink -f -- "$elf")"
    rm -f -- "$elf"
    cp -a -- "$resolved_elf" "$elf"
    # `cp -a` preserves the keg mode (0555 binaries); the writable-stage
    # pass above ran before this copy existed, so make the staged copy
    # owner-writable before the in-place DATADIR patch opens it for
    # writing. The source ELF at $resolved_elf is unchanged.
    chmod u+w -- "$elf"
  fi
  python3 - "$elf" <<'PY'
import re
import sys

path = sys.argv[1]
with open(path, "rb") as handle:
    data = handle.read()
matches = [
    match
    for match in re.finditer(rb"(?<=\x00)(/[ -~]*?/share)\x00", data)
    if b"yac-reader-library" in match.group(1)
]
if len(matches) != 1:
    sys.exit(
        "build-standalone: yac-reader-library: expected exactly one baked "
        f"DATADIR share string in {path}, found {len(matches)}"
    )
match = matches[0]
original = match.group(1)
replacement = b"./share"
if len(replacement) >= len(original):
    sys.exit(
        "build-standalone: yac-reader-library: baked DATADIR "
        f"{original!r} is too short to patch to ./share"
    )
patched = (
    data[: match.start(1)]
    + replacement
    + b"\x00" * (len(original) - len(replacement) + 1)
    + data[match.end() :]
)
with open(path, "wb") as handle:
    handle.write(patched)
print(f"relocated: DATADIR {original.decode('ascii')} -> ./share in {path}")
PY
  local libexec_elf="$keg/libexec/YACReaderLibraryServer"
  if [[ -e "$libexec_elf" ]]; then
    die "unexpected libexec/YACReaderLibraryServer already present in staged package: $libexec_elf"
  fi
  mkdir -p "$keg/libexec"
  mv -- "$elf" "$libexec_elf"
  cat >"$elf" <<'EOF'
#!/usr/bin/env bash
# Standalone launcher for the YACReaderLibrary ELF in libexec/ (see
# relocate_yac_reader_library in pkg/build-standalone.sh). The ELF's
# compiled-in DATADIR is ./share, so `start` -- which resolves the
# web-UI docroot as ./share/yacreader/server/docroot relative to the
# working directory -- runs from the package root; every other
# subcommand keeps the caller's working directory so relative library
# paths resolve exactly as invoked.
YAC_PACKAGE_ROOT="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
# Identify the command: the server accepts leading options before it
# (`[options] command`, e.g. `--port 18025 start`), and --port/--loglevel
# take a separate value argument (or --opt=value), so skip option
# values and honour the `--` terminator before taking the first
# positional word as the command. Only `start` cds (below); every
# other command keeps the caller's directory.
yac_command=""
yac_skip_value=0
yac_after_terminator=0
for yac_arg in "$@"; do
  if ((yac_skip_value)); then
    yac_skip_value=0
    continue
  fi
  if ((yac_after_terminator)); then
    yac_command="$yac_arg"
    break
  fi
  case "$yac_arg" in
  --)
    yac_after_terminator=1
    ;;
  --port | --loglevel)
    yac_skip_value=1
    ;;
  --port=* | --loglevel=*)
    ;;
  -*)
    ;;
  *)
    yac_command="$yac_arg"
    break
    ;;
  esac
done
if [[ "$yac_command" == "start" ]]; then
  cd "$YAC_PACKAGE_ROOT" || exit 1
fi
exec "$YAC_PACKAGE_ROOT/libexec/YACReaderLibraryServer" "$@"
EOF
  chmod +x "$elf" "$libexec_elf"
  printf 'relocated: %s (standalone launcher over libexec ELF, DATADIR=./share)\n' "$elf"
}
relocate_yac_reader_library
# Rybbit standalone relocation. The keg carries the deployed backend
# tree and the Next.js standalone client under libexec/rybbit-app plus
# a self-locating launcher supervising backend + client + nginx; only
# three baked absolute paths need rewriting for a standalone host:
#   * RYBBIT_NODE: the keg's node@24 opt-bin path -> "node" from PATH
#     (the host must provide Node 24: the packaged native addons are
#     built for the upstream Dockerfile's Node 24 major and the
#     launcher refuses other majors; no Homebrew prefix).
#   * RYBBIT_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the frontend server).
#   * RYBBIT_VAR_DEFAULT: the keg var path -> <package>/var/rybbit
#     derived from the launcher's own real location (RYBBIT_VAR still
#     overrides it, like OPENREGEX_VAR).
# The launcher already derives libexec/rybbit-app from readlink -f of
# its own path, so no libexec rewrite is needed; the builder
# inventories and $ORIGIN-rewrites every ELF under libexec/rybbit-app
# (incl. the zstd/rollup/sharp native addons). The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds/
# cal-com/openregex/peergos).
relocate_rybbit() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/rybbit"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^RYBBIT_NODE=.*|RYBBIT_NODE="node"|' \
    -e 's|^RYBBIT_NGINX=.*|RYBBIT_NGINX="nginx"|' \
    -e 's|^RYBBIT_VAR_DEFAULT=.*|RYBBIT_VAR_DEFAULT="${RYBBIT_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/rybbit}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/nginx/state paths)\n' "$launcher"
}
relocate_rybbit
# Get_iPlayer standalone relocation. The Homebrew keg is the upstream
# get_iplayer/get_iplayer.cgi Perl scripts plus the bundled CPAN
# closure under libexec/lib/perl5, fronted by self-locating text
# launchers that derive libexec and PERL5LIB from their own real
# path. Two things need rewriting/bundling for a standalone host:
#   * GETIPLAYER_FFMPEG: the keg's ffmpeg opt-bin path ->
#     "ffmpeg" from PATH (the host must provide ffmpeg).
#   * The XS modules (XML::LibXML, Net::SSLeay) link brewed
#     libxml2.so.16 / libssl.so.4 / libcrypto.so.4 / libz.so.1. The
#     host ships OpenSSL 3 sonames (and version symbols that lack
#     OPENSSL_4.1.0, verified: the extracted SSLeay.so fails to load
#     against the system libcrypto.so.4), so all four libraries are
#     bundled from their dep kegs into lib/ (icecast openssl@4
#     precedent); their own DT_NEEDED closure is only libc/libm and
#     each other. Declared in pkg/packages.json (libraries); the
#     deep-ELF pass reaches lib/ as $ORIGIN.
# Get_iPlayer staged-tree writability. Homebrew kegs install regular
# files read-only (0555 launchers, 0444 libraries) and `cp -a` staging
# preserves those modes; GNU sed -i creates its temp file inside the
# file's own directory, so a 0555 libexec/ breaks the launcher edit
# and a 0444 lib/<soname> breaks the bundled-copy overwrite. Make the
# private staged libexec/ + lib/ trees owner-writable WITHOUT following
# any remaining external links (-P: chmod the staged link or dir
# itself, never the referent outside the stage); caller-owned modes
# stay unchanged and the earlier global find -type f pass never sees
# post-staging copies.
get_iplayer_ensure_writable() {
  local keg="$STAGE_DIR"
  local dir target
  for dir in "$keg/libexec" "$keg/lib"; do
    [[ -e "$dir" || -L "$dir" ]] || continue
    if [[ -L "$dir" && ! -e "$dir" ]]; then
      # Dangling link: relativize_links dies on it below with the
      # package-qualified message; leave it untouched here.
      continue
    fi
    if [[ -f "$dir" && ! -L "$dir" ]]; then
      chmod u+w -- "$dir"
    elif [[ -d "$dir" ]]; then
      # -P: never follow a staged symlink to a caller-owned dir.
      find -P "$dir" -type d -exec chmod u+w {} +
      find -P "$dir" -type f -exec chmod u+w {} +
    else
      target="$(readlink -f -- "$dir" 2>/dev/null || true)"
      case "$target" in
      "$STAGE_DIR"/*)
        chmod u+w -- "$dir"
        ;;
      esac
    fi
  done
}

# Get_iPlayer staged-link materialization. `cp -a` staging preserves an
# absolute libexec/ (or launcher) symlink verbatim, and `sed -i` through
# it would rewrite the caller's original launcher instead of the staged
# copy (the relativize_links containment check below runs too late,
# after the edit). Replace staged links with real copies so only the
# staged tree is ever modified (openregex/gamevault parity). A symlinked
# lib/ (or an existing lib/<soname> link) is materialized before
# writing, so cp -L can never follow a link out of the staged tree
# (icecast discipline).
get_iplayer_materialize_links() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/get-iplayer-web"
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  # The staged libexec is now a private directory; restore owner-write
  # before unlinking a symlinked launcher inside it (rm -f needs write
  # permission on the containing directory, and cp -a may have
  # preserved a 0555 mode from the keg or a symlinked source dir).
  chmod u+w -- "$keg/libexec"
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  if [[ -L "$keg/lib" ]]; then
    local resolved_lib
    resolved_lib="$(readlink -f -- "$keg/lib" 2>/dev/null || true)"
    if [[ -z "$resolved_lib" || ! -d "$resolved_lib" ]]; then
      die "relocate_get_iplayer: dangling staged lib link: $keg/lib"
    fi
    rm -f -- "$keg/lib"
    mkdir -p "$keg/lib"
    cp -a "$resolved_lib"/. "$keg/lib"/
  fi
  mkdir -p "$keg/lib"
}

# Get_iPlayer bundled-library source search. The XS modules (XML::LibXML,
# Net::SSLeay) link brewed libxml2.so.16 / libssl.so.4 / libcrypto.so.4 /
# libz.so.1; each dep is found under its dep keg, trying the brew prefix
# derived from the baked ffmpeg path first, then the prefix above the
# staged input, then the input's own physical tree.
get_iplayer_find_library() {
  local brew_prefix="$1" dep_name="$2" dep_lib="$3"
  local candidate result=""
  for candidate in \
    "$brew_prefix/opt/$dep_name/lib/$dep_lib" \
    "$(dirname -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$INPUT_DIR")")")")/opt/$dep_name/lib/$dep_lib" \
    "$(cd "$INPUT_DIR" 2>/dev/null && pwd -P)/opt/$dep_name/lib/$dep_lib"; do
    if [[ -f "$candidate" ]]; then
      result="$candidate"
      break
    fi
  done
  printf '%s' "$result"
}

# Get_iPlayer bundled-library materialization. Copy each XS-linked brewed
# library into lib/ (host OpenSSL 3 sonames cannot load SSLeay.so), first
# replacing a staged lib/<soname> symlink so cp -L can never follow a
# link out of the staged tree.
get_iplayer_bundle_libraries() {
  local keg="$STAGE_DIR" brew_prefix="$1"
  local dep_lib dep_name dep_src
  for dep_lib in libssl.so.4 libcrypto.so.4 libxml2.so.16 libz.so.1; do
    case "$dep_lib" in
    libssl.so.4 | libcrypto.so.4) dep_name="openssl@4" ;;
    libxml2.so.16) dep_name="libxml2" ;;
    libz.so.1) dep_name="zlib-ng-compat" ;;
    *) die "relocate_get_iplayer: unknown bundled library $dep_lib" ;;
    esac
    dep_src="$(get_iplayer_find_library "$brew_prefix" "$dep_name" "$dep_lib")"
    if [[ -n "$dep_src" ]]; then
      if [[ -d "$keg/lib/$dep_lib" && ! -L "$keg/lib/$dep_lib" ]]; then
        die "relocate_get_iplayer: bundled library path is a directory: $keg/lib/$dep_lib"
      fi
      if [[ -L "$keg/lib/$dep_lib" ]]; then
        rm -f -- "$keg/lib/$dep_lib"
      fi
      cp -LT -- "$dep_src" "$keg/lib/$dep_lib"
      # cp without -p keeps the source's read-only mode (0444 in the
      # opt keg); patchelf later in the pipeline rewrites every ELF
      # (rpath trimming), so restore owner-write on the private copy
      # while leaving the caller's source untouched.
      chmod u+w -- "$keg/lib/$dep_lib"
      printf 'bundled: %s -> %s/lib/%s\n' "$dep_src" "$keg" "$dep_lib"
    else
      die "relocate_get_iplayer: bundled library source not found for $dep_lib (tried $brew_prefix/opt/$dep_name/lib/)"
    fi
  done
}

relocate_get_iplayer() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/get-iplayer-web"
  [[ -f "$launcher" ]] || return 0
  get_iplayer_materialize_links
  # Writability for read-only keg trees (thread 4: 0555 libexec
  # breaking sed -i, 0444 soname breaking the bundled copy) is
  # restored on the private staged copies -- after materialization
  # so post-copy modes are covered, before the first modification.
  get_iplayer_ensure_writable
  # Derive the brew prefix that built this keg from the baked ffmpeg
  # opt-bin path (<prefix>/opt/ffmpeg/bin/ffmpeg, four levels up) so
  # relocation works for kegs built under any HOMEBREW_PREFIX.
  local baked_ffmpeg brew_prefix
  baked_ffmpeg="$(sed -n 's|^[[:space:]]*GETIPLAYER_FFMPEG="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  brew_prefix="$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "$baked_ffmpeg")")")")"
  sed -i \
    -e 's|^[[:space:]]*GETIPLAYER_FFMPEG=.*|GETIPLAYER_FFMPEG="ffmpeg"|' \
    "$launcher"
  printf 'relocated: %s (standalone ffmpeg path)\n' "$launcher"
  get_iplayer_bundle_libraries "$brew_prefix"
}
relocate_get_iplayer

# Koito standalone relocation. The keg is the compiled Go server
# (libexec/koito-server), the staged static client tree under
# libexec/koito-app, and a self-locating text launcher; only one baked
# absolute path needs rewriting for a standalone host:
#   * KOITO_VAR_DEFAULT: the keg var path -> <package>/var/koito derived
#     from the launcher's own real location (KOITO_VAR still overrides it,
#     and KOITO_CONFIG_DIR selects the state directory directly).
# The launcher already derives libexec from readlink -f of its own path, so
# no libexec rewrite is needed; the builder inventories the ELF
# (libexec/koito-server) and $ORIGIN-rewrites its RUNPATH to $ORIGIN/../lib,
# dropping the baked brewed vips opt path (the host must provide
# libvips.so.42 from its system loader path). The rewrite runs whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX.
relocate_koito() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/koito"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute libexec/launcher symlink verbatim, and sed -i through it
  # would rewrite the caller's original launcher instead of the staged
  # copy (relativize_links containment runs too late).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^KOITO_VAR_DEFAULT=.*|KOITO_VAR_DEFAULT="${KOITO_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/koito}"|' \
    "$launcher"
  printf 'relocated: %s (standalone state paths)\n' "$launcher"
}
relocate_koito

# OCS Inventory NG standalone relocation. The Homebrew keg carries the
# Django backend tree and cp313 dependency closure under libexec/backend
# and libexec/site-packages, the prebuilt Vue frontend under
# libexec/frontend, and a self-locating launcher supervising gunicorn
# (private unix socket) + nginx on the tap port; only four baked absolute
# paths need rewriting for a standalone host:
#   * OCS_INVENTORY_NG_PYTHON: the keg's python@3.13 opt-bin path ->
#     "python3.13" from PATH (the host must provide CPython 3.13; the
#     packaged extension modules -- python-ldap, psycopg2-binary, lxml,
#     cryptography -- are cp313 builds and the launcher refuses other
#     minors; no Homebrew prefix).
#   * OCS_INVENTORY_NG_NGINX: the keg's nginx opt-bin path -> "nginx"
#     from PATH (the host must provide nginx for the frontend server).
#   * OCS_INVENTORY_NG_VAR_DEFAULT: the keg var path -> package-relative
#     <package>/var/ocs-inventory-ng derived from the launcher's own real
#     location (OCS_INVENTORY_NG_VAR still overrides it, the LXC installer
#     pins a stable /opt path).
#   * OCS_INVENTORY_NG_ENV_DEFAULT: the keg etc path -> package-relative
#     <package>/var/ocs-inventory-ng/ocs-inventory-ng.env derived the same
#     way (OCS_INVENTORY_NG_ENV_FILE still overrides it).
# The launcher already derives backend/frontend/site-packages from
# readlink -f of its own path, so no libexec rewrite is needed. The builder
# inventories and $ORIGIN-rewrites every ELF under the keg (including the
# site-packages Python extensions; the psycopg2 wheel's baked
# $ORIGIN/../psycopg2_binary.libs RPATH is preserved) and folds the
# brewed openldap/cyrus-sasl RPATH entries into the package lib/ entry;
# the host supplies libldap.so.2/liblber.so.2/libsasl2.so.3 (distro
# libldap2 + libsasl2-2). The rewrites run whenever the launcher exists,
# for kegs built under any HOMEBREW_PREFIX (rybbit/openregex parity).
relocate_ocs_inventory_ng() {
  [[ "$PACKAGE" == "ocs-inventory-ng" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/ocs-inventory-ng"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^OCS_INVENTORY_NG_PYTHON=.*|OCS_INVENTORY_NG_PYTHON="python3.13"|' \
    -e 's|^OCS_INVENTORY_NG_NGINX=.*|OCS_INVENTORY_NG_NGINX="nginx"|' \
    -e 's|^OCS_INVENTORY_NG_VAR_DEFAULT=.*|OCS_INVENTORY_NG_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/ocs-inventory-ng"|' \
    -e 's|^OCS_INVENTORY_NG_ENV_DEFAULT=.*|OCS_INVENTORY_NG_ENV_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/ocs-inventory-ng/ocs-inventory-ng.env"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/nginx/state paths)\n' "$launcher"
}
relocate_ocs_inventory_ng

# LightRAG standalone relocation. The Homebrew keg is the staged
# Python sources + built WebUI under libexec/lightrag, the vendored
# cp312 wheels under libexec/site-packages, and a self-locating text
# launcher. Only three baked absolute paths need rewriting for a
# standalone host:
#   * LIGHTRAG_PYTHON: the keg's python@3.12 path -> "python3.12"
#     from PATH (the host must provide CPython 3.12; the vendored
#     wheels are cp312 builds).
#   * LIGHTRAG_CAIRO_LIB: the keg's cairo lib dir -> "" (empty; the
#     launcher then relies on the host's system libcairo, which
#     cairocffi finds via the loader path -- without it SVG
#     rasterization logs a warning and skips those images).
#   * LIGHTRAG_VAR_DEFAULT: the keg var path ->
#     <package>/var/lightrag derived from the launcher's own real
#     location (LIGHTRAG_VAR still overrides it, like NUTIFY_VAR).
# The launcher already derives libexec from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF incl. the site-packages extension
# wheels and the pillow.libs/numpy.libs payloads. The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/nutify).
relocate_lightrag() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/lightrag-server"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging
  # preserves an absolute `libexec` (or launcher) symlink verbatim,
  # and `sed -i` through it would rewrite the caller's original
  # launcher instead of the staged copy (the relativize_links
  # containment check below runs too late, after the edit). Replace
  # staged links with real copies so only the staged tree is ever
  # modified (nutify/openregex parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^LIGHTRAG_PYTHON=.*|LIGHTRAG_PYTHON="python3.12"|' \
    -e 's|^LIGHTRAG_CAIRO_LIB=.*|LIGHTRAG_CAIRO_LIB=""|' \
    -e 's|^LIGHTRAG_VAR_DEFAULT=.*|LIGHTRAG_VAR_DEFAULT="${LIGHTRAG_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/lightrag}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/cairo/state paths)\n' "$launcher"
}
relocate_lightrag

# Thirteen Foot Ladder (13ft) standalone relocation. The Homebrew keg is
# the staged Flask app (portable.py + locales + logo) under
# libexec/app, the CPython 3.13 wheel closure under
# libexec/site-packages, and a self-locating launcher at
# libexec/thirteen-footladder (bin/thirteen-footladder symlink). Only two
# baked absolute paths need rewriting for a standalone host:
#   * THIRTEEN_FOOTLADDER_PYTHON: the keg's python@3.13 path ->
#     "python3.13" from PATH (the host must provide CPython 3.13: the
#     packaged charset_normalizer/markupsafe wheels are cp313 builds
#     and the launcher refuses other minors; no Homebrew prefix).
#   * THIRTEEN_FOOTLADDER_VAR_DEFAULT: the keg var path ->
#     <package>/var/thirteen-footladder derived from the launcher's own
#     real location (THIRTEEN_FOOTLADDER_VAR still overrides it).
# The launcher already derives libexec from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF incl. the site-packages extension wheels
# (charset_normalizer cd/md and markupsafe _speedups). The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/lightrag).
relocate_thirteen_footladder() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/thirteen-footladder"
  [[ -f "$launcher" ]] || return 0
  # Cache the resolved launcher target before replacing a symlinked
  # libexec: a relative launcher link (e.g. ../real-launcher inside
  # libexec -> share/libexec) resolves against its original directory and
  # would point at a missing path after materializing libexec at the top
  # level. Copy the cached target into the staged launcher instead.
  local launcher_source
  launcher_source="$(readlink -f -- "$launcher")"
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    # cp -a preserves the source directory/file modes on the staged copy;
    # a 0555 source libexec would leave the private copy read-only and
    # make the sed -i rewrite below fail with Permission denied. Restore
    # owner-write non-following on the staged copy only so the caller's
    # source tree (and any external link target) is untouched.
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} +
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
    chmod u+w -- "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^THIRTEEN_FOOTLADDER_PYTHON=.*|THIRTEEN_FOOTLADDER_PYTHON="python3.13"|' \
    -e 's|^THIRTEEN_FOOTLADDER_VAR_DEFAULT=.*|THIRTEEN_FOOTLADDER_VAR_DEFAULT="${THIRTEEN_FOOTLADDER_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/thirteen-footladder}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_thirteen_footladder

# Claper standalone relocation. The Homebrew keg is the Elixir release
# under libexec/release (bundled ERTS) plus a self-locating launcher;
# only two baked absolute paths need rewriting for a standalone host:
#   * CLAPER_RELEASE_BIN: the keg libexec/release/bin/claper path ->
#     package-relative libexec/release/bin/claper derived from the
#     launcher's own real location (no Homebrew prefix), so the same
#     launcher works extracted anywhere.
#   * CLAPER_STORAGE_DEFAULT: the keg var/claper path ->
#     <package>/var/claper derived the same way (the launcher still
#     honors an explicit PRESENTATION_STORAGE_DIR override).
# The launcher already derives nothing else absolute; the builder
# inventories and $ORIGIN-rewrites every ELF incl. the bundled ERTS
# (erts-*/bin/ -> $ORIGIN, libexec/release/bin/ is a shell script).
# The rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).

# Artwork Uploader for Plex standalone relocation. The Homebrew keg is the
# staged Flask sources under libexec, the pinned cp314 wheels under
# libexec/site-packages, and a self-locating text launcher. Only two baked
# absolute paths need rewriting for a standalone host:
#   * ARTWORK_UPLOADER_PYTHON: the keg's python@3.14 path -> "python3.14"
#     from PATH (the host must provide CPython 3.14: the packaged wheels
#     are cp314 builds and the launcher refuses other minors; no Homebrew
#     prefix).
#   * ARTWORK_UPLOADER_VAR_DEFAULT: the keg var path ->
#     <package>/var/artwork-uploader-for-plex derived from the launcher's
#     own real location (ARTWORK_UPLOADER_VAR still overrides, like
#     LIGHTRAG_VAR).
# The launcher already derives libexec from readlink -f of its own real
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF incl. the site-packages extension wheels and
# the pillow.libs payloads. The rewrites run whenever the launcher exists,
# for kegs built under any HOMEBREW_PREFIX (kyojin/whishper/lightrag
# parity).
relocate_artwork_uploader_for_plex() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/artwork-uploader-for-plex"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing (lightrag/openregex
  # parity): `cp -a` staging preserves an absolute libexec (or launcher)
  # symlink verbatim, and `sed -i` through it would rewrite the caller's
  # original launcher instead of the staged copy. Replace staged links
  # with real copies so only the staged tree is ever modified.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^ARTWORK_UPLOADER_PYTHON=.*|ARTWORK_UPLOADER_PYTHON="python3.14"|' \
    -e 's|^ARTWORK_UPLOADER_VAR_DEFAULT=.*|ARTWORK_UPLOADER_VAR_DEFAULT="${ARTWORK_UPLOADER_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/artwork-uploader-for-plex}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_artwork_uploader_for_plex

# Chandra OCR standalone relocation. The Homebrew keg is the staged
# upstream package sources under libexec/chandra, the uv.lock-pinned
# cp312 wheels under libexec/site-packages, and three self-locating text
# launchers (libexec/{chandra,chandra_app,chandra_vllm}). Only two baked
# absolute paths need rewriting for a standalone host:
#   * CHANDRA_PYTHON: the keg's python@3.12 path -> "python3.12" from
#     PATH (the host must provide CPython 3.12; the packaged wheels are
#     cp312 builds).
#   * CHANDRA_VAR_DEFAULT: the keg var path -> <package>/var/chandra-ocr
#     derived from the launcher's own real location (CHANDRA_VAR still
#     overrides it, like LIGHTRAG_VAR).
# Each launcher already derives libexec from readlink -f of its own path,
# so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF incl. the site-packages extension wheels
# (Pillow/pydantic-core/jiter/pypdfium2). The rewrites run whenever any
# launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with lightrag/kyojin/whishper).
relocate_chandra() {
  local keg="$STAGE_DIR"
  [[ -d "$keg/libexec" ]] || return 0
  local launcher
  local found=0
  for launcher in chandra chandra_app chandra_vllm; do
    if [[ -f "$keg/libexec/$launcher" ]]; then
      found=1
    fi
  done
  ((found)) || return 0
  # Normalize symlinked parents before editing: `cp -a` staging
  # preserves an absolute libexec (or launcher) symlink verbatim, and
  # `sed -i` through it would rewrite the caller's original launcher
  # instead of the staged copy (lightrag/nutify parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  for launcher in chandra chandra_app chandra_vllm; do
    local path="$keg/libexec/$launcher"
    [[ -f "$path" ]] || continue
    if [[ -L "$path" ]]; then
      local resolved_launcher
      resolved_launcher="$(readlink -f -- "$path")"
      rm -f -- "$path"
      cp -a -- "$resolved_launcher" "$path"
    fi
    # shellcheck disable=SC2016 # $()/${...} must reach the file literally
    sed -i \
      -e 's|^CHANDRA_PYTHON=.*|CHANDRA_PYTHON="python3.12"|' \
      -e 's|^CHANDRA_VAR_DEFAULT=.*|CHANDRA_VAR_DEFAULT="${CHANDRA_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/chandra-ocr}"|' \
      "$path"
    printf 'relocated: %s (standalone python/state paths)\n' "$path"
  done
}
relocate_chandra

# Diskover CE standalone relocation. The Homebrew keg stages the
# upstream Python indexer and PHP web UI under libexec/diskover and
# libexec/diskover-web, the pinned wheels under libexec/site-packages,
# and a self-locating text launcher; only three baked absolute paths
# need rewriting for a standalone host:
#   * DISKOVER_CE_PHP: the keg's php opt-bin path -> "php" from PATH
#     (the host must provide PHP 8 CLI with the sqlite3 and curl
#     extensions for the built-in web server).
#   * DISKOVER_CE_PYTHON: the keg's python@3.12 opt-bin path ->
#     "python3" from PATH (the host must provide Python >= 3.8 for the
#     scan command; the only compiled wheel is PyYAML's optional cp312
#     accelerator, which PyYAML skips in favor of its pure-Python
#     loader when the host interpreter minor differs).
#   * DISKOVER_CE_VAR_DEFAULT: the keg var path ->
#     <package>/var/diskover-ce derived from the launcher's own real
#     location (DISKOVER_CE_VAR still overrides it, like LIGHTRAG_VAR).
# The launcher already derives libexec from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites every ELF incl. the site-packages extension wheel.
# The rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_diskover_ce() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/diskover-ce"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex/lightrag parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^DISKOVER_CE_PHP=.*|DISKOVER_CE_PHP="php"|' \
    -e 's|^DISKOVER_CE_PYTHON=.*|DISKOVER_CE_PYTHON="python3"|' \
    -e 's|^DISKOVER_CE_VAR_DEFAULT=.*|DISKOVER_CE_VAR_DEFAULT="${DISKOVER_CE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/diskover-ce}"|' \
    "$launcher"
  printf 'relocated: %s (standalone php/python/state paths)\n' "$launcher"
}
relocate_diskover_ce

# Psono standalone relocation. The Homebrew keg is the staged Psono
# sources under libexec/psono-app, the CPython 3.14 dependency closure
# under libexec/site-packages, the pristine settings sample under
# share/psono and a self-locating text launcher. Only two baked absolute
# paths need rewriting for a standalone host:
#   * PSONO_PYTHON: the keg's python@3.14 opt-bin path -> "python3.14"
#     from PATH (the host must provide CPython 3.14; the packaged wheels
#     and the compiled scrypt extension are cp314 builds and the launcher
#     refuses other minors).
#   * PSONO_HOME_DEFAULT: the keg var/psono path ->
#     <package>/var/psono derived from the launcher's own real location
#     (PSONO_HOME still overrides it).
# The launcher already derives libexec/app/sample from readlink -f of
# its own path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF incl. the site-packages extension wheels
# and their vendored .libs closures. The rewrites run whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/lightrag).
relocate_psono() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/psono"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging
  # preserves an absolute `libexec` (or launcher) symlink verbatim, and
  # `sed -i` through it would rewrite the caller's original launcher
  # instead of the staged copy (the relativize_links containment check
  # below runs too late, after the edit). Replace staged links with real
  # copies so only the staged tree is ever modified (openregex/lightrag
  # parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^PSONO_PYTHON=.*|PSONO_PYTHON="python3.14"|' \
    -e 's|^PSONO_HOME_DEFAULT=.*|PSONO_HOME_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/psono"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_psono

# OpenCTI standalone relocation. The Homebrew keg is the production
# release tree under libexec/app, the bundled Python packages, the
# python-bin wrappers (python3/python3-config), the worker sources and
# two self-locating text launchers (opencti, opencti-worker). Baked
# absolute paths needing a standalone host rewrite:
#   * OPENCTI_NODE: the keg's node opt-bin path -> "node" from PATH.
#   * OPENCTI_VAR_DEFAULT: the keg var/opencti path -> <package>/var/
#     opencti derived from the launcher's own real location
#     (OPENCTI_VAR still overrides it).
#   * OPENCTI_WORKER_PYTHON: the worker launcher's python@3.13 path ->
#     "python3.13" from PATH.
#   * python-bin/python3 and python-bin/python3-config wrappers: their
#     baked exec targets -> "python3.13" / "python3.13-config" from PATH
#     (node-calls-python calls python3-config at startup and python-shell
#     runs python3 for child scripts). The host must provide CPython
#     3.13 and libpython3.13.so.1.0 (the rebuilt node-calls-python addon
#     links it; the builder's $ORIGIN rewrite drops the brewed python
#     RPATH and the validator resolves it via LD_LIBRARY_PATH on the
#     publish runner / the system loader path on Debian 13 hosts).
# The launchers already derive app/libexec paths from their own real
# location, so no libexec path rewrite is needed; the builder
# inventories and $ORIGIN-rewrites every ELF (incl. node-calls-python,
# re2, @datadog/pprof prebuilds and the Python wheel extensions). The
# rewrites run whenever the files exist, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with lightrag/openregex).
relocate_opencti() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/opencti"
  local worker="$keg/libexec/opencti-worker"
  local file resolved pywrap wrap
  # Leave other packages' kegs untouched (including fixtures with a
  # symlinked libexec that other relocation functions must see first).
  if [[ ! -e "$launcher" && ! -e "$worker" && ! -e "$keg/libexec/python-bin" ]]; then
    return 0
  fi
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  for file in "$launcher" "$worker" "$keg/libexec/python-bin/python3" "$keg/libexec/python-bin/python3-config"; do
    if [[ -L "$file" ]]; then
      resolved="$(readlink -f -- "$file")"
      rm -f -- "$file"
      cp -a -- "$resolved" "$file"
    fi
  done
  if [[ -f "$launcher" ]]; then
    # shellcheck disable=SC2016 # $()/${...} must reach the file literally
    sed -i \
      -e 's|^OPENCTI_NODE=.*|OPENCTI_NODE="node"|' \
      -e 's|^OPENCTI_VAR_DEFAULT=.*|OPENCTI_VAR_DEFAULT="${OPENCTI_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/opencti}"|' \
      "$launcher"
    printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
  fi
  if [[ -f "$worker" ]]; then
    sed -i \
      -e 's|^OPENCTI_WORKER_PYTHON=.*|OPENCTI_WORKER_PYTHON="python3.13"|' \
      "$worker"
    printf 'relocated: %s (standalone python path)\n' "$worker"
  fi
  for pywrap in python3 python3-config; do
    wrap="$keg/libexec/python-bin/$pywrap"
    [[ -f "$wrap" ]] || continue
    if [[ "$pywrap" == "python3" ]]; then
      # shellcheck disable=SC2016 # literal "$@" must reach the wrapper
      sed -i -e 's|^exec ".*" "\$@"$|exec "python3.13" "$@"|' "$wrap"
    else
      # shellcheck disable=SC2016 # literal "$@" must reach the wrapper
      sed -i -e 's|^exec ".*" "\$@"$|exec "python3.13-config" "$@"|' "$wrap"
    fi
  done
  printf 'relocated: %s (standalone python-bin wrappers)\n' "$keg/libexec/python-bin"
}
relocate_opencti

relocate_claper() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/claper"
  # Reject a symlinked bin/ before any early return (relocate_peergos
  # parity): `cp -a` staging preserves an absolute bin link verbatim,
  # and the alias replacement below follows the staged `bin` parent,
  # so it would replace the caller's original command through the
  # link instead of the staged copy (the relativize_links
  # containment check below runs too late, after the edit).
  # Ordinary kegs install a real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  [[ -f "$launcher" ]] || return 0
  # Cache the resolved launcher (and any bin/ command alias targeting
  # it) BEFORE replacing a symlinked libexec. A relative launcher link
  # such as `../real-launcher` inside a symlinked libexec
  # (-> share/libexec) resolves against the link's own directory;
  # re-resolving after the copy into <stage>/libexec would select
  # <stage>/real-launcher instead of <stage>/share/real-launcher.
  # Likewise a bin/ alias pointing at the resolved source must be
  # retargeted to the materialized copy below, or it keeps reaching
  # the unrelocated original under share/.
  # (mermaid-live-editor parity: bin/claper -> libexec/claper ships as
  # a symlink into the same keg, and bin/ is enumerated after the
  # libexec copy, so alias matching must run before materialization.)
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  # Reject a symlinked bin/ before enumeration (relocate_peergos
  # parity, also enforced at function entry so packages without a
  # staged launcher still fail fast): `cp -a` staging preserves an
  # absolute bin link verbatim, and the alias replacement below
  # follows the staged `bin` parent, so it would replace the caller's
  # original command through the link instead of the staged copy (the
  # relativize_links containment check below runs too late, after the
  # edit). Ordinary kegs install a real bin/ directory.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified (openregex parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^CLAPER_RELEASE_BIN=.*|CLAPER_RELEASE_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/release/bin/claper"|' \
    -e 's|^CLAPER_STORAGE_DEFAULT=.*|CLAPER_STORAGE_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/claper"|' \
    "$launcher"
  printf 'relocated: %s (standalone release/state paths)\n' "$launcher"
}
relocate_claper

# Minecraft Server standalone relocation. The Homebrew keg is the
# pinned official Mojang server.jar under share/minecraft-server plus a
# self-locating text launcher; there is no ELF anywhere in the keg. Two
# baked absolute paths need rewriting for a standalone host:
#   * MINECRAFT_SERVER_JAVA: the keg's openjdk@25 opt-bin java path ->
#     "java" from PATH (the host must provide Java 25 or newer; upstream
#     java-runtime-epsilon requires Java 25, and the launcher refuses
#     older majors before starting; no Homebrew prefix).
#   * MINECRAFT_SERVER_VAR_DEFAULT: the keg var path ->
#     <package>/var/minecraft-server derived from the launcher's own
#     real location (MINECRAFT_SERVER_VAR still overrides it, like
#     BLUESKY_PDS_VAR; the ProxmoxVE installer pins a stable path).
# The launcher already derives share/minecraft-server and the sample
# from readlink -f of its own path, so no other rewrite is needed; the
# builder inventories the package (no ELF) and validation runs with
# --allow-no-elf. The rewrites run whenever the launcher exists, for
# kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with
# kyojin/whishper/bluesky-pds/cal-com).
relocate_minecraft_server() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/minecraft-server"
  [[ -f "$launcher" ]] || return 0
  # Cache the resolved launcher target before replacing a symlinked
  # libexec: a relative launcher link (e.g. ../real-launcher inside
  # libexec -> share/libexec) resolves against its original directory and
  # would point at a missing path after materializing libexec at the top
  # level. Copy the cached target into the staged launcher instead.
  local launcher_source
  launcher_source="$(readlink -f -- "$launcher")"
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (openregex/cal-com parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    # cp -a preserves the source directory/file modes on the staged copy;
    # a 0555 source libexec would leave the private copy read-only and
    # make the sed -i rewrite below fail with Permission denied. Restore
    # owner-write non-following on the staged copy only so the caller's
    # source tree (and any external link target) is untouched.
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} +
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
    chmod u+w -- "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^MINECRAFT_SERVER_JAVA=.*|MINECRAFT_SERVER_JAVA="${MINECRAFT_SERVER_JAVA:-java}"|' \
    -e 's|^MINECRAFT_SERVER_VAR_DEFAULT=.*|MINECRAFT_SERVER_VAR_DEFAULT="${MINECRAFT_SERVER_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/minecraft-server}"|' \
    "$launcher"
  printf 'relocated: %s (standalone java/state paths)\n' "$launcher"
}
relocate_minecraft_server

# AirConnect standalone relocation. The Homebrew keg carries the upstream
# airupnp/aircast ELFs as libexec/*.real behind self-locating shell
# launchers (libexec/airupnp, libexec/aircast symlinked from bin/), plus
# the pkgshare samples and an airconnect-service supervisor. Only the two
# baked absolute config/state defaults in the launchers need rewriting:
#   * AIRCONNECT_VAR_DEFAULT: the keg var/airconnect path ->
#     <package>/var/airconnect derived from the launcher's own root.
#   * AIRCONNECT_CONFIG_DEFAULT: the keg etc/airconnect/<bridge>.xml path
#     -> <package>/var/airconnect/<bridge>.xml (the standalone analogue of
#     the editable etc config; the launcher seeds it from share/airconnect
#     on first use and never overwrites an existing file).
# The launcher already resolves its real binary/sample from its own root,
# and the supervisor self-locates its root, so no other baked path ships.
# The builder inventories and $ORIGIN-rewrites both .real ELFs (their only
# DT_NEEDEDs are the host glibc loader libraries).
relocate_airconnect() {
  [[ "$PACKAGE" == "airconnect" ]] || return 0
  local keg="$STAGE_DIR"
  local name launcher
  # Normalize a symlinked libexec before editing (openregex/peergos
  # parity): `cp -a` staging preserves an absolute link verbatim, and
  # sed -i through it would rewrite the caller's original launcher
  # instead of the staged copy.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  for name in airupnp aircast; do
    launcher="$keg/libexec/$name"
    [[ -f "$launcher" ]] || continue
    if [[ -L "$launcher" ]]; then
      local resolved_launcher
      resolved_launcher="$(readlink -f -- "$launcher")"
      rm -f -- "$launcher"
      cp -a -- "$resolved_launcher" "$launcher"
    fi
    # shellcheck disable=SC2016 # ${...} must reach the file literally
    sed -i \
      -e "s|^AIRCONNECT_VAR_DEFAULT=.*|AIRCONNECT_VAR_DEFAULT=\"\${AIRCONNECT_ROOT}/var/airconnect\"|" \
      -e "s|^AIRCONNECT_CONFIG_DEFAULT=.*|AIRCONNECT_CONFIG_DEFAULT=\"\${AIRCONNECT_ROOT}/var/airconnect/${name}.xml\"|" \
      "$launcher"
    printf 'relocated: %s (standalone config/state paths)\n' "$launcher"
  done
}
relocate_airconnect

# Cloudflare Mesh standalone relocation. The Homebrew keg is a pure
# text-keg wrapper (libexec/cloudflare-mesh shell launcher + pkgshare
# env sample); no Cloudflare binary ships in the package. Only one baked
# absolute path needs rewriting for a standalone host:
#   * CLOUDFLARE_MESH_VAR_DEFAULT: the keg var/cloudflare-mesh path ->
#     <package>/var/cloudflare-mesh derived from the launcher's own real
#     location (CLOUDFLARE_MESH_VAR still overrides it). The launcher's
#     env-file default derives from that var root, and the LXC installer
#     additionally sets CLOUDFLARE_MESH_ENV_FILE to its stable path.
# The rewrite runs whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (kyojin/whishper/phanpy parity). The publish job
# passes --script-only because the launcher is the only binary.
relocate_cloudflare_mesh() {
  [[ "$PACKAGE" == "cloudflare-mesh" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/cloudflare-mesh"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^CLOUDFLARE_MESH_VAR_DEFAULT=.*|CLOUDFLARE_MESH_VAR_DEFAULT="${CLOUDFLARE_MESH_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/cloudflare-mesh}"|' \
    "$launcher"
  printf 'relocated: %s (standalone state path)\n' "$launcher"
}
relocate_cloudflare_mesh

# MythTV standalone relocation. The keg installs self-locating shell
# launchers in bin/ that exec the compiled ELFs under libexec/mythtv/bin
# (the deep-ELF RPATH rewrite reaches the package lib/ from there) and
# export MYTHTVDIR from their own path. Only the editable config/var
# defaults baked into each wrapper point at the build machine's
# Homebrew etc/var, so rewrite those two anchored assignments to
# package-relative paths derived from the launcher's own real location.
# The config sample and package data stay under share/mythtv/; create
# the writable etc/mythtv and var/mythtv/var/log targets a standalone
# host has no brew post_install to seed.
relocate_mythtv() {
  [[ "$PACKAGE" == "mythtv" ]] || return 0
  local keg="$STAGE_DIR"
  local bin_dir="$keg/bin"
  [[ -d "$bin_dir" ]] || return 0
  if [[ -L "$bin_dir" ]]; then
    die "symlinked bin/ directory in staged package: $bin_dir"
  fi
  local input_root launcher found=0 target resolved staged_source
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  for launcher in "$bin_dir"/myth*; do
    [[ -e "$launcher" || -L "$launcher" ]] || continue
    if [[ -L "$launcher" ]]; then
      target="$(readlink -- "$launcher")"
      resolved="$(readlink -f -- "$launcher" || true)"
      if [[ -z "$resolved" || ! -f "$resolved" ]]; then
        die "relocate_mythtv: launcher symlink does not resolve to a regular file: $launcher -> $target"
      fi
      # Normalize legitimate input-prefix links to their staged copy
      # before checking containment: an absolute keg link preserved by
      # `cp -a` resolves under the caller's input prefix, not the stage.
      case "$resolved" in
      "$keg"/*) staged_source="$resolved" ;;
      "$input_root"/*) staged_source="$keg/${resolved#"$input_root"/}" ;;
      *) die "relocate_mythtv: launcher symlink escapes input prefix and stage: $launcher -> $target" ;;
      esac
      case "$staged_source" in
      "$keg"/*) ;;
      *) die "relocate_mythtv: launcher symlink escapes staged package: $launcher -> $target" ;;
      esac
      [[ -f "$staged_source" ]] || die "relocate_mythtv: launcher symlink target missing from stage: $launcher -> $target"
      rm -f -- "$launcher"
      cp -a -- "$staged_source" "$launcher"
      chmod u+w -- "$launcher"
    else
      [[ -f "$launcher" ]] || continue
    fi
    if grep -q '^MYTHTV_CONFDIR_DEFAULT=' "$launcher"; then
      # shellcheck disable=SC2016 # $()/${...} must reach the file literally
      sed -i \
        -e 's|^MYTHTV_CONFDIR_DEFAULT=.*|MYTHTV_CONFDIR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../etc/mythtv"|' \
        -e 's|^MYTHTV_VAR_DEFAULT=.*|MYTHTV_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/mythtv"|' \
        "$launcher"
      found=1
    fi
  done
  if ((found == 0)); then
    die "relocate_mythtv: no mythtv launchers found in $bin_dir"
  fi
  # Reject escaping etc/var directory links before mkdir/chmod: `cp -a`
  # preserves them, and both commands follow symlinks (including a linked
  # leaf such as etc/mythtv, var/mythtv or var/log), creating or changing
  # directories outside the private stage.
  local rel dir_path dir_resolved
  for rel in etc etc/mythtv var var/mythtv var/log; do
    dir_path="$keg/$rel"
    if [[ -L "$dir_path" ]]; then
      dir_resolved="$(readlink -f -- "$dir_path" 2>/dev/null || true)"
      case "$dir_resolved" in
      "$keg" | "$keg"/*) ;;
      *) die "relocate_mythtv: directory symlink escapes staged package: $dir_path -> $(readlink -- "$dir_path")" ;;
      esac
    fi
  done
  mkdir -p "$keg/etc/mythtv" "$keg/var/mythtv" "$keg/var/log"
  chmod u+w -- "$keg/etc" "$keg/etc/mythtv" "$keg/var" "$keg/var/mythtv" "$keg/var/log" 2>/dev/null || true
  printf 'relocated: mythtv launchers (standalone conf/var defaults under %s)\n' "$keg"
}
relocate_mythtv

# WebODM standalone relocation. The Homebrew keg is the pinned WebODM
# source tree with prebuilt browser/plugin assets and a self-locating
# text launcher; no Python runtime or Node packages are baked in. Only
# four baked absolute paths need rewriting for a standalone host:
#   * WEBODM_PYTHON_DEFAULT: the keg's python@3.14 opt-bin path ->
#     "python3.14" from PATH (WEBODM_PYTHON still overrides it; the
#     host must provide CPython 3.14 because the first-run bootstrap
#     builds the venv and compiles rasterio/pyproj/gdal).
#   * WEBODM_NGINX_DEFAULT: the keg's nginx opt-bin path -> "nginx"
#     from PATH (WEBODM_NGINX still overrides it).
#   * WEBODM_PROJ_DATA_DEFAULT: the keg's brew proj data path -> "" so
#     the launcher falls back to /usr/share/proj (or PROJ_DATA/PROJ_LIB).
#   * WEBODM_VAR_DEFAULT: the keg var path -> <package>/var/
#     webopendronemap derived from the launcher's own real location
#     (WEBODM_VAR still overrides it).
# The launcher already derives libexec/webodm-src from readlink -f of
# its own path, so no libexec rewrite is needed. The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with openregex/rybbit/claper).
relocate_web_opendronemap() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/web-opendronemap"
  # Reject a symlinked bin/ before any early return (relocate_peergos
  # parity): staging would preserve an absolute link and sed through
  # the link could edit outside the private stage.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  [[ -f "$launcher" ]] || return 0
  local input_root
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    case "$resolved_libexec" in
    "$STAGE_DIR" | "$STAGE_DIR"/* | "$input_root" | "$input_root"/*) ;;
    *) die "symlink escapes staged package: $keg/libexec -> $(readlink -- "$keg/libexec")" ;;
    esac
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    case "$resolved_launcher" in
    "$STAGE_DIR" | "$STAGE_DIR"/* | "$input_root" | "$input_root"/*) ;;
    *) die "symlink escapes staged package: $launcher -> $(readlink -- "$launcher")" ;;
    esac
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^WEBODM_PYTHON_DEFAULT=.*|WEBODM_PYTHON_DEFAULT="python3.14"|' \
    -e 's|^WEBODM_NGINX_DEFAULT=.*|WEBODM_NGINX_DEFAULT="nginx"|' \
    -e 's|^WEBODM_PROJ_DATA_DEFAULT=.*|WEBODM_PROJ_DATA_DEFAULT=""|' \
    -e 's|^WEBODM_VAR_DEFAULT=.*|WEBODM_VAR_DEFAULT="${WEBODM_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/webopendronemap}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/nginx/proj/state paths)\n' "$launcher"
}
relocate_web_opendronemap

# M3U Editor standalone relocation. The Homebrew keg is a text-only Docker
# Compose wrapper (no ELF) with a self-locating launcher; its libexec/compose
# assets and share env sample derive from the launcher's real location and
# are already package-relative, so only the baked var default needs rewriting:
#   * M3U_EDITOR_VAR_DEFAULT: the keg var/m3u-editor path -> the package's
#     own var/m3u-editor derived from the launcher's real location
#     (M3U_EDITOR_VAR still overrides it). The extraction lives under any
#     prefix (Homebrew keg or root LXC /opt package) with no Homebrew prefix
#     reference left at runtime.
relocate_m3u_editor() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/m3u-editor"
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^M3U_EDITOR_VAR_DEFAULT=.*|M3U_EDITOR_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/m3u-editor"|' \
    "$launcher"
  printf 'relocated: %s (standalone state/var path)\n' "$launcher"
}
relocate_m3u_editor

# Plausible standalone relocation (mirrors claper): the Homebrew keg is
# an Elixir release (bundled ERTS) plus a self-locating text launcher
# carrying baked keg release-bin and var paths. Rewrite those two lines
# to package-relative locations derived from the launcher's own real path,
# and bundle the OpenSSL 4 closure (libcrypto.so.4/libssl.so.4) from the
# brewed openssl@4 dependency into lib/ because the ERTS crypto NIF links
# libcrypto.so.4 and most distributions ship only libcrypto.so.3. The
# builder inventories and $ORIGIN-rewrites every ELF incl. the bundled
# ERTS (bin/ -> $ORIGIN/../lib, erts-*/bin/ -> $ORIGIN, lib/*.so ->
# $ORIGIN), so the bundled OpenSSL libraries resolve from the package lib/.
relocate_plausible() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/plausible"
  # Reject a symlinked bin/ before any early return (relocate_claper
  # parity): cp -a staging preserves an absolute bin link verbatim, and
  # later steps would operate through the link instead of the staged copy.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing so only the staged tree is
  # touched (relocate_claper/openregex parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  else
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # Remember the baked keg var root before rewriting the assignments; it
  # yields the build prefix that holds the openssl@4 dependency keg.
  local baked_var
  baked_var="$(sed -n 's|^PLAUSIBLE_VAR_DEFAULT="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^PLAUSIBLE_RELEASE_BIN=.*|PLAUSIBLE_RELEASE_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/release/bin/plausible"|' \
    -e 's|^PLAUSIBLE_VAR_DEFAULT=.*|PLAUSIBLE_VAR_DEFAULT="${PLAUSIBLE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/plausible}"|' \
    "$launcher"
  printf 'relocated: %s (standalone release/state paths)\n' "$launcher"
  # Bundle the OpenSSL 4 closure the bundled ERTS crypto NIF links
  # (libcrypto.so.4, plus libssl.so.4 for completeness). Declared in
  # pkg/packages.json "libraries" so the manifest lists them.
  if [[ -n "$baked_var" ]]; then
    local brew_prefix dep_lib dep_src candidate
    brew_prefix="$(dirname -- "$(dirname -- "$baked_var")")"
    mkdir -p "$keg/lib"
    chmod u+w -- "$keg/lib" 2>/dev/null || true
    for dep_lib in libcrypto.so.4 libssl.so.4; do
      dep_src=""
      for candidate in \
        "$brew_prefix/opt/openssl@4/lib/$dep_lib" \
        "$(dirname -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$INPUT_DIR")")")")/opt/openssl@4/lib/$dep_lib" \
        "$(cd "$INPUT_DIR" 2>/dev/null && pwd -P)/opt/openssl@4/lib/$dep_lib"; do
        if [[ -f "$candidate" ]]; then
          dep_src="$candidate"
          break
        fi
      done
      if [[ -n "$dep_src" ]]; then
        if [[ -L "$keg/lib/$dep_lib" ]]; then
          rm -f -- "$keg/lib/$dep_lib"
        fi
        cp -L -- "$dep_src" "$keg/lib/$dep_lib"
        chmod u+w -- "$keg/lib/$dep_lib"
        printf 'bundled: %s -> %s/lib/%s\n' "$dep_src" "$keg" "$dep_lib"
      else
        die "relocate_plausible: bundled library source not found for $dep_lib (tried $brew_prefix/opt/openssl@4/lib/)"
      fi
    done
  fi
}
relocate_plausible

relocate_icecast() {
  # Generic-builder gate (PR #197 follow-up): the builder accepts any
  # --package name and relocate_icecast keys off libexec/icecast, so a
  # foreign package shipping a native libexec/icecast (e.g. a
  # hypothetical radio-tools bundle) would otherwise enter this path,
  # find no generated assignments, and abort on the library bundling
  # below. Icecast relocation applies to the icecast package only.
  [[ "$PACKAGE" == "icecast" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/icecast"
  [[ -e "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies so
  # only the staged tree is ever modified.
  #
  # Sample-first ordering (PR #197 follow-up): resolve the sample alias
  # chain before materializing either parent directory. If
  # share/icecast -> ../assets/config and its icecast.xml ->
  # ../icecast.xml, the sample's link text resolves against the chained
  # target dir (assets/config), not against share/ -- the dir loop below
  # must materialize share/icecast/... from the already-resolved target.
  # Kept as shell variables (not a helper): the stages must stay
  # function-local so other relocations cannot inherit stale paths.
  local resolved_sample_src=""
  if [[ -L "$keg/share/icecast/icecast.xml" || -L "$keg/share/icecast" ]]; then
    local sample_chain sample_link_text sample_dir
    sample_chain="$keg/share/icecast/icecast.xml"
    if [[ -L "$keg/share/icecast" ]]; then
      sample_link_text="$(readlink -- "$keg/share/icecast")"
      case "$sample_link_text" in
      /*) sample_dir="$sample_link_text" ;;
      *) sample_dir="$keg/share/$sample_link_text" ;;
      esac
      sample_chain="$sample_dir/icecast.xml"
    fi
    # Resolve each link relative to the directory containing it (a
    # chained target like ../assets/config + ../icecast.xml must be
    # interpreted against the chain, not against share/ -- resolving
    # both parents from share/ would select the wrong source). A
    # cycle (icecast.xml -> a.xml -> icecast.xml) never settles on a
    # real file; abort loudly instead of looping forever. realpath -m
    # canonicalises without touching the filesystem, so missing loop
    # members cannot escape the error branch below; -s (--no-symlinks)
    # keeps it from expanding the final link, because resolving a
    # symlink loop there fails with ELOOP before the seen-set check
    # below can report the explicit cyclic-sample error.
    local sample_seen=":"
    while [[ -L "$sample_chain" ]]; do
      case ":$sample_seen:" in
      *":$sample_chain:"*)
        echo "build-standalone: error: cyclic sample symlink chain at $sample_chain" >&2
        return 1
        ;;
      esac
      sample_seen="$sample_seen$sample_chain:"
      sample_link_text="$(readlink -- "$sample_chain")"
      case "$sample_link_text" in
      /*) sample_chain="$sample_link_text" ;;
      *) sample_chain="$(dirname -- "$sample_chain")/$sample_link_text" ;;
      esac
      if ! sample_chain="$(realpath -m -s -- "$sample_chain")"; then
        echo "build-standalone: error: cannot resolve sample symlink path at $sample_chain" >&2
        return 1
      fi
    done
    resolved_sample_src="$sample_chain"
  fi
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    # `cp -a` preserves the source's read-only modes (0555 keg dirs,
    # 0444 files); the launcher edit below would then fail, so make
    # the staged copies owner-writable here -- the caller's source
    # tree is untouched. -P keeps chmod on the staged tree: the copy
    # may contain nested symlinks and chmod dereferences them.
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  else
    # Real (non-symlink) libexec can itself be mode-0555: `sed -i`
    # creates its replacement inside this directory, so make the
    # write target owner-writable after the containment of the
    # resolved copy (the stage is already a private temp dir).
    chmod u+w -- "$keg/libexec" 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  else
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # Same discipline for every other destination written below: a
  # symlinked share/var/lib parent (or an existing lib/<soname> link)
  # must be materialized as a real entry inside the staged tree
  # before any write, so no relocation write can follow a link out
  # of the package (the relativize_links containment check runs
  # after the writes and cannot prevent them).
  local icecast_dir
  for icecast_dir in share share/icecast var lib; do
    if [[ -L "$keg/$icecast_dir" ]]; then
      local resolved_dir
      resolved_dir="$(readlink -f -- "$keg/$icecast_dir")"
      rm -f -- "$keg/$icecast_dir"
      mkdir -p "$keg/$icecast_dir"
      if [[ -d "$resolved_dir" ]]; then
        cp -a "$resolved_dir"/. "$keg/$icecast_dir"/
        # See above: staged copies inherit the source's read-only
        # modes; restore owner-writability so later relocation writes
        # (sample edits, state-dir creation, lib bundling) succeed.
        # -P keeps the mode change on staged entries only: chmod
        # dereferences nested symlinks, which would otherwise touch
        # targets outside the stage before containment rejects them.
        find -P "$keg/$icecast_dir" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
      fi
    else
      # A real directory can be mode-0555 too (keg dirs install
      # 0555): later writes under it (sample sed, state-dir mkdir,
      # lib bundling) need owner-writability on the staged copy.
      # `cp -a` preserved the input mode; the caller's tree is
      # untouched.
      if [[ -d "$keg/$icecast_dir" ]]; then
        chmod u+w -- "$keg/$icecast_dir" 2>/dev/null || true
      fi
    fi
  done
  # When the sample was an alias chain (resolved above before either
  # parent moved), install the resolved source: the in-place lookup
  # below would otherwise read share/icecast.xml -- the wrong file
  # when share/icecast itself was a link into another tree.
  if [[ -n "$resolved_sample_src" ]]; then
    rm -f -- "$keg/share/icecast/icecast.xml"
    mkdir -p "$keg/share/icecast"
    cp -a -- "$resolved_sample_src" "$keg/share/icecast/icecast.xml"
    chmod u+w -- "$keg/share/icecast/icecast.xml"
  elif [[ -L "$keg/share/icecast/icecast.xml" ]]; then
    local resolved_sample
    resolved_sample="$(readlink -f -- "$keg/share/icecast/icecast.xml")"
    rm -f -- "$keg/share/icecast/icecast.xml"
    mkdir -p "$keg/share/icecast"
    cp -a -- "$resolved_sample" "$keg/share/icecast/icecast.xml"
    chmod u+w -- "$keg/share/icecast/icecast.xml"
  elif [[ -f "$keg/share/icecast/icecast.xml" ]]; then
    # Real sample file, possibly mode-0444: the relocation sed below
    # rewrites it in place.
    chmod u+w -- "$keg/share/icecast/icecast.xml" 2>/dev/null || true
  else
    # No sample in the tree: keep the staged sample dir writable for
    # the state-dir layout without failing a foreign package.
    if [[ -d "$keg/share/icecast" ]]; then
      chmod u+w -- "$keg/share/icecast" 2>/dev/null || true
    fi
  fi
  # Remember the baked keg paths before rewriting the assignments:
  # the packaged sample embeds the same roots (pkgshare and var), and
  # deriving them from the launcher keeps relocation correct for kegs
  # built under any HOMEBREW_PREFIX (the staged tree itself is only a
  # copy of the keg -- its own path is the builder's temp dir, never
  # the path baked into the sample).
  local baked_sample baked_var baked_share baked_var_root baked_logdir baked_config
  baked_sample="$(sed -n 's|^ICECAST_SAMPLE="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  baked_var="$(sed -n 's|^ICECAST_VAR_DEFAULT="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  baked_share="$(dirname -- "$baked_sample")"
  # The launcher's ICECAST_VAR_DEFAULT is <prefix>/var/icecast; the
  # sample's <logdir> hangs off <prefix>/var and its share paths off
  # <prefix>/opt/<pkg>/share/icecast (pkgshare) -- bind each pattern
  # to its own baked root (test kegs use /opt/brew/...).
  baked_var_root="$(dirname -- "$baked_var")"
  baked_logdir="${baked_var_root}/log/icecast"
  baked_config="${baked_var}/icecast.xml"
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^ICECAST_REAL_BIN=.*|ICECAST_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/icecast.real"|' \
    -e 's|^ICECAST_SAMPLE=.*|ICECAST_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/icecast/icecast.xml"|' \
    -e 's|^ICECAST_VAR_DEFAULT=.*|ICECAST_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/icecast"|' \
    "$launcher"
  printf 'relocated: %s (standalone bin/sample/var paths)\n' "$launcher"
  # The packaged sample carries the keg var/share roots in its comment
  # and <paths> block. Rewrite them to the package-relative layout so
  # a standalone first run seeds <package>/var/icecast/icecast.xml
  # logging to <package>/var/log/icecast with the packaged web/admin
  # trees.
  local sample="$keg/share/icecast/icecast.xml"
  if [[ -f "$sample" && -n "$baked_share" && -n "$baked_var_root" ]]; then
    local esc_share esc_logdir esc_config
    esc_share="$(printf '%s' "$baked_share" | sed 's/[&|\\]/\\&/g')"
    esc_logdir="$(printf '%s' "$baked_logdir" | sed 's/[&|\\]/\\&/g')"
    esc_config="$(printf '%s' "$baked_config" | sed 's/[&|\\]/\\&/g')"
    # Replacements are a __ICECAST_PKG_ROOT__ token, never the
    # absolute $keg staging path (a builder temp dir deleted after
    # packing) and never relative paths (the server resolves config
    # paths against its working directory, not the config location).
    # The launcher substitutes its own derived package root at seed
    # time, so the seeded config carries this host's real paths.
    sed -i \
      -e "s|$esc_share|__ICECAST_PKG_ROOT__/share/icecast|g" \
      -e "s|$esc_logdir|__ICECAST_PKG_ROOT__/var/log/icecast|g" \
      -e "s|$esc_config|__ICECAST_PKG_ROOT__/var/icecast/icecast.xml|g" \
      "$sample"
    printf 'relocated: %s (standalone sample paths)\n' "$sample"
  fi
  # No post_install runs on a standalone host, so stage the two
  # directories the keg's post_install_steps would create: the
  # editable-config home the launcher seeds into, and the server
  # <logdir> (missing logdir is fatal at startup). The staged var
  # tree may itself be read-only (0555 keg dirs preserved by cp -a)
  # while a symlinked var was materialized above, so make the
  # created dirs owner-writable for the archive.
  mkdir -p "$keg/var/icecast" "$keg/var/log/icecast"
  chmod u+w -- "$keg/var" "$keg/var/icecast" "$keg/var/log" "$keg/var/log/icecast" 2>/dev/null || true
  printf 'relocated: %s (standalone var/icecast + var/log/icecast)\n' "$keg/var"
  # Bundle the libraries the standalone host cannot be assumed to
  # provide (libigloo, libtheora, and the openssl@4 closure
  # libssl.so.4 + libcrypto.so.4: the host ships OpenSSL 3 sonames,
  # and the validator resolves DT_NEEDED only from the package
  # $ORIGIN RUNPATH or host loader dirs, so both must ship).
  # They are copied from the dep kegs the binary was linked against
  # (the brew prefix that built this keg, derived from the baked
  # var root's prefix) into lib/, which the deep-ELF RPATH rewrite
  # below reaches as $ORIGIN/../lib. librhash rides along because
  # libigloo itself needs it and no system librhash exists either,
  # and libspeex + libcrypt ride along because the GitHub ubuntu-24.04
  # runner image's loader path provides no libspeex.so.1 and the
  # libcrypt.so.2 stub resolves out of the package. icecast 2.5.0
  # links libspeex only via configure's optional-speex probe (speex +
  # libxcrypt stay declared build/link deps in the formula); the
  # bundled copies are the same dep-keg sonames the bottle linked.
  # Declared in pkg/packages.json (libraries) so the manifest lists
  # them; every other DT_NEEDED resolves from the host loader path.
  if [[ -n "$baked_var_root" ]]; then
    local brew_prefix dep_lib dep_name dep_src candidate
    brew_prefix="$(dirname -- "$baked_var_root")"
    mkdir -p "$keg/lib"
    # lib/ itself may be a staged mode-0555 dir (keg dirs install
    # read-only, preserved by cp -a); the soname copies below write
    # into it, so it must be owner-writable on the staged copy.
    chmod u+w -- "$keg/lib" 2>/dev/null || true
    for dep_lib in libigloo.so.0 librhash.so.1 libtheora.so.1 libspeex.so.1 libcrypt.so.2 libssl.so.4 libcrypto.so.4; do
      case "$dep_lib" in
      libigloo.so.0) dep_name="libigloo" ;;
      librhash.so.1) dep_name="rhash" ;;
      libtheora.so.1) dep_name="theora" ;;
      libspeex.so.1) dep_name="speex" ;;
      libcrypt.so.2) dep_name="libxcrypt" ;;
      libssl.so.4 | libcrypto.so.4) dep_name="openssl@4" ;;
      *)
        echo "build-standalone: error: unsupported bundled icecast library $dep_lib" >&2
        return 1
        ;;
      esac
      # Candidates, in order: the opt keg under the baked build
      # prefix; <prefix>/opt relative to a Cellar-shaped input dir
      # (<prefix>/Cellar/icecast/<ver> -- three dirname levels up:
      # <ver>, <pkg>, Cellar); and a prefix-root-shaped input dir
      # (test fixtures stage a fake prefix root).
      dep_src=""
      for candidate in \
        "$brew_prefix/opt/$dep_name/lib/$dep_lib" \
        "$(dirname -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$INPUT_DIR")")")")/opt/$dep_name/lib/$dep_lib" \
        "$(cd "$INPUT_DIR" 2>/dev/null && pwd -P)/opt/$dep_name/lib/$dep_lib"; do
        if [[ -f "$candidate" ]]; then
          dep_src="$candidate"
          break
        fi
      done
      if [[ -n "$dep_src" ]]; then
        # Materialize an existing lib/<soname> symlink first (a link
        # to outside the package would be written through by cp -L),
        # then cp -L: opt/lib/<soname> is a symlink into the dep keg;
        # dereference so lib/<soname> is the real shared object (a
        # copied symlink would dangle outside the package).
        if [[ -L "$keg/lib/$dep_lib" ]]; then
          rm -f -- "$keg/lib/$dep_lib"
        fi
        cp -L -- "$dep_src" "$keg/lib/$dep_lib"
        chmod u+w -- "$keg/lib/$dep_lib"
        printf 'bundled: %s -> %s/lib/%s\n' "$dep_src" "$keg" "$dep_lib"
      else
        die "relocate_icecast: bundled library source not found for $dep_lib (tried $brew_prefix/opt/$dep_name/lib/)"
      fi
    done
  fi
}
relocate_icecast

# Dasharr standalone relocation. The keg carries the Rust backend
# (libexec/dasharr-backend), the built frontend under libexec/frontend,
# and a self-locating launcher supervising backend+nginx; only two
# baked absolute paths need rewriting for a standalone host:
#   * DASHARR_NGINX: the keg's nginx opt-bin path -> "nginx" from PATH
#     (the host must provide nginx for the frontend server).
#   * DASHARR_VAR_DEFAULT: the keg var path -> <package>/var/dasharr
#     derived from the launcher's own real location (DASHARR_VAR still
#     overrides it, like OPENREGEX_VAR).
# The launcher already derives libexec from readlink -f of its own path,
# so no libexec rewrite is needed; the builder inventories and
# $ORIGIN-rewrites the backend ELF, whose libssl.so.3/libcrypto.so.3 the
# host resolves via the system loader path (system OpenSSL 3). The
# rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/openregex).
relocate_dasharr() {
  local keg="$STAGE_DIR"
  local source_root
  source_root="$(cd "$INPUT_DIR" && pwd -P)"
  local launcher="$keg/libexec/dasharr"
  # A dangling launcher link must die, not silently skip (the -f test
  # below follows links, so check -L first).
  if [[ -L "$launcher" && ! -e "$launcher" ]]; then
    die "dangling symlink: $launcher -> $(readlink -- "$launcher")"
  fi
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (the relativize_links containment check below runs
  # too late, after the edit). Replace staged links with real copies —
  # but only when the target stays inside the staged package or the
  # source prefix it was copied from; anything else (or a dangling
  # link) dies here instead of silently importing external files into
  # the package, which the later check could no longer reject.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec" 2>/dev/null || true)"
    [[ -n "$resolved_libexec" && -e "$resolved_libexec" ]] ||
      die "dangling symlink: $keg/libexec -> $(readlink -- "$keg/libexec")"
    case "$resolved_libexec" in
    "$keg" | "$keg"/* | "$source_root" | "$source_root"/*) ;;
    *) die "symlink escapes staged package: $keg/libexec -> $(readlink -- "$keg/libexec")" ;;
    esac
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher" 2>/dev/null || true)"
    [[ -n "$resolved_launcher" && -e "$resolved_launcher" ]] ||
      die "dangling symlink: $launcher -> $(readlink -- "$launcher")"
    case "$resolved_launcher" in
    "$keg" | "$keg"/* | "$source_root" | "$source_root"/*) ;;
    *) die "symlink escapes staged package: $launcher -> $(readlink -- "$launcher")" ;;
    esac
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^DASHARR_NGINX=.*|DASHARR_NGINX="nginx"|' \
    -e 's|^DASHARR_VAR_DEFAULT=.*|DASHARR_VAR_DEFAULT="${DASHARR_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/dasharr}"|' \
    "$launcher"
  printf 'relocated: %s (standalone nginx/state paths)\n' "$launcher"
}
relocate_dasharr
# Bookshelf standalone relocation. The Homebrew keg is the self-contained
# .NET 6 publish under libexec/bin plus a text launcher libexec/bookshelf
# (symlinked as bin/bookshelf); the launcher bakes the brew sqlite/ICU
# library directories, the publish tree path and the var default. Rewrite
# it to derive the keg root from its own resolved path and use
# package-relative libexec/bin + <package>/var/bookshelf, dropping the
# Homebrew library directories so the host resolves libsqlite3.so.0 and
# ICU via its system loader path. Normalize symlinked libexec/launcher
# parents first (openregex/gamevault/claper parity) so only the staged
# copy is edited, reject a symlinked bin/, and create the package var
# directory (no post_install runs on a standalone host). The builder
# inventories and $ORIGIN-rewrites every ELF under libexec/bin (incl.
# Readarr.Update); the rewrites run whenever the launcher exists, for
# kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9).
relocate_bookshelf() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/bookshelf"
  # Reject symlinked bin/ before any early return (peergos/claper parity):
  # `cp -a` staging preserves an absolute bin link verbatim, and the
  # alias replacement below follows the staged bin parent, so it would
  # replace the caller's original command through the link.
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  [[ -f "$launcher" || -L "$launcher" ]] || return 0
  if { [[ -e "$keg/var" || -L "$keg/var" ]] && [[ ! -d "$keg/var" ]]; } || [[ -L "$keg/var" ]]; then
    die "unsafe var/ path in staged package: $keg/var"
  fi
  # Reject a symlinked (or non-directory) var/bookshelf before mkdir/chmod:
  # mkdir -p accepts an existing symlink and chmod follows it, so a link
  # to an external directory would be chmodded 0700 even though the later
  # containment check rejects the package and never restores its mode.
  if [[ -L "$keg/var/bookshelf" ]] ||
    { [[ -e "$keg/var/bookshelf" ]] && [[ ! -d "$keg/var/bookshelf" ]]; }; then
    die "unsafe var/bookshelf path in staged package: $keg/var/bookshelf"
  fi
  # Cache the resolved launcher (and any bin/ alias targeting it) before
  # materializing a symlinked libexec so relative links keep their
  # original meaning (mermaid-live-editor/claper parity).
  local launcher_source input_root launcher_rel=""
  launcher_source="$(readlink -f -- "$launcher")"
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  case "$launcher_source" in
  "$STAGE_DIR"/*) launcher_rel="${launcher_source#"$STAGE_DIR"/}" ;;
  "$input_root"/*) launcher_rel="${launcher_source#"$input_root"/}" ;;
  esac
  local -a command_aliases=()
  local cmd cmd_source cmd_rel
  if [[ -d "$keg/bin" ]]; then
    for cmd in "$keg"/bin/*; do
      [[ -L "$cmd" ]] || continue
      cmd_source="$(readlink -f -- "$cmd" 2>/dev/null || true)"
      [[ -n "$cmd_source" ]] || continue
      cmd_rel=""
      case "$cmd_source" in
      "$STAGE_DIR"/*) cmd_rel="${cmd_source#"$STAGE_DIR"/}" ;;
      "$input_root"/*) cmd_rel="${cmd_source#"$input_root"/}" ;;
      esac
      if [[ "$cmd_source" == "$launcher_source" ]] || { [[ -n "$launcher_rel" && "$cmd_rel" == "$launcher_rel" ]]; }; then
        command_aliases+=("$cmd")
      fi
    done
  fi
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    # `cp -a` preserves the source's read-only modes (0555 keg dirs,
    # 0444 files) after the stage-wide writable pass has already run;
    # `sed -i` below needs a writable libexec directory, and the later
    # ELF RPATH rewrites need writable files. -P keeps chmod on the
    # staged copy (chmod dereferences nested symlinks).
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    rm -f -- "$launcher"
    cp -a -- "$launcher_source" "$launcher"
  fi
  if ((${#command_aliases[@]} > 0)); then
    local alias
    for alias in "${command_aliases[@]}"; do
      rm -f -- "$alias"
      ln -s -- "$launcher" "$alias"
    done
  fi
  chmod u+w -- "$launcher" 2>/dev/null || true
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^export LD_LIBRARY_PATH=.*|export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"|' \
    -e 's|^cd -- .*|BOOKSHELF_KEG_ROOT="$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")"; cd -- "$BOOKSHELF_KEG_ROOT/libexec/bin"|' \
    -e 's|^BOOKSHELF_DATA_DIR=.*|BOOKSHELF_DATA_DIR="${BOOKSHELF_DATA_DIR:-$BOOKSHELF_KEG_ROOT/var/bookshelf}"|' \
    -e 's|^exec .*|exec "$BOOKSHELF_KEG_ROOT/libexec/bin/Readarr" -nobrowser -data="${BOOKSHELF_DATA_DIR:-$BOOKSHELF_KEG_ROOT/var/bookshelf}" "$@"|' \
    "$launcher"
  mkdir -p "$keg/var/bookshelf"
  chmod 700 "$keg/var/bookshelf" 2>/dev/null || true
  printf 'relocated: %s (standalone libexec/state paths)\n' "$launcher"
  printf 'relocated: %s (standalone var/bookshelf)\n' "$keg/var/bookshelf"
}
relocate_bookshelf

# Relativize symlinks in the staged package (Thread 8, S8707). Homebrew
# kegs link commands with absolute targets (bin/<cmd> -> <keg>/libexec/<cmd>)
# which the validator's data filter rightly rejects. Rewrite every absolute
# link whose target lives inside the staged package — or inside the source
# prefix it was copied from — to a package-relative link, and die on
# dangling links or links escaping the package.

# LinuxGSM standalone relocation. The Homebrew keg is a text-only tree:
# the pinned upstream scripts/config/serverlist under libexec/linuxgsm-src
# plus libexec/linuxgsm-version and the self-locating libexec/linuxgsm
# wrapper (bin/linuxgsm symlink). linuxgsm-version embeds absolute source
# and var paths that do not exist on a standalone host, so rewrite them
# like kyojin/whishper:
#   * LINUXGSM_PACKAGE_ROOT is derived from linuxgsm-version's own
#     location; LINUXGSM_SOURCE_DIR points at <package>/libexec/linuxgsm-src
#     and LINUXGSM_VAR_ROOT defaults to <package>/var/linuxgsm (LINUXGSM_VAR
#     still overrides it via the ${LINUXGSM_VAR:-...} expansion).
#   * The wrapper derives its version-file path from readlink -f of its
#     own BASH_SOURCE, so no wrapper rewrite is needed and no Homebrew
#     prefix path ships in the package. There is no ELF to rewrite.
# The rewrite runs whenever the version file exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper). The
# package is gated to linuxgsm so a foreign --package name cannot enter.
relocate_linuxgsm() {
  [[ "$PACKAGE" == "linuxgsm" ]] || return 0
  local keg="$STAGE_DIR"
  local version_file="$keg/libexec/linuxgsm-version"
  [[ -f "$version_file" ]] || return 0
  # Reject a symlinked libexec/ before editing: `cp -a` staging preserves
  # an absolute libexec link verbatim, and `sed -i` through it would edit
  # the caller's original version file outside the stage (the
  # relativize_links containment check below runs too late, after the
  # edit). Ordinary kegs install a real libexec/ directory.
  if [[ -L "$keg/libexec" ]]; then
    die "symlinked libexec directory in staged package: $keg/libexec"
  fi
  # shellcheck disable=SC2016 # $(...) must reach the file literally
  sed -i \
    -e '1i LINUXGSM_PACKAGE_ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"' \
    -e 's|^LINUXGSM_SOURCE_DIR=.*|LINUXGSM_SOURCE_DIR="$LINUXGSM_PACKAGE_ROOT/libexec/linuxgsm-src"|' \
    -e 's|^LINUXGSM_VAR_ROOT=.*|LINUXGSM_VAR_ROOT="${LINUXGSM_VAR:-$LINUXGSM_PACKAGE_ROOT/var/linuxgsm}"|' \
    "$version_file"
  printf 'relocated: %s (standalone source/state paths)\n' "$version_file"
}
relocate_linuxgsm

# Distributed Llama standalone relocation. The Homebrew keg ships two
# native ELF binaries (bin/dllama, bin/dllama-api) plus the self-locating
# text launcher bin/distributed-llama; the launcher already resolves the
# binary directory from its own real path, so only its baked default var
# root needs rewriting:
#   * DLLAMA_VAR_DEFAULT: the keg var path -> <package>/var/distributed-llama
#     derived from the launcher's own real location (DLLAMA_VAR still
#     overrides it).
# The builder inventories and $ORIGIN-rewrites every ELF; the shared
# pkgshare env sample carries no absolute paths and needs no rewrite.
relocate_distributed_llama() {
  local keg="$STAGE_DIR"
  local launcher="$keg/bin/distributed-llama"
  if [[ -L "$keg/bin" ]]; then
    die "symlinked bin/ directory in staged package: $keg/bin"
  fi
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^DLLAMA_VAR_DEFAULT=.*|DLLAMA_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/distributed-llama"|' \
    "$launcher"
  printf 'relocated: %s (standalone var default)\n' "$launcher"
}
relocate_distributed_llama

# AdsB Feeder Image standalone relocation. The Homebrew keg is the
# upstream opt/adsb app tree under libexec/adsb-root (Flask setup UI,
# orchestration scripts, compose templates, pinned wheels under
# libexec/site-packages) plus a self-locating text launcher. Two baked
# absolute paths need rewriting for a standalone host:
#   * ADSB_FEEDER_IMAGE_PYTHON: the keg's python@3.12 opt-bin path ->
#     "python3.12" from PATH (the standalone host must provide CPython
#     3.12, matching the cp312 wheel closure; the PVE installer
#     provisions it via setup_uv and symlinks python3.12).
#   * ADSB_FEEDER_IMAGE_VAR_DEFAULT: the keg var path -> <package>/var/
#     adsb-feeder-image derived from the launcher's own real location
#     (ADSB_FEEDER_IMAGE_VAR still overrides it). The ProxmoxVE LXC
#     installer pins ADSB_FEEDER_IMAGE_BASE=/opt/adsb because upstream
#     scripts hardcode that path.
# The launcher already derives libexec/app-root/site-packages/share from
# its own real path, so no libexec rewrite is needed; the builder
# inventories and $ORIGIN-rewrites every ELF (the pinned wheel extension
# modules under site-packages). The rewrite runs whenever the launcher
# exists, for kegs built under any HOMEBREW_PREFIX.
relocate_adsb_feeder_image() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/adsb-feeder-image"
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^ADSB_FEEDER_IMAGE_PYTHON=.*|ADSB_FEEDER_IMAGE_PYTHON="python3.12"|' \
    -e 's|^ADSB_FEEDER_IMAGE_VAR_DEFAULT=.*|ADSB_FEEDER_IMAGE_VAR_DEFAULT="${ADSB_FEEDER_IMAGE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/adsb-feeder-image}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_adsb_feeder_image

# Owntone standalone relocation: the keg is a shell launcher
# (libexec/owntone -> bin/owntone) around the real ELF
# (libexec/owntone.real), plus the pristine config sample
# (share/owntone/owntone.conf), web UI tree (share/owntone/htdocs) and
# sqlite extension (lib/owntone/owntone-sqlext.so). Rewrite the
# launcher's baked keg assignments to package-relative paths derived
# from the launcher's own real path, rewrite the sample's baked var
# paths to __OWNTONE_VAR_TOKEN__ (the launcher substitutes OWNTONE_VAR
# or the package-relative var root when seeding), and stage the
# writable var/owntone/{music,cache} directories that the keg
# post_install would otherwise create. No shared libraries are bundled
# here: the host loader path must provide the DT_NEEDED closure (see
# pkg/packages.json and the build-shape LD_LIBRARY_PATH export used only
# for validation).
relocate_owntone() {
  [[ "$PACKAGE" == "owntone" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/owntone"
  [[ -e "$launcher" ]] || return 0
  # Materialize a symlinked libexec/ or launcher before editing so only
  # the staged tree is ever modified (icecast/peergos precedent).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  else
    chmod u+w -- "$keg/libexec" 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  else
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # Remember the baked var root before rewriting the assignment: the
  # packaged sample embeds the same root, and deriving it from the
  # launcher keeps relocation correct for kegs built under any prefix
  # (test fixtures stage a fake prefix root).
  local baked_var
  baked_var="$(sed -n 's|^OWNTONE_VAR_DEFAULT="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^OWNTONE_REAL_BIN=.*|OWNTONE_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/owntone.real"|' \
    -e 's|^OWNTONE_SAMPLE=.*|OWNTONE_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/owntone/owntone.conf"|' \
    -e 's|^OWNTONE_PKG_SHARE=.*|OWNTONE_PKG_SHARE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/owntone"|' \
    -e 's|^OWNTONE_VAR_DEFAULT=.*|OWNTONE_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/owntone"|' \
    -e 's|^OWNTONE_SQLITE_EXT=.*|OWNTONE_SQLITE_EXT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/owntone/owntone-sqlext.so"|' \
    "$launcher"
  printf 'relocated: %s (standalone bin/sample/var/lib paths)\n' "$launcher"
  local sample="$keg/share/owntone/owntone.conf"
  if [[ -L "$sample" ]]; then
    local resolved_sample
    resolved_sample="$(readlink -f -- "$sample")"
    rm -f -- "$sample"
    cp -a -- "$resolved_sample" "$sample"
  fi
  if [[ -f "$sample" && -n "$baked_var" ]]; then
    chmod u+w -- "$sample" 2>/dev/null || true
    local esc_var
    esc_var="$(printf '%s' "$baked_var" | sed 's/[&|\\]/\\&/g')"
    # The token is resolved by the launcher at seed time (OWNTONE_VAR or
    # the package-relative default), never baked as the builder temp path.
    sed -i -e "s|$esc_var|__OWNTONE_VAR_TOKEN__|g" "$sample"
    printf 'relocated: %s (standalone sample paths)\n' "$sample"
  fi
  mkdir -p "$keg/var/owntone/music" "$keg/var/owntone/cache"
  chmod u+w -- "$keg/var" "$keg/var/owntone" "$keg/var/owntone/music" "$keg/var/owntone/cache" 2>/dev/null || true
  printf 'relocated: %s (standalone var/owntone)\n' "$keg/var"
}
relocate_owntone

# tldraw standalone relocation. The Homebrew keg is the built Vite client
# (libexec/app/dist), the bundled Fastify server (libexec/app/server.mjs)
# plus pruned production node_modules (pure JS, no ELF), and a
# self-locating text launcher. Only two baked absolute paths need
# rewriting for a standalone host:
#   * TLDRAW_NODE: the keg's node@24 opt-bin path -> "node" from PATH
#     (the host must provide Node 24; rooms use the built-in node:sqlite,
#     so there is no native-addon ABI pin beyond that).
#   * TLDRAW_VAR_DEFAULT: the keg var path -> <package>/var/tldraw
#     derived from the launcher's own real location (TLDRAW_VAR,
#     TLDRAW_ROOMS_DIR and TLDRAW_ASSETS_DIR still override it, like
#     BLUESKY_PDS_VAR).
# The launcher already derives libexec/app from readlink -f of its own
# path, so no libexec rewrite is needed. The rewrite runs whenever the
# launcher exists, for kegs built under any HOMEBREW_PREFIX
# (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).
relocate_tldraw() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/tldraw"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute `libexec` (or launcher) symlink verbatim, and `sed -i`
  # through it would rewrite the caller's original launcher instead of
  # the staged copy (openregex/gamevault parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
    chmod u+w -- "$keg/libexec" "$keg/libexec/tldraw" 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*TLDRAW_NODE=.*|TLDRAW_NODE="node"|' \
    -e 's|^[[:space:]]*TLDRAW_VAR_DEFAULT=.*|TLDRAW_VAR_DEFAULT="${TLDRAW_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/tldraw}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/state paths)\n' "$launcher"
}
relocate_tldraw

# Pipped standalone relocation. The Homebrew keg is the Java backend
# jar, the built Vue frontend, the Rust piped-proxy ELF, the Bun
# bg-helper bundle (+ node_modules) and a self-locating text launcher
# supervising all four behind a rendered nginx router. Five baked
# absolute paths need rewriting for a standalone host:
#   * PIPPED_JAVA / PIPPED_BUN / PIPPED_NGINX: the keg opt-bin paths
#     -> the tool names on PATH (the host must provide OpenJDK 21+,
#     Bun and nginx; no Homebrew prefix).
#   * PIPPED_VAR_DEFAULT: the keg var path ->
#     <package>/var/pipped derived from the launcher's own real
#     location (PIPPED_VAR still overrides it, like BLUESKY_PDS_VAR).
#   * PIPPED_CONFIG_DEFAULT: the keg etc path ->
#     <package>/var/pipped/config.properties derived the same way
#     (PIPPED_CONFIG still overrides it); standalone users copy
#     share/pipped/config.properties there and edit it, since no
#     post_install seeds an etc tree.
# The launcher already derives libexec from readlink -f of its own
# path, so no libexec rewrite is needed; the piped-proxy ELF is
# handled by the generic deep $ORIGIN rpath pass. The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/bluesky-pds).
relocate_pipped() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/pipped"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^[[:space:]]*PIPPED_JAVA=.*|PIPPED_JAVA="java"|' \
    -e 's|^[[:space:]]*PIPPED_BUN=.*|PIPPED_BUN="bun"|' \
    -e 's|^[[:space:]]*PIPPED_NGINX=.*|PIPPED_NGINX="nginx"|' \
    -e 's|^[[:space:]]*PIPPED_VAR_DEFAULT=.*|PIPPED_VAR_DEFAULT="${PIPPED_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/pipped}"|' \
    -e 's|^[[:space:]]*PIPPED_CONFIG_DEFAULT=.*|PIPPED_CONFIG_DEFAULT="${PIPPED_CONFIG:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/pipped/config.properties}"|' \
    "$launcher"
  printf 'relocated: %s (standalone java/bun/nginx/state paths)\n' "$launcher"
}
relocate_pipped

# Brave Sync Server standalone relocation. The Homebrew keg is the static
# Go binary (libexec/brave-sync-server.real, CGO_ENABLED=0) plus a
# self-locating text launcher and a password-free env sample. The launcher
# already derives the package root, libexec/ and share/ from its own real
# path, so only the baked var default carries a Homebrew prefix:
#   * BRAVE_SYNC_SERVER_VAR_DEFAULT: <prefix>/var/brave-sync-server ->
#     <package>/var/brave-sync-server derived from $APP_ROOT (the launcher
#     expands the replacement at runtime); BRAVE_SYNC_SERVER_VAR still
#     overrides it.
# The staged var/brave-sync-server directory is created (and made
# owner-writable) because no post_install runs on a standalone host. The
# rewrite runs whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with the other packages).
relocate_brave_sync_server() {
  local keg="$STAGE_DIR"
  [[ "$PACKAGE" == "brave-sync-server" ]] || return 0
  local launcher="$keg/libexec/brave-sync-server"
  [[ -f "$launcher" ]] || return 0
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $APP_ROOT must reach the file literally
  sed -i \
    -e 's|^BRAVE_SYNC_SERVER_VAR_DEFAULT=.*|BRAVE_SYNC_SERVER_VAR_DEFAULT="$APP_ROOT/var/brave-sync-server"|' \
    "$launcher"
  mkdir -p "$keg/var/brave-sync-server"
  chmod u+w -- "$keg/var" "$keg/var/brave-sync-server" 2>/dev/null || true
  printf 'relocated: %s (standalone var path)\n' "$launcher"
}
relocate_brave_sync_server

# farmOS standalone relocation. The Homebrew keg is the prebuilt upstream
# Drupal codebase (libexec/farmos-app) plus a self-locating text launcher
# (libexec/farmos); no ELF is bundled (script-only). Only the launcher's
# baked tool paths and state default carry the Homebrew prefix:
#   * FARMOS_PHP / FARMOS_PHP_FPM / FARMOS_NGINX -> php / php-fpm / nginx
#     from PATH (the standalone host must provide them; the launcher
#     already derives libexec/farmos-app from its own real path).
#   * FARMOS_VAR_DEFAULT -> <package>/var/farmos derived from the
#     launcher's own real location (FARMOS_VAR still overrides it at
#     runtime, including through FARMOS_ENV_FILE).
# The rewrite runs whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper/claper),
# so no Homebrew prefix reference ships in the standalone tarball.
relocate_farmos() {
  [[ "$PACKAGE" == "farmos" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/farmos"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before sed -i so only the staged copy is
  # ever modified (openregex/gamevault/claper parity).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^FARMOS_PHP=.*|FARMOS_PHP="php"|' \
    -e 's|^FARMOS_PHP_FPM=.*|FARMOS_PHP_FPM="php-fpm"|' \
    -e 's|^FARMOS_NGINX=.*|FARMOS_NGINX="nginx"|' \
    -e 's|^FARMOS_VAR_DEFAULT=.*|FARMOS_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/farmos"|' \
    "$launcher"
  printf 'relocated: %s (standalone php/php-fpm/nginx/state paths)\n' "$launcher"
}
relocate_farmos

# Gerbera standalone relocation. The Homebrew keg is a cmake-built C++
# server moved to libexec/gerbera.real with a self-locating shell launcher
# at libexec/gerbera (bin/gerbera symlink), plus share/gerbera (web, js,
# sqlite3.sql and the pristine config.xml sample) and var/gerbera. The
# launcher bakes the keg's libexec/opt_pkgshare/var paths; the sample bakes
# the opt_pkgshare and var roots. Rewrite:
#   * GERBERA_REAL_BIN/GERBERA_SAMPLE/GERBERA_VAR_DEFAULT become
#     package-relative paths derived from the launcher's own real path.
#   * The sample's baked opt share root becomes __GERBERA_PKG_ROOT__/share/gerbera
#     and its baked var root becomes __GERBERA_VAR_DIR__; the launcher
#     substitutes both tokens at seed time on the consuming host (keg
#     samples have no tokens, so keg seeding is a no-op).
#   * var/gerbera (seed target/data dir) ships pre-created because no
#     post_install runs on a standalone host.
#   * The Homebrew-linked shared-library closure is copied from the dep
#     kegs into lib/ (the deep RPATH rewrite below points bin/ and
#     libexec/ ELFs at $ORIGIN/../lib and lib/* at $ORIGIN). Bundled:
#     libupnp + libixml, spdlog, fmt, jsoncpp, pugixml, duktape, taglib,
#     libmagic, libexif, libebml, libmatroska and ICU 79 (i18n/io/uc/data).
#     libcurl.so.4, libsqlite3.so.0, libuuid.so.1, zlib, glibc and
#     libstdc++ stay host-loader dependencies (documented in
#     pkg/packages.json and the formula caveats).
relocate_gerbera() {
  [[ "$PACKAGE" == "gerbera" ]] || return 0
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/gerbera"
  [[ -e "$launcher" ]] || return 0
  # Normalize symlinked parents before edits (cp -a preserves absolute
  # links verbatim; sed/cp through them would touch the caller's tree).
  local gerbera_dir
  for gerbera_dir in libexec share share/gerbera var lib; do
    if [[ -L "$keg/$gerbera_dir" ]]; then
      local resolved_dir
      resolved_dir="$(readlink -f -- "$keg/$gerbera_dir")"
      rm -f -- "$keg/$gerbera_dir"
      mkdir -p "$keg/$gerbera_dir"
      if [[ -d "$resolved_dir" ]]; then
        cp -a "$resolved_dir"/. "$keg/$gerbera_dir"/
        find -P "$keg/$gerbera_dir" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
      fi
    elif [[ -d "$keg/$gerbera_dir" ]]; then
      chmod u+w -- "$keg/$gerbera_dir" 2>/dev/null || true
    fi
  done
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  chmod u+w -- "$launcher" 2>/dev/null || true
  local sample="$keg/share/gerbera/config.xml"
  if [[ -L "$sample" ]]; then
    local resolved_sample
    resolved_sample="$(readlink -f -- "$sample")"
    rm -f -- "$sample"
    cp -a -- "$resolved_sample" "$sample"
  fi
  if [[ -f "$sample" ]]; then
    chmod u+w -- "$sample" 2>/dev/null || true
  fi

  local baked_sample baked_var baked_share baked_var_root brew_prefix
  baked_sample="$(sed -n 's|^GERBERA_SAMPLE="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  baked_var="$(sed -n 's|^GERBERA_VAR_DEFAULT="\(.*\)"$|\1|p' "$launcher" | head -n 1)"
  baked_share="$(dirname -- "$baked_sample")"
  # GERBERA_VAR_DEFAULT is <brew_prefix>/var/gerbera; <brew_prefix>/opt
  # holds the dep kegs the binary linked against.
  baked_var_root="$(dirname -- "$baked_var")"
  brew_prefix="$(dirname -- "$baked_var_root")"
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^GERBERA_REAL_BIN=.*|GERBERA_REAL_BIN="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/gerbera.real"|' \
    -e 's|^GERBERA_SAMPLE=.*|GERBERA_SAMPLE="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../share/gerbera/config.xml"|' \
    -e 's|^GERBERA_VAR_DEFAULT=.*|GERBERA_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/gerbera"|' \
    "$launcher"
  printf 'relocated: %s (standalone libexec/sample/var paths)\n' "$launcher"

  if [[ -f "$sample" && -n "$baked_share" && -n "$baked_var" ]]; then
    local esc_share esc_var
    esc_share="$(printf '%s' "$baked_share" | sed 's/[&|\\]/\\&/g')"
    esc_var="$(printf '%s' "$baked_var" | sed 's/[&|\\]/\\&/g')"
    sed -i \
      -e "s|$esc_share|__GERBERA_PKG_ROOT__/share/gerbera|g" \
      -e "s|$esc_var|__GERBERA_VAR_DIR__|g" \
      "$sample"
    printf 'relocated: %s (standalone sample paths)\n' "$sample"
  fi

  mkdir -p "$keg/var/gerbera"
  chmod u+w -- "$keg/var" "$keg/var/gerbera" 2>/dev/null || true
  printf 'relocated: %s (standalone var/gerbera)\n' "$keg/var"

  if [[ -n "$baked_var_root" ]]; then
    mkdir -p "$keg/lib"
    chmod u+w -- "$keg/lib" 2>/dev/null || true
    local dep_lib dep_name dep_src candidate input_root
    input_root="$(cd "$INPUT_DIR" && pwd -P)"
    for dep_lib in \
      libupnp.so.22 libixml.so.22 \
      libspdlog.so.1.17 libfmt.so.12 \
      libjsoncpp.so.27 libpugixml.so.1 \
      libduktape.so.207 libtag.so.2 \
      libmagic.so.1 libexif.so.12 \
      libebml.so.5 libmatroska.so.7 \
      libicui18n.so.79 libicuio.so.79 libicuuc.so.79 libicudata.so.79; do
      case "$dep_lib" in
      libupnp.so.22 | libixml.so.22) dep_name="libupnp" ;;
      libspdlog.so.1.17) dep_name="spdlog" ;;
      libfmt.so.12) dep_name="fmt" ;;
      libjsoncpp.so.27) dep_name="jsoncpp" ;;
      libpugixml.so.1) dep_name="pugixml" ;;
      libduktape.so.207) dep_name="duktape" ;;
      libtag.so.2) dep_name="taglib" ;;
      libmagic.so.1) dep_name="libmagic" ;;
      libexif.so.12) dep_name="libexif" ;;
      libebml.so.5) dep_name="libebml" ;;
      libmatroska.so.7) dep_name="libmatroska" ;;
      libicui18n.so.79 | libicuio.so.79 | libicuuc.so.79 | libicudata.so.79) dep_name="icu4c@79" ;;
      *)
        die "relocate_gerbera: unsupported bundled library $dep_lib"
        ;;
      esac
      dep_src=""
      for candidate in \
        "$brew_prefix/opt/$dep_name/lib/$dep_lib" \
        "$(dirname -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$INPUT_DIR")")")")/opt/$dep_name/lib/$dep_lib" \
        "$input_root/opt/$dep_name/lib/$dep_lib"; do
        if [[ -f "$candidate" ]]; then
          dep_src="$candidate"
          break
        fi
      done
      if [[ -n "$dep_src" ]]; then
        if [[ -L "$keg/lib/$dep_lib" ]]; then
          rm -f -- "$keg/lib/$dep_lib"
        fi
        cp -L -- "$dep_src" "$keg/lib/$dep_lib"
        chmod u+w -- "$keg/lib/$dep_lib"
        printf 'bundled: %s -> %s/lib/%s\n' "$dep_src" "$keg" "$dep_lib"
      else
        die "relocate_gerbera: bundled library source not found for $dep_lib (tried $brew_prefix/opt/$dep_name/lib/)"
      fi
    done
  fi
}
relocate_gerbera

# Moodle standalone relocation. The Homebrew keg carries the upstream
# Moodle application tree under libexec/moodle-app (web root public/),
# the PHP built-in server router libexec/moodle-router.php, the editable
# config sample share/moodle/config.php.sample, and a self-locating text
# launcher; there are no ELF payloads. Only two baked absolute paths in
# the launcher need rewriting for a standalone host:
#   * MOODLE_PHP: the keg-only php@8.4 opt-bin path -> php from PATH
#     (the host must provide PHP >= 8.3 with the Moodle extensions;
#     MOODLE_PHP still overrides it, and the ProxmoxVE installer provides
#     PHP 8.4).
#   * MOODLE_VAR_DEFAULT: the keg var/moodle path -> <package>/var/moodle
#     derived from the launcher's own real location (MOODLE_VAR still
#     overrides it, as the LXC installer points state at /opt/moodle).
# The launcher resolves libexec/moodle-app, libexec/moodle-router.php and
# ../share/moodle/config.php.sample relative to its own real path, so no
# libexec rewrite is needed; the builder still inventories every file
# and validates the extracted package under --script-only. The rewrite
# runs whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX.
relocate_moodle() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/moodle"
  [[ -e "$launcher" || -L "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves
  # an absolute libexec symlink verbatim, and `sed -i` through it would
  # rewrite the caller's original launcher instead of the staged copy.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a -- "$resolved_libexec"/. "$keg/libexec"/
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher"
  else
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^MOODLE_PHP=.*|MOODLE_PHP="${MOODLE_PHP:-php}"|' \
    -e 's|^MOODLE_VAR_DEFAULT=.*|MOODLE_VAR_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/moodle"|' \
    "$launcher"
  # No post_install runs on a standalone host, so stage the state and
  # dataroot directories; the launcher seeds config/moodledata on demand.
  mkdir -p "$keg/var/moodle"
  chmod u+w -- "$keg/var" "$keg/var/moodle" 2>/dev/null || true
  printf 'relocated: %s (standalone PATH php/state paths)\n' "$launcher"
}
relocate_moodle

# Apache Superset standalone relocation. The Homebrew keg is the Python
# site-packages closure under libexec/site-packages, the superset-cli.py
# shim and the self-locating libexec/apache-superset launcher. The
# launcher derives libexec and the packaged share/ path from its own real
# path, and its only baked keg paths are the python@3.12 interpreter and
# the var/apache-superset default:
#   * APACHE_SUPERSET_PYTHON: the keg's python@3.12 opt-bin path ->
#     "python3.12" from PATH (the host must provide CPython 3.12: the
#     packaged wheels are cp312 builds and the launcher refuses any
#     other minor).
#   * APACHE_SUPERSET_VAR_DEFAULT: the keg var path ->
#     <package>/var/apache-superset derived from the launcher's own real
#     location (SUPERSET_VAR still overrides, like LIGHTRAG_VAR).
# No secret or config path is baked: SUPERSET_CONFIG_PATH defaults under
# SUPERSET_VAR and the packaged sample stays in share/apache-superset.
# The builder inventories and $ORIGIN-rewrites every ELF under
# libexec/site-packages (the vendored wheel extensions), keeping their
# existing $ORIGIN/../*.libs RPATH entries and appending the package
# lib/ entry; the validator scans every extracted ELF. Rewrites run
# whenever the launcher exists, for kegs built under any HOMEBREW_PREFIX.
relocate_apache_superset() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/apache-superset"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging
  # preserves an absolute `libexec` (or launcher) symlink verbatim,
  # and `sed -i` through it would rewrite the caller's original
  # launcher instead of the staged copy (the relativize_links
  # containment check below runs too late, after the edit).
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p "$keg/libexec"
    cp -a "$resolved_libexec"/. "$keg/libexec"/
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^APACHE_SUPERSET_PYTHON=.*|APACHE_SUPERSET_PYTHON="python3.12"|' \
    -e 's|^APACHE_SUPERSET_VAR_DEFAULT=.*|APACHE_SUPERSET_VAR_DEFAULT="${SUPERSET_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/apache-superset}"|' \
    "$launcher"
  printf 'relocated: %s (standalone python/state paths)\n' "$launcher"
}
relocate_apache_superset

# LibreBooking standalone relocation. The Homebrew keg is a pristine
# PHP application tree under libexec/app plus a self-locating shell
# launcher at libexec/librebooking (symlinked from bin/librebooking);
# no ELF ships in the keg. Four baked absolute paths need rewriting
# for a standalone host:
#   * LIBREBOOKING_PHP: the keg's php@8.4 opt-bin path -> "php" from
#     PATH (the host must provide PHP 8.4 or 8.5 with ctype, curl,
#     fileinfo, intl, json, ldap, mbstring, mysqli, openssl, pdo,
#     pdo_mysql, tokenizer and xml; the launcher enforces both).
#   * LIBREBOOKING_PHP_FPM: the keg's php@8.4 sbin/php-fpm path ->
#     "php-fpm" from PATH.
#   * LIBREBOOKING_NGINX: the keg's nginx opt-bin path -> "nginx"
#     from PATH.
#   * LIBREBOOKING_VAR_DEFAULT: the keg var path -> <package>/var/
#     librebooking derived from the launcher's own real location
#     (LIBREBOOKING_VAR still overrides it, as in phanpy/openregex).
# The launcher already derives libexec from readlink -f of its own
# path, so the app tree under libexec/app needs no rewrite. The
# rewrites run whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity with phanpy/openregex).
relocate_librebooking() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/librebooking"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^LIBREBOOKING_PHP=.*|LIBREBOOKING_PHP="php"|' \
    -e 's|^LIBREBOOKING_PHP_FPM=.*|LIBREBOOKING_PHP_FPM="php-fpm"|' \
    -e 's|^LIBREBOOKING_NGINX=.*|LIBREBOOKING_NGINX="nginx"|' \
    -e 's|^LIBREBOOKING_VAR_DEFAULT=.*|LIBREBOOKING_VAR_DEFAULT="${LIBREBOOKING_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/librebooking}"|' \
    "$launcher"
  printf 'relocated: %s (standalone php/php-fpm/nginx/state paths)\n' "$launcher"
}
relocate_librebooking

# Surfsense standalone relocation. The Homebrew keg is the repacked official
# Linux release (frozen Python backend, bundled models, CPU/Vulkan model
# runtimes, built SPA) plus the upstream headless Node supervisor and a
# self-locating text launcher (bin/surfsense -> libexec/surfsense). Only three
# baked absolute assignments need rewriting for a standalone host:
#   * SURFSENSE_NODE: the keg's node@24 opt-bin path -> "node" from PATH
#     (the host must provide Node 24.x; the launcher refuses other majors).
#   * SURFSENSE_CADDY: the keg's caddy opt-bin path -> "caddy" from PATH.
#   * SURFSENSE_VAR_DEFAULT: the keg var path -> <package>/var/surfsense
#     derived from the launcher's own real location (SURFSENSE_VAR still
#     overrides it; LXCs should pin a stable path outside the versioned
#     package).
# The launcher already derives libexec/surfsense-src and
# libexec/surfsense-resources from readlink -f of its own path, so no
# resource path needs rewriting; the builder inventories and $ORIGIN-rewrites
# every ELF in the package (including the frozen backend's _internal shared
# libraries and the model runtimes) and the validator scans every extracted
# ELF. The rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with openregex/galaxy patterns).
relocate_surfsense() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/surfsense"
  [[ -f "$launcher" ]] || return 0
  # Normalize symlinked parents before editing: `cp -a` staging preserves an
  # absolute `libexec` (or launcher) symlink verbatim, and `sed -i` through it
  # would rewrite the caller's original launcher instead of the staged copy.
  if [[ -L "$keg/libexec" ]]; then
    local resolved_libexec
    resolved_libexec="$(readlink -f -- "$keg/libexec")"
    rm -f -- "$keg/libexec"
    mkdir -p -- "$keg/libexec"
    cp -a -- "$resolved_libexec"/. "$keg/libexec"/
    find -P "$keg/libexec" \( -type d -o -type f \) -exec chmod u+w {} + 2>/dev/null || true
  fi
  if [[ -L "$launcher" ]]; then
    local resolved_launcher
    resolved_launcher="$(readlink -f -- "$launcher")"
    rm -f -- "$launcher"
    cp -a -- "$resolved_launcher" "$launcher"
    chmod u+w -- "$launcher" 2>/dev/null || true
  else
    chmod u+w -- "$launcher" 2>/dev/null || true
  fi
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^SURFSENSE_NODE=.*|SURFSENSE_NODE="node"|' \
    -e 's|^SURFSENSE_CADDY=.*|SURFSENSE_CADDY="caddy"|' \
    -e 's|^SURFSENSE_VAR_DEFAULT=.*|SURFSENSE_VAR_DEFAULT="${SURFSENSE_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/surfsense}"|' \
    "$launcher"
  printf 'relocated: %s (standalone node/caddy/state paths)\n' "$launcher"
}
relocate_surfsense

# MISP standalone relocation. The keg is pure text/PHP: the launcher
# libexec/misp, the deployed app tree under libexec/misp-src, the config
# renderer/router helpers and vendored composer dependencies (no ELF
# payloads). Two baked paths need rewriting for a standalone host:
#   * MISP_PHP: the keg's php@8.3 opt-bin path -> "php" from PATH (the
#     standalone host must provide PHP 8.3-8.5 CLI with the MISP
#     extensions; the launcher enforces the version range before setup).
#   * MISP_VAR_DEFAULT: the keg var/misp path -> <package>/var/misp
#     derived from the launcher's own real location (MISP_VAR still
#     overrides it, and MISP_HOME wins when exported). The launcher
#     already derives libexec from readlink -f of its own path, so the
#     staged app tree and helpers need no rewrite.
# The rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (kyojin/whishper/bluesky-pds/cal-com parity).
relocate_misp() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/misp"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^MISP_PHP=.*|MISP_PHP="php"|' \
    -e 's|^MISP_VAR_DEFAULT=.*|MISP_VAR_DEFAULT="${MISP_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/misp}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH php/state paths)\n' "$launcher"
}
relocate_misp

# ProxMenux standalone relocation. The Homebrew keg is upstream's
# toolkit scripts/menu/lang/json/oci plus the built Monitor Flask tree,
# pinned CPython 3.13 wheels and a self-locating launcher; the launcher
# derives libexec paths from its own real location. Only three baked
# absolute assignments need rewriting for a standalone host:
#   * PROXMENUX_PYTHON: the keg python@3.13 opt-bin path -> "python3.13"
#     from PATH (the host must provide CPython 3.13: the wheel closure is
#     cp313 and the launcher's sitecustomize injects PROXMENUX_BASE).
#   * PROXMENUX_VAR_DEFAULT: the keg var/proxmenux path ->
#     <package>/var/proxmenux derived from the launcher's own real
#     location (PROXMENUX_HOME / PROXMENUX_VAR still override it).
#   * PROXMENUX_EXTRA_PATH: the keg runtime-dependency bin paths ->
#     "" (host tools borg/ipmitool/sensors/upsc resolve from PATH).
# The builder inventories and $ORIGIN-rewrites every ELF under
# libexec/monitor-site-packages (and the validator scans them); the
# upstream path literals are already launcher/PROXMENUX_HOME-relative.
# The rewrites run whenever the launcher exists, for kegs built under
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity with kyojin/whishper).
relocate_proxmenux() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/proxmenux"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^PROXMENUX_PYTHON=.*|PROXMENUX_PYTHON="python3.13"|' \
    -e 's|^PROXMENUX_VAR_DEFAULT=.*|PROXMENUX_VAR_DEFAULT="${PROXMENUX_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/proxmenux}"|' \
    -e 's|^PROXMENUX_EXTRA_PATH=.*|PROXMENUX_EXTRA_PATH=""|' \
    "$launcher"
  printf 'relocated: %s (standalone python/tools/state paths)\n' "$launcher"
}
relocate_proxmenux

# GameHub Backlog standalone relocation. The launcher bakes the Homebrew
# node opt-bin path and var/gamehub-backlog env-file path; rewrite them to
# host Node on PATH (GAMEHUB_BACKLOG_NODE still overrides) and the
# package-relative var tree.
normalize_staged_libexec() {
  local keg="$STAGE_DIR" input_root resolved rel staged_target
  [[ -L "$keg/libexec" ]] || return 0
  input_root="$(cd "$INPUT_DIR" && pwd -P)"
  resolved="$(readlink -f -- "$keg/libexec" 2>/dev/null || true)"
  [[ -n "$resolved" && -e "$resolved" ]] ||
    die "dangling symlink: $keg/libexec"
  case "$resolved" in
  "$keg"/*) return 0 ;;
  "$input_root"/*)
    rel="${resolved#"$input_root"/}"
    staged_target="$keg/$rel"
    [[ -e "$staged_target" ]] ||
      die "libexec symlink target missing from staged package: $rel"
    rm -f -- "$keg/libexec"
    ln -s -- "$rel" "$keg/libexec"
    return 0
    ;;
  *) die "symlink escapes staged package: $keg/libexec -> $(readlink -- "$keg/libexec")" ;;
  esac
}

relocate_gamehub_backlog() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/gamehub-backlog"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^GAMEHUB_BACKLOG_ENV_FILE_DEFAULT=.*|GAMEHUB_BACKLOG_ENV_FILE_DEFAULT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/gamehub-backlog/gamehub-backlog.env"|' \
    -e 's|^\([[:space:]]*\): "${GAMEHUB_BACKLOG_NODE:=.*|\1: "${GAMEHUB_BACKLOG_NODE:=node}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH node/state paths)\n' "$launcher"
}
relocate_gamehub_backlog

# Immich Power Tools standalone relocation. Replace the baked Homebrew
# node path with host Node (IMMICH_POWER_TOOLS_NODE override preserved) and
# the Cellar-relative four-level var default with the package-relative
# <package>/var/immich-power-tools (IMMICH_POWER_TOOLS_VAR still overrides).
relocate_immich_power_tools() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/immich-power-tools"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^IMMICH_POWER_TOOLS_NODE=.*|IMMICH_POWER_TOOLS_NODE="${IMMICH_POWER_TOOLS_NODE:-node}"|' \
    -e 's|^IMMICH_POWER_TOOLS_VAR=.*|IMMICH_POWER_TOOLS_VAR="${IMMICH_POWER_TOOLS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/immich-power-tools}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH node/state paths)\n' "$launcher"
}
relocate_immich_power_tools

# iTop standalone relocation. Replace the baked PHP/PHP-FPM/nginx opt
# paths with host commands from PATH (versioned php-fpm8.x fallback) and
# the Homebrew var default with the package-relative var/itop tree.
relocate_itop() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/itop"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^ITOP_PHP=.*|ITOP_PHP="${ITOP_PHP:-php}"|' \
    -e 's#^ITOP_PHP_FPM=.*#ITOP_PHP_FPM="${ITOP_PHP_FPM:-$(command -v php-fpm || command -v php-fpm8.4 || command -v php-fpm8.3 || command -v php-fpm8.2 || printf php-fpm)}"#' \
    -e 's|^ITOP_NGINX=.*|ITOP_NGINX="${ITOP_NGINX:-nginx}"|' \
    -e 's|^ITOP_VAR_DEFAULT=.*|ITOP_VAR_DEFAULT="${ITOP_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/itop}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH php/php-fpm/nginx/state paths)\n' "$launcher"
}
relocate_itop

# Soularr standalone relocation. Replace the baked Homebrew Python 3.12
# path with host python3.12 on PATH (the launcher keeps its 3.12 minor
# check) and the Homebrew var default with package-relative var/soularr.
relocate_soularr() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/soularr"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^SOULARR_PYTHON=.*|SOULARR_PYTHON="${SOULARR_PYTHON:-python3.12}"|' \
    -e 's|^SOULARR_VAR_DEFAULT=.*|SOULARR_VAR_DEFAULT="${SOULARR_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/soularr}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH python/state paths)\n' "$launcher"
}
relocate_soularr

# Tryton standalone relocation. Replace the baked Homebrew Python/libpq/
# xmlsec1 paths with host python3.13 + host loader libpq + xmlsec1 on PATH;
# state paths are supplied by the operator/Proxmox installer config, and
# the launcher remains self-locating for libexec and command dispatch.
relocate_tryton() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/trytond"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^TRYTOND_PYTHON=.*|TRYTOND_PYTHON="${TRYTOND_PYTHON:-python3.13}"|' \
    -e 's|^TRYTOND_LIBPQ_LIB=.*|TRYTOND_LIBPQ_LIB=""|' \
    -e 's#^TRYTOND_XMLSEC1_BIN=.*#TRYTOND_XMLSEC1_BIN="${TRYTOND_XMLSEC1_BIN:-$(command -v xmlsec1 || printf xmlsec1)}"#' \
    -e 's#^export LD_LIBRARY_PATH="\$TRYTOND_LIBPQ_LIB\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"$#if [[ -n "$TRYTOND_LIBPQ_LIB" ]]; then export LD_LIBRARY_PATH="$TRYTOND_LIBPQ_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"; fi#' \
    -e 's#^export PATH="$(dirname -- "$TRYTOND_XMLSEC1_BIN")${PATH:+:$PATH}"$#if [[ "$TRYTOND_XMLSEC1_BIN" == */* ]]; then export PATH="$(dirname -- "$TRYTOND_XMLSEC1_BIN")${PATH:+:$PATH}"; fi#' \
    "$launcher"
  printf 'relocated: %s (standalone PATH python/xmlsec1 and host libpq)\n' "$launcher"
}
relocate_tryton

# VaulTLS standalone relocation. Replace the baked Homebrew nginx path with
# host nginx on PATH and the Homebrew var default with package-relative
# var/vaultls (VAULTLS_NGINX/VAULTLS_VAR overrides preserved).
relocate_vaultls() {
  local keg="$STAGE_DIR"
  normalize_staged_libexec
  local launcher="$keg/libexec/vaultls"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^VAULTLS_NGINX=.*|VAULTLS_NGINX="${VAULTLS_NGINX:-nginx}"|' \
    -e 's|^VAULTLS_VAR_DEFAULT=.*|VAULTLS_VAR_DEFAULT="${VAULTLS_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/vaultls}"|' \
    "$launcher"
  printf 'relocated: %s (standalone PATH nginx/state paths)\n' "$launcher"
}
relocate_vaultls

relativize_links() {
  local root="$1" source_root="$2" f target rel_target deeper
  [[ -d "$root" ]] || return 0
  while IFS= read -r -d '' f; do
    target="$(readlink -- "$f")"
    case "$target" in
    /*)
      # Resolve into package-relative form when the target lives
      # under the staged root or the source prefix it came from
      # (cp -a preserves absolute links into the source tree).
      local in_pkg=""
      if [[ "$target" == "$root"/* ]]; then
        in_pkg="${target#"$root"/}"
      elif [[ -n "$source_root" && "$target" == "$source_root"/* ]]; then
        in_pkg="${target#"$source_root"/}"
      else
        die "symlink escapes staged package: $f -> $target"
      fi
      # One ../ per directory level between the link and the root.
      deeper="${f#"$root"/}"
      deeper="${deeper%/*}"
      rel_target=""
      if [[ -n "$deeper" && "$deeper" != "$f" ]]; then
        local -a parts
        IFS='/' read -ra parts <<<"$deeper"
        local part
        for part in "${parts[@]}"; do
          [[ -n "$part" ]] && rel_target+="../"
        done
      fi
      rel_target+="$in_pkg"
      rm -f -- "$f"
      ln -s -- "$rel_target" "$f"
      ;;
    *)
      # Non-absolute symlink: still verify it does not dangle or
      # escape when resolved relative to its staged location.
      ;;
    esac
    if [[ -L "$f" && ! -e "$f" ]]; then
      die "dangling symlink: $f -> $(readlink "$f")"
    fi
    # Containment: the resolved target must stay inside the staged root.
    if [[ -L "$f" ]]; then
      local resolved
      resolved="$(readlink -f -- "$f")"
      case "$resolved" in
      "$root" | "$root"/*) ;;
      *) die "symlink escapes staged package: $f -> $(readlink "$f")" ;;
      esac
    fi
  done < <(find "$root" -type l -print0 | sort -z)
}
relativize_links "$STAGE_DIR" "$(cd "$INPUT_DIR" && pwd -P)"

# Torchvision extensions link libtorch/libc10 from the sibling torch/lib
# tree; keep that path in their RPATHs so the standalone layout resolves
# without relying on PyTorch's import-time preload order. Runs after
# relativize_links so absolute directory symlinks are normalized/contained
# inside the stage before patching, and stays off under --dry-run.
relocate_surfsense_torchvision() {
  local keg="$STAGE_DIR"
  [[ -f "$keg/libexec/surfsense" ]] || return 0
  ((DRY_RUN == 0)) || return 0
  local torch_lib="$keg/libexec/surfsense-src/surfsense_local/backend/_internal/torch/lib"
  [[ -d "$torch_lib" ]] || return 0
  local tv_dir="$keg/libexec/surfsense-src/surfsense_local/backend/_internal/torchvision"
  local tv_so resolved
  for tv_so in "$tv_dir"/*.so; do
    [[ -f "$tv_so" ]] || continue
    resolved="$(readlink -f -- "$tv_so")" || continue
    case "$resolved" in
      "$STAGE_DIR"/*) ;;
      *) continue ;;
    esac
    if is_elf_file "$resolved"; then
      # shellcheck disable=SC2016 # literal $ORIGIN for patchelf
      patchelf --add-rpath '$ORIGIN/../torch/lib' "$resolved" 2>/dev/null || true
    fi
  done
}
relocate_surfsense_torchvision

# Collect manifest inventory: regular files AND symlinked commands (Thread 8).
# Kyojin installs bin/<cmd> as symlinks to libexec/<cmd>; `find -type f`
# alone would miss them and produce an empty binaries list.
# Whishper also ships ELF outside bin/ (the better-sqlite3 .node addon
# under libexec/web/.../prebuilds/). Every ELF anywhere in the staged
# package -- and only ELFs, so shell wrappers stay listed but are not
# mistaken for binaries to rewrite -- joins the inventory, so the
# validator checks it and the build fails if an ELF is unlisted (ETCv5).
# ELFs are detected by magic via head -c 4 (no readelf dependency here).
BINARIES_CSV=""
append_binary() {
  if [[ -n "$BINARIES_CSV" ]]; then
    BINARIES_CSV+=",$1"
  else
    BINARIES_CSV="$1"
  fi
}
if [[ -d "$STAGE_DIR/bin" ]]; then
  while IFS= read -r -d '' f; do
    # Validate symlink targets stay inside the staged package.
    if [[ -L "$f" && ! -e "$f" ]]; then
      die "dangling symlink in bin/: $f -> $(readlink "$f")"
    fi
    append_binary "bin/${f#"$STAGE_DIR"/bin/}"
  done < <(find "$STAGE_DIR/bin" \( -type f -o -type l \) -print0 | sort -z)
fi
# ELF payloads outside bin/ (libexec/**/*.node, lib/**/*.so beyond the
# declared libraries, ...): list every ELF regular file not already in
# bin/ so manifest validation covers it. Symlinked ELFs resolve to their
# targets, which are already covered when the target is a regular file.
while IFS= read -r -d '' f; do
  rel="${f#"$STAGE_DIR"/}"
  case ",$BINARIES_CSV," in
  *",$rel,"*) continue ;;
  esac
  if is_elf_file "$f"; then
    append_binary "$rel"
  fi
done < <(find "$STAGE_DIR" -type f -print0 | sort -z)

# System loader for PT_INTERP normalization (linux-x86_64 builds are
# produced on the packaging host; the standalone runs on the same glibc).
SYSTEM_LOADER="/lib64/ld-linux-x86-64.so.2"

normalize_interp() {
  # $1 = ELF file. Rewrite a non-system PT_INTERP (e.g. the Homebrew loader
  # baked in by source builds on a brew host) to the system loader so the
  # binary starts in an LXC without Homebrew (CodeRabbit #160 OLl). Static
  # binaries have no PT_INTERP and are left untouched.
  local target="$1" interp
  interp="$(readelf -l -- "$target" 2>/dev/null | sed -n 's/.*Requesting program interpreter: \([^]]*\).*/\1/p' | head -n 1)"
  [[ -n "$interp" ]] || return 0
  case "$interp" in
  "$SYSTEM_LOADER" | /lib/ld-linux*.so.* | /usr/lib/ld-linux*.so.* | /lib64/ld-linux*.so.*)
    return 0
    ;;
  *)
    ;;
  esac
  if ((DRY_RUN)); then
    printf 'dry-run: would patchelf --set-interpreter %s %s (was %s)\n' "$SYSTEM_LOADER" "$target" "$interp"
    return 0
  fi
  patchelf --set-interpreter "$SYSTEM_LOADER" "$target"
  printf 'interp: %s -> %s (was %s)\n' "$target" "$SYSTEM_LOADER" "$interp"
}

rewrite_rpath() {
  # $1 = directory to scan (whole staged package), $2 = mode:
  #   bin/lib  legacy: bin -> $ORIGIN/../lib, lib -> $ORIGIN
  #   deep     every other ELF (libexec/**): own directory ($ORIGIN) plus
  #            the package lib/ from the ELF's own directory:
  #            $ORIGIN:$ORIGIN/<../ * depth>lib
  # Symlinked commands resolve to their ELF targets; each real target is
  # rewritten once (a bin/ symlink and its libexec/ target share a path).
  local dir="$1" mode="$2" f target rel rpath depth ups elf_type existing entry kept_rpath
  local -a entries default_entries
  [[ -d "$dir" ]] || return 0
  local -A seen=()
  while IFS= read -r -d '' f; do
    target="$(readlink -f -- "$f" 2>/dev/null || printf '%s' "$f")"
    [[ -f "$target" ]] || continue
    if [[ -n "${seen[$target]:-}" ]]; then
      continue
    fi
    case "$target" in
    "$STAGE_DIR"/*) rel="${target#"$STAGE_DIR"/}" ;;
    *) rel="" ;;
    esac
    if [[ -z "$rel" ]]; then
      continue
    fi
    # Gate on ELF magic plus ELF type, not on `readelf -h` exit status:
    # readelf transparently iterates `ar` archive members and exits 0 for
    # archives (e.g. numpy's libnpymath.a), which patchelf then rejects
    # with "not an ELF executable"; ET_REL relocatables likewise pass
    # readelf but have no dynamic section for patchelf to rewrite. The
    # magic check matches the inventory above and the validator, so
    # archives ship verbatim as the inert payload data they are.
    # EXEC/DYN are the only types patchelf rewrites; any other ELF-magic
    # file is skipped loudly here and still rejected by the validator's
    # whole-tree ELF scan, so no genuine ELF payload ships unchecked.
    if ! is_elf_file "$target"; then
      continue
    fi
    elf_type="$(readelf -h -- "$target" 2>/dev/null | sed -n 's/^[[:space:]]*Type:[[:space:]]*\([A-Za-z]*\).*/\1/p' | head -n 1)"
    case "$elf_type" in
    EXEC | DYN) ;;
    *)
      printf 'warning: skipping %s (ELF type %s; only EXEC/DYN can be patchelf-rewritten)\n' "$f" "${elf_type:-unknown}" >&2
      continue
      ;;
    esac
    # Static EXEC/DYN objects (e.g. CGO_ENABLED=0 Go servers such as
    # notifuse, or Go-built helpers such as esbuild vendored inside
    # node_modules) have ELF magic and EXEC/DYN type but no dynamic
    # section for patchelf to rewrite -- and need none, since a static
    # link carries no DT_NEEDED and no PT_INTERP (normalize_interp below
    # already leaves PT_INTERP-less ELFs untouched). Skip them loudly;
    # the validator accepts static EXEC/DYN without $ORIGIN the same way
    # it accepts a missing PT_INTERP, so no genuine dynamic payload ships
    # unchecked. The skip stays inside the EXEC/DYN gate above, so ET_REL
    # strays still fail validation.
    if readelf -d -- "$target" 2>&1 | grep -qi 'no dynamic section'; then
      printf 'warning: skipping %s (statically linked; no dynamic section, no RPATH needed)\n' "$f" >&2
      continue
    fi
    seen[$target]=1
    if [[ "$mode" == "deep" ]]; then
      # shellcheck disable=SC2016 # literal $ORIGIN for patchelf
      case "$rel" in
      bin/*) rpath='$ORIGIN:$ORIGIN/../lib' ;;
      lib/*) rpath='$ORIGIN' ;;
      */*)
        depth="${rel%/*}"
        ups=""
        while [[ "$depth" == */* ]]; do
          ups+="../"
          depth="${depth#*/}"
        done
        ups+="../"
        rpath='$ORIGIN:$ORIGIN/'"${ups}lib"
        ;;
      *) rpath='$ORIGIN:$ORIGIN/lib' ;;
      esac
    else
      rpath="$2"
    fi
    # Preserve relocatable entries the ELF already carries (e.g. a
    # wheel's $ORIGIN/../numpy.libs locating its bundled libraries):
    # overwriting them strands bundled DT_NEEDED sonames and fails
    # validation. Deep-mode defaults include $ORIGIN (the ELF's own
    # directory) so bundled libraries that ship without their own RPATH
    # still resolve same-directory DT_NEEDED sonames. This is an
    # append-only merge -- keep existing $ORIGIN-relative entries, drop
    # non-relocatable ones (absolute Homebrew-prefix paths are exactly
    # what this rewrite exists to remove), then append every default
    # entry not already present.
    if ((! DRY_RUN)); then
      existing="$(readelf -d -- "$target" 2>/dev/null | sed -n 's/.*\(RUNPATH\|RPATH\)[^]]*\[\([^]]*\)\].*/\2/p' | head -n 1)"
      kept_rpath=""
      if [[ -n "$existing" ]]; then
        # shellcheck disable=SC2206 # intentional IFS split on ':'
        IFS=':' read -ra entries <<<"$existing"
        for entry in "${entries[@]}"; do
          # shellcheck disable=SC2016 # literal $ORIGIN patterns, not expansions
          case "$entry" in
          '$ORIGIN' | '$ORIGIN/'* | '${ORIGIN}' | '${ORIGIN}/'*)
            case ":$kept_rpath:" in
            *":$entry:"*) ;;
            *) kept_rpath="${kept_rpath:+$kept_rpath:}$entry" ;;
            esac
            ;;
          "")
            ;;
          *)
            printf 'warning: dropping non-relocatable rpath entry %s from %s\n' "$entry" "$f" >&2
            ;;
          esac
        done
      fi
      IFS=':' read -ra default_entries <<<"$rpath"
      for entry in "${default_entries[@]}"; do
        [[ -n "$entry" ]] || continue
        case ":$kept_rpath:" in
        *":$entry:"*) ;;
        *) kept_rpath="${kept_rpath:+$kept_rpath:}$entry" ;;
        esac
      done
      rpath="$kept_rpath"
    fi
    if ((DRY_RUN)); then
      printf 'dry-run: would patchelf --set-rpath %s %s\n' "$rpath" "$f"
    else
      patchelf --set-rpath "$rpath" "$target"
      printf 'rpath: %s -> %s\n' "$rpath" "$f"
    fi
    normalize_interp "$target"
  done < <(find "$dir" \( -type f -o -type l \) -print0 | sort -z)
}

# SC2016 is intentional here: '$ORIGIN...' must reach patchelf literally,
# never expanded by bash (see the header note). The real (non-dry-run) pass
# scans the whole staged package in deep mode: bin/ -> $ORIGIN/../lib,
# lib/ -> $ORIGIN, and every other ELF (libexec/**/*.node) gets a ../ chain
# back to the package lib/ (ETCv5). --dry-run keeps the legacy
# bin/-only and lib/-only passes so smoke builds print the historical lines.
# shellcheck disable=SC2016
if ((DRY_RUN == 0)); then
  rewrite_rpath "$STAGE_DIR" deep
fi
if ((DRY_RUN)); then
  # shellcheck disable=SC2016
  rewrite_rpath "$STAGE_DIR/bin" '$ORIGIN/../lib'
  # shellcheck disable=SC2016
  rewrite_rpath "$STAGE_DIR/lib" '$ORIGIN'
fi

# BigBlueButton standalone relocation. The Homebrew keg is a text-only
# Docker Compose wrapper: upstream docker-compose.tmpl.yml, sample.env,
# conf/mod/repos assets, scripts/generate-compose and a self-locating text
# launcher under libexec/bigbluebutton (bin/bigbluebutton is a symlink).
# There is no ELF anywhere in the package. Only one baked absolute path
# needs rewriting for a standalone host:
#   * BIGBLUEBUTTON_VAR_DEFAULT: the keg var/bigbluebutton path ->
#     <package>/var/bigbluebutton derived from the launcher's own real
#     location (BIGBLUEBUTTON_VAR still overrides it, like BLUESKY_PDS_VAR).
# The launcher derives its share/bigbluebutton/upstream tree from the same
# launcher real path, so no further path rewrite is needed and no Homebrew
# prefix remains at runtime. Docker Engine >= 23 with the Compose v2 plugin
# must be supplied by the host; no repository images are staged here. The
# rewrite runs whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (bluesky-pds/phanpy parity).
relocate_bigbluebutton() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/bigbluebutton"
  [[ -f "$launcher" ]] || return 0
  # shellcheck disable=SC2016 # $()/${...} must reach the file literally
  sed -i \
    -e 's|^BIGBLUEBUTTON_VAR_DEFAULT=.*|BIGBLUEBUTTON_VAR_DEFAULT="${BIGBLUEBUTTON_VAR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/bigbluebutton}"|' \
    "$launcher"
  printf 'relocated: %s (standalone Docker Compose wrapper var default)\n' "$launcher"
}
relocate_bigbluebutton

TARBALL_NAME="${PACKAGE}-${VERSION}-${ARCH}.tar.zst"
TARBALL_PATH="$OUT_DIR/$TARBALL_NAME"
if [[ -e "$TARBALL_PATH" ]]; then
  die "output tarball already exists: $TARBALL_PATH (remove it or bump --version)"
fi

tar -C "$STAGE_DIR" -cf - . | zstd -T0 -19 -o "$TARBALL_PATH"
printf 'built %s\n' "$TARBALL_PATH"

GEN_ARGS=(
  --package "$PACKAGE"
  --version "$VERSION"
  --arch "$ARCH"
  --tarball "$TARBALL_PATH"
  --binaries "$BINARIES_CSV"
  --out-dir "$OUT_DIR"
)
if [[ -n "$ROCM_VERSION" ]]; then
  GEN_ARGS+=(--rocm-version "$ROCM_VERSION")
fi
if [[ -n "$MERGE_MANIFEST" ]]; then
  GEN_ARGS+=(--merge-manifest "$MERGE_MANIFEST")
fi
python3 "$GENERATE_MANIFEST" "${GEN_ARGS[@]}"

VALIDATE_ARGS=(--dir "$OUT_DIR" --package "$PACKAGE" --version "$VERSION" --arch "$ARCH")
if [[ -f "$PKG_DIR/packages.json" ]]; then
  if ((ALLOW_AVX512 == 0)); then
    pkg_avx512="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8")).get("packages", {})
e = d.get(sys.argv[2]) or {}
print("1" if (e.get("allow_avx512") or e.get("rocm_coinstall")) else "0")
' "$PKG_DIR/packages.json" "$PACKAGE" 2>/dev/null || printf '0')"
    if [[ "$pkg_avx512" == "1" ]]; then
      ALLOW_AVX512=1
    fi
  fi
  if ((ALLOW_AVX2 == 0)); then
    pkg_avx2="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8")).get("packages", {})
e = d.get(sys.argv[2]) or {}
print("1" if e.get("allow_avx2") else "0")
' "$PKG_DIR/packages.json" "$PACKAGE" 2>/dev/null || printf '0')"
    if [[ "$pkg_avx2" == "1" ]]; then
      ALLOW_AVX2=1
    fi
  fi
fi
if ((DRY_RUN || SCRIPT_ONLY)); then
  # Explicit script-only option (Thread 10): real builds of script-only
  # packages (e.g. kyojin) pass --allow-no-elf, while ELF RPATH and
  # DT_NEEDED checks stay enabled for any ELF entries present.
  VALIDATE_ARGS+=(--allow-no-elf)
fi
if ((ALLOW_AVX512)); then
  VALIDATE_ARGS+=(--allow-avx512)
fi
if ((ALLOW_AVX2)); then
  VALIDATE_ARGS+=(--allow-avx2)
fi
python3 "$VALIDATE_STANDALONE" "${VALIDATE_ARGS[@]}"
printf 'done: %s (binaries: %s)\n' "$TARBALL_NAME" "${BINARIES_CSV:-none}"
