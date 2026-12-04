#!/bin/bash
#############################################
# Cipi — Laravel Rust apps and the Rust toolchain
#
#   cipi app create --rust [--db=NAME|--no-db] [--no-queue] [--no-scheduler]
#   cipi rust status|install|update|remove
#   cipi rust clean <app>
#
# A Laravel Rust app (laravel/rust) compiles to one binary that serves HTTP
# itself, with its migrations and its console commands built in. In Cipi it
# is a member of the blue/green family the Node servers started (lib/node.sh,
# cipi-node-switch): in apps.json `custom: true`, `runtime: "node"`,
# `node_mode: "ssr"` and `node_framework: "laravel-rust"`. So a deploy starts
# the new binary on the idle slot, waits for /up to answer and only then moves
# nginx — and everything that already knows a blue/green app (restart, status,
# logs, rollback, the Git webhook) knows this one.
#
# What is its own is here and in lib/deployer/rust.php:
#   - the toolchain: one stable Rust for the server, in /opt/cipi/rust, put
#     there by rustup (the official installer). Apps build with it as their
#     own user; nothing of it is writable by them;
#   - the build: cargo build --release with a target directory kept between
#     releases, the binary copied into the release as bin/app;
#   - the .env Laravel Rust reads (APP_KEY, APP_URL, DATABASE_URL…);
#   - the queue worker (a Supervisor program next to the two slots, restarted
#     on the release that went live) and the scheduler (one cron line).
#
# The framework is in beta: this app type is marked experimental.
#############################################

[[ -z "${RUST_ROOT:-}" ]]        && readonly RUST_ROOT="/opt/cipi/rust"
[[ -z "${RUST_BIN:-}" ]]         && readonly RUST_BIN="${RUST_ROOT}/bin"
[[ -z "${RUST_FRAMEWORK:-}" ]]   && readonly RUST_FRAMEWORK="laravel-rust"
# The start command of every Laravel Rust app: the binary the recipe copies
# into the release. Not a setting.
[[ -z "${RUST_START:-}" ]]       && readonly RUST_START="bin/app"
[[ -z "${RUST_HEALTH:-}" ]]      && readonly RUST_HEALTH="/up"
# Laravel Rust asks for this much; `rust-version` in the app's Cargo.toml is
# what cargo enforces at build time.
[[ -z "${RUST_MIN_VERSION:-}" ]] && readonly RUST_MIN_VERSION="1.99"
# Inertia's SSR server: the port Laravel Rust reaches it on, and the frontend
# build that also writes its bundle (bootstrap/ssr/app.js).
[[ -z "${RUST_SSR_PORT:-}" ]]    && readonly RUST_SSR_PORT=13714
[[ -z "${RUST_SSR_BUILD:-}" ]]   && readonly RUST_SSR_BUILD="npm run build:ssr"
# Toolchains an app asks for by name (rust-toolchain.toml), beside the
# server's stable: how many may be installed at once.
[[ -z "${RUST_TOOLCHAINS_MAX:-}" ]] && readonly RUST_TOOLCHAINS_MAX=6
[[ -z "${RUSTUP_DIST_URL:-}" ]]  && readonly RUSTUP_DIST_URL="https://static.rust-lang.org/rustup/dist"

rust_command() {
    local sub="${1:-status}"; shift || true
    case "$sub" in
        status|version) _rust_status_cmd "$@" ;;
        install)        rust_install ;;
        update|upgrade) _rust_update_cmd "$@" ;;
        remove|rm)      _rust_remove_cmd "$@" ;;
        clean)          _rust_clean_cmd "$@" ;;
        prune)          _rust_prune_cmd "$@" ;;
        *) error "Unknown: ${sub}"; echo "Use: status install update remove clean prune"; exit 1 ;;
    esac
}

# ── toolchain ─────────────────────────────────────────────────

_rust_triple() {
    case "$(uname -m)" in
        x86_64|amd64)  echo x86_64-unknown-linux-gnu ;;
        aarch64|arm64) echo aarch64-unknown-linux-gnu ;;
        *) return 1 ;;
    esac
}

rust_is_installed() { [[ -x "${RUST_BIN}/cargo" && -x "${RUST_BIN}/rustc" ]]; }

