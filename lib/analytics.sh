#!/bin/bash
#############################################
# Cipi — analytics: each app's visits over time, kept on this server
#
#   cipi analytics [list] [--json]
#   cipi analytics <app> on [--retention=24] [--ip-days=30] [--returning-days=90] [--anonymize]
#   cipi analytics <app> off [--purge]
#   cipi analytics <app> [show] [--range=today|yesterday|24h|7d|30d|90d|12m|24m | --from=YYYY-MM-DD --to=YYYY-MM-DD]
#                               [--top=10] [--json]
#   cipi analytics <app> set retention=12 ip_days=7 returning_days=30 anonymize=on
#   cipi analytics <app> purge [--before=YYYY-MM-DD] [--yes]
#   cipi analytics collect [<app>]              read what nginx logged since last time (a cron runs it every minute)
#   cipi analytics geo [status|update] [--file=<csv|csv.gz>]   the country of an address (DB-IP's free list, monthly)
#
# Requests, bandwidth, answers by status, visitors — all, new and returning —
# countries, client addresses, the most asked addresses, referrers, browsers,
# systems and devices, for any period up to two years. On or off for each app
# on its own.
#
# No request writes to a database. nginx writes its access log as it always
# did; a collector reads the new lines once a minute and adds them to counts,
# in one transaction, in a small file of the app's own
# (/var/lib/cipi-analytics/<app>.sqlite). One writer, a few rows a minute
# whatever the traffic — and nothing shared with the databases the apps use.
#
# What is kept about people: no cookie is set and no script is added. A
# visitor is a keyed hash of address and user agent (the key is the app's own
# and never leaves the server); "returning" is that hash seen again within
# --returning-days. Client addresses are kept only in the daily top lists, for
# --ip-days (0: never), whole or cut to their network with --anonymize.
#############################################

[[ -z "${ANALYTICS_DIR:-}" ]]      && readonly ANALYTICS_DIR="/var/lib/cipi-analytics"
[[ -z "${ANALYTICS_PY:-}" ]]       && readonly ANALYTICS_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-analytics.py"
[[ -z "${ANALYTICS_LOG_ROOT:-}" ]] && readonly ANALYTICS_LOG_ROOT="/var/log/cipi-apps"
[[ -z "${ANALYTICS_CRON:-}" ]]     && readonly ANALYTICS_CRON="/etc/cron.d/cipi-analytics"
[[ -z "${ANALYTICS_GEO:-}" ]]      && readonly ANALYTICS_GEO="${ANALYTICS_DIR}/geo.sqlite"
[[ -z "${ANALYTICS_GEO_URL:-}" ]]  && readonly ANALYTICS_GEO_URL="https://download.db-ip.com/free/dbip-country-lite-%s.csv.gz"

_an_py() { python3 -I "$ANALYTICS_PY" "$@"; }
_an_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_an_need_app() { _an_app_ok "${1:-}" && app_exists "$1" || { error "App '${1:-}' not found"; exit 1; }; }
_an_db() { echo "${ANALYTICS_DIR}/$1.sqlite"; }
_an_state() { vault_read apps.json 2>/dev/null | jq -c --arg a "$1" '.[$a].analytics // {}' 2>/dev/null || echo '{}'; }
analytics_enabled() { [[ "$(_an_state "$1" | jq -r '.enabled // false')" == true ]]; }
_an_settings() {   # <app> → what the collector is given
    local d; d=$(app_get "$1" domain 2>/dev/null || true)
    _an_state "$1" | jq -c --arg d "$d" '{retention_months: (.retention_months // 24), ip_days: (.ip_days // 30), returning_days: (.returning_days // 90), anonymize: (.anonymize // false), domain: $d}'
}
_an_save() {   # <app> <jq filter over the app's analytics object> [args]
    local app="$1" f="$2" store new; shift 2
    store=$(vault_read apps.json)
    new=$(jq -c --arg a "$app" "$@" ".[\$a].analytics = ((.[\$a].analytics // {}) | ${f})" <<< "$store") || return 1
    [[ -n "$new" ]] && printf '%s\n' "$new" | vault_write apps.json
}

