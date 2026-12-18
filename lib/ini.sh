#!/bin/bash
#############################################
# Cipi — PHP configuration (php.ini)
#
# PHP reads its settings from four places, and which one wins is rarely
# obvious. Cipi manages two of them and this command is the only thing you
# need to touch:
#
#   /etc/php/<ver>/{fpm,cli}/php.ini            stock package defaults, untouched
#   /etc/php/<ver>/{fpm,cli}/conf.d/99-cipi.ini Cipi's server-wide values  ← `cipi ini set`
#   /etc/php/<ver>/fpm/pool.d/<app>.conf        per-app overrides          ← `cipi ini set --app=`
#
# A server-wide change is written to both the FPM and the CLI SAPI, so a value
# set here applies to web requests, queue workers, artisan and cron alike —
# previously only FPM was configured and the CLI silently kept package
# defaults.
#
#   cipi ini list  [--app=<app>] [--json]
#   cipi ini get   <key> [--app=<app>]
#   cipi ini set   <key>=<value> [<key>=<value>…] [--app=<app>]
#   cipi ini unset <key> [<key>…] [--app=<app>]
#   cipi ini reset [--app=<app>]
#   cipi ini keys  [--json]
#   cipi ini disable list|add|remove …   (functions disabled for one app)
#
# The panel (API, GUI, SDK, CLI client) reads `list --json` and `keys --json`
# and runs `set` and `unset`: the same catalog below decides what it may
# write. `reset` and `disable remove` stay the server's shell.
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

ini_command() {
    local sub="${1:-list}"; shift||true
    case "$sub" in
        list|ls|show) _ini_list "$@" ;;
        get)          _ini_get "$@" ;;
        set)          _ini_set "$@" ;;
        unset|clear)  _ini_unset "$@" ;;
        reset)        _ini_reset "$@" ;;
        keys)         _ini_keys "$@" ;;
        disable)      _ini_disable "$@" ;;
        *) error "Use: list get set unset reset keys disable"; exit 1 ;;
    esac
}

# ── Settable keys ────────────────────────────────────────────
#
# Fail-closed: only these keys can be written. The CLI is also reachable
# through the panel API, so an unrestricted php.ini editor would be an
# arbitrary-code-execution surface (auto_prepend_file, extension, …) rather
# than a convenience.
#
# key|type|description
_ini_key_catalog() {
    cat <<'EOF'
memory_limit|size|Memory a single request may allocate
upload_max_filesize|size|Largest accepted uploaded file
post_max_size|size|Largest POST body (must be >= upload_max_filesize)
max_execution_time|int|Seconds a request may run
max_input_time|int|Seconds spent parsing request input
max_input_vars|int|Maximum input variables per request
max_file_uploads|int|Maximum files in a single upload
default_socket_timeout|int|Default timeout for socket streams
date.timezone|tz|Default timezone
display_errors|flag|Print errors in the response (keep Off in production)
log_errors|flag|Write errors to the error log
output_buffering|int|Output buffer size in bytes (0 = off)
zlib.output_compression|flag|gzip output from PHP itself
session.gc_maxlifetime|int|Session lifetime in seconds
realpath_cache_size|size|Realpath cache size
realpath_cache_ttl|int|Realpath cache lifetime in seconds
expose_php|flag|Advertise PHP in the X-Powered-By header
opcache.enable|flag|Enable OPcache
opcache.enable_cli|flag|Enable OPcache for the CLI SAPI
opcache.memory_consumption|int|OPcache memory in megabytes
opcache.interned_strings_buffer|int|OPcache interned strings buffer in megabytes
opcache.max_accelerated_files|int|Maximum files OPcache keeps
opcache.validate_timestamps|flag|Re-check files for changes (Off in production)
opcache.revalidate_freq|int|Seconds between timestamp checks
opcache.jit|jit|JIT mode (off, tracing, function, or a 4-digit spec)
opcache.jit_buffer_size|size|JIT buffer size
EOF
}

# Keys refused on purpose, with the reason shown to the user.
_ini_key_denied() {
    cat <<'EOF'
open_basedir|Cipi sets this per app to confine it to its own home
disable_functions|it is per app: cipi ini disable add <function>[,<function>…] --app=<app> (PHP-FPM adds those to what php.ini disables, and never takes one back)
extension|Install extensions with apt, not through php.ini
zend_extension|Install extensions with apt, not through php.ini
auto_prepend_file|Would execute arbitrary code on every request
auto_append_file|Would execute arbitrary code on every request
include_path|Interacts with open_basedir; edit the app instead
error_log|Cipi points this at the app's own log directory
session.save_path|Cipi keeps sessions inside the app home
sys_temp_dir|Confined by open_basedir
upload_tmp_dir|Confined by open_basedir
session.upload_progress.enabled|Off in every pool since 5.6.3 (PHP advisory of 2026-10-21, CVE-2026-109619)
fatal_error_backtraces|Off in every pool since 5.6.3 (PHP advisory of 2026-10-21, CVE-2026-109618)
EOF
}

_ini_key_type() { _ini_key_catalog | awk -F'|' -v k="$1" '$1 == k { print $2; exit }'; }
_ini_key_desc() { _ini_key_catalog | awk -F'|' -v k="$1" '$1 == k { print $3; exit }'; }
_ini_key_known() { _ini_key_catalog | cut -d'|' -f1 | grep -qx "$1"; }
_ini_key_deny_reason() { _ini_key_denied | awk -F'|' -v k="$1" '$1 == k { print $2; exit }'; }

