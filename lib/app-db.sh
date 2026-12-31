#!/bin/bash
#############################################
# Cipi — An app's database that is not one of this server's
#
# `cipi app create` makes a database on this server's MariaDB or PostgreSQL.
# On a server without one (installed with DATABASE=none, or after `cipi db
# uninstall … --remove`) it wrote a Laravel app's .env as if it had: 127.0.0.1
# and a login nobody had made. The first deploy stopped at the migrations, and
# the other types were refused unless --no-db. An app now has one of these:
#
#   external   a database elsewhere — managed, on RDS, on another server. Its
#              address and login are asked at a terminal, or given:
#              --db-host= --db-port= --db-name= --db-user= --db-password=
#              (or --db-password-stdin) --engine=mariadb|pgsql --db-ssl-ca=.
#              Cipi connects to it before it makes anything (--db-no-check).
#   sqlite     a file of the app in ~/shared, so that every release has it
#              (--sqlite). What an app gets where there is no database server
#              and nobody to ask.
#
# Both work on any server; nothing asks about them where there is a database
# server. In apps.json: "db_at": "sqlite" or "external". Without it the app's
# database is this server's, as it always was. It says what was made with the
# app — nothing here, to be dropped or dumped. Where the app's data is now, the
# .env says (app_db_json): it can be changed at any time with `cipi app env`.
#############################################

# The app was made without a database on this server.
app_db_elsewhere() {   # <app>
    [[ -n "$(app_get "$1" db_at 2>/dev/null || true)" ]]
}

# ── cipi app create: the flags, the questions ────────────────

# --sqlite and --db-host=…: APPDB_AT is sqlite, external, or empty when none
# was given. Called for every type: the ones Cipi writes no .env for refuse them.
app_db_flags() {   # <laravel|wordpress|symfony|rust|go|files, or empty>
    local kind="$1" v given=""
    APPDB_KIND="$kind" APPDB_AT="" APPDB_ENGINE="" APPDB_HOST="" APPDB_PORT="" APPDB_NAME="" APPDB_USER="" APPDB_PASS="" APPDB_CA=""
    APPDB_HAS_PASS=false APPDB_CHECK=true APPDB_SERVER="" APPDB_TABLES=""
    # What runs on MySQL and MariaDB alone, by name: WordPress, and the entries
    # of the marketplace that say so.
    APPDB_MYSQL="${MP_DB_ONLY:-}"; [[ "$kind" != "wordpress" ]] || APPDB_MYSQL="WordPress"
    for v in db_port db_name db_user db_password db_password_stdin db_ssl_ca db_no_check; do
        v="ARG_${v}"; [[ -n "${!v+x}" ]] && given="--${v#ARG_}"
    done
    given="${given//_/-}"
    if [[ -z "$kind" && ( "${ARG_sqlite:-}" == "true" || -n "${ARG_db_host+x}" || -n "$given" ) ]]; then
        error "--sqlite and --db-host are for the apps whose .env Cipi writes: Laravel, WordPress, Symfony, Laravel Rust and Laravel Go"
        echo "  A custom or a Node app reads its database's address from its own files."
        return 1
    fi
    if [[ "${ARG_sqlite:-}" == "true" ]]; then
        [[ -z "${ARG_db_host+x}" && -z "$given" ]] || { error "--sqlite and --db-host exclude each other"; return 1; }
        [[ -z "$APPDB_MYSQL" ]] || { error "${APPDB_MYSQL} runs on MySQL or MariaDB, not on SQLite: --db-host= for one elsewhere"; return 1; }
        APPDB_AT="sqlite"
    elif [[ -n "${ARG_db_host+x}" ]]; then
        APPDB_AT="external"
        app_db_from_flags || return 1
    elif [[ -n "$given" ]]; then
        error "${given} goes with --db-host=: the address of the database elsewhere"
        return 1
    fi
    if [[ -n "$APPDB_AT" ]]; then
        if [[ -n "${ARG_db+x}" ]]; then
            error "--db makes a database on this server$([[ "$APPDB_AT" == external ]] && echo ": the name of the one elsewhere is --db-name=")"
            return 1
        fi
        [[ "$kind" == "laravel" || "${ARG_no_db:-}" != "true" ]] || { error "--no-db and $([[ "$APPDB_AT" == sqlite ]] && echo --sqlite || echo --db-host) exclude each other"; return 1; }
    fi
    return 0
}

