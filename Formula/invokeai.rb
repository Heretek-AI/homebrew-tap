class Invokeai < Formula
  desc "Creative engine for image and video generation (InvokeAI)"
  homepage "https://github.com/invoke-ai/InvokeAI"
  url "https://github.com/invoke-ai/InvokeAI/archive/refs/tags/v7.0.0.tar.gz"
  sha256 "28a30e4e4683bc8b6d01d2f56efa75a02d88e112384ef12d941943b156889133"
  license "Apache-2.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Invoke (invoke-ai/InvokeAI, upstream 7.0.0) is a Python 3.12 FastAPI
  # backend with a prebuilt React WebUI (webv2 plus the legacy webv1
  # fallback). Upstream publishes no binary release assets; its canonical
  # distributions are the Invoke launcher AppImage and the Docker image
  # built from docker/Dockerfile, and its documented manual install runs
  # `uv pip install invokeai==<version> --torch-backend=<cpu|cu130|xpu|...>`
  # followed by `invokeai-web --root <dir>`. The PyPI wheel bundles both
  # built frontends and all application Python sources (verified 7.0.0:
  # invokeai/frontend/webv1/dist and webv2/dist are inside
  # https://files.pythonhosted.org/packages/ca/ad/a4d904a37f4729238f8d2cb262cff738a64c26066a1844a9eb31a317380a/invokeai-7.0.0-py3-none-any.whl,
  # sha256 55904cd598998bff7187054c3c4b4885bf1dead83f1446f5d82ac084d14de92c;
  # Homebrew audit rejects a PyPI `resource` carrying the same name as this
  # formula, so the bootstrap installs the exact `invokeai==<version>` PyPI
  # distribution itself rather than repacking a keg resource).
  # This formula mirrors the manual install as a text-only script keg:
  #   * the pinned upstream v7.0.0 source tarball supplies the Apache-2.0
  #     LICENSE texts and upstream metadata;
  #   * no Python/GPU runtime enters the keg. InvokeAI pulls PyTorch and
  #     its GPU/CPU wheels, which are multi-GB and backend-specific, so the
  #     first runtime-creating invocation creates a Python 3.12 venv under
  #     var/invokeai/<backend>/venv with uv and installs the pinned
  #     `invokeai==<version>` distribution with the selected torch backend
  #     (whishper/kyojin text-keg boundary; `brew linkage` never scans
  #     torch).
  #
  # Default backend is CPU (`--torch-backend=cpu` on uv 0.12.x); an
  # operator may select cu130 (NVIDIA driver supplied by the host), xpu or
  # rocm7.2 by exporting INVOKEAI_TORCH_BACKEND before first setup (or on
  # the service env file). Upstream's ROCm 10 path uses target-specific
  # AMD index kernel packages rather than `--torch-backend`, so this tap
  # does not automate it; use the upstream Docker image or manual uv
  # commands for gfx-target ROCm 10 builds. No GPU driver or device
  # passthrough is bundled.
  #
  # Data lives under var/invokeai/data (INVOKEAI_ROOT): invokeai.yaml,
  # invokeai.db (SQLite; upstream default, no external database needed),
  # models/, outputs/, configs/, custom_nodes/ and the HuggingFace cache.
  # An external MySQL 8.4+/MariaDB is optional (upstream `mysql` extra,
  # not installed by this formula). Multiuser auth is upstream's default
  # (true): there are no default credentials; the first visitor on the
  # loopback bind creates the administrator account.
  depends_on arch: :x86_64
  depends_on :linux
  depends_on "python@3.12"
  depends_on "uv"

  def variant_key
    "cpu"
  end

  def wheel_file
    "invokeai-#{version}-py3-none-any.whl"
  end

  def package_spec
    "invokeai==#{version}"
  end

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def uv_bin
    formula_opt_bin("uv")/"uv"
  end

  def install
    var_root = var/"invokeai"

    # Keep the upstream license texts (root Apache-2.0 plus the bundled
    # model-component licenses) in the keg for auditability.
    (pkgshare/"licenses").mkpath
    (pkgshare/"licenses").install Dir["LICENSE*"]

    runtime_id = Digest::SHA256.hexdigest(
      [version.to_s, variant_key, package_spec, python_bin.to_s, uv_bin.to_s,
       var_root.to_s].join("\0"),
    )

    (libexec/"invokeai-version").write <<~EOS
      INVOKEAI_VERSION=#{Shellwords.escape(version)}
      INVOKEAI_UPSTREAM_VERSION=#{Shellwords.escape(version)}
      INVOKEAI_RUNTIME_ID=#{Shellwords.escape(runtime_id)}
      INVOKEAI_TORCH_BACKEND_DEFAULT=#{Shellwords.escape(variant_key)}
      INVOKEAI_PACKAGE_SPEC=#{Shellwords.escape(package_spec)}
      INVOKEAI_WHEEL_FILE=#{Shellwords.escape(wheel_file)}
      INVOKEAI_PYTHON=#{Shellwords.escape(python_bin.to_s)}
      INVOKEAI_UV=#{Shellwords.escape(uv_bin.to_s)}
      INVOKEAI_VAR_ROOT="${INVOKEAI_VAR:-#{Shellwords.escape(var_root.to_s)}}"
      if [[ "$INVOKEAI_VAR_ROOT" == /* ]]; then
        INVOKEAI_VAR_ROOT="$(realpath -m -- "$INVOKEAI_VAR_ROOT")"
      fi
      INVOKEAI_DEFAULT_HOST="127.0.0.1"
      INVOKEAI_DEFAULT_PORT="18122"
      INVOKEAI_ALLOW_ROOT=0
    EOS

    (libexec/"invokeai-state-current.py").write <<~ISTATE
      import json
      import sys

      path, runtime_id, backend, formula_version = sys.argv[1:5]
      try:
          data = json.load(open(path, encoding="utf-8"))
      except (OSError, ValueError):
          sys.exit(1)
      valid = (
          isinstance(data, dict)
          and data.get("schema") == 1
          and data.get("runtime_id") == runtime_id
          and data.get("torch_backend") == backend
          and data.get("formula_version") == formula_version
          and data.get("status") == "ready"
      )
      sys.exit(0 if valid else 1)
    ISTATE

    (libexec/"invokeai-common.sh").write <<~'ICOMMON'
      #!/usr/bin/env bash
      # Generated by the invokeai Homebrew formula. Do not edit.
      set -euo pipefail

      # shellcheck disable=SC1091
      source "__LIBEXEC__/invokeai-version"

      INVOKEAI_TORCH_BACKEND="${INVOKEAI_TORCH_BACKEND:-$INVOKEAI_TORCH_BACKEND_DEFAULT}"
      INVOKEAI_STATE="$INVOKEAI_VAR_ROOT/$INVOKEAI_TORCH_BACKEND"
      INVOKEAI_VENV="$INVOKEAI_STATE/venv"
      INVOKEAI_READY="$INVOKEAI_STATE/.ready"

      invokeai_usage() {
        cat <<'USAGE'
      Usage: invokeai [setup [options]]
             invokeai-web [invokeai-web options]
             invokeai-setup [--status|--check|--repair|--reset --yes|--log]

        (no command)      run the InvokeAI web server (alias of invokeai-web)
        invokeai-web      run the upstream invokeai-web entrypoint
        setup             manage the first-run Python 3.12 runtime
        invokeai-setup    create, check, repair or reset that runtime

      The first runtime-creating invocation creates a Python 3.12 venv under
      "${INVOKEAI_VAR:-${HOMEBREW_PREFIX:-/home/linuxbrew/.linuxbrew}/var/invokeai}/<backend>"
      and installs the pinned InvokeAI wheel with its PyTorch dependencies
      (several GB; network access required). `invokeai --help`, `--version`
      and `invokeai-setup --status` skip setup. The torch backend defaults to
      cpu and can be selected with INVOKEAI_TORCH_BACKEND (cpu, cu130, xpu,
      rocm7.2). The server binds INVOKEAI_HOST/INVOKEAI_PORT (defaults
      127.0.0.1 and 18122; upstream default 127.0.0.1:9090, Docker
      0.0.0.0:9090) and stores data under INVOKEAI_ROOT (default
      var/invokeai/data). Models are not bundled; install them from the UI
      into the data root. Multiuser auth is on by default: the first visitor
      creates the administrator account. Front public deployments with a
      TLS reverse proxy.
      USAGE
      }

      invokeai_validate_backend() {
        case "$INVOKEAI_TORCH_BACKEND" in
          cpu | cu130 | xpu | rocm7.2) ;;
          *)
            printf 'invokeai: unsupported INVOKEAI_TORCH_BACKEND=%s (supported: cpu, cu130, xpu, rocm7.2)\n' \
              "$INVOKEAI_TORCH_BACKEND" >&2
            return 3
            ;;
        esac
      }

      invokeai_state_is_current() {
        "$INVOKEAI_PYTHON" "__LIBEXEC__/invokeai-state-current.py" \
          "$INVOKEAI_STATE/state.json" "$INVOKEAI_RUNTIME_ID" \
          "$INVOKEAI_TORCH_BACKEND" "$INVOKEAI_VERSION"
      }

      invokeai_is_ready() {
        [[ -f "$INVOKEAI_STATE/state.json" && -f "$INVOKEAI_READY" ]] || return 1
        invokeai_state_is_current || return 1
        [[ -x "$INVOKEAI_VENV/bin/invokeai-web" ]] || return 1
        [[ "$(cat "$INVOKEAI_READY" 2>/dev/null || true)" == "$INVOKEAI_RUNTIME_ID" ]]
      }

      invokeai_lock_shared() {
        mkdir -p "$INVOKEAI_VAR_ROOT" || return $?
        exec 9>"$INVOKEAI_VAR_ROOT/.$INVOKEAI_TORCH_BACKEND.lock" || return $?
        flock -s 9 || return $?
      }

      invokeai_ensure_runtime() {
        if invokeai_is_ready; then
          return 0
        fi
        if [[ "${INVOKEAI_NO_BOOTSTRAP:-0}" == "1" ]]; then
          printf 'invokeai: runtime not initialized. Run: invokeai-setup\n' >&2
          return 2
        fi
        local rc log="$INVOKEAI_STATE/setup.log"
        set +e
        if [[ -t 1 ]]; then
          "__LIBEXEC__/invokeai-bootstrap" --backend "$INVOKEAI_TORCH_BACKEND"
          rc=$?
        else
          "__LIBEXEC__/invokeai-bootstrap" --backend "$INVOKEAI_TORCH_BACKEND" >/dev/null 2>&1
          rc=$?
        fi
        set -e
        if (( rc != 0 )); then
          printf 'invokeai: first-run setup failed (exit %d); log: %s\n' "$rc" "$log" >&2
          if [[ -f "$log" ]]; then
            tail -n 40 "$log" >&2 || true
          fi
          return "$rc"
        fi
      }

      invokeai_ensure_runtime_and_lock() {
        invokeai_validate_backend || return $?
        local _attempt
        for _attempt in 1 2 3; do
          invokeai_ensure_runtime || return $?
          invokeai_lock_shared || return $?
          if invokeai_is_ready; then
            return 0
          fi
          exec 9>&-
          printf 'invokeai: runtime changed while waiting for its lock; retrying setup\n' >&2
          if [[ "${INVOKEAI_NO_BOOTSTRAP:-0}" == "1" ]]; then
            printf 'invokeai: runtime not initialized. Run: invokeai-setup\n' >&2
            return 2
          fi
        done
        printf 'invokeai: runtime did not stabilize after setup retries\n' >&2
        return 2
      }

      invokeai_host_valid() {
        local host="$1" o1 o2 o3 o4 octet
        case "$host" in
          0.0.0.0 | localhost)
            return 0
            ;;
          *)
            # Anything else falls through to the dotted-quad IPv4 check below.
            ;;
        esac
        if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
          o1="${BASH_REMATCH[1]}"
          o2="${BASH_REMATCH[2]}"
          o3="${BASH_REMATCH[3]}"
          o4="${BASH_REMATCH[4]}"
          for octet in "$o1" "$o2" "$o3" "$o4"; do
            if ((10#$octet > 255)); then
              return 1
            fi
          done
          return 0
        fi
        return 1
      }

      invokeai_export_env() {
        local _host _port
        export INVOKEAI_ROOT="${INVOKEAI_ROOT:-$INVOKEAI_VAR_ROOT/data}"
        _host="${INVOKEAI_HOST:-$INVOKEAI_DEFAULT_HOST}"
        _port="${INVOKEAI_PORT:-$INVOKEAI_DEFAULT_PORT}"
        if ! invokeai_host_valid "$_host"; then
          printf 'invokeai: invalid INVOKEAI_HOST=%s (expected 127.0.0.1, localhost, 0.0.0.0 or an IPv4 address)\n' "$_host" >&2
          exit 2
        fi
        case "$_port" in
          '' | *[!0-9]*)
            printf 'invokeai: invalid INVOKEAI_PORT=%s (expected 1-65535)\n' "$_port" >&2
            exit 2
            ;;
          *)
            if ((10#$_port < 1 || 10#$_port > 65535)); then
              printf 'invokeai: invalid INVOKEAI_PORT=%s (expected 1-65535)\n' "$_port" >&2
              exit 2
            fi
            ;;
        esac
        export INVOKEAI_HOST="$_host"
        export INVOKEAI_PORT="$_port"
        mkdir -p "$INVOKEAI_ROOT"
        export HF_HOME="${HF_HOME:-$INVOKEAI_ROOT/.cache/huggingface}"
        export MPLCONFIGDIR="${MPLCONFIGDIR:-$INVOKEAI_ROOT/.matplotlib}"
        export PYTHONUNBUFFERED=1
      }
    ICOMMON

    (libexec/"invokeai-bootstrap").write <<~'IBOOT'
      #!/usr/bin/env bash
      # Generated by the invokeai Homebrew formula. Do not edit.
      set -Eeuo pipefail

      # shellcheck disable=SC1091
      source "__LIBEXEC__/invokeai-version"

      STATUS=0 JSON=0 CHECK=0 REPAIR=0 RESET=0 YES=0 LOGONLY=0 QUIET=0
      BACKEND="${INVOKEAI_TORCH_BACKEND:-$INVOKEAI_TORCH_BACKEND_DEFAULT}"

      usage() {
        cat <<'USAGE'
      Usage: invokeai-setup [options]

        (no options)   create or update the first-run runtime
        --status       print runtime status (read-only)
        --json         machine-readable output for --status
        --check        verify the runtime imports invokeai and torch
        --repair       force a full runtime repair (reinstall the venv)
        --reset --yes  delete this backend's managed runtime directory
        --log          print the setup log
        --backend NAME select the torch backend (default: cpu; supported:
                       cpu, cu130, xpu, rocm7.2)

      Environment: INVOKEAI_VAR, INVOKEAI_TORCH_BACKEND,
      INVOKEAI_NO_BOOTSTRAP, INVOKEAI_SKIP_DISK_CHECK.
      USAGE
      }

      while (($#)); do
        case "$1" in
          --backend | --variant) BACKEND="${2:?--backend needs a value}"; shift 2 ;;
          --status) STATUS=1; shift ;;
          --json) JSON=1; shift ;;
          --check) CHECK=1; shift ;;
          --repair) REPAIR=1; shift ;;
          --reset) RESET=1; shift ;;
          --yes | -y) YES=1; shift ;;
          --log) LOGONLY=1; shift ;;
          --quiet) QUIET=1; shift ;;
          -h | --help) usage; exit 0 ;;
          *) printf 'invokeai-setup: unknown option: %s\n' "$1" >&2; exit 2 ;;
        esac
      done

      case "$BACKEND" in
        cpu | cu130 | xpu | rocm7.2) ;;
        *) printf 'invokeai-setup: unsupported backend: %s (supported: cpu, cu130, xpu, rocm7.2)\n' "$BACKEND" >&2; exit 2 ;;
      esac
      if [[ "$INVOKEAI_VAR_ROOT" != /* ]]; then
        printf 'invokeai-setup: refusing non-absolute runtime root: %s\n' "$INVOKEAI_VAR_ROOT" >&2
        exit 1
      fi
      case "$INVOKEAI_VAR_ROOT" in
        / | "$HOME" | /home | /root | /usr | /etc | /var | /tmp)
          printf 'invokeai-setup: refusing unsafe runtime root: %s\n' "$INVOKEAI_VAR_ROOT" >&2
          exit 1
          ;;
      esac

      STATE="$INVOKEAI_VAR_ROOT/$BACKEND"
      if [[ "$(dirname -- "$STATE")" != "$INVOKEAI_VAR_ROOT" ]]; then
        printf 'invokeai-setup: refusing non-immediate runtime path: %s\n' "$STATE" >&2
        exit 1
      fi
      VENV="$STATE/venv"
      STATE_JSON="$STATE/state.json"
      READY="$STATE/.ready"
      MANAGED="$STATE/.managed"
      LOG="$STATE/setup.log"
      LOCK="$INVOKEAI_VAR_ROOT/.$BACKEND.lock"

      state_is_current() {
        "$INVOKEAI_PYTHON" "__LIBEXEC__/invokeai-state-current.py" \
          "$STATE_JSON" "$INVOKEAI_RUNTIME_ID" "$BACKEND" "$INVOKEAI_VERSION"
      }

      is_ready() {
        [[ -f "$STATE_JSON" && -f "$READY" ]] || return 1
        state_is_current || return 1
        [[ -x "$VENV/bin/invokeai-web" ]] || return 1
        [[ "$(cat "$READY" 2>/dev/null || true)" == "$INVOKEAI_RUNTIME_ID" ]]
      }

      run_runtime_check() {
        "$VENV/bin/python" -c 'import invokeai, torch; from importlib.metadata import version; print("invokeai", version("InvokeAI"), "torch", torch.__version__)'
      }

      state_metadata_valid() {
        "$INVOKEAI_PYTHON" - "$STATE_JSON" "$BACKEND" <<'PY'
      import json, sys
      try:
          data = json.load(open(sys.argv[1], encoding="utf-8"))
      except (OSError, ValueError):
          sys.exit(1)
      valid = (
          isinstance(data, dict)
          and data.get("schema") == 1
          and data.get("torch_backend") == sys.argv[2]
          and isinstance(data.get("formula_version"), str)
          and bool(data["formula_version"])
          and data.get("status") in {"ready", "failed"}
      )
      sys.exit(0 if valid else 1)
      PY
      }

      emit_status() {
        local ready=false status="absent"
        if [[ -f "$STATE_JSON" ]]; then
          status="$("$INVOKEAI_PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("status","unknown"))' "$STATE_JSON" 2>/dev/null || echo unknown)"
        fi
        if is_ready; then
          ready=true
        fi
        if (( JSON )); then
          "$INVOKEAI_PYTHON" - "$BACKEND" "$ready" "$status" "$STATE" "$INVOKEAI_VERSION" <<'PY'
      import json, sys
      variant, ready, status, state, version = sys.argv[1:]
      print(json.dumps({
          "variant": variant,
          "ready": ready == "true",
          "status": status,
          "state": state,
          "version": version,
      }, separators=(",", ":")))
      PY
        else
          printf 'variant:  %s\nstate:    %s\nstatus:   %s\nready:    %s\nversion:  %s\n' \
            "$BACKEND" "$STATE" "$status" "$ready" "$INVOKEAI_VERSION"
        fi
      }

      write_state() {
        local status="$1" step="${2:-}"
        "$INVOKEAI_PYTHON" - "$STATE_JSON.tmp" "$BACKEND" "$INVOKEAI_VERSION" \
          "$INVOKEAI_RUNTIME_ID" "$status" "$step" <<'PY'
      import json, sys
      (path, backend, version, runtime_id, status, step) = sys.argv[1:]
      json.dump({
          "schema": 1,
          "formula_version": version,
          "runtime_id": runtime_id,
          "torch_backend": backend,
          "status": status,
          "step": step,
      }, open(path, "w", encoding="utf-8"), indent=2)
      open(path, "a", encoding="utf-8").write("\n")
      PY
        mv -f "$STATE_JSON.tmp" "$STATE_JSON"
      }

      stage() {
        (( QUIET )) || printf '[invokeai %s/3] %s\n' "$1" "$2"
      }

      # Read-only commands must not create a single file.
      if (( STATUS )); then
        emit_status
        exit 0
      fi
      if (( LOGONLY )); then
        if [[ -f "$LOG" ]]; then
          exec tail -n 200 "$LOG"
        fi
        printf 'invokeai-setup: no setup log yet: %s\n' "$LOG"
        exit 0
      fi
      if (( RESET )); then
        if (( ! YES )); then
          printf 'invokeai-setup: --reset requires --yes\n' >&2
          exit 2
        fi
        mkdir -p "$INVOKEAI_VAR_ROOT"
        exec 9>"$LOCK"
        flock 9
        if [[ ! -f "$MANAGED" ]]; then
          if [[ ! -f "$STATE_JSON" ]] || ! state_metadata_valid; then
            printf 'invokeai-setup: no managed runtime at %s\n' "$STATE" >&2
            exit 1
          fi
        fi
        if [[ -f "$STATE_JSON" ]] && ! state_metadata_valid; then
          printf 'invokeai-setup: refusing to reset unmanaged runtime at %s\n' "$STATE" >&2
          exit 1
        fi
        rm -rf -- "$STATE"
        printf 'invokeai-setup: removed %s\n' "$STATE"
        exit 0
      fi

      if [[ $EUID -eq 0 && "${INVOKEAI_ALLOW_ROOT:-0}" != "1" ]]; then
        printf 'invokeai-setup: do not run the bootstrap as root (Homebrew keg; the standalone package sets INVOKEAI_ALLOW_ROOT=1 for root/LXC consumers)\n' >&2
        exit 1
      fi

      # Fast path: no network, no writes. --check still verifies the runtime.
      if (( ! REPAIR )) && is_ready; then
        if (( CHECK )); then
          mkdir -p "$INVOKEAI_VAR_ROOT"
          exec 9>"$LOCK"
          flock -s 9
          if is_ready; then
            run_runtime_check
            exit 0
          fi
          exec 9>&-
        else
          exit 0
        fi
      fi

      if (( ! QUIET )); then
        printf 'invokeai-setup: first-run runtime under %s\n' "$STATE"
      fi
      mkdir -p "$INVOKEAI_VAR_ROOT"
      exec 9>"$LOCK"
      if ! flock -n 9; then
        printf 'invokeai-setup: another setup is running; waiting...\n' >&2
        flock 9
      fi

      # A concurrent cold launch may have completed while this one waited.
      if (( ! REPAIR )) && is_ready; then
        if (( CHECK )); then
          run_runtime_check
        fi
        exit 0
      fi

      PRESERVE_READY=0
      if (( REPAIR )) && is_ready; then
        PRESERVE_READY=1
      fi

      mkdir -p "$STATE/cache/uv" "$STATE/tmp"
      exec > >(tee -a "$LOG") 2>&1
      touch "$MANAGED"
      CURRENT_STEP=preflight
      # Read by the EXIT trap; shellcheck cannot see through the single quotes.
      # shellcheck disable=SC2034
      STATE_WRITTEN=0
      fail() {
        printf '[invokeai] ERROR: %s\n' "$*" >&2
        if (( PRESERVE_READY == 0 )); then
          write_state failed "$CURRENT_STEP" 2>/dev/null || true
          # shellcheck disable=SC2034
          STATE_WRITTEN=1
        fi
        printf '[invokeai] log: %s\n' "$LOG" >&2
        exit 1
      }
      # shellcheck disable=SC2154
      trap 'rc=$?; if (( rc != 0 )); then printf "[invokeai] failed at %s (exit %d)\n" "${CURRENT_STEP:-unknown}" "$rc" >&2; if (( STATE_WRITTEN == 0 && PRESERVE_READY == 0 )); then write_state failed "${CURRENT_STEP:-unknown}" 2>/dev/null || true; fi; fi' EXIT

      # Standalone relocation sets these to bare command names (python3.12,
      # uv), resolved from PATH, so command -v (not [[ -x ]]) is correct.
      if ! command -v "$INVOKEAI_PYTHON" >/dev/null 2>&1; then
        fail "python3.12 not found at $INVOKEAI_PYTHON"
      fi
      if ! command -v "$INVOKEAI_UV" >/dev/null 2>&1; then
        fail "uv not found at $INVOKEAI_UV"
      fi
      python_minor="$("$INVOKEAI_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$python_minor" != "3.12" ]]; then
        fail "requires CPython 3.12 (upstream requires-python >=3.12,<3.13; found ${python_minor:-none} at $INVOKEAI_PYTHON)"
      fi
      if [[ ! "$INVOKEAI_PACKAGE_SPEC" =~ ^invokeai==[0-9] ]]; then
        fail "invalid pinned package spec: $INVOKEAI_PACKAGE_SPEC (expected invokeai==<version>)"
      fi
      if [[ "${INVOKEAI_SKIP_DISK_CHECK:-0}" != "1" ]]; then
        avail_kb="$(df -Pk "$INVOKEAI_VAR_ROOT" 2>/dev/null | awk 'NR==2 {print $4}')"
        if [[ -n "$avail_kb" ]] && (( avail_kb < 20971520 )); then
          fail "need at least 20 GiB free under $INVOKEAI_VAR_ROOT (have $((avail_kb / 1048576)) GiB); set INVOKEAI_SKIP_DISK_CHECK=1 to override"
        fi
      fi

      # Preflight passed: invalidate readiness before the first mutation so a
      # failed repair can never leave a stale .ready pointing at a broken venv.
      PRESERVE_READY=0
      rm -f -- "$READY"
      export UV_CACHE_DIR="$STATE/cache/uv"
      export UV_LINK_MODE=copy
      export UV_PYTHON_DOWNLOADS=never
      export UV_NO_PROGRESS=1
      export TMPDIR="$STATE/tmp"

      CURRENT_STEP=venv
      stage 1 "creating Python 3.12 venv (backend $BACKEND)"
      "$INVOKEAI_UV" venv --clear --python "$INVOKEAI_PYTHON" "$VENV"

      CURRENT_STEP=install
      stage 2 "installing pinned $INVOKEAI_PACKAGE_SPEC and torch backend $BACKEND (network)"
      "$INVOKEAI_UV" pip install --python "$VENV/bin/python" \
        --torch-backend="$BACKEND" "$INVOKEAI_PACKAGE_SPEC"

      CURRENT_STEP=verify
      stage 3 "verifying the runtime"
      "$VENV/bin/python" - "$INVOKEAI_VERSION" <<'PY'
      import sys
      from importlib.metadata import version
      import invokeai  # noqa: F401
      import torch

      if version("InvokeAI") != sys.argv[1]:
          raise SystemExit(f"InvokeAI {version('InvokeAI')} != expected {sys.argv[1]}")
      print("invokeai", sys.argv[1], "torch", torch.__version__)
      PY
      [[ -x "$VENV/bin/invokeai-web" ]] || fail "installed wheel did not provide venv/bin/invokeai-web"
      if (( CHECK )); then
        run_runtime_check
      fi

      write_state ready ""
      printf '%s' "$INVOKEAI_RUNTIME_ID" >"$READY"
      rm -rf "$STATE/tmp"
      printf 'invokeai-setup: runtime ready at %s\n' "$STATE"
    IBOOT

    (libexec/"invokeai-setup").write <<~ISETUP
      #!/usr/bin/env bash
      set -euo pipefail
      exec "__LIBEXEC__/invokeai-bootstrap" "$@"
    ISETUP

    (libexec/"invokeai-web").write <<~'IWEB'
      #!/usr/bin/env bash
      set -euo pipefail
      # shellcheck disable=SC1091
      source "__LIBEXEC__/invokeai-common.sh"

      case "${1:-}" in
        -h | --help)
          invokeai_usage
          exit 0
          ;;
        --version)
          invokeai_validate_backend
          printf 'invokeai %s (upstream invoke-ai/InvokeAI %s, %s)\n' \
            "$INVOKEAI_VERSION" "$INVOKEAI_UPSTREAM_VERSION" "$INVOKEAI_TORCH_BACKEND"
          exit 0
          ;;
      esac

      invokeai_ensure_runtime_and_lock
      invokeai_export_env
      exec "$INVOKEAI_VENV/bin/invokeai-web" "$@"
    IWEB

    (libexec/"invokeai").write <<~'IMAIN'
      #!/usr/bin/env bash
      set -euo pipefail
      # shellcheck disable=SC1091
      source "__LIBEXEC__/invokeai-common.sh"

      case "${1:-}" in
        -h | --help)
          invokeai_usage
          exit 0
          ;;
        --version)
          invokeai_validate_backend
          printf 'invokeai %s (upstream invoke-ai/InvokeAI %s, %s)\n' \
            "$INVOKEAI_VERSION" "$INVOKEAI_UPSTREAM_VERSION" "$INVOKEAI_TORCH_BACKEND"
          exit 0
          ;;
        setup)
          shift
          exec "__LIBEXEC__/invokeai-setup" "$@"
          ;;
        web | serve)
          shift
          exec "__LIBEXEC__/invokeai-web" "$@"
          ;;
        "")
          # No command: run the server below.
          ;;
        *)
          printf 'invokeai: unknown command: %s (use invokeai-web for server options, invokeai --help for usage)\n' "$1" >&2
          exit 2
          ;;
      esac

      invokeai_ensure_runtime_and_lock
      invokeai_export_env
      exec "$INVOKEAI_VENV/bin/invokeai-web"
    IMAIN

    %w[invokeai-common.sh invokeai-bootstrap invokeai-setup invokeai-web invokeai]
      .each do |script|
      path = libexec/script
      libexec_shell = libexec.to_s.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace path, "__LIBEXEC__", libexec_shell
      path.chmod 0755
    end

    %w[invokeai invokeai-web invokeai-setup].each do |script|
      bin.install_symlink libexec/script
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          variant_key,
      version:          version.to_s,
      arch:             Hardware::CPU.arch.to_s,
      runtime:          "python+uv",
      bootstrap_schema: 1,
      wheel:            wheel_file,
      wheel_sha256:     "55904cd598998bff7187054c3c4b4885bf1dead83f1446f5d82ac084d14de92c",
      runtime_root:     (var/"invokeai").to_s,
      default_host:     "127.0.0.1",
      default_port:     18122,
    )
  end

  def caveats
    <<~EOS
      Invoke (upstream invoke-ai/InvokeAI #{version}) runs as a text-only
      script keg: the keg holds the launcher scripts and the upstream
      license texts. No Python or PyTorch runtime is baked into the bottle.
      The first runtime-creating invocation creates a Python 3.12 venv
      outside the keg under:
        #{var}/invokeai/<backend>

      The first setup installs the exact `invokeai==#{version}` PyPI
      distribution (wheel sha256
      55904cd598998bff7187054c3c4b4885bf1dead83f1446f5d82ac084d14de92c) plus
      the PyTorch wheel closure for the selected backend (several GB; CPU is
      the default) and requires network access.
      The preflight expects at least 20 GiB free under #{var}/invokeai
      (override with INVOKEAI_SKIP_DISK_CHECK=1). Run it up front:
        invokeai-setup
      Status, import check, full runtime repair and reset:
        invokeai-setup --status
        invokeai-setup --status --json
        invokeai-setup --check
        invokeai-setup --repair
        invokeai-setup --reset --yes

      `invokeai --help`/`--version`, `invokeai-web --help`/`--version` and
      `invokeai-setup --status` skip setup and write no runtime files. The
      first runtime-creating command otherwise runs the bootstrap itself.

      Torch backend: default cpu (`uv pip install --torch-backend=cpu`). An
      operator may select cu130 (NVIDIA driver and device passthrough
      supplied by the host), xpu, or rocm7.2 via INVOKEAI_TORCH_BACKEND
      before first setup or in the service env file. Upstream's ROCm 10
      path uses target-specific AMD index kernel packages rather than
      `--torch-backend`; this tap does not automate that path (use the
      upstream Docker image or upstream's uv commands). No GPU driver or
      device passthrough is bundled. Upstream supports Linux x86_64; this
      formula is Linux x86_64 only.

      The brew service binds 127.0.0.1:18122 (INVOKEAI_HOST/INVOKEAI_PORT
      in the service environment; upstream default is 127.0.0.1:9090 and
      the upstream Docker image binds 0.0.0.0:9090). Running on the loopback
      bind suits local/private use; front any LAN or public deployment with
      your own TLS reverse proxy (the uvicorn server speaks plain HTTP
      unless you configure INVOKEAI_SSL_CERTFILE/INVOKEAI_SSL_KEYFILE).
      Multiuser auth is upstream's default (multiuser=true): there are no
      default credentials, and the first visitor on the loopback bind
      completes "Set up Invoke" to create the administrator account. Create
      that account before changing the bind to a non-loopback address.

      Data lives under #{var}/invokeai/data (INVOKEAI_ROOT; override via
      the service env file). It holds invokeai.yaml, invokeai.db (SQLite,
      upstream default; no external database is required), models/,
      outputs/, configs/, custom_nodes/ and the HuggingFace cache
      (HF_HOME defaults there). Models are not bundled: install/download
      them from the UI or CLI; the cache grows large, so keep models under a
      mount or separate disk as needed (INVOKEAI_ROOT/INVOKEAI_MODELS_DIR).
      An external MySQL 8.4+/MariaDB is optional only via upstream's
      `mysql` extra, which this formula does not install; keep the default
      SQLite database instead. Provider API keys (external OpenAI/Gemini/
      etc. image generation) are operator-supplied in the UI/config and
      never packaged.

      License: upstream application code is Apache-2.0; the extra
      LICENSE-* files in the repository cover model components
      (HiDiffusion, PiD, SD1/SD2, SDXL) and any downloaded model weights
      retain their own upstream licenses -- review them before use or
      redistribution. The pinned wheel's sha256 is recorded in
      share/invokeai/build-manifest.json.

      `brew uninstall invokeai` does not delete the runtime, models or
      database under #{var}/invokeai. To reclaim them:
        rm -rf "#{var}/invokeai"
    EOS
  end

  service do
    run [opt_bin/"invokeai-web"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH for the relocated launcher or for
    # python3.12/uv invoked by first-run setup.
    environment_variables PATH:          std_service_path_env,
                          INVOKEAI_HOST: "127.0.0.1",
                          INVOKEAI_PORT: "18122"
    log_path var/"log/invokeai.log"
    error_log_path var/"log/invokeai.log"
  end

  test do
    env = "INVOKEAI_VAR=#{testpath}/var INVOKEAI_NO_BOOTSTRAP=1"

    help = shell_output("#{env} #{bin}/invokeai --help")
    assert_match "Usage: invokeai", help

    version_out = shell_output("#{env} #{bin}/invokeai --version")
    assert_match "invokeai 7.0.0 (upstream invoke-ai/InvokeAI 7.0.0, cpu)", version_out

    status = JSON.parse(shell_output("#{env} #{bin}/invokeai-setup --status --json"))
    refute status["ready"]
    assert_equal "cpu", status["variant"]
    assert_equal (testpath/"var/cpu").to_s, status["state"]

    # The license texts are real files in the keg.
    assert_path_exists pkgshare/"licenses"/"LICENSE"

    refute_path_exists testpath/"var/cpu"
  end
end
