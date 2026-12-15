import json
import os
import subprocess
import sys
from pathlib import Path

SCRIPT_PATH = (
    Path(__file__).resolve().parent.parent
    / ".github"
    / "scripts"
    / "validate_bottle.py"
)
SPECS_PATH = (
    Path(__file__).resolve().parent.parent / ".github" / "validation-specs.json"
)


def test_validate_bottle_success(tmp_path):
    # Create mock keg
    keg = tmp_path / "keg"
    bin_dir = keg / "bin"
    bin_dir.mkdir(parents=True)

    dummy_bin = bin_dir / "gufo"
    dummy_bin.write_text(
        "#!/usr/bin/env bash\necho 'gufo version 0.28.1'\necho 'No device found (hipErrorNoDevice)'\n",
        encoding="utf-8",
    )
    dummy_bin.chmod(0o755)

    out_file = tmp_path / "proof.json"
    cmd = [
        sys.executable,
        str(SCRIPT_PATH),
        "--keg",
        str(keg),
        "--formula",
        "gufo",
        "--variant",
        "rocm",
        "--spec",
        str(SPECS_PATH),
        "--tiers",
        "1,2",
        "--hardware",
        "absent",
        "--out",
        str(out_file),
    ]
    res = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert res.returncode == 0, f"validate_bottle failed: {res.stderr}"

    assert out_file.is_file()
    data = json.loads(out_file.read_text(encoding="utf-8"))
    assert data["formula"] == "gufo"
    assert data["variant"] == "rocm"
    assert "proof_sha256" in data
    assert len(data["proof_sha256"]) == 64
    assert data["overall_status"] in ("PASSED", "PASSED_HW_ABSENT")


def test_validate_bottle_crash_fails(tmp_path):
    keg = tmp_path / "keg"
    bin_dir = keg / "bin"
    bin_dir.mkdir(parents=True)

    # Crashing binary with exit code 139 (SIGSEGV)
    crash_bin = bin_dir / "gufo"
    crash_bin.write_text("#!/usr/bin/env bash\nexit 139\n", encoding="utf-8")
    crash_bin.chmod(0o755)

    out_file = tmp_path / "proof.json"
    cmd = [
        sys.executable,
        str(SCRIPT_PATH),
        "--keg",
        str(keg),
        "--formula",
        "gufo",
        "--variant",
        "rocm",
        "--spec",
        str(SPECS_PATH),
        "--tiers",
        "2",
        "--hardware",
        "absent",
        "--out",
        str(out_file),
    ]
    res = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert res.returncode != 0
    data = json.loads(out_file.read_text(encoding="utf-8"))
    assert data["overall_status"] == "FAILED"


def test_kyojin_uninitialized_hardware_is_skipped(tmp_path):
    keg = tmp_path / "keg"
    bin_dir = keg / "bin"
    bin_dir.mkdir(parents=True)
    probe = bin_dir / "kyojin-serve"
    probe.write_text(
        "#!/bin/sh\n"
        "echo 'ROCm device node present (/dev/kfd); runtime not initialized'\n",
        encoding="utf-8",
    )
    probe.chmod(0o755)
    out_file = tmp_path / "proof.json"
    cmd = [
        sys.executable,
        str(SCRIPT_PATH),
        "--keg",
        str(keg),
        "--formula",
        "kyojin",
        "--variant",
        "rocm",
        "--spec",
        str(SPECS_PATH),
        "--tiers",
        "2",
        "--hardware",
        "present",
        "--out",
        str(out_file),
    ]
    res = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert res.returncode == 0, res.stderr
    data = json.loads(out_file.read_text(encoding="utf-8"))
    assert data["tiers"]["tier2_device"]["status"] == "SKIPPED"


def test_kyojin_healthy_device_output_passes(tmp_path):
    keg = tmp_path / "keg"
    bin_dir = keg / "bin"
    bin_dir.mkdir(parents=True)
    probe = bin_dir / "kyojin-serve"
    probe.write_text(
        "#!/bin/sh\necho 'torch 2.12.0a0 hip 7.13.0'\necho '[0] AMD Radeon / gfx1201'\n",
        encoding="utf-8",
    )
    probe.chmod(0o755)
    out_file = tmp_path / "proof.json"
    cmd = [
        sys.executable,
        str(SCRIPT_PATH),
        "--keg",
        str(keg),
        "--formula",
        "kyojin",
        "--variant",
        "rocm",
        "--spec",
        str(SPECS_PATH),
        "--tiers",
        "2",
        "--hardware",
        "present",
        "--out",
        str(out_file),
    ]
    res = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert res.returncode == 0, res.stderr
    data = json.loads(out_file.read_text(encoding="utf-8"))
    assert data["tiers"]["tier2_device"]["status"] == "PASSED"