app_db_from_flags() {
    APPDB_HOST="${ARG_db_host:-}"; [[ "$APPDB_HOST" != "true" ]] || APPDB_HOST=""
    APPDB_PORT="${ARG_db_port:-}"; APPDB_NAME="${ARG_db_name:-}"; APPDB_USER="${ARG_db_user:-}"
    APPDB_CA="${ARG_db_ssl_ca:-}"
    [[ "${ARG_db_no_check:-}" != "true" ]] || APPDB_CHECK=false
    if [[ -n "${ARG_db_password_stdin+x}" ]]; then
        # Not on the command line: every local user can read that in the process list.
        [[ -z "${ARG_db_password+x}" ]] || { error "--db-password= and --db-password-stdin exclude each other"; return 1; }
        IFS= read -r APPDB_PASS || true
        APPDB_PASS="${APPDB_PASS%$'\r'}"; APPDB_HAS_PASS=true
        [[ -n "$APPDB_PASS" ]] || { error "--db-password-stdin: nothing on standard input"; return 1; }
    elif [[ -n "${ARG_db_password+x}" ]]; then
        APPDB_PASS="$ARG_db_password"; APPDB_HAS_PASS=true
        [[ "$APPDB_PASS" != "true" ]] || { error "--db-password needs a value, or --db-password-stdin"; return 1; }
    fi
    # The address as providers show it: host:port.
    if [[ -z "$APPDB_PORT" && "$APPDB_HOST" =~ ^([^:]+):([0-9]+)$ ]]; then
        APPDB_HOST="${BASH_REMATCH[1]}"; APPDB_PORT="${BASH_REMATCH[2]}"
    fi
    APPDB_ENGINE="${ARG_engine:-}"; [[ "$APPDB_ENGINE" != "true" ]] || APPDB_ENGINE=""
    if [[ -n "$APPDB_ENGINE" ]]; then
        APPDB_ENGINE=$(db_normalize_engine "$APPDB_ENGINE") || { error "Invalid engine. Use: mariadb (MySQL too) or pgsql"; return 1; }
    elif [[ "$APPDB_PORT" == "5432" ]]; then
        APPDB_ENGINE="pgsql"
    elif [[ -n "$APPDB_HOST" ]]; then
        APPDB_ENGINE="mariadb"
    fi
    return 0
}

# No database server here and nothing said about it. At a terminal: which one.
# Without: SQLite — an app that works, where 127.0.0.1 could not. WordPress has
# no such way out, and is told what to give.
app_db_ask() {
    if [[ ! -t 0 ]]; then
        if [[ -n "$APPDB_MYSQL" ]]; then
            error "No database server on this machine, and ${APPDB_MYSQL} needs MySQL or MariaDB."
            echo "  One elsewhere: --db-host= --db-name= --db-user= --db-password=   ·   later, in its .env: --no-db   ·   one here: cipi db install mariadb"
            return 1
        fi
        APPDB_AT="sqlite"
        return 0
    fi
    local -a opts=("external|A database elsewhere: a managed one, RDS, another server — Cipi asks for its address and login")
    [[ -n "$APPDB_MYSQL" ]] || opts+=("sqlite|SQLite: a file of the app, in ~/shared, kept across deploys")
    [[ "$APPDB_KIND" == "laravel" ]]   || opts+=("none|None for now: you set it later (cipi app env)")
    echo -e "  There is no database server on this machine ${DIM}(one here: cipi db install mariadb|pgsql)${NC}"
    read_choice "Database" "external" APPDB_AT "${opts[@]}"
    if [[ "$APPDB_AT" == "none" ]]; then APPDB_AT=""; ARG_no_db="true"; fi
    return 0
}

app_db_ask_login() {   # <app>
    local app="$1" port
    if [[ -n "$APPDB_MYSQL" ]]; then
        APPDB_ENGINE="mariadb"
    elif [[ -z "$APPDB_ENGINE" || "${APPDB_ASKED:-false}" == true ]]; then
        local def="${APPDB_ENGINE:-mariadb}"
        # Laravel's skeletons for these two build PostgreSQL's driver.
        [[ -z "$APPDB_ENGINE" && ( "$APPDB_KIND" == "rust" || "$APPDB_KIND" == "go" ) ]] && def="pgsql"
        read_choice "It runs" "$def" APPDB_ENGINE "mariadb|MySQL or MariaDB" "pgsql|PostgreSQL"
    fi
    port="$APPDB_PORT"; [[ -n "$port" ]] || port=$([[ "$APPDB_ENGINE" == pgsql ]] && echo 5432 || echo 3306)
    if [[ -z "$APPDB_HOST" || "${APPDB_ASKED:-false}" == true ]]; then
        read_input "Host" "$APPDB_HOST" APPDB_HOST
        if [[ "$APPDB_HOST" =~ ^([^:]+):([0-9]+)$ ]]; then APPDB_HOST="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"; fi
        read_input "Port" "$port" APPDB_PORT
    fi
    [[ -n "$APPDB_NAME" && "${APPDB_ASKED:-false}" != true ]] || read_input "Database" "${APPDB_NAME:-$app}" APPDB_NAME
    [[ -n "$APPDB_USER" && "${APPDB_ASKED:-false}" != true ]] || read_input "User" "${APPDB_USER:-$APPDB_NAME}" APPDB_USER
    if [[ "$APPDB_HAS_PASS" != true || "${APPDB_ASKED:-false}" == true ]]; then
        # The prompt is read's own: it turns the echo off first, so a password
        # pasted the moment it appears is not on the screen.
        IFS= read -r -s -p "$(echo -e "${CYAN}Password${NC} (not shown): ")" APPDB_PASS || true
        echo ""; APPDB_HAS_PASS=true
    fi
    APPDB_ASKED=true
}

