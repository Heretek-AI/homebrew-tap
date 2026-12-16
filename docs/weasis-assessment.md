# Weasis packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 240, "[Upstream request] Weasis DICOM
Viewer" (synced from community-scripts/ProxmoxVE discussion 4136; labels
`upstream-request`, `upstream-deferred`).

Verdict: **BLOCKER — do not add a `Formula/weasis.rb`, a `pkg/packages.json`
entry, or a service port.** Weasis is a Java Swing desktop application with
no headless server mode, so a formula here could only fake a daemon that
does not exist. The launcher invocation tested headless (`--help` with
`DISPLAY` unset, see Evidence) fails before any CLI handling; that alone
does not prove every `test do` block impossible — a test could assert only
that installed artifacts exist, without launching the viewer — but there is
no headless server mode or server artifact for such a test to exercise.
No formula was written.

## What Weasis is

Weasis (upstream `nroduit/Weasis`, <https://weasis.org>) is a desktop DICOM
viewer for clinician workstations. It runs standalone on local files, or is
launched on the workstation by a browser/EHR/RIS via the `weasis://`
protocol and pulls studies from an external PACS/VNA over DIMSE, WADO-URI,
or DICOMweb (QIDO-RS/WADO-RS). The server side of that integration is the
PACS (plus optionally a separate gateway, see ViewerHub note below); the
viewer itself is normally the client, initiating C-FIND/C-GET, WADO-URI
and DICOMweb requests. It is not a standalone server and runs no persistent
service. One transient exception matters for connectivity: for C-MOVE
retrievals in v4.8.1 the viewer starts a temporary local DICOM Storage SCP
listener (via `DicomListener`, started by the first series that needs it
and stopped when the batch finishes — see `RetrieveContext` /
`RetrieveTask`) and the PACS opens a separate inbound storage association
back to that listener. A C-MOVE workstation must therefore accept that
inbound PACS connection (listener AE/port come from the node
configuration), unlike C-GET/DICOMweb where objects return over the
viewer's own association. That transient listener is not a standalone
server mode.

## Evidence

- Upstream release `v4.8.1` (2026-11-20) ships only desktop installers:
  `.deb`, `.rpm`, `.msi`, macOS `.pkg`, and `weasis-native.zip` — each a
  `jpackage` bundle with an embedded JRE. There is no server jar, daemon
  tarball, or container image. Source requires Java 25 (`java-version` 25
  in `weasis-parent/pom.xml`).
- The `amd64` `.deb` (`weasis_4.8.1-1_amd64.deb`, 58,328,980 bytes,
  sha256 `1bc3587d642bef263314f64aedb26dc6f0a7031c2396e6e59bf58451667bbbc8`)
  was downloaded and inspected. Control: `Package: weasis`,
  `Version: 4.8.1-1`, `Depends: libc6, xdg-utils, libstdc++6, libgcc1`.
  Payload is `/opt/weasis/bin/Weasis` and `/opt/weasis/bin/Dicomizer`
  (jpackage ELF launchers), a bundled runtime containing `libawt.so`,
  `libjawt.so`, and the `java.desktop` module, and a desktop entry with
  `Terminal=false`, `StartupWMClass=org-weasis-launcher-AppLauncher`, and
  DICOM/`weasis` MIME scheme handling. There is no systemd unit.
- Source entry points are GUI launchers only: `AppLauncher` (Swing main
  frame, FlatLaf look-and-feel) and the Dicomizer launcher. The shared
  launch options include the `java.desktop` JDK module on every platform.
  In v4.8.1, `WeasisLauncher.getGoshArgs` maps `-Dgosh.port=17179` (shipped
  in `launch-options.sh` commonOptions) to a Gogo `telnetd -p 17179 start`
  command when `gosh.args` is empty — an OSGi console socket, not a network
  service. The separate local singleton/second-instance server instead
  binds an automatically allocated loopback port (a `ServerSocket` on
  `127.0.0.1`, port 0, in `Singleton`, recorded in `~/.weasis/singleton`);
  port 17179 is not that singleton socket.
- The `headless` occurrences in upstream source are internal test/library
  guards (for example `GraphicsEnvironment.isHeadless()` checks in cursor
  and UI-core code, and a headless measurement-library API for tests).
  There is no product `--headless`, `--server`, or daemon mode.
- Empirical headless run of the extracted `.deb` payload, with `DISPLAY`
  unset (the bottle-builder and LXC condition), fails before any CLI
  handling — even `--help`:

  ```text
  Exception in thread "main" java.awt.HeadlessException:
  No X11 DISPLAY variable was set,
  or no headful library support was found,
  but this program performed an operation which requires it.
      at java.desktop/java.awt.Desktop.getDesktop(Unknown Source)
      at org.weasis.launcher.WeasisLauncher.loadProperties(WeasisLauncher.java:853)
      at org.weasis.launcher.WeasisLauncher.launch(WeasisLauncher.java:149)
      at org.weasis.launcher.AppLauncher.main(AppLauncher.java:103)
  ```

  Exit code 1.
- Upstream's own Homebrew distribution is a **macOS cask**, not a formula:
  `brew install --cask weasis` (homebrew-cask `Casks/w/weasis.rb`,
  `depends_on :macos`, installs the `.pkg` into `/Applications/Weasis.app`,
  `auto_updates true`). This tap has no `Casks/` directory; it publishes
  headless Linux bottles and standalone LXC packages. Where a formula does
  define a service, `CONTRIBUTING.md:31` requires that `service do` block
  to bind loopback on a reserved `18000-18099` port — but not every formula
  has a service block (for example `Formula/rtorrent.rb:44-51` deliberately
  has none, as an interactive TUI client). The mismatch for Weasis is
  narrower and factual: it has no headless server mode to bottle or serve
  in an LXC at all, and its tested launcher invocation fails headless
  (above). The runtime-packaging-review skill does not add a no-display
  requirement — its read-only-command rule (`.agents/skills/
  runtime-packaging-review/SKILL.md:53`) is that `--help`/`--version`/
  status probes create no runtime directory.

Contrast `Formula/peergos.rb`: also Java, but it packages a headless HTTP
daemon jar with a working `version`/`-help`. Weasis has no equivalent
artifact; wrapping the `.deb` payload in a formula would not create one.

## ViewerHub note (out of scope for issue 240)

Upstream docs describe ViewerHub as the server-side launcher/gateway
companion (successor to weasis-pacs-connector). It lives in a separate
repository (`nroduit/viewer-hub-gateway`, a Spring gateway requiring
Eureka/config-server plumbing, with no releases) and its upstream
documentation presents the Imaging Hub bundle for testing/debugging. It is
not the "Weasis DICOM Viewer" requested in issue 240 and was not assessed
as a drop-in server here; it would need its own request and assessment.

## Supported installer alternatives (on the workstation, not in an LXC)

- macOS: `brew install --cask weasis` (upstream homebrew-cask).
- Linux desktop: the upstream `.deb`/`.rpm` from the v4.8.1 GitHub release,
  Flathub (`io.github.nroduit.Weasis`), Snap (`sudo snap install weasis`),
  or AUR `weasis-bin`.
- Windows: the upstream `.msi` installer.
- Proxmox context: keep the PACS/DICOMweb server (for example Orthanc or
  dcm4chee) in the LXC/VM and install Weasis on the clinician's desktop,
  pointed at that server via DICOMweb/WADO or a `weasis://` launch link.

## Recommendation

Close Heretek-AI/ProxmoxVE#240 as not a server application (consistent
with its `upstream-deferred` label), citing this assessment. Revisit only
if upstream ships a supported headless server mode, or if ViewerHub is
raised as a separate, scoped request.

## Verification performed

- Read issue 240, this tap's `AGENTS.md`, `CONTRIBUTING.md`, the
  runtime-packaging-review skill, and the `pgbackweb`/`fider`/`peergos`
  formulae as exemplars.
- Queried upstream repository and the `v4.8.1` release assets via the
  GitHub API; read the README, license (dual EPL-2.0 OR Apache-2.0), and
  launcher/distribution sources.
- Downloaded and unpacked the `v4.8.1` `amd64` `.deb` in a scratch
  directory; inspected control metadata, payload, and desktop entry.
- Ran the extracted `Weasis` launcher headless (`DISPLAY` unset); recorded
  the `HeadlessException` above.
- Confirmed upstream's Homebrew cask (`Casks/w/weasis.rb`, macOS-only).
