#!/bin/bash
#############################################
# Cipi — what an app runs and holds, at a glance
#
#   cipi app status <app> [--json]
#
#   scheduler   on in the crontab, when schedule:run last ended and how
#               (~/logs/.schedule-last, written by the cron line itself)
#   processes   every Supervisor program of the app — queue workers,
#               Horizon, Octane, Reverb, the slots of a Node, Laravel Rust or
#               Laravel Go app and what runs beside them — and their state
#   databases   the app's own and the ones linked to it, with their size
#   valkey      its own instance (memory, keys) or the server's shared one
#   checks      what in the app's environment and around it does not add up:
#               APP_DEBUG on in production, a queue nobody works, a driver
#               on Valkey with no Valkey, Horizon installed and not running,
#               a scheduler that is late or failing, a program that is down…
#
# Read-only: nothing is started, changed or booted (artisan is not run).
#############################################

# The value of KEY in an .env text, quotes off; nothing when it is not set.
_as_env() {   # <env text> <KEY>
    local v
    v=$(printf '%s\n' "$1" | grep -E "^[[:space:]]*(export[[:space:]]+)?${2}[[:space:]]*=" | tail -n 1 | cut -d= -f2-)
    v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    if [[ "$v" == \"*\" || "$v" == \'*\' ]]; then v="${v:1:${#v}-2}"; else v="${v%%[[:space:]]#*}"; fi
    printf '%s' "$v"
}

_as_bool_on() { [[ "${1,,}" =~ ^(1|true|on|yes)$ ]]; }

# {enabled, state, last_run, last_exit, age_seconds} — state: ok, failing,
# late, waiting (on, nothing recorded yet), off, n/a.
_as_scheduler() {   # <app> <kind>
    local app="$1" kind="$2" enabled=false line f last="" ex="" age="" state
    case "$kind" in
        laravel|rust|go) ;;
        *) jq -n '{enabled: false, state: "n/a"}'; return 0 ;;
    esac
    line=$(crontab -u "$app" -l 2>/dev/null | grep -E '^[[:space:]]*[^#].*schedule:run' | head -n 1 || true)
    [[ -n "$line" ]] && enabled=true
    f=$(schedule_heartbeat_file "$app")
    if [[ -f "$f" ]]; then
        read -r last ex < <(app_read "$app" "$f" 2>/dev/null | head -n 1) || true
        [[ "$last" =~ ^[0-9]{9,11}$ ]] || last=""
        [[ "$ex" =~ ^[0-9]{1,3}$ ]] || ex=""
    fi
    [[ -n "$last" ]] && age=$(( $(date +%s) - last ))
    if [[ "$enabled" != true ]]; then state="off"
    elif [[ -z "$last" ]]; then state="waiting"
    elif (( age > 180 )); then state="late"
    elif [[ -n "$ex" && "$ex" != 0 ]]; then state="failing"
    else state="ok"; fi
    jq -n --argjson on "$enabled" --arg st "$state" --arg last "$last" --arg ex "$ex" --arg age "$age" '
        def nz: if . == "" then null else . end;
        {enabled: $on, state: $st,
         last_run: ($last | nz | if . == null then null else (tonumber | todate) end),
         last_exit: ($ex | nz | if . == null then null else tonumber end),
         age_seconds: ($age | nz | if . == null then null else tonumber end)}'
}

# [{name, role, state}] — the programs of the app's Supervisor files.
_as_processes() {   # <app>
    local app="$1" f programs="" out="" name state role
    for f in "/etc/supervisor/conf.d/${app}.conf" "/etc/supervisor/conf.d/${app}-node.conf"; do
        [[ -f "$f" ]] && programs+="$(sed -n 's/^\[program:\(.*\)\]$/\1/p' "$f")"$'\n'
    done
    programs=$(grep -v '^$' <<< "$programs" | sort -u || true)
    [[ -n "$programs" ]] || { echo '[]'; return 0; }
    local status; status=$(supervisorctl status 2>/dev/null || true)
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        state=$(awk -v p="$name" '$1 == p || index($1, p ":") == 1 { print $2; exit }' <<< "$status")
        case "$name" in
            "${app}-horizon")      role="horizon" ;;
            "${app}-octane")       role="octane" ;;
            "${app}-reverb")       role="reverb" ;;
            "${app}-queue")        role="queue" ;;
            "${app}-ssr")          role="ssr" ;;
            "${app}-node-blue"|"${app}-node-green") role="slot" ;;
            "${app}-worker-"*)     role="worker" ;;
            *)                     role="program" ;;
        esac
        out+=$(jq -cn --arg n "$name" --arg r "$role" --arg s "${state:-UNKNOWN}" '{name: $n, role: $r, state: $s}')$'\n'
    done <<< "$programs"
    printf '%s' "$out" | jq -cs .
}