# What was given or typed is put in an .env, in a URL, in a connection: said to
# be wrong here, before the app exists.
app_db_validate() {
    [[ "$APPDB_HOST" != *"://"* ]] || { error "The host alone, not a URL: db.example.com"; return 1; }
    [[ "$APPDB_HOST" =~ ^[A-Za-z0-9_]([A-Za-z0-9._-]{0,251}[A-Za-z0-9])?$ ]] || { error "Invalid database host '${APPDB_HOST}': a name or an IPv4 address"; return 1; }
    [[ "$APPDB_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$APPDB_PORT >= 1 && 10#$APPDB_PORT <= 65535 )) || { error "Invalid database port '${APPDB_PORT}'"; return 1; }
    [[ "$APPDB_NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_\$.-]{0,63}$ ]] || { error "Invalid database name '${APPDB_NAME}'"; return 1; }
    [[ ${#APPDB_USER} -le 128 && "$APPDB_USER" =~ ^[^[:space:][:cntrl:]\'\"\\\`\#]+$ ]] || { error "Invalid database user '${APPDB_USER}'"; return 1; }
    [[ ${#APPDB_PASS} -le 256 && ! "$APPDB_PASS" =~ [[:cntrl:]] ]] || { error "Invalid database password: 256 characters at most, on one line"; return 1; }
    if [[ -n "$APPDB_MYSQL" && "$APPDB_ENGINE" != "mariadb" ]]; then
        error "${APPDB_MYSQL} runs on MySQL or MariaDB only — --engine=mariadb, or leave it out"; return 1
    fi
    if [[ "$APPDB_KIND" == "wordpress" && "$APPDB_PASS" == *"'"* && "$APPDB_PASS" == *'"'* ]]; then
        error "A password with both ' and \" cannot be written in WordPress's .env: give the user another one"; return 1
    fi
    if [[ -n "$APPDB_CA" ]]; then
        [[ "$APPDB_KIND" == "laravel" && "$APPDB_ENGINE" == "mariadb" ]] || { error "--db-ssl-ca is for Laravel apps on MySQL or MariaDB (MYSQL_ATTR_SSL_CA)"; return 1; }
        [[ "$APPDB_CA" =~ ^/[A-Za-z0-9._/-]+$ && "$APPDB_CA" != *..* && -f "$APPDB_CA" ]] || { error "--db-ssl-ca: no such file '${APPDB_CA}' — the server's own list is /etc/ssl/certs/ca-certificates.crt"; return 1; }
        (( 8#$(stat -L -c '%a' "$APPDB_CA") & 4 )) || { error "--db-ssl-ca: the app's user cannot read ${APPDB_CA} (chmod 644)"; return 1; }
    fi
    return 0
}

# Everything known and tried, before the app's user is made: 1 stops the create.
app_db_ready() {   # <app> <php version>
    local app="$1" php="$2" next
    [[ "$APPDB_AT" == "external" ]] || return 0
    APPDB_ASKED=false
    if [[ -t 0 ]]; then
        [[ -n "$APPDB_HOST" && -n "$APPDB_NAME" && -n "$APPDB_USER" && "$APPDB_HAS_PASS" == true ]] || app_db_ask_login "$app"
    else
        [[ -n "$APPDB_HOST" ]] || { error "--db-host needs a value: the address of the database"; return 1; }
        [[ "$APPDB_HAS_PASS" == true ]] || { error "The database at ${APPDB_HOST} needs a password: --db-password-stdin, or --db-password="; return 1; }
    fi
    while true; do
        [[ -n "$APPDB_PORT" ]] || APPDB_PORT=$([[ "$APPDB_ENGINE" == pgsql ]] && echo 5432 || echo 3306)
        [[ -n "$APPDB_NAME" ]] || APPDB_NAME="$app"
        [[ -n "$APPDB_USER" ]] || APPDB_USER="$APPDB_NAME"
        if app_db_validate; then
            [[ "$APPDB_CHECK" == true ]] || { info "The database is not checked (--db-no-check)"; return 0; }
            app_db_check "$php" && return 0
            [[ -t 0 ]] || { echo "  Nothing was created. To create the app anyway: --db-no-check"; return 1; }
            read_choice "What now" "again" next "again|Give its address and login again" "anyway|Create the app with these: they are in its .env" "stop|Stop here, nothing was created"
            case "$next" in anyway) return 0 ;; stop) return 1 ;; esac
        elif [[ ! -t 0 ]]; then
            return 1
        fi
        APPDB_ASKED=true
        app_db_ask_login "$app"
    done
}

# ── The connection, tried ────────────────────────────────────

# With PHP's own drivers: they are on every server and connect as the app will,
# where psql is not there without PostgreSQL. The login goes in on standard
# input. Prints "OK", the server's version and the tables found; "ERR" and the
# reason; or "SKIP" when this PHP has no driver to try with.
_app_db_probe() {   # <php version>
    local bin="/usr/bin/php${1}"
    [[ -z "${APPDB_PHP:-}" ]] || bin="$APPDB_PHP"
    command -v "$bin" >/dev/null 2>&1 || { printf 'SKIP\tno PHP %s\n' "$1"; return 0; }
    # shellcheck disable=SC2016
    printf '%s\0' "$APPDB_ENGINE" "$APPDB_HOST" "$APPDB_PORT" "$APPDB_NAME" "$APPDB_USER" "$APPDB_PASS" "$APPDB_CA" \
        | _cipi_run_timed 25 "$bin" -d display_errors=0 -d log_errors=0 -r '
            error_reporting(0);
            [$engine, $host, $port, $name, $user, $pass, $ca] = explode("\0", stream_get_contents(STDIN));
            $pg = $engine === "pgsql";
            if (!class_exists("PDO") || !in_array($pg ? "pgsql" : "mysql", PDO::getAvailableDrivers(), true)) { echo "SKIP\tno driver\n"; exit; }
            $opt = [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_TIMEOUT => 8];
            if (!$pg && $ca !== "") { $opt[defined("Pdo\\Mysql::ATTR_SSL_CA") ? constant("Pdo\\Mysql::ATTR_SSL_CA") : constant("PDO::MYSQL_ATTR_SSL_CA")] = $ca; }
            $dsn = $pg ? "pgsql:host=$host;port=$port;dbname=\x27$name\x27;connect_timeout=8" : "mysql:host=$host;port=$port;dbname=$name;charset=utf8mb4";
            try {
                $db = new PDO($dsn, $user, $pass, $opt);
                $v = (string) $db->query($pg ? "SHOW server_version" : "SELECT VERSION()")->fetchColumn();
                $t = (int) $db->query("SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = " . ($pg ? "current_schema()" : "DATABASE()"))->fetchColumn();
                echo "OK\t", preg_replace("/\s+/", " ", $v), "\t", $t, "\n";
            } catch (Throwable $e) {
                echo "ERR\t", substr(trim(preg_replace("/\s+/", " ", $e->getMessage())), 0, 300), "\n";
            }' 2>/dev/null || printf 'ERR\tno answer in 25 s\n'
}

app_db_check() {   # <php version>
    local out state a b why ip
    step "Connecting to ${APPDB_HOST}:${APPDB_PORT}..."
    out=$(_app_db_probe "$1") || true
    out="${out%%$'\n'*}"
    IFS=$'\t' read -r state a b <<< "$out"
    case "$state" in
        OK)
            APPDB_SERVER="$a"; APPDB_TABLES="${b:-0}"
            success "$(app_db_server_label) — database '${APPDB_NAME}', $([[ "$APPDB_TABLES" == 0 ]] && echo "empty" || echo "${APPDB_TABLES} table(s) in it already")"
            return 0 ;;
        SKIP)
            warn "The database could not be tried from here (${a}) — going on with what was given"
            return 0 ;;
    esac
    why="${a:-no answer}"; why="${why#SQLSTATE\[*\] }"
    error "Could not connect to '${APPDB_NAME}' on ${APPDB_HOST}:${APPDB_PORT} as '${APPDB_USER}': ${why}"
    ip=$(server_ip 2>/dev/null || true); ip="${ip:-this server}"
    case "${why,,}" in
        *"access denied"*|*"authentication failed"*|*"no pg_hba.conf"*)
            echo "  The user, the password, or where the user may connect from: ${ip} has to be allowed." ;;
        *"unknown database"*|*"does not exist"*)
            echo "  Create it on that server first: Cipi makes databases on its own server only." ;;
        *"insecure transport"*|*ssl*|*tls*)
            case "$APPDB_KIND" in
                laravel)   echo "  That server wants an encrypted connection: --db-ssl-ca=<its CA certificate>, or /etc/ssl/certs/ca-certificates.crt for a public one." ;;
                wordpress) echo "  That server wants an encrypted connection: --db-no-check, then define('MYSQL_CLIENT_FLAGS', MYSQLI_CLIENT_SSL); in ~/shared/wp-config.php (Bedrock, Radicle: config/application.php)." ;;
                *)         echo "  That server wants an encrypted connection: --db-no-check, then set it in the app." ;;
            esac ;;
        *"timed out"*|*refused*|*"no route"*|*unreachable*|*"no answer"*)
            echo "  Its firewall or allowed addresses must let ${ip} in, on port ${APPDB_PORT}." ;;
        *"name or service"*|*"getaddrinfo"*|*"could not translate"*|*"name resolution"*)
            echo "  This server cannot find that name." ;;
    esac
    return 1
}