def _run_tier2(
    tmp_path, formula, variant, script_body, hardware="absent", binary_name=None
):
    keg = tmp_path / "keg"
    bin_dir = keg / "bin"
    bin_dir.mkdir(parents=True)
    binary = bin_dir / (binary_name or formula)
    binary.write_text(script_body, encoding="utf-8")
    binary.chmod(0o755)
    out_file = tmp_path / "proof.json"
    cmd = [
        sys.executable,
        str(SCRIPT_PATH),
        "--keg",
        str(keg),
        "--formula",
        formula,
        "--variant",
        variant,
        "--spec",
        str(SPECS_PATH),
        "--tiers",
        "2",
        "--hardware",
        hardware,
        "--out",
        str(out_file),
    ]
    res = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    return res, json.loads(out_file.read_text(encoding="utf-8"))


def test_hickory_malformed_config_fails_hw_absent(tmp_path):
    # OLJ: a failed --validate (missing/malformed named.toml) prints an
    # "Error: ..." line and exits 1; it must FAIL tier 2 hardware-absent,
    # never PASSED_HW_ABSENT via a broad error/hickory-dns regex match.
    res, data = _run_tier2(
        tmp_path,
        "hickory-dns",
        "cpu",
        "#!/bin/sh\n"
        "echo 'Error: failed to read config file: No such file or directory' >&2\n"
        "exit 1\n",
    )
    assert res.returncode != 0
    assert data["overall_status"] == "FAILED"
    assert data["tiers"]["tier2_device"]["status"] == "FAILED"


def test_hickory_valid_config_passes_hw_absent(tmp_path):
    res, data = _run_tier2(
        tmp_path,
        "hickory-dns",
        "cpu",
        "#!/bin/sh\necho 'configuration files are validated'\nexit 0\n",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "PASSED_HW_ABSENT"


def test_hickory_version_banner_nonzero_fails_hw_absent(tmp_path):
    # The "hickory dns" alternative must not rescue a nonzero exit whose
    # output merely mentions the product banner.
    res, data = _run_tier2(
        tmp_path,
        "hickory-dns",
        "cpu",
        "#!/bin/sh\necho 'Hickory DNS named server 0.26.4'\nexit 1\n",
    )
    assert res.returncode != 0
    assert data["tiers"]["tier2_device"]["status"] == "FAILED"


def test_gufo_error_nonzero_fails_hw_absent(tmp_path):
    # Same OLJ hardening on an untouched spec: a bare "error" match in
    # no_device_ok_regex must not pass a nonzero exit.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\necho 'error: some unrelated failure' >&2\nexit 1\n",
    )
    assert res.returncode != 0
    assert data["tiers"]["tier2_device"]["status"] == "FAILED"


def test_gufo_no_device_nonzero_still_passes_hw_absent(tmp_path):
    # Genuine no-HIP-device output with a nonzero exit is the designed
    # hardware-absent outcome and must keep passing.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\necho 'No device found (hipErrorNoDevice)'\nexit 1\n",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "PASSED_HW_ABSENT"


def test_gufo_probe_passes_hw_absent(tmp_path):
    # Upstream `gufo probe` (src/cli/dispatch) is the device smoke command:
    # it prints the banner and "Hello, Strix Halo!", then reports the absent
    # HIP device and exits 0. The spec's former device_cmd `gufo info` is not
    # a subcommand at all: dispatch prints the banner, then an
    # unrecognized-subcommand error with exit 2, which the banner's
    # gfx1151/Strix Halo text must not rescue hardware-absent.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\n"
        "echo 'gufo banner: AMD RDNA 3.5 APU (gfx1151 Strix Halo)'\n"
        'if [ "$1" = "probe" ]; then\n'
        "  echo 'Hello, Strix Halo!'\n"
        "  echo 'No HIP device found - is kfd loaded / device in render group?'\n"
        "  exit 0\n"
        "fi\n"
        "echo \"error: unrecognized subcommand '$1'\" >&2\n"
        "exit 2\n",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "PASSED_HW_ABSENT"


