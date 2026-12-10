#!/bin/bash
#############################################
# Cipi — cipi audit: who changed what on this server (5.30.0)
#
# Reads the ledger every log_action writes (lib/actions-ledger.sh):
# /var/log/cipi/actions.jsonl, root-only, hash-chained. Every change made
# through cipi is there, however it was asked for — `sudo cipi …` over SSH,
# the panel and the API (origin api: the API's own audit trail says which
# token and who was signed in), cron, systemd timers, a console.
#
#   cipi audit [list] [--days=7] [--app=] [--origin=ssh,cron] [--not-origin=api]
#              [--operator=] [--page=1] [--per-page=50] [--json]
#   cipi audit verify [--json]       the hash chain, record by record
#
# Read-only. `verify` exits 1 on a broken chain, except with --json (the
# document says so: the panel API reads it).
#############################################

AUDIT_LEDGER="${CIPI_AUDIT_LEDGER:-${CIPI_LOG}/actions.jsonl}"
AUDIT_ORIGINS="ssh api cron systemd console local"

audit_command() {
    local sub="${1:-list}"
    if [[ "$sub" == --* ]]; then sub=list; else shift || true; fi
    case "$sub" in
        list|show|ls) _audit_list "$@" ;;
        verify)       _audit_verify "$@" ;;
        *) error "Use: cipi audit [--days=7] [--app=<app>] [--origin=ssh] [--json]  |  cipi audit verify [--json]"; exit 1 ;;
    esac
}

# "ssh,cron" → JSON array, each one an origin Cipi writes.
_audit_origins_json() {
    local list="$1" o out=()
    [[ -z "$list" ]] && { echo '[]'; return 0; }
    IFS=',' read -r -a parts <<<"$list"
    for o in "${parts[@]}"; do
        o="${o// /}"
        [[ -z "$o" ]] && continue
        [[ " ${AUDIT_ORIGINS} " == *" ${o} "* ]] || { error "--origin: one of ${AUDIT_ORIGINS// /, }"; exit 1; }
        out+=("$o")
    done
    printf '%s\n' "${out[@]}" | jq -R . | jq -s -c .
}