# The bytes and the tables of a database; null when it cannot be read.
_as_db_size() {   # <engine> <name>
    local engine="$1" name="$2" row
    [[ "$name" =~ ^[A-Za-z0-9_]{1,64}$ ]] || { echo 'null null'; return 0; }
    case "$engine" in
        mariadb|mysql)
            row=$(_db_mariadb_exec -N -B -e "SELECT COALESCE(SUM(data_length + index_length), 0), COUNT(*) FROM information_schema.tables WHERE table_schema = '${name}'" 2>/dev/null | head -n 1) ;;
        pgsql)
            row=$(_db_pgsql_exec -tA -F $'\t' -d "$name" -c "SELECT pg_database_size(current_database()), (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema'))" 2>/dev/null | head -n 1) ;;
    esac
    local b t; IFS=$'\t' read -r b t <<< "${row:-}"
    [[ "$b" =~ ^[0-9]+$ ]] || b=null
    [[ "$t" =~ ^[0-9]+$ ]] || t=null
    echo "$b $t"
}

_as_databases() {   # <app> <kind>
    local app="$1" kind="$2" list engine name bytes tables out=""
    # SQLite, or a database elsewhere (lib/app-db.sh): what its .env says. The
    # size of the file; of one elsewhere, nothing is asked.
    if [[ -n "$(app_get "$app" db_at 2>/dev/null || true)" ]]; then
        local j f b=null
        declare -f app_db_json >/dev/null 2>&1 || source "${CIPI_LIB}/app-db.sh"
        j=$(app_db_json "$app")
        if f=$(app_db_sqlite_file "$app"); then
            b=$(app_as "$app" stat -L -c '%s' "$f" 2>/dev/null < /dev/null || true); [[ "$b" =~ ^[0-9]+$ ]] || b=null
        fi
        out=$(jq -c --argjson b "$b" --arg h "/home/${app}/" 'select(.at != "none")
            | {name: (if .at == "sqlite" then (.file | ltrimstr($h)) else .name end), engine, bytes: $b, tables: null, at, host}' <<< "$j")$'\n'
    fi
    list=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a] as $e
        | ((if ($e.db_at // "") == "" and ($e.custom // false) != true and ($e.custom // "") != "true" and ($e.runtime // "") != "node" and ($e.framework // "") == ""
            then ["\($e.engine // "mariadb")\t\($a)"] else [] end)
           + [($e.databases // [])[] | "\(.engine // "mariadb")\t\(.name)"]) | unique | .[]' 2>/dev/null || true)
    [[ -n "$list" ]] || { printf '%s' "${out:-}" | jq -cs .; return 0; }
    declare -f _db_mariadb_exec >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
    while IFS=$'\t' read -r engine name; do
        [[ -n "$name" ]] || continue
        engine=$(db_normalize_engine "$engine" 2>/dev/null || echo "$engine")
        read -r bytes tables < <(_as_db_size "$engine" "$name")
        out+=$(jq -cn --arg n "$name" --arg e "$engine" --argjson b "$bytes" --argjson t "$tables" '{name: $n, engine: $e, bytes: $b, tables: $t}')$'\n'
    done <<< "$list"
    printf '%s' "$out" | jq -cs .
}

# {target, port, used_memory, maxmemory, keys} — target: own, shared,
# external, none (what the app's .env points at, lib/valkey.sh).
_as_valkey() {   # <app> <env text>
    local app="$1" text="$2" target port pass info mem max keys
    declare -f _valkey_app_target >/dev/null 2>&1 || source "${CIPI_LIB}/valkey.sh"
    target=$(_valkey_app_target "$app" "$text" 2>/dev/null || echo none)
    case "$target" in
        own)    port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app") ;;
        shared) port="${VALKEY_SHARED_PORT:-6379}"; pass=$(valkey_shared_pass) ;;
        *)      jq -n --arg t "$target" '{target: $t}'; return 0 ;;
    esac
    info=$(_valkey_cli "$port" "$pass" INFO memory 2>/dev/null || true)
    mem=$(awk -F: '/^used_memory:/ { gsub(/\r/, "", $2); print $2; exit }' <<< "$info")
    max=$(awk -F: '/^maxmemory:/ { gsub(/\r/, "", $2); print $2; exit }' <<< "$info")
    keys=$(_valkey_dbsize "$port" "$pass" 2>/dev/null || echo "")
    jq -n --arg t "$target" --arg p "$port" --arg m "$mem" --arg x "$max" --arg k "$keys" '
        def num: if test("^[0-9]+$") then tonumber else null end;
        {target: $t, port: ($p | num), used_memory: ($m | num), maxmemory: ($x | num), keys: ($k | num),
         reachable: ($m != "")}'
}

# The checks, one JSON object per line: {level, check, message}.
_as_check() { jq -cn --arg l "$1" --arg c "$2" --arg m "$3" '{level: $l, check: $c, message: $m}'; }

_as_checks() {   # <app> <kind> <env text> <processes> <valkey> <scheduler>
    local app="$1" kind="$2" text="$3" procs="$4" vk="$5" sched="$6"
    local label prod=false v host dom url
    label=$(app_env_label "$app" 2>/dev/null || echo production)
    [[ "$label" == "production" ]] && prod=true

    # Programs that should run and do not.
    local p
    while IFS=$'\t' read -r p v; do
        [[ -n "$p" ]] || continue
        case "$v" in
            FATAL|BACKOFF|EXITED) _as_check crit "process" "${p} is ${v}: supervisorctl status ${p}, and its log in ~/logs" ;;
            STOPPED) [[ "$p" == "${app}-node-blue" || "$p" == "${app}-node-green" ]] || _as_check warn "process" "${p} is stopped" ;;
        esac
    done < <(jq -r '.[] | "\(.name)\t\(.state)"' <<< "$procs")

    case "$(jq -r .state <<< "$sched")" in
        late)    _as_check warn "scheduler" "schedule:run last ended $(( $(jq -r .age_seconds <<< "$sched") / 60 )) minutes ago: the cron runs it every minute — crontab -u ${app} -l" ;;
        failing) _as_check warn "scheduler" "the last schedule:run ended with exit $(jq -r .last_exit <<< "$sched"): run it by hand to see why (cipi app artisan ${app} schedule:run)" ;;
    esac

    if [[ "$kind" == "laravel" || "$kind" == "rust" || "$kind" == "go" ]]; then
        [[ -z "$(_as_env "$text" APP_KEY)" ]] && _as_check crit "env" "APP_KEY is empty: sessions, cookies and encrypted values cannot be read"
        if [[ "$prod" == true ]] && _as_bool_on "$(_as_env "$text" APP_DEBUG)"; then
            _as_check crit "env" "APP_DEBUG is on in production: an error shows code, queries and settings to whoever causes it"
        fi
        v=$(_as_env "$text" APP_ENV)
        [[ "$prod" == true && "$v" =~ ^(local|dev|development|testing)$ ]] && _as_check warn "env" "APP_ENV=${v} on the production app"
        [[ "$prod" == true && "${v,,}" != "production" && -n "$v" && ! "$v" =~ ^(local|dev|development|testing)$ ]] && _as_check info "env" "APP_ENV=${v}"
        v=$(_as_env "$text" LOG_LEVEL)
        [[ "$prod" == true && "${v,,}" == "debug" ]] && _as_check warn "env" "LOG_LEVEL=debug in production: every query and request detail goes to the log"
        url=$(_as_env "$text" APP_URL)
        if [[ -n "$url" ]]; then
            host="${url#*://}"; host="${host%%/*}"; host="${host%%:*}"
            dom=$(domain_url_host "$(app_get "$app" domain)" 2>/dev/null || app_get "$app" domain)
            if [[ -n "$dom" && "$host" != "$dom" ]] && ! vault_read apps.json | jq -e --arg a "$app" --arg h "$host" '(.[$a].aliases // []) | index($h) != null' >/dev/null 2>&1; then
                _as_check warn "env" "APP_URL is ${url}, and the app answers on ${dom}: links and redirects the app makes point elsewhere"
            fi
            [[ "$url" == http://* ]] && app_tls_files "$app" >/dev/null 2>&1 && _as_check warn "env" "APP_URL is http:// and the app has a certificate: links the app makes are not https://"
        else
            _as_check warn "env" "APP_URL is not set"
        fi
        v=$(_as_env "$text" MAIL_MAILER)
        [[ "$prod" == true && "$v" =~ ^(log|array)$ ]] && _as_check warn "env" "MAIL_MAILER=${v}: mail is written to the log, not sent"

        # The drivers and what is there to answer them.
        local tgt q c sdrv workers horizon_run horizon_on
        tgt=$(jq -r .target <<< "$vk")
        q=$(_as_env "$text" QUEUE_CONNECTION); c=$(_as_env "$text" CACHE_STORE); [[ -n "$c" ]] || c=$(_as_env "$text" CACHE_DRIVER)
        sdrv=$(_as_env "$text" SESSION_DRIVER)
        for v in "QUEUE_CONNECTION:$q" "CACHE_STORE:$c" "SESSION_DRIVER:$sdrv"; do
            [[ "${v#*:}" == "redis" && "$tgt" == "none" ]] && _as_check crit "env" "${v%%:*}=redis and no Valkey is set for this app (REDIS_HOST, REDIS_PASSWORD): cipi valkey own ${app}"
        done
        [[ "$tgt" == "own" || "$tgt" == "shared" ]] && [[ "$(jq -r .reachable <<< "$vk")" == "false" ]] \
            && _as_check crit "valkey" "the app's Valkey (${tgt}) does not answer on 127.0.0.1:$(jq -r .port <<< "$vk")"
        workers=$(jq '[.[] | select((.role == "worker" or .role == "queue" or .role == "horizon") and (.state == "RUNNING" or .state == "STARTING"))] | length' <<< "$procs")
        horizon_run=$(jq '[.[] | select(.role == "horizon" and .state == "RUNNING")] | length' <<< "$procs")
        horizon_on=$(app_get "$app" horizon 2>/dev/null || true)
        if [[ "$q" == "sync" ]]; then
            [[ "$workers" -gt 0 ]] && _as_check info "queue" "QUEUE_CONNECTION=sync: jobs run inside the request, and the workers have nothing to do"
        elif [[ -n "$q" && "$q" != "null" && "$workers" -eq 0 ]]; then
            _as_check warn "queue" "QUEUE_CONNECTION=${q} and no worker or Horizon runs: queued jobs wait for good — cipi worker add ${app}"
        fi
        if [[ "$kind" == "laravel" ]]; then
            if app_as "$app" test -f "/home/${app}/current/vendor/laravel/horizon/composer.json" 2>/dev/null && [[ "$horizon_on" != "true" ]] && [[ "$q" == "redis" ]] && [[ "$(app_get "$app" queue_redis 2>/dev/null || true)" != "true" ]]; then
                _as_check warn "horizon" "laravel/horizon is installed and Horizon does not run the queues: cipi worker horizon enable ${app}"
            fi
            # The workers name their connection on the command line, which wins
            # over the .env: changed in one place only, the jobs wait for good.
            if [[ "$horizon_on" != "true" && "$workers" -gt 0 && "$q" =~ ^(redis|database)$ ]]; then
                v=$(sed -nE "s/^command=.*artisan queue:work (redis|database|sqs)( .*)?$/\1/p" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null | sort -u | paste -sd' ' - || true)
                [[ -n "$v" && " ${v} " != *" ${q} "* ]] && _as_check warn "queue" "QUEUE_CONNECTION=${q} and the workers read ${v}: queued jobs wait for good — cipi worker redis $([[ "$q" == redis ]] && echo enable || echo disable) ${app}"
            fi
            [[ "$horizon_on" == "true" && -n "$q" && "$q" != "redis" ]] && _as_check warn "horizon" "Horizon is on and QUEUE_CONNECTION=${q}: Horizon works Redis queues only"
            [[ "$horizon_on" == "true" && "$horizon_run" -eq 0 ]] && _as_check crit "horizon" "Horizon is on and not running: supervisorctl status ${app}-horizon"
            if [[ "$(jq -r .enabled <<< "$sched")" != "true" ]] \
               && app_as "$app" grep -qsE 'Schedule::|->schedule\(|withSchedule' "/home/${app}/current/routes/console.php" "/home/${app}/current/bootstrap/app.php" 2>/dev/null; then
                _as_check warn "scheduler" "the app schedules tasks and the scheduler is off: cipi schedule on ${app}"
            fi
        fi
    elif [[ "$kind" == "symfony" ]]; then
        local local_text; local_text=$(app_read "$app" "/home/${app}/shared/.env.local" 2>/dev/null || true)
        v=$(_as_env "$local_text" APP_ENV)
        [[ "$prod" == true && -n "$v" && "$v" != "prod" ]] && _as_check crit "env" "APP_ENV=${v} in .env.local on the production app: Symfony runs in debug mode"
        _as_bool_on "$(_as_env "$local_text" APP_DEBUG)" && [[ "$prod" == true ]] && _as_check crit "env" "APP_DEBUG is on in production"
        [[ -z "$(_as_env "$local_text" APP_SECRET)" ]] && _as_check crit "env" "APP_SECRET is empty"
        if [[ -n "$(_as_env "$local_text" MESSENGER_TRANSPORT_DSN)" ]] \
           && [[ "$(jq '[.[] | select(.role == "worker" and .state == "RUNNING")] | length' <<< "$procs")" -eq 0 ]]; then
            _as_check warn "queue" "MESSENGER_TRANSPORT_DSN is set and no Messenger worker runs: cipi worker add ${app} --queue=async"
        fi
    elif [[ "$kind" == "wordpress" ]]; then
        local wp; wp=$(app_read "$app" "/home/${app}/shared/wp-config.php" 2>/dev/null || true)
        [[ "$prod" == true ]] && grep -qE "define\([[:space:]]*['\"]WP_DEBUG['\"][[:space:]]*,[[:space:]]*true" <<< "$wp" \
            && _as_check warn "env" "WP_DEBUG is on in production"
    fi
    _as_sqlite_check "$app" "$kind" "$text"
    return 0
}

# An SQLite database inside the release the app serves: the next deploy starts
# from a new checkout, without it. The deploy refuses to go on with one
# (cipi:data_guard in lib/deployer/shared.php); this says it before a deploy is
# tried — the same paths, the same way out.
_as_sqlite_check() {   # <app> <kind> <env text>
    local app="$1" kind="$2" text="$3" path="" where="" url rel d
    case "$kind" in laravel|rust|go|symfony) ;; *) return 0 ;; esac
    if [[ "$kind" == "laravel" && "$(_as_env "$text" DB_CONNECTION)" == "sqlite" ]]; then
        path=$(_as_env "$text" DB_DATABASE); where="DB_DATABASE"
        [[ "$path" == ":memory:" ]] && return 0
        [[ -n "$path" ]] || path="database/database.sqlite"
    else
        url=$(_as_env "$text" DATABASE_URL); [[ -n "$url" ]] || url=$(_as_env "$text" DB_URL)
        [[ "${url,,}" =~ ^sqlite3?: ]] || return 0
        path="${url#*:}"; path="${path%%[?#]*}"
        [[ -z "$path" || "$path" == *":memory:"* || "${url,,}" == *"mode=memory"* ]] && return 0
        path="${path//%kernel.project_dir%//home/${app}/current}"
        [[ "$path" == //* ]] && path="${path#//}"
        while [[ "$path" == *//* ]]; do path="${path//\/\//\/}"; done
        where="DATABASE_URL"
    fi
    if [[ "$path" == /* ]]; then
        case "$path" in
            "/home/${app}/current/"*) rel="${path#"/home/${app}/current/"}" ;;
            "/home/${app}/releases/"*/*) rel="${path#"/home/${app}/releases/"}"; rel="${rel#*/}" ;;
            *) return 0 ;;
        esac
    else
        rel="${path#./}"
    fi
    [[ -n "$rel" ]] || return 0
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        [[ "$rel" == "$d" || "$rel" == "$d/"* ]] && return 0
    done < <(shared_default_dirs "$kind" "$(app_get "$app" docroot 2>/dev/null || true)"; app_get "$app" shared_dirs 2>/dev/null | tr ',' '\n')
    local keep="in storage/"
    case "$kind" in
        laravel) keep="in storage/: DB_DATABASE=/home/${app}/shared/storage/$(basename "$rel")" ;;
        rust)    keep="in storage/: DATABASE_URL=sqlite://storage/$(basename "$rel")?mode=rwc" ;;
        go)      keep="in storage/: DATABASE_URL=sqlite:storage/$(basename "$rel")" ;;
        symfony) keep="in a shared directory: cipi app edit ${app} --shared-dirs=var/data" ;;
    esac
    d=$(dirname "$rel")
    [[ "$kind" != "symfony" && "$d" != "." ]] && keep+=", or share its directory: cipi app edit ${app} --shared-dirs=${d}"
    _as_check crit "database" "the SQLite database (${where}) is ${rel}, inside the release: the next deploy would start without it, and Cipi stops the deploy — keep it ${keep}"
}

