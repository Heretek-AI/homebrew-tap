"""Regression tests for the launcher and standalone relocation of
Formula/web-opendronemap.rb.

Covers the read-only CLI paths (--help/--version create no state), the
fail-closed configuration check (missing required WO_* variables name
the missing keys without creating the var tree), bind validation, the
first-run bootstrap and its failure boundaries, the state lock, and the
standalone relocation function in pkg/build-standalone.sh that rewrites
the four baked keg defaults (python/nginx/proj-data/var).
Stdlib-only; requires bash.
"""

from __future__ import annotations

import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FORMULA = REPO_ROOT / "Formula" / "web-opendronemap.rb"
BUILDER = REPO_ROOT / "pkg" / "build-standalone.sh"


def launcher_body() -> str:
    source = FORMULA.read_text(encoding="utf-8")
    match = re.search(
        r"\(libexec/SERVICE_NAME\)\.write <<~'EOS'\n(.*?)\n\s*EOS\n",
        source,
        flags=re.DOTALL,
    )
    assert match, "missing web-opendronemap launcher heredoc"
    return textwrap.dedent(match.group(1))


def build_launcher(root: Path, *, version: str = "4.1.1") -> Path:
    libexec = root / "libexec"
    libexec.mkdir(parents=True)
    body = launcher_body()
    body = body.replace("__VERSION__", version)
    body = body.replace("__PYTHON__", str(root / "fake-python3.14"))
    body = body.replace("__NGINX__", str(root / "fake-nginx"))
    body = body.replace("__VAR__", str(root / "var" / "webopendronemap"))
    body = body.replace("__PROJ_DATA__", str(root / "share" / "proj"))
    launcher = libexec / "web-opendronemap"
    launcher.write_text(body + "\n", encoding="utf-8")
    launcher.chmod(0o755)
    return launcher


def clean_env(**overrides: str) -> dict[str, str]:
    env = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith(("WO_", "WEBODM_", "WEB_"))
    }
    env.update(overrides)
    return env


def make_fake_runtime_tools(root: Path) -> Path:
    tools = root / "fake tools"
    tools.mkdir(parents=True)
    python = tools / "python3.14"
    python.write_text(
        textwrap.dedent(
            """\
            #!/usr/bin/env bash
            if [[ "${1:-}" == "-c" && "${2:-}" == *"sys.version_info"* ]]; then
              printf '3.14\\n'
              exit 0
            fi
            if [[ "${1:-}" == "-m" && "${2:-}" == "venv" ]]; then
              if [[ -n "${FAKE_FAIL_VENV:-}" && -f "${FAKE_FAIL_VENV}" ]]; then
                printf 'fake venv failure\\n' >&2
                exit 9
              fi
              mkdir -p -- "${3}/bin"
              cat >"${3}/bin/python" <<'VENV_PY'
            #!/usr/bin/env bash
            if [[ "${1:-}" == "-m" && "${2:-}" == "pip" ]]; then
              if [[ -n "${FAKE_FAIL_PIP:-}" && -f "${FAKE_FAIL_PIP}" ]]; then
                printf 'fake pip failure\\n' >&2
                exit 8
              fi
              exit 0
            fi
            if [[ "${1:-}" == "manage.py" && -n "${FAKE_MANAGE_LOG:-}" ]]; then
              printf '%s\\n' "$*" >>"$FAKE_MANAGE_LOG"
            fi
            if [[ "${1:-}" == "manage.py" && "${2:-}" == "collectstatic" ]]; then
              mkdir -p -- "$PWD/build/static"
              if [[ -n "${FAKE_VENV_LOG:-}" ]]; then
                printf 'cwd=%s\\nWO_MEDIA_ROOT=%s\\n' "$PWD" "$WO_MEDIA_ROOT" >"$FAKE_VENV_LOG"
              fi
              if [[ -n "${FAKE_FAIL_COLLECTSTATIC:-}" && -f "${FAKE_FAIL_COLLECTSTATIC}" ]]; then
                printf 'fake collectstatic failure\\n' >&2
                exit 7
              fi
            fi
            exit 0
            VENV_PY
              chmod +x -- "${3}/bin/python"
              exit 0
            fi
            exec python3 "$@"
            """
        ),
        encoding="utf-8",
    )
    (tools / "gdal-config").write_text("#!/bin/sh\necho 3.8.0\n", encoding="utf-8")
    for name in ("g++", "c++", "nginx"):
        (tools / name).write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    for path in tools.iterdir():
        path.chmod(0o755)
    return tools