# {"settable": [{key, type, description}], "denied": [{key, reason}]}
_ini_keys_json() {
    jq -cn --arg c "$(_ini_key_catalog)" --arg d "$(_ini_key_denied)" '
        def rows: split("\n") | map(select(. != "") | split("|"));
        {settable: ($c | rows | map({key: .[0], type: .[1], description: (.[2:] | join("|"))})),
         denied:   ($d | rows | map({key: .[0], reason: (.[1:] | join("|"))}))}'
}

_ini_keys() {
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    if [[ "${ARG_json:-}" == "true" ]]; then _ini_keys_json; return 0; fi
    echo -e "\n${BOLD}Settable PHP settings${NC}"
    local k t d
    tbl_start
    while IFS='|' read -r k t d; do
        [[ -n "$k" ]] || continue
        tbl_row "${CYAN}${k}${NC}" "${DIM}${t}${NC}" "$d"
    done < <(_ini_key_catalog)
    tbl_print
    echo ""
    echo -e "${BOLD}Not settable here${NC} ${DIM}(managed by Cipi or unsafe to expose)${NC}"
    tbl_start
    while IFS='|' read -r k d; do
        [[ -n "$k" ]] || continue
        tbl_row "${DIM}${k}" "${d}${NC}"
    done < <(_ini_key_denied)
    tbl_print
    echo ""
}

# ── Value validation ─────────────────────────────────────────

# "512M" → bytes. Prints -1 unchanged (PHP's "unlimited").
_ini_to_bytes() {
    local v="$1" num unit
    [[ "$v" == "-1" ]] && { echo "-1"; return 0; }
    [[ "$v" =~ ^([0-9]+)([KkMmGg]?)$ ]] || return 1
    num="${BASH_REMATCH[1]}"; unit="${BASH_REMATCH[2]}"
    case "$unit" in
        K|k) echo $(( num * 1024 )) ;;
        M|m) echo $(( num * 1024 * 1024 )) ;;
        G|g) echo $(( num * 1024 * 1024 * 1024 )) ;;
        *)   echo "$num" ;;
    esac
}

_ini_validate_value() {
    local key="$1" val="$2" type
    type=$(_ini_key_type "$key")
    case "$type" in
        size)
            if ! _ini_to_bytes "$val" >/dev/null; then
                error "Invalid value for ${key}: '${val}'"
                error "Expected a size such as 512K, 64M, 2G, a plain byte count, or -1 for unlimited."
                return 1
            fi
            ;;
        int)
            [[ "$val" =~ ^-?[0-9]+$ ]] || { error "Invalid value for ${key}: '${val}' (expected an integer)"; return 1; }
            ;;
        flag)
            case "$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')" in
                on|off|1|0|true|false|yes|no) ;;
                *) error "Invalid value for ${key}: '${val}' (expected On or Off)"; return 1 ;;
            esac
            ;;
        tz)
            [[ "$val" =~ ^[A-Za-z]+(/[A-Za-z0-9_+-]+)*$ ]] || { error "Invalid timezone: '${val}'"; return 1; }
            if command -v php >/dev/null 2>&1; then
                if ! php -r 'exit(in_array($argv[1], DateTimeZone::listIdentifiers(), true) ? 0 : 1);' "$val" 2>/dev/null; then
                    error "Unknown timezone: '${val}' (see: php -r 'print_r(DateTimeZone::listIdentifiers());')"
                    return 1
                fi
            fi
            ;;
        jit)
            # Off/On as a YAML boolean arrives capitalised: the spelling is normalised below.
            [[ "$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')" =~ ^(off|on|disable|tracing|function|[0-9]{4})$ ]] \
                || { error "Invalid opcache.jit value: '${val}' (off, tracing, function or a 4-digit spec)"; return 1; }
            ;;
        *)
            error "Unknown setting: ${key}"
            return 1
            ;;
    esac
    return 0
}

# Normalise a flag to PHP's On/Off spelling.
_ini_normalize_value() {
    local key="$1" val="$2"
    case "$(_ini_key_type "$key")" in
        jit) printf '%s\n' "$val" | tr '[:upper:]' '[:lower:]'; return 0 ;;
    esac
    if [[ "$(_ini_key_type "$key")" == "flag" ]]; then
        case "$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')" in
            on|1|true|yes)  echo "On" ;;
            off|0|false|no) echo "Off" ;;
        esac
        return 0
    fi
    echo "$val"
}

# ── PHP versions ─────────────────────────────────────────────

# Legacy versions too (7.4–8.2, installed before 4.5.4): "server-wide" means
# every PHP an app of this server runs on. Oldest first — the callers that
# want one version take the last.
# Its status is 0 whatever is installed. With `[[ -d … ]] && echo` in the
# loop it was the last test's: false on a server without the newest PHP of
# the list, and `ver=$(_ini_installed_versions | tail -1)` then ended a
# server-wide `cipi ini list`, `get`, `set`, `unset` and `reset`.
_ini_installed_versions() {
    local v
    for v in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
        [[ ! -d "/etc/php/${v}" ]] || echo "$v"
    done
}

_ini_global_file() { echo "/etc/php/${1}/${2}/conf.d/99-cipi.ini"; }

# ── Reading ──────────────────────────────────────────────────

