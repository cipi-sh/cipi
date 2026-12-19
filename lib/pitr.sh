#!/bin/bash
#############################################
# Cipi — point-in-time recovery of a MariaDB or MySQL database
#
#   cipi db pitr [status] [--json]
#   cipi db pitr on [--days=7] [--yes]
#   cipi db pitr off [--restart] [--purge] [--yes]
#   cipi db pitr base [<database>]
#   cipi db pitr points <database> [--json]
#   cipi db pitr recover <database> --to='YYYY-MM-DD HH:MM:SS' | --ago=15m [--as=<new name>] [--skip-refused] [--json]
#
# A backup brings a database back to the night it was made. This brings it
# back to a minute: the one before the migration that went wrong, the DELETE
# without its WHERE, the DROP.
#
# How: the database server writes every change to its binary log; each night
# Cipi takes a base of every database — a dump that knows where in that log
# it was taken. To recover, the newest base before the moment asked is loaded
# and the log is replayed on it up to that moment.
#
# Always into a new database. The one in use is never touched: the copy sits
# beside it, with a user of its own, to look at, to take rows from, or to
# point the app at. A database that was dropped is recovered the same way.
#
# The replay runs as a user made for it, who can write the new database and
# nothing else. The log holds what was done to <database>, and a statement in
# it that names a database outright (ALTER TABLE shop.orders …) would be run
# on the one in use: that user is refused, and the recovery stops there —
# --skip-refused goes past such statements and lists them.
#
# The cost: the binary log (kept --days + 2 days) and the bases (one a night
# per database, kept --days) take disk; every write is also written to the
# log. `on` restarts MariaDB once (MySQL writes its binary log already).
# PostgreSQL has its own (WAL archiving): not managed here.
#############################################

[[ -z "${PITR_DIR:-}" ]]  && readonly PITR_DIR="/var/lib/cipi/pitr"
[[ -z "${PITR_CRON:-}" ]] && readonly PITR_CRON="/etc/cron.d/cipi-pitr"
[[ -z "${PITR_MAX_DAYS:-}" ]] && readonly PITR_MAX_DAYS=35

declare -f _db_mysql_etc >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"