def make_fake_webodm_src(root: Path) -> Path:
    src = root / "libexec" / "webodm-src"
    (src / "webodm").mkdir(parents=True)
    (src / "requirements.txt").write_text("Django==5.2\n", encoding="utf-8")
    (src / "webodm" / "settings.py").write_text(
        "MEDIA_ROOT = os.path.join(BASE_DIR, 'app', 'media')\n",
        encoding="utf-8",
    )
    (src / "manage.py").write_text("#!/usr/bin/env python3\n", encoding="utf-8")
    (root / "share" / "proj").mkdir(parents=True, exist_ok=True)
    return src


def runtime_env(root: Path, tools: Path, **overrides: str) -> dict[str, str]:
    env = clean_env(
        PATH=f"{tools}:{os.environ.get('PATH', '')}",
        WO_SECRET_KEY="test-secret",
        WO_DATABASE_HOST="127.0.0.1",
        WO_DATABASE_NAME="webodm",
        WO_DATABASE_USER="webodm",
        WO_DATABASE_PASSWORD="pw",
        WO_BROKER="redis://127.0.0.1:6379/0",
        WEBODM_VAR=str(root / "state"),
        WEBODM_MEDIA_ROOT=str(root / "media"),
        WEBODM_PYTHON=str(tools / "python3.14"),
        WEBODM_NGINX=str(tools / "nginx"),
        FAKE_VENV_LOG=str(root / "venv.log"),
        FAKE_FAIL_COLLECTSTATIC=str(root / "fail-collectstatic"),
        FAKE_FAIL_VENV=str(root / "fail-venv"),
        FAKE_FAIL_PIP=str(root / "fail-pip"),
        FAKE_MANAGE_LOG=str(root / "manage.log"),
    )
    env.update(overrides)
    return env


