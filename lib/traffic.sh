#!/bin/bash
#############################################
# Cipi — traffic: what nginx served for each app, and swap
#
#   cipi traffic [list] [--range=24h] [--json]       every app: requests, bandwidth, errors
#   cipi traffic <app> [--range=1h|6h|24h|7d|30d] [--top=10] [--json]
#                                                    requests, bandwidth, visitors, statuses, bots,
#                                                    the most asked and the heaviest addresses, 404s,
#                                                    5xx, clients, referrers, a timeline — and, with
#                                                    timing on, how long requests took and the slow ones
#   cipi traffic timing [status|on|off] [--json]     the time each request took, in the access logs
#
#   cipi swap [status] [--json]
#   cipi swap resize <size>                          2G, 4096M — made again at that size
#   cipi swap off | on
#   cipi swap swappiness <0-100>
#
# Traffic is read from the access log nginx already writes for each app
# (/var/log/cipi-apps/<app>/nginx-access.log and its rotated copies): nothing
# is installed, nothing is sent anywhere, and nothing is kept beyond what the
# log's rotation keeps. Addresses are counted without their query strings.
#
# nginx's usual log line does not say how long a request took. `timing on`
# adds two fields at the end of every app's line — rt= the whole request,
# urt= the app's share — and leaves the rest as it was: what reads those
# logs (fail2ban, CrowdSec, a log shipper) still finds what it looked for.
#############################################

[[ -z "${TRAFFIC_CONF:-}" ]]     && readonly TRAFFIC_CONF="/etc/nginx/conf.d/cipi-traffic.conf"
[[ -z "${TRAFFIC_LOG_ROOT:-}" ]] && readonly TRAFFIC_LOG_ROOT="/var/log/cipi-apps"
[[ -z "${TRAFFIC_PY:-}" ]]       && readonly TRAFFIC_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-traffic.py"
[[ -z "${TRAFFIC_MAX_LINES:-}" ]] && readonly TRAFFIC_MAX_LINES=3000000
[[ -z "${SWAP_FILE:-}" ]]        && readonly SWAP_FILE="/var/swap.1"
[[ -z "${SWAP_FSTAB:-}" ]]       && readonly SWAP_FSTAB="/etc/fstab"
[[ -z "${SWAP_SYSCTL:-}" ]]      && readonly SWAP_SYSCTL="/etc/sysctl.d/99-cipi-swap.conf"

traffic_timing_enabled() { [[ -f "$TRAFFIC_CONF" ]]; }

# "<seconds> <bucket seconds>" for a range; nothing when it is not one.
_traffic_range() {
    case "${1:-24h}" in
        1h) echo "3600 300" ;; 6h) echo "21600 900" ;; 12h) echo "43200 1800" ;; 24h|1d) echo "86400 3600" ;;
        7d) echo "604800 21600" ;; 30d) echo "2592000 86400" ;; *) return 1 ;;
    esac
}

# The log and its rotated copies, newest first; the old ones only for a long range.
_traffic_files() {   # <app> <range seconds>
    local d="${TRAFFIC_LOG_ROOT}/$1" f
    [[ -f "${d}/nginx-access.log" ]] && echo "${d}/nginx-access.log"
    [[ -f "${d}/nginx-access.log.1" ]] && echo "${d}/nginx-access.log.1"
    (( $2 > 86400 )) || return 0
    for f in "${d}"/nginx-access.log.[0-9]*.gz "${d}"/nginx-access.log-*; do [[ -f "$f" ]] && echo "$f"; done | sort -V
    return 0
}