_audit_list() {
    parse_args "$@"
    local days="${ARG_days:-7}" page="${ARG_page:-1}" per="${ARG_per_page:-50}"
    local app="${ARG_app:-}" op="${ARG_operator:-}"
    [[ "$days" =~ ^[0-9]{1,4}$ ]] && (( days >= 1 && days <= 3650 )) || { error "--days: 1 to 3650"; exit 1; }
    [[ "$page" =~ ^[0-9]{1,6}$ ]] && (( page >= 1 )) || { error "--page: 1 or more"; exit 1; }
    [[ "$per" =~ ^[0-9]{1,4}$ ]] && (( per >= 1 && per <= 5000 )) || { error "--per-page: 1 to 5000"; exit 1; }
    [[ -z "$app" || "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { error "--app: an app name"; exit 1; }
    [[ -z "$op" || "$op" =~ ^[A-Za-z0-9._@:+=/\ -]{1,64}$ ]] || { error "--operator: a user name or a key name"; exit 1; }
    local inc exc
    inc=$(_audit_origins_json "${ARG_origin:-}")
    exc=$(_audit_origins_json "${ARG_not_origin:-}")

    local since; since=$(date -u -d "-${days} days" '+%Y-%m-%dT%H:%M:%SZ')
    local doc
    if [[ -f "$AUDIT_LEDGER" ]]; then
        doc=$(jq -c -s --arg since "$since" --arg app "$app" --arg op "$op" \
            --argjson inc "$inc" --argjson exc "$exc" \
            --argjson page "$page" --argjson per "$per" --argjson days "$days" '
            map(select(type == "object" and (.ts // "") >= $since
                and ($app == "" or (.app // "") == $app)
                and ($op == "" or .operator == $op or .sudo_user == $op or .key == $op)
                and (($inc | length) == 0 or ((.origin // "") as $o | $inc | index($o)))
                and ((.origin // "") as $o | ($exc | index($o)) | not)))
            | sort_by(.seq) | reverse
            | {data: (.[(($page - 1) * $per):($page * $per)] | map(. + {source: "server"})),
               meta: {page: $page, per_page: $per, total: length, days: $days, ledger: true}}' \
            "$AUDIT_LEDGER" 2>/dev/null) || doc=""
        [[ -n "$doc" ]] || { error "The ledger could not be read: cipi audit verify"; exit 1; }
    else
        doc=$(jq -n -c --argjson page "$page" --argjson per "$per" --argjson days "$days" \
            '{data: [], meta: {page: $page, per_page: $per, total: 0, days: $days, ledger: false}}')
    fi

    if [[ "${ARG_json:-}" == "true" ]]; then
        echo "$doc"
        return 0
    fi

    local total; total=$(jq -r '.meta.total' <<<"$doc")
    echo -e "\n${BOLD}Who changed what${NC} ${DIM}— last ${days} day(s)${app:+, app ${app}} · ${AUDIT_LEDGER}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$(jq -r '.meta.ledger' <<<"$doc")" != true ]]; then
        echo -e "  ${YELLOW}No ledger yet${NC} ${DIM}— it starts with the next change (cipi self-update brings it)${NC}\n"
        return 0
    fi
    if [[ "$total" == 0 ]]; then
        echo -e "  ${DIM}Nothing changed in this period.${NC}\n"
        return 0
    fi
    printf "  ${DIM}%-19s  %-7s  %-24s  %-15s  %s${NC}\n" "WHEN (server time)" "ORIGIN" "WHO" "FROM" "WHAT"
    local ts origin who ip action when
    while IFS=$'\t' read -r ts origin who ip action; do
        when=$(date -d "$ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$ts")
        printf "  %-19s  %-7s  %-24s  %-15s  %s\n" "$when" "$origin" "${who:0:24}" "${ip:--}" "${action:0:90}"
    done < <(jq -r '.data[] | [.ts, (.origin // "-"),
                ((.operator // "") + (if (.key // "") != "" then " (" + .key + ")" elif (.sudo_user // "") != "" and (.operator // "") == "" then .sudo_user else "" end) | if . == "" then "-" else . end),
                (.ip // ""), (.action // "")] | @tsv' <<<"$doc")
    local pages=$(( (total + per - 1) / per ))
    echo -e "\n  ${DIM}${total} record(s)$( (( pages > 1 )) && echo " · page ${page} of ${pages}: --page=" ) · the command of each: --json · cipi audit verify${NC}\n"
}

_audit_verify() {
    parse_args "$@"
    local r doc
    if [[ ! -f "$AUDIT_LEDGER" ]]; then
        doc=$(jq -n -c --arg l "$AUDIT_LEDGER" '{records: 0, first_seq: null, last_seq: null, chain: "empty", broken_at: null, reason: null, ledger: $l}')
    else
        r=$(cipi_ledger_verify "$AUDIT_LEDGER")
        if [[ "$r" == ok\ * ]]; then
            local n first last; read -r _ n first last <<<"$r"
            doc=$(jq -n -c --argjson n "$n" --argjson f "$first" --argjson t "$last" --arg l "$AUDIT_LEDGER" \
                '{records: $n, first_seq: (if $n == 0 then null else $f end), last_seq: (if $n == 0 then null else $t end),
                  chain: (if $n == 0 then "empty" else "ok" end), broken_at: null, reason: null, ledger: $l}')
        else
            local at reason; at=$(awk '{ print $2 }' <<<"$r"); reason=$(cut -d' ' -f3- <<<"$r")
            doc=$(jq -n -c --argjson at "${at:-0}" --arg why "$reason" --arg l "$AUDIT_LEDGER" \
                '{records: null, first_seq: null, last_seq: null, chain: "broken", broken_at: $at, reason: $why, ledger: $l}')
        fi
    fi
    if [[ "${ARG_json:-}" == "true" ]]; then
        echo "$doc"
        return 0
    fi
    echo -e "\n${BOLD}Ledger of actions${NC} ${DIM}— ${AUDIT_LEDGER}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    case "$(jq -r .chain <<<"$doc")" in
        ok)    jq -r '"  Intact: \(.records) record(s), #\(.first_seq) to #\(.last_seq). Each one carries the hash of the one before it."' <<<"$doc"; echo "" ;;
        empty) echo -e "  ${DIM}Nothing recorded yet.${NC}\n" ;;
        *)     error "The chain is broken at line $(jq -r .broken_at <<<"$doc"): $(jq -r .reason <<<"$doc")"
               echo -e "  ${DIM}Compare with the copy in syslog (cipi-cli) and /var/log/cipi/audit.log, and wherever logs are forwarded.${NC}\n"
               exit 1 ;;
    esac
}