def run_launcher(
    launcher: Path,
    *args: str,
    env: dict[str, str],
    cwd: Path | None = None,
    timeout: int = 90,
):
    return subprocess.run(
        [str(launcher), *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


class TestLauncherReadOnlyAndValidation(unittest.TestCase):
    def test_launcher_body_parses(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            launcher = build_launcher(Path(td))
            result = subprocess.run(
                ["bash", "-n", str(launcher)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_help_and_version_create_no_state(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root, version="4.1.1")
            var = root / "var"
            help_result = subprocess.run(
                [str(launcher), "--help"],
                env=clean_env(),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(help_result.returncode, 0, help_result.stderr)
            self.assertIn("Usage: web-opendronemap", help_result.stdout)
            self.assertIn("setup", help_result.stdout)
            self.assertIn("migrate", help_result.stdout)
            self.assertIn("addnode", help_result.stdout)
            version_result = subprocess.run(
                [str(launcher), "--version"],
                env=clean_env(),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(version_result.returncode, 0, version_result.stderr)
            self.assertIn(
                "web-opendronemap 4.1.1 (upstream WebODM/WebODM 4.1.1)",
                version_result.stdout,
            )
            self.assertFalse(var.exists(), "--help/--version must not create state")

    def test_missing_config_fails_closed_with_names(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            result = subprocess.run(
                [str(launcher)],
                env=clean_env(WEBODM_VAR=str(root / "var")),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(result.returncode, 1)
            for var_name in (
                "WO_DATABASE_HOST",
                "WO_DATABASE_NAME",
                "WO_DATABASE_USER",
                "WO_DATABASE_PASSWORD",
                "WO_SECRET_KEY",
                "WO_BROKER",
            ):
                self.assertIn(f"{var_name} is not set", result.stderr)
            self.assertFalse((root / "var").exists())

    def test_invalid_bind_fails_before_bootstrap(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            base = {
                "WEBODM_VAR": str(root / "var"),
                "WO_DATABASE_HOST": "127.0.0.1",
                "WO_DATABASE_NAME": "webodm",
                "WO_DATABASE_USER": "webodm",
                "WO_DATABASE_PASSWORD": "pw",
                "WO_SECRET_KEY": "secret",
                "WO_BROKER": "redis://127.0.0.1:6379/0",
            }
            for host, port, needle in (
                ("127.0.0.1", "99999", "out of range"),
                ("127.0.0.1", "18446744073709551617", "out of range"),
                ("127.0.0.1", "0000018446744073709551617", "out of range"),
                ("bad host", "18145", "invalid WEBODM_HOST"),
                ("127.0.0.1", "abc", "invalid WEBODM_PORT"),
            ):
                with self.subTest(host=host, port=port):
                    result = subprocess.run(
                        [str(launcher)],
                        env=clean_env(**base, WEBODM_HOST=host, WEBODM_PORT=port),
                        capture_output=True,
                        text=True,
                        timeout=30,
                        check=False,
                    )
                    self.assertEqual(result.returncode, 1)
                    self.assertIn(needle, result.stderr)

    def test_unknown_command_exits_2(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            launcher = build_launcher(Path(td))
            result = subprocess.run(
                [str(launcher), "bogus"],
                env=clean_env(),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(result.returncode, 2)
            self.assertIn("unknown command", result.stderr)


@unittest.skipUnless(shutil.which("bash"), "requires bash")
class TestLauncherRuntime(unittest.TestCase):
    def test_relative_overrides_and_fresh_bootstrap_succeed(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            make_fake_webodm_src(root)
            tools = make_fake_runtime_tools(root)
            log = root / "venv.log"
            # The baked python/nginx paths do not exist; only the documented
            # WEBODM_PYTHON/WEBODM_NGINX overrides can make setup succeed.
            # Relative WEBODM_VAR/WEBODM_MEDIA_ROOT plus a zero-padded port
            # exercise path resolution and port validation together.
            env = runtime_env(
                root,
                tools,
                WEBODM_VAR="relative-state",
                WEBODM_MEDIA_ROOT="relative-media",
                WEBODM_PORT="00018145",
                FAKE_VENV_LOG=str(log),
            )
            result = run_launcher(launcher, "setup", env=env, cwd=root)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            state = root / "relative-state"
            self.assertTrue((state / "app" / ".webodm-version").is_file())
            self.assertTrue(
                (state / "app" / "build" / "static" / ".webodm-collected").is_file()
            )
            self.assertTrue((state / "venv" / "bin" / "python").is_file())
            self.assertTrue((state / "venv" / ".webodm-requirements").is_file())
            self.assertFalse((state / "app" / "webodm" / "secret_key.py").exists())
            self.assertFalse((state / "app" / "relative-state").exists())
            self.assertTrue((root / "relative-media" / "tmp").is_dir())
            self.assertTrue((root / "relative-media" / "CACHE").is_dir())
            settings = (state / "app" / "webodm" / "settings.py").read_text(
                encoding="utf-8"
            )
            self.assertIn("MEDIA_ROOT = os.environ.get('WEBODM_MEDIA_ROOT'", settings)
            log_text = log.read_text(encoding="utf-8")
            self.assertIn(f"cwd={os.path.realpath(state / 'app')}", log_text)
            self.assertIn(
                f"WO_MEDIA_ROOT={os.path.realpath(root / 'relative-media')}",
                log_text,
            )

    def test_setup_requires_secret_key_before_creating_state(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            make_fake_webodm_src(root)
            tools = make_fake_runtime_tools(root)
            env = runtime_env(root, tools)
            env.pop("WO_SECRET_KEY", None)
            result = run_launcher(launcher, "setup", env=env, cwd=root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("WO_SECRET_KEY is not set", result.stderr)
            self.assertFalse((root / "state").exists())

    def test_existing_generated_secret_key_is_discarded(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            make_fake_webodm_src(root)
            tools = make_fake_runtime_tools(root)
            env = runtime_env(root, tools)
            first = run_launcher(launcher, "setup", env=env, cwd=root)
            self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
            generated = root / "state" / "app" / "webodm" / "secret_key.py"
            generated.write_text("SECRET_KEY='generated'\n", encoding="utf-8")
            second = run_launcher(launcher, "setup", env=env, cwd=root)
            self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
            self.assertFalse(generated.exists())

    def test_bootstrap_failures_propagate_and_retry(self) -> None:
        for failure in ("stage", "venv", "pip", "collectstatic"):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                launcher = build_launcher(root)
                src = make_fake_webodm_src(root)
                tools = make_fake_runtime_tools(root)
                flag = root / f"fail-{failure}"
                if failure == "stage":
                    (src / "webodm" / "settings.py").write_text(
                        "MEDIA_ROOT = 'changed'\n", encoding="utf-8"
                    )
                else:
                    flag.write_text("1", encoding="utf-8")
                env = runtime_env(root, tools)
                first = run_launcher(launcher, "setup", env=env, cwd=root)
                self.assertNotEqual(first.returncode, 0)
                self.assertIn("runtime setup failed", first.stderr)
                state = root / "state"
                marker = state / "app" / "build" / "static" / ".webodm-collected"
                self.assertFalse(marker.exists(), failure)
                # Failed bootstrap attempts must not leave unpromoted
                # staging trees behind (regression: .app.new.<pid> and
                # .venv.new.<pid> used to leak on pip/collectstatic errors).
                self.assertEqual(
                    sorted(p.name for p in state.glob(".app.new.*")), [], failure
                )
                self.assertEqual(
                    sorted(p.name for p in state.glob(".venv.new.*")), [], failure
                )
                if failure == "stage":
                    (src / "webodm" / "settings.py").write_text(
                        "MEDIA_ROOT = os.path.join(BASE_DIR, 'app', 'media')\n",
                        encoding="utf-8",
                    )
                else:
                    flag.unlink()
                # Successful retries clean up staging trees abandoned by
                # earlier attempts while preserving the live directories.
                stale_app = state / ".app.new.99999"
                stale_venv = state / ".venv.new.99999"
                stale_app.mkdir()
                stale_venv.mkdir()
                (stale_app / "stale").write_text("stale", encoding="utf-8")
                (stale_venv / "stale").write_text("stale", encoding="utf-8")
                second = run_launcher(launcher, "setup", env=env, cwd=root)
                self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
                self.assertTrue(marker.is_file(), failure)
                self.assertFalse(stale_app.exists(), failure)
                self.assertFalse(stale_venv.exists(), failure)
                self.assertTrue((state / "app" / ".webodm-version").is_file(), failure)
                self.assertTrue(
                    (state / "venv" / ".webodm-requirements").is_file(), failure
                )

    def test_lock_contention_rejects_without_touching_runtime(self) -> None:
        import fcntl

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            make_fake_webodm_src(root)
            tools = make_fake_runtime_tools(root)
            state = root / "state"
            (state / "run").mkdir(parents=True)
            sock = state / "run" / "gunicorn.sock"
            sock.write_text("live-socket", encoding="utf-8")
            env = runtime_env(
                root,
                tools,
                WEBODM_VAR=str(state),
                WEBODM_NO_BOOTSTRAP="1",
            )
            lock_path = state / ".webodm.lock"
            with lock_path.open("a+", encoding="utf-8") as lock_file:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                result = run_launcher(launcher, env=env, cwd=root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("another instance is already using", result.stderr)
            self.assertEqual(sock.read_text(encoding="utf-8"), "live-socket")
            self.assertFalse((state / "app").exists())

    @unittest.skipUnless(shutil.which("nginx"), "requires nginx")
    def test_nginx_proxy_reaches_unix_socket_backend(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            libexec = root / "libexec"
            libexec.mkdir()
            (libexec / "mime.types").write_text(
                "types {\n    text/html html;\n}\n", encoding="utf-8"
            )
            app = root / "app"
            (app / "build").mkdir(parents=True)
            media = root / "media"
            (media / "CACHE").mkdir(parents=True)
            (media / "settings").mkdir(parents=True)
            state = root / "state"
            sock = state / "run" / "gunicorn.sock"
            sock.parent.mkdir(parents=True)
            ready = root / "backend-ready"
            body = launcher_body()
            match = re.search(r"(?ms)^webodm_start_nginx\(\) \{.*?^\}\n\n", body)
            self.assertIsNotNone(match, "webodm_start_nginx missing")
            script = root / "run-nginx.sh"
            script.write_text(
                "#!/usr/bin/env bash\nset -euo pipefail\n"
                + match.group(0)
                + "\nwebodm_start_nginx\n",
                encoding="utf-8",
            )
            probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
            probe.close()
            nginx_path = shutil.which("nginx")
            self.assertIsNotNone(nginx_path)

            def stop(child: subprocess.Popen) -> None:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.communicate(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.communicate(timeout=5)
                else:
                    child.communicate()

            backend: subprocess.Popen | None = None
            proc: subprocess.Popen | None = None
            try:
                backend = subprocess.Popen(
                    [
                        sys.executable,
                        "-c",
                        textwrap.dedent(
                            """\
                            import os, socketserver
                            from http.server import BaseHTTPRequestHandler

                            class Handler(BaseHTTPRequestHandler):
                                def do_GET(self):
                                    body = b"webodm-backend-ok\\n"
                                    self.send_response(200)
                                    self.send_header("Content-Length", str(len(body)))
                                    self.end_headers()
                                    self.wfile.write(body)

                                def log_message(self, *args):
                                    pass

                            class Server(socketserver.UnixStreamServer):
                                pass

                            server = Server(os.environ["BACKEND_SOCK"], Handler)
                            ready_path = os.environ["BACKEND_READY"]
                            with open(ready_path, "w", encoding="utf-8") as fh:
                                fh.write("ready\\n")
                            server.serve_forever()
                            """
                        ),
                    ],
                    env=clean_env(BACKEND_SOCK=str(sock), BACKEND_READY=str(ready)),
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                proc = subprocess.Popen(
                    ["bash", str(script)],
                    env=clean_env(
                        WEBODM_LIBEXEC=str(libexec),
                        WEBODM_APP=str(app),
                        WEBODM_MEDIA_ROOT=str(media),
                        WEBODM_RUN_DIR=str(state / "run"),
                        WEBODM_HOST="127.0.0.1",
                        WEBODM_PORT=str(port),
                        WEBODM_NGINX=nginx_path,
                    ),
                    cwd=root,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                deadline = time.monotonic() + 5
                while not ready.is_file() and time.monotonic() < deadline:
                    self.assertIsNone(
                        backend.poll(), "disposable Unix-socket backend exited"
                    )
                    time.sleep(0.05)
                self.assertTrue(ready.is_file(), "Unix-socket backend did not start")
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                deadline = time.monotonic() + 5
                while True:
                    self.assertIsNone(proc.poll(), "nginx exited before serving")
                    try:
                        with opener.open(
                            f"http://127.0.0.1:{port}/", timeout=1
                        ) as response:
                            self.assertEqual(response.status, 200)
                            self.assertEqual(response.read(), b"webodm-backend-ok\n")
                        break
                    except urllib.error.HTTPError as exc:
                        exc.close()
                        self.fail(f"request through nginx failed with HTTP {exc.code}")
                    except (urllib.error.URLError, OSError) as exc:
                        if time.monotonic() >= deadline:
                            self.fail(
                                f"request through nginx did not become ready: {exc}"
                            )
                        time.sleep(0.1)
                conf = (state / "run" / "nginx" / "nginx.conf").read_text(
                    encoding="utf-8"
                )
                self.assertIn(f'proxy_pass "http://unix:{sock}:";', conf)
            finally:
                if proc is not None:
                    stop(proc)
                if backend is not None:
                    stop(backend)

    def test_addnode_succeeds_while_service_instance_lock_held(self) -> None:
        import fcntl

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            launcher = build_launcher(root)
            make_fake_webodm_src(root)
            tools = make_fake_runtime_tools(root)
            state = root / "state"
            manage_log = root / "manage.log"
            env = runtime_env(
                root,
                tools,
                WEBODM_VAR=str(state),
                FAKE_MANAGE_LOG=str(manage_log),
            )
            setup = run_launcher(launcher, "setup", env=env, cwd=root)
            self.assertEqual(setup.returncode, 0, setup.stdout + setup.stderr)
            # A running service holds .webodm.lock for its lifetime; node
            # registration must use the separate management lock.
            lock_path = state / ".webodm.lock"
            with lock_path.open("a+", encoding="utf-8") as lock_file:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                result = run_launcher(
                    launcher,
                    "addnode",
                    "192.0.2.10",
                    "3000",
                    "--label",
                    "odx-1",
                    env=env,
                    cwd=root,
                )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(
                "manage.py addnode 192.0.2.10 3000 --label odx-1",
                manage_log.read_text(encoding="utf-8"),
            )

    def test_management_commands_serialize_on_management_lock(self) -> None:
        import fcntl
        import time

        for command in ("setup", "addnode"):
            with self.subTest(command=command), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                launcher = build_launcher(root)
                make_fake_webodm_src(root)
                tools = make_fake_runtime_tools(root)
                state = root / "state"
                state.mkdir(parents=True)
                env = runtime_env(root, tools, WEBODM_VAR=str(state))
                args = [str(launcher), command]
                if command == "addnode":
                    args.extend(["192.0.2.10", "3000"])
                lock_path = state / ".webodm.manage.lock"
                with lock_path.open("a+", encoding="utf-8") as lock_file:
                    fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                    proc = subprocess.Popen(
                        args,
                        cwd=root,
                        env=env,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        text=True,
                    )
                    try:
                        deadline = time.monotonic() + 1.0
                        while time.monotonic() < deadline:
                            if proc.poll() is not None:
                                stdout, stderr = proc.communicate()
                                self.fail(
                                    f"{command} bypassed management lock: "
                                    f"rc={proc.returncode} {stdout}{stderr}"
                                )
                            time.sleep(0.05)
                        self.assertFalse((state / "app").exists(), command)
                    finally:
                        fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                    stdout, stderr = proc.communicate(timeout=90)
                self.assertEqual(proc.returncode, 0, stdout + stderr)
                self.assertTrue((state / "app" / ".webodm-version").is_file(), command)


@unittest.skipUnless(shutil.which("bash"), "requires bash")
class TestRelocation(unittest.TestCase):
    def _write_relocate_script(
        self, stage: Path, input_dir: Path | None = None
    ) -> Path:
        builder = BUILDER.read_text(encoding="utf-8")
        match = re.search(r"(?ms)^relocate_web_opendronemap\(\) \{.*?^\}", builder)
        self.assertIsNotNone(match, "relocate_web_opendronemap missing")
        script = stage / "run-relocate.sh"
        script.write_text(
            f'STAGE_DIR="{stage}"\n'
            f'INPUT_DIR="{input_dir or stage}"\n'
            "die() { printf '%s\\n' \"$*\" >&2; exit 1; }\n"
            + match.group(0)
            + "\nrelocate_web_opendronemap\n",
            encoding="utf-8",
        )
        return script

    def _launcher_source(self) -> str:
        return (
            "/bin/bash\n"
            'WEBODM_PYTHON_DEFAULT="/opt/brew/opt/python@3.14/bin/python3.14"\n'
            'WEBODM_NGINX_DEFAULT="/opt/brew/bin/nginx"\n'
            'WEBODM_PROJ_DATA_DEFAULT="/opt/brew/share/proj"\n'
            'WEBODM_VAR_DEFAULT="/opt/brew/var/webopendronemap"\n'
        )

    def test_relocate_rewrites_baked_paths(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            stage = Path(td)
            libexec = stage / "libexec"
            libexec.mkdir()
            launcher = libexec / "web-opendronemap"
            launcher.write_text(self._launcher_source(), encoding="utf-8")
            launcher.chmod(0o755)
            script = self._write_relocate_script(stage)
            result = subprocess.run(
                ["bash", str(script)],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            relocated = launcher.read_text(encoding="utf-8")
            self.assertIn('WEBODM_PYTHON_DEFAULT="python3.14"', relocated)
            self.assertIn('WEBODM_NGINX_DEFAULT="nginx"', relocated)
            self.assertIn('WEBODM_PROJ_DATA_DEFAULT=""', relocated)
            self.assertIn(
                'WEBODM_VAR_DEFAULT="${WEBODM_VAR:-$(dirname -- '
                '"$(readlink -f -- "${BASH_SOURCE[0]}")")/../var/webopendronemap}"',
                relocated,
            )
            self.assertNotIn("/opt/brew", relocated)

    def test_relocate_rejects_external_libexec_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            external = root / "external"
            external.mkdir()
            external_launcher = external / "web-opendronemap"
            external_launcher.write_text(self._launcher_source(), encoding="utf-8")
            stage = root / "stage"
            stage.mkdir()
            (stage / "bin").mkdir()
            (stage / "libexec").symlink_to(external, target_is_directory=True)
            script = self._write_relocate_script(stage)
            result = subprocess.run(
                ["bash", str(script)],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlink escapes staged package", result.stderr)
            self.assertTrue((stage / "libexec").is_symlink())
            self.assertEqual(
                external_launcher.read_text(encoding="utf-8"),
                self._launcher_source(),
            )

    def test_relocate_rejects_external_launcher_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            external = root / "external"
            external.mkdir()
            external_launcher = external / "web-opendronemap"
            external_launcher.write_text(self._launcher_source(), encoding="utf-8")
            stage = root / "stage"
            (stage / "libexec").mkdir(parents=True)
            (stage / "bin").mkdir()
            launcher = stage / "libexec" / "web-opendronemap"
            launcher.symlink_to(external_launcher)
            script = self._write_relocate_script(stage)
            result = subprocess.run(
                ["bash", str(script)],
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlink escapes staged package", result.stderr)
            self.assertTrue(launcher.is_symlink())
            self.assertEqual(
                external_launcher.read_text(encoding="utf-8"),
                self._launcher_source(),
            )

    def test_relocate_allows_absolute_links_into_input_keg(self) -> None:
        for mode in ("libexec", "launcher"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                input_keg = root / "input"
                input_libexec = input_keg / "libexec"
                input_libexec.mkdir(parents=True)
                input_launcher = input_libexec / "web-opendronemap"
                input_launcher.write_text(self._launcher_source(), encoding="utf-8")
                input_launcher.chmod(0o755)
                stage = root / "stage"
                (stage / "libexec").mkdir(parents=True)
                (stage / "bin").mkdir()
                if mode == "libexec":
                    (stage / "libexec").rmdir()
                    (stage / "libexec").symlink_to(
                        input_libexec, target_is_directory=True
                    )
                else:
                    (stage / "libexec" / "web-opendronemap").symlink_to(input_launcher)
                script = self._write_relocate_script(stage, input_dir=input_keg)
                result = subprocess.run(
                    ["bash", str(script)],
                    capture_output=True,
                    text=True,
                    timeout=30,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                staged = stage / "libexec" / "web-opendronemap"
                self.assertFalse((stage / "libexec").is_symlink())
                self.assertTrue(staged.is_file())
                self.assertFalse(staged.is_symlink())
                relocated = staged.read_text(encoding="utf-8")
                self.assertIn('WEBODM_PYTHON_DEFAULT="python3.14"', relocated)
                self.assertNotIn("/opt/brew", relocated)


if __name__ == "__main__":
    unittest.main()