_ini_read_global() {
    local ver="$1" sapi="$2" key="$3" file
    file=$(_ini_global_file "$ver" "$sapi")
    [[ -f "$file" ]] || return 1
    local esc; esc=$(printf '%s' "$key" | sed 's/[].[^$*\/]/\\&/g')
    grep -E "^[[:space:]]*${esc}[[:space:]]*=" "$file" 2>/dev/null | tail -1 \
        | sed 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//'
}

_ini_read_app() {
    local app="$1" key="$2"
    vault_read apps.json | jq -r --arg a "$app" --arg k "$key" '.[$a].ini[$k] // empty' 2>/dev/null
}

# Value PHP actually applies, and which layer it came from.
# Sets _INI_VALUE and _INI_SOURCE in the current shell — do not call via $(),
# which would run in a subshell and leave both unbound under `set -u`.
_ini_effective() {
    local key="$1" app="${2:-}" ver="$3" val=""
    _INI_SOURCE="unset"
    _INI_VALUE=""
    if [[ -n "$app" ]]; then
        val=$(_ini_read_app "$app" "$key")
        if [[ -n "$val" ]]; then
            _INI_SOURCE="app:${app}"; _INI_VALUE="$val"; return 0
        fi
        # Pool defaults Cipi always writes, whatever the global file says.
        case "$key" in
            memory_limit)
                val=$(_app_limit "$app" memory_limit "" 2>/dev/null || true)
                if [[ -n "$val" ]]; then
                    _INI_SOURCE="app-limit:${app}"; _INI_VALUE="$val"; return 0
                fi
                ;;
        esac
    fi
    val=$(_ini_read_global "$ver" fpm "$key" 2>/dev/null || true)
    if [[ -n "$val" ]]; then
        _INI_SOURCE="global"; _INI_VALUE="$val"; return 0
    fi
    # OPcache's sizes: Cipi's file for the server's RAM (lib/opcache.sh), read
    # by PHP-FPM before 99-cipi.ini. The php command below would answer with
    # its own, which are not PHP-FPM's.
    case "$key" in
        opcache.memory_consumption|opcache.interned_strings_buffer|opcache.max_accelerated_files)
            # shellcheck source=/dev/null
            declare -f opcache_default_read >/dev/null 2>&1 || source "${CIPI_LIB}/opcache.sh" 2>/dev/null || true
            val=$(opcache_default_read "$ver" "$key" 2>/dev/null || true)
            if [[ -n "$val" ]]; then
                _INI_SOURCE="cipi (the server's RAM)"; _INI_VALUE="$val"; return 0
            fi
            ;;
    esac
    if command -v "php${ver}" >/dev/null 2>&1; then
        val=$("php${ver}" -r 'echo ini_get($argv[1]);' "$key" 2>/dev/null || true)
        if [[ -n "$val" ]]; then
            _INI_SOURCE="php default"; _INI_VALUE="$val"; return 0
        fi
    fi
}

# Whether an app's pages are answered by a PHP-FPM pool of its own: a Node,
# Laravel Rust or Laravel Go app is not PHP, an Octane app is served by
# FrankenPHP — a per-app value is written to a pool that does not run them.
_ini_app_fpm() {   # <app>
    local kind=""
    declare -f shared_kind_of_app >/dev/null 2>&1 && kind=$(shared_kind_of_app "$1" 2>/dev/null || true)
    [[ "$kind" == node || "$kind" == rust || "$kind" == go || "$(app_get "$1" runtime)" == "node" ]] && return 1
    [[ -z "$(app_get "$1" octane)" ]]
}

# Where a value comes from, as one word for a program: app (cipi ini set
# --app), limit (cipi app limits), server (cipi ini set), cipi (what Cipi
# writes for the server's RAM), default (PHP's own) or unset.
_ini_source_word() {   # <_INI_SOURCE>
    case "${1:-}" in
        app:*)         echo app ;;
        app-limit:*)   echo limit ;;
        global)        echo server ;;
        cipi*)         echo cipi ;;
        "php default") echo default ;;
        *)             echo unset ;;
    esac
}

# The settings as one JSON object, for the panel:
#   {scope: "server"|"app", app, php, versions: […], fpm: true|false,
#    settings: [{key, type, description, value, source, set, server_value}]}
# `set` says whether the value is written at this scope — what `unset` would
# take back; `server_value` (an app's list only) is what the app follows
# without a value of its own.
_ini_list_json() {   # <app or ""> <php version>
    local app="$1" ver="$2" k t d val src is_set sval rows="" fpm=true versions
    if [[ -n "$app" ]] && ! _ini_app_fpm "$app"; then fpm=false; fi
    while IFS='|' read -r k t d; do
        [[ -n "$k" ]] || continue
        _ini_effective "$k" "$app" "$ver"
        val="$_INI_VALUE"; src=$(_ini_source_word "$_INI_SOURCE"); is_set=false; sval=""
        if [[ -n "$app" ]]; then
            [[ "$src" == app ]] && is_set=true
            _ini_effective "$k" "" "$ver"; sval="$_INI_VALUE"
        else
            [[ "$src" == server ]] && is_set=true
        fi
        rows+=$(jq -cn --arg k "$k" --arg t "$t" --arg d "$d" --arg v "$val" --arg s "$src" --argjson set "$is_set" --arg sv "$sval" --arg app "$app" \
            '{key: $k, type: $t, description: $d, value: (if $v == "" then null else $v end), source: $s, set: $set}
             + (if $app == "" then {} else {server_value: (if $sv == "" then null else $sv end)} end)')$'\n'
    done < <(_ini_key_catalog)
    versions=$(_ini_installed_versions | jq -Rcn '[inputs | select(. != "")]')
    jq -cs --arg app "$app" --arg ver "$ver" --argjson versions "${versions:-[]}" --argjson fpm "$fpm" \
        '{scope: (if $app == "" then "server" else "app" end), app: (if $app == "" then null else $app end),
          php: $ver, versions: $versions, fpm: $fpm, settings: .}' <<< "$rows"
}