app_status_json() {   # <app>
    local app="$1" kind text sched procs dbs vk checks
    kind=$(shared_kind_of_app "$app")
    case "$kind" in
        symfony) text=$(app_read "$app" "/home/${app}/shared/.env.local" 2>/dev/null || true) ;;
        custom)  text="" ;;
        *)       text=$(app_read "$app" "/home/${app}/shared/.env" 2>/dev/null || true) ;;
    esac
    sched=$(_as_scheduler "$app" "$kind")
    procs=$(_as_processes "$app")
    dbs=$(_as_databases "$app" "$kind")
    vk=$(_as_valkey "$app" "$text")
    checks=$(_as_checks "$app" "$kind" "$text" "$procs" "$vk" "$sched" | jq -cs . 2>/dev/null) || checks='[]'
    [[ -n "$checks" ]] || checks='[]'
    jq -n --arg app "$app" --arg kind "$kind" --arg env "$(app_env_label "$app" 2>/dev/null || echo production)" \
        --argjson sched "$sched" --argjson procs "$procs" --argjson dbs "$dbs" --argjson vk "$vk" --argjson checks "$checks" '
        {app: $app, kind: $kind, env: $env, checked_at: (now | todate),
         scheduler: $sched, processes: $procs, databases: $dbs, valkey: $vk, checks: $checks,
         summary: {crit: ([$checks[] | select(.level == "crit")] | length),
                   warn: ([$checks[] | select(.level == "warn")] | length)}}'
}

