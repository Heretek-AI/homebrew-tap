# Heretek-AI Homebrew Tap

[![Lint and Test](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/lint-and-test.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/lint-and-test.yml)
[![Hosted Bottles](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-hosted.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-hosted.yml)
[![ROCm Bottles](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-rocm.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-rocm.yml)
[![Standalone Packages](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-standalone.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-standalone.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

`Heretek-AI/homebrew-tap` is a Linux `x86_64`-only compiled, AI/ROCm build factory, decoupled from standard Proxmox VE installers:

1. **Homebrew Tap (`Formula/*.rb`)** — 13 Homebrew formulae focused on ROCm/AI runtimes and inference engines (`libosmos`, `gufo`, `kyojin`, `crucible`, `rocm-runtime`, `chandra-ocr`, `lightrag`, `artlite`, `distributed-llama`, `gufo-ds41`, `hipfire`, `nib`, `project-maya`), including the two allowlisted `script_only` AI wrappers (`artlite`, `kyojin`). Standard app formulae and stale assessment docs were pruned; standard apps live only in upstream-synced scripts in [`Heretek-AI/ProxmoxVE`](https://github.com/Heretek-AI/ProxmoxVE). New `script_only: true` apps are rejected unless allowlisted (`test_no_unallowlisted_script_only_packages`).
2. **Automated Standalone Build Factory for AI/ROCm packages** — packages registered in [`pkg/packages.json`](pkg/packages.json) are automatically compiled in CI into relocatable Linux `x86_64` `.tar.zst` tarballs (`$ORIGIN/../lib` RPATHs, `SHA256SUMS`, `manifest.json` schema v1) and published to immutable GitHub Releases (`<pkg>-<version>`). Heretek AI overlays in `Heretek-AI/ProxmoxVE` (`gufo`, `chandra-ocr`, `airconnect`, `strix-inference`) optionally consume these via `heretek/lib/tap-pkg.func` — no compilation and no Linuxbrew inside containers. Standard upstream-tracked apps never depend on this tap.

> **Source of truth:** Formulae live in [`Formula/`](Formula/), standalone package metadata in [`pkg/packages.json`](pkg/packages.json), upstream pins in [`.github/upstream-pins.json`](.github/upstream-pins.json), and service port assignments in [`scripts/port_registry.json`](scripts/port_registry.json). Per-formula configuration and caveats live in each formula's `caveats` block (`brew info heretek-ai/tap/<formula>`) and [`docs/`](docs/) rather than being duplicated in this README.

## Installation

### Homebrew (direct install — recommended)

```bash
brew install heretek-ai/tap/<formula>
```

Direct installation adds the tap automatically and trusts only the requested formula (Homebrew 6+). To inspect local hardware and get GPU-matched recommendations:

```bash
brew trust --command heretek-ai/tap/heretek
brew heretek doctor
brew heretek recommend
```

### Standalone Linux packages (AI/ROCm root environments)

Every package registered in [`pkg/packages.json`](pkg/packages.json) publishes three release assets under `https://github.com/Heretek-AI/homebrew-tap/releases/download/<pkg>-<version>/` for the version recorded in the registry. The legacy `<pkg>-latest` release tags predate GitHub immutable releases and are no longer updated; `tap-pkg.func` resolves the registry version to the matching versioned release.

- `<pkg>-<version>-linux-x86_64.tar.zst`
- `SHA256SUMS`
- `manifest.json` (schema v1)

In [`Heretek-AI/ProxmoxVE`](https://github.com/Heretek-AI/ProxmoxVE), only Heretek AI overlays consume these via `heretek/lib/tap-pkg.func` (optional, not a standard-app dependency):

```bash
tap_pkg_install <pkg>
tap_pkg_update <pkg>
tap_pkg_rollback <pkg>
```

The tap reserves ports `18000-18199` for self-hosted service launchers; see [`scripts/port_registry.json`](scripts/port_registry.json) for individual assignments.

## Formula catalog

Run `brew info heretek-ai/tap/<formula>` for per-package caveats, environment files, and external datastore requirements.

### Catalog

<!-- BEGIN GENERATED: formula-catalog -->
| Formula | Upstream | Purpose | Platforms / backends |
| :--- | :--- | :--- | :--- |
| [`artlite`](#artlite) | [artlite-project/artlite](https://github.com/artlite-project/artlite) | AMD XDNA 2 NPU inference engine with MLIR-AIE JIT and OpenAI-compatible server | Linux x86_64, CPU |
| [`chandra-ocr`](#chandra-ocr) | [datalab-to/chandra](https://github.com/datalab-to/chandra) | OCR model converting images and PDFs into structured Markdown, HTML, and JSON | Linux x86_64, CPU |
| [`crucible`](#crucible) | [jaedync/crucible-strix-halo](https://github.com/jaedync/crucible-strix-halo) | Native C++/HIP and Rust EXL3/FP8 inference engine for AMD Strix Halo | Linux x86_64, ROCm |
| [`distributed-llama`](#distributed-llama) | [b4rtaz/distributed-llama](https://github.com/b4rtaz/distributed-llama) | Tensor-parallel LLM inference across networked machines (dllama) | Linux x86_64, CPU |
| [`gufo`](#gufo) | [gufo-org/gufo](https://github.com/gufo-org/gufo) | Pure C11/C++20/HIP multimodal inference engine for AMD Strix Halo (gfx1151) | Linux, ROCm |
| [`gufo-ds41`](#gufo-ds41) | [franzmoca/ds41-gufo-extension](https://github.com/franzmoca/ds41-gufo-extension) | Gufo Strix Halo engine with DeepSeek-V4.1-Flash (763B) extension | Linux, ROCm |
| [`hipfire`](#hipfire) | [warpfront/hipfire](https://github.com/warpfront/hipfire) | Native LLM inference engine for AMD RDNA and CDNA GPUs | Linux x86_64, ROCm |
| [`kyojin`](#kyojin) | [Yamz-Labs/kyojin](https://github.com/Yamz-Labs/kyojin) | Strix Halo (gfx1151) & RDNA4 EXL3/GGUF inference engine with 5 model servers | Linux x86_64, ROCm |
| [`libosmos`](#libosmos) | [mrsirg97-rgb/libosmos](https://github.com/mrsirg97-rgb/libosmos) | HIP inference engine and OpenAI-compatible server for AMD Strix Halo | Linux x86_64, ROCm |
| [`lightrag`](#lightrag) | [HKUDS/LightRAG](https://github.com/HKUDS/LightRAG) | Simple and fast retrieval-augmented generation server with WebUI | Linux, CPU |
| [`nib`](#nib) | [Chromadera/nib](https://github.com/Chromadera/nib) | C++17 HIP inference engine for Inkling 2 Mini on AMD RDNA3 | Linux x86_64, ROCm |
| [`project-maya`](#project-maya) | [mw00/project-maya](https://github.com/mw00/project-maya) | Tiered MoE engine for GLM-5.3-Flash, Qwen-3.8, DeepSeek-V4.1 & MiniMax | Linux + macOS, ROCm/CUDA/Metal |
| [`rocm-runtime`](#rocm-runtime) | [ROCm/TheRock](https://github.com/ROCm/TheRock) | Shared AMD ROCm runtime libraries for GPU inference engines | Linux x86_64, ROCm runtime |
<!-- END GENERATED: formula-catalog -->

### Cask catalog

<!-- BEGIN GENERATED: cask-catalog -->
| Cask | Upstream | Purpose | Platforms |
| :--- | :--- | :--- | :--- |
<!-- END GENERATED: cask-catalog -->

## Hardware matrix

<!-- BEGIN GENERATED: hardware-matrix -->
| Hardware family | Recommended formulae / install commands |
| :--- | :--- |
| AMD Strix Halo (`gfx1151`) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install heretek-ai/tap/crucible`<br>`brew install heretek-ai/tap/gufo`<br>`brew install heretek-ai/tap/gufo-ds41`<br>`brew install heretek-ai/tap/hipfire`<br>`brew install heretek-ai/tap/kyojin`<br>`brew install heretek-ai/tap/libosmos`<br>`brew install heretek-ai/tap/project-maya` |
| AMD RDNA3 (`gfx1100` family) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install --with-gfx1100 heretek-ai/tap/hipfire`<br>`brew install heretek-ai/tap/nib`<br>`brew install heretek-ai/tap/project-maya` |
| AMD RDNA4 (`gfx1200` family) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install --with-gfx1201 heretek-ai/tap/hipfire`<br>`brew install --with-rdna4 heretek-ai/tap/kyojin`<br>`brew install heretek-ai/tap/project-maya` |
| NVIDIA Blackwell (CUDA `sm_120`/`sm_121`) | Runtime: none<br>Requires: CUDA 13 toolkit with `nvcc` for `project-maya --with-cuda`<br>`brew install --with-cuda heretek-ai/tap/project-maya` |
| NVIDIA CUDA (`sm_80`-`sm_90`) | Runtime: none<br>Requires: CUDA 13 toolkit with `nvcc` for `project-maya --with-cuda`<br>`brew install --with-cuda heretek-ai/tap/project-maya` |
| Apple Silicon (macOS) | Runtime: none<br>`brew install heretek-ai/tap/project-maya` |
| CPU / Vulkan fallback | Runtime: none<br>`brew install heretek-ai/tap/artlite`<br>`brew install heretek-ai/tap/chandra-ocr`<br>`brew install heretek-ai/tap/distributed-llama`<br>`brew install heretek-ai/tap/lightrag` |
<!-- END GENERATED: hardware-matrix -->

Curated Brewfiles for common setups live in [`Brewfiles/`](Brewfiles/) (`strix-halo.Brewfile`, `rdna3.Brewfile`, `apple-silicon.Brewfile`).

## Service port registry

<!-- BEGIN GENERATED: port-registry -->
| Formula | Service executable | Default endpoint | Notes |
| :--- | :--- | :--- | :--- |
| [`gufo`](#gufo) | `gufo serve llm` | `127.0.0.1:18001` | Set with --host 127.0.0.1 --port 18001 in the service block; the service requires a model at var/gufo/model.gguf (place or symlink a GGUF there first). Upstream default is 8080. |
| [`project-maya`](#project-maya) | `maya-cli` | `127.0.0.1:18005` | Set with --host 127.0.0.1 --port 18005 in the service block. maya-server upstream default is 8080. |
| [`kyojin`](#kyojin) | `kyojin-serve qwen` | `127.0.0.1:18010` | Set with --host 127.0.0.1 --port 18010 in the service block; the service starts the qwen engine. Upstream default is 8000. |
| [`hipfire`](#hipfire) | `hipfire serve` | `127.0.0.1:18011` | Set with the documented positional bind 127.0.0.1:18011; hipfire serve has no --port flag. Upstream default is 11435. |
| [`lightrag`](#lightrag) | `lightrag-server` | `127.0.0.1:18055` | Set with HOST=127.0.0.1 PORT=18055 in the service environment (launcher defaults; upstream --host/--port flags and env vars exist). Upstream default is 0.0.0.0:9621 with authentication off, so the loopback bind is the safe default and a non-loopback HOST requires LIGHTRAG_API_KEY or AUTH_ACCOUNTS+TOKEN_SECRET in var/lightrag/.env. 18055 is the next free sequential tap-facing port in the live census (verified 2026-12-16 against main and every open-PR branch registry): 18043 error-pages (PR #222, earliest pushed, keeps it), 18044 kanidm and 18045 prefetcharr (main), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (renumber in flight, documented in sibling registries), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18053 hickory-dns and 18054 photoview (main); no live registry claims 18055. Renumbered from 18043 after error-pages PR #222 claimed it. 18022/18031/18037/18038 are internal ports of openregex/dasharr/rybbit, not tap-facing. An external LLM and embedding endpoint are required (operator .env under var/lightrag, mode 600); neither is bundled. |
| [`distributed-llama`](#distributed-llama) | `distributed-llama` | `127.0.0.1:18135` | Set with DLLAMA_HOST=127.0.0.1 DLLAMA_PORT=18135 in the service environment (launcher defaults; dllama-api also accepts --host/--port). Upstream dllama-api default is 0.0.0.0:9990. The API has no authentication and no TLS listener; keep the loopback bind behind a TLS reverse proxy. Model weights and tokenizers are not bundled (operator-supplied DLLAMA_MODEL/DLLAMA_TOKENIZER). 18135 is reserved in the extended 18100-18199 block. |
| [`chandra-ocr`](#chandra-ocr) | `chandra_app` | `127.0.0.1:18147` | Set with CHANDRA_HOST=127.0.0.1 CHANDRA_PORT=18147 in the operator env file var/chandra-ocr/chandra-ocr.env (sourced by the launchers; the formula service block also pins 127.0.0.1:18147). Upstream viewer default is 127.0.0.1:8000. The viewer has NO authentication and serves plain HTTP, so keep it loopback or front it with a TLS reverse proxy. 18147 is this wave's assigned tap port. OCR inference is external: the default vllm method needs a reachable OpenAI-compatible vLLM server (VLLM_API_BASE/VLLM_API_KEY/VLLM_MODEL_NAME) serving datalab-to/chandra-ocr-2; no vLLM server, model weights, or hf extra (torch/transformers, multi-GB) are bundled. GET /info is the local liveness probe and works without a backend. |
| [`crucible`](#crucible) | `crucible serve` | `127.0.0.1:18159` | Set with --host 127.0.0.1 --port 18159 in the formula service block (crucible serve <checkpoint>; upstream default is 127.0.0.1:8790). The service expects the model checkpoint at var/crucible/model and sets CRUCIBLE_PLE_HOST=1; no model weights are bundled. The standalone package installs under /opt/crucible/current with bin/crucible and lib/libcrucible_*.so (auto-discovered through lib/crucible/ relative symlinks). Reassigned from 18065 to 18159 on 2026-12-16 to resolve the port collision with artlite and glass-keep; artlite moved to 18160. |
| [`artlite`](#artlite) | `artlite-server` | `127.0.0.1:18160` | Set with ARTLITE_HOST=127.0.0.1 ARTLITE_PORT=18160 in the service environment (wrapper defaults passed to upstream as --host/--port; explicit --host/--port flags win). Router mode serves every GGUF model under var/artlite/models (ARTLITE_MODELS_DIR override; upstream default ~/.artlite/models) and the server API has no API key by default. Upstream default is 127.0.0.1:8080. 18160 is a sequential tap-facing port reserved after crucible's reassignment to 18159. Requires an AMD XDNA 2 NPU (/dev/accel/accel0, amdxdna), Python 3.12-3.14, uv, cmake >= 3.20, a C++23 compiler, pkg-config and libdrm development files for first-run uv sync; no models are bundled. |
<!-- END GENERATED: port-registry -->

## Contributing & agent guide

- **AI agents and maintainers:** Read [`AGENTS.md`](AGENTS.md) first (AI/ROCm packaging scope, declarative `pkg/packages.json` schema, automated build/publish pipeline, and verification gates) and [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **Regenerating README tables:** Never hand-edit blocks between `<!-- BEGIN GENERATED: ... -->` markers, and never append multi-paragraph per-formula manuals to `README.md` (put operator notes in `Formula/<pkg>.rb` `caveats` or `docs/`). Refresh tables with `python3 scripts/generate_readme.py --write`.

## License

Licensed under the [MIT License](LICENSE).
