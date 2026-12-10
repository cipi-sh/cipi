#!/bin/bash
#############################################
# Cipi — Compliance: what writes (cipi compliance profile|retention|seal|timeline)
#
# lib/compliance.sh collects evidence and changes nothing; what an operator
# sets or produces is here, sourced after it:
#   profile    who runs the server, where it and its backups are, the NIS2
#              classification, whom to notify — compliance.json in the vault
#   retention  days each class of logs is kept — logs.json in the vault and
#              `rotate` in Cipi's logrotate rules
#   seal       runs cipi-log-seal now, then verifies
#   timeline   one chronology of what the server recorded, for the first
#              hours of an incident (NIS2 Art. 23, GDPR Art. 33)
#############################################

# ── CLI: profile ───────────────────────────────────────────────

_cmp_profile_cmd() {
    local sub="${1:-show}"
    [[ "$sub" == --* ]] && sub=show || shift || true
    case "$sub" in
        show|"")
            parse_args "$@"
            local p; p=$(_cmp_profile)
            if [[ "${ARG_json:-}" == "true" ]]; then
                jq --arg z "$(_cmp_country_zone "$(jq -r '.country // ""' <<<"$p")")" '. + {zone: (if $z == "" then null else $z end)}' <<<"$p"
                return 0
            fi
            echo -e "\n${BOLD}Compliance profile${NC} ${DIM}— $(hostname)${NC}"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            local k
            for k in organisation provider country backup_countries nis2 contact authority; do
                printf "  %-17s %s\n" "$k" "$(jq -r --arg k "$k" '.[$k] // "" | if type == "array" then join(", ") else . end' <<<"$p" | sed 's/^$/—/')"
            done
            echo -e "\n  ${DIM}cipi compliance profile set --organisation= --provider= --country=DE --backup-country=DE,FI --nis2=essential|important|none --contact= --authority=${NC}\n"
            ;;
        set)
            parse_args "$@"
            local p; p=$(_cmp_profile)
            local v
            if [[ -n "${ARG_country:-}" ]]; then
                v=$(tr '[:lower:]' '[:upper:]' <<<"$ARG_country")
                [[ "$v" =~ ^[A-Z]{2}$ ]] || { error "--country: a two-letter ISO 3166 code (IT, DE, FR…)"; exit 1; }
                p=$(jq -c --arg v "$v" '.country = $v' <<<"$p")
            fi
            if [[ -n "${ARG_backup_country:-}" ]]; then
                v=$(tr '[:lower:]' '[:upper:]' <<<"$ARG_backup_country" | tr -d ' ')
                [[ "$v" =~ ^[A-Z]{2}(,[A-Z]{2})*$ ]] || { error "--backup-country: two-letter codes, comma-separated (DE,FI)"; exit 1; }
                p=$(jq -c --arg v "$v" '.backup_countries = ($v | split(",") | unique)' <<<"$p")
            fi
            if [[ -n "${ARG_nis2:-}" ]]; then
                case "$ARG_nis2" in essential|important|none|unknown) ;; *) error "--nis2: essential, important, none or unknown"; exit 1 ;; esac
                p=$(jq -c --arg v "$ARG_nis2" '.nis2 = $v' <<<"$p")
            fi
            local k
            for k in organisation provider contact authority; do
                local var="ARG_${k}"
                [[ -n "${!var:-}" ]] || continue
                v="${!var}"
                [[ ${#v} -le 160 && "$v" != *$'\n'* && "$v" =~ ^[[:print:]]+$ ]] || { error "--${k}: one line of text, at most 160 characters"; exit 1; }
                p=$(jq -c --arg k "$k" --arg v "$v" '.[$k] = $v' <<<"$p")
            done
            [[ "$p" != "$(_cmp_profile)" ]] || { info "Nothing to change"; return 0; }
            printf '%s\n' "$p" | vault_write compliance.json
            log_action "COMPLIANCE PROFILE: $(jq -c 'del(.contact)' <<<"$p")"
            success "Compliance profile saved"
            ;;
        unset)
            local k="${1:-}"
            case "$k" in
                organisation|provider|country|nis2|contact|authority) ;;
                backup-country|backup_countries) k=backup_countries ;;
                *) error "Use: cipi compliance profile unset organisation|provider|country|backup-country|nis2|contact|authority"; exit 1 ;;
            esac
            # Read whole before writing: the same file at both ends of one pipe.
            local cur; cur=$(_cmp_profile)
            jq -c --arg k "$k" 'del(.[$k])' <<<"$cur" | vault_write compliance.json
            log_action "COMPLIANCE PROFILE: unset ${k}"
            success "${k} removed from the profile"
            ;;
        *) error "Use: cipi compliance profile [show|set|unset]"; exit 1 ;;
    esac
}

