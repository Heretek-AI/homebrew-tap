class Timetracker < Formula
  include Language::Python::Virtualenv

  desc "Self-hosted time tracking, invoicing and Peppol e-invoicing web app"
  homepage "https://github.com/DRYTRIX/TimeTracker"
  url "https://github.com/DRYTRIX/TimeTracker/archive/refs/tags/v5.25.0.tar.gz"
  sha256 "bfb4b6c4f3b20d4c20c40591f0fe6248cf92a1f66bb4d6f48488b8e04cc4caa2"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream's canonical distribution is the Docker Compose stack
  # (app image ghcr.io/drytrix/timetracker plus a PostgreSQL 16
  # sidecar, with optional Redis/Ollama/Peppol-bridge profiles). This
  # formula packages the app alone from the pinned source tarball,
  # mirroring the upstream Dockerfile stages:
  #   * frontend: `npm ci` + `npm run build:docker` (Tailwind CSS,
  #     self-hosted vendor assets, hashed JS bundles under
  #     app/static/dist). Node is build-only; no Node runtime is
  #     needed after install.
  #   * backend: the pinned requirements.txt closure (minus
  #     psycogreen, below) installed wheels-only with uv into a
  #     keg-owned venv for python@3.13, plus pybabel-compiled
  #     translations, exactly as the Docker image does.
  # The packaged launcher execs the venv python on upstream's own
  # docker/start-fixed.py (copied to libexec/start.py), which waits
  # for the database, applies the Alembic migrations (flask_migrate
  # upgrade to heads), seeds the Settings/admin rows, and finally
  # execs gunicorn (gevent worker, app:create_app()). Three
  # Docker-only literals in that script are relocated for the keg:
  # the `/app` chdir becomes the script's own directory, the
  # `/usr/local/bin/gunicorn` exec becomes the venv's gunicorn, and
  # the `0.0.0.0:%s` bind becomes `127.0.0.1:%s` so the service is
  # loopback-only on the tap port (PORT env, default 8080 upstream).
  #
  # psycogreen==1.0.2 is the one requirements pin excluded: it ships
  # no wheel, so --only-binary cannot install it. Upstream imports
  # it in a try/except solely to gevent-patch psycopg2 sockets when
  # the database is PostgreSQL (app/__init__.py logs a warning and
  # continues without it), so SQLite installs are unaffected and
  # PostgreSQL installs lose only that socket patch.
  #
  # Database: upstream production defaults to PostgreSQL, but its
  # DATABASE_URL also accepts SQLite (the documented
  # docker-compose.local-test.yml path: sqlite:////data/timetracker.db
  # with UPLOAD_FOLDER under the same data volume). The launcher
  # defaults DATABASE_URL to sqlite under var/timetracker so a fresh
  # brew service boots with no external server; point DATABASE_URL
  # at an external PostgreSQL in the service env file for production
  # data (see caveats). Redis stays optional (upstream's rate-limit /
  # Socket.IO message-queue settings fall back to in-process memory
  # with a single gunicorn worker, the only supported topology here).
  #
  # Runtime system libraries: WeasyPrint (invoice PDFs) dlopens
  # pango/cairo/gdk-pixbuf by name and python3-saml's xmlsec wheel
  # dlopens libxmlsec1, none of which live in the default loader
  # path under a Homebrew prefix, so the matching brew formulae are
  # declared and the launcher prepends their lib dirs to
  # LD_LIBRARY_PATH/DYLD_LIBRARY_PATH. Receipt OCR execs the
  # `tesseract` binary by name via pytesseract (app/utils/ocr.py
  # degrades to a clean 503 without it), so tesseract is declared.
  depends_on "node" => :build
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on "cairo"
  depends_on "gdk-pixbuf"
  depends_on "libxmlsec1"
  depends_on "pango"
  depends_on "python@3.13"
  depends_on "tesseract"
  # Pillow's wheel NEEDs the system libz.so.1, which `brew linkage`
  # flags; declaring the keg-only brew zlib and relocating that one
  # ELF below keeps linkage resolves inside the prefix.
  depends_on "zlib"

  # The macOS wheels vendor their libraries as relocatable dylibs
  # loaded via @loader_path/@rpath (see the install-time ID rewrite
  # below); keep brew's keg finish from rewriting those install
  # names to long opt paths that do not fit the Mach-O headers.
  preserve_rpath

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and
    # npm/uv caches must stay sandbox-local (nutify/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # --- Frontend (upstream Dockerfile frontend stage) ----------------
    # npm fetch hardening (tap standard, see CONTRIBUTING.md):
    # serialize tarball fetches and retry with backoff. Mitigation
    # for registry-egress flakes (fider/dasharr precedent), not a
    # cure for runner DNS/outages. Flags verified against
    # brew-bundled npm 11.x.
    system "npm", "ci", *std_npm_args(prefix: false),
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    # build:docker = Tailwind once + copy:vendor + build:js, writing
    # app/static/dist (hashed bundles + manifest.json) and the
    # self-hosted app/static/vendor tree the templates resolve.
    system "npm", "run", "build:docker"

    # --- Application tree (the Docker image's COPY . .) ---------------

    # Everything except the npm build inputs and temporary build
    # caches ships in the keg: templates resolve relative assets by
    # manifest hash, and the launcher runs upstream's start.py from
    # this tree. The desktop (Electron) and mobile (React Native)
    # clients and the test suites are not part of the web service,
    # and the isolated build HOME (.home/.npmrc) and uv cache are
    # build-time scaffolding rather than payload.
    skip_dirs = %w[node_modules .git desktop mobile tests .home .uv-cache]
    Dir.children(buildpath).each do |entry|
      next if skip_dirs.include?(entry)

      libexec.install entry
    end

    # --- Backend dependencies -----------------------------------------
    # Wheels only (mybibliotheca/openregex pattern): Homebrew's
    # virtualenv helper forces pip --no-binary=:all:, and several
    # pins (gevent, pikepdf, grpcio, xmlsec) are wheel-only
    # extension builds, so install the pinned closure with uv
    # --only-binary into a venv created without pip. psycogreen is
    # filtered out (see the header comment).
    virtualenv_create(libexec/"venv", "python3.13")
    # libexec.install above moved (not copied) the tree out of
    # buildpath, so read the requirements from the keg copy.
    filtered_requirements = buildpath/"timetracker-requirements.txt"
    filtered_requirements.write(
      (libexec/"requirements.txt").read.lines.reject do |line|
        line.downcase.strip.start_with?("psycogreen==")
      end.join,
    )
    system "uv", "pip", "install",
           "--python", (libexec/"venv/bin/python").to_s,
           "--only-binary", ":all:",
           "--no-cache",
           "-r", filtered_requirements.to_s

    # Precompile translations at build time (upstream Dockerfile),
    # so first boot never shells out to pybabel at runtime. Several
    # upstream catalogs carry placeholder errors that make pybabel
    # exit nonzero after writing the valid .mo files; upstream's
    # Dockerfile tolerates that (`|| true`), so do the same here
    # instead of failing the bottle build on translation typos.
    begin
      system libexec/"venv/bin/pybabel", "compile", "-d", (libexec/"translations").to_s
    rescue BuildError, ErrorDuringExecution
      # Valid catalogs still compiled; see the tolerance note above.
    end

    # The manylinux Pillow wheel bundles its own libraries but links
    # the system libz.so.1, which `brew linkage --test` flags as an
    # unwanted system library (declaring zlib alone is not enough:
    # the checker resolves by rpath, and the wheel carries $ORIGIN
    # rpaths only). Append the declared brew zlib lib dir to each
    # such ELF's rpath, preserving the bundled-library rpaths
    # (nutify/mybibliotheca pattern).
    if OS.linux?
      zlib_lib = formula_opt_lib("zlib")
      patchelf_bin = formula_opt_bin("patchelf")/"patchelf"
      Dir["#{libexec}/venv/**/*.so", "#{libexec}/venv/**/*.so.*"].uniq.each do |path|
        next if File.symlink?(path) || !File.file?(path)
        next if File.binread(path, 4) != "\x7FELF"

        needed = `readelf -d #{path} 2>/dev/null`
        next unless needed.match?(/\(NEEDED\)\s+Shared library: \[libz\.so\.1\]/)

        existing = `#{patchelf_bin} --print-rpath #{path}`.strip
        new_rpath = existing.empty? ? zlib_lib.to_s : "#{existing}:#{zlib_lib}"
        system patchelf_bin, "--force-rpath", "--set-rpath", new_rpath, path
      end
    end

    # Vendored macOS wheel dylibs (Pillow, cryptography, grpcio,
    # pikepdf, ...) carry delocate's placeholder install names
    # (/DLC/<pkg>/.dylibs/<lib>.dylib) and are loaded via
    # @loader_path. Homebrew's keg finish rewrites every dylib ID to
    # the long opt path, which does not fit these headers
    # (MachO::HeaderPadError). Rewrite the placeholder IDs to short
    # relocatable @rpath names here (always shorter than the /DLC/
    # placeholder); preserve_rpath above then leaves them alone.
    if OS.mac?
      Find.find(libexec/"venv") do |path|
        next unless path.end_with?(".dylib")
        next if File.symlink?(path) || !File.file?(path)

        macho_path = MachOPathname.wrap(path)
        current_id = macho_path.dylib_id
        next unless current_id&.start_with?("/DLC/")

        new_id = "@rpath/#{File.basename(path)}"
        next if new_id.length > current_id.length

        change_dylib_id macho_path, new_id
      end
    end

    # --- Keg logos symlink ----------------------------------------
    # Upstream serves company logos (app/routes/admin.py
    # get_upload_folder()) from the hardcoded app/static/uploads/logos
    # tree with a send_from_directory route, persisting them in Docker
    # via the app_uploads volume that masks exactly that path. The
    # UPLOAD_FOLDER env (var-backed above) does not move them, and
    # the tarball ships only a .gitkeep placeholder, so the keg copy
    # would be wiped on every `brew upgrade`. Replace the shipped
    # directory with a RELATIVE link into var/timetracker (the
    # mybibliotheca data-link pattern): a relative target survives
    # bottle relocation to any HOMEBREW_PREFIX and lets `brew test`
    # (read-only keg) resolve without writing the Cellar. Created
    # here so it ships in the bottle; the target directory is
    # created/protected in post_install_steps and materialized by
    # the launcher (test-sandbox dangling link). Never an absolute
    # link: it would escape a relocated prefix and break
    # test-bot's read-only keg.
    logos_link = libexec/"app/static/uploads/logos"
    rm_r logos_link if logos_link.exist? && !logos_link.symlink?
    if !logos_link.exist? && !logos_link.symlink?
      logos_link.make_symlink(
        Pathname.new("../../../../../../../var/timetracker/uploads-logos"),
      )
    end

    # --- Logo store follows the selected state root ------------------
    # Upstream has no env knob for company/billing logos: four call
    # sites hardcode current_app.root_path/static/uploads/logos, so the
    # keg symlink above only reaches the default prefix var tree. The
    # launcher exports TIMETRACKER_LOGOS_DIR from the selected state
    # root (var_root, including TIMETRACKER_VAR overrides); honour it at
    # every site so custom state roots keep logos under their own
    # uploads-logos, while the relative symlink fallback stays intact
    # for bottle relocation and read-only keg test sandboxes.
    logos_env = 'os.environ.get("TIMETRACKER_LOGOS_DIR")'
    root_logos = 'os.path.join(current_app.root_path, "static", "uploads", "logos")'
    keg_logos = 'os.path.join("app", "static", "uploads", "logos")'
    inreplace libexec/"app/routes/admin.py", root_logos, "#{logos_env} or #{root_logos}"
    inreplace libexec/"app/routes/billing_entities.py", root_logos, "#{logos_env} or #{root_logos}"
    inreplace libexec/"app/models/settings.py", root_logos, "#{logos_env} or #{root_logos}"
    inreplace libexec/"app/models/settings.py",
              'os.path.join("app", "static", "uploads", "logos", self.company_logo_filename)',
              "os.path.join(#{logos_env} or #{keg_logos}, self.company_logo_filename)"
    inreplace libexec/"app/models/billing_entity.py", root_logos, "#{logos_env} or #{root_logos}"
    inreplace libexec/"app/models/billing_entity.py", keg_logos, "#{logos_env} or #{keg_logos}"

    # --- In-app ZIP backups include the effective logo store -----------
    # Upstream archives app/static/uploads (without following the logo
    # symlink) and UPLOAD_FOLDER, but TIMETRACKER_LOGOS_DIR can place the
    # logo store beside UPLOAD_FOLDER outside both trees. Archive the
    # effective logo directory explicitly under a dedicated zip prefix and
    # merge it back into that same store on restore; os.walk does not
    # follow unrelated nested symlinks on either side.
    backup_create_old = [
      "            # Include uploads (e.g., logos)",
      '            uploads_root = os.path.join(app.root_path, "static", "uploads")',
      '            _add_directory_to_zip(zf, uploads_root, "uploads")',
    ].join("\n")
    backup_create_new = [
      "            # Include uploads (e.g., logos)",
      '            uploads_root = os.path.join(app.root_path, "static", "uploads")',
      '            _add_directory_to_zip(zf, uploads_root, "uploads")',
      "",
      "            # Archive the effective logo store explicitly: it can live",
      "            # outside the static uploads tree and a symlinked default",
      "            # directory is not followed by os.walk.",
      '            logos_root = os.environ.get("TIMETRACKER_LOGOS_DIR") or os.path.join(',
      '                uploads_root, "logos"',
      "            )",
      '            _add_directory_to_zip(zf, logos_root, "logos")',
    ].join("\n")
    inreplace libexec/"app/utils/backup.py", backup_create_old, backup_create_new
    backup_restore_old = [
      "        # Restore uploads",
      '        _merge_copy(os.path.join(tmp_dir, "uploads"), os.path.join(app.root_path, "static", "uploads"))',
      '        _merge_copy(os.path.join(tmp_dir, "data_uploads"), _upload_folder(app))',
    ].join("\n")
    backup_restore_new = [
      "        # Restore uploads",
      '        _merge_copy(os.path.join(tmp_dir, "uploads"), os.path.join(app.root_path, "static", "uploads"))',
      '        _merge_copy(os.path.join(tmp_dir, "data_uploads"), _upload_folder(app))',
      "        # Restore archived company logos to the effective logo store",
      "        # without following nested unrelated symlinks.",
      '        logos_restore_root = os.environ.get("TIMETRACKER_LOGOS_DIR") or os.path.join(',
      '            app.root_path, "static", "uploads", "logos"',
      "        )",
      '        _merge_copy(os.path.join(tmp_dir, "logos"), logos_restore_root)',
    ].join("\n")
    inreplace libexec/"app/utils/backup.py", backup_restore_old, backup_restore_new

    # --- Backup/restore use the same libpq URI as startup preflight -----
    # Upstream's in-app backup and restore pass the still-percent-encoded
    # password from urlparse() as PGPASSWORD and drop URI options such as
    # sslmode. Normalize the SQLAlchemy driver suffix once into a
    # passwordless libpq URI (password reaches pg_dump/pg_restore through
    # PGPASSWORD percent-decoded) so preflight, backup and restore agree.
    backup_libpq_helper = <<~PY
      def _postgres_libpq_uri_and_password(database_url):
          """Return a passwordless libpq URI and percent-decoded password.

          Normalize the SQLAlchemy driver suffix once, preserve connection
          options such as sslmode, and keep the password out of argv/logs.
          """
          normalized = (database_url or "").strip()
          if normalized.startswith("postgresql+") and "://" in normalized:
              normalized = "postgresql://" + normalized.split("://", 1)[1]
          elif normalized.startswith("postgres://"):
              normalized = "postgresql://" + normalized[len("postgres://") :]
          parsed = urlparse(normalized)
          host = parsed.hostname or os.getenv("POSTGRES_HOST", "db")
          port = parsed.port or int(os.getenv("POSTGRES_PORT", "5432"))
          user = unquote(parsed.username) if parsed.username else os.getenv("POSTGRES_USER", "timetracker")
          password = (
              unquote(parsed.password)
              if parsed.password
              else os.getenv("POSTGRES_PASSWORD", "timetracker")
          )
          dbname = (
              unquote(parsed.path.lstrip("/"))
              if parsed.path and parsed.path != "/"
              else os.getenv("POSTGRES_DB", "timetracker")
          )
          host_part = f"[{host}]" if ":" in host else host
          netloc = f"{quote(user, safe='')}@{host_part}"
          if port:
              netloc += f":{port}"
          uri = f"postgresql://{netloc}/{quote(dbname, safe='')}"
          if parsed.query:
              uri += f"?{parsed.query}"
          return uri, password
    PY
    inreplace libexec/"app/utils/backup.py",
              "from urllib.parse import urlparse",
              "from urllib.parse import quote, unquote, urlparse"
    inreplace libexec/"app/utils/backup.py",
              [
                '    if isinstance(uri, str) and (uri.startswith("postgresql") or uri.startswith("postgres")):',
                '        return "postgresql", uri, None',
                "    # Default/fallback",
                '    return "unknown", uri, None',
              ].join("\n"),
              [
                '    if isinstance(uri, str) and (uri.startswith("postgresql") or uri.startswith("postgres")):',
                '        return "postgresql", uri, None',
                "    # Default/fallback",
                '    return "unknown", uri, None',
                "",
                backup_libpq_helper,
              ].join("\n")
    backup_pg_old = [
      "        elif db_type == \"postgresql\":",
      "            # Use parsed connection parameters (avoid SQLAlchemy driver suffix in URI)",
      '            database_url = os.getenv("DATABASE_URL", db_uri)',
      "            parsed = urlparse(database_url) if database_url else None",
      '            host = parsed.hostname if parsed and parsed.hostname else os.getenv("POSTGRES_HOST", "db")',
      '            port = parsed.port if parsed and parsed.port else int(os.getenv("POSTGRES_PORT", "5432"))',
      "            user = parsed.username if parsed and parsed.username else " \
      'os.getenv("POSTGRES_USER", "timetracker")',
      "            password = parsed.password if parsed and parsed.password else " \
      'os.getenv("POSTGRES_PASSWORD", "timetracker")',
      '            dbname = parsed.path.lstrip("/") if parsed and parsed.path else ' \
      'os.getenv("POSTGRES_DB", "timetracker")',
      "",
      '            tmp_db_artifact = os.path.join(tmp_dir, "db.dump")',
      "            pg_dump_cmd = [",
      '                "pg_dump",',
      '                "--format=custom",',
      '                "-h",',
      "                host,",
      '                "-p",',
      "                str(port),",
      '                "-U",',
      "                user,",
      '                "-d",',
      "                dbname,",
      '                f"--file={tmp_db_artifact}",',
      "            ]",
    ].join("\n")
    backup_pg_new = [
      "        elif db_type == \"postgresql\":",
      "            # Same normalized libpq URI as startup preflight: strip the",
      "            # SQLAlchemy driver suffix once, preserve options such as sslmode,",
      "            # and pass the percent-decoded password via PGPASSWORD.",
      '            database_url = os.getenv("DATABASE_URL", db_uri)',
      "            libpq_uri, password = _postgres_libpq_uri_and_password(database_url)",
      "",
      '            tmp_db_artifact = os.path.join(tmp_dir, "db.dump")',
      "            pg_dump_cmd = [",
      '                "pg_dump",',
      '                "--format=custom",',
      '                "--dbname",',
      "                libpq_uri,",
      '                f"--file={tmp_db_artifact}",',
      "            ]",
    ].join("\n")
    inreplace libexec/"app/utils/backup.py", backup_pg_old, backup_pg_new
    restore_pg_old = [
      "        elif db_type == \"postgresql\":",
      '            src_dump = os.path.join(tmp_dir, "db.dump")',
      "            if not os.path.exists(src_dump):",
      '                return False, "Backup does not contain db.dump for PostgreSQL restore"',
      "",
      '            database_url = os.getenv("DATABASE_URL", db_uri)',
      "            parsed = urlparse(database_url) if database_url else None",
      '            host = parsed.hostname if parsed and parsed.hostname else os.getenv("POSTGRES_HOST", "db")',
      '            port = parsed.port if parsed and parsed.port else int(os.getenv("POSTGRES_PORT", "5432"))',
      "            user = parsed.username if parsed and parsed.username else " \
      'os.getenv("POSTGRES_USER", "timetracker")',
      "            password = parsed.password if parsed and parsed.password else " \
      'os.getenv("POSTGRES_PASSWORD", "timetracker")',
      '            dbname = parsed.path.lstrip("/") if parsed and parsed.path else ' \
      'os.getenv("POSTGRES_DB", "timetracker")',
      "",
      "            pg_restore_cmd = [",
      '                "pg_restore",',
      '                "--clean",',
      '                "--if-exists",',
      '                "--no-owner",',
      '                "-h",',
      "                host,",
      '                "-p",',
      "                str(port),",
      '                "-U",',
      "                user,",
      '                "-d",',
      "                dbname,",
      "                src_dump,",
      "            ]",
    ].join("\n")
    restore_pg_new = [
      "        elif db_type == \"postgresql\":",
      '            src_dump = os.path.join(tmp_dir, "db.dump")',
      "            if not os.path.exists(src_dump):",
      '                return False, "Backup does not contain db.dump for PostgreSQL restore"',
      "",
      '            database_url = os.getenv("DATABASE_URL", db_uri)',
      "            libpq_uri, password = _postgres_libpq_uri_and_password(database_url)",
      "",
      "            pg_restore_cmd = [",
      '                "pg_restore",',
      '                "--clean",',
      '                "--if-exists",',
      '                "--no-owner",',
      '                "--dbname",',
      "                libpq_uri,",
      "                src_dump,",
      "            ]",
    ].join("\n")
    inreplace libexec/"app/utils/backup.py", restore_pg_old, restore_pg_new

    # --- Task reports enforce time and project scope -------------------
    # Upstream v5.24.0 /reports/tasks and /reports/task/export/excel only
    # require login + reports module: task totals sum every user's time
    # entries and ignore subcontractor project scope. Upstream fixed both
    # paths on develop for 5.24.1, but no v5.24.1 tag is published yet, so
    # backport the same _task_report_scope() checks onto the pinned tree.
    task_scope_helper = <<~PY
      def _task_report_scope(project_id, user_id):
          """Apply can_view_all / project scope for task reports.

          Returns (project_id, user_id, error_msg, allowed_project_ids).
          """
          from app.utils.scope_filter import get_allowed_project_ids, user_can_access_project

          can_view_all = current_user.is_admin or current_user.has_permission("view_all_time_entries")
          if user_id and not can_view_all and user_id != current_user.id:
              return project_id, user_id, _("You do not have permission to view other users' time entries"), None
          if not can_view_all:
              user_id = current_user.id
          if project_id and not user_can_access_project(current_user, project_id):
              return project_id, user_id, _("You do not have permission to view this project"), None
          allowed_project_ids = get_allowed_project_ids(current_user)
          return project_id, user_id, None, allowed_project_ids
    PY
    inreplace libexec/"app/routes/reports.py",
              [
                '@reports_bp.route("/reports/tasks")',
                "@login_required",
                '@module_enabled("reports")',
                "def task_report():",
              ].join("\n"),
              [
                task_scope_helper,
                "",
                '@reports_bp.route("/reports/tasks")',
                "@login_required",
                '@module_enabled("reports")',
                "def task_report():",
              ].join("\n")
    reports_scope_checks = [
      "    scoped = _task_report_scope(project_id, user_id)",
      "    if scoped[2]:",
      '        flash(scoped[2], "error")',
    ]
    inreplace libexec/"app/routes/reports.py",
              [
                '        flash(_("Invalid date format"), "error")',
                '        return render_template("reports/task_report.html", projects=projects, users=users)',
                "",
                "    # Base tasks query: all tasks that have time entries within the date range",
              ].join("\n"),
              [
                '        flash(_("Invalid date format"), "error")',
                '        return render_template("reports/task_report.html", projects=projects, users=users)',
                "",
                *reports_scope_checks,
                '        return render_template("reports/task_report.html", projects=projects, users=users)',
                "    project_id, user_id, _scope_err, allowed_project_ids = scoped",
                "",
                "    # Base tasks query: all tasks that have time entries within the date range",
              ].join("\n")
    inreplace libexec/"app/routes/reports.py",
              [
                "    if project_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id == project_id)",
                "",
                "    # Optional: only tasks that have time entries by a specific user",
              ].join("\n"),
              [
                "    if project_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id == project_id)",
                "    elif allowed_project_ids is not None:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id.in_(allowed_project_ids or []))",
                "",
                "    # Optional: only tasks that have time entries by a specific user",
              ].join("\n")
    inreplace libexec/"app/routes/reports.py",
              [
                '        flash(_("Invalid date format"), "error")',
                '        return redirect(url_for("reports.task_report"))',
                "",
                "    # Get tasks: all tasks that have time entries within the date range (eager load to avoid N+1)",
              ].join("\n"),
              [
                '        flash(_("Invalid date format"), "error")',
                '        return redirect(url_for("reports.task_report"))',
                "",
                *reports_scope_checks,
                '        return redirect(url_for("reports.task_report"))',
                "    project_id, user_id, _scope_err, allowed_project_ids = scoped",
                "",
                "    # Get tasks: all tasks that have time entries within the date range (eager load to avoid N+1)",
              ].join("\n")
    inreplace libexec/"app/routes/reports.py",
              [
                "    if project_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id == project_id)",
                "",
                "    if user_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.user_id == user_id)",
                "",
                "    task_ids_subq = tasks_query.with_entities(Task.id).distinct()",
              ].join("\n"),
              [
                "    if project_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id == project_id)",
                "    elif allowed_project_ids is not None:",
                "        tasks_query = tasks_query.filter(TimeEntry.project_id.in_(allowed_project_ids or []))",
                "",
                "    if user_id:",
                "        tasks_query = tasks_query.filter(TimeEntry.user_id == user_id)",
                "",
                "    task_ids_subq = tasks_query.with_entities(Task.id).distinct()",
              ].join("\n")

    # --- Upload stores and template images follow UPLOAD_FOLDER --------
    # Upstream keeps several upload stores in local constants instead of
    # UPLOAD_FOLDER: project/quote/client/comment/chat attachments,
    # quote/invoice images, admin template images, editor images and
    # portal-customization logos. Their writers and resolvers resolve
    # current_app.root_path/../uploads (or app/static/uploads) - inside
    # the versioned keg, so uploaded files vanish on `brew upgrade` and
    # are missing from state-root backups. Anchor every runtime store
    # under the launcher's UPLOAD_FOLDER (default var/timetracker/uploads,
    # honouring custom TIMETRACKER_VAR and explicit overrides) while
    # leaving the DB-stored relative `uploads/...` paths and the packaged
    # static asset tree unchanged.
    upload_store_old = '    upload_dir = os.path.join(current_app.root_path, "..", UPLOAD_FOLDER)'
    upload_store_new = [
      "    upload_dir = os.path.join(",
      '        current_app.config.get("UPLOAD_FOLDER") or os.path.join(current_app.root_path, "..", "uploads"),',
      '        UPLOAD_FOLDER.split("/", 1)[-1],',
      "    )",
    ].join("\n")
    %w[
      app/routes/projects.py
      app/routes/quotes.py
      app/routes/clients.py
      app/routes/comments.py
      app/routes/invoices.py
      app/routes/team_chat.py
    ].each do |relative|
      inreplace libexec/relative, upload_store_old, upload_store_new
    end

    # Shared resolver: map DB-stored "uploads/..." paths (attachments and
    # invoice/quote images) onto the configured UPLOAD_FOLDER, keeping
    # the existing realpath jail. Legacy static-relative paths keep the
    # original base.
    upload_resolver_old = [
      "    base = os.path.realpath(os.path.join(app_root_path, under)) if under else os.path.realpath(app_root_path)",
      "    return safe_path_under(base, *parts)",
    ].join("\n")
    upload_resolver_new = [
      '    if parts[0] == "uploads":',
      "        try:",
      "            from flask import current_app",
      "",
      '            upload_root = current_app.config.get("UPLOAD_FOLDER")',
      "        except Exception:",
      "            upload_root = None",
      "        if upload_root:",
      "            return safe_path_under(os.path.realpath(upload_root), *parts[1:])",
      "    base = os.path.realpath(os.path.join(app_root_path, under)) if under else os.path.realpath(app_root_path)",
      "    return safe_path_under(base, *parts)",
    ].join("\n")
    inreplace libexec/"app/utils/paths.py", upload_resolver_old, upload_resolver_new

    # Client portal download resolves client/project attachments through
    # the same state-root resolver instead of the old static basename.
    portal_attachment_old = [
      "    def _portal_attachment_path(stored: str) -> str:",
      '        if stored.startswith("uploads/"):',
      "            return safe_path_under(",
      '                os.path.join(current_app.root_path, "static", "uploads"),',
      "                os.path.basename(stored),",
      "            )",
      "        # Paths under app/static (e.g. uploads/... stored without leading convention)",
      '        return resolve_stored_upload_path(current_app.root_path, stored, under="static")',
    ].join("\n")
    portal_attachment_new = [
      "    def _portal_attachment_path(stored: str) -> str:",
      '        if stored.startswith("uploads/"):',
      "            configured = resolve_stored_upload_path(current_app.root_path, stored)",
      "            if os.path.isfile(configured):",
      "                return configured",
      "            # Legacy/Docker backups restored only static uploads still resolve.",
      "            return safe_path_under(",
      '                os.path.join(current_app.root_path, "static", "uploads"),',
      "                os.path.basename(stored),",
      "            )",
      "        # Paths under app/static (e.g. uploads/... stored without leading convention)",
      '        return resolve_stored_upload_path(current_app.root_path, stored, under="static")',
    ].join("\n")
    inreplace libexec/"app/routes/client_portal.py", portal_attachment_old, portal_attachment_new

    # Admin template images: writer, public serve route and PDF/report
    # readers all resolve under UPLOAD_FOLDER/template_images.
    template_images_dir = "os.path.join(" \
                          'current_app.config.get("UPLOAD_FOLDER") or ' \
                          'os.path.join(current_app.root_path, "..", "uploads"), ' \
                          '"template_images")'
    inreplace libexec/"app/routes/admin.py",
              '    UPLOAD_FOLDER = "app/static/uploads/template_images"',
              "    UPLOAD_FOLDER = #{template_images_dir}"
    admin_template_serve_old = "    upload_folder = os.path.realpath(" \
                               'os.path.join(current_app.root_path, "..", ' \
                               '"app/static/uploads/template_images"))'
    inreplace libexec/"app/routes/admin.py",
              admin_template_serve_old,
              "    upload_folder = os.path.realpath(#{template_images_dir})"
    reportlab_template_old = [
      '            upload_folder = "app/static/uploads/template_images"',
      "            candidates = [",
      '                os.path.join(root, "..", upload_folder, filename),',
      '                os.path.join(root, "static", "uploads", "template_images", filename),',
      "                os.path.join(os.path.dirname(root), upload_folder, filename),",
      "            ]",
    ].join("\n")
    reportlab_template_new = [
      '            upload_folder = "app/static/uploads/template_images"',
      "            try:",
      '                _upload_root = current_app.config.get("UPLOAD_FOLDER")',
      "            except Exception:",
      "                _upload_root = None",
      "            candidates = []",
      "            if _upload_root:",
      '                candidates.append(os.path.join(_upload_root, "template_images", filename))',
      "            candidates.extend([",
      '                os.path.join(root, "..", upload_folder, filename),',
      '                os.path.join(root, "static", "uploads", "template_images", filename),',
      "                os.path.join(os.path.dirname(root), upload_folder, filename),",
      "            ])",
    ].join("\n")
    inreplace libexec/"app/utils/pdf_generator_reportlab.py",
              reportlab_template_old, reportlab_template_new

    # Base64 image reader used by PDF templates: resolve uploads/... and
    # app/static/uploads/template_images/... through UPLOAD_FOLDER too.
    image_base64_old = [
      "            candidates = [",
      '                os.path.join(root, "..", image_path),',
      "                os.path.join(root, image_path),",
      "                os.path.join(os.path.dirname(root), image_path),",
      "            ]",
    ].join("\n")
    image_base64_new = [
      "            candidates = [",
      '                os.path.join(root, "..", image_path),',
      "                os.path.join(root, image_path),",
      "                os.path.join(os.path.dirname(root), image_path),",
      "            ]",
      "            try:",
      '                _upload_root = current_app.config.get("UPLOAD_FOLDER")',
      "            except Exception:",
      "                _upload_root = None",
      "            if _upload_root:",
      '                _norm_image = image_path.replace(chr(92), "/")',
      '                if _norm_image.startswith("uploads/"):',
      '                    candidates.insert(0, os.path.join(_upload_root, _norm_image[len("uploads/"):]))',
      '                elif _norm_image.startswith("app/static/uploads/template_images/"):',
      "                    candidates.insert(",
      "                        0,",
      "                        os.path.join(",
      "                            _upload_root,",
      '                            "template_images",',
      '                            _norm_image[len("app/static/uploads/template_images/"):],',
      "                        ),",
      "                    )",
    ].join("\n")
    inreplace libexec/"app/utils/template_filters.py", image_base64_old, image_base64_new

    # Editor images and client-portal customization logos also write into
    # the static tree upstream; keep them under UPLOAD_FOLDER so upgrades
    # preserve them and custom state roots stay self-contained.
    inreplace libexec/"app/routes/api.py",
              '    upload_folder = os.path.join(current_app.root_path, "static", "uploads", "editor")',
              "    upload_folder = os.path.join(" \
              'current_app.config.get("UPLOAD_FOLDER") or ' \
              'os.path.join(current_app.root_path, "..", "uploads"), "editor")'
    inreplace libexec/"app/routes/client_portal_customization.py",
              '    folder = os.path.join(current_app.root_path, "static", "uploads", "portal_customization")',
              "    folder = os.path.join(" \
              'current_app.config.get("UPLOAD_FOLDER") or ' \
              'os.path.join(current_app.root_path, "..", "uploads"), "portal_customization")'

    # --- Structured JSON log follows the selected state root -----------
    # Upstream's text log honours LOG_FILE but its JSON log independently
    # hardcodes <libexec>/logs/app.jsonl. Derive the JSON destination
    # from the effective LOG_FILE directory so both logs persist under
    # var/timetracker (or the operator's state/log root) across upgrades.
    json_log_old = [
      "    json_log_path = os.path.abspath(",
      '        os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(__file__))), "logs", "app.jsonl")',
      "    )",
    ].join("\n")
    json_log_new = [
      "    log_file_abs = os.path.abspath(log_file)",
      "    json_log_name = (",
      '        "timetracker.jsonl" if os.path.basename(log_file_abs) == "app.jsonl" else "app.jsonl"',
      "    )",
      "    json_log_path = os.path.abspath(",
      "        os.path.join(os.path.dirname(log_file_abs), json_log_name)",
      "    )",
    ].join("\n")
    inreplace libexec/"app/utils/setup_logging.py", json_log_old, json_log_new

    # --- Startup script: relocate the three Docker literals ----------
    # Upstream's CMD is `python /app/start.py`, where start.py is a
    # copy of docker/start-fixed.py (see the upstream Dockerfile).
    # Install that script as libexec/start.py with only the keg
    # relocations applied: chdir to the script's own directory
    # (libexec, the app tree root), exec the venv's gunicorn, and
    # bind loopback instead of 0.0.0.0. The migration/seed/gunicorn
    # argument logic is upstream's, untouched.
    startup = libexec/"start.py"
    startup.write((libexec/"docker/start-fixed.py").read)
    inreplace startup, 'os.chdir("/app")',
              "os.chdir(os.path.dirname(os.path.abspath(__file__)))"
    inreplace startup, 'os.execv("/usr/local/bin/gunicorn", build_gunicorn_argv(port, max_requests, jitter))',
              "os.execv(os.path.join(os.path.dirname(sys.executable), \"gunicorn\"), " \
              "build_gunicorn_argv(port, max_requests, jitter))"
    inreplace startup, '"0.0.0.0:%s" % port', '"127.0.0.1:%s" % port'

    # --- PostgreSQL preflight uses the full connection URI ------------
    # Upstream wait_for_database() rebuilds connection kwargs from
    # urlparse(), which passes a percent-encoded password literally and
    # drops libpq options such as sslmode. Give psycopg2 the full URI
    # (converting only the SQLAlchemy driver suffix to postgresql://);
    # DATABASE_URL itself stays untouched for the app.
    pg_preflight_old = [
      "    # Parse the URL to get connection details (PostgreSQL)",
      "    # Handle both postgresql:// and postgresql+psycopg2:// schemes",
      '    if db_url.startswith("postgresql"):',
      '        if db_url.startswith("postgresql+psycopg2://"):',
      '            parsed_url = urlparse(db_url.replace("postgresql+psycopg2://", "postgresql://"))',
      "        else:",
      "            parsed_url = urlparse(db_url)",
      "",
      "        # Extract connection parameters",
      '        user = parsed_url.username or "timetracker"',
      '        password = parsed_url.password or "timetracker"',
      '        host = parsed_url.hostname or "db"',
      "        port = parsed_url.port or 5432",
      "        # Remove leading slash from path to get database name",
      '        database = parsed_url.path.lstrip("/") or "timetracker"',
      "    else:",
      "        # Fallback for other formats",
      '        host, port, database, user, password = "db", "5432", "timetracker", "timetracker", "timetracker"',
    ].join("\n")
    pg_preflight_new = [
      "    # Preflight with the full libpq URI so percent-encoded passwords",
      "    # and connection options (e.g. sslmode) are honoured. Convert only",
      "    # the SQLAlchemy driver suffix for psycopg2; DATABASE_URL stays",
      "    # unchanged for the app.",
      '    if db_url.startswith("postgresql"):',
      '        if db_url.startswith("postgresql+") and "://" in db_url:',
      '            preflight_dsn = "postgresql://" + db_url.split("://", 1)[1]',
      "        else:",
      "            preflight_dsn = db_url",
      "    else:",
      "        # Fallback for other formats",
      '        preflight_dsn = "postgresql://timetracker:timetracker@db:5432/timetracker"',
    ].join("\n")
    inreplace startup, pg_preflight_old, pg_preflight_new
    inreplace startup, [
      "            conn = psycopg2.connect(",
      "                host=host, port=port, database=database, user=user, password=password, connect_timeout=5",
      "            )",
    ].join("\n"), "            conn = psycopg2.connect(preflight_dsn, connect_timeout=5)"

    # --- Launcher ------------------------------------------------------
    # The launcher is the only entry point. It derives the state
    # root from its own real location (Cellar/<name>/<ver>/libexec,
    # four dirname steps up is the prefix) so the keg stays
    # relocatable, defaults the SQLite database and upload folder
    # under var/timetracker, and execs the patched upstream
    # start.py with the venv python. SECRET_KEY is required:
    # upstream production refuses the built-in default secret
    # (app/__init__.py) and warns below 32 characters, so fail
    # closed here with the fix instead of a deep traceback.
    (libexec/"timetracker").write <<~SH
      #!/usr/bin/env bash
      set -euo pipefail

      # Resolve the launcher's real directory (libexec) through any
      # symlinks so the venv python, start.py and the var default
      # all derive from the installed keg location.
      launcher_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
      venv_python="${launcher_dir}/venv/bin/python"

      # Anchor relative path overrides at the caller's working directory
      # before the launcher cd's into libexec below; otherwise a
      # relative TIMETRACKER_VAR=state or DATA_DIR=./data would be
      # resolved a second time under libexec by the exec'd app. Resolve
      # existing directory components physically (cd + pwd -P, portable
      # to macOS Bash; no GNU-only realpath -m) so ".." after a symlink
      # follows the filesystem rather than being collapsed lexically;
      # nonexistent trailing components are appended without requiring
      # the target to exist.
      launch_dir="$(pwd -P)"
      normalize_path() {
        local path="$1" result="/" rest segment candidate physical
        if [[ "${path}" != /* ]]; then
          path="${launch_dir}/${path}"
        fi
        rest="${path}"
        while [[ -n "${rest}" ]]; do
          segment="${rest%%/*}"
          if [[ "${rest}" == */* ]]; then
            rest="${rest#*/}"
          else
            rest=""
          fi
          case "${segment}" in
            ""|".") continue ;;
          esac
          if [[ "${segment}" == ".." ]]; then
            if [[ "${result}" != "/" ]]; then
              if [[ -d "${result}" ]]; then
                # A failed cd (e.g. an unsearchable existing directory)
                # must abort instead of emptying result inside the
                # command substitution; otherwise the remaining path
                # components would resolve against "/".
                if ! physical="$(cd -- "${result}/.." && pwd -P)"; then
                  return 1
                fi
                result="${physical}"
              else
                result="${result%/*}"
                [[ -n "${result}" ]] || result="/"
              fi
            fi
            continue
          fi
          if [[ "${result}" == "/" ]]; then
            candidate="/${segment}"
          else
            candidate="${result}/${segment}"
          fi
          if [[ -d "${candidate}" ]]; then
            if ! physical="$(cd -- "${candidate}" && pwd -P)"; then
              return 1
            fi
            result="${physical}"
          else
            result="${candidate}"
          fi
        done
        printf '%s' "${result}"
      }

      # State root: operator override wins, otherwise the Homebrew
      # prefix var dir.
      var_root_default="$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "${launcher_dir}")")")")/var/timetracker"
      var_requested="${TIMETRACKER_VAR:-${var_root_default}}"
      if ! var_root="$(normalize_path "${var_requested}")"; then
        printf 'timetracker: cannot resolve TIMETRACKER_VAR path: %s\\n' "${var_requested}" >&2
        exit 1
      fi

      # Refuse to start outside the keg: a missing venv python means
      # a broken/partial install, not a state problem to paper over.
      if [[ ! -x "${venv_python}" ]]; then
        printf 'timetracker: venv python not found at %s\\n' "${venv_python}" >&2
        exit 1
      fi

      # SECRET_KEY signs sessions/CSRF and (with
      # SETTINGS_ENCRYPTION_KEY) encrypts stored secrets. Upstream
      # production refuses its built-in default and requires at
      # least 32 characters (app/config.py); fail closed here.
      if [[ -z "${SECRET_KEY:-}" || ${#SECRET_KEY} -lt 32 ]]; then
        printf '%b\\n' \\
          'timetracker: SECRET_KEY is unset or shorter than 32 characters.' \\
          'Generate one with: openssl rand -hex 32' \\
          'For the brew service, supply it via the timetracker.env service env file (see: brew info heretek-ai/tap/timetracker).' >&2
        exit 1
      fi

      # Database: SQLite under var by default (upstream's documented
      # local-test path); DATABASE_URL overrides to an external
      # PostgreSQL for production data. Uploads/backups live under
      # the same var tree (upstream defaults backups to
      # <UPLOAD_FOLDER>/backups).
      export DATABASE_URL="${DATABASE_URL:-sqlite:///${var_root}/timetracker.db}"
      # Anchor a relative file-backed SQLite URL at the caller's directory
      # before cd below: Flask-SQLAlchemy resolves sqlite:/// paths under
      # instance_path while preflight and backup use the working
      # directory, so a relative override would otherwise name different
      # database files. Absolute URLs, in-memory databases and PostgreSQL
      # URLs are preserved unchanged.
      case "${DATABASE_URL}" in
        sqlite:///*)
          sqlite_path="${DATABASE_URL#sqlite:///}"
          case "${sqlite_path}" in
            ""|:memory:)
              ;;
            /*)
              ;;
            *)
              requested_database_url="${DATABASE_URL}"
              if ! sqlite_path="$(normalize_path "${sqlite_path}")"; then
                printf 'timetracker: cannot resolve DATABASE_URL path: %s\\n' "${requested_database_url}" >&2
                exit 1
              fi
              export DATABASE_URL="sqlite:///${sqlite_path}"
              ;;
          esac
          ;;
      esac
      # Upstream InstallationConfig resolves its config directory from
      # INSTALLATION_CONFIG_DIR, else DATA_DIR, else /data; /data is not
      # writable by an unprivileged brew user, so default DATA_DIR under
      # the state root (the /setup wizard reads it) while preserving an
      # explicit operator override.
      export DATA_DIR="${DATA_DIR:-${var_root}}"
      export UPLOAD_FOLDER="${UPLOAD_FOLDER:-${var_root}/uploads}"
      export LOG_FILE="${LOG_FILE:-${var_root}/timetracker.log}"
      # Explicit relative DATA_DIR / UPLOAD_FOLDER / LOG_FILE overrides
      # are anchored at the launch directory too; absolute overrides are
      # preserved unchanged.
      requested_data_dir="${DATA_DIR}"
      if ! DATA_DIR="$(normalize_path "${requested_data_dir}")"; then
        printf 'timetracker: cannot resolve DATA_DIR path: %s\\n' "${requested_data_dir}" >&2
        exit 1
      fi
      export DATA_DIR
      requested_upload_folder="${UPLOAD_FOLDER}"
      if ! UPLOAD_FOLDER="$(normalize_path "${requested_upload_folder}")"; then
        printf 'timetracker: cannot resolve UPLOAD_FOLDER path: %s\\n' "${requested_upload_folder}" >&2
        exit 1
      fi
      export UPLOAD_FOLDER
      requested_log_file="${LOG_FILE}"
      if ! LOG_FILE="$(normalize_path "${requested_log_file}")"; then
        printf 'timetracker: cannot resolve LOG_FILE path: %s\\n' "${requested_log_file}" >&2
        exit 1
      fi
      export LOG_FILE
      # The formula patches upstream's hardcoded logo paths to honour
      # this variable, keeping custom TIMETRACKER_VAR logo stores beside
      # the launcher-created uploads-logos directory.
      export TIMETRACKER_LOGOS_DIR="${var_root}/uploads-logos"

      # Loopback HTTP defaults: the tap service binds 127.0.0.1, so
      # secure-cookies/CSRF-strict/HTTPS-scheme defaults (upstream
      # production posture for its TLS nginx stack) would break
      # plain-HTTP loopback use. Override any of them via the
      # service env file when fronting with a TLS reverse proxy.
      export SESSION_COOKIE_SECURE="${SESSION_COOKIE_SECURE:-false}"
      export WTF_CSRF_SSL_STRICT="${WTF_CSRF_SSL_STRICT:-false}"
      export PREFERRED_URL_SCHEME="${PREFERRED_URL_SCHEME:-http}"

      # WeasyPrint/xmlsec dlopen their system libraries by name;
      # point the loader at the declared brew kegs.
      brew_lib_dirs="#{formula_opt_lib("pango")}:#{formula_opt_lib("cairo")}:#{formula_opt_lib("gdk-pixbuf")}:#{formula_opt_lib("libxmlsec1")}"
      export LD_LIBRARY_PATH="${brew_lib_dirs}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
      export DYLD_LIBRARY_PATH="${brew_lib_dirs}${DYLD_LIBRARY_PATH:+:${DYLD_LIBRARY_PATH}}"

      # start.py reads PORT (upstream default 8080); the tap port is
      # the launcher default and the brew service sets it explicitly.
      export PORT="${PORT:-18060}"

      # Private state: the SQLite database, uploads, logos store and
      # app log must not be readable by other local users. mkdir -p
      # alone neither applies a restrictive mode nor repairs a
      # pre-existing permissive directory (e.g. created by an older
      # install under umask 022), so set umask 077 before creating
      # state and chmod the state roots explicitly (bluesky-pds
      # precedent). SQLite files created below then land 0600.
      umask 077

      mkdir -p -- "${var_root}" "${var_root}/uploads" "${var_root}/uploads-logos" "$(dirname -- "${LOG_FILE}")"
      # No `--` separator: macOS BSD chmod treats it as a filename
      # operand ("chmod: --: No such file or directory") and aborts
      # the launcher under `set -e`; absolute state paths never need
      # end-of-options protection (bluesky-pds precedent).
      chmod 700 "${var_root}" "${var_root}/uploads" "${var_root}/uploads-logos"
      # Repair the log directory too, but only when it is inside our
      # state tree: an operator-supplied LOG_FILE elsewhere (e.g.
      # under /var/log) must never be chmodded by us. Resolve both
      # existing directories canonically first (cd + pwd -P is portable
      # to macOS Bash; no GNU-only readlink -f), so lexical `..` and
      # symlinks that escape var_root are not mistaken for internal.
      log_parent="$(dirname -- "${LOG_FILE}")"
      var_root_real="$(cd -- "${var_root}" && pwd -P)"
      log_parent_real="$(cd -- "${log_parent}" && pwd -P)"
      case "${log_parent_real}" in
        "${var_root_real}"|"${var_root_real}"/*) chmod 700 "${log_parent}" ;;
      esac

      # The keg logos symlink (installed above) resolves into
      # var/timetracker/uploads-logos; materialize that target when
      # the state root is fresh (e.g. the brew test sandbox, where
      # post_install_steps never ran) so the first request serving a
      # logo never writes inside the Cellar. A real directory already
      # present (operator-restored tree) is left untouched.
      mkdir -p -- "${var_root}/uploads-logos"
      chmod 700 "${var_root}/uploads-logos"

      cd -- "${launcher_dir}"
      exec "${venv_python}" "${launcher_dir}/start.py"
    SH
    chmod 0755, libexec/"timetracker"
    bin.install_symlink libexec/"timetracker" => "timetracker"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # State (SQLite database, uploads incl. the company-logo store,
  # app log) lives under var/timetracker and persists across
  # upgrades: the keg logos symlink above resolves there, so the
  # versioned keg (and its removal on upgrade) never takes
  # uploaded logos with it the way the Docker-less keg tree would.
  # The keg is never written at runtime. The launcher also mkdirs
  # these on manual runs, but the service log path and first-boot
  # database need them present at install time.
  post_install_steps do
    mkdir_p "timetracker", base: :var
    mkdir_p "timetracker/uploads", base: :var
    mkdir_p "timetracker/uploads-logos", base: :var
    # Enforce owner-only state regardless of umask (SQLite holds
    # session/auth data); this also repairs pre-existing permissive
    # directories on upgrade (kanidm/bluesky-pds pattern).
    set_permissions %w[timetracker timetracker/uploads timetracker/uploads-logos],
                    "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      TimeTracker (#{version}) is a self-hosted time tracking and
      invoicing web application (Flask + Socket.IO UI, timers,
      projects/clients, PDF and Peppol e-invoicing, OIDC/SAML/LDAP
      SSO). Upstream ships a Docker Compose stack (app + PostgreSQL
      16, optional Redis/Ollama/Peppol bridge); this formula installs
      the app alone from the pinned source tarball into a keg venv
      and runs it as a single loopback service. The brew service
      binds 127.0.0.1:18060 (patched upstream gunicorn bind; upstream
      Docker binds 0.0.0.0:8080). Front public deployments with your
      own TLS reverse proxy; TLS termination is not bundled. For a
      proxied HTTPS deployment, also set these in the same
      timetracker.env file (the launcher defaults to plain-HTTP
      loopback values):
        SESSION_COOKIE_SECURE=true
        WTF_CSRF_SSL_STRICT=true
        PREFERRED_URL_SCHEME=https

      SECRET_KEY is required (32+ characters; it signs sessions/CSRF
      and encrypts stored secrets together with the optional
      SETTINGS_ENCRYPTION_KEY). The launcher refuses to start
      without it. For the brew-managed service, supply it through
      the per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across upgrades).
      Resolve the config home the way brew does (XDG vars win over
      ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/timetracker.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        SECRET_KEY=<openssl rand -hex 32 output>
      Then start the (non-sudo) user service:
        brew services start timetracker
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew
      < 6.0.15 the env file is ignored: upgrade Homebrew, or run
      `timetracker` directly with the variables set in your shell.
      Homebrew merges service env values into the generated service
      file: the systemd user unit on Linux and the launchd plist on
      macOS. A local user who can read that generated file can read
      SECRET_KEY and any database credentials in it. On a multi-user
      host, run `timetracker` directly with SECRET_KEY in your own
      shell instead.

      Database: by default the launcher uses SQLite at
      #{var}/timetracker/timetracker.db with uploads/backups under
      #{var}/timetracker/uploads — upstream's documented local-test
      path, suitable for a single-operator tap install. Upstream
      production uses PostgreSQL: create an empty timetracker
      database/user on your PostgreSQL 16 server and override in
      the same env file:
        DATABASE_URL=postgresql+psycopg2://timetracker:<password>@dbhost:5432/timetracker
      In the Linux brew-services workflow, Homebrew writes env-file
      values verbatim into the generated systemd unit's Environment=
      lines and systemd expands percent specifiers, so a percent-encoded
      character in the password (for example %40 for @) must be doubled
      as %%40 in timetracker.env; an unknown single-percent specifier is
      rejected and the assignment dropped, silently falling back to
      SQLite. Keep ordinary single-% encoding when launching timetracker
      directly from a shell (or with a launchd user service on macOS,
      which does not perform systemd specifier expansion).
      Apply that override BEFORE first start if you want PostgreSQL
      data; switching DATABASE_URL later starts a fresh empty
      database (back up #{var}/timetracker first). Migrations run
      automatically on every start (upstream start.py applies
      Alembic heads before exec'ing gunicorn); there is no separate
      migration command. PostgreSQL users who use in-app backup and
      restore also need compatible `pg_dump` and `pg_restore` client
      tools (for example from `brew install postgresql@16` or `libpq`)
      installed and exposed on the service PATH; SQLite users do not
      need these tools.

      On first start upstream seeds an admin account from
      ADMIN_USERNAMES (default `admin`, no password — complete the
      first-login setup promptly on the loopback bind) and the
      Settings row. Optional features and their env knobs (see the
      upstream env.example): REDIS_URL + REDIS_ENABLED=true for a
      shared rate-limit/Socket.IO backend (single-worker in-process
      memory is the default here), SMTP via Flask-Mail settings,
      OIDC/LDAP/SAML SSO (SAML needs the packaged python3-saml,
      which is included), AI_ENABLED for the optional AI helper
      against an external OpenAI-compatible endpoint or your own
      Ollama, and the Peppol bridge sidecar from upstream's compose
      stack (not bundled; run it separately and point the app's
      Peppol settings at it).
      METRICS_TOKEN is unset by default, which upstream warns leaves
      /metrics publicly reachable on the bind; set METRICS_TOKEN in
      the env file if you scrape it.

      Invoice PDF generation uses WeasyPrint against the declared
      pango/cairo/gdk-pixbuf kegs (the launcher prepends their lib
      dirs to the loader path); receipt OCR uses the `tesseract`
      binary from PATH. The psycogreen pin is excluded from the
      packaged closure (it ships no wheel; upstream treats its
      absence as a warning and only loses a gevent psycopg2 socket
      patch on PostgreSQL).

      State lives under #{var}/timetracker (SQLite database,
      uploads/backups, company logos under uploads-logos, timetracker.log
      and the app.jsonl structured log). The keg's
      app/static/uploads/logos tree is a symlink into that uploads-logos
      directory, so uploaded company logos survive upgrades the way
      upstream's Docker app_uploads volume keeps them; receipts, avatars,
      project/quote/client/comment/chat attachments, quote/invoice
      images, template images, editor images, portal-customization logos
      and backups all live under the UPLOAD_FOLDER default in the same
      state tree. The service logs to #{var}/log/timetracker.log. Back up
      #{var}/timetracker (and your PostgreSQL database, if configured)
      before upgrades; removing the formula never deletes var/.

      Note: no standalone .tar.zst package (pkg/packages.json) is
      published for this formula yet. The keg venv is bound to the
      Homebrew prefix, so a relocatable LXC package needs a
      relocate step; use the bottle/service form above.
    EOS
  end

  service do
    run [opt_bin/"timetracker"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, so the
    # pytesseract exec of `tesseract` by name fails.
    environment_variables PATH: std_service_path_env,
                          PORT: "18060"
    log_path var/"log/timetracker.log"
    error_log_path var/"log/timetracker.log"
  end

  test do
    # 1. Launcher wiring: the bin entry resolves to the keg launcher,
    # the venv python and upstream startup script it execs exist,
    # and the packaged startup script carries the loopback bind
    # relocation (never upstream's 0.0.0.0).
    assert_predicate bin/"timetracker", :executable?
    assert_predicate libexec/"timetracker", :executable?
    assert_predicate libexec/"venv/bin/python", :executable?
    assert_predicate libexec/"venv/bin/gunicorn", :executable?
    assert_predicate libexec/"start.py", :file?
    startup = (libexec/"start.py").read
    assert_match '"127.0.0.1:%s" % port', startup
    refute_match '"0.0.0.0:%s" % port', startup
    refute_match 'os.chdir("/app")', startup
    shell_output("bash -n #{libexec}/timetracker")

    # 1b. Keg logos symlink: the shipped app/static/uploads/logos
    # directory is replaced by a relative link into the persistent
    # var tree, so upgrades never take uploaded company logos with
    # the old keg (upstream persists the same path with its Docker
    # app_uploads volume). Relative, never absolute, so the bottle
    # stays relocatable.
    logos_link = libexec/"app/static/uploads/logos"
    assert_predicate logos_link, :symlink?
    assert_equal "../../../../../../../var/timetracker/uploads-logos",
                 logos_link.readlink.to_s
    launcher = (libexec/"timetracker").read
    assert_match "umask 077", launcher
    assert_match 'chmod 700 "${var_root}"', launcher
    # macOS BSD chmod has no `--` end-of-options separator: it treats
    # `--` as a filename operand and aborts the launcher before the
    # database check, masking "Database is not available" (PR #253
    # macOS bottle failure). Lock the portable form in.
    refute_match(/chmod\s+\d+\s+--\s/, launcher)
    # Selected state root drives Installation config (DATA_DIR) and the
    # patched logo store, and log-dir containment is canonical.
    assert_match 'export DATA_DIR="${DATA_DIR:-${var_root}}"', launcher
    assert_match 'export TIMETRACKER_LOGOS_DIR="${var_root}/uploads-logos"', launcher
    assert_match "pwd -P", launcher
    assert_match "normalize_path", launcher
    assert_match 'DATA_DIR="$(normalize_path "${requested_data_dir}")"', launcher
    assert_match 'UPLOAD_FOLDER="$(normalize_path "${requested_upload_folder}")"', launcher
    assert_match 'LOG_FILE="$(normalize_path "${requested_log_file}")"', launcher
    # Upload stores and the structured JSON log persist under UPLOAD_FOLDER
    # / LOG_FILE rather than the versioned keg.
    paths_py = (libexec/"app/utils/paths.py").read
    assert_match 'parts[0] == "uploads"', paths_py
    assert_match 'current_app.config.get("UPLOAD_FOLDER")', paths_py
    logging_py = (libexec/"app/utils/setup_logging.py").read
    assert_match "json_log_name = (", logging_py
    assert_match 'os.path.basename(log_file_abs) == "app.jsonl"', logging_py
    assert_match "os.path.join(os.path.dirname(log_file_abs), json_log_name)", logging_py
    backup_py = (libexec/"app/utils/backup.py").read
    assert_match 'os.environ.get("TIMETRACKER_LOGOS_DIR") or os.path.join(', backup_py
    assert_match '_add_directory_to_zip(zf, logos_root, "logos")', backup_py
    assert_match '_merge_copy(os.path.join(tmp_dir, "logos"), logos_restore_root)', backup_py
    portal_py = (libexec/"app/routes/client_portal.py").read
    assert_match "configured = resolve_stored_upload_path(current_app.root_path, stored)", portal_py
    assert_match 'preflight_dsn = "postgresql://" + db_url.split("://", 1)[1]', startup
    assert_match "psycopg2.connect(preflight_dsn, connect_timeout=5)", startup
    assert_match 'os.path.join(current_app.config.get("UPLOAD_FOLDER") or', (libexec/"app/routes/admin.py").read
    assert_match 'current_app.config.get("UPLOAD_FOLDER")', (libexec/"app/routes/projects.py").read
    # TLS reverse-proxy overrides are documented in caveats; service
    # secrets and PostgreSQL backup client tools are documented too.
    assert_match "SESSION_COOKIE_SECURE=true", caveats
    assert_match "WTF_CSRF_SSL_STRICT=true", caveats
    assert_match "PREFERRED_URL_SCHEME=https", caveats
    assert_match "launchd plist", caveats
    assert_match "pg_dump", caveats
    assert_match "pg_restore", caveats

    # 2. Without SECRET_KEY the launcher fails closed before any
    # database or state directory is created, naming the fix.
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "TIMETRACKER_VAR=#{testpath}/var-check #{bin}/timetracker 2>&1", 1
    )
    assert_match "SECRET_KEY is unset or shorter than 32 characters", output
    assert_match "openssl rand -hex 32", output
    refute_path_exists testpath/"var-check"

    # 2b. A short SECRET_KEY is rejected the same way.
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "SECRET_KEY=too-short TIMETRACKER_VAR=#{testpath}/var-short #{bin}/timetracker 2>&1", 1
    )
    assert_match "SECRET_KEY is unset or shorter than 32 characters", output
    refute_path_exists testpath/"var-short"

    # 3. With a valid SECRET_KEY but an unwritable SQLite path,
    # upstream's startup fails closed ("Database is not available")
    # instead of serving against a broken schema. The blocker file
    # makes the sqlite directory creation fail immediately (no
    # 30-retry PostgreSQL wait).
    (testpath/"blocker").write "not a directory"
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "SECRET_KEY=#{"a" * 48} " \
      "TIMETRACKER_VAR=#{testpath}/var-db " \
      "DATABASE_URL=sqlite:///#{testpath}/blocker/timetracker.db " \
      "PORT=18060 #{bin}/timetracker 2>&1", 1
    )
    assert_match "Database is not available", output

    # 4. Caveat/service contract stays visible: loopback tap port,
    # env-file secrets, SQLite default with PostgreSQL override,
    # automatic migrations.
    assert_match(/127\.0\.0\.1:18060/, caveats)
    assert_match "timetracker.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DATABASE_URL=postgresql", caveats
    assert_match "openssl rand -hex 32", caveats

    generated = service.to_systemd_unit
    assert_match "PORT=18060", generated
    refute_match(/SECRET_KEY=[^\s]/, generated)

    # 5. Runtime dependencies resolve: tesseract for OCR (by name
    # through PATH) and the WeasyPrint native libraries in their
    # opt kegs (the launcher prepends them to the loader path).
    assert_path_exists which("tesseract")
    pango_libs = Dir[formula_opt_lib("pango")/"libpango-1.0*"]
    refute_empty pango_libs

    # 6. Dynamic linker audit on representative extension modules.
    if OS.linux?
      extensions = Dir[
        libexec/"venv/lib/python3.13/site-packages/gevent/_core*.so",
        libexec/"venv/lib/python3.13/site-packages/PIL/_imaging*.so",
        libexec/"venv/lib/python3.13/site-packages/cryptography/hazmat/bindings/_rust*.so",
      ]
      refute_empty extensions
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "python", manifest["runtime"]
  end
end
