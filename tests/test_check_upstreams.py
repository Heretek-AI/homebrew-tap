import importlib.util
import json
import subprocess
import sys
from pathlib import Path
import pytest

SCRIPT_PATH = Path(__file__).resolve().parent.parent / ".github" / "scripts" / "check_upstreams.py"
FIXTURES_DIR = Path(__file__).resolve().parent / "fixtures"


def test_check_upstreams_dry_run():
    cmd = [sys.executable, str(SCRIPT_PATH), "--dry-run"]
    res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert res.returncode == 0, f"check_upstreams failed: {res.stderr}"
    assert "Active Jobs Scheduled" in res.stdout or "Total jobs to execute:" in res.stdout
    assert "Excluded" in res.stdout or "SKIPPED" in res.stdout


def test_check_upstreams_custom_ledger(tmp_path):
    test_ledger = {
        "schema_version": 1,
        "rocm": {
            "min_version": "10.1.0",
            "last_build_stamp": "20261105"
        },
        "packages": {
            "testpkg": {
                "formula": "testpkg",
                "remote": "https://github.com/example/testpkg.git",
                "repo": "example/testpkg",
                "branch": "main",
                "track": "commit",
                "variants": {
                    "cpu": {
                        "status": "enabled",
                        "backend": "cpu",
                        "default": True,
                        "runner": "ubuntu-24.04",
                        "bottle_tag": "x86_64_linux",
                        "last_built_commit": "abc1234",
                        "last_rocm_stamp": None
                    },
                    "metal": {
                        "status": "excluded",
                        "reason": "Not supported"
                    }
                }
            }
        }
    }
    ledger_file = tmp_path / "ledger.json"
    ledger_file.write_text(json.dumps(test_ledger), encoding="utf-8")

    # Run with offline fixtures to avoid network calls
    fixtures_dir = tmp_path / "fixtures"
    fixtures_dir.mkdir()
    (fixtures_dir / "testpkg.json").write_text(json.dumps({"target": "abc1234"}), encoding="utf-8")
    (fixtures_dir / "rocm_gfx1151.json").write_text(json.dumps({"build_stamp": "20261105", "filename": "dummy.tar.gz"}), encoding="utf-8")

    cmd = [
        sys.executable, str(SCRIPT_PATH),
        "--ledger", str(ledger_file),
        "--offline-fixtures", str(fixtures_dir),
        "--dry-run"
    ]
    res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert res.returncode == 0
    assert "Total jobs to execute: 0" in res.stdout


def test_check_upstreams_detects_update(tmp_path):
    test_ledger = {
        "schema_version": 1,
        "rocm": {
            "min_version": "10.1.0",
            "last_build_stamp": "20261105"
        },
        "packages": {
            "testpkg": {
                "formula": "testpkg",
                "remote": "https://github.com/example/testpkg.git",
                "repo": "example/testpkg",
                "branch": "main",
                "track": "commit",
                "variants": {
                    "cpu": {
                        "status": "enabled",
                        "backend": "cpu",
                        "default": True,
                        "runner": "ubuntu-24.04",
                        "bottle_tag": "x86_64_linux",
                        "last_built_commit": "oldcommit123",
                        "last_rocm_stamp": None
                    }
                }
            }
        }
    }
    ledger_file = tmp_path / "ledger.json"
    ledger_file.write_text(json.dumps(test_ledger), encoding="utf-8")

    fixtures_dir = tmp_path / "fixtures"
    fixtures_dir.mkdir()
    (fixtures_dir / "testpkg.json").write_text(json.dumps({"target": "newcommit456"}), encoding="utf-8")
    (fixtures_dir / "rocm_gfx1151.json").write_text(json.dumps({"build_stamp": "20261105", "filename": "dummy.tar.gz"}), encoding="utf-8")

    cmd = [
        sys.executable, str(SCRIPT_PATH),
        "--ledger", str(ledger_file),
        "--offline-fixtures", str(fixtures_dir),
        "--dry-run"
    ]
    res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert res.returncode == 0
    assert "Total jobs to execute: 1" in res.stdout
    assert "upstream-update" in res.stdout


def _load_check_upstreams():
    spec = importlib.util.spec_from_file_location("check_upstreams", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_latest_dotted_version_picks_newest_tag():
    module = _load_check_upstreams()
    assert module._latest_dotted_version(["latest", "v4.23.0", "v4.24.1", "4.24.0"]) == "4.24.1"
    assert module._latest_dotted_version(["latest"]) is None
    assert module._latest_dotted_version([]) is None


def test_fetch_latest_bundle_version_reads_formula_livecheck(tmp_path, monkeypatch):
    # Regression for stremio-service (track bundle_release): the change
    # gate must resolve the newest bundle version from the formula's
    # livecheck listing (Docker Hub tags), not a GitHub release/commit.
    module = _load_check_upstreams()
    formula_dir = tmp_path / "Formula"
    formula_dir.mkdir()
    (formula_dir / "stremio-service.rb").write_text(
        'class StremioService < Formula\n'
        '  livecheck do\n'
        '    url "https://hub.docker.com/v2/repositories/stremio/server/tags?page_size=100"\n'
        '  end\n'
        'end\n',
        encoding="utf-8",
    )

    class FakeResponse:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self):
            return json.dumps(
                {"results": [{"name": "v4.23.0"}, {"name": "v4.24.0"}, {"name": "latest"}]}
            ).encode("utf-8")

    seen_urls = []

    def fake_urlopen(req, timeout=None):
        seen_urls.append(req.full_url)
        return FakeResponse()

    monkeypatch.setattr(module.urllib.request, "urlopen", fake_urlopen)
    target, err = module.fetch_latest_bundle_version("stremio-service", tmp_path)
    assert err is None
    assert target == "v4.24.0"
    assert seen_urls == [
        "https://hub.docker.com/v2/repositories/stremio/server/tags?page_size=100"
    ]


def test_fetch_latest_bundle_version_rejects_unlisted_livecheck_host(tmp_path, monkeypatch):
    # SSRF guard: a livecheck URL pointing at an unlisted host must
    # never be fetched.
    module = _load_check_upstreams()
    formula_dir = tmp_path / "Formula"
    formula_dir.mkdir()
    (formula_dir / "stremio-service.rb").write_text(
        'class StremioService < Formula\n'
        '  livecheck do\n'
        '    url "https://example.com/tags.json"\n'
        '  end\n'
        'end\n',
        encoding="utf-8",
    )

    def fail_urlopen(req, timeout=None):
        raise AssertionError("urlopen must not be called for unlisted hosts")

    monkeypatch.setattr(module.urllib.request, "urlopen", fail_urlopen)
    target, err = module.fetch_latest_bundle_version("stremio-service", tmp_path)
    assert target is None
    assert "not allowlisted" in err
