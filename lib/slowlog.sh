#!/bin/bash
#############################################
# Cipi — the slow query log of MariaDB or MySQL, and what it says of each app
#
#   cipi db slowlog [status] [--json]
#   cipi db slowlog on [--seconds=1] [--no-index]
#   cipi db slowlog off
#   cipi db slowlog digest [<app>] [--db=<name>] [--range=1h|24h|7d|all] [--top=10] [--json]
#   cipi db slowlog clear
#
# One log for the server (that is how the database server keeps it), turned
# on without a restart and kept on across restarts by a file of Cipi's in the
# server's configuration. --seconds: a query that takes longer is written
# down. --no-index: also the ones that read a table without an index, however
# fast they were today.
#
# The digest is what the log is for: queries that differ only by their
# values are one; for each, how many times, how long in all and at worst, how
# many rows read for the rows returned — by database, and so by app. It shows
# the shape of a query, never its values: a slow log holds whatever the
# application sent.
#
# PostgreSQL keeps its slow statements in its own log (log_min_duration_statement):
# not read here.
#############################################

[[ -z "${SLOWLOG_FILE:-}" ]]      && readonly SLOWLOG_FILE="/var/log/mysql/cipi-slow.log"
[[ -z "${SLOWLOG_PY:-}" ]]        && readonly SLOWLOG_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-slowlog.py"
[[ -z "${SLOWLOG_LOGROTATE:-}" ]] && readonly SLOWLOG_LOGROTATE="/etc/logrotate.d/cipi-slowlog"

declare -f _db_mysql_etc >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"

_slowlog_cnf() {
    if [[ "$(db_mysql_flavor)" == "mysql" ]]; then echo "$(_db_mysql_etc)/mysql.conf.d/60-cipi-slowlog.cnf"; else echo "$(_db_mysql_etc)/mariadb.conf.d/60-cipi-slowlog.cnf"; fi
}
_slowlog_sql() { _db_mariadb_exec -N -B -e "$1" 2>/dev/null; }
slowlog_enabled() { [[ -f "$(_slowlog_cnf)" ]] && grep -qE '^slow_query_log\s*=\s*1' "$(_slowlog_cnf)" 2>/dev/null; }
_slowlog_setting() { sed -n -E "s/^${1}\s*=\s*(.*)\$/\1/p" "$(_slowlog_cnf)" 2>/dev/null | head -1; }
_slowlog_need_server() {
    db_engine_is_installed mariadb 2>/dev/null || { error "The slow query log is MariaDB's and MySQL's: neither is installed on this server (PostgreSQL keeps its own: log_min_duration_statement)"; exit 1; }
}

# {"<database>": "<app>"}: the databases of each app — its own, and the ones linked to it.
_slowlog_dbmap() {
    local out='{}' a db
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        out=$(jq -c --arg d "$a" --arg a "$a" '.[$d] = $a' <<< "$out")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    while IFS=$'\t' read -r db a; do
        [[ -n "$db" && -n "$a" ]] && out=$(jq -c --arg d "$db" --arg a "$a" '.[$d] = $a' <<< "$out")
    done < <(vault_read databases.json 2>/dev/null | jq -r '(.mariadb // {}) | to_entries[] | select(.value.app != null) | [.key, .value.app] | @tsv' 2>/dev/null || true)
    printf '%s\n' "$out"
}

slowlog_status_json() {
    local on=false secs noidx=false size=0 live=""
    slowlog_enabled && on=true
    secs=$(_slowlog_setting long_query_time); [[ "$(_slowlog_setting log_queries_not_using_indexes)" == 1 ]] && noidx=true
    [[ -f "$SLOWLOG_FILE" ]] && size=$(stat -c %s "$SLOWLOG_FILE" 2>/dev/null || echo 0)
    live=$(_slowlog_sql "SELECT @@GLOBAL.slow_query_log" 2>/dev/null || true)
    jq -n --argjson on "$on" --arg s "${secs:-1}" --argjson n "$noidx" --arg f "$SLOWLOG_FILE" --argjson size "${size:-0}" --arg live "$live" --arg fl "$(db_mysql_flavor)" \
        '{enabled: $on, seconds: ($s | tonumber? // 1), not_using_indexes: $n, file: $f, size_bytes: $size, server: $fl,
          running: (if $live == "" then null else ($live == "1" or $live == "ON") end)}'
}