# The cron: there while an app has analytics on.
_an_cron_sync() {
    local n; n=$(vault_read apps.json 2>/dev/null | jq '[.[] | select((.analytics.enabled // false) == true)] | length' 2>/dev/null || echo 0)
    if (( n > 0 )); then
        printf '%s\n' "# Cipi — analytics (cipi analytics): what nginx logged since last time, every minute; the countries' list, once a month." \
            "* * * * * root /usr/local/bin/cipi analytics collect >/dev/null 2>&1" \
            "17 4 3 * * root /usr/local/bin/cipi analytics geo update >/dev/null 2>&1" > "$ANALYTICS_CRON"
        chmod 644 "$ANALYTICS_CRON"
    else
        rm -f "$ANALYTICS_CRON"
    fi
}

_an_number() {   # <value> <name> <low> <high>
    [[ "$1" =~ ^[0-9]{1,4}$ ]] && (( 10#$1 >= $3 && 10#$1 <= $4 )) || { error "${2} is ${3} to ${4}"; return 1; }
}

_an_on() {
    local app="$1"; shift
    unset ARG_retention ARG_ip_days ARG_returning_days ARG_anonymize 2>/dev/null || true; parse_args "$@"
    local st r i w a
    st=$(_an_state "$app")
    r="${ARG_retention:-$(jq -r '.retention_months // 24' <<< "$st")}"; r="${r%m}"
    i="${ARG_ip_days:-$(jq -r '.ip_days // 30' <<< "$st")}"; w="${ARG_returning_days:-$(jq -r '.returning_days // 90' <<< "$st")}"
    a=$(jq -r '.anonymize // false' <<< "$st"); [[ "${ARG_anonymize:-}" == true ]] && a=true
    _an_number "$r" "--retention (months)" 1 24 || exit 1
    _an_number "$i" "--ip-days" 0 730 || exit 1
    _an_number "$w" "--returning-days" 1 730 || exit 1
    command -v python3 >/dev/null 2>&1 || { error "python3 is not installed"; exit 1; }
    python3 -c 'import sqlite3' 2>/dev/null || { error "python3 has no sqlite3 module (apt-get install python3)"; exit 1; }
    mkdir -p "$ANALYTICS_DIR" && chmod 700 "$ANALYTICS_DIR" || { error "Could not make ${ANALYTICS_DIR}"; exit 1; }
    local was; was=$(jq -r '.enabled // false' <<< "$st")
    _an_save "$app" '. + {enabled: true, retention_months: $r, ip_days: $i, returning_days: $w, anonymize: $an} | .since = (.since // $t)' \
        --argjson r "$r" --argjson i "$i" --argjson w "$w" --argjson an "$a" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" || { error "Could not save"; exit 1; }
    _an_cron_sync
    # The first run only marks where the log stands: history starts now.
    _an_py collect "$(_an_db "$app")" "${ANALYTICS_LOG_ROOT}/${app}" "$(_an_settings "$app")" "$ANALYTICS_GEO" >/dev/null 2>&1 || true
    log_action "ANALYTICS: ${app} on (retention ${r} months, addresses ${i} days$([[ "$a" == true ]] && echo ", anonymized" || true), returning within ${w} days)"
    if [[ "$was" == true ]]; then success "Analytics of '${app}': kept ${r} months, client addresses ${i} days$([[ "$a" == true ]] && echo " (cut to their network)" || true), returning within ${w} days"
    else success "Analytics is on for '${app}': counted from now, kept ${r} months — cipi analytics ${app}"; fi
    [[ -f "$ANALYTICS_GEO" ]] || echo -e "  ${DIM}Countries need the list of address ranges (free, by DB-IP): cipi analytics geo update${NC}"
    return 0
}

_an_off() {
    local app="$1"; shift
    unset ARG_purge 2>/dev/null || true; parse_args "$@"
    if ! analytics_enabled "$app" && [[ "${ARG_purge:-}" != true ]]; then info "Analytics is already off for '${app}'"; return 0; fi
    _an_save "$app" '.enabled = false' || { error "Could not save"; exit 1; }
    _an_cron_sync
    if [[ "${ARG_purge:-}" == true ]]; then
        rm -f "$(_an_db "$app")" "$(_an_db "$app")-wal" "$(_an_db "$app")-shm"
        _an_save "$app" 'del(.since)' || true
        log_action "ANALYTICS: ${app} off, data deleted"
        success "Analytics is off for '${app}', and what it had counted is deleted"
    else
        log_action "ANALYTICS: ${app} off"
        success "Analytics is off for '${app}': nothing more is counted. What was counted stays (cipi analytics ${app} off --purge deletes it)"
    fi
}

_an_set() {
    local app="$1"; shift
    (( $# >= 1 )) || { error "cipi analytics ${app} set retention=12 ip_days=7 returning_days=30 anonymize=on"; exit 1; }
    local kv k v; local -a args=()
    for kv in "$@"; do
        [[ "$kv" == *=* ]] || { error "'${kv}' — key=value"; exit 1; }
        k="${kv%%=*}"; v="${kv#*=}"; k="${k//-/_}"
        case "$k" in
            retention|retention_months) args+=("--retention=${v%m}") ;;
            ip_days) args+=("--ip-days=${v}") ;;
            returning_days) args+=("--returning-days=${v}") ;;
            anonymize)
                case "$v" in on|true|1|yes) args+=("--anonymize") ;; off|false|0|no) _an_save "$app" '.anonymize = false' || true ;; *) error "anonymize is on or off"; exit 1 ;; esac ;;
            *) error "'${k}' is not a setting — retention, ip_days, returning_days, anonymize"; exit 1 ;;
        esac
    done
    analytics_enabled "$app" || { error "Analytics is off for '${app}': cipi analytics ${app} on"; exit 1; }
    _an_on "$app" "${args[@]}"
    _an_py prune "$(_an_db "$app")" "$(_an_settings "$app")" >/dev/null 2>&1 || true
}