_pitr_cnf() {
    if [[ "$(db_mysql_flavor)" == "mysql" ]]; then echo "$(_db_mysql_etc)/mysql.conf.d/60-cipi-pitr.cnf"; else echo "$(_db_mysql_etc)/mariadb.conf.d/60-cipi-pitr.cnf"; fi
}
_pitr_state() { vault_read pitr.json 2>/dev/null | jq -c 'if type == "object" then . else {} end' 2>/dev/null || echo '{}'; }
pitr_enabled() { [[ "$(_pitr_state | jq -r '.enabled // false')" == true ]]; }
_pitr_days() { local d; d=$(_pitr_state | jq -r '.days // 7'); [[ "$d" =~ ^[0-9]+$ ]] && echo "$d" || echo 7; }
_pitr_sql() { _db_mariadb_exec -N -B -e "$1" 2>/dev/null; }
_pitr_is_json() { [[ " $* " == *" --json "* ]]; }
_pitr_need_server() {
    db_engine_is_installed mariadb 2>/dev/null || { error "Point-in-time recovery here is MariaDB's and MySQL's: neither is installed on this server (PostgreSQL has its own: WAL archiving)"; exit 1; }
}
_pitr_bin() {   # dump | binlog — the program of this server's flavor
    local a b
    case "$1" in dump) a=mariadb-dump; b=mysqldump ;; binlog) a=mariadb-binlog; b=mysqlbinlog ;; esac
    if [[ "$(db_mysql_flavor)" != "mysql" ]] && command -v "$a" >/dev/null 2>&1; then echo "$a"; else echo "$b"; fi
}
_pitr_restart() {
    if [[ -n "${PITR_RESTART_CMD:-}" ]]; then bash -c "$PITR_RESTART_CMD" >/dev/null 2>&1; else systemctl restart "$(_db_server_unit "$(db_mysql_flavor)")" >/dev/null 2>&1; fi
}
_pitr_iso() { date -d "@${1}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null; }
# The databases a base is taken of: every one on this server (the ones kept on RDS are not here).
_pitr_databases() {
    local d
    while IFS= read -r d; do
        validate_db_name "$d" || continue
        _db_on_rds mariadb "$d" >/dev/null 2>&1 && continue
        echo "$d"
    done < <(db_list_databases mariadb 2>/dev/null || true)
}
# The bases of a database, oldest first: one JSON object per line.
_pitr_bases() {   # <db>
    local f
    for f in "${PITR_DIR}/${1}"/*.json; do [[ -f "$f" && -s "${f%.json}.sql.gz" ]] && jq -c . "$f" 2>/dev/null; done | jq -sc 'sort_by(.at) | .[]' 2>/dev/null || true
}
_pitr_binlogs() { _pitr_sql "SHOW BINARY LOGS" | awk '{print $1 "\t" $2}'; }

# One base: a dump of the database as one moment saw it, and where in the binary log that moment is.
_pitr_base_one() {   # <db> — its id on stdout
    local db="$1" id dir tmp err dbr rc coords file pos at flag bytes
    id=$(date +%Y%m%d-%H%M%S); dir="${PITR_DIR}/${db}"
    install -d -m 700 "$PITR_DIR" "$dir" || return 1
    tmp="${dir}/.${id}.part"; err=$(mktemp); at=$(date +%s)
    dbr=$(db_get_root_password mariadb)
    flag="--master-data=2"; [[ "$(db_mysql_flavor)" == "mysql" ]] && flag="--source-data=2"
    rc=0
    db_mysql_as_root "$dbr" "$(_pitr_bin dump)" --single-transaction --routines --triggers --events --hex-blob "$flag" "$db" 2>"$err" | gzip > "$tmp" || rc=$?
    if [[ "$rc" != 0 || ! -s "$tmp" ]]; then echo "$(head -c 300 "$err" | tr '\n' ' ')" >&2; rm -f "$tmp" "$err"; return 1; fi
    rm -f "$err"
    coords=$( { zcat "$tmp" 2>/dev/null || true; } | head -n 120 | grep -m1 -oE "(MASTER|SOURCE)_LOG_FILE='[^']+', *(MASTER|SOURCE)_LOG_POS=[0-9]+" || true)
    file=$(sed -n -E "s/.*_LOG_FILE='([^']+)'.*/\1/p" <<< "$coords"); pos=$(sed -n -E 's/.*_LOG_POS=([0-9]+).*/\1/p' <<< "$coords")
    if [[ ! "$file" =~ ^[A-Za-z0-9._-]+$ || ! "$pos" =~ ^[0-9]+$ ]]; then echo "the dump does not say where in the binary log it was taken" >&2; rm -f "$tmp"; return 1; fi
    mv -f "$tmp" "${dir}/${id}.sql.gz"; chmod 600 "${dir}/${id}.sql.gz"
    bytes=$(stat -c %s "${dir}/${id}.sql.gz" 2>/dev/null || echo 0)
    jq -n --arg id "$id" --arg db "$db" --argjson at "$at" --arg f "$file" --argjson p "$pos" --argjson b "$bytes" '{id: $id, database: $db, at: $at, file: $f, pos: $p, bytes: $b}' > "${dir}/${id}.json"; chmod 600 "${dir}/${id}.json"
    echo "$id"
}

# Bases older than the days asked go — but the newest of them stays: it is what the oldest day recovers from.
_pitr_prune() {   # <db> <exists true|false>
    local db="$1" exists="$2" cut keep id at
    cut=$(( $(date +%s) - $(_pitr_days) * 86400 ))
    if [[ "$exists" == true ]]; then keep=$(_pitr_bases "$db" | jq -sr --argjson c "$cut" '[.[] | select(.at < $c)] | last | .id // ""'); else keep=""; cut=$(( cut - 172800 )); fi
    while IFS=$'\t' read -r id at; do
        [[ "$id" =~ ^[0-9]{8}-[0-9]{6}$ ]] || continue
        (( at < cut )) && [[ "$id" != "$keep" ]] && rm -f "${PITR_DIR:?}/${db}/${id}.sql.gz" "${PITR_DIR:?}/${db}/${id}.json"
    done < <(_pitr_bases "$db" | jq -r '[.id, .at] | @tsv')
    rmdir "${PITR_DIR}/${db}" 2>/dev/null || true
}

_pitr_base() {
    local only="" a scheduled=false
    for a in "$@"; do case "$a" in --scheduled) scheduled=true ;; --*) ;; *) only="$a" ;; esac; done
    _pitr_need_server
    pitr_enabled || { [[ "$scheduled" == true ]] && return 0; error "Point-in-time recovery is off: cipi db pitr on"; exit 1; }
    [[ "$(_pitr_sql 'SELECT @@log_bin')" == 1 ]] || { error "The database server is not writing its binary log: cipi db pitr on"; exit 1; }
    [[ -z "$only" ]] || { validate_db_name "$only" && db_database_exists mariadb "$only"; } || { error "No database '${only}' on this server"; exit 1; }
    local db id why ok=0 bad=0 failed="" have
    have=$(_pitr_databases)
    while IFS= read -r db; do
        [[ -n "$db" ]] || continue
        [[ -z "$only" || "$db" == "$only" ]] || continue
        if id=$(_pitr_base_one "$db" 2>"${PITR_DIR}/.err"); then
            ok=$((ok + 1)); [[ "$scheduled" == true ]] || echo -e "  ${GREEN}✓${NC} ${db}: base ${id} ($(numfmt --to=iec "$(stat -c %s "${PITR_DIR}/${db}/${id}.sql.gz" 2>/dev/null || echo 0)" 2>/dev/null || echo "?"))"
        else
            why=$(head -c 300 "${PITR_DIR}/.err" 2>/dev/null | tr '\n' ' '); bad=$((bad + 1)); failed+="${db}: ${why}\n"
            [[ "$scheduled" == true ]] || echo -e "  ${RED}✗${NC} ${db}: ${why}"
        fi
        _pitr_prune "$db" true
    done <<< "$have"
    rm -f "${PITR_DIR}/.err"
    # A database that is gone keeps its bases while they can still be used: it is how it comes back.
    local d
    for d in "${PITR_DIR}"/*/; do d=$(basename "$d"); [[ -d "${PITR_DIR}/${d}" ]] && validate_db_name "$d" && ! grep -qx -- "$d" <<< "$have" && _pitr_prune "$d" false; done
    log_action "PITR: bases — ${ok} made, ${bad} failed"
    if (( bad > 0 )); then
        declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi point-in-time recovery: ${bad} base(s) failed on $(hostname)" "The base of these databases could not be made:\n\n${failed}\nThey can still be recovered from their last base, while the binary log reaches it: cipi db pitr" pitr_fail || true
        [[ "$scheduled" == true ]] || exit 1
    fi
    return 0
}

pitr_status_json() {
    local on=false logbin=0 fmt="" logs='[]' dbs='[]' db have exists app now bases
    pitr_enabled && on=true; now=$(date +%s)
    if db_engine_is_installed mariadb 2>/dev/null; then
        logbin=$(_pitr_sql 'SELECT @@log_bin' || true); fmt=$(_pitr_sql 'SELECT @@binlog_format' || true)
        [[ "$logbin" == 1 ]] && logs=$( { _pitr_binlogs 2>/dev/null || true; } | jq -Rnc '[inputs | split("\t") | select(length == 2) | {name: .[0], bytes: (.[1] | tonumber)}]' 2>/dev/null) && [[ -n "$logs" ]] || logs='[]'
    fi
    have=$(_pitr_databases)
    while IFS= read -r db; do
        [[ -n "$db" ]] || continue
        exists=false; grep -qx -- "$db" <<< "$have" && exists=true
        bases=$(_pitr_bases "$db" | jq -sc .); [[ "$exists" == true || "$bases" != "[]" ]] || continue
        app=$(db_linked_app mariadb "$db" 2>/dev/null || true); [[ -z "$app" ]] && app_exists "$db" 2>/dev/null && app="$db"
        dbs=$(jq -c --arg n "$db" --arg a "$app" --argjson e "$exists" --argjson b "$bases" --argjson l "$logs" --argjson now "$now" --argjson lb "$([[ "$logbin" == 1 ]] && echo true || echo false)" '
            ([$b[] | select(.file as $f | any($l[]; .name == $f))]) as $usable
            | . + [{name: $n, app: (if $a == "" then null else $a end), exists: $e, bases: ($b | length), bytes: ([$b[].bytes] | add // 0),
                    last_base_at: ($b | last | .at // null), from: ($usable | first | .at // null), to: (if ($usable | length) > 0 and $lb then $now else null end)}]' <<< "$dbs")
    done < <( { echo "$have"; for db in "${PITR_DIR}"/*/; do [[ -d "$db" ]] && basename "$db"; done; } | grep -E '^[a-z][a-z0-9_]{1,63}$' | sort -u)
    jq -n --argjson on "$on" --argjson st "$(_pitr_state)" --arg fl "$(db_mysql_flavor)" --arg lb "${logbin:-0}" --arg fmt "$fmt" --argjson l "$logs" --argjson d "$dbs" --argjson c "$([[ -f "$PITR_CRON" ]] && echo true || echo false)" \
        --argjson inst "$(db_engine_is_installed mariadb 2>/dev/null && echo true || echo false)" --argjson cnf "$([[ -f "$(_pitr_cnf)" ]] && echo true || echo false)" '
        {enabled: $on, installed: $inst, flavor: $fl, days: ($st.days // 7), since: ($st.since // null), log_bin: ($lb == "1"), binlog_format: (if $fmt == "" then null else $fmt end),
         restart_needed: ($inst and (($on and $lb != "1") or (($on | not) and $lb == "1" and $fl != "mysql" and ($cnf | not) and ($st.since != null)))),
         cron: $c, binlogs: {count: ($l | length), bytes: ([$l[].bytes] | add // 0)}, bases_bytes: ([$d[].bytes] | add // 0), databases: $d}'
}

_pitr_status() {
    local j; j=$(pitr_status_json)
    if _pitr_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo ""
    if [[ "$(jq -r '.installed' <<< "$j")" != true ]]; then echo -e "  Point-in-time recovery is for MariaDB and MySQL: neither is installed on this server.\n"; return 0; fi
    if [[ "$(jq -r '.enabled' <<< "$j")" != true ]]; then
        echo -e "  Point-in-time recovery is ${BOLD}off${NC}: ${CYAN}cipi db pitr on${NC} [--days=7]"
        [[ "$(jq -r '.restart_needed' <<< "$j")" == true ]] && echo -e "  ${DIM}The database server still writes its binary log: it stops at its next restart (cipi db pitr off --restart).${NC}"
        echo ""; return 0
    fi
    echo -e "  Point-in-time recovery is ${GREEN}on${NC}: any minute of the last $(jq -r '.days' <<< "$j") days, of every database"
    printf "  %-12s %s\n" "Binary log" "$(jq -r '"\(.binlogs.count) file(s), "' <<< "$j")$(numfmt --to=iec "$(jq -r '.binlogs.bytes' <<< "$j")" 2>/dev/null || echo "?")" "Bases" "$(numfmt --to=iec "$(jq -r '.bases_bytes' <<< "$j")" 2>/dev/null || echo "?"), one a night per database"
    [[ "$(jq -r '.restart_needed' <<< "$j")" == true ]] && echo -e "  ${YELLOW}The database server is not writing its binary log: nothing can be recovered until it does (cipi db pitr on).${NC}"
    echo ""
    printf "  %-26s %-12s %-6s %-21s %s\n" "DATABASE" "APP" "BASES" "FROM" "TO"
    jq -r '.databases[] | [.name + (if .exists then "" else " (dropped)" end), (.app // "-"), (.bases | tostring), (if .from then (.from | localtime | strftime("%Y-%m-%d %H:%M:%S")) else "nothing yet" end), (if .to then "now" else "-" end)] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r n a b f t; do printf "  %-26s %-12s %-6s %-21s %s\n" "$n" "$a" "$b" "$f" "$t"; done
    echo -e "\n  ${DIM}cipi db pitr recover <database> --to='YYYY-MM-DD HH:MM:SS' (or --ago=15m) — always into a new database.${NC}\n"
}

_pitr_on() {
    unset ARG_days ARG_yes 2>/dev/null || true; parse_args "$@"
    _pitr_need_server
    local days="${ARG_days:-$(_pitr_days)}" flavor cnf logbin
    [[ "$days" =~ ^[0-9]{1,2}$ ]] && (( days >= 1 && days <= PITR_MAX_DAYS )) || { error "--days is how far back a database can be brought, 1 to ${PITR_MAX_DAYS}"; exit 1; }
    flavor=$(db_mysql_flavor); cnf=$(_pitr_cnf)
    logbin=$(_pitr_sql 'SELECT @@log_bin') || { error "$(db_mysql_label) does not answer"; exit 1; }
    if [[ "$logbin" != 1 && "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "$(db_mysql_label) restarts once to start writing its binary log — the apps are without their database for a few seconds: --yes to go ahead"; exit 1; }
        confirm "$(db_mysql_label) restarts once to start writing its binary log (a few seconds without the database). Go ahead?" || { info "Left as it is"; return 0; }
    fi
    mkdir -p "$(dirname "$cnf")"
    # Kept two days longer than the days asked: the oldest base in use is up to a day older than they are.
    if [[ "$flavor" == "mysql" ]]; then
        printf '%s\n' "# Managed by Cipi (cipi db pitr) — do not edit." "[mysqld]" "binlog_format = ROW" "binlog_expire_logs_seconds = $(( (days + 2) * 86400 ))" > "$cnf"
    else
        printf '%s\n' "# Managed by Cipi (cipi db pitr) — do not edit." "[mysqld]" "log_bin = cipi-bin" "binlog_format = ROW" "expire_logs_days = $(( days + 2 ))" "max_binlog_size = 256M" "server_id = 1" > "$cnf"
    fi
    chmod 644 "$cnf"
    if [[ "$logbin" != 1 ]]; then
        step "Restarting $(db_mysql_label) to start its binary log..."
        _pitr_restart || true
        local i; for i in $(seq 1 30); do [[ "$(_pitr_sql 'SELECT @@log_bin' || true)" == 1 ]] && break; sleep 1; done
        if [[ "$(_pitr_sql 'SELECT @@log_bin' || true)" != 1 ]]; then
            rm -f "$cnf"; _pitr_restart || true
            error "$(db_mysql_label) did not come back writing its binary log — Cipi's settings are removed and it was restarted as it was"; exit 1
        fi
    else
        # Already writing it: the settings that can change while it runs, changed now.
        if [[ "$flavor" == "mysql" ]]; then _pitr_sql "SET GLOBAL binlog_expire_logs_seconds = $(( (days + 2) * 86400 ))" >/dev/null || true; else _pitr_sql "SET GLOBAL expire_logs_days = $(( days + 2 ))" >/dev/null || true; fi
    fi
    local st since; st=$(_pitr_state); since=$(jq -r 'if .enabled == true then .since else empty end' <<< "$st"); [[ -n "$since" ]] || since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    jq -c --argjson d "$days" --arg s "$since" '. + {enabled: true, days: $d, since: $s}' <<< "$st" | vault_write pitr.json
    install -d -m 700 "$PITR_DIR"
    printf '%s\n' "# Cipi — the nightly base of every database (cipi db pitr)" "17 1 * * * root /usr/local/bin/cipi db pitr base --scheduled >/dev/null 2>&1" > "$PITR_CRON"; chmod 644 "$PITR_CRON"
    log_action "PITR: on (${days} days)"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi point-in-time recovery turned on on $(hostname)" "Every database of this server can be brought back to any minute of the last ${days} days.\n\nServer: $(hostname)" pitr_config || true
    success "Point-in-time recovery is on: ${days} days"
    step "Taking the first base of every database..."
    _pitr_base || true
    echo -e "  ${DIM}From now, any minute: cipi db pitr recover <database> --to='YYYY-MM-DD HH:MM:SS'. A base each night at 01:17.${NC}"
    return 0
}

_pitr_off() {
    unset ARG_restart ARG_purge ARG_yes 2>/dev/null || true; parse_args "$@"
    local cnf; cnf=$(_pitr_cnf)
    if [[ "${ARG_purge:-}" == true && "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "--purge deletes every base: nothing can be recovered to a minute any more. --yes to go ahead"; exit 1; }
        confirm "Delete every base? Nothing can be recovered to a minute any more." || { info "Left as it is"; return 0; }
    fi
    pitr_enabled || [[ -f "$cnf" || -f "$PITR_CRON" || "${ARG_purge:-}" == true ]] || { info "Point-in-time recovery is off already"; return 0; }
    rm -f "$PITR_CRON" "$cnf"
    _pitr_state | jq -c '. + {enabled: false}' | vault_write pitr.json
    if [[ "${ARG_purge:-}" == true ]]; then
        local d; for d in "${PITR_DIR}"/*/; do [[ -d "$d" ]] && validate_db_name "$(basename "$d")" && rm -rf "${PITR_DIR:?}/$(basename "$d")"; done
    fi
    log_action "PITR: off$([[ "${ARG_purge:-}" == true ]] && echo ", bases deleted" || true)"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi point-in-time recovery turned off on $(hostname)" "Databases of this server can no longer be brought back to a minute$([[ "${ARG_purge:-}" == true ]] && echo "; the bases were deleted" || echo "; the bases already made stay until they are too old").\n\nServer: $(hostname)" pitr_config || true
    if [[ "$(db_mysql_flavor)" != "mysql" ]] && db_engine_is_installed mariadb 2>/dev/null && [[ "$(_pitr_sql 'SELECT @@log_bin' || true)" == 1 ]]; then
        if [[ "${ARG_restart:-}" == true ]]; then
            local bn; bn=$(_pitr_sql 'SELECT @@log_bin_basename' || true)
            _pitr_sql "RESET MASTER" >/dev/null || true
            _pitr_restart || warn "$(db_mysql_label) could not be restarted: systemctl status $(_db_server_unit "$(db_mysql_flavor)")"
            # The log Cipi's own settings named, once the server says it writes none: its last files.
            if [[ "$(basename "${bn:-x}")" == "cipi-bin" && -d "$(dirname "$bn")" && "$(_pitr_sql 'SELECT @@log_bin' || true)" == 0 ]]; then rm -f "${bn}".[0-9][0-9][0-9][0-9][0-9][0-9] "${bn}.index"; fi
            success "Point-in-time recovery is off; $(db_mysql_label) was restarted and no longer writes its binary log"
            [[ "${ARG_purge:-}" == true ]] || echo -e "  ${DIM}The bases that remain are plain dumps now (zcat <file> | mariadb <database>), in ${PITR_DIR}: off --purge deletes them.${NC}"
        else
            success "Point-in-time recovery is off"
            echo -e "  ${DIM}$(db_mysql_label) writes its binary log until its next restart: cipi db pitr off --restart does it now.${NC}"
        fi
    else
        success "Point-in-time recovery is off"
    fi
    return 0
}

_pitr_points_json() {   # <db>
    local db="$1" logs exists=false
    logs=$( { _pitr_binlogs 2>/dev/null || true; } | jq -Rnc '[inputs | split("\t") | select(length == 2) | .[0]]' 2>/dev/null) && [[ -n "$logs" ]] || logs='[]'
    db_database_exists mariadb "$db" 2>/dev/null && exists=true
    _pitr_bases "$db" | jq -sc --arg n "$db" --argjson e "$exists" --argjson l "$logs" --argjson now "$(date +%s)" '
        (map(. + {usable: (.file as $f | any($l[]; . == $f))})) as $b
        | {database: $n, exists: $e, from: ([$b[] | select(.usable)] | first | .at // null), to: (if any($b[]; .usable) then $now else null end), bases: [$b[] | {id, at, file, pos, bytes, usable}]}'
}

# What went wrong at line <n> of the replay: the file (its place in the list), where the statement ends in it, when it ran, its first words.
_pitr_locate() {   # <line>  (the replay on stdin)
    awk -v n="$1" '
        /^# at [0-9]+$/ { at = $3; buf = ""; next }
        /^#[0-9][0-9][0-9][0-9][0-9][0-9] +[0-9:]+ server id / { d = substr($1, 2); t = $2; if (length(t) == 7) t = "0" t; for (i = 1; i <= NF; i++) if ($i == "end_log_pos") e = $(i + 1); if ($0 ~ /\tStart: binlog v /) fi++; next }
        /^BINLOG / { inbl = 1; next }
        inbl { if ($0 ~ /\/\*!\*\/;$/) { inbl = 0; if (NR >= n) { buf = "(a change of rows)"; exit } } next }
        $0 == "/*!*/;" { if (NR >= n) exit; buf = ""; next }
        /^(SET |\/\*!|use |DELIMITER |#)/ { next }
        { buf = buf (buf == "" ? "" : " ") $0 }
        END { gsub(/[\t\r]/, " ", buf); printf "%d\t%s\t%s\t20%s-%s-%s %s\t%s\n", fi - 1, at, e, substr(d, 1, 2), substr(d, 3, 2), substr(d, 5, 2), t, substr(buf, 1, 300) }'
}

_pitr_recover() {
    local db="" a
    for a in "$@"; do [[ "$a" != --* && -z "$db" ]] && db="$a"; done
    unset ARG_to ARG_ago ARG_as ARG_skip_refused 2>/dev/null || true; parse_args "$@"
    _pitr_need_server
    local json=false; _pitr_is_json "$@" && json=true
    _pitr_say() { [[ "$json" == true ]] || step "$@"; }
    validate_db_name "$db" || { error "Use: cipi db pitr recover <database> --to='YYYY-MM-DD HH:MM:SS' | --ago=15m [--as=<new name>]"; exit 1; }
    local now target; now=$(date +%s)
    if [[ -n "${ARG_ago:-}" ]]; then
        [[ "$ARG_ago" =~ ^([0-9]{1,5})(m|h|d)$ ]] || { error "--ago is minutes, hours or days: --ago=15m, --ago=2h"; exit 1; }
        case "${BASH_REMATCH[2]}" in m) target=$(( now - BASH_REMATCH[1] * 60 )) ;; h) target=$(( now - BASH_REMATCH[1] * 3600 )) ;; d) target=$(( now - BASH_REMATCH[1] * 86400 )) ;; esac
    else
        [[ "${ARG_to:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[\ T][0-9]{2}:[0-9]{2}(:[0-9]{2})?$ ]] || { error "--to is a moment of this server's clock ($(date +%Z)): --to='$(date '+%Y-%m-%d %H:%M:%S')' — or --ago=15m"; exit 1; }
        target=$(date -d "${ARG_to/T/ }" +%s 2>/dev/null) || { error "--to: '${ARG_to}' is not a date"; exit 1; }
    fi
    (( target <= now )) || { error "--to is in the future: the server's clock says $(date '+%Y-%m-%d %H:%M:%S')"; exit 1; }
    local points base; points=$(_pitr_points_json "$db")
    [[ "$(jq '.bases | length' <<< "$points")" != 0 ]] || { error "No base of '${db}': nothing to recover it from (cipi db pitr)"; exit 1; }
    base=$(jq -c --argjson t "$target" '[.bases[] | select(.at <= $t)] | last // empty' <<< "$points")
    [[ -n "$base" ]] || { error "'${db}' can be brought back to any moment from $(_pitr_iso "$(jq -r '.bases[0].at' <<< "$points")"): $(_pitr_iso "$target") is before its first base"; exit 1; }
    [[ "$(jq -r '.usable' <<< "$base")" == true ]] || { error "The binary log that follows the base of $(_pitr_iso "$(jq -r '.at' <<< "$base")") is gone (it is kept $(( $(_pitr_days) + 2 )) days): '${db}' cannot be brought to $(_pitr_iso "$target")"; exit 1; }
    local new="${ARG_as:-}" stamp; stamp=$(date -d "@${target}" +%Y%m%d_%H%M%S)
    [[ -n "$new" ]] || new="${db:0:44}_at_${stamp}"
    validate_db_name "$new" || { error "--as is the name of the new database: lower-case letters, digits and _"; exit 1; }
    db_database_exists mariadb "$new" && { error "There is a database '${new}' already: the recovery is always into a new one (--as=<another name>)"; exit 1; }
    [[ "$(vault_read databases.json 2>/dev/null | jq -r --arg n "$new" '.mariadb[$n] != null' 2>/dev/null)" != true ]] || { error "Cipi knows a database '${new}' already (--as=<another name>)"; exit 1; }
    # MySQL's user names stop at 32 characters; MariaDB's are long enough for any database name.
    local user="$new"; [[ "$(db_mysql_flavor)" == "mysql" && ${#user} -gt 32 ]] && user="${new:0:32}"
    [[ "$(_pitr_sql "SELECT COUNT(*) FROM mysql.user WHERE user = '${user}'" || echo 0)" == 0 ]] || { error "There is a database user '${user}' already (--as=<another name>)"; exit 1; }

    local dbr pass tmpuser tmppass dir files started; started=$(date +%s)
    dbr=$(db_get_root_password mariadb); pass=$(generate_password 40)
    tmpuser="cipi_pitr_$(openssl rand -hex 4)"; tmppass=$(openssl rand -hex 24)
    dir=$(dirname "$(_pitr_sql 'SELECT @@log_bin_basename')")
    files=$(_pitr_binlogs | awk -F'\t' -v f="$(jq -r '.file' <<< "$base")" '$1 == f { on = 1 } on { print $1 }')
    [[ -n "$files" && -d "$dir" ]] || { error "The binary log of $(db_mysql_label) cannot be read"; exit 1; }

    _pitr_say "Recovering '${db}' as it was at $(_pitr_iso "$target") into '${new}' (base of $(_pitr_iso "$(jq -r '.at' <<< "$base")"))..."
    db_create_database mariadb "$new" "$user" "$pass" >/dev/null 2>&1 || { error "The new database could not be created"; exit 1; }
    _pitr_drop_tmp() { _db_mariadb_exec -e "DROP USER IF EXISTS '${tmpuser}'@'localhost'" >/dev/null 2>&1 || true; }
    _pitr_undo() { _pitr_drop_tmp; _db_mariadb_exec -e "DROP DATABASE IF EXISTS \`${new}\`; DROP USER IF EXISTS '${user}'@'localhost'; DROP USER IF EXISTS '${user}'@'127.0.0.1';" >/dev/null 2>&1 || true; }
    # The base, as root, out of the binary log: it is a copy, not a change.
    local err; err=$(mktemp)
    if ! { echo "SET sql_log_bin = 0;"; zcat "${PITR_DIR}/${db}/$(jq -r '.id' <<< "$base").sql.gz"; } | db_mysql_as_root "$dbr" "$(db_mysql_client)" "$new" 2>"$err"; then
        local why; why=$(head -c 300 "$err" | tr '\n' ' '); rm -f "$err"; _pitr_undo
        error "The base could not be loaded — nothing is left of '${new}': ${why}"; exit 1
    fi
    # Its scheduled events would run twice, once in each database: off in the copy.
    _pitr_events_off() {
        local ev n=0
        while IFS= read -r ev; do [[ "$ev" =~ ^[A-Za-z0-9_\$]+$ ]] && _db_mariadb_exec -e "SET sql_log_bin = 0; ALTER EVENT \`${new}\`.\`${ev}\` DISABLE" >/dev/null 2>&1 && n=$((n + 1)); done \
            < <(_pitr_sql "SELECT event_name FROM information_schema.events WHERE event_schema = '${new}' AND status = 'ENABLED'" || true)
        echo "$n"
    }
    local events_off; events_off=$(_pitr_events_off)
    # The user of the replay: the new database, and what applying a binary log takes (SUPER too: with a binary
    # log on, the server asks it of whoever creates a trigger or a function). None of it reads or writes a table
    # of another database — which is the point: a statement of the log that names one is refused.
    local pat="${new//_/\\_}" g
    _db_mariadb_exec -e "CREATE USER '${tmpuser}'@'localhost' IDENTIFIED BY '${tmppass}'; GRANT ALL PRIVILEGES ON \`${pat}\`.* TO '${tmpuser}'@'localhost';" >/dev/null 2>&1 || { rm -f "$err"; _pitr_undo; error "The user of the replay could not be made — nothing is left of '${new}'"; exit 1; }
    if [[ "$(db_mysql_flavor)" == "mysql" ]]; then
        for g in BINLOG_ADMIN SESSION_VARIABLES_ADMIN SYSTEM_VARIABLES_ADMIN REPLICATION_APPLIER SET_USER_ID SET_ANY_DEFINER SUPER; do _db_mariadb_exec -e "GRANT ${g} ON *.* TO '${tmpuser}'@'localhost'" >/dev/null 2>&1 || true; done
    else
        for g in "BINLOG REPLAY" "BINLOG ADMIN" "SET USER" SUPER; do _db_mariadb_exec -e "GRANT ${g} ON *.* TO '${tmpuser}'@'localhost'" >/dev/null 2>&1 || true; done
    fi

    local -a list=(); local f; while IFS= read -r f; do [[ "$f" =~ ^[A-Za-z0-9._-]+$ ]] && list+=("${dir}/${f}"); done <<< "$files"
    local pos; pos=$(jq -r '.pos' <<< "$base")
    local stop; stop=$(_pitr_iso "$target")
    local bl; bl=$(_pitr_bin binlog)
    local complete=true reached="$stop" problem="" refused='[]' rounds=0 line code where idx evend evtime stmt
    local -a rc
    _pitr_say "Replaying the binary log ($(( ${#list[@]} )) file(s))..."
    while :; do
        rounds=$((rounds + 1))
        "$bl" --no-defaults --database="$db" --rewrite-db="${db}->${new}" --start-position="$pos" --stop-datetime="$stop" --disable-log-bin "${list[@]}" 2>"${err}.bl" \
            | "$(db_mysql_client)" --defaults-extra-file=<(printf '[client]\npassword="%s"\n' "$tmppass") -u "$tmpuser" "$new" >/dev/null 2>"$err" && rc=(0 0) || rc=("${PIPESTATUS[@]}")
        [[ "${rc[1]:-0}" == 0 && "${rc[0]:-0}" == 0 ]] && break
        if [[ "${rc[1]:-0}" == 0 ]]; then complete=false; reached=""; problem="the binary log could not be read: $(head -c 200 "${err}.bl" | tr '\n' ' ')"; break; fi
        line=$(sed -n -E 's/^ERROR [0-9]+ \([0-9A-Za-z]+\) at line ([0-9]+).*/\1/p' "$err" | head -1); code=$(sed -n -E 's/^ERROR ([0-9]+) .*/\1/p' "$err" | head -1)
        if [[ ! "$line" =~ ^[0-9]+$ ]]; then complete=false; reached=""; problem="$(head -c 300 "$err" | tr '\n' ' ')"; break; fi
        where=$("$bl" --no-defaults --database="$db" --rewrite-db="${db}->${new}" --start-position="$pos" --stop-datetime="$stop" --disable-log-bin "${list[@]}" 2>/dev/null | _pitr_locate "$line" || true)
        IFS=$'\t' read -r idx _ evend evtime stmt <<< "$where"
        reached="$evtime"
        case "$code" in
            1044|1142|1143|1370)
                refused=$(jq -c --arg at "$evtime" --arg s "$stmt" '. + [{at: $at, statement: $s}]' <<< "$refused")
                if [[ "${ARG_skip_refused:-}" == true && "$idx" =~ ^[0-9]+$ && "$evend" =~ ^[0-9]+$ && "$rounds" -lt 500 ]]; then list=("${list[@]:$idx}"); pos="$evend"; reached="$stop"; continue; fi
                complete=false; problem="a statement names a database outright and cannot be replayed into another one: ${stmt:0:160}" ;;
            *) complete=false; problem="$(sed -n -E 's/^ERROR [0-9]+ \([0-9A-Za-z]+\) at line [0-9]+: (.*)/\1/p' "$err" | head -1 | head -c 240)" ;;
        esac
        break
    done
    rm -f "$err" "${err}.bl"; _pitr_drop_tmp
    events_off=$(( events_off + $(_pitr_events_off) ))
    _db_meta_set mariadb "$new" "$user"
    local app; app=$(db_linked_app mariadb "$db" 2>/dev/null || true); [[ -z "$app" ]] && app_exists "$db" 2>/dev/null && app="$db"
    [[ -n "$app" ]] && _db_link_set "$app" mariadb "$new"
    local tables; tables=$(_pitr_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '${new}'" || echo 0)
    log_action "PITR: ${db} recovered as ${new} to ${stop}$([[ "$complete" == true ]] || echo " — stopped at ${reached:-the base}")"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi database recovered: ${db} as ${new} on $(hostname)" "A database was recovered to a point in time, into a new database.\n\nServer: $(hostname)\nDatabase: ${db}\nAs it was at: ${stop}\nNew database: ${new}$([[ "$complete" == true ]] || echo "\nStopped at: ${reached:-its base} — ${problem}")" pitr_recover || true
    local j; j=$(jq -n --arg db "$db" --arg new "$new" --arg to "$stop" --arg reached "${reached:-$(_pitr_iso "$(jq -r '.at' <<< "$base")")}" --argjson c "$complete" --arg p "$problem" --argjson b "$base" --argjson n "${#list[@]}" \
        --argjson t "${tables:-0}" --argjson ev "$events_off" --argjson r "$refused" --arg u "$user" --arg pw "$pass" --arg app "$app" --argjson s "$(( $(date +%s) - started ))" '
        {database: $db, recovered_as: $new, to: $to, reached: $reached, complete: $c, problem: (if $p == "" then null else $p end), base: {id: $b.id, at: $b.at}, binlogs: $n,
         tables: $t, events_disabled: $ev, refused: $r, user: $u, password: $pw, app: (if $app == "" then null else $app end), seconds: $s}')
    if [[ "$json" == true ]]; then jq . <<< "$j"; return 0; fi
    if [[ "$complete" == true ]]; then
        success "'${new}' is '${db}' as it was at ${stop} (${tables} tables, $(jq -r '.seconds' <<< "$j")s)"
    else
        warn "'${new}' is '${db}' as it was at $(jq -r '.reached' <<< "$j"), not at ${stop}: ${problem}"
        [[ "$(jq 'length' <<< "$refused")" != 0 && "${ARG_skip_refused:-}" != true ]] && echo -e "  ${DIM}--skip-refused goes past such statements (they are listed, to run by hand where they belong); a moment before it needs none.${NC}"
    fi
    [[ "$(jq 'length' <<< "$refused")" != 0 && "${ARG_skip_refused:-}" == true ]] && { echo "  Not replayed (they name a database outright):"; jq -r '.[] | "    \(.at)  \(.statement[0:140])"' <<< "$refused"; }
    (( events_off > 0 )) && echo -e "  ${DIM}${events_off} scheduled event(s) are disabled in the copy: they would have run in both databases.${NC}"
    echo -e "  Database: ${CYAN}${new}${NC}  User: ${CYAN}${user}${NC}  Password: ${CYAN}${pass}${NC}$([[ -n "$app" ]] && echo "  App: ${CYAN}${app}${NC}" || true)"
    echo -e "  ${DIM}'${db}' is as it was: nothing of it changed. Take from '${new}' what you need, or point the app's .env at it (DB_DATABASE, DB_USERNAME, DB_PASSWORD); cipi db delete ${new} when done.${NC}"
    return 0
}

pitr_command() {
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status) _pitr_status "$@" ;;
        on|enable) _pitr_on "$@" ;;
        off|disable) _pitr_off "$@" ;;
        base) _pitr_base "$@" ;;
        points|bases)
            local db="${1:-}"; validate_db_name "$db" || { error "Use: cipi db pitr points <database>"; exit 1; }
            _pitr_need_server
            local j; j=$(_pitr_points_json "$db")
            if _pitr_is_json "$@"; then jq . <<< "$j"; return 0; fi
            [[ "$(jq '.bases | length' <<< "$j")" != 0 ]] || { echo -e "\n  No base of '${db}' yet$(pitr_enabled && echo ": cipi db pitr base ${db}" || echo " — point-in-time recovery is off: cipi db pitr on")\n"; return 0; }
            echo -e "\n  '${db}'$([[ "$(jq -r '.exists' <<< "$j")" == true ]] || echo " (dropped)") can be brought back to any moment $(jq -r 'if .from then "from " + (.from | localtime | strftime("%Y-%m-%d %H:%M:%S")) + " to now" else "— of none: the binary log after its bases is gone" end' <<< "$j")\n"
            printf "  %-17s %-21s %-9s %s\n" "BASE" "TAKEN" "SIZE" "BINARY LOG"
            jq -r '.bases[] | [.id, (.at | localtime | strftime("%Y-%m-%d %H:%M:%S")), (.bytes | tostring), (.file + ":" + (.pos | tostring) + (if .usable then "" else "  (gone)" end))] | @tsv' <<< "$j" \
                | while IFS=$'\t' read -r i t b f; do printf "  %-17s %-21s %-9s %s\n" "$i" "$t" "$(numfmt --to=iec "$b" 2>/dev/null || echo "$b")" "$f"; done
            echo "" ;;
        recover|restore) _pitr_recover "$@" ;;
        *) error "Use: cipi db pitr [status] | on [--days=7] | off [--restart] [--purge] | base [<database>] | points <database> | recover <database> --to='YYYY-MM-DD HH:MM:SS' | --ago=15m [--as=<name>] [--skip-refused]"; exit 1 ;;
    esac
}