# ── CLI: retention ─────────────────────────────────────────────

_cmp_retention_cmd() {
    local sub="${1:-show}"
    [[ "$sub" == --* ]] && sub=show || shift || true
    case "$sub" in
        show|"")
            parse_args "$@"
            local r; r=$(_cmp_retention_json)
            if [[ "${ARG_json:-}" == "true" ]]; then echo "$r"; return 0; fi
            echo -e "\n${BOLD}Log retention${NC} ${DIM}— days each class of logs is kept${NC}"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            local c
            for c in security admin http apps; do
                printf "  %-9s %5s days  %s\n" "$c" "$(jq -r --arg c "$c" '.[$c].effective // "—"' <<<"$r")" \
                    "$(case "$c" in
                        security) echo "auth.log (SSH, sudo), fail2ban, ufw" ;;
                        admin)    echo "/var/log/cipi: Cipi's actions, events, the audit trail" ;;
                        http)     echo "nginx access and error logs (IP addresses)" ;;
                        apps)     echo "workers, deploys, each app's own logs" ;;
                    esac)"
            done
            echo -e "\n  ${DIM}cipi compliance retention set --security=365 --admin=365 --http=90 --apps=365${NC}"
            echo -e "  ${DIM}security and admin: at least 180 (system administrators' access logs, Garante 27/11/2008).${NC}\n"
            ;;
        set)
            parse_args "$@"
            local c v min changed=false pol
            pol=$(vault_read logs.json 2>/dev/null || true)
            [[ -n "$pol" ]] || pol='{}'
            pol=$(jq -c 'if type == "object" then . else {} end' <<<"$pol" 2>/dev/null || echo '{}')
            for c in security admin http apps; do
                local var="ARG_${c}"
                [[ -n "${!var:-}" ]] || continue
                v="${!var}"
                [[ "$v" =~ ^[0-9]+$ ]] || { error "--${c}: a number of days"; exit 1; }
                min=7
                if [[ "$c" == security || "$c" == admin ]]; then
                    min=180
                    [[ "${ARG_force:-}" == "true" ]] && min=30
                fi
                if (( v < min || v > 3650 )); then
                    if [[ "$min" == 180 ]]; then
                        error "--${c}: at least 180 days — the access logs of system administrators are kept six months or more (Garante, 27/11/2008). --force goes down to 30."
                    else
                        error "--${c}: from ${min} to 3650 days"
                    fi
                    exit 1
                fi
                pol=$(jq -c --arg c "$c" --argjson v "$v" '.retention[$c] = $v' <<<"$pol")
                changed=true
            done
            [[ "$changed" == true ]] || { error "Use: cipi compliance retention set [--security=N] [--admin=N] [--http=N] [--apps=N]"; exit 1; }
            printf '%s\n' "$pol" | vault_write logs.json
            _cmp_retention_apply
            log_action "COMPLIANCE RETENTION: $(jq -c '.retention' <<<"$pol")"
            success "Log retention: $(jq -r '.retention | to_entries | map("\(.key) \(.value)d") | join(", ")' <<<"$pol")"
            echo -e "  ${DIM}A shorter period deletes the older files at the next rotation (tonight).${NC}"
            ;;
        *) error "Use: cipi compliance retention [show|set]"; exit 1 ;;
    esac
}