# "MariaDB 11.4.5", "MySQL 8.4.3", "PostgreSQL 17" — from what the server said.
app_db_server_label() {
    local v; v=$(grep -oE '[0-9]+(\.[0-9]+)*' <<< "${APPDB_SERVER#5.5.5-}" | head -n 1 || true)
    if [[ "$APPDB_ENGINE" == "pgsql" ]]; then echo "PostgreSQL${v:+ ${v}}"
    elif [[ -z "$APPDB_SERVER" ]]; then echo "MySQL/MariaDB"
    elif [[ "${APPDB_SERVER,,}" == *mariadb* ]]; then echo "MariaDB${v:+ ${v}}"
    else echo "MySQL${v:+ ${v}}"; fi
}

# ── What goes in the .env ────────────────────────────────────

# A value as an .env takes it: bare when nothing in it means something there.
# Laravel's reader (and Bedrock's) knows \" inside double quotes; WordPress's
# wp-config.php takes what is between the quotes as it is.
app_db_env_value() {   # <value>
    local v="$1"
    if [[ "$v" =~ ^[A-Za-z0-9._~@%+=:,/!^*?-]*$ ]]; then printf '%s' "$v"
    elif [[ "$v" != *"'"* ]]; then printf "'%s'" "$v"
    elif [[ "$APPDB_KIND" == "wordpress" ]]; then printf '"%s"' "$v"
    else
        v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//\$/\\\$}"
        printf '"%s"' "$v"
    fi
}