# "<from> <to>" (days of UTC) for a range by name.
_an_range() {
    local now; now=$(date -u +%s)
    local to; to=$(date -u -d "@${now}" +%F)
    case "${1:-30d}" in
        today) echo "${to} ${to}" ;;
        24h) echo "$(date -u -d "@$(( now - 86400 ))" +%F) ${to}" ;;
        yesterday) local y; y=$(date -u -d "@$(( now - 86400 ))" +%F); echo "${y} ${y}" ;;
        7d)  echo "$(date -u -d "@$(( now - 6 * 86400 ))" +%F) ${to}" ;;
        30d) echo "$(date -u -d "@$(( now - 29 * 86400 ))" +%F) ${to}" ;;
        90d) echo "$(date -u -d "@$(( now - 89 * 86400 ))" +%F) ${to}" ;;
        12m) echo "$(date -u -d "@$(( now - 364 * 86400 ))" +%F) ${to}" ;;
        24m) echo "$(date -u -d "@$(( now - 729 * 86400 ))" +%F) ${to}" ;;
        *) return 1 ;;
    esac
}

analytics_json() {   # <app> <from> <to> <top>
    local app="$1" j
    j=$(_an_py query "$(_an_db "$app")" "$2" "$3" "$4" "$(_an_settings "$app")" "$ANALYTICS_GEO") || return 1
    jq -c --arg a "$app" --argjson e "$(analytics_enabled "$app" && echo true || echo false)" '{app: $a, enabled: $e} + .' <<< "$j"
}