_ini_list() {
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    local app="${ARG_app:-}" ver="${ARG_php:-}"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        [[ -z "$ver" ]] && ver=$(app_get "$app" php)
    fi
    [[ -z "$ver" ]] && ver=$(_ini_installed_versions | tail -1)
    [[ -z "$ver" ]] && { error "No PHP installation found under /etc/php"; exit 1; }
    if [[ "${ARG_json:-}" == "true" ]]; then _ini_list_json "$app" "$ver"; return 0; fi

    echo -e "\n${BOLD}PHP settings${NC} ${DIM}— PHP ${ver}${app:+, app '${app}'}${NC}"
    tbl_start
    tbl_head "SETTING" "VALUE" "SET BY"
    local k t d val
    while IFS='|' read -r k t d; do
        [[ -n "$k" ]] || continue
        _ini_effective "$k" "$app" "$ver"
        val="$_INI_VALUE"
        local col="$NC"
        [[ "$_INI_SOURCE" == app* ]] && col="$CYAN"
        [[ "$_INI_SOURCE" == "global" ]] && col="$GREEN"
        tbl_row "$k" "${col}${val:-—}${NC}" "${DIM}${_INI_SOURCE}${NC}"
    done < <(_ini_key_catalog)
    tbl_print
    echo ""
    if [[ -n "$app" ]]; then
        echo -e "  ${DIM}Change for this app only: ${CYAN}cipi ini set <key>=<value> --app=${app}${NC}"
    else
        echo -e "  ${DIM}Change server-wide (FPM + CLI): ${CYAN}cipi ini set <key>=<value>${NC}"
        echo -e "  ${DIM}Change for one app only:        ${CYAN}cipi ini set <key>=<value> --app=<app>${NC}"
    fi
    echo ""
}

_ini_get() {
    local pair="${1:-}"; shift||true
    [[ -z "$pair" ]] && { error "Usage: cipi ini get <key> [--app=<app>]"; exit 1; }
    parse_args "$@"
    local app="${ARG_app:-}" ver="${ARG_php:-}"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        [[ -z "$ver" ]] && ver=$(app_get "$app" php)
    fi
    [[ -z "$ver" ]] && ver=$(_ini_installed_versions | tail -1)
    _ini_key_known "$pair" || { error "Unknown or non-settable key: ${pair}"; echo "Run: cipi ini keys"; exit 1; }
    _ini_effective "$pair" "$app" "$ver"
    echo -e "  ${CYAN}${pair}${NC} = ${_INI_VALUE:-—}  ${DIM}(${_INI_SOURCE})${NC}"
}

# ── Writing ──────────────────────────────────────────────────

# Idempotent "key = value" write into an ini file.
_ini_write_file() {
    local file="$1" key="$2" val="$3"
    mkdir -p "$(dirname "$file")"
    [[ -f "$file" ]] || printf '; Managed by Cipi — edit with: cipi ini set <key>=<value>\n' > "$file"
    local esc; esc=$(printf '%s' "$key" | sed 's/[].[^$*\/]/\\&/g')
    if grep -qE "^[[:space:]]*;?[[:space:]]*${esc}[[:space:]]*=" "$file" 2>/dev/null; then
        local tmp; tmp=$(mktemp)
        awk -v k="$key" -v v="$val" '
            {
                line = $0
                sub(/^[[:space:]]*;?[[:space:]]*/, "", line)
                split(line, parts, "=")
                gsub(/[[:space:]]+$/, "", parts[1])
                if (parts[1] == k && !done) { print k " = " v; done = 1; next }
                print
            }
        ' "$file" > "$tmp" && mv "$tmp" "$file"
    else
        printf '%s = %s\n' "$key" "$val" >> "$file"
    fi
    chmod 644 "$file" 2>/dev/null || true
}

_ini_remove_from_file() {
    local file="$1" key="$2"
    [[ -f "$file" ]] || return 0
    local tmp; tmp=$(mktemp)
    awk -v k="$key" '
        {
            line = $0
            sub(/^[[:space:]]*;?[[:space:]]*/, "", line)
            split(line, parts, "=")
            gsub(/[[:space:]]+$/, "", parts[1])
            if (parts[1] == k) next
            print
        }
    ' "$file" > "$tmp" && mv "$tmp" "$file"
}