_slowlog_on() {
    unset ARG_seconds ARG_no_index 2>/dev/null || true; parse_args "$@"
    _slowlog_need_server
    local secs="${ARG_seconds:-$(_slowlog_setting long_query_time)}" noidx=0 f tmp
    secs="${secs:-1}"
    [[ "$secs" =~ ^[0-9]{1,3}(\.[0-9]{1,3})?$ ]] && awk -v s="$secs" 'BEGIN { exit !(s >= 0.05 && s <= 600) }' || { error "--seconds is 0.05 to 600: how long a query takes before it is written down (1, 0.5, 2)"; exit 1; }
    [[ "${ARG_no_index:-}" == true ]] && noidx=1
    f=$(_slowlog_cnf)
    install -d -m 755 "$(dirname "$f")" "$(dirname "$SLOWLOG_FILE")" 2>/dev/null || true
    id mysql >/dev/null 2>&1 && chown mysql:adm "$(dirname "$SLOWLOG_FILE")" 2>/dev/null || true
    tmp=$(mktemp) || exit 1
    printf '%s\n' "# Managed by Cipi (cipi db slowlog) — do not edit." "[mysqld]" "slow_query_log = 1" "slow_query_log_file = ${SLOWLOG_FILE}" "long_query_time = ${secs}" "log_queries_not_using_indexes = ${noidx}" > "$tmp"
    install -m 644 "$tmp" "$f" && rm -f "$tmp" || { rm -f "$tmp"; error "Could not write ${f}"; exit 1; }
    # Now, without a restart: the file above is for the next one.
    if ! _slowlog_sql "SET GLOBAL slow_query_log_file = '${SLOWLOG_FILE}'; SET GLOBAL long_query_time = ${secs}; SET GLOBAL log_queries_not_using_indexes = ${noidx}; SET GLOBAL slow_query_log = 1;" >/dev/null; then
        rm -f "$f"
        error "The database server refused it — nothing is changed (is it running? cipi service status)"; exit 1
    fi
    printf '%s\n' "# Cipi — the slow query log (cipi db slowlog)" "${SLOWLOG_FILE} {" "    weekly" "    rotate 4" "    missingok" "    notifempty" "    compress" "    delaycompress" "    copytruncate" "}" > "$SLOWLOG_LOGROTATE" 2>/dev/null || true
    log_action "DB SLOWLOG: on (${secs}s$([[ "$noidx" == 1 ]] && echo ", and queries without an index" || true))"
    success "The slow query log is on: a query that takes more than ${secs}s is written down$([[ "$noidx" == 1 ]] && echo ", and the ones that use no index" || true) — cipi db slowlog digest"
    echo -e "  ${DIM}New connections follow at once; a connection already open (a queue worker) keeps its old limit until it reconnects.${NC}"
}

_slowlog_off() {
    _slowlog_need_server
    slowlog_enabled || { info "The slow query log is off already"; return 0; }
    _slowlog_sql "SET GLOBAL slow_query_log = 0;" >/dev/null || warn "The database server did not answer: it stops writing at its next restart"
    rm -f "$(_slowlog_cnf)"
    log_action "DB SLOWLOG: off"
    success "The slow query log is off. What it wrote stays in ${SLOWLOG_FILE} (cipi db slowlog clear empties it)"
}

_slowlog_since() {   # <range> → epoch, 0 for all
    local now; now=$(date +%s)
    case "${1:-24h}" in
        1h) echo $(( now - 3600 )) ;; 6h) echo $(( now - 21600 )) ;; 24h) echo $(( now - 86400 )) ;; 7d) echo $(( now - 604800 )) ;; 30d) echo $(( now - 2592000 )) ;; all) echo 0 ;;
        *) return 1 ;;
    esac
}

slowlog_digest_json() {   # <since> <top> [dbs]
    local files="$SLOWLOG_FILE" f
    # The rotated ones too, when the range reaches back.
    for f in "${SLOWLOG_FILE}.1" "${SLOWLOG_FILE}.2.gz" "${SLOWLOG_FILE}.3.gz" "${SLOWLOG_FILE}.4.gz"; do [[ -f "$f" ]] && files+=",${f}"; done
    python3 -I "$SLOWLOG_PY" digest "$files" "$1" "$2" "$(_slowlog_dbmap)" "${3:-}"
}

