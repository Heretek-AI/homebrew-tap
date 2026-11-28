#!/usr/bin/env python3
"""Classify changed tap formulae for the CI runner that can build them.

The tap has four build classes:

* ``hosted-linux`` / ``hosted-macos``: CPU, Metal, Vulkan and prebuilt
  formulae that need no GPU toolchain.
* ``hosted-cuda``: CUDA formulae that only need ``nvcc`` (no GPU at build
  time), built in the ``brew-cuda`` toolchain image.
* ``hosted-rocm``: the active ROCm bottle class, built on hosted Linux.
* ``stx-halo``: optional/legacy hardware-validation class for the
  self-hosted ``stx-halo`` runner. The active workflow no longer schedules
  a ``stx-halo`` job; the class is kept for manual dispatch and testing.

The script intentionally uses the formula source text and git diff rather
than Homebrew internals so it can run before ``brew test-bot --only-setup``.
It prints a comma-separated list suitable for
``brew test-bot --testing-formulae`` and writes ``formulae=<list>`` to
``$GITHUB_OUTPUT`` when that variable is set.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
from pathlib import Path

FORMULA_DIR = Path("Formula")

ROCM_MARKERS = (
    "heretek-ai/tap/rocm-runtime",
    "HOMEBREW_ROCM_PATH",
    "hipcc",
    "CMAKE_HIP_ARCHITECTURES",
    "GGML_HIP=ON",
    "ROCM_PATH",
)
CUDA_MARKERS = (
    "heretek-ai/tap/cuda-runtime",
    "HOMEBREW_CUDA_PATH",
    "nvcc",
    "CMAKE_CUDA_ARCHITECTURES",
    "CUDAToolkit_ROOT",
)
# Linux-only formulae that install prebuilt ROCm artifacts and therefore have
# no ROCm SDK markers in their source. They still belong to the trusted
# self-hosted ROCm bottle/validation job.
PREBUILT_ROCM_FORMULAE = frozenset({"hipfire", "zinc"})
# Formulae that contain both backend markers but build CUDA by default.
CUDA_DEFAULT_FORMULAE = frozenset()
# Runtime-only formula that downloads prebuilt CUDA libraries and needs no
# toolkit, so it can be bottled on ordinary hosted Linux.
HOSTED_LINUX_FORMULAE = frozenset({"cuda-runtime"})
# Formulae whose ROCm markers are scoped to their Linux build but that still
# publish a macOS artifact. The source-text marker scan cannot see that scoping,
# so list them explicitly to keep their macOS bottle build.
ROCM_LINUX_MACOS_FORMULAE = frozenset({"stable-diffusion-cpp"})


def git_changed_formulae(base: str, head: str) -> list[str]:
    """Return formula names touched between *base* and *head*."""
    try:
        output = subprocess.check_output(
            ["git", "diff", "--name-only", f"{base}...{head}", "--", "Formula/"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except subprocess.CalledProcessError:
        output = subprocess.check_output(
            ["git", "diff", "--name-only", base, head, "--", "Formula/"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    names = []
    for line in output.splitlines():
        path = Path(line)
        if path.parent != FORMULA_DIR or path.suffix != ".rb":
            continue
        # Deleted formulae appear in the diff but cannot be read or built.
        if (FORMULA_DIR / path.name).is_file():
            names.append(path.stem)
    return sorted(set(names))


def all_formulae() -> list[str]:
    return sorted(path.stem for path in FORMULA_DIR.glob("*.rb"))


def read_formula(name: str) -> str:
    return (FORMULA_DIR / f"{name}.rb").read_text(encoding="utf-8")


def is_linux_only(source: str) -> bool:
    """Best-effort check for a formula that cannot build on macOS."""
    if "OS.mac?" in source or "on_macos do" in source:
        return False
    return re.search(r"^\s*depends_on :linux\b", source, re.MULTILINE) is not None


def is_macos_only(source: str) -> bool:
    """Best-effort check for a formula that cannot build on Linux.

    Only an unconditional macOS requirement makes a formula macOS-only.
    A bare ``on_macos`` block is not enough: portable formulae use those
    blocks for macOS-only dependencies while keeping a shared Linux URL.
    """
    if (
        "OS.linux?" in source
        or "on_linux do" in source
        or re.search(r"^\s*depends_on :linux\b", source, re.MULTILINE)
    ):
        return False
    return (
        re.search(r"^\s*depends_on\s+(?::macos\b|macos\s*:)", source, re.MULTILINE)
        is not None
    )


def is_rocm(source: str) -> bool:
    return any(marker in source for marker in ROCM_MARKERS)


def is_cuda(source: str) -> bool:
    return any(marker in source for marker in CUDA_MARKERS)


def has_x86_64_linux_bottle(name: str) -> bool:
    """Return True when Formula/<name>.rb declares an x86_64_linux bottle."""
    path = FORMULA_DIR / f"{name}.rb"
    if not path.is_file():
        return False
    source = path.read_text(encoding="utf-8")
    return (
        re.search(
            r"^\s*bottle\s+do\b.*?\bx86_64_linux\s*:.*?^\s*end\b",
            source,
            re.MULTILINE | re.DOTALL,
        )
        is not None
    )


def classify(
    names: list[str],
    runner: str,
    *,
    skip_bottled_runtime: bool = False,
) -> list[str]:
    selected = []
    for name in names:
        if not (FORMULA_DIR / f"{name}.rb").is_file():
            continue

        source = read_formula(name)
        rocm = is_rocm(source)
        cuda = is_cuda(source)
        prebuilt_rocm = name in PREBUILT_ROCM_FORMULAE
        cuda_default = name in CUDA_DEFAULT_FORMULAE
        macos_only = is_macos_only(source)
        if runner in ("hosted-rocm", "stx-halo"):
            keep = (rocm or prebuilt_rocm) and not cuda_default and not macos_only
        elif runner == "hosted-cuda":
            keep = not macos_only and (
                cuda_default
                or (
                    cuda
                    and not rocm
                    and not prebuilt_rocm
                    and name not in HOSTED_LINUX_FORMULAE
                )
            )
        elif runner == "hosted-macos":
            keep = (
                not is_linux_only(source)
                and (not rocm or name in ROCM_LINUX_MACOS_FORMULAE)
                and not cuda
                and not prebuilt_rocm
            )
        elif runner == "hosted-linux":
            keep = not macos_only and (
                name in HOSTED_LINUX_FORMULAE
                or (not rocm and not cuda and not prebuilt_rocm)
            )
        else:
            raise SystemExit(f"unknown runner class: {runner}")
        if keep:
            selected.append(name)

    runtime = {
        "hosted-cuda": "cuda-runtime",
        "hosted-rocm": "rocm-runtime",
        "stx-halo": "rocm-runtime",
    }.get(runner)
    if runtime and any(
        f"heretek-ai/tap/{runtime}" in read_formula(name) for name in selected
    ):
        if not (
            skip_bottled_runtime
            and runtime not in names
            and has_x86_64_linux_bottle(runtime)
        ):
            selected = [runtime] + [name for name in selected if name != runtime]
    return selected


def load_pins() -> dict:
    pins_path = Path(".github/upstream-pins.json")
    if not pins_path.is_file():
        return {}
    try:
        return json.loads(pins_path.read_text(encoding="utf-8"))
    except Exception:
        return {}


def default_variant_for_runner(name: str, runner: str, pins: dict) -> str:
    pkg = pins.get("packages", {}).get(name, {})
    variants = pkg.get("variants", {})
    preferred_backends = {
        "hosted-rocm": ("rocm",),
        "stx-halo": ("rocm",),
        "hosted-cuda": ("cuda",),
        "hosted-macos": ("metal", "cpu"),
        "hosted-linux": ("vulkan", "cpu", "cuda"),
    }.get(runner, ("cpu",))
    for backend in preferred_backends:
        v = variants.get(backend)
        if isinstance(v, dict) and v.get("status") == "enabled":
            return backend
    for vname, v in variants.items():
        if isinstance(v, dict) and v.get("status") == "enabled" and v.get("default"):
            return vname
    return preferred_backends[0]


def build_matrix_entries(names: list[str], runner: str) -> list[dict]:
    pins = load_pins()
    packages = pins.get("packages", {})
    default_timeout = {
        "hosted-rocm": 90,
        "stx-halo": 90,
        "hosted-cuda": 90,
        "hosted-linux": 45,
        "hosted-macos": 45,
    }.get(runner, 60)
    entries = []
    for name in names:
        pkg = packages.get(name, {})
        timeout = int(pkg.get("timeout_minutes") or default_timeout)
        entries.append(
            {
                "formula": name,
                "timeout_minutes": timeout,
                "variant": default_variant_for_runner(name, runner, pins),
            }
        )
    return entries


def emit(names: list[str], fmt: str = "csv", runner: str = "") -> None:
    if fmt == "matrix":
        value = json.dumps(build_matrix_entries(names, runner))
    elif fmt == "json":
        value = json.dumps(names)
    else:
        value = ",".join(names)
    print(value)
    github_output = os.environ.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as handle:
            handle.write(f"formulae={value}\n")
            handle.write(f"non_empty={'true' if names else 'false'}\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--runner",
        required=True,
        choices=[
            "hosted-linux",
            "hosted-macos",
            "hosted-cuda",
            "hosted-rocm",
            "stx-halo",
        ],
    )
    parser.add_argument("--base", help="Base revision for the diff")
    parser.add_argument("--head", default="HEAD", help="Head revision (default: HEAD)")
    parser.add_argument("--formulae", help="Explicit comma-separated formula list")
    parser.add_argument("--all", action="store_true", help="Classify every formula")
    parser.add_argument(
        "--exclude-runtime",
        action="store_true",
        help="Omit rocm-runtime/cuda-runtime from the emitted list",
    )
    parser.add_argument(
        "--skip-bottled-runtime",
        action="store_true",
        help="Do not auto-prepend an unchanged runtime that already has an x86_64_linux bottle",
    )
    parser.add_argument(
        "--format",
        choices=["csv", "json", "matrix"],
        default="csv",
        help="Output format (default: csv)",
    )
    args = parser.parse_args()

    if args.formulae:
        names = sorted(
            {name.strip() for name in args.formulae.split(",") if name.strip()}
        )
    elif args.all:
        names = all_formulae()
    else:
        if not args.base:
            parser.error("--base is required unless --all or --formulae is used")
        names = git_changed_formulae(args.base, args.head)

    selected = classify(
        names, args.runner, skip_bottled_runtime=args.skip_bottled_runtime
    )
    if args.exclude_runtime:
        selected = [n for n in selected if n not in ("rocm-runtime", "cuda-runtime")]
    emit(selected, fmt=args.format, runner=args.runner)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