# Write the policy into the rule files: each `rotate N` of the class's file,
# and every app's own rule.
_cmp_retention_apply() {
    local c f d
    for c in security admin http apps; do
        f=$(_cmp_retention_file "$c")
        [[ -f "$f" && ! -L "$f" ]] || continue
        d=$(log_retention_days "$c")
        sed -i -E "s/^([[:space:]]*)rotate[[:space:]]+[0-9]+[[:space:]]*$/\\1rotate ${d}/" "$f"
    done
    local app
    while IFS= read -r app; do
        [[ -n "$app" ]] && app_logrotate_rule "$app" 2>/dev/null || true
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null || true)
    local err
    if ! err=$(logrotate_cipi_check 2>/dev/null); then
        warn "logrotate does not accept a Cipi rule:"; printf '%s\n' "$err" >&2
    fi
    return 0
}

# ── CLI: seal ──────────────────────────────────────────────────

_cmp_seal_cmd() {
    local sub="${1:-run}"
    [[ "$sub" == --* ]] && sub=run || shift || true
    parse_args "$@"
    case "$sub" in
        run)
            local bin=/usr/local/bin/cipi-log-seal
            [[ -x "$bin" ]] || bin="${CIPI_LIB}/cipi-log-seal.sh"
            [[ -f "$bin" ]] || { error "cipi-log-seal is not installed: run cipi self-update"; exit 1; }
            bash "$bin" ${ARG_json:+--quiet} >&2 || { error "The seal did not run"; exit 1; }
            ;&
        verify)
            local v; v=$(_cmp_seal_verify_json)
            if [[ "${ARG_json:-}" == "true" ]]; then
                echo "$v"
            else
                echo -e "\n${BOLD}Log seal${NC} ${DIM}— ${CMP_SEAL_LEDGER}${NC}"
                echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
                if [[ "$(jq -r .installed <<<"$v")" != true ]]; then
                    echo -e "  ${YELLOW}No ledger yet${NC} ${DIM}— cipi compliance seal${NC}\n"
                    return 0
                fi
                jq -r '"  Chain        \(.chain)\n  Unchanged    \(.ok)\n  Expired      \(.expired) (gone after their retention)\n  Missing      \(.missing | length)\n  Not sealed   \(.unsealed | length)"' <<<"$v"
                jq -r '.missing[] | "  ✗ \(.file) — sealed \(.sealed_at)"' <<<"$v" | head -20
                echo ""
            fi
            if [[ "$(jq -r '.chain | startswith("broken")' <<<"$v")" == true || "$(jq '.missing | length' <<<"$v")" -gt 0 ]]; then
                [[ "${ARG_json:-}" == "true" ]] || error "The seal is broken: a sealed log was changed or removed"
                _CIPI_ERROR_SHOWN=1
                exit 1
            fi
            ;;
        *) error "Use: cipi compliance seal [run|verify] [--json]"; exit 1 ;;
    esac
}

# ── CLI: timeline (NIS2 Art. 23, GDPR Art. 33) ─────────────────
# One chronology, in UTC, of what the server recorded between two moments:
# SSH logins and failures, sudo, Cipi's actions, the panel API's records,
# deploys, bans. For the first 24 hours of an incident.

# <epoch> + one calendar month, never past the end of that month: 31 January
# is due by 28 (29) February, not 3 March as `date … 1 month` would say.
_cmp_plus_month() {   # <epoch> → ISO UTC
    local e="$1" base want got
    base=$(date -u -d "@${e}" '+%Y-%m-%d %H:%M:%S')
    want=$(date -u -d "$(date -u -d "@${e}" '+%Y-%m-01') UTC 1 month" '+%Y-%m')
    got=$(date -u -d "${base} UTC 1 month" '+%Y-%m-%dT%H:%M:%SZ')
    if [[ "${got:0:7}" != "$want" ]]; then
        got=$(date -u -d "${want}-01 $(date -u -d "@${e}" '+%H:%M:%S') UTC 1 month -1 day" '+%Y-%m-%dT%H:%M:%SZ')
    fi
    echo "$got"
}