_an_bytes() { awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.1f GB", b / 1073741824; else if (b >= 1048576) printf "%.1f MB", b / 1048576; else printf "%d KB", b / 1024 }'; }
_an_change() {   # <now> <before> → "+12%" / "-3%" / ""
    awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { if (b > 0) printf " (%+d%%)", (a - b) * 100 / b }'
}

_an_show() {
    local app="$1"; shift
    unset ARG_range ARG_from ARG_to ARG_top 2>/dev/null || true; parse_args "$@"
    local from to top="${ARG_top:-10}" j
    [[ "$top" =~ ^[0-9]{1,3}$ ]] && (( top >= 1 && top <= 500 )) || { error "--top is 1 to 500"; exit 1; }
    if [[ -n "${ARG_from:-}" || -n "${ARG_to:-}" ]]; then
        from="${ARG_from:-}"; to="${ARG_to:-$(date -u +%F)}"
        [[ "$from" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$to" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { error "--from and --to are days: --from=2026-01-01 --to=2026-01-31"; exit 1; }
    else
        read -r from to <<< "$(_an_range "${ARG_range:-30d}")" || true
        [[ -n "${from:-}" ]] || { error "--range is one of: today, yesterday, 24h, 7d, 30d, 90d, 12m, 24m — or --from=YYYY-MM-DD --to=YYYY-MM-DD"; exit 1; }
    fi
    local why="${TMPDIR:-/tmp}/.cipi-an.$$"
    if ! j=$(analytics_json "$app" "$from" "$to" "$top" 2> "$why"); then error "$(cat "$why" 2>/dev/null || echo "The analytics of '${app}' could not be read")"; rm -f "$why"; exit 1; fi
    rm -f "$why"
    if [[ "${ARG_json:-}" == true ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Analytics of ${app}${NC} — ${from} to ${to}"
    if [[ "$(jq -r '.empty' <<< "$j")" == true ]]; then
        analytics_enabled "$app" && echo -e "  Nothing counted yet (it starts from the moment it was turned on).\n" || echo -e "  Analytics is off for '${app}': cipi analytics ${app} on\n"
        return 0
    fi
    analytics_enabled "$app" || echo -e "  ${YELLOW}Analytics is off: nothing is counted any more. What follows is what it had.${NC}"
    local t p; t=$(jq -c '.totals' <<< "$j"); p=$(jq -c '.previous // {}' <<< "$j")
    printf "  %-11s %s\n" "Requests" "$(jq -r '.requests' <<< "$t")$(_an_change "$(jq -r '.requests' <<< "$t")" "$(jq -r '.requests // 0' <<< "$p")")  — $(jq -r '.pages' <<< "$t") pages seen by people, $(jq -r '.bots' <<< "$t") requests from bots"
    printf "  %-11s %s\n" "Visitors" "$(jq -r '.visitors' <<< "$t")$(_an_change "$(jq -r '.visitors' <<< "$t")" "$(jq -r '.visitors // 0' <<< "$p")")  — $(jq -r '.new_visitors' <<< "$t") new, $(jq -r '.returning_visitors' <<< "$t") returning"
    printf "  %-11s %s\n" "Bandwidth" "$(_an_bytes "$(jq -r '.bytes' <<< "$t")")"
    printf "  %-11s %s\n" "Answers" "$(jq -r '"2xx \(.s2xx) · 3xx \(.s3xx) · 4xx \(.s4xx) · 5xx \(.s5xx)"' <<< "$t")"
    jq -e '.avg_ms' <<< "$t" >/dev/null && printf "  %-11s %s\n" "Pages took" "$(jq -r '.avg_ms' <<< "$t") ms on average"
    local name title
    for name in countries paths referrers ips browsers systems devices; do
        jq -e --arg n "$name" '(.[$n] | length) > 0' <<< "$j" >/dev/null || continue
        case "$name" in countries) title="Countries" ;; paths) title="Most asked" ;; referrers) title="From" ;; ips) title="Client addresses" ;; browsers) title="Browsers" ;; systems) title="Systems" ;; devices) title="Devices" ;; esac
        echo -e "\n  ${BOLD}${title}${NC}"
        jq -r --arg n "$name" --argjson top "$top" '.[$n][:$top][] | [.requests, .key] | @tsv' <<< "$j" | while IFS=$'\t' read -r r k; do printf "  %9s  %s\n" "$r" "$k"; done
    done
    jq -e '.geo' <<< "$j" >/dev/null || echo -e "\n  ${DIM}No countries: the list of address ranges is not installed — cipi analytics geo update${NC}"
    echo -e "\n  ${DIM}Counted since $(jq -r '.first_day // "—"' <<< "$j"), last read $(jq -r '.collected_at // "—"' <<< "$j"). Days are days of UTC.${NC}\n"
}