# Warn when a change cannot take effect because a wider limit caps it.
_ini_related_warnings() {
    local key="$1" val="$2" app="${3:-}" ver="$4"

    # A script may run for longer than its request: PHP-FPM stops a request
    # at the pool's request_terminate_timeout, and nginx stops waiting for it
    # (cipi app limits <app> --request-timeout=, 300 seconds by default).
    if [[ "$key" == "max_execution_time" && "$val" =~ ^[0-9]+$ ]]; then
        local rt="${APP_REQUEST_TIMEOUT:-300}"
        if [[ -n "$app" ]] && declare -f app_request_timeout >/dev/null 2>&1; then rt=$(app_request_timeout "$app"); fi
        if (( 10#$val > rt )); then
            warn "A request is stopped after ${rt}s whatever PHP allows: by its PHP-FPM pool, and by nginx, which waits as long."
            warn "To give ${app:+'${app}' }as much: cipi app limits ${app:-<app>} --request-timeout=${val}"
        fi
        return 0
    fi

    local bytes; bytes=$(_ini_to_bytes "$val" 2>/dev/null || echo "")
    [[ -z "$bytes" || "$bytes" == "-1" ]] && return 0

    if [[ "$key" == "upload_max_filesize" ]]; then
        # What nginx takes for this app: its own directive when it has one
        # (cipi nginx edit <app>), or the 256M of every vhost.
        local nginx_max="" nginx_bytes where="client_max_body_size in /etc/nginx/nginx.conf"
        if [[ -n "$app" ]] && declare -f nginx_custom_value >/dev/null 2>&1; then
            nginx_max=$(nginx_custom_value "$app" client_max_body_size 2>/dev/null || true)
            if [[ "$nginx_max" =~ ^[0-9]+[KkMmGg]?$ ]]; then where="client_max_body_size in the app's nginx directives"; else nginx_max=""; fi
        fi
        if [[ -z "$nginx_max" ]]; then
            nginx_max=$(grep -Eo 'client_max_body_size[[:space:]]+[0-9]+[KkMmGg]?' /etc/nginx/nginx.conf 2>/dev/null \
                | head -1 | awk '{print $2}' || true)
        fi
        if [[ -n "$nginx_max" ]]; then
            nginx_bytes=$(_ini_to_bytes "$nginx_max" 2>/dev/null || echo 0)
            if [[ "$nginx_bytes" -gt 0 && "$bytes" -gt "$nginx_bytes" ]]; then
                warn "nginx caps request bodies at ${nginx_max} (${where})."
                warn "Uploads larger than that are rejected by nginx before PHP sees them."
                if [[ -n "$app" ]]; then
                    warn "To raise it for '${app}': cipi nginx edit ${app} — a line such as: client_max_body_size ${val};"
                fi
            fi
        fi
    fi
    return 0
}

# upload_max_filesize <= post_max_size <= memory_limit, or the setting the user
# asked for silently does nothing. Raising the companion values automatically
# is the whole point of a single command — but it is always reported.
_ini_cascade() {
    local key="$1" val="$2" app="${3:-}" ver="$4"
    local bytes; bytes=$(_ini_to_bytes "$val" 2>/dev/null || echo "")
    [[ -z "$bytes" || "$bytes" == "-1" ]] && return 0

    local companions=()
    case "$key" in
        upload_max_filesize) companions=(post_max_size memory_limit) ;;
        post_max_size)       companions=(memory_limit) ;;
        *) return 0 ;;
    esac

    local c cur cur_bytes
    for c in "${companions[@]}"; do
        _ini_effective "$c" "$app" "$ver"
        cur="$_INI_VALUE"
        [[ -z "$cur" ]] && continue
        cur_bytes=$(_ini_to_bytes "$cur" 2>/dev/null || echo "")
        [[ -z "$cur_bytes" ]] && continue
        [[ "$cur_bytes" == "-1" ]] && continue
        if [[ "$cur_bytes" -lt "$bytes" ]]; then
            warn "${c} was ${cur}, below ${key}=${val} — raising it to ${val} as well."
            _ini_apply "$c" "$val" "$app" "$ver" quiet
        fi
    done
}

# Write one key to the right layer. `mode=quiet` suppresses the success line
# (used by the cascade so the output stays readable).
_ini_apply() {
    local key="$1" val="$2" app="${3:-}" ver="$4" mode="${5:-}"

    if [[ -n "$app" ]]; then
        # Per-app override lives in apps.json and is rendered into the FPM pool,
        # so it survives a pool rewrite (app edit, limits change, migration).
        local cur; cur=$(vault_read apps.json | jq --arg a "$app" '.[$a].ini // {}')
        local next; next=$(echo "$cur" | jq --arg k "$key" --arg v "$val" '.[$k] = $v')
        app_set_json "$app" ini "$next"
        # app.sh may already be loaded (cipi yml apply sources it first);
        # sourcing it twice would re-run its readonly declarations.
        declare -f _create_fpm_pool >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
        _create_fpm_pool "$app" "$ver"
        [[ "$mode" == "quiet" ]] || success "${key} = ${val}  (app '${app}')"
    else
        local v
        for v in $(_ini_installed_versions); do
            # Both SAPIs: a value set only for FPM leaves queue workers,
            # artisan and cron running on the package default.
            _ini_write_file "$(_ini_global_file "$v" fpm)" "$key" "$val"
            [[ -d "/etc/php/${v}/cli/conf.d" ]] && _ini_write_file "$(_ini_global_file "$v" cli)" "$key" "$val"
        done
        [[ "$mode" == "quiet" ]] || success "${key} = ${val}  (server-wide, FPM + CLI)"
    fi
}

