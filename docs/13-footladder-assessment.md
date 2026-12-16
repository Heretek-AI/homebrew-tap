> **Superseded (wave54c, 2026-12-16):** This prior-wave assessment was
> reconsidered for Heretek-AI/ProxmoxVE#333. The package is now implemented
> as `Formula/thirteen-footladder.rb` (Homebrew formula names cannot begin
> with a digit), tap package `thirteen-footladder` 0.5.0 on port 18156, with
> honest MIT/content/ToS and SSRF caveats, and the ProxmoxVE installer at
> `ct/13-footladder.sh` / `install/13-footladder-install.sh`. The factual
> upstream evidence below is preserved as history; the "do not package"
> verdict no longer describes the tap state.

# 13 Foot Ladder (13ft) packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 333, "[Upstream request]
13_footladder" (synced from community-scripts/ProxmoxVE discussion
7906). The synced issue body omits the website and source repository
fields; the upstream discussion gives the website as
`https://github.com/wasi-master/13ft`, which is the upstream assessed
here.

Verdict: **BLOCKER — do not add a `Formula/13ft.rb` (or
`Formula/13-footladder.rb`), a `pkg/packages.json` entry, or a service
port.** The upstream code is genuine and MIT-licensed, and it is also
technically packageable as a loopback Flask/gunicorn service. The
blocker is not feasibility or the code licence: the product's headline
and only purpose is circumventing publishers' paywalls by impersonating
Googlebot, stripping paywall/anti-embedding scripts, and falling back
to archive.today/archive.org/Freedium copies of paywalled articles.
MIT licenses the 13ft code; it does not license the publishers'
article content it re-serves, and it does not authorize deceiving
sites that grant Googlebot crawler access. Bottling and serving that
from this tap — with a "use responsibly" caveat — would distribute a
purpose-built paywall-circumvention tool while claiming ordinary
open-source packaging. A caveat cannot cure purpose. No formula was
written.

## What 13ft is (upstream evidence)

Pinned evidence is the upstream `v0.5.0` source tarball (release
published 2026-09-17; only release asset is a bare `portable.py`;
tarball sha256
`84940dcd009ba8857d2f09d1bfb362c29c03fae4827ae3aab4e95b742df809f4`,
computed locally) and the `main` branch at assessment time
(2026-12-16).