_an_purge() {
    local app="$1"; shift
    unset ARG_before ARG_yes 2>/dev/null || true; parse_args "$@"
    [[ -f "$(_an_db "$app")" ]] || { info "Nothing is kept for '${app}'"; return 0; }
    [[ -z "${ARG_before:-}" || "$ARG_before" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { error "--before is a day: --before=2026-01-01"; exit 1; }
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This deletes what was counted${ARG_before:+ before ${ARG_before}}: --yes to go ahead"; exit 1; }
        confirm "Delete the analytics of '${app}'${ARG_before:+ before ${ARG_before}}?" || { info "Kept"; return 0; }
    fi
    if [[ -n "${ARG_before:-}" ]]; then _an_py purge "$(_an_db "$app")" "$ARG_before" || { error "Could not delete"; exit 1; }
    else _an_py purge "$(_an_db "$app")" || { error "Could not delete"; exit 1; }; fi
    log_action "ANALYTICS: ${app} data deleted${ARG_before:+ before ${ARG_before}}"
    success "Deleted: the analytics of '${app}'${ARG_before:+ before ${ARG_before}}"
}

# What nginx logged since last time, for every app that has analytics on (or one).
analytics_collect() {
    local only="${1:-}" a n=0
    command -v flock >/dev/null 2>&1 || flock() { shift 3; "$@"; }
    mkdir -p "$ANALYTICS_DIR" 2>/dev/null || true
    while IFS= read -r a; do
        _an_app_ok "$a" || continue
        [[ -z "$only" || "$only" == "$a" ]] || continue
        # One collector at a time for an app: a run that is still reading is not joined by the next.
        flock -n -E 0 "${ANALYTICS_DIR}/.${a}.lock" python3 -I "$ANALYTICS_PY" collect "$(_an_db "$a")" "${ANALYTICS_LOG_ROOT}/${a}" "$(_an_settings "$a")" "$ANALYTICS_GEO" >/dev/null 2>&1 || true
        n=$((n + 1))
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.analytics.enabled // false) == true) | .key' 2>/dev/null || true)
    [[ -n "$only" && "$n" == 0 ]] && { error "Analytics is off for '${only}'"; return 1; }
    return 0
}

_an_geo() {
    local act="${1:-status}"; shift || true
    case "$act" in
        status|--json)
            local have=false ranges=0 built=""
            if [[ -f "$ANALYTICS_GEO" ]]; then
                have=true
                ranges=$(python3 -I -c 'import sqlite3,sys; d=sqlite3.connect(sys.argv[1]); print(d.execute("SELECT v FROM info WHERE k=\"ranges\"").fetchone()[0])' "$ANALYTICS_GEO" 2>/dev/null || echo 0)
                built=$(python3 -I -c 'import sqlite3,sys; d=sqlite3.connect(sys.argv[1]); print(d.execute("SELECT v FROM info WHERE k=\"built\"").fetchone()[0])' "$ANALYTICS_GEO" 2>/dev/null || true)
            fi
            if [[ "$act" == --json || " $* " == *" --json "* ]]; then
                jq -n --argjson h "$have" --argjson r "${ranges:-0}" --arg b "$built" '{installed: $h, ranges: $r, built_at: (if $b == "" then null else $b end), source: "DB-IP (IP to Country Lite)", licence: "CC BY 4.0", attribution: "IP Geolocation by DB-IP", attribution_url: "https://db-ip.com"}'
                return 0
            fi
            echo -e "\n${BOLD}Countries of the addresses${NC}"
            if [[ "$have" == true ]]; then printf "  %-8s %s\n" "List" "${ranges} address ranges, built ${built}" "Source" "IP to Country Lite, by DB-IP (https://db-ip.com), CC BY 4.0 — read again every month"
            else printf "  %-8s %s\n" "List" "not installed — cipi analytics geo update"; fi
            echo "" ;;
        update)
            unset ARG_file 2>/dev/null || true; parse_args "$@"
            local src="${ARG_file:-}" tmp="" m out
            # A file of the server, read as root: at the shell, not from the panel.
            if [[ -n "$src" && "${SUDO_USER:-}" == "www-data" ]]; then error "--file reads a file of this server: run it at the server's shell (the panel downloads the list: cipi analytics geo update)"; exit 1; fi
            mkdir -p "$ANALYTICS_DIR" && chmod 700 "$ANALYTICS_DIR" || true
            if [[ -z "$src" ]]; then
                tmp=$(mktemp --suffix=.csv.gz) || { error "mktemp failed"; exit 1; }
                # This month's list, or last month's when this month's is not out yet.
                for m in "$(date -u +%Y-%m)" "$(date -u -d "$(date -u +%Y-%m-15) -1 month" +%Y-%m)"; do
                    step "Reading DB-IP's list of ${m}..."
                    # shellcheck disable=SC2059
                    if curl -fsSL --max-time 180 -o "$tmp" "$(printf "$ANALYTICS_GEO_URL" "$m")" 2>/dev/null && [[ -s "$tmp" ]]; then src="$tmp"; break; fi
                done
                [[ -n "$src" ]] || { rm -f "$tmp"; error "The list could not be downloaded (download.db-ip.com) — with a copy of it: cipi analytics geo update --file=dbip-country-lite.csv.gz"; exit 1; }
            else
                [[ -f "$src" ]] || { error "${src} is not a file"; exit 1; }
            fi
            out=$(_an_py geo "$src" "$ANALYTICS_GEO" 2>&1) || { [[ -n "$tmp" ]] && rm -f "$tmp"; error "The list could not be read: ${out}"; exit 1; }
            [[ -n "$tmp" ]] && rm -f "$tmp"
            log_action "ANALYTICS: countries' list updated ($(jq -r '.ranges' <<< "$out") ranges)"
            success "Countries: $(jq -r '.ranges' <<< "$out") address ranges — IP Geolocation by DB-IP (CC BY 4.0)" ;;
        *) error "Use: cipi analytics geo status|update [--file=…]"; exit 1 ;;
    esac
}