# One word of `cipi ini set` or `unset` as it was typed: the panel API quotes
# each (escapeshellarg), and a shell that did not take the quotes off leaves
# them around the word.
_ini_word() {   # <word>
    local w="$1"
    if [[ "$w" == \'*\' && ${#w} -ge 2 ]]; then w="${w:1:${#w}-2}"; fi
    if [[ "$w" == \"*\" && ${#w} -ge 2 ]]; then w="${w:1:${#w}-2}"; fi
    w="${w# }"; w="${w% }"
    printf '%s\n' "$w"
}

# cipi ini set <key>=<value> [<key>=<value>…] [--app=<app>]
# Every pair is checked before any is written — one that is refused changes
# nothing — and PHP-FPM is restarted once for all of them.
_ini_set() {
    local usage="Usage: cipi ini set <key>=<value> [<key>=<value>…] [--app=<app>]"
    local -a pairs=() keys=() vals=()
    local a pair key val deny i
    for a in "$@"; do [[ "$a" == --* ]] || pairs+=("$(_ini_word "$a")"); done
    (( ${#pairs[@]} > 0 )) || { error "$usage"; exit 1; }
    unset ARG_app ARG_php 2>/dev/null || true
    parse_args "$@"
    # `cipi ini set <key> <value>`: the two words of one setting.
    if (( ${#pairs[@]} == 2 )) && [[ "${pairs[0]}" != *=* && "${pairs[1]}" != *=* ]]; then
        pairs=("${pairs[0]}=${pairs[1]}")
    fi

    for pair in "${pairs[@]}"; do
        [[ "$pair" == *=* ]] || { error "$usage"; exit 1; }
        key="${pair%%=*}"; val="${pair#*=}"
        key="${key# }"; key="${key% }"
        val="${val# }"; val="${val% }"
        [[ -n "$val" ]] || { error "No value for ${key} — to take a value back: cipi ini unset ${key}"; exit 1; }
        deny=$(_ini_key_deny_reason "$key")
        if [[ -n "$deny" ]]; then
            error "'${key}' cannot be set with cipi ini — ${deny}."
            exit 1
        fi
        _ini_key_known "$key" || {
            error "Unknown or non-settable key: ${key}"
            echo "Settable keys: cipi ini keys"
            exit 1
        }
        _ini_validate_value "$key" "$val" || exit 1
        for a in "${keys[@]:-}"; do
            [[ "$a" != "$key" ]] || { error "${key} is given twice"; exit 1; }
        done
        keys+=("$key"); vals+=("$(_ini_normalize_value "$key" "$val")")
    done

    local app="${ARG_app:-}" ver="${ARG_php:-}"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        [[ "$(app_get "$app" octane)" == "frankenphp" ]] \
            && warn "'${app}' runs on Octane/FrankenPHP — FPM pool settings do not apply to it."
        for key in "${keys[@]}"; do
            case "$key" in
                opcache.jit)
                    warn "For one app, JIT is: cipi app jit ${app} on|off — it also makes JIT startable on that PHP-FPM, which a pool line alone cannot (PHP 8.4+ starts with opcache.jit=disable)." ;;
                opcache.jit_buffer_size)
                    warn "opcache.jit_buffer_size is sized by the PHP-FPM master for every pool: a per-app value is not written to the pool. Use cipi app jit ${app} on --buffer=<size>, or set it server-wide." ;;
            esac
        done
        [[ -z "$ver" ]] && ver=$(app_get "$app" php)
    else
        [[ -z "$ver" ]] && ver=$(_ini_installed_versions | tail -1)
    fi
    [[ -z "$ver" ]] && { error "No PHP installation found under /etc/php"; exit 1; }

    # What was asked first, then what it needs raised with it: a companion
    # given in the same command below the value it must hold is raised too.
    for i in "${!keys[@]}"; do _ini_apply "${keys[$i]}" "${vals[$i]}" "$app" "$ver"; done
    for i in "${!keys[@]}"; do _ini_cascade "${keys[$i]}" "${vals[$i]}" "$app" "$ver"; done
    for i in "${!keys[@]}"; do _ini_related_warnings "${keys[$i]}" "${vals[$i]}" "$app" "$ver"; done
    _ini_reload "$app" "$ver"

    local changed=""
    for i in "${!keys[@]}"; do
        log_action "INI SET: ${keys[$i]}=${vals[$i]}${app:+ app=$app}"
        changed+="${changed:+, }${keys[$i]} = ${vals[$i]}"
    done
    local subject="${keys[0]}"; (( ${#keys[@]} > 1 )) && subject="${#keys[@]} settings"
    cipi_notify \
        "Cipi PHP setting changed: ${subject} on $(hostname)" \
        "PHP configuration changed.\n\nServer: $(hostname)\nScope: ${app:-server-wide}\nSetting: ${changed}\nTime: $(notify_now)" \
        ini_set
}

# cipi ini unset <key> [<key>…] [--app=<app>]
_ini_unset() {
    local -a keys=()
    local a key
    for a in "$@"; do [[ "$a" == --* ]] || keys+=("$(_ini_word "$a")"); done
    (( ${#keys[@]} > 0 )) || { error "Usage: cipi ini unset <key> [<key>…] [--app=<app>]"; exit 1; }
    unset ARG_app ARG_php 2>/dev/null || true
    parse_args "$@"
    for key in "${keys[@]}"; do
        _ini_key_known "$key" || { error "Unknown key: ${key}"; exit 1; }
    done

    local app="${ARG_app:-}" ver="${ARG_php:-}"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        [[ -z "$ver" ]] && ver=$(app_get "$app" php)
        local cur; cur=$(vault_read apps.json | jq --arg a "$app" '.[$a].ini // {}')
        for key in "${keys[@]}"; do cur=$(jq --arg k "$key" 'del(.[$k])' <<< "$cur"); done
        app_set_json "$app" ini "$cur"
        # app.sh may already be loaded (cipi yml apply sources it first);
        # sourcing it twice would re-run its readonly declarations.
        declare -f _create_fpm_pool >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
        _create_fpm_pool "$app" "$ver"
        for key in "${keys[@]}"; do success "${key} removed for '${app}' — it now follows the server-wide value"; done
    else
        local v
        for v in $(_ini_installed_versions); do
            for key in "${keys[@]}"; do
                _ini_remove_from_file "$(_ini_global_file "$v" fpm)" "$key"
                _ini_remove_from_file "$(_ini_global_file "$v" cli)" "$key"
            done
        done
        for key in "${keys[@]}"; do success "${key} removed server-wide — it now follows the PHP default"; done
    fi
    _ini_reload "$app" "$ver"
    for key in "${keys[@]}"; do log_action "INI UNSET: ${key}${app:+ app=$app}"; done
}

_ini_reset() {
    parse_args "$@"
    local app="${ARG_app:-}"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        if [[ -t 0 ]]; then confirm "Drop all PHP overrides for '${app}'?" || { info "Cancelled"; return 0; }; fi
        local ver; ver=$(app_get "$app" php)
        app_set_json "$app" ini '{}'
        # app.sh may already be loaded (cipi yml apply sources it first);
        # sourcing it twice would re-run its readonly declarations.
        declare -f _create_fpm_pool >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
        _create_fpm_pool "$app" "$ver"
        _ini_reload "$app" "$ver"
        success "PHP overrides cleared for '${app}'"
        log_action "INI RESET: app=$app"
        return 0
    fi

    if [[ -t 0 ]]; then confirm "Restore Cipi's default server-wide PHP settings?" || { info "Cancelled"; return 0; }; fi
    local v
    for v in $(_ini_installed_versions); do
        local body
        body='memory_limit = 256M
upload_max_filesize = 256M
post_max_size = 256M
max_execution_time = 300
max_input_time = 300
expose_php = Off'
        printf '; Managed by Cipi — edit with: cipi ini set <key>=<value>\n%s\n' "$body" \
            > "$(_ini_global_file "$v" fpm)"
        chmod 644 "$(_ini_global_file "$v" fpm)"
        if [[ -d "/etc/php/${v}/cli/conf.d" ]]; then
            printf '; Managed by Cipi — edit with: cipi ini set <key>=<value>\n%s\n' "$body" \
                > "$(_ini_global_file "$v" cli)"
            chmod 644 "$(_ini_global_file "$v" cli)"
        fi
    done
    _ini_reload "" ""
    success "Server-wide PHP settings restored to Cipi defaults"
    log_action "INI RESET: server-wide"
}

# ── Functions disabled for one app (#617) ────────────────────
#
#   cipi ini disable list   --app=<app> [--json]
#   cipi ini disable add    <function>[,<function>…] --app=<app>
#   cipi ini disable remove <function>[,<function>…] --app=<app>
#
# In apps.json (.disable_functions, its own key: `cipi ini reset --app` does
# not drop it) and in the app's PHP-FPM pool, php_admin_value[disable_functions]:
# PHP-FPM adds them to what php.ini disables, for that pool only, and cannot
# take back one php.ini disables — so a list per app, not server-wide. Web
# requests only: the CLI (queue workers, artisan, cron) is another SAPI.
# Nothing is disabled unless asked: proc_open alone is Symfony Process and
# Laravel's Process facade (Browsershot, image optimizers, sendmail).
# `add` is the panel API's too; `remove` is the server's shell only, so a
# token can tighten an app, never loosen it.

# What the pools of Cipi's webhook receiver disable (lib/node.sh, lib/server-domain.sh):
# offered, never applied.
_INI_DISABLE_SUGGESTED="exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec"
_INI_DISABLE_MAX=100

# The list of an app, one per line.
_ini_disable_read() {
    vault_read apps.json | jq -r --arg a "$1" '(.[$a].disable_functions // [])[]' 2>/dev/null || true
}

# <list as given: commas, spaces> → one lowercase name per line; 1 on a bad name.
_ini_disable_names() {
    local raw="$1" n
    raw="${raw#\'}"; raw="${raw%\'}"; raw="${raw#\"}"; raw="${raw%\"}"
    for n in ${raw//,/ }; do
        n=$(tr '[:upper:]' '[:lower:]' <<< "$n")
        [[ "$n" =~ ^[a-z_][a-z0-9_]{0,63}$ ]] || { error "Not a PHP function name: '${n}'"; return 1; }
        echo "$n"
    done
}

_ini_disable() {
    local sub="${1:-list}"; shift || true
    local names="" a
    for a in "$@"; do [[ "$a" == --* ]] || names="${names:+${names},}${a}"; done
    parse_args "$@"
    local app="${ARG_app:-}"
    [[ -n "$app" ]] || { error "Usage: cipi ini disable list|add|remove [<function>[,<function>…]] --app=<app> — the list is per app, in its PHP-FPM pool"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local ver; ver=$(app_get "$app" php)
    # The app's own pool only. A Node, Laravel Rust or Laravel Go app is not
    # PHP, an Octane app is served by FrankenPHP: a pool.d/<app>.conf they have
    # is the webhook receiver's (lib/node.sh, lib/server-domain.sh), which
    # _create_fpm_pool would overwrite with an app's pool.
    local kind; kind=$(shared_kind_of_app "$app")
    if [[ "$kind" == node || "$kind" == rust || "$kind" == go || -n "$(app_get "$app" octane)" ]]; then
        error "'${app}' is not served by PHP-FPM: nothing to disable functions in"; exit 1
    fi
    local pool="/etc/php/${ver}/fpm/pool.d/${app}.conf"
    [[ -n "$ver" && -f "$pool" ]] && ! grep -q '^; Cipi — webhook receiver only' "$pool" 2>/dev/null \
        || { error "'${app}' has no PHP-FPM pool of its own: nothing to disable functions in"; exit 1; }

    local cur; cur=$(_ini_disable_read "$app")
    case "$sub" in
        list|ls|show)
            if [[ "${ARG_json:-}" == "true" ]]; then
                jq -cn --arg a "$app" --arg v "$ver" --arg c "$cur" --arg s "$_INI_DISABLE_SUGGESTED" \
                    '{app: $a, php: $v, functions: ($c | split("\n") | map(select(. != ""))), suggested: ($s | split(","))}'
                return 0
            fi
            echo -e "\n${BOLD}Functions disabled${NC} ${DIM}— app '${app}', PHP-FPM ${ver}, web requests${NC}"
            if [[ -n "$cur" ]]; then echo "  $(paste -sd, - <<< "$cur" | sed 's/,/, /g')"; else echo "  none"; fi
            echo ""
            echo -e "  ${DIM}Add:    ${CYAN}cipi ini disable add <function>[,<function>…] --app=${app}${NC}"
            echo -e "  ${DIM}Remove: ${CYAN}cipi ini disable remove <function> --app=${app}${NC} ${DIM}(the server's shell only)${NC}"
            echo -e "  ${DIM}What Cipi's webhook pools disable: ${_INI_DISABLE_SUGGESTED}${NC}"
            echo ""
            return 0
            ;;
        add|remove) ;;
        *) error "Use: cipi ini disable list|add|remove --app=<app>"; exit 1 ;;
    esac

    [[ -n "$names" ]] || { error "Usage: cipi ini disable ${sub} <function>[,<function>…] --app=${app}"; exit 1; }
    local given; given=$(_ini_disable_names "$names") || exit 1
    local next
    if [[ "$sub" == "add" ]]; then
        next=$(printf '%s\n%s\n' "$cur" "$given" | grep -v '^$' | sort -u)
        (( $(grep -c . <<< "$next") <= _INI_DISABLE_MAX )) || { error "At most ${_INI_DISABLE_MAX} functions per app"; exit 1; }
        local n
        while IFS= read -r n; do
            "php${ver}" -r 'exit(function_exists($argv[1]) ? 0 : 1);' "$n" 2>/dev/null \
                || warn "PHP ${ver} does not know '${n}' (an extension it does not load?) — added all the same"
        done <<< "$given"
    else
        # The panel API runs as www-data: it can tighten an app, not loosen it.
        if [[ "${SUDO_USER:-}" == "www-data" ]]; then
            error "Functions are enabled again at the server's shell only: sudo cipi ini disable remove ${names} --app=${app}"
            exit 1
        fi
        next=$(grep -vxF -f <(printf '%s\n' "$given") <<< "$cur" || true)
    fi
    if [[ "$next" == "$cur" ]]; then
        success "Nothing to change for '${app}'"
        return 0
    fi

    if [[ -n "$next" ]]; then
        app_set_json "$app" disable_functions "$(jq -Rn '[inputs | select(. != "")]' <<< "$next")"
    else
        app_unset "$app" disable_functions
    fi
    declare -f _create_fpm_pool >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    _create_fpm_pool "$app" "$ver"
    _ini_reload "$app" "$ver"
    local shown; shown=$(paste -sd, - <<< "$next" | sed 's/,/, /g')
    local done_what="disabled"; [[ "$sub" == "remove" ]] && done_what="enabled again"
    success "Functions disabled for '${app}': ${shown:-none}"
    log_action "INI DISABLE ${sub^^}: $(paste -sd, - <<< "$given") app=${app}"
    cipi_notify \
        "Cipi PHP functions ${done_what} for ${app} on $(hostname)" \
        "PHP configuration changed.\n\nServer: $(hostname)\nApp: ${app}\nFunctions ${done_what}: $(paste -sd, - <<< "$given")\nDisabled now: ${shown:-none}\nTime: $(notify_now)" \
        ini_set
}

# FPM has to be restarted for conf.d/pool changes; the CLI picks them up on the
# next invocation.
_ini_reload() {
    local app="${1:-}" ver="${2:-}"
    local versions
    if [[ -n "$app" && -n "$ver" ]]; then versions="$ver"; else versions=$(_ini_installed_versions); fi
    local v
    for v in $versions; do
        systemctl is-active --quiet "php${v}-fpm" 2>/dev/null || continue
        if ! "php-fpm${v}" -t &>/dev/null && ! "/usr/sbin/php-fpm${v}" -t &>/dev/null; then
            warn "php-fpm${v} configuration test failed — not restarting. Check: php-fpm${v} -t"
            continue
        fi
        systemctl restart "php${v}-fpm" 2>/dev/null \
            && step "php${v}-fpm restarted" \
            || warn "Could not restart php${v}-fpm"
    done
}