# "2026-12-09 10:00", "2026-12-09T10:00:00Z", "-6 hours", … → epoch.
_cmp_time_arg() {
    local v="$1" e
    e=$(date -d "$v" +%s 2>/dev/null) || return 1
    echo "$e"
}

# TSV: <epoch>\t<source>\t<category>\t<actor>\t<ip>\t<app>\t<summary>
_cmp_tl_auth() {   # <from> <to>
    local from="$1" to="$2" f year
    year=$(date +%Y)
    shopt -s nullglob
    for f in "${CMP_VAR_LOG}"/auth.log*; do
        [[ -f "$f" ]] || continue
        (( $(stat -c %Y -- "$f") >= from )) || continue
        if [[ "$f" == *.gz ]]; then zcat -- "$f" 2>/dev/null; else cat -- "$f" 2>/dev/null; fi
    done | awk -v yr="$year" -v cm="$(date +%m)" '
        BEGIN { split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", m, " "); for (i = 1; i <= 12; i++) mon[m[i]] = sprintf("%02d", i) }
        {
            if ($1 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/) { ts = $1; host = $2; prog = $3; $1 = $2 = $3 = ""; fmt = "iso" }
            else if ($1 in mon) {
                # No year in the traditional format: a month after this one is of the year before.
                y = yr; if (mon[$1] + 0 > cm + 0) y = yr - 1
                ts = y "-" mon[$1] "-" sprintf("%02d", $2) " " $3; prog = $5; $1 = $2 = $3 = $4 = $5 = ""; fmt = "local" }
            else next
            msg = $0; sub(/^ +/, "", msg)
            cat = ""; actor = ""; ip = ""
            if (prog ~ /^sshd/) {
                if (msg ~ /^Accepted /) { cat = "login"; actor = msg; sub(/^Accepted [^ ]+ for /, "", actor); sub(/ from .*/, "", actor); ip = msg; sub(/.* from /, "", ip); sub(/ port .*/, "", ip) }
                else if (msg ~ /^Failed password|^Invalid user|^Failed publickey/) { cat = "login-failed"; ip = msg; sub(/.* from /, "", ip); sub(/ port .*/, "", ip); actor = msg; if (actor ~ /^Invalid user /) { sub(/^Invalid user /, "", actor); sub(/ from .*/, "", actor) } else { sub(/.* for (invalid user )?/, "", actor); sub(/ from .*/, "", actor) } }
                else next
            } else if (prog ~ /^sudo/) {
                if (msg ~ /COMMAND=/) { cat = "sudo"; actor = msg; sub(/ *:.*/, "", actor) }
                else if (msg ~ /authentication failure|incorrect password/) { cat = "sudo-failed"; actor = msg; sub(/ *:.*/, "", actor) }
                else next
            } else if (prog ~ /^su(\[|:)/ && msg ~ /session opened/) { cat = "su"; actor = msg }
            else next
            gsub(/\t/, " ", msg)
            printf "%s\t%s\tauth.log\t%s\t%s\t%s\t\t%s\n", fmt, ts, cat, actor, ip, substr(msg, 1, 300)
        }'
    shopt -u nullglob
}

_cmp_tl_cipi() {
    local f upto=""
    # From the first record of the ledger of actions on, cipi.log says the same
    # with less (no who, no from where): the ledger is read instead.
    if [[ -s "${CIPI_LOG}/actions.jsonl" ]]; then
        upto=$(head -n 1 "${CIPI_LOG}/actions.jsonl" | jq -r '.ts // empty' 2>/dev/null || true)
        [[ -n "$upto" ]] && upto=$(date -d "$upto" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)
    fi
    for f in "${CIPI_LOG}/cipi.log" "${CIPI_LOG}/events.log"; do
        [[ -f "$f" ]] || continue
        awk -v src="$(basename "$f")" -v upto="$upto" '
            /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\]/ {
                ts = substr($0, 2, 19); msg = substr($0, 23); ip = ""; actor = ""
                if (src == "cipi.log" && upto != "" && ts >= upto) next
                if (src == "events.log" && match(msg, /^\[[^]]*\]/)) { ip = substr(msg, 2, RLENGTH - 2); msg = substr(msg, RLENGTH + 2)
                    if (match(msg, /^\[key:[^]]*\]/)) { actor = substr(msg, 6, RLENGTH - 6); msg = substr(msg, RLENGTH + 2) } }
                app = ""; if (match(msg, /app=[a-z][a-z0-9]+/)) app = substr(msg, RSTART + 4, RLENGTH - 4)
                gsub(/\t/, " ", msg)
                printf "local\t%s\t%s\tcipi\t%s\t%s\t%s\t%s\n", ts, src, actor, (ip == "local" ? "" : ip), app, substr(msg, 1, 300)
            }' "$f" 2>/dev/null
    done
}