analytics_remove_app() {   # <app> — its counts go with it
    _an_app_ok "${1:-}" || return 0
    rm -f "$(_an_db "$1")" "$(_an_db "$1")-wal" "$(_an_db "$1")-shm" "${ANALYTICS_DIR}/.${1}.lock" 2>/dev/null || true
    return 0
}

_an_list() {
    local rows="[]" a st size
    while IFS= read -r a; do
        _an_app_ok "$a" || continue
        st=$(_an_state "$a"); size=0; [[ -f "$(_an_db "$a")" ]] && size=$(stat -c %s "$(_an_db "$a")" 2>/dev/null || echo 0)
        rows=$(jq -c --arg a "$a" --argjson st "$st" --argjson s "$size" '. + [{app: $a, enabled: ($st.enabled // false), since: ($st.since // null), retention_months: ($st.retention_months // 24),
            ip_days: ($st.ip_days // 30), returning_days: ($st.returning_days // 90), anonymize: ($st.anonymize // false), size_bytes: $s}]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    if [[ " $* " == *" --json "* ]]; then jq -n --argjson a "$rows" --argjson g "$([[ -f "$ANALYTICS_GEO" ]] && echo true || echo false)" '{geo: $g, apps: $a}'; return 0; fi
    echo ""
    printf "  %-18s %-6s %-12s %-10s %s\n" "APP" "STATE" "SINCE" "KEPT" "SIZE"
    jq -r '.[] | [.app, (if .enabled then "on" else "off" end), ((.since // "-") | .[0:10]), "\(.retention_months) months", (.size_bytes | tostring)] | @tsv' <<< "$rows" | while IFS=$'\t' read -r a e s k b; do
        printf "  %-18s %-6s %-12s %-10s %s\n" "$a" "$e" "$s" "$k" "$([[ "$b" == 0 ]] && echo "-" || _an_bytes "$b")"
    done
    echo ""
}

analytics_command() {
    local first="${1:-list}"
    case "$first" in
        list|--json) [[ "$first" == list ]] && shift || true; _an_list "$@"; return 0 ;;
        collect) shift; analytics_collect "${1:-}"; return $? ;;
        geo) shift; _an_geo "$@"; return 0 ;;
    esac
    local app="$first"; shift
    _an_need_app "$app"
    local sub="${1:-show}"
    case "$sub" in
        on)     shift; _an_on "$app" "$@" ;;
        off)    shift; _an_off "$app" "$@" ;;
        set)    shift; _an_set "$app" "$@" ;;
        purge)  shift; _an_purge "$app" "$@" ;;
        show)   [[ $# -gt 0 ]] && shift; _an_show "$app" "$@" ;;
        --*)    _an_show "$app" "$@" ;;
        *) error "Use: cipi analytics <app> on|off|show|set|purge"; exit 1 ;;
    esac
}
