#!/bin/bash
#############################################
# Cipi — Fail2ban (+ CrowdSec, when enabled) IP management
#
#   cipi ban list  [--from=<jail>|crowdsec] [--json]   who is banned, where, for how long
#   cipi ban check <IP> [--json]                       where one address is banned, and until when
#   cipi ban lift  <IP> [--from=<jail>|crowdsec]       lift its bans: all of them, or one source
#   cipi ban unban <IP>                                the same as lift (the panel and scripts use it)
#
# A source is a fail2ban jail — sshd (failed SSH logins), recidive (repeat
# offenders: banned again and again within a day, kept out for a week) —
# or CrowdSec. Lifting a ban in a jail also clears that address's record in
# the jail (fail2ban's database), so its next ban there starts short again.
#############################################

ban_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        list)        _ban_list "$@" ;;
        check)       _ban_check "$@" ;;
        lift|unban)  _ban_unban "$@" ;;
        *)           error "Usage: cipi ban list | cipi ban check <IP> | cipi ban lift <IP> [--from=<jail>|crowdsec]"; exit 1 ;;
    esac
}

_ban_fail2ban_running() {
    systemctl is-active --quiet fail2ban 2>/dev/null
}

_ban_crowdsec_running() {
    command -v cscli >/dev/null 2>&1 && systemctl is-active --quiet crowdsec 2>/dev/null
}

# An address (or a CrowdSec range) and nothing else: it reaches fail2ban-client
# and cscli, from the shell and from the panel.
_ban_valid_ip() {   # <ip>
    local ip="$1"
    [[ -n "$ip" && "$ip" != -* && "$ip" =~ ^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$ && ( "$ip" == *.* || "$ip" == *:* ) ]]
}

# The first argument that is not an option.
_ban_arg() {
    local a
    for a in "$@"; do [[ "$a" == --* ]] || { printf '%s' "$a"; return 0; }; done
}

# The jails fail2ban runs, one per line; names it could not have are left out.
_ban_jails() {
    local j
    for j in $(fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' ' ' || true); do
        [[ "$j" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] && echo "$j"
    done
    return 0
}

# What a jail is for, for people; nothing for a jail Cipi did not set up.
_ban_jail_desc() {   # <jail>
    case "$1" in
        sshd)     echo "failed SSH logins" ;;
        recidive) echo "repeat offenders" ;;
    esac
    return 0
}
_ban_jail_label() {   # <jail>
    local d; d=$(_ban_jail_desc "$1")
    echo "$1${d:+ (${d})}"
}

# The addresses a jail holds now, one per line.
_ban_jail_ips() {   # <jail>
    fail2ban-client status "$1" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*//p' | tr ' \t' '\n\n' | sed '/^$/d' || true
}

# Each ban of a jail with its times: ip \t since \t until \t bantime \t left
# (seconds; until empty and left -1 for a ban that never ends). Read from
# `fail2ban-client get <jail> banip --with-time` (fail2ban 0.11+); nothing
# when fail2ban cannot say — the addresses alone are in _ban_jail_ips.
_ban_jail_times() {   # <jail>
    fail2ban-client get "$1" banip --with-time 2>/dev/null | python3 -I -c '
import re, sys, time
now = time.time()
pat = re.compile(r"^(\S+)\s+(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) \+ (-?\d+) = (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s*$")
for line in sys.stdin:
    m = pat.match(line.rstrip("\n"))
    if not m:
        continue
    ip, since, bantime, until = m.group(1), m.group(2), int(m.group(3)), m.group(4)
    if bantime < 0:
        print("%s\t%s\t\t%d\t-1" % (ip, since, bantime))
        continue
    try:
        left = max(0, int(time.mktime(time.strptime(until, "%Y-%m-%d %H:%M:%S")) - now))
    except (ValueError, OverflowError):
        left = 0
    print("%s\t%s\t%s\t%d\t%d" % (ip, since, until, bantime, left))
' 2>/dev/null || true
}