_app_db_urlenc() { printf '%s' "$1" | jq -sRr '@uri'; }

# Where the SQLite file is. storage/ is shared by a Laravel, a Laravel Rust and
# a Laravel Go app; Symfony shares no folder of the kind, and gets one of its own.
app_db_sqlite_path() {   # <app> <kind>
    if [[ "$2" == "symfony" ]]; then echo "/home/${1}/shared/data/database.sqlite"; else echo "/home/${1}/shared/storage/database.sqlite"; fi
}

# Made here and empty, as the app's user: a release never starts without it.
app_db_sqlite_make() {   # <app> <kind>
    local file; file=$(app_db_sqlite_path "$1" "$2")
    app_mkdir "$1" "$(dirname "$file")" || return 1
    app_sh "$1" 'umask 027; [[ -e "$1" ]] || : > "$1"; chmod 640 "$1"' "$file" < /dev/null
}

# The DB_* lines of a Laravel app.
app_db_laravel_env() {   # <app>
    if [[ "$APPDB_AT" == "sqlite" ]]; then
        cat <<ENV
DB_CONNECTION=sqlite
DB_DATABASE=$(app_db_sqlite_path "$1" laravel)
ENV
        return 0
    fi
    cat <<ENV
DB_CONNECTION=$(db_engine_laravel_connection "$APPDB_ENGINE")
DB_HOST=${APPDB_HOST}
DB_PORT=${APPDB_PORT}
DB_DATABASE=${APPDB_NAME}
DB_USERNAME=$(app_db_env_value "$APPDB_USER")
DB_PASSWORD=$(app_db_env_value "$APPDB_PASS")
ENV
    [[ -z "$APPDB_CA" ]] || echo "MYSQL_ATTR_SSL_CA=${APPDB_CA}"
}

# The cache of a Laravel app on a server without a database server.
app_db_cache_env() {   # <app>
    printf 'CACHE_STORE=redis\nCACHE_PREFIX=%s-cache-\n' "$1"
}