def _maya_help_script():
    # Upstream `maya` (src/program/generate.cpp) handles --help/-h before any
    # device discovery (usage(); return 0) and rejects --info/--version as
    # "unknown argument" with exit 2. The usage text mentions
    # --expert-cache-device1, CUDA1 and M3.1, so it must never count as
    # device-discovery evidence for any variant. Upstream offers no
    # standalone device-probe flag on bin/maya, so tier 2 is SKIPPED (no
    # device_cmd in the spec); --help remains the startup smoke check via
    # the spec's help_cmd and the formula test.
    return (
        "#!/bin/sh\n"
        'if [ "$1" = "--help" ] || [ "$1" = "-h" ]; then\n'
        "  echo 'usage: maya [options] --expert-cache-device1 N (CUDA1, M3.1)'\n"
        "  exit 0\n"
        "fi\n"
        'echo "unknown argument: $1" >&2\n'
        "exit 2\n"
    )


def test_gufo_unknown_subcommand_nonzero_fails_hw_absent(tmp_path):
    # A nonzero exit (e.g. the unrecognized-subcommand path) must FAIL
    # hardware-absent even though the banner text mentions gfx1151.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\n"
        "echo 'gufo banner: AMD RDNA 3.5 APU (gfx1151 Strix Halo)'\n"
        "echo \"error: unrecognized subcommand 'info'\" >&2\n"
        "exit 2\n",
    )
    assert res.returncode != 0
    assert data["overall_status"] == "FAILED"
    assert data["tiers"]["tier2_device"]["status"] == "FAILED"


def test_project_maya_tier2_skipped_hw_present(tmp_path):
    # With --hardware present, the --help banner must not report PASSED
    # without discovering an accelerator: tier 2 is SKIPPED, not PASSED.
    res, data = _run_tier2(
        tmp_path,
        "project-maya",
        "rocm",
        _maya_help_script(),
        hardware="present",
        binary_name="maya",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "SKIPPED"
    assert data["overall_status"] != "FAILED"


def test_gufo_probe_greeting_only_fails_hw_present(tmp_path):
    # Upstream RunProbe (src/cli/diagnose/diagnose.cpp) prints the banner,
    # "Hello, Strix Halo!" and "OK" and returns 0 even when HIP device
    # discovery fails gracefully (GUFO_REQUIRE_* unset: "SKIP: HIP device
    # discovery failed"). Hardware-present validation must require actual
    # device-enumeration output, not the greeting/banner.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\n"
        'if [ "$1" = "probe" ]; then\n'
        "  echo 'gufo banner: AMD RDNA 3.5 APU (gfx1151 Strix Halo)'\n"
        "  echo 'Hello, Strix Halo!'\n"
        "  echo 'ROCm version: 7.0.0'\n"
        "  echo 'HIP error on hipGetDeviceCount: hipErrorNoDevice' >&2\n"
        "  echo 'SKIP: HIP device discovery failed'\n"
        "  echo 'OK'\n"
        "  exit 0\n"
        "fi\n"
        "exit 2\n",
        hardware="present",
    )
    assert res.returncode != 0, res.stderr
    assert data["overall_status"] == "FAILED"
    assert data["tiers"]["tier2_device"]["status"] == "FAILED"


def test_gufo_probe_enumeration_passes_hw_present(tmp_path):
    # Actual enumeration from RunProbe/CheckGpu: a positive HIP device
    # count followed by per-device lines. This must PASS hardware-present.
    res, data = _run_tier2(
        tmp_path,
        "gufo",
        "rocm",
        "#!/bin/sh\n"
        'if [ "$1" = "probe" ]; then\n'
        "  echo 'Hello, Strix Halo!'\n"
        "  echo 'ROCm version: 7.0.0'\n"
        "  echo 'HIP device count: 1'\n"
        "  echo 'device[0]: AMD Radeon(TM) 8060S Graphics'\n"
        "  echo '  arch:        gfx1151'\n"
        "  echo 'OK'\n"
        "  exit 0\n"
        "fi\n"
        "exit 2\n",
        hardware="present",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "PASSED"


def test_project_maya_tier2_skipped_hw_absent(tmp_path):
    # Hardware-absent CI previously counted the same --help exit 0 as
    # PASSED_HW_ABSENT device evidence; it is now honestly SKIPPED.
    res, data = _run_tier2(
        tmp_path,
        "project-maya",
        "rocm",
        _maya_help_script(),
        hardware="absent",
        binary_name="maya",
    )
    assert res.returncode == 0, res.stderr
    assert data["tiers"]["tier2_device"]["status"] == "SKIPPED"
    assert data["overall_status"] != "FAILED"