# 7d, 6d 23h, 3h 12m, 45m, 30s — what is left of a ban.
_ban_left() {   # <seconds>
    local s="${1:-0}" d h m
    [[ "$s" =~ ^-?[0-9]+$ ]] || { echo "?"; return; }
    (( s < 0 )) && { echo "for good"; return; }
    d=$(( s / 86400 )); h=$(( s % 86400 / 3600 )); m=$(( s % 3600 / 60 ))
    if   (( d > 0 )); then (( h > 0 )) && echo "${d}d ${h}h" || echo "${d}d"
    elif (( h > 0 )); then (( m > 0 )) && echo "${h}h ${m}m" || echo "${h}h"
    elif (( m > 0 )); then echo "${m}m"
    else echo "${s}s"; fi
}

# "6d 22h left", or "for good".
_ban_left_phrase() {   # <seconds, -1 for good>
    [[ "${1:-}" == -1 ]] && { echo "for good"; return; }
    echo "$(_ban_left "$1") left"
}

# Every ban of one jail as JSON: [{ip, since, until, bantime, left, permanent}],
# times null when fail2ban does not give them.
_ban_jail_json() {   # <jail>
    local times ips
    times=$(_ban_jail_times "$1")
    ips=$(_ban_jail_ips "$1")
    jq -n -c --arg t "$times" --arg i "$ips" '
        ($t | split("\n") | map(select(length > 0) | split("\t")
            | {key: .[0], value: {since: .[1], until: (if .[2] == "" then null else .[2] end),
                                  bantime: (.[3] | tonumber), left: (.[4] | tonumber)}}) | from_entries) as $tm
        | (($i | split("\n") | map(select(length > 0))) + ($tm | keys)) | unique
        | map(. as $ip | ($tm[$ip] // null) as $x
              | {ip: $ip, since: ($x.since // null), until: ($x.until // null), bantime: ($x.bantime // null),
                 left: (if $x == null then null elif $x.left < 0 then null else $x.left end),
                 permanent: (($x.left // 0) < 0)})'
}

# CrowdSec's decisions as JSON: [{ip, reason, duration, origin}]; for one
# address or range with --ip / --range.
_ban_crowdsec_json() {   # [<flag> <value>]
    local raw
    raw=$(cscli decisions list "$@" -o json 2>/dev/null || echo '[]')
    # `cscli decisions list -o json` returns ALERTS, each carrying its bans
    # under .decisions[]. Reading .value at the top level yielded an empty
    # string for every row, so the header printed a count and listed nobody.
    jq -c '[.[]?.decisions[]? | {ip: (.value // ""), reason: (.scenario // .origin // .type // ""),
            duration: (.duration // ""), origin: (.origin // "")} | select(.ip != "")]' <<< "${raw:-[]}" 2>/dev/null || echo '[]'
}

_ban_list() {
    local f2b=0 cs=0 from json
    unset ARG_from ARG_json 2>/dev/null || true
    parse_args "$@"
    from="${ARG_from:-}"; json="${ARG_json:-false}"
    _ban_fail2ban_running && f2b=1
    _ban_crowdsec_running && cs=1
    if [[ "$f2b" -eq 0 && "$cs" -eq 0 ]]; then
        error "Neither fail2ban nor CrowdSec is running"
        exit 1
    fi
    if [[ -n "$from" && ! "$from" =~ ^[A-Za-z0-9_.-]{1,64}$ ]]; then
        error "--from is a jail (sshd, recidive) or crowdsec"; exit 1
    fi

    local jails="" jail jout="[]" dec="[]"
    [[ "$f2b" -eq 1 ]] && jails=$(_ban_jails)
    if [[ -n "$from" && "$from" != crowdsec ]] && ! grep -qxF -- "$from" <<< "$jails"; then
        error "No jail '${from}'$([[ -n "$jails" ]] && echo " — the jails: $(paste -sd, <<< "$jails" | sed 's/,/, /g'), or crowdsec")"; exit 1
    fi
    if [[ "$f2b" -eq 1 ]]; then
        local parts=()
        for jail in $jails; do
            [[ -n "$from" && "$jail" != "$from" ]] && continue
            parts+=("$(jq -c --arg j "$jail" '{jail: $j, repeat_offenders: ($j == "recidive"), bans: .}' <<< "$(_ban_jail_json "$jail")")")
        done
        (( ${#parts[@]} )) && jout=$(printf '%s\n' "${parts[@]}" | jq -s -c '.')
    fi
    [[ "$cs" -eq 1 && ( -z "$from" || "$from" == crowdsec ) ]] && dec=$(_ban_crowdsec_json)

    if [[ "$json" == true ]]; then
        jq -n --argjson f "$([[ $f2b -eq 1 ]] && echo true || echo false)" --argjson c "$([[ $cs -eq 1 ]] && echo true || echo false)" \
              --argjson j "$jout" --argjson d "$dec" \
            '{fail2ban: {running: $f, jails: $j}, crowdsec: {running: $c, decisions: $d}}'
        return 0
    fi

    echo ""
    echo -e "  ${BOLD}Banned IPs${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local found=0 row n ip left
    while IFS= read -r row; do
        [[ -z "$row" ]] && continue
        n=$(jq '.bans | length' <<< "$row")
        (( n > 0 )) || continue
        found=1
        jail=$(jq -r .jail <<< "$row")
        echo -e "\n  ${BOLD}${CYAN}fail2ban:${jail}${NC} ${DIM}($(_ban_jail_desc "$jail" | sed 's/$/ · /' | tr -d '\n')${n} banned)${NC}"
        while IFS=$'\t' read -r ip left; do
            if [[ -n "$left" ]]; then echo -e "    ${RED}●${NC} ${ip}  ${DIM}$(_ban_left_phrase "$left")${NC}"
            else echo -e "    ${RED}●${NC} ${ip}"; fi
        done < <(jq -r '.bans[] | [.ip, (if .permanent then "-1" elif .left == null then "" else (.left | tostring) end)] | @tsv' <<< "$row")
    done < <(jq -c '.[]' <<< "$jout")
    n=$(jq 'length' <<< "$dec")
    if (( n > 0 )); then
        found=1
        echo -e "\n  ${BOLD}${CYAN}crowdsec${NC} ${DIM}(${n} decisions)${NC}"
        local val reason dur
        while IFS=$'\t' read -r val reason dur; do
            echo -e "    ${RED}●${NC} ${val}  ${DIM}${reason}${dur:+, ${dur} left}${NC}"
        done < <(jq -r '.[] | [.ip, .reason, .duration] | @tsv' <<< "$dec")
    fi
    if [[ "$found" -eq 0 ]]; then
        echo -e "\n  ${GREEN}No banned IPs${NC}"
    else
        echo -e "\n  ${DIM}Where one address is banned: cipi ban check <IP> · lift its bans: cipi ban lift <IP> [--from=<jail>]${NC}"
    fi
    echo ""
}

# Where one address is banned now, as JSON: {ip, banned, bans: [{source, jail,
# repeat_offenders, since, until, left, permanent} | {source: crowdsec, reason,
# duration, origin}], fail2ban, crowdsec}.
_ban_where_json() {   # <ip>
    local ip="$1" f2b=false cs=false jail ips parts=() dec="[]" flag="--ip"
    _ban_fail2ban_running && f2b=true
    _ban_crowdsec_running && cs=true
    if [[ "$f2b" == true && "$ip" != */* ]]; then
        for jail in $(_ban_jails); do
            # Read first, then matched: grep -q leaving early must not break the pipe.
            ips=$(_ban_jail_ips "$jail")
            grep -qxF -- "$ip" <<< "$ips" || continue
            parts+=("$(_ban_jail_json "$jail" | jq -c --arg j "$jail" --arg ip "$ip" \
                '(map(select(.ip == $ip))[0] // {ip: $ip}) | {source: "fail2ban", jail: $j, repeat_offenders: ($j == "recidive"),
                  since, until, bantime, left, permanent: (.permanent // false)}')")
        done
    fi
    if [[ "$cs" == true ]]; then
        [[ "$ip" == */* ]] && flag="--range"
        dec=$(_ban_crowdsec_json "$flag" "$ip" | jq -c 'map({source: "crowdsec", reason, duration, origin})')
    fi
    jq -n -c --arg ip "$ip" --argjson f "$f2b" --argjson c "$cs" \
          --argjson b "$( (( ${#parts[@]} )) && printf '%s\n' "${parts[@]}" | jq -s -c '.' || echo '[]')" --argjson d "$dec" \
        '{ip: $ip, banned: (($b + $d) | length > 0), bans: ($b + $d), fail2ban: $f, crowdsec: $c}'
}

# The bans of one address, for people (indented lines).
_ban_where_lines() {   # <where json>
    jq -r '.bans[] | if .source == "fail2ban"
        then "fail2ban\t\(.jail)\t\(if .permanent then "-1" elif .left == null then "" else (.left | tostring) end)\t\(.until // "")"
        else "crowdsec\t\(.reason)\t\(.duration)\t" end' <<< "$1" \
    | while IFS=$'\t' read -r src what left until; do
        if [[ "$src" == fail2ban ]]; then
            echo -e "    ${RED}●${NC} fail2ban:$(_ban_jail_label "$what")${left:+  ${DIM}$(_ban_left_phrase "$left")${until:+ (until ${until})}${NC}}"
        else
            echo -e "    ${RED}●${NC} crowdsec  ${DIM}${what}${left:+, ${left} left}${NC}"
        fi
    done
}

_ban_check() {
    local ip json w
    ip=$(_ban_arg "$@")
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    json="${ARG_json:-false}"
    [[ -z "$ip" ]] && { error "Usage: cipi ban check <IP> [--json]"; exit 1; }
    _ban_valid_ip "$ip" || { error "Not an IP address: ${ip}"; exit 1; }
    if ! _ban_fail2ban_running && ! _ban_crowdsec_running; then
        error "Neither fail2ban nor CrowdSec is running"
        exit 1
    fi
    w=$(_ban_where_json "$ip")
    if [[ "$json" == true ]]; then echo "$w"; return 0; fi
    echo ""
    if [[ "$(jq -r .banned <<< "$w")" != true ]]; then
        echo -e "  ${GREEN}${ip} is not banned${NC}"
        echo ""
        return 0
    fi
    echo -e "  ${BOLD}${ip}${NC} is banned:"
    _ban_where_lines "$w"
    if jq -e '.bans | any(.jail? == "recidive")' >/dev/null <<< "$w"; then
        echo -e "  ${DIM}recidive: fail2ban banned it again and again within a day, so it keeps it out for longer.${NC}"
    fi
    echo -e "\n  ${DIM}Lift them all: cipi ban lift ${ip} · one: cipi ban lift ${ip} --from=$(jq -r '.bans[0] | if .source == "fail2ban" then .jail else "crowdsec" end' <<< "$w")${NC}"
    echo ""
}

# `cipi ban lift` (and `cipi ban unban`, its name before): every ban of the
# address, or the one of a source with --from=<jail>|crowdsec. The name of the
# function stays: what checked it before checks it still.
_ban_unban() {
    local ip from
    ip=$(_ban_arg "$@")
    unset ARG_from 2>/dev/null || true
    parse_args "$@"
    from="${ARG_from:-}"
    [[ -z "$ip" ]] && { error "Usage: cipi ban lift <IP> [--from=<jail>|crowdsec]"; exit 1; }
    _ban_valid_ip "$ip" || { error "Not an IP address: ${ip}"; exit 1; }
    if [[ -n "$from" && ! "$from" =~ ^[A-Za-z0-9_.-]{1,64}$ ]]; then
        error "--from is a jail (sshd, recidive) or crowdsec"; exit 1
    fi

    local f2b=0 cs=0
    _ban_fail2ban_running && f2b=1
    _ban_crowdsec_running && cs=1
    if [[ "$f2b" -eq 0 && "$cs" -eq 0 ]]; then
        error "Neither fail2ban nor CrowdSec is running"
        exit 1
    fi

    local jails="" jail ips lifted=0 failed=0
    [[ "$f2b" -eq 1 ]] && jails=$(_ban_jails)
    if [[ -n "$from" && "$from" != crowdsec ]]; then
        if [[ "$f2b" -eq 0 ]]; then error "fail2ban is not running: no jail '${from}' to lift a ban from"; exit 1; fi
        if ! grep -qxF -- "$from" <<< "$jails"; then
            error "No jail '${from}' — the jails: $(paste -sd, <<< "$jails" | sed 's/,/, /g')$([[ "$cs" -eq 1 ]] && echo ", or crowdsec")"; exit 1
        fi
        [[ "$ip" == */* ]] && { error "fail2ban bans addresses, not ranges: --from=crowdsec for a range"; exit 1; }
    fi
    if [[ "$from" == crowdsec && "$cs" -eq 0 ]]; then
        error "CrowdSec is not running: nothing to lift there"; exit 1
    fi

    if [[ "$f2b" -eq 1 && "$ip" != */* && "$from" != crowdsec ]]; then
        for jail in $jails; do
            [[ -n "$from" && "$jail" != "$from" ]] && continue
            # The whole address: 1.2.3.4 is not in "11.2.3.45" (5.14.0; was a
            # substring, with every dot a wildcard). Read first, then matched.
            ips=$(_ban_jail_ips "$jail")
            grep -qxF -- "$ip" <<< "$ips" || continue
            if fail2ban-client set "$jail" unbanip "$ip" &>/dev/null; then
                echo -e "  Lifted the ban of ${CYAN}${ip}${NC} in ${BOLD}fail2ban:$(_ban_jail_label "$jail")${NC}"
                lifted=1
            else
                warn "fail2ban did not lift the ban of ${ip} in ${jail}"
                failed=1
            fi
        done
    fi

    if [[ "$cs" -eq 1 && ( -z "$from" || "$from" == crowdsec ) ]]; then
        # `cscli decisions delete` exits 0 whether it removed one decision or
        # none, so ask first — otherwise every unban claimed success.
        local had flag="--ip"
        [[ "$ip" == */* ]] && flag="--range"
        had=$(cscli decisions list "$flag" "$ip" -o json 2>/dev/null \
            | jq '[.[]?.decisions[]?] | length' 2>/dev/null) || had=0
        if [[ "${had:-0}" -gt 0 ]]; then
            if cscli decisions delete "$flag" "$ip" >/dev/null 2>&1; then
                echo -e "  Lifted the ban of ${CYAN}${ip}${NC} in ${BOLD}crowdsec${NC} ${DIM}(${had} decision(s))${NC}"
                lifted=1
            else
                warn "CrowdSec did not lift the ban of ${ip}"
                failed=1
            fi
        fi
    fi

    if [[ "$lifted" -eq 0 && "$failed" -eq 0 ]]; then
        if [[ -n "$from" ]]; then
            warn "${ip} is not banned in ${from}"
        else
            warn "${ip} is not currently banned"
        fi
    elif [[ "$lifted" -eq 1 ]]; then
        log_action "ban lift ${ip}${from:+ from=${from}}"
        success "Ban lifted: ${ip}${from:+ (${from})}"
    fi
    # One source lifted: say where the address is still kept out.
    if [[ -n "$from" ]]; then
        local w
        w=$(_ban_where_json "$ip")
        if [[ "$(jq -r .banned <<< "$w")" == true ]]; then
            echo -e "  ${YELLOW}Still banned:${NC}"
            _ban_where_lines "$w"
            echo -e "  ${DIM}Every ban at once: cipi ban lift ${ip}${NC}"
        fi
    fi
    [[ "$failed" -eq 0 ]] || exit 1
}