# The DATABASE_URL of a Symfony, a Laravel Rust or a Laravel Go app.
app_db_url() {   # <app>
    local scheme url q="" v
    if [[ "$APPDB_AT" == "sqlite" ]]; then
        case "$APPDB_KIND" in
            rust)    echo "sqlite://storage/database.sqlite?mode=rwc" ;;
            go)      echo "sqlite:storage/database.sqlite" ;;
            symfony) echo "sqlite:///$(app_db_sqlite_path "$1" symfony)" ;;
        esac
        return 0
    fi
    scheme="mysql"
    [[ "$APPDB_ENGINE" == "pgsql" ]] && { [[ "$APPDB_KIND" == "symfony" ]] && scheme="postgresql" || scheme="postgres"; }
    url="${scheme}://$(_app_db_urlenc "$APPDB_USER"):$(_app_db_urlenc "$APPDB_PASS")@${APPDB_HOST}:${APPDB_PORT}/$(_app_db_urlenc "$APPDB_NAME")"
    if [[ "$APPDB_KIND" == "symfony" ]]; then
        # Doctrine's recipe reads %env(resolve:DATABASE_URL)%, where a % is written twice.
        url="${url//%/%%}"
        v=$(grep -oE '[0-9]+(\.[0-9]+)*' <<< "${APPDB_SERVER#5.5.5-}" | head -n 1 || true)
        if [[ -n "$v" ]]; then
            if [[ "$APPDB_ENGINE" == "pgsql" ]]; then q="serverVersion=${v%%.*}&"
            elif [[ "${APPDB_SERVER,,}" == *mariadb* ]]; then q="serverVersion=${v}-MariaDB&"
            else q="serverVersion=${v}&"; fi
        fi
        url+="?${q}charset=$([[ "$APPDB_ENGINE" == pgsql ]] && echo utf8 || echo utf8mb4)"
    fi
    printf '%s\n' "$url"
}

# One line for the summary of cipi app create.
app_db_summary() {   # <app>
    if [[ "$APPDB_AT" == "sqlite" ]]; then
        echo -e "  ${BOLD}Database${NC}    ${CYAN}SQLite${NC}  ${DIM}(~/shared/$(app_db_sqlite_path "$1" "$APPDB_KIND" | cut -d/ -f5-), kept across deploys)${NC}"
        echo -e "              ${DIM}one elsewhere, later: cipi app env ${1}$([[ "$APPDB_KIND" == laravel ]] && echo " (DB_*)" || echo " (DATABASE_URL)")${NC}"
    else
        echo -e "  ${BOLD}Database${NC}    ${CYAN}${APPDB_NAME}${NC} ${DIM}on${NC} ${CYAN}${APPDB_HOST}:${APPDB_PORT}${NC}  ${DIM}($(app_db_server_label), user ${APPDB_USER})${NC}"
        echo -e "              ${DIM}not on this server: its backups are made where it is${NC}"
    fi
}

# ── An app that is there: where its data is ──────────────────

_app_db_env_get() {   # <env text> <key>: its value, unquoted
    local v
    v=$(grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?${2}[[:space:]]*=" <<< "$1" || true)
    v="${v#*=}"; v="${v%$'\r'}"; v="${v#"${v%%[![:space:]]*}"}"
    case "${v:0:1}" in
        '"'|"'") local q="${v:0:1}"; v="${v:1}"; v="${v%%"$q"*}" ;;
        *) v="${v%%[[:space:]]#*}"; v="${v%"${v##*[![:space:]]}"}" ;;
    esac
    printf '%s' "$v"
}

