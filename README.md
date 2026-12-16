# Heretek-AI Homebrew Tap

A Homebrew tap for accelerator-focused AMD ROCm inference runtimes, servers, and kernel harnesses, plus the keg-only shared `rocm-runtime`. Most formulae target AMD ROCm on Linux; `project-maya` also builds on macOS Metal, and `hickory-dns` is a CPU-only DNS server for Linux and macOS.

[![Lint and Test](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/lint-and-test.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/lint-and-test.yml)
[![Hosted Bottles](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-hosted.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-hosted.yml)
[![CUDA Bottles](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-cuda.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-cuda.yml)
[![ROCm Bottles](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-rocm.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/build-rocm.yml)
[![brew pr-pull](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/publish.yml/badge.svg)](https://github.com/Heretek-AI/homebrew-tap/actions/workflows/publish.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

The formula files under [`Formula/`](Formula/), the cask files under [`Casks/`](Casks/), and the automation ledger at [`.github/upstream-pins.json`](.github/upstream-pins.json) are the source of truth for upstream revisions, supported targets, installed command names, and options. This README describes the state of that pinned set, not every feature of every upstream project.

## Installation

### Direct install (recommended)

Install a formula by its fully qualified name. Homebrew adds the tap automatically and trusts only the formula being installed:

```bash
brew install heretek-ai/tap/gufo

# crucible
crucible --version
crucible serve /path/to/Qwen4-35B-A3B-EXL3-5.05bpw --host 127.0.0.1 --port 18159 --no-update-check
```

Replace `gufo` with any formula name from the [catalog](#formula-catalog). Direct installation is the safest one-off path because it does not trust the rest of the tap.

### Check hardware and get recommendations

`brew heretek doctor` reports the detected OS, CPU, memory, AMD ROCm, NVIDIA CUDA, Apple Metal, Vulkan, and tap runtime status without failing when a tool or GPU is absent. `brew heretek recommend` prints exact install commands for the detected GPU family and points at a curated Brewfile when one matches.

```bash
brew heretek doctor
brew heretek recommend
```

The external command lives in [`cmd/heretek.rb`](cmd/heretek.rb). Homebrew 6 and later may ask you to trust it before the first run:

```bash
brew trust --command heretek-ai/tap/heretek
```

Neither subcommand changes the system; they only print diagnostics and install commands.

### Manual tap

```bash
brew tap heretek-ai/tap
brew install gufo
```

After a manual tap, a short-name install needs a trust entry for that formula (see below). You can also keep using the fully qualified name:

```bash
brew install heretek-ai/tap/gufo
```

### Tap trust (Homebrew 6 and later)

Homebrew 6.0.0 and later require explicit trust for non-official taps. Formulae and casks are executable Ruby package definitions, so trusting a tap means accepting that its code may run when Homebrew loads it. Trust the specific formula you need whenever possible:

```bash
# Per-formula trust; the explicit --formula form is equivalent:
brew trust heretek-ai/tap/gufo
brew trust --formula heretek-ai/tap/gufo
```

Trust the whole tap only when you accept all of its current and future formulae, casks, and external commands:

```bash
brew trust --tap heretek-ai/tap

# The bare tap name is accepted as shorthand:
brew trust heretek-ai/tap
```

A direct `brew install heretek-ai/tap/<formula>` or `brew install --cask heretek-ai/tap/<cask>` trusts only that item. Trusting a whole tap is broader than most users need. Use `brew trust` to list trusted entries and `brew untrust ...` to remove them.

### Brewfile

A standard Brewfile entry is:

```ruby
tap "heretek-ai/tap"
brew "gufo"
brew "gufo-ds41"
```

On Homebrew 6 and later, declare trust in the Brewfile. Trust only selected formulae:

```ruby
tap "heretek-ai/tap", trusted: { formulae: ["gufo", "gufo-ds41"] }
brew "gufo"
brew "gufo-ds41"
```

Or trust the whole tap, or individual fully qualified entries:

```ruby
tap "heretek-ai/tap", trusted: true
brew "gufo"

# Equivalent per-entry form:
brew "heretek-ai/tap/gufo", trusted: true
```

`brew bundle cleanup` resets Homebrew's trust store to the declarations in the selected Brewfile, so keep the trust entries you intend to retain.

### Curated Brewfiles

[`Brewfiles/`](Brewfiles/) contains tested bundles for common accelerator families. Each file declares selector trust for exactly the formulae it installs:

| Brewfile | Target hardware |
| :--- | :--- |
| [`Brewfiles/strix-halo.Brewfile`](Brewfiles/strix-halo.Brewfile) | AMD Strix Halo / Ryzen AI Max (`gfx1151`) on Linux |
| [`Brewfiles/rdna3.Brewfile`](Brewfiles/rdna3.Brewfile) | AMD RDNA3 (`gfx1100` family) on Linux |
| [`Brewfiles/blackwell.Brewfile`](Brewfiles/blackwell.Brewfile) | NVIDIA Blackwell (`sm_120`) and DGX Spark (`sm_121`) on Linux |
| [`Brewfiles/apple-silicon.Brewfile`](Brewfiles/apple-silicon.Brewfile) | Apple Silicon macOS |

```bash
brew bundle --file=Brewfiles/strix-halo.Brewfile
```

Use `brew heretek recommend` if you are unsure which file matches your machine. [`Brewfiles/README.md`](Brewfiles/README.md) documents the variants, runtime prerequisites, and check-only usage with `brew bundle list`.

### Installing a non-default variant

Formula options are evaluated when the formula is installed from source. If a bottle is available for your platform, force a source build so the option takes effect:

```bash
brew install --build-from-source --with-tools heretek-ai/tap/gufo
```

If you reinstall or rebuild a non-default variant, keep the same flags.

## Formula catalog

The catalog is alphabetical. Each subsection lists the upstream project, purpose, supported platforms/backends, exact installed commands, and every option declared by the formula. Run `brew info heretek-ai/tap/<formula>` to see the same options through Homebrew.

### Catalog

<!-- BEGIN GENERATED: formula-catalog -->
| Formula | Upstream | Purpose | Platforms / backends |
| :--- | :--- | :--- | :--- |
| [`adsb-feeder-image`](#adsb-feeder-image) | [dirkhh/adsb-feeder-image](https://github.com/dirkhh/adsb-feeder-image) | ADS-B/SDR feeder setup web UI and container orchestration stack | Linux, CPU |
| [`airconnect`](#airconnect) | [philippe44/AirConnect](https://github.com/philippe44/AirConnect) | AirPlay bridge to UPnP/Sonos and Chromecast players | Linux + macOS, CPU |
| [`alexandrie`](#alexandrie) | [Smaug6739/Alexandrie](https://github.com/Smaug6739/Alexandrie) | Self-hosted extended-Markdown notes and knowledge base | Linux + macOS, CPU |
| [`apache-superset`](#apache-superset) | [superset.apache.org](https://superset.apache.org/) | Modern, enterprise-ready business intelligence web application | Linux, CPU |
| [`artlite`](#artlite) | [artlite-project/artlite](https://github.com/artlite-project/artlite) | AMD XDNA 2 NPU inference engine with MLIR-AIE JIT and OpenAI-compatible server | Linux x86_64, CPU |
| [`artwork-uploader-for-plex`](#artwork-uploader-for-plex) | [mscodemonkey/artwork-uploader-plex](https://github.com/mscodemonkey/artwork-uploader-plex) | Custom artwork uploader for Plex from ThePosterDB and MediUX | Linux, CPU |
| [`bigbluebutton`](#bigbluebutton) | [bigbluebutton/docker](https://github.com/bigbluebutton/docker) | Open-source virtual classroom for online teaching and learning (Docker stack) | Linux, CPU |
| [`bluesky-pds`](#bluesky-pds) | [bluesky-social/pds](https://github.com/bluesky-social/pds) | Self-hosted Bluesky Personal Data Server (AT Protocol PDS) | Linux, CPU |
| [`bookshelf`](#bookshelf) | [pennydreadful/bookshelf](https://github.com/pennydreadful/bookshelf) | Ebook and audiobook collection manager (Readarr revival) | Linux x86_64, CPU |
| [`brave-sync-server`](#brave-sync-server) | [brave/go-sync](https://github.com/brave/go-sync) | Self-hosted Brave Sync server v2 (brave/go-sync) | Linux + macOS, CPU |
| [`cal-com`](#cal-com) | [calcom/cal.com](https://github.com/calcom/cal.com) | Scheduling and booking platform for self-hosting (Cal.com) | Linux, CPU |
| [`chandra-ocr`](#chandra-ocr) | [datalab-to/chandra](https://github.com/datalab-to/chandra) | OCR model converting images and PDFs into structured Markdown, HTML, and JSON | Linux x86_64, CPU |
| [`claper`](#claper) | [ClaperCo/Claper](https://github.com/ClaperCo/Claper) | Interactive live presentations from uploaded slides (self-hosted) | Linux, CPU |
| [`cloudflare-mesh`](#cloudflare-mesh) | [developers.cloudflare.com/mesh](https://developers.cloudflare.com/mesh/) | Private mesh node connector over the proprietary Cloudflare One Client | Linux, CPU |
| [`crawlab`](#crawlab) | [crawlab-team/crawlab](https://github.com/crawlab-team/crawlab) | Distributed web crawler management platform | Linux + macOS, CPU |
| [`crucible`](#crucible) | [jaedync/crucible-strix-halo](https://github.com/jaedync/crucible-strix-halo) | Native C++/HIP and Rust EXL3/FP8 inference engine for AMD Strix Halo | Linux x86_64, ROCm |
| [`dasharr`](#dasharr) | [Arcadia-Solutions/Dasharr](https://github.com/Arcadia-Solutions/Dasharr) | Dashboard of your indexers' usage | Linux + macOS, CPU |
| [`deepdetect`](#deepdetect) | [jolibrain/deepdetect](https://github.com/jolibrain/deepdetect) | Deep learning runtime, CLI and REST inference server | Linux x86_64, CPU |
| [`diskover-ce`](#diskover-ce) | [diskoverdata/diskover-community](https://github.com/diskoverdata/diskover-community) | File indexer, search and analytics platform powered by Elasticsearch | Linux, CPU |
| [`distributed-llama`](#distributed-llama) | [b4rtaz/distributed-llama](https://github.com/b4rtaz/distributed-llama) | Tensor-parallel LLM inference across networked machines (dllama) | Linux x86_64, CPU |
| [`ente-io`](#ente-io) | [ente-io/ente](https://github.com/ente-io/ente) | End-to-end encrypted photo storage and 2FA platform (self-hosted) | Linux x86_64, CPU |
| [`error-pages`](#error-pages) | [tarampampam/error-pages](https://github.com/tarampampam/error-pages) | Tiny HTTP server and static generator for pretty, themeable error pages | Linux + macOS, CPU |
| [`farmos`](#farmos) | [farmos.org](https://farmos.org) | Web-based farm management, planning, and record keeping application | Linux + macOS, CPU |
| [`fider`](#fider) | [fider.io](https://fider.io) | Open-source platform to collect and prioritize user feedback | Linux + macOS, CPU |
| [`gamehub-backlog`](#gamehub-backlog) | [goncalojbsousa/gamehub-backlog](https://github.com/goncalojbsousa/gamehub-backlog) | Game backlog tracker: track, rate and review your video game library | Linux + macOS, CPU |
| [`gamevault`](#gamevault) | [Phalcode/gamevault-backend](https://github.com/Phalcode/gamevault-backend) | Self-hosted gaming platform for DRM-free games (backend server) | Linux + macOS, CPU |
| [`gerbera`](#gerbera) | [gerbera.io](https://gerbera.io/) | UPnP/DLNA media server with web UI | Linux, CPU |
| [`get-iplayer`](#get-iplayer) | [get-iplayer/get_iplayer](https://github.com/get-iplayer/get_iplayer) | BBC iPlayer/Sounds programme downloader with web PVR manager | Linux, CPU |
| [`glass-keep`](#glass-keep) | [nikunjsingh93/react-glass-keep](https://github.com/nikunjsingh93/react-glass-keep) | Self-hosted Google Keep alternative (Glass Keep notes server) | Linux, CPU |
| [`grimmory`](#grimmory) | [grimmory.org](https://grimmory.org/) | Self-hosted digital library for ebooks, comics and audiobooks | Linux + macOS, CPU |
| [`gufo`](#gufo) | [gufo-org/gufo](https://github.com/gufo-org/gufo) | Pure C11/C++20/HIP multimodal inference engine for AMD Strix Halo (gfx1151) | Linux, ROCm |
| [`gufo-ds41`](#gufo-ds41) | [franzmoca/ds41-gufo-extension](https://github.com/franzmoca/ds41-gufo-extension) | Gufo Strix Halo engine with DeepSeek-V4.1-Flash (763B) extension | Linux, ROCm |
| [`hickory-dns`](#hickory-dns) | [hickory-dns/hickory-dns](https://github.com/hickory-dns/hickory-dns) | Safe and secure DNS server (authoritative, forwarding and stub resolver) | Linux + macOS, CPU |
| [`hipfire`](#hipfire) | [warpfront/hipfire](https://github.com/warpfront/hipfire) | Native LLM inference engine for AMD RDNA and CDNA GPUs | Linux x86_64, ROCm |
| [`huly`](#huly) | [hcengineering/huly-selfhost](https://github.com/hcengineering/huly-selfhost) | All-in-one team workspace for projects, chat, documents and collaboration | Linux, CPU |
| [`hypermind`](#hypermind) | [lklynet/hypermind](https://github.com/lklynet/hypermind) | Decentralized P2P deployment counter and ephemeral chat dashboard | Linux, CPU |
| [`icecast`](#icecast) | [icecast.org](https://icecast.org/) | Streaming media server for Ogg, Opus, WebM and MP3 audio/video | Linux + macOS, CPU |
| [`immich-power-tools`](#immich-power-tools) | [immich-power-tools/immich-power-tools](https://github.com/immich-power-tools/immich-power-tools) | Power tools for organizing your Immich library | Linux, CPU |
| [`inbox-zero`](#inbox-zero) | [elie222/inbox-zero](https://github.com/elie222/inbox-zero) | AI email assistant for Gmail and Outlook (Inbox Zero) | Linux + macOS, CPU |
| [`invokeai`](#invokeai) | [invoke-ai/InvokeAI](https://github.com/invoke-ai/InvokeAI) | Creative engine for image and video generation (InvokeAI) | Linux x86_64, CPU |
| [`itop`](#itop) | [Combodo/iTop](https://github.com/Combodo/iTop) | Web-based IT service management (ITSM) and CMDB platform | Linux + macOS, CPU |
| [`janitorr`](#janitorr) | [Schaka/janitorr](https://github.com/Schaka/janitorr) | Media library cleanup for Radarr, Sonarr, Jellyseerr and Jellyfin | Linux + macOS, CPU |
| [`jellyfin-vue`](#jellyfin-vue) | [jellyfin/jellyfin-vue](https://github.com/jellyfin/jellyfin-vue) | Alternative browser-based web client for Jellyfin (Vue.js) | Linux + macOS, CPU |
| [`jellyplex-watched`](#jellyplex-watched) | [luigi311/JellyPlex-Watched](https://github.com/luigi311/JellyPlex-Watched) | Sync watched history between Plex, Jellyfin and Emby servers | Linux, CPU |
| [`kanidm`](#kanidm) | [kanidm.com](https://kanidm.com) | Identity management server and client tools | Linux + macOS, CPU |
| [`keila`](#keila) | [keila.io](https://keila.io) | Open-source newsletter tool (email marketing campaigns and sign-up forms) | Linux + macOS, CPU |
| [`koha`](#koha) | [koha-community.org](https://koha-community.org/) | Integrated library system (ILS) with staff interface, OPAC and REST API | Linux, CPU |
| [`koito`](#koito) | [koito.io](https://koito.io/) | Self-hosted, themeable ListenBrainz-compatible music scrobbler | Linux, CPU |
| [`kyojin`](#kyojin) | [Yamz-Labs/kyojin](https://github.com/Yamz-Labs/kyojin) | Strix Halo (gfx1151) & RDNA4 EXL3/GGUF inference engine with 5 model servers | Linux x86_64, ROCm |
| [`lampa`](#lampa) | [yumata/lampa](https://github.com/yumata/lampa) | Movie and TV catalog web client for online streaming (static frontend) | Linux + macOS, CPU |
| [`lemmy`](#lemmy) | [join-lemmy.org](https://join-lemmy.org/) | Federated link aggregator and forum server for the fediverse | Linux + macOS, CPU |
| [`libosmos`](#libosmos) | [mrsirg97-rgb/libosmos](https://github.com/mrsirg97-rgb/libosmos) | HIP inference engine and OpenAI-compatible server for AMD Strix Halo | Linux x86_64, ROCm |
| [`librebooking`](#librebooking) | [LibreBooking/librebooking](https://github.com/LibreBooking/librebooking) | Open-source resource scheduling and reservation system | Linux + macOS, CPU |
| [`lightrag`](#lightrag) | [HKUDS/LightRAG](https://github.com/HKUDS/LightRAG) | Simple and fast retrieval-augmented generation server with WebUI | Linux, CPU |
| [`linuxgsm`](#linuxgsm) | [linuxgsm.com](https://linuxgsm.com) | Command-line tool for deploying and managing Linux dedicated game servers | Linux, CPU |
| [`m3u-editor`](#m3u-editor) | [m3ue/m3u-editor](https://github.com/m3ue/m3u-editor) | Self-hosted IPTV playlist and EPG editor (M3U Editor) | Linux, CPU |
| [`mantisbt`](#mantisbt) | [mantisbt.org](https://mantisbt.org) | PHP-based bug tracker with MySQL, MariaDB or PostgreSQL database | Linux + macOS, CPU |
| [`mcaptcha`](#mcaptcha) | [mcaptcha.org](https://mcaptcha.org) | Proof-of-work based, privacy respecting CAPTCHA system | Linux x86_64, CPU |
| [`mermaid-live-editor`](#mermaid-live-editor) | [mermaid-js/mermaid-live-editor](https://github.com/mermaid-js/mermaid-live-editor) | Edit, preview and share Mermaid diagrams in the browser (Live Editor) | Linux + macOS, CPU |
| [`minecraft-server`](#minecraft-server) | [minecraft.net/en-us/download/server](https://www.minecraft.net/en-us/download/server) | Official Minecraft: Java Edition multiplayer server | Linux + macOS, CPU |
| [`misp`](#misp) | [misp-project.org](https://www.misp-project.org/) | Threat intelligence sharing platform (malware information sharing) | Linux, CPU |
| [`moodle`](#moodle) | [moodle.org](https://moodle.org/) | Open-source learning management system (Moodle LMS) | Linux + macOS, CPU |
| [`musicbrainz-server`](#musicbrainz-server) | [metabrainz/musicbrainz-server](https://github.com/metabrainz/musicbrainz-server) | Web frontend and API for the MusicBrainz Database (Docker Compose wrapper) | Linux, CPU |
| [`mybibliotheca`](#mybibliotheca) | [pickles4evaaaa/mybibliotheca](https://github.com/pickles4evaaaa/mybibliotheca) | Self-hosted personal library and reading tracker | Linux + macOS, CPU |
| [`mythtv`](#mythtv) | [mythtv.org](https://www.mythtv.org/) | Open source digital video recorder (headless backend, setup and services API) | Linux, CPU |
| [`nib`](#nib) | [Chromadera/nib](https://github.com/Chromadera/nib) | C++17 HIP inference engine for Inkling 2 Mini on AMD RDNA3 | Linux x86_64, ROCm |
| [`notifuse`](#notifuse) | [notifuse.com](https://www.notifuse.com) | Self-hosted newsletter, email marketing and transactional email platform | Linux + macOS, CPU |
| [`nutify`](#nutify) | [DartSteven/Nutify](https://github.com/DartSteven/Nutify) | Web-based UPS monitoring dashboard built on Network UPS Tools | Linux, CPU |
| [`ocs-inventory-ng`](#ocs-inventory-ng) | [ocsinventory-ng.org](https://www.ocsinventory-ng.org/) | Open source IT asset and software inventory server | Linux, CPU |
| [`opencti`](#opencti) | [OpenCTI-Platform/opencti](https://github.com/OpenCTI-Platform/opencti) | Open cyber threat intelligence platform (STIX2 GraphQL API and UI) | Linux, CPU |
| [`openhands`](#openhands) | [OpenHands/OpenHands](https://github.com/OpenHands/OpenHands) | Self-hosted control center for AI coding agents and automations (Agent Canvas) | Linux + macOS, CPU |
| [`openregex`](#openregex) | [SunneV/OpenRegex](https://github.com/SunneV/OpenRegex) | Self-hosted platform for testing and debugging regular expressions | Linux, CPU |
| [`ory-dockertest`](#ory-dockertest) | [ory/dockertest](https://github.com/ory/dockertest) | Go integration-test library for ephemeral Docker-backed tests | Linux + macOS, CPU |
| [`overtalkerr`](#overtalkerr) | [mscodemonkey/overtalkerr](https://github.com/mscodemonkey/overtalkerr) | Voice interface to Overseerr, Jellyseerr and Ombi | Linux + macOS, CPU |
| [`owntone`](#owntone) | [owntone/owntone-server](https://github.com/owntone/owntone-server) | Music server for AirPlay, DAAP, Spotify, internet radio and MPD clients | Linux, CPU |
| [`peergos`](#peergos) | [peergos.org](https://peergos.org/) | Peer-to-peer encrypted file storage server and social network | Linux + macOS, CPU |
| [`pgbackweb`](#pgbackweb) | [eduardolat/pgbackweb](https://github.com/eduardolat/pgbackweb) | Effortless PostgreSQL backups with a user-friendly web interface | Linux + macOS, CPU |
| [`phanpy`](#phanpy) | [phanpy.social](https://phanpy.social) | Minimalistic opinionated Mastodon web client (PWA) | Linux + macOS, CPU |
| [`photo-gallery`](#photo-gallery) | [rigon.github.io/photo-gallery](https://rigon.github.io/photo-gallery/) | Self-hosted photo gallery with React frontend and Go server | Linux + macOS, CPU |
| [`photoview`](#photoview) | [photoview.github.io](https://photoview.github.io/) | Photo gallery for self-hosted personal servers | Linux + macOS, CPU |
| [`pipped`](#pipped) | [TeamPiped/Piped](https://github.com/TeamPiped/Piped) | Alternative privacy-friendly YouTube frontend | Linux, CPU |
| [`plausible`](#plausible) | [plausible/analytics](https://github.com/plausible/analytics) | Lightweight, privacy-friendly web analytics (Plausible Community Edition) | Linux, CPU |
| [`prefetcharr`](#prefetcharr) | [p-hueber/prefetcharr](https://github.com/p-hueber/prefetcharr) | Prefetch upcoming Sonarr episodes from Jellyfin/Emby/Plex playback | Linux + macOS, CPU |
| [`project-maya`](#project-maya) | [mw00/project-maya](https://github.com/mw00/project-maya) | Tiered MoE engine for GLM-5.3-Flash, Qwen-3.8, DeepSeek-V4.1 & MiniMax | Linux + macOS, ROCm/CUDA/Metal |
| [`proxmenux`](#proxmenux) | [MacRimi/ProxMenux](https://github.com/MacRimi/ProxMenux) | Menu-driven Proxmox VE toolkit with a live web monitoring dashboard | Linux, CPU |
| [`psono`](#psono) | [psono.com](https://www.psono.com/) | Self-hosted password manager server (Psono) | Linux, CPU |
| [`pydio-cells-home`](#pydio-cells-home) | [pydio.com](https://pydio.com/) | Self-hosted document sharing and collaboration platform (Home Edition) | Linux, CPU |
| [`readur`](#readur) | [readur/readur](https://github.com/readur/readur) | Document management and OCR platform with full-text search | Linux, CPU |
| [`redmine`](#redmine) | [redmine.org](https://www.redmine.org/) | Project management web application | Linux + macOS, CPU |
| [`rocm-runtime`](#rocm-runtime) | [ROCm/TheRock](https://github.com/ROCm/TheRock) | Shared AMD ROCm runtime libraries for GPU inference engines | Linux x86_64, ROCm runtime |
| [`rtorrent`](#rtorrent) | [rakshasa/rtorrent](https://github.com/rakshasa/rtorrent) | Ncurses BitTorrent client based on libtorrent-rakshasa | Linux + macOS, CPU |
| [`rybbit`](#rybbit) | [rybbit.com](https://rybbit.com) | Open-source, privacy-friendly alternative to Google Analytics | Linux, CPU |
| [`sillytavern`](#sillytavern) | [SillyTavern/SillyTavern](https://github.com/SillyTavern/SillyTavern) | Web UI and server for LLM roleplay and chat (SillyTavern) | Linux, CPU |
| [`soularr`](#soularr) | [soularr.net](https://soularr.net) | Connect Lidarr wanted albums to Soulseek downloads via Slskd | Linux + macOS, CPU |
| [`stremio-service`](#stremio-service) | [Stremio/server-docker](https://github.com/Stremio/server-docker) | Stremio streaming server (server.js/EngineFS) for Stremio clients | Linux + macOS, CPU |
| [`stump`](#stump) | [stumpapp/stump](https://github.com/stumpapp/stump) | Comics, manga and digital book server with OPDS support | Linux + macOS, CPU |
| [`surfsense`](#surfsense) | [surfsense.com](https://www.surfsense.com/) | Local-first AI research assistant for your documents | Linux x86_64, CPU |
| [`taggarr`](#taggarr) | [BassHous3/taggarr](https://github.com/BassHous3/taggarr) | Scan media libraries and tag shows by dub language in Sonarr | Linux + macOS, CPU |
| [`thirteen-footladder`](#thirteen-footladder) | [wasi-master/13ft](https://github.com/wasi-master/13ft) | Self-hosted 13ft paywall-bypass proxy | Linux, CPU |
| [`timetracker`](#timetracker) | [DRYTRIX/TimeTracker](https://github.com/DRYTRIX/TimeTracker) | Self-hosted time tracking, invoicing and Peppol e-invoicing web app | Linux + macOS, CPU |
| [`tldraw`](#tldraw) | [tldraw/tldraw](https://github.com/tldraw/tldraw) | Self-hosted tldraw whiteboard (upstream simple-server-example) | Linux + macOS, CPU |
| [`tryton`](#tryton) | [tryton.org](https://www.tryton.org/) | Modular ERP server (trytond) with the bundled Sao web client | Linux, CPU |
| [`vaultls`](#vaultls) | [7ritn/VaulTLS](https://github.com/7ritn/VaulTLS) | Self-hosted web app to manage mTLS certificates | Linux, CPU |
| [`vert`](#vert) | [VERT-sh/VERT](https://github.com/VERT-sh/VERT) | Convert images, audio, documents, and video in the browser (VERT) | Linux + macOS, CPU |
| [`web-opendronemap`](#web-opendronemap) | [webodm.org](https://webodm.org/) | User-friendly drone imagery processing web application | Linux, CPU |
| [`whishper`](#whishper) | [pluja/anysub](https://github.com/pluja/anysub) | Turn audio and video into subtitles with an easy web UI | Linux x86_64, CPU |
| [`whisper-asr-webservice`](#whisper-asr-webservice) | [ahmetoner/whisper-asr-webservice](https://github.com/ahmetoner/whisper-asr-webservice) | OpenAI-compatible speech recognition API based on Whisper | Linux x86_64, CPU |
| [`wygiwyh`](#wygiwyh) | [eitchtee/WYGIWYH](https://github.com/eitchtee/WYGIWYH) | Self-hosted personal finance tracker with a no-budget approach | Linux, CPU |
| [`xwiki`](#xwiki) | [xwiki.org](https://www.xwiki.org/) | Enterprise wiki platform and collaborative application runtime | Linux + macOS, CPU |
| [`yac-reader-library`](#yac-reader-library) | [YACReader/yacreader](https://github.com/YACReader/yacreader) | Headless YACReader comic library server | Linux, CPU |
<!-- END GENERATED: formula-catalog -->

### Cask catalog

<!-- BEGIN GENERATED: cask-catalog -->
| Cask | Upstream | Purpose | Platforms |
| :--- | :--- | :--- | :--- |
<!-- END GENERATED: cask-catalog -->

### Command and option map

| Formula | Installed commands | Options |
| :--- | :--- | :--- |
| `artwork-uploader-for-plex` | `artwork-uploader-for-plex` | None |
| `airconnect` | `airupnp`, `aircast` | None |
| `apache-superset` | `apache-superset` (service launcher; `db upgrade`/`init`/`fab` pass-through, `worker`, `beat`) | None |
| `alexandrie` | `alexandrie` (`backend`/`frontend` subcommands; no-arg supervises both) | None |
| `bluesky-pds` | `bluesky-pds` | None |
| `cal-com` | `cal-com` | None |
| `crawlab` | `crawlab` (`crawlab server`) | None |
| `dasharr` | `dasharr` (launcher; `dasharr backend`, `dasharr frontend`) | None |
| `crucible` | `crucible` (`serve`, `setup`, `pull`, `fetch-mtp`, `version`, `help`); engine plugins under `lib/crucible` | None |
| `distributed-llama` | `distributed-llama` (service launcher), `dllama`, `dllama-api` | None |
| `fider` | `fider` (server; `fider migrate`, `fider ping`) | None |
| `gamevault` | `gamevault` | None |
| `gufo` | `gufo`, `gufo-server`; with `--with-tools`: `gufo-kernel-bench`, `gufo-tune-hipblaslt` | `--with-tools`, `--with-znver4`, `--with-npu` |
| `gufo-ds41` | `gufo-ds41`, `gufo-ds41-server`; with `--with-tools`: `gufo-ds41-kernel-bench`, `gufo-ds41-tune-hipblaslt` | `--with-tools`, `--with-znver4`, `--with-npu` |
| `hipfire` | `hipfire`; the daemon stays at `libexec/bin/daemon` | `--with-gfx1100`, `--with-gfx1201`, `--with-gfx906` |
| `hickory-dns` | `hickory-dns` | None |
| `immich-power-tools` | `immich-power-tools` | None |
| `invokeai` | `invokeai`, `invokeai-web`, `invokeai-setup` | None |
| `kanidm` | `kanidmd`, `kanidm`, `kanidm_ssh_authorizedkeys_direct` | None |
| `kyojin` | `kyojin-serve`, `kyojin-bench`, `kyojin-convert`, `kyojin-chat`, `kyojin-setup` | `--with-rdna4` |
| `lemmy` | `lemmy_server` | None |
| `libosmos` | `osmos-api`, `osmos-serve` | `--with-npu` |
| `lightrag` | `lightrag-server` | None |
| `mantisbt` | `mantisbt` | None |
| `m3u-editor` | `m3u-editor` (service launcher; `up`, `down`, `pull`, `init-env`, `print-compose`) | None |
| `mermaid-live-editor` | `mermaid-live-editor` | None |
| `mcaptcha` | `mcaptcha` | None |
| `mythtv` | `mythbackend`, `mythtv-setup`, `mythfilldatabase`, `mythmetadatalookup`, `mythexternrecorder`, `mythfilerecorder`, `mythffmpeg`, `mythffprobe` | None |
| `nib` | `nib` | None |
| `project-maya` | Linux build outputs: `maya`, `maya-ds4`, `maya-mm3`, `maya-vision`; macOS: `maya`, `maya-metal`, `maya-vision`; all: `maya-server`, `maya-cli`, `maya-chat`, `maya-setup`; Linux tools when built: `maya-tune-hipblaslt`, `maya-peer-probe`, `maya-plan`, `maya-device`, `maya-gguf`, `maya-dequant`, `maya-load`, `maya-concurrent`, `maya-overlap` | `--with-wave64`, `--with-all-amdgpu`, `--with-cuda`, `--with-native` |
| `pgbackweb` | `pgbackweb`; `change-password` under `libexec` | None |
| `openhands` | `openhands` (launcher for Agent Canvas; `--help`/`--version`/`--info` read-only) | None |
| `prefetcharr` | `prefetcharr` (`--config <path>`) | None |
| `psono` | `psono` (server launcher; `psono migrate`, `psono manage <args>`) | None |
| `redmine` | `redmine` (server launcher; `redmine migrate`, rails pass-through) | None |
| `rocm-runtime` | None (keg-only; installs shared libraries and kernel packs) | None |
| `rtorrent` | `rtorrent` | None |
| `rybbit` | `rybbit` (all components; `backend`, `client`, `frontend`, `migrate` subcommands) | None |
| `sillytavern` | `sillytavern` | None |
| `stremio-service` | `stremio-service` | None |
| `stump` | `stump_server` | None |
| `vert` | `vert` | None |
| `tldraw` | `tldraw` | None |
| `web-opendronemap` | `web-opendronemap` (launcher; `setup`, `migrate`, `addnode` subcommands) | None |
| `whishper` | `whishper`, `whishper-serve`, `whishper-worker`, `whishper-setup` | None |
| `yac-reader-library` | `YACReaderLibraryServer` | None |

### artwork-uploader-for-plex

**Upstream:** [mscodemonkey/artwork-uploader-plex](https://github.com/mscodemonkey/artwork-uploader-plex)
**Purpose:** Web UI and scheduler that applies custom Plex artwork (movie/show posters and covers, season covers, collection posters, backgrounds, square art and episode title cards) from ThePosterDB and MediUX: scrape set/user URLs, upload artwork ZIPs or paste URLs, schedule bulk imports, and optionally receive Sonarr/Radarr webhooks, save to a Kometa asset directory or run Kometa.
**Platforms/backends:** Linux, CPU only. Upstream publishes the app as a Docker image and a source release; the formula installs the pinned `v1.7.0` release source tarball (`artwork-uploader-plex-1.7.0-source.tar.gz`) and its exact `requirements.txt` wheel closure for CPython 3.14 (the upstream Dockerfile base, so the cp314 Pillow/bcrypt/MarkupSafe/PyYAML/mypyc extension wheels match). Upstream hardcodes an all-interfaces `0.0.0.0:4567` web bind with no `--host` flag or env knob and resolves state from the process cwd; the formula patches the staged `artwork_uploader.py` to honor `ARTWORK_UPLOADER_HOST` (default `127.0.0.1`) and the installed launcher runs with `var/artwork-uploader-for-plex` as cwd with `UtilityService.get_exe_dir()` patched to return that cwd. The Plex server is external and not bundled; there is no database server (state is JSON and SQLite files under the var tree).
**Options:** None.
**Commands:** `artwork-uploader-for-plex` (service launcher; `--help`/`--version` are read-only, no arguments starts the web UI on `127.0.0.1:18151`, other arguments pass through to upstream `artwork_uploader.py`, e.g. a poster-set URL or `bulk <file>` for one-shot CLI scraping without the web server).

```bash
artwork-uploader-for-plex --version
brew services start heretek-ai/tap/artwork-uploader-for-plex
curl http://127.0.0.1:18151/api/health
```

Open `http://127.0.0.1:18151/` and configure the external Plex server in the Settings tab: its base URL and token, the TV and movie library names, artwork filters and any schedules. The web UI still starts before Plex is configured and `/api/health` answers regardless; Plex connection failures are printed as warnings until valid settings are saved. Upstream authentication is off by default: enable Basic Auth or OIDC in Settings before exposing the service beyond loopback, and front public use with your own TLS reverse proxy (TLS termination is not bundled). The brew service binds `127.0.0.1:18151` via `ARTWORK_UPLOADER_HOST`/`ARTWORK_UPLOADER_PORT` (upstream default `0.0.0.0:4567`).

State lives under `$(brew --prefix)/var/artwork-uploader-for-plex`: `config/config.json` (mode 600; holds the Plex token, OIDC client secret, webhook token, basic-auth hash and schedules), `config/.plex_client_id`, `config/asset_index.db`, `config/run_history.json`, `bulk_imports/`, `logs/` and the upload/download staging directories. `post_install_steps` seeds `var/artwork-uploader-for-plex/config/config.json` once from the pristine `share/artwork-uploader-for-plex/config.json.example` sample when absent and never overwrites an operator-edited file; `.plex_client_id` keeps the Plex device identifier stable so restarts do not register new Plex devices. Keep `config/config.json` private and back up the var tree (not in the versioned keg). Kometa asset-directory mode needs only an operator-set writable `kometa_base` path; "Run Kometa on new or updated assets" requires the Docker CLI and a reachable Docker daemon/socket running a Kometa container (upstream's Compose example mounts `docker.sock`), which this formula and standalone package do not bundle — use the asset-directory path with your own Kometa schedule instead. Plex local-media-assets mode writes beside media files and needs filesystem access to those folders.

The standalone package (`artwork-uploader-for-plex-1.7.0-linux-x86_64.tar.zst`) carries the same launcher, sources and pinned wheels with `$ORIGIN` RPATHs on every ELF: relocation rewrites the launcher's Python path to `python3.14` from PATH and defaults the var tree to `<package>/var/artwork-uploader-for-plex` (`ARTWORK_UPLOADER_VAR` still overrides). The host must provide CPython 3.14 and the usual glibc/zlib loader libraries; run `./bin/artwork-uploader-for-plex` with `ARTWORK_UPLOADER_HOST`/`ARTWORK_UPLOADER_PORT` in the environment for a non-default bind. License: upstream's `core/__version__.py` declares MIT, but the release asset ships no `LICENSE` file, so the formula records `:cannot_represent`; consult upstream for the actual terms.

### artlite

**Upstream:** [artlite-project/artlite](https://github.com/artlite-project/artlite)
**Purpose:** AMD XDNA 2 NPU (`/dev/accel/accel0`, `amdxdna`) inference engine with an MLIR-AIE JIT compiler: OpenAI- and Anthropic-compatible HTTP server (`artlite-server`), CLI (`artlite-cli`), benchmark (`artlite-bench`) and NPU probe (`artlite-probe`). Serves chat/completions, Responses and Messages APIs, embeddings (`/v1/embeddings`), reranking (`/v1/rerank`), decision models (`/v1/systemone`, `/classify`), speech (`/v1/audio/transcriptions`, `/v1/audio/speech`, `/v1/realtime`) and image generation from GGUF/checkpoint models.
**Platforms/backends:** Linux x86_64 only; requires an AMD Ryzen AI XDNA 2 NPU (Strix Point, Krackan Point or Strix Halo) with the `amdxdna` driver and access to `/dev/accel/accel0` (`render` group). Upstream is a Python 3.12–3.14 project whose `scikit-build-core`/nanobind native module is built by `uv sync --locked --no-dev`; this tap does not bundle a Python runtime or compiled extension in the keg.
**Options:** None.
**Commands:** `artlite-server` (OpenAI/Anthropic-compatible server and web chat; router mode when `-m` is omitted), `artlite-cli` (text/images/speech CLI), `artlite-bench` (llama-bench-style prompt/generation benchmark), `artlite-probe` (NPU clock, dispatch round-trip and DDR rates; `--pages`, `--kinds`, `--diagnose`).

```bash
artlite-server --help
artlite-server                             # router mode on 127.0.0.1:18160
artlite-probe                              # NPU hardware probe (~1 minute)
artlite-cli -m org/repo/model.gguf -p "Factorize x^2 + x - 6"
artlite-bench -m org/repo/model.gguf -p 1024 -n 128
```

The keg holds only locked upstream source, shell wrappers and metadata (`libexec/artlite-src`); the Python venv, compiled Artlite extension, models and JIT build cache live under `$(brew --prefix)/var/artlite` (`xdna/` runtime state, `models/`, `cache/`). The first runtime-creating invocation copies the source to `var/artlite/xdna/src-<version>` and runs `uv sync --locked --no-dev` there, creating a Python 3.12–3.14 venv under `var/artlite/xdna` and building the C++23 native module. That needs network access and 8 GiB free; preflight requires `cmake` ≥ 3.20, a C++23 compiler (GCC 14+ or Clang 19+, e.g. `g++-14`/`clang++-19`), `pkg-config` with `libdrm` development files (`libdrm-dev`), Python 3.12–3.14 and `uv`. If the host Python lacks `Python.h` (as Debian's bare `python3` can), the bootstrap lets `uv` provide a managed Python 3.13 with headers (the C++ compiler still comes from the host). `artlite-* --help` and `--version` skip setup; management is via the keg helper (`libexec/artlite-bootstrap --status|--check|--repair|--reset --yes|--log`).

The brew service binds `127.0.0.1:18160` (tap port registry; upstream defaults to `127.0.0.1:8080`). `ARTLITE_HOST`/`ARTLITE_PORT` override the wrapper defaults and explicit `--host`/`--port` flags win. The models directory defaults to `$(brew --prefix)/var/artlite/models` (`ARTLITE_MODELS_DIR` overrides; upstream default `~/.artlite/models`), the JIT build cache to `$(brew --prefix)/var/artlite/cache` (`ARTLITE_CACHE_DIR`). Router mode loads models on demand from that directory; no models are downloaded by default and no models are bundled. Logs go to `$(brew --prefix)/var/log/artlite.log`. The API has no API key by default: keep it on loopback or a trusted network, and put a TLS reverse proxy in front before exposing it. The NPU driver and `/dev/accel/accel0` belong to the host; this formula performs no passthrough, and the service sets `LimitMEMLOCK=infinity` (the host/LXC hard locked-memory limit may still need raising, e.g. `lxc.prlimit.memlock`). There is no NPU hardware live test in tap CI: formula tests cover the text-keg layout, wrapper help/version/status and no-bootstrap path only.

The standalone package (`artlite-<version>-linux-x86_64.tar.zst`) ships the same text keg with package-relative wrappers, resolves `python3` (3.12–3.14) and `uv` from PATH, and sets `ARTLITE_ALLOW_ROOT=1` so root/LXC consumers can run first-run setup (the Homebrew keg keeps the root refusal). The target host must provide `uv`, `cmake` ≥ 3.20, a C++23 compiler, `pkg-config` and `libdrm` development files, plus Python 3.12–3.14 (or let uv fetch a managed 3.13 when the system interpreter lacks headers); models and cache default under `<package>/var/artlite`. This is the package consumed by the ProxmoxVE Artlite LXC installer (`tap_pkg_install artlite`).

### airconnect

**Upstream:** [philippe44/AirConnect](https://github.com/philippe44/AirConnect)
**Purpose:** AirPlay bridge to UPnP/DLNA, Sonos/Heos and Chromecast players: `airupnp` exposes UPnP/Sonos players and `aircast` exposes Chromecast players as virtual AirPlay devices on the LAN.
**Platforms/backends:** Linux (x86_64/aarch64 dynamic binaries) and macOS (x86_64/arm64 static binaries), CPU only. The formula installs the pinned upstream `1.12.7` release zip (`AirConnect-1.12.7.zip`, sha256 verified); the Linux dynamic binaries link only the system glibc loader libraries.
**Options:** None. Editable XML configurations live at `$(brew --prefix)/etc/airconnect/airupnp.xml` and `aircast.xml`, seeded once from the pristine samples in `share/airconnect/` and preserved across upgrades.
**Commands:** `airupnp`, `aircast` (both accept `--version`/`--help` from the launcher and forward all upstream options; the brew service runs both through `airconnect-service`).

```bash
airupnp --help
airupnp -l 1000:2000 -Z -x "$(brew --prefix)/etc/airconnect/airupnp.xml"
aircast -Z -x "$(brew --prefix)/etc/airconnect/aircast.xml"
brew services start heretek-ai/tap/airconnect
```

AirConnect is a LAN multicast daemon, not a web application: there is no web UI, fixed management HTTP port, database, or login, and the tap's reserved port = 18108 is registry bookkeeping only (nothing binds it). It listens for mDNS on UDP 5353, opens the UPnP discovery socket at/above UDP 49152, and allocates dynamic RTSP/HTTP/RTP ports per bridged player (the daemon starts a per-stream audio HTTP server on a dynamic port in that range); the host/container must sit on the same LAN segment as the players and AirPlay clients (NAT, client isolation or multicast-filtering switches hide players). There is no web/TLS management endpoint to front. The brew service supervises both bridges (Bash 3.2 compatible, no `wait -n`), logging to `$(brew --prefix)/var/log/airconnect.log`; set `AIRCONNECT_SERVICES=airupnp` or `aircast` to run only one under your own supervisor. On stand-alone/Proxmox hosts, Avahi on the same segment needs `disallow-other-stacks=no` in `/etc/avahi/avahi-daemon.conf` or it claims UDP 5353 exclusively. Licence: MIT (bundled third-party components keep their own upstream licences). The standalone package (`airconnect-1.12.7-linux-x86_64.tar.zst`) ships the same launchers and `$ORIGIN/../lib`-RPATH ELFs for root consumption inside LXCs; relocation rewrites the baked config/state defaults to `<package>/var/airconnect`.

### adsb-feeder-image

**Upstream:** [dirkhh/adsb-feeder-image](https://github.com/dirkhh/adsb-feeder-image) ([adsb.im](https://adsb.im/home))
**Purpose:** Turn-key ADS-B/SDR feeder stack for tracking aircraft on 1090 MHz (and UAT 978 MHz in the US), ACARS/VDL2/HFDL, AIS ships and radiosondes, with a Flask setup/management UI that configures and orchestrates the feeder containers through Docker Compose.
**Platforms/backends:** Linux x86_64 only; CPU only (no ROCm/CUDA/Metal/Vulkan backend). Upstream's own release assets are turn-key SD-card images for Raspberry Pi, Orange Pi, NanoPi, Le Potato and x86/VM images built with CustomPiOS; the text keg packages the upstream Debian app-install stack from the pinned `v3.0.16` source tarball (the `src/modules/adsb-feeder/filesystem/root/opt/adsb` tree copied by `src/tools/app-install.sh`) plus the Flask/requests/cryptography CPython 3.12 wheel closure matching the upstream chroot install (`python3-flask`, `python3-requests`, `python3-cryptography`). Optional `push_multioutline.sh` tooling needs shapely and is not on the setup UI start path.
**Options:** None.
**Commands:** `adsb-feeder-image` (starts the Flask setup UI; `--version`, `--help`, `--check` verifies the bundled Python runtime/imports, `--prepare` syncs the app tree and seeds the runtime base then exits).

```bash
adsb-feeder-image --version
adsb-feeder-image --check
brew services start heretek-ai/tap/adsb-feeder-image
```

The brew service binds `127.0.0.1:18103` (tap port registry; upstream app mode hardcodes `0.0.0.0:1099`, images use port 80) and speaks plain HTTP; the formula patches the Flask bind to honor `ADSBIM_HOST`/`ADSBIM_PORT`, and the launcher honors `ADSB_FEEDER_IMAGE_HOST`/`ADSB_FEEDER_IMAGE_PORT`. Put your own TLS reverse proxy in front for LAN/public use and never expose the plain-HTTP bind raw to the internet. The editable runtime base defaults to `$(brew --prefix)/var/adsb-feeder-image` (override with `ADSB_FEEDER_IMAGE_BASE`/`ADSB_BASE_DIR`): on every start the launcher syncs program files from the keg and preserves operator state under `config/`, `state/`, `logs/`, `data/` and generated config files. `config/.env` is seeded mode 0600 from `share/adsb-feeder-image/env.sample` only when absent (upstream `docker.image.versions` plus version markers, `AF_WEBPORT=18103`, `AF_APP_INIT_DONE=True`); `config/config.json` and `config/.env` are preserved across upgrades. Upstream's setup app generates its own `_ADSBIM_APP_SECRET` and web-auth credentials on first use (login is disabled by default; enable it in the UI and change the password immediately). Many upstream helper scripts and compose templates hardcode `/opt/adsb`; for full container orchestration set `ADSB_FEEDER_IMAGE_BASE=/opt/adsb` (or use the ProxmoxVE LXC installer described below).

The feeder containers (ultrafeeder/readsb/tar1090, dump978, acarshub, acarsdec, airspy, sdrplay, shipfeeder, radiosonde, Dozzle, skystats, and the remaining upstream compose services) are upstream `ghcr.io` images pulled by Docker Compose and are **not bundled**. Actual reception requires Docker Engine + the Compose plugin, root privileges for the upstream system/network actions, and USB/network SDR hardware passed through to the host/container (in Proxmox VE, USB passthrough to a VM is the upstream-documented path; LXC USB passthrough is not standard). The ProxmoxVE LXC installer consumes the `adsb-feeder-image-latest` standalone release, provisions CPython 3.12 and Docker in the container, pins the runtime base at `/opt/adsb`, and gates install/update on the upstream `/running` probe (`OK`). Licence: GPL-3.0-only (see the upstream `LICENSE`); the setup stack is provided as-is with no warranty and the upstream aggregator/feed services have their own terms.
### bigbluebutton

**Upstream:** [bigbluebutton/docker](https://github.com/bigbluebutton/docker) (community-maintained Docker Compose stack for upstream [bigbluebutton/bigbluebutton](https://github.com/bigbluebutton/bigbluebutton))
**Purpose:** Open-source virtual classroom for online teaching and learning: real-time audio/video, screen and slide sharing with whiteboard annotations, polling, breakout rooms, shared notes, recordings, learning analytics dashboard, and the Greenlight web frontend.
**Platforms/backends:** Linux only; CPU only; text-keg/script-only wrapper with no ELF binaries and no bundled container images. Upstream BigBlueButton is not a single buildable binary or Homebrew formula: its canonical deployment is the Ubuntu-only `bbb-install.sh` host stack (bbb-web, Akka apps, FreeSWITCH, LiveKit, bbb-webrtc-sfu, GraphQL services, nginx, PostgreSQL, Redis, LibreOffice/Collabora, coturn, Greenlight). This formula therefore installs the pinned community `bigbluebutton/docker` commit `94534da` (branch `bbb-4.0.3`, 2026-11-21; its README reports stack version 4.0.3 while `repos/tags` pins `bigbluebutton` v4.0.2; upstream BigBlueButton latest is v4.0.8) as upstream text assets plus a self-locating launcher. The host must provide Docker Engine >= 23 with the Compose v2 plugin on PATH — Docker, images, host networking and capabilities are not bundled.
**Options:** None.
**Commands:** `bigbluebutton` (no argument or `up` starts the detached stack; `up --foreground` attaches and is what the brew service runs; `down`, `ps`/`status`, `logs [service...]`, `render` seeds and renders `docker-compose.yml` and prints its path, `config` renders then runs `docker compose config`; `--version`/`--help` are read-only and need no Docker).

```bash
bigbluebutton --version
bigbluebutton render   # seeds .env/conf if absent and prints the compose file path
bigbluebutton up       # docker compose up -d --no-build; UI on 127.0.0.1:18112
```

On first run the launcher seeds `var/bigbluebutton/.env` (mode 600) from the packaged `share/bigbluebutton/upstream/sample.env`, replacing the upstream placeholder secrets with freshly generated `SHARED_SECRET`, `RAILS_SECRET`, `POSTGRESQL_SECRET`, `LIVEKIT_SECRET`, `TURN_SECRET` and `PAGE_TOKEN_SECRET` values; the values are never printed, never regenerated over an existing file, and existing `.env` and `conf/` edits are preserved across restarts and upgrades. Fresh seeds default `DOMAIN=localhost`, `EXTERNAL_IPv4=127.0.0.1`, `ENABLE_HTTPS_PROXY=false` and `ENABLE_COTURN=false` so the loopback seed does not bind privileged ports or fetch certificates. It seeds `conf/bbb-html5.yml` and `conf/bbb-web.properties` (same content upstream `scripts/functions.sh` creates) only when absent, copies missing `mod/` and `repos/` assets from the keg, and renders upstream `docker-compose.tmpl.yml` with a small awk renderer that mirrors `scripts/generate-compose` (Go-template conditionals plus tag substitution from packaged `repos/tags` and `BBB_BUILD_TAG` from `scripts/generate-compose`, so no `jwilder/dockerize` pull is needed). The rendered YAML adds one host port mapping `127.0.0.1:18112:48087` (tap port registry port, `BIGBLUEBUTTON_HOST`/`BIGBLUEBUTTON_PORT` overridable) next to upstream's `127.0.0.1:48087:48087` nginx mapping; upstream's loopback 48081/48082 mappings, `10.7.7.1` bridge addresses, host-network LiveKit/FreeSWITCH ports, and 80/443 when the HTTPS proxy is enabled come from the upstream template. The brew service runs `bigbluebutton up --foreground` on loopback `127.0.0.1:18112` in plain HTTP — front it with your own TLS reverse proxy for LAN or public use; do not expose the plain-HTTP bind raw to the internet.

Public classrooms need more than the loopback seed: upstream's Docker stack has no NAT support and requires a public IPv4, DNS for `DOMAIN`, host networking (the compose bridge is `10.7.7.0/24`), firewall allowance for the wide media UDP ranges (LiveKit `16384-32768`, coturn `32769-65535`, FreeSWITCH), and TLS. Edit `.env` to set the public `DOMAIN` and `EXTERNAL_IPv4`, enable `ENABLE_HTTPS_PROXY=true` (the bundled Caddy automatic-HTTPS proxy on 80/443 TCP/UDP) or provide your own reverse proxy, set `ENABLE_COTURN=true` when the included TURN server is wanted, set `LETSENCRYPT_EMAIL`/SMTP/Greenlight settings as needed, and restart the service. Greenlight is enabled and stores its data in the bundled PostgreSQL/Redis containers; no default application account is seeded — create an admin with `docker compose exec greenlight bundle exec rake admin:create` from `var/bigbluebutton` (or equivalent `docker compose -f` invocation) and configure SMTP for real email. The stack pulls upstream Docker Hub images on first start (`alangecker/bbb-docker-*`, `redis:8.10-alpine`, `postgres:16-alpine`, `bigbluebutton/greenlight:v3.9.0.1`, `collabora/code:latest`, `coturn/coturn:4.18.0-alpine`, `caddy:2.11`) and uses host networking plus `NET_ADMIN`/`SYS_NICE`/`SYS_RESOURCE` capabilities; unprivileged LXCs must permit nested Docker. Runtime state (`data/`, PostgreSQL/Redis/recordings/Greenlight/Caddy state) lives under `var/bigbluebutton` and is not removed by `brew uninstall`; back up that tree together with `.env`. The standalone package (`bigbluebutton-4.0.3.20261121141321-git94534da-linux-x86_64.tar.zst`) carries the same text keg with no ELF; relocation rewrites the baked var default to `<package>/var/bigbluebutton` (`BIGBLUEBUTTON_VAR` overrides) and the host still needs Docker on PATH — point `BIGBLUEBUTTON_VAR` at a stable directory when data/secrets must survive tap updates (the ProxmoxVE installer uses `/opt/bigbluebutton/var/bigbluebutton` and `/opt/bigbluebutton/bigbluebutton.env`). Licence: LGPL-3.0-only for the packaged docker assets; the pulled upstream images keep their own licenses. This text-keg wrapper is not a turnkey replacement for upstream's Ubuntu `bbb-install.sh` production stack.

### apache-superset

**Upstream:** [apache/superset](https://github.com/apache/superset)
**Purpose:** Apache Superset: an enterprise-ready business intelligence web application for exploring and visualizing data — SQL Lab, charts, dashboards, datasets, and a React frontend on a Python/Flask backend.
**Platforms/backends:** Linux, CPU only. Upstream publishes the server as PyPI source/wheel distributions (the release pipeline compiles the React frontend into `superset/static/assets` before packaging) and Docker images, not standalone binary assets; this formula installs the pinned `6.1.0` PyPI sdist into `libexec/site-packages` with CPython 3.12 and the pinned upstream `requirements/base.txt` dependency closure plus `apache-superset-core==0.1.0` and `psycopg2-binary==2.9.9` (the upstream `postgres` extra driver, present in the default dev image), so no Node/webpack build runs. Bundled scope is core Superset, the Flask/FAB stack, Celery, Gunicorn, Selenium, and the PostgreSQL metadata driver; optional third-party database driver extras (DuckDB, BigQuery, MySQL, ClickHouse, Snowflake, ...), Chromium/Chrome for report screenshots, and the PostgreSQL/Redis servers are not bundled. The project is Apache-2.0; bundled third-party subcomponents in upstream `NOTICE` include Inter and Fira Code fonts under SIL OFL-1.1.
**Options:** None.
**Commands:** `apache-superset` (service launcher; `start` or no argument runs the Gunicorn web server; `db upgrade`, `init`, `fab ...` and other Superset CLI subcommands pass through; `worker` and `beat` run Celery).

```bash
apache-superset --version
cp "$(brew --prefix)/share/apache-superset/superset_config.py.sample" \
   "$(brew --prefix)/var/apache-superset/superset_config.py"
chmod 600 "$(brew --prefix)/var/apache-superset/superset_config.py"
$EDITOR "$(brew --prefix)/var/apache-superset/superset_config.py"
export SUPERSET_CONFIG_PATH="$(brew --prefix)/var/apache-superset/superset_config.py"
apache-superset db upgrade
apache-superset fab create-admin --username admin --email admin@example.com --password '<strong password>' --firstname Superset --lastname Admin
apache-superset init
brew services start heretek-ai/tap/apache-superset
curl http://127.0.0.1:18126/health
```

PostgreSQL and Redis are required and external, mirroring upstream's non-dev Compose stack: create a metadata database/role, run Redis on loopback or point at your server, then copy the packaged pristine sample to `var/apache-superset/superset_config.py` (mode 600), replace the placeholder `SECRET_KEY` (generate once with `openssl rand -base64 42` — keep it stable because Superset encrypts stored database credentials with it and signs sessions) and `SQLALCHEMY_DATABASE_URI`, and adjust the Redis/Celery settings if needed. The launcher refuses while the sample's placeholder `SECRET_KEY` or database password is still present, and upstream Superset also refuses its own default secret. The sample file is the only operator config path (`SUPERSET_CONFIG_PATH`); the brew service sets that path (and the loopback bind) in its environment, never secrets, so Homebrew's generated systemd unit (mode 0644) contains no credentials. Apply the schema, create the first admin user and sync roles/permissions once with the pass-through commands above; the launcher deliberately does not auto-migrate or auto-create users, and you should re-run `db upgrade` + `init` after upgrades. There are no shipped default credentials. The brew service binds `127.0.0.1:18126` (`SUPERSET_BIND_ADDRESS`/`SUPERSET_PORT`; upstream's Docker default is `0.0.0.0:8088`) with `SUPERSET_ENV=production` so rate limiting is active; front non-loopback access with your own TLS reverse proxy (the server speaks plain HTTP). Celery `worker`/`beat` (scheduled queries, alerts/reports, thumbnails, cache warm-up) are not started by the brew service — run them explicitly with the same config environment when needed. State lives under `var/apache-superset` (config, caches/uploads, Celery beat schedule) and persists across upgrades; back it up together with PostgreSQL. Full setup, security and update notes are in `brew info heretek-ai/tap/apache-superset` caveats. The standalone package (`apache-superset-6.1.0-linux-x86_64.tar.zst`) ships the same launcher, CLI shim, pinned site-packages and config sample; relocation rewrites the baked Python path to `python3.12` from PATH and defaults `SUPERSET_VAR` to `<package>/var/apache-superset`, so the host must provide CPython 3.12, the base glibc/zlib/libstdc++ loader libraries, external PostgreSQL and external Redis.

### alexandrie

**Upstream:** [Smaug6739/Alexandrie](https://github.com/Smaug6739/Alexandrie)
**Purpose:** Self-hosted extended-Markdown notes and knowledge base: a Nuxt 4 web editor and PWA (LaTeX, diagrams, tables, offline sync, teams/workspaces, OIDC SSO, public sharing) with a Go/Gin REST API and MySQL database.
**Platforms/backends:** Linux + macOS, CPU only. Upstream distributes a Docker Compose stack (MySQL 8, RustFS S3, Go backend, Nuxt frontend); the formula builds the Go backend and Nuxt frontend from the pinned `v8.14.4` source tarball mirroring the upstream Dockerfiles (`go build` with the embedded config/migrations; `bun install --frozen-lockfile` + `bun run build` on Node 26), patches the backend listen from all interfaces to loopback, and adds a Nitro routeRule proxying `/api/**` same-origin to the internal backend on `127.0.0.1:18201`.
**Options:** None.
**Commands:** `alexandrie` (service launcher; `backend`/`frontend` subcommands run one component, `--help`/`--version` are read-only).

MySQL/MariaDB is external and not bundled: create the database and user, then supply the five `DATABASE_*` variables and `JWT_SECRET` through the per-service `alexandrie.env` file documented in the formula caveats. The backend applies its embedded golang-migrate migrations at startup (there is no separate migrate command), so back up the database before upgrades. Optional S3-compatible object storage (upstream RustFS) is not bundled: while `MINIO_ENDPOINT`/`MINIO_PUBLIC_URL`/`MINIO_ACCESSKEY`/`MINIO_SECRETKEY` are unset the app runs with notes and workspaces only, and file/avatar uploads plus ZIP import/export/backup stay disabled; point `MINIO_*` at an external S3-compatible service (RustFS, MinIO, Garage, AWS) and set `NUXT_PUBLIC_BASE_CDN`/`NUXT_PUBLIC_CDN_ENDPOINT` to enable them. The launcher refuses Node majors other than 26 (the upstream Dockerfile runtime pin).

The brew service binds `127.0.0.1:18123` (`HOST`/`PORT`; upstream's Docker defaults are frontend 8200 and backend 8201) and logs to `$(brew --prefix)/var/log/alexandrie.log`. No default account is seeded: register the first user at `/signup` on loopback, then optionally put that account's user ID (query `SELECT id, username FROM users;` in MySQL) in `ADMIN_ACCOUNTS` and restart so startup grants the application admin role. Set `CONFIG_DISABLE_SIGNUP=true` (and optionally `NUXT_PUBLIC_CONFIG_DISABLE_SIGNUP_PAGE=true`) once your accounts exist. `FRONTEND_URL` and `NUXT_PUBLIC_BASE_URL` default to `http://127.0.0.1:18123` and drive password-reset links, CORS and canonical/i18n metadata (`NUXT_PUBLIC_I18N_BASE_URL` defaults to the same origin); set them to your public `https://` origin and `ALLOW_UNSECURE=false` behind a TLS reverse proxy, and leave `COOKIE_DOMAIN` empty for host-only cookies on the single same-origin port. The extra `OIDC_<n>_*`, `SMTP_*`, `CONFIG_DISABLE_NATIVE_LOGIN` and feature-flag variables from upstream's `.env.example` are honoured from the same env file. On Linux, `brew services` merges a mode-600 env file into a mode-0644 generated unit, so on a multi-user host run `alexandrie` directly with a shell-sourced private env file instead. Verify a running instance with `curl http://127.0.0.1:18123/api/auth/oidc/providers` (HTTP 404 with a JSON status when OIDC is unconfigured, HTTP 200 when configured; either proves the Nitro proxy and backend are up). The standalone package (`alexandrie-8.14.4-linux-x86_64.tar.zst`) ships the same launcher/app tree for root consumption inside LXCs and resolves Node 26 from `PATH`; its relocation rewrites the baked node path to `node` and the var default to `<package>/var/alexandrie`. Licence: MIT.
### bluesky-pds

**Upstream:** [bluesky-social/pds](https://github.com/bluesky-social/pds)
**Purpose:** Self-hosted Bluesky Personal Data Server (AT Protocol PDS): accounts, repositories, and blob storage federating with the AT Protocol network (TypeScript/Node, SQLite).
**Platforms/backends:** Linux x86_64, CPU only. Upstream ships this service only as a Docker image; the formula mirrors the upstream Dockerfile build from the pinned `v0.4.5069` source tarball (`service/` plus `pnpm install --production --frozen-lockfile`, pinning `@atproto/pds` 0.5.69) and runs it on the Homebrew `node@24` runtime (the upstream Dockerfile major, so the `better-sqlite3` addon ABI matches). The compose-only Caddy TLS proxy, `goat` admin CLI, and watchtower are not bundled.
**Options:** None.
**Commands:** `bluesky-pds` (service launcher).

```bash
# First start only: generate the secrets once and save them (mode 600).
# On every later start, reuse this same file for an existing data
# directory -- never regenerate PDS_JWT_SECRET / the PLC key in a new
# shell (a new JWT secret invalidates existing access tokens; a new
# PLC key mismatches the rotation key recorded for existing accounts).
umask 077
mkdir -p "$HOME/.config/bluesky-pds"
env_file="$HOME/.config/bluesky-pds/manual.env"
if [[ ! -f "$env_file" ]]; then
  {
    echo "PDS_HOSTNAME=pds.example.com"
    echo "PDS_JWT_SECRET=$(openssl rand -hex 32)"
    echo 'PDS_ADMIN_PASSWORD="<strong password>"'
    echo "PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX=$(openssl rand -hex 32)"
  } >"$env_file"
  chmod 600 "$env_file"
  # Edit PDS_ADMIN_PASSWORD in "$env_file" (quote it if it contains
  # spaces or shell-special characters) before the first start.
fi
set -a; . "$env_file"; set +a
bluesky-pds
```

`bluesky-pds` runs in the foreground, so run the health check from another terminal while it is running:

```bash
curl http://127.0.0.1:18017/xrpc/_health
# The HTTPS form additionally requires DNS for the domain plus your
# own TLS reverse proxy (not bundled) in front of port 18017:
curl https://pds.example.com/xrpc/_health
```

Four `PDS_*` variables are required before the service can start (the public hostname, the JWT secret, the admin password, and the PLC rotation key, named in the formula caveats); for the brew service they come from the per-service `bluesky-pds.env` file documented in the formula caveats, never from the formula itself, and that file persists the generated secrets across restarts (reuse exactly those values for an existing data directory). Mode 600 on that file is only the condition for Homebrew to accept it: on Linux, `brew services` merges its values into the generated systemd user unit and installs that unit mode `0644`, so mode 600 does not protect the admin password, JWT secret, or PLC rotation key from other local users who can traverse your home directory. Keep those values out of any file other local users can read — on a multi-user host, run `bluesky-pds` directly with a shell-sourced mode-600 env file (as above) instead of via the brew service. Data lives under `var/bluesky-pds` (`account.sqlite`, `sequencer.sqlite`, `did_cache.sqlite`, `actors/`, `blocks/`; kept mode `0700` by the launcher), overridable with `PDS_DATA_DIRECTORY`/`PDS_BLOBSTORE_DISK_LOCATION`. The service listens on `PDS_PORT=18017` via the brew service (upstream Docker default 3000, library default 2583); upstream's `listen(port)` exposes no host knob, so the port binds all interfaces rather than loopback — front it with your own TLS reverse proxy and firewall (upstream's compose stack puts Caddy in front for the same reason) and give the domain an A record plus a wildcard subdomain A record. A pristine upstream `sample.env` installs to `share/bluesky-pds/sample.env`. The standalone package (`bluesky-pds-0.4.5069-linux-x86_64.tar.zst`) carries the same keg with `$ORIGIN` RPATHs on every ELF (including the `better-sqlite3` `.node` addon); it resolves Node 24.x from PATH on the target host (the launcher enforces major 24, matching the packaged `better-sqlite3` addon) and defaults state to `<package>/var/bluesky-pds` (the Homebrew keg defaults to the brew prefix `var/`).
### bookshelf

**Upstream:** [pennydreadful/bookshelf](https://github.com/pennydreadful/bookshelf)
**Purpose:** Ebook and audiobook collection manager for Usenet and BitTorrent users (a revival of the retired Readarr): monitors authors/RSS feeds, grabs, sorts and renames books from indexers and download clients configured in the web UI.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes only Docker images (hardcover/softcover tags) and no GitHub releases or tags, so the formula builds the pinned develop commit from source, mirroring upstream's CI: Yarn 1.x + webpack frontend, then a `PublishAllRids` .NET publish for linux-x64 (net6.0 self-contained, bundling the .NET 6 runtime via NuGet targeting packs). The build uses the `dotnet@8` SDK because `dotnet@6` is no longer published by homebrew-core, and Node 24 because `node@20` is disabled there.
**Options:** None.
**Commands:** `bookshelf` (launcher and brew service; data directory, metadata provider and optional PostgreSQL are configured through environment variables, see below).

```bash
brew services start heretek-ai/tap/bookshelf
curl http://127.0.0.1:18153/
```

The service binds `127.0.0.1:18153` via `Readarr__Server__BindAddress`/`Readarr__Server__Port` in its environment (the launcher defaults are the same, and environment values override `config.xml`; upstream defaults to binding `*` on port 8787), and logs to `var/log/bookshelf.log`. Data lives under `var/bookshelf` (`config.xml`, the SQLite `readarr.db`/`logs.db`/`cache.db` databases and application logs; `BOOKSHELF_DATA_DIR` overrides it and must be absolute). Complete the first-run setup in the web UI immediately, and enable authentication before any non-loopback use, such as a TLS reverse proxy in front of the loopback port. A fresh install has no authentication method and accepts anonymous requests until one is set. Metadata defaults to the Hardcover variant (`METADATA_URL=https://hardcover.bookinfo.pro`, `HARDCOVER=true`); set `METADATA_URL=https://api.bookinfo.pro` and `HARDCOVER=false` in the service environment file for the Goodreads-based softcover variant (note the standard metadata profile is created on first start, and hardcover metadata is not backward-compatible with existing Readarr databases). With no Postgres host configured the embedded SQLite databases are used; to use PostgreSQL, create the three databases beforehand and set the `Readarr__Postgres__*` variables documented in the formula caveats. Homebrew copies the brew-services env file's values into the generated systemd user unit as `Environment=` lines and installs that unit mode `0644`, so the env file's mode 600 does not protect the password; on multi-user hosts do not set `Readarr__Postgres__Password` through `brew services`, and instead run `bookshelf` directly from a shell sourcing a mode-600 env file as in the [`bluesky-pds`](#bluesky-pds) guidance. Keep the password out of `config.xml`. On Linux the app loads `libsqlite3.so.0` by soname and .NET globalization libraries best-effort, so `sqlite` and `icu4c@79` are runtime dependencies and the launcher prepends their lib directories to `LD_LIBRARY_PATH`. The built-in self-updater is disabled (external update mechanism, as in upstream's Docker image); update with `brew upgrade bookshelf`. On platforms other than Linux x86_64, use the upstream Docker image `ghcr.io/pennydreadful/bookshelf:hardcover`.

### brave-sync-server

**Upstream:** [brave/go-sync](https://github.com/brave/go-sync)
**Purpose:** Brave Sync Server v2 (Go): self-hosted sync-protocol endpoint for Brave browsers (`POST /v2/command/` Commit and GetUpdates protobuf requests, `GET /health-check`, `GET /metrics`), letting a household keep bookmarks/settings/sync data off Brave's hosted servers.
**Platforms/backends:** Linux and macOS, CPU only. Upstream publishes no binary release assets (the v0.1.21 release is from 2023 and assets-free; distribution is the Docker image) and its latest tag is years behind master, so the formula builds the pinned upstream master commit `76745a639255` (2026-11-06, `go.mod` Go 1.25) from source with `CGO_ENABLED=0`, mirroring the upstream Dockerfile's `go build` and `-X` version/commit ldflags. The formula patches the single hardcoded listener line in `server/server.go` (`port := ":8295"`, all interfaces, no env knob) to honor `GOSYNC_LISTEN_ADDR` (falling back to upstream's `:8295`).
**Options:** None.
**Commands:** `brave-sync-server` (`--help`/`--version` are read-only and create no state; no arguments runs the foreground server).

```bash
brave-sync-server --version
brave-sync-server --help
brew services start heretek-ai/tap/brave-sync-server
curl http://127.0.0.1:18110/health-check
```

The brew service binds loopback `127.0.0.1:18110` (the tap port registry port; upstream defaults to all interfaces on `:8295`) and logs to `$(brew --prefix)/var/log/brave-sync-server.log`. The launcher seeds the editable, mode-0600 environment file `$(brew --prefix)/var/brave-sync-server/brave-sync-server.env` from the pristine sample `share/brave-sync-server/brave-sync-server.env.example` on first start only and never overwrites an operator-edited file; set `BRAVE_SYNC_SERVER_HOST`/`BRAVE_SYNC_SERVER_PORT` (or `GOSYNC_LISTEN_ADDR`, which overrides both) there and restart the service. Two external datastores are required and not bundled: DynamoDB (upstream's docker-compose uses DynamoDB Local at `AWS_ENDPOINT=http://127.0.0.1:8000` with `AWS_REGION`/`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` and `TABLE_NAME`, created from the pinned `share/brave-sync-server/table.json` schema including the `ClientIDDataTypeMtimeIndex` GSI and the `ExpirationTime` TTL) and Redis (`REDIS_URL` is parsed by upstream as a comma-separated `host:port` list with no AUTH password; `ENV=local` selects the standalone client, otherwise a cluster client). The server speaks plain HTTP with no TLS listener and has no admin UI, account database or default credentials: Brave clients generate and sign their own ed25519 access tokens (one-day expiry, optional `BLOCKED_CLIENT_IDS`). Keep the loopback port behind your own TLS reverse proxy for any LAN/public use and keep Redis loopback-only; uninstalling the formula does not delete the env file or any external datastore. The standalone package (`brave-sync-server-0.1.21.20261106223504-git76745a6-linux-x86_64.tar.zst`) ships the statically linked Go binary (`libexec/brave-sync-server.real`, no host dynamic libraries) plus the self-locating launcher and env sample; relocation (`relocate_brave_sync_server`) rewrites the var default to `<package>/var/brave-sync-server` and creates the staged var directory. Licence: MPL-2.0.
### cal-com

**Upstream:** [calcom/cal.com](https://github.com/calcom/cal.com)
**Purpose:** Scheduling and booking platform (Next.js monorepo): public booking pages, teams/organizations, workflows, routing forms, and calendar/video app-store integrations, backed by Prisma/PostgreSQL.
**Platforms/backends:** Linux only, CPU only. Upstream ships no release binaries (only Docker images); the formula mirrors the upstream Dockerfile builder stage from the pinned `v6.2.0` source tarball (Yarn 4.12.0 install, `@calcom/trpc` + `@calcom/embed-core` builds, app-store statics, `BUILD_STANDALONE=true` Next build) and stages the standalone output in the keg. Upstream's `turbo prune --docker` output is unused by their own Dockerfile and does not build at this revision, so the full-tree build is used.
**Options:** None.
**Commands:** `cal-com` (service launcher over the standalone server).

PostgreSQL is external and not bundled. Create the database, apply the pinned schema once, then start the service (the two secrets are generated once and supplied via the `brew services` env file documented in the formula caveats):

```bash
export DATABASE_URL='postgresql://user:pass@host:5432/calendso'
export DATABASE_DIRECT_URL='postgresql://user:pass@host:5432/calendso'
node "$(brew --prefix)/opt/cal-com/libexec/app/node_modules/prisma/build/index.js" migrate deploy --schema "$(brew --prefix)/opt/cal-com/share/cal-com/prisma/schema.prisma"
brew services start cal-com   # web UI on 127.0.0.1:18020
```

The brew service binds `127.0.0.1:18020` (`HOSTNAME`/`PORT`); upstream's Docker default is port 3000. Three environment variables are required (`DATABASE_URL`, `NEXTAUTH_SECRET`, `CALENDSO_ENCRYPTION_KEY`); `DATABASE_DIRECT_URL` defaults to `DATABASE_URL`. Set `NEXT_PUBLIC_WEBAPP_URL` in the service env file to the public URL before the first start: the launcher rewrites the build placeholder in the staged static chunks on first start only (mirroring upstream's `replace-placeholder.sh`), and fronting the loopback port with a TLS reverse proxy is the operator's job. On first launch the app redirects to `/auth/setup` to create the first admin account. Upstream's Docker `start.sh` auto-runs migrations and a deprecated E2E-only app-store seed on every boot; this build instead documents the one-time migrate command above (idempotent, re-run after upgrades) and does not bundle the deprecated seed. All Cal.com data lives in PostgreSQL; uninstalling the formula does not drop the database.

### chandra-ocr

**Upstream:** [datalab-to/chandra](https://github.com/datalab-to/chandra)
**Purpose:** Chandra OCR 2: converts images and PDFs into structured Markdown, HTML, JSON layout chunks and extracted images while preserving tables, forms, handwriting, math and reading order, with a bundled CLI and zero-extra-dependency local web viewer.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes no release binary assets (source, PyPI wheels and Docker images only), so the formula builds from the pinned `v0.3.0` source tarball mirroring the base `pip install chandra-ocr` (no `hf` extra): the `uv.lock`-pinned base dependency closure is installed as CPython 3.12 wheels into `libexec/site-packages` with `uv --only-binary :all:`, the upstream `chandra/` package tree is staged under `libexec`, and Pillow's `libz.so.1` NEEDs are pointed at brewed `zlib-ng-compat` (Pillow's `pillow.libs/*` siblings get `$ORIGIN`). OCR inference is external; no vLLM server and no model weights are bundled.
**Options:** None.
**Commands:** `chandra` (upstream CLI converter), `chandra_app` (local web viewer / service), `chandra_vllm` (upstream Docker/Podman NVIDIA vLLM launcher helper).

```bash
chandra --version
chandra_app --help
brew services start heretek-ai/tap/chandra-ocr   # viewer on http://127.0.0.1:18147/
curl --max-time 5 http://127.0.0.1:18147/info
```

The brew service binds `127.0.0.1:18147` (`CHANDRA_HOST`/`CHANDRA_PORT`, upstream default `127.0.0.1:8000`). The viewer has **no authentication** and speaks plain HTTP while accepting document uploads, so keep it on loopback or front it with your own TLS reverse proxy on the same host; do not expose the bind raw. All three launchers source an optional operator env file (`CHANDRA_ENV_FILE`, default `var/chandra-ocr/chandra-ocr.env`) when present; the pristine sample is `share/chandra-ocr/chandra-ocr.env.example` and is never copied automatically:

```bash
cp "$(brew --prefix)/opt/chandra-ocr/share/chandra-ocr/chandra-ocr.env.example" \
   "$(brew --prefix)/var/chandra-ocr/chandra-ocr.env"
chmod 600 "$(brew --prefix)/var/chandra-ocr/chandra-ocr.env"
```

Set `VLLM_API_BASE`, `VLLM_API_KEY` (or `EMPTY`) and `VLLM_MODEL_NAME` there to point at a reachable OpenAI-compatible vLLM server serving `datalab-to/chandra-ocr-2` (upstream tests `vllm/vllm-openai:v0.17.0`; first server load pulls about 10.6 GB of weights into the server's Hugging Face cache). Without a reachable server `GET /info` still answers liveness probes, but OCR uploads and `chandra` conversion fail. Keep any real API key in that mode-600 file, not in the brew-services environment file (Homebrew merges the latter into the generated systemd unit mode 0644). Not bundled: the upstream `hf` extra (`torch`, `torchvision`, `transformers`, `accelerate`; multi-GB CUDA wheels on PyPI), so the local `chandra --method hf` backend is unavailable and the `chandra_vllm` helper requires host Docker or Podman plus an NVIDIA GPU (not usable inside an unprivileged LXC); use an external vLLM server. Licence: the repository code is Apache-2.0, but the `datalab-to/chandra-ocr-2` model weights are under the modified AI Pubs OpenRAIL-M licence (`MODEL_LICENSE` in the tarball) with use restrictions and attribution/share-alike terms, and upstream states commercial self-hosting requires a licence — review before production use. The standalone package (`chandra-ocr-0.3.0-linux-x86_64.tar.zst`) carries the same launchers, package sources and cp312 wheels with the python path relocated to `python3.12` on PATH and the var tree defaulted to `<package>/var/chandra-ocr` (`CHANDRA_VAR` overrides); the host must provide CPython 3.12, glibc and a system `libz.so.1`.
### claper

**Upstream:** [ClaperCo/Claper](https://github.com/ClaperCo/Claper)
**Purpose:** Interactive live presentations from uploaded slides (self-hosted): attendees join from their phones by event code and answer live polls, with PDF/PPT slide conversion to images.
**Platforms/backends:** Linux only, CPU only. Upstream ships no release binaries (only Docker images); the formula mirrors the upstream Dockerfile builder stage from the pinned `v3.3.0` source tarball (Elixir 1.18.4 on Erlang/OTP 28, npm assets, `mix release`) and stages the release with its bundled ERTS in the keg.
**Options:** None.
**Commands:** `claper` (`start` default; also `migrate`, `seed`, `remote`, `stop`; `--help`/`--version` are read-only).

PostgreSQL is external and not bundled. Create the database, export the two required secrets, then apply the pinned schema + seed once:

```bash
export DATABASE_URL='postgres://claper:CHANGE_ME@host:5432/claper'
export SECRET_KEY_BASE='<openssl rand -base64 48 output>'
claper migrate
claper seed
```

`claper migrate` runs the release's `Claper.Release.migrate/0` and `claper seed` runs `Claper.Release.seeds/0` (the upstream Docker CMD tasks), both idempotent; re-run migrate after upgrading. The seed creates the default admin `admin@claper.co` / `claper` when no users exist — log in and change that password immediately. For the brew-managed service, supply both variables through a private mode-600 env file at `var/claper.env`; the service unit carries only its path (`CLAPER_ENV_FILE`) and the launcher parses the file at runtime without shell evaluation, keeping secrets out of the mode-0644 unit and preserving percent-encoded URLs (see `brew info heretek-ai/tap/claper` caveats; never commit them to the formula), then `brew services start heretek-ai/tap/claper`. The service binds `127.0.0.1:18041` (`LISTEN_IP`/`PORT`/`BASE_URL`; upstream's default is `0.0.0.0:4000`); set `BASE_URL` to your public URL before first use (baked into generated URLs, cookies and the endpoint config at boot, so a change needs a restart) and front the loopback port with your own TLS reverse proxy. Slide conversion needs host tools the keg cannot bundle: Ghostscript (`gs`) and ImageMagick (`magick`/`convert`) are brewed runtime deps, but LibreOffice (`libreoffice`/`soffice`) has no Homebrew formula or cask — install it from your OS package manager for PPT/PPTX uploads (PDF uploads need only the first two). Uploaded slides live under `var/claper/uploads` (`PRESENTATION_STORAGE_DIR` relocates both the conversion writes and the `/uploads` serving at boot; `PRESENTATION_STORAGE=s3` plus the `S3_*` variables from upstream's `.env.sample` is supported unchanged). The service logs to `var/log/claper.log`. The standalone package (`claper-3.3.0-linux-x86_64.tar.zst`) ships the same release with `$ORIGIN`-relative ERTS paths for root consumption inside LXCs; the host must additionally provide PostgreSQL (`DATABASE_URL`), `gs`, `magick`/`convert`, `libreoffice`/`soffice` for PPT/PPTX, the usual glibc loader libraries, and a `libcrypto.so.4` provider (OpenSSL 4; most distributions ship only `libcrypto.so.3`, so copy or symlink the brewed `openssl@4` `libcrypto.so.4` into the host loader path, e.g. `/usr/local/lib`, and run `ldconfig`). Erlang distribution defaults off (`RELEASE_DISTRIBUTION=none`); `remote`/`stop` require an explicit `sname`/`name` opt-in plus a private per-install `RELEASE_COOKIE`.

### cloudflare-mesh

**Upstream:** [Cloudflare Mesh](https://developers.cloudflare.com/mesh/) (headless Cloudflare One Client `cloudflare-mesh` package from [pkg.cloudflareclient.com](https://pkg.cloudflareclient.com/); no public source repository or GitHub release feed)
**Purpose:** Runs a Cloudflare Mesh node (formerly WARP Connector): a Linux server joins your Cloudflare Zero Trust private network with its own Mesh IP (100.96.0.0/12) so peers, devices, and Workers VPC can reach it or private subnets advertised through it by TCP, UDP, or ICMP through Cloudflare's MASQUE network.
**Platforms/backends:** Linux only (x86_64 standalone package; upstream client also supports arm64), CPU only. Upstream's Cloudflare One Client is proprietary/closed-source and distributed only as the `cloudflare-mesh` Debian/RPM package or the `cloudflare/mesh` container image. This formula is a pure text-keg wrapper with no ELF and bundles no Cloudflare binaries: its pinned URL is the official trixie amd64 `.deb` whose SHA-256 records the upstream version reference (`using: :nounzip`), and `bin/cloudflare-mesh` only orchestrates the operating system's apt-installed `warp-svc`/`warp-cli`.
**Options:** None.
**Commands:** `cloudflare-mesh` (`start` default; also `status`, `connect`, `disconnect`, `registration-show`, `registration-delete`; `--help`/`--version` are read-only). All commands except help/version pass through to `warp-cli`.

Install the upstream client first from Cloudflare's apt repository (it provides `warp-svc`, `warp-cli`, and the `warp-svc.service` daemon), and pass `/dev/net/tun` through in a container:

```bash
curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg | sudo gpg --yes --dearmor -o /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ $(. /etc/os-release && echo $VERSION_CODENAME) main" | sudo tee /etc/apt/sources.list.d/cloudflare-client.list
sudo apt-get update && sudo apt-get install -y cloudflare-mesh
```

Create a Mesh node in the Cloudflare dashboard (Networking > Mesh > Add participant > Add node) or via `cf mesh nodes create` and copy its connector token (starts with `eyJhIjoi`). Store the token in a private mode-600 env file containing only `MESH_NODE_TOKEN=<token>` (comments and blank lines are allowed), then start the service:

```bash
env_file="$(brew --prefix)/var/cloudflare-mesh.env"
install -m 600 /dev/null "$env_file"
$EDITOR "$env_file"          # add: MESH_NODE_TOKEN=<your token>
brew services start heretek-ai/tap/cloudflare-mesh
cloudflare-mesh status       # expects: Status update: Connected
```

The brew service carries only `CLOUDFLARE_MESH_ENV_FILE` in its generated unit, never the token: keeping the secret out of Homebrew's mode-0644 `services/cloudflare-mesh.env` merge and parsing the file line-by-line without shell evaluation. `cloudflare-mesh start` registers the node once with `warp-cli --accept-tos connector new <token>` when no registration exists, calls `warp-cli connect`, and follows `warp-cli --listen` while the upstream `warp-svc` daemon holds registration state under `/var/lib/cloudflare-warp`; the upstream client reconnects after reboots. A sample placeholder lives at `share/cloudflare-mesh/cloudflare-mesh.env.example`.

Cloudflare Mesh opens **no local listening port**: the node is an outbound connector, so tap port 18106 is reserved in `scripts/port_registry.json` only (`configurable: false`) and nothing listens on it. There is no local HTTP/TLS endpoint to expose; outbound firewall rules must allow Cloudflare's WARP ports/IPs. The node's own Mesh IP is reachable without IP forwarding; advertising CIDR routes needs forwarding and the sysctl file applied with `sysctl -p <file>` (inside an unprivileged LXC `sysctl --system` fails):

```bash
printf 'net.ipv4.ip_forward = 1\nnet.ipv6.conf.all.forwarding = 1\nnet.ipv6.conf.all.accept_ra = 2\n' | sudo tee /etc/sysctl.d/99-zzz-cloudflare-warp-connector.conf
sudo sysctl -p /etc/sysctl.d/99-zzz-cloudflare-warp-connector.conf
```

Account requirements: a Zero Trust organization with an active subscription (the Free plan works); a Mesh-node device profile using MASQUE (the default) with Split Tunnels in Include mode routing `100.96.0.0/12` through Cloudflare; unique device IPs, Mesh/offramp connectivity, TCP/UDP Gateway proxying, and the Cloudflare One Client in Traffic and DNS mode. Hostname routes, IPv6 CIDR routes, and high availability do not work with a WireGuard device profile. Do not run a Mesh node in the same container as `cloudflared`: the node captures outbound traffic and breaks cloudflared's connections. Logs come from the upstream daemon (`journalctl -u warp-svc`); updating the upstream client is an apt operation (`apt-get update && apt-get install --only-upgrade -y cloudflare-mesh`), while a tap bottle update only refreshes this wrapper and its caveats.

The standalone package (`cloudflare-mesh-2026.9.3927.0-linux-x86_64.tar.zst`, see `pkg/packages.json`) ships only the same text-keg wrapper (`bin/cloudflare-mesh` -> `libexec/cloudflare-mesh`) and env sample for root consumption inside LXCs; relocation rewrites the baked var default to `<package>/var/cloudflare-mesh`. It still requires the OS `cloudflare-mesh` package from pkg.cloudflareclient.com (the ProxmoxVE LXC installer installs it with the Cloudflare apt repository and passes `/dev/net/tun` through with `var_tun=yes`), a real operator token, and a MASQUE Mesh-node profile. Until the standalone artifact is published to Heretek-AI/homebrew-tap, the LXC installer and updater fail closed pinning the exact version.

Licence honesty: the upstream Cloudflare One Client (`cloudflare-mesh`) is proprietary/closed-source (its Debian control records `License: unknown`) and subject to Cloudflare's terms; no Cloudflare binary is redistributed by this formula or standalone package. Only the tap's own wrapper scripts are installed here; review Cloudflare's terms before production use.
### crawlab

**Upstream:** [crawlab-team/crawlab](https://github.com/crawlab-team/crawlab)
**Purpose:** Distributed web crawler management platform: API server, gRPC node service, and task scheduler/runner for spiders written in any language.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships no release binaries, so the formula builds the Go node binary from the pinned `v0.6.4` source tarball, applying upstream's `v0.6.4` crawlab-core patch (Git-credential redaction) to the pinned core module exactly as upstream's Dockerfile does.
**Options:** None.
**Commands:** `crawlab server` (alias `s`) starts a master or worker node (`CRAWLAB_NODE_MASTER=Y|N`, default master); for direct (non-service) launches, follow the working-directory and loopback-bind requirements in the paragraph below.

```bash
crawlab --help
crawlab server --help
```

The keg contains the Go node binary only: upstream's web UI (nginx serving `/app/dist`) and embedded SeaweedFS filer are parts of the upstream container image, not of the Go build, and are not bundled. MongoDB is required and external (all node state lives there; defaults `localhost:27017`, database `crawlab_test`, settable via `CRAWLAB_MONGO_HOST`/`CRAWLAB_MONGO_PORT`/`CRAWLAB_MONGO_DB`/`CRAWLAB_MONGO_USERNAME`/`CRAWLAB_MONGO_PASSWORD`/`CRAWLAB_MONGO_AUTHSOURCE`), and spider file sync needs a reachable SeaweedFS filer (`CRAWLAB_FS_FILER_PROXY` environment variable / `fs.filer.proxy` YAML key, default `http://localhost:8888`; the service sets `CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer` so the master reaches its own API endpoint instead of upstream's `http://localhost:8000/filer` default — update that URL when changing the API endpoint, as the proxy alone does not change it). Supply MongoDB credentials and strong `grpc.authKey`/`fs.filer.authKey` values (never the upstream default `"Crawlab2021!"`) in the private config file the node reads itself — `var/conf/config.yml` (mode 600) for the brew service, whose working directory is `var` (the core loads `./conf/config.yml` relative to its working directory, so that path is only read when launched from `var`) — never in the `brew services` env file `services/crawlab.env`, which Homebrew serializes into the generated service file (mode 0644); see `brew info heretek-ai/tap/crawlab` caveats. The brew service runs a master node on loopback, API `127.0.0.1:18019` (upstream default `0.0.0.0:8000`) and gRPC `127.0.0.1:9666`; workers on other hosts need those binds (and their `CRAWLAB_FS_FILER_URL`) overridden as non-secret service env vars, with matching auth keys in each node's private config file. Local task storage defaults upstream to `~/crawlab_workspace` and `~/crawlab_repo`; the service points `CRAWLAB_FS_WORKSPACE_PATH`/`CRAWLAB_FS_REPO_PATH` (the `fs.workspace.path`/`fs.repo.path` keys the pinned core reads) at `var/crawlab/{workspace,repo}` instead — there is no local spiders directory, as the core's fs path base is the remote SeaweedFS `/fs` prefix. Task logs default upstream to `/var/log/crawlab` (unwritable for a normal user, and not covered by the service's daemon `log_path`), so the build patches the file log driver to honour `log.dir` and the service sets `CRAWLAB_LOG_DIR=var/crawlab/logs` (created at install time), shared by the task-stats writer and the task-log API reader (`log.dir` in the private config file applies only when `CRAWLAB_LOG_DIR` is unset, i.e. direct runs, because the service-set environment variable takes precedence over YAML). The standalone package (`crawlab-0.6.4-linux-x86_64.tar.zst`) carries the same binary with `$ORIGIN` RPATH for root consumption inside LXCs; it has no brew service, service env file, or `var/conf/config.yml` — extract it, create `./conf/config.yml` (mode 600, with the same MongoDB credentials and strong auth keys) in the directory you launch from, `cd` there, export the loopback settings in your shell (`CRAWLAB_SERVER_HOST=127.0.0.1`, `CRAWLAB_SERVER_PORT=18019`, `CRAWLAB_GRPC_SERVER_ADDRESS=127.0.0.1:9666`, `CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer`, and `CRAWLAB_LOG_DIR` under the launch directory), and only then run `./bin/crawlab server`. Launching from another directory (e.g. a home directory) reads `./conf/config.yml` there instead and, without that file and those exports, falls back to upstream defaults (`0.0.0.0` binds and the `"Crawlab2021!"` auth keys); where Homebrew is available, prefer the brew service.

### deepdetect

**Upstream:** [jolibrain/deepdetect](https://github.com/jolibrain/deepdetect)
**Purpose:** Deep learning runtime, CLI and REST server for training and inference across images, text, tabular data and time series (Torch backend, CPU build; Heretek-AI/ProxmoxVE#388). The issuer's request comes from the upstream [discussion #9581](https://github.com/community-scripts/ProxmoxVE/discussions/9581).
**Platforms/backends:** Linux x86_64, CPU only. Upstream v0.30.2 publishes no standalone Linux server binary and no release assets: its C++ `dede` REST server is distributed only as the `docker.jolibrain.com/deepdetect_cpu:v0.30.2` Docker image (GPU and TensorRT variants are separate images), while the native distribution is the official `deepdetect-cpu` cp312 Python wheel, which embeds the same DeepDetect runtime in-process and ships the official `deepdetect` CLI. The wheel is cp312 `linux_x86_64` only, so the formula is Linux x86_64-only and the CUDA `deepdetect-gpu` wheel is not packaged. There is no viable bottle build of the C++ server: it needs an exact PyTorch 2.12.1 LibTorch CMake package, OpenCV, Boost, protobuf, OATPP, FAISS and other heavy system libraries with hard-coded `/usr/include` and `/usr/lib` paths. Like `kyojin`/`whishper`, this is a text-keg wrapper that boots a Python 3.12 venv on first use under `var/deepdetect/cpu` with `uv`, downloading the pinned official wheel from `https://www.deepdetect.com/download/wheels/files/cpu/deepdetect_cpu-0.30.2-cp312-cp312-linux_x86_64.whl` (SHA256 `70b2405b457df996a376e77b0fa809a0c14cc1b48068c26a65a90a755ff16027`, verified by the bootstrap) plus PyTorch `2.12.1` and torchvision `0.27.1` CPU wheels from `https://download.pytorch.org/whl/cpu`. No runtime is baked into the bottle or standalone tarball; expect roughly 3-4 GiB installed, at least 8 GiB free and HTTPS access, and run `deepdetect-setup` once up front to pre-create it.
**Options:** None (all options are subcommands/environment variables below).
**Commands:** `deepdetect` (official upstream CLI: `train`, `infer`, `export`, `job`, `inspect` over the embedded runtime), `deepdetect-serve` (loopback HTTP facade over the same official embedded runtime) and `deepdetect-setup` (first-run runtime manager: `--status [--json]`, `--check`, `--repair`, `--reset --yes`, `--log`). `deepdetect --version`/`--help` and `deepdetect-serve --version`/`--help` are read-only and skip setup; `deepdetect-setup` creates the runtime on first use (the launch commands also bootstrap automatically unless `DEEPDETECT_NO_BOOTSTRAP=1`).

```bash
brew install heretek-ai/tap/deepdetect
deepdetect-setup                              # once: ~3-4 GiB under var/deepdetect/cpu
deepdetect inspect models                     # official CLI profiles
deepdetect infer yolox --help
brew services start heretek-ai/tap/deepdetect # deepdetect-serve on 127.0.0.1:18144
curl --proto '=http' http://127.0.0.1:18144/info
```

The brew service binds `127.0.0.1:18144` (`DEEPDETECT_HOST`/`DEEPDETECT_PORT`, overridable through the `brew services` env file `services/deepdetect.env` documented in the formula caveats); upstream `dede`'s default is `localhost:8080`. `deepdetect-serve` is deliberately **not** the upstream C++ `dede` binary: it maps the core DeepDetect REST resources (`/info`, `/services`, `/services/<name>`, `/predict`, `/train`, plus `/health`) onto the public `deepdetect.DeepDetect` API of the same official wheel, and omits Swagger UI, `service_start_list`, the full upstream error catalogue and dede-only server options (for those use the upstream Docker image). It has no authentication and no TLS listener; keep it on loopback and front it with your own TLS reverse proxy plus the upstream Python REST client for remote access. Models, weights and datasets are **not** bundled and there is no database: DeepDetect stores model repositories on the local filesystem under paths you pass in API requests (for example `var/deepdetect/models`), and the server process can read/write any path your account can reach, so never expose the unauthenticated port raw. The runtime lives outside the versioned keg under `var/deepdetect/cpu` and survives upgrades (a pin change rebuilds the venv on the next setup); `deepdetect-setup --reset --yes` removes only the managed runtime directory. The standalone package (`deepdetect-0.30.2-linux-x86_64.tar.zst`) is a text-only keg whose relocation rewrites the baked python/uv/var paths to `python3.12`/`uv` on `PATH` and `<package>/var/deepdetect` (plus package-relative helper paths); the host must provide CPython 3.12, `uv`, `curl`, glibc loader libraries and network access for the first-run wheel/PyTorch download. Licence: LGPL-3.0-or-later (`COPYING` is installed in the keg's `share/deepdetect/`); the wheel bundles the same LGPL runtime, and PyTorch/torchvision are installed from PyTorch's CPU index under their own BSD-style licences.

### dasharr

**Upstream:** [Arcadia-Solutions/Dasharr](https://github.com/Arcadia-Solutions/Dasharr)
**Purpose:** Dashboard of your torrent indexers' usage: upload, download, seeding and bonus-point stats over time for each configured private tracker, refreshed every 6 hours for enabled indexers.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships no release binaries (only the `ghcr.io/arcadia-solutions/dasharr` Docker image), so the formula builds both Dockerfile stages from the pinned `0.5.1` source tarball: `npm ci` plus the `vite build` Vue frontend, then `cargo install --locked --path backend` with `SQLX_OFFLINE=true` against brewed `openssl@3` (the locked `openssl-sys` supports OpenSSL 3 only). This packages the current upstream; the original FrenchGithubUser/Dasharr README says it moved to Arcadia-Solutions. The Rust backend serves only the JSON API (behind an `api-key` header check) and the embedded Swagger UI, so the `dasharr` launcher supervises it together with nginx serving the built frontend and proxying `/api/` to the backend, mirroring upstream's Docker runtime (`docker/nginx.conf`); Node is build-only and OpenSSL 3 is a runtime dependency.
**Options:** None.
**Commands:** `dasharr` (service launcher supervising nginx + backend; `dasharr backend` runs the API only, `dasharr frontend` runs nginx only).

PostgreSQL is required and external (no database is bundled); the embedded sqlx migrations run automatically at backend startup, and all state, including indexer credentials entered in the web UI after first start, lives there. Two environment variables are required before the backend can start — `DATABASE_URL` and `API_KEY` (the secret sent as the `api-key` header and used to log in to the web UI; treat it as the Dasharr password, not an indexer's API key) — supplied for the brew service through the mode-600 `dasharr.env` service env file documented in `brew info heretek-ai/tap/dasharr` caveats (Homebrew serializes that file into the generated systemd unit mode 0644 on Linux, so do not use the service with real secrets on a multi-user host). The launcher defaults `ENV=Docker`: outside Docker upstream loads `./.env` from the working directory and panics when that file is missing, so Docker mode makes configuration come from the real environment instead. A manual first run looks like:

```bash
export DATABASE_URL='postgresql://dasharr:password@127.0.0.1:5432/dasharr'
export API_KEY='<strong random secret>'
dasharr
```

The brew service binds the web UI to `127.0.0.1:18030` (`DASHARR_HOST`/`DASHARR_PORT` in the service environment) and the backend API only to the internal loopback `127.0.0.1:18031` (`DASHARR_BACKEND_PORT`); upstream's Docker defaults are nginx on port 80 proxying to the backend on 8080, and the backend's `127.0.0.1` bind host is hardcoded upstream (the Swagger UI is embedded in the backend, at `http://127.0.0.1:18031/swagger-ui/`). Front `127.0.0.1:18030` with your own TLS reverse proxy for public use (not bundled). The standalone package (`dasharr-0.5.1-linux-x86_64.tar.zst`) carries the same launcher, backend binary and built frontend with `$ORIGIN` RPATHs for root consumption inside LXCs: the host must provide `nginx` on PATH, a reachable PostgreSQL, and system OpenSSL 3 libraries, export `DATABASE_URL`/`API_KEY` in the shell, then run `./bin/dasharr`.

### crucible

**Upstream:** [jaedync/crucible-strix-halo](https://github.com/jaedync/crucible-strix-halo)
**Purpose:** Native C++/HIP and Rust EXL3/FP8 inference engine for AMD Strix Halo (`gfx1151`) serving OpenAI Chat/Responses and Anthropic Messages APIs with MTP / DFlash2 speculative decoding, `--vision`, and a tiered memory/SSD KV cache.
**Platforms/backends:** Linux x86_64 only; ROCm 10.2+ (`gfx1151`). The formula builds the five gfx1151 portable plugins (`libcrucible_qwen4.so`, `libcrucible_flashnext.so`, `libcrucible_glm5next.so`, `libcrucible_inkling2.so`, `libcrucible_deepseekv41.so`) with CMake/Ninja against the ROCm SDK selected by `HOMEBREW_ROCM_PATH`/`ROCM_PATH`, and the zero-Python Rust `crucible` server with Cargo and statically linked JPEG/zlib/WebP codecs (`CRUCIBLE_STATIC_CODECS=1`). The plugins' RPATH is normalized with patchelf to the keg-only `heretek-ai/tap/rocm-runtime` (`10.3.0a20261126`); `lib/crucible/` relative symlinks match upstream's `<exe_dir>/../lib/crucible/` plugin auto-discovery layout.
**Options:** None.
**Commands:** `crucible` (`serve CHECKPOINT`, `setup`, `pull`, `fetch-mtp`, `version`, `help`); the five plugins are installed under `lib/` with discovery symlinks under `lib/crucible/`.

```bash
crucible --version
crucible --help
crucible serve /path/to/Qwen4-35B-A3B-EXL3-5.05bpw --host 127.0.0.1 --port 18159 --no-update-check
brew services start heretek-ai/tap/crucible
```

Model weights are not bundled: download a checkpoint separately (for example `ProCreations/Qwen4-35B-A3B-EXL3-5.05bpw` or the native FP8/EXL3 pack of choice) and point `serve` at it. The brew service binds `127.0.0.1:18159` (tap port registry; upstream default is `127.0.0.1:8790`) with `CRUCIBLE_PLE_HOST=1` and expects the checkpoint at `$(brew --prefix)/var/crucible/model` (symlink or download a pack there); logs go to `$(brew --prefix)/var/log/crucible.log`. The engine targets AMD Strix Halo (`gfx1151`, Ryzen AI Max+ 395) with 96 to 128 GB unified memory and needs the host `amdgpu.gttsize`/`ttm.pages_limit` kernel parameters from upstream's quickstart. Non-loopback binds require `--api-key-file` (upstream exits 2 without one). The standalone package (`crucible-<version>-linux-x86_64.tar.zst`) ships `bin/crucible` plus the five `lib/libcrucible_*.so` plugins with `$ORIGIN/../lib` / `$ORIGIN` RPATHs and the co-installed `rocm-runtime` libraries under `lib/` for root consumption inside LXCs; the ProxmoxVE `tap-pkg` contract installs it under `/opt/crucible/current`, where the same layout loads the plugins and the installer generates the API key and service wrapper.

### distributed-llama

**Upstream:** [b4rtaz/distributed-llama](https://github.com/b4rtaz/distributed-llama)
**Purpose:** Tensor-parallel LLM inference across networked machines (dllama): a cluster root serves the OpenAI-compatible `dllama-api` HTTP API (`/v1/models`, `/v1/chat/completions`) while worker nodes process slices of the model over Ethernet; `dllama` provides the worker, CLI chat, inference benchmark and perplexity tools. Supports Qwen 3/3.5 MoE, Llama 2/3, DeepSeek R1 distills and similar Q40-quantized models.
**Platforms/backends:** Linux x86_64, CPU only (AVX2/FMA/F16C required). Upstream is cross-platform C++11 but publishes no release binary assets for v0.17.1 (or recent releases), so the formula builds the `dllama` and `dllama-api` Makefile targets from the pinned `v0.17.1` source tarball. The formula patches upstream's `-march=native -mtune=native` to the explicit x86-64 AVX2 baseline (`-mavx2 -mfma -mf16c -mtune=generic`) so the bottle is portable across AVX2 hosts. Upstream's experimental Vulkan GPU build (`DLLAMA_VULKAN=1`) is not packaged.
**Options:** None.
**Commands:** `distributed-llama` (launcher/service entrypoint; `api` default, `worker`, `chat`, `inference`, `perplexity`, `--help`, `--version`), `dllama`, `dllama-api`.

```bash
# Model weights and tokenizer are NOT bundled (upstream publishes no checksums):
mkdir -p "$(brew --prefix)/var/distributed-llama/models/qwen3_0.6b_q40"
# Download a Q40 model and matching tokenizer (for example upstream's
# `python3 launch.py qwen3_0.6b_q40` or the b4rtaz/Qwen3-0.6B-Q40-Distributed-Llama
# Hugging Face repo) into that directory, then:
brew services start heretek-ai/tap/distributed-llama
curl http://127.0.0.1:18135/v1/models
```

The brew service runs `distributed-llama` in API mode and binds loopback `127.0.0.1:18135` by default (`DLLAMA_HOST`/`DLLAMA_PORT` in the service environment; upstream's `dllama-api` default is `0.0.0.0:9990`). The launcher maps env vars to upstream flags: `DLLAMA_HOST`, `DLLAMA_PORT`, `DLLAMA_MODE` (`api`/`worker`), `DLLAMA_NTHREADS` (default 4), `DLLAMA_MODEL`/`DLLAMA_TOKENIZER` (default under `var/distributed-llama/models/qwen3_0.6b_q40/`), `DLLAMA_BUFFER_FLOAT_TYPE` (default `q80`; upstream only supports Q40 weights with q80 sync or f32 with f32), `DLLAMA_MAX_SEQ_LEN` (default 4096), `DLLAMA_CHAT_TEMPLATE` (`llama2`, `llama3`, `deepSeek3`, `chatml`, `chatml_thinking`), `DLLAMA_WORKERS` (space-separated `host:port` list), `DLLAMA_EXTRA_ARGS` (whitespace-separated extra flags) and `DLLAMA_VAR`. The API has no authentication and no TLS listener: keep the loopback bind behind your own TLS reverse proxy before any LAN or public exposure, and do not expose the plain-HTTP bind raw. Logs are at `var/log/distributed-llama.log`.

Multi-node clusters follow upstream's 1, 2, 4, 8... `2^n` node topology (at most the model's KV head count): the root node runs the API with `DLLAMA_WORKERS="10.0.0.2:18135 10.0.0.3:18135"`, and each worker machine runs `distributed-llama worker` (or sets `DLLAMA_MODE=worker`) with a deliberately reachable `DLLAMA_HOST`/`DLLAMA_PORT` on a trusted private network. Upstream's cluster sockets are neither encrypted nor authenticated; its documented worker/API defaults are 9999/9990, while this tap defaults both to 18135. A worker needs no model files. Upstream publishes no release assets or checksums for models: obtain them from the upstream `launch.py`/Hugging Face repositories and verify provenance yourself. The formula licence is upstream's MIT.

The standalone package (`distributed-llama-0.17.1-linux-x86_64.tar.zst`) ships `bin/distributed-llama`, `bin/dllama` and `bin/dllama-api` from the same build with `$ORIGIN` RPATHs and no Homebrew prefix; `relocate_distributed_llama` in `pkg/build-standalone.sh` rewrites the launcher's var default to `<package>/var/distributed-llama` (`DLLAMA_VAR` still overrides). The host must provide the standard system C/C++ runtime (glibc/libstdc++/libgcc_s/libm) and an AVX2-capable CPU; models remain operator-supplied. For manual use:
```bash
export DLLAMA_MODEL=/path/to/dllama_model_qwen3_0.6b_q40.m
export DLLAMA_TOKENIZER=/path/to/dllama_tokenizer_qwen3_0.6b_q40.t
./bin/distributed-llama --help
./bin/distributed-llama
```

### ente-io

**Upstream:** [ente-io/ente](https://github.com/ente-io/ente)
**Purpose:** Self-hosted Ente: end-to-end encrypted photo storage (Ente Photos) and 2FA platform, with the museum Go API server and the Photos/Albums static web apps.
**Platforms/backends:** Linux x86_64, CPU only (upstream's stack is multi-container: museum, PostgreSQL 15, MinIO/S3 and the `ghcr.io/ente/web` static web image). The formula builds the museum API server (`CGO_ENABLED=0`, static, with its configurations/356 SQL migrations/mail/web templates) and the Next.js static exports of Ente Photos and public Albums from the pinned commit tarball (`65a5ee9`, 2026-12-16) using Node 24 and a rustup `wasm32-unknown-unknown` toolchain; the other eight web apps in the web image (accounts, auth, cast, share, embed, paste, locker, memories/legacy/space) are not bundled.
**Options:** None.
**Commands:** `ente-io` (service launcher supervising museum plus embedded nginx).

The launcher serves Photos on `127.0.0.1:18101` (tap port) and reverse-proxies museum API paths on that same origin to the internal museum listener `127.0.0.1:8080`; Albums is served on `127.0.0.1:3002` (upstream's quickstart port) and museum's metrics listener is patched to loopback `127.0.0.1:2112`. Both web exports carry the `ENTE_API_ORIGIN_PLACEHOLDER` endpoint placeholder, rewritten from `ENTE_API_ORIGIN` into `var/ente-io/web` on first start (one-shot, mirroring upstream's web entrypoint); set `ENTE_API_ORIGIN` and `ENTE_APPS_PUBLIC_ALBUMS` to your public origins before first start (defaults are `http://127.0.0.1:18101` and `http://127.0.0.1:3002`). PostgreSQL and S3-compatible object storage are external and not bundled: supply `ENTE_DB_USER`/`ENTE_DB_PASSWORD` (plus optional `ENTE_DB_HOST`/`PORT`/`NAME`/`SSLMODE`) and the five `ENTE_S3_B2_EU_CEN_*` values, and generate fresh `ENTE_KEY_ENCRYPTION` (`openssl rand -base64 32`), `ENTE_KEY_HASH` (`openssl rand -base64 64`) and `ENTE_JWT_SECRET` (`openssl rand -base64 32 | tr '+/' '-_'`) — never use the development defaults shipped in museum's `local.yaml`. For a local HTTP MinIO behind the single Photos origin, set `ENTE_S3_ARE_LOCAL_BUCKETS=true`, `ENTE_S3_USE_PATH_STYLE_URLS=true`, `ENTE_S3_B2_EU_CEN_ENDPOINT` to the Photos origin and `ENTE_S3_PROXY_TARGET=http://127.0.0.1:3200` so nginx proxies the bucket paths preserving the SigV4 Host header. Supply all variables through the per-service `ente-io.env` file documented in `brew info heretek-ai/tap/ente-io` caveats, front the loopback ports with your own TLS reverse proxy for LAN/public use, and copy secrets to a private mode-600 file on multi-user hosts (Homebrew writes generated user units mode 0644). With no SMTP configured, signup/login OTPs appear only in `var/log/ente-io.log` (brew service). Upstream is AGPL-3.0-only. The standalone package (`ente-io-0.0.0.20261216161326-git65a5ee9-linux-x86_64.tar.zst`) ships the same launcher, museum tree and static exports; standalone relocation rewrites the baked nginx path to `nginx` from PATH and the var default to `<package>/var/ente-io` (`ENTE_VAR` overrides).

### diskover-ce

**Upstream:** [diskoverdata/diskover-community](https://github.com/diskoverdata/diskover-community)
**Purpose:** Open-source file indexer, search engine, data analytics and management platform powered by Elasticsearch (upstream discussion community-scripts/ProxmoxVE#10305, Heretek-AI/ProxmoxVE#410): the Python indexer crawls file systems and uploads metadata to Elasticsearch, and the PHP diskover-web UI searches, browses and reports on the indexed data.
**Platforms/backends:** Linux only, CPU only. Upstream ships no release binaries (the GitHub release has no assets; distribution is the source tarball and the linuxserver/diskover container image), so the formula stages both source trees from the pinned `v2.3.5` tarball. The Python indexer's pinned requirements (`elasticsearch==7.13.4`, `confuse==1.6.0`, `requests==2.27.1`, `setuptools==75.6.0` plus the exact transitive pin list in `Formula/diskover-ce.rb`) are installed as wheels under `libexec/site-packages`; `diskover_db.py`/`diskover_elasticsearch.py` carry a local `strtobool` fallback because Python 3.12 removed stdlib `distutils`. The PHP web UI ships with its upstream Composer vendor tree (`diskover-web/vendor`, Elasticsearch PHP client 7.13.1) already in the tarball.
**Options:** None.
**Commands:** `diskover-ce` (`serve` default: run the diskover-web PHP UI with PHP's built-in HTTP server in the foreground; `scan [diskover.py args...]`: run the Python indexer CLI; `--help`/`--version` are read-only).

```bash
diskover-ce --help
diskover-ce scan --version
diskover-ce scan -i diskover-test /path/to/crawl
brew services start heretek-ai/tap/diskover-ce
```

The brew service binds `127.0.0.1:18140` (`DISKOVER_CE_HOST`/`DISKOVER_CE_PORT`; upstream's nginx sample listens on port 8000) and logs to `var/log/diskover-ce.log`. The launcher runs PHP's built-in single-process server instead of upstream INSTALL.md's nginx + PHP-FPM pair, which is an honest packaging simplification; front the loopback port with your own TLS reverse proxy for LAN or public use. PHP 8 CLI (with sqlite3 and curl extensions) and Python 3.12 (for `scan`) are runtime dependencies. Elasticsearch 8.x is required and is NOT bundled: point the app at Elasticsearch on the same host or an external cluster via `ES_HOST`/`ES_PORT` (default `127.0.0.1:9200`) plus `ES_USER`/`ES_PASS`/`ES_HTTPS`/`ES_SSLVERIFICATION`, or edit the Elasticsearch settings in the web UI Settings page. For any non-loopback or shared cluster enable Elasticsearch TLS/authentication and supply credentials rather than relying on upstream's security-disabled sample config. Diskover's shared SQLite database (web users + `configweb`/`configdiskover` settings) defaults to `var/diskover-ce/db/diskoverdb.sqlite3` (`DATABASE`/`DISKOVER_CE_VAR` override) and is created mode 0600 because it holds the hashed web login and any saved ES credentials. Upstream seeds the fixed default login `diskover` / `darkdata` on first request; change it immediately in Settings -> Profile -> Change Password. No generated application secret is required. Upstream scans are one-shot CLI jobs, not a daemon: schedule `diskover-ce scan` with cron or a systemd timer as needed. The standalone package (`diskover-ce-2.3.5-linux-x86_64.tar.zst`) carries the same launcher, source trees and wheel closure; relocation rewrites the baked PHP/Python paths to `php`/`python3` from PATH and the var default to `<package>/var/diskover-ce`, so the standalone host must provide PHP 8 CLI with sqlite3 and curl extensions, Python 3.8-3.13 for `scan` (confuse 1.6.0 calls `pkgutil.get_loader`, removed in 3.14; Debian 13 ships python3.13), and a reachable Elasticsearch 8.x cluster. License: Apache-2.0 for the Community Edition (upstream docs note paid Essential/Enterprise editions exist for advanced features).
### error-pages

**Upstream:** [tarampampam/error-pages](https://github.com/tarampampam/error-pages)
**Purpose:** Tiny zero-dependency HTTP server and static generator for pretty, themeable, localized HTTP error pages (Heretek-AI/ProxmoxVE#293, upstream discussion community-scripts/ProxmoxVE#6136): a drop-in error-page backend for nginx/Traefik/ingress and similar reverse proxies, with all templates embedded in the binary.
**Platforms/backends:** Linux + macOS, CPU only. The formula builds both upstream Go binaries from the pinned `v4.2.8` source tarball mirroring upstream's Dockerfile (`go generate -skip readme ./...`, then `./cmd/error-pages` and `./cmd/builder` with the version stamped via `-X .../internal/appmeta.version`), instead of repacking upstream's prebuilt binaries or scratch Docker image. Go is build-only; the module has zero third-party runtime dependencies (stdlib only).
**Options:** None.
**Commands:** `error-pages` (HTTP server; service launcher) and `error-pages-builder` (static generator; upstream's bare `builder` name is too generic for a shared PATH, so the tap renames the binary and keeps its flags verbatim).

```bash
brew services start error-pages   # server on http://127.0.0.1:18043/
curl http://127.0.0.1:18043/healthz
curl http://127.0.0.1:18043/404
mkdir -p ./error-pages && error-pages-builder --out ./error-pages --index
```

The brew service binds `127.0.0.1:18043` (`HTTP_ADDR`/`HTTP_PORT` in the service environment, overridable via the `error-pages.env` service env file documented in `brew info heretek-ai/tap/error-pages` caveats); upstream's default is `0.0.0.0:8080`, and 18043 is the next free sequential tap-facing port after taggarr 18042 (PR #208) and before kanidm 18044 on main, verified against main and every open-PR port registry. Front public use with your own TLS reverse proxy. The server picks the error code from the request path (`/404`, `/503.json`), the `X-Code` header, or `--default-error-page` (default 404), and the response format from the path extension, `Content-Type`/`X-Format`/`Accept` headers (HTML/JSON/XML/plain text). Upstream's default mode answers HTTP 200 with the rendered error body so an intercepting proxy sends the original status itself; set `SEND_SAME_HTTP_CODE=true` in the service env file when error-pages is the direct backend. The default built-in HTML template is `app-down` (`TEMPLATE_NAME` selects the other ten; `cats` is the only template that fetches external resources), and custom templates load from a file, URL, or inline text at startup — there is no config file, database, or server-side state. The standalone package (`error-pages-4.2.8-linux-x86_64.tar.zst`) ships the same two binaries with `$ORIGIN` RPATHs and no Homebrew-prefix references; run `./bin/error-pages` with `HTTP_ADDR`/`HTTP_PORT` set in your shell for a non-default bind.

### farmos

**Upstream:** [farmOS/farmOS](https://github.com/farmOS/farmOS)
**Purpose:** Web-based farm management, planning, and record keeping application (Drupal 10 distribution): farm areas, assets, logs, tasks, quantities, maps, CSV/data-stream import/export, and the farmOS API.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes a prebuilt packaged release tarball (`farmOS-3.5.13.tar.gz`, Drupal core 10.6.23 + the `farm` profile + contrib modules/themes + the Composer `vendor/` tree + Drush 12.5.3) alongside its Docker image; the formula installs that release verbatim under `libexec/farmos-app` (never running Composer at build time) and depends on the keg-only `php@8.3` (the upstream Dockerfile's PHP version) plus `nginx`. The text-only launcher runs nginx and php-fpm over a Unix socket (the PHP built-in server is not used because upstream's `web/.ht.router.php` documents it as insecure for Drupal) and copies the codebase into `var/farmos/app` on first start, keeping `var/farmos/sites` (web/sites is a relative symlink to it) so `settings.php`, uploaded files and private files survive updates. No ELF is packaged, so the standalone pipeline builds it `--script-only`. The GEOS PHP extension compiled by upstream's Dockerfile is not part of Homebrew's php (farmOS installs and runs without it, but geometry calculations are less accurate).
**Options:** None.
**Commands:** `farmos` (foreground nginx + php-fpm service launcher; `serve`/`start` is the default), `farmos drush [args...]` (Drush against the prepared app), `--version`, `--help`.

A database is external and not bundled: PostgreSQL >= 12 (recommended; upstream's compose uses PostgreSQL 16 and farmOS needs `pg_trgm`, which farmOS enables automatically on PostgreSQL 13+), MariaDB/MySQL, or SQLite. Create the database and user yourself, write `$(brew --prefix)/var/farmos/sites/default/settings.php` (mode 0600; copy `default.settings.php`, set `$databases['default']['default']` with driver `pgsql`/`mysql`/`sqlite3` and a unique `$settings['hash_salt']`, and optionally set `$settings['file_private_path'] = __DIR__ . '/private/files';`), then run the one-time installer with Drush (or start the service and complete `/core/install.php` in a browser):

```bash
farmos drush site:install farm -y \
  --account-name=admin --account-pass='<strong password>' \
  --site-name='farmOS'
```

Put optional runtime overrides (and any variables your `settings.php` reads with `getenv()`) in the private mode-0600 file `$(brew --prefix)/var/farmos.env` and create it before starting the brew service: `FARMOS_HOST`/`FARMOS_PORT` (default `127.0.0.1:18130`, upstream's Docker image serves Apache on port 80), `FARMOS_VAR`, and database/hash values. The launcher parses the file line-by-line without sourcing or evaluating shell code, and the service unit carries only its path (`FARMOS_ENV_FILE`), so secrets are not merged into the generated systemd unit. nginx serves `web/` over plain HTTP on the loopback bind and proxies PHP to php-fpm; never expose the listener raw to the internet — for LAN or public use keep the loopback bind, put your own TLS reverse proxy in front of it, and add your hostname to `$settings['trusted_host_patterns']` if you restrict hosts. Private uploads live in `var/farmos/sites/default/private/files` (created by the launcher and denied by the rendered nginx config); without `$settings['file_private_path']` Drupal reports the private stream wrapper missing. Drupal cron does not run by itself: schedule `farmos drush cron` yourself (weekly is enough for typical use), and after upgrades run `farmos drush updatedb -y` then `farmos drush cr`. The service logs to `$(brew --prefix)/var/log/farmos.log`; rendered nginx/php-fpm configs and logs live under `$(brew --prefix)/var/farmos/run`. Custom code added inside the copied app tree is not preserved across package updates — keep custom modules/themes under `sites/default/modules` or `sites/default/themes` (or rebuild with Composer). The standalone package (`farmos-3.5.13-linux-x86_64.tar.zst`) carries the same text-only keg for root consumption inside LXCs: relocation resolves `php`, `php-fpm` and `nginx` from PATH (the host must provide PHP 8.1+, preferably 8.3, with Drupal's extensions, php-fpm and nginx) and defaults state to `<package>/var/farmos` unless `FARMOS_VAR` is set. License: GPL-2.0-or-later for farmOS; Drupal core and bundled Composer dependencies keep their own compatible licenses (see the release's `LICENSE.txt`/`COPYRIGHT.txt`).
### fider

**Upstream:** [getfider/fider](https://github.com/getfider/fider)
**Purpose:** Self-hosted feedback platform (Go server + React UI): public feedback pages with posts, comments, votes and roadmaps for one community (single-host mode), with OAuth/email sign-in and notifications.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships no release binaries (only the `getfider/fider` Docker image), so the formula builds both Dockerfile stages from the pinned `v0.42.0` source tarball: `npm ci`, lingui extract/compile plus the esbuild SSR bundle and the production webpack UI, then `go build` with the release version stamped. The keg mirrors the Docker `/app` layout under `libexec/fider-app` (server binary, `migrations/`, `dist/`, `views/`, `locale/`, `static/`, `ssr.js`, `favicon.png`, `robots.txt`); `ssr.js` runs in the server's embedded V8, so Node is build-only.
**Options:** None.
**Commands:** `fider` (service launcher; the same launcher provides the `migrate` and `ping` subcommands).

PostgreSQL is required and external (the pure-Go driver needs no libpq); all application state lives there (`BLOB_STORAGE=sql` default). Six environment variables are required before the server (or `fider migrate`/`fider ping`) can start — `DATABASE_URL`, `JWT_SECRET`, `BASE_URL` (the URL users open), `EMAIL_NOREPLY`, `EMAIL_SMTP_HOST` and `EMAIL_SMTP_PORT` (SMTP is the inferred default provider; the Mailgun/AWS SES variables are the alternatives) — supplied for the brew service through the mode-600 `fider.env` service env file documented in `brew info heretek-ai/tap/fider` caveats (Homebrew serializes that file into the generated systemd unit mode 0644 on Linux, so do not use the service with real secrets on a multi-user host). The server never runs migrations itself: apply them once before first start and after upgrades with `fider migrate` in a shell that has the variables exported (single-quoted; do not source the service env file). A manual first run looks like:

```bash
export DATABASE_URL='postgresql://fider:password@127.0.0.1:5432/fider?sslmode=disable'
export JWT_SECRET='<openssl rand -hex 64 output>'
export BASE_URL='http://127.0.0.1:18026'
export EMAIL_NOREPLY='noreply@example.com'
export EMAIL_SMTP_HOST='smtp.example.com'
export EMAIL_SMTP_PORT='587'
fider migrate
HOST=127.0.0.1 PORT=18026 fider
```

The brew service binds `127.0.0.1:18026` (`HOST`/`PORT` in the service environment); upstream's default binds all interfaces on port 3000. Keep `BASE_URL` matching how users reach the service and front public deployments with your own TLS reverse proxy (not bundled). Verify a running instance with `PORT=18026 fider ping` or `curl http://127.0.0.1:18026/_health`. The standalone package (`fider-0.42.0-linux-x86_64.tar.zst`) carries the same launcher, server binary and app tree with `$ORIGIN` RPATHs for root consumption inside LXCs: export the same variables in the shell, run `./bin/fider migrate`, then start it with `HOST=127.0.0.1 PORT=18026 ./bin/fider`.

### gamevault

**Upstream:** [Phalcode/gamevault-backend](https://github.com/Phalcode/gamevault-backend)
**Purpose:** Self-hosted gaming platform for DRM-free games (backend server): game library indexing, media, savefiles, and user accounts over SQLite or an external PostgreSQL instance.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships this service only as a Docker image; the formula mirrors the upstream Dockerfile build from the pinned `17.2.0` source tarball (`pnpm install --frozen-lockfile`, `pnpm run build`, then a production-dependencies install) and runs it on the pinned Homebrew `node@24` runtime, so the `better-sqlite3`/`bcrypt` native-addon ABI matches. The compose-only PostgreSQL service is not bundled: the launcher defaults to upstream's SQLite mode (`DB_SYSTEM=SQLITE`, database under `VOLUMES_SQLITEDB`), and PostgreSQL stays available via `DB_SYSTEM=POSTGRESQL` plus `DB_HOST`/`DB_USERNAME`/`DB_PASSWORD`/`DB_DATABASE`.
**Options:** None.
**Commands:** `gamevault` (service launcher).

```bash
gamevault --help
gamevault --version
curl http://127.0.0.1:18024/api/status
```

Volumes (`config`, `files`, `media`, `logs`, `db`, `plugins`, `savefiles`) live under `var/gamevault` by default, mirroring upstream's Docker volume roots; put DRM-free games under `var/gamevault/files` (indexed recursively). Each `VOLUMES_*` root can be overridden directly, through its `VOLUMES_*_FILE` secret file (the `_FILE` value takes precedence, as upstream resolves it), or through the operator `config.yaml` (direct and `_FILE` values outrank YAML, which outranks the packaged `var/gamevault` defaults); relative overrides are resolved from the directory the launcher is started in. The YAML is searched in the directory selected by `VOLUMES_CONFIG` directly (or the packaged `var/gamevault/config` default): setting `VOLUMES_CONFIG_FILE` alone does not change that directory, so set `VOLUMES_CONFIG` directly to select a custom YAML directory. When the effective config directory has no `config.yaml` of its own, the launcher links the selected YAML there so the server reads the same file. Set a stable `AUTH_SEED` before first use (`openssl rand -hex 32`) through the brew service environment file documented in `brew info heretek-ai/tap/gamevault` caveats — without one, every restart invalidates sessions and access tokens. The service listens on `0.0.0.0:18024` (`SERVER_PORT=18024`; upstream has no host knob, so no loopback bind is possible): front it with a TLS reverse proxy, and restrict the effective `SERVER_PORT` (18024 by default) to the proxy host with a host firewall — the proxy alone leaves the port reachable. Game archives are indexed with a `7z` binary from PATH (the `p7zip` runtime dependency; brew's `p7zip` may lack the RAR codec upstream's Docker `p7zip-rar` provides, so `.rar` archives can fail to index). Set `WEB_UI_ENABLED=false` for an offline API-only server and `ANALYTICS_ENABLED=false` to opt out of upstream's default analytics. The standalone package carries the same built `dist/` tree and production `node_modules` with the launcher relocated to PATH `node` (the host must provide Node 24.x, a `7z` binary on PATH (host p7zip, for indexing game archives), and, for `DB_SYSTEM=POSTGRESQL` backup/restore, PostgreSQL client tools (`pg_dump`/`pg_restore`/`dropdb`/`createdb`) on PATH; the brew formula supplies them via its `libpq` dependency) and `<package>/var/gamevault` state; it has no brew service, so supply `AUTH_SEED` and any `VOLUMES_*` overrides in the launch environment.

### get-iplayer

**Upstream:** [get-iplayer/get_iplayer](https://github.com/get-iplayer/get_iplayer)
**Purpose:** BBC iPlayer/Sounds programme downloader with web PVR manager: search, list and record BBC iPlayer TV and BBC Sounds radio programmes, and run the saved PVR queue.
**Platforms/backends:** Linux, CPU only. Homebrew core ships the same upstream scripts as `get_iplayer` (CLI only, no service); this tap formula installs the pinned upstream v3.37 scripts under tap-namespaced `get-iplayer` (CLI) and `get-iplayer-web` (Web PVR Manager launcher) commands with a bundled Perl closure (LWP, XML::LibXML, CGI and Mojolicious, mirroring core's Linux resource set) plus the declared ffmpeg and AtomicParsley runtime dependencies, and adds the loopback brew service core does not provide.
**Options:** None.
**Commands:** `get-iplayer` (CLI: search/record BBC iPlayer TV and BBC Sounds radio, run the PVR queue once with `--pvr`) and `get-iplayer-web` (Web PVR Manager launcher; execs upstream get_iplayer.cgi).

```bash
get-iplayer --help
get-iplayer-web --help
curl http://127.0.0.1:18051/
```

Upstream describes its own web manager as the most insecure web-based PVR manager: it has no authentication, so never expose it directly -- keep the loopback bind and front it with your own authenticated TLS reverse proxy. The brew service binds `127.0.0.1:18051` (`GETIPLAYER_HOST`/`GETIPLAYER_PORT` in the service environment, launcher defaults; upstream default binds `0.0.0.0` and its built-in server requires an explicit `--port`). When that proxy serves HTTPS and preserves `Host`, set `GETIPLAYER_BASE_URL` to the full public proxy URL (for example `https://get-iplayer.example.com/`): the launcher passes it to upstream v3.37 `get_iplayer.cgi` as `--baseurl`, so generated streaming/playlist links use `https://` instead of an unavailable local `http://127.0.0.1:18051/` URL; leave it unset for direct local use and keep the listener on loopback. The service runs with HOME under `var/get-iplayer`, so its profile (`.get_iplayer` options, programme index cache, download history, PVR searches) lives separately from a direct CLI run under your own $HOME. See `brew info heretek-ai/tap/get-iplayer` caveats for the service env file override, the insecure-CGI warning, and the standalone package (same wrappers, scripts and bundled Perl closure with `$ORIGIN` RPATHs for root consumption inside LXCs; set `GETIPLAYER_BASE_URL` in the shell when it is fronted by an HTTPS proxy).

### grimmory

**Upstream:** [grimmory-tools/grimmory](https://github.com/grimmory-tools/grimmory)
**Purpose:** Self-hosted digital library for ebooks, comics and audiobooks (community successor to BookLore): smart shelves, metadata lookup, built-in reader, Kobo/KOReader sync, OPDS, BookDrop imports and multi-user accounts.
**Platforms/backends:** Linux + macOS, CPU only. Upstream's canonical distribution is the Docker Compose stack (Spring Boot app image plus MariaDB), but its release workflow also attaches the `grimmory.jar` fat jar the image is built from (JDK 25, `--enable-preview`). The formula installs the pinned `v3.6.0` jar verbatim under `share/grimmory` and launches it through a self-locating `grimmory` shell wrapper on the `openjdk@25` runtime dependency (Java 25 required; the wrapper names the keg-only java explicitly and honours `GRIMMORY_JAVA`). The jar already embeds the built Angular web UI under `BOOT-INF/classes/static`, so the separate `frontend.zip` release asset is not needed. `ffmpeg` (for `ffprobe`, audiobook chapter extraction) and `kepubify` (Kobo epub-to-kepub conversion) are runtime dependencies mirroring the upstream image tools. The pinned jar bundles the PDFium native library only for linux-x64, so PDF metadata reads and page rendering are unsupported on macOS (the formula installs no PDFium library and uses no library-path override). No database is bundled.
**Options:** None.
**Commands:** `grimmory` (service launcher; runs the Spring Boot jar with all arguments passed through).

```bash
brew services start heretek-ai/tap/grimmory
curl http://127.0.0.1:18102/api/v1/healthcheck
```

A MariaDB server is required and external (MariaDB is the only supported database; the pinned jar bundles only the MariaDB JDBC driver): create a database and user (for example database/user `grimmory`), then supply `DATABASE_PASSWORD` plus any overrides (`DATABASE_URL`, default `jdbc:mariadb://127.0.0.1:3306/grimmory`; `DATABASE_USERNAME`, default `grimmory`; `API_DOCS_ENABLED=false`; `DISK_TYPE=LOCAL`; `ALLOWED_ORIGINS`, default `*` allows all origins so set an explicit comma-separated allowlist) through the per-service environment file `$HOMEBREW_USER_CONFIG_HOME/services/grimmory.env` (mode 0600; never commit credentials to the formula) as documented in `brew info heretek-ai/tap/grimmory` caveats. Upstream has no editable config file: all settings are environment variables. Flyway migrations embedded in the jar run automatically on first start and on every upgrade; back up the database together with the data directory. The brew service binds `127.0.0.1:18102` (tap port registry; upstream Docker default binds all interfaces on 6060) and speaks plain HTTP with no TLS listener, so keep the loopback bind and put your own TLS reverse proxy in front for LAN or public use; change `SERVER_ADDRESS`/`SERVER_PORT` in the env file only behind that proxy or on a trusted network. Data defaults to `$(brew --prefix)/var/grimmory/data` (`APP_PATH_CONFIG`) and `$(brew --prefix)/var/grimmory/bookdrop` (`APP_BOOKDROP_FOLDER`); create or mount the library directory (for example `var/grimmory/books`) and add it as a library path in the web UI. The first visit opens the `/setup` wizard to create the initial admin account; no default credentials are seeded. Logs go to `$(brew --prefix)/var/log/grimmory.log`. The standalone package (`grimmory-3.6.0-linux-x86_64.tar.zst`) ships the same jar and wrapper with the java default relocated to `java` on PATH (host must provide Java >= 25, or set `GRIMMORY_JAVA`) and the var default to `<package>/var/grimmory`; the host must supply an external MariaDB database and, for audiobook chapters and Kobo conversion, `ffprobe`/`kepubify` on PATH (no JRE or database is bundled). Licence: AGPL-3.0-only.

### glass-keep

**Upstream:** [nikunjsingh93/react-glass-keep](https://github.com/nikunjsingh93/react-glass-keep)
**Purpose:** Self-hosted Google Keep alternative (Glass Keep): multi-user notes with Markdown, checklists, images, tags, colors, search, collaboration, import/export and an admin panel, served as a Vite/React PWA plus an Express + better-sqlite3 SQLite API on one port. The Windows/macOS/Android downloads are Tauri clients only and are not packaged here.
**Platforms/backends:** Linux only, CPU only (upstream ships this server only as a Docker image). The formula mirrors the upstream Dockerfile builder stage from the pinned `v1.0.22` source tarball (`npm ci` with tap fetch hardening, `npm run build`, `npm prune --omit=dev`) and runs it on the pinned Homebrew `node@24` runtime, so the `better-sqlite3` prebuilt-addon ABI matches. Two minimal, documented build-time patches apply to `server/index.js`: `API_HOST` (default `127.0.0.1`) selects the listen address instead of upstream's hardcoded `0.0.0.0`, and `JWT_SECRET` fails closed when unset or empty instead of falling back to the shipped `"dev-secret-please-change"` development secret. `llama-server` and the optional 533 MB AI model are not bundled.
**Options:** None.
**Commands:** `glass-keep` (service launcher over `server/index.js`; `--help` and `--version` are read-only).

```bash
glass-keep --help
glass-keep --version
curl http://127.0.0.1:18065/api/health
```

JWT signing and first-boot admin setup need operator-supplied secrets, never baked into the formula: generate `JWT_SECRET` once (`openssl rand -hex 32`) and reuse it across restarts (a new secret invalidates every existing session). On an empty database the server throws unless `INITIAL_ADMIN_USERNAME` and a 12+ character `INITIAL_ADMIN_PASSWORD` (at most 72 UTF-8 bytes) are supplied; there are no default credentials, and upstream ignores the initial-admin variables once accounts exist, so remove `INITIAL_ADMIN_PASSWORD` after setup. For the brew service, put those values plus `ALLOW_REGISTRATION=false` in the per-service `glass-keep.env` file (`$XDG_CONFIG_HOME/homebrew/services/glass-keep.env` or `~/.homebrew/services/glass-keep.env`, mode 600, documented in `brew info heretek-ai/tap/glass-keep` caveats) and restart with `brew services restart glass-keep`. Homebrew serializes that file into the generated Linux user systemd unit mode 0644, so on a multi-user host run `glass-keep` directly with the variables in your own shell or a private mode-600 file instead. A manual first start looks like:

```bash
export JWT_SECRET='<openssl rand -hex 32 output>'
export INITIAL_ADMIN_USERNAME='admin'
export INITIAL_ADMIN_PASSWORD='<12+ character password, first boot only>'
export ALLOW_REGISTRATION=false
glass-keep
```

The brew service binds `127.0.0.1:18065` (`API_HOST`/`API_PORT` in the service environment, overridable via the service env file); upstream's Docker default is `0.0.0.0:8080`. The packaged server has no TLS listener: front LAN or public use with your own TLS reverse proxy and/or a host firewall, and set `TRUST_PROXY` to the proxy hop count (for example `1`) or trusted addresses when the proxy sends `X-Forwarded-*` headers (upstream rejects `TRUST_PROXY=true`). SQLite state defaults to `var/glass-keep/notes.db` (directory mode 0700, files under umask 077); WAL/SHM sidecars and the optional `ai-models/` cache live beside it, so back up the whole `var/glass-keep` directory. SQLite is embedded: no external database is needed. Local AI is optional: install a `llama-server` compatible with pinned upstream llama.cpp commit `620d2225cc436ab0b001e3200e590e3b286ef9ab` (v0.7.0) and set `LLAMA_SERVER_BIN`; without it, ordinary note features work and an AI question reports guidance. The first AI question downloads the 532,517,120-byte Qwen3.5-0.8B Q4_K_M model from Hugging Face into `ai-models/` (revision and SHA-256 verified upstream), so allow ~533 MB free disk. The standalone package (`glass-keep-1.0.22-linux-x86_64.tar.zst`) carries the same launcher and keg with `$ORIGIN` RPATHs on every ELF (including the `better-sqlite3` prebuild and production `.node` addons); it resolves Node 24.x from PATH (the launcher enforces major 24) and defaults state to `<package>/var/glass-keep` (the Homebrew keg defaults to the brew prefix `var/`). License: MIT.
### gerbera

**Upstream:** [gerbera/gerbera](https://github.com/gerbera/gerbera)
**Purpose:** UPnP/DLNA media server with a web UI: indexes audio, video and image libraries (TagLib, libexif, libmatroska/libebml, libmagic metadata), serves them to UPnP renderers, supports JavaScript-driven virtual layouts and timed/inotify rescans, and stores state in SQLite.
**Platforms/backends:** Linux only, CPU only. Upstream publishes no Linux/macOS binary release assets (only source tags and Docker images), so the formula builds the pinned `v3.3.0` source tarball with CMake (`pupnp`/libupnp, SQLite, TagLib, libexif, libmagic, libmatroska/libebml, duktape scripting, curl and ICU enabled; MySQL/PostgreSQL storage, libexiv2, ffmpeg/libavcodec, wavpack, ffmpegthumbnailer, LastFM, libzippp/ZIP download, libsystemd and npupnp are not compiled).
**Options:** None. The formula installs a loopback configuration at `$(brew --prefix)/var/gerbera/config.xml`, seeded on first start from the pristine sample at `$(brew --prefix)/share/gerbera/config.xml` with UI accounts enabled (user `admin`, generated 64-hex password) and mode `600`; that editable copy persists across upgrades.
**Commands:** `gerbera` (service launcher; forwards upstream options such as `--check-config`, `--create-config`, `-c/--config`, `-p/--port`, `-i/--ip`, `-e/--interface`, `-v/--version`, `--compile-info`; `-h`/`--help` prints launcher usage).

```bash
brew services start heretek-ai/tap/gerbera
curl http://127.0.0.1:18107/
gerbera --check-config -c "$(brew --prefix)/var/gerbera/config.xml"
grep 'account user=' "$(brew --prefix)/var/gerbera/config.xml"
```

The brew service binds `127.0.0.1:18107` (tap port registry; upstream documents ports `>=49152` and defaults to an auto-selected port on a network interface, but libupnp 22.4.1 removed the restriction and this pinned build binds `127.0.0.1:18107`). The launcher seeds `var/gerbera/config.xml` on first run with a fresh generated admin password (the shipped sample carries a generate marker, never a credential), refuses to start while that marker or the stock upstream password remains, and never overwrites an existing config on upgrade; the pkgshare copy is the pristine reset reference. The SQLite database (`gerbera.db`) and bookmark live under `var/gerbera`, and `<udn>grb_udn_auto</udn>` makes each installation generate and store its own unique UDN in that database. UI accounts are enabled because the web UI can browse and download files visible to the service user; change the admin password (or disable the UI) before exposing it. SSDP/UPnP discovery uses UDP port `1900`, and a loopback bind does not advertise the server to LAN renderers: for LAN UPnP clients set `<ip>` in the config to a specific LAN interface address (Gerbera cannot bind `0.0.0.0`) and allow TCP `18107` plus UDP `1900` on the firewall. UI and media HTTP are plain HTTP with a weak MD5-token login encoding, so front public UI access with your own TLS reverse proxy. The service logs to `var/log/gerbera.log`. Transcoding profiles in the sample are disabled upstream defaults whose `ffmpeg`/`vlc` commands are not declared dependencies. The standalone package (`gerbera-3.3.0-linux-x86_64.tar.zst`) ships the same launcher and server binary with `$ORIGIN/../lib` RPATHs and bundles the Homebrew-linked closure (`libupnp`/`libixml`, `spdlog`, `fmt`, `jsoncpp`, `pugixml`, `duktape`, `taglib`, `libmagic`, `libexif`, `libebml`, `libmatroska` and ICU 79) under `lib/` for root consumption inside LXCs; the host must still provide `libcurl.so.4`, `libsqlite3.so.0`, `libuuid.so.1`, zlib, glibc and libstdc++ on the loader path. The package seeds `<package>/var/gerbera/config.xml` on first run and exports `GERBERA_DATADIR=<package>/share/gerbera`; network ports and accounting for the LXC installer live in `scripts/port_registry.json` and the formula caveats. Licence: GPL-2.0-only.
### gufo

**Upstream:** [gufo-org/gufo](https://github.com/gufo-org/gufo)
**Purpose:** Pure C11/C++20/HIP multimodal inference engine for AMD Strix Halo, with an OpenAI/Anthropic/Ollama-compatible server mode.
**Platforms/backends:** Linux only; ROCm `gfx1151`.
**Options:**
- `--with-tools` installs `gufo-kernel-bench` and `gufo-tune-hipblaslt`.
- `--with-znver4` is accepted for CI/ledger compatibility; Gufo v0.40.0 no longer pins a `znver5` host ISA, so the formula applies the znver4 override only on older upstream trees that still set `GUFO_MARCH_FLAG`.
- `--with-npu` requires Xilinx XRT at build time and fails if no XRT installation is found.

```bash
gufo --version
gufo --help
gufo probe
gufo serve llm --model /path/to/model.gguf --host 127.0.0.1 --port 18001
```

Models are stored under `~/.cache/gufo/models` by default; override with `GUFO_MODELS_DIR` or `--model-dir`.
The brew service runs `gufo serve llm` on `127.0.0.1:18001` and requires a GGUF at `$(brew --prefix)/var/gufo/model.gguf` (place or symlink one before `brew services start gufo`).

### gufo-ds41

**Upstream:** [franzmoca/ds41-gufo-extension](https://github.com/franzmoca/ds41-gufo-extension) (built with its flake-pinned [gufo-org/gufo](https://github.com/gufo-org/gufo) revision)
**Purpose:** Upstream Gufo compiled with the DeepSeek-V4.1-Flash (763B) Strix Halo source extension, supporting resident and SSD-streamed expert execution, DSpark speculative decoding, and Engram tables. Replaces the deprecated `gufo-franzmoca` fork.
**Platforms/backends:** Linux only; ROCm `gfx1151`. The upstream binary is installed as `gufo-ds41`, not `gufo`.
**Options:**
- `--with-tools` installs `gufo-ds41-kernel-bench` and `gufo-ds41-tune-hipblaslt`.
- `--with-znver4` is accepted for CI/ledger compatibility; the flake-pinned Gufo revision no longer pins a `znver5` host ISA, so the formula applies the znver4 override only on older upstream trees that still set `GUFO_MARCH_FLAG`.
- `--with-npu` requires Xilinx XRT at build time and fails if no XRT installation is found.

```bash
gufo-ds41 --help
gufo-ds41 --version
gufo-ds41 serve llm --model /path/to/model.gguf --stream-experts --host 127.0.0.1 --port 18003
```

`gufo-ds41` has no brew service block; start it manually with the command above. It installs alongside `gufo` without binary collisions.

### hipfire

**Upstream:** [warpfront/hipfire](https://github.com/warpfront/hipfire)
**Purpose:** Native Rust + HIP inference engine for AMD RDNA and CDNA GPUs, with an OpenAI-compatible daemon, curated model registry, quantization, benchmarks, and prebuilt HIP kernel packs.
**Platforms/backends:** Linux x86_64 only. The default install targets `gfx1151` (Strix Halo / Ryzen AI Max) and installs its prebuilt kernel pack. The optional kernel packs add `gfx1100` (RDNA3), `gfx1201` (RDNA4), or `gfx906` (Vega 20 / GCN5). ROCm is loaded dynamically at runtime.
**Options:**
- `--with-gfx1100` installs the `gfx1100` kernel pack instead of the bundled `gfx1151` pack.
- `--with-gfx1201` installs the `gfx1201` kernel pack.
- `--with-gfx906` installs the `gfx906` kernel pack.

Only one kernel-pack option may be selected. The release binaries themselves are shared across these packs.

```bash
hipfire --help
hipfire pull qwen3.8:27b-mq4-xts
hipfire serve 127.0.0.1:18011 --no-prewarm
hipfire profile
```

The service listens on `127.0.0.1:18011`. hipfire has no `--port` flag; the service uses the documented positional `HOST:PORT` bind. ROCm 7.2 or newer is required for `gfx1151`; RDNA4 needs ROCm 6.4 or newer. The CLI's `daemon` helper stays under `libexec/bin`, beside the kernel packs, so `PATH` does not gain a generic `daemon` command.

### hickory-dns

**Upstream:** [hickory-dns/hickory-dns](https://github.com/hickory-dns/hickory-dns)
**Purpose:** Safe and secure DNS server with a variety of protocol features (DNSSEC, TSIG, SIG(0), DoT, DoQ, DoH), operable as an authoritative server, forwarding resolver, stub resolver, or experimental recursor.
**Platforms/backends:** Linux and macOS; CPU only. Upstream publishes no binary release assets, so the formula builds the `hickory-dns` server binary from the pinned source tarball with Cargo using the upstream default features (`sqlite`, `resolver`).
**Options:** None. The formula installs a loopback forwarding configuration at `etc/hickory-dns/named.toml` (`127.0.0.1:18053`, forwarding to `8.8.8.8` over UDP and TCP); that editable copy persists across upgrades, and `share/hickory-dns/named.toml` keeps the pristine packaged sample. Edit the etc copy to point at your own resolvers and zones.
**Commands:** `hickory-dns`.

```bash
hickory-dns --version
hickory-dns --validate -c "$(brew --prefix)/etc/hickory-dns/named.toml" -z "$(brew --prefix)/var/hickory-dns"
brew services start heretek-ai/tap/hickory-dns
```

The service listens on `127.0.0.1:18053` (an unprivileged port; upstream defaults to `0.0.0.0:53`, which needs privileges a Homebrew service does not have) and logs to `$(brew --prefix)/var/log/hickory-dns.log`. A standalone package (see `pkg/packages.json`) ships the same binary with a `$ORIGIN/../lib` RPATH for root consumption inside LXCs.

### immich-power-tools

**Upstream:** [immich-power-tools/immich-power-tools](https://github.com/immich-power-tools/immich-power-tools)
**Purpose:** Unofficial Immich web client for bulk library organization: people management and merge suggestions, potential albums, missing-location fixes, library analytics, natural-language smart search, and bulk date offsets.
**Platforms/backends:** Linux only; CPU. Upstream publishes tag releases with no binary assets (canonical distribution is its Docker image), so the formula mirrors upstream's Dockerfile from the pinned source tarball: `bun install --frozen-lockfile` (npm fails on upstream's postcss override with `EOVERRIDE`), `npm run build`, then stages the Next.js standalone output with `static/`, `public/`, the SQLite migrations, and the `@libsql`/`libsql` native modules, dropping the musl native variants. The staged Next tracing root is pinned to the build tree so a stray lockfile above the build cannot mirror host paths into the keg.
**Options:** None. External and not bundled: your Immich server (`IMMICH_URL`, Immich 3.0+ required by upstream v0.22.0+) and direct access to its PostgreSQL (`DATABASE_URL`, or `DB_USERNAME`/`DB_PASSWORD`/`DB_HOST`/`DB_PORT`/`DB_DATABASE_NAME`). Secrets (`JWT_SECRET`, `DATABASE_URL`/`DB_*`, optional `IMMICH_API_KEY`) live in the mode-600 `var/immich-power-tools/credentials.env` the launcher parses itself — never in the brew services env file, whose generated Linux systemd-unit copy is mode 0644; only the non-secret `IMMICH_URL` rides that env file. Power Tools' own SQLite state auto-migrates on boot under `var/immich-power-tools/app.db` in a mode-0700 directory; the Immich database is never migrated by this formula. No standalone `.tar.zst` package is registered.
**Commands:** `immich-power-tools` (service launcher over the standalone server).

```bash
# Supply IMMICH_URL through the mode-600 brew services env file and
# JWT_SECRET (openssl rand -base64 32) / DATABASE_URL (or the DB_* set)
# through var/immich-power-tools/credentials.env (mode 600); see formula caveats.
brew services start heretek-ai/tap/immich-power-tools
```

The service binds `127.0.0.1:18058` (upstream Docker default `0.0.0.0:3000`) and logs to `$(brew --prefix)/var/log/immich-power-tools.log`. Front it with your own TLS reverse proxy; the pristine upstream variable sample ships at `$(brew --prefix)/share/immich-power-tools/.env.sample`.

### huly

**Upstream:** [hcengineering/huly-selfhost](https://github.com/hcengineering/huly-selfhost) (Huly all-in-one team workspace, `v0.7.242`, EPL-2.0)
**Purpose:** Self-hosted Huly team workspace combining project management, chat, documents, and real-time collaboration in one platform. Upstream's supported self-host distribution is a 13-service Docker Compose stack (nginx, CockroachDB, Redpanda, MinIO, Elasticsearch, rekoni, transactor, collaborator, account, workspace, front, fulltext, stats) driven by pinned `hardcoreeng/*` images.
**Platforms/backends:** Linux only, CPU only (Docker Engine with the Compose v2 plugin is an external runtime prerequisite; no native binary, source build, or container images are bundled). The formula is an honest text-keg wrapper (script-only, no ELF): it ships the pinned `v0.7.242` `compose.yml`, `.huly.nginx` and upstream reference files under `share/huly`, and installs `bin/huly` (symlink to `libexec/huly`) to drive `docker compose`.
**Options:** None.
**Commands:** `huly` (`up` default foreground stack; also `init`, `start`, `stop`, `restart`, `down`, `ps`, `logs`, `pull`, `config`, `compose`; `--help`/`--version` are read-only and need no Docker).

```bash
huly init
$EDITOR "$(brew --prefix)/var/huly/huly.env"
brew services start heretek-ai/tap/huly
huly ps
curl -I http://127.0.0.1:18119/
```

`huly init` (or the first `up`) creates the per-instance state directory (`var/huly` in the Homebrew keg; `HULY_VAR` overrides) with a mode-0600 `huly.env` and materializes `compose.yml` plus `.huly.nginx` from the keg. The env file is generated once and preserved across upgrades: it holds freshly generated `SECRET`, `CR_USER_PASSWORD` and `REDPANDA_ADMIN_PWD` values (never printed) plus `DOCKER_NAME=huly_v7`, `HOST_ADDRESS=localhost:18119`, `SECURE=`, `HTTP_BIND=127.0.0.1`, `HTTP_PORT=18119`, `TITLE`, `DEFAULT_LANGUAGE`, `LAST_NAME_FIRST`, CockroachDB/Redpanda settings, and empty `VOLUME_*_PATH` entries. Rotating these secrets breaks existing state, so back up `huly.env` together with the Docker volumes. The brew service binds loopback `127.0.0.1:18119` in plain HTTP (the compose nginx service publishes `${HTTP_BIND}:${HTTP_PORT}:80`; upstream's sample defaults to all interfaces on port 8080) and logs to `var/log/huly.log`. All other Huly services stay on the private Compose network and are not published on the host. For LAN or public use, front the bind with your own TLS reverse proxy, set `HOST_ADDRESS` (and `SECURE=true` for HTTPS URLs) to the public origin, and do not expose the plain-HTTP bind raw.

The launcher exports `HULY_VERSION=v0.7.242` from the installed package version so Compose runs the matching `hardcoreeng/*` images; upgrading the formula moves the stack images together. Upstream `MIGRATION.md` records no configuration changes for `v0.7.242`, and warns against upgrading directly from v6 to v7 without the documented backup/restore migration. Upstream also warns that the shipped CockroachDB and Redpanda settings are not production-ready, and its compose services hardcode the internal MinIO credentials (`minioadmin`/`minioadmin`) on the private network. Optional upstream mail, LiveKit/Love calls, AI bot, calendar and OAuth integrations are not enabled in the shipped compose file; extend the stack with a `compose.override.yml` in the state directory if needed. Persistent data lives in Docker named volumes by default (`huly_v7_elastic`, `huly_v7_files`, `huly_v7_cr_data`, `huly_v7_cr_certs`, `huly_v7_redpanda`) or under operator-set absolute `VOLUME_*_PATH` host directories; `huly down` keeps them and `brew uninstall huly` leaves the state directory and volumes in place. Backup is operator-managed (upstream's main-branch backup scripts are not in the pinned tarball). The standalone package (`huly-0.7.242-linux-x86_64.tar.zst`) ships the same text keg with `relocate_huly` rewriting the default state path to `<package>/var/huly` (`HULY_VAR` still overrides); it still requires Docker Engine with Compose v2 on the host and network access to pull the pinned images, and is consumed by the ProxmoxVE LXC installer which provisions Docker and pins the package version. Licence: EPL-2.0; the pulled Huly service images are distributed under upstream's terms.

### hypermind

**Upstream:** [lklynet/hypermind](https://github.com/lklynet/hypermind)
**Purpose:** Decentralized, stateless P2P deployment counter and ephemeral chat dashboard ("The High-Availability Solution to a Problem That Doesn't Exist"): a Node.js/Express dashboard whose page and `GET /api/stats` endpoint report how many nodes are currently on the Hyperswarm DHT topic, with optional chat and map visualizations.
**Platforms/backends:** Linux only, CPU only. Upstream publishes no release binaries (only the `ghcr.io/lklynet/hypermind` Docker image and tagged source); the formula builds from the pinned `v1.0.1` source tarball mirroring the upstream Dockerfile (`npm ci --omit=dev`, production env, `node server.js`) on brewed Node 24. The packaged `node_modules` keep only the linux-x64 prebuilt `sodium-native` and `udx-native` native addons (other platform and Bare-runtime prebuilds are pruned); the launcher enforces Node 24.x.
**Options:** None.
**Commands:** `hypermind` (foreground service launcher; `--help` gives usage, `--version` prints the pinned version).

```bash
hypermind --help
hypermind --version
brew services start heretek-ai/tap/hypermind
curl http://127.0.0.1:18137/api/stats
```

The brew service binds `127.0.0.1:18137` (`HOST`/`PORT` in the service environment; upstream's Docker default is `0.0.0.0:3000`, tap port 18137). Upstream's `app.listen(PORT)` has no host knob and binds all interfaces; the formula applies a minimal one-line packaging patch to `src/web/server.js` so the documented `HOST` variable is honoured and defaults to loopback, while Hyperswarm's own P2P sockets are unaffected. The dashboard and API serve plain HTTP with no TLS listener: front them with your own TLS reverse proxy before exposing beyond loopback, and do not publish the plain-HTTP port raw to the internet. Non-secret settings (`HOST`, `PORT`, `ENABLE_CHAT`, `ENABLE_MAP`, `ENABLE_THEMES`, `VISUAL_LIMIT`, `MAX_PEERS`, `MAX_CONNECTIONS`, `MAX_RELAY_HOPS`, `PEER_TIMEOUT`, `HEARTBEAT_INTERVAL`, `CONNECTION_ROTATION_INTERVAL`, `MAX_MESSAGE_SIZE`, `CHAT_RATE_LIMIT`, `TOPIC_NAME`) can be overridden through the per-service `hypermind.env` file documented in `brew info heretek-ai/tap/hypermind` caveats; no database, accounts, or secrets exist, the P2P identity is generated in memory at every start, and counts reset on restart. The node joins the public Hyperswarm DHT over outbound UDP/TCP, so it needs network egress and benefits from UDP NAT traversal/host networking (upstream's Docker notes require host networking for the same reason); upstream's separate Hypermind-Swarm social fork is not bundled. Service logs go to `$(brew --prefix)/var/log/hypermind.log`. The standalone package (`hypermind-1.0.1-linux-x86_64.tar.zst`) ships the same keg with `$ORIGIN` RPATHs on every ELF, resolves Node 24.x from `PATH` (the launcher enforces major 24), and is consumed by the ProxmoxVE LXC installer (`ct/hypermind.sh`). Licence: MIT (the app is explicitly a joke/novelty project; review upstream expectations before relying on it for anything).
### icecast

**Upstream:** [icecast.org](https://icecast.org/) (source: [xiph/icecast-server](https://gitlab.xiph.org/xiph/icecast-server))
**Purpose:** Streaming media (audio/video) server for Ogg (Vorbis/Theora), Opus, WebM and MP3 streams: a source encoder connects with the `source` credentials and listeners fetch the mountpoints it publishes.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no Linux/macOS binaries, so the formula builds the pinned upstream 2.5.0 source tarball with its full format set.
**Options:** None.
**Commands:** `icecast` (foreground server; `-b` daemonizes; `-c <file>` selects the config; `-v`/`--version` prints the version; `-V` prints build info; `--export-database` exports the runtime database).

```bash
brew services start heretek-ai/tap/icecast
curl http://127.0.0.1:18034/status-json.xsl
```

The brew service binds `127.0.0.1:18034` (tap port registry; upstream defaults to all interfaces on port 8000). The editable configuration lives at `$(brew --prefix)/var/icecast/icecast.xml`, seeded on first start from the password-free sample at `$(brew --prefix)/share/icecast/icecast.xml` with generated source, relay and admin passwords (mode 600); the launcher refuses to start while a placeholder password or generate marker remains. Running on the loopback bind suits local/private use; for public streaming edit `<bind-address>`/`<port>` and front the port with your own TLS reverse proxy (listener and source traffic is plain HTTP until you add it). Upstream icecast2 refuses to run as root (unless PID 1); in an LXC/container create an unprivileged user owning `var/icecast` + `var/log/icecast` and launch as that user. Logs go to `var/log/icecast/`; the web status pages are at `/status.xsl` and `/status-json.xsl`, and `/admin/` uses the `admin` credentials from the config. The standalone package (`icecast-2.5.0-linux-x86_64.tar.zst`) ships the same launcher and server binary with `$ORIGIN/../lib` RPATHs plus the bundled `libigloo`/`librhash`/`libtheora`/`libspeex`/`libcrypt`/`openssl@4` closure for root consumption inside LXCs (see `pkg/packages.json`).

### inbox-zero

**Upstream:** [elie222/inbox-zero](https://github.com/elie222/inbox-zero)
**Purpose:** AI email assistant for Gmail and Outlook (Inbox Zero): triage, auto-drafting, newsletter/calendar handling, and analytics over Gmail/Outlook mailboxes.
**Platforms/backends:** Linux and macOS; CPU only. Upstream's canonical self-host distribution is its Docker image, so the formula mirrors the upstream Dockerfile builder stage from the pinned `v2.30.0` source tarball (`pnpm install`, `prisma generate`, `DOCKER_BUILD=true` Next.js standalone build) and stages the standalone tree under `libexec/app`, plus `.next/static`, `public/`, and `prisma/`. A keg-local Prisma CLI (the `apps/web`-pinned prisma version) applies the one-time `migrate deploy`.
**Options:** None.
**Commands:** `inbox-zero` (service launcher over the standalone server).

PostgreSQL is external and not bundled: create the database, apply the pinned schema once with the documented `migrate deploy` command, then start the service. Supply the required variables (`DATABASE_URL`, `GOOGLE_CLIENT_ID`, `GOOGLE_PUBSUB_TOPIC_NAME`, `EMAIL_ENCRYPT_SECRET`, `EMAIL_ENCRYPT_SALT`, `DEFAULT_LLM_PROVIDER`, `INTERNAL_API_KEY`, plus `AUTH_SECRET` or `NEXTAUTH_SECRET` for sign-in sessions) through the per-service `inbox-zero.env` file documented in the formula caveats. The brew service binds `127.0.0.1:18057` (`HOSTNAME`/`PORT`; upstream's Docker default is port 3000). Set `NEXT_PUBLIC_BASE_URL` in the service env file to the public URL before the first start: the launcher rewrites the `NEXT_PUBLIC_*` build placeholders in the staged static chunks on first start only (mirroring upstream's `replace-next-public-placeholders.sh`), so changing them later requires reinstalling. Redis/Upstash is optional-external (fail-open when unset); `QUEUE_BACKEND=bullmq` needs the upstream BullMQ worker, which is not bundled (the default internal queue needs no worker). Scheduled jobs do not run in the web process: run the `/api/cron/*` endpoints from your own scheduler as documented in the caveats. The standalone package (`inbox-zero-2.30.0-linux-x86_64.tar.zst`) carries the same keg for root consumption inside LXCs.
### itop

**Upstream:** [Combodo/iTop](https://github.com/Combodo/iTop)
**Purpose:** Web-based IT service management (ITSM) and CMDB platform: helpdesk/incident/change management, service and contract management, and impact analysis.
**Platforms/backends:** Linux and macOS; CPU only. Upstream explicitly publishes its installable zip package (not the GitHub source archive) as the release asset, so the formula installs that pinned `3.3.0-1` zip verbatim as a pristine text-only `web/` tree under `libexec`, and serves it with nginx + php-fpm following upstream's documented NGINX path. iTop 3.3 supports PHP 8.2-8.4 only, so the formula pins the keg-only `php@8.4` (Homebrew's default `php` 8.6 is outside the supported range); `graphviz` (for the `dot` binary lifecycle/impact graphs use) and `nginx` are runtime dependencies.
**Options:** None. The formula installs no editable configuration: iTop hardcodes its mutable paths inside the app root (`conf/production/config-itop.php`, `data/`, `log/`, `env-*/`, `extensions/`), so the launcher materializes a mutable copy of the web tree at `var/itop/web` on first start only and serves that live tree thereafter; the keg copy stays pristine.
**Commands:** `itop` (service launcher; supervises nginx + php-fpm in the foreground).

```bash
brew install mariadb@11.8      # external database is required, not bundled (see below)
brew services start mariadb@11.8
export MYSQL_HISTFILE=/dev/null   # keep the statements below out of the client history
# Fresh Homebrew MariaDB initializes root@localhost with unix_socket auth and an
# invalid password, and creates an all-privilege socket-authenticated account for
# the installing OS user: connect as that user (plain `mariadb` defaults to the
# OS login name; `root` would need sudo). On an existing server whose root has a
# password, use `-u root -p` instead.
$(brew --prefix mariadb@11.8)/bin/mariadb <<'EOSQL'
CREATE DATABASE itop CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'itop'@'127.0.0.1' IDENTIFIED BY '<strong password>';
GRANT ALL PRIVILEGES ON itop.* TO 'itop'@'127.0.0.1';
FLUSH PRIVILEGES;
EOSQL
brew install heretek-ai/tap/itop   # formula keg; pristine web/ stays under libexec
brew services start itop      # first start materializes var/itop/web
# open http://127.0.0.1:18050/ and complete the setup wizard with the database details above (use 127.0.0.1, not localhost, as the database server)
curl -sI http://127.0.0.1:18050/
```

The brew service binds `127.0.0.1:18050` (`ITOP_HOST`/`ITOP_PORT` in the service environment, overridable via the service env file documented in `brew info heretek-ai/tap/itop` caveats); php-fpm listens on a unix socket under `var/itop/run`, not on a tap port, and the rendered nginx config mirrors the zip's shipped `.htaccess` deny rules (no web access to `conf/`, `data/`, `log/` or compiled files under the `env-*/` trees — only static theme assets are served). A database is required and external: MySQL 5.7+ or MariaDB 10.6-11.8 (upstream prefers MariaDB and recommends against MySQL 8); start it and create the database and user first (commands above) and enter their details in the setup wizard — enter `127.0.0.1` as the database server, not `localhost` (which makes PHP's mysqli connect over the Unix socket and miss the `'itop'@'127.0.0.1'` account created above) — no credential is baked into the formula or the service unit, and the generated `config-itop.php` (which holds the database password) should be `chmod 400 $(brew --prefix)/var/itop/web/conf/production/config-itop.php` (owner-read only) after setup. In the wizard, set the Graphviz path to the output of `echo "$(brew --prefix)/opt/graphviz/bin/dot"` run in a shell (e.g. `/opt/homebrew/opt/graphviz/bin/dot` on Apple Silicon): the wizard does not expand `$(brew --prefix)`, so entering the literal expression fails its path check, and running the `dot` binary itself prints nothing usable. Front the loopback port with your own TLS reverse proxy before exposing iTop beyond this host. `brew upgrade itop` updates only the pristine keg copy: stop the service, back up `var/itop/web`, replace its code preserving `conf/`, `data/`, `log/`, `extensions/`, `env-*/` and `.itop-tree-complete` (the launcher's completion marker — without it the launcher refuses the replaced tree and the upgrade wizard never becomes reachable), restore write access with `chmod u+w $(brew --prefix)/var/itop/web/conf/production/config-itop.php` (under `$ITOP_VAR/web/conf/production/config-itop.php` when the var location is overridden) before restarting with `brew services start itop` and running the upgrade wizard at `/setup/` (the wizard is unavailable until the service is restarted, and it rejects an existing configuration it cannot write), then restrict it again with `chmod 400` afterward. No standalone package is registered for itop: a standalone tarball would still need host `php@8.4`, `nginx`, `graphviz` and an external MariaDB/MySQL, so that relocation is deferred; the brew bottle is fully functional.

### jellyfin-vue

**Upstream:** [jellyfin/jellyfin-vue](https://github.com/jellyfin/jellyfin-vue)
**Purpose:** Experimental alternative browser-based Vue 3 web client for Jellyfin (not feature-complete; upstream does not plan to replace the main Jellyfin Web client).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no GitHub release assets (last tag is the 2023 prerelease 0.3.1; the README states no stable releases yet) and its Docker image (`packaging/docker/Dockerfile`) builds `packages/frontend` on Node 24 with `pnpm ci && pnpm build` (`IS_STABLE=0`, `COMMIT_HASH`) then serves `dist/` with nginx. This formula mirrors that builder stage from the pinned master commit tarball (`0.3.1.20261202000227-git112c143`, `pnpm install --frozen-lockfile` + `pnpm build`, Node 24 + pnpm build-only), stages the built SPA under `libexec/site`, and serves it with the brew `nginx` (sole runtime dependency; text-only keg, no ELF).
**Options:** None.
**Commands:** `jellyfin-vue` (service launcher; serves the static site in the foreground).

```bash
brew services start jellyfin-vue   # client on http://127.0.0.1:18114/
curl http://127.0.0.1:18114/
curl http://127.0.0.1:18114/config.json
```

Jellyfin Vue is a browser-only client: there is no server account system, database, or server-side state, and no default credentials. Open the page in a browser and point it at your own Jellyfin server; accounts, preferences, and cached data live in the browser (localStorage/IndexedDB), and the browser connects directly to the Jellyfin server. The browser must be able to reach that server; an HTTPS-served frontend requires an HTTPS Jellyfin server (mixed content is blocked) with CORS allowing the client's origin or the two served same-origin behind your reverse proxy.

The launcher renders `config.json` under `$(brew --prefix)/var/jellyfin-vue/run/nginx` at every start (served no-store at `/config.json`) mirroring upstream `packaging/docker/contents/setup.sh`: `DEFAULT_SERVERS` (comma-separated default Jellyfin server URLs, default empty so the user enters one), `HISTORY_ROUTER_MODE` (`0` selects hash routing; anything else, including unset, selects history routing with an nginx `index.html` fallback), and `DISABLE_SERVER_SELECTION=1` (`allowServerSelection` false), or an operator-supplied `JELLYFIN_VUE_CONFIG_FILE` served verbatim. The pristine upstream `config.json` sample ships at `share/jellyfin-vue/config.json`; the built site keeps upstream's default copy. The brew service binds `127.0.0.1:18114` (`JELLYFIN_VUE_HOST`/`JELLYFIN_VUE_PORT`, overridable via the service env file documented in `brew info heretek-ai/tap/jellyfin-vue` caveats, where the env file must be mode 600); upstream's Docker nginx listens on port 80. Front the loopback port with your own TLS reverse proxy for LAN or public use (browsers block mixed content against a plain-HTTP Jellyfin server once the client is HTTPS; upstream also warns its hosted HTTPS instance only works for Jellyfin servers behind an HTTPS reverse proxy). The standalone package (`jellyfin-vue-0.3.1.20261202000227-git112c143-linux-x86_64.tar.zst`) carries the same launcher, mime-types copy, built site, and share sample for root consumption inside LXCs: the host must provide `nginx` on PATH (relocation rewrites the baked nginx path to it and defaults the var tree to `<package>/var/jellyfin-vue`), and `JELLYFIN_VUE_CONFIG_FILE` can point at an editable `config.json` seeded from the share sample. Upstream is licensed GPL-3.0-only and remains experimental.

### jellyplex-watched

**Upstream:** [luigi311/JellyPlex-Watched](https://github.com/luigi311/JellyPlex-Watched)
**Purpose:** Sync watched and in-progress history between Plex, Jellyfin and Emby servers locally, matching items by provider ids and file locations and mapping users/libraries per server.
**Platforms/backends:** Linux, CPU only. Upstream publishes no binary release assets for `v9.1.0` (its distribution is the `luigi311/jellyplex-watched` Docker image), so the formula mirrors the image from the pinned source tarball: the committed `uv.lock` runtime closure is exported with `uv export --frozen --no-dev` and installed as cp313 manylinux wheels with `uv pip install --only-binary :all:` for `python@3.13` (matching upstream `.python-version`/Dockerfile), while `main.py`, `src/`, `sample.config.yaml` and `LICENSE` are staged under `libexec/app` behind a self-locating launcher.
**Options:** None.
**Commands:** `jellyplex-watched` (sync daemon; also `jellyplex-watched login plex` to link a Plex account and print its token, `--help`, `--version`).

```bash
$EDITOR "$(brew --prefix)/etc/jellyplex-watched/config.yaml"  # servers, tokens/API keys, mappings, dryrun (chmod 600)
brew services start heretek-ai/tap/jellyplex-watched
jellyplex-watched login plex
```

The brew service runs `jellyplex-watched` with `YAML_FILE=$(brew --prefix)/etc/jellyplex-watched/config.yaml` (seeded once mode 0600 from the pristine `share/jellyplex-watched/config.yaml` sample; upgrades never overwrite etc) and logs to `$(brew --prefix)/var/log/jellyplex-watched.log`; the working directory is `var/jellyplex-watched`, where the default relative `log_file`/`mark_file` land. The sample carries placeholder media-server URLs and `PLEX_TOKEN_HERE`/`JELLYFIN_API_KEY_HERE`/`EMBY_API_KEY_HERE` credentials, and upstream defaults `dryrun: true`: edit the config (and set `dryrun: false` or `JPW_DRYRUN=false` once satisfied) before expecting watched changes. `JPW_`-prefixed environment variables override YAML fields; legacy dotenv `ENV_FILE`/`.env` files remain supported upstream. Plex, Jellyfin, Emby and their metadata are external and not bundled. JellyPlex-Watched binds no network port — it is an outbound-only periodic sync client toward the configured media-server hosts, so tap port 18129 is reserved in `scripts/port_registry.json` only (`configurable: false`) and nothing listens locally. The standalone package (`jellyplex-watched-9.1.0-linux-x86_64.tar.zst`) carries the same Python source, pinned cp313 wheels and relocated launcher (`python3.13` from PATH, default state under `<package>/var/jellyplex-watched`) for root consumption inside LXCs; the host must provide CPython 3.13 and the system glibc loader libraries, no Linuxbrew. Upstream is licensed GPL-3.0-only.

### invokeai

**Upstream:** [invoke-ai/InvokeAI](https://github.com/invoke-ai/InvokeAI)
**Purpose:** Invoke (InvokeAI) is a free, open-source creative engine for local image and video generation: a FastAPI backend with a React workbench UI (webv2 plus the legacy webv1 fallback), layered canvas, Projects, node workflows, model manager and multiuser sign-in. Models and optional external provider keys are operator-supplied and never bundled.
**Platforms/backends:** Linux x86_64; CPU by default. The formula is a text-only script keg: the pinned v7.0.0 source tarball supplies the upstream license texts and metadata, and no Python/PyTorch runtime enters the bottle. The first runtime-creating invocation creates a CPython 3.12 venv under `$(brew --prefix)/var/invokeai/<backend>` with `uv` and installs the exact `invokeai==7.0.0` PyPI distribution (wheel sha256 `55904cd598998bff7187054c3c4b4885bf1dead83f1446f5d82ac084d14de92c`; it already carries both built frontends and all application Python sources) plus its torch closure (`--torch-backend=cpu` by default). `INVOKEAI_TORCH_BACKEND` can select `cu130` (NVIDIA host driver/device passthrough supplied by the operator), `xpu` or `rocm7.2`; upstream's ROCm 10 path needs target-specific AMD index kernel packages rather than `uv --torch-backend` and is not automated by this tap. No GPU driver or device passthrough is bundled.
**Options:** None.
**Commands:** `invokeai` (server launcher; `setup` subcommand forwards to `invokeai-setup`), `invokeai-web` (upstream-compatible server launcher name), `invokeai-setup` (first-run runtime manager: `--status`, `--json`, `--check`, `--repair`, `--reset --yes`, `--log`, `--backend`).

```bash
invokeai --version
invokeai-setup
invokeai-setup --status
brew services start heretek-ai/tap/invokeai
curl -fsS --max-time 5 http://127.0.0.1:18122/api/v1/app/version
```

The first setup downloads several GB of PyTorch and dependency wheels (network required), requires at least 20 GiB free under `var/invokeai` unless `INVOKEAI_SKIP_DISK_CHECK=1`, and takes several minutes; `invokeai --help`/`--version` and `invokeai-setup --status` skip setup and write no runtime files. The brew service binds `127.0.0.1:18122` (`INVOKEAI_HOST`/`INVOKEAI_PORT`; upstream's default is `127.0.0.1:9090` and the upstream Docker image binds `0.0.0.0:9090`) and logs to `$(brew --prefix)/var/log/invokeai.log`. Front any LAN or public deployment with your own TLS reverse proxy (uvicorn speaks plain HTTP unless you configure `INVOKEAI_SSL_CERTFILE`/`INVOKEAI_SSL_KEYFILE`). Multiuser auth is upstream's default (`multiuser=true`): there are no default credentials; the first visitor on the loopback bind completes "Set up Invoke" to create the administrator account, so create it before changing the bind. Data lives under `$(brew --prefix)/var/invokeai/data` (`INVOKEAI_ROOT`): `invokeai.yaml`, the SQLite `invokeai.db` (upstream default; no external database is needed), `models/`, `outputs/`, `configs/`, `custom_nodes/` and the HuggingFace cache. Models are not bundled and download into that tree; an external MySQL 8.4+/MariaDB is optional only through upstream's `mysql` extra, which this formula does not install. The pinned wheel's sha256 is recorded in `share/invokeai/build-manifest.json`; application code is Apache-2.0 with separate model-component terms in the packaged `LICENSE-*` files, and downloaded weights retain their own licenses. The standalone package (`invokeai-7.0.0-linux-x86_64.tar.zst`) ships the same text keg with relocation rewriting the tool paths to PATH `python3.12`/`uv`, the var default to a package-relative location, and `INVOKEAI_ALLOW_ROOT=1` so root/LXC consumers can run first-run setup (the host must provide `python3.12`, `uv`, and OpenGL/GLib libraries such as `libgl1`/`libglx-mesa0`/`libglib2.0-0`); its state lives under `<package>/var/invokeai` and first setup installs `invokeai==7.0.0` from PyPI with uv.

### janitorr

**Upstream:** [Schaka/janitorr](https://github.com/Schaka/janitorr)
**Purpose:** Media-library cleanup daemon for Radarr, Sonarr, Jellyseerr and Jellyfin/Emby: age- and disk-threshold-based deletion, tag deletion schedules, season/episode trimming, Seerr request cleanup, and "Leaving Soon" Jellyfin collections built from temporary symlinks.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes only source and multi-arch OCI images (`ghcr.io/schaka/janitorr:jvm-stable`); GitHub releases are tag-only with no assets. The formula builds the pinned `v2.2.2` source tarball with its Gradle 9.7.1 wrapper (`bootJar`, Kotlin 2.4.10, Spring Boot 4.1.1, Java 25) into one fat jar under `share/janitorr` and runs it on the `openjdk@25` dependency.
**Options:** None.
**Commands:** `janitorr` (`--help`/`--version` are read-only; any other invocation starts the scheduler daemon).

```bash
brew services start heretek-ai/tap/janitorr
$EDITOR "$(brew --prefix)/var/janitorr/application.yml"
```

Janitorr is a background cleanup scheduler, not a web application: it opens no listening socket and serves no UI or HTTP health endpoint (upstream's Spring Boot setup has no embedded servlet container). Reserved tap port = 18139 in `scripts/port_registry.json` only (`configurable: false`); nothing listens on it and there is no endpoint to open. Manage it with `brew services` and inspect `var/log/janitorr/janitorr.log` (the launcher also captures stdout/stderr at `var/log/janitorr.log`; set `JAVA_TOOL_OPTIONS`, e.g. `-Xmx256m`, through the services env file for small hosts — keep secrets out of that env file).

Configuration is required: the jar's default `application.yml` defines no `application` cleanup blocks, so the daemon refuses to start without an editable copy. On first start the launcher seeds `var/janitorr/application.yml` (mode 600) from the packaged `share/janitorr/application-template.yml` and rewrites `logging.file.name`, `file-system.leaving-soon-dir` and `file-system.media-server-leaving-soon-dir` under `var/janitorr`; existing edits persist across upgrades. The sample is derived from upstream's `application-template.yml` at the pinned tag with every client disabled (Sonarr, Radarr, Bazarr, Jellyfin, Emby, Jellyseerr, Jellystat, Streamystats, janitorr-stats) and every cleanup schedule disabled (`media-deletion`, `tag-based-deletion`, `episode-deletion`), with `dry-run: true`, so a fresh service starts cleanly and stays up with no external service reachable. Enable only the clients and cleanup schedules you run, replace their placeholder URLs and API keys (plus Jellyfin/Emby username/password when deletion is enabled), and turn dry-run off only when you trust the rules. Only one of Jellyfin/Emby and one of Jellystat/Streamystats may be enabled; Jellyfin/Emby deletion needs a user with file-delete permission, and Leaving Soon collections are always created regardless of dry-run. No database is used (Caffeine in-memory cache only) and every *arr/media-server/Seerr/stats service is external and not bundled; no daemon secret is generated by the formula. For filesystem access (Leaving Soon symlinks, seeding validation, disk thresholds) set `file-system.leaving-soon-dir`, `file-system.media-server-leaving-soon-dir` and `file-system.free-space-check-dir` to paths the daemon sees, make the leaving-soon directory writable, and mount the same media layout as the *arrs and Jellyfin; without shared filesystem access, disable the `file-system` block (disk-threshold deletion then falls back to the longest expiration). The standalone package (`janitorr-2.2.2-linux-x86_64.tar.zst`) is script-only (fat jar plus launcher, no ELF) with the launcher's java default relocated to `java` on PATH (host must provide Java >= 25, or set `JANITORR_JAVA`) and the var default relocated to `<package>/var/janitorr`; export `JANITORR_VAR` to keep state outside the versioned package (the LXC installer uses `/opt/janitorr/var/janitorr`). Licence: GPL-3.0-only; review upstream's warning before enabling real deletion.
### kanidm

**Upstream:** [kanidm/kanidm](https://github.com/kanidm/kanidm)
**Purpose:** Kanidm identity management platform: LDAP/HTTPS server daemon (`kanidmd`) with WebAuthn/OAuth2, plus the `kanidm` client CLI and `kanidm_ssh_authorizedkeys_direct` helper.
**Platforms/backends:** Linux and macOS; CPU only. Upstream publishes no binary release assets (the server is documented as a container deployment, and .deb packages are built in a separate packaging repo), so the formula builds `kanidmd` and the client tools from the pinned `v1.12.4` source tarball with Cargo, using a generated `homebrew` build profile that compiles Homebrew prefix paths (Web UI directory, config defaults) into the binaries. Upstream's `.cargo/config.toml` links Linux targets with clang + lld, declared as build dependencies on Linux; the client also links `libudev` on Linux (via `webauthn-authenticator-rs`), provided by brew's keg-only `systemd` formula.
**Options:** None. The formula installs an editable server configuration at `etc/kanidm/server.toml` binding `127.0.0.1:18044` (upstream defaults to `[::]:443`), with database, TLS certificates, backups, and the admin socket under `var/kanidm`; that editable copy persists across upgrades, and `share/kanidm/server.toml` keeps the pristine packaged sample.
**Commands:** `kanidmd`, `kanidm`, `kanidm_ssh_authorizedkeys_direct`. The unixd resolver and PAM/NSS modules are upstream's separate packages and are not shipped.

Set `domain`/`origin` in `server.toml` to your real hostname before running the commands below (the shipped `idm.example.com` placeholder only passes `configtest`): `cert-generate` mints the certificate for the configured `origin`, and changing `origin` afterward does not replace it, so clients would reject the certificate for the real hostname.

```bash
kanidmd version
kanidmd cert-generate -c "$(brew --prefix)/etc/kanidm/server.toml"
kanidmd configtest -c "$(brew --prefix)/etc/kanidm/server.toml"
brew services start heretek-ai/tap/kanidm
kanidmd recover-account admin -c "$(brew --prefix)/etc/kanidm/server.toml"
```

Replace the self-signed `cert-generate` certificates for production. The service logs to `$(brew --prefix)/var/log/kanidm.log`. No standalone package is registered for kanidm: its Web UI path is compiled into the binary at build time with no package-relative override, so a standalone tarball could not resolve it inside the extracted package.

### keila

**Upstream:** [pentacent/keila](https://github.com/pentacent/keila)
**Purpose:** Open-source newsletter tool: email marketing campaigns, sign-up forms and subscriber management (Elixir/Phoenix with Oban background jobs).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (only the `pentacent/keila` Docker image), so the formula builds the same mix release from the pinned `v0.40.2` source tarball following the upstream Dockerfile (deps.get/compile, npm assets, `assets.deploy` with phx.digest, `mix release`) and stages the full release tree (Erlang runtime included) under `libexec/keila-app`, with `bin/keila` a self-locating launcher that cds there.
**Options:** None. PostgreSQL is external via `DB_URL`; `SECRET_KEY_BASE` and `MAILER_SMTP_*` are required via the environment (brew service env file or your shell), never bundled. The packaged production config sets `:skip_migrations`, so the server never migrates or seeds on start: export the variables from the formula caveats in your shell first (single-quoted; your shell does not inherit the brew service env file, and do not source that env file — its unquoted values are not safe shell syntax), then run `keila eval "Keila.ReleaseTasks.init()"` once before first start (migrates and seeds the root account; `KEILA_USER`/`KEILA_PASSWORD` optional) and `keila eval "Keila.ReleaseTasks.migrate()"` after upgrades. Uploads default to `var/keila/uploads` (upstream's `./uploads` would land in the versioned keg); `USER_CONTENT_DIR` overrides. Each install gets its own mode-600 Erlang distribution cookie under `var/keila/.erlang.cookie`; no cookie ships in the bottle. `KEILA_VAR` (an absolute path) relocates the var root for both uploads and the cookie, including under the brew service (the service sets only `PORT=18040`; set `USER_CONTENT_DIR` too only if you want uploads elsewhere). Secret values belong in your shell or a mode-600 file you source: on Linux, Homebrew may copy service `environment_variables` into a mode-0644 systemd user unit, where any local user able to read the unit can see `DB_URL` credentials and `SECRET_KEY_BASE`. Do not manage shared or multi-user hosts with the brew service; run `keila` directly with the mode-600-sourced variables instead.
**Commands:** `keila` (launcher; `start` by default, every other release command passes through). Direct starts bind the upstream default port 4000 unless `PORT` is set; the brew service sets `PORT=18040`.

```bash
brew services start heretek-ai/tap/keila   # binds 0.0.0.0:18040 (PORT)
```

The endpoint has no host knob upstream, so the service binds all interfaces on `18040` rather than loopback: front it with a TLS reverse proxy and restrict the port with a host firewall (the upstream Docker deployment does the same). Set the public endpoint URL the proxy serves — `URL_HOST` to the public hostname plus `URL_SCHEMA`/`URL_PORT` as needed (upstream defaults to `http://localhost`, which would make newsletter unsubscribe links point at localhost, so leave them on the upstream default only behind a loopback test setup). The standalone tarball bundles the openssl@4/ncurses/zlib-ng-compat shared libraries under `lib/` with package-relative `$ORIGIN` RPATHs; the host provides only glibc and `libstdc++.so.6`. Service logs are at `$(brew --prefix)/var/log/keila.log`.

### koha

**Upstream:** [Koha-Community/Koha](https://github.com/Koha-Community/Koha) (official site: [koha-community.org](https://koha-community.org/))
**Purpose:** Free software integrated library system (ILS): staff intranet, public OPAC, cataloguing/MARC frameworks, circulation, acquisitions, serials, reports, REST API and SIP, backed by MariaDB/MySQL and Zebra (or Elasticsearch).
**Platforms/backends:** Linux only, CPU only. Upstream publishes no binary release assets; its supported service distribution is the Debian/Ubuntu `koha-common` package set over the pinned official `26.11.00` source tarball (`https://download.koha-community.org/koha-26.11.00.tar.gz`, sha256 verified). Because Koha needs ~170 CPAN modules, Starman/Plack, MariaDB/MySQL, Zebra and memcached that Homebrew does not carry, this formula is an honest **text-keg wrapper** (built `--script-only`): it installs the pinned source runtime tree (CGI/OPAC/API scripts, `C4`/`Koha` modules, `koha-tmpl`, installer data, templates and misc scripts; the 702 MB translation PO catalogue and release notes are excluded) plus a self-locating `koha` launcher and `koha-admin.pl` helper. The host/operator supplies the Perl module closure (Debian `koha-perldeps` packages or the packaged `cpanfile` via cpanm), `starman`, a reachable MariaDB/MySQL database, and optionally Zebra/memcached/Elasticsearch. This is not a Debian `koha-common` clone: Apache/mpm_itk, Zebra/Elasticsearch supervision, SIP, RabbitMQ workers and cronjobs are not started by the launcher.
**Options:** None.
**Commands:** `koha` (`serve` default; also `setup`, `init-db`, `create-admin <userid> [branchcode] [categorycode]`; `--version`/`--help` are read-only).

```bash
# Required secrets live in a private mode-600 file parsed by the launcher
# (never in Homebrew's services/koha.env merge): see the formula caveats.
koha --version
koha setup
koha init-db
KOHA_ADMIN_PASSWORD='<strong password>' koha create-admin koha MAIN S
brew services start heretek-ai/tap/koha
curl http://127.0.0.1:18118/opac/opac-main.pl
```

The brew service binds `127.0.0.1:18118` (`KOHA_HOST`/`KOHA_PORT` in the launcher/service environment; upstream Debian Apache defaults are HTTP port 80 with internal Plack 8080) and serves the upstream Debian `plack.psgi` through `starman`: OPAC at `/opac/opac-main.pl`, staff at `/intranet/mainpage.pl`, REST at `/api/v1/app.pl`. The launcher terminates plain HTTP only, so front any non-loopback deployment with your own TLS reverse proxy and keep the loopback bind or restrict the port with a firewall. Its service logs go to `var/log/koha.log` plus the Koha log4perl logs under `var/koha/log`.

Secrets are never shipped: create the mode-600 `var/koha.env` documented in `brew info heretek-ai/tap/koha` caveats (the launcher refuses a missing or group/world-accessible `KOHA_ENV_FILE` and rejects missing or unsafe secret values without printing them) and provide `KOHA_DB_PASS`, `KOHA_ZEBRA_PASS`, `KOHA_ENCRYPTION_KEY`, `KOHA_API_SECRET` and `KOHA_BCRYPT_SETTINGS`; non-secret defaults such as `KOHA_DB_HOST`/`KOHA_DB_PORT`/`KOHA_DB_NAME`/`KOHA_DB_USER`, `KOHA_HOST`/`KOHA_PORT` and optional memcached/Elasticsearch settings live in the same file. `koha setup` renders `var/koha/etc/koha-conf.xml`, `log4perl.conf` and the Zebra site configs from the packaged upstream templates once and preserves existing/operator-edited files across restarts and upgrades. `koha init-db` loads `kohastructure.sql`, the mandatory English and `marc21` framework data and sets the `Version`/`marcflavour` system preferences through upstream `C4::Installer` (idempotent; refuses to overwrite a populated database), then `koha create-admin` creates the first superlibrarian plus the `MAIN` library and `S` staff category using `Koha::Patron` objects when absent (password supplied only through `KOHA_ADMIN_PASSWORD`, never printed; changing that variable later does not change the stored patron password). Host prerequisites and the Debian prerequisite list are documented in the formula caveats; `koha serve` needs `starman` on `PATH`. The standalone package (`koha-26.11.00-linux-x86_64.tar.zst`) ships the same source tree, launcher and templates with `KOHA_PERL` relocated to `perl` on `PATH` and state defaulting to `<package>/var/koha`; the ProxmoxVE installer provisions the Debian Perl module closure, MariaDB, Zebra and systemd unit in-container and fails closed until the tap artifact is published. License: GPL-3.0-or-later; Koha is a trademark of its respective owners, and this wrapper is a best-effort deployment kit rather than an upstream-supported distribution.

### koito

**Upstream:** [gabehf/Koito](https://github.com/gabehf/Koito)
**Purpose:** Self-hosted, themeable ListenBrainz-compatible music scrobbler database: accepts custom ListenBrainz-compatible scrobbles, imports Maloja/ListenBrainz/Last.fm/Spotify history, renders listening statistics and charts in a React SPA, and can relay scrobbles onward to another compatible scrobbler/ListenBrainz.
**Platforms/backends:** Linux only (`depends_on :linux`); CPU only. Upstream publishes no binary release assets (distribution is the `gabehf/koito` Docker image and source tags), so the formula builds the pinned `v0.3.2` source tarball mirroring the Dockerfile: the client SPA is built with the pinned Yarn 4.14.1 and static-gzipped, and the Go API server is compiled with `CGO_ENABLED=1` against brewed `libvips` (bimg) with `main.Version` stamped. Because bimg v1.1.9 includes the removed `<vips/vips7compat.h>` header and legacy `im__print_all` macro while Homebrew's libvips 8.19 is built with deprecated APIs off, the formula patches the downloaded bimg module to drop that include and call `vips_object_print_all` directly. The launcher runs the server from the staged `libexec/koito-app` tree (`client/build/client`, `client/public`, `assets`), so the same keg and standalone tarball layout serves both.
**Options:** None.
**Commands:** `koito` (service launcher; `--help`, `--version`; `koito reset-password` resets the admin password to a random value and prints it once).

Koito is configured exclusively through environment variables (full reference at <https://koito.io/reference/configuration/>); there is no editable config file. Every variable also accepts a `KEY_FILE` path variant (whitespace trimmed; a non-empty direct variable wins), and the launcher resolves `KOITO_DEFAULT_PASSWORD_FILE`, `KOITO_BIND_ADDR_FILE`, `KOITO_LISTEN_PORT_FILE` and `KOITO_CONFIG_DIR_FILE` before applying defaults or validating; a file-sourced password's contents are never exported into the child environment (only the resolved absolute `KOITO_DEFAULT_PASSWORD_FILE` path is), and relative state and password-file paths are anchored to the caller's working directory before the launcher changes into the app tree. State lives under `KOITO_CONFIG_DIR` (launcher default `$(brew --prefix)/var/koito/config`, created mode 0700 with `umask 077`): the SQLite database `koito.db` plus WAL files, `import/`, and the image cache. Koito v0.3.x is SQLite-only with embedded goose migrations that run at startup, so no external database is needed; PostgreSQL was removed after v0.2.1 and setting the old `KOITO_DATABASE_URL` makes v0.3.2 refuse to start (v0.1.x PostgreSQL users must run v0.2.1 once to migrate to SQLite). Back up the entire `config` directory before upgrades.

The launcher requires `KOITO_DEFAULT_PASSWORD` (at least 8 characters) and refuses to start without it, so upstream's `admin`/`changeme` default is never used. `KOITO_DEFAULT_USERNAME` defaults to `admin`; both only apply when the database has no users yet, so changing the env later does not alter an existing password (use `koito reset-password` if locked out; it forces an Info-visible `KOITO_LOG_LEVEL` so the generated password is printed even when the service sets warn/error/fatal for the server). The build patches upstream's first-start credentials log line so it records only `Engine: Default user created. Login: <user>` and never the password, including in the service log at `$(brew --prefix)/var/log/koito.log`; change the admin password in the web UI after signing in. For the brew service, supply `KOITO_DEFAULT_PASSWORD` (and any optional variables such as `KOITO_LOGIN_GATE=true`, relay `KOITO_ENABLE_LBZ_RELAY`/`KOITO_LBZ_RELAY_URL`/`KOITO_LBZ_RELAY_TOKEN`, Subsonic cover art, or `KOITO_DISABLE_*` toggles) through the per-service `koito.env` file documented in the formula caveats; never commit secrets into the formula. The brew service binds loopback `127.0.0.1:18117` (`KOITO_BIND_ADDR`/`KOITO_LISTEN_PORT`, validated by the launcher; upstream default is `0.0.0.0:4110`). The server speaks plain HTTP only, so front it with your own TLS reverse proxy for LAN or public use. By default it makes outbound HTTPS requests to MusicBrainz, Cover Art Archive and Deezer for metadata and cover art.

```bash
brew services start heretek-ai/tap/koito
curl http://127.0.0.1:18117/apis/web/v1/health
```

The standalone package (`koito-0.3.2-linux-x86_64.tar.zst`, see `pkg/packages.json`) ships `bin/koito` (the same launcher relocated to `<package>/var/koito`), `libexec/koito-server`, and the staged static client/assets tree. Its `libexec/koito-server` ELF is rewritten to `$ORIGIN/../lib` RPATH; the host must provide `libvips.so.42` (Debian's `libvips42` on bookworm or `libvips42t64` on trixie). No Node runtime is needed, SQLite is embedded, and `KOITO_CONFIG_DIR`/`KOITO_DEFAULT_PASSWORD` are supplied in the launch environment. Licence: MIT.
### kyojin

**Upstream:** [Yamz-Labs/kyojin](https://github.com/Yamz-Labs/kyojin)
**Purpose:** EXL3/GGUF inference engine with five server entrypoints: `qwen`, `glm`, `mimo`, `ds41`, and `flint`.
**Platforms/backends:** Linux x86_64; ROCm (`gfx1151`, or `gfx1151;gfx1150;gfx1200;gfx1201` with `--with-rdna4`). CUDA is not supported by this tap build; NVIDIA users should use the upstream installer.
**Options:**
- `--with-rdna4` adds RDNA4 (`gfx1200`, `gfx1201`) and RDNA3.5 (`gfx1150`) targets alongside `gfx1151`.

```bash
kyojin-serve --help
kyojin-serve qwen -m /path/to/Qwen3.8-35B-A3B-EXL3 --mtp --port 18010
kyojin-serve ds41 -m /path/to/DeepSeek-V4.1-Flash-GGUF --ngram --port 18010
kyojin-bench --help
kyojin-convert --help
kyojin-chat --help
```

The keg contains only source, wrappers, and metadata. The first runtime-creating invocation creates a Python 3.12 runtime under `$(brew --prefix)/var/kyojin/<variant>`: it installs the pinned ROCm torch + `rocm-sdk-devel` wheels, runs `rocm-sdk init` (about 12 GB), and compiles `exllamav3_ext`. `kyojin-serve --help`, `--version`, and `--list-devices`, plus `--help` and `--version` for the other wrappers, skip setup. The runtime is about 20 GB installed; preflight requires at least 25 GiB free, network access, and 8-10 minutes. Run `kyojin-setup` up front, or use `--status`, `--check`, `--repair` (a full runtime repair), and `--reset --yes` to manage it. Running commands hold a shared variant lock, so setup and reset wait until active Kyojin processes exit. The runtime sources `tools/strix_halo/env.sh`, unsets `HSA_OVERRIDE_GFX_VERSION`, and preloads the SDK `libhsa-runtime64.so.1`.

### lampa

**Upstream:** [yumata/lampa](https://github.com/yumata/lampa)
**Purpose:** Movie and TV catalog web client for online streaming (pure static JS frontend: `index.html` + `app.min.js`, no server process, database, or server-side state).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes the built static site in `yumata/lampa` (sources in `yumata/lampa-source`) at app version `3.5.3` with stale tags (`v1.4.1`, 2022), and `lampa-source`'s gulpfile exports no reproducible one-shot web build, so the formula pins the published tree at commit `a299315` and mirrors upstream's Docker `httpd` stage: the site is staged under `libexec/site` (Docker-only files dropped, `msx/start.json` baked for the loopback bind) and served by the brew `nginx`, rendering its config under `var/lampa/run/nginx` at every launch. The keg is text-only.
**Options:** None.
**Commands:** `lampa` (service launcher; serves the static site in the foreground).

```bash
brew services start lampa   # client on http://127.0.0.1:18064/
curl http://127.0.0.1:18064/
```

Lampa is a pure static frontend with no backend in this formula: catalog data and playback run in the browser against third-party sources (by default the public CUB API `cub.best`, or `cub.black` in some regions) and any plugins or optional Lampac backend URL you configure in the app (`Lampac` is a separate .NET application, `yumata/lampac` or `lampac-nextgen/lampac`, not packaged here). Serving it locally does not make content offline, does not add a local media library, and does not stop the browser from contacting those sources. Settings, profiles, and bookmarks live in the browser (localStorage) on each device; the launcher writes nginx access and error logs on this host under `$(brew --prefix)/var/lampa/run/nginx/logs`. The brew service binds `127.0.0.1:18064` (`LAMPA_HOST`/`LAMPA_PORT`, overridable via the service env file documented in `brew info heretek-ai/tap/lampa` caveats); upstream's Docker default binds all interfaces on port 8080, so front the loopback port with your own TLS reverse proxy for public use. The MSX entry `$(brew --prefix)/opt/lampa/libexec/site/msx/start.json` is baked for `http://127.0.0.1:18064/`: behind a reverse proxy or whenever `LAMPA_HOST`/`LAMPA_PORT` change the bound address, edit it to the reachable origin if you use the MSX client (the same applies to the standalone package's staged site copy). A package path containing a literal `$` is rejected before rendering `nginx.conf`, because nginx compiles `$` in `root` as a variable reference. The standalone package (`lampa-3.5.3.20261213070401-gita299315-linux-x86_64.tar.zst`) carries the same launcher, mime-types copy, and static site for root consumption inside LXCs: the host must provide `nginx` on PATH (relocation rewrites the baked nginx path and defaults the var tree to `<package>/var/lampa`); run `./bin/lampa` with `LAMPA_HOST`/`LAMPA_PORT` set in your shell if you want a non-default bind.

### lemmy

**Upstream:** [LemmyNet/lemmy](https://github.com/LemmyNet/lemmy)
**Purpose:** Backend API server for the fediverse link aggregator/forum (ActivityPub federation, communities, posts, comments, users).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (only Docker images), so the formula builds the root `lemmy_server` binary from the pinned `0.19.22` source tarball with Cargo using upstream default features; database migrations are embedded in the binary.
**Options:** None.
**Commands:** `lemmy_server`.

```bash
LEMMY_CONFIG_LOCATION="$(brew --prefix)/etc/lemmy/config.hjson" lemmy_server --version
brew services start heretek-ai/tap/lemmy
```

The service binds `127.0.0.1:18036` via the editable `etc/lemmy/config.hjson` (upstream defaults to `0.0.0.0:8536` and refuses to start with hostname unset) and logs to `$(brew --prefix)/var/log/lemmy.log`; `share/lemmy/config.hjson` keeps the pristine packaged sample. An external PostgreSQL instance is required (create the database/user, then set `database.uri` or `LEMMY_DATABASE_URL`) — no database is bundled, and embedded migrations run at startup. The sample ships no setup credentials, so the first registered account becomes the admin; register it immediately on the private bind, then restrict registration. For public/federated use keep `tls_enabled: true` and put a TLS reverse proxy in front of loopback. The sample sets pict-rs `image_mode: "None"` because no pict-rs image server is packaged; run pict-rs separately to enable image hosting. The `lemmy-ui` web frontend is a separate component and is not packaged. The standalone package (`lemmy-0.19.22-linux-x86_64.tar.zst`) ships the same binary with `$ORIGIN` RPATHs for root consumption inside LXCs; point `LEMMY_CONFIG_LOCATION` at your edited copy of the sample config there and provide host `libpq.so.5`.

### librebooking

**Upstream:** [LibreBooking/librebooking](https://github.com/LibreBooking/librebooking)
**Purpose:** Open-source resource scheduling and reservation system: resources/schedules, reservations with waitlists, quotas and credits, usage reporting, and ICS feeds.
**Platforms/backends:** Linux and macOS; CPU only. Upstream publishes no binary release assets (source tarball only; Docker is the other supported path), so the formula runs the pinned `composer install --no-dev` (composer.lock) at build time with the pinned keg-only `php@8.4` (LibreBooking 8.0.0 requires PHP >= 8.4 and upstream supports only 8.5/8.4; Homebrew's default `php` 8.6 is outside that range), and serves the pristine tree with nginx + php-fpm. `nginx` is a runtime dependency; `composer` is build-only. Upstream is tested on Apache >= 2.4 and calls nginx "may work … but not currently supported or tested", so the rendered nginx config replicates the shipped `.htaccess` semantics (document root is the project root, not `Web/`; non-`/Web/` redirects to `/Web/`; dotfiles and every non-Web tree denied; `/Web/Services/` falls back to its `index.php` front controller) — see `brew info heretek-ai/tap/librebooking` caveats.
**Options:** None. The formula installs no editable configuration: LibreBooking hardcodes `config/config.php`, `tpl_c/`, `cache/`, `uploads/` and `Web/uploads/` inside its application root, so the launcher materializes a mutable copy of the app tree at `var/librebooking/app` on first start only, seeding `config/config.php` from `config.dist.php` and `.env` (`LB_LOGGING_FOLDER`, `LB_SCRIPT_URL`) without ever overwriting operator edits; the keg copy stays pristine.
**Commands:** `librebooking` (service launcher; supervises nginx + php-fpm in the foreground).

```bash
brew install mariadb          # external database is required, not bundled (see below)
brew services start librebooking  # first start materializes var/librebooking/app
# edit var/librebooking/app/config/config.php (database user/password, install.password, admin.email), then open
# http://127.0.0.1:18157/Web/install/ and complete the wizard
curl -sI http://127.0.0.1:18157/Web/
```

The brew service binds `127.0.0.1:18157` (`LIBREBOOKING_HOST`/`LIBREBOOKING_PORT` in the service environment, overridable via the service env file documented in `brew info heretek-ai/tap/librebooking` caveats); php-fpm listens on a unix socket under `var/librebooking/run`, not on a tap port. A database is required and external: MySQL >= 8.0 or MariaDB >= 10.6 (only the MySQL driver exists upstream); create it before the wizard and enter its details in the seeded `config/config.php` — the shipped placeholders (`lb_user`/`password`) must be replaced, no real credential is baked into the formula or the service unit, and `install.password` should be removed again after setup. Manual schema setup imports `create-schema.sql`, then every `upgrades/*/{schema,data}.sql` in version order, then `create-data.sql` (the pristine copies ship in the keg under `libexec/app/database_schema/`). Behind a TLS reverse proxy, update `LB_SCRIPT_URL` in `var/librebooking/app/.env` to the public `https://host/Web` URL. Front the loopback port with your own TLS reverse proxy before exposing LibreBooking beyond this host. `brew upgrade librebooking` updates only the pristine keg copy: stop the service, back up `var/librebooking/app`, replace its code preserving `config/`, `.env`, `tpl_c/`, `cache/`, `uploads/` and `Web/uploads/`, restart, and run the upgrade wizard at `/Web/install/`. The standalone package (`librebooking-8.0.0-linux-x86_64.tar.zst`) ships the same launcher and pristine app tree (composer vendor included) as a text keg for root consumption inside LXCs: `relocate_librebooking` rewrites the baked Homebrew php/php-fpm/nginx paths to `php`/`php-fpm`/`nginx` from PATH and the default var path to `<package>/var/librebooking`, so the host must provide PHP 8.4/8.5 with upstream's required extensions (ctype, curl, fileinfo, intl, json, ldap, mbstring, mysqli, openssl, pdo, pdo_mysql, tokenizer, xml), nginx and an external MySQL >= 8.0 / MariaDB >= 10.6 server. The ProxmoxVE installer provisions MariaDB, nginx and PHP and pins `LIBREBOOKING_VERSION`.
### libosmos

**Upstream:** [mrsirg97-rgb/libosmos](https://github.com/mrsirg97-rgb/libosmos)
**Purpose:** Pure C/HIP inference engine for AMD Strix Halo (`gfx1151`) covering DeepSeek-V4.1-Flash with SSD-streamed experts, Qwen3.8-Flash-Next, Inkling-2-Small/Mini, Hy4-flash, and `osmos1.7b`, with an OpenAI-compatible `osmos-api` server.
**Platforms/backends:** Linux x86_64 only; ROCm `gfx1151`. The formula builds against the ROCm SDK selected by `HOMEBREW_ROCM_PATH`, `ROCM_PATH`, `/opt/rocm-nightly`, or `/opt/rocm`, and targets Strix Halo explicitly.
**Options:**
- `--with-npu` passes `NPU=1` to the Makefile and enables the experimental AMD XDNA NPU path. It requires AMD XRT (`libxrt_coreutil`) and NPU kernels supplied outside this formula.

```bash
osmos-api --version
osmos-api --config /path/to/pack/osmos.json --host 127.0.0.1 --port 8091
osmos-serve --model /path/to/pack/first-shard.gguf
```

The formula installs `osmos-api`, `osmos-serve`, the static `libosmos.a`/`libosmos_hip.a` libraries, and the public `osmos` headers. The release tarball bundles `third_party/libevt`, so no submodule checkout is needed.

### lightrag

**Upstream:** [HKUDS/LightRAG](https://github.com/HKUDS/LightRAG)
**Purpose:** Simple and fast retrieval-augmented generation server with WebUI: document indexing, knowledge-graph exploration, a RAG query interface, and an Ollama-compatible API surface for chat clients.
**Platforms/backends:** Linux, CPU only. Upstream publishes no server binary assets (source, a PyPI wheel, and Docker images only), so the formula builds from the pinned `v1.5.8` source tarball mirroring upstream's `Dockerfile.lite`: the React WebUI is bun-built into `lightrag/api/webui`, and the `uv.lock`-pinned `api` extra closure is installed as CPython 3.12 wheels (plus `ollama==0.6.3` pinned from the same lockfile so the ollama bindings do not install at runtime). Bundled SDK bindings are openai/openai_responses/azure_openai/gemini/ollama/jina/lollms; the default local file-based storage (JsonKV/NanoVectorDB/NetworkX) needs no database.
**Options:** None.
**Commands:** `lightrag-server` (service launcher; `--help`/`--version` are read-only, other arguments pass through to the upstream server).

```bash
lightrag-server --version
brew services start heretek-ai/tap/lightrag
curl http://127.0.0.1:18055/health
```

An external LLM and embedding endpoint are **required** — no model, provider, or key is bundled, and indexing/queries cannot work without one. The brew service binds `127.0.0.1:18055` (upstream's default is `0.0.0.0:9621` with authentication off, so keep the loopback bind or set `LIGHTRAG_API_KEY`/`AUTH_ACCOUNTS`+`TOKEN_SECRET` first). Configure `LLM_BINDING*`/`EMBEDDING_BINDING*` (including `EMBEDDING_DIM`, which must match the embedding model and be settled before the first upload) in the mode-600 `var/lightrag/.env` copied from the packaged `share/lightrag/env.example` sample; keep provider keys there rather than in the brew-services env file, which Homebrew merges into a mode-0644 systemd unit. Not bundled: external storage backends (PostgreSQL/Neo4j/Milvus/MongoDB/Qdrant/Redis/OpenSearch) and drivers, the bedrock/voyageai SDKs, and the spaCy model wheels — upstream pipmaster-installs those unpinned at runtime, so use the full upstream Docker image for them. SVG rasterization uses the brewed `cairo` library; the tiktoken cache downloads on first use under `var/lightrag/tiktoken`. The standalone package ships the same launcher, sources, wheels, and built WebUI with the python path relocated to `python3.12` on PATH (the host must also provide a system `libcairo`).

### mantisbt

**Upstream:** [mantisbt/mantisbt](https://mantisbt.org)
**Purpose:** Self-hosted PHP bug tracker: issues, projects, users, workflows, and REST/SOAP APIs backed by MySQL/MariaDB or PostgreSQL.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes release tags (`release-2.29.0`) with no GitHub Release assets, so the formula installs the pinned source tarball (minus upstream's own release exclusions: `build/`, `tests/`, `docbook/`, composer files, VCS/CI files) under `libexec/app`, populating `vendor/` with a pinned `composer install --no-dev` first (the tag archive ships none; composer is build-only), and serves it with the brew `nginx` + `php@8.5` php-fpm pair (MantisBT 2.29 requires PHP >= 8.1 and is tested up to 8.5) via a launcher that renders both configs under `var/mantisbt/run` at every launch and supervises both processes. The keg is text-only; nginx and php@8.5 are runtime dependencies.
**Options:** None.
**Commands:** `mantisbt` (service launcher; serves the PHP app in the foreground).

```bash
brew services start mantisbt   # MantisBT on http://127.0.0.1:18059/
curl http://127.0.0.1:18059/
```

A database is required and is not bundled: create a MySQL/MariaDB (upstream default, `mysqli`) or PostgreSQL (`pgsql`) database and user first, then start the launcher once (`mantisbt`, or `brew services start mantisbt`) so it seeds `var/mantisbt/config/config_inc.php` from the packaged sample (mode 0600, never overwritten on upgrade; pristine sample in `share/mantisbt/config_inc.php.sample`) -- the file does not exist in a fresh standalone archive until that first start, or copy it from the sample yourself -- then edit the seeded file with the DB credentials and a random `$g_crypto_master_salt`, and run `/admin/install.php` once to create the schema; the installer creates the default `administrator` account with password `root`, so change that password (or replace the account) immediately before exposing the service through your TLS reverse proxy. Afterward remove `libexec/app/admin` (or block `/admin/` at your proxy) per upstream's live-site requirement, repeating after every upgrade. The php-fpm pool points upstream's `MANTIS_CONFIG_FOLDER` at `var/mantisbt/config`, so `custom_*_inc.php` customisations live there too; attachments default to database storage (on-disk uploads need `$g_file_upload_method = DISK` plus `$g_absolute_path_default_upload_folder = 'var/mantisbt/uploads/'` with a trailing slash, and the `var/mantisbt/uploads/` folder). The brew service binds `127.0.0.1:18059` (`MANTISBT_HOST`/`MANTISBT_PORT`, overridable via the service env file in the caveats); upstream has no server/port of its own, so front the loopback port with your own TLS reverse proxy and set `$g_path` to the public URL. The standalone package (`mantisbt-2.29.0-linux-x86_64.tar.zst`) carries the same launcher and PHP tree for root consumption inside LXCs: the host must provide `nginx` and PHP 8.1-8.5 `php-fpm` (with mysqli/pgsql, mbstring, fileinfo, tokenizer: editing non-string dashboard configuration settings calls PHP token_get_all) on PATH (relocation rewrites the baked paths to them and defaults the var tree to `<package>/var/mantisbt`); edit the seeded config there and provide the external database as above.

### linuxgsm

**Upstream:** [GameServerManagers/LinuxGSM](https://github.com/GameServerManagers/LinuxGSM) ([linuxgsm.com](https://linuxgsm.com))
**Purpose:** Command-line tool for deploying and managing Linux dedicated game servers (100+ game servers, with install, monitor, alert, update, backup, console and details commands).
**Platforms/backends:** Linux, CPU only. Upstream publishes no binary release assets, only the v-tagged Bash source tree, so the formula installs the pinned `v26.6.0` source (`linuxgsm.sh`, `lgsm/modules`, `lgsm/config-default`, `lgsm/data`) as a text-only keg under `libexec/linuxgsm-src` and a self-locating `linuxgsm` wrapper.
**Options:** None.
**Commands:** `linuxgsm` (`--version`/`--help` read-only; `list`, `instances`, `create <servername>`, and `<servername> <command>` which runs the pinned upstream server script for that instance; a shortname such as `cs2` is accepted for `cs2server`).

```bash
linuxgsm --version
linuxgsm list
linuxgsm create minecraftserver
linuxgsm minecraftserver install
linuxgsm minecraftserver start
linuxgsm minecraftserver details
linuxgsm instances
```

LinuxGSM is a command-line tool, not a daemon: it opens no listening socket and has no brew service block. Tap port `18124` is reserved only in `scripts/port_registry.json`; each game server chooses its own game/query/RCON ports in its per-instance config. The wrapper stores instances under `$(brew --prefix)/var/linuxgsm/servers/<gameservername>` (override with `LINUXGSM_VAR`); each created instance gets its own pinned copy of the upstream scripts, config templates, serverlist and `lgsm/config-lgsm/<gameservername>` config directory, and existing instance directories are never overwritten. Listing servers and creating an instance are local operations; installing or updating a game server executes upstream SteamCMD/HTTP downloads and apt dependencies on request and requires network access. Per-instance secrets live in the seeded `lgsm/config-lgsm/<gameservername>/secrets-common.cfg` and `secrets-<gameservername>.cfg` files (mode 0600, placeholders only — the formula never generates, prints or embeds credentials, and there are no default credentials); edit them plus `common.cfg`/`<gameservername>.cfg` to supply RCON/admin passwords, Steam credentials and game settings. LinuxGSM refuses to run as root except for `install`/`auto-install`, so run it as a non-root user. Upstream's MIT license ships in the keg (`LICENSE.md`; the bundled game icon asset is CC BY-SA 3.0 per that file); game server binaries and their licenses are not bundled. The standalone package (`linuxgsm-26.6.0-linux-x86_64.tar.zst`) ships the same text keg with relocation rewriting the baked source/state paths to `<package>/libexec/linuxgsm-src` and `<package>/var/linuxgsm`; the host provides `bash`, `curl`, `ca-certificates` and standard Linux tools.
### m3u-editor

**Upstream:** [m3ue/m3u-editor](https://github.com/m3ue/m3u-editor)
**Purpose:** Self-hosted IPTV playlist and EPG editor (M3U Editor): import M3U/M3U8/M3U+ and Xtream Codes playlists, edit channels, groups, VOD and series, manage XMLTV/Schedules Direct EPG, publish M3U/Xtream/HDHomeRun/XMLTV outputs, and proxy/failover/transcode streams through the separate M3U Proxy service.
**Platforms/backends:** Linux only, CPU (Docker host). Upstream v0.14.9 publishes zero release assets and supports only Docker Compose (a four-stage image build with embedded PHP 8.4/nginx, PostgreSQL 17/18, Redis, Horizon, Reverb, cron, the separate Python `m3ue/m3u-proxy` v0.5.3 image, and Comskip). This tap package is a text-keg Docker wrapper: the keg ships no application binaries or rewritten entrypoint, just a self-locating launcher, adapted compose files and an env sample, and drives upstream's pinned images `sparkison/m3u-editor:0.14.9`, `sparkison/m3u-proxy:0.5.3` and `redis:alpine3.22`.
**Options:** None. Mode is selected by `M3U_EDITOR_MODE=proxy` (default, upstream-recommended modular deployment: editor with embedded PostgreSQL 17 + external m3u-proxy + Redis) or `aio` (single editor container with embedded PostgreSQL/Redis/proxy; upstream documents no hardware acceleration in this shape).
**Commands:** `m3u-editor` (foreground `docker compose up`, the brew service default), `up`, `down`/`stop`, `pull`, `init-env`, `print-compose [proxy|aio]`, `--version`, `--help`.

```bash
brew install heretek-ai/tap/m3u-editor
m3u-editor pull
brew services start heretek-ai/tap/m3u-editor
m3u-editor print-compose proxy
```

The host must provide Docker Engine with the Compose v2 plugin (`docker compose`) on `PATH` and network access to Docker Hub; the keg installs no PHP, Node, Python or PostgreSQL packages. The brew service publishes the editor on `127.0.0.1:18154` (`M3U_EDITOR_BIND_HOST`/`APP_PORT`; upstream defaults to all interfaces on `36400` for LAN players) and streams logs to `var/log/m3u-editor.log`. First use seeds the editable mode-0600 env file at `$(brew --prefix)/var/m3u-editor/m3u-editor.env` from the packaged sample with generated `M3U_PROXY_TOKEN`, `PG_PASSWORD` and `REDIS_PASSWORD` values (never printed and never regenerated over an existing file); in `aio` mode the embedded Redis password is `M3U_PROXY_TOKEN` per upstream. Persistent data lives in `var/m3u-editor/{data,storage}` plus the Docker named volume `pgdata` (and `redis-data` in proxy mode); back them up with the env file. Change the upstream default `admin`/`admin` login immediately, set `APP_URL` to your public HTTPS origin, and front the loopback port with your own TLS reverse proxy before exposing it beyond loopback — the packaged service has no TLS listener. The upstream license fields conflict in-tree (`LICENSE`/README CC BY-NC-SA 4.0 vs Dockerfile/composer.json MIT); review the non-commercial terms before use. The standalone package (`m3u-editor-0.14.9-linux-x86_64.tar.zst`, built by the standalone workflow and required by the ProxmoxVE installer) carries the same text keg with its baked var default relocated to `<package>/var/m3u-editor`.
### mermaid-live-editor

**Upstream:** [mermaid-js/mermaid-live-editor](https://github.com/mermaid-js/mermaid-live-editor)
**Purpose:** Self-hosted Mermaid Live Editor: edit, preview and share Mermaid diagrams in the browser (the editor app at mermaid.live, not the mermaid core library or its `mmdc` CLI, which homebrew-core ships as `mermaid-cli`).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no tags or releases (only the rolling Docker image from the `master` promotion branch), so the formula builds from the pinned master commit tarball (`2.0.67.20261216012040-gitaf20715`, package.json 2.0.67) following the upstream Dockerfile: Node 26 + `pnpm install --frozen-lockfile` + `pnpm build` into the adapter-static `docs/` tree, staged under `libexec/site` and served by the brew `nginx` (the upstream Docker image's serving stage) rendering its config under `var/mermaid-live-editor/run/nginx` at every launch. Node/pnpm are build-only; the keg is text-only.
**Options:** None.
**Commands:** `mermaid-live-editor` (service launcher; serves the static site in the foreground).

```bash
brew services start mermaid-live-editor   # editor on http://127.0.0.1:18029/
curl http://127.0.0.1:18029/
```

There is no database, account system, or server-side state: editing and preview render entirely in the browser, and share links encode the diagram in the URL itself. The brew service binds `127.0.0.1:18029` (`MERMAID_LIVE_EDITOR_HOST`/`MERMAID_LIVE_EDITOR_PORT`, overridable via the service env file documented in `brew info heretek-ai/tap/mermaid-live-editor` caveats); upstream's Docker default binds all interfaces on port 8080, so front the loopback port with your own TLS reverse proxy for public use. Renderer/Kroki/Mermaid Chart export integrations are baked at build time from the committed `.env` (https://mermaid.ink, https://kroki.io, promo links enabled; analytics disabled) exactly as in the published Docker image — they cannot be changed at runtime without rebuilding, and core editing/preview works without them. The standalone package (`mermaid-live-editor-2.0.67.20261216012040-gitaf20715-linux-x86_64.tar.zst`) carries the same launcher, mime-types copy, and built site for root consumption inside LXCs: the host must provide `nginx` on PATH (relocation rewrites the baked nginx path to it and defaults the var tree to `<package>/var/mermaid-live-editor`); run `./bin/mermaid-live-editor` with `MERMAID_LIVE_EDITOR_HOST`/`MERMAID_LIVE_EDITOR_PORT` set in your shell if you want a non-default bind.

### musicbrainz-server

**Upstream:** [metabrainz/musicbrainz-server](https://github.com/metabrainz/musicbrainz-server) (packaged deployment files: [metabrainz/musicbrainz-docker](https://github.com/metabrainz/musicbrainz-docker))
**Purpose:** Web frontend and web service API for the MusicBrainz Database: a Perl/Catalyst site and JSON/XML API over the community music-metadata database, with member editing, search, cover-art/event art integrations and a React server-side template renderer.
**Platforms/backends:** Linux only (`depends_on :linux`); CPU only. Upstream is a multi-container stack (Perl 5.42/Catalyst server, PostgreSQL 18, Valkey 9, mb-solr 4.1.0, Search Index Rebuilder) with no native single-process distribution. This formula is an honest text-keg Docker Compose wrapper around the pinned `metabrainz/musicbrainz-docker` `v-2026-12-03.0` deployment (matching the server tag): it ships no ELF and no Perl/PostgreSQL/Solr/Valkey runtime. **Docker Engine with the Compose v2 plugin is required on the host and is not bundled**; the launcher pulls/builds the pinned official images (`metabrainz/musicbrainz-docker-musicbrainz:v-2026-12-03.0-build0`, `metabrainz/musicbrainz-docker-db:18-build0`, `metabrainz/mb-solr:4.1.0`, `metabrainz/python:3.13-20261106`, `valkey/valkey:9-alpine`).
**Options:** None.
**Commands:** `musicbrainz-server` (`serve` default foreground service; `init`, `bootstrap`, `seed-sample`, `up`, `down`, `ps`, `logs`, `probe`, `print-config`, `--version`, `--help`).

```bash
musicbrainz-server --version
musicbrainz-server init          # seed mode-0600 var/musicbrainz-server/musicbrainz-server.env
musicbrainz-server bootstrap     # docker compose build (pulls pinned upstream images)
musicbrainz-server seed-sample   # load the small upstream sample database (standalone mode)
brew services start heretek-ai/tap/musicbrainz-server
curl http://127.0.0.1:18125/
```

The brew service runs `musicbrainz-server serve`, which invokes `docker compose up` in the foreground on the packaged `share/musicbrainz-server/docker-stack` files and logs to `$(brew --prefix)/var/log/musicbrainz-server.log`. The launcher seeds `$(brew --prefix)/var/musicbrainz-server/musicbrainz-server.env` (mode 600) on `init`/first start with a generated 32-byte PostgreSQL password when absent; it never prints the secret and preserves an existing env file across restarts and upgrades. The upstream compose files read fixed `musicbrainz`/`musicbrainz` credentials from `default/postgres.env`; the shipped `docker-compose.tap.yml` override replaces `POSTGRES_USER`/`POSTGRES_PASSWORD` for the `db`, `musicbrainz` and `indexer` services with the env-file values and fails closed if `POSTGRES_PASSWORD` is unset. Data persists in the Compose project's Docker named volumes (`pgdata`, `solrdata`, `dbdump`, `solrdump`); back up the env file together with those volumes.

The default bind is loopback `127.0.0.1:18125` (tap port registry) mapped to the container's hardcoded port `5000` (`MUSICBRAINZ_DOCKER_HOST_IPADDRCOL=127.0.0.1:`, `MUSICBRAINZ_WEB_SERVER_HOST`, `MUSICBRAINZ_WEB_SERVER_PORT`); upstream's compose file publishes port 5000 on all interfaces by default. Edit `MUSICBRAINZ_BIND_HOST`, `MUSICBRAINZ_PORT` and `MUSICBRAINZ_PUBLIC_HOST` in the env file and restart the service to change it. The server speaks plain HTTP (`MUSICBRAINZ_USE_PROXY=1` is set for the host-port-to-container-port mapping); front non-loopback binds with your own TLS reverse proxy and set `MUSICBRAINZ_PUBLIC_HOST` to the public hostname for canonical URLs.

Default mode is upstream standalone sample mode (`compose/musicbrainz-standalone.yml`, `MUSICBRAINZ_STANDALONE_SERVER=1`); `seed-sample` loads `mbdump-sample.tar.xz` from `data.metabrainz.org` via upstream `createdb.sh -fetch -sample`; it is idempotent when the complete sample database is already present and fails closed with a volume-reset hint if it finds a partially initialized database. Search indexes remain empty until the SIR indexer is run (`docker compose exec indexer python -m sir reindex`) or Solr backups are loaded; the site and API serve sample data without search results. Full mirror mode (`MUSICBRAINZ_STANDALONE_SERVER=0`, full dumps, replication token, schema/data upgrades) is not automated by this wrapper: use upstream's `createdb.sh -fetch` and admin scripts inside the stack. Upstream recommends 16 CPU threads, 16 GB RAM and 350 GB disk for a full mirror with indexed search, or 2 threads, 4 GB RAM and 100 GB disk without indexed search; upstream's compose reserves `SOLR_HEAP=2g` and PostgreSQL `shared_buffers=2048MB`, so size the host/LXC accordingly. Upstream's full data dumps prompt for commercial/non-commercial use — commercial users are asked to support the MetaBrainz Foundation.

The standalone package (`musicbrainz-server-2026-12-03.0-linux-x86_64.tar.zst`) is the same text-only stack (no ELF) with relocation (`relocate_musicbrainz_server` in `pkg/build-standalone.sh`) rewriting the baked stack and var defaults to `<package>/share/musicbrainz-server/docker-stack` and `<package>/var/musicbrainz-server`; the host must provide Docker Engine with Compose v2, bash, curl, and openssl or od. The packaged stack directory is immutable in the keg/share tree; keep the env file and data under the relocated var tree or an operator path via `MUSICBRAINZ_SERVER_VAR`/`MUSICBRAINZ_SERVER_ENV_FILE`. Server code is GPL-2.0-or-later; MetaBrainz database terms apply.

### mcaptcha

**Upstream:** [mCaptcha/mCaptcha](https://github.com/mCaptcha/mCaptcha)
**Purpose:** Proof-of-work (SHA-256) CAPTCHA server: issues PoW challenges to a website's visitors, validates solutions, and hands out short-lived single-use verification tokens the protected site checks server-side. Rust/actix-web server with an embedded web frontend and widget.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes no binary release assets (the last GitHub release is `v0.1.0` from 2024 with no assets; the Docker image tracks `master`), so the formula builds the server from the pinned `master` source tarball (`0.1.0.20251007083441-gitb215a41`): the embedded frontend (webpack bundle, including the prebuilt `@mcaptcha/pow-wasm` WASM module from npm — no wasm-pack build) and OpenAPI spec are produced with Yarn 1.x following the upstream Makefile `frontend` steps, the cache-bust helper hashes the assets for `rust-embed`, and the crate then compiles `--locked` with a rustup-pinned contemporary toolchain (1.90.0), because the locked `redis 0.23.3`/`libmcaptcha 0.2.4` no longer compile under current rustc's type inference (rust-lang/rust#148922) and no fixed `libmcaptcha` release exists.
**Options:** None.
**Commands:** `mcaptcha` (server; upstream exposes no `--help`/`--version` flags).

The server needs an external PostgreSQL (or MariaDB/MySQL) database reachable via `DATABASE_URL`; it runs its embedded sqlx migrations on startup, so there is no separate migration step — create the role and database once. Three secrets are required before the service starts (`DATABASE_URL`, `MCAPTCHA__server_COOKIE_SECRET`, `MCAPTCHA_captcha_SALT`), supplied through the per-service `brew services` environment file (`mcaptcha.env`, mode 600) exactly as for `pgbackweb`; environment variables override the `CHANGE_ME` placeholders in the shipped config. A manual run does not inherit the service environment, so set `MCAPTCHA_CONFIG` and the three variables explicitly:

```bash
export MCAPTCHA_CONFIG="$(brew --prefix)/etc/mcaptcha/config.toml"
export DATABASE_URL="postgres://mcaptcha:<password>@127.0.0.1:5432/mcaptcha"
export MCAPTCHA__server_COOKIE_SECRET="<long random string>"
export MCAPTCHA_captcha_SALT="<long random string>"
mcaptcha
```

The editable config lives at `$(brew --prefix)/etc/mcaptcha/config.toml` (the pristine packaged sample is `share/mcaptcha/config.toml`) and persists across upgrades. The service binds `127.0.0.1:18018` via that config (`MCAPTCHA_CONFIG` in the service environment); upstream's default is `0.0.0.0:7000`. Set `server.domain` to the public hostname the service is served under — authentication does not work unless it matches — and `server.proxy_has_tls = true` behind a TLS-terminating proxy. Registration is enabled and the demo user is disabled in the shipped config. Redis is optional: the shipped config omits `[redis]`, so the embedded in-process cache is used (single instance); for multi-instance deployments add a complete `[redis]` section with `url` and `pool`, or set both `MCAPTCHA_redis_URL` and `MCAPTCHA_redis_POOL`, pointing at a Redis server with the mCaptcha Redis module loaded (upstream's `mcaptcha/cache` deployment — a plain Redis server is not sufficient). The standalone package (`mcaptcha-0.1.0.20251007083441-gitb215a41-linux-x86_64.tar.zst`) carries the same binary with a `$ORIGIN/../lib` RPATH for root consumption inside LXCs, but it does not run Homebrew's `post_install`, so it does not create `$(brew --prefix)/etc/mcaptcha/config.toml` and the server does not search `share/mcaptcha/config.toml`: copy that sample to a writable location that does not depend on Homebrew, edit `server.domain` in the copy (the `127.0.0.1:18018` bind and domain above apply only through that copy), point `MCAPTCHA_CONFIG` at the copy, and supply the external database and secrets through the environment.

### minecraft-server

**Upstream:** [Minecraft: Java Edition server download](https://www.minecraft.net/en-us/download/server) (Mojang; no public source repository or GitHub releases)
**Purpose:** Official Minecraft: Java Edition dedicated multiplayer server (vanilla): persistent worlds, survival/creative gameplay, whitelist/ops and Mojang account authentication.
**Platforms/backends:** Linux + macOS (the server jar is cross-platform Java; the tap bottles Linux x86_64), CPU only. Mojang publishes no source archive or GitHub release assets: this formula pins the official `26.4` server jar from the version manifest (`https://piston-meta.mojang.com/mc/game/version_manifest_v2.json`; release `26.4` metadata declares `java-runtime-epsilon` major 25 and `downloads.server.url` under `piston-data.mojang.com`, SHA-1 `61082a6d523bb729ae1e775a0c3c74bdee576c27`, size 64,185,881 bytes, SHA-256 pinned in the formula). The jar is a bundler carrying `META-INF/versions/26.4/server-26.4.jar`; no source is built and the keg is a text-only launcher over the vendored jar on the `openjdk@25` runtime dependency (Java 25 or newer). The jar is proprietary Mojang software under the Minecraft EULA, hence `license :cannot_represent` and no open-source licence claim.
**Options:** None in Homebrew; runtime knobs are `MINECRAFT_SERVER_VAR` (state/config directory), `MINECRAFT_SERVER_JAVA` (Java binary) and `MINECRAFT_SERVER_JAVA_OPTS` (default `-Xms512M -Xmx1G`), plus the usual `server.properties` settings.
**Commands:** `minecraft-server` (`--help` and `--version` are read-only; any other invocation seeds config/EULA on first run and starts the server in the foreground with `nogui`).

```bash
minecraft-server --version
$EDITOR "$(brew --prefix)/var/minecraft-server/eula.txt"   # set eula=true to accept the Minecraft EULA
brew services start heretek-ai/tap/minecraft-server
tail -f "$(brew --prefix)/var/log/minecraft-server.log"
```

Minecraft Server is proprietary Mojang software, not open source; this formula downloads the official jar from Mojang's piston-data CDN and the operator accepts the Minecraft EULA (https://aka.ms/MinecraftEULA) by setting `eula=true`. The launcher seeds `var/minecraft-server/eula.txt` with `eula=false` and refuses to start until edited, so the brew service stops with an actionable log line until you accept; no EULA acceptance is implied by installing. The brew service binds loopback `127.0.0.1:18138` (tap registry port; upstream default is all interfaces on `25565`) via the editable `var/minecraft-server/server.properties`, seeded on first run only from the pristine `share/minecraft-server/server.properties` sample and preserved across upgrades. The sample keeps `online-mode=true` (Mojang account authentication), `enable-query=false` and `enable-rcon=false`, and ships no credentials; if you enable RCON, set a strong `rcon.password` yourself and keep the config mode `0600`, or enable offline mode only on a trusted private network (offline mode disables authentication and allows impersonation). The Java Edition protocol has no TLS listener: do not expose the port raw to the internet; use a host firewall or VPN allowlist, or front it with a TCP proxy you control if needed. State (`world/`, logs, `server.properties`, `eula.txt`, ops/whitelist files) lives under `var/minecraft-server`; back up the whole tree and stop the service cleanly (the launcher `exec`s Java, so there is no service console; use RCON if you enable it). `livecheck` reads the piston-meta version manifest, but the pinned jar URL is an object-hash CDN URL without the version in its path, so version/SHA bumps are a manual formula update rather than an automatic URL rewrite. Once published by the standalone workflow (`workflow_dispatch` package `minecraft-server`), the standalone package (`pkg/packages.json`) ships the same text keg (jar + launcher, script-only, no ELF): relocation rewrites `MINECRAFT_SERVER_JAVA` to `java` on PATH (the host must provide Java 25 or newer) and defaults the var tree to `<package>/var/minecraft-server` (`MINECRAFT_SERVER_VAR` overrides it). The ProxmoxVE LXC installer (issue #412) consumes it through `tap_pkg_install`, provisions Java 25 via `setup_java`, and pins the state/config directory at `/opt/minecraft-server/var/minecraft-server`.

### moodle

**Upstream:** [moodle/moodle](https://github.com/moodle/moodle) (official downloads: [download.moodle.org](https://download.moodle.org/))
**Purpose:** Open-source learning management system (Moodle LMS) for online courses, assignments, quizzes, grades, files, forums and LTI integrations; this formula packages the current LTS line (5.3.2 at this pin).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes only the official source tarball on moodle.org (GitHub is a tag mirror; no binary assets), so the formula installs the pinned, SHA-256-verified 5.3.2 tarball verbatim into `libexec/moodle-app` (Moodle 5.x layout: `public/` is the web root and the release vendors its Composer libs under `public/lib`, so no build step or Node/Composer toolchain is needed) and runs it with the keg-only `php@8.4` runtime dependency. PostgreSQL is external and not bundled: Moodle 5.3 requires PostgreSQL >= 17 (or MariaDB >= 11.4 / MySQL >= 8.4), and this packaging ships the `pgsql` config only.
**Options:** None.
**Commands:** `moodle` (`serve`/no command starts the loopback PHP built-in HTTP server; `cron`, `upgrade`, `install-database`, `purge-caches`, `checks`, `cli <admin/cli script.php>`, `doctor`, `--help`, `--version`).

```bash
install -m 600 /dev/null "$(brew --prefix)/var/moodle/moodle.env"
printf 'MOODLE_DB_PASSWORD=%s\n' '<strong-db-password>' >> "$(brew --prefix)/var/moodle/moodle.env"
MOODLE_ENV_FILE="$(brew --prefix)/var/moodle/moodle.env" \
  moodle install-database --agree-license --adminuser=admin --adminpass='<strong-admin-password>' \
  --adminemail=admin@example.com --fullname='Moodle' --shortname='moodle'
brew services start heretek-ai/tap/moodle
curl http://127.0.0.1:18128/login/index.php
```

The brew service binds `127.0.0.1:18128` in plain HTTP through PHP's built-in server and a packaged router (`libexec/moodle-router.php`), with the web root at `libexec/moodle-app/public`; Moodle has no upstream fixed port because it is normally served by Apache/nginx on 80/443. Clean URLs and API routes go through the router while existing files under `public/` are served by the built-in server; the launcher passes `MOODLE_HOST`/`MOODLE_PORT`, `MOODLE_WWWROOT`, `MOODLE_WORKERS` (default 4) and PHP limits including `max_input_vars=5000` (a Moodle 5.3 requirement). PHP's built-in server is deliberately a self-contained single-instance server for small/self-hosted deployments: for institutional or high-concurrency load, serve the same `public/` tree with nginx/Apache + PHP-FPM and point `MOODLE_CONFIG_FILE` at the same editable config instead. Set `MOODLE_WWWROOT` to the public origin (for example `https://moodle.example.com`) before production use and front the loopback port with your own TLS reverse proxy; TLS termination is not bundled.

Configuration and state live outside the versioned keg and survive upgrades: `var/moodle/config.php` is the editable config seeded once from the pristine `share/moodle/config.php.sample` (mode 600; never overwritten on upgrade), `var/moodle/moodle.env` is the mode-600 `KEY=value` env file named by `MOODLE_ENV_FILE` that must hold `MOODLE_DB_PASSWORD` (plus optional `MOODLE_DB_HOST`/`MOODLE_DB_PORT`/`MOODLE_DB_NAME`/`MOODLE_DB_USER`), and `var/moodle/moodledata` is the persistent Moodle dataroot. The launcher parses `MOODLE_ENV_FILE` line-by-line and exports values verbatim without sourcing shell code, and refuses a missing or group/world-accessible env file; the brew service unit carries only the env-file path, never secret values. The shipped config uses `getenv()` for those values so the sample itself contains no credentials; the web installer is bypassed by the packaged root config stub (use `moodle install-database` or the CLI admin workflow), and the first admin password must be changed immediately after sign-in. Run `MOODLE_ENV_FILE="$(brew --prefix)/var/moodle/moodle.env" moodle cron` every minute from cron/systemd otherwise scheduled tasks, backups and notifications stop. Upgrades replace the keg only: after `brew upgrade moodle`, run `moodle upgrade --non-interactive` (and `moodle purge-caches`) against the external PostgreSQL; schema upgrades are forward-only and not run by the service. Core plugins are packaged; third-party plugins/themes are not bundled and live in the versioned app tree. The standalone package (`moodle-5.3.2-linux-x86_64.tar.zst`) ships the same application tree, router and launcher with the PHP runtime and var paths rewritten for a host PHP >= 8.3 (8.4 recommended) carrying the Moodle extensions and an external PostgreSQL >= 17; `share/moodle/config.php.sample` is the config sample there and its default var tree is `<package>/var/moodle`. Moodle is licensed GPL-3.0-or-later (upstream `COPYING.txt`); review upstream licensing for any third-party plugins added.
### misp

**Upstream:** [MISP/MISP](https://github.com/MISP/MISP) ([misp-project.org](https://www.misp-project.org/))
**Purpose:** Open-source threat intelligence sharing platform (Malware Information Sharing Platform): collects, stores, correlates, distributes and shares IoCs, events, objects, galaxies, taxonomies, warninglists and reports through a CakePHP web UI and REST API.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes no binary release assets, so the formula builds the pinned `v3.0.0` tag tarball, stages its 18 pinned submodule trees (CakePHP fork, taxonomies, warninglists, galaxies, objects, noticelists, STIX scripts, PyMISP) and runs the bundled `app/composer.phar install --no-dev` with `php@8.3` (MISP requires PHP 8.3-8.5; `browscap/browscap-php` caps PHP below 8.6). The keg is pure text/PHP with no ELF payloads.
**Options:** None.
**Commands:** `misp` (service launcher; `setup`, `migrate` = `cake Admin runUpdates`, and `cake <args>` pass through to the CakePHP console; `--help`/`--version` create no state).

PostgreSQL 16+ (upstream's documented PostgreSQL path, used by the ProxmoxVE installer) or MariaDB 10.11+/MySQL 8.4+ is required and external — no database server is bundled. Create the `misp` login role with a password, then create the UTF-8 database owned by that role and import the packaged baseline (`share/misp/POSTGRESQL.sql`, `MARIADB.sql` or `MYSQL.sql`). Export `MISP_DB_DRIVER`, `MISP_DB_HOST`, `MISP_DB_PORT`, `MISP_DB_NAME`, `MISP_DB_USER` and `MISP_DB_PASSWORD` in your shell for the first setup (and migrate/cake commands) so the password is written only to the mode-0600 `database.php`:

```bash
createuser --pwprompt misp
createdb --encoding=UTF8 --owner=misp misp
psql -h 127.0.0.1 -U misp -d misp -v ON_ERROR_STOP=1 -f "$(brew --prefix)/share/misp/POSTGRESQL.sql"
export MISP_DB_DRIVER=postgresql MISP_DB_HOST=127.0.0.1 MISP_DB_PORT=5432
export MISP_DB_NAME=misp MISP_DB_USER=misp MISP_DB_PASSWORD='<database-password>'
misp setup
misp migrate                  # cake Admin runUpdates
misp cake User init           # admin@admin.test, initial password "admin" + printed API key
misp cake User change_pw admin@admin.test '<strong-password>'
brew services start heretek-ai/tap/misp
```

The first `misp setup` deploys the application into `$(brew --prefix)/var/misp/app` and seeds `app/Config/bootstrap.php`, `core.php`, `config.php` and `database.php` from the packaged `.default.php` samples only when absent (the rendered `database.php` and `config.php` are mode 0600; existing configs are preserved on reruns and upgrades). MISP auto-generates `Security.salt` into `config.php` on first web request when empty, or set `MISP_SETTING_Security__salt`. The brew-managed service reuses the generated `database.php`, so keep `MISP_DB_PASSWORD` out of the per-service `misp.env` file on Linux: `brew services` merges env-file values into the mode-0644 systemd unit, where another local user who can traverse the unit's directories could read the password. Put only non-secret settings in `misp.env` (`$HOMEBREW_USER_CONFIG_HOME/services/misp.env`, mode 0600, Homebrew 6.0.15+; never in `environment_variables`), for example `MISP_HOST`/`MISP_PORT` or MISP 3.0 `MISP_SETTING_*` settings such as `MISP_SETTING_MISP__baseurl=https://misp.example.com`. The launcher serves the app with PHP's built-in HTTP server on `127.0.0.1:18141` (`MISP_HOST`/`MISP_PORT` override; upstream installs Apache/nginx + php-fpm on 443/80, which are not bundled): the built-in server is single-process and intended for small/private instances — front the loopback bind with your own TLS reverse proxy for LAN or public use and never expose plain HTTP raw to the internet. Background workers, Redis, Supervisor, GPG key generation, S/MIME/email, Python STIX runtime dependencies (misp-stix/PyMISP) and ZeroMQ are not bundled or configured; the launcher defaults `MISP_SETTING_MISP__background_jobs=false` so actions run inline. `misp cake Admin updateJSON` optionally ingests the bundled taxonomies, warninglists, galaxies and objects into the database (slow warning-list ingestion; its taxonomy cache step needs the PHP redis extension and a running Redis server, which Homebrew does not bundle). Attachments and operator data live under `$(brew --prefix)/var/misp/app/files` (back that tree up together with the database). `AGPL-3.0-only`. The standalone package (`misp-3.0.0-linux-x86_64.tar.zst`) carries the same launcher, app source and vendored PHP dependencies with `MISP_PHP` relocated to `php` on PATH and the state root relocated to `<package>/var/misp`; the host must provide PHP 8.3-8.5 CLI with the MISP extensions and an external database, and the ProxmoxVE installer pins version `3.0.0` and fails closed until the tap's `misp-latest` release is published.

### mybibliotheca

**Upstream:** [pickles4evaaaa/mybibliotheca](https://github.com/pickles4evaaaa/mybibliotheca)
**Purpose:** Self-hosted personal library and reading tracker: books by ISBN with automatic cover/metadata fetching, reading progress and daily logs, monthly wrap-up images, and multi-user administration (Flask + Bootstrap UI; upstream Docker default `0.0.0.0:5054`).
**Platforms/backends:** Linux + macOS, CPU only. Upstream's canonical distribution is a Docker Compose stack (app image plus PostgreSQL 17 and Redis sidecars), so the formula packages the app alone from the pinned `v3.0.4` source tarball into a keg venv with relocatable state paths.
**Options:** None.
**Commands:** `mybibliotheca` (service launcher).

The app needs an external PostgreSQL database (the `libpq` runtime dependency supplies `pg_dump`/`pg_restore` for the in-app backup manager; no server is bundled and no `postgresql` formula is required). Fresh installs bootstrap the schema natively on PostgreSQL at first boot — create an empty `bibliotheca` database and user once, then supply `SECRET_KEY`, `SECURITY_PASSWORD_SALT`, and `POSTGRES_*` (or `POSTGRES_DSN`) through the mode-600 `mybibliotheca.env` service env file documented in `brew info heretek-ai/tap/mybibliotheca` caveats; the launcher refuses to start without PostgreSQL because upstream's legacy Kuzu mode serves only the migration wizard behind 503s. Redis is optional (cache misses fall back; sessions default to filesystem), and the `tesseract`/`zbar` dependencies power ISBN photo scan on Linux (the macOS bottle omits the opencv wheel, so photo scan reports unavailable there; see the caveats). The brew service binds `127.0.0.1:18033`; front public deployments with your own TLS reverse proxy. State lives under `var/mybibliotheca` (the keg `data` symlink keeps upstream's basedir-relative covers/uploads/sessions there across upgrades); legacy Kuzu libraries upgrade through Admin → Database Migration as described in the caveats. The Python closure is installed as pinned wheels only (`uv pip install --only-binary :all:`; `kuzu` has no sdist build), and ELFs linking the system `libz.so.1` are relocated onto the declared brew `zlib` with `--force-rpath` so `brew linkage` resolves. No standalone `.tar.zst` package is published yet: the keg venv is bound to the Homebrew prefix (see the caveats relocate note).

### mythtv

**Upstream:** [MythTV/mythtv](https://github.com/MythTV/mythtv)
**Purpose:** Open-source digital video recorder (DVR): records, schedules and streams TV through the MythTV backend, setup, guide and metadata utilities (`mythbackend`, `mythtv-setup`, `mythfilldatabase`, `mythmetadatalookup`, `mythexternrecorder`, `mythfilerecorder`, plus the embedded-FFmpeg `mythffmpeg`/`mythffprobe` tools) with its HTTP services/status API.
**Platforms/backends:** Linux, CPU only. Upstream publishes no GitHub release assets for `v36.0` (source-only; the Ubuntu PPA is the distribution packaging), so the formula builds the pinned `v36.0` source tarball's CMake superbuild offline (embedded FFmpeg/exiv2/MariaDB connector headers supplied by the tarball and declared brew dependencies) with `-DENABLE_FRONTEND=OFF` for the frontend programs, `-DMYTH_BUILD_PLUGINS=OFF`, bindings/BD-J/QtWebEngine off, and the GPU/desktop audio/display paths (VAAPI/VDPAU/NVDEC/ALSA/PulseAudio/JACK/OSS/X11/Wayland/DRM/Vulkan) disabled. The upstream CMake `ENABLE_FRONTEND=OFF` build omits `cmake/Frontend.cmake` sources that backend-side `libmythtv` still references; the formula includes those library sources (without building the Qt desktop frontend programs), disables the upstream tests (which are not packaged), disables FFmpeg ALSA/X11/SDL2/DRM capture and Vulkan rendering (`ENABLE_VULKAN=OFF`, though Qt6's link interface still pulls `vulkan-loader`), and passes `-DENABLE_FRONTEND=OFF` so the frontend programs are not built. The Qt desktop frontend (`mythfrontend`), mythplugins/MythWeb, Python/Perl/PHP bindings, tuner hardware and XMLTV grabbers are not bundled.
**Options:** None.
**Commands:** `mythbackend`, `mythtv-setup`, `mythfilldatabase`, `mythmetadatalookup`, `mythexternrecorder`, `mythfilerecorder`, `mythffmpeg`, `mythffprobe` (self-locating launchers over `libexec/mythtv/bin/`).

```bash
brew services start heretek-ai/tap/mythtv
curl http://127.0.0.1:18146/Status/GetStatus
```

MySQL/MariaDB is external and not bundled: edit `$(brew --prefix)/etc/mythtv/config.xml` (mode 0600, seeded from the packaged sample `share/mythtv/config.xml` on first install only and never overwritten on upgrade) with your server credentials, create the `mythconverg` database/user, and load the MySQL time-zone tables (`mysql_tzinfo_to_sql /usr/share/zoneinfo | mysql -u root mysql`) — the backend refuses to start without them. On first start against an empty `mythconverg` database the backend initializes the schema; finish tuner, video-source and storage-group setup in the backend web app (`http://127.0.0.1:18146`) or `mythtv-setup` on a display. The brew service binds loopback `127.0.0.1:18146` for the HTTP status/services API (the tap port registry port) and loopback `127.0.0.1:18147` for the internal Myth protocol listener (not tap-facing) through the `mythbackend` launcher's session overrides (`ListenOnAllIps=0`, `AllowLinkLocal=0`, `IPv6Support=0`); upstream defaults bind all interfaces on 6544/6543. Override with `MYTHTV_HOST`/`MYTHTV_PORT`/`MYTHTV_PROTOCOL_PORT` in the service environment and mirror the same database settings for remote frontends; front the plain-HTTP loopback port with your own TLS reverse proxy before exposing it beyond loopback. Logs go to `$(brew --prefix)/var/log/mythtv.log`. The standalone package (`mythtv-36.0-linux-x86_64.tar.zst`) ships the same launchers and compiled ELFs with `$ORIGIN/../lib` RPATHs; relocation rewrites the baked `etc/mythtv` and `var/mythtv` defaults under the extracted package, and the host loader path must provide Qt6 (Core, Gui, Widgets, Network, OpenGL, Sql plus the QMYSQL/QMARIADB driver plugin, Xml, DBus, Test), libmariadb, exiv2, taglib, libzip, libsamplerate, SoundTouch, libudfread, libbluray, lame, libass, libgnutls, libxml2, freetype/fontconfig, libcrypto, libvulkan, liblzma and the embedded FFmpeg codec libraries — no Qt or external runtime libraries are bundled. License: GPL-2.0-only (embedded third-party components carry their own licenses).
### nib

**Upstream:** [Chromadera/nib](https://github.com/Chromadera/nib)
**Purpose:** C++17 / HIP inference engine for Inkling 2 Mini with a built-in OpenAI-compatible server and web UI, tuned for AMD RDNA3.
**Platforms/backends:** Linux x86_64 only, built from source with CMake and `hipcc` against a ROCm SDK. The formula targets `gfx1100` (Radeon RX 7900 XTX/XT) and `-march=native` host code.
**Options:** None. `HOMEBREW_ROCM_PATH` selects the ROCm SDK at build time; the formula falls back to `ROCM_PATH`, `/opt/rocm`, then `/usr`.
**Commands:** `nib`.

```bash
nib --version
nib serve -m models/Inkling-2-Mini-NVFP4-Mixed.gguf --host 127.0.0.1 --port 4444
```

Model packs are not bundled. Download the Inkling 2 Mini Nib pack from Hugging Face (`degenmeowster/Inkling-2-Mini-Nib-Pack`) and pass the GGUF, MTP, and multimodal projector paths as shown in the upstream README. The server requires a `gfx1100` GPU and enough VRAM for the pack (upstream documents 16 GiB as insufficient and 20 GiB as the practical floor).

### nutify

**Upstream:** [DartSteven/Nutify](https://github.com/DartSteven/Nutify)
**Purpose:** Web-based UPS monitoring dashboard on Network UPS Tools (NUT): real-time metrics, history, alerts, reports and charts for a single UPS or a multi-UPS fleet, with a setup wizard (Single/Multi Monitor, local and remote targets).
**Platforms/backends:** Linux, CPU only. Upstream ships only Docker images (`dartsteven/nutify:*`) with compose files — no binary release assets — so the formula builds both upstream Dockerfile stages from the pinned `v0.3.0` source tarball: the React/Vite frontend (`npm ci` + `npm run build`, Node build-only) and the Flask backend with the pinned `nutify/requirements.txt` dependency closure installed as python@3.13 wheels (`uv pip install --only-binary :all:`). Homebrew's `nut` 2.8.5 is a runtime dependency for the `upsc`/`upsmon` client tools, and `msmtp` serves email alerts.
**Options:** None.
**Commands:** `nutify` (service launcher; `--help`/`--version` are read-only).

`SECRET_KEY` is required (it encrypts provider credentials; changing it later invalidates them) and is supplied through the mode-600 `nutify.env` service env file documented in `brew info heretek-ai/tap/nutify` caveats (Homebrew serializes that file into the generated systemd unit mode 0644 on Linux, so prefer a single-user host or run `nutify` directly with the variable in your own shell). The brew service binds `127.0.0.1:18039` via the generated `var/nutify/app/config/settings.txt` (upstream's Docker default is `0.0.0.0:5050`); first start seeds `var/nutify/app` from the packaged tree, where the SQLite database and logs live. Open `http://127.0.0.1:18039` and complete the setup wizard. Front public deployments with your own TLS reverse proxy (`SSL_ENABLED` stays false).

Honest NUT scope: Homebrew's `nut` builds USB/serial drivers (driver binaries in its keg `bin/`) but `--without-snmp/neon/ipmi` and with no `nut-scanner` binary, so the supported scope here is remote monitoring and netclient mode against a NUT server you operate (the brew `nut` daemon, a NAS, or another host's `upsd` on port 3493), including the Multi Monitor "Remote NUT Only" topology. The wizard's local-driver path (standalone/netserver with an attached UPS via `usbhid-ups` etc.) is not claimed: `nut-scanner` auto-detection and SNMP drivers are unavailable, and attached-device/driver management is unverified without hardware — use upstream's Docker image, which compiles its own full NUT, when the UPS is physically attached to this host. Generated NUT config lives under `var/nutify/nut`; the launcher redirects Nutify's paths file there via `NUTIFY_PATH_SETTINGS_FILE` without patching upstream Python. The standalone package ships the same launcher, sources, pinned wheels and built frontend, with tool paths relocated to host `python3.13`, the `nut` client tools and `msmtp` on PATH (all must be present on the host).

### openhands

**Upstream:** [OpenHands/OpenHands](https://github.com/OpenHands/OpenHands) (Agent Canvas)
**Purpose:** Self-hosted control center for AI coding agents and automations: a React/Node Agent Canvas UI with conversation workspace, embedded editor, scheduling/webhooks, and pluggable backends (local OpenHands agent-server, remote/cloud backends, or ACP agents such as Claude Code, Codex, Gemini, Pi and OpenCode). LLM provider keys are configured in the web UI, not baked into the formula.
**Platforms/backends:** Linux + macOS, CPU only. The pinned v1.54.0 source tarball is built like upstream's `docker/Dockerfile` frontend stage (`npm ci` with the tap fetch-hardening flags, `npm run build` on Node 24) and staged with `build/`, `bin/`, `scripts/`, `config/`, `tools/`, `package.json` and the production `node_modules` subset (`ws`, `httpxy`, `sirv`, `@polka`, `mrmime`, `totalist`, `@openhands/extensions`). The Python services it launches — `openhands-agent-server` 1.69.0 and `openhands-automation` 1.40.0, pinned in `config/defaults.json` — are not bundled: the first launch downloads CPython + the pinned wheels from PyPI with the brewed `uv` (`uvx`) into the uv cache (network access and several minutes on a cold cache). The `node@24` and `uv` formulae are runtime dependencies.
**Options:** None.
**Commands:** `openhands` (self-locating launcher; `--help`, `--version` and `--info` are read-only; all other arguments pass through to upstream `bin/agent-canvas.mjs`).

```bash
openhands --help
openhands --version
openhands --info
brew services start heretek-ai/tap/openhands
curl http://127.0.0.1:18148/alive
```

The brew service binds `127.0.0.1:18148` (`PORT`/`OH_BIND_HOST` in the service environment; upstream's ingress default is 8000). Internal loopback ports are `18149` (agent-server), `18150` (automation), `18152` (static frontend, distinct from artwork-uploader-for-plex's tap port `18151`) and `19149` (bundled editor, reached under `/vscode` on the same origin; it shares the canvas localStorage). The agent runs with the privileges of the service user and can execute shell commands, read/write files and use the network: keep the loopback bind and front it with your own TLS reverse proxy and authentication before any wider exposure. Local mode auto-generates the session API key and settings encryption key under `$(brew --prefix)/var/openhands` (`api-key.txt` and `secret-key.txt`, mode 0600) and injects the session key into the served HTML for loopback trust; a non-loopback bind strips it and shows the API key entry screen, and deliberate public/external use passes `--public` (or `OPENHANDS_PUBLIC=1`) with operator-supplied `LOCAL_BACKEND_API_KEY` and `OH_SECRET_KEY` loaded from a mode-600 `OPENHANDS_ENV_FILE` (parsed as `KEY=value`, never sourced; keep secrets out of Homebrew's shared services env file on Linux because Homebrew serializes it into the unit mode 0644). State lives under `var/openhands` (`state/` with conversations, bash events, workspaces and `automation-kv-secret.txt`, plus `automation/automations.db`); `brew uninstall` does not delete it. Upstream sends anonymous PostHog analytics unless `VITE_DO_NOT_TRACK=1` is set. The standalone package (`openhands-1.54.0-linux-x86_64.tar.zst`) is script-only with no ELF payload: `relocate_openhands` in `pkg/build-standalone.sh` rewrites the baked Node/uvx/var paths to PATH tools and `<package>/var/openhands`, so the host must provide Node 24.x and uv/uvx on PATH plus PyPI network access on first launch. The package is MIT licensed; upstream's desktop apps are not packaged here.

### notifuse

**Upstream:** [Notifuse/notifuse](https://github.com/Notifuse/notifuse)
**Purpose:** Self-hosted newsletter, email-marketing and transactional-email platform (Go API server with a React console, notification-center widget and cookieless web-analytics SDK; visual MJML editor, Liquid templating, seven sending providers).
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (distribution is the `notifuse/notifuse` Docker image; `compose.yaml` bundles its own PostgreSQL 18), so the formula builds the pinned `v45.1` source tarball mirroring the upstream Dockerfile: three Node 22 stages (`npm ci` + `npm run build` for `console/` with a 4 GB Node heap, `notification_center/` and `web_analytics_sdk/`; Node pinned to `node@22`, build-only) plus a `CGO_ENABLED=0` Go build of `./cmd/api`. The keg mirrors the Docker `/app` layout under `libexec/notifuse-app` (`server`, `console/dist`, `notification_center/dist`, `web_analytics_sdk/dist/notifuse-analytics.min.js`, `data/GeoLite2-City.mmdb`, `LICENSE`), and the self-locating `notifuse` launcher cds there before exec'ing the server, since the binary resolves those trees relative to its working directory.
**Options:** None.
**Commands:** `notifuse` (service launcher; `--help`/`--version` are read-only and need no database).

PostgreSQL 17 or newer is required and external (pure-Go `lib/pq` driver, no `libpq` bundled; the Docker image's `postgresql-client` is only for operator backup commands the server never executes). Schema migrations are compiled into the binary and run automatically at startup, and the server creates the system database (`DB_NAME`, default `notifuse_system`) plus one database per workspace, so `DB_USER` needs `CREATEDB` — there is no migrate command to run by hand. `SECRET_KEY` (at least 32 bytes of key material; `openssl rand -base64 32`, backed up with the database) and the `DB_*` settings are supplied through the mode-600 `notifuse.env` service env file documented in `brew info heretek-ai/tap/notifuse` caveats, including `DB_SSLMODE=disable` for a plain local PostgreSQL (the binary otherwise defaults to `require`/TLS). Homebrew merges that file's values into the generated systemd user unit mode 0644 on Linux and into the generated launchd plist on macOS, so on a multi-user host or shared Mac do not use the brew service with real secrets — if the service was started, stop it first with `brew services stop heretek-ai/tap/notifuse` and remove any generated launchd plist (`~/Library/LaunchAgents/{homebrew.mxcl,sh.brew}.notifuse.plist`) or systemd user unit (`~/.config/systemd/user/{homebrew.,sh.brew.}notifuse.service`) that remains, then run `notifuse` directly from your own shell with the variables in a mode-600 file (single-quoted values) exported with `set -a; . "$env_file"; set +a` and bound to loopback on the tap port with `SERVER_HOST=127.0.0.1 SERVER_PORT=18061 notifuse`. The brew service binds `127.0.0.1:18061` (`SERVER_HOST`/`SERVER_PORT`; upstream defaults to all interfaces on 8080); finish the setup wizard at `http://127.0.0.1:18061/setup`, verify with `curl http://127.0.0.1:18061/healthz`, and front public use with your own TLS reverse proxy (plain HTTP otherwise). Renumbered from 18056: overtalkerr (PR #248) claims 18056, so 18061 is the first free tap port at or above 18061 in the live census (18055 was only the m3u-editor BLOCKER candidate, PR #231, never reserved, and was claimed by lightrag PR #241 during this leaf). The optional inbound SMTP bridge stays off (the service never sets `SMTP_BRIDGE_ENABLED`; its `SMTP_BRIDGE_PORT` listener, default 587, is not the 18061 HTTP port). Web-analytics geo uses the shipped GeoLite2-City database; override persistently with `GEOIP_DB_PATH`. Licensing, honestly: v45.1 is BUSL-1.1 for the main work (production use granted except eight Licensed Features — more than three workspaces, granular permissions, SES-tenant provisioning, OIDC SSO, multilingual template variants, audit-log recording, retention policies, custom branding — which need a paid `NOTIFUSE_LICENSE_KEY`; each version converts to AGPL-3.0-or-later four years after publication) and AGPL-3.0-or-later for `web_analytics_sdk/` only, hence `all_of` in the formula. The standalone package (`notifuse-45.1-linux-x86_64.tar.zst`) carries the same launcher and app tree with `$ORIGIN` RPATHs for root consumption inside LXCs: export `SECRET_KEY` and the `DB_*` variables in the shell, then run `SERVER_HOST=127.0.0.1 SERVER_PORT=18061 ./bin/notifuse`.


### ocs-inventory-ng

**Upstream:** [OCSInventory-NG/OCSInventory-Server-Backend-Rework](https://github.com/OCSInventory-NG/OCSInventory-Server-Backend-Rework) and [OCSInventory-NG/OCSInventory-Server-Frontend-Rework](https://github.com/OCSInventory-NG/OCSInventory-Server-Frontend-Rework) ([ocsinventory-ng.org](https://www.ocsinventory-ng.org/))
**Purpose:** Open source IT asset and software inventory server (3.x rewrite): a Django REST API backend (replacing the legacy 2.x Perl communication server) and a Vue management console for collecting hardware/software inventories, network discovery (IpDiscover), compliance/EOL/vulnerability data, package deployment and automation rules.
**Platforms/backends:** Linux only, CPU only. Upstream publishes no server binaries; its distribution is a multi-container stack (Python/Django backend under uWSGI + nginx, prebuilt Vue frontend under nginx, PostgreSQL 15). The formula stages both pinned GitHub release assets instead of repacking images: `ocsinventory-backend-3.1.0.tar.gz` (patched `settings.py` routes logs/media/extensions through `OCS_INVENTORY_NG_DATA_DIR`) with upstream's `requirements.txt`/`requirements_psql.txt` plus `python-nmap==0.7.1` and `gunicorn==27.0.1` installed into the keg's `libexec/site-packages` for `python@3.13` (the cp313 extension builds), and `ocsinventory-frontend-3.1.0.tar.gz` (already-built Vite assets, no Node needed). One self-locating launcher supervises gunicorn on a private unix socket and `nginx` on the tap loopback port.
**Options:** None.
**Commands:** `ocs-inventory-ng` (all components: gunicorn + nginx), `backend`, `frontend`, `migrate`, `automation`, and `manage ...` (pass-through to `manage.py`); `--help`/`--version` are read-only.

The brew service binds `127.0.0.1:18120` (tap registry port; upstream's compose defaults are frontend `:8080` and backend nginx `:80/:443`) and exposes the console at `http://127.0.0.1:18120/ocsreports/` with health check `GET /api-check/`. nginx serves the built frontend, a generated `/config/config.json` with `BACKEND_API_ROUTE` `/` (same-origin API), and proxies API paths to gunicorn's private unix socket; override `OCS_INVENTORY_NG_HOST`/`OCS_INVENTORY_NG_PORT` in the env file to move the bind. For LAN or public use front the loopback bind with your own TLS reverse proxy (no TLS listener is bundled) and set `FRONTEND_REDIRECT` to the public origin.

PostgreSQL is external and not bundled: create a database and role (upstream's compose uses `postgres:15.15`), then fill `DB_ENGINE` (default `django.db.backends.postgresql`), `DB_NAME`, `DB_USER`, `DB_PASSWORD`, `DB_HOST`, `DB_PORT`, `SECRET_KEY` and `FIELD_ENCRYPTION_KEY` in the editable mode-0600 env file at `$(brew --prefix)/etc/ocs-inventory-ng/ocs-inventory-ng.env` (seeded once from `$(brew --prefix)/share/ocs-inventory-ng/ocs-inventory-ng.env.sample`; upgrades never overwrite it). Generate `SECRET_KEY` and the Fernet `FIELD_ENCRYPTION_KEY` once (the sample/caveats show the Python one-liners); back up the env file with the database, because losing `FIELD_ENCRYPTION_KEY` makes saved LDAP/OIDC secrets unreadable. The launcher parses the env file literally without sourcing it (base64/Fernet values contain `=`, `/`, `+`). Run `ocs-inventory-ng migrate` once before first start and after upgrades that ship migrations; upstream's initial user migration creates `admin`/`admin` in the super-admin group, so change it immediately with `ocs-inventory-ng manage changepassword admin`. Scheduled automation (IpDiscover scans, compliance/EOL refresh, deployments) is not run by the web process: schedule `ocs-inventory-ng automation` every minute from your own timer/cron (matching upstream's minutely systemd timer); `nmap` and `fping` are declared runtime dependencies for IpDiscover. Logs, uploaded media and installed extensions live under `$(brew --prefix)/var/ocs-inventory-ng` (service log at `var/log/ocs-inventory-ng.log`). The standalone package (`ocs-inventory-ng-3.1.0-linux-x86_64.tar.zst`) ships the same keg with `$ORIGIN` RPATHs on the site-packages ELF extensions and launcher paths relocated to host `python3.13`/`nginx`; the host must provide CPython 3.13, nginx, distro `libldap2`/`liblber` + `libsasl2` for python-ldap and `nmap`/`fping`, seed `<package>/var/ocs-inventory-ng/ocs-inventory-ng.env` from the shipped sample (mode 600), run `./bin/ocs-inventory-ng migrate`, then `./bin/ocs-inventory-ng`. Licence: GPL-3.0-only (OCS Inventory 3.x; the legacy 2.x line was GPL-2.0).

### openregex

**Upstream:** [SunneV/OpenRegex](https://github.com/SunneV/OpenRegex)
**Purpose:** Self-hosted platform for testing and debugging regular expressions with native-engine consistency: pattern inspector UI, cross-engine compatibility reporting, and an optional LLM assistant. Upstream is a polyglot microservices monorepo (nginx frontend, FastAPI backend, Redis job backbone, thirteen regex worker images, PostgreSQL/MySQL-backed workers, optional AI worker) published only as Docker images with per-component git tags.
**Platforms/backends:** Linux, CPU only. The formula builds from the pinned commit tree where the `apps/openregex-frontend@2.3.0` and `apps/openregex-backend@2.3.1` tags coincide (formula version `2.3.1.20260823075524-git85f0a80`): the React/Vite frontend is npm-built with Node 24 following the upstream frontend Dockerfile (root TERMS/NOTICE/LICENSE docs copied into `public/` first; `ROBOTS_META` baked at build time), and the FastAPI backend plus Python regex worker run from staged sources with the workspace `uv.lock`-pinned dependency closure installed as wheels (CPython 3.14 only — the launcher refuses other minors, matching upstream's `requires-python` floor and Dockerfile). The brew `nginx` formula serves the frontend and proxies `/api`, mirroring upstream's production frontend image.
**Options:** None. Ports and Redis are environment-driven (see below).
**Commands:** `openregex` (all components), `openregex backend`, `openregex worker`, `openregex frontend`.

```bash
openregex --version
brew services start heretek-ai/tap/openregex
curl http://127.0.0.1:18021/api/health
curl http://127.0.0.1:18021/api/engines
```

The combined service supervises the nginx frontend, the backend, and the Python worker together (the `python3.14_re` and `python3.14_regex` engines). The frontend binds `127.0.0.1:18021` (tap port registry; upstream Docker default 5000) and proxies `/api` to the internal backend on `127.0.0.1:18022` (upstream default 8000); override with `OPENREGEX_HOST`/`OPENREGEX_PORT`/`OPENREGEX_BACKEND_PORT` in the service environment. The launcher renders its nginx configuration under `$(brew --prefix)/var/openregex/run/nginx` on every start, and the service logs to `$(brew --prefix)/var/log/openregex.log`. Redis is required and external — the backend rate limiter, worker discovery, and job queues live there, and the worker registers over `REDIS_URL` (default `redis://127.0.0.1:6379`), so start a Redis first (for example `brew install redis && brew services start redis`); without one the combined service exits and `/api/health` reports degraded. If `REDIS_URL` carries a password, keep it out of the service env file (Homebrew merges it into a mode-0644 generated unit) and run the components directly instead. The other twelve upstream regex workers (C/C++, Go, Rust, JVM, JVM8, .NET, PHP, Ruby, Perl, POSIX/GNU, Vim, V8), the PostgreSQL/MySQL-backed workers, and the optional AI worker are not bundled — they are separate `sunnev/openregex-worker-*` images that self-register on the same `REDIS_URL` when run; the AI endpoint stays disabled upstream-default (`API_AI_ENDPOINT_ENABLE=false`) and its `LLM_API_KEY` must likewise stay out of the service env file. The standalone package (`openregex-2.3.1.20260823075524-git85f0a80-linux-x86_64.tar.zst`) ships the same launcher, sources, wheels, and built frontend with `$ORIGIN` RPATHs on the extension wheels; its relocation resolves `python3.14` and `nginx` from PATH (the host must provide both, plus Redis) and defaults the var tree to `<package>/var/openregex`.
### ory-dockertest

**Upstream:** [ory/dockertest](https://github.com/ory/dockertest)
**Purpose:** Go integration-test library that boots ephemeral Docker containers for tests (for example PostgreSQL, MySQL, Redis or custom Dockerfiles) and tears them down when the test finishes; it auto-reuses containers across runs and runs `TestMain`/`Wrap` cleanup for owned containers and networks.
**Platforms/backends:** Linux + macOS library, CPU only. Upstream publishes no release binary assets and has no main package: v4 lives on the `v4` branch and consumers import it with `go get github.com/ory/dockertest/v4`. The formula pins the `v4.0.1` source tarball, runs `go mod vendor`, stages the module under `share/ory-dockertest/module`, and adds a clearly labelled **tap helper** at `bin/ory-dockertest` (not an upstream executable) for `version`, `path`, `doctor` and `verify`; `verify` compile-checks the vendored module offline with `GOPROXY=off go test -mod=vendor -run '^$' ./...`.
**Options:** None. The helper reads `ORY_DOCKERTEST_GOCACHE` (verify build cache, default `${TMPDIR:-/tmp}/ory-dockertest-gocache`); the library itself is configured in Go test code through `dockertest` options and environment variables on the test process.
**Commands:** `ory-dockertest` (`--version`, `--help`, `path`, `doctor`, `verify`).

```bash
ory-dockertest --version
ory-dockertest path
ory-dockertest doctor
ory-dockertest verify
```

Ory Dockertest is a library, not a daemon: there is no `brew services` entry, no editable config file and no generated secret. Tap port = 18132 is reserved only in `scripts/port_registry.json` (`configurable: false`) and nothing listens on it. `doctor` checks that Go is at least 1.25.5 and that a Docker daemon is reachable (Docker-in-LXC needs nesting enabled; docker socket/group access is root-equivalent inside the container, so treat such an LXC as trusted-only). `verify` checks the packaged module source offline using its vendored dependencies and a writable build cache. Consuming projects create their own Go module, `go get github.com/ory/dockertest/v4@v4.0.1` (or point a local `replace` at `$(ory-dockertest path)`), and need network access only for the container images their tests pull. The standalone package (`ory-dockertest-4.0.1-linux-x86_64.tar.zst`) contains the same self-locating helper and module tree with no Homebrew-prefix paths baked in (no relocation helper is required); the host must supply Go >= 1.25.5 and a Docker daemon. Licence: Apache-2.0; vendored third-party modules keep their own upstream licences.

### opencti

**Upstream:** [OpenCTI-Platform/opencti](https://github.com/OpenCTI-Platform/opencti)
**Purpose:** Open cyber threat intelligence platform: STIX2 knowledge graph, GraphQL API, web UI and Python ingestion worker for managing cyber threat intelligence.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes the manual-installation platform tarball `opencti-release-7.261215.0.tar.gz` (built by its CD pipeline) as a GitHub release asset, so the formula stages that production tree (build/ without source maps and foreign/musl prebuilds, config/, public/, static/, src/python/runtime/, worker/) and installs the pinned Python dependencies plus the worker's `opentelemetry-exporter-prometheus==0.56b0` as CPython 3.13 wheels; the release tarball's `node-calls-python` N-API addon links libpython3.11 from its CI image, so the formula rebuilds it against the brewed `python@3.13`. node_modules/dev sources, the connectors repository and the upstream Docker compose stack are not staged. Backing services — Elasticsearch 8.x or OpenSearch, Redis, RabbitMQ and an S3-compatible store (MinIO or pgsty/silo) — are external and not bundled.
**Options:** None. All configuration is environment-driven.
**Commands:** `opencti` (platform service launcher), `opencti-worker` (Python queue worker launcher; not a brew service).

```bash
opencti --version
brew services start heretek-ai/tap/opencti
curl "http://127.0.0.1:18143/health?health_access_key=<APP__HEALTH_ACCESS_KEY>"
```

The brew service sets `APP__PORT=18143` and `APP__BASE_URL=http://127.0.0.1:18143` (upstream default 4000); upstream's `httpServer.listen(PORT)` has no bind-host knob, so the platform listens on all interfaces on `APP__PORT` and speaks plain HTTP — front it with your own TLS reverse proxy and/or a host firewall, and do not expose the plain-HTTP port raw. Supply the required secrets (`APP__ADMIN__EMAIL`, `APP__ADMIN__PASSWORD`, `APP__ADMIN__TOKEN` as a UUIDv4, `APP__ENCRYPTION_KEY`, `RABBITMQ__USERNAME`/`RABBITMQ__PASSWORD`, `MINIO__ACCESS_KEY`/`MINIO__SECRET_KEY`) through the mode-600 per-service `opencti.env` file documented in the formula caveats; the launcher refuses to start naming a missing variable, keeps logs/audit logs/telemetry/.support under `var/opencti` via app symlinks from the read-only keg, and serves `/health?health_access_key=...` reflecting the dependency checks (change the default `ChangeMe` or `/health` stays 401). `opencti-worker` runs the bundled Python worker over the same Python packages and requires `OPENCTI_URL` and `OPENCTI_TOKEN`; connector images are separate upstream packages. The standalone package (`opencti-7.261215.0-linux-x86_64.tar.zst`) ships the same keg with the node-calls-python addon `$ORIGIN` RPATH, relocates node/python to `node` and `python3.13`/`python3.13-config` on PATH (the host must provide Node 24.x, CPython 3.13, python3.13-dev/`python3.13-config` and libpython3.13.so.1.0), and defaults its var tree to `<package>/var/opencti`. OpenCTI Community Edition is Apache-2.0; Enterprise Edition features are under the separate OpenCTI Enterprise Edition License.

### overtalkerr

**Upstream:** [mscodemonkey/overtalkerr](https://github.com/mscodemonkey/overtalkerr)
**Purpose:** Voice-assistant backend for media requests: "Alexa, ask Overtalkerr to download &lt;title&gt;" (also Siri Shortcuts and Home Assistant Assist) searches an Overseerr, Jellyseerr or Ombi instance, confirms the best match conversationally (Yes/No iteration, year/genre/season filters), and submits the request. Ships a dashboard, a `/config` backend-configuration UI, and a `/test` web harness for exercising searches without a voice device.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (the `1.11` release is assets-free; distribution is the Docker image, a Proxmox LXC installer cloning the repo, or a local venv), so the formula builds the Flask app from the pinned `1.11` source tarball into a keg venv (CPython 3.12, wheels-only pinned closure) and runs upstream's production gunicorn invocation. The media request backend (Overseerr/Jellyseerr/Ombi) is external and not bundled; Google Assistant conversational actions were removed upstream (deprecated by Google in 2023).
**Options:** None.
**Commands:** `overtalkerr` (`--help`/`--version` are read-only; any other invocation starts the service) and `overtalkerr-migrate` (state-aware `migrate_db.py` runner for manual database upgrades).

```bash
overtalkerr --version
brew services start heretek-ai/tap/overtalkerr
curl http://127.0.0.1:18056/health
```

The brew service binds `127.0.0.1:18056` (tap port registry; upstream's Docker/systemd default is `0.0.0.0:5000`) and runs with cwd `$(brew --prefix)/var/overtalkerr`, where upstream's cwd-relative `.env` and the SQLite database (`overtalkerr.db`, the launcher's `DATABASE_URL` default) live across upgrades. Three variables are required before first start — `SECRET_KEY`, `MEDIA_BACKEND_URL` and `MEDIA_BACKEND_API_KEY` — supplied either through the per-service env file (`$HOMEBREW_USER_CONFIG_HOME/services/overtalkerr.env`, mode 0600; never commit them to the formula) or through `var/overtalkerr/.env` (first copy the `var/overtalkerr/.env.example` sample there — seeded on first install from the pristine `share/overtalkerr/.env.example` — then edit the copy); real environment values win over `.env`, so set each key in one place only (see `brew info heretek-ai/tap/overtalkerr`). Only SQLite is supported (no PostgreSQL/MySQL driver is bundled). Alexa needs a public HTTPS endpoint with a valid certificate, so front the loopback bind with your own TLS reverse proxy or tunnel and set `PUBLIC_BASE_URL` accordingly; TLS termination is not bundled. Forward only the voice webhook routes you use (`/alexa` for Alexa, `/voice` for Siri Shortcuts) through the proxy and keep `/config`, `/api/config` and its subpaths, `/test` and other administrative routes private or behind proxy authentication: upstream's optional Basic Auth protects only `/test`, and the unauthenticated `/api/config` POST would otherwise let anyone who can reach it rewrite the backend URL and API key in `.env`. Upstream's one-click dashboard auto-update (git pull in a source checkout) is unavailable in the keg — upgrade with `brew upgrade overtalkerr`. There is deliberately no standalone `.tar.zst` package (bottle-only): the keg venv is bound to the Homebrew prefix, so a relocatable LXC package would need a first-run venv under `var/` (as whishper/kyojin do).

### owntone

**Upstream:** [owntone/owntone-server](https://github.com/owntone/owntone-server)
**Purpose:** Music/media server (formerly forked-daapd): indexes a local library and internet radio, plays to AirPlay 1/2 receivers and web browsers, and serves DAAP, RSP, MPD and JSON API clients, plus optional Spotify (Premium account required) and LastFM scrobbling.
**Platforms/backends:** Linux only, CPU only. Upstream publishes source release tarballs (not Linux/macOS binaries), so the formula builds the pinned 29.4 tarball with Homebrew `ffmpeg@7` (7.1.x, matching the Debian 13 libavcodec/libavformat/libavutil/libavfilter/libswscale/libswresample sonames), Avahi, confuse, curl, json-c, libevent, libgcrypt, libgpg-error, libplist, libsodium, libunistring, libwebsockets, libxml2, protobuf-c, sqlite and zlib. Spotify, LastFM, MPD, AirPlay and the player web interface are enabled; local audio outputs (ALSA/PulseAudio/PipeWire) are explicitly disabled in this headless build and Chromecast remains at upstream's default off. Upstream macOS builds require `libinotify-kqueue`, which this tap does not package, so the formula is Linux-only (`depends_on :linux`).
**Options:** None.
**Commands:** `owntone` (service launcher; upstream `-f`, `-c`, `-w`, `-s`, `-d`, `-D`, `-P`, `-v`/`--version` flags pass through, and `-h`/`--help` plus `-v`/`--version` are answered read-only without seeding a config).

```bash
owntone --version
brew services start heretek-ai/tap/owntone
curl http://127.0.0.1:18104/api/config
```

The brew service binds `127.0.0.1:18104` (tap port registry; upstream defaults to all interfaces on port 3689) and logs to `$(brew --prefix)/var/owntone/owntone.log`. The editable configuration is seeded with mode 600 on first start at `$(brew --prefix)/var/owntone/owntone.conf` from the pristine sample at `$(brew --prefix)/share/owntone/owntone.conf`, persists across upgrades, and is never overwritten. State (`songs3.db`, `cache/`) and the indexed music library live under `$(brew --prefix)/var/owntone`; add audio under `var/owntone/music` or edit `library { directories = { ... } }` and restart. The sample also leaves upstream's loopback-only live web UI websocket (`websocket_port`, 3688) and MPD port (`mpd { port = 6600 }`) enabled; set either port to 0 to disable it. For LAN/public use, change `bind_address`/`port` in the config, set a strong `general { admin_password = "..." }` (`openssl rand -hex 32`), restrict `trusted_networks` so only your proxy is trusted, and front the plain-HTTP listener with your own TLS reverse proxy; do not expose it raw to the internet. The sample's `uid = "nobody"` is used by upstream only to drop privileges when started as root (the normal non-sudo brew service runs as itself); when launching as root, set `uid` to a user that can read the config/music and write `var/owntone`. An `avahi-daemon` on the host is needed for AirPlay/DAAP LAN discovery; without it the loopback web/API/streaming server still runs. Upstream is licensed GPL-2.0-or-later. The standalone package (`owntone-29.4-linux-x86_64.tar.zst`) ships the same launcher, real server binary, web UI tree and sqlite extension with `$ORIGIN`-relative RUNPATHs for root consumption inside LXCs; `relocate_owntone` rewrites the launcher's baked bin/sample/var/lib assignments and the sample's var paths to `__OWNTONE_VAR_TOKEN__`, which the launcher substitutes with `OWNTONE_VAR` (or the package-relative `var/owntone`). No shared libraries are bundled: the host loader must provide the brew-linked DT_NEEDED closure (Debian 13 packages: `libavahi-client3`, `libconfuse2`, `libcurl4t64`, `libevent-2.1-7t64`, `libgcrypt20`, `libgpg-error0`, `libjson-c5`, `libplist-2.0-4`, `libprotobuf-c1`, `libsodium23`, `libsqlite3-0`, `libunistring5`, `libwebsockets19t64`, `libxml2`, ffmpeg 7.1 sonames and `zlib1g`); confirm the brewed `libwebsockets` soname matches the host package before relying on the standalone artifact.

### peergos

**Upstream:** [Peergos/web-ui](https://github.com/Peergos/web-ui) (server source: [Peergos/Peergos](https://github.com/Peergos/Peergos))
**Purpose:** Peer-to-peer, end-to-end encrypted file storage server with web interface, social/following graph, secret links, and multi-device sync.
**Platforms/backends:** Linux + macOS, CPU only. Upstream `Peergos/Peergos` publishes no GitHub releases or tags; the official server distribution is the fat `Peergos.jar` built by the `Peergos/web-ui` project and attached to its releases (the same jar upstream's Docker image runs). The formula installs the pinned `v1.46.0` jar verbatim under `share/peergos` and launches it through a self-locating `peergos` shell wrapper on the `openjdk@25` runtime dependency (Java 25, upstream's minimum; the wrapper names the keg-only java explicitly and honours `PEERGOS_JAVA`).
**Options:** None.
**Commands:** `peergos` (passes all arguments to the jar: `daemon`, `shell`, `quota`, `sync`, `fuse`, `version`, `-help`).

```bash
peergos version
brew services start heretek-ai/tap/peergos
# first sign-up token is printed to $(brew --prefix)/var/log/peergos.log
PEERGOS_PATH="$(brew --prefix)/var/peergos" peergos quota token create
```

Data and the daemon-generated `config` file (plus SQLite stores, tokens, and the local blockstore) live under `$(brew --prefix)/var/peergos` via `PEERGOS_PATH` (upstream defaults to `~/.peergos`); the daemon generates them on first start and this formula seeds no sample config, so back the directory up as a unit. The service binds `localhost:18023` (upstream default `localhost:8000`) with `-generate-token true`, so each start prints a single-use signup-token URL to the log; new users get the upstream default 1 GiB quota. Use the `localhost` name rather than the `127.0.0.1` literal: upstream's web handler treats an IP-literal listen host as a domain name and serves the web UI from a sandbox subpath that 404s at the root (verified against this release). The service passes `-useIPFS false` to store blocks in the local disk blockstore under `var/peergos/.ipfs` instead of an external IPFS node (upstream's default expects an IPFS API at `127.0.0.1:5001`); run `peergos daemon` manually without that flag to use your own IPFS node. Command-line flags take precedence over the generated config file, so changing `port`/`listen-host`/`useIPFS` requires a manual run rather than a config edit. For public use, keep the loopback bind and put a TLS reverse proxy in front of `http://localhost:18023/`, but the brew service does not pass `-public-server` or `-public-domain`: stop the service first (`brew services stop heretek-ai/tap/peergos`; both processes use port 18023) and run `PEERGOS_PATH="$(brew --prefix)/var/peergos" peergos daemon -port 18023 -listen-host localhost -useIPFS false -generate-token true -public-server true -public-domain <domain>` manually (`-public-domain` when a proxy terminates TLS). Without `-public-server true`, a proxied browser can receive `405 Method Not Allowed` on API calls, which can block login. Read-only commands (`peergos version`, `peergos -help`) write no config or data files. The standalone package (`peergos-1.46.0-linux-x86_64.tar.zst`) ships the same jar and wrapper with the java default relocated to `java` on PATH (the host must provide Java >= 25, or set `PEERGOS_JAVA`); data defaults to `~/.peergos` there unless `PEERGOS_PATH` is set.

### phanpy

**Upstream:** [cheeaun/phanpy](https://github.com/cheeaun/phanpy)
**Purpose:** Minimalistic opinionated Mastodon web client (pure static PWA: hash-based URLs, multiple accounts, grouped notifications, nested threads, no server-side state).
**Platforms/backends:** Linux + macOS, CPU only. Upstream documents self-hosting as building the Vite app (`npm ci && npm run build`) and serving the `dist/` tree (or serving the pre-built release dist verbatim); this formula follows the build-from-source path from the pinned `2026.11.30.d173716` source tarball (Node 24, `npm ci` + `npm run build` into `dist/`), stages it under `libexec/site`, and serves it with the brew `nginx` (sole runtime dependency; Node is build-only) rendering its config under `var/phanpy/run/nginx` at every launch. The keg is text-only.
**Options:** None.
**Commands:** `phanpy` (service launcher; serves the static site in the foreground).

```bash
brew services start phanpy   # client on http://127.0.0.1:18032/
curl http://127.0.0.1:18032/
```

Phanpy is a pure static client: you log into your own Mastodon instance from the browser, and accounts, drafts, and settings live in the browser (localStorage/IndexedDB) on each device — there is no database, account system, or server-side state on this host. The brew service binds `127.0.0.1:18032` (`PHANPY_HOST`/`PHANPY_PORT`, overridable via the service env file documented in `brew info heretek-ai/tap/phanpy` caveats); upstream has no server port (serve the dist tree anywhere), so front the loopback port with your own TLS reverse proxy for public use (required for PWA install prompts and the service worker). Build-time baked configuration cannot be changed at runtime without rebuilding: client name `Phanpy`, no canonical website URL, post translations use the committed default at `translang.phanpy.social` (contacted only when you translate a post), and the optional GIPHY/img-alt integrations stay disabled with no API keys baked. The standalone package (`phanpy-2026.11.30.d173716-linux-x86_64.tar.zst`) carries the same launcher, mime-types copy, and built site for root consumption inside LXCs: the host must provide `nginx` on PATH (relocation rewrites the baked nginx path to it and defaults the var tree to `<package>/var/phanpy`); run `./bin/phanpy` with `PHANPY_HOST`/`PHANPY_PORT` set in your shell if you want a non-default bind.

### pgbackweb

**Upstream:** [eduardolat/pgbackweb](https://github.com/eduardolat/pgbackweb)
**Purpose:** PostgreSQL backup web UI (Go/Echo) with scheduled backups, local/S3 destinations, restore, webhooks, and PGP encryption, powered by upstream `pg_dump`/`psql`.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships no release assets, so the formula builds the Go binary (and `change-password` helper) from the pinned `v0.6.2` source tarball, generating the sqlc bindings and embedded CSS/JS during the build.
**Options:** None.
**Commands:** `pgbackweb` (service), `change-password` under `libexec` (password reset helper).

Generate `PBW_ENCRYPTION_KEY` once, store that same key in the service environment file (`PBW_ENCRYPTION_KEY=<strong random key>`, no quotes), and reuse it on every launch: a new key cannot decrypt secrets stored under the old key. A manual launch does not inherit the brew service environment, so bind it to loopback explicitly:

```bash
export PBW_ENCRYPTION_KEY="<strong random key>"
export PBW_POSTGRES_CONN_STRING="postgresql://postgres:password@127.0.0.1:5432/pgbackweb?sslmode=disable"
export PBW_LISTEN_HOST=127.0.0.1
export PBW_LISTEN_PORT=18015
pgbackweb
```

The UI listens on `127.0.0.1:18015` via the brew service (`PBW_LISTEN_HOST`/`PBW_LISTEN_PORT`); upstream's default is `0.0.0.0:8085`. Two environment variables are required before the service can start (`PBW_ENCRYPTION_KEY`, `PBW_POSTGRES_CONN_STRING`); optional variables are `PBW_PATH_PREFIX` and `TZ`.

Upgrading from v0.5.2: v0.6.2 rejects private webhook destinations by default (a webhook to e.g. `192.168.1.10` stops delivering once the new service starts, and re-running migrations does not restore it): add trusted IPs or CIDRs to `PBW_WEBHOOK_ALLOWED_CIDRS` in the service env file (e.g. `10.50.0.25,172.20.0.0/24`; allow only destinations you trust) and restart the service (`brew services restart pgbackweb`). v0.6.2 also ignores forwarded client addresses by default, so clients behind a reverse proxy share the proxy's login rate limit: list only proxies you control in `PBW_TRUSTED_PROXIES` and restart the service.

Backups shell out to the Debian `psql`/`pg_dump` clients at the hardcoded `/usr/lib/postgresql/<major>/bin/` paths (PostgreSQL 13–19) with no PATH/env lookup, so Homebrew's `postgresql`/`postgresql@<major>` clients do not satisfy them: on Linux install the matching `postgresql-client-<major>` packages, and on macOS those paths cannot be populated under the sealed system volume, so backup/restore execution is unsupported there until upstream makes the client path configurable. Remote restores also exec `wget`/`unzip`, and migrations are applied with `goose`; all three are declared runtime dependencies. The pinned migrations ship in the keg at `share/pgbackweb/migrations` (`goose -dir <prefix>/share/pgbackweb/migrations postgres "$PBW_POSTGRES_CONN_STRING" up`). Local destinations write to the fixed `/backups` directory with no relocation knob: on Linux link it once to `$(brew --prefix)/var/pgbackweb/backups` (`sudo ln -s ... /backups`), while on macOS create it with sufficient privilege or use S3 destinations only. The standalone package (`pgbackweb-0.6.2-linux-x86_64.tar.zst`) carries the same binaries with `$ORIGIN` RPATHs for root consumption inside LXCs.

### photo-gallery

**Upstream:** [rigon/photo-gallery](https://github.com/rigon/photo-gallery)
**Purpose:** Self-hosted photo gallery with React frontend and Go server: per-folder albums, on-the-fly thumbnails, EXIF/location metadata, pseudo-albums (favorites), and a WebDAV endpoint.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (distribution is the upstream Docker image), so the formula builds the frontend (`npm install`, then `npm run build`) and the Go server (`CGO_ENABLED=1 go build`) from the pinned `v1.6.1` source tarball. The binary serves the frontend from `../build` relative to its working directory, so the keg mirrors the upstream Docker layout under `libexec/photo-gallery-app` (`server/`, `build/`) and the `photo-gallery` launcher cds into the packaged server directory before exec'ing the server.
**Options:** None.
**Commands:** `photo-gallery` (self-locating launcher and brew service).

Either run it as the brew service (default collection, below), **or** launch it manually in the foreground with your own library — not both at once, since they would contend for port 18028:

```bash
# Option A: brew service (default collection)
brew services start heretek-ai/tap/photo-gallery
curl http://127.0.0.1:18028/api/health
```

```bash
# Option B: manual foreground launch with your own collection.
# Stop the service first so the manual server owns port 18028.
# Use a separate thumbs directory from the service: thumbnails are keyed
# by collection name, album and photo ID (not library path), so sharing
# the service cache could show the wrong thumbnail when both libraries
# contain the same relative path (e.g. 2024/IMG_0001.jpg).
brew services stop heretek-ai/tap/photo-gallery
photo-gallery -H 127.0.0.1 -p 18028 \
  -c "name=Photos,path=/path/to/photos,thumbs=$(brew --prefix)/var/photo-gallery/manual-thumbs"
```

The manual server runs in the foreground, so run its health check (`curl http://127.0.0.1:18028/api/health`) from another terminal.

The brew service binds `127.0.0.1:18028` (upstream default `localhost:3080`) with one default collection (`name=Photos,path=<var>/photo-gallery/photos,thumbs=<var>/photo-gallery/thumbs`). Collections are defined only by `-c` command-line flags (`name=`, `path=`, `thumbs=`, plus optional `db=`, `hide=`, `rename=`, `readonly=`); upstream has no config file and no authentication, so keep the service on loopback or behind your own TLS reverse proxy that requires client authentication or equivalent access control before any non-loopback exposure — TLS alone encrypts traffic but does not identify clients, and without access control any reachable client could read the collections and use WebDAV to upload, modify, move or delete files. Note that `readonly=true` does not restrict WebDAV in v1.6.1 (it is parsed but never checked on that path), so protect read-only collections at the filesystem level (for example a read-only mount or a directory the server user cannot write to), not with `readonly=true`. `photo-gallery --help` lists every supported flag, including `--full-scan`, `-b`/`--cache-thumbnails`, `--workers-info`, and `--workers-thumb`. Video thumbnails link FFmpeg libraries in-process (CGO), so `ffmpeg@6` is a runtime dependency: upstream's pinned gmf bindings no longer compile against current ffmpeg. There is deliberately no standalone `.tar.zst` package (bottle-only by design): the binary hard-links the versioned `ffmpeg@6` sonames whose transitive library closure the standalone pipeline cannot bundle, and hosts ship current-ffmpeg sonames instead.

### plausible

**Upstream:** [plausible/analytics](https://github.com/plausible/analytics)
**Purpose:** Plausible Community Edition: lightweight, cookie-free, privacy-friendly web analytics (an alternative to Google Analytics) with a Phoenix/Elixir server, tracker script and dashboard, backed by PostgreSQL and ClickHouse.
**Platforms/backends:** Linux only, CPU only. Upstream publishes no release binaries (distribution is the `ghcr.io/plausible/community-edition` Docker image), so the formula mirrors the upstream Dockerfile builder stage from the pinned `v3.2.2` source tarball: Elixir 1.19.4 on Erlang/OTP 27 with `MIX_ENV=ce`, Hex/Rebar dependency fetch and compile, `npm install` for `assets/` and `tracker/`, tracker deploy, `mix assets.deploy` (Tailwind/ESBuild), `mix phx.digest priv/static`, the DB-IP country-lite geolocation download, then `mix release plausible`. The release bundles its own ERTS; the Dockerfile's `sentry.package_source_code` step is omitted because `SENTRY_DSN` is unset for self-hosted use.
**Options:** None.
**Commands:** `plausible` (`start` default; `createdb`, `migrate`; `--help`/`--version` are read-only).

PostgreSQL 16 and ClickHouse 24.12 are external and not bundled (upstream's `plausible/community-edition` compose file runs `postgres:16-alpine` as `plausible_db` and `clickhouse/clickhouse-server:24.12-alpine` as `plausible_events_db`). Provision both, create the PostgreSQL role/database and ClickHouse database, export the required variables in a private mode-600 env file, then apply the pinned schema once before first use and after upgrades:

```bash
# Required: at least 32 bytes (openssl rand -hex 32 produces 64 hex chars)
export SECRET_KEY_BASE='<openssl rand -hex 32 output>'
export DATABASE_URL='postgres://plausible:CHANGE_ME@127.0.0.1:5432/plausible_db'
export CLICKHOUSE_DATABASE_URL='http://default:CHANGE_ME@127.0.0.1:8123/plausible_events_db'
plausible createdb   # optional when you created the databases yourself
plausible migrate    # Plausible.Release.interweave_migrate (idempotent)
```

`plausible createdb` runs `Plausible.Release.createdb` and `plausible migrate` runs `Plausible.Release.interweave_migrate`, mirroring upstream's container entrypoint (`db createdb` then `db migrate`); both are idempotent, and re-run `migrate` after upgrades. The brew service does not create databases or migrate on boot, so a service started before `migrate` fails its database queries (see the service log). The dev/test fixture seeds in `priv/repo/seeds.exs` are not run for self-hosted production. For the brew-managed service, supply the three variables (and any optional settings) through a private mode-600 env file at `$(brew --prefix)/var/plausible.env`; the service unit carries only its path (`PLAUSIBLE_ENV_FILE=...`), never the values, and the launcher parses the file at runtime without sourcing or evaluating shell code (percent-encoded URLs and shell metacharacters pass through unchanged). Create it once with `touch .../var/plausible.env && chmod 600 .../var/plausible.env`; never put these values in Homebrew's per-service `services/plausible.env` file, whose values Homebrew merges into the generated unit (mode 0644) and systemd expands `%` in. Serve public deployments behind your own TLS reverse proxy; CE's automatic Let's Encrypt path (`HTTPS_PORT` + certbot) is not bundled. The service binds `127.0.0.1:18131` (`LISTEN_IP`/`HTTP_PORT`/`BASE_URL`; upstream Docker default `0.0.0.0:8000`); set `BASE_URL` to your public `https://` origin before first use because it is baked into generated URLs and cookies at boot. State (`DATA_DIR`/`TMPDIR`) defaults under `var/plausible`. Open `BASE_URL` after startup and create the first account: on first launch with no users Plausible permits registration even though `DISABLE_REGISTRATION` defaults to `invite_only` in CE; afterwards it stays invite-only unless you set `DISABLE_REGISTRATION=false` (or `true`). Optional settings include `MAILER_ADAPTER`/`SMTP_*` for email reports, `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET` for Search Console, and `MAXMIND_LICENSE_KEY`/`MAXMIND_EDITION` or `IP_GEOLOCATION_DB` for city-level geolocation (the release ships a DB-IP country-lite database at `priv/geodb/dbip-country.mmdb.gz` as its default). Never rotate `SECRET_KEY_BASE` casually: sessions, encrypted values and TOTP seeds depend on it. The service logs to `var/log/plausible.log`. The standalone package (`plausible-3.2.2-linux-x86_64.tar.zst`) ships the same release with `$ORIGIN` RPATHs for root consumption inside LXCs; relocation rewrites the baked release-bin and var paths to package-relative locations and bundles the OpenSSL 4 `libcrypto.so.4`/`libssl.so.4` closure in `lib/` (the ERTS crypto NIF links `libcrypto.so.4`), while the host must provide PostgreSQL, ClickHouse, glibc loader libraries and the `/opt/plausible/plausible.env` settings. Erlang distribution is disabled (`RELEASE_DISTRIBUTION=none`).

### prefetcharr

**Upstream:** [p-hueber/prefetcharr](https://github.com/p-hueber/prefetcharr)
**Purpose:** Sonarr prefetch poller: watches Jellyfin/Emby/Plex (or Plex via Tautulli) playback sessions and, when the remaining episodes in a season reach the configured count (or a watched show's pilot is playing), asks Sonarr to monitor and search the upcoming episodes — individual episodes, or full seasons when `request_seasons` is on; when no seasons remain it monitors the series for new seasons instead.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets for v1.x (distribution is the Docker image; GitHub releases stop at 0.10.0 while the v-prefixed tags continue), so the formula builds the Rust binary from the pinned `v1.7.1` source tarball with cargo and tracks the git tags in livecheck.
**Options:** None.
**Commands:** `prefetcharr` (`--config <path>`; no subcommands).

```bash
$EDITOR "$(brew --prefix)/etc/prefetcharr/config.toml"   # Sonarr/media-server URLs + both API keys (chmod 600)
brew services start prefetcharr
```

prefetcharr binds no network port — it is an outbound-only poller toward the configured Sonarr and media-server hosts, so tap port 18045 is reserved in `scripts/port_registry.json` only and nothing listens locally. The brew service runs `prefetcharr --config $(brew --prefix)/etc/prefetcharr/config.toml` (seeded owner-only from the pristine `share/prefetcharr/config.toml` sample; upgrades never overwrite etc) and logs to `var/log/prefetcharr.log`; the daemon probes Sonarr at startup and exits until Sonarr is reachable with valid keys, so edit the config before first start. Sonarr, the media server, and their download clients are external and not bundled. The standalone package (`prefetcharr-1.7.1-linux-x86_64.tar.zst`) carries the same binary with a `$ORIGIN/../lib` RPATH for root consumption inside LXCs: copy `share/prefetcharr/config.toml` to a writable path, `chmod 600` it, edit the keys/URLs, and run `./bin/prefetcharr --config <path>`.

### photoview

**Upstream:** [photoview/photoview](https://github.com/photoview/photoview)
**Purpose:** Photo and video gallery for self-hosted personal servers (Go API + Vite/React UI), with face detection/recognition, EXIF data and map features.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no binary release assets (only Docker images), so the formula builds both stages from the pinned `v2.4.0` source tarball, mirroring upstream's Dockerfile: `npm ci --omit=dev --ignore-scripts` + `npm run build -- --base=/` for `ui/` with `node@24`, then a CGO `go build` of `api/` with go-face/dlib face detection and HEIC/AVIF decoding via the brewed `libheif`.
**Options:** None.
**Commands:** `photoview` (API server; serves the built UI when `PHOTOVIEW_SERVE_UI=1`).

```bash
brew services start heretek-ai/tap/photoview
```

The service defaults to a self-contained SQLite database at `$(brew --prefix)/var/photoview/photoview.db` (`PHOTOVIEW_DATABASE_DRIVER=sqlite`; upstream AutoMigrate creates the schema on first start), with face-recognition models shipped in the keg at `share/photoview/models` (`PHOTOVIEW_FACE_RECOGNITION_MODELS_PATH`) and the built UI at `share/photoview/dist` (`PHOTOVIEW_UI_PATH`, `PHOTOVIEW_SERVE_UI=1`). The service sets `PHOTOVIEW_LISTEN_PORT=18054`, but upstream passes only the port to `http.ListenAndServe`, so the port always binds all interfaces (`0.0.0.0`) regardless of `PHOTOVIEW_LISTEN_IP`, which only composes URLs/logging: do not expose it raw to the internet — front it with a TLS reverse proxy and/or a host firewall. Complete the initial-setup wizard in the UI on first start to create the admin account bound to a root photo path readable by the service user. `ffmpeg`/`ffprobe` (video encoding, thumbnails and metadata) and `exiftool` (EXIF parsing) are declared runtime dependencies resolved by name from the service PATH; `darktable-cli` is not bundled (RAW processing degrades gracefully without it — install the `darktable` formula separately to enable it, or set `PHOTOVIEW_DISABLE_RAW_PROCESSING=1`). For PostgreSQL/MySQL overrides and the per-service environment file, see `brew info heretek-ai/tap/photoview` caveats. The media cache lives under `var/photoview/media-cache`; back that tree up together with the SQLite database.

### readur

**Upstream:** [readur/readur](https://github.com/readur/readur)
**Purpose:** Document management and OCR platform: Rust/Axum backend plus React/Vite web UI with PostgreSQL full-text search, automatic Tesseract/ocrmypdf OCR, labels, watch folders, WebDAV/S3 sources, notifications, MCP endpoint and OIDC/SSO support.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes no binary release assets (only the Docker image and Helm chart), so the formula builds the pinned `v3.1.6` source tarball mirroring the upstream Dockerfile: `npm ci` + Vite build in `frontend/` and `cargo install --bin readur` with the default `ocr`+`s3` features (build-only Node 26 and Rust 1.100.1). SQLx migrations are embedded with `sqlx::migrate!` and run automatically on server start.
**Options:** None.
**Commands:** `readur` (service launcher; no command or `serve` starts the web server and OCR worker, `reset-admin-password` resets the admin account, `rotate-jwt-secret` replaces the database-stored signing key).

```bash
readur --help
readur --version
# Create the PostgreSQL database/user first, then supply DATABASE_URL in
# the brew services env file documented in the caveats:
#   DATABASE_URL=postgresql://readur:password@127.0.0.1:5432/readur
brew services start heretek-ai/tap/readur
curl http://127.0.0.1:18133/api/health
```

PostgreSQL is external and not bundled: create the database/user and supply `DATABASE_URL` (or `POSTGRES_HOST`/`POSTGRES_PORT`/`POSTGRES_DB`/`POSTGRES_USER`/`POSTGRES_PASSWORD`) through the per-service `readur.env` file documented in the caveats; the launcher refuses to start without a database setting instead of using upstream's default credentials. Embedded migrations run on every start. `JWT_SECRET` is optional (when unset, Readur generates a key and stores it in the database; rotating it signs every session out). `ADMIN_PASSWORD` is optional too: when unset, upstream writes a generated initial password to `<UPLOAD_PATH>/.readur/initial-admin-password` (mode 0600, path logged but never the password); delete the file after changing the password. Optional OIDC, S3, metrics, CORS and trust-proxy variables are documented in the pristine upstream sample at `share/readur/.env.example`; set `PUBLIC_URL` when using OIDC or shared links.

The brew service binds `127.0.0.1:18133` (`SERVER_ADDRESS`, or `SERVER_HOST`/`SERVER_PORT`; upstream's default is `0.0.0.0:8000`) and speaks plain HTTP with no TLS listener. Front it with your own TLS reverse proxy before exposing it beyond loopback. Persistent state defaults under `var/readur` (`uploads/`, `watch/`, `user_watch/`, `tmp/`, mode 0700), is not removed on uninstall, and must be backed up with the database. OCR needs `tesseract`, `leptonica`, `poppler` (`pdftotext`/`pdftoppm`) and `ocrmypdf` (which pulls `ghostscript`, `unpaper`, `pngquant`), all declared dependencies; install Tesseract language packs and set `OCR_LANGUAGE` as needed. Legacy binary `.doc` extraction optionally shells out to `antiword`, `catdoc` or `wvText`, none of which has a Homebrew formula — install the distro packages if needed. The standalone package (`readur-3.1.6-linux-x86_64.tar.zst`) carries the server binary, self-locating launcher, built frontend and `.env.example` with a `$ORIGIN/../lib` RPATH; its relocation rewrites the default state root to `<package>/var/readur`, and the host must provide OpenSSL 3 (`libssl.so.3`/`libcrypto.so.3`), Tesseract/Leptonica (`libtesseract.so.5`/`libleptonica.so.6`) and the OCR tools on PATH. Upstream is MIT-licensed.

### pydio-cells-home

**Upstream:** [pydio/cells](https://github.com/pydio/cells) ([pydio.com](https://pydio.com/))
**Purpose:** Self-hosted document sharing and collaboration platform (Pydio Cells Home Edition): a Go server with an embedded web UI and Caddy gateway providing file sharing, WebDAV, sharing links and synchronization backends.
**Platforms/backends:** Linux x86_64 only (`depends_on :linux`), CPU only. Upstream publishes the Home Edition as a prebuilt zip on `download.pydio.com` (GitHub releases carry no assets); the formula installs the pinned `4.4.19` linux-amd64 archive containing the static Go `cells` server binary and the glibc-only `cells-fuse` offline snapshot recovery helper (`cells-fuse` mounts need host FUSE/`fusermount`). No source build is needed.
**Options:** None.
**Commands:** `cells` (`start`, `configure`, `admin`, `ctl`, `version`; `cells configure --cli` runs the first-time database/admin wizard), `cells-fuse` (`mount`, `lookup`, `copy`, `version`).

```bash
export CELLS_WORKING_DIR="$(brew --prefix)/var/cells"
cells configure --cli
brew services start heretek-ai/tap/pydio-cells-home
cells version
```

Cells requires an external MySQL 5.7+ (except 8.0.22) or MariaDB 10.3+ database; no database is bundled and the upstream zip ships no sample config. Run `cells configure --cli` (or the browser wizard) as your user with the same `CELLS_WORKING_DIR` the service uses (`$(brew --prefix)/var/cells`, mode 0700) to create the schema, default datasources and `pydio.json`; that file contains the database password and generated service secrets (keep it and the sibling vault key mode 0600) and persists across upgrades. The brew service runs `cells start` with `CELLS_WORKING_DIR=$(brew --prefix)/var/cells`, `CELLS_SITE_BIND=127.0.0.1:18109` and `CELLS_SITE_NO_TLS=true`, overriding any site entries configure saved (upstream default is all interfaces on 8080 with a self-signed certificate) and logging to `$(brew --prefix)/var/log/pydio-cells-home.log` plus the application logs under `var/cells/logs`. Honest bind limitation: upstream 4.4.19's Caddy adapter turns the site address into a host matcher and emits `listen :18109` in its generated Caddy JSON, so the gateway actually listens on all interfaces despite the 127.0.0.1 site bind. Restrict port 18109 with a host firewall and/or front it with your own TLS reverse proxy; never expose it raw to the internet. Internal Cells gRPC traffic binds loopback by default. Additional environment overrides can be supplied through the `brew services` per-service env file (`~/.homebrew/services/pydio-cells-home.env` or the XDG variant, mode 0600); avoid putting additional secrets there because Homebrew serializes it into the systemd unit. The standalone package (`pydio-cells-home-4.4.19-linux-x86_64.tar.zst`) ships the same binaries with `$ORIGIN/../lib` RPATHs; set `CELLS_WORKING_DIR` to a writable directory, run `cells configure --cli`, then `CELLS_SITE_BIND=127.0.0.1:18109 CELLS_SITE_NO_TLS=true ./bin/cells start`. Licence: AGPL-3.0-or-later for the Home Edition; Cells Connect and Cells Enterprise are separate paid editions not packaged here.

### pipped

**Upstream:** [TeamPiped/Piped](https://github.com/TeamPiped/Piped), [TeamPiped/Piped-Backend](https://github.com/TeamPiped/Piped-Backend), [TeamPiped/piped-proxy](https://github.com/TeamPiped/piped-proxy), [TeamPiped/bg-helper-server](https://github.com/TeamPiped/bg-helper-server)
**Purpose:** Privacy-friendly alternative YouTube frontend: Vue SPA + Java API backend (NewPipeExtractor, no Google APIs) + Rust stream/image proxy + Bun PoToken helper, composed by hostname behind one reverse-proxy port, exactly as upstream's Docker AIO topology.
**Platforms/backends:** Linux only, CPU. Upstream publishes no releases or binaries (only rolling `:latest` Docker images), so the formula builds all four components from pinned commit tarballs mirroring the upstream Dockerfiles (Gradle `shadowJar` on JDK 21, `pnpm build` for the frontend, `cargo install --locked` for the proxy, `bun run build` for the helper with its hardcoded all-interfaces `:3000` listen patched to loopback).
**Options:** None.
**Commands:** `pipped` (supervises backend + proxy + bg-helper + nginx router; `backend`/`frontend`/`proxy`/`bg-helper` run one component).

```bash
brew services start heretek-ai/tap/pipped   # nginx router on http://127.0.0.1:18158/
```

PostgreSQL is required and external (embedded Liquibase migrations run at backend startup): create the database/user, then edit `$(brew --prefix)/etc/pipped/config.properties` (seeded owner-only from the pristine `share/pipped/config.properties` sample) with the database credentials and the three public URLs (`PROXY_PART`, `API_URL`, `FRONTEND_URL`, `BG_HELPER_URL`). Three hostnames are required — frontend, API and proxy — because the bundle and the backend use absolute URLs: the launcher's nginx routes them by `Host` on the single loopback tap port `127.0.0.1:18158` to the internal backend (config `PORT`, default 18259; upstream has no host knob and binds all interfaces, so firewall that port), the proxy on `127.0.0.1:18260` and the bg-helper on `127.0.0.1:18261`. Front `18158` with a TLS reverse proxy forwarding all three hostnames preserving `Host`, and set `PIPPED_API_URL`, `PIPPED_PROXY_URL` plus `PIPPED_*_HOST` in the `pipped.env` service env file to match (the served frontend copy under `var/pipped/run/frontend` re-renders when `PIPPED_API_URL` or `PIPPED_PROXY_URL` changes; both are baked as placeholders so browser thumbnails and API calls use the local nginx routes rather than upstream's public defaults). For a private instance set `DISABLE_REGISTRATION:true` in the config (the sample carries upstream's placeholder captcha key). All four upstream components are AGPL-3.0-only; the formula builds from pinned commit tarballs because upstream publishes no tags or releases (update pins by moving the formula URLs/commits and `pkg/packages.json` together). The standalone package ships the same launcher/jar/frontend/proxy/helper with `$ORIGIN` RPATHs and rewrites the baked `java`/`bun`/`nginx` paths to PATH names (host provides OpenJDK 21+, Bun, nginx, PostgreSQL).

### psono

**Upstream:** [psono/psono-server](https://gitlab.com/esaqa/psono/psono-server) (canonical source on GitLab.com; the [GitHub repository](https://github.com/psono/psono-server) is a mirror without tags or releases)
**Purpose:** Self-hosted password-manager API server (Psono): a Django 5.2/DRF application served over ASGI by Daphne, backed by PostgreSQL. The web client (`psono-client`), admin client, browser extensions and mobile apps are separate upstream projects and are not bundled.
**Platforms/backends:** Linux only, CPU only. Upstream publishes only Docker images, so the formula builds the pinned `v7.5.16` GitLab source tarball following `DockerfileDebian`: `requirements.txt` plus the amd64 telemetry closure `requirements-amd64.txt` installed for CPython 3.14 with `uv` (wheels except `scrypt==0.8.27`, compiled from its sdist against `openssl@3`; `patchelf` points the compiled extension and the `libz.so.1` users at the brewed `openssl@3` and `zlib-ng-compat` libs and gives every vendored `*.libs` ELF its own `$ORIGIN` RPATH), the upstream `psono/` source tree under `libexec/psono-app`, and the pristine settings sample at `share/psono/settings.yaml`. The standalone package is script-only published: the launcher and every inventoried ELF are checked by the validator.
**Options:** None.
**Commands:** `psono` (`start` default; `migrate` runs upstream's `manage.py presetup` then `manage.py migrate`; `manage <args>` passes through to `manage.py`, e.g. `psono manage generateserverkeys` / `psono manage createuser`; `--help`/`--version` are read-only).

PostgreSQL is required and external (no database server is bundled). Create a database and role allowed to create the `pgcrypto` and `ltree` extensions (upstream's `presetup` and first migration create them), then configure the connection string and secrets:

```bash
export PSONO_DATABASE_URL='postgresql://psono:CHANGE_ME@127.0.0.1:5432/psono'
export PSONO_HOME="$(brew --prefix)/var/psono"
mkdir -p "$PSONO_HOME/.psono_server"
cp "$(brew --prefix)/share/psono/settings.yaml" "$PSONO_HOME/.psono_server/settings.yaml"
chmod 600 "$PSONO_HOME/.psono_server/settings.yaml"
psono manage generateserverkeys   # fresh installations only; save the output securely
$EDITOR "$PSONO_HOME/.psono_server/settings.yaml"  # replace the placeholder secrets/DB values, set HOST_URL/ALLOWED_DOMAINS/WEB_CLIENT_URL/EMAIL_*
psono migrate
brew services start heretek-ai/tap/psono
curl http://127.0.0.1:18115/healthcheck/
```

The brew service binds `127.0.0.1:18115` (tap port registry; `PSONO_HOST`/`PSONO_PORT` in the service environment; upstream's Docker default is `0.0.0.0:80`) and logs to `$(brew --prefix)/var/log/psono.log`. The server speaks plain HTTP and has no TLS listener: front the loopback port with your own TLS reverse proxy for public use. The launcher requires `$PSONO_HOME/.psono_server/settings.yaml` to exist and be mode 600 and refuses group/world-readable settings; it exports `PSONO_TEMPLATES` pointing at the packaged email templates so the sample's `/path/to/psono-server` placeholder does not break mail rendering. Required secrets (`SECRET_KEY`, `ACTIVATION_LINK_SECRET`, `DB_SECRET`, `EMAIL_SECRET_SALT`, `PRIVATE_KEY`, `PUBLIC_KEY`) and `PSONO_DATABASE_URL` are operator-supplied, never generated or baked into the formula; they may be edited into the private settings file or supplied as documented `PSONO_*` environment overrides. Do not put them in Homebrew's `services/psono.env` file: Linux `brew services` merges that file into the mode-0644 systemd unit. Redis is optional (`CACHE_REDIS` defaults to false; without it Django's local-memory cache is used and throttling is per-process). Upstream's `v7.5.16` tag still ships `psono/VERSION.txt` saying `7.5.15 (Build 09a35ca9)` because its CI bumps the version during the container build; the package version follows the release tag, and `/info/` reports that internal version string. The standalone package (`psono-7.5.16-linux-x86_64.tar.zst`) carries the same launcher, sources, dependency closure and pristine settings sample; its relocation rewrites the baked Python path to `python3.14` from PATH (the host must provide CPython 3.14) and the home default to `<package>/var/psono` (`PSONO_HOME` still overrides), and the host loader must resolve `libcrypto.so.3` (scrypt) and `libz.so.1` (psycopg's libpq is bundled in its wheel). License: Apache-2.0 (bundled Python dependencies keep their own licenses).

### proxmenux

**Upstream:** [MacRimi/ProxMenux](https://github.com/MacRimi/ProxMenux)
**Purpose:** Menu-driven Proxmox VE administration toolkit (post-install tasks, backup/restore, hardware/GPU helpers, OCI catalog) plus the ProxMenux Monitor live web dashboard: system/hardware/storage/network/VM/LXC panels, health checks, notifications, authentication/2FA, and a REST API.
**Platforms/backends:** Linux x86_64, CPU only; upstream targets Proxmox VE hosts (Debian-based). Upstream publishes no release binary assets — only the source tarball with a checked-in AppImage — so the formula builds from the pinned `v1.2.9` source tree mirroring upstream's `AppImage/scripts/build_appimage.sh`: the Next.js dashboard is exported with Node (build-only), and the Flask/gevent/apprise backend runs on the brewed `python@3.13` with the pinned wheel closure extracted from the upstream AppImage (Flask 3.1.3, gevent 26.8.0, cryptography 50.0.2, Pillow 12.3.0, apprise 2.3.0, ...), installed with `uv pip install --only-binary :all:`. The upstream AppImage's bundled Debian `borg`/`ipmitool`/`sensors`/`upsc` tools are declared as brewed runtime dependencies instead (`borgbackup`, `ipmitool`, `lm-sensors`, `nut`).
**Options:** None.
**Commands:** `proxmenux` (default `menu`: interactive ProxMenux terminal menu, launched with `--offline` so the upstream in-menu self-updater never rewrites the keg); `proxmenux monitor` (Foreground ProxMenux Monitor web dashboard, `--tui` for the console TUI; the brew service runs `proxmenux monitor`); `--help`/`--version` are read-only.

```bash
proxmenux --version
proxmenux menu
brew services start heretek-ai/tap/proxmenux   # Monitor on http://127.0.0.1:18111/
cat "$(brew --prefix)/var/proxmenux/monitor-setup-code"   # first-visit setup code
```

The brew service binds `127.0.0.1:18111` (tap port registry; upstream hardcodes `'::':8008` in `flask_server.py` with no env knob, so the formula patches the gevent/Flask binds to `PROXMENUX_MONITOR_HOST`/`PROXMENUX_MONITOR_PORT`, defaulting to loopback 18111). The frontend is built with a small `api-config.ts` source patch so browser API/WebSocket calls use the page's actual port when not on a standard 80/443 reverse-proxy port (falling back to 18111). Front the loopback port with your own TLS reverse proxy for LAN/public access; the dashboard speaks plain HTTP with no TLS listener configured. Upstream's PVE webhook loopback listener stays on `127.0.0.1:8009`. Upstream hardcodes `/usr/local/share/proxmenux` plus `/var/log/proxmenux`, `/var/lib/proxmenux`, `/etc/proxmenux` and `/run/proxmenux*` as a combined code+state root; the formula rewrites those literals at build time to `PROXMENUX_HOME` (exported by the launcher; Python modules get `PROXMENUX_BASE` through a `sitecustomize.py` injection) so the read-only keg holds only code and mutable state lives under `$(brew --prefix)/var/proxmenux` (`PROXMENUX_VAR`/`PROXMENUX_HOME` override): `config.json`, SQLite databases (`monitor.db`, `health_monitor.db`, `audit.db`, ...), `changes/`, `etc/proxmenux/`, `logs/`, `run/`, and `home/.config/proxmenux-monitor/auth.json`. The launcher creates the state layout and symlinks immutable `scripts`/`lang`/`json`/`oci/engine`/`monitor-app` on every start and preserves existing mutable files across upgrades. On a fresh state directory the Monitor requires a one-time first-visit setup code; the launcher writes it once to `var/proxmenux/monitor-setup-code` (mode 0600) from `PROXMENUX_MONITOR_SETUP_CODE` when set or generates a random `XXXX-XXXX-XXXX` code there without printing it, persisting across restarts/upgrades. `proxmenux menu` runs upstream `menu` offline: the upstream menu self-update path (`install_proxmenux.sh` writing `/usr/local/bin/menu` and `/usr/local/share/proxmenux`) is not supported in the keg, so upgrade with `brew upgrade proxmenux`. Honest scope: ProxMenux's host-management features (PVE/apt updates, VM/LXC lifecycle, GPU passthrough, host backup/restore, cluster/network configuration, security hardening) require a real Proxmox VE host with root access to `/etc/pve`, `pvesh`, `qm`/`pct`, systemd and the host kernel; inside an unprivileged LXC or on non-Proxmox Linux only the Monitor dashboard and local menu parts work and many panels report the host/container state as unavailable. License: GPL-3.0. The standalone package (`proxmenux-1.2.9-linux-x86_64.tar.zst`) ships the same launcher and built trees with `relocate_proxmenux` rewriting `PROXMENUX_PYTHON` to `python3.13` on PATH, `PROXMENUX_VAR_DEFAULT` to `<package>/var/proxmenux`, and `PROXMENUX_EXTRA_PATH` to empty (host tools resolve from PATH); the host must provide CPython 3.13 and, for full hardware/backup features, `borgbackup`/`ipmitool`/`lm-sensors`/`nut` (the LXC installer installs the Debian packages). ELFs in `libexec/monitor-site-packages` (cp313 extension wheels such as Pillow/gevent/cryptography) are inventoried and `$ORIGIN`-rewritten by the standalone builder and scanned by the validator.

### redmine

**Upstream:** [redmine/redmine](https://github.com/redmine/redmine)
**Purpose:** Flexible project-management web application (issues, time tracking, wikis, forums, Gantt) — Ruby on Rails 8.1 application served by Puma.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes only a source tarball at redmine.org (no binary assets and no GitHub release assets; the GitHub repository is a tag mirror), so the formula bundles the pinned `7.0.4` tarball: a PostgreSQL `config/database.yml` is written before `bundle install` because Redmine's Gemfile scans it to select the `pg` adapter gem, `Gemfile.local` adds Puma (upstream ships it only in its test group), development/test groups are excluded, and Propshaft assets are precompiled with a throwaway build-only secret. Gems are vendored under `libexec/redmine-app/vendor/bundle` for the packaged keg-only `ruby@3.4` (the launcher refuses other Ruby minors); `libpq` is a runtime dependency for from-source `pg` builds (the precompiled linux gem bundles its own libpq).
**Options:** None.
**Commands:** `redmine` (service launcher: no command or `server` migrates then serves; `migrate` runs `rails db:migrate`; any other argument passes through to rails, e.g. `console`).

```bash
redmine --help
redmine --version
redmine migrate   # after editing var/redmine/config/database.yml
brew services start heretek-ai/tap/redmine
curl http://127.0.0.1:18052/login
```

PostgreSQL is required and external (upstream recommends PostgreSQL/MySQL for production and documents SQLite3 as not for production, so only the PostgreSQL adapter is packaged): create the database and user, then supply `DATABASE_URL` (the launcher exits naming it and creates no state without it; Rails merges it over the shipped placeholder `config/database.yml`) through the mode-600 `redmine.env` brew-services env file documented in the caveats (with the Linux warning that Homebrew serializes that file into the generated systemd unit mode 0644 — on multi-user hosts run `redmine` directly with the variable exported instead). The first migration creates the default `admin`/`admin` account — sign in and change it immediately. Persistent operator state lives under `var/redmine` (the launcher never writes into the keg): attachments in `files/` (`REDMINE_ATTACHMENTS_PATH`, read by the shipped `config/configuration.yml` via ERB, which also includes an optional indented operator fragment at `var/redmine/config/configuration.yml` for SMTP and other settings), and the per-install `SECRET_KEY_BASE` generated once at `var/redmine/secret_key_base` (mode 600) and reused across restarts/upgrades (an operator-supplied `SECRET_KEY_BASE` env value wins and is never written to disk). The brew service binds `127.0.0.1:18052` (`REDMINE_HOST`/`REDMINE_PORT`; upstream defaults to `0.0.0.0:3000`) — front it with your own TLS reverse proxy for non-loopback use. SCM helpers (`git`/`svn` for repository browsing) and ImageMagick/Ghostscript (thumbnails) are looked up by name on the service PATH and are not bundled. Plugins are not packaged (core application only), and there is intentionally no standalone `.tar.zst` package: the vendored gems are built for the Homebrew `ruby@3.4` ABI and the launcher's `var/` secret lifecycle is keg-shaped, which the standalone pipeline does not stage. See `brew info heretek-ai/tap/redmine` caveats for the full setup.


### rtorrent

**Upstream:** [rakshasa/rtorrent](https://github.com/rakshasa/rtorrent)
**Purpose:** Ncurses BitTorrent client (C++) built on the same-version rakshasa/libtorrent library, with SCGI XMLRPC support for external web front ends.
**Platforms/backends:** Linux + macOS, CPU only. The formula builds the `rtorrent` binary from the pinned `v0.16.29` release tarball (upstream publishes source tarballs, no binaries) with `autoreconf` + `./configure --with-xmlrpc-c`; the libtorrent half of the pair is the declared Homebrew core dependency `libtorrent-rakshasa` (same-version pairing), alongside `xmlrpc-c` (and the directly linked `libxml2`) at runtime. There is intentionally no standalone `.tar.zst` package: the binary links those core-bottled libraries, which the standalone pipeline does not stage.
**Options:** None.
**Commands:** `rtorrent` (interactive TUI; `-h` prints versioned help).

```bash
mkdir -p ~/.config/rtorrent
cp "$(brew --prefix)/share/rtorrent/rtorrent.rc" ~/.config/rtorrent/rtorrent.rc
rtorrent
```

rtorrent is an interactive ncurses client, not a daemon, so there is deliberately no `brew services` service and no entry in `scripts/port_registry.json`: a service has no terminal for the UI (run it in a terminal or tmux/screen instead), and its peer/DHT listen ports are torrent-stack settings chosen in rtorrent itself (`-p`, `network.listen.port.range.set`, `network.local_port.set`) for the operator to publish in their firewall. The packaged `share/rtorrent/rtorrent.rc` is upstream's annotated sample; the editable copy at `~/.config/rtorrent/rtorrent.rc` (or `$XDG_CONFIG_HOME/rtorrent/rtorrent.rc`, or `~/.rtorrent.rc`) persists across upgrades, and a `session.path` belongs to a single running instance. The ruTorrent and Flood web interfaces are external and not bundled: both talk to rtorrent over its SCGI XMLRPC socket (enable `network.scgi.open_port` or `network.scgi.open_local` in your rc, as shown commented in the sample) behind a web server you run yourself (ruTorrent additionally needs PHP); packaging those front ends is a separate step from this binary.

### rybbit

**Upstream:** [rybbit.com](https://rybbit.com) (source: [rybbit-io/rybbit](https://github.com/rybbit-io/rybbit))
**Purpose:** Privacy-friendly, self-hosted web analytics: a Fastify tracking/API backend plus a Next.js dashboard client, fronted by an embedded nginx that mirrors upstream's Caddy same-origin routing (`/api/*` and `/.well-known/*` to the backend, everything else to the client).
**Platforms/backends:** Linux, CPU only. Upstream publishes no release binaries (only Docker images), so the formula builds both services from the pinned `v2.10.0` source tarball mirroring the upstream Dockerfiles (pnpm frozen installs, `build:server`, `pnpm deploy --legacy --prod` for the backend tree, `build:client` Next standalone output staged with `.next/static` and `public/`; Puppeteer's Chromium download is skipped). The backend listen is patched at build time from upstream's hardcoded `0.0.0.0:3001` to the internal loopback port `127.0.0.1:18037` (upstream exposes no host/port knob), and the client bundle's build-time `NEXT_PUBLIC_BACKEND_URL` placeholder is rewritten to the runtime `BASE_URL` on first start, so set `BASE_URL` correctly before the first start.
**Options:** None. Ports and the frontend bind are environment-driven (see below).
**Commands:** `rybbit` (all components together; `backend`, `client` and `frontend` run a single component, `migrate` applies the PostgreSQL migrations).

```bash
rybbit --help
rybbit --version
brew services start heretek-ai/tap/rybbit
curl http://127.0.0.1:18035/api/health
```

The brew service binds the embedded nginx frontend on `127.0.0.1:18035` (`RYBBIT_HOST`/`RYBBIT_PORT`; upstream's Caddy fronts backend 3001 + client 3002), proxies `/api/*` and `/.well-known/*` to the internal backend on `127.0.0.1:18037` and everything else to the internal client on `127.0.0.1:18038` (`RYBBIT_CLIENT_PORT`; neither internal port is tap-facing, and the backend port is patched at build time and not configurable). Three datastores are required and external, exactly as upstream's compose stack wires them, and none is bundled: ClickHouse 26.3.x over HTTP (upstream pins `clickhouse/clickhouse-server:26.3.62.3`; there is no Linux ClickHouse formula in Homebrew core, and access management must be enabled for the connecting user so the backend can provision its least-privilege `rybbit_query` user at startup — without ClickHouse the backend exits before listening), PostgreSQL 17 (upstream pins `postgres:17.4`; create the database and user first), and Redis 8 with a password (upstream pins `redis:8.6.4-alpine`). Six environment variables are required before the backend can start (`BETTER_AUTH_SECRET`, `BASE_URL`, `CLICKHOUSE_HOST`, `CLICKHOUSE_PASSWORD`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `REDIS_PASSWORD` — hosts, ports and database names default to `127.0.0.1`/5432/6379 and the `analytics` databases when unset), supplied for the brew service through the mode-600 `rybbit.env` service env file documented in `brew info heretek-ai/tap/rybbit` caveats (Homebrew serializes that file into the generated systemd unit mode 0644 on Linux, so do not use the service with real secrets on a multi-user host). On stop, the launcher waits up to `RYBBIT_SHUTDOWN_GRACE_SECONDS` (default 15s) for children systemd signalled directly to finish draining before forwarding SIGTERM, and the service allows a 90s stop timeout; Homebrew's service DSL cannot set KillMode, so the caveats document an optional `KillMode=mixed` drop-in (with the grace set to 0) that signals only the launcher. Run `rybbit migrate` once before first use and again after upgrades that ship new migrations, in a shell with the `POSTGRES_*` variables exported (single-quoted; do not source the service env file): the server itself never migrates, and the migrate subcommand mirrors upstream's Docker entrypoint. For public use, front `127.0.0.1:18035` with your own TLS reverse proxy (TLS termination is not bundled) and set `BASE_URL` to the public `https://` URL; keep that proxy on the same host as a loopback peer, because the embedded nginx honours forwarded visitor addresses only from loopback proxies and rebuilds the outgoing `X-Real-IP`/`X-Forwarded-For` headers from the validated client address (a remote proxy's forwarded address is ignored, and client-supplied forwarding headers are stripped on a direct bind, while a client-supplied `CF-Connecting-IP` is stripped in every nginx location unconditionally so a forged value cannot set the visitor IP the backend resolver trusts (an edge-terminating proxy must convey the visitor address via the trusted loopback hop's `X-Forwarded-For`/`X-Real-IP` instead)). PDF export is the only feature needing Chromium: point `PUPPETEER_EXECUTABLE_PATH` at a system Chromium to enable it. The standalone package (`rybbit-2.10.0-linux-x86_64.tar.zst`) carries the same backend and client trees with the launcher relocated to PATH `node`/`nginx` (the host must provide Node 24.x — the launcher refuses other majors, matching the packaged native addons — and nginx, plus the three external datastores) and `<package>/var/rybbit` state; supply the required variables in the shell, run `./bin/rybbit migrate` once, then start it with `RYBBIT_HOST=127.0.0.1 RYBBIT_PORT=18035 ./bin/rybbit`.

### soularr

**Upstream:** [mrusse/soularr](https://github.com/mrusse/soularr)
**Purpose:** Lidarr companion that downloads wanted albums/artists through Soulseek via Slskd and tells Lidarr to import completed downloads (Python worker plus an unauthenticated Flask/Waitress WebUI for logs, config editing, and failed imports).
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships no binary release assets (Docker images and sources only), so the formula builds from the pinned `v1.2.3` source tarball: the dependency closure is installed as pinned CPython 3.12 wheels only (`uv pip install --target`, `--only-binary :all:`), with sdist-only pure-Python `music-tag` staged from a pinned resource. Lidarr and Slskd are external and not bundled; all three must share the Slskd download directory.
**Options:** None.
**Commands:** `soularr` (service launcher: WebUI plus a worker pass every `SCRIPT_INTERVAL` seconds, mirroring upstream's Docker `run.sh`), `soularr run` (one worker pass), `soularr webui` (WebUI only).

```bash
$EDITOR "$(brew --prefix)/var/soularr/config.ini"   # seeded sample; put both API keys here, chmod 600
brew services start heretek-ai/tap/soularr
curl http://127.0.0.1:18047/
```

The service binds the WebUI to `127.0.0.1:18047` (`SOULARR_HOST`/`SOULARR_PORT`, tap port registry; upstream's Docker default is `0.0.0.0:8265`) and runs the worker every `SCRIPT_INTERVAL` seconds (default 300; `WEBUI_ENABLED=false` runs the loop without the WebUI). The WebUI has **no authentication** and can read/write `config.ini` — which holds both the Lidarr and Slskd API keys — so keep the upstream bind on loopback even when fronting it with your own authenticated TLS reverse proxy (a non-loopback `SOULARR_HOST` lets clients reach the WebUI directly, bypassing the proxy), and never put API keys in the service env file (Homebrew serializes it into the generated unit). Configuration and worker state live under `$(brew --prefix)/var/soularr` (sample seeded on first install only, mode 0600); see `brew info heretek-ai/tap/soularr` caveats for the full config walkthrough. No standalone `.tar.zst` package is published yet (Python runtime relocation deferred); the Homebrew install is the supported path.

### sillytavern

**Upstream:** [SillyTavern/SillyTavern](https://github.com/SillyTavern/SillyTavern)
**Purpose:** LLM frontend for power users: a browser web UI and Node.js server for roleplay and chat against external LLM backends such as OpenRouter, Ollama, OpenAI, Anthropic, Google and others, with characters, worlds, chats, presets, themes, extensions and secrets stored as local files.
**Platforms/backends:** Linux only (Homebrew keg and ProxmoxVE LXC standalone package), CPU only; no GPU or local model runtime is bundled. Upstream ships source (package.json engines Node >= 20; the dependency tree is pure JS/WASM with no native `.node` addons) and a Docker image (`Dockerfile`: `npm ci --omit=dev --ignore-scripts`, then `node ./docker/build-lib.js`); this formula mirrors that build from the pinned `1.19.1` source tarball on the Homebrew `node@24` runtime, and the launcher enforces major 24. No database is required — data, backups and global extensions live under `var/sillytavern` (`SILLYTAVERN_VAR`); upstream's writable backups/global-extension paths are patched to honour it.
**Options:** None.
**Commands:** `sillytavern` (`--help`/`--version` are read-only; otherwise runs the server launcher; extra args pass through to upstream `server.js`).

```bash
sillytavern --help
sillytavern --version
brew services start heretek-ai/tap/sillytavern
# read the generated basic-auth password from the seeded mode-600 config:
grep -E '^  (username|password):' "$(brew --prefix)/var/sillytavern/config.yaml"
pass="$(sed -n 's/^  password: "\([0-9a-f]*\)"$/\1/p' "$(brew --prefix)/var/sillytavern/config.yaml")"
printf 'user = "admin:%s"\n' "$pass" | curl -sS -K - http://127.0.0.1:18134/version
```

The brew service binds `127.0.0.1:18134` (tap port registry; upstream's Docker default is all interfaces on port 8000 with `basicAuthMode: false`). On first run the launcher seeds `var/sillytavern/config.yaml` (mode 600) from `share/sillytavern/config.yaml` (the pristine upstream default remains at `share/sillytavern/default-config.yaml`) with `listen: true` and `listenAddress.ipv4: 127.0.0.1` — upstream enables its basic-auth middleware only while `listen` is true — `basicAuthMode: true`, username `admin`, a generated 64-hex password, and `browserLaunch.enabled: false`; existing configs are never overwritten, so operator edits and the generated password persist across upgrades. Edit the YAML and restart (`brew services restart sillytavern`) to change the port/bind, credentials, whitelist/hostWhitelist, TLS or backend settings; deleting the file seeds a fresh password next start. Data defaults to `var/sillytavern/data` (`SILLYTAVERN_DATA`), with `backups/` and `extensions/third-party/` beside it (`SILLYTAVERN_VAR`); these live outside the versioned app tree, so upgrades do not orphan them. LLM backends and API keys are external and configured in the web UI; no model, provider key, database or external service is bundled. Optional extension model downloads (Hugging Face/ONNX) need outbound HTTPS and can be disabled in config when offline. The server speaks plain HTTP with no TLS listener enabled (`ssl.enabled: false`): `127.0.0.1:18134` is for local/private use, and any LAN or public deployment needs your own TLS reverse proxy (plus matching whitelist/proxy settings) rather than exposing the port raw. Licence AGPL-3.0-only: as network-facing AGPL software, serving it to others carries source-availability obligations. The standalone package (`sillytavern-1.19.1-linux-x86_64.tar.zst`) carries the same launcher and pure-JS app tree with `SILLYTAVERN_NODE` relocated to PATH `node` (the host must provide Node 24.x; the launcher refuses other majors), the app/sample paths derived package-relative and the default var tree at `<package>/var/sillytavern`; `SILLYTAVERN_VAR`/`SILLYTAVERN_CONFIG`/`SILLYTAVERN_DATA` override it, and there is no Homebrew `post_install` there (the launcher creates the config/data/backups/extensions tree itself on first start).

### stremio-service

**Upstream:** [Stremio/server-docker](https://github.com/Stremio/server-docker) (the `stremio/server` Docker image publisher for upstream's `server.js` streaming server)
**Purpose:** Stremio streaming server (EngineFS): the backend Stremio desktop, mobile and web clients stream and transcode through (torrent/HLS streaming, subtitles, local addons). It is not a player UI; point a client at it as its streaming server.
**Platforms/backends:** Linux + macOS, CPU. Upstream publishes no source tarball for a given bundle, so the formula installs the pinned prebuilt `server.js` v4.23.0 from dl.strem.io (the same bundle the Docker image runs via `node server.js`) and runs it under the brew `node`; the brewed `ffmpeg` supplies `FFMPEG_BIN`/`FFPROBE_BIN` for transcoding.
**Options:** None.
**Commands:** `stremio-service` (any extra arguments pass through to upstream `server.js`).

```bash
brew services start stremio-service
curl -sI http://127.0.0.1:18049/ | head -1   # 307 to the web UI
```

The brew service binds `127.0.0.1:18049` only. Upstream exposes no host/port knob (HTTP hardcodes all-interfaces 11470, HTTPS 12470, and bind conflicts silently retry 11471-11474 then a random port), so install patches the pinned bundle: an explicit loopback listen host, fail-fast on port conflict, and every remaining 11470 default renumbered to the tap port 18049; the launcher also disables the upstream HTTPS listener via `NO_HTTPS_SERVER=1`. State (`server-settings.json`, `stremio-cache/`, `downloads/`) lives under `$(brew --prefix)/var/stremio-service` (`APP_PATH`). Front the service with a TLS reverse proxy before exposing it to LAN devices or the internet — and require that proxy (or its private network) to enforce access control compatible with your clients, since TLS alone does not restrict use: an unauthenticated `POST /settings` can change and persist server settings. The server itself must stay loopback-only.


### stump

**Upstream:** [stumpapp/stump](https://github.com/stumpapp/stump)
**Purpose:** Comics, manga and digital book server (Rust/Axum + React) with OPDS v1.2/v2, EPUB/PDF/CBZ/CBR readers, multi-user accounts, Kobo/KoReader sync and OIDC.
**Platforms/backends:** Linux + macOS (Intel and ARM), CPU only. Upstream publishes per-platform binary release bundles for `v0.1.16` (the `stump_server` binary plus the `client` web bundle), so the formula installs the pinned release binary instead of a Cargo source build (the workspace pins Rust 1.97.1 and a source build would also need the Yarn frontend build). No external database is required: SQLite lives in the config directory.
**Options:** None.
**Commands:** `stump_server` (no subcommand starts the server; `account`, `library` and `system` subcommands manage accounts, libraries and the journal mode).

```bash
stump_server --version
brew services start heretek-ai/tap/stump
curl http://127.0.0.1:18027/
```

The service binds `127.0.0.1:18027` via `STUMP_IP`/`STUMP_PORT` in its environment (environment overrides `Stump.toml`; upstream defaults to `0.0.0.0:10801`), with `STUMP_CONFIG_DIR` at `$(brew --prefix)/var/stump` and `STUMP_CLIENT_DIR` at the packaged `share/stump/client`; it logs to `$(brew --prefix)/var/log/stump.log`. First start creates `Stump.toml` and `stump.db` in the config directory, and the first registered account becomes the server owner, so register it immediately on the loopback bind and front the service with a TLS reverse proxy for non-loopback use. PDFium is not bundled (only upstream's Docker image ships it); set `PDFIUM_PATH=/path/to/libpdfium.so` (or `pdfium_path` in `Stump.toml`) for PDF rendering/metadata, otherwise opening PDFs fails with `PdfConfigurationError`. The standalone package (`stump-0.1.16-linux-x86_64.tar.zst`) ships the same binary with a `$ORIGIN/../lib` RPATH for root consumption inside LXCs: run it with a writable `STUMP_CONFIG_DIR`, `STUMP_CLIENT_DIR=<package>/share/stump/client` and the loopback bind variables set, with the host loader path resolving `libstdc++.so.6`/`libgcc_s.so.1`/`libm.so.6`/`libc.so.6`.

### surfsense

**Upstream:** [MODSetter/SurfSense](https://github.com/MODSetter/SurfSense)
**Purpose:** Local-first, single-user AI research assistant for your own documents (NotebookLM alternative): source ingestion (PDF, Office, Markdown, books, recordings), cited chat, Studio artifacts, local model runtimes and plugin agent tools.
**Platforms/backends:** Linux x86_64, CPU/Vulkan; no CUDA or ROCm. Upstream v2.4.0's server is the headless entry of its desktop stack (`docker/surfsense/Dockerfile`, SQLite + local files, no PostgreSQL/Redis/legacy multi-container stack). The formula repacks the headless resources from the pinned official v2.4.0 Linux `SurfSense.deb` release -- the frozen Python backend, built Vite SPA, bundled embedding/Docling/Silero/Kokoro models and CPU/Vulkan llama.cpp, sd.cpp, audio.cpp and opencode runtimes -- and runs the upstream headless Node supervisor and access service from the pinned source tarball under `node@24`; Electron/GTK are not included. The release is large (about 1.1 GB compressed / 2.3 GB installed).
**Options:** None.
**Commands:** `surfsense` (service launcher supervising the headless API, workers, bundled model runtimes and Caddy), `surfsense --help`, `surfsense --version`.

```bash
surfsense --help
surfsense --version
brew services start heretek-ai/tap/surfsense
curl http://127.0.0.1:18142/api/health
```

State lives under `$(brew --prefix)/var/surfsense/data` (SQLite `surfsense.db`/`huey.db`, workspaces, models chosen later and the per-install secret); no external database is required. The brew service binds `127.0.0.1:18142` (`SURFSENSE_HOST`/`SURFSENSE_PORT`; upstream's Docker default publishes port 4929 behind Caddy on :80) and logs to `$(brew --prefix)/var/log/surfsense.log`. It speaks plain HTTP through the brewed `caddy` (2.6+): front the loopback listener with your own TLS reverse proxy for LAN or public use. Upstream's internal-TLS/public-domain modes bind privileged ports 80/443 and are rejected by the unprivileged launcher; leave `SURFSENSE_TLS`/`SURFSENSE_DOMAIN` unset. The launcher renders its runtime Caddy configuration under `var/surfsense/run/caddy` on each start from the packaged templates. There are no default credentials: the first browser visit creates the single application password (scrypt hash in `data/access.json`, mode 600), or preset `SURFSENSE_PASSWORD`. Supply secrets and operator settings in the private mode-0600 env file named by `SURFSENSE_ENV_FILE` (the brew service uses `$(brew --prefix)/var/surfsense.env`; the launcher parses `KEY=value` lines without sourcing and refuses group/world-accessible files): generate `SURFSENSE_LOCAL_SECRET` once (it encrypts stored provider keys and must be preserved), plus optional `SURFSENSE_PASSWORD`, `SURFSENSE_ALLOWED_HOSTS`, `SURFSENSE_HOST`/`SURFSENSE_PORT`. Never put those values in Homebrew's per-service env file, which is merged into the generated unit mode 0644. `SURFSENSE_AUTH=none` disables the app password and is safe only behind your own authentication/VPN with `SURFSENSE_ALLOWED_HOSTS` set. Formula runtime dependencies include Node 24, Caddy, OpenSSL 3 and the Vulkan loader; the model runtimes and frozen backend also need the system `libgomp.so.1` (for example Debian `libgomp1`). Optional Office conversions download LibreOffice on first use and need its host libraries (see caveats for the Debian names). The standalone package (`surfsense-2.4.0-linux-x86_64.tar.zst`) ships the same launcher, frozen backend, bundled models and runtimes with `$ORIGIN` RPATH rewrites for root consumption inside LXCs: it resolves `node`/`caddy` from PATH (Node 24.x enforced), defaults its var tree to `<package>/var/surfsense` (`SURFSENSE_VAR` should be pinned to a stable path outside the versioned package in production), and the host must provide `libgomp1`, `libssl3`/`libcrypto3` and `libvulkan1`.

### taggarr

**Upstream:** [BassHous3/taggarr](https://github.com/BassHous3/taggarr)
**Purpose:** Scan a TV media library, classify every show by dubbed audio language (dub / semi-dub / wrong-dub / original), write `taggarr.json` plus Kodi/Emby-standard `.nfo` tags, and apply the same tags to Sonarr via its API.
**Platforms/backends:** Linux + macOS, CPU only. The formula installs the pinned stable `0.4.23` source tarball (one Python daemon, vendored `main.py`), installs upstream's pinned Python requirements as wheels for the brewed `python@3.12`, and removes the wheel-bundled `libmediainfo` in favour of the brewed `libmediainfo` runtime dependency, which the launcher puts on the loader path for `pymediainfo`.
**Options:** None.
**Commands:** `taggarr` (periodic service scan by default; one-shot scans with `--dry-run`/`--quick`/`--write-mode` when `START_RUNNING=false`).

```bash
brew install heretek-ai/tap/taggarr
brew services start taggarr
SONARR_API_KEY='<your Sonarr API key>' \
SONARR_URL=http://sonarr:8989 \
ROOT_TV_PATH=/path/to/your/TV START_RUNNING=false taggarr --dry-run
```

Three environment variables are required before the service can start (`SONARR_API_KEY`, `SONARR_URL`, `ROOT_TV_PATH`); supply them through the per-service env file documented in `brew info heretek-ai/tap/taggarr` caveats, never in the formula. Direct one-shot execution does not read that env file, so export `SONARR_API_KEY`, `SONARR_URL` and `ROOT_TV_PATH` in your shell first (or prefix the command as shown above). The stable daemon binds no network socket — tap port `18042` is reserved only, held for a stabilized upstream web UI — so there is no endpoint to visit; it logs under `$(brew --prefix)/var/log/taggarr` (the launcher defaults `LOG_PATH` there when unset). Follow the caveats for the first run: dry run first (`DRY_RUN=true`), inspect `taggarr.json`, then make the first real scan with `WRITE_MODE=1` before restoring normal mode, because the dry run's saved season mtimes would otherwise make the next normal scan skip unchanged shows without applying tags. Upstream's beta UI release `0.6.1b` is intentionally not packaged (it binds `0.0.0.0` with no host knob, so it cannot be restricted to loopback). No standalone `.tar.zst` package is published for taggarr yet; the Homebrew install is the supported path.

### timetracker

**Upstream:** [DRYTRIX/TimeTracker](https://github.com/DRYTRIX/TimeTracker)
**Purpose:** Self-hosted time tracking, invoicing and Peppol e-invoicing web application (Flask + Socket.IO, timers, projects/clients, PDF invoices, OIDC/SAML/LDAP SSO) for freelancers and teams.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships a Docker Compose stack (app + PostgreSQL 16, optional Redis/Ollama/Peppol bridge) and desktop/mobile clients; the formula installs the web app alone from the pinned `v5.24.0` source tarball, mirroring the upstream Dockerfile stages (npm frontend build, then the pinned Python closure installed wheels-only with uv into a keg venv for `python@3.13`, plus precompiled translations). The one excluded pin is `psycogreen` (no wheel exists; upstream treats its absence as a warning and only loses a gevent psycopg2 socket patch on PostgreSQL).
**Options:** None.
**Commands:** `timetracker` (launcher; runs upstream's migrations and seeding, then execs gunicorn).

```bash
brew services start heretek-ai/tap/timetracker
curl http://127.0.0.1:18060/_ready
```

The service binds `127.0.0.1:18060`: the launcher execs the packaged upstream `docker/start-fixed.py` with its `0.0.0.0` gunicorn bind patched to loopback and `PORT=18060` (upstream Docker default `0.0.0.0:8080`). `SECRET_KEY` (32+ characters) is required before first start and is supplied through the mode-600 `timetracker.env` service env file documented in `brew info heretek-ai/tap/timetracker` caveats (never committed to the formula); the launcher refuses to start without it. By default the database is SQLite at `$(brew --prefix)/var/timetracker/timetracker.db` with uploads/backups under `var/timetracker/uploads` (upstream's documented local-test path, suitable for a single-operator install); point `DATABASE_URL` at an external PostgreSQL in the same env file before first start for production data — switching later starts a fresh empty database. For the Linux brew-services workflow, Homebrew writes env-file values verbatim into the systemd unit's `Environment=` lines and systemd expands percent specifiers, so any percent-encoded character in the PostgreSQL password must be doubled (`%%40` for `@`) in `timetracker.env`; use ordinary single-`%` encoding for direct shell launches (and macOS launchd). Alembic migrations run automatically on every start. PostgreSQL installations that use in-app backup and restore also need compatible `pg_dump` and `pg_restore` client tools (for example from `postgresql@16` or `libpq`) installed and exposed on the service PATH; SQLite installs do not need them. Invoice PDFs use WeasyPrint against the declared `pango`/`cairo`/`gdk-pixbuf` kegs, receipt OCR uses the `tesseract` binary, and SAML uses the packaged `libxmlsec1` path (the launcher prepends those lib dirs to the loader path). Front the loopback bind with your own TLS reverse proxy for non-loopback use; because the launcher defaults `SESSION_COOKIE_SECURE=false`, `WTF_CSRF_SSL_STRICT=false` and `PREFERRED_URL_SCHEME=http` for plain-HTTP loopback, set `SESSION_COOKIE_SECURE=true`, `WTF_CSRF_SSL_STRICT=true` and `PREFERRED_URL_SCHEME=https` in the `timetracker.env` service environment file for a proxied HTTPS deployment. No standalone `.tar.zst` package is published yet: the keg venv is bound to the Homebrew prefix (see the caveats relocate note).

### timetracker

**Upstream:** [DRYTRIX/TimeTracker](https://github.com/DRYTRIX/TimeTracker)
**Purpose:** Self-hosted time tracking, invoicing and Peppol e-invoicing web application (Flask + Socket.IO, timers, projects/clients, PDF invoices, OIDC/SAML/LDAP SSO) for freelancers and teams.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships a Docker Compose stack (app + PostgreSQL 16, optional Redis/Ollama/Peppol bridge) and desktop/mobile clients; the formula installs the web app alone from the pinned `v5.24.0` source tarball, mirroring the upstream Dockerfile stages (npm frontend build, then the pinned Python closure installed wheels-only with uv into a keg venv for `python@3.13`, plus precompiled translations). The one excluded pin is `psycogreen` (no wheel exists; upstream treats its absence as a warning and only loses a gevent psycopg2 socket patch on PostgreSQL).
**Options:** None.
**Commands:** `timetracker` (launcher; runs upstream's migrations and seeding, then execs gunicorn).

```bash
brew services start heretek-ai/tap/timetracker
curl http://127.0.0.1:18060/_ready
```

The service binds `127.0.0.1:18060`: the launcher execs the packaged upstream `docker/start-fixed.py` with its `0.0.0.0` gunicorn bind patched to loopback and `PORT=18060` (upstream Docker default `0.0.0.0:8080`). `SECRET_KEY` (32+ characters) is required before first start and is supplied through the mode-600 `timetracker.env` service env file documented in `brew info heretek-ai/tap/timetracker` caveats (never committed to the formula); the launcher refuses to start without it. By default the database is SQLite at `$(brew --prefix)/var/timetracker/timetracker.db` with uploads/backups under `var/timetracker/uploads` (upstream's documented local-test path, suitable for a single-operator install); point `DATABASE_URL` at an external PostgreSQL in the same env file before first start for production data — switching later starts a fresh empty database. For the Linux brew-services workflow, Homebrew writes env-file values verbatim into the systemd unit's `Environment=` lines and systemd expands percent specifiers, so any percent-encoded character in the PostgreSQL password must be doubled (`%%40` for `@`) in `timetracker.env`; use ordinary single-`%` encoding for direct shell launches (and macOS launchd). Alembic migrations run automatically on every start. PostgreSQL installations that use in-app backup and restore also need compatible `pg_dump` and `pg_restore` client tools (for example from `postgresql@16` or `libpq`) installed and exposed on the service PATH; SQLite installs do not need them. Invoice PDFs use WeasyPrint against the declared `pango`/`cairo`/`gdk-pixbuf` kegs, receipt OCR uses the `tesseract` binary, and SAML uses the packaged `libxmlsec1` path (the launcher prepends those lib dirs to the loader path). Front the loopback bind with your own TLS reverse proxy for non-loopback use; because the launcher defaults `SESSION_COOKIE_SECURE=false`, `WTF_CSRF_SSL_STRICT=false` and `PREFERRED_URL_SCHEME=http` for plain-HTTP loopback, set `SESSION_COOKIE_SECURE=true`, `WTF_CSRF_SSL_STRICT=true` and `PREFERRED_URL_SCHEME=https` in the `timetracker.env` service environment file for a proxied HTTPS deployment. No standalone `.tar.zst` package is published yet: the keg venv is bound to the Homebrew prefix (see the caveats relocate note).

### timetracker

**Upstream:** [DRYTRIX/TimeTracker](https://github.com/DRYTRIX/TimeTracker)
**Purpose:** Self-hosted time tracking, invoicing and Peppol e-invoicing web application (Flask + Socket.IO, timers, projects/clients, PDF invoices, OIDC/SAML/LDAP SSO) for freelancers and teams.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships a Docker Compose stack (app + PostgreSQL 16, optional Redis/Ollama/Peppol bridge) and desktop/mobile clients; the formula installs the web app alone from the pinned `v5.24.0` source tarball, mirroring the upstream Dockerfile stages (npm frontend build, then the pinned Python closure installed wheels-only with uv into a keg venv for `python@3.13`, plus precompiled translations). The one excluded pin is `psycogreen` (no wheel exists; upstream treats its absence as a warning and only loses a gevent psycopg2 socket patch on PostgreSQL).
**Options:** None.
**Commands:** `timetracker` (launcher; runs upstream's migrations and seeding, then execs gunicorn).

```bash
brew services start heretek-ai/tap/timetracker
curl http://127.0.0.1:18060/_ready
```

The service binds `127.0.0.1:18060`: the launcher execs the packaged upstream `docker/start-fixed.py` with its `0.0.0.0` gunicorn bind patched to loopback and `PORT=18060` (upstream Docker default `0.0.0.0:8080`). `SECRET_KEY` (32+ characters) is required before first start and is supplied through the mode-600 `timetracker.env` service env file documented in `brew info heretek-ai/tap/timetracker` caveats (never committed to the formula); the launcher refuses to start without it. By default the database is SQLite at `$(brew --prefix)/var/timetracker/timetracker.db` with uploads/backups under `var/timetracker/uploads` (upstream's documented local-test path, suitable for a single-operator install); point `DATABASE_URL` at an external PostgreSQL in the same env file before first start for production data — switching later starts a fresh empty database. Alembic migrations run automatically on every start. PostgreSQL installations that use in-app backup and restore also need compatible `pg_dump` and `pg_restore` client tools (for example from `postgresql@16` or `libpq`) installed and exposed on the service PATH; SQLite installs do not need them. Invoice PDFs use WeasyPrint against the declared `pango`/`cairo`/`gdk-pixbuf` kegs, receipt OCR uses the `tesseract` binary, and SAML uses the packaged `libxmlsec1` path (the launcher prepends those lib dirs to the loader path). Front the loopback bind with your own TLS reverse proxy for non-loopback use; because the launcher defaults `SESSION_COOKIE_SECURE=false`, `WTF_CSRF_SSL_STRICT=false` and `PREFERRED_URL_SCHEME=http` for plain-HTTP loopback, set `SESSION_COOKIE_SECURE=true`, `WTF_CSRF_SSL_STRICT=true` and `PREFERRED_URL_SCHEME=https` in the `timetracker.env` service environment file for a proxied HTTPS deployment. No standalone `.tar.zst` package is published yet: the keg venv is bound to the Homebrew prefix (see the caveats relocate note).

### vaultls

**Upstream:** [7ritn/VaulTLS](https://github.com/7ritn/VaulTLS)
**Purpose:** Self-hosted web app for managing mTLS (and SSH) certificates: Vue web UI + Rust/Rocket API issuing TLS client/server and SSH certificates from a central CA, with CRL/KRL revocation, OIDC or password login, expiry mail, and an ACME CA mode.
**Platforms/backends:** Linux, CPU only. Upstream ships only a container image (nginx frontend + Rust backend + tini); the formula mirrors its two build stages from the pinned `v1.4.1` source tarball (Node 26 `npm ci` + `npm run build` for the frontend — with the LoginView logo reference rewritten from the container-only `/app/assets/logo.png` layout to a shipped public `/logo.png` — and `cargo install --locked --path backend` for the backend, crates prefetched in the fetch phase; OpenSSL 3 is a runtime dependency for the `openssl` crate) and supervises both processes from one launcher.
**Options:** None.
**Commands:** `vaultls` (service launcher: nginx frontend + backend together), `vaultls backend` (API only, internal port 3737), `vaultls frontend` (nginx UI only, proxies `/api/` to the backend); the Rust backend binary itself is `libexec/vaultls-backend`.

```bash
# Provision the required Rocket secret at /run/secrets/VAULTLS_API_SECRET
# (mode 0600, readable by the user running the brew service), e.g. via
# systemd-tmpfiles or your LXC setup; never in the brew-services env file.
# The value comes from: openssl rand -base64 32
brew services start heretek-ai/tap/vaultls
curl http://127.0.0.1:18063/api/server/version
```

The brew service binds the nginx frontend to `127.0.0.1:18063` (`VAULTLS_HOST`/`VAULTLS_PORT`); nginx proxies `/api/` to the backend, which listens only on the internal loopback port `127.0.0.1:3737` (upstream-hardcoded `API_PORT` with no environment knob — `ROCKET_PORT` does not override it; the launcher pins `ROCKET_ADDRESS=127.0.0.1`), and serves the CRL directory under `/crl/` on the same tap port (upstream's container exposes CRLs on a separate public port 2277). `VAULTLS_API_SECRET` is required before the service can stay up (256-bit base64, `openssl rand -base64 32`); provision it at `/run/secrets/VAULTLS_API_SECRET` (or export it for a direct shell launch), never in the brew-services env file — Homebrew serializes that file into the generated systemd unit mode 0644 — and never baked into the formula. `VAULTLS_INSECURE=true` is set by default so login cookies work over plain loopback HTTP — set it to `false` in the service env file behind a TLS reverse proxy and front the loopback port with that proxy for any non-loopback use. State (`database.db3`, `settings.json`, `ca/`, `crl/`, `krl/`) lives under `$(brew --prefix)/var/vaultls` (mode 0700; the backend resolves those paths relative to its working directory, as in the container) because `settings.json` can hold OIDC/mail secrets saved in the web UI. Note `/api/server/version` reports `v1.4.0` at this tag (upstream's `Cargo.toml` version was not bumped for the v1.4.1 dependency-security respin); `vaultls --version` is the formula version.

### gamehub-backlog

**Upstream:** [goncalojbsousa/gamehub-backlog](https://github.com/goncalojbsousa/gamehub-backlog)
**Purpose:** Game backlog tracker (Next.js 15 + Prisma): track, rate and review a video game library with IGDB catalogue data, OAuth/email sign-in, and a PostgreSQL backend.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no tags or releases, so the formula builds the pinned commit tarball with Next standalone output enabled at build time and stages the standalone server tree plus the bundled Prisma CLI for operator migrations.
**Options:** None.
**Commands:** `gamehub-backlog` (service launcher).

```bash
brew install heretek-ai/tap/gamehub-backlog
brew services start gamehub-backlog
curl http://127.0.0.1:18048/
```

PostgreSQL is external and not bundled: provision it yourself, create the database and user, and apply the pinned schema once with the keg-local `migrate deploy` command documented in `brew info heretek-ai/tap/gamehub-backlog` caveats (idempotent; re-run after upgrades). Two variables are required before the service can start (`DATABASE_URL`, `AUTH_SECRET`) plus at least one complete sign-in provider set (Steam `NEXTAUTH_STEAM_SECRET`, Google `AUTH_GOOGLE_ID`/`AUTH_GOOGLE_SECRET`, Discord `AUTH_DISCORD_ID`/`AUTH_DISCORD_SECRET`, or email `EMAIL_SERVER_HOST`/`EMAIL_SERVER_USER`/`EMAIL_SERVER_PASSWORD`); supply them through the private mode-600 `$(brew --prefix)/var/gamehub-backlog/gamehub-backlog.env` runtime file the launcher reads itself on every start under both launchd and systemd (documented in the caveats), never through Homebrew's per-service env file (Homebrew serializes those values into the generated plist/systemd unit mode 0644) and never in the formula. Game catalogue data comes entirely from the IGDB API, so set `IGDB_CLIENT`/`IGDB_CLIENT_SECRET` or search and game pages cannot load data (`IGDB_API_URL` defaults to `https://api.igdb.com/` when unset). The brew service binds `127.0.0.1:18048` (upstream's `next start` default is all interfaces on 3000); set `NEXTAUTH_URL` in the private runtime env file to the public URL when fronting the loopback port with your own TLS reverse proxy.

### tryton

**Upstream:** [tryton/trytond](https://code.tryton.org/tryton) (trytond 8.2.5, GPL-3.0-or-later)
**Purpose:** Modular ERP server: the `trytond` application platform (JSON-RPC/REST API, task queue, cron) plus the full official 8.2 business-module set (party, product, company, sale, purchase, stock, account, production, project, ...) and the Sao web client it serves itself.
**Platforms/backends:** Linux x86_64, CPU only. Upstream's `trytond` distribution ships only the `ir`/`res` builtin modules; each business module is a separate series-locked PyPI distribution discovered via entry points. The formula therefore installs the pinned 8.2.5 server wheel and all 221 other official `trytond-*` 8.2.x distributions on PyPI (222 series projects; only `trytond-account-statement-ofx` is excluded because its `ofxparse` dependency publishes no wheel), with the full transitive closure frozen in the formula (upstream publishes no lockfile): `uv pip install --target` with `--only-binary :all:` for CPython 3.13, mirroring upstream's `tryton/tryton` Docker image scope. The Sao web client is the pinned 8.2.4 tarball with `node_modules` populated at build time (the release tarball ships none) and served from `share/tryton/sao` through `[web] root`; the GTK desktop client is a separate GUI application and is not bundled.
**Commands:** `trytond` (server), `trytond-admin` (database/module administration), `trytond-cron`, `trytond-worker`, `trytond-console`, `trytond-stat` (all dispatch through one launcher to the matching `trytond.cli` entry point).

```bash
trytond --version
brew services start heretek-ai/tap/tryton
curl http://127.0.0.1:18062/
```

PostgreSQL is required for the production path and is not bundled (external-database precedent: pgbackweb/lemmy/cal-com): create the role/database (UTF-8, table-creation rights), set `[database] uri` in the editable `etc/trytond/trytond.conf` (seeded mode 0600 from the pristine `share/tryton/trytond.conf` sample, preserved across upgrades), initialise with `trytond-admin --all` (activates only `ir`/`res`) plus `-u sale purchase stock account production project --activate-dependencies` for business modules (any bundled module activates the same way; activation lives in the database), supplying the admin password via a 0600 `TRYTONPASSFILE` as documented in `brew info heretek-ai/tap/tryton` caveats. Upstream's SQLite backend remains available by editing the same config (`uri = sqlite://`, empty file created under `var/trytond/db` first). The brew service binds `127.0.0.1:18062` (`[web] listen`; upstream default `localhost:8000`) and logs to `$(brew --prefix)/var/log/trytond.log`; open `http://127.0.0.1:18062/` and log in to Sao as the `admin` user created during initialisation. Front LAN/public use with your own TLS reverse proxy. `trytond-cron`/`trytond-worker` are not registered as brew services (run them manually or under your own supervisor if you enable queued work). The pure-Python `psycopg` loads the brewed `libpq` library, which the launcher puts on `LD_LIBRARY_PATH` (the auditwheel `psycopg[binary]` vendored libpq is deliberately not used: Homebrew linkage cannot resolve its hashed sonames). No standalone package is published for this formula yet (bottle only, kanidm/yac-reader-library precedent): a relocatable package would still need a host CPython 3.13 and libpq, and that relocation is deferred to the ProxmoxVE step.

### thirteen-footladder

**Upstream:** [wasi-master/13ft](https://github.com/wasi-master/13ft)
**Purpose:** Self-hosted 13ft-style article-fetch service ("My own custom 12ft.io replacement"): a small Flask/gunicorn web UI and arbitrary-URL proxy that fetches a supplied URL with a Googlebot User-Agent, rewrites the page, strips paywall/anti-embedding scripts, and falls back to Freedium, archive.org and archive.today copies when the site refuses the request. The Homebrew formula/package is named `thirteen-footladder` because Homebrew formula class names cannot begin with a digit; the ProxmoxVE script keeps the issue slug `13-footladder`.
**Platforms/backends:** Linux, CPU only. Upstream publishes no binary release assets (only source, a bare `portable.py` release asset, and Docker images), so the formula builds from the pinned `v0.5.0` source tarball and installs the pinned `requirements.txt` closure as CPython 3.13 wheels (`uv pip install --only-binary :all:`; upstream Dockerfile pin) under `libexec/site-packages`. The launcher runs upstream's production gunicorn invocation (`portable:app`, one worker) bound to loopback instead of upstream's `0.0.0.0:5000`.
**Options:** None.
**Commands:** `thirteen-footladder` (service launcher; `--help`/`--version` are read-only).

```bash
thirteen-footladder --version
brew services start heretek-ai/tap/thirteen-footladder
curl http://127.0.0.1:18156/
```

The brew service binds `127.0.0.1:18156` (`THIRTEEN_FOOTLADDER_HOST`/`THIRTEEN_FOOTLADDER_PORT` in the service environment; upstream Docker default is `0.0.0.0:5000`). `LOCALE` selects one of the packaged UI locales (`app/locales/*.json`: `en`, `de`, `es`, `eu`, `fr`, `it`, `ja`, `ko`, `pt`, `ru`, `zh`; default `en`). There is no database, account system, or API key; jobs and the page cache are in-memory only, and `var/thirteen-footladder` plus `var/log/thirteen-footladder.log` hold the runtime tree/logs. Upstream's `app/gunicorn.conf.py` hardcodes `0.0.0.0:$PORT` and is not staged; the launcher sets the bind explicitly with one gunicorn worker because the in-memory job map is per-process. The standalone package (`thirteen-footladder-0.5.0-linux-x86_64.tar.zst`) ships the same launcher, app sources/locales/logo, and wheel closure with `$ORIGIN` RPATHs on the charset_normalizer/markupsafe extension wheels; standalone relocation rewrites the baked Python path to `python3.13` from PATH (the host must provide CPython 3.13) and defaults the var tree to `<package>/var/thirteen-footladder`.

**Purpose, licence, and terms (read before running):** the upstream code is MIT licensed, but that licence covers only the 13ft code — fetched article HTML remains the publishers' copyrighted content, and impersonating Googlebot/stripping paywalls or using archive/Freedium fallbacks may violate publishers' terms of service. This package distributes upstream's open-source program without granting rights to third-party content and is not legal advice. **Security:** it is an unauthenticated arbitrary-URL fetcher and re-serves fetched publisher pages from its own origin; any client that can reach the port can make the host fetch URLs server-side (including internal/private addresses), so keep it on loopback and never expose it as an open proxy. If LAN/public access is needed, put your own TLS reverse proxy with authentication in front and restrict the port with a host firewall.

### vert

**Upstream:** [VERT-sh/VERT](https://github.com/VERT-sh/VERT)
**Purpose:** Browser-based file converter (VERT): convert images, audio, documents, and supported video in the browser, with over 250 supported formats, conversion settings, a PWA interface, and optional server-side video conversion through a vertd daemon.
**Platforms/backends:** Linux + macOS, CPU only. Upstream publishes no tags or releases (only the Docker image `ghcr.io/vert-sh/vert`), so the formula builds the pinned main commit tarball (`0.0.1.20261126202441-git5f014fb`, package.json 0.0.1) following the upstream Dockerfile's Bun builder stage (`bun install --frozen-lockfile` + `bun run build` into the adapter-static `build/` tree), stages the static site under `libexec/site`, and serves it with the brew `nginx` (mirroring upstream's nginx serving stage and `nginx/default.conf` headers/fallback) via a launcher rendering its config under `var/vert/run/nginx` at every launch. Bun is build-only; the keg is text-only and nginx is the sole runtime dependency.
**Options:** None.
**Commands:** `vert` (service launcher; serves the static site in the foreground).

```bash
brew services start vert   # converter on http://127.0.0.1:18127/
curl http://127.0.0.1:18127/
```

There is no database, account system, or server-side data store: image, audio, and document conversions run entirely in the browser with bundled WebAssembly libraries, and settings/cache live in the browser. Some video conversions use server-side `vertd`; the package bakes upstream's default `PUB_VERTD_URL=https://vertd.vert.sh` (the official external service, with its `eu.vertd.vert.sh`/`usa.vertd.vert.sh` auto-latency endpoints), so with default settings files sent for server-side video conversion go to that external service. To keep video processing local, run your own [VERT-sh/vertd](https://github.com/VERT-sh/vertd) daemon and set Settings > VERTD instance URL (upstream default port 24153), or rebuild the formula with `PUB_DISABLE_ALL_EXTERNAL_REQUESTS=true` (which also disables analytics, donation UI, and the About-page GitHub contributors request, leaving only in-browser conversions). The brew service binds `127.0.0.1:18127` (`VERT_HOST`/`VERT_PORT` in the env file documented in `brew info heretek-ai/tap/vert` caveats); upstream's Docker nginx listens on all interfaces port 80, published as port 3000. Front the loopback port with your own TLS reverse proxy for LAN or public use; VERT's service worker and cross-origin-isolated SharedArrayBuffer path require a secure context (HTTPS or a loopback origin). Build-time baked configuration cannot be changed at runtime without rebuilding: `PUB_ENV=production`, `PUB_HOSTNAME=localhost`, analytics disabled (`PUB_PLAUSIBLE_URL=""`), Stripe donation UI disabled (`PUB_DONATION_URL=""`/`PUB_STRIPE_KEY=""`), `PUB_DISABLE_FAILURE_BLOCKS=true` for non-HTTPS production, and the vertd setting above. The standalone package (`vert-0.0.1.20261126202441-git5f014fb-linux-x86_64.tar.zst`) carries the same launcher, mime-types copy, and built site for root consumption inside LXCs: the host must provide `nginx` on PATH (relocation rewrites the baked nginx path to it and defaults the var tree to `<package>/var/vert`); run `./bin/vert` with `VERT_HOST`/`VERT_PORT` set in your shell if you want a non-default bind. Licence: AGPL-3.0-only.

### tldraw

**Upstream:** [tldraw/tldraw](https://github.com/tldraw/tldraw) (`templates/simple-server-example` at `v5.7.0`)
**Purpose:** Self-hosted collaborative infinite-canvas whiteboard: the tldraw React client plus the upstream example Fastify/WebSocket sync server (`@tldraw/sync-core`), SQLite room persistence (`node:sqlite`), filesystem asset uploads and bookmark unfurl. Upstream's main product is the infinite-canvas SDK and its tldraw.com service is a separate multi-worker Cloudflare/PostgreSQL stack; the formula packages the one self-hostable Node example upstream ships.
**Platforms/backends:** Linux + macOS (Intel and ARM), CPU only. Built from the pinned `v5.7.0` source tarball with Node 24: the template's `workspace:*` SDK specs are pinned to the matching published 5.7.0 npm packages, the Vite client is built to static `dist/` assets, the Fastify server is bundled with esbuild, and `npm prune --omit=dev` leaves only the pure-JS server runtime (no native addon; rooms use Node's built-in `node:sqlite`, so the keg is text-only). Documented packaging shims make the server read `TLDRAW_HOST`/`TLDRAW_PORT`/`TLDRAW_STATIC_DIR` and serve the client from the same origin, read `TLDRAW_ROOMS_DIR`/`TLDRAW_ASSETS_DIR`, base64url-encode uploaded asset filenames to block path traversal, and point the client's API/WebSocket calls at the same origin instead of the dev host `http://localhost:5858`.
**Options:** None.
**Commands:** `tldraw` (runs the combined web + sync server in the foreground; `--help` and `--version` are read-only).

```bash
brew install heretek-ai/tap/tldraw
brew services start heretek-ai/tap/tldraw
curl http://127.0.0.1:18113/
```

The brew service binds `127.0.0.1:18113` (tap port registry; upstream's example hardcodes `5858`) and logs to `$(brew --prefix)/var/log/tldraw.log`. Non-secret overrides (`TLDRAW_HOST`, `TLDRAW_PORT`, `TLDRAW_VAR`, `TLDRAW_ROOMS_DIR`, `TLDRAW_ASSETS_DIR`) go through the per-service `brew services` env file documented in `brew info heretek-ai/tap/tldraw` caveats; `TLDRAW_VAR` defaults to `$(brew --prefix)/var/tldraw`, where SQLite room databases live in `rooms/` and uploads in `assets/` (both mode 0700, created on install; back up that directory as a unit). There is no database server to provision and no secret to generate. The upstream example is not a hardened product: it has no account system or authentication, skips rate limiting and input validation, hardcodes the client room id `test-room` (one shared collaborative board), and its `/unfurl` endpoint fetches user-supplied URLs server-side (an SSRF surface if exposed to untrusted users), so keep the loopback bind and put an authenticating TLS reverse proxy in front of the port for any non-local access; do not expose it raw to the internet. Licence: the template code is MIT, but the bundled client uses the tldraw SDK under the non-SPDX tldraw license (`LICENSE.md`), which is free for development/internal testing but requires a purchased licence key for production use and forbids disabling or interfering with the SDK's licence-key enforcement/watermark; this build injects no key, so review the upstream terms before production or commercial deployment. The standalone package (`tldraw-5.7.0-linux-x86_64.tar.zst`, `--script-only`, no ELF) ships the same launcher, built client and pruned production `node_modules`; its relocation rewrites the baked node@24 path to `node` from PATH (the host must provide Node 24) and the var default to `<package>/var/tldraw`, with `TLDRAW_HOST`/`TLDRAW_PORT` still overridable in the environment.

### web-opendronemap

**Upstream:** [WebODM/WebODM](https://github.com/WebODM/WebODM) (formerly OpenDroneMap/WebODM; the ProxmoxVE request names it Web OpenDroneMap)
**Purpose:** User-friendly web application for drone image processing: manage projects, upload aerial imagery, schedule tasks on ODX processing nodes, and view/download georeferenced maps, point clouds, elevation models and 3D/Gaussian-splat outputs.
**Platforms/backends:** Linux x86_64, CPU only (formula is `depends_on :linux`, standalone arch `linux-x86_64`). Upstream distributes a multi-container compose stack (Dockerfile webapp + PostgreSQL 18 + Valkey 9.1 + Celery worker + separate `webodm/nodeodx` (NodeODX) processing node), so this formula builds the pinned `v4.1.1` source tarball's browser/plugin assets with Node 24/webpack (mirroring the Dockerfile build stage, including the pinned `v4.0.1` WebXR profiles asset) and keeps the keg text-only. The Python 3.14 runtime is created on first use under `var/webopendronemap`: the launcher copies the source to `var/app`, creates a private venv, installs the pinned `requirements.txt` (rasterio/pyproj compiled against system GDAL/PROJ as in the Dockerfile) plus matching `gdal[numpy]`, and runs `collectstatic`. The launcher supervises nginx, Gunicorn (private Unix socket), a Celery worker, Celery beat and the PROJ grid watcher. WebODM v4 uses ODX, not OpenDroneMap/ODM; see upstream's trademark note.
**Options:** None.
**Commands:** `web-opendronemap` (default starts all supervised components), `web-opendronemap setup` (create/refresh the first-run Python runtime and app copy), `web-opendronemap migrate` (Django migrations + PROJ grid sync), `web-opendronemap addnode HOST PORT [--label LABEL] [--token TOKEN]` (register an external ODX node).

```bash
web-opendronemap --help
web-opendronemap --version
# export WO_SECRET_KEY (openssl rand -hex 32), WO_DATABASE_HOST/NAME/USER/PASSWORD and WO_BROKER (see caveats)
web-opendronemap setup       # first-run CPython 3.14 venv + app copy (network, compiler, GDAL/PROJ headers)
web-opendronemap migrate     # Django migrations once before the first addnode on a fresh database
web-opendronemap addnode 192.168.1.50 3000 --label odx-1
brew services start heretek-ai/tap/web-opendronemap
curl -I http://127.0.0.1:18145/
```

The brew service binds `127.0.0.1:18145` (`WEBODM_HOST`/`WEBODM_PORT`; upstream's Docker image listens on 8000 behind nginx with `WO_PORT` mapping the host port). The web UI and API are plain HTTP with no TLS listener configured; front the loopback port with your own TLS reverse proxy for LAN or public use and do not expose the plain-HTTP bind raw to the internet. Required configuration is operator-supplied and never seeded by the formula: PostgreSQL 18 (`WO_DATABASE_HOST`, `WO_DATABASE_NAME`, `WO_DATABASE_USER`, `WO_DATABASE_PASSWORD`, optional `WO_DATABASE_PORT`), the Celery broker/cache Redis/Valkey URL (`WO_BROKER`), and the Django secret (`WO_SECRET_KEY`, generate once with `openssl rand -hex 32`; required by `setup` as well as `start`/`migrate`/`addnode` because collectstatic imports Django). For the brew service supply them through the mode-600 per-service `web-opendronemap.env` file documented in `brew info heretek-ai/tap/web-opendronemap` caveats (Homebrew serializes that file into the generated systemd unit mode 0644 on Linux, so on multi-user hosts run the launcher directly with a private env file instead). External services are not bundled: PostgreSQL 18, Redis/Valkey, and an ODX processing node (`webodm/nodeodx`) are required for processing tasks; `WO_DEFAULT_NODES` defaults to 0 (upstream compose adds `node-odx-1:3000`), so add a reachable node through `web-opendronemap addnode` or the UI. On a fresh database run `web-opendronemap migrate` once before the first `addnode` (setup creates the runtime but does not migrate; `addnode` queries tables that the migrations create). The first visit redirects to `/welcome/` to create the first administrator account; there are no default credentials. Logs go to `$(brew --prefix)/var/log/web-opendronemap.log`; persistent media lives in `$(brew --prefix)/var/webopendronemap/media` (`WEBODM_MEDIA_ROOT` overrides), and setup logs append to `var/webopendronemap/setup.log`. Honest scope gaps: Entwine (upstream Dockerfile builds WebODM/entwine's `webodm` branch) is not packaged, so point-cloud EPT tiling logs a warning and is unavailable; the brew `pdal` dependency covers point-cloud export and splat conversion, but `ffmpeg` must be on PATH for video uploads and `splat-tools`/`cnxt` (optional upstream release binaries) are not bundled. The standalone package (`web-opendronemap-4.1.1-linux-x86_64.tar.zst`) ships the same text keg with the launcher relocated to `python3.14`/`nginx` on PATH, an empty PROJ-data fallback (`/usr/share/proj` or `PROJ_DATA`), and `<package>/var/webopendronemap` state; the host must provide CPython 3.14, nginx, `gdal-config`/GDAL+PROJ headers, a C++ compiler, `pdal`/`ffmpeg` for those optional features, and the external PostgreSQL/Redis/ODX services. Licence: AGPL-3.0-only.

### whishper

**Upstream:** [pluja/anysub](https://github.com/pluja/anysub) (Anysub 4.4.0, formerly Whishper)
**Purpose:** Subtitles from audio/video: SvelteKit web UI + Python worker (WhisperX) that transcribes on CPU (or via external providers), with word timings, a subtitle editor and SRT/WebVTT/LRC/TXT/JSON export.
**Platforms/backends:** Linux x86_64, CPU only. Upstream ships no release binaries (only Docker images); the formula builds the web app from the pinned `v4.4.0` source tarball (`pnpm deploy --prod`, of `apps/web/Dockerfile`) and keeps the Python worker source in the keg. CUDA is upstream-only as a container image (`ghcr.io/pluja/anysub-worker:4.4.0-cuda`) and is not packaged; `ANYSUB_DEVICE=cuda` is rejected by this build.
**Options:** None.
**Commands:** `whishper` (web + local worker supervisor), `whishper-serve` (web only), `whishper-worker` (worker only), `whishper-setup` (first-run runtime management).

```bash
whishper --help
whishper-setup
whishper            # web UI on 127.0.0.1:18016
```

The keg holds the prebuilt web payload (`libexec/web`, including the `better-sqlite3` addon) plus worker source; the Python runtime is created on first use under `$(brew --prefix)/var/whishper/cpu`: `uv sync --locked --extra speech --extra cpu` installs the PyTorch CPU wheels for WhisperX (about 2 GiB, network, a few minutes; at least 8 GiB free). `whishper --help`/`--version` and `whishper-setup --status` skip setup. Runtime data lives under `var/whishper/app` (`data/`, `database/anysub.db`, `models/`), mirroring the upstream container volumes. The brew service binds `127.0.0.1:18016` (`WHISHPER_HOST`/`WHISHPER_PORT`); open the UI, read the one-time setup code from `var/log/whishper.log`, and create the owner account. Transcription models (`tiny`..`large-v3-turbo`) download on first use via Administration > Transcription. `ffmpeg` is a runtime dependency for media decoding. The standalone package (`whishper-4.4.0-linux-x86_64.tar.zst`) carries the same keg with `$ORIGIN` RPATHs on every ELF (including the `libexec/web` better-sqlite3 `.node` addon); it resolves `node`/`python3.12`/`uv` from PATH on the target host and sets `WHISHPER_ALLOW_ROOT=1` so root/LXC consumers can run first-run setup (the Homebrew keg keeps the root refusal). Launch commands (`whishper`, `whishper-worker`, and ready-runtime `whishper-serve`) hold a shared variant lock through `exec` (a cold `whishper-serve` serves the web UI without the lifetime lock so it cannot block setup); `whishper-setup`/`--reset` take the exclusive lock (`--check` holds the shared lock across readiness validation and adapter execution), and `ANYSUB_DEVICE=cuda` is rejected by the launch commands and by `whishper-setup`/`whishper setup` (including `--check`/`--repair`) before any bootstrap downloads CPU dependencies, while `--help`/`--version`/`--status` stay read-only.

### wygiwyh

**Upstream:** [eitchtee/WYGIWYH](https://github.com/eitchtee/WYGIWYH)
**Purpose:** Self-hosted personal finance tracker built around a simple no-budget rule ("What You Get Is What You Have"): multi-currency accounts, income/expense transactions, transaction rules, tags, calendar/monthly/yearly views, net-worth projection, dollar-cost averaging and investment tracking, imports/exports, a REST API, OAuth2-protected MCP endpoint, and optional OIDC sign-in.
**Platforms/backends:** Linux only (`depends_on :linux`), CPU only. Upstream publishes no binary release assets: distribution is the Docker image built by `docker/prod/django/Dockerfile`, so this formula builds from the pinned `0.28.0` source tarball mirroring that Dockerfile: the Vite frontend is built with Node (`npm ci` + `npm run build`, Node is build-only), the `uv.lock`-pinned runtime closure is exported from the same pinned lockfile and installed as CPython 3.14 wheels (`uv pip install --target --only-binary :all:`), and `manage.py compilemessages` plus `manage.py collectstatic` populate translations and static files in the staged app tree. PostgreSQL is external and not bundled.
**Options:** None.
**Commands:** `wygiwyh` (service launcher; `--help`/`--version` are read-only, no options starts the web app and procrastinate worker together).

```bash
wygiwyh --help
wygiwyh --version
brew services start heretek-ai/tap/wygiwyh
curl http://127.0.0.1:18116/login/
```

The launcher mirrors upstream's single-container startup: it sets `SQL_HOST`/`SQL_PORT` defaults to `127.0.0.1`/`5432`, runs `manage.py migrate --noinput`, `setup_users` (creates the superuser only when `ADMIN_EMAIL` and `ADMIN_PASSWORD` are set), `setup_oauth` (only when `MCP_OAUTH_*` are set), queues the startup update check without blocking boot, then supervises gunicorn (`WYGIWYH.wsgi:application`, `WEB_CONCURRENCY`/`WEB_THREADS` honoured) and `manage.py procrastinate worker` together. The keg holds `libexec/app` (staged Django app with collected static files and compiled `.mo` translations), `libexec/frontend/build` (built Vite assets), `libexec/site-packages` (cp314 wheels), and the pristine upstream `.env.example` under `share/wygiwyh`; the launcher refuses any CPython other than 3.14 because the extension wheels are cp314 builds. Four environment variables are required before the service can start — `SECRET_KEY`, `SQL_DATABASE`, `SQL_USER`, and `SQL_PASSWORD` — supplied through the mode-600 `wygiwyh.env` file that `brew services` reads on every restart (Homebrew 6.0.15+, per the caveats; never put them in the formula). Because the launcher auto-migrates on every start, keep PostgreSQL reachable first and back up the database before upgrades. `URL` sets Django `CSRF_TRUSTED_ORIGINS` and `PUBLIC_BASE_URL`, and `DJANGO_ALLOWED_HOSTS` must include the hostname you browse to; set `HTTPS_ENABLED=true` only behind a TLS-terminating reverse proxy. The brew service binds `127.0.0.1:18116` (`WYGIWYH_HOST`/`WYGIWYH_PORT`; upstream's Docker default is `0.0.0.0:8000`) in plain HTTP: front it with your own TLS reverse proxy for LAN or public use and do not expose the plain-HTTP bind raw to the internet. Uploaded attachments (`WYGIWYH_ATTACHMENT_MEDIA_ROOT`, a build-time settings patch because upstream hardcodes `BASE_DIR/attachments`), import temp files (`IMPORT_TEMP_ROOT`), and Django caches (`CACHE_ROOT`) live under `$(brew --prefix)/var/wygiwyh`; back that tree up together with PostgreSQL. The standalone package (`wygiwyh-0.28.0-linux-x86_64.tar.zst`) carries the same launcher, app, frontend, translations and wheels with `WYGIWYH_PYTHON` relocated to `python3.14` on PATH (the host must provide CPython 3.14) and the var default to `<package>/var/wygiwyh` (`WYGIWYH_VAR` still overrides); supply the same required variables and external PostgreSQL. Licence: AGPL-3.0-only; review upstream terms before modifying or network-hosting the application.


### whisper-asr-webservice

**Upstream:** [ahmetoner/whisper-asr-webservice](https://github.com/ahmetoner/whisper-asr-webservice) (2.0.1)
**Purpose:** Self-hosted OpenAI-compatible speech recognition API (transcription, translation, language detection; txt/json/WebVTT/SRT/TSV output) with three engines — faster-whisper (default), openai-whisper and whisperx — for subtitle generation, e.g. as a Bazarr subtitle source. No web UI beyond the Swagger docs at `/docs`.
**Platforms/backends:** Linux x86_64, CPU only. Upstream publishes only Docker images (`onerahmet/openai-whisper-asr-webservice`, plus a `-gpu` NVIDIA image); the formula builds from the pinned `v2.0.1` source tarball. CUDA is upstream-only as that `-gpu` container image (cu128 torch wheels) and is not packaged; `ASR_DEVICE=cuda` is rejected by this build. AMD ROCm is unsupported upstream (CTranslate2 and the PyTorch CPU wheels have no ROCm build).
**Options:** None.
**Commands:** `whisper-asr-webservice` (the ASR API server), `whisper-asr-webservice-setup` (first-run runtime management).

```bash
whisper-asr-webservice --help
whisper-asr-webservice-setup
whisper-asr-webservice            # API on 127.0.0.1:18046
```

The keg is text only (upstream sources under `libexec/src`); the Python 3.12 runtime is created on first use under `$(brew --prefix)/var/whisper-asr-webservice/cpu`: `uv sync --locked --no-default-groups --group cpu` installs the PyTorch CPU wheels plus faster-whisper/openai-whisper/whisperx (several GiB, network, a few minutes; at least 8 GiB free). The sync needs `uv` >= 0.13.7 (the upstream `required-version`); the setup command rejects an older `uv` before it removes `.ready`, so an incompatible tool cannot invalidate a working runtime. `whisper-asr-webservice --help`/`--version` and `whisper-asr-webservice-setup --status` skip setup. The brew service binds `127.0.0.1:18046` (`WHISPER_ASR_HOST`/`WHISPER_ASR_PORT`); upstream configuration passes through the environment (`ASR_ENGINE`, `ASR_MODEL`, `ASR_QUANTIZATION`, `API_KEY`, `HF_TOKEN`, ...), and when `API_KEY` is unset in the environment the launcher reads it at launch from the mode-600 `var/whisper-asr-webservice/api_key` file (keeping the value out of the generated service unit's `Environment=`; the file lives under the runtime root outside the managed `cpu` directory so `--reset` preserves it, migrating a legacy `cpu/api_key` before deletion, while an existing empty or whitespace-only file is rejected at launch and a missing file means no key-file auth). The model named by `ASR_MODEL` (upstream default `base`) downloads on first start from Hugging Face / the OpenAI CDN into `var/whisper-asr-webservice/cache` (the launcher pins `XDG_CACHE_HOME` there, which also holds WhisperX alignment/NLTK downloads), so first start needs outbound network and `/health` answers 503 until the model loads; nothing is bundled. Audio/video is decoded in-process by PyAV (bundled FFmpeg libraries), so no `ffmpeg` binary is required. The Swagger UI assets upstream's Docker image copies from the swagger-ui image are not bundled, so `/docs` loads them from a CDN in the browser (the API works without them). The standalone package (`whisper-asr-webservice-2.0.1-linux-x86_64.tar.zst`) carries the same text keg with no ELF; it resolves `python3.12`/`uv` from PATH on the target host and sets `WHISPER_ASR_ALLOW_ROOT=1` so root/LXC consumers can run first-run setup (the Homebrew keg keeps the root refusal). The launch command holds the shared variant lock through `exec`; `whisper-asr-webservice-setup`/`--reset` take the exclusive lock (`--check` holds the shared lock across readiness validation and engine imports), so `--repair` and `--reset` wait for a running service to stop: stop it first with `brew services stop whisper-asr-webservice`, then start it again afterwards (`--status` and a ready `--check` do not need this step), and `ASR_DEVICE=cuda` is rejected by the launch command and by `whisper-asr-webservice-setup` (including `--check`/`--repair`) before any bootstrap downloads CPU dependencies, while `--help`/`--version`/`--status` stay read-only.


### xwiki

**Upstream:** [xwiki/xwiki-platform](https://github.com/xwiki/xwiki-platform) (distribution WAR on [maven.xwiki.org](https://maven.xwiki.org/releases/org/xwiki/platform/xwiki-platform-distribution-war/18.10.1/); runtime mirror of [xwiki/xwiki-docker](https://github.com/xwiki/xwiki-docker))
**Purpose:** Generic enterprise wiki platform and collaborative application runtime: wiki pages, WYSIWYG editing, attachments, comments, user/group management, extensions, REST and search, with a Java extension API for building applications on top of it.
**Platforms/backends:** Linux + macOS, CPU only. Upstream ships the XWiki distribution as a WAR (no standalone binary) and runs it inside Apache Tomcat with Java 25 (`xwiki-docker` mirrors `tomcat:10-jre25`). This formula installs the pinned `18.10.1` WAR pre-extracted under `libexec/xwiki/webapps/ROOT`, the pinned Apache Tomcat `10.1.63` distribution under `libexec/tomcat`, and the PostgreSQL JDBC `42.7.15` driver, and runs them on the `openjdk@25` runtime dependency through a self-locating `xwiki` launcher. Only the PostgreSQL JDBC driver is bundled (no MySQL/MariaDB driver, no embedded database).
**Options:** None.
**Commands:** `xwiki` (service launcher; runs Tomcat in the foreground on `XWIKI_HOST:XWIKI_PORT`), `xwiki start` (same), `xwiki --help` and `xwiki --version` (read-only, create no state; the version output names XWiki and Apache Tomcat).

```bash
xwiki --help
xwiki --version
export DB_PASSWORD='<your PostgreSQL role password>'
brew services start xwiki   # http://127.0.0.1:18121/
```

PostgreSQL is required and external: create the database and owner role first (`createuser --pwprompt xwiki && createdb -O xwiki -E UTF8 xwiki`), then supply `DB_PASSWORD` (and `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_USER` when they differ from `127.0.0.1`, `5432`, `xwiki`, `xwiki`; `JDBC_PARAMS` defaults to `?`). The launcher exits naming `DB_PASSWORD` and creates no state without it; for the brew-managed service, put the database settings in the mode-600 per-service env file (`services/xwiki.env`; Homebrew 6.0.15+) as shown by `brew info heretek-ai/tap/xwiki`, noting the Linux warning that Homebrew serializes that file into the generated systemd unit (mode 0644), so on a multi-user host run `xwiki` directly with `DB_PASSWORD` exported instead. State lives under `$(brew --prefix)/var/xwiki` (`XWIKI_VAR`): Tomcat base and the deployed webapp copy under `tomcat/`, the permanent XWiki data directory (`permanentDirectory`, logs, attachments, extensions, search index) under `data/`, and the editable configuration copies `data/hibernate.cfg.xml`, `data/xwiki.properties`, `data/xwiki.cfg` (seeded from the packaged sample/pristine WAR files on first start with the validated database values and permanent directory, mode 0600). Those files are synced into the deployed webapp before every start and are preserved across restarts and upgrades (the webapp is refreshed on a package version change; edit the copies in `data/`, not the webapp); back up `var/xwiki/data` together with the PostgreSQL database. The first browser visit triggers database schema initialization and shows the XWiki Distribution Wizard, where you create the admin user and initial wiki — no default application credentials are seeded. The brew service binds `127.0.0.1:18121` (`XWIKI_HOST`/`XWIKI_PORT`, default tap port; upstream Tomcat default `0.0.0.0:8080`) and speaks plain HTTP with no TLS listener configured, so front it with your own TLS reverse proxy for non-loopback use. LibreOffice/JODConverter office-document import/export is not bundled. The standalone package (`xwiki-18.10.1-linux-x86_64.tar.zst`) carries the same pre-extracted WAR, Tomcat, JDBC driver and launcher with `XWIKI_JAVA` relocated to `java` on PATH (the host must provide Java 25, e.g. Debian `openjdk-25-jre-headless`) and `XWIKI_VAR` defaulting to `<package>/var/xwiki`; it still needs an external PostgreSQL instance and the same database environment variables. Licence: LGPL-2.1-or-later.

### yac-reader-library

**Upstream:** [YACReader/yacreader](https://github.com/YACReader/yacreader)
**Purpose:** Headless (no GUI) YACReader comic library server: REST API plus bundled web UI serving comic libraries (created from comic folders) to clients and browsers. Each library folder gains a `.yacreaderlibrary/` subdirectory (SQLite database and generated covers).
**Platforms/backends:** Linux only, CPU. Built from the pinned `10.5.1` source tarball with upstream's `BUILD_SERVER_STANDALONE=ON` server build (Qt Core/Core5Compat/Gui/Network/Sql only); the GUI reader/library apps are not packaged (homebrew-core ships only a macOS cask for the desktop apps). Archives use libarchive and PDFs use poppler (upstream's Linux defaults).
**Options:** None.
**Commands:** `YACReaderLibraryServer` (`start`, `create-library`, `update-library`, `list-libraries`, and other library-management subcommands).

```bash
export XDG_DATA_HOME="$(brew --prefix)/var"
YACReaderLibraryServer create-library "My Comics" "/path/to/comics"
brew services start yac-reader-library   # web UI on http://127.0.0.1:18025/webui/
```

The brew service binds `127.0.0.1:18025` via the seeded `[listener]` section of `var/YACReader/YACReaderLibrary/YACReaderLibrary.ini` (pristine sample in `share/yac-reader-library/`); the service sets `XDG_DATA_HOME=var` so the server reads that file. Upstream has no `--host` flag and defaults to any-address port 8080. If the configured port is already occupied, startup fails without rewriting the configured port (upstream's random-port fallback is patched out); free the port and restart the service. `create-library`/`update-library` must run with the same `XDG_DATA_HOME` or the library registers in a different settings file and the service will not see it. Front the service with a TLS reverse proxy before exposing it beyond loopback.

### project-maya

**Upstream:** [mw00/project-maya](https://github.com/mw00/project-maya)
**Purpose:** Tiered MoE engine for GLM-5.3-Flash, Qwen-3.8, DeepSeek-V4.1, and MiniMax models, with Python orchestration and C++ engines.
**Platforms/backends:** Linux ROCm (default), Linux CUDA, or macOS Metal. Linux HIP targets default to `gfx1100;gfx1201;gfx1151`; `gfx1150` users must build with `--with-all-amdgpu`. CUDA builds use `70;75;80;86;89;90;100;120`.
**Options:**
- `--with-wave64` compiles HIP kernels for Wave64 CDNA/Vega targets: `gfx906;gfx908;gfx942;gfx950`.
- `--with-all-amdgpu` compiles HIP kernels for `gfx1100;gfx1101;gfx1102;gfx1150;gfx1151;gfx1200;gfx1201`.
- `--with-cuda` builds the NVIDIA CUDA backend instead of AMD ROCm/HIP.
- `--with-native` enables `-march=native` in `ggml-cpu`; the default uses portable AVX2 with runtime AVX-512 dispatch.

```bash
maya-cli --help
maya-cli --model glm51 --host 127.0.0.1 --port 18005
maya --help
maya-server --help
maya-vision --help
```

On Linux the native engines are `maya` (GLM-5.3-Flash and Qwen-3.8-Flash-Next), `maya-ds4` (DeepSeek-V4.1-Flash), and `maya-mm3` (MiniMax-M3.1-Flash). On macOS the Metal engine is also available as `maya-metal`.

### rocm-runtime

**Upstream:** [ROCm/TheRock](https://github.com/ROCm/TheRock)
**Purpose:** Keg-only shared AMD ROCm runtime for the tap's HIP engines. It provides `libamdhip64`, `libhsa-runtime64`, `libamd_comgr`, rocBLAS/hipBLAS/hipBLASLt, rocSOLVER, and the `.kpack` kernel packs, without the compiler or profiler payloads.
**Platforms/backends:** Linux x86_64; ROCm runtime. The formula downloads four GPU-family tarballs (`gfx1151`, `gfx110X`, `gfx1150`, and `gfx120X`) and installs roughly 1.4 GB of runtime libraries and kernel packs.
**Commands:** None. The formula installs shared libraries and kernel packs under its keg prefix.
**Options:** None.

`rocm-runtime` is keg-only because engines link against it through `formula_opt_lib("rocm-runtime")` or `formula_opt_prefix("rocm-runtime")` rather than the default Homebrew prefix. For a manual run or shell session:

```bash
export ROCM_PATH="$(brew --prefix rocm-runtime)"
export ROCM_KPACK_PATH="$ROCM_PATH/.kpack"
export LD_LIBRARY_PATH="$ROCM_PATH/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
```

The formula installs runtime libraries only. Compiler, LLVM, profiler, MIOpen, and other SDK payloads are excluded. Source builds still need a full ROCm SDK with HIP headers and `hipcc`; set `HOMEBREW_ROCM_PATH` to that SDK. The installed engines only need this shared runtime plus the kernel packs.

## Hardware and backend compatibility

This generated matrix combines the pinned variant ledger, the validation specs, and formula metadata. "Source" means the formula installs from the pinned source revision and compiles it (or, for Python packages, installs it into a virtualenv) unless a matching CI bottle is published.

<!-- BEGIN GENERATED: hardware-matrix -->
| Hardware family | Recommended formulae / install commands |
| :--- | :--- |
| AMD Strix Halo (`gfx1151`) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install heretek-ai/tap/crucible`<br>`brew install heretek-ai/tap/gufo`<br>`brew install heretek-ai/tap/gufo-ds41`<br>`brew install heretek-ai/tap/hipfire`<br>`brew install heretek-ai/tap/kyojin`<br>`brew install heretek-ai/tap/libosmos`<br>`brew install heretek-ai/tap/project-maya` |
| AMD RDNA3 (`gfx1100` family) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install --with-gfx1100 heretek-ai/tap/hipfire`<br>`brew install heretek-ai/tap/nib`<br>`brew install heretek-ai/tap/project-maya` |
| AMD RDNA4 (`gfx1200` family) | Runtime: `brew install heretek-ai/tap/rocm-runtime`<br>`brew install --with-gfx1201 heretek-ai/tap/hipfire`<br>`brew install --with-rdna4 heretek-ai/tap/kyojin`<br>`brew install heretek-ai/tap/project-maya` |
| NVIDIA Blackwell (CUDA `sm_120`/`sm_121`) | Runtime: none<br>Requires: CUDA 13 toolkit with `nvcc` for `project-maya --with-cuda`<br>`brew install --with-cuda heretek-ai/tap/project-maya` |
| NVIDIA CUDA (`sm_80`-`sm_90`) | Runtime: none<br>Requires: CUDA 13 toolkit with `nvcc` for `project-maya --with-cuda`<br>`brew install --with-cuda heretek-ai/tap/project-maya` |
| Apple Silicon (macOS) | Runtime: none<br>`brew install heretek-ai/tap/airconnect`<br>`brew install heretek-ai/tap/alexandrie`<br>`brew install heretek-ai/tap/brave-sync-server`<br>`brew install heretek-ai/tap/crawlab`<br>`brew install heretek-ai/tap/dasharr`<br>`brew install heretek-ai/tap/error-pages`<br>`brew install heretek-ai/tap/farmos`<br>`brew install heretek-ai/tap/fider`<br>`brew install heretek-ai/tap/gamehub-backlog`<br>`brew install heretek-ai/tap/gamevault`<br>`brew install heretek-ai/tap/grimmory`<br>`brew install heretek-ai/tap/hickory-dns`<br>`brew install heretek-ai/tap/icecast`<br>`brew install heretek-ai/tap/inbox-zero`<br>`brew install heretek-ai/tap/itop`<br>`brew install heretek-ai/tap/janitorr`<br>`brew install heretek-ai/tap/jellyfin-vue`<br>`brew install heretek-ai/tap/kanidm`<br>`brew install heretek-ai/tap/keila`<br>`brew install heretek-ai/tap/lampa`<br>`brew install heretek-ai/tap/lemmy`<br>`brew install heretek-ai/tap/librebooking`<br>`brew install heretek-ai/tap/mantisbt`<br>`brew install heretek-ai/tap/mermaid-live-editor`<br>`brew install heretek-ai/tap/minecraft-server`<br>`brew install heretek-ai/tap/moodle`<br>`brew install heretek-ai/tap/mybibliotheca`<br>`brew install heretek-ai/tap/notifuse`<br>`brew install heretek-ai/tap/openhands`<br>`brew install heretek-ai/tap/ory-dockertest`<br>`brew install heretek-ai/tap/overtalkerr`<br>`brew install heretek-ai/tap/peergos`<br>`brew install heretek-ai/tap/pgbackweb`<br>`brew install heretek-ai/tap/phanpy`<br>`brew install heretek-ai/tap/photo-gallery`<br>`brew install heretek-ai/tap/photoview`<br>`brew install heretek-ai/tap/prefetcharr`<br>`brew install heretek-ai/tap/project-maya`<br>`brew install heretek-ai/tap/redmine`<br>`brew install heretek-ai/tap/rtorrent`<br>`brew install heretek-ai/tap/soularr`<br>`brew install heretek-ai/tap/stremio-service`<br>`brew install heretek-ai/tap/stump`<br>`brew install heretek-ai/tap/taggarr`<br>`brew install heretek-ai/tap/timetracker`<br>`brew install heretek-ai/tap/tldraw`<br>`brew install heretek-ai/tap/vert`<br>`brew install heretek-ai/tap/xwiki` |
| CPU / Vulkan fallback | Runtime: none<br>`brew install heretek-ai/tap/adsb-feeder-image`<br>`brew install heretek-ai/tap/airconnect`<br>`brew install heretek-ai/tap/alexandrie`<br>`brew install heretek-ai/tap/apache-superset`<br>`brew install heretek-ai/tap/artlite`<br>`brew install heretek-ai/tap/artwork-uploader-for-plex`<br>`brew install heretek-ai/tap/bigbluebutton`<br>`brew install heretek-ai/tap/bluesky-pds`<br>`brew install heretek-ai/tap/bookshelf`<br>`brew install heretek-ai/tap/brave-sync-server`<br>`brew install heretek-ai/tap/cal-com`<br>`brew install heretek-ai/tap/chandra-ocr`<br>`brew install heretek-ai/tap/claper`<br>`brew install heretek-ai/tap/cloudflare-mesh`<br>`brew install heretek-ai/tap/crawlab`<br>`brew install heretek-ai/tap/dasharr`<br>`brew install heretek-ai/tap/deepdetect`<br>`brew install heretek-ai/tap/diskover-ce`<br>`brew install heretek-ai/tap/distributed-llama`<br>`brew install heretek-ai/tap/ente-io`<br>`brew install heretek-ai/tap/error-pages`<br>`brew install heretek-ai/tap/farmos`<br>`brew install heretek-ai/tap/fider`<br>`brew install heretek-ai/tap/gamehub-backlog`<br>`brew install heretek-ai/tap/gamevault`<br>`brew install heretek-ai/tap/gerbera`<br>`brew install heretek-ai/tap/get-iplayer`<br>`brew install heretek-ai/tap/glass-keep`<br>`brew install heretek-ai/tap/grimmory`<br>`brew install heretek-ai/tap/hickory-dns`<br>`brew install heretek-ai/tap/huly`<br>`brew install heretek-ai/tap/hypermind`<br>`brew install heretek-ai/tap/icecast`<br>`brew install heretek-ai/tap/immich-power-tools`<br>`brew install heretek-ai/tap/inbox-zero`<br>`brew install heretek-ai/tap/invokeai`<br>`brew install heretek-ai/tap/itop`<br>`brew install heretek-ai/tap/janitorr`<br>`brew install heretek-ai/tap/jellyfin-vue`<br>`brew install heretek-ai/tap/jellyplex-watched`<br>`brew install heretek-ai/tap/kanidm`<br>`brew install heretek-ai/tap/keila`<br>`brew install heretek-ai/tap/koha`<br>`brew install heretek-ai/tap/koito`<br>`brew install heretek-ai/tap/lampa`<br>`brew install heretek-ai/tap/lemmy`<br>`brew install heretek-ai/tap/librebooking`<br>`brew install heretek-ai/tap/lightrag`<br>`brew install heretek-ai/tap/linuxgsm`<br>`brew install heretek-ai/tap/m3u-editor`<br>`brew install heretek-ai/tap/mantisbt`<br>`brew install heretek-ai/tap/mcaptcha`<br>`brew install heretek-ai/tap/mermaid-live-editor`<br>`brew install heretek-ai/tap/minecraft-server`<br>`brew install heretek-ai/tap/misp`<br>`brew install heretek-ai/tap/moodle`<br>`brew install heretek-ai/tap/musicbrainz-server`<br>`brew install heretek-ai/tap/mybibliotheca`<br>`brew install heretek-ai/tap/mythtv`<br>`brew install heretek-ai/tap/notifuse`<br>`brew install heretek-ai/tap/nutify`<br>`brew install heretek-ai/tap/ocs-inventory-ng`<br>`brew install heretek-ai/tap/opencti`<br>`brew install heretek-ai/tap/openhands`<br>`brew install heretek-ai/tap/openregex`<br>`brew install heretek-ai/tap/ory-dockertest`<br>`brew install heretek-ai/tap/overtalkerr`<br>`brew install heretek-ai/tap/owntone`<br>`brew install heretek-ai/tap/peergos`<br>`brew install heretek-ai/tap/pgbackweb`<br>`brew install heretek-ai/tap/phanpy`<br>`brew install heretek-ai/tap/photo-gallery`<br>`brew install heretek-ai/tap/photoview`<br>`brew install heretek-ai/tap/pipped`<br>`brew install heretek-ai/tap/plausible`<br>`brew install heretek-ai/tap/prefetcharr`<br>`brew install heretek-ai/tap/proxmenux`<br>`brew install heretek-ai/tap/psono`<br>`brew install heretek-ai/tap/pydio-cells-home`<br>`brew install heretek-ai/tap/readur`<br>`brew install heretek-ai/tap/redmine`<br>`brew install heretek-ai/tap/rtorrent`<br>`brew install heretek-ai/tap/rybbit`<br>`brew install heretek-ai/tap/sillytavern`<br>`brew install heretek-ai/tap/soularr`<br>`brew install heretek-ai/tap/stremio-service`<br>`brew install heretek-ai/tap/stump`<br>`brew install heretek-ai/tap/surfsense`<br>`brew install heretek-ai/tap/taggarr`<br>`brew install heretek-ai/tap/thirteen-footladder`<br>`brew install heretek-ai/tap/timetracker`<br>`brew install heretek-ai/tap/tldraw`<br>`brew install heretek-ai/tap/tryton`<br>`brew install heretek-ai/tap/vaultls`<br>`brew install heretek-ai/tap/vert`<br>`brew install heretek-ai/tap/web-opendronemap`<br>`brew install heretek-ai/tap/whishper`<br>`brew install heretek-ai/tap/whisper-asr-webservice`<br>`brew install heretek-ai/tap/wygiwyh`<br>`brew install heretek-ai/tap/xwiki`<br>`brew install heretek-ai/tap/yac-reader-library` |
<!-- END GENERATED: hardware-matrix -->

### Target notes

- `gfx1151` is AMD Strix Halo / Ryzen AI Max. `gfx1150` is Strix Point. `gfx1100` and `gfx110X` are RDNA3 families; `gfx1200`, `gfx1201`, and `gfx120X` are RDNA4; `gfx103X` is RDNA2. `gfx908` is Instinct MI100 and `gfx90a` is Instinct MI210/MI250X.
- `gfx906`, `gfx942`, and `gfx950` are available through Project Maya's `--with-wave64` option. `hipfire` also ships a `gfx906` kernel-pack option.
- macOS support covers `itop` and `project-maya`; the other formulae declare Linux only.
- CUDA builds are available through `project-maya --with-cuda`. Kyojin's CUDA runtime is not enabled in this tap; NVIDIA users should use the upstream installer. The tap publishes no CUDA runtime or CUDA bottle.
- Project Maya compiles a CPU fallback into its GPU builds but does not offer a standalone CPU option.

### Prebuilt artifacts and source builds

- **Always prebuilt:** `hipfire` installs the upstream CLI/engine archive and kernel pack. It needs no compiler for its default artifact.
- **Source by default:** `crucible`, `gufo`, `gufo-ds41`, `libosmos`, `nib`, and `project-maya` install from pinned source revisions and build with CMake or `make` against the host ROCm SDK; `crucible` also builds its Rust server with Cargo and static JPEG/zlib/WebP codecs; `hickory-dns` builds its Rust binary with Cargo (upstream publishes no binary assets); `mcaptcha` builds its Rust server and embedded frontend from the pinned source tarball with Cargo/Yarn and a rustup-pinned toolchain (upstream publishes no binary assets); `rtorrent` builds its C++ client from the pinned release tarball with autotools (upstream publishes source tarballs only). `kyojin` installs source plus wrappers, then creates its pinned Python/ROCm runtime on first use. Homebrew may pour a matching CI bottle; if no bottle matches your OS/architecture/variant, it builds from source.
- **Toolchain coupling:** source-built binaries link against the ROCm installation present at build time. Prebuilt ROCm binaries such as `hipfire` load the host ROCm runtime dynamically and need a compatible SDK on the loader path. Rebuild or reinstall if that SDK moves. The tap's `rocm-runtime` formula provides the shared runtime without compilers.
- **Bottles are platform- and variant-specific.** There is no universal bottle for a formula with `gfx` options. Use `--build-from-source` when you need a non-default option.

## Build prerequisites and the ROCm path

### Common prerequisites

- Homebrew on Linux x86_64 or macOS.
- Homebrew installs the declared build dependencies (for example `cmake`, `ninja`, `pkgconf`, `python@3.12`, `rust`, `gcc`, or `lld`) as part of the install.
- macOS source builds need the Xcode Command Line Tools and a Metal-capable toolchain.
- Some formulae use Python 3.12 virtualenvs (`project-maya`, `kyojin`); the formula handles the virtualenv, but the ROCm SDK is still external.

### AMD ROCm

The ROCm formulae look for a usable SDK in this order:

1. `HOMEBREW_ROCM_PATH`
2. `ROCM_PATH`
3. `/opt/rocm-nightly`
4. `/opt/rocm`

They require `include/hip/hip_runtime.h` under the selected root. Point Homebrew at your SDK explicitly:

```bash
export HOMEBREW_ROCM_PATH=/opt/rocm
brew install --build-from-source heretek-ai/tap/gufo
```

If no path contains the HIP headers, installation stops with a message asking you to set `HOMEBREW_ROCM_PATH`. Source builds in CI use a full pinned SDK in the `brew-rocm` toolchain image; `/opt/rocm-nightly` remains a local fallback, not a requirement. A normal `/opt/rocm` installation works when selected explicitly.

Bottles link against the shared keg-only `rocm-runtime` (`Formula["rocm-runtime"].opt_lib`) and record that relocatable path in RPATH, so they do not embed the SDK path. Source builds still need the SDK for headers and `hipcc`. Moving or replacing the `rocm-runtime` keg after installation can leave a binary unable to find `libamdhip64.so` or related libraries; reinstall the engine after such a change.

`libosmos` uses the same resolution order and additionally builds for Strix Halo `gfx1151` with `HIP_ARCH=gfx1151`. Pass `--with-npu` only when AMD XRT and the NPU kernels are already available; the formula does not install XRT.

`nib` uses the same resolution order (with `/usr` as a final fallback for distro ROCm packages), builds with `hipcc`, and passes `-DGPU_TARGET=gfx1100` to CMake. `hipfire` installs a prebuilt binary that loads ROCm dynamically; it does not compile HIP kernels during installation, but it needs a matching ROCm runtime at run time. `hipfire` also installs a prebuilt kernel pack selected by `--with-gfx1100`, `--with-gfx1201`, or `--with-gfx906`.

### macOS Metal

Only `project-maya` supports macOS in this tap. There is no ROCm path on macOS. Prebuilt CI bottles target `arm64_tahoe`; `project-maya` builds its Metal engine from source when no bottle matches.

## CI and publishing pipeline

The tap uses a single bottle pipeline: [`tests.yml`](.github/workflows/tests.yml) runs `brew test-bot`, [`publish.yml`](.github/workflows/publish.yml) runs `brew pr-pull`, and built bottles are stored in GHCR at `https://ghcr.io/v2/heretek-ai/tap`. There is no separate nightly-matrix or ROCmFPX-builder workflow.

- **Test and build (`tests.yml`).** `brew test-bot` runs on macOS and Linux, including hosted CUDA (`ghcr.io/heretek-ai/brew-cuda`) and hosted ROCm (`ghcr.io/heretek-ai/brew-rocm`) bottle jobs on `ubuntu-latest` when those toolchain images are published. The workflow also runs the Python suites, ShellCheck, `brew style` for formulae, casks, and `cmd/`, and `python3 scripts/generate_readme.py --check`.
- **Publish (`publish.yml`).** A maintainer dispatches `brew pr-pull` with the pull request number and an optional reviewed head SHA. It downloads the GHCR bottles, merges the bottle blocks into `main`, pushes the commit, and records build provenance attestations. Passing `--head-sha` makes publishing fail if the branch moved after review.
- **Autobump (`autobump.yml`).** Release-tag and livecheck bumps run every six hours; commit-tracking and rolling bumps run weekly and on `builder-release` dispatches. Both paths open pull requests labelled `autobump` and run `brew test-bot` before merge. Configure the optional GitHub App with `vars.APP_CLIENT_ID` and `secrets.APP_PRIVATE_KEY`; without the App the workflow falls back to `GITHUB_TOKEN`, and pull requests created with that token do not trigger `brew test-bot`.
- **Auto-publish (`auto-publish.yml`).** A `workflow_run` listener waits for `brew test-bot` to finish. When a successful, same-repository pull request carries the `autobump` label, it dispatches `publish.yml`; human pull requests remain manual. Fork pull requests are never auto-published.

## Usage examples

Every command below is installed by the corresponding formula. Use `--help` for the full flag set; this tap does not guarantee flags that are not shown here.

### Hardware detection

```bash
brew heretek doctor      # diagnostics and actionable next steps
brew heretek recommend   # exact install commands for the detected GPU
```

`doctor` prints the TTM `pages_limit`, driver and runtime library status, and the install commands for missing tap runtimes. `recommend` maps AMD `gfx1151`, `gfx1100`-family, `gfx1200`-family, NVIDIA `sm_80`-`sm_121`, Apple Silicon, and the CPU/Vulkan fallback to formula sets and Brewfiles.

### AMD Strix Halo runtimes

```bash
# Gufo family
gufo --help
gufo --version
gufo serve llm --model /path/to/model.gguf --host 127.0.0.1 --port 18001

gufo-ds41 --help
gufo-ds41 --version
gufo-ds41 serve llm --model /path/to/model.gguf --stream-experts --host 127.0.0.1 --port 18003

# Kyojin multi-engine server
kyojin-serve --help
kyojin-serve qwen -m /path/to/Qwen3.8-35B-A3B-EXL3 --mtp --port 18010

# libosmos
osmos-api --version
osmos-api --config /path/to/pack/osmos.json --host 127.0.0.1 --port 8091
osmos-serve --model /path/to/pack/first-shard.gguf
```

### RDNA, Vulkan, and Apple inference

```bash
# Hipfire (AMD RDNA/CDNA kernel packs)
hipfire --help
hipfire pull qwen3.8:27b-mq4-xts
hipfire serve 127.0.0.1:18011 --no-prewarm
hipfire profile

# Nib (AMD RDNA3 gfx1100)
nib --version
nib serve -m models/Inkling-2-Mini-NVFP4-Mixed.gguf --host 127.0.0.1 --port 4444
```

### Tiered, multimodal, and CUDA servers

```bash
# Project Maya
maya-cli --help
maya-cli --model glm51 --host 127.0.0.1 --port 18005
maya-server --help
maya-vision --help

# Kyojin
kyojin-serve --help
kyojin-serve qwen -m /path/to/Qwen3.8-35B-A3B-EXL3 --mtp --port 18010
kyojin-bench --help
```

## Services

Only the formulae below declare a `service` block. Start a service with `brew services start <formula>`; use `brew services run <formula>` to run it without registering it at login.

| Formula | Service executable | Default endpoint | Notes |
| :--- | :--- | :--- | :--- |
| `gufo` | `gufo serve llm` | `127.0.0.1:18001` | Requires a GGUF at `$(brew --prefix)/var/gufo/model.gguf`; logs to `$(brew --prefix)/var/log/gufo.log` |
| `hipfire` | `hipfire serve 127.0.0.1:18011 --no-prewarm` | `127.0.0.1:18011` | Loads the configured default model on demand; port uses the positional bind |
| `kyojin` | `kyojin-serve qwen` | `127.0.0.1:18010` | Starts the Qwen engine by default |
| `crucible` | `crucible serve var/crucible/model --host 127.0.0.1 --port 18159 --no-update-check` | `127.0.0.1:18159` | Expects a checkpoint at `var/crucible/model` (not bundled); `CRUCIBLE_PLE_HOST=1`; logs to `$(brew --prefix)/var/log/crucible.log` |
| `project-maya` | `maya-cli --host 127.0.0.1 --port 18005` | `127.0.0.1:18005` | Host and port set in the service block |
| `hickory-dns` | `hickory-dns -c <etc>/hickory-dns/named.toml -z var/hickory-dns` | `127.0.0.1:18053` | Loopback forwarder from the editable `etc/hickory-dns/named.toml` (pristine sample in `pkgshare`); logs to `$(brew --prefix)/var/log/hickory-dns.log` |
| `kanidm` | `kanidmd server -c <etc>/kanidm/server.toml` | `127.0.0.1:18044` | Identity server from the editable `etc/kanidm/server.toml` (pristine sample in `pkgshare`); logs to `$(brew --prefix)/var/log/kanidm.log` |

| `artwork-uploader-for-plex` | `artwork-uploader-for-plex` | `127.0.0.1:18151` | Flask web UI/scheduler with cwd-relative state under `var/artwork-uploader-for-plex` (config/config.json mode 600 seeded from the sample); host patched to honor `ARTWORK_UPLOADER_HOST`; logs to `$(brew --prefix)/var/log/artwork-uploader-for-plex.log` |
`gufo-ds41`, `libosmos` and `nib` have no service block and must be launched manually.

```bash
brew services list
brew services start gufo
brew services stop gufo
brew services restart gufo
brew services run gufo
brew services info gufo
```

Service logs live under `$(brew --prefix)/var/log/`. Where a service block defines a working directory, it is `$(brew --prefix)/var`.

## Service port registry


[`scripts/port_registry.json`](scripts/port_registry.json) is the single source of truth for every service's port, executable, and configurability. The tap reserves ports `18000-18199` for its own services. A new or changed service must update the registry, the formula's `service` block, its caveats, and the generated table below in the same pull request.
[`scripts/port_registry.json`](scripts/port_registry.json) is the single source of truth for every service's port, executable, and configurability. The tap reserves ports `18000-18199` for its own services (the original `18000-18099` block plus the wave54c `18100-18199` extension). A new or changed service must update the registry, the formula's `service` block, its caveats, and the generated table below in the same pull request.
[`scripts/port_registry.json`](scripts/port_registry.json) is the single source of truth for every service's port, executable, and configurability. The tap reserves ports `18000-18199` for its own services (the original 18000-18099 block and the wave54c 18100-18199 allocation). A new or changed service must update the registry, the formula's `service` block, its caveats, and the generated table below in the same pull request.
[`scripts/port_registry.json`](scripts/port_registry.json) is the single source of truth for every service's port, executable, and configurability. The tap reserves ports `18000-18199` for its own services (originally `18000-18099`, extended for the parallel `181xx` wave assignments). A new or changed service must update the registry, the formula's `service` block, its caveats, and the generated table below in the same pull request.
[`scripts/port_registry.json`](scripts/port_registry.json) is the single source of truth for every service's port, executable, and configurability. The tap reserves ports `18000-18199` for its own services (18000-18099 by the original registry and 18100-18199 for the current wave). A new or changed service must update the registry, the formula's `service` block, its caveats, and the generated table below in the same pull request.
The table between the generated markers is maintained from the registry.

<!-- BEGIN GENERATED: port-registry -->
| Formula | Service executable | Default endpoint | Notes |
| :--- | :--- | :--- | :--- |
| [`gufo`](#gufo) | `gufo serve llm` | `127.0.0.1:18001` | Set with --host 127.0.0.1 --port 18001 in the service block; the service requires a model at var/gufo/model.gguf (place or symlink a GGUF there first). Upstream default is 8080. |
| [`gufo-ds41`](#gufo-ds41) | `gufo-ds41 serve` | `127.0.0.1:18003` | Set with --host 127.0.0.1 --port 18003 in the service block. Replaces gufo-franzmoca. Upstream default is 8080. |
| [`project-maya`](#project-maya) | `maya-cli` | `127.0.0.1:18005` | Set with --host 127.0.0.1 --port 18005 in the service block. maya-server upstream default is 8080. |
| [`kyojin`](#kyojin) | `kyojin-serve qwen` | `127.0.0.1:18010` | Set with --host 127.0.0.1 --port 18010 in the service block; the service starts the qwen engine. Upstream default is 8000. |
| [`hipfire`](#hipfire) | `hipfire serve` | `127.0.0.1:18011` | Set with the documented positional bind 127.0.0.1:18011; hipfire serve has no --port flag. Upstream default is 11435. |
| [`pgbackweb`](#pgbackweb) | `pgbackweb` | `127.0.0.1:18015` | Set with PBW_LISTEN_HOST=127.0.0.1 PBW_LISTEN_PORT=18015 in the service environment. Upstream default is 0.0.0.0:8085. |
| [`whishper`](#whishper) | `whishper` | `127.0.0.1:18016` | Set with WHISHPER_HOST=127.0.0.1 WHISHPER_PORT=18016 in the service environment. Upstream Docker default is 5173. |
| [`bluesky-pds`](#bluesky-pds) | `bluesky-pds` | `0.0.0.0:18017` | Set with PDS_PORT=18017 in the service environment (launcher default). Upstream has no host knob (listen(port) always binds 0.0.0.0, so no loopback bind is possible); upstream Docker default port is 3000, library default 2583. Front with a TLS reverse proxy. |
| [`mcaptcha`](#mcaptcha) | `mcaptcha` | `127.0.0.1:18018` | Set in the editable etc/mcaptcha/config.toml (ip = "127.0.0.1", port = 18018; the pkgshare copy is the pristine packaged sample); the service sets MCAPTCHA_CONFIG. Upstream default is 0.0.0.0:7000. |
| [`crawlab`](#crawlab) | `crawlab server` | `127.0.0.1:18019` | Set with CRAWLAB_SERVER_HOST=127.0.0.1 CRAWLAB_SERVER_PORT=18019 in the service environment (gRPC pinned to 127.0.0.1:9666 via CRAWLAB_GRPC_SERVER_ADDRESS). Upstream default is 0.0.0.0:8000. |
| [`cal-com`](#cal-com) | `cal-com` | `127.0.0.1:18020` | Set with HOSTNAME=127.0.0.1 PORT=18020 in the service environment (Next standalone server honors HOSTNAME/PORT). Upstream Docker default is 3000. |
| [`openregex`](#openregex) | `openregex` | `127.0.0.1:18021` | Set with OPENREGEX_HOST=127.0.0.1 OPENREGEX_PORT=18021 in the service environment (launcher defaults); the bundled nginx frontend listens there and proxies /api to the internal backend on 127.0.0.1:18022 (OPENREGEX_BACKEND_PORT, not a tap-facing port). Upstream Docker defaults are frontend 5000 (nginx) and backend 8000. |
| [`peergos`](#peergos) | `peergos daemon` | `localhost:18023` | Set with -port 18023 -listen-host localhost in the service block (upstream default localhost:8000; an IP-literal 127.0.0.1 listen host breaks the web UI in upstream's CspHost subdomain handling, so the loopback name localhost is used). The service also passes -useIPFS false (local disk blockstore under var/peergos) and -generate-token true; PEERGOS_PATH points at var/peergos. Renumbered from 18021 after openregex (#177) merged on that port; 18022 is openregex's internal backend port, so peergos uses 18023. |
| [`gamevault`](#gamevault) | `gamevault` | `0.0.0.0:18024` | Set with SERVER_PORT=18024 in the service environment (launcher default). Upstream has no host knob (app.listen(port) always binds 0.0.0.0, so no loopback bind is possible); upstream Docker default port is 8080. Front with a TLS reverse proxy. A host firewall must restrict the effective SERVER_PORT (18024 by default) to the proxy host; the proxy alone leaves the port reachable. Renumbered from 18021 after openregex (#177) merged on that port; 18022 is fider PR #179's claim (and openregex's internal backend port), 18023 is claimed by peergos PR #178 and yac-reader-library PR #181, so gamevault uses 18024. |
| [`yac-reader-library`](#yac-reader-library) | `YACReaderLibraryServer start` | `127.0.0.1:18025` | Set in the seeded var/YACReader/YACReaderLibrary/YACReaderLibrary.ini ([listener] host = "127.0.0.1", port = 18025; the share/yac-reader-library copy is the pristine packaged sample); the service sets XDG_DATA_HOME=var so the server reads that file. Upstream has no --host flag (--port is temporary) and defaults to any-address 8080. Renumbered from 18023 after peergos (#178) merged on that port; 18022 is openregex's internal backend port, 18024 is claimed by gamevault PR #175 and 18026 is fider (#179), so yac-reader-library uses 18025. |
| [`fider`](#fider) | `fider` | `127.0.0.1:18026` | Set with HOST=127.0.0.1 PORT=18026 in the service environment. Upstream default binds all interfaces on port 3000. Next free sequential tap-facing port after peergos 18023 (18024 gamevault PR #175, 18025 yac-reader-library PR #181; 18022 is openregex's internal backend port, so fider must not use it). |
| [`stump`](#stump) | `stump_server` | `127.0.0.1:18027` | Set with STUMP_IP=127.0.0.1 STUMP_PORT=18027 in the service environment (environment overrides var/stump/Stump.toml; STUMP_CONFIG_DIR=var/stump, STUMP_CLIENT_DIR=share/stump/client). Upstream default is 0.0.0.0:10801. 18027 is the next free tap port: main uses 18021 openregex (18022 is its internal backend, not a tap-facing port), 18023 peergos and 18026 fider, and open branches claim 18024 (feat/gamevault-standalone) and 18025 (feat/yac-reader-library-standalone). |
| [`photo-gallery`](#photo-gallery) | `photo-gallery` | `127.0.0.1:18028` | Set with -H 127.0.0.1 -p 18028 in the service block, plus one default collection (-c name=Photos,path=<var>/photo-gallery/photos,thumbs=<var>/photo-gallery/thumbs). Upstream default binds localhost:3080. Next free sequential tap-facing port after stump 18027 (open PR #183; 18024 gamevault PR #175, 18025 yac-reader-library PR #181, 18026 fider). |
| [`mermaid-live-editor`](#mermaid-live-editor) | `mermaid-live-editor` | `127.0.0.1:18029` | Set with MERMAID_LIVE_EDITOR_HOST=127.0.0.1 MERMAID_LIVE_EDITOR_PORT=18029 in the service environment (launcher defaults); the launcher renders an nginx config serving the static site with upstream's try_files fallback. Upstream Docker default is all interfaces on port 8080. Renumbered from 18028, which photo-gallery (feat/photo-gallery-standalone #184) also claims; 18029 is the next free sequential tap port after photo-gallery 18028 (18027 stump #183, 18026 fider on main, 18024 gamevault #175, 18025 yac-reader-library #181; 18022 is openregex's internal backend port, not a tap-facing port). |
| [`dasharr`](#dasharr) | `dasharr` | `127.0.0.1:18030` | Set with DASHARR_HOST=127.0.0.1 DASHARR_PORT=18030 in the service environment (launcher defaults); the bundled nginx frontend listens there and proxies /api/ to the internal backend on 127.0.0.1:18031 (DASHARR_BACKEND_PORT, not a tap-facing port). Upstream Docker defaults are frontend 80 (nginx) and backend 8080 (WEB_SERVER_PORT); the backend bind host 127.0.0.1 is hardcoded upstream. Next free sequential tap-facing port after mermaid 18029 (PR #185; 18024 gamevault PR #175, 18025 yac-reader-library PR #181, 18026 fider merged, 18027 stump PR #183, 18028 photo-gallery PR #184). |
| [`phanpy`](#phanpy) | `phanpy` | `127.0.0.1:18032` | Set with PHANPY_HOST=127.0.0.1 PHANPY_PORT=18032 in the service environment (launcher defaults); the launcher renders an nginx config serving the static site with an index.html fallback. Upstream has no server/port default (pure static PWA; serve the dist tree anywhere). Next free sequential tap-facing port after dasharr 18030 (PR #191; 18031 is dasharr's internal backend port, not a tap-facing port; 18029 mermaid-live-editor PR #185, 18028 photo-gallery PR #184, 18027 stump PR #183, 18026 fider on main). |
| [`mybibliotheca`](#mybibliotheca) | `mybibliotheca` | `127.0.0.1:18033` | Set with MYBIBLIOTHECA_PORT=18033 in the service environment (launcher default; gunicorn -b 127.0.0.1:18033). Upstream Docker default binds 0.0.0.0:5054. Requires an external PostgreSQL (POSTGRES_* / POSTGRES_DSN via the service env file); Redis is optional (cache misses fall back, sessions default to filesystem). 18033 is the next free sequential tap-facing port: main uses 18027 stump, 18029 mermaid-live-editor (PR #185) and 18032 phanpy (PR #198), and open branches claim 18028 photo-gallery (PR #184) and 18030 dasharr (PR #191; 18031 is dasharr's internal backend port). |
| [`icecast`](#icecast) | `icecast` | `127.0.0.1:18034` | Set in the editable var/icecast/icecast.xml (`<bind-address>`127.0.0.1`</bind-address>`, `<port>`18034`</port>`; the pkgshare copy is the pristine password-free packaged sample; the launcher seeds the editable copy on first run with generated passwords, mode 600); the service block passes -c var/icecast/icecast.xml. Upstream default binds all interfaces on port 8000. Renumbered from 18030 after dasharr (PR #191) claimed 18030 (18031 is dasharr's internal backend port, not a tap-facing port), phanpy (PR #198) claimed 18032 and mybibliotheca's staged package claims 18033, so icecast uses the next free sequential tap-facing port 18034 (18028 photo-gallery PR #184, 18029 mermaid-live-editor PR #185). |
| [`rybbit`](#rybbit) | `rybbit` | `127.0.0.1:18035` | Set with RYBBIT_HOST=127.0.0.1 RYBBIT_PORT=18035 in the service environment (embedded nginx frontend; upstream's Caddy fronts backend 3001 + client 3002). The nginx proxies /api/* and /.well-known/* to the internal backend on 127.0.0.1:18037 (patched at build time; upstream hardcodes 0.0.0.0:3001 with no env knob) and everything else to the internal client on 127.0.0.1:18038 (RYBBIT_CLIENT_PORT; neither internal port is tap-facing). Renumbered from 18028 after photo-gallery (PR #184) claimed 18028, mermaid-live-editor (PR #185) claimed 18029 (rybbit's former internal backend port), and dasharr (PR #191) claimed 18030 (rybbit's former internal client port; dasharr's internal backend is 18031, icecast PR #197 is renumbering off 18030 to 18033, nutify is renumbering off 18030 to 18034, and phanpy PR #198 claimed 18032), so rybbit uses the next free sequential tap-facing port 18035 and skips merged lemmy 18036 for its internal backend/client ports 18037/18038 (neither internal port is tap-facing). |
| [`lemmy`](#lemmy) | `lemmy_server` | `127.0.0.1:18036` | Set bind = "127.0.0.1" and port = 18036 in the editable etc/lemmy/config.hjson (the pkgshare copy is the pristine packaged sample); the service block passes it via LEMMY_CONFIG_LOCATION. Upstream default binds 0.0.0.0:8536. |
| [`nutify`](#nutify) | `nutify` | `127.0.0.1:18039` | Set in the generated var/nutify/app/config/settings.txt (SERVER_HOST = 127.0.0.1, SERVER_PORT = 18039; the packaged copy under libexec/config/settings.txt is the pristine sample); the brew service starts the launcher, which materializes the runtime NUT paths file under var/nutify. Upstream default binds 0.0.0.0:5050. Renumbered from 18030 (collides with dasharr PR #191: 18030 tap-facing, 18031 internal backend) and then from 18033 (kept by the in-flight mybibliotheca wave48c leaf); the live chain is 18032 phanpy PR #198, 18034 icecast PR #197 (pushed), 18035 rybbit PR #199 (pushed; internal 18037/18038) and 18036 lemmy on main, so 18039 is the next free tap-facing port (verified against main and the open yac/photo-gallery/mermaid/dasharr/phanpy/photoview/rybbit/icecast branch registries, none of which claim 18039). |
| [`keila`](#keila) | `keila` | `0.0.0.0:18040` | Set with PORT=18040 in the service environment (the service default; direct starts use the upstream port 4000 unless the caller sets PORT=18040). Upstream has no host knob (Phoenix endpoint http port only, so no loopback bind is possible); upstream default port is 4000. Front with a TLS reverse proxy and restrict PORT with a host firewall. 18040 is the next free sequential tap-facing port after nutify 18039 on main: 18037/18038 are rybbit PR #199 internal backend/client loopback ports (not tap-facing), and 18031 is dasharr PR #191 internal backend. (Originally drafted on 18037 before rybbit's renumbering landed; it collided with rybbit internal 18037.) |
| [`claper`](#claper) | `claper` | `127.0.0.1:18041` | Set with LISTEN_IP=127.0.0.1 PORT=18041 BASE_URL=http://127.0.0.1:18041 in the service environment (upstream config/runtime.exs honors LISTEN_IP/PORT). Upstream default is 0.0.0.0:4000. 18041 is the next free tap-facing port in the live census: main holds 18024 gamevault, 18026 fider, 18027 stump, 18032 phanpy, 18036 lemmy, 18039 nutify, 18044 kanidm (held), 18053 hickory-dns and 18054 photoview, and open leaves claim 18025 yac-reader-library, 18028 photo-gallery, 18029 mermaid-live-editor, 18030 dasharr (its internal backend binds 127.0.0.1:18031, so 18031 is unavailable), 18033 mybibliotheca, 18034 icecast, 18035 rybbit (internal backend/client loopback ports 18037/18038, so both are unavailable), 18040 keila and 18042 taggarr. 18022 is openregex's internal backend port. |
| [`taggarr`](#taggarr) | `taggarr` | `127.0.0.1:18042` | Reserved only: the pinned stable 0.4.23 daemon binds no socket (periodic Sonarr scan; upstream's stable Docker image exposes no port), so nothing currently listens on 18042. Held for upstream's beta web UI (0.6.1b UI_PORT knob, but hardcoded 0.0.0.0 bind) if it stabilizes. Renumbered twice: from 18040 (keila keeps 18040, PR #207, MERGEABLE, earlier, per ruling), then from 18041 (claper claimed 18041, PR #209, pushed after taggarr's first renumber census) — taggarr takes the next free tap-facing port. Live chain at renumber: main 18024/18026/18027/18032(phanpy, merged)/18036/18039/18044/18053/18054; open branches yac-reader-library 18025 (PR #181), photo-gallery 18028 (PR #184), mermaid-live-editor 18029 (PR #185), dasharr 18030 (PR #191; 18031 internal backend), mybibliotheca 18033 (PR #206), icecast 18034 (PR #197), rybbit 18035 (PR #199; 18037/18038 internal backend/client), keila 18040 (PR #207), claper 18041 (PR #209) — leaving 18042 next (verified against main and each branch registry + formula port constants; fix/nutify-patelf-nonelf PR #210 claims no port). |
| [`error-pages`](#error-pages) | `error-pages` | `127.0.0.1:18043` | Set with HTTP_ADDR=127.0.0.1 HTTP_PORT=18043 in the service environment. Upstream default is 0.0.0.0:8080. 18043 is the next free sequential tap-facing port after taggarr 18042 (PR #208; 18040 keila PR #207, 18041 claper PR #209, 18039 nutify on main, 18044 kanidm on main; 18030/18031 are dasharr PR #191 tap-facing/internal, 18033 mybibliotheca PR #206, 18034 icecast PR #197, 18035 rybbit PR #199 with internal 18037/18038, 18036 lemmy on main; verified against main and all open-PR registries, none claim 18043). |
| [`kanidm`](#kanidm) | `kanidmd server` | `127.0.0.1:18044` | Set in the editable etc/kanidm/server.toml (bindaddress = "127.0.0.1:18044"; the pkgshare copy is the pristine packaged sample); the service block passes -c etc/kanidm/server.toml. Upstream default binds [::]:443. |
| [`prefetcharr`](#prefetcharr) | `prefetcharr --config` | `127.0.0.1:18045` | Reserved only: prefetcharr binds no socket (periodic outbound poller toward the configured Sonarr and Jellyfin/Emby/Plex/Tautulli hosts; the only TcpListener upstream is the #[cfg(test)] fake_sonarr stub), so nothing listens on 18045; the service runs `prefetcharr --config etc/prefetcharr/config.toml`. Renumbered from 18043: three wave50 leaves pushed after this branch's first census claim 18043 (error-pages PR #222, whisper-asr-webservice PR #223, soularr PR #224). 18045 is the next free tap-facing port in the live census: main holds 18039 nutify, 18044 kanidm (held), 18053 hickory-dns and 18054 photoview; open branches claim 18040 keila (PR #207), 18041 claper (PR #209), 18042 taggarr (PR #208, likewise reserved-only for its socketless Sonarr daemon) and 18043 error-pages (PR #222) / whisper-asr-webservice (PR #223) / soularr (PR #224), plus 18028 photo-gallery (merged #184), 18030 dasharr (PR #191; 18031 internal), 18033 mybibliotheca (merged #206), 18034 icecast (PR #197) and 18035 rybbit (PR #199; 18037/18038 internal). 18022 is openregex's internal backend port. |
| [`whisper-asr-webservice`](#whisper-asr-webservice) | `whisper-asr-webservice` | `127.0.0.1:18046` | Set with WHISPER_ASR_HOST=127.0.0.1 WHISPER_ASR_PORT=18046 in the service environment (launcher passes --host/--port to the upstream entry point). Upstream Docker default is 0.0.0.0:9000. Renumbered from 18043 after a live census (2026-12-15) showed 18043 claimed by three in-flight leaves and 18044 held by kanidm on main; the live chain is 18043 error-pages (PR #222, earliest pushed, keeps the port), 18044 kanidm on main, 18045 stremio-service (wave50c, in flight; soularr PR #224 moves to 18047 in its own renumber) and 18046 whisper-asr-webservice, which no main or open-branch registry claims. |
| [`soularr`](#soularr) | `soularr` | `127.0.0.1:18047` | Set with SOULARR_HOST=127.0.0.1 SOULARR_PORT=18047 in the service environment (launcher defaults, passed to upstream webui --host/--port). The brew service runs the periodic Lidarr/Slskd worker loop plus the WebUI on this port; upstream Docker default is 0.0.0.0:8265 and the WebUI has no authentication, so the loopback bind is required. Renumbered from 18043 under the parent ruling for the 18043 collision: error-pages (PR #222) keeps 18043 as earliest-pushed, kanidm holds 18044 on main, stremio holds 18045 in-flight, and whisper-asr-webservice (PR #223) takes 18046, so soularr takes 18047 (18039 nutify and 18053 hickory-dns / 18054 photoview on main; open branches keila 18040 PR #207, claper 18041 PR #209, taggarr 18042 PR #208); verified live against main and all open branch registries at push, none claim 18047; soularr has no secondary/internal port. |
| [`gamehub-backlog`](#gamehub-backlog) | `gamehub-backlog` | `127.0.0.1:18048` | Set with HOSTNAME=127.0.0.1 PORT=18048 in the service environment (Next standalone server honors HOSTNAME/PORT; NEXTAUTH_URL defaults to http://127.0.0.1:18048 in the launcher). Upstream `next start` default binds all interfaces on 3000. Sequential chain verified live 2026-12-16: keila 18040 (PR #207), claper 18041 (PR #209), taggarr 18042 (PR #208), error-pages 18043 (PR #222, earliest pushed, keeps it; whisper-asr-webservice PR #223 originally pushed on 18043 and is being renumbered to 18046 by its leaf), kanidm 18044 (main), prefetcharr 18045 (main), whisper-asr-webservice 18046 (PR #223 renumber), soularr 18047 (PR #224) — so gamehub-backlog takes 18048, the next free sequential tap-facing port; stremio-service moved on to 18049 (PR #229). No live registry (main or open branch) claimed 18048 at verification time. |
| [`stremio-service`](#stremio-service) | `stremio-service` | `127.0.0.1:18049` | Installed bundle is patched at build time to bind 127.0.0.1:18049 (upstream server.js hardcodes all-interfaces 11470 plus HTTPS 12470 with no host/port knob; the HTTPS listener is disabled via NO_HTTPS_SERVER=1 in the launcher, the port-conflict auto-increment retry to 11471-11474/ephemeral is patched to fail fast, and every remaining 11470 default becomes 18049). Renumbered from 18043, then 18045, after the wave50c census moved: final chain is 18043 error-pages (#222, pushed), 18044 kanidm (main), 18045 prefetcharr (#226, pushed, reserved-only daemon with no socket), 18046 whisper-asr-webservice (#223, renumber in flight), 18047 soularr (#224, renumber in flight) and 18048 gamehub-backlog (renumber in flight), so 18049 is the next free sequential tap-facing port. Verified live at push time (2026-12-15) against main, every open PR branch registry and every wave50c sibling registry; no live registry claims 18049. Earlier chain on main: 18024 gamevault, 18025 yac-reader-library, 18026 fider, 18027 stump, 18029 mermaid-live-editor, 18032 phanpy, 18036 lemmy, 18039 nutify, 18053 hickory-dns, 18054 photoview; open branches claim 18028 photo-gallery (#184), 18030 dasharr (#191; 18031 internal), 18033 mybibliotheca (#206), 18034 icecast (#197), 18035 rybbit (#199; 18037/18038 internal), 18040 keila (#207), 18041 claper (#209) and 18042 taggarr (#208). The port and bind are fixed by the formula (bundle patched to loopback 18049); changing them requires editing Formula/stremio-service.rb, not an environment variable. |
| [`itop`](#itop) | `itop` | `127.0.0.1:18050` | Set with ITOP_HOST=127.0.0.1 ITOP_PORT=18050 in the service environment (launcher defaults); the launcher renders an nginx + php-fpm config serving the mutable web tree materialized at var/itop/web, with php-fpm on a unix socket under var/itop/run/php-fpm.sock (not a tap-facing port). Upstream has no server/port knob (Apache/IIS/nginx+PHP-FPM with an external MariaDB/MySQL, documented upstream). Renumbered from 18043 under the parent ruling for the 18043 collision: the live chain is 18040 keila (PR #207), 18041 claper (PR #209), 18042 taggarr (PR #208), 18043 error-pages (PR #222, earliest pushed, keeps it), 18044 kanidm (main), 18045 prefetcharr (PR #226, pushed, reserved-only), 18046 whisper-asr-webservice (PR #223, renumbered, pushed), 18047 soularr (PR #224, renumber in flight), 18048 gamehub-backlog (renumber in flight) and 18049 stremio-service (in flight), so 18050 is the next free sequential tap-facing port (verified live at push time against main (18039 nutify, 18053 hickory-dns, 18054 photoview) and all open-PR branch registries plus wave50c sibling registries; 18037/18038 are rybbit's internal ports, 18022 is openregex's internal backend port). |
| [`get-iplayer`](#get-iplayer) | `get-iplayer-web` | `127.0.0.1:18051` | Set with GETIPLAYER_HOST=127.0.0.1 GETIPLAYER_PORT=18051 in the service environment (launcher defaults); the launcher execs upstream get_iplayer.cgi with --listen/--port plus --getiplayer pointing at the bundled CLI wrapper and --ffmpeg at the declared ffmpeg dependency. Upstream default binds 0.0.0.0 and its built-in server requires an explicit --port. Renumbered from 18043 (claimed by error-pages PR #222, earliest pushed) to 18051 in the live census: 18043 error-pages, 18044 kanidm (main), 18045 prefetcharr (PR #226), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub, 18049 stremio-service (PR #229), 18050 itop (PR #228); 18051 is the next free sequential tap-facing port (18053 hickory-dns and 18054 photoview are main). |
| [`redmine`](#redmine) | `redmine` | `127.0.0.1:18052` | Set with REDMINE_HOST=127.0.0.1 REDMINE_PORT=18052 in the service environment (launcher defaults passed to rails server -b/-p). Upstream rails-server default is 0.0.0.0:3000. Renumbered twice: 18043 first (collided with error-pages PR #222, earliest pushed, keeps it; 18053/18054 then went to hickory-dns/photoview on main), then 18046 (whisper-asr-webservice PR #223 renumber target); live census 2026-12-16 shows the chain through 18051 (18044 kanidm on main, 18045 prefetcharr, 18047 soularr PR #224, 18048 gamehub-backlog PR #239 in flight, 18049 stremio-service PR #229, 18050 itop PR #228, 18051 get-iplayer PR #227), so redmine takes 18052, the next free sequential tap-facing port. |
| [`hickory-dns`](#hickory-dns) | `hickory-dns` | `127.0.0.1:18053` | Set in the editable etc/hickory-dns/named.toml (listen_addrs_ipv4 = ["127.0.0.1"], listen_port = 18053; the pkgshare copy is the pristine packaged sample); the service block passes -c etc/hickory-dns/named.toml -z var/hickory-dns. Upstream default binds 0.0.0.0:53. |
| [`photoview`](#photoview) | `photoview` | `0.0.0.0:18054` | Set with PHOTOVIEW_LISTEN_IP=127.0.0.1 PHOTOVIEW_LISTEN_PORT=18054 in the service environment; upstream passes only the port to ListenAndServe, so the port always binds 0.0.0.0 and the IP variable only composes URLs/logging (no loopback-only bind is possible). Upstream Docker default port is 80 (4001 without the served UI). Front with a TLS reverse proxy and/or host firewall. |
| [`lightrag`](#lightrag) | `lightrag-server` | `127.0.0.1:18055` | Set with HOST=127.0.0.1 PORT=18055 in the service environment (launcher defaults; upstream --host/--port flags and env vars exist). Upstream default is 0.0.0.0:9621 with authentication off, so the loopback bind is the safe default and a non-loopback HOST requires LIGHTRAG_API_KEY or AUTH_ACCOUNTS+TOKEN_SECRET in var/lightrag/.env. 18055 is the next free sequential tap-facing port in the live census (verified 2026-12-16 against main and every open-PR branch registry): 18043 error-pages (PR #222, earliest pushed, keeps it), 18044 kanidm and 18045 prefetcharr (main), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (renumber in flight, documented in sibling registries), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18053 hickory-dns and 18054 photoview (main); no live registry claims 18055. Renumbered from 18043 after error-pages PR #222 claimed it. 18022/18031/18037/18038 are internal ports of openregex/dasharr/rybbit, not tap-facing. An external LLM and embedding endpoint are required (operator .env under var/lightrag, mode 600); neither is bundled. |
| [`overtalkerr`](#overtalkerr) | `overtalkerr` | `127.0.0.1:18056` | Set with OVERTALKERR_PORT=18056 in the service environment (launcher default; gunicorn --bind 127.0.0.1:18056 app:app, cwd var/overtalkerr). Upstream Docker/systemd default binds 0.0.0.0:5000. 18056 is the first free tap-facing port at-or-after 18055 in the live census: main uses up to 18054 photoview (18053 hickory-dns, 18045 prefetcharr), open PR branches claim 18040 keila, 18041 claper, 18042 taggarr, 18043 error-pages, 18046 whisper-asr-webservice, 18047 soularr, 18049 stremio-service, 18050 itop, 18051 get-iplayer and 18052 redmine, and the in-flight wave51c leaves bookshelf and librebooking both claim 18055, leaving 18056 next free (verified against main, every open branch registry, and the wave51c worktree registries). |
| [`inbox-zero`](#inbox-zero) | `inbox-zero` | `127.0.0.1:18057` | Set with HOSTNAME=127.0.0.1 PORT=18057 in the service environment (Next standalone server honors HOSTNAME/PORT; launcher defaults match). Upstream Docker default is 3000. Renumbered from 18043, which three wave50 leaves claimed in the live census (error-pages PR #222 keeps 18043; whisper-asr-webservice PR #223 moved to 18046 and soularr PR #224 to 18047). 18057 is the next free sequential tap-facing port in the live census: main holds 18039 nutify, 18044 kanidm, 18045 prefetcharr (reserved-only), 18053 hickory-dns and 18054 photoview; open branches claim 18040 keila (#207), 18041 claper (#209), 18042 taggarr (#208), 18043 error-pages (#222), 18046 whisper-asr-webservice (#223), 18047 soularr (#224), 18048 gamehub-backlog (#239), 18049 stremio-service (#229), 18050 itop (#228), 18051 get-iplayer (#227), 18052 redmine (#230), 18055 lampa (#244) / lightrag (#241) and 18056 overtalkerr (#248); no live registry claims or mentions 18057. |
| [`immich-power-tools`](#immich-power-tools) | `immich-power-tools` | `127.0.0.1:18058` | Set with IMMICH_POWER_TOOLS_HOSTNAME=127.0.0.1 PORT=18058 in the service environment (the launcher derives the Next.js HOSTNAME bind from IMMICH_POWER_TOOLS_HOSTNAME and never honors a bare HOSTNAME, which bash auto-sets to the machine hostname; PORT passes through to the standalone server). Upstream Docker default binds 0.0.0.0:3000. Renumbered from 18057: inbox-zero (PR #251, lower number, pushed first) also claimed 18057 and keeps it; previously renumbered from 18056 (overtalkerr PR #248). First free tap-facing port >=18058 in the live census: main holds 18044 kanidm, 18045 prefetcharr, 18053 hickory-dns, 18054 photoview and 18055 lightrag, and open branches claim 18040 keila (PR #207), 18041 claper (PR #209), 18042 taggarr (PR #208), 18043 error-pages/mantisbt (PR #222/PR #250), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18056 overtalkerr (PR #248) and 18057 inbox-zero (PR #251); wave worktrees notifuse (18057 WIP), bookshelf/librebooking (18055 WIP) claim no 18058, and mantisbt's wave50c worktree was still on 18043 at census time, so 18058 is next. Requires an external Immich server (IMMICH_URL via the service env file) and direct access to its PostgreSQL (DATABASE_URL or DB_* from the mode-600 var/immich-power-tools/credentials.env the launcher parses itself; secrets stay out of the brew services env file, whose generated Linux systemd-unit copy is mode 0644); Power Tools' own SQLite state auto-migrates under var/immich-power-tools/app.db in a mode-0700 directory. |
| [`mantisbt`](#mantisbt) | `mantisbt` | `127.0.0.1:18059` | Set with MANTISBT_HOST=127.0.0.1 MANTISBT_PORT=18059 in the service environment (launcher defaults); the launcher renders an nginx config serving the PHP tree via php-fpm on a unix socket under var/mantisbt/run (no tap-facing port; the socket is internal). Upstream has no server/port default (Apache/IIS + PHP). Renumbered from 18043: error-pages (PR #222) merged to main owns 18043 permanently. 18059 is the first free tap-facing port >=18059 in the live census (verified 2026-12-16 against main and every open-PR branch registry, all remote branches, and the unpushed wave51c bookshelf/librebooking/notifuse worktree registries): 18043 error-pages (main), 18044 kanidm (main), 18045 prefetcharr (main), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18053 hickory-dns (main), 18054 photoview (main), 18055 lightrag (main), 18056 overtalkerr (PR #248; timetracker PR #253 also claims it and is renumbering away), 18057 inbox-zero (PR #251; notifuse PR #255 also claims it and is renumbering away), 18058 immich-power-tools (PR #252); no live registry claims 18059. |
| [`timetracker`](#timetracker) | `timetracker` | `127.0.0.1:18060` | Set with PORT=18060 in the service environment (launcher default; packaged docker/start-fixed.py patched 0.0.0.0 bind to 127.0.0.1). Upstream Docker default binds 0.0.0.0:8080. Default database is SQLite under var/timetracker (upstream local-test path); external PostgreSQL via DATABASE_URL in the timetracker.env service env file. Renumbered from 18056 after overtalkerr (PR #248) kept that port. 18060 is the first free tap-facing port at or above 18060 in the live census (verified 2026-12-16 against main and every open-PR branch registry, plus the wave50c/tryton, wave51c/notifuse and wave51c/bookshelf+librebooking worktree registries): main holds 18043 error-pages (PR #222), 18044 kanidm, 18045 prefetcharr, 18053 hickory-dns, 18054 photoview and 18055 lightrag (PR #241); open branches claim 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18056 overtalkerr (PR #248), 18057 inbox-zero (PR #251) and 18058 immich-power-tools (PR #252); 18059 is held for tryton (PR #254, renumbering ahead in the parent stagger) and notifuse (PR #255) targets at or above 18061 behind this branch, so no live registry claims 18060. |
| [`notifuse`](#notifuse) | `notifuse` | `127.0.0.1:18061` | Set with SERVER_HOST=127.0.0.1 SERVER_PORT=18061 in the service environment (launcher cds into libexec/notifuse-app and execs the server). Upstream default binds 0.0.0.0:8080. The optional inbound SMTP bridge (SMTP_BRIDGE_PORT, default 587) is off by default and is not set by the service. Renumbered from 18057: inbox-zero (PR #251, lower number and pushed first) also claimed 18057 and keeps it. 18061 is the first free tap-facing port at or above 18061 in the live census (verified against main and every open branch registry, plus the tryton/timetracker bookshelf/librebooking worktrees): main holds 18043 error-pages, 18044 kanidm, 18045 prefetcharr (reserved-only), 18053 hickory-dns, 18054 photoview and 18055 lightrag; open branches claim 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18056 overtalkerr (PR #248), 18057 inbox-zero (PR #251) and 18058 immich-power-tools (PR #252), with 18059 tryton (PR #254) and 18060 timetracker (PR #253) reserved ahead of this PR by the parent stagger, plus 18030 dasharr (PR #191; 18031 internal), 18034 icecast (PR #197), 18035 rybbit (PR #199; 18037/18038 internal), 18039 nutify and 18040 keila (PR #207)/18041 claper (PR #209)/18042 taggarr (PR #208); no live registry claims 18061. 18022 is openregex's internal backend port. |
| [`tryton`](#tryton) | `trytond` | `127.0.0.1:18062` | Set with listen = 127.0.0.1:18062 in the [web] section of the editable etc/trytond/trytond.conf (seeded 0600 from the pristine share/tryton/trytond.conf sample; the service passes it via -c). Upstream default is localhost:8000. Renumbered from 18043 after error-pages (PR #222, merged to main) claimed that port, then from 18059 after mantisbt (PR #250) pushed that claim in the push-time re-census. 18062 is the first free tap-facing port in the live census at final renumber time (verified 2026-12-16 against main and every open-PR branch registry, plus the wave51c timetracker/notifuse/bookshelf/librebooking worktree registries): main holds 18043 error-pages, 18044 kanidm, 18045 prefetcharr, 18053 hickory-dns, 18054 photoview and 18055 lightrag; open PRs claim 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18056 overtalkerr (PR #248), 18057 inbox-zero (PR #251), 18058 immich-power-tools (PR #252), 18059 mantisbt (PR #250), 18060 timetracker (PR #253) and 18061 notifuse (PR #255); no live registry claims 18062. 18022/18031/18037/18038 are internal ports (openregex/dasharr/rybbit), not tap-facing. |
| [`vaultls`](#vaultls) | `vaultls` | `127.0.0.1:18063` | Set with VAULTLS_HOST=127.0.0.1 VAULTLS_PORT=18063 in the service environment (launcher defaults); the launcher-supervised nginx frontend proxies /api/ to the Rust backend on the internal loopback port 127.0.0.1:3737 (upstream-hardcoded API_PORT, not a tap-facing port; the launcher pins ROCKET_ADDRESS=127.0.0.1) and serves CRL files under /crl/ on the same tap port (upstream's container uses a separate public 2277 CRL server). Upstream container defaults are frontend 80 (mapped to host 5173) and backend 3737. Renumbered from 18043 (then 18056, then 18062) as the wave50 chain filled: 18062 was claimed by tryton (PR #254, lower number wins the collision), so vaultls takes 18063, the next free sequential tap-facing port in the live census at push time — main holds 18043 error-pages (merged #222), 18044 kanidm, 18045 prefetcharr (merged #226), 18053 hickory-dns, 18054 photoview and 18055 lightrag (merged #241), and open PRs claim 18040 keila (#207), 18041 claper (#209), 18042 taggarr (#208), 18046 whisper-asr-webservice (#223), 18047 soularr (#224), 18048 gamehub-backlog (#239), 18049 stremio-service (#229), 18050 itop (#228), 18051 get-iplayer (#227), 18052 redmine (#230), 18056 overtalkerr (#248), 18057 inbox-zero (#251), 18058 immich-power-tools (#252), 18059 mantisbt (#250), 18060 timetracker (#253), 18061 notifuse (#255) and 18062 tryton (#254); 18037/18038 are rybbit PR #199 internal ports, 18031 is dasharr PR #191's internal backend and 18022 is openregex's internal backend. |
| [`lampa`](#lampa) | `lampa` | `127.0.0.1:18064` | Set with LAMPA_HOST=127.0.0.1 LAMPA_PORT=18064 in the service environment (launcher defaults); the launcher renders an nginx config serving the pinned upstream static site with an index.html fallback. Upstream Docker default is all interfaces on port 8080 (httpd serving the published yumata/lampa tree). Renumbered twice: 18043 was claimed by error-pages PR #222 (earliest pushed, keeps the port) and 18055 by lightrag PR #241, which merged to main before this branch. The live chain at renumber time (16 Dec 2026, verified against main and every open PR branch registry) is 18043 error-pages (main), 18044 kanidm (main), 18045 prefetcharr (main, reserved-only), 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049 stremio-service (PR #229), 18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine (PR #230), 18053 hickory-dns and 18054 photoview (main), 18055 lightrag (main), 18056 overtalkerr (main), 18057 inbox-zero (PR #251), 18058 immich-power-tools (PR #252), 18059 mantisbt (PR #250), 18060 timetracker (PR #253), 18061 notifuse (PR #255), 18062 tryton (PR #254) and 18063 vaultls (PR #257), so 18064 is the next free sequential tap-facing port; no live registry claims 18064. 18022/18031/18037/18038 are internal ports of openregex/dasharr/rybbit, not tap-facing. |
| [`glass-keep`](#glass-keep) | `glass-keep` | `127.0.0.1:18065` | Set with API_HOST=127.0.0.1 API_PORT=18065 in the service environment (launcher defaults match). Upstream v1.0.22 hardcodes app.listen(PORT, "0.0.0.0") with no host knob and falls back to the shipped dev-secret JWT default, so Formula/glass-keep.rb applies two minimal documented build-time patches: API_HOST (default 127.0.0.1) selects the listen address, and JWT_SECRET fails closed unless set (never seeded by the formula; supplied via glass-keep.env). Upstream Docker default is 0.0.0.0:8080. 18065 is the next free sequential tap-facing port in the live census at push time (2026-12-16): main holds through 18057 inbox-zero (18053 hickory-dns, 18054 photoview, 18055 lightrag, 18056 overtalkerr, 18057 inbox-zero), and open PR branches claim 18058 immich-power-tools, 18059 mantisbt, 18060 timetracker, 18061 notifuse, 18062 tryton, 18063 vaultls and 18064 lampa; no live registry claims 18065. |
| [`ente-io`](#ente-io) | `ente-io` | `127.0.0.1:18101` | Set with ENTE_HOST=127.0.0.1 ENTE_PORT=18101 in the service environment (launcher defaults). Embedded nginx serves the static Ente Photos app there and reverse-proxies museum API paths (and optionally local S3 bucket paths when ENTE_S3_PROXY_TARGET is set) to the internal museum listener on 127.0.0.1:8080 (ENTE_API_HOST/ENTE_API_PORT, upstream default port 8080); the static public Albums app is served on 127.0.0.1:3002 (ENTE_ALBUMS_HOST/ENTE_ALBUMS_PORT, upstream quickstart default 3002); museum metrics are patched to loopback 127.0.0.1:2112. Upstream compose exposes museum:8080, web:3000/3002 and MinIO:3200; none of the internal ports is tap-facing. Requires external PostgreSQL and S3-compatible storage plus operator-generated ENTE_KEY_ENCRYPTION/ENTE_KEY_HASH/ENTE_JWT_SECRET (never bundled). 18101 is the assigned wave54c port block (outside the former 18000-18099 range, which reserved_range now extends to 18199). |
| [`grimmory`](#grimmory) | `grimmory` | `127.0.0.1:18102` | Set with SERVER_ADDRESS=127.0.0.1 SERVER_PORT=18102 in the service environment (Spring Boot server.address/server.port; launcher defaults match). Upstream Docker default binds all interfaces on 6060. A MariaDB database is required and external to the formula (MariaDB is the only supported database because the pinned jar bundles only the MariaDB JDBC driver): DATABASE_URL (default jdbc:mariadb://127.0.0.1:3306/grimmory), DATABASE_USERNAME (default grimmory) and the operator-supplied DATABASE_PASSWORD (never seeded); Spring Boot has no editable config file, all settings are environment variables. Flyway migrations embedded in grimmory.jar run at startup. APP_PATH_CONFIG and APP_BOOKDROP_FOLDER default under var/grimmory. 18102 is this wave's assigned tap port (outside the original 18000-18099 sequential range, which is extended to 18199). |
| [`adsb-feeder-image`](#adsb-feeder-image) | `adsb-feeder-image` | `127.0.0.1:18103` | Set with ADSB_FEEDER_IMAGE_HOST=127.0.0.1 ADSB_FEEDER_IMAGE_PORT=18103 in the service environment (launcher defaults; the launcher seeds AF_WEBPORT=18103 into the runtime base config/.env on first run and passes ADSBIM_HOST/ADSBIM_PORT to the patched Flask setup app). Upstream app mode listens all interfaces on 1099 (80 on image builds); the loopback bind is the safe default. The Flask setup stack drives upstream Docker Compose feeder containers (not bundled; Docker Engine + Compose plugin and USB/network SDR hardware required). Many upstream scripts hardcode /opt/adsb, so the standalone LXC pins the runtime base there. 18103 is assigned to wave54c (ProxmoxVE issue #577) in the 18000-18199 reserved range. |
| [`owntone`](#owntone) | `owntone` | `127.0.0.1:18104` | Set in the editable var/owntone/owntone.conf seeded on first run from the pristine pkgshare sample (`general { bind_address = "127.0.0.1" }` and `library { port = 18104 }`); the service block passes OWNTONE_VAR=var/owntone and OWNTONE_CONFIG=var/owntone/owntone.conf and runs owntone -f. Upstream defaults to all interfaces on port 3689. The sample also enables the upstream-default loopback websocket (3688) and MPD (6600) listeners; neither is tap-facing and both can be disabled by setting their port to 0 in the config. 18104 is assigned to this wave54c leaf (issue #573) and is unique in this registry. |
| [`cloudflare-mesh`](#cloudflare-mesh) | `cloudflare-mesh start` | `127.0.0.1:18106` | Reserved only: the Cloudflare Mesh node connector opens no listening socket (outbound Cloudflare One Client connector; local warp-svc IPC is root-only), so nothing listens on 18106; the service runs `cloudflare-mesh start` to enroll/connect via warp-cli and follow `warp-cli --listen`. Upstream is the proprietary Cloudflare One Client `cloudflare-mesh` Debian package from pkg.cloudflareclient.com; this tap installs only a text-keg orchestration wrapper and requires an operator Cloudflare Zero Trust Mesh node token in a mode-0600 env file (MESH_NODE_TOKEN). |
| [`gerbera`](#gerbera) | `gerbera` | `127.0.0.1:18107` | Set in the editable var/gerbera/config.xml (`<ip>127.0.0.1</ip>`, `<port>18107</port>`; the pkgshare copy is the pristine packaged sample, and the launcher seeds the editable copy on first run with a generated admin password, mode 600); the brew service runs the launcher which passes -c var/gerbera/config.xml. Upstream Gerbera documents ports >=49152 and defaults to an auto-selected port on a network interface, but libupnp 22.4.1 removed the >=49152 restriction and this pinned 3.3.0 build binds 127.0.0.1:18107 (verified). UI accounts are enabled (admin + generated password). SSDP discovery uses UDP 1900 and a loopback bind does not advertise on the LAN; set <ip> to a specific LAN interface address (Gerbera cannot bind 0.0.0.0). 18107 is the second-wave tap assignment for ProxmoxVE issue #553 (wave54c, 18000-18199 reserved range). |
| [`airconnect`](#airconnect) | `airupnp / aircast` | `127.0.0.1:18108` | Reserved only: AirConnect is an AirPlay discovery/bridge daemon with no web UI or fixed management HTTP listener, so nothing binds 18108. It listens for mDNS on UDP 5353, opens the UPnP discovery socket at/above UDP 49152, and allocates dynamic RTSP/HTTP/RTP ports per bridged player; it must sit on the same LAN segment as the players and AirPlay clients (multicast/NAT requirements are documented in the formula caveats). AirConnect has no host/port knob for 18108; upstream -b selects the network interface/UPnP port. 18108 is registry bookkeeping only (assigned by the issue #552 wave), not a tap-facing bind. |
| [`pydio-cells-home`](#pydio-cells-home) | `cells start` | `127.0.0.1:18109` | Set with CELLS_SITE_BIND=127.0.0.1:18109 and CELLS_SITE_NO_TLS=true in the service environment (the tap formula pins CELLS_WORKING_DIR to var/cells; config lives in that working dir's pydio.json). Upstream default is all interfaces on 8080 with a self-signed certificate. Honest bind limitation: upstream 4.4.19's Caddy adapter converts the site address into a host matcher and emits `listen :18109` in its generated Caddy JSON, so the gateway listener actually binds all interfaces despite the 127.0.0.1 site bind; restrict port 18109 with a host firewall and/or put a TLS reverse proxy in front. Internal Cells gRPC binds loopback 127.0.0.1. Requires an external MySQL 5.7+ (except 8.0.22) or MariaDB 10.3+ database. 18109 is assigned by the wave54c port map, extending the tap-facing reservation to 18100-18199. |
| [`brave-sync-server`](#brave-sync-server) | `brave-sync-server` | `127.0.0.1:18110` | Set with BRAVE_SYNC_SERVER_HOST=127.0.0.1 BRAVE_SYNC_SERVER_PORT=18110 in the editable var/brave-sync-server/brave-sync-server.env (launcher defaults; GOSYNC_LISTEN_ADDR overrides both). Upstream server/server.go hardcodes port ':8295' on all interfaces with no env knob, so the formula patches that single line to read GOSYNC_LISTEN_ADDR (falling back to upstream's ':8295'); the launcher composes GOSYNC_LISTEN_ADDR from HOST:PORT and defaults loopback 127.0.0.1:18110. Requires external DynamoDB (AWS_ENDPOINT/AWS_* + TABLE_NAME, upstream schema schema/dynamodb/table.json incl. ClientIDDataTypeMtimeIndex GSI and ExpirationTime TTL) and Redis (REDIS_URL parsed as an address list with no AUTH; ENV=local selects the standalone client); neither datastore is bundled by the formula, while the LXC installer provisions DynamoDB Local and loopback Redis in-container. Upstream default is all interfaces on 8295. |
| [`proxmenux`](#proxmenux) | `proxmenux` | `127.0.0.1:18111` | Set with PROXMENUX_MONITOR_HOST=127.0.0.1 PROXMENUX_MONITOR_PORT=18111 in the service environment (launcher defaults match; the formula patches upstream flask_server.py, which hardcodes host '::' and port 8008, to honor these env vars). The Monitor UI is built from source with a source patch making browser API/WebSocket calls use the page's actual port when not standard 80/443 (fallback 18111), so a non-default port also works when the browser reaches the dashboard on that same port; standard-port reverse proxies use relative URLs. Upstream's PVE webhook loopback listener stays on 127.0.0.1:8009. Admin/state paths are rewritten from upstream /usr/local/share/proxmenux and /var/log, /var/lib, /var/run under proxmenux, and /etc/proxmenux to PROXMENUX_HOME (var/proxmenux in the keg, <package>/var/proxmenux standalone, /opt/proxmenux/var/proxmenux in the LXC env file). The standalone package is script-only (shell launcher over built Monitor tree + pinned cp313 wheels), not a native binary wrapped by the launcher. ProxMenux's host-management features require a real Proxmox VE host; in an LXC/non-PVE host only the Monitor dashboard and local menu parts work. |
| [`bigbluebutton`](#bigbluebutton) | `bigbluebutton up` | `127.0.0.1:18112` | Set with BIGBLUEBUTTON_HOST=127.0.0.1 BIGBLUEBUTTON_PORT=18112 in the launcher/service environment (the rendered compose adds <host>:<port>:48087 to the nginx service next to upstream's 127.0.0.1:48087:48087 mapping). Upstream's documented external-reverse-proxy port is 48087; the fresh seed disables upstream's automatic HTTPS proxy and coturn (ENABLE_HTTPS_PROXY=false, ENABLE_COTURN=false) so the default loopback stack does not bind 80/443 or public UDP ports; enable them in the editable .env for public classrooms. The Docker Compose stack also publishes upstream 127.0.0.1:48081/48082 and host-network media ports. 18112 is the wave54c assigned port (18101-18158 range reserved for wave54c leaves; reserved_range widened accordingly). |
| [`tldraw`](#tldraw) | `tldraw` | `127.0.0.1:18113` | Set with TLDRAW_HOST=127.0.0.1 TLDRAW_PORT=18113 in the service environment (launcher defaults); one Node 24 process serves the built tldraw client and the sync/upload/unfurl API. Upstream's simple-server-example hardcodes 127.0.0.1:5858 and runs the Vite dev client separately; the formula's documented packaging shims read TLDRAW_HOST/TLDRAW_PORT/TLDRAW_STATIC_DIR and serve the production client from the same origin. 18113 is this package's assigned port in the new 18101+ block; the reserved_range upper bound is extended from 18099 to 18199 so the registry and consistency checks cover it. |
| [`jellyfin-vue`](#jellyfin-vue) | `jellyfin-vue` | `127.0.0.1:18114` | Set with JELLYFIN_VUE_HOST=127.0.0.1 JELLYFIN_VUE_PORT=18114 in the service environment (launcher defaults rendered into the nginx listen directive). Jellyfin Vue is a pure static browser SPA with no server of its own: upstream's Docker nginx listens on port 80; this tap launcher serves the pinned static site with the brew nginx on loopback 127.0.0.1:18114. Runtime /config.json is rendered under var/jellyfin-vue/run/nginx from DEFAULT_SERVERS / HISTORY_ROUTER_MODE / DISABLE_SERVER_SELECTION (or copied verbatim from JELLYFIN_VUE_CONFIG_FILE). Port 18114 is the wave54c assigned sequential tap-facing port; the tap reserved range is widened to 18000-18199 for the wave54c ports. |
| [`psono`](#psono) | `psono` | `127.0.0.1:18115` | Set with PSONO_HOST=127.0.0.1 PSONO_PORT=18115 in the service environment (launcher defaults passed to daphne -b/-p). Upstream Docker default binds 0.0.0.0:80. Requires an external PostgreSQL database (PSONO_DATABASE_URL) and operator-supplied Psono secrets/settings under PSONO_HOME/.psono_server/settings.yaml (mode 600); the API server only, web/admin clients are separate upstream projects. Port 18115 is the wave54c assignment within the reserved range 18000-18099. |
| [`wygiwyh`](#wygiwyh) | `wygiwyh` | `127.0.0.1:18116` | Set with WYGIWYH_HOST=127.0.0.1 WYGIWYH_PORT=18116 in the service environment (launcher defaults; gunicorn binds that address, and the procrastinate worker shares the database rather than a socket). Upstream Docker default is 0.0.0.0:8000. Requires an external PostgreSQL and operator-supplied SECRET_KEY/SQL_DATABASE/SQL_USER/SQL_PASSWORD via the service env file; the launcher runs migrate/setup_users/setup_oauth at start. Port 18116 is the wave54c tap assignment (reserved range extended to 18199 for the wave54c batch). |
| [`koito`](#koito) | `koito` | `127.0.0.1:18117` | Set with KOITO_BIND_ADDR=127.0.0.1 KOITO_LISTEN_PORT=18117 in the service environment (launcher defaults; upstream defaults to 0.0.0.0:4110). Upstream has no host knob name but honors KOITO_BIND_ADDR/KOITO_LISTEN_PORT; the launcher validates both and exports them. Assigned tap port 18117 for this wave; no external database is needed (SQLite under KOITO_CONFIG_DIR, default var/koito/config) and the host must provide libvips.so.42 for the Go server. The service env file must supply KOITO_DEFAULT_PASSWORD (>=8 chars); plain HTTP only, front with a TLS reverse proxy. |
| [`koha`](#koha) | `koha serve` | `127.0.0.1:18118` | Set with KOHA_HOST=127.0.0.1 KOHA_PORT=18118 in the service environment (launcher defaults and systemd/brew service match; upstream Debian Apache default is port 80 with internal Plack 8080). 18118 is the wave54c-assigned tap-facing port for Koha (ProxmoxVE issue #460); the text-keg wrapper serves upstream Debian plack.psgi through starman on this one loopback HTTP port and requires host-provided Koha Perl modules (Debian koha-perldeps or CPAN), starman, MariaDB/MySQL and optionally Zebra/memcached. |
| [`huly`](#huly) | `huly` | `127.0.0.1:18119` | Set with HTTP_BIND=127.0.0.1 HTTP_PORT=18119 in the editable per-instance env file (var/huly/huly.env for Homebrew; /opt/huly/huly.env in the LXC) consumed as Docker Compose variables; the compose nginx service publishes ${HTTP_BIND}:${HTTP_PORT}:80 and fronts the Huly UI on 127.0.0.1:18119. Upstream's sample defaults to all interfaces on port 8080. The service runs the multi-container Huly selfhost stack (13 services) via Docker Engine + Compose v2, which Homebrew does not bundle; only nginx is published, the other 12 services stay on the private Compose network. 18119 is the assigned wave54c parallel-leaf port in the extended 18100-18199 tap range. |
| [`ocs-inventory-ng`](#ocs-inventory-ng) | `ocs-inventory-ng` | `127.0.0.1:18120` | Set with OCS_INVENTORY_NG_HOST=127.0.0.1 OCS_INVENTORY_NG_PORT=18120 in the editable etc/ocs-inventory-ng/ocs-inventory-ng.env (standalone: var/ocs-inventory-ng/ocs-inventory-ng.env). The launcher runs nginx on this single loopback port (console at /ocsreports/, static assets, generated /config/config.json) and proxies API paths to gunicorn on a private unix socket. Upstream's compose defaults are the frontend on :8080 and the backend nginx proxy on :80/:443; the legacy 2.x console used Apache on :80. Requires an external PostgreSQL (DB_*), SECRET_KEY and FIELD_ENCRYPTION_KEY. Port 18120 assigned to wave54c; the registry reserved range is extended to 18000-18199. |
| [`xwiki`](#xwiki) | `xwiki` | `127.0.0.1:18121` | Set with XWIKI_HOST=127.0.0.1 XWIKI_PORT=18121 in the service environment (launcher defaults match and render CATALINA_BASE/conf/server.xml; upstream Tomcat default binds 0.0.0.0:8080). 18121 is this wave's assigned tap-facing port; the external PostgreSQL default 127.0.0.1:5432 is not tap-facing. The launcher also honours XWIKI_VAR (default var/xwiki) and DB_HOST/DB_PORT/DB_DATABASE/DB_USER/DB_PASSWORD for the external database. |
| [`invokeai`](#invokeai) | `invokeai-web` | `127.0.0.1:18122` | Set with INVOKEAI_HOST=127.0.0.1 INVOKEAI_PORT=18122 in the service environment (launcher defaults). Upstream default is 127.0.0.1:9090 (the Docker image binds 0.0.0.0:9090). Text-keg script package: the first runtime-creating invocation creates a CPython 3.12 venv under var/invokeai/<backend> and installs the pinned 7.0.0 wheel with CPU torch by default (INVOKEAI_TORCH_BACKEND may select cu130/xpu/rocm7.2 with host-supplied drivers; no GPU driver or passthrough is bundled); state lives under var/invokeai/data (SQLite default, models not bundled). 18122 is this wave's assigned tap port: 180xx is fully claimed on main and in the open wave54c branches (18000-18099 legacy range, extended here to 18000-18199). |
| [`alexandrie`](#alexandrie) | `alexandrie` | `127.0.0.1:18123` | Set with HOST=127.0.0.1 PORT=18123 in the service environment (launcher defaults; the Nuxt server listens there and proxies /api/** same-origin through its Nitro routeRule to the internal Go backend on 127.0.0.1:18201, patched loopback at build time and not tap-facing). Upstream Docker defaults are frontend 8200 and backend 8201. Requires an external MySQL/MariaDB database (DATABASE_HOST/PORT/NAME/USER/PASSWORD) and JWT_SECRET in the service env file; embedded migrations run at backend startup. Optional S3-compatible storage (MINIO_*) is not bundled. 18123 is the wave54c assigned port (the tap reserved range is extended to 18000-18199 for the wave54c allocation, avoiding the existing 18001-18057 chain). |
| [`linuxgsm`](#linuxgsm) | `linuxgsm` | `127.0.0.1:18124` | Reserved only: LinuxGSM is a command-line manager for Linux dedicated game servers (pinned upstream scripts under libexec/linuxgsm-src, per-instance copies under var/linuxgsm/servers/<gameservername>) that opens no listening socket and has no brew service, so nothing listens on 18124. Each game server chooses its own game/query/RCON ports in the per-instance lgsm/config-lgsm/<gameservername>/ config files (upstream defaults vary per game). Game server installs and updates run upstream SteamCMD/download commands only when the operator invokes `<gameservername> install` and require network access. |
| [`musicbrainz-server`](#musicbrainz-server) | `musicbrainz-server` | `127.0.0.1:18125` | Set with MUSICBRAINZ_BIND_HOST=127.0.0.1 MUSICBRAINZ_PORT=18125 MUSICBRAINZ_PUBLIC_HOST=127.0.0.1 in the mode-0600 var/musicbrainz-server/musicbrainz-server.env (the launcher exports upstream MUSICBRAINZ_DOCKER_HOST_IPADDRCOL=127.0.0.1:, MUSICBRAINZ_WEB_SERVER_HOST and MUSICBRAINZ_WEB_SERVER_PORT for the Compose port mapping 127.0.0.1:18125->container 5000; upstream default publishes port 5000 on all interfaces). Text-keg Docker Compose wrapper over upstream metabrainz/musicbrainz-docker v-2026-12-03.0 (web/API, PostgreSQL 18, Valkey 9, mb-solr 4.1.0, indexer); requires Docker Engine with Compose v2 on the host (not bundled). The standalone package is consumed by install/musicbrainz-server-install.sh at this port. 18125 is the wave54c assigned port; the registry range was extended to 18000-18199 for wave54c. |
| [`apache-superset`](#apache-superset) | `apache-superset` | `127.0.0.1:18126` | Set with SUPERSET_BIND_ADDRESS=127.0.0.1 SUPERSET_PORT=18126 in the service environment (launcher defaults). Upstream Docker/Gunicorn default binds 0.0.0.0:8088. External PostgreSQL (metadata database; psycopg2-binary driver bundled) and Redis (cache/Celery) are required; configuration is read from var/apache-superset/superset_config.py via SUPERSET_CONFIG_PATH (mode-600 sample in pkgshare). 18126 is the wave54c assigned port for ProxmoxVE issue #436. |
| [`vert`](#vert) | `vert` | `127.0.0.1:18127` | Set with VERT_HOST=127.0.0.1 VERT_PORT=18127 in the service environment (launcher defaults); the launcher renders an nginx config mirroring upstream nginx/default.conf (SPA try_files fallback, 10M body limit, four security headers) and execs nginx in the foreground. Upstream Docker nginx listens on all interfaces port 80 (published as 3000). Text-only keg: built static SvelteKit site plus launcher; no database, account system, or server-side state. Build-time baked config cannot change without rebuilding: analytics and Stripe donations disabled, default server-side video conversion uses upstream's official vertd at https://vertd.vert.sh (override per browser in Settings > VERTD instance URL or rebuild with PUB_DISABLE_ALL_EXTERNAL_REQUESTS=true). Assigned tap-facing port 18127 for this wave54c leaf; current main services end at 18057 and no other entry in this registry claims 18127. |
| [`moodle`](#moodle) | `moodle` | `127.0.0.1:18128` | Set with MOODLE_HOST=127.0.0.1 MOODLE_PORT=18128 in the service environment or the mode-600 env file at var/moodle/moodle.env (MOODLE_WWWROOT carries the matching public URL); the launcher runs PHP's built-in HTTP server on MOODLE_HOST:PORT through a router at the packaged public/ web root. Moodle has no upstream default port (it is normally served by Apache/nginx on 80/443). External PostgreSQL >= 17 is required and not bundled; MOODLE_DB_PASSWORD is supplied through the mode-600 env file. 18128 is this wave's assigned tap port (outside the original 18000-18099 sequential range, which is extended to 18199). |
| [`jellyplex-watched`](#jellyplex-watched) | `jellyplex-watched` | `127.0.0.1:18129` | Reserved only: JellyPlex-Watched binds no socket (periodic outbound watched-history sync client toward the configured Plex/Jellyfin/Emby hosts), so nothing listens on 18129. The service runs `jellyplex-watched` from etc/jellyplex-watched/config.yaml (YAML_FILE) or the legacy dotenv/JPW_ environment, defaulting to dryrun: true. Assigned tap-facing port 18129 for this package; no other live registry entry claims it. |
| [`farmos`](#farmos) | `farmos` | `127.0.0.1:18130` | Set with FARMOS_HOST=127.0.0.1 FARMOS_PORT=18130 in the service environment (launcher defaults; the embedded nginx frontend proxies PHP to a php-fpm Unix socket under var/farmos/run, so no extra TCP port is opened). Upstream farmos/farmos Docker image serves Apache on port 80. Requires an external PostgreSQL/MariaDB/SQLite database (not bundled) and operator-provisioned web/sites state (settings.php, files). Port 18130 assigned by wave54c (reserved range extended to 18000-18199). |
| [`plausible`](#plausible) | `plausible` | `127.0.0.1:18131` | Set with LISTEN_IP=127.0.0.1 HTTP_PORT=18131 BASE_URL=http://127.0.0.1:18131 in the service environment (launcher defaults match; upstream config/runtime.exs honors LISTEN_IP/HTTP_PORT/PORT/BASE_URL). Upstream default binds 0.0.0.0:8000. Port 18131 is the wave54 parallel-leaf assignment for issue #425 (Heretek-AI/ProxmoxVE), outside the original 18000-18099 reserved range; the formula launcher, service unit and LXC installer all agree on 18131. Requires external PostgreSQL (plausible_db) and ClickHouse (plausible_events_db) plus SECRET_KEY_BASE; neither datastore is bundled in the tap package. |
| [`ory-dockertest`](#ory-dockertest) | `ory-dockertest` | `127.0.0.1:18132` | Reserved only: upstream ory/dockertest v4.0.1 is a Go integration-test library (no daemon, upstream CLI or listening socket), so nothing listens on 18132. The tap helper `ory-dockertest` (version/path/doctor/verify; not an upstream executable) runs on demand against the pinned module source under share/ory-dockertest/module and requires an operator-supplied Go >= 1.25.5 toolchain and Docker daemon (Docker-in-LXC needs nesting; docker socket access is root-equivalent). 18132 is this wave's assigned tap port (outside the original 18000-18099 sequential range, which is extended to 18199). |
| [`readur`](#readur) | `readur` | `127.0.0.1:18133` | Set with SERVER_ADDRESS=127.0.0.1:18133 or SERVER_HOST=127.0.0.1 SERVER_PORT=18133 in the service environment (launcher defaults match; SERVER_ADDRESS is upstream's combined host:port override). Upstream default is 0.0.0.0:8000. Requires an external PostgreSQL (DATABASE_URL or POSTGRES_* via the service env file); embedded SQLx migrations run at startup. OCR needs tesseract, leptonica, poppler and ocrmypdf on PATH; legacy .doc needs optional antiword/catdoc (not Homebrew formulae). The standalone package pins exact version 3.1.6 because the per-package releases-shaped manifest makes latest resolution fail closed. |
| [`sillytavern`](#sillytavern) | `sillytavern` | `127.0.0.1:18134` | Set in the seeded editable config (listen: true, listenAddress.ipv4: 127.0.0.1, port: 18134, basicAuthMode: true with generated basicAuthUser admin credentials; the pkgshare copy is the seed template and default-config.yaml is the pristine upstream sample); the launcher seeds the editable copy on first run, mode 600, and passes --configPath/--dataRoot. Upstream Docker default is all interfaces on port 8000 with basicAuthMode false. Front public/LAN use with your own TLS reverse proxy (the server has no TLS listener enabled). Port 18134 is the assigned wave54c tap-facing port for issue #417; reserved_range is widened to 18000-18199 to cover the 181xx wave allocations. |
| [`distributed-llama`](#distributed-llama) | `distributed-llama` | `127.0.0.1:18135` | Set with DLLAMA_HOST=127.0.0.1 DLLAMA_PORT=18135 in the service environment (launcher defaults; dllama-api also accepts --host/--port). Upstream dllama-api default is 0.0.0.0:9990. The API has no authentication and no TLS listener; keep the loopback bind behind a TLS reverse proxy. Model weights and tokenizers are not bundled (operator-supplied DLLAMA_MODEL/DLLAMA_TOKENIZER). Assigned 18135 for ProxmoxVE issue #416 in the wave54c extended reserve 18100-18199; the original 18000-18099 block is held by earlier waves. |
| [`hypermind`](#hypermind) | `hypermind` | `127.0.0.1:18137` | Set with HOST=127.0.0.1 PORT=18137 in the service environment (launcher defaults match). The formula applies a minimal packaging patch to src/web/server.js so the Express listener honours HOST and defaults to loopback; upstream's app.listen(PORT) has no host knob and otherwise binds all interfaces. Upstream Docker default is 0.0.0.0:3000. Stateless Node 24 service: no database, accounts, or operator secrets; the P2P node identity is generated in memory per start and counts reset on restart. Front with a TLS reverse proxy. 18137 is this wave's assigned tap port (the reserved range is extended to 18199 for the parallel 181xx assignments). |
| [`minecraft-server`](#minecraft-server) | `minecraft-server` | `127.0.0.1:18138` | Set server-ip=127.0.0.1 and server-port=18138 in the editable var/minecraft-server/server.properties (the pkgshare copy is the pristine packaged sample; the launcher seeds the editable copy on first run and the LXC installer pins it at /opt/minecraft-server/var/minecraft-server/server.properties); the launcher cds there and runs `java -jar share/minecraft-server/server.jar nogui`. Upstream's default is 0.0.0.0:25565. The Java Edition protocol has no TLS listener (plain TCP); query and RCON are disabled in the sample. Assigned port 18138 for ProxmoxVE issue #412; the tap reserved_range now covers 18000-18199 so wave54c-assigned ports validate alongside the earlier 180xx services. |
| [`janitorr`](#janitorr) | `janitorr` | `127.0.0.1:18139` | Reserved only: Janitorr binds no socket. The Spring Boot app uses spring-boot-webmvc without an embedded servlet container (upstream README: no ports need to be published; verified live: the process opens no listening port), so nothing listens on 18139. The daemon runs `janitorr`, a scheduled cleanup toward external Radarr/Sonarr/Jellyseerr/Jellyfin/Emby/stats services configured in var/janitorr/application.yml; all clients are disabled in the seeded sample. Tap port 18139 assigned to issue #411. |
| [`diskover-ce`](#diskover-ce) | `diskover-ce` | `127.0.0.1:18140` | Set with DISKOVER_CE_HOST=127.0.0.1 DISKOVER_CE_PORT=18140 in the service environment; the launcher passes them to `php -S`. Upstream's nginx sample listens on port 8000. Wave54c assigned 18140 in the extended 18100-18199 block to avoid collisions with open 180xx registrations; front non-loopback binds with a TLS reverse proxy. |
| [`misp`](#misp) | `misp` | `127.0.0.1:18141` | Set with MISP_HOST=127.0.0.1 MISP_PORT=18141 in the per-service environment (the launcher defaults match and the brew service block pins the same loopback bind). Upstream's install guides front MISP with Apache/nginx + php-fpm on 443/80; this package serves the PHP app through PHP's built-in HTTP server on the registry port, so front it with your own TLS reverse proxy for non-loopback use. |
| [`surfsense`](#surfsense) | `surfsense` | `127.0.0.1:18142` | Set with SURFSENSE_HOST=127.0.0.1 SURFSENSE_PORT=18142 in the service environment or private mode-0600 env file (launcher defaults; the launcher renders the upstream Caddyfile plain listener as http://HOST:PORT and rejects the upstream privileged :80/:443 TLS modes). Upstream Docker publishes port 4929 -> container :80 (SURFSENSE_BIND default 0.0.0.0). Wave54 assigned port 18142 (reserved range extended to 18000-18199). Local SQLite data lives under SURFSENSE_VAR/data; no external PostgreSQL/Redis is required in v2.4.0. |
| [`opencti`](#opencti) | `opencti` | `127.0.0.1:18143` | Set with APP__PORT=18143 and APP__BASE_URL (e.g. http://127.0.0.1:18143) in the service environment (launcher defaults match). Upstream's httpServer.listen(PORT) has no bind-host knob, so the platform listens on ALL interfaces on APP__PORT (not loopback-only): front it with your own TLS reverse proxy and/or a firewall on a trusted network. Upstream Docker default is 4000. 18143 is the wave54c assigned tap-facing port in the new 181xx range (registry reserved_range extended to 18000-18199); Elasticsearch 8.x/OpenSearch, Redis, RabbitMQ and S3/MinIO/Silo are external and not bundled. |
| [`deepdetect`](#deepdetect) | `deepdetect-serve` | `127.0.0.1:18144` | Set with DEEPDETECT_HOST=127.0.0.1 DEEPDETECT_PORT=18144 in the service environment (launcher defaults). The service is a loopback HTTP facade over the official deepdetect-cpu Python wheel runtime: upstream v0.30.2 publishes no standalone Linux dede server binary (the C++ dede REST server is Docker-only, default localhost:8080) and the official wheel provides the embedded runtime plus the deepdetect CLI. First launch creates a Python 3.12 venv under var/deepdetect/cpu (pinned wheel SHA256 + PyTorch 2.12.1 CPU, network required). 18144 is the wave54c assigned port (reserved range extended to 18000-18199); front public use with a TLS reverse proxy. |
| [`web-opendronemap`](#web-opendronemap) | `web-opendronemap` | `127.0.0.1:18145` | Set with WEBODM_HOST=127.0.0.1 WEBODM_PORT=18145 in the service environment (launcher defaults). Upstream Docker image listens on 8000 behind nginx (WO_PORT maps the host port); this launcher binds nginx to the tap port and proxies to Gunicorn over a private Unix socket under var/webopendronemap/run. External PostgreSQL 18, Redis/Valkey (WO_BROKER) and an ODX processing node (webodm/nodeodx; WO_DEFAULT_NODES defaults 0) are required and not bundled. 18145 is this wave54c leaf's assigned port; live-registry uniqueness was checked at push time. |
| [`mythtv`](#mythtv) | `mythbackend` | `127.0.0.1:18146` | Set with MYTHTV_HOST=127.0.0.1 MYTHTV_PORT=18146 MYTHTV_PROTOCOL_PORT=18147 in the service environment (mythbackend launcher defaults, passed as session -O overrides for ListenOnAllIps=0, AllowLinkLocal=0, IPv6Support=0, BackendServerIP/BackendStatusPort/BackendServerPort/MasterServerName). 18146 is the assigned tap-facing loopback port (HTTP status and services API, GET /Status/GetStatus); the Myth protocol listener on 127.0.0.1:18147 is internal and not tap-facing. Upstream defaults bind all interfaces on 6544 (status) and 6543 (protocol). MySQL/MariaDB and config.xml credentials are external/operator-supplied; the backend is headless (no mythfrontend GUI). |
| [`chandra-ocr`](#chandra-ocr) | `chandra_app` | `127.0.0.1:18147` | Set with CHANDRA_HOST=127.0.0.1 CHANDRA_PORT=18147 in the operator env file var/chandra-ocr/chandra-ocr.env (sourced by the launchers; the formula service block also pins 127.0.0.1:18147). Upstream viewer default is 127.0.0.1:8000. The viewer has NO authentication and serves plain HTTP, so keep it loopback or front it with a TLS reverse proxy. 18147 is this wave's assigned tap port. OCR inference is external: the default vllm method needs a reachable OpenAI-compatible vLLM server (VLLM_API_BASE/VLLM_API_KEY/VLLM_MODEL_NAME) serving datalab-to/chandra-ocr-2; no vLLM server, model weights, or hf extra (torch/transformers, multi-GB) are bundled. GET /info is the local liveness probe and works without a backend. |
| [`openhands`](#openhands) | `openhands` | `127.0.0.1:18148` | Set with PORT=18148 OH_BIND_HOST=127.0.0.1 in the service environment (launcher defaults; upstream's Docker/ingress default is 8000). The keg is the built Agent Canvas static frontend plus launcher; the agent-server (1.69.0) and automation (1.40.0) services are fetched from PyPI by uvx on first launch. Internal loopback ports are 18149 (agent-server), 18150 (automation), 18152 (static frontend, distinct from artwork-uploader-for-plex's tap port 18151) and 19149 (bundled editor, reached under /vscode on the same origin); none is tap-facing. 18148 is the wave54c assigned port outside the former 18000-18099 sub-range (reserved_range extended to 18199 for the parallel wave allocation). |
| [`artwork-uploader-for-plex`](#artwork-uploader-for-plex) | `artwork-uploader-for-plex` | `127.0.0.1:18151` | Assigned wave54c port 18151 (outside the older 18000-18099 sequential block). Set with ARTWORK_UPLOADER_HOST=127.0.0.1 and ARTWORK_UPLOADER_PORT=18151 in the service environment (launcher defaults; the launcher passes --port 18151). Upstream core/constants.py hardcodes DEFAULT_WEB_HOST = 0.0.0.0 and port 4567 with no --host flag or env knob, so the formula patches the staged artwork_uploader.py to honor ARTWORK_UPLOADER_HOST with a 127.0.0.1 default. Authentication is OFF upstream by default; enable Basic Auth/OIDC in the web UI before exposing beyond loopback and front public use with a TLS reverse proxy. Plex is external (base URL/token from the UI); state lives under var/artwork-uploader-for-plex (config.json mode 600 holds the Plex token, OIDC secret, webhook token and auth hash). |
| [`bookshelf`](#bookshelf) | `bookshelf` | `127.0.0.1:18153` | Set with Readarr__Server__BindAddress=127.0.0.1 and Readarr__Server__Port=18153 in the service environment (launcher defaults match; environment values override config.xml). Upstream default binds * on port 8787. Assigned port 18153 by the wave worktree ledger (unique among registered services; main's 18055 is lightrag and 18056 is overtalkerr). Embedded SQLite databases live under var/bookshelf by default; PostgreSQL is optional and external via Readarr__Postgres__* variables (create readarr-main, readarr-log and readarr-cache beforehand; on multi-user hosts keep Readarr__Postgres__Password out of the brew-services env file, since Homebrew copies its values into the mode-0644 generated systemd user unit, and run bookshelf directly from a shell-sourced mode-600 env file instead, never storing the password in config.xml). Complete the first-run setup in the web UI immediately, enable authentication before any non-loopback use and front the loopback port with a TLS reverse proxy; a fresh install has no authentication method and accepts anonymous requests until one is set. |
| [`m3u-editor`](#m3u-editor) | `m3u-editor` | `127.0.0.1:18154` | Text-keg Docker Compose wrapper: the launcher publishes the editor container on M3U_EDITOR_BIND_HOST:APP_PORT (default 127.0.0.1:18154; upstream default publishes 0.0.0.0:36400 for LAN players). proxy mode (default) runs the pinned sparkison/m3u-editor:0.14.9 + sparkison/m3u-proxy:0.5.3 + redis:alpine3.22 Compose stack; aio mode runs the single editor container. Requires Docker Engine with the Compose v2 plugin on the host. Assigned wave54c port 18154 (the earlier assessment recorded 18055 as unreserved when no formula was proposed). |
| [`thirteen-footladder`](#thirteen-footladder) | `thirteen-footladder` | `127.0.0.1:18156` | Set with THIRTEEN_FOOTLADDER_HOST=127.0.0.1 THIRTEEN_FOOTLADDER_PORT=18156 in the service environment (launcher defaults; gunicorn --bind 127.0.0.1:18156 portable:app, one worker). Upstream Docker default binds 0.0.0.0:5000. Python Flask app with CPython 3.13 wheels; unauthenticated arbitrary-URL fetcher and paywall-bypass proxy (Googlebot UA + Freedium/archive fallbacks), so keep loopback and front with TLS reverse proxy plus access control if exposed. Homebrew formula/package key is thirteen-footladder because formula class names cannot start with a digit; ProxmoxVE script slug remains 13-footladder. Port 18156 is the wave54c assigned reserved-range port (range extended to 18000-18199 for this wave). |
| [`librebooking`](#librebooking) | `librebooking` | `127.0.0.1:18157` | Set with LIBREBOOKING_HOST=127.0.0.1 LIBREBOOKING_PORT=18157 in the service environment (launcher defaults); the launcher renders an nginx config (docroot is the project root, upstream requires the public URL to include /Web/) serving the mutable app tree materialized at var/librebooking/app, with php-fpm on a unix socket under var/librebooking/run/php-fpm.sock (not a tap-facing port). Upstream is tested on Apache >= 2.4 (nginx is the documented-possible equivalent, not upstream-tested) with an external MySQL >= 8.0 / MariaDB >= 10.6 database, which is not bundled. Port 18157 is the wave54c assigned tap-facing port for this leaf (the prior draft's 18055 was claimed by open lampa/lightrag branches before this branch's push; reserved range expanded to 18199 to cover the assigned 181xx block). |
| [`pipped`](#pipped) | `pipped` | `127.0.0.1:18158` | Set with PIPPED_HOST=127.0.0.1 PIPPED_PORT=18158 in the service environment (launcher defaults); the launcher's nginx routes three hostnames on that one loopback port (PIPPED_FRONTEND_HOST, PIPPED_API_HOST, PIPPED_PROXY_HOST) to the internal backend (PORT in the editable etc/pipped/config.properties, default 18259; upstream has no host knob and binds all interfaces), the internal proxy on 127.0.0.1:18260 (PIPPED_PROXY_PORT) and the bg-helper on 127.0.0.1:18261 (PIPPED_BG_HELPER_PORT). Upstream Docker AIO default is one host-routed port 8080. 18158 is the wave54c assigned tap-facing port for pipped (renumbered from the earlier wave50 attempt's 18043, which error-pages now holds on main); 18101-18158 are the wave54c leaf slots and 18259-18261 are pipped's internal ports and must not be reused as tap-facing. |
| [`crucible`](#crucible) | `crucible serve` | `127.0.0.1:18159` | Set with --host 127.0.0.1 --port 18159 in the formula service block (crucible serve <checkpoint>; upstream default is 127.0.0.1:8790). The service expects the model checkpoint at var/crucible/model and sets CRUCIBLE_PLE_HOST=1; no model weights are bundled. The standalone ProxmoxVE installer uses its own crucible-serve systemd wrapper with CRUCIBLE_PORT (upstream default 8790) under /opt/crucible/current, where bin/crucible auto-discovers lib/libcrucible_*.so through the lib/crucible/ relative symlinks. Reassigned from 18065 to 18159 on 2026-12-16 to resolve the port collision with open PRs #273 artlite and #274 glass-keep, both of which claimed 18065; glass-keep keeps 18065 because its ProxmoxVE installer already targets that port, so crucible moves to 18159. |
| [`artlite`](#artlite) | `artlite-server` | `127.0.0.1:18160` | Set with ARTLITE_HOST=127.0.0.1 ARTLITE_PORT=18160 in the service environment (wrapper defaults passed to upstream as --host/--port; explicit --host/--port flags win). Router mode serves every GGUF model under var/artlite/models (ARTLITE_MODELS_DIR override; upstream default ~/.artlite/models) and the server API has no API key by default. Upstream default is 127.0.0.1:8080. Renumbered from 18065 to 18160 to resolve a wave53c port collision: crucible (PR #264) moved from 18065 to 18159 and glass-keep (PR #274) keeps 18065 because its ProxmoxVE installer already targets 18065. 18160 is the next free sequential tap-facing port after 18159. Requires an AMD XDNA 2 NPU (/dev/accel/accel0, amdxdna), Python 3.12-3.14, uv, cmake >= 3.20, a C++23 compiler, pkg-config and libdrm development files for first-run uv sync; no models are bundled. |
<!-- END GENERATED: port-registry -->

## Updating

```bash
brew update
brew outdated
brew upgrade
brew upgrade gufo
```

`brew update` refreshes the tap; `brew outdated` lists formulae with newer versions; `brew upgrade` upgrades everything; `brew upgrade <formula>` upgrades one formula. If you installed a non-default variant, reinstall it with the same options after the upgrade.

## Troubleshooting

### General checks

```bash
brew doctor
brew --prefix
brew info heretek-ai/tap/gufo
brew reinstall gufo
```

If the tap metadata is stale or a formula is missing:

```bash
brew untap heretek-ai/tap && brew tap heretek-ai/tap
```

Then reinstall or re-trust the formula.

### Trust errors

If Homebrew reports that a tap or formula is untrusted, trust the narrowest entry that satisfies the install:

```bash
brew trust --formula heretek-ai/tap/gufo
# or, for every item in the tap:
brew trust --tap heretek-ai/tap
```

A fully qualified `brew install heretek-ai/tap/gufo` trusts only `gufo`. Aliases require trust for the canonical formula, not the alias.

### Missing ROCm or CUDA

- **ROCm:** verify that `$HOMEBREW_ROCM_PATH/include/hip/hip_runtime.h` exists, or that `/opt/rocm-nightly` or `/opt/rocm` contains it. Then reinstall with `HOMEBREW_ROCM_PATH` set.
- **CUDA:** verify that `nvcc --version` works and that the toolkit is at `/usr/local/cuda` or pointed to by `HOMEBREW_CUDA_PATH`, `CUDA_HOME`, or `CUDA_PATH`. Only `kyojin --with-cuda` and `project-maya --with-cuda` consume it.
- **Options ignored:** if a bottle was poured, reinstall with `--build-from-source` and the option.

### Service and linkage issues

```bash
brew services info gufo
tail -n 100 "$(brew --prefix)/var/log/gufo.log"
ldd "$(brew --prefix)/opt/gufo/bin/gufo"
```

If a source-built binary cannot find `libamdhip64.so` after an SDK change, rebuild it with the current `HOMEBREW_ROCM_PATH`. If a macOS binary cannot resolve a dylib, check `otool -L` and reinstall.

### Documentation

```bash
brew help
man brew
```

More documentation: <https://docs.brew.sh>, including [Tap Trust](https://docs.brew.sh/Tap-Trust) and [How to Create and Maintain a Tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap).

## Maintenance and contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the branch and pull-request flow, formula conventions, local verification commands, and CI requirements.

Changes land through pull requests; do not push directly to `main`. The publish workflow (`brew pr-pull`) is the only automation that merges reviewed bottles and ledger updates into `main`. The auto-publish workflow dispatches it only for green, same-repository pull requests labelled `autobump`; human pull requests remain manual.

### Local checks

```bash
brew style Formula/ Casks/ cmd/
brew audit --strict --online --tap=heretek-ai/tap
./scripts/test_local_tap.sh
python3 scripts/generate_readme.py --check
pytest tests/ -v
```

`./scripts/test_local_tap.sh` syncs tracked tap paths (including `Casks/`, `cmd/`, and `Brewfiles/`) into Homebrew's tap directory, runs `brew style` on formulae, casks, and commands, runs the strict audit across the tap, checks the generated README tables against the synced metadata, and executes the Python test suites. `pytest tests/ -v` runs the resolver, ledger, formula-update, and validation-harness tests directly.

`README.md` contains generated catalog, cask, port, and hardware tables between `<!-- BEGIN GENERATED: ... -->` markers. Do not edit those tables by hand. Run `python3 scripts/generate_readme.py --write` after changing formulae, casks, the ledger, or [`scripts/port_registry.json`](scripts/port_registry.json); `--check` fails with the stale section names when the README does not match the current metadata. The generator reads live `brew info --json=v2` output and works from any directory.

### CI and pull requests

- [`tests.yml`](.github/workflows/tests.yml) runs `brew test-bot` on macOS and Linux, including hosted CUDA and ROCm bottle jobs on `ubuntu-latest` in `ghcr.io/heretek-ai/brew-cuda` and `ghcr.io/heretek-ai/brew-rocm` when those toolchain images are published. It builds bottles with the GHCR root URL `https://ghcr.io/v2/heretek-ai/tap`, runs the Python suites and ShellCheck, checks `brew style` for `Formula/`, `Casks/`, and `cmd/`, and verifies the generated README.
- After review, publish with the `publish` workflow (`brew pr-pull`) or locally:

```bash
brew pr-pull --tap=heretek-ai/tap --head-sha=<reviewed-head-sha> <pr-number>
```

Passing `--head-sha` makes the publish fail if the pull request head moves after review. The publish workflow also generates build provenance attestations.

### Formula updates and autobump

- Update the pinned revision in the formula and the matching entry in [`.github/upstream-pins.json`](.github/upstream-pins.json) together.
- Review autobump changes against both the pinned source revision and any prebuilt archive URL/SHA256 pair.
- The autobump workflow runs release and livecheck bumps every six hours and commit-tracking or rolling bumps weekly. Both paths run `brew bump --no-fork --open-pr --bump-synced --tap=heretek-ai/tap` or `scripts/update_formulae.py`, open a pull request labelled `autobump`, and require `brew test-bot` to pass.
- Configure the optional GitHub App with the repository variable `vars.APP_CLIENT_ID` and the secret `secrets.APP_PRIVATE_KEY`. The App needs Contents and Pull requests write access (and Issues write to manage the `autobump` label). Without it, the workflows fall back to `secrets.GITHUB_TOKEN`, but pull requests created with that token do not trigger `brew test-bot`; a maintainer must then rerun the tests before auto-publish can act.
- `auto-publish.yml` listens for `brew test-bot` completion and dispatches `publish.yml` only for successful, same-repository pull requests carrying the `autobump` label. It never publishes forks or unlabelled human pull requests.

### Adding or changing a formula

1. Add or edit the formula under [`Formula/`](Formula/).
2. Add the ledger entry and variant policy to [`.github/upstream-pins.json`](.github/upstream-pins.json).
3. Update the documented ports in [`scripts/port_registry.json`](scripts/port_registry.json) and run `python3 scripts/generate_readme.py --write`.
4. Run `brew style`, the strict online audit, the local tap script, and `pytest`.
5. Open a pull request and let `brew test-bot` validate it.

## License and attribution

The tap's own code and automation are licensed under the [MIT License](LICENSE). Each formula remains subject to its upstream project's license. The formula metadata reports:

| License | Formulae |
| :--- | :--- |
| `Apache-2.0` | `apache-superset`, `hipfire`, `nib` |
| `MIT` | `gufo`, `gufo-ds41`, `kyojin`, `libosmos`, `rocm-runtime` |
| `MIT` or `Apache-2.0` | `hickory-dns` |
| `:cannot_represent` | `project-maya` |


`:cannot_represent` means Homebrew's license metadata cannot express the upstream license; consult the upstream repository for the actual terms. The AGPL-3.0-only formulae carry the corresponding source-availability and distribution obligations.

Upstream projects and trademarks belong to their respective authors. Performance figures, model support, and hardware claims are upstream properties, not guarantees from this tap. Measure on your own hardware and review the upstream documentation before relying on a specific model, quantization, or backend.