- Upstream README (`wasi-master/13ft`): "It pretends to be GoogleBot
  (Google's web crawler) and gets the same content that google will
  get. Google gets the whole page so that the content of the article
  can be indexed properly and this takes advantage of that." The
  usage walkthrough ends: "Voilà you now have bypassed the paywall
  and ads". The request text itself says the point is reading paid
  articles on sites such as Medium and the New York Times that the
  reader "normally cannot read", while asking readers to support
  creators they benefit from.
- `app/portable.py:82` defines `googlebot_headers` with a mobile
  Chrome user agent suffixed `(compatible; Googlebot/2.1;
  +http://www.google.com/bot.html)`. This is not a generic browser
  header: it claims to be Google's crawler, from an IP address that
  is not Google's.
- `app/portable.py:843` `bypass_paywall()` fetches the target URL
  with those headers (`requests.get(url, headers=googlebot_headers`,
  line 862). On challenge/block pages it falls back to Freedium
  ("Freedium is a Medium-specific paywall bypass service", line 758),
  a Wayback snapshot (line 784), and archive.today mirrors
  (line 809) — i.e. when the live site refuses, it serves someone
  else's archived copy of the paywalled page instead.
- `process_html_document()` (line 607) rewrites the fetched page for
  re-serving from the 13ft origin: it overwrites `<base>` to the
  publisher's origin, decomposes anti-embedding/frame-busting
  scripts, and removes site-specific paywall/advertising scripts
  (e.g. Seattle Times user-messaging/advertising bundles) and lock
  styles.
- The HTTP surface is an unauthenticated arbitrary-URL fetcher:
  `POST /article` takes a `link` form field (line 1017) and
  `GET /<path>` treats the path remainder as the target URL
  (line 1036); either way the server fetches it server-side. There
  is no subscription, credential, or entitlement input anywhere —
  bypass is the function, not an incidental side effect.
- Binding: `__main__` hardcodes `app.run(host="0.0.0.0", port=PORT or
  5000)` (line 1065) and `app/gunicorn.conf.py` binds
  `0.0.0.0:$PORT`. Upstream Docker exposes `5000:5000`. The README's
  systemd/Apache examples put it behind a public virtual host.

## Licence and terms, stated honestly

- **Code licence: MIT.** `LICENSE` in the tarball is the standard MIT
  text, copyright Wasi Master (2022); GitHub's licence detection for
  `wasi-master/13ft` agrees (`MIT`). Runtime dependencies in
  `requirements.txt` are also permissive projects (Flask,
  beautifulsoup4, gunicorn, requests), all unpinned upstream. A
  formula could honestly declare `license "MIT"` for the code it
  bottles. That part is not the problem.
- **MIT does not license what 13ft serves.** The HTML 13ft re-serves
  is publishers' copyrighted article content, fetched precisely
  because the publisher put it behind a paywall. Nothing in upstream's
  MIT grant conveys rights in Medium/NYT/etc. articles, and upstream
  claims none.
- **The access method is deceptive by design.** Sites serve the full
  text to Googlebot for search indexing on the basis of crawler
  identity. Spoofing that identity to obtain the unpaywalled page is
  circumvention of the publisher's access terms, not ordinary
  browsing by the reader's own browser — the reader is never asked
  for, and 13ft never uses, any entitlement of theirs. Publisher
  terms for paywalled publications ordinarily prohibit circumventing
  paywalls and automated extraction of article content; using archive
  copies to defeat a refusal/challenge page is the same circumvention
  via a third party.
- **No licensed-access mode exists to point at.** Unlike a recorder
  for broadcasts the operator is licensed to receive, 13ft has no
  mode in which the operator presents their own subscription or
  licence and the tool merely renders what they are entitled to see.
  Patching out the Googlebot header, the paywall-script stripping,
  and the archive/Freedium fallbacks would leave a plain URL fetcher
  — a different product from the one requested in issue 333. Shipping
  the upstream behaviour and disclaiming it in caveats, or shipping a
  gutted variant under the same name, would both be dishonest: the
  first distributes the circumvention as the tap's service, the
  second fake-its a reader that does not do what the name promises.

This assessment makes no claim that personal use of upstream 13ft is
criminal, and no publisher-specific legal conclusion. The tap
question is narrower: whether this project should bottle, sign, and
serve a tool whose documented purpose is publisher-term circumvention
via crawler impersonation. It should not.

## Secondary technical risks (not the blocker, but real)

These would each need care in any deployment and reinforce the
verdict, but the blocker above stands even if all were fixed:

- **Unauthenticated server-side fetcher.** Any caller who can reach
  the service can make the host fetch arbitrary URLs. Loopback-only
  binding (this tap's contract) contains remote reachability, but
  the README's bookmarklet and reverse-proxy examples encourage
  exposing it, at which point it is an open fetch proxy against
  third-party sites and a server-side request forgery primitive
  against the host's network position.
- **Re-served third-party HTML/JS.** Fetched pages are processed and
  returned from the 13ft origin; the publisher's scripts (minus the
  few 13ft removes) still run in the reader's browser in that origin.
- **No authentication or entitlement boundary.** There is nothing
  between "anyone who can reach the port" and "fetch any URL through
  the server".

## The tap contract, and why feasibility is not the issue

For the record, packaging would be straightforward, following the
`pgbackweb` exemplar's shape (loopback service, keg venv):

- keg venv from pinned `v0.5.0` (`flask`, `beautifulsoup4`,
  `gunicorn`, `requests` pinned at packaging time), `app/portable.py`
  plus `app/locales/` under `libexec`;
- a launcher exec'ing gunicorn with
  `-b 127.0.0.1:<port>` (upstream exposes only `PORT`, no host knob
  in `__main__`, so the launcher supplies the loopback bind exactly
  as `mybibliotheca` does);
- the runtime-packaging-review lifecycle is unremarkable here: no
  vendored GPU/Python payload beyond the small venv, no first-run
  bootstrap, no state beyond in-memory page caches and jobs.

None of that is built, because a green `brew test`/`brew linkage`/
strict audit would certify — and the bottle/GHCR publication would
distribute — the circumvention service itself. Technical ease makes
the honesty question unavoidable rather than answering it.

### Port census (verified live; nothing allocated)

Checked 2026-12-16 against this branch's
`scripts/port_registry.json` (18044 kanidm, 18045 prefetcharr,
18053 hickory-dns, 18054 photoview at the top of the range) and every
open tap PR's diff: 18043 error-pages (PR #222), 18044 kanidm (main),
18045 prefetcharr (main), 18046 whisper-asr-webservice (PR #223),
18047 soularr (PR #224), 18048 gamehub-backlog (renumber in flight,
per PR #230's census note), 18049 stremio-service (PR #229),
18050 itop (PR #228), 18051 get-iplayer (PR #227), 18052 redmine
(PR #230), 18053 hickory-dns (main), 18054 photoview (main). No live
registry or open PR claims 18055 or above, so **18055 would be the
first free sequential tap-facing port — and this assessment allocates
it to nothing.** A future formula (only under "Recommendation"
below) would take 18055 after re-verifying the census at push time.

## Supported alternative (outside this tap)

If Heretek-AI/ProxmoxVE maintainers decide personal deployment
belongs anywhere, the honest vehicle is not a tap bottle but an
operator-run upstream install in a ProxmoxVE LXC, mirroring upstream's
own documented paths, with the operator explicitly acknowledging at
install time that use against paywalled publishers may breach those
publishers' terms and that article rights remain the publishers'. In
outline:

- Debian LXC; clone the pinned upstream release (`v0.5.0`, tarball
  sha256 as above) or pull upstream's own container
  (`ghcr.io/wasi-master/13ft` / Docker Hub `wasimaster/13ft`);
- venv + `pip install -r requirements.txt`, run via gunicorn bound to
  loopback or the LXC's private address only — never an
  unauthenticated public/LAN-wide instance (the fetcher has no auth);
- no tap service port, bottle, or standalone package is created by
  this path.

The legitimate ways to read the same articles remain the publishers'
subscriptions, library/institutional access, and publisher apps. This
tap does not recommend using the installer path to circumvent a
paywall; it records that, if anyone runs upstream 13ft, that is an
operator's own upstream deployment decision, not a packaged service
this project ships and certifies.

## Recommendation

Close (or re-scope) Heretek-AI/ProxmoxVE#333 as not scheduled for this
tap. Do not allocate a tap service port for 13ft. Revisit only if
upstream's purpose changes in kind — e.g. a mode that renders pages
the operator is already entitled to access, under the operator's own
credentials, with a truthful user agent and no archive-copy fallbacks
for refused requests — which would be a different product requiring a
new assessment. "Same tool, stronger caveat" does not meet that bar.

## Verification performed

- Read Heretek-AI/ProxmoxVE issue 333 (`gh issue view 333 --repo
  Heretek-AI/ProxmoxVE`), upstream discussion 7906 (website field:
  `wasi-master/13ft`), this tap's `AGENTS.md` and `CONTRIBUTING.md`,
  the runtime-packaging-review skill, and the `pgbackweb` formula as
  the loopback-service exemplar.
- Identified upstream via GitHub API: `wasi-master/13ft`, MIT licence,
  default branch `main`, latest release `v0.5.0` (2026-09-17, sole
  asset `portable.py`); downloaded the `v0.5.0` tarball and computed
  its sha256 locally (above); read its `LICENSE`, `README.md`,
  `requirements.txt`, `docker-compose.yaml`, `Dockerfile`, and
  `app/portable.py` / `app/gunicorn.conf.py` at the line references
  cited.
- Read `scripts/port_registry.json` and live-checked every open tap
  PR's port claims (census above); 18055 is free and unallocated by
  this change.
- Confirmed no formula, registry entry, pin, or standalone package
  for 13ft/footladder exists in this tap; this change is
  documentation-only, so `brew audit`/`brew test` are not applicable
  (per the BLOCKER path). Repository consistency tests and README
  generation checks were run after writing this document (see PR).
