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
# script-only packages never hit it because their payloads are installed
# writable). Make the private staged copies
# owner-writable; the caller's prefix is left untouched. -P keeps the
# mode change on the staged tree when the input prefix contains
# symlinks: GNU find would otherwise pass each link target to chmod,
# and chmod dereferences links, so an outside target owned by the
# builder could be made owner-writable before any containment check.
# Directories are covered too: a real mode-0555 directory blocks
# `sed -i` (which creates its replacement inside that directory) and
# `mkdir -p` under it, not only symlinked ones.
find -P "$STAGE_DIR" \( -type d -o -type f \) -exec chmod u+w {} +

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

# Artlite standalone relocation. The Homebrew keg is a text artifact: locked
# upstream source, shell wrappers and metadata. artlite-version embeds the
# brew python@3.12/uv opt bins and absolute libexec/var paths; on a standalone
# host those paths do not exist, so rewrite them like kyojin:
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
# any HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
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

relocate_yac_reader_library() {
  local keg="$STAGE_DIR"
  local elf="$keg/bin/YACReaderLibraryServer"
  [[ -f "$elf" ]] || return 0
  # Reject a symlinked bin/ before editing: `cp -a`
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
  # Materialize a symlinked binary before patching:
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
#     overrides it).
# The launcher already derives libexec/rybbit-app from readlink -f of
# its own path, so no libexec rewrite is needed; the builder
# inventories and $ORIGIN-rewrites every ELF under libexec/rybbit-app
# (incl. the zstd/rollup/sharp native addons). The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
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
#     location (LIGHTRAG_VAR still overrides it).
# The launcher already derives libexec from readlink -f of its own
# path, so no libexec rewrite is needed; the builder inventories
# and $ORIGIN-rewrites every ELF incl. the site-packages extension
# wheels and the pillow.libs/numpy.libs payloads. The rewrites run
# whenever the launcher exists, for kegs built under any
# HOMEBREW_PREFIX (ETCwV/ETCv9 parity).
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
  # modified.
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
# (ETCwV/ETCv9 parity).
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
  # instead of the staged copy.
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
  # Normalize a symlinked libexec before editing: `cp -a` staging
  # preserves an absolute link verbatim, and sed -i through it would
  # rewrite the caller's original launcher instead of the staged copy.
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

# Bookshelf standalone relocation. The Homebrew keg is the self-contained
# .NET 6 publish under libexec/bin plus a text launcher libexec/bookshelf
# (symlinked as bin/bookshelf); the launcher bakes the brew sqlite/ICU
# library directories, the publish tree path and the var default. Rewrite
# it to derive the keg root from its own resolved path and use
# package-relative libexec/bin + <package>/var/bookshelf, dropping the
# Homebrew library directories so the host resolves libsqlite3.so.0 and
# ICU via its system loader path. Normalize symlinked libexec/launcher
# parents first so only the staged copy is edited, reject a symlinked
# bin/, and create the package var
# directory (no post_install runs on a standalone host). The builder
# inventories and $ORIGIN-rewrites every ELF under libexec/bin (incl.
# Readarr.Update); the rewrites run whenever the launcher exists, for
# kegs built under any HOMEBREW_PREFIX (ETCwV/ETCv9).
relocate_bookshelf() {
  local keg="$STAGE_DIR"
  local launcher="$keg/libexec/bookshelf"
  # Reject symlinked bin/ before any early return: `cp -a` staging
  # preserves an absolute bin link verbatim, and the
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
  # original meaning.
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
  # the staged tree is ever modified.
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

# Relativize symlinks in the staged package (Thread 8, S8707). Homebrew
# kegs link commands with absolute targets (bin/<cmd> -> <keg>/libexec/<cmd>)
# which the validator's data filter rightly rejects. Rewrite every absolute
# link whose target lives inside the staged package — or inside the source
# prefix it was copied from — to a package-relative link, and die on
# dangling links or links escaping the package.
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

# Collect manifest inventory: regular files AND symlinked commands (Thread 8).
# Kyojin installs bin/<cmd> as symlinks to libexec/<cmd>; `find -type f`
# alone would miss them and produce an empty binaries list.
# Packages may also ship ELF outside bin/ (for example native addons
# under libexec/). Every ELF anywhere in the staged package -- and only
# ELFs, so shell wrappers stay listed but are not mistaken for binaries
# to rewrite -- joins the inventory, so the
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
