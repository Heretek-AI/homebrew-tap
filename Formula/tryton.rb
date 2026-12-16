class Tryton < Formula
  desc "Modular ERP server (trytond) with the bundled Sao web client"
  homepage "https://www.tryton.org/"
  url "https://files.pythonhosted.org/packages/ab/ee/8020e85fd1cf695e9aac4b7d66fbe504ca2ff0ac23bbf819c5af1cba4186/trytond-8.2.5.tar.gz"
  sha256 "6e7f9fbe8745bc51c9de66d397a2abb346457152c9df1596e79f61aa32e4d704"
  license "GPL-3.0-or-later"

  livecheck do
    url "https://pypi.org/pypi/trytond/json"
    strategy :json do |json|
      json["info"]["version"]
    end
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node" => :build
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on "libpq"
  depends_on "libxmlsec1"
  depends_on :linux
  depends_on "python@3.13"
  # Pillow's vendored libpng/freetype/tiff libraries NEED libz.so.1
  # with only $ORIGIN RPATH, so they resolve against the host system
  # zlib that `brew linkage --test` flags. The install step points
  # each such ELF at the brewed zlib-ng-compat lib dir (nutify
  # pattern).
  depends_on "zlib-ng-compat"

  # Tryton (tryton/trytond, GPL-3.0-or-later) is a three-tier modular ERP
  # application platform written in Python. The `trytond` distribution
  # itself ships only the `ir` and `res` builtin modules (the framework,
  # users and administration); every business module (party, product,
  # company, currency, sale, purchase, stock, account, production,
  # project, ...) is a separate PyPI distribution in the same release
  # series, discovered by the server through `trytond.modules` entry
  # points. Upstream's supported single-machine deployment (the official
  # tryton/tryton Docker image: a PostgreSQL container plus trytond with
  # the full module set and the Sao web client, initialised with
  # `trytond-admin --all`) therefore installs the whole official 8.2
  # module set, which is what this formula mirrors:
  #   * the pinned 8.2.5 server wheel plus all 221 other official
  #     trytond-* 8.2.x distributions published on PyPI (222 series
  #     projects in total; only trytond-account-statement-ofx is
  #     excluded, because its `ofxparse` dependency publishes no wheel
  #     and this tap installs wheels only -- see caveats), with the
  #     complete transitive closure frozen in PINNED_PACKAGES below
  #     (upstream publishes no lockfile for the module set, so the pins
  #     are the resolved closure for CPython 3.13 at this version,
  #     openregex style; a version bump re-resolves them). The formula
  #     url/sha256 anchor the upstream 8.2.5 sdist; the installed payload
  #     is the identical upstream-published `trytond==8.2.5` wheel and
  #     its pinned peers, installed with `uv pip install --target` and
  #     `--only-binary :all:` (nutify pattern). The interpreter is pinned
  #     to CPython 3.13 (upstream requires >=3.10; the launcher refuses
  #     any other minor because the extension wheels are cp313 builds).
  #   * the Sao web client (resource below, pinned 8.2.4 tarball from
  #     downloads.tryton.org): the release tarball ships `src/` and a
  #     prebuilt `dist/` but no `node_modules/`, which its index.html
  #     references, so the build runs `npm install` (upstream's Docker
  #     builder does the same) and serves the tree from `pkgshare/sao`
  #     through trytond's `[web] root`. The GTK desktop client (`tryton`,
  #     pygobject/pycairo) is a separate GUI application and is not
  #     bundled; Sao in the browser is the supported UI here (lemmy
  #     precedent for an unbundled companion client).
  #
  # No database is bundled. Production Tryton runs on PostgreSQL
  # (upstream's Docker/docs path, and the precedent in this tap:
  # pgbackweb, lemmy, cal-com), so PostgreSQL is an external runtime
  # requirement documented in caveats: create the role/database first,
  # point `[database] uri` in the seeded etc config at it, and initialise
  # with `trytond-admin --all` (activates ir/res) plus `--activate-
  # dependencies` for the business modules you want. Upstream also
  # supports a SQLite backend (`uri = sqlite://`, databases as files
  # under `[database] path`); it remains available by editing the same
  # config line, but PostgreSQL is the documented production path.
  # The PostgreSQL extra installs the pure-Python `psycopg` ctypes
  # implementation (not `psycopg[binary]`, whose auditwheel-vendored
  # libpq copies Homebrew linkage cannot resolve); it loads the brewed
  # `libpq` at runtime, which the generated launcher puts on
  # LD_LIBRARY_PATH (verified: the interpreter loads the brewed libpq
  # even with an empty ldconfig cache).
  #
  # The service binds loopback 127.0.0.1:18062 (tap port registry;
  # upstream default localhost:8000) via `[web] listen` in the seeded
  # config. Modules are activated per-database with trytond-admin after
  # install (in-database state, not keg state), so no module choice is
  # baked into the bottle beyond the bundled set.

  PINNED_PACKAGES = %w[
    aeb43==0.2.1
    anyio==4.16.0
    argon2-cffi==25.1.0
    argon2-cffi-bindings==26.2.0
    attrs==26.1.0
    braintree==4.48.0
    certifi==2026.11.20
    cffi==2.1.1
    charset-normalizer==3.5.3
    click==8.5.1
    cryptography==51.0.1
    defusedxml==0.7.1
    efficient-apriori==2.0.6
    elastic-transport==9.6.1
    elasticsearch==9.6.1
    elementpath==4.8.0
    factur-x==7.10
    febelfin-coda==0.5.0
    genshi==0.7.12
    geomet==1.1.0
    h11==0.16.0
    httpcore==1.0.9
    httpx==0.29.0
    idna==3.22
    iso4217==1.16.20260101
    isodate==0.7.2
    ldap3==2.9.1
    lxml==6.2.1
    markupsafe==3.0.4
    mt940==0.8.1
    num2words==0.5.6
    oauthlib==4.0.1
    pillow==13.0.0
    platformdirs==4.15.1
    polib==1.2.0
    psycopg==3.3.10
    psycopg-pool==3.3.4
    puremagic==2.3.0
    pwdlib==0.4.2
    pyasn1==0.6.5
    pycparser==3.12
    pyjwt==2.15.1
    pyopenssl==26.5.1
    pypdf==7.4.0
    pysaml2==7.5.5
    python-dateutil==4.0.0
    python-sql==1.8.1
    python-stdnum==2.2
    relatorio==1.0.0
    requests==2.34.2
    requests-file==3.0.1
    requests-oauthlib==2.0.0
    requests-toolbelt==1.0.0
    shopifyapp==1.1.1
    simpleeval==1.0.8
    sniffio==1.3.1
    stripe==17.1.0
    trytond[postgresql]==8.2.5
    trytond-account==8.2.3
    trytond-account-asset==8.2.0
    trytond-account-be==8.2.0
    trytond-account-budget==8.2.1
    trytond-account-cash-rounding==8.2.0
    trytond-account-consolidation==8.2.0
    trytond-account-credit-limit==8.2.0
    trytond-account-deposit==8.2.0
    trytond-account-dunning==8.2.0
    trytond-account-dunning-email==8.2.0
    trytond-account-dunning-fee==8.2.0
    trytond-account-dunning-letter==8.2.0
    trytond-account-eu==8.2.0
    trytond-account-export==8.2.0
    trytond-account-export-winbooks==8.2.0
    trytond-account-fr==8.2.0
    trytond-account-fr-chorus==8.2.0
    trytond-account-invoice==8.2.0
    trytond-account-invoice-correction==8.2.0
    trytond-account-invoice-defer==8.2.0
    trytond-account-invoice-factur-x==8.2.0
    trytond-account-invoice-history==8.2.0
    trytond-account-invoice-line-standalone==8.2.0
    trytond-account-invoice-secondary-unit==8.2.0
    trytond-account-invoice-stock==8.2.0
    trytond-account-invoice-watermark==8.2.1
    trytond-account-move-line-grouping==8.2.0
    trytond-account-payment==8.2.0
    trytond-account-payment-braintree==8.2.0
    trytond-account-payment-check==8.2.0
    trytond-account-payment-clearing==8.2.0
    trytond-account-payment-sepa==8.2.1
    trytond-account-payment-sepa-cfonb==8.2.0
    trytond-account-payment-stripe==8.2.0
    trytond-account-product==8.2.0
    trytond-account-receivable-rule==8.2.0
    trytond-account-rule==8.2.0
    trytond-account-statement==8.2.0
    trytond-account-statement-aeb43==8.2.0
    trytond-account-statement-coda==8.2.0
    trytond-account-statement-mt940==8.2.0
    trytond-account-statement-rule==8.2.0
    trytond-account-statement-sepa==8.2.0
    trytond-account-stock-anglo-saxon==8.2.0
    trytond-account-stock-continental==8.2.0
    trytond-account-stock-eu==8.2.0
    trytond-account-stock-eu-excise==8.2.0
    trytond-account-stock-landed-cost==8.2.1
    trytond-account-stock-landed-cost-weight==8.2.0
    trytond-account-stock-shipment-cost==8.2.1
    trytond-account-stock-shipment-cost-weight==8.2.0
    trytond-account-syscohada==8.2.0
    trytond-account-tax-cash==8.2.0
    trytond-account-tax-non-deductible==8.2.0
    trytond-account-tax-rule-country==8.2.0
    trytond-analytic-account==8.2.0
    trytond-analytic-budget==8.2.0
    trytond-analytic-invoice==8.2.0
    trytond-analytic-purchase==8.2.0
    trytond-analytic-sale==8.2.0
    trytond-attendance==8.2.0
    trytond-authentication-saml==8.2.0
    trytond-authentication-sms==8.2.0
    trytond-bank==8.2.0
    trytond-carrier==8.2.0
    trytond-carrier-carriage==8.2.0
    trytond-carrier-percentage==8.2.0
    trytond-carrier-subdivision==8.2.0
    trytond-carrier-weight==8.2.1
    trytond-commission==8.2.0
    trytond-commission-waiting==8.2.0
    trytond-company==8.2.1
    trytond-company-work-time==8.2.0
    trytond-country==8.2.0
    trytond-currency==8.2.0
    trytond-currency-ro==8.2.0
    trytond-currency-rs==8.2.0
    trytond-customs==8.2.0
    trytond-dashboard==8.2.0
    trytond-document-incoming==8.2.0
    trytond-document-incoming-invoice==8.2.0
    trytond-document-incoming-ocr==8.2.0
    trytond-document-incoming-ocr-eagle-doc==8.2.0
    trytond-document-incoming-ocr-typless==8.2.0
    trytond-edocument-peppol==8.2.0
    trytond-edocument-peppol-peppyrus==8.2.0
    trytond-edocument-ubl==8.2.1
    trytond-edocument-uncefact==8.2.0
    trytond-edocument-unece==8.2.0
    trytond-gis==8.2.0
    trytond-inbound-email==8.2.1
    trytond-incoterm==8.2.0
    trytond-ldap-authentication==8.2.0
    trytond-marketing==8.2.0
    trytond-marketing-automation==8.2.0
    trytond-marketing-campaign==8.2.0
    trytond-marketing-email==8.2.0
    trytond-notification-email==8.2.0
    trytond-party==8.2.2
    trytond-party-avatar==8.2.0
    trytond-party-relationship==8.2.0
    trytond-party-siret==8.2.0
    trytond-product==8.2.1
    trytond-product-attribute==8.2.0
    trytond-product-classification==8.2.0
    trytond-product-classification-taxonomic==8.2.0
    trytond-product-cost-fifo==8.2.0
    trytond-product-cost-history==8.2.0
    trytond-product-cost-warehouse==8.2.0
    trytond-product-image==8.2.0
    trytond-product-image-attribute==8.2.0
    trytond-product-kit==8.2.0
    trytond-product-measurements==8.2.0
    trytond-product-price-list==8.2.0
    trytond-product-price-list-cache==8.2.0
    trytond-product-price-list-dates==8.2.0
    trytond-product-price-list-parent==8.2.0
    trytond-production==8.2.1
    trytond-production-ethanol==8.2.0
    trytond-production-outsourcing==8.2.0
    trytond-production-routing==8.2.0
    trytond-production-split==8.2.0
    trytond-production-work==8.2.0
    trytond-production-work-timesheet==8.2.0
    trytond-project==8.2.0
    trytond-project-disbursement==8.2.0
    trytond-project-invoice==8.2.0
    trytond-project-plan==8.2.0
    trytond-project-revenue==8.2.0
    trytond-purchase==8.2.0
    trytond-purchase-amendment==8.2.0
    trytond-purchase-blanket-agreement==8.2.0
    trytond-purchase-history==8.2.0
    trytond-purchase-invoice-line-standalone==8.2.0
    trytond-purchase-price-list==8.2.0
    trytond-purchase-product-quantity==8.2.0
    trytond-purchase-request==8.2.0
    trytond-purchase-request-quotation==8.2.1
    trytond-purchase-requisition==8.2.0
    trytond-purchase-secondary-unit==8.2.0
    trytond-purchase-shipment-cost==8.2.0
    trytond-quality==8.2.0
    trytond-sale==8.2.0
    trytond-sale-advance-payment==8.2.0
    trytond-sale-amendment==8.2.0
    trytond-sale-blanket-agreement==8.2.0
    trytond-sale-complaint==8.2.0
    trytond-sale-credit-limit==8.2.0
    trytond-sale-discount==8.2.0
    trytond-sale-extra==8.2.0
    trytond-sale-gift-card==8.2.0
    trytond-sale-history==8.2.0
    trytond-sale-invoice-date==8.2.0
    trytond-sale-invoice-grouping==8.2.0
    trytond-sale-opportunity==8.2.0
    trytond-sale-payment==8.2.0
    trytond-sale-point==8.2.0
    trytond-sale-price-list==8.2.0
    trytond-sale-product-customer==8.2.0
    trytond-sale-product-quantity==8.2.0
    trytond-sale-product-recommendation==8.2.0
    trytond-sale-product-recommendation-association-rule==8.2.0
    trytond-sale-project-task==8.2.0
    trytond-sale-promotion==8.2.0
    trytond-sale-promotion-coupon==8.2.0
    trytond-sale-promotion-coupon-payment==8.2.0
    trytond-sale-rental==8.2.0
    trytond-sale-rental-progress-invoice==8.2.0
    trytond-sale-secondary-unit==8.2.0
    trytond-sale-shipment-cost==8.2.0
    trytond-sale-shipment-grouping==8.2.0
    trytond-sale-shipment-tolerance==8.2.0
    trytond-sale-stock-quantity==8.2.0
    trytond-sale-subscription==8.2.0
    trytond-sale-subscription-asset==8.2.0
    trytond-sale-supply==8.2.0
    trytond-sale-supply-drop-shipment==8.2.0
    trytond-sale-supply-production==8.2.0
    trytond-stock==8.2.3
    trytond-stock-assign-manual==8.2.0
    trytond-stock-consignment==8.2.0
    trytond-stock-conversion==8.2.0
    trytond-stock-ethanol==8.2.0
    trytond-stock-forecast==8.2.0
    trytond-stock-inventory-location==8.2.0
    trytond-stock-location-move==8.2.0
    trytond-stock-location-sequence==8.2.0
    trytond-stock-lot==8.2.0
    trytond-stock-lot-sled==8.2.0
    trytond-stock-lot-unit==8.2.0
    trytond-stock-package==8.2.1
    trytond-stock-package-shipping==8.2.0
    trytond-stock-package-shipping-dpd==8.2.0
    trytond-stock-package-shipping-mygls==8.2.0
    trytond-stock-package-shipping-sendcloud==8.2.0
    trytond-stock-package-shipping-ups==8.2.0
    trytond-stock-product-location==8.2.1
    trytond-stock-product-location-place==8.2.0
    trytond-stock-quantity-early-planning==8.2.0
    trytond-stock-quantity-issue==8.2.0
    trytond-stock-secondary-unit==8.2.0
    trytond-stock-shipment-cost==8.2.0
    trytond-stock-shipment-cost-weight==8.2.0
    trytond-stock-shipment-customs==8.2.0
    trytond-stock-shipment-measurements==8.2.0
    trytond-stock-shipping-point==8.2.0
    trytond-stock-split==8.2.0
    trytond-stock-supply==8.2.0
    trytond-stock-supply-day==8.2.0
    trytond-stock-supply-forecast==8.2.0
    trytond-stock-supply-production==8.2.0
    trytond-timesheet==8.2.0
    trytond-timesheet-cost==8.2.0
    trytond-user-role==8.2.1
    trytond-web-shop==8.2.2
    trytond-web-shop-product-data-feed==8.2.0
    trytond-web-shop-shopify==8.2.3
    trytond-web-shop-vue-storefront==8.2.0
    trytond-web-shop-vue-storefront-stripe==8.2.0
    trytond-web-shortener==8.2.0
    trytond-web-user==8.2.1
    typing-extensions==4.16.0
    tzdata==2026.6
    urllib3==2.8.1
    werkzeug==3.1.9
    xmlschema==2.5.1
    zeep==5.0.0
  ].freeze

  SAO_VERSION = "8.2.4".freeze

  resource "sao" do
    url "https://downloads.tryton.org/8.2/tryton-sao-8.2.4.tgz"
    sha256 "bb5bdcc0082ac63a98e16623cc5b397c9d2dc3f748ae53c9056adcbe1020cf50"
  end

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and npm/uv caches
    # must stay sandbox-local (nutify/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # --- Server and module wheels (pinned closure) ---------------------
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PINNED_PACKAGES

    # Pillow's vendored libpng/freetype/tiff libraries (and the PIL
    # extension itself) NEED libz.so.1 but ship only $ORIGIN RPATH,
    # resolving against the host system zlib that `brew linkage
    # --test` flags as an unwanted system library. Point each such
    # ELF at the brewed zlib-ng-compat lib dir, preserving any
    # existing RPATH (nutify pattern).
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system "patchelf", "--add-rpath", zlib_lib, path
    end

    # --- Sao web client -------------------------------------------------
    # The pinned tarball carries src/ and a prebuilt dist/ but no
    # node_modules/ and no lockfile, while its index.html loads the
    # dependencies individually. Build a lockfile at build time
    # (--package-lock-only resolves the pinned package.json ranges to
    # exact integrity-pinned versions) and install it with `npm ci`,
    # so rebuilding the same formula resolves the identical files;
    # `npm ci` also fails loudly on package.json/lock drift, surfacing
    # a stale upstream tarball at build time. This mirrors upstream's
    # Docker builder scope (--legacy-peer-deps accepts upstream's grunt
    # 1.x vs grunt-po2json peer conflict, and --omit=dev keeps the
    # qunit/puppeteer test toolchain out of the keg); the tap does not
    # vendor node_modules or a lockfile into git (CONTRIBUTING.md: the
    # standard is cache+retry+serialize). Keep the fetch-hardening
    # flags (including on the lockfile step) alongside std_npm_args.
    resource("sao").stage do
      system "npm", "install", "--package-lock-only",
             *std_npm_args(prefix: false),
             "--legacy-peer-deps", "--omit=dev", "--no-audit", "--no-fund",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "ci",
             *std_npm_args(prefix: false),
             "--legacy-peer-deps", "--omit=dev", "--no-audit", "--no-fund",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      sao_dest = pkgshare/"sao"
      sao_dest.mkpath
      cp_r Pathname.pwd.children, sao_dest
    end

    # --- Entry-point dispatch -------------------------------------------
    # One self-locating launcher (nutify pattern) backs every command:
    # bin/trytond, bin/trytond-admin, ... are symlinks to it, it derives
    # libexec from its own real path, puts the vendored site-packages
    # and the brewed libpq on the loader paths, and dispatches on its
    # invoked name to the matching trytond.cli entry point. The Python
    # minor is refused up front (mirroring nutify): the wheels are cp313
    # builds.
    (libexec/"trytond-entry.py").write <<~PY
      import importlib
      import os
      import sys

      COMMANDS = {
          "trytond": "trytond.cli:main",
          "trytond-admin": "trytond.cli.admin:main",
          "trytond-console": "trytond.cli.console:main",
          "trytond-cron": "trytond.cli.cron:main",
          "trytond-stat": "trytond.cli.stat:main",
          "trytond-worker": "trytond.cli.worker:main",
      }


      def main():
          if sys.version_info[:2] != (3, 13):
              print(
                  "tryton: error: requires CPython 3.13 (the packaged "
                  f"wheels are built for it); found "
                  f"{sys.version_info.major}.{sys.version_info.minor} "
                  f"({sys.executable}).",
                  file=sys.stderr,
              )
              sys.exit(1)
          command = sys.argv[1]
          sys.argv[0] = command
          del sys.argv[1]
          module_name, _, func_name = COMMANDS[command].partition(":")
          func = getattr(importlib.import_module(module_name), func_name)
          func()


      if __name__ == "__main__":
          main()
    PY

    (libexec/"trytond").write <<~EOS
      #!/usr/bin/env bash
      # Generated by the tryton Homebrew formula. Do not edit.
      set -euo pipefail

      TRYTOND_PYTHON="__PYTHON__"
      TRYTOND_LIBPQ_LIB="__LIBPQ_LIB__"
      TRYTOND_XMLSEC1_BIN="__XMLSEC1_BIN__"

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlinks) and from the standalone package.
      TRYTOND_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      TRYTOND_COMMAND="$(basename -- "$0")"

      export PYTHONPATH="$TRYTOND_LIBEXEC/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      # Pure-Python psycopg loads libpq.so.5 via ctypes; point the loader
      # at the brewed libpq keg (a runtime dependency) instead of
      # relying on a host libpq being installed.
      export LD_LIBRARY_PATH="$TRYTOND_LIBPQ_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      # pysaml2 (trytond-authentication-saml) shells out to the xmlsec1
      # binary found on PATH; prefer the brewed libxmlsec1 (a runtime
      # dependency) instead of relying on a host xmlsec1 being
      # installed.
      export PATH="$(dirname -- "$TRYTOND_XMLSEC1_BIN")${PATH:+:$PATH}"
      exec "$TRYTOND_PYTHON" "$TRYTOND_LIBEXEC/trytond-entry.py" "$TRYTOND_COMMAND" "$@"
    EOS
    (libexec/"trytond").chmod 0755
    (libexec/"trytond-entry.py").chmod 0755
    {
      "__PYTHON__"      => python_bin.to_s,
      "__LIBPQ_LIB__"   => formula_opt_lib("libpq").to_s,
      "__XMLSEC1_BIN__" => (formula_opt_bin("libxmlsec1")/"xmlsec1").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"trytond", placeholder, escaped
    end
    %w[trytond trytond-admin trytond-console trytond-cron trytond-stat trytond-worker].each do |cmd|
      bin.install_symlink libexec/"trytond" => cmd
    end

    # --- Configuration ---------------------------------------------------
    # Pristine sample (with the tap loopback port, the opt-prefixed Sao
    # root so keg upgrades keep resolving, and the var filestore path)
    # ships in pkgshare; the editable copy seeded under etc carries the
    # database password the user edits in, so it is created 0600 and
    # never overwritten on upgrade (lemmy/kanidm pattern). The brew
    # service and the documented trytond-admin commands all pass
    # `-c etc/trytond/trytond.conf`.
    trytond_conf = <<~CONF
      # Tryton server configuration (template).
      # Editable copy: #{etc}/trytond/trytond.conf (seeded on first
      # install, mode 0600, preserved across upgrades). This pristine
      # sample stays at #{pkgshare}/trytond.conf. See `brew info
      # heretek-ai/tap/tryton` caveats for database setup.

      [web]
      # Loopback tap port (upstream default: localhost:8000).
      listen = 127.0.0.1:18062
      # Bundled Sao web client, served by trytond itself.
      root = #{opt_pkgshare}/sao

      [database]
      # External PostgreSQL is the production path (see caveats for the
      # role/database setup, and for the upstream-supported SQLite
      # alternative: uri = sqlite:// with the empty database file
      # created under `path` first). Change the placeholder password.
      uri = postgresql://tryton:change-me@127.0.0.1:5432/tryton?sslmode=disable
      # Filestore (and SQLite database files) live here.
      path = #{var}/trytond/db
      language = en
    CONF
    (pkgshare/"trytond.conf").write trytond_conf
    (etc/"trytond").mkpath
    etc_config = etc/"trytond/trytond.conf"
    unless etc_config.exist?
      etc_config.write trytond_conf
      etc_config.chmod 0600
    end
    (var/"trytond/db").mkpath
    # SQLite databases and the filestore live here; keep the state
    # directory owner-only regardless of umask (also tightens
    # pre-existing dirs on upgrade).
    (var/"trytond/db").chmod 0700

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # Seed the editable config under etc on first install only (bottle
  # pours); upgrades must never overwrite a user's edited database URI.
  post_install_steps do
    mkdir_p "trytond/db", base: :var
    set_permissions "trytond/db", "0700", base: :var, recursive: false
    unless_path_exists "trytond/trytond.conf", base: :etc do
      mkdir_p "trytond", base: :etc
      copy "share/tryton/trytond.conf", "trytond/trytond.conf", source_base: :prefix, target_base: :etc
      set_permissions "trytond/trytond.conf", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      Tryton is a modular ERP platform. This formula packages the
      trytond #{version} server, the full official 8.2 module set
      (221 trytond-* distributions: party, product, company, sale,
      purchase, stock, account, production, project, and the rest of
      the series), and the Sao web client, which trytond itself serves
      at http://127.0.0.1:18062/ . The GTK desktop client is a separate
      application and is not bundled. trytond-account-statement-ofx is
      the one official module not bundled: its ofxparse dependency
      publishes no wheel, and this tap installs wheels only, so OFX
      statement import is unavailable (the other statement formats
      bundled here are unaffected).

      PostgreSQL is required for the production path below (an
      external PostgreSQL instance is not bundled; upstream also
      supports SQLite -- see the seeded config). Create the role and
      database first (UTF-8 encoding, and the role needs permission to
      create tables), then edit the editable configuration:
        #{etc}/trytond/trytond.conf
      Set [database] uri to your connection string (the packaged
      sample carries a placeholder password; the file is mode 0600 and
      persists across upgrades; the pristine sample is at
      #{pkgshare}/trytond.conf). For SQLite instead, set
      `uri = sqlite://` (the [database] path #{var}/trytond/db is
      already set) and create the empty database file first:
        touch #{var}/trytond/db/<database>.sqlite

      Initialise the database, then activate the business modules you
      want (--all activates only the ir/res core; activation is stored
      in the database, and any bundled module name can be activated
      the same way). Supply the admin password non-interactively via a
      0600 TRYTONPASSFILE (never commit it):
        mkdir -p ~/.config/tryton
        (umask 077; printf '%s\\n' '<admin password>' > ~/.config/tryton/admin.pass)
        chmod 600 ~/.config/tryton/admin.pass
        TRYTONPASSFILE="$HOME/.config/tryton/admin.pass" \\
          trytond-admin -c #{etc}/trytond/trytond.conf -d tryton \\
          --all --email admin@example.com --password
        TRYTONPASSFILE="$HOME/.config/tryton/admin.pass" \\
          trytond-admin -c #{etc}/trytond/trytond.conf -d tryton \\
          -u sale purchase stock account production project \\
          --activate-dependencies
      Back up the database before re-running trytond-admin for an
      upgrade: upstream updates the database in place.

      Start the service (loopback 127.0.0.1:18062; front LAN/public use
      with your own TLS reverse proxy), then open
      http://127.0.0.1:18062/ and log in to the "tryton" database as
      admin:
        brew services start heretek-ai/tap/tryton
      The service logs to #{var}/log/trytond.log. Scheduled tasks and
      the task queue are separate upstream commands (trytond-cron,
      trytond-worker) and are not registered as brew services here; run
      them manually or under your own supervisor if you enable queued
      work. The brewed libpq runtime library is on the launcher's
      LD_LIBRARY_PATH, so psycopg needs no host libpq. The bundled
      trytond-authentication-saml module shells out to the brewed
      libxmlsec1 (a runtime dependency, on the launcher's PATH), so
      configured SAML logins need no host xmlsec1.
    EOS
  end

  service do
    run [opt_bin/"trytond", "-c", etc/"trytond/trytond.conf"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH: std_service_path_env
    log_path var/"log/trytond.log"
    error_log_path var/"log/trytond.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): every bundled
    #    extension module must resolve its libraries.
    if OS.linux?
      extensions = Dir[libexec/"site-packages/**/*.so*"].reject do |path|
        File.directory?(path) || File.symlink?(path)
      end
      assert extensions.any?
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only (argparse exits
    #    before any database or config access) and must work through
    #    the dispatching launcher without a database.
    assert_predicate bin/"trytond", :executable?
    shell_output("bash -n #{libexec}/trytond")
    assert_match "trytond #{version}", shell_output("#{bin}/trytond --version")
    assert_match "--config", shell_output("#{bin}/trytond --help")
    assert_match "--update-modules-list", shell_output("#{bin}/trytond-admin --help")

    # 3. Keg layout: server package, a business module, the Sao web
    #    client with its node_modules, and the pristine config sample.
    assert_path_exists libexec/"site-packages/trytond/__init__.py"
    assert_path_exists libexec/"site-packages/trytond/modules/sale/__init__.py"
    assert_path_exists libexec/"site-packages/trytond/modules/party/__init__.py"
    assert_path_exists pkgshare/"sao/index.html"
    assert_path_exists pkgshare/"sao/node_modules/jquery/dist/jquery.js"
    assert_path_exists pkgshare/"trytond.conf"

    # 4. Pool registration smoke: importing/registering every bundled
    #    module must succeed (this is what the daemon does at startup),
    #    and the core business modules must be discoverable.
    smoke = testpath/"register-smoke.py"
    smoke.write <<~PY
      import sys

      sys.path.insert(0, "#{libexec}/site-packages")
      from trytond.modules import get_modules, register_classes

      modules = get_modules()
      register_classes()
      missing = [n for n in ("sale", "purchase", "stock", "account",
                             "party", "product", "company")
                 if n not in modules]
      assert not missing, f"missing modules: {missing}"
      print(f"REGISTERED {len(modules)}")
    PY
    assert_match "REGISTERED", shell_output("#{formula_opt_bin("python@3.13")}/python3.13 #{smoke}")

    # 5. Runtime wiring: the sample config carries the tap loopback
    #    port, the external PostgreSQL URI, and the Sao root; caveats
    #    keep the PostgreSQL + TRYTONPASSFILE setup visible.
    conf = (pkgshare/"trytond.conf").read
    assert_match "127.0.0.1:18062", conf
    assert_match "postgresql://", conf
    assert_match "sao", conf
    assert_match(/PostgreSQL is required/, caveats)
    assert_match "TRYTONPASSFILE", caveats
    assert_match "18062", caveats

    # Generated unit must carry the prefix PATH and must never bake a
    # database password.
    generated = service.to_systemd_unit
    assert_match "PATH=", generated
    refute_match(/change-me/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
