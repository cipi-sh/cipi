#!/bin/bash
#############################################
# Cipi — Laravel Go apps and the Go toolchain
#
#   cipi app create --go [--db=NAME|--no-db] [--no-queue] [--no-scheduler] [--ssr]
#   cipi go status|install|update|remove
#   cipi go clean <app>
#
# A Laravel Go app (laravel/go) compiles to one binary that serves HTTP
# itself, with its migrations and its console commands built in: what a
# Laravel Rust app is (lib/rust.sh), in another language. In Cipi it is a
# member of the same blue/green family the Node servers started (lib/node.sh,
# cipi-node-switch): in apps.json `custom: true`, `runtime: "node"`,
# `node_mode: "ssr"` and `node_framework: "laravel-go"`. So a deploy starts
# the new binary on the idle slot, waits for /up to answer and only then moves
# nginx — and everything that already knows a blue/green app (restart, status,
# logs, rollback, the Git webhook) knows this one.
#
# What is its own is here and in lib/deployer/go.php:
#   - the toolchain: one Go for the server, the latest stable, in
#     /opt/cipi/go — the archive go.dev publishes, checked against the sha256
#     go.dev lists for it. Apps build with it as their own user; nothing of it
#     is writable by them. A go.mod that asks for a newer Go, or names a
#     toolchain, gets it from the go command itself (GOTOOLCHAIN=auto):
#     downloaded and verified by Go, into the module cache of that app —
#     nothing root installs, nothing another app sees;
#   - the build: go build, with the module cache and the build cache kept
#     between releases, the binary written into the release as bin/app;
#   - the .env Laravel Go reads (APP_KEY, APP_URL, DATABASE_URL…);
#   - the queue worker (a Supervisor program next to the two slots, restarted
#     on the release that went live) and the scheduler (one cron line).
#
# The framework is in beta: this app type is marked experimental.
#############################################

# Where the server's Go is, and bin/ in it: the link to the Go in use. Named
# with Cipi's prefix: GO_ROOT is one letter from Go's own GOROOT, and this is
# a directory `cipi go remove` takes away.
[[ -z "${CIPI_GO_ROOT:-}" ]]   && readonly CIPI_GO_ROOT="/opt/cipi/go"
[[ -z "${CIPI_GO_BIN:-}" ]]    && readonly CIPI_GO_BIN="${CIPI_GO_ROOT}/bin"
[[ -z "${GO_FRAMEWORK:-}" ]]   && readonly GO_FRAMEWORK="laravel-go"
# The start command of every Laravel Go app: the binary the recipe builds
# into the release. Not a setting.
[[ -z "${GO_START:-}" ]]       && readonly GO_START="bin/app"
[[ -z "${GO_HEALTH:-}" ]]      && readonly GO_HEALTH="/up"
# Laravel Go asks for this much; the `go` line of the app's go.mod is what the
# go command enforces at build time.
[[ -z "${GO_MIN_VERSION:-}" ]] && readonly GO_MIN_VERSION="1.27"
# Inertia's SSR server: the build that writes its bundle (bootstrap/ssr/app.js),
# and the ports Cipi gives it — one per app, on 127.0.0.1, outside Inertia's
# own 13714 (which a Laravel Rust app's keeps). The preload makes the Node
# process listen there instead of where the bundle says.
[[ -z "${GO_SSR_BUILD:-}" ]]    && readonly GO_SSR_BUILD="npm run build:ssr"
[[ -z "${GO_SSR_PORT_MIN:-}" ]] && readonly GO_SSR_PORT_MIN=13800
[[ -z "${GO_SSR_PORT_MAX:-}" ]] && readonly GO_SSR_PORT_MAX=13899
# The releases, their archives and the sha256 of each: go.dev/dl/?mode=json.
[[ -z "${CIPI_GO_DIST_URL:-}" ]] && readonly CIPI_GO_DIST_URL="https://go.dev/dl"
# What a build keeps between deploys, in the app's home: the module cache
# (with any toolchain a go.mod asked for) and the build cache.
[[ -z "${GO_CACHE_DIR:-}" ]]   && readonly GO_CACHE_DIR=".cache/cipi-go"