_cmp_tl_fail2ban() {
    local f
    shopt -s nullglob
    for f in "${CMP_VAR_LOG}"/fail2ban.log*; do
        if [[ "$f" == *.gz ]]; then zcat -- "$f" 2>/dev/null; else cat -- "$f" 2>/dev/null; fi
    done | awk '
        / (Ban|Unban) / && /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] / {
            ts = substr($0, 1, 19); jail = ""; if (match($0, /\[[a-z0-9_-]+\] (Ban|Unban)/)) jail = substr($0, RSTART, RLENGTH)
            ip = $NF; printf "local\t%s\tfail2ban.log\tban\t\t%s\t\t%s %s\n", ts, ip, jail, ip
        }'
    shopt -u nullglob
}

_cmp_timeline_cmd() {
    parse_args "$@"
    [[ -n "${ARG_from:-}" ]] || { error "Use: cipi compliance timeline --from=<time> [--to=<time>] [--aware=<time>] [--app=<app>] [--json] [--out=<dir>]"; echo -e "  ${DIM}Times: \"2026-12-09 10:00\" (server time), \"2026-12-09T09:00:00Z\", \"-6 hours\"${NC}"; exit 1; }
    local from to aware=""
    from=$(_cmp_time_arg "$ARG_from") || { error "--from: a time date understands (\"2026-12-09 10:00\", \"-6 hours\")"; exit 1; }
    to=$(_cmp_time_arg "${ARG_to:-now}") || { error "--to: a time date understands"; exit 1; }
    (( from < to )) || { error "--from must be before --to"; exit 1; }
    (( to - from <= 90 * 86400 )) || { error "At most 90 days in one timeline"; exit 1; }
    if [[ -n "${ARG_aware:-}" ]]; then
        aware=$(_cmp_time_arg "$ARG_aware") || { error "--aware: a time date understands"; exit 1; }
    fi
    local app="${ARG_app:-}"
    [[ -z "$app" || "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { error "--app: an app name"; exit 1; }

    local off fiso tiso
    off=$(date +%z)   # the server's offset, for its local-time logs
    fiso=$(date -u -d "@${from}" '+%Y-%m-%dT%H:%M:%SZ'); tiso=$(date -u -d "@${to}" '+%Y-%m-%dT%H:%M:%SZ')
    local tsv
    tsv=$( { _cmp_tl_auth "$from" "$to"; _cmp_tl_cipi; _cmp_tl_fail2ban; } 2>/dev/null || true )
    local ev
    ev=$(jq -R -s -c --arg off "$off" --argjson from "$from" --argjson to "$to" --arg app "$app" '
        def offsec($o): ($o[0:1]) as $s | (($o[1:3] | tonumber) * 3600 + ($o[3:5] | tonumber) * 60) | if $s == "-" then -. else . end;
        def isooff: (.[19:] | sub("^\\.[0-9]+"; "")) as $z
            | if $z == "" or $z == "Z" then 0 else offsec($z | gsub(":"; "")) end;
        split("\n") | map(select(length > 0) | split("\t"))
        | map(. as $r | ($r[1] | (try (
                if $r[0] == "iso" then ((.[0:19] | strptime("%Y-%m-%dT%H:%M:%S") | mktime) - isooff)
                else ((.[0:19] | sub("T"; " ") | strptime("%Y-%m-%d %H:%M:%S") | mktime) - offsec($off)) end) catch null)) as $e
              | select($e != null and $e >= $from and $e <= $to)
              | {epoch: $e, ts: ($e | todate), source: $r[2], category: $r[3], actor: ($r[4] // ""), ip: ($r[5] // ""),
                 app: ($r[6] // ""), summary: ($r[7] // "")})
        | map(select($app == "" or .app == $app or .app == "" ))' <<<"$tsv" 2>/dev/null) || ev='[]'
    # Ledgers in UTC: the panel API (audit.log) and the deploys.
    local api dep
    api=$(_cmp_audit_records cipi-api "$fiso" "$tiso" | jq -s -c --arg app "$app" '
        map(select($app == "" or (.app // "") == $app)
            | {epoch: (.ts | fromdateiso8601? // 0), ts, source: "panel API", category: "api",
               actor: ((.token.name // "token") + (if (.actor // "") != "" then " / " + .actor + " (claimed)" else "" end)),
               ip: (.ip // ""), app: (.app // ""),
               summary: ((.method // "") + " " + (.path // "") + " → " + ((.status // "") | tostring) + (if (.job_id // "") != "" then " job " + .job_id else "" end))})' 2>/dev/null) || api='[]'
    dep='[]'
    [[ -f "${CIPI_LOG}/deploys.jsonl" ]] && dep=$(jq -s -c --arg f "$fiso" --arg t "$tiso" --arg app "$app" '
        map(select(.ts >= $f and .ts <= $t and ($app == "" or .app == $app))
            | {epoch: (.ts | fromdateiso8601? // 0), ts, source: "deploys.jsonl", category: "deploy",
               actor: ((.operator // "") + (if (.claimed.actor // "") != "" then " / " + .claimed.actor + " (claimed)" else "" end)),
               ip: (.ip // ""), app, summary: (.event + " " + (.release // "") + (if (.commit // "") != "" then " " + .commit[0:12] else "" end) + " (" + (.origin // "") + ")")})' \
        "${CIPI_LOG}/deploys.jsonl" 2>/dev/null) || dep='[]'
    # The ledger of actions: every change made through cipi, with who and from where.
    local act='[]'
    [[ -f "${CIPI_LOG}/actions.jsonl" ]] && act=$(jq -s -c --arg f "$fiso" --arg t "$tiso" --arg app "$app" '
        map(select(type == "object" and (.ts // "") >= $f and (.ts // "") <= $t and ($app == "" or (.app // "") == $app))
            | {epoch: (.ts | fromdateiso8601? // 0), ts, source: "actions.jsonl", category: "cipi",
               actor: ((.operator // "") + (if (.key // "") != "" then " (" + .key + ")" elif (.sudo_user // "") != "" then " / " + .sudo_user else "" end)),
               ip: (.ip // ""), app: (.app // ""),
               summary: ((.action // "") + "  [" + (.command // "") + ", " + (.origin // "") + "]")})' \
        "${CIPI_LOG}/actions.jsonl" 2>/dev/null) || act='[]'
    [[ -n "$ev" ]] || ev='[]'; [[ -n "$api" ]] || api='[]'; [[ -n "$dep" ]] || dep='[]'; [[ -n "$act" ]] || act='[]'
    local all
    all=$(jq -c -n --argjson a "$ev" --argjson b "$api" --argjson c "$dep" --argjson d "$act" '$a + $b + $c + $d | sort_by(.epoch) | map(del(.epoch))')

    local meta
    meta=$(jq -n -c --arg host "$(hostname -f 2>/dev/null || hostname)" --arg f "$fiso" --arg t "$tiso" --arg app "$app" \
        --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg by "${SUDO_USER:-$(id -un)}" \
        --arg aware "${aware:+$(date -u -d "@${aware}" '+%Y-%m-%dT%H:%M:%SZ')}" \
        --arg w24 "${aware:+$(date -u -d "@$((aware + 86400))" '+%Y-%m-%dT%H:%M:%SZ')}" \
        --arg w72 "${aware:+$(date -u -d "@$((aware + 259200))" '+%Y-%m-%dT%H:%M:%SZ')}" \
        --arg m1 "${aware:+$(_cmp_plus_month "$aware")}" \
        --argjson nis2 "$(_cmp_profile | jq -c '{nis2, contact, authority}')" \
        '{host: $host, from: $f, to: $t, app: (if $app == "" then null else $app end), generated_at: $at, generated_by: $by,
          profile: $nis2,
          deadlines: (if $aware == "" then null else {aware: $aware,
              nis2_early_warning: $w24, nis2_notification: $w72, gdpr_art33: $w72, nis2_final_report: $m1} end),
          sources: ["auth.log (SSH, sudo, su)", "actions.jsonl (changes made through cipi)", "cipi.log (before the ledger)", "events.log", "fail2ban.log", "audit.log (panel API)", "deploys.jsonl"],
          note: "Times in UTC. Local-time logs converted with the server offset at the time of export."}')
    local doc; doc=$(jq -n --argjson m "$meta" --argjson e "$all" '{meta: $m, events: $e}')
    log_action "COMPLIANCE TIMELINE: ${fiso} → ${tiso}${app:+ app=${app}} events=$(jq length <<<"$all")"

    local md
    md=$(jq -r '
        "# Incident timeline — \(.meta.host)", "",
        "| | |", "|---|---|",
        "| Window (UTC) | \(.meta.from) → \(.meta.to) |",
        (if .meta.app then "| App | \(.meta.app) |" else empty end),
        "| Generated | \(.meta.generated_at) by \(.meta.generated_by) |",
        (if .meta.profile.nis2 then "| NIS2 | \(.meta.profile.nis2) |" else empty end),
        (if .meta.profile.authority then "| Notify | \(.meta.profile.authority) |" else empty end),
        "",
        (if .meta.deadlines then
            "## Deadlines", "",
            "Aware of the incident: **\(.meta.deadlines.aware)**", "",
            "- NIS2 early warning (Art. 23(4)(a)): by **\(.meta.deadlines.nis2_early_warning)**",
            "- NIS2 incident notification (Art. 23(4)(b)): by **\(.meta.deadlines.nis2_notification)**",
            "- GDPR personal data breach (Art. 33): by **\(.meta.deadlines.gdpr_art33)** — the controller notifies",
            "- NIS2 final report (Art. 23(4)(d)): by **\(.meta.deadlines.nis2_final_report)**", ""
         else empty end),
        "## Events (\(.events | length))", "",
        "| Time (UTC) | Source | What | Who | From | App | Detail |",
        "|---|---|---|---|---|---|---|",
        (.events[] | "| \(.ts) | \(.source) | \(.category) | \(.actor | gsub("\\|"; "/")) | \(.ip) | \(.app) | \(.summary | gsub("\\|"; "/")) |"),
        "", "> \(.meta.note)"' <<<"$doc")

    if [[ -n "${ARG_out:-}" ]]; then
        [[ "$ARG_out" == /* ]] || { error "--out must be an absolute path"; exit 1; }
        local dir
        dir="${ARG_out%/}/timeline-$(hostname -s 2>/dev/null || hostname)-$(date -u '+%Y%m%dT%H%M%SZ')"
        ( umask 077; mkdir -p "$dir" ) || { error "Cannot create ${dir}"; exit 1; }
        printf '%s\n' "$doc" > "${dir}/timeline.json"
        printf '%s\n' "$md" > "${dir}/timeline.md"
        ( cd "$dir" && sha256sum timeline.json timeline.md > SHA256SUMS )
        chmod 600 "${dir}"/* 2>/dev/null || true
        if [[ "${ARG_json:-}" == "true" ]]; then
            jq --arg d "$dir" '. + {bundle: $d}' <<<"$doc"
        else
            success "Timeline: $(jq length <<<"$all") event(s) → ${dir}"
            echo -e "  ${DIM}timeline.md, timeline.json, SHA256SUMS — root only. It lists addresses and user names: share it with whom handles the incident.${NC}"
        fi
        return 0
    fi
    if [[ "${ARG_json:-}" == "true" ]]; then echo "$doc"; else echo "$md"; fi
}
