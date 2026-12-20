#!/usr/bin/env python3
"""
update_formulae.py: Automated updater for Heretek-AI Homebrew Tap Formulae.
Supports:
1. Multi-asset BUILDER releases (CachyLLama, ROCmFPX, Ember, etc.)
2. Upstream GitHub Releases with semantic tags (Shimmy, etc.)
3. Upstream rolling branch commits (Prima.cpp, etc.)
4. Direct vendor bundles versioned in the URL (stremio-service server.js)
"""

import argparse
import base64
import hashlib
import json
import os
import re
import stat
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Dict, Optional, Tuple

GITHUB_API_BASE = "https://api.github.com/repos"


def load_config_from_ledger():
    ledger_path = os.path.join(
        os.path.dirname(__file__), "..", ".github", "upstream-pins.json"
    )
    if os.path.exists(ledger_path):
        try:
            with open(ledger_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            packages = data.get("packages", {})
            cfg = {}
            for name, pdata in packages.items():
                # Packages with "autoupdate": false are still tracked by
                # check_upstreams.py but opt out of this generic updater
                # (e.g. tryton: a commit-tracked PyPI sdist cannot be
                # rewritten by the GitHub commit-archive updater).
                if pdata.get("autoupdate") is False:
                    continue
                track = pdata.get("track", "commit")
                autobump = pdata.get("autobump")
                if autobump == "release_lock":
                    ttype = "release_lock"
                elif track == "commit":
                    ttype = "upstream_commit"
                elif track == "release":
                    ttype = "upstream_release"
                elif track == "rolling_release":
                    ttype = "rolling_release"
                elif track == "multi_asset_release":
                    ttype = "multi_asset_release"
                elif track == "runtime":
                    ttype = "runtime"
                elif track == "builder":
                    ttype = "builder"
                elif track == "bundle_release":
                    ttype = "bundle_release"
                else:
                    ttype = "upstream_commit"

                entry = {
                    "type": ttype,
                    "repo": pdata.get("repo", name),
                    "branch": pdata.get("branch", "main"),
                    "formulae": [f"{pdata.get('formula', name)}.rb"],
                    "keep_in_all": autobump in ("release", "release_lock"),
                }
                cfg[name] = entry
            return cfg
        except Exception:
            pass

    return {
        "heretek-shimmy": {
            "type": "upstream_release",
            "repo": "Michael-A-Kuykendall/shimmy",
            "formulae": ["heretek-shimmy.rb"],
        },
        "stable-diffusion-cpp": {
            "type": "rolling_release",
            "repo": "leejet/stable-diffusion.cpp",
            "formulae": ["stable-diffusion-cpp.rb"],
        },
        "gufo": {
            "type": "upstream_release",
            "repo": "gufo-org/gufo",
            "branch": "main",
            "formulae": ["gufo.rb"],
            "keep_in_all": True,
        },
        "gufo-ds41": {
            "type": "release_lock",
            "repo": "franzmoca/ds41-gufo-extension",
            "formulae": ["gufo-ds41.rb"],
            "keep_in_all": True,
        },
        "rulith-inference": {
            "type": "upstream_commit",
            "repo": "rulith-dev/llama.cpp",
            "branch": "rulith",
            "formulae": ["rulith-inference.rb"],
        },
        "strixite": {
            "type": "upstream_commit",
            "repo": "shawnshekari/strixite",
            "branch": "main",
            "formulae": ["strixite.rb"],
        },
        "strixolotl": {
            "type": "upstream_commit",
            "repo": "snowsh1ne/strixolotl",
            "branch": "main",
            "formulae": ["strixolotl.rb"],
        },
        "project-maya": {
            "type": "upstream_commit",
            "repo": "mw00/project-maya",
            "branch": "main",
            "formulae": ["project-maya.rb"],
        },
        "kyojin": {
            "type": "upstream_commit",
            "repo": "Yamz-Labs/kyojin",
            "branch": "main",
            "formulae": ["kyojin.rb"],
        },
        "hyperqwen": {
            "type": "upstream_commit",
            "repo": "syv-ai/HyperQwen",
            "branch": "main",
            "formulae": ["hyperqwen.rb"],
        },
    }


CONFIG = load_config_from_ledger()


def select_targets(
    repo: str,
    *,
    builders_only: bool = False,
    skip_upstream_releases: bool = False,
) -> list[str]:
    """Resolve the target list from a repo/formula key and CLI filters.

    ``--skip-upstream-releases`` only skips ``upstream_release`` formulae
    that ``brew bump`` handles on its own. Bundle formulae (``bundle_release``)
    and companion-synced releases (``COMPANION_SYNCED_RELEASE_FORMULAE``)
    stay in the per-formula updater so their ``--sync-pins`` step refreshes
    ``formula_sha256`` and ``pkg/packages.json`` alongside the rewritten
    formula.
    """
    targets = list(CONFIG.keys()) if repo == "all" else [repo]
    if repo == "all":
        targets = [target for target in targets if CONFIG[target]["type"] != "runtime"]
    if builders_only:
        targets = [target for target in targets if CONFIG[target]["type"] == "builder"]
    if skip_upstream_releases:
        targets = [
            target
            for target in targets
            if CONFIG[target]["type"] != "upstream_release"
            or CONFIG[target].get("keep_in_all")
            or target in COMPANION_SYNCED_RELEASE_FORMULAE
        ]
    return targets


# Per-formula release-asset families. Prefixes are intentionally formula
# specific: rocmfpx must never accept kingjones-rocmfpx or q38rocm assets.
ASSET_RULES: Dict[str, Dict[str, Tuple[str, ...]]] = {
    "rocmfpx.rb": {
        "prefixes": ("rocmfpx-",),
        "excludes": ("-q38rocm", "-kairic-edge", "-promptforge"),
    },
}

# Formulae pinned to stable X.Y.Z release tags only. Their livecheck
# blocks skip upstream "latest" because upstream publishes beta tags
# as ordinary releases (GitHub's /releases/latest follows them and
# the prerelease flag is not set), so a dispatched release update
# must refuse non-stable tags instead of rewriting the formula URL
# and SHA-256 to a beta the formula deliberately excludes.
STABLE_TAG_ONLY_FORMULAE = {"taggarr.rb"}
_STABLE_TAG_RE = re.compile(r"^v?\d+\.\d+\.\d+$")

# Release-track formulae whose formula URL/checksum bump must ride with
# companion metadata in the same PR (MISP pins its standalone registry
# version and formula_sha256 ledger entry). They stay on the per-formula
# updater even when scheduled --skip-upstream-releases hands ordinary
# release formulae to `brew bump`, because brew bump rewrites only
# Formula/*.rb and the Lint and Test pin_sync test rejects a stale
# formula_sha256.
COMPANION_SYNCED_RELEASE_FORMULAE = {"misp"}

_ARCHIVE_SUFFIX_RE = re.compile(r"\.(?:zip|tar\.gz|tar\.xz|tgz)$", re.IGNORECASE)
_RELEASE_TAG_PATTERNS = (
    re.compile(r"(?:^|-)llama-ai-b\d+(?=-|$)", re.IGNORECASE),
    re.compile(r"(?:^|-)b\d+(?=-|$)", re.IGNORECASE),
    re.compile(r"(?:^|-)master-\d+-[0-9a-f]{7,40}(?=-|$)", re.IGNORECASE),
)
_PREFIX_TOKENS = tuple(
    sorted(
        (
            "kingjones-rocmfpx",
            "ciru-rocmfpx",
            "stable-diffusion",
            "cachy-llama",
            "engramhalo",
            "q38rocm",
            "llama-ai",
            "rocmfpx",
            "ember",
            "bin",
            "sd",
        ),
        key=len,
        reverse=True,
    )
)

_RELEASE_URL_PAIR_RE = re.compile(
    r'(?P<url_prefix>url\s+"https://github\.com/[^/"]+/[^/"]+/releases/download/)'
    r'(?P<tag>[^/"]+)/(?P<filename>[^"]+)"\n'
    r'(?P<extra>(?:[ \t]*version\s+"[^"]+"\n)?)'
    r'(?P<sha_indent>[ \t]*)sha256\s+"(?P<sha>[0-9a-fA-F]{64})"'
)


def get_asset_rules(formula_path: str) -> Dict[str, Tuple[str, ...]]:
    return ASSET_RULES.get(os.path.basename(formula_path), {})


def is_stable_release_tag(tag_name: Optional[str]) -> bool:
    """True only for plain stable X.Y.Z tags (optional leading v)."""
    return bool(_STABLE_TAG_RE.match(tag_name or ""))


def is_asset_allowed(asset_name: str, rules: Dict[str, Tuple[str, ...]]) -> bool:
    if ".bottle." in asset_name or asset_name.endswith(".bottle.json"):
        return False

    if any(asset_name.startswith(prefix) for prefix in rules.get("prefixes", ())):
        return not any(marker in asset_name for marker in rules.get("excludes", ()))

    legacy_prefixes = rules.get("legacy_prefixes", ())
    legacy_markers = rules.get("legacy_markers", ())
    return bool(
        legacy_prefixes
        and legacy_markers
        and any(asset_name.startswith(prefix) for prefix in legacy_prefixes)
        and any(marker in asset_name for marker in legacy_markers)
    )


def asset_role(filename: str) -> str:
    """Return a tag-independent role such as ubuntu-rocm-gfx1151-x64."""
    name = _ARCHIVE_SUFFIX_RE.sub("", filename)
    name = re.sub(r"^sd-master-[0-9a-f]+-bin-", "", name, flags=re.IGNORECASE)

    for pattern in _RELEASE_TAG_PATTERNS:
        name = pattern.sub("", name)

    for token in _PREFIX_TOKENS:
        name = re.sub(
            rf"(?:^|-){re.escape(token)}(?=-|$)", "", name, flags=re.IGNORECASE
        )

    name = re.sub(r"(?:^|-)q38rocm(?=-|$)", "", name, flags=re.IGNORECASE)
    return re.sub(r"-{2,}", "-", name).strip("-").lower()


def sd_asset_role(filename: str) -> Optional[str]:
    name = filename.lower()
    if "darwin" in name or "macos" in name:
        return "darwin-arm64" if "arm64" in name else "darwin-x86_64"
    if "linux" not in name:
        return None
    if "rocm" in name:
        return "linux-rocm"
    if "vulkan" in name:
        return "linux-vulkan"
    if "x86_64" in name or "x64" in name:
        return "linux-cpu"
    return None


def find_matching_asset(
    old_filename: str,
    asset_shas: Dict[str, str],
    rules: Dict[str, Tuple[str, ...]],
    role_function=asset_role,
) -> Tuple[Optional[str], Optional[str]]:
    allowed = {
        name: sha for name, sha in asset_shas.items() if is_asset_allowed(name, rules)
    }
    if old_filename in allowed:
        return old_filename, allowed[old_filename]

    old_role = role_function(old_filename)
    if not old_role:
        return None, None

    matches = [
        (name, sha) for name, sha in allowed.items() if role_function(name) == old_role
    ]
    if not matches:
        return None, None

    if len(matches) > 1:
        for prefix in (*rules.get("prefixes", ()), *rules.get("legacy_prefixes", ())):
            if not old_filename.startswith(prefix):
                continue
            same_family = [match for match in matches if match[0].startswith(prefix)]
            if same_family:
                matches = same_family
            break

    return matches[0]


def _release_version(release_tag: str) -> str:
    # MusicBrainz tags use a "v-YYYY-MM-DD.N" prefix (e.g.
    # v-2026-12-03.0), so strip the hyphen along with the leading v
    # instead of leaving a version that starts with "-".
    if release_tag.startswith("v-"):
        version = release_tag[2:]
    else:
        version = release_tag.lstrip("v")
    version = version.removeprefix("llama-ai-")
    # MantisBT tags are release-<version> (e.g. release-2.29.0) with no
    # GitHub Release objects; brew and sync_packages_entry derive the
    # version from the tag, so the prefix must strip here.
    version = version.removeprefix("release-")
    version = version.removeprefix("b")
    return version.replace("master-", "")


def _dotted_version_tuple(version: str) -> Optional[Tuple[int, ...]]:
    """Parse a plain dotted-numeric version, or None when it has suffixes."""
    parts = version.split(".")
    if not parts or any(not part.isdigit() for part in parts):
        return None
    return tuple(int(part) for part in parts)


def find_latest_release_with_assets(
    repo: str,
    formula_path: str,
    token: Optional[str] = None,
    max_pages: int = 3,
) -> Optional[dict]:
    """Find the newest release that actually contains assets for this formula."""
    rules = get_asset_rules(formula_path)

    for page in range(1, max_pages + 1):
        url = f"{GITHUB_API_BASE}/{repo}/releases?per_page=100&page={page}"
        releases = fetch_json(url, token)
        if not isinstance(releases, list) or not releases:
            break

        for release in releases:
            if release.get("draft") or release.get("prerelease"):
                continue
            if any(
                is_asset_allowed(asset.get("name", ""), rules)
                for asset in release.get("assets", [])
            ):
                return release

    return None


# Network timeout (seconds) for the bundle-listing fetch and bundle
# download below; without it a stalled response blocks the CLI forever
# (the autobump job cannot complete the affected update).
_BUNDLE_NETWORK_TIMEOUT = 60


def fetch_json(url: str, token: str = None) -> dict:
    req = urllib.request.Request(url)
    req.add_header("User-Agent", "Homebrew-Tap-Updater")
    req.add_header("Accept", "application/vnd.github+json")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=_BUNDLE_NETWORK_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8"))


def download_and_compute_sha256(
    url: str,
    token: str = None,
    expected_sha1: str = None,
    expected_size: int = None,
) -> str:
    req = urllib.request.Request(url)
    req.add_header("User-Agent", "Homebrew-Tap-Updater")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    hasher = hashlib.sha256()
    sha1_hasher = hashlib.sha1()
    received = 0
    expected = None
    with urllib.request.urlopen(req, timeout=_BUNDLE_NETWORK_TIMEOUT) as resp:
        raw_length = resp.getheader("Content-Length")
        if raw_length is not None:
            try:
                expected = int(raw_length)
            except ValueError:
                expected = None
        while chunk := resp.read(65536):
            hasher.update(chunk)
            sha1_hasher.update(chunk)
            received += len(chunk)
    if expected is not None and received < expected:
        raise ValueError(
            f"Incomplete download from {url}: received {received} of {expected} bytes"
        )
    if expected_size is not None and received != expected_size:
        raise ValueError(
            f"Download size mismatch from {url}: "
            f"expected {expected_size} bytes, received {received}"
        )
    if expected_sha1 is not None:
        actual_sha1 = sha1_hasher.hexdigest()
        if actual_sha1 != expected_sha1.lower():
            raise ValueError(
                f"SHA-1 mismatch from {url}: "
                f"expected {expected_sha1}, got {actual_sha1}"
            )
    return hasher.hexdigest()


def get_latest_tag(repo: str, token: str = None, tag: str = None) -> dict:
    """Resolve a tag archive's tag when the repo publishes no release object.

    Some release-tracked upstreams tag releases but never create GitHub
    release objects (e.g. MythTV v36.0), so the releases endpoints return
    HTTP 404 while /tags lists the tag. Return a release-shaped dict with
    an empty assets list so update_upstream_release_formula can rewrite
    the tag-archive URL and checksum. Mirrors the change detector's
    matching tags fallback.
    """
    if tag and tag != "latest":
        url = f"{GITHUB_API_BASE}/{repo}/tags?per_page=100"
        tags = fetch_json(url, token)
        if isinstance(tags, list):
            for entry in tags:
                if isinstance(entry, dict) and entry.get("name") == tag:
                    return {"tag_name": tag, "assets": []}
        return {}

    url = f"{GITHUB_API_BASE}/{repo}/tags?per_page=1"
    tags = fetch_json(url, token)
    if isinstance(tags, list) and tags and isinstance(tags[0], dict):
        tag_name = tags[0].get("name", "")
        if tag_name:
            return {"tag_name": tag_name, "assets": []}
    return {}


def get_latest_release(repo: str, token: str = None, tag: str = None) -> dict:
    if tag and tag != "latest":
        url = f"{GITHUB_API_BASE}/{repo}/releases/tags/{tag}"
    else:
        url = f"{GITHUB_API_BASE}/{repo}/releases/latest"
    try:
        return fetch_json(url, token)
    except urllib.error.HTTPError as ex:
        if ex.code != 404:
            raise
        print(
            f"[*] No GitHub release for {repo} ({tag or 'latest'}); "
            "falling back to tags"
        )
        return get_latest_tag(repo, token, tag)


def get_commit(repo: str, ref: str, token: str = None) -> dict:
    url = f"{GITHUB_API_BASE}/{repo}/commits/{ref}"
    return fetch_json(url, token)


def get_latest_commit(repo: str, branch: str = "main", token: str = None) -> dict:
    return get_commit(repo, branch, token)


def _commit_timestamp(commit_data: dict) -> str:
    """Return the UTC committer date as YYYYMMDDHHMMSS."""
    raw_date = commit_data.get("commit", {}).get("committer", {}).get("date", "")
    match = re.match(r"(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})", raw_date)
    if match:
        return "".join(match.groups())
    return time.strftime("%Y%m%d%H%M%S", time.gmtime())


def _split_commit_version(version: str) -> Optional[Tuple[str, str, str]]:
    """Split a generated commit version into (base, timestamp, short sha)."""
    match = re.match(
        r"^(?P<base>.+?)(?:\.(?P<stamp>\d{14}))?-git(?P<sha>[0-9a-f]{7,40})$",
        version,
    )
    if not match:
        return None
    return match.group("base"), match.group("stamp") or "", match.group("sha")


def _commit_version(base_version: str, commit_timestamp: str, commit_sha: str) -> str:
    """Build a version that is unique per commit and increases over time."""
    return f"{base_version}.{commit_timestamp}-git{commit_sha[:7]}"


_XIPH_TARBALL_HOST = "downloads.xiph.org"
_XIPH_TARBALL_PATH_RE = re.compile(r"^/[^/]+/[^/]+/icecast-\d[^/\s\"'<>]*\.tar\.gz$")
_FORMULA_URL_RE = re.compile(r'^\s*url\s+"([^"]+)"', re.MULTILINE)


def _is_xiph_url_host(url: str) -> bool:
    """Return True when *url* parses as an https URL on the Xiph host.

    Host-anchored pre-check for Xiph candidates. Substring
    containment (``"downloads.xiph.org" in url``) is not validation
    (CodeQL py/incomplete-url-substring-sanitization): the needle may
    sit in another host's path, after a ``@`` userinfo separator, or
    inside a lookalike hostname. Compare the parsed scheme/hostname
    instead; callers still apply the full :func:`is_xiph_tarball_url`
    shape check before trusting the URL.
    """
    if not url:
        return False
    try:
        parsed = urllib.parse.urlparse(url)
        hostname = parsed.hostname
    except ValueError:
        return False
    return parsed.scheme == "https" and hostname == _XIPH_TARBALL_HOST


def is_xiph_tarball_url(url: str) -> bool:
    """Return True only for an exact-host Xiph icecast tarball URL.

    Substring containment (e.g. ``"https://downloads.xiph.org/" in
    url``) is not validation: the needle may sit in the path of an
    attacker's host, after a ``@`` userinfo separator, or inside a
    lookalike hostname. Parse the URL and require the https scheme,
    the exact ``downloads.xiph.org`` hostname, no userinfo/port/
    query/fragment, and the expected tarball path shape.
    """
    if not url or any(ch.isspace() for ch in url) or "\\" in url:
        return False
    try:
        parsed = urllib.parse.urlparse(url)
        # Accessing .port raises ValueError for a malformed/out-of-range
        # port; treat that as rejection rather than propagation.
        port = parsed.port
        username = parsed.username
        password = parsed.password
    except ValueError:
        return False
    return (
        parsed.scheme == "https"
        and parsed.hostname == _XIPH_TARBALL_HOST
        and parsed.netloc == _XIPH_TARBALL_HOST
        and username is None
        and password is None
        and port is None
        and not parsed.query
        and not parsed.fragment
        and _XIPH_TARBALL_PATH_RE.match(parsed.path) is not None
        and ".." not in parsed.path.split("/")
    )


_REVISION_LINE_RE = re.compile(r"^\s*revision\s+\d+[ \t]*\r?\n", re.MULTILINE)
_VERSION_LINE_RE = re.compile(r'^\s*version\s+"([^"]+)"', re.MULTILINE)
_VERSION_ATTR_RE = re.compile(r'version\s+"[^"]+"')
_PRERELEASE_SUFFIX_RE = re.compile(
    r"(?:(?<=\d)|[-._])(?:rc|alpha|beta|pre)(?:[-._]?\d+)?$",
    re.IGNORECASE,
)

_PYDIO_HOST = "download.pydio.com"
_PYDIO_ZIP_PATH_RE = re.compile(
    r"^/pub/cells/release/(\d+(?:\.\d+)+)/linux-amd64/pydio-cells-\1-linux-amd64\.zip$"
)


def _record_error(errors: Optional[list], message: str) -> None:
    if errors is not None:
        errors.append(message)


def _strip_stale_revision(content: str) -> str:
    """Remove any stale ``revision N`` line when advancing upstream version/URL."""
    return _REVISION_LINE_RE.sub("", content)


def _strip_stale_revision_if_advanced(before: str, after: str) -> str:
    """Strip ``revision N`` only when an upstream URL or version changed."""
    before_urls = re.findall(r'^\s*url\s+"([^"]+)"', before, re.MULTILINE)
    after_urls = re.findall(r'^\s*url\s+"([^"]+)"', after, re.MULTILINE)
    before_ver = _VERSION_LINE_RE.search(before)
    after_ver = _VERSION_LINE_RE.search(after)
    if before_urls != after_urls or (
        (before_ver.group(1) if before_ver else None)
        != (after_ver.group(1) if after_ver else None)
    ):
        return _strip_stale_revision(after)
    return after


def _livecheck_block_end(lines: list[str], start: int) -> int:
    """Return the index after the ``livecheck do ... end`` block starting at *start*."""
    depth = 1
    for idx in range(start + 1, len(lines)):
        code = lines[idx].split("#", 1)[0].strip()
        if not code:
            continue
        if re.search(r"\bdo\b(?:\s*\|[^|]*\|)?\s*$", code):
            depth += 1
        elif code == "end":
            depth -= 1
            if depth == 0:
                return idx + 1
    return len(lines)


def _has_livecheck_skip(content: str) -> bool:
    """Return True when a ``livecheck do ... end`` block contains ``skip``."""
    lines = content.splitlines()
    idx = 0
    while idx < len(lines):
        code = lines[idx].split("#", 1)[0].strip()
        if code != "livecheck do" and not code.startswith("livecheck do "):
            idx += 1
            continue
        end = _livecheck_block_end(lines, idx)
        if any(
            re.match(r"^(?:skip\b|skip\s*\()", line.split("#", 1)[0].strip())
            for line in lines[idx + 1 : end]
        ):
            return True
        idx = end
    return False


def is_pydio_zip_url(url: str) -> bool:
    """Return True only for an exact-host download.pydio.com Cells zip URL."""
    if not url or any(ch.isspace() for ch in url) or "\\" in url:
        return False
    try:
        parsed = urllib.parse.urlparse(url)
        port = parsed.port
        username = parsed.username
        password = parsed.password
    except ValueError:
        return False
    return (
        parsed.scheme == "https"
        and parsed.hostname == _PYDIO_HOST
        and parsed.netloc == _PYDIO_HOST
        and username is None
        and password is None
        and port is None
        and not parsed.query
        and not parsed.fragment
        and _PYDIO_ZIP_PATH_RE.match(parsed.path) is not None
        and ".." not in parsed.path.split("/")
    )


def _formula_pydio_zip_url(content: str) -> Optional[str]:
    """Return the formula's first url that is an exact-host download.pydio.com zip."""
    for match in _FORMULA_URL_RE.finditer(content):
        candidate = match.group(1)
        if is_pydio_zip_url(candidate):
            return candidate
    return None


def _formula_xiph_tarball_url(content: str) -> Optional[str]:
    """Return the formula's first url that is an exact-host Xiph tarball."""
    for match in _FORMULA_URL_RE.finditer(content):
        candidate = match.group(1)
        if is_xiph_tarball_url(candidate):
            return candidate
    return None


def _is_monotonic_bump(new_version: str, current_version: str) -> bool:
    """Return whether new_version sorts after current_version."""
    new_parts = _split_commit_version(new_version)
    current_parts = _split_commit_version(current_version)
    if new_parts is None:
        return False
    if current_parts is None:
        return new_version != current_version

    new_base, new_stamp, new_sha = new_parts
    current_base, current_stamp, current_sha = current_parts
    if new_base != current_base:
        # The base is normally copied from the formula, so a changed base is a
        # deliberate manual version-scheme adjustment.
        return True
    if not current_stamp:
        # Legacy versions carried no commit timestamp. Only migrate when the
        # commit itself changes; a same-commit rerun leaves the formula alone.
        return new_sha != current_sha
    return (new_stamp, new_sha) > (current_stamp, current_sha)


def update_builder_formula_content(
    formula_path: str,
    release_tag: str,
    asset_shas: Dict[str, str],
    repo_name: str = None,
    dry_run: bool = False,
    asset_rules: Dict[str, Tuple[str, ...]] = None,
    errors: Optional[list] = None,
    failed_assets: Optional[set] = None,
) -> bool:
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()

    rules = asset_rules or get_asset_rules(formula_path)
    matched_count = 0
    unreplaced: list[str] = []

    def url_replacer(match: re.Match) -> str:
        nonlocal matched_count
        old_filename = match.group("filename")
        matched_name, sha = find_matching_asset(old_filename, asset_shas, rules)
        if not matched_name:
            unreplaced.append(old_filename)
            print(f"[*] No matching asset for {old_filename}; keeping existing URL")
            return match.group(0)

        matched_count += 1
        prefix = (
            f"https://github.com/{repo_name}/releases/download/"
            if repo_name
            else match.group("url_prefix").split('"', 1)[1]
        )
        return (
            f'url "{prefix}{release_tag}/{matched_name}"\n'
            f"{match.group('extra')}"
            f'{match.group("sha_indent")}sha256 "{sha}"'
        )

    updated_content = _RELEASE_URL_PAIR_RE.sub(url_replacer, content)

    failed_hits = _has_failed_referenced_asset(
        unreplaced, failed_assets or set(), role_function=asset_role
    )
    if failed_hits or (matched_count > 0 and unreplaced):
        missing = failed_hits or unreplaced
        msg = (
            f"Unreplaced builder release asset(s) for {formula_path} at {release_tag}: "
            f"{', '.join(missing)}"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    if matched_count == 0:
        print(f"[*] No matching assets for {formula_path}; version left unchanged")
        return False

    version = _release_version(release_tag)
    updated_content = _VERSION_ATTR_RE.sub(
        f'version "{version}"',
        updated_content,
        count=1,
    )

    if updated_content == content:
        print(f"[*] No changes needed for {formula_path}")
        return False

    updated_content = _strip_stale_revision_if_advanced(content, updated_content)

    if dry_run:
        print(f"[DRY-RUN] Formula {formula_path} has updates for {release_tag}")
    else:
        with open(formula_path, "w", encoding="utf-8") as f:
            f.write(updated_content)
        print(f"[OK] Saved updates to {formula_path} ({release_tag})")
    return True


def generic_asset_role(filename: str) -> str:
    """Normalize a GitHub release asset filename into a version-independent role."""
    name = _ARCHIVE_SUFFIX_RE.sub("", filename)
    # Strip semver-like tokens such as v0.4.8, 0.7.5, 2.2.0, including a
    # trailing numeric build number (iTop ships iTop-3.3.0-1-21956.zip and
    # iTop-3.3.0-2-21957.zip: without the build-number strip the roles
    # differ and the targeted updater keeps the stale URL).
    name = re.sub(
        r"(?:^|-)v?\d+\.\d+(?:\.\d+)*(?:-[0-9a-zA-Z.]+)?(?:-\d+)?(?=-|$)", "", name
    )
    return re.sub(r"-{2,}", "-", name).strip("-").lower()


def _replace_release_assets_for_repo(
    content: str,
    repo: str,
    tag_name: str,
    asset_shas: Dict[str, str],
    unreplaced: Optional[list] = None,
) -> Tuple[str, int]:
    """Update all releases/download/<tag>/<asset> + sha256 pairs for *repo*."""
    matched_count = 0
    role_map: Dict[str, Tuple[str, str]] = {}
    for asset_name, sha in asset_shas.items():
        if ".bottle." in asset_name or asset_name.endswith(".bottle.json"):
            continue
        role = generic_asset_role(asset_name)
        if role and role not in role_map:
            role_map[role] = (asset_name, sha)

    expected_prefix = f"https://github.com/{repo}/releases/download/"

    def replacer(match: re.Match) -> str:
        nonlocal matched_count
        url_prefix = match.group("url_prefix")
        if expected_prefix not in url_prefix:
            return match.group(0)
        old_filename = match.group("filename")
        if old_filename in asset_shas:
            new_name, new_sha = old_filename, asset_shas[old_filename]
        else:
            role = generic_asset_role(old_filename)
            if role not in role_map:
                if unreplaced is not None:
                    unreplaced.append(old_filename)
                return match.group(0)
            new_name, new_sha = role_map[role]
        matched_count += 1
        encoded_tag = (
            tag_name.replace("@", "%40").replace("/", "%2F")
            if "@" in tag_name
            else tag_name
        )
        return (
            f'url "{expected_prefix}{encoded_tag}/{new_name}"\n'
            f"{match.group('extra')}"
            f'{match.group("sha_indent")}sha256 "{new_sha}"'
        )

    updated = _RELEASE_URL_PAIR_RE.sub(replacer, content)
    if matched_count > 0:
        # Advance an existing explicit version line to the release
        # version (iTop pins version "3.3.0-1" next to its release-asset
        # URL: a bare URL+sha rewrite would leave the formula claiming
        # the old version while serving the new asset). Versionless
        # formulae stay versionless; unmatched content is untouched.
        updated, _ = _VERSION_ATTR_RE.subn(
            f'version "{_release_version(tag_name)}"',
            updated,
            count=1,
        )
    return updated, matched_count


def _has_failed_referenced_asset(
    unreplaced: list[str], failed_assets: set[str], role_function=generic_asset_role
) -> list[str]:
    """Return unreplaced filenames whose download failed in *failed_assets*."""
    if not unreplaced or not failed_assets:
        return []
    failed_roles = {
        role for name in failed_assets if (role := role_function(name))
    }
    hits = []
    for filename in unreplaced:
        role = role_function(filename)
        if filename in failed_assets or (role and role in failed_roles):
            hits.append(filename)
    return hits


def update_multi_asset_release_formula(
    formula_path: str,
    repo: str,
    token: str = None,
    tag: str = "latest",
    dry_run: bool = False,
    errors: Optional[list] = None,
) -> bool:
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    rel = get_latest_release(repo, token, tag)
    tag_name = rel.get("tag_name", "")
    if not tag_name:
        msg = f"No release tag found for {repo}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    failed_assets: set[str] = set()
    asset_shas = _release_asset_shas(rel, token, failed_assets=failed_assets)
    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()

    unreplaced: list[str] = []
    updated, matched = _replace_release_assets_for_repo(
        content, repo, tag_name, asset_shas, unreplaced=unreplaced
    )
    if matched == 0 or unreplaced:
        failed_hits = _has_failed_referenced_asset(unreplaced, failed_assets)
        missing = failed_hits or unreplaced
        msg = (
            f"Unreplaced multi-asset release URL(s) for {formula_path} at {tag_name}: "
            f"{', '.join(missing) if missing else 'no matching assets'}"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    if updated == content:
        print(f"[*] No changes needed for {formula_path} (already at {tag_name})")
        return False

    updated = _strip_stale_revision_if_advanced(content, updated)

    if dry_run:
        print(
            f"[DRY-RUN] Multi-asset release formula {formula_path} -> tag: {tag_name} ({matched} assets)"
        )
    else:
        with open(formula_path, "w", encoding="utf-8") as f:
            f.write(updated)
        print(f"[OK] Updated {formula_path} to {tag_name} ({matched} assets)")
    return True


_MISP_SUBMODULE_MAP_RE = re.compile(r"SUBMODULES\s*=\s*\{(.*?)\}\.freeze", re.DOTALL)
_MISP_SUBMODULE_LINE_RE = re.compile(r'"([^"]+)"\s*=>\s*"([^"]+)"')
_MISP_RESOURCE_PAIR_RE = re.compile(
    r'(resource\s+"(?P<name>[^"]+)"\s+do\n'
    r'[ \t]*url\s+")(?P<url>[^"]+)("\n'
    r'[ \t]*sha256\s+")(?P<sha>[0-9a-fA-F]{64})(")'
)
_SHA40_RE = re.compile(r"^[0-9a-fA-F]{40}$")


def _parse_gitmodules(text: str) -> Dict[str, str]:
    """Map submodule path -> declared URL from a .gitmodules file."""
    entries: Dict[str, str] = {}
    current: Optional[Dict[str, str]] = None
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if re.match(r'^\[submodule\s+"[^"]+"\]$', line):
            current = {}
            continue
        if line.startswith("["):
            current = None
            continue
        if current is None or "=" not in line:
            continue
        key, value = line.split("=", 1)
        current[key.strip().lower()] = value.strip()
        if "path" in current and "url" in current:
            entries[current["path"]] = current["url"]
    return entries


def _github_slug_from_submodule_url(url: str) -> Optional[str]:
    """Return owner/repo for a GitHub submodule URL, or None."""
    candidate = (url or "").strip()
    if candidate.startswith("git@github.com:"):
        candidate = candidate[len("git@github.com:") :]
    else:
        try:
            parsed = urllib.parse.urlparse(candidate)
        except ValueError:
            return None
        if parsed.scheme not in ("https", "http") or parsed.hostname != "github.com":
            return None
        if parsed.username is not None or parsed.password is not None:
            return None
        candidate = parsed.path.lstrip("/")
    if candidate.endswith(".git"):
        candidate = candidate[:-4]
    candidate = candidate.rstrip("/")
    parts = candidate.split("/")
    if len(parts) != 2:
        return None
    if any(
        not re.fullmatch(r"[A-Za-z0-9_.-]+", part) or part in (".", "..")
        for part in parts
    ):
        return None
    return f"{parts[0]}/{parts[1]}"


def _fetch_misp_submodule_state(
    repo: str, tag_name: str, token: Optional[str]
) -> Tuple[Dict[str, str], Dict[str, str]]:
    """Fetch submodule URLs and gitlink commits for *tag_name*."""
    encoded_ref = urllib.parse.quote(tag_name, safe="")
    contents = fetch_json(
        f"{GITHUB_API_BASE}/{repo}/contents/.gitmodules?ref={encoded_ref}", token
    )
    if not isinstance(contents, dict) or contents.get("encoding") != "base64":
        raise ValueError(".gitmodules response is not base64 content")
    raw_content = contents.get("content")
    if not isinstance(raw_content, str) or not raw_content:
        raise ValueError(".gitmodules response has no content")
    gitmodules_text = base64.b64decode(raw_content).decode("utf-8")
    submodule_repos = _parse_gitmodules(gitmodules_text)
    if not submodule_repos:
        raise ValueError(".gitmodules declares no submodules")

    tree = fetch_json(
        f"{GITHUB_API_BASE}/{repo}/git/trees/{encoded_ref}?recursive=1", token
    )
    if not isinstance(tree, dict) or not isinstance(tree.get("tree"), list):
        raise ValueError("git tree response has no entries")
    gitlinks: Dict[str, str] = {}
    for entry in tree["tree"]:
        if not isinstance(entry, dict):
            continue
        if entry.get("mode") == "160000" and entry.get("type") == "commit":
            path = entry.get("path")
            sha = entry.get("sha")
            if isinstance(path, str) and isinstance(sha, str) and _SHA40_RE.match(sha):
                gitlinks[path] = sha
    return submodule_repos, gitlinks


def _sync_misp_resources(
    content: str, repo: str, tag_name: str, token: Optional[str] = None
) -> Optional[str]:
    """Refresh MISP resource pins from the selected release's gitlinks.

    The MISP formula declares the main tag tarball plus one commit-archive
    resource per git submodule. When a release advances the submodule
    gitlinks, every changed resource URL and its checksum must move with
    the main archive; otherwise installation stages stale submodule trees
    beside the new application. Returns None (caller fails closed without
    saving) when the release state is incomplete or ambiguous.
    """
    map_match = _MISP_SUBMODULE_MAP_RE.search(content)
    if map_match is None:
        print("[-] MISP formula has no SUBMODULES mapping")
        return None
    path_to_resource = dict(_MISP_SUBMODULE_LINE_RE.findall(map_match.group(1)))
    if not path_to_resource:
        print("[-] MISP formula SUBMODULES mapping is empty")
        return None

    resource_matches = {
        match.group("name"): match for match in _MISP_RESOURCE_PAIR_RE.finditer(content)
    }
    missing_resources = sorted(set(path_to_resource.values()) - set(resource_matches))
    if missing_resources:
        print(
            "[-] MISP formula is missing resource block(s): "
            + ", ".join(missing_resources)
        )
        return None

    try:
        submodule_repos, gitlinks = _fetch_misp_submodule_state(repo, tag_name, token)
    except Exception as ex:
        print(f"[-] Failed to fetch MISP submodule state for {tag_name}: {ex}")
        return None

    missing_paths = sorted(set(path_to_resource) - set(gitlinks))
    if missing_paths:
        print(
            f"[-] MISP release {tag_name} has no gitlink for: "
            + ", ".join(missing_paths)
        )
        return None
    unmapped_paths = sorted(set(gitlinks) - set(path_to_resource))
    if unmapped_paths:
        print(
            f"[-] MISP release {tag_name} adds submodule path(s) without a "
            "formula resource mapping: " + ", ".join(unmapped_paths)
        )
        return None
    missing_urls = sorted(set(path_to_resource) - set(submodule_repos))
    if missing_urls:
        print(
            f"[-] MISP release {tag_name} .gitmodules has no URL for: "
            + ", ".join(missing_urls)
        )
        return None

    replacements: Dict[str, str] = {}
    for path, resource_name in path_to_resource.items():
        slug = _github_slug_from_submodule_url(submodule_repos[path])
        if slug is None:
            print(
                f"[-] MISP submodule {path} URL is not a GitHub repository: "
                f"{submodule_repos[path]!r}"
            )
            return None
        new_url = f"https://github.com/{slug}/archive/{gitlinks[path]}.tar.gz"
        match = resource_matches[resource_name]
        if match.group("url") == new_url:
            continue
        try:
            resource_sha256 = download_and_compute_sha256(new_url, token)
        except Exception as ex:
            print(f"[-] Failed to compute MISP resource SHA256 for {new_url}: {ex}")
            return None
        if not re.fullmatch(r"[0-9a-fA-F]{64}", resource_sha256 or ""):
            print(f"[-] Invalid MISP resource SHA256 for {new_url}")
            return None
        replacements[resource_name] = (
            f"{match.group(1)}{new_url}{match.group(4)}"
            f"{resource_sha256}{match.group(6)}"
        )

    if not replacements:
        return content

    def _replace(match: re.Match) -> str:
        return replacements.get(match.group("name"), match.group(0))

    return _MISP_RESOURCE_PAIR_RE.sub(_replace, content)


def _is_not_found(exc: Exception) -> bool:
    """Return whether *exc* is an HTTP 404 from the GitHub API."""
    status = getattr(exc, "code", None) or getattr(exc, "status", None)
    if status == 404:
        return True
    return "404" in str(exc) and "Not Found" in str(exc)


TAGS_PER_PAGE = 100
# The tags endpoint has no sort parameter and no documented ordering, and a
# newer release tag can sit past the first page. Read up to 10 pages
# (1000 tags) so resolve_tag_release sees the complete bounded set.
TAGS_MAX_PAGES = 10


def get_repo_tags(
    repo: str,
    token: str = None,
    per_page: int = TAGS_PER_PAGE,
    max_pages: int = TAGS_MAX_PAGES,
) -> list:
    """List git tags for *repo* across paginated API responses.

    Fetches at most *max_pages* pages of *per_page* entries (default
    10 x 100 = 1000 tags), stopping early at the first short or empty
    page. The GitHub tags endpoint does not promise newest-first order,
    so callers must not assume any ordering.
    """
    tags = []
    for page in range(1, max_pages + 1):
        url = f"{GITHUB_API_BASE}/{repo}/tags?per_page={per_page}&page={page}"
        batch = fetch_json(url, token)
        if not isinstance(batch, list) or not batch:
            break
        tags.extend(batch)
        if len(batch) < per_page:
            break
    return tags


def resolve_tag_release(
    repo: str, token: str = None, tag: str = "latest"
) -> Optional[str]:
    """Resolve a tag name for tag-only upstreams (no Release objects).

    Returns the requested tag when it exists, the highest numeric tag for
    ``latest`` (ordered by ``_dotted_version_tuple`` on the derived
    version across all fetched tag pages; non-numeric tags fall back to
    API order), or None when no tag matches.
    """
    try:
        tags = get_repo_tags(repo, token)
    except Exception as e:
        print(f"[-] Failed to list tags for {repo}: {e}")
        return None
    names = [t.get("name", "") for t in tags if t.get("name")]
    if tag and tag != "latest":
        return tag if tag in names else None
    numeric = [
        name
        for name in names
        if _dotted_version_tuple(_release_version(name)) is not None
    ]
    pool = numeric or names
    if not pool:
        return None
    if numeric:
        pool = sorted(
            numeric,
            key=lambda n: _dotted_version_tuple(_release_version(n)),
            reverse=True,
        )
    return pool[0]


def update_upstream_release_formula(
    formula_path: str,
    repo: str,
    token: str = None,
    tag: str = "latest",
    dry_run: bool = False,
    errors: Optional[list] = None,
) -> bool:
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()

    is_latest_query = not tag or tag == "latest"
    if (
        is_latest_query
        and _has_livecheck_skip(content)
        and os.path.basename(formula_path) not in STABLE_TAG_ONLY_FORMULAE
    ):
        print(
            f"[*] Skipping {formula_path}: livecheck block has skip directive"
        )
        return False

    try:
        rel = get_latest_release(repo, token, tag)
    except Exception as e:
        if not _is_not_found(e) or (tag and tag != "latest"):
            raise
        # Tag-only upstreams (e.g. mantisbt/mantisbt: release-* tags,
        # no GitHub Release objects) make /releases/latest 404 while
        # tags keep advancing. Resolve via the tags API (same data
        # source the formula livecheck tracks) instead of recording
        # no change. Explicit tags keep strict Release semantics.
        tag_name = resolve_tag_release(repo, token, tag)
        if not tag_name:
            msg = f"No release or tag found for {repo}"
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        rel = {"tag_name": tag_name, "assets": []}
    else:
        tag_name = rel.get("tag_name", "")
    if not tag_name:
        msg = f"No release tag found for {repo}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    current_version = _url_derived_version(content) or _formula_current_version(content)
    has_pre_suffix = bool(
        current_version and _PRERELEASE_SUFFIX_RE.search(current_version)
    )
    if is_latest_query and (
        rel.get("prerelease") is True
        or (_PRERELEASE_SUFFIX_RE.search(tag_name) and not has_pre_suffix)
    ):
        print(
            f"[*] Skipping {formula_path}: release {tag_name} is a prerelease/RC "
            f"and formula tracks stable releases ({current_version or 'unknown'})"
        )
        return False

    # Guard against stale-release downgrades: an upstream that stops
    # publishing GitHub releases while continuing to tag (prefetcharr:
    # releases end at 0.10.0, tags continue at v1.7.1) would otherwise
    # make /releases/latest rewrite a newer tag pin backwards. Skip
    # when the release version does not advance the formula version.
    current_tuple = _dotted_version_tuple(current_version) if current_version else None
    release_tuple = _dotted_version_tuple(_release_version(tag_name))
    if (
        current_tuple is not None
        and release_tuple is not None
        and release_tuple <= current_tuple
    ):
        print(
            f"[*] Skipping {formula_path}: latest release {tag_name} "
            f"does not advance pinned version {current_version}"
        )
        return False

    if os.path.basename(
        formula_path
    ) in STABLE_TAG_ONLY_FORMULAE and not is_stable_release_tag(tag_name):
        print(
            f"[*] Skipping {formula_path}: {tag_name} is not a stable "
            "X.Y.Z release tag; this formula tracks stable tags only"
        )
        return False

    original_content = content
    has_tag_archive = bool(
        re.search(
            r'url\s+"https://github\.com/[^/]+/[^/]+/archive/refs/tags/[^"]+"',
            content,
        )
    )
    has_release_assets = f"https://github.com/{repo}/releases/download/" in content
    existing_xiph_url = _formula_xiph_tarball_url(content)
    existing_pydio_url = _formula_pydio_zip_url(content)

    replacements = 0
    sha256_digest = ""
    handled = False

    if has_tag_archive or (
        not has_release_assets
        and existing_xiph_url is None
        and existing_pydio_url is None
    ):
        tarball_url = f"https://github.com/{repo}/archive/refs/tags/{tag_name}.tar.gz"
        print(
            f"[*] Computing SHA256 for upstream release {tag_name} ({tarball_url})..."
        )
        sha256_digest = download_and_compute_sha256(tarball_url, token)

        # Replace the tag-archive URL together with the sha256 that immediately
        # follows it. Rewriting the first sha256 in the file independently would
        # corrupt formulae whose first checksum belongs to a different URL (e.g.
        # gufo-ds41, whose main archive is pinned to a commit while the tag archive
        # belongs to a resource block).
        url_and_sha = re.compile(
            r'(url\s+")https://github\.com/[^/]+/[^/]+/archive/refs/tags/[^"]+("\s*\n\s*sha256\s+")[a-fA-F0-9]+(")'
        )
        content, replacements = url_and_sha.subn(
            lambda m: f"{m.group(1)}{tarball_url}{m.group(2)}{sha256_digest}{m.group(3)}",
            content,
            count=1,
        )

        if not replacements:
            # Phanpy carries an explicit version line between the tag-archive
            # url and its sha256 (Homebrew cannot derive a sane version from
            # the 2026.11.30.<short> tag), which breaks the immediate-pair
            # match above. Rewrite url, version and sha256 together.
            url_version_sha = re.compile(
                r'(url\s+")https://github\.com/[^/]+/[^/]+/archive/refs/tags/[^"]+'
                r'("\s*\n\s*version\s+")[^"]+("\s*\n\s*sha256\s+")[a-fA-F0-9]+(")'
            )
            new_version = _release_version(tag_name)
            content, replacements = url_version_sha.subn(
                lambda m: (
                    f"{m.group(1)}{tarball_url}{m.group(2)}{new_version}"
                    f"{m.group(3)}{sha256_digest}{m.group(4)}"
                ),
                content,
                count=1,
            )

        if replacements:
            handled = True
            # Phanpy bakes the release commit identity (the tarball has no
            # .git for vite.config.js to read): advance PHANPY_COMMIT_HASH
            # (preserving the existing short-hash length) and
            # PHANPY_COMMIT_TIME to the tagged commit so the bump does not
            # ship the previous release's identity.
            hash_match = re.search(
                r'ENV\["PHANPY_COMMIT_HASH"\]\s*=\s*"([^"]+)"', content
            )
            if hash_match:
                commit_data = get_commit(repo, tag_name, token)
                commit_sha = commit_data.get("sha", "")
                if commit_sha:
                    short_sha = commit_sha[: len(hash_match.group(1))]
                    content = re.sub(
                        r'(ENV\["PHANPY_COMMIT_HASH"\]\s*=\s*")[^"]+(")',
                        lambda m: f"{m.group(1)}{short_sha}{m.group(2)}",
                        content,
                        count=1,
                    )
                    raw_date = (
                        commit_data.get("commit", {})
                        .get("committer", {})
                        .get("date", "")
                    )
                    date_match = re.match(
                        r"(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})",
                        raw_date,
                    )
                    if date_match:
                        iso_time = "{}-{}-{}T{}:{}:{}Z".format(*date_match.groups())
                        content = re.sub(
                            r'(ENV\["PHANPY_COMMIT_TIME"\]\s*=\s*")[^"]+(")',
                            lambda m: f"{m.group(1)}{iso_time}{m.group(2)}",
                            content,
                            count=1,
                        )

    # Update paired or direct GitHub release binary/tarball assets for this repo
    # (e.g. basalt paired asset, or airconnect/libosmos/owntone/rtorrent/stump).
    if has_release_assets:
        if rel.get("assets"):
            failed_assets: set[str] = set()
            asset_shas = _release_asset_shas(rel, token, failed_assets=failed_assets)
            unreplaced_assets: list[str] = []
            content, asset_matched = _replace_release_assets_for_repo(
                content, repo, tag_name, asset_shas, unreplaced=unreplaced_assets
            )
            failed_hits = _has_failed_referenced_asset(
                unreplaced_assets, failed_assets
            )
            if failed_hits or (not has_tag_archive and (asset_matched == 0 or unreplaced_assets)):
                missing = failed_hits or unreplaced_assets
                msg = (
                    f"Failed to update {formula_path}: unreplaced release asset(s) "
                    f"for {repo} at {tag_name}: "
                    f"{', '.join(missing) if missing else 'no matching assets'}"
                )
                print(f"[-] {msg}")
                _record_error(errors, msg)
                return False
            if asset_matched > 0:
                handled = True
        elif not has_tag_archive:
            msg = (
                f"Failed to update {formula_path}: release {tag_name} for {repo} "
                "has no assets"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False

    # Xiph.org source tarballs (e.g. icecast: downloads.xiph.org) are
    # not GitHub archives, so neither rewrite above matches them. The
    # GitHub tag here (e.g. "2.6.0", "v2.6.0") names that tarball
    # directly: icecast-<ver>.tar.gz on downloads.xiph.org. Refresh the
    # URL and its paired sha256 from the new tag; never check the
    # (absent) GitHub URL for a checksum this path never downloaded.
    if not replacements and existing_xiph_url is not None:
        xiph_url = (
            "https://downloads.xiph.org/releases/icecast/"
            f"icecast-{tag_name.lstrip('v')}.tar.gz"
        )
        # The tag comes from the GitHub release API, not the formula,
        # so guard the derived URL with the same exact-host check
        # before following it: a tag carrying `/`, `..`, whitespace or
        # a query/fragment would otherwise bend the download target
        # away from the real Xiph host/path.
        if not is_xiph_tarball_url(xiph_url):
            msg = (
                f"Refusing to follow Xiph tarball URL derived from "
                f"tag {tag_name!r}: {xiph_url!r} is not an exact-host "
                "downloads.xiph.org tarball URL"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        print(f"[*] Computing SHA256 for Xiph tarball {xiph_url}...")
        xiph_sha256 = download_and_compute_sha256(xiph_url)
        # Rewrite only the exact-host URL this formula already carries
        # (group 2 is its path), so a lookalike URL elsewhere in the
        # file can never be the pair that gets replaced.
        xiph_and_sha = re.compile(
            r'(url\s+")https://downloads\.xiph\.org'
            r'([^"\s]+)("\s*\n\s*sha256\s+")[a-fA-F0-9]+(")'
        )

        _xreplacements = 0

        def _xiph_replacer(m: re.Match) -> str:
            nonlocal _xreplacements
            if is_xiph_tarball_url(f"https://downloads.xiph.org{m.group(2)}"):
                _xreplacements += 1
                return f"{m.group(1)}{xiph_url}{m.group(3)}{xiph_sha256}{m.group(4)}"
            return m.group(0)

        # count=0 (all): the guarded replacer leaves lookalike pairs
        # untouched, so the first regex match must not consume the one
        # replacement slot. _xreplacements counts actual rewrites.
        content, _ = xiph_and_sha.subn(_xiph_replacer, content)
        if _xreplacements == 0:
            msg = (
                f"Failed to update Xiph source URL in {formula_path}: "
                "no downloads.xiph.org url+sha256 pair matched"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        sha256_digest = xiph_sha256
        handled = True

    # Pydio Cells Home (download.pydio.com): GitHub releases carry no assets;
    # resolve <ver> from the upstream release tag, validate exact-host URL,
    # download & hash the zip, and rewrite url, version, and sha256 atomically.
    if not replacements and existing_pydio_url is not None:
        ver = _release_version(tag_name)
        if _dotted_version_tuple(ver) is None:
            msg = (
                f"Failed to update {formula_path}: release tag {tag_name!r} "
                "did not yield a dotted numeric version for download.pydio.com"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        pydio_url = (
            f"https://{_PYDIO_HOST}/pub/cells/release/{ver}/linux-amd64/"
            f"pydio-cells-{ver}-linux-amd64.zip"
        )
        if not is_pydio_zip_url(pydio_url):
            msg = (
                f"Refusing to follow Pydio zip URL derived from "
                f"tag {tag_name!r}: {pydio_url!r} is not an exact-host "
                "download.pydio.com zip URL"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        print(f"[*] Computing SHA256 for Pydio Cells zip {pydio_url}...")
        pydio_sha256 = download_and_compute_sha256(pydio_url)
        lines = content.splitlines(keepends=True)
        pair = _bundle_url_sha_pair(lines, is_pydio_zip_url)
        if pair is None:
            msg = (
                f"Failed to update Pydio source URL in {formula_path}: "
                "no download.pydio.com url/sha256 pair matched"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        url_index, sha_index = pair
        content = _rewrite_bundle_url_pair(
            content, url_index, sha_index, pydio_url, ver, pydio_sha256
        )
        sha256_digest = pydio_sha256
        handled = True

    if os.path.basename(formula_path) == "misp.rb" and content != original_content:
        synced_content = _sync_misp_resources(content, repo, tag_name, token)
        if synced_content is None:
            msg = (
                f"Failed to synchronize MISP submodule resources for "
                f"{formula_path} at {tag_name}; formula left unchanged"
            )
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return False
        content = synced_content

    if content != original_content:
        content = _strip_stale_revision_if_advanced(original_content, content)
        if dry_run:
            print(
                f"[DRY-RUN] Upstream release formula {formula_path} has updates -> tag: {tag_name}, sha256: {sha256_digest}"
            )
        else:
            with open(formula_path, "w", encoding="utf-8") as f:
                f.write(content)
            print(f"[OK] Updated {formula_path} to {tag_name}")
        return True
    elif not handled:
        # Neither the GitHub tag-archive, release-asset, Xiph, nor Pydio URL
        # matched: this formula's source URL was never checked, so reporting
        # "already at <tag>" would be a false clean result. Fail explicitly.
        msg = (
            f"Failed to update {formula_path}: no GitHub tag-archive "
            f"or downloads.xiph.org source URL matched release {tag_name}; "
            "the formula URL was not checked"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    else:
        print(f"[*] No changes needed for {formula_path} (already at {tag_name})")
        return False


def fetch_raw_text(url: str, token: str = None) -> str:
    """Fetch a small plain-text file (e.g. flake.lock) with a bounded timeout."""
    req = urllib.request.Request(url)
    req.add_header("User-Agent", "Homebrew-Tap-Updater")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=_BUNDLE_NETWORK_TIMEOUT) as resp:
        return resp.read().decode("utf-8")


def parse_flake_lock_gufo_revision(lock_text: str) -> str:
    """Return the 40-hex gufo-org/gufo revision pinned by a flake.lock."""
    try:
        data = json.loads(lock_text)
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid flake.lock JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError("flake.lock root must be a JSON object")
    nodes = data.get("nodes", {})
    node = nodes.get("gufo", {}) if isinstance(nodes, dict) else {}
    locked = node.get("locked", {}) if isinstance(node, dict) else {}
    if not isinstance(locked, dict):
        raise ValueError("flake.lock gufo node has no locked object")
    if locked.get("owner") != "gufo-org" or locked.get("repo") != "gufo":
        raise ValueError("flake.lock gufo node is not gufo-org/gufo")
    rev = locked.get("rev", "")
    if not isinstance(rev, str) or not re.fullmatch(r"[0-9a-f]{40}", rev):
        raise ValueError("flake.lock gufo revision is not a 40-character commit SHA")
    return rev


_RELEASE_LOCK_TAG_RE = re.compile(r"\A[A-Za-z0-9._-]+\Z")


def _release_lock_patterns(repo: str):
    resource_re = re.compile(
        r'(resource "ds41-gufo-extension" do\s*\n\s*url "https://github\.com/'
        + re.escape(repo)
        + r'/archive/refs/tags/)([^"]+)\.tar\.gz("\s*\n\s*sha256 ")'
        r'[0-9a-fA-F]{64}(")'
    )
    main_re = re.compile(
        r'(url "https://github\.com/gufo-org/gufo/archive/)([0-9a-f]{40})'
        r'(\.tar\.gz"\s*\n\s*version ")([^"]+)("\s*\n\s*sha256 ")'
        r'[0-9a-fA-F]{64}(")'
    )
    return resource_re, main_re


def update_release_lock_formula(
    formula_path: str,
    repo: str,
    token: str = None,
    tag: str = "latest",
    dry_run: bool = False,
    errors: Optional[list] = None,
) -> bool:
    """Bump a source-extension formula and its flake.lock-pinned Gufo commit.

    Used by gufo-ds41: the formula main archive is gufo-org/gufo at the
    revision pinned in the extension release's flake.lock node ``gufo``,
    while the ``ds41-gufo-extension`` resource is the release tag archive.
    Both URLs/SHA256s and the formula version must move together; the
    upstream_release updater only knows the resource tag archive and cannot
    refresh the Gufo commit pin.
    """
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    rel = get_latest_release(repo, token, tag)
    tag_name = rel.get("tag_name", "")
    if not tag_name:
        msg = f"No release tag found for {repo}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    if not _RELEASE_LOCK_TAG_RE.match(tag_name):
        msg = f"Refusing unsafe release tag {tag_name!r} for {repo}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()
    resource_re, main_re = _release_lock_patterns(repo)
    resource_match = resource_re.search(content)
    main_match = main_re.search(content)
    if resource_match is None or main_match is None:
        msg = (
            f"Failed to update {formula_path}: expected release-lock "
            "resource and gufo commit archive anchors were not found"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    current_tag = resource_match.group(2)
    current_rev = main_match.group(2)
    new_version = _release_version(tag_name)
    current_tuple = _dotted_version_tuple(_release_version(current_tag))
    new_tuple = _dotted_version_tuple(new_version)
    if (
        current_tuple is not None
        and new_tuple is not None
        and new_tuple < current_tuple
    ):
        print(
            f"[*] Skipping {formula_path}: release {tag_name} does not advance "
            f"pinned extension tag {current_tag}"
        )
        return False

    flake_url = f"https://raw.githubusercontent.com/{repo}/{tag_name}/flake.lock"
    try:
        flake_text = fetch_raw_text(flake_url, token)
    except Exception as e:
        msg = f"Failed to fetch {flake_url}: {e}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    try:
        new_rev = parse_flake_lock_gufo_revision(flake_text)
    except ValueError as e:
        msg = f"Failed to parse flake.lock from {repo}@{tag_name}: {e}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    if tag_name == current_tag and new_rev == current_rev:
        print(f"[*] No changes needed for {formula_path} (already at {tag_name})")
        return False

    gufo_url = f"https://github.com/gufo-org/gufo/archive/{new_rev}.tar.gz"
    ext_url = f"https://github.com/{repo}/archive/refs/tags/{tag_name}.tar.gz"
    try:
        print(f"[*] Computing SHA256 for {gufo_url}...")
        gufo_sha = download_and_compute_sha256(gufo_url, token)
        print(f"[*] Computing SHA256 for {ext_url}...")
        ext_sha = download_and_compute_sha256(ext_url, token)
    except Exception as e:
        msg = f"Failed to download release-lock archives: {e}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    formula_version = f"{new_version}-gufo{new_rev[:7]}"
    updated = main_re.sub(
        lambda m: (
            f"{m.group(1)}{new_rev}{m.group(3)}{formula_version}"
            f"{m.group(5)}{gufo_sha}{m.group(6)}"
        ),
        content,
        count=1,
    )
    updated = resource_re.sub(
        lambda m: f"{m.group(1)}{tag_name}.tar.gz{m.group(3)}{ext_sha}{m.group(4)}",
        updated,
        count=1,
    )
    if updated == content:
        print(f"[*] No changes needed for {formula_path}")
        return False
    updated = _strip_stale_revision(updated)
    if dry_run:
        print(
            f"[DRY-RUN] Release-lock formula {formula_path} -> tag: {tag_name}, "
            f"gufo: {new_rev[:7]}, sha256: {gufo_sha} / {ext_sha}"
        )
    else:
        with open(formula_path, "w", encoding="utf-8") as f:
            f.write(updated)
        print(f"[OK] Updated {formula_path} to {tag_name} (gufo {new_rev[:7]})")
    return True


BUNDLE_LIVECHECK_HOSTS = {"hub.docker.com", "piston-meta.mojang.com"}
_MOJANG_META_HOST = "piston-meta.mojang.com"
_MOJANG_DATA_HOST = "piston-data.mojang.com"
_MOJANG_MANIFEST_PATH_RE = re.compile(r"^/mc/game/version_manifest_v2\.json$")
_MOJANG_VERSION_PATH_RE = re.compile(r"^/v1/packages/[0-9a-f]{40}/[^/]+\.json$")
_MOJANG_SERVER_PATH_RE = re.compile(r"^/v1/objects/([0-9a-f]{40})/server\.jar$")
_MOJANG_SERVER_URL_RE = re.compile(
    r"^https://piston-data\.mojang\.com/v1/objects/[0-9a-f]{40}/server\.jar$"
)
_MOJANG_VERSION_RE = re.compile(r"^v?(\d+(?:\.\d+)+)$")


def _bundle_version_from_livecheck_json(data) -> Optional[str]:
    """Pick the newest dotted-numeric version from a livecheck tag listing.

    Supports the two shapes bundle formulae declare in their ``livecheck``
    block: the Docker Hub tags API (``results[].name``, e.g. ``v4.23.0``)
    and Mojang's piston-meta version manifest (``latest.release``, e.g.
    ``26.4`` for minecraft-server). A leading ``v`` is stripped and
    non-version tags (``latest``) are ignored.
    """
    if not isinstance(data, dict):
        return None
    versions = []
    for entry in data.get("results", []) or []:
        if not isinstance(entry, dict):
            continue
        match = re.match(r"^v?(\d+(?:\.\d+)+)$", str(entry.get("name", "")))
        if match and _dotted_version_tuple(match.group(1)) is not None:
            versions.append(match.group(1))
    if not versions:
        latest = data.get("latest")
        if isinstance(latest, dict):
            match = re.match(r"^v?(\d+(?:\.\d+)+)$", str(latest.get("release", "")))
            if match and _dotted_version_tuple(match.group(1)) is not None:
                versions.append(match.group(1))
    if not versions:
        return None
    return max(versions, key=_dotted_version_tuple)


def _livecheck_url(content: str) -> Optional[str]:
    """URL declared in the first ``livecheck`` block, scanned line by line."""
    lines = content.splitlines()
    for index, line in enumerate(lines):
        if line.strip() != "livecheck do":
            continue
        for following in lines[index + 1 : index + 4]:
            match = re.match(r'\s*url\s+"([^"]+)"', following)
            if match:
                return match.group(1)
        return None
    return None


def _validated_bundle_livecheck_url(url: str) -> Optional[str]:
    """Rebuild a formula-declared livecheck URL from validated parts.

    The URL comes from formula file content, so it is validated
    before any request (https scheme, no credentials, allowlisted
    hostname) and then reconstructed from the matched allowlist
    hostname constant plus the parsed path/query, rather than
    fetched verbatim.
    """
    parsed = urllib.parse.urlparse(url)
    if (
        parsed.scheme != "https"
        or parsed.username is not None
        or parsed.password is not None
    ):
        return None
    host = next(
        (allowed for allowed in BUNDLE_LIVECHECK_HOSTS if allowed == parsed.hostname),
        None,
    )
    if host is None:
        return None
    rebuilt = f"https://{host}{parsed.path}"
    if parsed.query:
        rebuilt += f"?{parsed.query}"
    return rebuilt


def _formula_current_version(content: str) -> Optional[str]:
    """Explicit ``version`` line wins; otherwise derive from the first URL."""
    explicit = _VERSION_LINE_RE.search(content)
    if explicit:
        return explicit.group(1)
    url_match = re.search(r'^\s*url\s+"([^"]+)"', content, re.MULTILINE)
    if url_match:
        dotted = re.search(r"/v?(\d+(?:\.\d+)+)/", url_match.group(1))
        if dotted:
            return dotted.group(1)
    return None


def _bundle_latest_version(content: str, tag: str, formula_path: str) -> Optional[str]:
    """Newest bundle version: explicit tag wins, else the livecheck listing."""
    if tag and tag != "latest":
        return _release_version(tag)
    url = _livecheck_url(content)
    if not url:
        print(f"[-] No livecheck URL in {formula_path}; leaving unchanged")
        return None
    safe_url = _validated_bundle_livecheck_url(url)
    if safe_url is None:
        print(f"[-] Livecheck URL not allowlisted in {formula_path}; leaving unchanged")
        return None
    try:
        return _bundle_version_from_livecheck_json(fetch_json(safe_url))
    except Exception as ex:
        print(f"[-] Failed to fetch livecheck listing for {formula_path}: {ex}")
        return None


_BUNDLE_URL_LINE_RE = re.compile(r'^([ \t]*url[ \t]+")([^"\n]+)("[^\n]*\n?)$')
_BUNDLE_SHA_LINE_RE = re.compile(r'^([ \t]*sha256[ \t]+")[0-9a-fA-F]+("[^\n]*\n?)$')


def _bundle_url_sha_pair(lines, predicate):
    """(url index, sha256 index) for a matching url, allowing a version line."""
    for index, line in enumerate(lines[:-1]):
        match = _BUNDLE_URL_LINE_RE.match(line)
        if not (match and predicate(match.group(2))):
            continue
        for sha_index in (index + 1, index + 2):
            if sha_index >= len(lines):
                break
            if _BUNDLE_SHA_LINE_RE.match(lines[sha_index]):
                return index, sha_index
            if sha_index == index + 1 and not re.match(
                r'^\s*version\s+"', lines[sha_index]
            ):
                break
    return None


def _bundle_pair_index(lines, current_version):
    """Index of the first url line containing the version, sha-paired nearby."""
    pair = _bundle_url_sha_pair(lines, lambda url: current_version in url)
    return pair[0] if pair else None


def _rewrite_bundle_url_pair(
    content, url_index, sha_index, new_url, latest_version, sha256_digest
):
    """Write url + sha256 into the paired lines and bump explicit version."""
    lines = content.splitlines(keepends=True)
    url_match = _BUNDLE_URL_LINE_RE.match(lines[url_index])
    sha_match = _BUNDLE_SHA_LINE_RE.match(lines[sha_index])
    lines[url_index] = f"{url_match.group(1)}{new_url}{url_match.group(3)}"
    lines[sha_index] = f"{sha_match.group(1)}{sha256_digest}{sha_match.group(2)}"
    updated = "".join(lines)
    if re.search(r'^\s*version\s+"', updated, re.MULTILINE):
        updated = re.sub(
            r'^(\s*version\s+")[^"]+(")',
            lambda m: f"{m.group(1)}{latest_version}{m.group(2)}",
            updated,
            count=1,
            flags=re.MULTILINE,
        )
    return updated


def _rewrite_bundle_pair(content, current_version, latest_version, sha256_digest):
    """Substitute version + sha256 into the paired url/sha256 lines."""
    lines = content.splitlines(keepends=True)
    pair = _bundle_url_sha_pair(lines, lambda url: current_version in url)
    if pair is None:
        return None
    url_index, sha_index = pair
    url_match = _BUNDLE_URL_LINE_RE.match(lines[url_index])
    new_url = url_match.group(2).replace(current_version, latest_version, 1)
    updated = _rewrite_bundle_url_pair(
        content, url_index, sha_index, new_url, latest_version, sha256_digest
    )
    return new_url, updated


def _validated_mojang_url(url, host, path_re):
    """Rebuild a Mojang URL from an exact host and validated path."""
    if not isinstance(url, str):
        return None
    parsed = urllib.parse.urlparse(url)
    if (
        parsed.scheme != "https"
        or parsed.username is not None
        or parsed.password is not None
        or parsed.params
        or parsed.query
        or parsed.fragment
    ):
        return None
    try:
        hostname = parsed.hostname
        port = parsed.port
    except ValueError:
        return None
    if hostname != host or port is not None:
        return None
    if not path_re.match(parsed.path):
        return None
    return f"https://{host}{parsed.path}"


def _is_mojang_bundle_formula(content: str) -> bool:
    """True when the formula's primary or livecheck URL is Mojang piston."""
    candidates = []
    livecheck_url = _livecheck_url(content)
    if livecheck_url:
        candidates.append(livecheck_url)
    url_match = re.search(r'^\s*url\s+"([^"]+)"', content, re.MULTILINE)
    if url_match:
        candidates.append(url_match.group(1))
    for url in candidates:
        try:
            hostname = urllib.parse.urlparse(url).hostname
        except ValueError:
            continue
        if hostname in (_MOJANG_META_HOST, _MOJANG_DATA_HOST):
            return True
    return False


def _fetch_mojang_manifest(content: str, formula_path: str):
    """Fetch the allowlisted Mojang version manifest, or None fail-closed."""
    livecheck_url = _livecheck_url(content)
    manifest_url = _validated_mojang_url(
        livecheck_url, _MOJANG_META_HOST, _MOJANG_MANIFEST_PATH_RE
    )
    if manifest_url is None:
        print(
            f"[-] No validated Mojang version manifest in {formula_path}; leaving unchanged"
        )
        return None
    try:
        manifest = fetch_json(manifest_url)
    except Exception as ex:
        print(f"[-] Failed to fetch Mojang version manifest for {formula_path}: {ex}")
        return None
    if not isinstance(manifest, dict):
        print(
            f"[-] Invalid Mojang version manifest for {formula_path}; leaving unchanged"
        )
        return None
    return manifest


def _select_mojang_release(manifest, tag: str, formula_path: str) -> Optional[str]:
    """Pick the requested or latest release version from the manifest."""
    if tag and tag != "latest":
        raw_version = str(tag)
    else:
        latest = manifest.get("latest")
        raw_version = str(latest.get("release", "")) if isinstance(latest, dict) else ""
    match = _MOJANG_VERSION_RE.match(raw_version)
    if not match or _dotted_version_tuple(match.group(1)) is None:
        print(
            f"[-] Mojang manifest has no valid dotted release version "
            f"({raw_version!r}) for {formula_path}; leaving unchanged"
        )
        return None
    return match.group(1)


def _resolve_mojang_server_artifact(manifest, version: str, formula_path: str):
    """Resolve the validated server.jar URL for a Mojang release version."""
    versions = manifest.get("versions")
    version_entry = None
    if isinstance(versions, list):
        for entry in versions:
            if isinstance(entry, dict) and entry.get("id") == version:
                version_entry = entry
                break
    if version_entry is None:
        print(
            f"[-] Mojang manifest has no version entry for {version} "
            f"in {formula_path}; leaving unchanged"
        )
        return None
    metadata_url = _validated_mojang_url(
        version_entry.get("url"), _MOJANG_META_HOST, _MOJANG_VERSION_PATH_RE
    )
    if metadata_url is None:
        print(
            f"[-] Refusing unsafe Mojang version metadata URL for {version} "
            f"in {formula_path}"
        )
        return None
    try:
        metadata = fetch_json(metadata_url)
    except Exception as ex:
        print(
            f"[-] Failed to fetch Mojang metadata for {version} in {formula_path}: {ex}"
        )
        return None
    downloads = metadata.get("downloads") if isinstance(metadata, dict) else None
    server = downloads.get("server") if isinstance(downloads, dict) else None
    if not isinstance(server, dict):
        print(
            f"[-] Mojang metadata for {version} has no server download in {formula_path}"
        )
        return None
    artifact_url = _validated_mojang_url(
        server.get("url"), _MOJANG_DATA_HOST, _MOJANG_SERVER_PATH_RE
    )
    expected_sha1 = server.get("sha1")
    expected_size = server.get("size")
    if artifact_url is None:
        print(
            f"[-] Refusing unsafe Mojang server artifact URL for {version} "
            f"in {formula_path}"
        )
        return None
    path_match = _MOJANG_SERVER_PATH_RE.match(urllib.parse.urlparse(artifact_url).path)
    if (
        path_match is None
        or not isinstance(expected_sha1, str)
        or path_match.group(1) != expected_sha1
    ):
        print(
            f"[-] Refusing mismatched Mojang server artifact URL/SHA1 for {version} "
            f"in {formula_path}"
        )
        return None
    if (
        not isinstance(expected_size, int)
        or isinstance(expected_size, bool)
        or expected_size <= 0
    ):
        print(
            f"[-] Refusing invalid Mojang server artifact size for {version} "
            f"in {formula_path}"
        )
        return None
    return artifact_url, expected_sha1, expected_size


def _rewrite_mojang_bundle_pair(content, new_url, latest_version, sha256_digest):
    lines = content.splitlines(keepends=True)
    pair = _bundle_url_sha_pair(
        lines, lambda url: bool(_MOJANG_SERVER_URL_RE.match(url))
    )
    if pair is None:
        return None
    url_index, sha_index = pair
    return _rewrite_bundle_url_pair(
        content, url_index, sha_index, new_url, latest_version, sha256_digest
    )


def _update_mojang_bundle_formula(
    resolved_path: Path,
    content: str,
    current_version: str,
    tag: str,
    dry_run: bool,
    formula_path: str,
    errors: Optional[list] = None,
) -> bool:
    """Update a Mojang server.jar formula via piston-meta release metadata."""
    manifest = _fetch_mojang_manifest(content, formula_path)
    if manifest is None:
        _record_error(errors, f"Failed to fetch Mojang manifest for {formula_path}")
        return False
    latest_version = _select_mojang_release(manifest, tag, formula_path)
    if latest_version is None:
        _record_error(errors, f"Failed to select Mojang release for {formula_path}")
        return False
    current_tuple = _dotted_version_tuple(current_version)
    latest_tuple = _dotted_version_tuple(latest_version)
    if (
        current_tuple is not None
        and latest_tuple is not None
        and latest_tuple <= current_tuple
    ):
        print(
            f"[*] Skipping {formula_path}: latest Mojang release {latest_version} "
            f"does not advance pinned version {current_version}"
        )
        return False
    resolved_artifact = _resolve_mojang_server_artifact(
        manifest, latest_version, formula_path
    )
    if resolved_artifact is None:
        _record_error(errors, f"Failed to resolve Mojang server artifact for {formula_path}")
        return False
    artifact_url, expected_sha1, expected_size = resolved_artifact
    if (
        _rewrite_mojang_bundle_pair(content, artifact_url, latest_version, "0" * 64)
        is None
    ):
        msg = (
            f"Failed to update {formula_path}: Mojang server.jar "
            "url/sha256 pair was not found"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    print(
        f"[*] Computing SHA256 for Mojang server release {latest_version} "
        f"({artifact_url})..."
    )
    try:
        sha256_digest = download_and_compute_sha256(
            artifact_url,
            expected_sha1=expected_sha1,
            expected_size=expected_size,
        )
    except Exception as ex:
        msg = f"Error downloading {artifact_url}: {ex}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    updated = _rewrite_mojang_bundle_pair(
        content, artifact_url, latest_version, sha256_digest
    )
    if updated is None or updated == content:
        print(f"[*] No changes needed for {formula_path} (already at {latest_version})")
        return False
    updated = _strip_stale_revision(updated)
    if dry_run:
        print(
            f"[DRY-RUN] Mojang bundle formula {formula_path} has updates -> "
            f"version: {latest_version}, sha256: {sha256_digest}"
        )
    else:
        resolved_path.write_text(updated, encoding="utf-8")
        print(f"[OK] Updated {formula_path} to {latest_version}")
    return True


def update_bundle_release_formula(
    formula_path: str,
    tag: str = "latest",
    dry_run: bool = False,
    base_dir: str = None,
    errors: Optional[list] = None,
) -> bool:
    """Update a direct-bundle formula (e.g. stremio-service's server.js).

    Bundle formulae pin a prebuilt artifact published on a vendor host
    (``dl.strem.io/server/v<version>/desktop/server.js``), not a GitHub
    tag archive or release asset, so the GitHub release updater cannot
    rewrite their ``url``/``sha256`` pair. The newest version comes
    from the formula's own ``livecheck`` URL (the same source
    ``brew bump`` uses); the bundle URL is produced by substituting
    the new version into the pinned URL, and its sha256 is computed
    from the bundle itself. No GitHub token is sent to the vendor
    host. An explicit ``--tag`` overrides the livecheck listing.

    ``formula_path`` must resolve inside ``base_dir`` (the CLI
    ``--formula-dir``); paths escaping it are refused.
    """
    if not base_dir:
        msg = "Bundle update requires a base directory; leaving unchanged"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False
    resolved_path = _resolve_contained(formula_path, Path(base_dir).resolve())
    if resolved_path is None or not resolved_path.is_file():
        msg = f"Formula not found under {base_dir}: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    content = resolved_path.read_text(encoding="utf-8")
    current_version = _formula_current_version(content)
    if not current_version:
        msg = f"Cannot derive current version for {formula_path}; leaving unchanged"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    if _is_mojang_bundle_formula(content):
        return _update_mojang_bundle_formula(
            resolved_path,
            content,
            current_version,
            tag,
            dry_run,
            formula_path,
            errors=errors,
        )

    latest_version = _bundle_latest_version(content, tag, formula_path)
    if not latest_version:
        msg = f"No bundle version found for {formula_path}; leaving unchanged"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    current_tuple = _dotted_version_tuple(current_version)
    latest_tuple = _dotted_version_tuple(latest_version)
    if (
        current_tuple is not None
        and latest_tuple is not None
        and latest_tuple <= current_tuple
    ):
        print(
            f"[*] Skipping {formula_path}: latest bundle {latest_version} "
            f"does not advance pinned version {current_version}"
        )
        return False

    pair = _rewrite_bundle_pair(content, current_version, latest_version, "0" * 64)
    if pair is None:
        msg = f"No bundle URL containing {current_version} in {formula_path}; left unchanged"
        print(f"[*] {msg}")
        _record_error(errors, msg)
        return False
    new_url = pair[0]

    print(f"[*] Computing SHA256 for bundle release {latest_version} ({new_url})...")
    try:
        sha256_digest = download_and_compute_sha256(new_url)
    except Exception as ex:
        msg = f"Error downloading {new_url}: {ex}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    _, updated = _rewrite_bundle_pair(
        content, current_version, latest_version, sha256_digest
    )
    if updated == content:
        print(f"[*] No changes needed for {formula_path} (already at {latest_version})")
        return False

    updated = _strip_stale_revision(updated)

    if dry_run:
        print(
            f"[DRY-RUN] Bundle release formula {formula_path} has updates -> version: {latest_version}, sha256: {sha256_digest}"
        )
    else:
        resolved_path.write_text(updated, encoding="utf-8")
        print(f"[OK] Updated {formula_path} to {latest_version}")
    return True


def update_upstream_commit_formula(
    formula_path: str,
    repo: str,
    branch: str = "main",
    token: str = None,
    commit_sha: str = None,
    sha256_digest: str = None,
    dry_run: bool = False,
    errors: Optional[list] = None,
) -> bool:
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()

    # The generic commit updater rewrites the primary GitHub commit-archive
    # url and the first sha256 together. Refuse formulae whose primary url
    # is anything else (e.g. a PyPI sdist): replacing only the checksum
    # would make url and sha256 describe different archives.
    first_url = re.search(r'(?m)^\s*url\s+"([^"]+)"', content)
    if not first_url or not re.fullmatch(
        r"https://github\.com/[^/]+/[^/]+/archive/[a-fA-F0-9]+\.tar\.gz",
        first_url.group(1),
    ):
        print(
            f"[*] Skipping {formula_path}: generic commit updater only rewrites "
            "GitHub commit-archive formulae (url and sha256 together)"
        )
        return False

    current_ver_match = re.search(r'version\s+"([^"]+)"', content)
    current_version = current_ver_match.group(1) if current_ver_match else "0.0.0"
    current_parts = _split_commit_version(current_version)
    base_version = current_parts[0] if current_parts else current_version

    if commit_sha:
        commit_data = get_commit(repo, commit_sha, token)
        commit_sha = commit_data.get("sha") or commit_sha
    else:
        commit_data = get_latest_commit(repo, branch, token)
        commit_sha = commit_data.get("sha", "")

    if not commit_sha:
        msg = f"No commit SHA found for {repo}/{branch}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    commit_timestamp = _commit_timestamp(commit_data)
    commit_date = (
        f"{commit_timestamp[:4]}-{commit_timestamp[4:6]}-{commit_timestamp[6:8]}"
    )
    new_version = _commit_version(base_version, commit_timestamp, commit_sha)

    if not _is_monotonic_bump(new_version, current_version):
        print(
            f"[*] Skipping {formula_path}: commit {commit_sha[:7]} ({commit_date}) "
            f"would not advance version {current_version}"
        )
        return False

    tarball_url = f"https://github.com/{repo}/archive/{commit_sha}.tar.gz"
    if not sha256_digest:
        print(f"[*] Computing SHA256 for commit {commit_sha[:7]} ({tarball_url})...")
        sha256_digest = download_and_compute_sha256(tarball_url, token)

    original_content = content

    content = re.sub(
        r'url\s+"https://github\.com/[^/]+/[^/]+/archive/[a-fA-F0-9]+\.tar\.gz"',
        f'url "{tarball_url}"',
        content,
        count=1,
    )

    content = _VERSION_ATTR_RE.sub(
        f'version "{new_version}"',
        content,
        count=1,
    )
    content = re.sub(
        r'sha256\s+"[a-fA-F0-9]+"',
        f'sha256 "{sha256_digest}"',
        content,
        count=1,
    )

    if content != original_content:
        content = _strip_stale_revision_if_advanced(original_content, content)
        if dry_run:
            print(
                f"[DRY-RUN] Upstream commit formula {formula_path} has updates -> commit: {commit_sha[:7]} ({commit_date}), sha256: {sha256_digest}"
            )
        else:
            with open(formula_path, "w", encoding="utf-8") as f:
                f.write(content)
            print(
                f"[OK] Updated {formula_path} to commit {commit_sha[:7]} ({commit_date})"
            )
        return True
    else:
        print(f"[*] No changes needed for {formula_path} (already at {commit_sha[:7]})")
        return False


def _rolling_release_asset_map(
    rel: dict, token: Optional[str], failed_assets: set[str]
) -> Dict[str, Tuple[str, str]]:
    asset_map: Dict[str, Tuple[str, str]] = {}
    for asset in rel.get("assets", []):
        name = asset.get("name", "")
        role = sd_asset_role(name)
        if not role or role in asset_map:
            continue
        digest = asset.get("digest")
        if digest and digest.startswith("sha256:"):
            asset_map[role] = (name, digest.split("sha256:", 1)[1])
            continue
        print(f"[*] Downloading {name} to compute SHA256...")
        try:
            sha = download_and_compute_sha256(
                asset.get("browser_download_url"), token
            )
        except Exception as ex:
            print(f"[-] Error downloading {name}: {ex}")
            if name:
                failed_assets.add(name)
            continue
        asset_map[role] = (name, sha)
    return asset_map


def update_rolling_release_formula(
    formula_path: str,
    repo: str,
    token: str = None,
    tag: str = "latest",
    dry_run: bool = False,
    errors: Optional[list] = None,
) -> bool:
    if not os.path.exists(formula_path):
        msg = f"Formula not found: {formula_path}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    rel = get_latest_release(repo, token, tag)
    tag_name = rel.get("tag_name", "")
    if not tag_name:
        msg = f"No release tag found for {repo}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    print(f"[+] Found rolling release: {tag_name} ({rel.get('name', '')})")

    version_match = re.search(r"master-(\d+)", tag_name)
    version_str = version_match.group(1) if version_match else tag_name

    failed_assets: set[str] = set()
    asset_map = _rolling_release_asset_map(rel, token, failed_assets)

    with open(formula_path, "r", encoding="utf-8") as f:
        content = f.read()

    matched_count = 0
    unreplaced: list[str] = []

    def url_replacer(match: re.Match) -> str:
        nonlocal matched_count
        old_filename = match.group("filename")
        role = sd_asset_role(old_filename)
        if role is None or role not in asset_map:
            unreplaced.append(old_filename)
            print(
                f"[*] No matching asset for {old_filename}; keeping existing URL"
            )
            return match.group(0)

        matched_count += 1
        name, sha = asset_map[role]
        return (
            f'url "https://github.com/{repo}/releases/download/{tag_name}/{name}"\n'
            f"{match.group('extra')}"
            f'{match.group("sha_indent")}sha256 "{sha}"'
        )

    updated_content = _RELEASE_URL_PAIR_RE.sub(url_replacer, content)

    failed_hits = _has_failed_referenced_asset(
        unreplaced, failed_assets, role_function=sd_asset_role
    )
    if failed_hits or (matched_count > 0 and unreplaced):
        missing = failed_hits or unreplaced
        msg = (
            f"Unreplaced rolling release asset(s) for {formula_path} at {tag_name}: "
            f"{', '.join(missing)}"
        )
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return False

    if matched_count == 0:
        print(f"[*] No matching assets for {formula_path}; version left unchanged")
        return False

    updated_content = _VERSION_ATTR_RE.sub(
        f'version "{version_str}"',
        updated_content,
        count=1,
    )

    if updated_content == content:
        print(f"[*] No changes needed for {formula_path} (already at {tag_name})")
        return False

    updated_content = _strip_stale_revision_if_advanced(content, updated_content)

    if dry_run:
        print(f"[DRY-RUN] Rolling release formula {formula_path} -> tag: {tag_name}")
    else:
        with open(formula_path, "w", encoding="utf-8") as f:
            f.write(updated_content)
        print(f"[OK] Updated {formula_path} to {tag_name}")
    return True


# Backward compatibility alias
update_formula_content = update_builder_formula_content


def _resolve_builder_release(cfg, formula_path, token, tag, errors=None):
    repo = cfg["repo"]

    if tag == "latest":
        try:
            release = find_latest_release_with_assets(repo, formula_path, token)
        except Exception as e:
            msg = f"Failed to fetch release for {repo}: {e}"
            print(f"[-] {msg}")
            _record_error(errors, msg)
            return None, None

        if release:
            return release, repo
        return None, None

    try:
        release = get_latest_release(repo, token, tag)
    except Exception as e:
        msg = f"Failed to fetch release for {repo}: {e}"
        print(f"[-] {msg}")
        _record_error(errors, msg)
        return None, None

    if release:
        return release, repo

    return None, None


def _release_asset_shas(release, token, failed_assets=None):
    asset_shas = {}
    for asset in release.get("assets", []):
        name = asset.get("name")
        if not name:
            continue
        digest = asset.get("digest")
        if digest and digest.startswith("sha256:"):
            asset_shas[name] = digest.split("sha256:", 1)[1]
            continue

        download_url = asset.get("browser_download_url")
        print(f"[*] Downloading {name} to compute SHA256...")
        try:
            asset_shas[name] = download_and_compute_sha256(download_url, token)
        except Exception as ex:
            print(f"[-] Error downloading {name}: {ex}")
            if failed_assets is not None:
                failed_assets.add(name)
    return asset_shas


def sync_pin_entry(ledger_path: str, target: str, formula_path: str) -> None:
    """Update formula_sha256 in .github/upstream-pins.json for an updated formula."""
    if not os.path.exists(ledger_path) or not os.path.exists(formula_path):
        return
    with open(ledger_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    pkg = data.get("packages", {}).get(target)
    if not isinstance(pkg, dict):
        return
    with open(formula_path, "rb") as f:
        pkg["formula_sha256"] = hashlib.sha256(f.read()).hexdigest()
    with open(ledger_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")


def _resolve_contained(path: str | Path, base: Path) -> Optional[Path]:
    """Resolve ``path``; return it only if it stays inside ``base``.

    Canonicalising with ``Path.resolve()`` collapses ``..`` components
    and symlinks before the containment check, so a CLI-supplied path
    (e.g. ``--formula-dir``) cannot escape the trusted base directory
    (S8707 path-injection hardening).
    """
    resolved = Path(path).resolve()
    if resolved == base or base not in resolved.parents:
        return None
    return resolved


def _matching_packages_entry(packages: dict, formula_name: str) -> dict | None:
    """Return the first registry entry matching ``formula_name``, or None.

    An entry matches when its registry key equals ``formula_name`` or its
    ``formula`` field does. Non-dict entries are skipped. Extracted from
    ``sync_packages_entry`` to keep that function's cognitive complexity
    within the repository limit (S3776) without suppression.
    """
    for name, entry in packages.items():
        if not isinstance(entry, dict):
            continue
        if name == formula_name or entry.get("formula") == formula_name:
            return entry
    return None


_GITHUB_TAG_URL_RES = (
    # Tag-archive URLs rewritten by update_upstream_release_formula:
    #   url "https://github.com/<owner>/<repo>/archive/refs/tags/<tag>.tar.gz"
    re.compile(
        r'url\s+"https://github\.com/[^/"]+/[^/"]+/archive/refs/tags/'
        r'([^/"]+?)\.(?:tar\.gz|tgz|zip)"'
    ),
    # Release-asset URLs rewritten by the builder/rolling updaters:
    #   url "https://github.com/<owner>/<repo>/releases/download/<tag>/<file>"
    re.compile(r'url\s+"https://github\.com/[^/"]+/[^/"]+/releases/download/([^/"]+)/'),
    # Xiph release tarballs rewritten by update_upstream_release_formula:
    #   url "https://downloads.xiph.org/releases/icecast/icecast-<ver>.tar.gz"
    # (icecast: the formula pins the Xiph source tarball, not a GitHub
    # archive; a targeted bump rewrites only this URL and its sha256,
    # so the registry must follow the tarball's version or the shadow
    # build keeps requesting the stale one). Exact-host validated via
    # is_xiph_tarball_url at the call site before trusting the match.
    re.compile(
        r'url\s+"https://downloads\.xiph\.org/releases/icecast/icecast-([^/"]+?)\.tar\.gz"'
    ),
)


def _url_derived_version(content: str) -> Optional[str]:
    """Derive a version from the release tag in a formula's URL, or None.

    URL-only formulae (e.g. fider's tag-archive URL, peergos's
    release-asset jar URL, icecast's Xiph tarball URL) have no explicit
    ``version`` line and the updater rewrites only that URL and its
    sha256, so the embedded release is the updater's selection. A
    leading ``v`` is stripped (via ``_release_version``); tags that do
    not start with a digit after stripping are not guessed at. Xiph
    candidates must additionally pass ``is_xiph_tarball_url`` (exact
    downloads.xiph.org host, expected tarball path) so a lookalike
    attacker-host URL can never set the registry version.
    """
    for pattern in _GITHUB_TAG_URL_RES:
        match = pattern.search(content)
        if not match:
            continue
        candidate = match.group(0)
        url_match = re.search(r'"([^"]+)"', candidate)
        if url_match is not None and _is_xiph_url_host(url_match.group(1)):
            # Only a Xiph-pattern match can parse to the Xiph host
            # (the GitHub patterns pin their own literal host), so
            # this gate only ever fires for Xiph candidates (see
            # test_update_upstream_release_formula_mixed_lookalike_and_real_url):
            # re-validate the matched URL with the full exact-host
            # shape check before trusting the capture. Substring
            # containment of "downloads.xiph.org" anywhere in the URL
            # is not a check.
            if not is_xiph_tarball_url(url_match.group(1)):
                continue
        version = _release_version(match.group(1))
        return version if re.match(r"\d", version) else None
    return None


def sync_packages_entry(packages_path: str, formula_path: str) -> None:
    """Update ``version`` in ``pkg/packages.json`` for an updated formula.

    An explicit ``version "..."`` line wins; URL-only formulae fall back
    to the version derived from the GitHub tag in their URL (see
    ``_url_derived_version``; this covers both fider's tag-archive URL
    and peergos's release-asset URL). Formulae whose version cannot
    be derived either way leave the registry entry unchanged.
    Keeps the standalone registry in step with formula bumps so a
    default standalone dispatch does not read a stale version (and
    then rejects the keg installed from the bumped formula).

    ``packages_path`` is the trusted anchor: in ``main()`` it is derived
    from this script's location (``<tap>/pkg/packages.json``), so the
    tap root is its grandparent (or its parent when a caller keeps the
    registry file directly at the root). The CLI-derived
    ``formula_path`` must resolve inside that root; paths escaping it
    (via ``..`` or symlinks) are refused instead of being opened.
    """
    packages_resolved = Path(packages_path).resolve()
    tap_root = (
        packages_resolved.parent.parent
        if packages_resolved.parent.name == "pkg"
        else packages_resolved.parent
    )
    packages_file = _resolve_contained(packages_resolved, tap_root)
    formula_file = _resolve_contained(formula_path, tap_root)
    if packages_file is None or formula_file is None:
        return
    if not packages_file.is_file() or not formula_file.is_file():
        return
    with open(formula_file, "r", encoding="utf-8") as f:
        content = f.read()
    match = _VERSION_LINE_RE.search(content)
    version = match.group(1) if match else _url_derived_version(content)
    if not version:
        return
    formula_name = formula_file.stem
    with open(packages_file, "r", encoding="utf-8") as f:
        data = json.load(f)
    packages = data.get("packages", {})
    if not isinstance(packages, dict):
        return
    entry = _matching_packages_entry(packages, formula_name)
    if entry is None or entry.get("version") == version:
        return
    entry["version"] = version
    with open(packages_file, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")


def _allowed_output_root_pairs() -> list[tuple[str, str]]:
    candidates = [
        os.getcwd(),
        os.path.join(os.path.dirname(__file__), ".."),
    ]
    runner_temp = os.environ.get("RUNNER_TEMP")
    if runner_temp and os.path.realpath(runner_temp) not in ("/tmp", "/var/tmp"):
        candidates.append(runner_temp)
    pairs: list[tuple[str, str]] = []
    seen_real: set[str] = set()
    for base in candidates:
        raw_base = os.path.abspath(base)
        real_base = os.path.realpath(base)
        if real_base in seen_real:
            continue
        seen_real.add(real_base)
        pairs.append((raw_base, real_base))
    return pairs


def _has_symlink_component(base_dir: str, rel_parts: tuple[str, ...]) -> bool:
    cur = base_dir
    for part in rel_parts:
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(st.st_mode):
            return True
    return False


def _check_raw_symlinks_against_base(abs_raw: str, base: str, raw_path: str) -> None:
    try:
        common = os.path.commonpath([abs_raw, base])
    except ValueError:
        return
    if common != base or abs_raw == base:
        return
    rel_parts = Path(os.path.relpath(abs_raw, base)).parts
    if not rel_parts or rel_parts == (".",) or ".." in rel_parts:
        return
    if _has_symlink_component(base, rel_parts):
        raise ValueError(f"Refusing symlink in output path: {raw_path}")


def _reject_raw_symlinks(
    abs_raw: str, root_pairs: list[tuple[str, str]], raw_path: str
) -> None:
    for raw_base, real_base in root_pairs:
        _check_raw_symlinks_against_base(abs_raw, raw_base, raw_path)
        _check_raw_symlinks_against_base(abs_raw, real_base, raw_path)


def _resolve_under_root(
    candidate_real: str, root_real: str, raw_path: str
) -> Optional[str]:
    try:
        common = os.path.commonpath([candidate_real, root_real])
    except ValueError:
        return None
    if common != root_real or candidate_real == root_real:
        return None
    rel_parts = Path(os.path.relpath(candidate_real, root_real)).parts
    if not rel_parts or rel_parts == (".",) or ".." in rel_parts:
        return None
    if _has_symlink_component(root_real, rel_parts):
        raise ValueError(f"Refusing symlink in output path: {raw_path}")
    return candidate_real


def _resolve_safe_output_path(raw_path: str) -> str:
    if not raw_path or "\x00" in raw_path:
        raise ValueError(f"Invalid output path: {raw_path!r}")
    root_pairs = _allowed_output_root_pairs()
    _reject_raw_symlinks(os.path.abspath(raw_path), root_pairs, raw_path)

    candidate_real = os.path.realpath(raw_path)
    for _, root_real in root_pairs:
        resolved = _resolve_under_root(candidate_real, root_real, raw_path)
        if resolved is not None:
            return resolved
    raise ValueError(f"Refusing output path outside allowed roots: {raw_path}")


def _write_json_file(raw_path: str, payload: object) -> None:
    safe_path = _resolve_safe_output_path(raw_path)
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(safe_path, flags, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError(f"Refusing non-regular output file: {raw_path}")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            fd = -1
            json.dump(payload, f, indent=2)
            f.write("\n")
    finally:
        if fd >= 0:
            os.close(fd)


def main():
    parser = argparse.ArgumentParser(
        description="Update Homebrew Tap Formulae with new releases and commits"
    )
    parser.add_argument(
        "--repo",
        choices=list(CONFIG.keys()) + ["all"],
        default="all",
        help="Target builder repo or formula key",
    )
    parser.add_argument(
        "--tag", default="latest", help="Specific release tag or 'latest'"
    )
    parser.add_argument(
        "--commit",
        default=None,
        help="Explicit target commit SHA for upstream_commit formulae",
    )
    parser.add_argument(
        "--sha256", default=None, help="Precomputed sha256 checksum for the archive"
    )
    parser.add_argument(
        "--token", default=os.environ.get("GITHUB_TOKEN"), help="GitHub API token"
    )
    parser.add_argument(
        "--formula-dir",
        default=os.path.join(os.path.dirname(__file__), "..", "Formula"),
        help="Path to Formula directory",
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="Print updates without modifying files"
    )
    parser.add_argument(
        "--builders-only",
        action="store_true",
        help="Only process multi-asset BUILDER targets",
    )
    parser.add_argument(
        "--skip-upstream-releases",
        action="store_true",
        help=(
            "Skip upstream release-tag formulae handled by brew bump "
            "(bundle and companion-synced formulae stay on the syncing updater)"
        ),
    )
    parser.add_argument(
        "--sync-pins",
        action="store_true",
        help="Update formula_sha256 in .github/upstream-pins.json for modified formulae",
    )
    parser.add_argument(
        "--max-updates",
        type=int,
        default=0,
        help="Optional cap on the number of updated formulae per run (0 = unlimited)",
    )
    parser.add_argument(
        "--output-json",
        default=None,
        help="Optional path to write structured JSON list of updated targets",
    )
    parser.add_argument(
        "--errors-json",
        default=None,
        help="Optional path to write structured JSON list of failed targets",
    )

    args = parser.parse_args()

    targets = select_targets(
        args.repo,
        builders_only=args.builders_only,
        skip_upstream_releases=args.skip_upstream_releases,
    )

    ledger_path = os.path.join(
        os.path.dirname(__file__), "..", ".github", "upstream-pins.json"
    )
    packages_path = os.path.join(
        os.path.dirname(__file__), "..", "pkg", "packages.json"
    )
    updated_targets = []
    updated_records = []
    error_records = []

    for target in targets:
        if args.max_updates and len(updated_targets) >= args.max_updates:
            print(f"[*] Reached --max-updates={args.max_updates}; stopping.")
            break

        cfg = CONFIG[target]
        target_type = cfg["type"]
        repo_name = cfg["repo"]
        formula_files = cfg.get("formulae", [])

        print(f"\n[>] Processing {target} ({repo_name}, type: {target_type})...")

        for formula_file in formula_files:
            formula_path = os.path.join(args.formula_dir, formula_file)
            changed = False
            target_errors = []

            if target_type == "builder":
                release, release_repo = _resolve_builder_release(
                    cfg, formula_path, args.token, args.tag, errors=target_errors
                )
                if not release:
                    if not target_errors:
                        print(f"[*] No release with matching assets for {formula_file}")
                else:
                    tag_name = release.get("tag_name", "")
                    print(
                        f"[+] Found builder release: {tag_name} ({release.get('name', '')})"
                    )
                    try:
                        failed_assets: set[str] = set()
                        changed = update_builder_formula_content(
                            formula_path,
                            tag_name,
                            _release_asset_shas(
                                release, args.token, failed_assets=failed_assets
                            ),
                            repo_name=release_repo,
                            dry_run=args.dry_run,
                            errors=target_errors,
                            failed_assets=failed_assets,
                        )
                    except Exception as e:
                        msg = f"Failed to update builder formula {formula_file}: {e}"
                        print(f"[-] {msg}")
                        target_errors.append(msg)

            elif target_type == "upstream_release":
                try:
                    changed = update_upstream_release_formula(
                        formula_path,
                        repo_name,
                        args.token,
                        args.tag,
                        args.dry_run,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update upstream release formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "release_lock":
                try:
                    changed = update_release_lock_formula(
                        formula_path,
                        repo_name,
                        args.token,
                        args.tag,
                        args.dry_run,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update release-lock formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "bundle_release":
                try:
                    changed = update_bundle_release_formula(
                        formula_path,
                        tag=args.tag,
                        dry_run=args.dry_run,
                        base_dir=args.formula_dir,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update bundle release formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "multi_asset_release":
                try:
                    changed = update_multi_asset_release_formula(
                        formula_path,
                        repo_name,
                        args.token,
                        args.tag,
                        args.dry_run,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update multi-asset release formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "rolling_release":
                try:
                    changed = update_rolling_release_formula(
                        formula_path,
                        repo_name,
                        args.token,
                        args.tag,
                        args.dry_run,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update rolling release formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "upstream_commit":
                branch = cfg.get("branch", "main")
                try:
                    changed = update_upstream_commit_formula(
                        formula_path,
                        repo_name,
                        branch=branch,
                        token=args.token,
                        commit_sha=args.commit,
                        sha256_digest=args.sha256,
                        dry_run=args.dry_run,
                        errors=target_errors,
                    )
                except Exception as e:
                    msg = f"Failed to update upstream commit formula {formula_file}: {e}"
                    print(f"[-] {msg}")
                    target_errors.append(msg)

            elif target_type == "runtime":
                print(
                    f"[*] Runtime formula {formula_file} uses coordinated toolchain updates; skipping."
                )

            if changed:
                if args.sync_pins and not args.dry_run:
                    try:
                        sync_pin_entry(ledger_path, target, formula_path)
                        sync_packages_entry(packages_path, formula_path)
                    except Exception as e:
                        msg = f"Failed to sync metadata for {formula_file}: {e}"
                        print(f"[-] {msg}")
                        target_errors.append(msg)
                if not target_errors and target not in updated_targets:
                    updated_targets.append(target)
                    updated_records.append(
                        {
                            "target": target,
                            "formula": os.path.splitext(formula_file)[0],
                            "repo": repo_name,
                            "type": target_type,
                        }
                    )

            if target_errors:
                error_records.append(
                    {
                        "target": target,
                        "formula": os.path.splitext(formula_file)[0],
                        "repo": repo_name,
                        "type": target_type,
                        "error": "; ".join(target_errors),
                    }
                )

    if args.output_json:
        _write_json_file(args.output_json, updated_records)

    if args.errors_json:
        _write_json_file(args.errors_json, error_records)

    if "GITHUB_OUTPUT" in os.environ and os.path.exists(os.environ["GITHUB_OUTPUT"]):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"updated_targets={','.join(updated_targets)}\n")
            f.write(f"has_updates={'true' if updated_targets else 'false'}\n")
            f.write(f"has_errors={'true' if error_records else 'false'}\n")
    print(
        f"\n[*] Summary: {len(updated_targets)} formula(e) updated: "
        f"{', '.join(updated_targets) if updated_targets else 'none'}"
    )
    if error_records:
        print(
            f"[*] Errors: {len(error_records)} target(s) failed: "
            f"{', '.join(rec['target'] for rec in error_records)}"
        )


if __name__ == "__main__":
    main()
