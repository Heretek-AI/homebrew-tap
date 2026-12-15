class Whishper < Formula
  desc "Turn audio and video into subtitles with an easy web UI"
  homepage "https://github.com/pluja/anysub"
  url "https://github.com/pluja/anysub/archive/refs/tags/v4.4.0.tar.gz"
  sha256 "ac0e6626dc2646a3cf0810441c08643d8c5032e4de7ebf2d0a38950f4304e6d7"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # The keg holds text plus the prebuilt web payload: the SvelteKit adapter-node
  # build, migrations, scripts and the deploy node_modules (better-sqlite3 is a
  # prebuilt .node addon under libexec). The Python worker runtime (PyTorch CPU
  # wheels for WhisperX, ~2 GiB) is created on first use under var/whishper so
  # torch never enters the keg (and never fails `brew linkage`), mirroring the
  # kyojin text-keg boundary. CUDA transcription is not packaged: upstream ships
  # it only as a separate CUDA container image (workers/inference/Dockerfile),
  # so the cuda pin variant stays excluded and the wrapper honours
  # ANYSUB_DEVICE=cuda only to fail loudly on this CPU build.
  depends_on "pnpm" => :build
  depends_on arch: :x86_64
  depends_on "ffmpeg"
  depends_on :linux
  depends_on "node"
  depends_on "python@3.12"
  depends_on "uv"

  def variant_key
    "cpu"
  end

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def uv_bin
    formula_opt_bin("uv")/"uv"
  end

  def node_bin
    formula_opt_bin("node")/"node"
  end

  def install
    var_root = var/"whishper"
    runtime_id = Digest::SHA256.hexdigest(
      [version.to_s, variant_key, python_bin.to_s, uv_bin.to_s, node_bin.to_s,
       var_root.to_s].join("\0"),
    )

    # Web payload: `pnpm deploy --prod` mirrors apps/web/Dockerfile (the
    # deployed tree plus build/, migrations/ and scripts/). better-sqlite3
    # ships prebuilds for every platform; keep only this host's addon, as
    # upstream does, so the keg carries one .node instead of eight.
    system "pnpm", "install", "--frozen-lockfile"
    system "pnpm", "--filter", "@anysub/web", "build"
    deploy = buildpath/"deploy"
    system "pnpm", "--filter", "@anysub/web", "deploy", "--prod", deploy.to_s
    # deploy already contains the package tree (src/, static/, ...); only
    # build/, migrations/ and scripts/ are added on top, as in the Dockerfile,
    # so the runtime layout is deploy + those three directories.
    rm_r deploy/"src"
    rm_r deploy/"static"
    rm_r deploy/"tests"
    rm_r deploy/".svelte-kit"
    rm deploy/"Dockerfile"
    rm deploy/"drizzle.config.ts"
    rm deploy/"tsconfig.json"
    rm deploy/"vite.config.ts"
    rm deploy/".prettierignore"
    rm deploy/".prettierrc.json"
    rm deploy/"pnpm-workspace.yaml"
    rm deploy/"pnpm-lock.yaml"
    deploy.install "apps/web/build", "apps/web/migrations", "apps/web/scripts"
    sqlite = Pathname.new(deploy/"node_modules/better-sqlite3").realpath
    # Upstream names prebuilds with Node's process.platform/process.arch
    # (linux-x64), not Homebrew's Hardware::CPU.arch (x86_64).
    node_arch = Hardware::CPU.intel? ? "x64" : Hardware::CPU.arch.to_s
    addon = "prebuilds/#{OS.kernel_name.downcase}-#{node_arch}.node"
    odie "better-sqlite3 prebuild missing for #{addon}" unless (sqlite/addon).exist?

    Dir[(sqlite/"prebuilds/*").to_s].each do |prebuild|
      File.unlink(prebuild) unless prebuild.end_with?(addon)
    end
    rm_r sqlite/"deps"
    rm_r sqlite/"src"
    rm sqlite/"binding.gyp"

    web = libexec/"web"
    web.mkpath
    cp_r deploy.children, web

    # Worker source staged into the keg (text only, like kyojin-src); the
    # locked uv venv is created from it on first use under var/whishper.
    worker_src = libexec/"worker-src"
    worker_src.mkpath
    cp_r buildpath/"workers/inference/.", worker_src

    (libexec/"whishper-version").write <<~EOS
      WHISHPER_VERSION=#{Shellwords.escape(version)}
      WHISHPER_RUNTIME_ID=#{Shellwords.escape(runtime_id)}
      WHISHPER_VARIANT_DEFAULT=#{Shellwords.escape(variant_key)}
      WHISHPER_PYTHON=#{Shellwords.escape(python_bin.to_s)}
      WHISHPER_UV=#{Shellwords.escape(uv_bin.to_s)}
      WHISHPER_NODE=#{Shellwords.escape(node_bin.to_s)}
      WHISHPER_WEB_DIR=#{Shellwords.escape(web.to_s)}
      WHISHPER_WORKER_SRC=#{Shellwords.escape(worker_src.to_s)}
      WHISHPER_VAR_ROOT="${WHISHPER_VAR:-#{Shellwords.escape(var_root.to_s)}}"
      if [[ "$WHISHPER_VAR_ROOT" == /* ]]; then
        WHISHPER_VAR_ROOT="$(realpath -m -- "$WHISHPER_VAR_ROOT")"
      fi
      WHISHPER_PORT="${WHISHPER_PORT:-18016}"
      WHISHPER_HOST="${WHISHPER_HOST:-127.0.0.1}"
    EOS

    (libexec/"whishper-state-current.py").write <<~WSTATE
      import json
      import sys

      path, runtime_id = sys.argv[1:]
      try:
          data = json.load(open(path))
      except (OSError, ValueError):
          sys.exit(1)
      ok = (
          isinstance(data, dict)
          and data.get("schema") == 1
          and data.get("status") == "ready"
          and data.get("runtime_id") == runtime_id
      )
      sys.exit(0 if ok else 1)
    WSTATE

    (libexec/"whishper-common.sh").write <<~'WCOMMON'
      #!/usr/bin/env bash
      # Generated by the whishper Homebrew formula. Do not edit.
      set -euo pipefail

      # shellcheck disable=SC1091
      source "__LIBEXEC__/whishper-version"

      WHISHPER_STATE="$WHISHPER_VAR_ROOT/$WHISHPER_VARIANT_DEFAULT"
      WHISHPER_SRC="$WHISHPER_STATE/src-$WHISHPER_VERSION"
      WHISHPER_VENV="$WHISHPER_SRC/.venv"
      WHISHPER_READY="$WHISHPER_STATE/.ready"

      whishper_usage() {
        cat <<'USAGE'
      Usage: whishper [command]
             whishper-serve
             whishper-worker
             whishper-setup [--status|--check|--repair|--reset --yes|--log]

        (no command)   run the web app and the local worker together
      whishper-serve   run only the web app (127.0.0.1:18016 by default)
      whishper-worker  run only the local transcription worker
      whishper-setup   create or manage the first-run Python runtime

      The first runtime-creating invocation creates a Python 3.12 venv under
      "${HOMEBREW_PREFIX:-/home/linuxbrew/.linuxbrew}/var/whishper" (about
      2 GiB; network access and a few minutes). `whishper --version`,
      `--help`, and `whishper-setup --status` skip setup. Transcription
      models download on first use via the web UI (Administration >
      Transcription); nothing is bundled. CPU transcription only: upstream
      ships CUDA as a separate container image, so ANYSUB_DEVICE=cuda is
      rejected by this build.

      Runtime data lives under var/whishper/app (data/, database/anysub.db,
      models/), mirroring the upstream container volumes.
      USAGE
      }

      whishper_state_is_current() {
        "$WHISHPER_PYTHON" "__LIBEXEC__/whishper-state-current.py" \
          "$WHISHPER_STATE/state.json" "$WHISHPER_RUNTIME_ID"
      }

      whishper_is_ready() {
        [[ -f "$WHISHPER_STATE/state.json" && -f "$WHISHPER_READY" ]] || return 1
        whishper_state_is_current || return 1
        [[ -x "$WHISHPER_VENV/bin/anysub-worker" ]] || return 1
        [[ "$(cat "$WHISHPER_READY" 2>/dev/null || true)" == "$WHISHPER_RUNTIME_ID" ]]
      }

      whishper_validate_device() {
        if [[ "${ANYSUB_DEVICE:-cpu}" == "cuda" ]]; then
          printf 'whishper: CUDA transcription is not packaged in this tap build; use the upstream CUDA container image\n' >&2
          return 3
        fi
      }

      whishper_lock_shared() {
        mkdir -p "$WHISHPER_VAR_ROOT" || return $?
        exec 9>"$WHISHPER_VAR_ROOT/.$WHISHPER_VARIANT_DEFAULT.lock" || return $?
        flock -s 9 || return $?
      }

      whishper_ensure_runtime_and_lock() {
        whishper_validate_device || return $?
        local attempt=0
        for _ in 1 2 3; do
          attempt=$((attempt + 1))
          whishper_ensure_runtime || return $?
          whishper_lock_shared || return $?
          if whishper_is_ready; then
            return 0
          fi
          exec 9>&-
          printf 'whishper: runtime changed while waiting for its lock; retrying setup\n' >&2
          if [[ "${WHISHPER_NO_BOOTSTRAP:-0}" == "1" ]]; then
            printf 'whishper: runtime not initialized. Run: whishper-setup\n' >&2
            return 2
          fi
        done
        printf 'whishper: runtime did not stabilize after setup retries\n' >&2
        return 2
      }

      whishper_ensure_runtime() {
        if whishper_is_ready; then
          return 0
        fi
        if [[ "${WHISHPER_NO_BOOTSTRAP:-0}" == "1" ]]; then
          printf 'whishper: runtime not initialized. Run: whishper-setup\n' >&2
          return 2
        fi
        local rc log="$WHISHPER_STATE/setup.log"
        set +e
        "__LIBEXEC__/whishper-bootstrap"
        rc=$?
        set -e
        if (( rc != 0 )); then
          printf 'whishper: first-run setup failed (exit %d); log: %s\n' "$rc" "$log" >&2
          if [[ -f "$log" ]]; then
            tail -n 40 "$log" >&2 || true
          fi
          return "$rc"
        fi
      }

      whishper_export_env() {
        # Runtime layout mirrors the upstream container volumes:
        # DATA_ROOT=<root>/data, database at <root>/database/anysub.db,
        # models at <root>/models. The worker's ID/token file defaults are
        # the absolute container paths /models/.worker-id and
        # /data/.anysub/worker-token (config.py), NOT derived from
        # ANYSUB_MODEL_ROOT/ANYSUB_DATA_ROOT, so both files are pinned here.
        local root="$1"
        export HOST="$WHISHPER_HOST"
        export PORT="$WHISHPER_PORT"
        export DATA_ROOT="$root/data"
        export ANYSUB_DATABASE_FILE="$root/database/anysub.db"
        export BETTER_AUTH_URL="http://${WHISHPER_HOST}:${WHISHPER_PORT}"
        export ANYSUB_APP_URL="$BETTER_AUTH_URL"
        export ANYSUB_DATA_ROOT="$DATA_ROOT"
        export ANYSUB_MODEL_ROOT="$root/models"
        export ANYSUB_WORKER_ID_FILE="$root/models/.worker-id"
        export ANYSUB_WORKER_TOKEN_FILE="$root/data/.anysub/worker-token"
        export ANYSUB_DEVICE="${ANYSUB_DEVICE:-cpu}"
        export HF_HOME="$root/models/huggingface"
        export TORCH_HOME="$root/models/torch"
        export HF_HUB_DISABLE_TELEMETRY=1
        export DO_NOT_TRACK=1
        export PYANNOTE_METRICS_ENABLED=0
        mkdir -p "$DATA_ROOT" "$(dirname -- "$ANYSUB_DATABASE_FILE")" \
          "$ANYSUB_MODEL_ROOT" "$HF_HOME" "$TORCH_HOME"
        if [[ "$ANYSUB_DEVICE" == "cuda" ]]; then
          printf 'whishper: CUDA transcription is not packaged in this tap build; use the upstream CUDA container image\n' >&2
          exit 3
        fi
      }
    WCOMMON

    (libexec/"whishper-bootstrap").write <<~'WBOOT'
      #!/usr/bin/env bash
      # Generated by the whishper Homebrew formula. Do not edit.
      set -Eeuo pipefail

      # shellcheck disable=SC1091
      source "__LIBEXEC__/whishper-version"

      STATUS=0 JSON=0 CHECK=0 REPAIR=0 RESET=0 YES=0 LOGONLY=0 QUIET=0

      usage() {
        cat <<'USAGE'
      Usage: whishper-setup [options]

        (no options)   create or update the first-run runtime
        --status       print runtime status (read-only)
        --json         machine-readable output for --status
        --check        verify the worker adapters import (needs the runtime)
        --repair       force a full runtime repair (reinstall dependencies)
        --reset --yes  delete the managed runtime directory
        --log          print the setup log
      USAGE
      }

      while (($#)); do
        case "$1" in
          --status) STATUS=1; shift ;;
          --json) JSON=1; shift ;;
          --check) CHECK=1; shift ;;
          --repair) REPAIR=1; shift ;;
          --reset) RESET=1; shift ;;
          --yes|-y) YES=1; shift ;;
          --log) LOGONLY=1; shift ;;
          --quiet) QUIET=1; shift ;;
          -h|--help) usage; exit 0 ;;
          *) printf 'whishper-setup: unknown option: %s\n' "$1" >&2; exit 2 ;;
        esac
      done

      if [[ "$WHISHPER_VAR_ROOT" != /* ]]; then
        printf 'whishper-setup: refusing non-absolute runtime root: %s\n' "$WHISHPER_VAR_ROOT" >&2
        exit 1
      fi
      case "$WHISHPER_VAR_ROOT" in
        /|"$HOME"|/home|/root|/usr|/etc|/var|/tmp)
          printf 'whishper-setup: refusing unsafe runtime root: %s\n' "$WHISHPER_VAR_ROOT" >&2
          exit 1 ;;
      esac

      STATE="$WHISHPER_VAR_ROOT/$WHISHPER_VARIANT_DEFAULT"
      if [[ "$(dirname -- "$STATE")" != "$WHISHPER_VAR_ROOT" ]]; then
        printf 'whishper-setup: refusing non-immediate runtime path: %s\n' "$STATE" >&2
        exit 1
      fi
      SRC_LINK="$STATE/src"
      READY_SRC="$STATE/src-$WHISHPER_VERSION"
      STATE_JSON="$STATE/state.json"
      READY="$STATE/.ready"
      MANAGED="$STATE/.managed"
      LOG="$STATE/setup.log"
      LOCK="$WHISHPER_VAR_ROOT/.$WHISHPER_VARIANT_DEFAULT.lock"

      state_is_current() {
        "$WHISHPER_PYTHON" "__LIBEXEC__/whishper-state-current.py" \
          "$STATE_JSON" "$WHISHPER_RUNTIME_ID"
      }

      is_ready() {
        [[ -f "$STATE_JSON" && -f "$READY" ]] || return 1
        state_is_current || return 1
        [[ -x "$READY_SRC/.venv/bin/anysub-worker" ]] || return 1
        [[ "$(cat "$READY" 2>/dev/null || true)" == "$WHISHPER_RUNTIME_ID" ]]
      }

      state_metadata_valid() {
        "$WHISHPER_PYTHON" - "$STATE_JSON" <<'PY'
      import json, sys
      try:
          data = json.load(open(sys.argv[1]))
      except (OSError, ValueError):
          sys.exit(1)
      valid = (
          isinstance(data, dict)
          and data.get("schema") == 1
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
          status="$("$WHISHPER_PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status","unknown"))' "$STATE_JSON" 2>/dev/null || echo unknown)"
        fi
        if is_ready; then
          ready=true
        fi
        if (( JSON )); then
          "$WHISHPER_PYTHON" - "$WHISHPER_VARIANT_DEFAULT" "$ready" "$status" "$STATE" "$WHISHPER_VERSION" <<'PY'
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
            "$WHISHPER_VARIANT_DEFAULT" "$STATE" "$status" "$ready" "$WHISHPER_VERSION"
        fi
      }

      write_state() {
        local status="$1" step="${2:-}"
        "$WHISHPER_PYTHON" - "$STATE_JSON.tmp" "$WHISHPER_VERSION" \
          "$WHISHPER_RUNTIME_ID" "$status" "$step" <<'PY'
      import json, sys
      (path, version, runtime_id, status, step) = sys.argv[1:]
      json.dump({
          "schema": 1,
          "formula_version": version,
          "runtime_id": runtime_id,
          "status": status,
          "step": step,
      }, open(path, "w"), indent=2)
      open(path, "a").write("\n")
      PY
        mv -f "$STATE_JSON.tmp" "$STATE_JSON"
      }

      stage() {
        (( QUIET )) || printf '[whishper %s/5] %s\n' "$1" "$2"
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
        printf 'whishper-setup: no setup log yet: %s\n' "$LOG"
        exit 0
      fi
      if (( RESET )); then
        if (( ! YES )); then
          printf 'whishper-setup: --reset requires --yes\n' >&2
          exit 2
        fi
        mkdir -p "$WHISHPER_VAR_ROOT"
        exec 9>"$LOCK"
        flock 9
        if [[ ! -f "$MANAGED" ]]; then
          if [[ ! -f "$STATE_JSON" ]] || ! state_metadata_valid; then
            printf 'whishper-setup: no managed runtime at %s\n' "$STATE" >&2
            exit 1
          fi
        fi
        if [[ -f "$STATE_JSON" ]] && ! state_metadata_valid; then
          printf 'whishper-setup: refusing to reset unmanaged runtime at %s\n' "$STATE" >&2
          exit 1
        fi
        rm -rf -- "$STATE"
        printf 'whishper-setup: removed %s\n' "$STATE"
        exit 0
      fi

      # Explicit setup/check/repair rejects CUDA before any bootstrap can
      # download CPU dependencies, like the launch commands. The read-only
      # --status/--log/--help exits above and --reset cleanup stay usable.
      if [[ "${ANYSUB_DEVICE:-cpu}" == "cuda" ]]; then
        printf 'whishper-setup: CUDA transcription is not packaged in this tap build; use the upstream CUDA container image\n' >&2
        exit 3
      fi

      if [[ $EUID -eq 0 && "${WHISHPER_ALLOW_ROOT:-0}" != "1" ]]; then
        printf 'whishper-setup: do not run the bootstrap as root (Homebrew keg; the standalone package sets WHISHPER_ALLOW_ROOT=1 for root/LXC consumers)\n' >&2
        exit 1
      fi

      # Fast path: no network, no writes. --check still verifies the adapters.
      if (( ! REPAIR )) && is_ready; then
        if (( CHECK )); then
          # Hold the shared lock across readiness + adapter execution so a
          # concurrent --repair (exclusive; it removes .ready and reinstalls
          # the venv) cannot replace packages underneath the check. The
          # lock is released by process exit, or explicitly below before
          # falling through to the exclusive path when the runtime changed
          # while waiting for it.
          mkdir -p "$WHISHPER_VAR_ROOT"
          exec 9>"$LOCK"
          flock -s 9
          if is_ready; then
            "$READY_SRC/.venv/bin/anysub-adapters" >/dev/null
            exit 0
          fi
          exec 9>&-
        else
          exit 0
        fi
      fi

      if (( ! QUIET )); then
        printf 'whishper-setup: first-run runtime under %s\n' "$STATE"
      fi
      mkdir -p "$WHISHPER_VAR_ROOT"
      exec 9>"$LOCK"
      if ! flock -n 9; then
        printf 'whishper-setup: another setup is running; waiting...\n' >&2
        flock 9
      fi

      # A concurrent cold launch may have completed while this one waited.
      if (( ! REPAIR )) && is_ready; then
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
        printf '[whishper] ERROR: %s\n' "$*" >&2
        if (( PRESERVE_READY == 0 )); then
          write_state failed "$CURRENT_STEP" 2>/dev/null || true
          # shellcheck disable=SC2034
          STATE_WRITTEN=1
        fi
        printf '[whishper] log: %s\n' "$LOG" >&2
        exit 1
      }
      # shellcheck disable=SC2154
      trap 'rc=$?; if (( rc != 0 )); then printf "[whishper] failed at %s (exit %d)\n" "${CURRENT_STEP:-unknown}" "$rc" >&2; if (( STATE_WRITTEN == 0 && PRESERVE_READY == 0 )); then write_state failed "${CURRENT_STEP:-unknown}" 2>/dev/null || true; fi; fi' EXIT

      # Standalone relocation sets these to bare command names (python3.12,
      # uv, node) resolved from PATH, so [[ -x ]] (a literal path test) is
      # wrong here: command -v honours both bare names and absolute paths.
      if ! command -v "$WHISHPER_PYTHON" >/dev/null 2>&1; then
        fail "python3.12 not found at $WHISHPER_PYTHON"
      fi
      if ! command -v "$WHISHPER_UV" >/dev/null 2>&1; then
        fail "uv not found at $WHISHPER_UV"
      fi
      if ! command -v ffmpeg >/dev/null 2>&1; then
        fail "ffmpeg not found on PATH (install the ffmpeg formula)"
      fi
      if [[ "${WHISHPER_SKIP_DISK_CHECK:-0}" != "1" ]]; then
        avail_kb="$(df -Pk "$WHISHPER_VAR_ROOT" 2>/dev/null | awk 'NR==2 {print $4}')"
        if [[ -n "$avail_kb" ]] && (( avail_kb < 8388608 )); then
          fail "need at least 8 GiB free under $WHISHPER_VAR_ROOT (have $((avail_kb / 1048576)) GiB); set WHISHPER_SKIP_DISK_CHECK=1 to override"
        fi
      fi

      PRESERVE_READY=0
      rm -f -- "$READY"
      export UV_CACHE_DIR="$STATE/cache/uv"
      export UV_LINK_MODE=copy
      export UV_PYTHON_DOWNLOADS=never
      export UV_NO_PROGRESS=1
      export TMPDIR="$STATE/tmp"

      CURRENT_STEP=source
      stage 1 "copying upstream worker source"
      NEW_SRC="$STATE/src-$WHISHPER_VERSION"
      if [[ ! -d "$NEW_SRC" ]]; then
        tmp_src="$STATE/.src-new.$$"
        rm -rf "$tmp_src"
        mkdir -p "$tmp_src"
        cp -a "$WHISHPER_WORKER_SRC/." "$tmp_src/"
        mv "$tmp_src" "$NEW_SRC"
      fi
      ln -sfn "$NEW_SRC" "$SRC_LINK"

      CURRENT_STEP=venv
      stage 2 "creating venv and installing locked worker (network)"
      cd "$NEW_SRC"
      REINSTALL_ARGS=()
      if (( REPAIR )); then
        REINSTALL_ARGS+=(--reinstall)
      fi
      "$WHISHPER_UV" sync --locked --no-dev --extra speech --extra cpu \
        "${REINSTALL_ARGS[@]}" \
        --python "$WHISHPER_PYTHON" --python-preference only-system
      VENV="$NEW_SRC/.venv"

      CURRENT_STEP=verify
      stage 3 "verifying the runtime"
      "$VENV/bin/python" -c 'import torch, whisperx' >/dev/null 2>&1 \
        || fail "import check failed (torch or whisperx); see $LOG"
      "$VENV/bin/anysub-adapters" >/dev/null 2>&1 \
        || fail "adapter discovery failed; see $LOG"

      if (( CHECK )); then
        "$VENV/bin/anysub-adapters" >/dev/null
      fi
      # The venv lives inside the versioned source copy (uv sync creates
      # $NEW_SRC/.venv); readiness checks resolve it from READY_SRC.
      write_state ready ""
      printf '%s' "$WHISHPER_RUNTIME_ID" > "$READY"
      rm -rf "$STATE/tmp"
      printf 'whishper-setup: runtime ready at %s\n' "$STATE"
    WBOOT

    (libexec/"whishper-setup").write <<~WSETUP
      #!/usr/bin/env bash
      set -euo pipefail
      exec "__LIBEXEC__/whishper-bootstrap" "$@"
    WSETUP

    (libexec/"whishper-serve").write <<~'WSERVE'
      #!/usr/bin/env bash
      set -euo pipefail
      source "__LIBEXEC__/whishper-common.sh"

      case "${1:-}" in
        -h|--help) whishper_usage; exit 0 ;;
        --version)
          printf 'whishper %s (upstream pluja/anysub %s, %s)\n' \
            "$WHISHPER_VERSION" "$WHISHPER_VERSION" "$WHISHPER_VARIANT_DEFAULT"
          exit 0 ;;
      esac

      whishper_validate_device
      # Take the lifetime shared lock only for a ready runtime. A cold
      # web-only serve holds no lock: the web payload does not use the
      # worker venv, and holding shared for the web lifetime would block
      # whishper-setup/worker bootstrap until this process exits. The
      # recheck releases the lock again if a repair/reset changed
      # readiness while waiting for it.
      WHISHPER_SERVE_LOCKED=0
      if whishper_is_ready; then
        whishper_lock_shared
        WHISHPER_SERVE_LOCKED=1
      fi
      if (( WHISHPER_SERVE_LOCKED )) && ! whishper_is_ready; then
        exec 9>&-
        WHISHPER_SERVE_LOCKED=0
      fi
      if (( ! WHISHPER_SERVE_LOCKED )); then
        printf 'whishper-serve: worker runtime not ready; serving web UI without the setup lock (run whishper-setup to create it)\n' >&2
      fi
      whishper_export_env "${WHISHPER_VAR_ROOT}/app"
      cd "$WHISHPER_WEB_DIR"
      exec "$WHISHPER_NODE" build/index.js "$@"
    WSERVE

    (libexec/"whishper-worker").write <<~'WWORKER'
      #!/usr/bin/env bash
      set -euo pipefail
      source "__LIBEXEC__/whishper-common.sh"

      case "${1:-}" in
        -h|--help) whishper_usage; exit 0 ;;
        --version)
          printf 'whishper %s (upstream pluja/anysub %s, %s)\n' \
            "$WHISHPER_VERSION" "$WHISHPER_VERSION" "$WHISHPER_VARIANT_DEFAULT"
          exit 0 ;;
      esac

      whishper_ensure_runtime_and_lock
      whishper_export_env "${WHISHPER_VAR_ROOT}/app"
      exec "$WHISHPER_VENV/bin/anysub-worker" "$@"
    WWORKER

    (libexec/"whishper").write <<~'WMAIN'
      #!/usr/bin/env bash
      set -euo pipefail
      source "__LIBEXEC__/whishper-common.sh"

      case "${1:-}" in
        -h|--help) whishper_usage; exit 0 ;;
        --version)
          printf 'whishper %s (upstream pluja/anysub %s, %s)\n' \
            "$WHISHPER_VERSION" "$WHISHPER_VERSION" "$WHISHPER_VARIANT_DEFAULT"
          exit 0 ;;
        serve) shift; exec "__LIBEXEC__/whishper-serve" "$@" ;;
        worker) shift; exec "__LIBEXEC__/whishper-worker" "$@" ;;
        setup) shift; exec "__LIBEXEC__/whishper-setup" "$@" ;;
        "") ;;
        *) printf 'whishper: unknown command: %s\n' "$1" >&2; exit 2 ;;
      esac

      whishper_ensure_runtime_and_lock
      whishper_export_env "${WHISHPER_VAR_ROOT}/app"
      cd "$WHISHPER_WEB_DIR"

      "$WHISHPER_NODE" build/index.js &
      web_pid=$!
      trap 'kill "$web_pid" 2>/dev/null || true' EXIT INT TERM

      # The worker reads its bearer token from $DATA_ROOT/.anysub/worker-token,
      # which the web app publishes on startup; wait instead of racing it.
      worker_pid=""
      for _ in $(seq 1 60); do
        if [[ -s "$DATA_ROOT/.anysub/worker-token" ]]; then
          break
        fi
        if ! kill -0 "$web_pid" 2>/dev/null; then
          wait "$web_pid"
          exit $?
        fi
        sleep 1
      done
      if [[ ! -s "$DATA_ROOT/.anysub/worker-token" ]]; then
        printf 'whishper: web app did not publish its worker token; see the service log\n' >&2
        exit 1
      fi

      "$WHISHPER_VENV/bin/anysub-worker" &
      worker_pid=$!

      set +e
      wait -n "$web_pid" "$worker_pid"
      rc=$?
      set -e
      kill "$web_pid" "$worker_pid" 2>/dev/null || true
      wait "$web_pid" 2>/dev/null || true
      wait "$worker_pid" 2>/dev/null || true
      trap - EXIT INT TERM
      exit "$rc"
    WMAIN

    %w[whishper-common.sh whishper-bootstrap whishper-setup whishper-serve whishper-worker whishper]
      .each do |script|
      path = libexec/script
      libexec_shell = libexec.to_s.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace path, "__LIBEXEC__", libexec_shell
      path.chmod 0755
    end

    %w[whishper whishper-serve whishper-worker whishper-setup].each do |script|
      bin.install_symlink libexec/script
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          variant_key,
      version:          version.to_s,
      arch:             Hardware::CPU.arch.to_s,
      runtime:          "node+python",
      bootstrap_schema: 1,
      web_dir:          web.to_s,
      worker_src:       worker_src.to_s,
      runtime_root:     (var/"whishper").to_s,
    )
  end

  def caveats
    <<~EOS
      Whishper (upstream pluja/anysub 4.4.0, formerly Whishper 3) keeps its
      Python worker runtime outside the Homebrew keg, under:
        #{var}/whishper

      The first runtime-creating whishper command creates a Python 3.12 venv
      from the locked upstream worker (uv sync --extra speech --extra cpu):
      PyTorch CPU wheels for WhisperX, about 2 GiB, network access and a few
      minutes. `whishper --help`/`--version` and `whishper-setup --status`
      skip setup. Do it up front with:
        whishper-setup
      Status, adapter check, full runtime repair and reset:
        whishper-setup --status
        whishper-setup --check
        whishper-setup --repair
        whishper-setup --reset --yes

      The brew service binds 127.0.0.1:18016 (WHISHPER_HOST/WHISHPER_PORT
      override in the service environment). Upstream's Docker default is
      port 5173. Open the UI, read the one-time setup code from the service
      log (#{var}/log/whishper.log) and create the owner account. Models
      (tiny..large-v3-turbo) download on first transcription via
      Administration > Transcription; nothing is bundled.

      CPU transcription only. Upstream ships CUDA as a separate container
      image (ghcr.io/pluja/anysub-worker:4.4.0-cuda); this tap build rejects
      ANYSUB_DEVICE=cuda. AMD/Intel GPUs are upstream-unsupported. Upstream
      requires Linux x86-64; ffmpeg is a runtime dependency (media decode).

      `brew uninstall whishper` does not delete this data. To reclaim it:
        rm -rf "#{var}/whishper"
    EOS
  end

  service do
    run [opt_bin/"whishper"]
    keep_alive true
    working_dir var
    environment_variables WHISHPER_HOST: "127.0.0.1", WHISHPER_PORT: "18016"
    log_path var/"log/whishper.log"
    error_log_path var/"log/whishper.log"
  end

  test do
    env = "WHISHPER_VAR=#{testpath}/var WHISHPER_NO_BOOTSTRAP=1"

    help = shell_output("#{env} #{bin}/whishper --help")
    assert_match "Usage: whishper", help

    version = shell_output("#{env} #{bin}/whishper --version")
    assert_match "whishper 4.4.0 (upstream pluja/anysub 4.4.0, cpu)", version

    status = JSON.parse(shell_output("#{env} #{bin}/whishper-setup --status --json"))
    refute status["ready"]
    assert_equal "cpu", status["variant"]
    assert_equal (testpath/"var/cpu").to_s, status["state"]

    # The web payload and its native addon are real files in the keg.
    assert_path_exists libexec/"web/build/index.js"
    assert_predicate libexec/"web/migrations", :directory?
    assert_path_exists Dir[libexec/"web/node_modules/better-sqlite3/prebuilds/*.node"].first

    refute_path_exists testpath/"var/cpu"
  end
end