_slowlog_digest() {
    local app="" a
    for a in "$@"; do [[ "$a" != --* && -z "$app" ]] && app="$a"; done
    unset ARG_db ARG_range ARG_top 2>/dev/null || true; parse_args "$@"
    local range="${ARG_range:-24h}" top="${ARG_top:-10}" since dbs="" j
    since=$(_slowlog_since "$range") || { error "--range is one of: 1h, 6h, 24h, 7d, 30d, all"; exit 1; }
    [[ "$top" =~ ^[0-9]{1,3}$ ]] && (( top >= 1 && top <= 200 )) || { error "--top is 1 to 200"; exit 1; }
    if [[ -n "$app" ]]; then
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        dbs=$(_slowlog_dbmap | jq -r --arg a "$app" '[to_entries[] | select(.value == $a) | .key] | join(",")')
    elif [[ -n "${ARG_db:-}" ]]; then
        [[ "$ARG_db" =~ ^[A-Za-z0-9_]{1,64}$ ]] || { error "--db is the name of a database"; exit 1; }
        dbs="$ARG_db"
    fi
    [[ -f "$SLOWLOG_FILE" ]] || { [[ " $* " == *" --json "* ]] && { jq -n '{queries: 0, seconds: 0, shapes: 0, databases: [], top: [], from: null, to: null}'; return 0; }
        info "Nothing written yet$(slowlog_enabled || echo ": the slow query log is off — cipi db slowlog on")"; return 0; }
    j=$(slowlog_digest_json "$since" "$top" "$dbs") || { error "The slow query log could not be read"; exit 1; }
    j=$(jq -c --arg r "$range" --arg a "$app" '{range: $r, app: (if $a == "" then null else $a end)} + .' <<< "$j")
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Slow queries${NC}${app:+ of ${app}} — ${range}"
    if [[ "$(jq '.queries' <<< "$j")" == 0 ]]; then echo -e "  None.$(slowlog_enabled || echo "  (the log is off: cipi db slowlog on)")\n"; return 0; fi
    echo -e "  $(jq -r '"\(.queries) slow queries, \(.seconds)s in all, \(.shapes) different one(s)"' <<< "$j")"
    [[ -z "$app" ]] && jq -r '.databases[] | "  \(.database // "(no database)")\(if .app and .app != .database then " (" + .app + ")" else "" end): \(.queries) queries, \(.seconds)s"' <<< "$j"
    echo ""
    jq -r '.top[] | [(.seconds | tostring), (.count | tostring), (.avg_seconds | tostring), (.max_seconds | tostring), (.rows_examined_avg | tostring), (.database // "-"), .query, (.hint // "")] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r tot n avg max ex db q hint; do
            printf "  %8ss  %5s×  avg %ss, worst %ss, ~%s rows read  [%s]\n" "$tot" "$n" "$avg" "$max" "$ex" "$db"
            echo "      ${q:0:230}"
            [[ -n "$hint" ]] && echo -e "      ${YELLOW}${hint}${NC}"
        done
    echo -e "\n  ${DIM}The shape of each query, without its values. EXPLAIN it in the app: cipi app tinker, or the database's own client.${NC}\n"
}

_slowlog_status() {
    local j; j=$(slowlog_status_json)
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Slow query log${NC} ($(db_mysql_label 2>/dev/null || echo MariaDB))"
    if [[ "$(jq -r '.enabled' <<< "$j")" == true ]]; then
        printf "  %-8s %s\n" "State" "on — queries over $(jq -r '.seconds' <<< "$j")s$(jq -r 'if .not_using_indexes then ", and the ones that use no index" else "" end' <<< "$j")" "File" "$(jq -r '.file' <<< "$j") ($(( $(jq -r '.size_bytes' <<< "$j") / 1024 )) KB)"
        [[ "$(jq -r '.running' <<< "$j")" == false ]] && warn "The file says on, the server says off: cipi db slowlog on"
    else
        printf "  %-8s %s\n" "State" "off — cipi db slowlog on [--seconds=1]"
    fi
    echo -e "  ${DIM}cipi db slowlog digest [<app>] [--range=24h]${NC}\n"
}

slowlog_command() {
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status) _slowlog_status "$@" ;;
        on)     _slowlog_on "$@" ;;
        off)    _slowlog_off ;;
        digest|top) _slowlog_digest "$@" ;;
        clear)
            [[ -f "$SLOWLOG_FILE" ]] || { info "Nothing to empty"; return 0; }
            : > "$SLOWLOG_FILE" || { error "Could not empty ${SLOWLOG_FILE}"; exit 1; }
            log_action "DB SLOWLOG: cleared"; success "The slow query log is emptied" ;;
        *) error "Use: cipi db slowlog [status] | on [--seconds=1] [--no-index] | off | digest [<app>] [--range=24h] [--top=10] | clear"; exit 1 ;;
    esac
}
