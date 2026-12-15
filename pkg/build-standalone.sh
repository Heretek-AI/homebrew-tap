#!/usr/bin/env bash
# Build a standalone .tar.zst package with relocatable $ORIGIN RPATHs.
#
#   build-standalone.sh --package <name> --version <ver> \
#       --input-dir <prefix> --out-dir <dir> [--arch linux-x86_64] \
#       [--rocm-version <ver>] [--dry-run] [--merge-manifest <manifest.json>]
#
# Rewrites every ELF under bin/ to '$ORIGIN/../lib' and every ELF under lib/
# to '$ORIGIN', packs the prefix with zstd, then generates and validates
# SHA256SUMS + manifest.json (contract v1). --dry-run skips the patchelf
# rewrite and still packs, generates, and validates (CI smoke mode).
# NOTE: '$ORIGIN' must stay single-quoted below -- double quotes would let
# bash expand the empty $ORIGIN variable into the path string.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR"
GENERATE_MANIFEST="$PKG_DIR/generate-manifest.py"
VALIDATE_STANDALONE="$PKG_DIR/validate-standalone.py"

usage() {
    cat >&2 <<'EOF'
Usage: build-standalone.sh --package <name> --version <ver> \
           --input-dir <prefix> --out-dir <dir> [--arch linux-x86_64] \
           [--rocm-version <ver>] [--dry-run] [--merge-manifest <file>]

  --package <name>        Package name (^[a-z0-9][a-z0-9-]*$)
  --version <ver>         Release version, e.g. 0.21.1
  --arch <arch>           Target arch (default: linux-x86_64)
  --input-dir <prefix>    Built prefix containing bin/ and/or lib/
  --out-dir <dir>         Directory for <pkg>-<ver>-<arch>.tar.zst + manifest
  --rocm-version <ver>    ROCm version recorded in the manifest
  --dry-run               Skip patchelf rewrites (pack, generate, validate)
  --merge-manifest <file> Merge into an existing manifest.json (same package)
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
MERGE_MANIFEST=""

while (( $# )); do
    case "$1" in
        --package)
            (( $# >= 2 )) || die "--package requires a value"
            PACKAGE="$2"; shift 2 ;;
        --version)
            (( $# >= 2 )) || die "--version requires a value"
            VERSION="$2"; shift 2 ;;
        --arch)
            (( $# >= 2 )) || die "--arch requires a value"
            ARCH="$2"; shift 2 ;;
        --input-dir)
            (( $# >= 2 )) || die "--input-dir requires a value"
            INPUT_DIR="$2"; shift 2 ;;
        --out-dir)
            (( $# >= 2 )) || die "--out-dir requires a value"
            OUT_DIR="$2"; shift 2 ;;
        --rocm-version)
            (( $# >= 2 )) || die "--rocm-version requires a value"
            ROCM_VERSION="$2"; shift 2 ;;
        --merge-manifest)
            (( $# >= 2 )) || die "--merge-manifest requires a value"
            MERGE_MANIFEST="$2"; shift 2 ;;
        --dry-run)
            DRY_RUN=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            die "unknown argument: $1 (see --help)" ;;
    esac
done

[[ -n "$PACKAGE" ]] || die "--package is required"
[[ -n "$VERSION" ]] || die "--version is required"
[[ -n "$INPUT_DIR" ]] || die "--input-dir is required"
[[ -n "$OUT_DIR" ]] || die "--out-dir is required"
[[ -d "$INPUT_DIR" ]] || die "input dir not found: $INPUT_DIR"
[[ -f "$GENERATE_MANIFEST" ]] || die "missing generator: $GENERATE_MANIFEST"
[[ -f "$VALIDATE_STANDALONE" ]] || die "missing validator: $VALIDATE_STANDALONE"

for tool in tar zstd python3; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
if (( DRY_RUN == 0 )); then
    command -v patchelf >/dev/null 2>&1 || die "required tool not found: patchelf (or pass --dry-run)"
    command -v readelf >/dev/null 2>&1 || die "required tool not found: readelf (or pass --dry-run)"
fi

mkdir -p "$OUT_DIR"

# Stage a private copy so the caller's prefix is never mutated in place.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -a "$INPUT_DIR"/. "$STAGE_DIR"/

# Collect ELF binaries in bin/ (tar-relative paths for the manifest).
BINARIES_CSV=""
if [[ -d "$STAGE_DIR/bin" ]]; then
    while IFS= read -r -d '' f; do
        rel="bin/${f#"$STAGE_DIR"/bin/}"
        if [[ -n "$BINARIES_CSV" ]]; then
            BINARIES_CSV+=",$rel"
        else
            BINARIES_CSV="$rel"
        fi
    done < <(find "$STAGE_DIR/bin" -type f -print0 | sort -z)
fi

rewrite_rpath() {
    # $1 = directory to scan, $2 = new rpath ('$ORIGIN...' single-quoted by caller)
    local dir="$1" rpath="$2" f
    [[ -d "$dir" ]] || return 0
    while IFS= read -r -d '' f; do
        if readelf -h "$f" >/dev/null 2>&1; then
            if (( DRY_RUN )); then
                printf 'dry-run: would patchelf --set-rpath %s %s\n' "$rpath" "$f"
            else
                patchelf --set-rpath "$rpath" "$f"
                printf 'rpath: %s -> %s\n' "$rpath" "$f"
            fi
        fi
    done < <(find "$dir" -type f -print0 | sort -z)
}

# SC2016 is intentional here: '$ORIGIN...' must reach patchelf literally,
# never expanded by bash (see the header note).
# shellcheck disable=SC2016
if (( DRY_RUN == 0 )) && [[ -d "$STAGE_DIR/bin" ]]; then
    rewrite_rpath "$STAGE_DIR/bin" '$ORIGIN/../lib'
fi
# shellcheck disable=SC2016
if (( DRY_RUN == 0 )) && [[ -d "$STAGE_DIR/lib" ]]; then
    rewrite_rpath "$STAGE_DIR/lib" '$ORIGIN'
fi
if (( DRY_RUN )); then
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

VALIDATE_ARGS=(--dir "$OUT_DIR" --package "$PACKAGE")
if (( DRY_RUN )); then
    # Dry-run fixtures may contain script-only or unrewritten ELF entries.
    VALIDATE_ARGS+=(--allow-no-elf)
fi
python3 "$VALIDATE_STANDALONE" "${VALIDATE_ARGS[@]}"
printf 'done: %s (binaries: %s)\n' "$TARBALL_NAME" "${BINARIES_CSV:-none}"