# What the .env of an app says about its database, without its login:
# {at: sqlite|external|local|none, engine, host, port, name, file}.
app_db_json() {   # <app>
    local app="$1" kind text at="none" engine="" host="" port="" name="" file="" url="" rest
    kind=$(shared_kind_of_app "$app")
    text=$(app_read "$app" "/home/${app}/shared/.env" 2>/dev/null || true)
    case "$kind" in
        laravel)
            url=$(_app_db_env_get "$text" DB_URL)
            if [[ -n "$url" ]]; then :
            elif [[ "$(_app_db_env_get "$text" DB_CONNECTION)" == "sqlite" ]]; then
                engine="sqlite"; file=$(_app_db_env_get "$text" DB_DATABASE); [[ -n "$file" ]] || file="database/database.sqlite"
            elif [[ -n "$(_app_db_env_get "$text" DB_CONNECTION)" ]]; then
                engine=$(_app_db_env_get "$text" DB_CONNECTION); host=$(_app_db_env_get "$text" DB_HOST)
                port=$(_app_db_env_get "$text" DB_PORT); name=$(_app_db_env_get "$text" DB_DATABASE)
            fi ;;
        wordpress)
            engine="mysql"; host=$(_app_db_env_get "$text" DB_HOST); name=$(_app_db_env_get "$text" DB_NAME)
            if [[ "$host" =~ ^([^:]+):([0-9]+)$ ]]; then host="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"; fi
            [[ -n "$name" ]] || { engine=""; host=""; port=""; } ;;
        symfony|rust|go) url=$(_app_db_env_get "$text" DATABASE_URL) ;;
    esac
    if [[ "${url,,}" =~ ^sqlite3?: ]]; then
        engine="sqlite"; file="${url#*:}"; file="${file%%[?#]*}"
        file="${file//%kernel.project_dir%//home/${app}/current}"
        [[ "$file" != //* ]] || file="${file#//}"
        while [[ "$file" == *//* ]]; do file="${file//\/\//\/}"; done
    elif [[ "$url" == *"://"* ]]; then
        engine="${url%%://*}"; rest="${url#*://}"; rest="${rest##*@}"
        host="${rest%%[:/?]*}"; name="${rest#*/}"; name="${name%%\?*}"
        [[ "$rest" != *:* ]] || { port="${rest#*:}"; port="${port%%/*}"; }
    fi
    case "${engine,,}" in
        postgres|postgresql|pgsql) engine="pgsql" ;;
        mysql|mariadb) engine="mariadb" ;;
    esac
    if [[ "$engine" == "sqlite" ]]; then
        at="sqlite"
        # storage/ of a release is the shared one, there before the first release.
        case "$file" in
            /*) ;;
            storage/*|./storage/*) file="/home/${app}/shared/${file#./}" ;;
            *) file="/home/${app}/current/${file#./}" ;;
        esac
    elif [[ -n "$engine" ]]; then
        case "${host,,}" in ""|127.0.0.1|localhost|::1) at="local" ;; *) at="external" ;; esac
    fi
    jq -cn --arg at "$at" --arg e "$engine" --arg h "$host" --arg p "$port" --arg n "$name" --arg f "$file" \
        '{at: $at, engine: $e, host: $h, port: $p, name: $n, file: $f} | map_values(if . == "" then null else . end)'
}

# Written down again when the .env changed (cipi app env), and once for the
# apps a server without a database server had before 6.3.0. An app that was
# made with a database here keeps it as its own, wherever its .env points.
app_db_mark() {   # <app>
    local app="$1" at cur
    cur=$(app_get "$app" db_at)
    at=$(app_db_json "$app" | jq -r .at)
    [[ ( "$at" == "sqlite" || "$at" == "external" ) && "$at" != "$cur" ]] || return 0
    if [[ -z "$cur" ]]; then
        # shellcheck source=/dev/null
        declare -f db_engine_is_installed >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
        if db_engine_is_installed mariadb || db_engine_is_installed pgsql; then return 0; fi
        vault_read apps.json | jq -e --arg a "$app" '.[$a] | ((.databases // []) | length) == 0 and (.aws.database // null) == null' >/dev/null || return 0
        case "$(shared_kind_of_app "$app")" in laravel|wordpress|symfony|rust|go) ;; *) return 0 ;; esac
    fi
    app_set "$app" db_at "$at"
}

# A Laravel app whose .env is as `cipi app create` wrote it on a server without
# a database server, before 6.3.0: 127.0.0.1, and a login that was never made.
app_db_never_there() {   # <app>
    [[ "$(shared_kind_of_app "$1")" == "laravel" && -z "$(app_get "$1" db_at)" ]] || return 1
    app_db_json "$1" | jq -e --arg a "$1" '.at == "local" and .host == "127.0.0.1" and .name == $a and (.port == "3306" or .port == "5432")' >/dev/null
}

# Its .env as a new app's on SQLite, and the file. The cache too, when it is
# where Cipi put it and the app has a Redis to go to.
app_db_to_sqlite() {   # <app>
    local app="$1" env="/home/${1}/shared/.env" file text cache=""
    file=$(app_db_sqlite_path "$app" laravel)
    app_db_sqlite_make "$app" laravel || return 1
    text=$(app_read "$app" "$env" && printf x) || return 1
    if [[ -n "$(_app_db_env_get "$text" REDIS_HOST)" && -n "$(_app_db_env_get "$text" REDIS_PASSWORD)" && -z "$(_app_db_env_get "$text" CACHE_PREFIX)" ]]; then
        cache=$(app_db_cache_env "$app")
    fi
    printf '%s' "${text%x}" | cache="$cache" awk -v f="$file" '
        /^CACHE_STORE=database$/ && ENVIRON["cache"] != "" { print ENVIRON["cache"]; next }
        /^DB_CONNECTION=/ { print "DB_CONNECTION=sqlite"; next }
        /^DB_DATABASE=/   { print "DB_DATABASE=" f; next }
        /^DB_(HOST|PORT|USERNAME|PASSWORD)=/ { next }
        { print }' | app_write "$app" "$env" 640 || return 1
    app_set "$app" db_at sqlite
}

# The same in words: "SQLite (~/shared/storage/database.sqlite)".
app_db_words() {   # <app>
    app_db_json "$1" | jq -r --arg a "$1" '
        ({mariadb: "MySQL/MariaDB", pgsql: "PostgreSQL"}[.engine // ""] // .engine // "") as $e
        | if .at == "sqlite" then "SQLite (\(.file | ltrimstr("/home/\($a)/") | "~/" + .))"
          elif .at == "none" then "none set (cipi app env \($a))"
          else "\($e) — \(.name // "?") on \(.host // "127.0.0.1")\(if .port then ":" + .port else "" end)" end'
}

# ── The SQLite file of an app, copied ────────────────────────
# A copy made by SQLite itself (.backup): whole while the app writes to it, where
# a cp or a tar is not. The file and not its text (.dump): the text is read back
# by sqlite3's client, whose own commands (.shell) can be written in it — one
# app's data would then run as another's user, in a clone. Read and written as
# the app's user, whose file it is.

app_db_sqlite_file() {   # <app>: the file, when it is there and in the app's home
    local f; f=$(app_db_json "$1" | jq -r 'select(.at == "sqlite") | .file // empty')
    [[ "$f" == "/home/${1}/"* && "$f" != *..* ]] || return 1
    app_as "$1" test -f "$f" < /dev/null || return 1
    printf '%s\n' "$f"
}

app_db_sqlite_dump() {   # <app> <file.sqlite.gz>
    local file rc; file=$(app_db_sqlite_file "$1") || return 1
    # shellcheck disable=SC2016
    ( set -o pipefail; app_sh "$1" '
        umask 077; copy=$(mktemp -d "$(dirname "$1")/.cipi-copy.XXXXXX") || exit 1
        trap "rm -rf \"\$copy\"" EXIT
        cd "$copy" && { [[ -s "$1" ]] || exit 0; } \
            && sqlite3 -init /dev/null -cmd ".timeout 30000" "$1" ".backup copy" >/dev/null 2>&1 && [[ -s copy ]] && cat copy' "$file" < /dev/null \
        | gzip > "$2" ); rc=$?
    (( rc == 0 )) || rm -f "$2"
    return $rc
}

app_db_sqlite_restore() {   # <app> <file.sqlite.gz, or not compressed> [the user who reads it]
    local app="$1" copy="$2" reader="${3:-}" file rc=0
    file=$(app_db_json "$app" | jq -r 'select(.at == "sqlite") | .file // empty')
    [[ "$file" == "/home/${app}/"* && "$file" != *..* ]] || return 1
    local -a as=() cat=(cat --)
    [[ -z "$reader" ]] || as=(app_as "$reader")
    [[ "$copy" != *.gz ]] || cat=(gzip -dc --)
    # Beside it first, and checked: a copy cut short, or something that is not a
    # SQLite database, leaves the old one there.
    # shellcheck disable=SC2016
    ( set -o pipefail; "${as[@]+"${as[@]}"}" "${cat[@]}" "$copy" 2>/dev/null < /dev/null \
        | app_sh "$app" 'umask 027; mkdir -p "$(dirname "$1")" && rm -f "$1" && cat > "$1"' "${file}.cipi-new" ) || rc=1
    # shellcheck disable=SC2016
    app_sh "$app" '
        new="$1.cipi-new"; ok=no
        if [[ "$2" == 0 && -s "$new" ]]; then
            [[ "$(head -c 15 "$new")" == "SQLite format 3" && "$(sqlite3 -init /dev/null "$new" "PRAGMA quick_check" 2>/dev/null)" == ok ]] && ok=yes
        elif [[ "$2" == 0 && ! -s "$1" ]]; then ok=yes   # nothing, where there is nothing
        fi
        if [[ "$ok" != yes ]]; then rm -f "$new"; exit 1; fi
        # What is left of the old one beside it (WAL) would be read into the new.
        chmod 640 "$new" && rm -f "$1-wal" "$1-shm" "$1-journal" "$new-wal" "$new-shm" && mv -f "$new" "$1"' "$file" "$rc" < /dev/null
}

# The apps whose data is a SQLite file, for cipi backup: one per line.
app_db_sqlite_apps() {
    local a
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        app_db_sqlite_file "$a" >/dev/null && echo "$a"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.db_at // "") != "") | .key' 2>/dev/null || true)
    return 0
}