traffic_json() {   # <app> <range> <top>
    local app="$1" range="$2" top="$3" secs bucket now j
    read -r secs bucket <<< "$(_traffic_range "$range")"
    now=$(date +%s)
    local -a files=(); local f
    while IFS= read -r f; do [[ -n "$f" ]] && files+=("$f"); done < <(_traffic_files "$app" "$secs")
    if (( ${#files[@]} == 0 )); then
        j='{"requests":0,"bytes":0,"visitors":0,"statuses":{"2xx":0,"3xx":0,"4xx":0,"5xx":0},"codes":{},"methods":{},"bots":{"hits":0,"share":0},"top_paths":[],"top_bytes":[],"top_404":[],"top_5xx":[],"top_ips":[],"top_agents":[],"top_referrers":[],"timeline":[],"timing":null,"first_at":null,"last_at":null,"lines_read":0,"unparsed":0,"truncated":false}'
    else
        j=$(python3 -I "$TRAFFIC_PY" "$(( now - secs ))" "$now" "$bucket" "$top" "$TRAFFIC_MAX_LINES" "${files[@]}") || return 1
    fi
    jq -c --arg a "$app" --arg r "$range" --argjson t "$(traffic_timing_enabled && echo true || echo false)" '{app: $a, range: $r, timing_enabled: $t} + .' <<< "$j"
}

_traffic_bytes() { awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.1f GB", b / 1073741824; else if (b >= 1048576) printf "%.1f MB", b / 1048576; else printf "%d KB", b / 1024 }'; }

_traffic_show() {
    local app="$1"; shift
    unset ARG_range ARG_top 2>/dev/null || true; parse_args "$@"
    local range="${ARG_range:-24h}" top="${ARG_top:-10}" j
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _traffic_range "$range" >/dev/null || { error "--range is one of: 1h, 6h, 12h, 24h, 7d, 30d"; exit 1; }
    [[ "$top" =~ ^[0-9]{1,3}$ ]] && (( top >= 1 && top <= 100 )) || { error "--top is 1 to 100"; exit 1; }
    j=$(traffic_json "$app" "$range" "$top") || { error "Could not read the access log of '${app}'"; exit 1; }
    if [[ "${ARG_json:-}" == true ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Traffic of ${app}${NC} — the last ${range}"
    if [[ "$(jq -r '.requests' <<< "$j")" == 0 ]]; then echo -e "  No request in the access log for that time.\n"; return 0; fi
    printf "  %-12s %s\n" "Requests" "$(jq -r '.requests' <<< "$j")  ($(jq -r '.visitors' <<< "$j") addresses, $(jq -r '.bots.share' <<< "$j")% from bots and scripts)"
    printf "  %-12s %s\n" "Bandwidth" "$(_traffic_bytes "$(jq -r '.bytes' <<< "$j")")"
    printf "  %-12s %s\n" "Answers" "$(jq -r '.statuses | "2xx \(.["2xx"]) · 3xx \(.["3xx"]) · 4xx \(.["4xx"]) · 5xx \(.["5xx"])"' <<< "$j")"
    if jq -e '.timing' <<< "$j" >/dev/null; then
        printf "  %-12s %s\n" "Time" "$(jq -r '.timing | "half under \(.p50_ms) ms · 95% under \(.p95_ms) ms · 99% under \(.p99_ms) ms · the slowest \(.max_ms) ms"' <<< "$j")"
    else
        printf "  %-12s %s\n" "Time" "not in the log — cipi traffic timing on"
    fi
    echo -e "\n  ${BOLD}Most asked${NC}"
    jq -r '.top_paths[] | [.hits, .path] | @tsv' <<< "$j" | while IFS=$'\t' read -r h p; do printf "  %8s  %s\n" "$h" "$p"; done
    if jq -e '.timing and (.timing.slow_paths | length) > 0' <<< "$j" >/dev/null; then
        echo -e "\n  ${BOLD}Slowest on average${NC} ${DIM}(pages, not files)${NC}"
        jq -r '.timing.slow_paths[] | ["\(.avg_ms) ms", "\(.hits)×", .path] | @tsv' <<< "$j" | while IFS=$'\t' read -r a h p; do printf "  %8s  %6s  %s\n" "$a" "$h" "$p"; done
    fi
    if jq -e '(.top_5xx | length) > 0' <<< "$j" >/dev/null; then
        echo -e "\n  ${BOLD}Errors (5xx)${NC}"
        jq -r '.top_5xx[] | [.hits, .path] | @tsv' <<< "$j" | while IFS=$'\t' read -r h p; do printf "  %8s  %s\n" "$h" "$p"; done
    fi
    if jq -e '(.top_404 | length) > 0' <<< "$j" >/dev/null; then
        echo -e "\n  ${BOLD}Not found (404)${NC}"
        jq -r '.top_404[:5][] | [.hits, .path] | @tsv' <<< "$j" | while IFS=$'\t' read -r h p; do printf "  %8s  %s\n" "$h" "$p"; done
    fi
    echo -e "\n  ${BOLD}Who${NC}"
    jq -r '.top_ips[:5][] | [.hits, .ip] | @tsv' <<< "$j" | while IFS=$'\t' read -r h p; do printf "  %8s  %s\n" "$h" "$p"; done
    jq -e '.truncated' <<< "$j" >/dev/null && echo -e "\n  ${DIM}The log is long: the first $(jq -r '.lines_read' <<< "$j") lines were read.${NC}"
    echo ""
}

_traffic_list() {
    unset ARG_range 2>/dev/null || true; parse_args "$@"
    local range="${ARG_range:-24h}" a rows="[]" j
    _traffic_range "$range" >/dev/null || { error "--range is one of: 1h, 6h, 12h, 24h, 7d, 30d"; exit 1; }
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        j=$(traffic_json "$a" "$range" 1 2>/dev/null) || continue
        rows=$(jq -c --argjson r "$(jq -c '{app, requests, bytes, visitors, errors: .statuses["5xx"], not_found: (.codes["404"] // 0), bots: .bots.share, p95_ms: (.timing.p95_ms // null)}' <<< "$j")" '. + [$r]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    rows=$(jq -c 'sort_by(-.requests)' <<< "$rows")
    if [[ "${ARG_json:-}" == true ]]; then jq -n --arg r "$range" --argjson a "$rows" --argjson t "$(traffic_timing_enabled && echo true || echo false)" '{range: $r, timing_enabled: $t, apps: $a}'; return 0; fi
    echo -e "\n${BOLD}Traffic${NC} — the last ${range}\n"
    printf "  %-18s %10s %12s %10s %8s %8s %s\n" "APP" "REQUESTS" "BANDWIDTH" "ADDRESSES" "5xx" "BOTS" "95% UNDER"
    jq -r '.[] | [.app, .requests, .bytes, .visitors, .errors, "\(.bots)%", (if .p95_ms then "\(.p95_ms) ms" else "-" end)] | @tsv' <<< "$rows" | while IFS=$'\t' read -r a r b v e bo p; do
        printf "  %-18s %10s %12s %10s %8s %8s %s\n" "$a" "$r" "$(_traffic_bytes "$b")" "$v" "$e" "$bo" "$p"
    done
    echo ""
}

# ── timing: two fields at the end of every app's log line ────────
_traffic_timing() {
    local act="${1:-status}"; shift || true
    case "$act" in
        status|--json)
            local on=false n=0 f; traffic_timing_enabled && on=true
            while IFS= read -r f; do [[ -n "$f" ]] && grep -q 'nginx-access.log cipi_timed;$' "$f" 2>/dev/null && n=$((n + 1)); done < <(_nginx_app_vhosts)
            if [[ "$act" == --json || " $* " == *" --json "* ]]; then jq -n --argjson on "$on" --argjson n "$n" '{enabled: $on, vhosts: $n}'; return 0; fi
            echo -e "\n${BOLD}Request times in the access logs${NC}"
            if [[ "$on" == true ]]; then printf "  %-8s %b\n" "State" "${GREEN}on${NC} — ${n} app vhost(s) log rt= and urt="
            else printf "  %-8s %s\n" "State" "off — cipi traffic timing on"; fi
            echo "" ;;
        on|off)
            local want="$act" bak f out
            if [[ "$want" == on ]] && traffic_timing_enabled; then info "Already on"; return 0; fi
            if [[ "$want" == off ]] && ! traffic_timing_enabled; then info "Already off"; return 0; fi
            nginx -t >/dev/null 2>&1 || { error "nginx configuration is already invalid — fix it first (nginx -t)"; exit 1; }
            bak=$(mktemp -d) || { error "mktemp failed"; exit 1; }
            while IFS= read -r f; do [[ -n "$f" ]] && cp -p "$f" "${bak}/$(basename "$f")"; done < <(_nginx_app_vhosts)
            if [[ "$want" == on ]]; then
                mkdir -p "$(dirname "$TRAFFIC_CONF")"
                printf '%s\n' "# Written by Cipi (cipi traffic timing on): nginx's usual line, then how long the request took (rt)" "# and how long the app took to answer (urt). Nothing before those two fields changes." \
                    "log_format cipi_timed '\$remote_addr - \$remote_user [\$time_local] \"\$request\" \$status \$body_bytes_sent \"\$http_referer\" \"\$http_user_agent\" rt=\$request_time urt=\$upstream_response_time';" > "$TRAFFIC_CONF"
                chmod 644 "$TRAFFIC_CONF"
            fi
            while IFS= read -r f; do [[ -n "$f" ]] && { nginx_vhost_timing "$f" "$want" || warn "Could not write ${f}"; }; done < <(_nginx_app_vhosts)
            [[ "$want" == off ]] && rm -f "$TRAFFIC_CONF"
            if ! out=$(nginx -t 2>&1) || ! systemctl reload nginx; then
                while IFS= read -r f; do [[ -n "$f" && -f "${bak}/$(basename "$f")" ]] && cp -p "${bak}/$(basename "$f")" "$f"; done < <(_nginx_app_vhosts)
                if [[ "$want" == on ]]; then rm -f "$TRAFFIC_CONF"; else
                    printf '%s\n' "log_format cipi_timed '\$remote_addr - \$remote_user [\$time_local] \"\$request\" \$status \$body_bytes_sent \"\$http_referer\" \"\$http_user_agent\" rt=\$request_time urt=\$upstream_response_time';" > "$TRAFFIC_CONF"
                fi
                rm -rf "${bak:?}"; nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
                error "nginx refused the configuration — nothing changed"
                printf '%s\n' "${out:-}" | grep -E 'emerg|error' | head -3 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
                exit 1
            fi
            rm -rf "${bak:?}"
            log_action "TRAFFIC TIMING: ${want}"
            if [[ "$want" == on ]]; then success "Every app's access log now says how long each request took — cipi traffic <app> shows the slow ones from here on"
            else success "The access logs are nginx's usual lines again"; fi ;;
        *) error "Use: cipi traffic timing status|on|off"; exit 1 ;;
    esac
}

traffic_command() {
    local sub="${1:-list}"
    case "$sub" in
        list|--json|--range=*) [[ "$sub" == list ]] && shift || true; _traffic_list "$@" ;;
        timing) shift; declare -f _nginx_app_vhosts >/dev/null 2>&1 || source "${CIPI_LIB}/nginx.sh"; _traffic_timing "$@" ;;
        *) shift; _traffic_show "$sub" "$@" ;;
    esac
}

# ── swap ─────────────────────────────────────────────────────────
_swap_size_mb() {   # 2G, 4096M → megabytes
    local v="${1^^}"
    [[ "$v" =~ ^([0-9]{1,6})([MG])B?$ ]] || return 1
    [[ "${BASH_REMATCH[2]}" == G ]] && echo $(( BASH_REMATCH[1] * 1024 )) || echo "${BASH_REMATCH[1]}"
}
swap_status_json() {
    local total used on=false size=0 swp
    read -r total used < <(free -m 2>/dev/null | awk '/^Swap:/ { print $2, $3 }') || true
    grep -q "^${SWAP_FILE} " /proc/swaps 2>/dev/null && on=true
    [[ -f "$SWAP_FILE" ]] && size=$(( $(stat -c %s "$SWAP_FILE" 2>/dev/null || echo 0) / 1048576 ))
    swp=$(cat /proc/sys/vm/swappiness 2>/dev/null || echo 60)
    jq -n -c --arg f "$SWAP_FILE" --argjson on "$on" --argjson size "$size" --argjson total "${total:-0}" --argjson used "${used:-0}" --argjson swp "${swp:-60}" \
        --argjson ram "$(free -m 2>/dev/null | awk '/^Mem:/ { print $2 }' || echo 0)" \
        --argjson others "$(awk -v f="$SWAP_FILE" 'NR > 1 && $1 != f { n++ } END { print n + 0 }' /proc/swaps 2>/dev/null || echo 0)" \
        '{file: $f, exists: ($size > 0), enabled: $on, size_mb: $size, total_mb: $total, used_mb: $used, swappiness: $swp, ram_mb: $ram, other_swaps: $others}'
}
_swap_fstab() {   # on|off
    [[ -f "$SWAP_FSTAB" ]] || return 0
    grep -v "^${SWAP_FILE}[[:space:]]" "$SWAP_FSTAB" > "${SWAP_FSTAB}.cipi-tmp" || true
    [[ "$1" == on ]] && echo "${SWAP_FILE} none swap sw 0 0" >> "${SWAP_FSTAB}.cipi-tmp"
    cat "${SWAP_FSTAB}.cipi-tmp" > "$SWAP_FSTAB"; rm -f "${SWAP_FSTAB}.cipi-tmp"
}
swap_command() {
    local sub="${1:-status}"; shift || true
    case "$sub" in
        status|--json)
            local j; j=$(swap_status_json)
            if [[ "$sub" == --json || " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
            echo -e "\n${BOLD}Swap${NC}"
            if [[ "$(jq -r '.enabled' <<< "$j")" == true ]]; then printf "  %-11s %s\n" "State" "on — $(jq -r '.size_mb' <<< "$j") MB in ${SWAP_FILE}, $(jq -r '.used_mb' <<< "$j") MB used"
            else printf "  %-11s %s\n" "State" "$(jq -r 'if .exists then "off (the file is there: cipi swap on)" else "none — cipi swap resize 2G makes it" end' <<< "$j")"; fi
            printf "  %-11s %s\n" "Swappiness" "$(jq -r '.swappiness' <<< "$j")  (how eagerly memory is moved to it: 10 is Cipi's, 60 the kernel's)"
            printf "  %-11s %s\n" "Memory" "$(jq -r '.ram_mb' <<< "$j") MB"
            echo "" ;;
        resize)
            local want="${1:-}" mb free had=false
            mb=$(_swap_size_mb "$want") || { error "cipi swap resize <size>  — 2G, 4096M"; exit 1; }
            (( mb >= 256 && mb <= 65536 )) || { error "A swap file is 256M to 64G"; exit 1; }
            free=$(df -BM --output=avail "$(dirname "$SWAP_FILE")" 2>/dev/null | tail -n 1 | tr -dc '0-9' || echo 0)
            local cur=0; [[ -f "$SWAP_FILE" ]] && cur=$(( $(stat -c %s "$SWAP_FILE") / 1048576 ))
            (( free + cur >= mb + 1024 )) || { error "Not enough room on the disk for a ${want} swap file (1 GB is left free)"; exit 1; }
            if grep -q "^${SWAP_FILE} " /proc/swaps 2>/dev/null; then
                had=true
                # What is in swap has to fit back in memory for the moment the file is made again.
                local used avail; used=$(free -m | awk '/^Swap:/ { print $3 }'); avail=$(free -m | awk '/^Mem:/ { print $7 }')
                (( ${avail:-0} > ${used:-0} + 128 )) || { error "${used} MB are in swap and only ${avail} MB of memory are free: there is nowhere to put them while the file is made again"; exit 1; }
                step "Emptying the swap in use..."
                swapoff "$SWAP_FILE" || { error "swapoff failed — nothing changed"; exit 1; }
            fi
            step "A ${mb} MB swap file..."
            rm -f "$SWAP_FILE"
            if ! { ( umask 077; fallocate -l "${mb}M" "$SWAP_FILE" 2>/dev/null || dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$mb" status=none ) && chmod 600 "$SWAP_FILE" && mkswap "$SWAP_FILE" >/dev/null 2>&1 && swapon "$SWAP_FILE"; }; then
                # Some file systems (btrfs, a copy-on-write disk) refuse a swap file made by fallocate.
                rm -f "$SWAP_FILE"
                dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$mb" status=none && chmod 600 "$SWAP_FILE" && mkswap "$SWAP_FILE" >/dev/null 2>&1 && swapon "$SWAP_FILE" \
                    || { rm -f "$SWAP_FILE"; _swap_fstab off; error "The swap file could not be made — the server now has no swap from Cipi"; exit 1; }
            fi
            _swap_fstab on
            log_action "SWAP: ${mb} MB"
            if [[ "$had" == true ]]; then success "Swap is ${mb} MB (the file was made again)"; else success "Swap is ${mb} MB"; fi ;;
        off)
            grep -q "^${SWAP_FILE} " /proc/swaps 2>/dev/null || { _swap_fstab off; info "Swap is already off"; return 0; }
            local used avail; used=$(free -m | awk '/^Swap:/ { print $3 }'); avail=$(free -m | awk '/^Mem:/ { print $7 }')
            (( ${avail:-0} > ${used:-0} + 128 )) || { error "${used} MB are in swap and only ${avail} MB of memory are free: turning it off now would end programs"; exit 1; }
            swapoff "$SWAP_FILE" || { error "swapoff failed"; exit 1; }
            _swap_fstab off; log_action "SWAP: off"
            success "Swap is off (the file stays: cipi swap on)" ;;
        on)
            [[ -f "$SWAP_FILE" ]] || { error "There is no swap file — cipi swap resize 2G makes it"; exit 1; }
            grep -q "^${SWAP_FILE} " /proc/swaps 2>/dev/null || swapon "$SWAP_FILE" || { mkswap "$SWAP_FILE" >/dev/null 2>&1 && swapon "$SWAP_FILE"; } || { error "swapon failed"; exit 1; }
            _swap_fstab on; log_action "SWAP: on"
            success "Swap is on" ;;
        swappiness)
            local v="${1:-}"
            [[ "$v" =~ ^[0-9]{1,3}$ ]] && (( v <= 100 )) || { error "cipi swap swappiness <0-100>  — 10 is Cipi's: swap only when memory is nearly full"; exit 1; }
            sysctl -q "vm.swappiness=${v}" >/dev/null 2>&1 || { error "sysctl refused vm.swappiness=${v}"; exit 1; }
            mkdir -p "$(dirname "$SWAP_SYSCTL")"; printf '%s\n' "# Written by Cipi (cipi swap swappiness)" "vm.swappiness=${v}" > "$SWAP_SYSCTL"
            log_action "SWAP: swappiness ${v}"
            success "Swappiness is ${v}, now and after a reboot" ;;
        *) error "Use: cipi swap status|resize <size>|on|off|swappiness <0-100>"; exit 1 ;;
    esac
}