# "1.99.0" — or nothing when Rust is not there.
rust_version() {
    rust_is_installed || return 1
    # Read to the end: an awk that exits early closes the pipe on its writer.
    "${RUST_BIN}/rustc" --version 2>/dev/null | awk 'NR == 1 { print $2 }'
}

# 0 when $1 (1.99.0, 1.100.1…) is at least $2 (1.99).
_rust_version_ge() {
    local a="${1%%-*}" b="$2" a1 a2 b1 b2
    IFS=. read -r a1 a2 _ <<< "$a"
    IFS=. read -r b1 b2 _ <<< "$b"
    [[ "$a1" =~ ^[0-9]+$ && "$a2" =~ ^[0-9]+$ ]] || return 1
    (( 10#$a1 > 10#$b1 )) && return 0
    (( 10#$a1 == 10#$b1 && 10#$a2 >= 10#$b2 ))
}

# rustup, with its homes inside /opt/cipi/rust whatever root's environment says.
_rust_rustup() {
    RUSTUP_HOME="${RUST_ROOT}/rustup" CARGO_HOME="${RUST_ROOT}/cargo" \
        "${RUST_ROOT}/cargo/bin/rustup" "$@"
}

# /opt/cipi/rust/bin → the stable toolchain's own bin/. Apps call cargo and
# rustc from there, not through rustup's proxies: those look for a toolchain
# in the caller's home and would try to install one.
_rust_link() {
    local rustc dir
    rustc=$(_rust_rustup which --toolchain stable rustc 2>/dev/null) || return 1
    dir=$(dirname "$rustc")
    [[ -x "${dir}/cargo" && -x "${dir}/rustc" ]] || return 1
    ln -sfn "$dir" "${RUST_ROOT}/.bin.new" && mv -Tf "${RUST_ROOT}/.bin.new" "$RUST_BIN"
    # Read and run by every app user; written by root only.
    chown -R root:root "$RUST_ROOT" 2>/dev/null || true
    chmod -R u+rwX,go+rX,go-w "$RUST_ROOT" 2>/dev/null || true
}

# A release build links a large binary: with little memory the linker is
# killed, minutes into the build.
_rust_memory_note() {
    local kb=0
    kb=$(awk '/^(MemTotal|SwapTotal):/ { t += $2 } END { print t + 0 }' /proc/meminfo 2>/dev/null || echo 0)
    [[ "$kb" =~ ^[0-9]+$ ]] || return 0
    if (( kb > 0 && kb < 3600000 )); then
        warn "This server has $(( kb / 1024 )) MB of RAM and swap together: a release build of a Laravel Rust app can need more"
        echo "  Add swap before the first deploy, or build on a larger server."
    fi
    return 0
}

rust_install() {
    local triple tmp sum want ver
    if rust_is_installed; then
        ver=$(rust_version)
        success "Rust ${ver} is already installed"
        return 0
    fi
    triple=$(_rust_triple) || { error "Unsupported CPU architecture: $(uname -m)"; return 1; }

    # cc and a linker: several crates (ring, mimalloc, SQLite) build C code.
    step "Build tools (build-essential, pkg-config)..."
    if ! dpkg -s build-essential pkg-config >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential pkg-config >/dev/null 2>&1 \
            || { error "Could not install build-essential and pkg-config"; return 1; }
    fi
    success "Build tools"

    tmp=$(mktemp -d)
    step "Downloading rustup (${triple})..."
    if ! curl -fsSL --proto '=https' --tlsv1.2 --max-time 300 -o "${tmp}/rustup-init" "${RUSTUP_DIST_URL}/${triple}/rustup-init" \
        || ! curl -fsSL --proto '=https' --tlsv1.2 --max-time 60 -o "${tmp}/rustup-init.sha256" "${RUSTUP_DIST_URL}/${triple}/rustup-init.sha256"; then
        rm -rf "$tmp"; error "Could not download rustup from ${RUSTUP_DIST_URL}"; return 1
    fi
    want=$(awk 'NR == 1 { print $1 }' "${tmp}/rustup-init.sha256")
    sum=$(sha256sum "${tmp}/rustup-init" | awk '{print $1}')
    if [[ ! "$want" =~ ^[0-9a-f]{64}$ || "$sum" != "$want" ]]; then
        rm -rf "$tmp"; error "Checksum mismatch for rustup-init — not installed"; return 1
    fi
    chmod 700 "${tmp}/rustup-init"

    step "Installing Rust (stable, minimal profile) in ${RUST_ROOT}..."
    mkdir -p "$RUST_ROOT"
    if ! RUSTUP_HOME="${RUST_ROOT}/rustup" CARGO_HOME="${RUST_ROOT}/cargo" RUSTUP_INIT_SKIP_PATH_CHECK=yes \
        "${tmp}/rustup-init" -y --no-modify-path --profile minimal --default-toolchain stable >/dev/null 2>"${tmp}/err"; then
        tail -n 5 "${tmp}/err" >&2 2>/dev/null || true
        rm -rf "$tmp"; error "rustup could not install Rust"; return 1
    fi
    rm -rf "$tmp"
    _rust_link || { error "Rust was installed but its toolchain could not be linked to ${RUST_BIN}"; return 1; }
    ver=$(rust_version)
    [[ -n "$ver" ]] || { error "Rust was installed but ${RUST_BIN}/rustc does not run"; return 1; }
    log_action "RUST INSTALLED: ${ver}"
    success "Rust ${ver}"
    _rust_version_ge "$ver" "$RUST_MIN_VERSION" \
        || warn "Laravel Rust needs Rust ${RUST_MIN_VERSION} or later — this is ${ver}"
    _rust_memory_note
    return 0
}

# The apps that build with the toolchain.
rust_apps() {
    vault_read apps.json 2>/dev/null \
        | jq -r --arg f "$RUST_FRAMEWORK" 'to_entries[] | select(.value.node_framework == $f) | .key' 2>/dev/null || true
}

rust_app_is() { [[ "$(app_get "$1" node_framework 2>/dev/null || true)" == "$RUST_FRAMEWORK" ]]; }

# The toolchains installed beside stable, one name per line (1.99.0,
# nightly-2026-11-30…): each was asked for by the rust-toolchain.toml of an
# app (cipi-rust-toolchain, called by its deploy).
[[ -z "${RUST_MARKS_DIR:-}" ]] && readonly RUST_MARKS_DIR="/var/lib/cipi/rust"
rust_toolchains() {
    local d n triple
    triple=$(_rust_triple) || return 0
    for d in "${RUST_ROOT}/rustup/toolchains"/*-"${triple}"; do
        [[ -d "$d" ]] || continue
        n=$(basename "$d"); n="${n%-"${triple}"}"
        [[ "$n" == "stable" ]] && continue
        printf '%s\n' "$n"
    done
}
# The toolchain the last deploy of an app built with: "stable", or a pinned one.
rust_app_toolchain() {   # <app>
    local t=""
    [[ -f "${RUST_MARKS_DIR}/${1}.toolchain" ]] && t=$(head -n 1 "${RUST_MARKS_DIR}/${1}.toolchain" 2>/dev/null | tr -cd 'A-Za-z0-9.-')
    printf '%s' "${t:-stable}"
}
# The apps whose last deploy built with a toolchain, space separated.
_rust_toolchain_apps() {   # <toolchain>
    local a out=""
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        [[ "$(rust_app_toolchain "$a")" == "$1" ]] && out+="${out:+ }${a}"
    done < <(rust_apps)
    printf '%s' "$out"
}

_rust_status_json() {
    local ver="" cargo="" installed=false ok=false apps tcs="[]" t
    if rust_is_installed; then
        installed=true; ver=$(rust_version)
        cargo=$("${RUST_BIN}/cargo" --version 2>/dev/null | awk '{print $2}')
        _rust_version_ge "$ver" "$RUST_MIN_VERSION" && ok=true
        while IFS= read -r t; do
            [[ -n "$t" ]] || continue
            tcs=$(jq -c --arg n "$t" --arg a "$(_rust_toolchain_apps "$t")" \
                '. + [{name: $n, apps: ($a | split(" ") | map(select(. != "")))}]' <<< "$tcs")
        done < <(rust_toolchains)
    fi
    apps=$(vault_read apps.json 2>/dev/null | jq -c --arg f "$RUST_FRAMEWORK" '[to_entries[] | select(.value.node_framework == $f) | {
        app: .key, queue: (.value.rust_queue == true), scheduler: (.value.rust_scheduler == true),
        ssr: (.value.rust_ssr == true), reverb: ((.value.reverb // "") | tostring == "true")}]' 2>/dev/null)
    [[ -n "$apps" ]] || apps="[]"
    apps=$(while IFS= read -r t; do
               [[ -n "$t" ]] || continue
               jq -c --arg tc "$(rust_app_toolchain "$(jq -r '.app' <<< "$t")")" '. + {toolchain: $tc}' <<< "$t"
           done < <(jq -c '.[]' <<< "$apps") | jq -sc '.')
    jq -n --argjson installed "$installed" --arg version "$ver" --arg cargo "$cargo" --arg root "$RUST_ROOT" \
        --arg min "$RUST_MIN_VERSION" --argjson ok "$ok" --argjson apps "${apps:-[]}" --argjson tcs "$tcs" \
        --argjson max "$RUST_TOOLCHAINS_MAX" \
        '{installed: $installed, version: (if $version == "" then null else $version end),
          cargo: (if $cargo == "" then null else $cargo end), channel: "stable", root: $root,
          min_version: $min, meets_minimum: $ok, apps: $apps, toolchains: $tcs, toolchains_max: $max}'
}

_rust_status_cmd() {
    local ver apps t ta
    if [[ "${1:-}" == "--json" ]]; then _rust_status_json; return 0; fi
    if ! rust_is_installed; then
        info "Rust is not installed — it comes with the first: cipi app create --rust"
        return 0
    fi
    ver=$(rust_version)
    printf "  %-14s ${CYAN}%s${NC}\n" "Rust" "${ver}  (stable, ${RUST_ROOT})"
    printf "  %-14s ${CYAN}%s${NC}\n" "cargo" "$("${RUST_BIN}/cargo" --version 2>/dev/null | awk '{print $2}')"
    apps=$(rust_apps | paste -sd' ' -)
    printf "  %-14s ${CYAN}%s${NC}\n" "Apps" "${apps:--}"
    # What a rust-toolchain.toml asked for, and who builds with it.
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        ta=$(_rust_toolchain_apps "$t")
        printf "  %-14s ${CYAN}%s${NC}  ${DIM}%s${NC}\n" "Toolchain" "$t" "${ta:-no app builds with it — cipi rust prune}"
    done < <(rust_toolchains)
    _rust_version_ge "$ver" "$RUST_MIN_VERSION" \
        || warn "Laravel Rust needs Rust ${RUST_MIN_VERSION} or later: cipi rust update"
}

# The toolchains no app builds with any more — a pin that changed, an app
# that was deleted — are removed. Stable stays: it is the server's own.
_rust_prune_cmd() {
    local t n=0 triple
    rust_is_installed || { info "Rust is not installed"; return 0; }
    triple=$(_rust_triple) || return 0
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        [[ -z "$(_rust_toolchain_apps "$t")" ]] || continue
        if _rust_rustup toolchain uninstall "${t}-${triple}" >/dev/null 2>&1; then
            success "Rust ${t} removed"
            n=$((n + 1))
        else
            warn "Could not remove Rust ${t}"
        fi
    done < <(rust_toolchains)
    (( n > 0 )) && log_action "RUST PRUNE: ${n} toolchain(s)"
    (( n > 0 )) || info "Nothing to remove: every toolchain beside stable is built with by an app"
    return 0
}

# Latest stable. The binaries of the apps are already built: nothing restarts,
# the next deploy of each app compiles with the new toolchain (and, the
# compiler having changed, from the start).
_rust_update_cmd() {
    local before after
    rust_is_installed || { rust_install; return $?; }
    before=$(rust_version)
    step "Updating Rust (stable)..."
    # Every channel that moves — stable, and a beta or a nightly an app
    # pins by name — is brought up to date; a version or a dated nightly is
    # what it is.
    _rust_rustup update --no-self-update >/dev/null 2>&1 \
        || { error "rustup update failed"; exit 1; }
    chmod -R u+rwX,go+rX,go-w "${RUST_ROOT}/rustup/toolchains" 2>/dev/null || true
    _rust_link || { error "The updated toolchain could not be linked to ${RUST_BIN}"; exit 1; }
    after=$(rust_version)
    if [[ "$before" == "$after" ]]; then
        success "Rust ${after} is the latest stable"
    else
        log_action "RUST UPDATED: ${before} -> ${after}"
        success "Rust ${before} → ${after}"
        echo "  Apps keep running the binary they have: each one is rebuilt by its next deploy."
    fi
}

_rust_remove_cmd() {
    local apps
    apps=$(rust_apps | paste -sd, -)
    [[ -z "$apps" ]] || { error "Rust builds the app(s): ${apps} — delete them first"; exit 1; }
    [[ -d "$RUST_ROOT" ]] || { info "Rust is not installed"; return 0; }
    rm -rf "$RUST_ROOT" "$RUST_MARKS_DIR"
    log_action "RUST REMOVED"
    success "Rust removed  (build-essential and pkg-config are left installed)"
}

# What a build keeps between deploys, in the app's home: cargo's target
# directory and its registry cache. Gigabytes, after a while, and nothing a
# deploy cannot make again — the next one compiles every crate from the start.
_rust_clean_cmd() {
    local app="${1:-}" d freed=0 kb
    [[ -n "$app" ]] || { error "Usage: cipi rust clean <app>"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    rust_app_is "$app" || { error "'${app}' is not a Laravel Rust app"; exit 1; }
    for d in "/home/${app}/.cache/cipi-rust" "/home/${app}/.cargo/registry" "/home/${app}/.cargo/git" "/home/${app}/.cargo/build"; do
        [[ -d "$d" && ! -L "$d" ]] || continue
        kb=$(du -sk "$d" 2>/dev/null | awk '{print $1}')
        [[ "$kb" =~ ^[0-9]+$ ]] && freed=$(( freed + kb ))
        # As the app user: the directories are its own, inside its home.
        (cd / && sudo -u "$app" rm -rf -- "$d") 2>/dev/null || true
    done
    log_action "RUST CLEAN: ${app}"
    success "Build cache of '${app}' removed ($(( freed / 1024 )) MB) — the next deploy compiles from the start"
}

# ── the app ───────────────────────────────────────────────────

# DATABASE_URL for the database Cipi made. Laravel Rust picks the driver from
# the scheme, and tells MariaDB from MySQL by it. Passwords are [A-Za-z0-9].
rust_database_url() {   # <mariadb|pgsql> <database> <user> <password>
    local engine="$1" name="$2" user="$3" pass="$4" scheme port
    port=$(db_engine_port "$engine" 2>/dev/null || true)
    case "$engine" in
        mariadb)
            scheme=$(db_mysql_flavor 2>/dev/null || echo mariadb)
            [[ "$scheme" == "mysql" ]] || scheme="mariadb"
            printf '%s://%s:%s@127.0.0.1:%s/%s' "$scheme" "$user" "$pass" "${port:-3306}" "$name" ;;
        pgsql)
            printf 'postgres://%s:%s@127.0.0.1:%s/%s' "$user" "$pass" "${port:-5432}" "$name" ;;
        *) return 1 ;;
    esac
}

# The engine of a new Laravel Rust app's database when none is asked for
# (--engine): PostgreSQL where the server has it, the server's default where
# it has not. The driver is not chosen at run time: it is a Cargo feature of
# laravel-rust, and the skeleton Laravel publishes (laravel/rust) enables
# database-postgres alone — which is the build with nothing added. On MariaDB
# the deploy gives the build database-mysql itself (rust:driver).
rust_default_engine() {
    if db_engine_is_installed pgsql 2>/dev/null; then echo pgsql; else db_get_default_engine; fi
}

# The Cargo feature of laravel-rust a DATABASE_URL needs.
rust_database_feature() {   # <url>
    case "$1" in
        postgres://*|postgresql://*) echo database-postgres ;;
        mysql://*|mariadb://*)       echo database-mysql ;;
        sqlite:*)                    echo database-sqlite ;;
        *) return 1 ;;
    esac
}

# shared/.env of a new app — linked into every release, read by the binary
# from the release it starts in. SERVER_HOST and SERVER_PORT are not here:
# they are the blue/green slot's, set by Cipi for each process.
rust_env() {   # <app> <url host> <env label> <app key> [database url] [ssr: true|false]
    local app="$1" host="$2" label="$3" key="$4" url="${5:-}" ssr="${6:-false}"
    [[ "$ssr" == true ]] || ssr=false
    cat <<ENV
# ${app} — linked into every release as .env (Laravel Rust)
# SERVER_HOST and SERVER_PORT are set by Cipi for the blue/green slot.
APP_NAME=${app}
APP_ENV=production
APP_KEY=${key}
APP_DEBUG=false
APP_URL=https://${host}
CIPI_ENV=${label}

# stderr is the slot's log (cipi node logs ${app}); add ",daily" for files in storage/logs.
LOG_CHANNEL=stderr
LOG_LEVEL=info

ENV
    if [[ -n "$url" ]]; then
        cat <<ENV
# The driver comes from the scheme and is compiled into the binary: the
# $(rust_database_feature "$url" 2>/dev/null || echo database-postgres) feature of laravel-rust. A deploy adds it to the build
# when Cargo.toml does not name it.
DATABASE_URL=${url}

SESSION_DRIVER=database
CACHE_STORE=database
QUEUE_CONNECTION=database
ENV
    else
        cat <<ENV
# No database was made with the app: set DATABASE_URL to use one.
# DATABASE_URL=

SESSION_DRIVER=cookie
CACHE_STORE=memory
QUEUE_CONNECTION=sync
ENV
    fi
    cat <<ENV

BROADCAST_CONNECTION=log
FILESYSTEM_DISK=local
MAIL_MAILER=log
INERTIA_SSR=${ssr}
ENV
}

# Inertia's server-side rendering. Laravel Rust renders through a Node process
# it reaches on 127.0.0.1:13714 — Inertia's own port — and has no setting for
# another address (its inertia section is INERTIA_SSR alone): one app of the
# server can have it. A Laravel Go app's is the same server on the same port
# (lib/go.sh): the one app is one of the two kinds together.
rust_ssr_holder() {   # [an app to leave out] → the app that has it on
    vault_read apps.json 2>/dev/null \
        | jq -r --arg a "${1:-}" 'to_entries[] | select(.key != $a and (.value.rust_ssr == true or .value.go_ssr == true)) | .key' 2>/dev/null \
        | head -n 1
}
rust_ssr_taken_msg() {   # <the app that has it>
    printf "Inertia SSR is on for '%s'. Laravel Rust reaches its SSR server on 127.0.0.1:%s and has no setting for another port, so one app of a server can have it: cipi app edit %s --ssr=off" \
        "$1" "$RUST_SSR_PORT" "$1"
}

# on|off|true|false|yes|no|1|0 → true|false, 1 on anything else.
rust_bool() {
    case "${1,,}" in
        on|true|yes|1)  echo true ;;
        off|false|no|0) echo false ;;
        *) return 1 ;;
    esac
}

# The app user's crontab: Cipi's deploy trigger and, with the scheduler on,
# Laravel's one line — the binary of the release being served, started from
# it (that is where it reads .env).
rust_crontab_write() {   # <app> <php version>
    local app="$1" php_ver="$2" home="/home/$1"
    {
        if [[ "$(app_get "$app" rust_scheduler 2>/dev/null || true)" == "true" ]]; then
            echo "# Laravel Rust scheduler"
            echo "* * * * * cd ${home}/current && ./${RUST_START} schedule:run >> /dev/null 2>&1"
        fi
        echo "# Cipi deploy trigger (written by the webhook receiver)"
        echo "* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app} ${php_ver} webhook >/dev/null 2>&1"
    } | crontab -u "$app" -
}

# ~/.bashrc: cargo and the app's Node first on PATH, and `laravel <command>`
# for the commands compiled into the binary — run from the release being
# served, where .env is, whatever directory the shell is in.
rust_bashrc() {   # <app> <node major> <php version>
    local app="$1" node="$2" php_ver="$3" home="/home/$1"
    printf '%s\n' \
        "export PATH=\"${RUST_BIN}:/opt/cipi/node/${node}/bin:/usr/local/bin:\$PATH\"" \
        "alias ll='ls -al'" \
        "laravel() { ( cd \"${home}/current\" && ./${RUST_START} \"\$@\" ); }" \
        "alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'" \
        "PS1='\\[\\033[0;32m\\]\\u\\[\\033[0m\\]@\\h:\\[\\033[0;34m\\]\\w\\[\\033[0m\\]\\\$ '"
}