go_command() {
    local sub="${1:-status}"; shift || true
    case "$sub" in
        status|version) _go_status_cmd "$@" ;;
        install)        go_install ;;
        update|upgrade) _go_update_cmd "$@" ;;
        remove|rm)      _go_remove_cmd "$@" ;;
        clean)          _go_clean_cmd "$@" ;;
        *) error "Unknown: ${sub}"; echo "Use: status install update remove clean"; exit 1 ;;
    esac
}

# ── toolchain ─────────────────────────────────────────────────

_go_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  echo amd64 ;;
        aarch64|arm64) echo arm64 ;;
        *) return 1 ;;
    esac
}

go_is_installed() { [[ -x "${CIPI_GO_BIN}/go" ]]; }

# "1.27.4" — or nothing when Go is not there. The server's own Go, whatever
# the directory this is asked from has in a go.mod (GOTOOLCHAIN=local).
go_version() {
    go_is_installed || return 1
    # Read to the end: an awk that exits early closes the pipe on its writer.
    (cd / && GOTOOLCHAIN=local "${CIPI_GO_BIN}/go" version 2>/dev/null) \
        | awk 'NR == 1 { v = $3; sub(/^go/, "", v); print v }'
}

# 0 when $1 (1.27.4, 1.28.0…) is at least $2 (1.27).
_go_version_ge() {
    local a="${1%%-*}" b="$2" a1 a2 b1 b2
    IFS=. read -r a1 a2 _ <<< "$a"
    IFS=. read -r b1 b2 _ <<< "$b"
    [[ "$a1" =~ ^[0-9]+$ && "$a2" =~ ^[0-9]+$ ]] || return 1
    (( 10#$a1 > 10#$b1 )) && return 0
    (( 10#$a1 == 10#$b1 && 10#$a2 >= 10#$b2 ))
}

# The latest stable release for this CPU, from the list go.dev publishes:
# "<version> <archive> <sha256>" — go1.27.4 go1.27.4.linux-amd64.tar.gz 7226…
# The highest version of the list, not its first entry. Nothing, and 1, when
# the list cannot be read or names no archive for this machine.
_go_latest() {
    local arch list line ver file sum
    arch=$(_go_arch) || return 1
    list=$(curl -fsSL --proto '=https' --tlsv1.2 --max-time 30 "${CIPI_GO_DIST_URL}/?mode=json" 2>/dev/null) || return 1
    line=$(jq -r --arg a "$arch" '
        [.[] | select(.stable == true and ((.version // "") | test("^go[0-9]+\\.[0-9]+(\\.[0-9]+)?$")))]
        | sort_by(.version | ltrimstr("go") | split(".") | map(tonumber))
        | last
        | . as $r
        | ($r.files // [])[] | select(.os == "linux" and .arch == $a and .kind == "archive")
        | "\($r.version) \(.filename) \(.sha256)"' <<< "$list" 2>/dev/null | head -n 1) || return 1
    read -r ver file sum <<< "$line"
    [[ "$ver" =~ ^go[0-9]+\.[0-9]+(\.[0-9]+)?$ && "$file" == "${ver}.linux-${arch}.tar.gz" && "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s %s %s\n' "$ver" "$file" "$sum"
}

# Download a release, check it, unpack it beside the one in use and move
# /opt/cipi/go/bin to it in one step: a build that is running keeps the Go it
# started with.
_go_install_release() {   # <go1.27.4> <archive> <sha256>
    local ver="$1" file="$2" sum="$3" tmp dir="${CIPI_GO_ROOT}/${1}"
    tmp=$(mktemp -d)
    step "Downloading ${file}..."
    if ! curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 900 -o "${tmp}/${file}" "${CIPI_GO_DIST_URL}/${file}"; then
        rm -rf "$tmp"; error "Could not download ${CIPI_GO_DIST_URL}/${file}"; return 1
    fi
    if [[ "$(sha256sum "${tmp}/${file}" | awk '{print $1}')" != "$sum" ]]; then
        rm -rf "$tmp"; error "Checksum mismatch for ${file} — not installed"; return 1
    fi
    mkdir -p "$CIPI_GO_ROOT"
    rm -rf "${dir}.partial"
    mkdir -p "${dir}.partial"
    if ! tar -xzf "${tmp}/${file}" -C "${dir}.partial" --strip-components=1 --no-same-owner; then
        rm -rf "$tmp" "${dir}.partial"; error "Could not unpack ${file}"; return 1
    fi
    rm -rf "$tmp"
    if [[ ! -x "${dir}.partial/bin/go" ]]; then
        rm -rf "${dir}.partial"; error "${file} has no bin/go — not installed"; return 1
    fi
    # Read and run by every app user; written by root only.
    chown -R root:root "${dir}.partial" 2>/dev/null || true
    chmod -R u+rwX,go+rX,go-w "${dir}.partial" 2>/dev/null || true
    rm -rf "$dir"
    mv "${dir}.partial" "$dir"
    ln -sfn "${dir}/bin" "${CIPI_GO_ROOT}/.bin.new" && mv -Tf "${CIPI_GO_ROOT}/.bin.new" "$CIPI_GO_BIN"
    chmod 755 "$CIPI_GO_ROOT" 2>/dev/null || true
}

go_install() {
    local rel ver file sum have
    if go_is_installed; then
        have=$(go_version)
        success "Go ${have} is already installed"
        return 0
    fi
    _go_arch >/dev/null || { error "Unsupported CPU architecture: $(uname -m)"; return 1; }
    step "Go: looking up the latest stable release..."
    rel=$(_go_latest) || { error "Could not read the list of Go releases from ${CIPI_GO_DIST_URL}/?mode=json"; return 1; }
    read -r ver file sum <<< "$rel"
    _go_install_release "$ver" "$file" "$sum" || return 1
    have=$(go_version)
    [[ -n "$have" ]] || { error "Go was installed but ${CIPI_GO_BIN}/go does not run"; return 1; }
    log_action "GO INSTALLED: ${have}"
    success "Go ${have} → ${CIPI_GO_ROOT}"
    _go_version_ge "$have" "$GO_MIN_VERSION" \
        || warn "Laravel Go needs Go ${GO_MIN_VERSION} or later — this is ${have}"
    return 0
}

# The apps that build with the toolchain.
go_apps() {
    vault_read apps.json 2>/dev/null \
        | jq -r --arg f "$GO_FRAMEWORK" 'to_entries[] | select(.value.node_framework == $f) | .key' 2>/dev/null || true
}

go_app_is() { [[ "$(app_get "$1" node_framework 2>/dev/null || true)" == "$GO_FRAMEWORK" ]]; }

# The Go the binary being served was built with ("1.27.1"), nothing when the
# app has no release yet. Asked as the app user: the file is the app's.
go_app_built_with() {   # <app>
    local app="$1" bin out
    bin="/home/${app}/current/${GO_START}"
    [[ -x "${CIPI_GO_BIN}/go" && -f "$bin" ]] || return 0
    out=$(timeout 10 sudo -n -u "$app" -H env GOTOOLCHAIN=local "${CIPI_GO_BIN}/go" version "$bin" 2>/dev/null | head -n 1) || true
    [[ "$out" =~ go([0-9]+\.[0-9]+(\.[0-9]+)?([a-z]+[0-9]+)?)$ ]] && echo "${BASH_REMATCH[1]}"
    return 0
}

# The main package of an app, as `go build` takes it: "." (the root of the
# repository) or a directory in it, "./cmd/server". Nothing that leaves the
# repository, and nothing the shell or Deployer would read as its own.
go_main_valid() {   # <package>
    local m="$1"
    [[ "$m" == "." ]] && return 0
    [[ "$m" =~ ^\./[A-Za-z0-9_][A-Za-z0-9_./-]{0,127}$ ]] || return 1
    [[ "$m" != *..* && "$m" != *//* && "$m" != */ ]] || return 1
    return 0
}

_go_status_json() {
    local ver="" installed=false ok=false apps
    if go_is_installed; then
        installed=true; ver=$(go_version)
        _go_version_ge "$ver" "$GO_MIN_VERSION" && ok=true
    fi
    apps=$(vault_read apps.json 2>/dev/null | jq -c --arg f "$GO_FRAMEWORK" '[to_entries[] | select(.value.node_framework == $f) | {
        app: .key, queue: (.value.go_queue == true), scheduler: (.value.go_scheduler == true),
        ssr: (.value.go_ssr == true),
        ssr_port: (if .value.go_ssr == true then (.value.go_ssr_port // null) else null end),
        reverb: ((.value.reverb // "") | tostring == "true"),
        main: (.value.go_main // "."), built_with: null}]' 2>/dev/null)
    [[ -n "$apps" ]] || apps="[]"
    # The Go each app is running on: read from the binary being served (the
    # server's, or the one its go.mod asked for).
    local a built
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        built=$(go_app_built_with "$a")
        [[ -n "$built" ]] && apps=$(jq -c --arg a "$a" --arg b "$built" 'map(if .app == $a then .built_with = $b else . end)' <<< "$apps")
    done < <(jq -r '.[].app' <<< "$apps")
    jq -n --argjson installed "$installed" --arg version "$ver" --arg root "$CIPI_GO_ROOT" \
        --arg min "$GO_MIN_VERSION" --argjson ok "$ok" --argjson apps "$apps" \
        '{installed: $installed, version: (if $version == "" then null else $version end),
          channel: "stable", root: $root, min_version: $min, meets_minimum: $ok, apps: $apps}'
}

_go_status_cmd() {
    local ver apps
    if [[ "${1:-}" == "--json" ]]; then _go_status_json; return 0; fi
    if ! go_is_installed; then
        info "Go is not installed — it comes with the first: cipi app create --go"
        return 0
    fi
    ver=$(go_version)
    printf "  %-14s ${CYAN}%s${NC}\n" "Go" "${ver}  (stable, ${CIPI_GO_ROOT})"
    apps=$(go_apps)
    if [[ -z "$apps" ]]; then
        printf "  %-14s ${CYAN}%s${NC}\n" "Apps" "-"
    else
        local a built
        while IFS= read -r a; do
            built=$(go_app_built_with "$a")
            printf "  %-14s ${CYAN}%-16s${NC} %s\n" "App" "$a" \
                "$([[ -n "$built" ]] && echo "running on Go ${built}$([[ "$built" != "$ver" ]] && echo "  (its own: go.mod asks for it, or the server's has changed since)")" || echo "not deployed yet")"
        done <<< "$apps"
    fi
    echo -e "  ${DIM}An app whose go.mod asks for a newer Go, or names a toolchain, is built with that one:${NC}"
    echo -e "  ${DIM}the go command downloads it into the app's own cache (cipi go clean <app> removes it).${NC}"
    _go_version_ge "$ver" "$GO_MIN_VERSION" \
        || warn "Laravel Go needs Go ${GO_MIN_VERSION} or later: cipi go update"
}

# Latest stable. The binaries of the apps are already built: nothing restarts,
# the next deploy of each app compiles with the new toolchain. The Go that was
# in use until now stays on disk until the update after this one — a build
# that is running finishes with it — and the ones before it are removed.
_go_update_cmd() {
    local before after rel ver file sum d
    go_is_installed || { go_install; return $?; }
    before=$(go_version)
    step "Go: looking up the latest stable release..."
    rel=$(_go_latest) || { error "Could not read the list of Go releases from ${CIPI_GO_DIST_URL}/?mode=json"; exit 1; }
    read -r ver file sum <<< "$rel"
    if [[ "$ver" == "go${before}" ]]; then
        success "Go ${before} is the latest stable"
        return 0
    fi
    _go_install_release "$ver" "$file" "$sum" || exit 1
    after=$(go_version)
    [[ -n "$after" ]] || { error "The updated Go does not run (${CIPI_GO_BIN}/go)"; exit 1; }
    for d in "${CIPI_GO_ROOT}"/go[0-9]*; do
        [[ -d "$d" && ! -L "$d" ]] || continue
        [[ "$d" == "${CIPI_GO_ROOT}/${ver}" || "$d" == "${CIPI_GO_ROOT}/go${before}" ]] && continue
        rm -rf "$d"
    done
    log_action "GO UPDATED: ${before} -> ${after}"
    success "Go ${before} → ${after}"
    echo "  Apps keep running the binary they have: each one is rebuilt by its next deploy."
}

_go_remove_cmd() {
    local apps
    apps=$(go_apps | paste -sd, -)
    [[ -z "$apps" ]] || { error "Go builds the app(s): ${apps} — delete them first"; exit 1; }
    [[ -d "$CIPI_GO_ROOT" ]] || { info "Go is not installed"; return 0; }
    # Only what Cipi put there: bin is the link it made, to a Go beside it.
    if [[ -e "$CIPI_GO_BIN" && ! -L "$CIPI_GO_BIN" ]]; then
        error "${CIPI_GO_ROOT} is not a Go that Cipi installed (its bin is not Cipi's link) — not removed"; exit 1
    fi
    rm -rf "$CIPI_GO_ROOT"
    log_action "GO REMOVED"
    success "Go removed"
}

# What a build keeps between deploys, in the app's home: the modules it
# downloaded (and a toolchain, when go.mod asked for one) and the build cache.
# Hundreds of megabytes, after a while, and nothing a deploy cannot make
# again — the next one downloads every module and compiles from the start.
_go_clean_cmd() {
    local app="${1:-}" d freed=0 kb
    [[ -n "$app" ]] || { error "Usage: cipi go clean <app>"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    go_app_is "$app" || { error "'${app}' is not a Laravel Go app"; exit 1; }
    d="/home/${app}/${GO_CACHE_DIR}"
    if [[ -d "$d" && ! -L "$d" ]]; then
        kb=$(du -sk "$d" 2>/dev/null | awk '{print $1}')
        [[ "$kb" =~ ^[0-9]+$ ]] && freed=$kb
        # As the app user: the directory is its own, inside its home. The go
        # command writes the module cache read-only: made writable first.
        (cd / && sudo -u "$app" /bin/sh -c 'chmod -R u+w -- "$1" 2>/dev/null; rm -rf -- "$1"' _ "$d") 2>/dev/null || true
    fi
    log_action "GO CLEAN: ${app}"
    success "Build cache of '${app}' removed ($(( freed / 1024 )) MB) — the next deploy downloads and compiles from the start"
}

# ── the app ───────────────────────────────────────────────────

# DATABASE_URL for the database Cipi made. Laravel Go picks the driver from
# the scheme, and tells MariaDB from MySQL by it. Passwords are [A-Za-z0-9].
go_database_url() {   # <mariadb|pgsql> <database> <user> <password>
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

# The engine of a new Laravel Go app's database when none is asked for
# (--engine): PostgreSQL where the server has it, the server's default where
# it has not. The driver is not chosen at run time: it is Go code of the app —
# Options.Drivers in bootstrap/app.go — and the skeleton Laravel publishes
# (laravel/go) lists postgres.Driver alone. On MariaDB or MySQL a deploy adds
# mysql.Driver to the build when the repository does not list it (go:driver:
# in the release's copy of bootstrap/app.go, the repository is not changed),
# and stops before the build, saying what to write, where it cannot.
go_default_engine() {
    if db_engine_is_installed pgsql 2>/dev/null; then echo pgsql; else db_get_default_engine; fi
}

# The driver of Laravel Go a DATABASE_URL needs: the package
# go.laravel.com/db/<driver>, whose Driver goes into Options.Drivers.
go_database_driver() {   # <url>
    case "$1" in
        postgres://*|postgresql://*) echo postgres ;;
        mysql://*|mariadb://*)       echo mysql ;;
        sqlite:*)                    echo sqlite ;;
        *) return 1 ;;
    esac
}

# shared/.env of a new app — linked into every release, read by the binary
# from the release it starts in. SERVER_HOST and SERVER_PORT are not here:
# they are the blue/green slot's, set by Cipi for each process.
go_env() {   # <app> <url host> <env label> <app key> [database url] [ssr: true|false] [ssr port]
    local app="$1" host="$2" label="$3" key="$4" url="${5:-}" ssr="${6:-false}" ssr_port="${7:-}" driver
    [[ "$ssr" == true ]] || ssr=false
    cat <<ENV
# ${app} — linked into every release as .env (Laravel Go)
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
        driver=$(go_database_driver "$url" 2>/dev/null || echo postgres)
        cat <<ENV
# The driver comes from the scheme and is Go code of the app: Options.Drivers
# in bootstrap/app.go lists ${driver}.Driver (go.laravel.com/db/${driver}).
# A deploy checks it before the build, and adds it to the build when the
# repository lists another one.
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
    if [[ "$ssr" == true && "$ssr_port" =~ ^[0-9]{4,5}$ ]]; then
        cat <<ENV
# Where Cipi runs this app's SSR server (node bootstrap/ssr/app.js).
INERTIA_SSR_URL=$(go_ssr_url "$ssr_port")
ENV
    fi
}

# Inertia's server-side rendering is a Node process beside the app
# (node bootstrap/ssr/app.js). The port it listens on is in the bundle the
# frontend build writes — Inertia's 13714, on every address of the server — and
# nothing the bundle reads at run time changes it. Laravel Go, though, can be
# told where its SSR server is (INERTIA_SSR_URL), so each app gets a port of
# its own on 127.0.0.1: Cipi starts the Node process with a preload
# (cipi-ssr-port.cjs) that makes it listen there, whatever the bundle says,
# and writes the address into the app's .env. Any number of Laravel Go apps of
# a server can have SSR on, and none of them takes the port a Laravel Rust
# app's needs (that framework has no setting for another address).
go_ssr_allocate_port() {
    _allocate_localhost_port "$GO_SSR_PORT_MIN" "$GO_SSR_PORT_MAX" '.[].go_ssr_port // empty'
}
go_ssr_url() { printf 'http://127.0.0.1:%s' "$1"; }
# The port of an app's SSR server: the one it has, or a new one, stored.
go_ssr_port_ensure() {   # <app> → port
    local app="$1" port
    port=$(app_get "$app" go_ssr_port 2>/dev/null || true)
    if [[ ! "$port" =~ ^[0-9]{4,5}$ ]]; then
        port=$(go_ssr_allocate_port) || return 1
        app_set_json "$app" go_ssr_port "$port"
    fi
    echo "$port"
}

# on|off|true|false|yes|no|1|0 → true|false, 1 on anything else.
go_bool() {
    case "${1,,}" in
        on|true|yes|1)  echo true ;;
        off|false|no|0) echo false ;;
        *) return 1 ;;
    esac
}

# The app user's crontab: Cipi's deploy trigger and, with the scheduler on,
# Laravel's one line — the binary of the release being served, started from
# it (that is where it reads .env).
go_crontab_write() {   # <app> <php version>
    local app="$1" php_ver="$2" home="/home/$1"
    {
        if [[ "$(app_get "$app" go_scheduler 2>/dev/null || true)" == "true" ]]; then
            echo "# Laravel Go scheduler"
            echo "* * * * * cd ${home}/current && ./${GO_START} schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")"
        fi
        echo "# Cipi deploy trigger (written by the webhook receiver)"
        echo "* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app} ${php_ver} webhook >/dev/null 2>&1"
    } | crontab -u "$app" -
}

# ~/.bashrc: go and the app's Node first on PATH, the two caches a deploy
# builds with — so that a `go build` in this shell does not download and
# compile everything a second time — and `laravel <command>` for the commands
# compiled into the binary: run from the release being served, where .env is,
# whatever directory the shell is in.
go_bashrc() {   # <app> <node major> <php version>
    local app="$1" node="$2" php_ver="$3" home="/home/$1"
    printf '%s\n' \
        "export PATH=\"${CIPI_GO_BIN}:/opt/cipi/node/${node}/bin:/usr/local/bin:\$PATH\"" \
        "export GOMODCACHE=\"${home}/${GO_CACHE_DIR}/mod\" GOCACHE=\"${home}/${GO_CACHE_DIR}/build\"" \
        "alias ll='ls -al'" \
        "laravel() { ( cd \"${home}/current\" && ./${GO_START} \"\$@\" ); }" \
        "alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'" \
        "PS1='\\[\\033[0;32m\\]\\u\\[\\033[0m\\]@\\h:\\[\\033[0;34m\\]\\w\\[\\033[0m\\]\\\$ '"
}