_as_bytes() {   # <bytes|null>
    local b="$1"
    [[ "$b" =~ ^[0-9]+$ ]] || { echo "—"; return 0; }
    if   (( b >= 1073741824 )); then awk -v b="$b" 'BEGIN { printf "%.1f GB", b / 1073741824 }'
    elif (( b >= 1048576 ));    then awk -v b="$b" 'BEGIN { printf "%.1f MB", b / 1048576 }'
    elif (( b >= 1024 ));       then awk -v b="$b" 'BEGIN { printf "%.0f KB", b / 1024 }'
    else echo "${b} B"; fi
}

app_status_cmd() {
    local app="${1:-}"; shift || true
    [[ -n "$app" && "$app" != --* ]] || { error "Usage: cipi app status <app> [--json]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"
    local j; j=$(app_status_json "$app")
    if [[ "${ARG_json:-}" == "true" ]]; then printf '%s\n' "$j"; return 0; fi

    echo -e "\n${BOLD}Status — ${app}${NC} ${DIM}($(jq -r .kind <<< "$j"), $(jq -r .env <<< "$j"))${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local st; st=$(jq -r .scheduler.state <<< "$j")
    case "$st" in
        ok)      printf "  %-11s ${GREEN}%s${NC} ${DIM}last run %s s ago${NC}\n" "Scheduler" "running" "$(jq -r .scheduler.age_seconds <<< "$j")" ;;
        late)    printf "  %-11s ${YELLOW}%s${NC} ${DIM}last run %s min ago${NC}\n" "Scheduler" "late" "$(( $(jq -r .scheduler.age_seconds <<< "$j") / 60 ))" ;;
        failing) printf "  %-11s ${RED}%s${NC} ${DIM}last exit %s${NC}\n" "Scheduler" "failing" "$(jq -r .scheduler.last_exit <<< "$j")" ;;
        waiting) printf "  %-11s ${CYAN}%s${NC} ${DIM}on, no run recorded yet${NC}\n" "Scheduler" "on" ;;
        off)     printf "  %-11s ${DIM}%s${NC}\n" "Scheduler" "off" ;;
        *)       printf "  %-11s ${DIM}%s${NC}\n" "Scheduler" "—" ;;
    esac
    local name role state
    if [[ "$(jq 'length' <<< "$(jq -c .processes <<< "$j")")" -gt 0 ]]; then
        while IFS=$'\t' read -r name role state; do
            case "$state" in RUNNING) state="${GREEN}${state}${NC}" ;; STARTING) state="${CYAN}${state}${NC}" ;; STOPPED) state="${DIM}${state}${NC}" ;; *) state="${RED}${state}${NC}" ;; esac
            printf "  %-11s %-28s %b\n" "$role" "$name" "$state"
        done < <(jq -r '.processes[] | "\(.name)\t\(.role)\t\(.state)"' <<< "$j")
    else
        printf "  %-11s ${DIM}%s${NC}\n" "Processes" "none"
    fi
    local n e b t
    while IFS=$'\t' read -r n e b t; do
        printf "  %-11s %-28s %s ${DIM}%s tables${NC}\n" "Database" "${n} (${e})" "$(_as_bytes "$b")" "$t"
    done < <(jq -r '.databases[] | select((.at // "") == "") | "\(.name)\t\(.engine)\t\(.bytes // "")\t\(.tables // "—")"' <<< "$j")
    while IFS=$'\t' read -r n e b t; do
        if [[ "$e" == "sqlite" ]]; then printf "  %-11s %-28s %s ${DIM}~/%s${NC}\n" "Database" "SQLite" "$(_as_bytes "$b")" "$n"
        else printf "  %-11s %-28s ${DIM}on %s, not on this server${NC}\n" "Database" "${n} (${e})" "${t:-?}"; fi
    done < <(jq -r '.databases[] | select((.at // "") != "") | "\(.name // "—")\t\(.engine)\t\(.bytes // "-")\t\(.host // "")"' <<< "$j")
    case "$(jq -r .valkey.target <<< "$j")" in
        own|shared) printf "  %-11s %-28s %s ${DIM}%s keys%s${NC}\n" "Valkey" "$(jq -r '.valkey.target + " :" + (.valkey.port | tostring)' <<< "$j")" \
                        "$(_as_bytes "$(jq -r '.valkey.used_memory // ""' <<< "$j")")" "$(jq -r '.valkey.keys // "—"' <<< "$j")" \
                        "$([[ "$(jq -r .valkey.target <<< "$j")" == shared ]] && echo ", the server's shared instance")" ;;
        *) printf "  %-11s ${DIM}%s${NC}\n" "Valkey" "$(jq -r .valkey.target <<< "$j")" ;;
    esac
    echo ""
    local lvl chk msg
    if [[ "$(jq '.checks | length' <<< "$j")" -eq 0 ]]; then
        echo -e "  ${GREEN}✓${NC} Nothing to report"
    else
        while IFS=$'\t' read -r lvl chk msg; do
            case "$lvl" in
                crit) echo -e "  ${RED}✗${NC} ${msg}" ;;
                warn) echo -e "  ${YELLOW}!${NC} ${msg}" ;;
                *)    echo -e "  ${DIM}i ${msg}${NC}" ;;
            esac
        done < <(jq -r '.checks | sort_by(if .level == "crit" then 0 elif .level == "warn" then 1 else 2 end)[] | "\(.level)\t\(.check)\t\(.message)"' <<< "$j")
    fi
    echo ""
}
