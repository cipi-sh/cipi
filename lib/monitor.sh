#!/bin/bash
#############################################
# Cipi — System monitor
#
# `cipi health` watches app URLs; `cipi monitor` watches the server itself:
# disk, per-app disk limits, certificate expiry, services, queue workers, 5xx
# spikes, read-only filesystems, load. Checks run every 5 minutes from /etc/cron.d/cipi-monitor
# and alert through cipi_notify (email + configured channels) on state
# transitions only: ok → warn/crit fires once, fail → ok sends a recovery,
# a persisting failure re-alerts every `reminder_minutes` (default 4h).
#############################################

[[ -z "${MONITOR_CFG:-}" ]]          && readonly MONITOR_CFG="${CIPI_CONFIG}/monitor.json"
[[ -z "${MONITOR_STATE_DIR:-}" ]]    && readonly MONITOR_STATE_DIR="${CIPI_LOG}/monitor"
[[ -z "${MONITOR_CRON:-}" ]]         && readonly MONITOR_CRON="/etc/cron.d/cipi-monitor"
[[ -z "${MONITOR_HELPER:-}" ]]       && readonly MONITOR_HELPER="/usr/local/bin/cipi-monitor"

# id|label — one per line, run order
# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

_mon_catalog() {
    cat <<'EOF'
disk|Disk usage
app_disk|App disk limits
ssl|SSL certificate expiry
services|System services
workers|Queue workers / Horizon
http_5xx|HTTP 5xx spike
fs|Filesystem read-only
load|Load average
opcache|PHP OPcache
tunnel|Cloudflare Tunnel
mesh|Mesh network
EOF
}

_mon_known_check() {
    local id="${1:-}"
    _mon_catalog | cut -d'|' -f1 | grep -qx "$id"
}

_mon_check_label() {
    local id="${1:-}"
    _mon_catalog | awk -F'|' -v c="$id" '$1 == c { print $2; exit }'
}

# Keys that `cipi monitor set <check> --key=` accepts, per check.
_mon_settable_keys() {
    case "${1:-}" in
        disk)     echo "warn crit" ;;
        app_disk) echo "warn minutes" ;;
        ssl)      echo "days" ;;
        http_5xx) echo "count ratio" ;;
        load)     echo "factor runs" ;;
        mesh)     echo "days" ;;
        *)        echo "" ;;
    esac
}

_mon_default_config() {
    jq -n '{
        reminder_minutes: 240,
        checks: {
            disk:     {enabled: true, warn: 80, crit: 90},
            app_disk: {enabled: true, warn: 90, minutes: 30},
            ssl:      {enabled: true, days: 14},
            services: {enabled: true},
            workers:  {enabled: true},
            http_5xx: {enabled: true, count: 20, ratio: 5},
            fs:       {enabled: true},
            load:     {enabled: true, factor: 4, runs: 2},
            opcache:  {enabled: true},
            tunnel:   {enabled: true},
            mesh:     {enabled: true, days: 14}
        }
    }'
}

_mon_ensure_config() {
    if [[ ! -f "$MONITOR_CFG" ]]; then
        _mon_default_config | vault_write monitor.json
    fi
}

_mon_cfg() {
    vault_read monitor.json 2>/dev/null || echo '{}'
}

_mon_check_enabled() {
    local id="$1"
    [[ ! -f "$MONITOR_CFG" ]] && return 0
    # NB: jq's `// true` treats false as empty — `!= false` is the correct
    # "default true" for an explicitly disabled check.
    [[ "$(_mon_cfg | jq -r --arg c "$id" '.checks[$c].enabled != false' 2>/dev/null)" == "true" ]]
}

_mon_cfg_val() {
    local id="$1" key="$2" default="$3"
    _mon_cfg | jq -r --arg c "$id" --arg k "$key" --arg d "$default" \
        '.checks[$c][$k] // $d' 2>/dev/null
}

_mon_reminder_sec() {
    local m
    m=$(_mon_cfg | jq -r '.reminder_minutes // 240' 2>/dev/null)
    [[ "$m" =~ ^[0-9]+$ ]] || m=240
    echo $(( m * 60 ))
}

# ── Checks ─────────────────────────────────────────────────────
# Contract: each prints one JSON object on stdout:
#   {"status":"ok|warn|crit", "summary":"one line", "detail":"alert body"}
# and always exits 0 — a broken check reports status "crit", it never
# crashes the runner (the cron helper runs under `set -euo pipefail`).

_mon_result() {
    local status="$1" summary="$2" detail="${3:-}"
    jq -n --arg s "$status" --arg m "$summary" --arg d "$detail" \
        '{status:$s, summary:$m, detail:$d}'
}

_mon_check_disk() {
    local warn crit
    warn=$(_mon_cfg_val disk warn 80);   [[ "$warn" =~ ^[0-9]+$ ]] || warn=80
    crit=$(_mon_cfg_val disk crit 90);   [[ "$crit" =~ ^[0-9]+$ ]] || crit=90
    local status=ok worst=0 detail="" line fs blocks used avail pct mount
    while read -r fs blocks used avail pct mount; do
        pct="${pct%\%}"
        [[ "$pct" =~ ^[0-9]+$ ]] || continue
        (( pct > worst )) && worst=$pct
        if (( pct >= crit )); then
            status=crit
            detail="${detail}${mount} at ${pct}% ($(df -Ph "$mount" 2>/dev/null | awk 'NR==2 {print $3" of "$2}'))\n"
        elif (( pct >= warn )); then
            [[ "$status" == "ok" ]] && status=warn
            detail="${detail}${mount} at ${pct}% ($(df -Ph "$mount" 2>/dev/null | awk 'NR==2 {print $3" of "$2}'))\n"
        fi
    done < <(df -Pl -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null | awk 'NR>1')
    if [[ "$status" == "ok" ]]; then
        _mon_result ok "worst filesystem at ${worst}% (warn ${warn}%, crit ${crit}%)"
    else
        _mon_result "$status" "filesystem over threshold (worst ${worst}%)" "${detail%\\n}"
    fi
}

# Soft per-app disk limits (cipi app limits <app> --disk=GB; none by default).
# Nothing is blocked: an app at `warn`% of its limit, or over it, raises an
# alert. Each app has its own alert state, so a second app going over is not
# hidden behind the first one. The limit is on files and database together, the
# TOTAL of `cipi disk`. Measuring is a `du` of the whole home, so it is
# done at most every `minutes` and only for apps that have a limit; a manual
# `cipi monitor` measures afresh.
_mon_check_app_disk() {
    local warn minutes
    warn=$(_mon_cfg_val app_disk warn 90);       [[ "$warn" =~ ^[0-9]+$ ]] || warn=90
    minutes=$(_mon_cfg_val app_disk minutes 30); [[ "$minutes" =~ ^[0-9]+$ ]] || minutes=30

    local limited
    limited=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[]
        | select((.value.disk_limit_gb // 0) > 0)
        | "\(.key)|\(.value.engine // "mariadb")|\(.value.disk_limit_gb)"' 2>/dev/null || true)

    # An app that lost its limit (or was deleted) takes its alert state with it.
    local f a
    shopt -s nullglob
    for f in "${MONITOR_STATE_DIR}"/app_disk_*.state; do
        a="${f##*/app_disk_}"; a="${a%.state}"
        grep -q "^${a}|" <<< "$limited" || rm -f "${MONITOR_STATE_DIR}/app_disk_${a}".{state,lastalert,since} 2>/dev/null
    done
    shopt -u nullglob

    local cache="${MONITOR_STATE_DIR}/app_disk.cache"
    if [[ -z "$limited" ]]; then
        rm -f "$cache" 2>/dev/null || true
        _mon_result ok "no app has a disk limit" | jq -c '. + {self_alerts: true}'
        return 0
    fi

    # shellcheck source=/dev/null
    source "${CIPI_LIB}/disk.sh"

    # cache lines: <app>|<epoch>|<files KiB>|<database KiB>
    local now old new="" total=0 near="" over="" worst=ok
    now=$(date +%s)
    old=$(cat "$cache" 2>/dev/null || true)
    # The database servers are asked only when an app is due for a measurement.
    local sql_sizes="" sql_asked=false
    local app engine limit ts files_kb db_kb kb pct st summary detail
    while IFS='|' read -r app engine limit; do
        [[ -n "$app" ]] || continue
        total=$((total + 1))
        IFS='|' read -r _ ts files_kb db_kb <<< "$(grep "^${app}|" <<< "$old" | head -1)"
        if [[ "${_MON_FRESH:-false}" == "true" || ! "${ts:-}" =~ ^[0-9]+$ \
              || ! "${files_kb:-}" =~ ^[0-9]+$ || ! "${db_kb:-}" =~ ^[0-9]+$ \
              || $(( now - ts )) -ge $(( minutes * 60 )) ]]; then
            if [[ "$sql_asked" == false ]]; then
                sql_sizes=$(_disk_sql_sizes)
                sql_asked=true
            fi
            read -r files_kb db_kb <<< "$(_disk_app_usage "$app" "$engine" "$sql_sizes")"
            ts=$now
        fi
        new+="${app}|${ts}|${files_kb}|${db_kb}"$'\n'
        kb=$((files_kb + db_kb))
        pct=$(_disk_limit_pct "$kb" "$limit")
        st=ok
        if awk -v kb="$kb" -v gb="$limit" 'BEGIN { exit !(kb > gb * 1048576) }'; then
            st=crit; worst=crit; over="${over} ${app} (${pct}%)"
        elif (( pct >= warn )); then
            st=warn; [[ "$worst" == "ok" ]] && worst=warn; near="${near} ${app} (${pct}%)"
        fi
        summary="${app} uses $(_disk_gb "$kb") GB of its ${limit} GB limit (${pct}%)"
        detail="Files: $(_disk_h "$files_kb")\nDatabase: $(_disk_h "$db_kb")\n\nNothing is blocked: the limit only raises this alert.\nEvery app: cipi disk\nChange the limit: cipi app limits ${app} --disk=<GB>|none"
        _mon_apply_state "app_disk_${app}" "$st" "$summary" "$detail" "${_MON_DO_ALERT:-false}" \
            "Disk limit of ${app}" "monitor_app_disk"
    done <<< "$limited"
    printf '%s' "$new" > "$cache" 2>/dev/null || true

    local out
    if [[ -n "$over" ]]; then
        out=$(_mon_result crit "over the limit:${over}" "over:${over}${near:+\nnear:${near}}")
    elif [[ -n "$near" ]]; then
        out=$(_mon_result warn "near the limit (${warn}%):${near}" "near:${near}")
    else
        out=$(_mon_result ok "${total} app(s) with a limit, all below ${warn}%")
    fi
    jq -c '. + {self_alerts: true}' <<< "$out"
}

_mon_check_ssl() {
    local limit
    limit=$(_mon_cfg_val ssl days 14); [[ "$limit" =~ ^[0-9]+$ ]] || limit=14
    # Let's Encrypt's, which renew by themselves, and the operator's own (cipi
    # ssl custom, the panels' --cert=), which nothing renews: for those this
    # is the only warning there is.
    shopt -s nullglob
    local certs=(/etc/letsencrypt/live/*/cert.pem "${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}"/*/cert.pem)
    shopt -u nullglob
    if [[ ${#certs[@]} -eq 0 ]]; then
        _mon_result ok "no certificates installed"
        return 0
    fi
    local now status=ok min_days=-1 detail="" cert name end end_ts left
    now=$(date +%s)
    for cert in "${certs[@]}"; do
        name=$(basename "$(dirname "$cert")")
        [[ "$cert" == /etc/letsencrypt/* ]] || name="${name} (your own certificate: not renewed automatically — cipi help ssl)"
        end=$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2-)
        [[ -z "$end" ]] && continue
        end_ts=$(date -d "$end" +%s 2>/dev/null) || continue
        left=$(( (end_ts - now) / 86400 ))
        (( min_days < 0 || left < min_days )) && min_days=$left
        if (( left < 0 )); then
            status=crit
            detail="${detail}${name}: EXPIRED $(( -left )) day(s) ago\n"
        elif (( left <= limit )); then
            [[ "$status" == "ok" ]] && status=warn
            detail="${detail}${name}: expires in ${left} day(s)\n"
        fi
    done
    if [[ "$status" == "ok" ]]; then
        _mon_result ok "nearest expiry in ${min_days} days (limit ${limit})"
    else
        _mon_result "$status" "certificate expiry within ${limit} days" "${detail%\\n}"
    fi
}

_mon_check_services() {
    # Reuse the canonical service list from service.sh when available.
    if ! declare -f _resolve_services &>/dev/null; then
        source "${CIPI_LIB}/service.sh" 2>/dev/null || true
    fi
    local services
    if declare -f _resolve_services &>/dev/null; then
        services=$(_resolve_services all 2>/dev/null)
    else
        services="nginx $(db_mysql_unit) valkey-server supervisor fail2ban"
    fi
    local status=ok detail="" svc
    for svc in $services; do
        if ! systemctl is-active --quiet "$svc" 2>/dev/null; then
            status=crit
            detail="${detail}${svc} is not running\n"
        fi
    done
    if [[ "$status" == "ok" ]]; then
        _mon_result ok "all services running"
    else
        _mon_result crit "system service down" "${detail%\\n}"
    fi
}

_mon_check_workers() {
    if ! command -v supervisorctl &>/dev/null; then
        _mon_result ok "supervisor not installed"
        return 0
    fi
    shopt -s nullglob
    local confs=(/etc/supervisor/conf.d/*.conf)
    shopt -u nullglob
    local programs="" conf prog
    for conf in "${confs[@]}"; do
        for prog in $(grep '^\[program:' "$conf" 2>/dev/null | sed 's/^\[program://; s/\]$//' || true); do
            case "$prog" in
                *-worker-*|*-horizon) programs="${programs} ${prog}" ;;
            esac
        done
    done
    programs="${programs# }"
    if [[ -z "$programs" ]]; then
        _mon_result ok "no queue workers configured"
        return 0
    fi
    local status_out; status_out=$(supervisorctl status 2>/dev/null || true)
    local status=ok detail="" pline pline_one pstate
    for prog in $programs; do
        # A group with numprocs>1 lists as "prog:prog_00 …"; match both forms.
        pline=$(grep -E "^${prog}([:[:space:]])" <<<"$status_out" || true)
        if [[ -z "$pline" ]]; then
            status=crit
            detail="${detail}${prog}: no process (supervisor lost it)\n"
            continue
        fi
        while IFS= read -r pline_one; do
            pstate=$(awk '{print $2}' <<<"$pline_one")
            case "$pstate" in
                RUNNING|STARTING) ;;
                *)
                    status=crit
                    detail="${detail}${pline_one}\n"
                    ;;
            esac
        done <<< "$pline"
    done
    if [[ "$status" == "ok" ]]; then
        _mon_result ok "all workers running"
    else
        _mon_result crit "queue worker not running" "${detail%\\n}"
    fi
}

# Counts 5xx in the bytes appended to each app's nginx access log since the
# previous run (per-log byte offset in the state dir; logrotate resets it).
# The first run only establishes the baseline — never alerts on old log data.
_mon_check_http_5xx() {
    local count_lim ratio_lim
    count_lim=$(_mon_cfg_val http_5xx count 20); [[ "$count_lim" =~ ^[0-9]+$ ]] || count_lim=20
    ratio_lim=$(_mon_cfg_val http_5xx ratio 5);  [[ "$ratio_lim" =~ ^[0-9]+$ ]] || ratio_lim=5
    # /var/log/cipi-apps/<app> since 5.9.0. An app whose vhost was left on
    # ~/logs (the migration says so) still has a regular file there; the
    # symlink every moved app has is not read twice.
    shopt -s nullglob
    local logs=(/var/log/cipi-apps/*/nginx-access.log) old
    for old in /home/*/logs/nginx-access.log; do
        [[ -f "$old" && ! -L "$old" ]] && logs+=("$old")
    done
    shopt -u nullglob
    if [[ ${#logs[@]} -eq 0 ]]; then
        _mon_result ok "no app access logs"
        return 0
    fi
    mkdir -p "$MONITOR_STATE_DIR" 2>/dev/null || true
    local status=ok detail="" log app off_file size prev counts total five
    local worst_five=0 worst_total=0
    for log in "${logs[@]}"; do
        if [[ "$log" == /var/log/cipi-apps/* ]]; then
            app=$(basename "$(dirname "$log")")
        else
            app=$(basename "$(dirname "$(dirname "$log")")")
        fi
        off_file="${MONITOR_STATE_DIR}/5xx_$(md5sum <<<"$log" | cut -c1-12).off"
        size=$(stat -c %s "$log" 2>/dev/null || echo 0)
        [[ "$size" =~ ^[0-9]+$ ]] || size=0
        if [[ ! -f "$off_file" ]]; then
            echo "$size" > "$off_file" 2>/dev/null || true
            continue
        fi
        prev=$(cat "$off_file" 2>/dev/null || echo 0)
        [[ "$prev" =~ ^[0-9]+$ ]] || prev=0
        (( prev > size )) && prev=0   # rotated / truncated
        counts=$(tail -c +$(( prev + 1 )) "$log" 2>/dev/null \
            | awk '{t++} $9 ~ /^5[0-9][0-9]$/ {f++} END {print (t+0)" "(f+0)}')
        echo "$size" > "$off_file" 2>/dev/null || true
        total="${counts% *}"; five="${counts#* }"
        [[ "$total" =~ ^[0-9]+$ ]] || total=0
        [[ "$five" =~ ^[0-9]+$ ]] || five=0
        (( five > worst_five )) && { worst_five=$five; worst_total=$total; }
        if (( five >= count_lim && total > 0 && five * 100 / total >= ratio_lim )); then
            status=crit
            detail="${detail}${app}: ${five} 5xx out of ${total} requests in the last window\n"
        fi
    done
    if [[ "$status" == "ok" ]]; then
        _mon_result ok "worst app: ${worst_five} 5xx of ${worst_total} requests (limit ${count_lim} and ${ratio_lim}%)"
    else
        _mon_result crit "HTTP 5xx spike" "${detail%\\n}"
    fi
}

_mon_check_fs() {
    local detail=""
    _cipi_path_writable "${CIPI_CONFIG}" || detail="${detail}${CIPI_CONFIG} is not writable (read-only remount?)\n"
    _cipi_path_writable "${CIPI_LOG}"    || detail="${detail}${CIPI_LOG} is not writable\n"
    if [[ -z "$detail" ]]; then
        _mon_result ok "config and log filesystems writable"
    else
        _mon_result crit "filesystem read-only" "${detail%\\n}"
    fi
}

# Load needs two consecutive runs over the limit (configurable): a single
# 5-minute spike is noise, a sustained one is a problem.
_mon_check_load() {
    local factor runs_lim
    factor=$(_mon_cfg_val load factor 4); [[ "$factor" =~ ^[0-9]+$ ]] || factor=4
    runs_lim=$(_mon_cfg_val load runs 2); [[ "$runs_lim" =~ ^[0-9]+$ ]] || runs_lim=2
    local load1 ncpu
    load1=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null || echo 0)
    ncpu=$(nproc 2>/dev/null || echo 1)
    [[ "$ncpu" =~ ^[0-9]+$ && "$ncpu" -gt 0 ]] || ncpu=1
    local over=1
    awk -v l="$load1" -v lim="$(( factor * ncpu ))" 'BEGIN{exit !(l > lim)}' || over=0
    local consec_file="${MONITOR_STATE_DIR}/load.consec" consec=0
    if [[ "$over" == "1" ]]; then
        [[ -f "$consec_file" ]] && consec=$(cat "$consec_file" 2>/dev/null || echo 0)
        [[ "$consec" =~ ^[0-9]+$ ]] || consec=0
        consec=$(( consec + 1 ))
        echo "$consec" > "$consec_file" 2>/dev/null || true
        if (( consec >= runs_lim )); then
            _mon_result crit "load ${load1} on ${ncpu} CPU(s) for ${consec} consecutive runs (limit $(( factor * ncpu )))" \
                "Load average (1m) is ${load1} on ${ncpu} CPU(s), above ${factor}x core count for ${consec} consecutive checks."
        else
            _mon_result ok "load ${load1} elevated but below ${runs_lim} consecutive runs"
        fi
    else
        echo 0 > "$consec_file" 2>/dev/null || true
        _mon_result ok "load ${load1} on ${ncpu} CPU(s) (limit $(( factor * ncpu )))"
    fi
}

# A full OPcache says nothing: PHP stops caching what does not fit and
# compiles those files at every request, for every app on that PHP version.
# Asked of each PHP-FPM (lib/opcache.sh); one that does not answer is the
# services check's to report, not this one's.
_mon_check_opcache() {
    # shellcheck source=/dev/null
    declare -f opcache_status_json >/dev/null 2>&1 || source "${CIPI_LIB}/opcache.sh" 2>/dev/null \
        || { _mon_result ok "not checked (lib/opcache.sh missing)"; return 0; }
    local v j state full="" tight="" seen=0 detail="" line
    for v in $(opcache_versions); do
        systemctl is-active --quiet "php${v}-fpm" 2>/dev/null || continue
        j=$(opcache_status_json "$v" 2>/dev/null) || continue
        [[ -n "$j" ]] || continue
        state=$(jq -r '.state // "unknown"' <<< "$j" 2>/dev/null)
        [[ "$state" == unknown ]] && continue
        seen=$(( seen + 1 ))
        case "$state" in
            full)
                full="${full} ${v}"
                detail="${detail}PHP ${v}: OPcache is full — $(jq -r '"\(.cache.memory.used / 1048576 | floor) MB of \(.cache.memory.total / 1048576 | floor) MB, \(.cache.keys) keys of \(.cache.max_keys)"' <<< "$j" 2>/dev/null). What does not fit is compiled at every request, for every app on PHP ${v}.\n"
                while IFS= read -r line; do
                    [[ -n "$line" ]] && detail="${detail}  More room: ${line}\n"
                done < <(opcache_advice "$j")
                ;;
            tight) tight="${tight} ${v}" ;;
        esac
    done
    if [[ -n "$full" ]]; then
        _mon_result warn "OPcache full on PHP${full}" "${detail}Look: cipi php opcache"
    elif (( seen == 0 )); then
        _mon_result ok "no PHP-FPM answered about its OPcache"
    else
        _mon_result ok "OPcache has room on ${seen} PHP version(s)${tight:+ — nearly full on PHP${tight}}"
    fi
}

# ── Runner + alert state machine ───────────────────────────────

# _mon_apply_state <id> <status> <summary> <detail> <alert?> [label] [trigger]
# Edge-triggered: alert on ok→fail and warn↔crit transitions, one recovery
# message on fail→ok, and a reminder every reminder_minutes while failing.
# label and trigger default to the catalog entry of <id>; a check that keeps a
# state per item (app_disk: one per app) passes its own.
# Cloudflare Tunnel (cipi zt): with 80/443 closed it is the only way in, and
# the server can still say it is down — notifications go out, not through it.
# ok while Zero Trust is off. crit: cloudflared stopped, or Cloudflare sees
# the tunnel down or inactive; warn: degraded (fewer connections). When
# Cloudflare cannot be asked, the local service alone decides.
_mon_check_tunnel() {
    local zt="${CIPI_CONFIG}/zt.json"
    [[ -f "$zt" ]] || { _mon_result ok "Zero Trust not enabled"; return 0; }
    declare -f _zt_enabled >/dev/null 2>&1 || source "${CIPI_LIB}/zt.sh" 2>/dev/null || { _mon_result ok "Zero Trust module not found"; return 0; }
    _zt_enabled 2>/dev/null || { _mon_result ok "Zero Trust not enabled"; return 0; }
    local unit="${ZT_UNIT:-cloudflared}" lock=""
    [[ "$(_zt_state 2>/dev/null | jq -r '.lock_http // false')" == "true" ]] && lock=" — with 80/443 closed, every site on it is unreachable"
    if ! systemctl is-active --quiet "$unit" 2>/dev/null; then
        _mon_result crit "cloudflared is not running${lock}" "systemctl status ${unit}\njournalctl -u ${unit} -n 30 --no-pager\nRestart it: systemctl restart ${unit}"
        return 0
    fi
    local remote status conns
    remote=$(ZT_STATUS_TIMEOUT=10 _zt_tunnel_remote 2>/dev/null) || remote=""
    if [[ -z "$remote" ]]; then
        _mon_result ok "cloudflared running (Cloudflare not asked: no token or no answer)"
        return 0
    fi
    status=$(jq -r '.status // "unknown"' <<< "$remote" 2>/dev/null)
    conns=$(jq -r '[.connectors[].conns] | add // 0' <<< "$remote" 2>/dev/null)
    case "$status" in
        healthy)  _mon_result ok "tunnel healthy (${conns} connections)" ;;
        degraded) _mon_result warn "tunnel degraded (${conns} connections)" "Cloudflare reaches the tunnel on fewer connections than usual: a network problem between this server and Cloudflare, or a replica down.\ncipi zt replica list" ;;
        down|inactive) _mon_result crit "Cloudflare sees the tunnel ${status}${lock}" "cloudflared runs here but holds no connection to Cloudflare.\njournalctl -u ${unit} -n 30 --no-pager\nOutbound port 7844 (TCP/UDP) must be open." ;;
        *)        _mon_result ok "cloudflared running (Cloudflare says: ${status})" ;;
    esac
}

# The mesh network (cipi zt tailscale|netbird): with port 22 closed to the
# world it is the only way to a shell, and the server can still say it is
# down — notifications go out, not through it. ok while no mesh is on.
# crit: the client is stopped or off the network (a node key that expired, a
# machine removed from the admin console), or the node key has expired.
# warn: the node key expires within `days` (14), or the coordination server
# cannot be reached — the connections that are open keep working.
_mon_check_mesh() {
    local f="${CIPI_CONFIG}/zt-mesh.json"
    [[ -f "$f" ]] || { _mon_result ok "no mesh network"; return 0; }
    declare -f _mesh_live >/dev/null 2>&1 || source "${CIPI_LIB}/zt-mesh.sh" 2>/dev/null || { _mon_result ok "mesh module not found"; return 0; }
    _mesh_enabled 2>/dev/null || { _mon_result ok "no mesh network"; return 0; }
    local p label unit live lock="" limit
    p=$(_mesh_provider 2>/dev/null) || p=""
    [[ -n "$p" ]] || { _mon_result ok "no mesh network"; return 0; }
    label=$(_mesh_label "$p"); unit=$(_mesh_unit "$p")
    _mesh_lock_on ssh 2>/dev/null && lock=" — with port 22 closed, the only way in is the provider's console"
    limit=$(_mon_cfg_val mesh days 14); [[ "$limit" =~ ^[0-9]+$ ]] || limit=14
    live=$(_mesh_live "$p" 2>/dev/null) || live=""
    if ! jq -e 'type == "object"' <<< "$live" >/dev/null 2>&1; then
        _mon_result ok "${label}: its client did not answer"
        return 0
    fi
    if [[ "$(jq -r '.installed' <<< "$live")" != "true" ]]; then
        _mon_result crit "the ${label} client is not installed any more${lock}" "Join again: cipi zt ${p} enable --$(_mesh_key_flag "$p")=KEY\nOr take it out of Cipi: cipi zt ${p} disable"
        return 0
    fi
    if [[ "$(jq -r '.running' <<< "$live")" != "true" ]]; then
        _mon_result crit "${unit} is not running${lock}" "systemctl status ${unit}\njournalctl -u ${unit} -n 30 --no-pager\nRestart it: systemctl restart ${unit}"
        return 0
    fi
    local state ip days exp
    state=$(jq -r '.state // "unknown"' <<< "$live"); ip=$(jq -r '.ip // "no address"' <<< "$live")
    if [[ "$(jq -r '.connected' <<< "$live")" != "true" ]]; then
        _mon_result crit "${label} is off the network (${state})${lock}" "The client runs but is not on the network: a node key that expired, a machine removed or disabled in the admin console, or no way out to the coordination server.\ncipi zt ${p} status\nJoin again: cipi zt ${p} enable --$(_mesh_key_flag "$p")=KEY --reauth"
        return 0
    fi
    exp=$(jq -r '.key_expiry // empty' <<< "$live")
    if [[ -n "$exp" ]]; then
        days=$(_mesh_days_until "$exp")
        if [[ "$days" =~ ^-?[0-9]+$ ]]; then
            if (( days <= 0 )); then
                _mon_result crit "the ${label} node key has expired${lock}" "Sign the machine in again: cipi zt ${p} enable --$(_mesh_key_flag "$p")=KEY --reauth"
                return 0
            elif (( days <= limit )); then
                _mon_result warn "the ${label} node key expires in ${days} day(s)${lock}" "On ${exp%%T*} this server leaves the network until someone signs it in again.\nAdmin console → Machines → this server → Disable key expiry, or join with a tagged key (its node key does not expire):\ncipi zt ${p} enable --$(_mesh_key_flag "$p")=KEY --tags=tag:cipi --reauth"
                return 0
            fi
        fi
    fi
    if [[ "$p" == "tailscale" && "$(jq -r '.online' <<< "$live")" != "true" ]]; then
        _mon_result warn "${label}: the coordination server cannot be reached" "The connections that are open keep working; new devices cannot find this server until it is back.\ntailscale status"
        return 0
    fi
    _mon_result ok "${label} connected (${ip}, $(jq -r '"\(.peers.online)/\(.peers.total)"' <<< "$live") peers online)"
}

_mon_apply_state() {
    local id="$1" status="$2" summary="$3" detail="$4" do_alert="${5:-false}"
    local label="${6:-}" trigger="${7:-monitor_${1}}"
    local state_file="${MONITOR_STATE_DIR}/${id}.state"
    local alert_file="${MONITOR_STATE_DIR}/${id}.lastalert"
    local since_file="${MONITOR_STATE_DIR}/${id}.since"
    local prev="ok" had_state=false
    if [[ -f "$state_file" ]]; then
        had_state=true
        prev=$(cat "$state_file" 2>/dev/null || echo ok)
    fi
    [[ "$prev" == "ok" || "$prev" == "warn" || "$prev" == "crit" ]] || prev="ok"
    echo "$status" > "$state_file" 2>/dev/null || true

    # The history of `cipi metrics events` (and of the panel's timeline): every
    # change of state, alerting or not. A first run that finds the check ok is
    # not a change.
    if [[ "$status" != "$prev" ]]; then
        declare -f metrics_event >/dev/null 2>&1 || source "${CIPI_LIB}/metrics.sh" 2>/dev/null || true
        declare -f metrics_event >/dev/null 2>&1 && metrics_event monitor "$id" "$status" "$summary"
    fi

    [[ "$do_alert" != "true" ]] && return 0
    declare -f cipi_notify &>/dev/null || return 0

    [[ -n "$label" ]] || label=$(_mon_check_label "$id")
    local host; host=$(hostname)
    local now; now=$(date +%s)

    # cipi_notify's stdout must never reach the caller: _mon_apply_state runs
    # inside the command substitution that captures _mon_run_all's JSON, and a
    # stray line from msmtp or a curl would corrupt the whole run.
    if [[ "$status" == "ok" ]]; then
        if [[ "$had_state" == "true" && "$prev" != "ok" ]]; then
            local since_line=""
            if [[ -f "$since_file" ]]; then
                local since; since=$(cat "$since_file" 2>/dev/null || echo "")
                [[ "$since" =~ ^[0-9]+$ && "$since" -gt 0 ]] \
                    && since_line="\nWas failing since: $(notify_now -d "@${since}" 2>/dev/null || echo '?')"
            fi
            cipi_notify \
                "Cipi monitor recovered: ${label} on ${host}" \
                "The check is healthy again.\n\nServer: ${host}\nCheck: ${id}\nNow: ${summary}${since_line}\nTime: $(notify_now)" \
                monitor_ok >/dev/null
        fi
        rm -f "$alert_file" "$since_file" 2>/dev/null || true
        return 0
    fi

    local body
    body="Server: ${host}\nCheck: ${id}\nSeverity: ${status}\n${summary}"
    [[ -n "$detail" ]] && body="${body}\n\n${detail}"
    body="${body}\n\nTime: $(notify_now)\nState and thresholds: cipi monitor list"

    if [[ "$prev" == "ok" || "$prev" != "$status" ]]; then
        # Fresh failure, or warn↔crit escalation.
        [[ "$prev" == "ok" ]] && { echo "$now" > "$since_file" 2>/dev/null || true; }
        cipi_notify "Cipi monitor [${status}]: ${label} on ${host}" "$body" "$trigger" >/dev/null
        echo "$now" > "$alert_file" 2>/dev/null || true
        return 0
    fi

    # Persisting failure — reminder only. `since` is when the check first went
    # bad, `last` is when we last said so; the reminder reports the former.
    local last=0 since=0
    [[ -f "$alert_file" ]] && last=$(cat "$alert_file" 2>/dev/null || echo 0)
    [[ "$last" =~ ^[0-9]+$ ]] || last=0
    [[ -f "$since_file" ]] && since=$(cat "$since_file" 2>/dev/null || echo 0)
    [[ "$since" =~ ^[0-9]+$ && "$since" -gt 0 ]] || since=$last
    if (( now - last >= $(_mon_reminder_sec) )); then
        cipi_notify \
            "Cipi monitor reminder: ${label} still ${status} on ${host}" \
            "${body}\nFailing since: $(notify_now -d "@${since}" 2>/dev/null || echo '?')" \
            "$trigger" >/dev/null
        echo "$now" > "$alert_file" 2>/dev/null || true
    fi
    return 0
}

# _mon_run_all [alert?] — run every enabled check, print a JSON array.
_mon_run_all() {
    local do_alert="${1:-false}"
    _mon_ensure_config
    mkdir -p "$MONITOR_STATE_DIR" 2>/dev/null || true
    # Read by checks that alert per item themselves (app_disk).
    _MON_DO_ALERT="$do_alert"
    local results="[]"
    local id label out status summary detail self
    while IFS='|' read -r id label; do
        [[ -z "$id" ]] && continue
        if ! _mon_check_enabled "$id"; then
            results=$(jq -c --arg id "$id" '. + [{check:$id, status:"disabled", summary:"", detail:""}]' <<<"$results")
            continue
        fi
        out=$("_mon_check_${id}" 2>/dev/null) \
            || out=$(_mon_result crit "check '${id}' itself failed to run" "")
        [[ -n "$out" ]] || out=$(_mon_result crit "check '${id}' produced no output" "")
        status=$(jq -r '.status // "crit"' <<<"$out" 2>/dev/null) || status=crit
        summary=$(jq -r '.summary // ""' <<<"$out" 2>/dev/null)
        detail=$(jq -r '.detail // ""' <<<"$out" 2>/dev/null)
        # A check that already alerted per item only records its overall state.
        self=$(jq -r '.self_alerts // false' <<<"$out" 2>/dev/null) || self=false
        if [[ "$self" == "true" ]]; then
            _mon_apply_state "$id" "$status" "$summary" "$detail" false
        else
            _mon_apply_state "$id" "$status" "$summary" "$detail" "$do_alert"
        fi
        results=$(jq -c --arg id "$id" --arg s "$status" --arg m "$summary" --arg d "$detail" \
            '. + [{check:$id, status:$s, summary:$m, detail:$d}]' <<<"$results")
    done < <(_mon_catalog)
    echo "$results"
}

# ── Cron / helper installation ─────────────────────────────────

_mon_ensure_cron() {
    mkdir -p "$MONITOR_STATE_DIR" 2>/dev/null || true
    if [[ ! -x "$MONITOR_HELPER" && -f "${CIPI_LIB}/cipi-monitor.sh" ]]; then
        if cp "${CIPI_LIB}/cipi-monitor.sh" "$MONITOR_HELPER" 2>/dev/null; then
            chmod 755 "$MONITOR_HELPER" 2>/dev/null || true
        else
            warn "Could not install ${MONITOR_HELPER} — the 5-minute checks will not run"
        fi
    fi
    if [[ ! -f "$MONITOR_CRON" ]]; then
        if cat > "$MONITOR_CRON" 2>/dev/null <<EOF
# Cipi system monitor (every 5 minutes)
*/5 * * * * root ${MONITOR_HELPER} >/dev/null 2>&1
EOF
        then
            chmod 644 "$MONITOR_CRON" 2>/dev/null || true
        else
            warn "Could not write ${MONITOR_CRON} — the 5-minute checks will not run"
        fi
    fi
}

# ── CLI ────────────────────────────────────────────────────────

_mon_status_icon() {
    case "$1" in
        ok)       printf "${GREEN}●${NC}" ;;
        warn)     printf "${YELLOW}●${NC}" ;;
        crit)     printf "${RED}●${NC}" ;;
        disabled) printf "${DIM}○${NC}" ;;
        *)        printf "${DIM}?${NC}" ;;
    esac
}

_mon_run_cmd() {
    parse_args "$@"
    # warn() writes to stdout; --json must stay machine-readable, so the
    # "could not install the cron" diagnostics go to stderr.
    _mon_ensure_cron >&2
    # A manual run measures app disk usage now instead of reusing the cron's figures.
    _MON_FRESH=true
    local results; results=$(_mon_run_all true)
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --argjson checks "$results" '{checks: $checks}'
    else
        echo -e "\n${BOLD}System monitor${NC} ${DIM}— $(hostname), $(date '+%Y-%m-%d %H:%M:%S %Z')${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        local row id status summary
        while IFS= read -r row; do
            [[ -z "$row" ]] && continue
            id=$(jq -r '.check' <<<"$row")
            status=$(jq -r '.status' <<<"$row")
            summary=$(jq -r '.summary' <<<"$row")
            printf "  %b %-10s %s\n" "$(_mon_status_icon "$status")" "$id" "${DIM}${summary}${NC}"
        done < <(jq -c '.[]' <<<"$results")
        echo ""
    fi
    # Exit 1 when anything is warn/crit — scriptable.
    jq -e '[.[] | select(.status == "warn" or .status == "crit")] | length == 0' <<<"$results" >/dev/null
}

_mon_list() {
    parse_args "$@"
    _mon_ensure_config
    local cfg; cfg=$(_mon_cfg)
    if [[ "${ARG_json:-}" == "true" ]]; then
        local items="[]" id
        for id in $(_mon_catalog | cut -d'|' -f1); do
            local st="" la=0
            [[ -f "${MONITOR_STATE_DIR}/${id}.state" ]] && st=$(cat "${MONITOR_STATE_DIR}/${id}.state" 2>/dev/null)
            [[ -f "${MONITOR_STATE_DIR}/${id}.lastalert" ]] && la=$(cat "${MONITOR_STATE_DIR}/${id}.lastalert" 2>/dev/null)
            [[ "$la" =~ ^[0-9]+$ ]] || la=0
            items=$(jq -c --arg id "$id" --arg st "$st" --argjson la "$la" \
                --argjson cfg "$(jq -c --arg id "$id" '.checks[$id] // {}' <<<"$cfg")" \
                '. + [{check:$id, config:$cfg, state:(if $st=="" then null else $st end), last_alert:(if $la==0 then null else $la end)}]' \
                <<<"$items")
        done
        jq -n --argjson checks "$items" \
            --argjson reminder "$(jq '.reminder_minutes // 240' <<<"$cfg")" \
            '{reminder_minutes: $reminder, checks: $checks}'
        return 0
    fi

    echo -e "\n${BOLD}Monitor checks${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${DIM}  Run by cron every 5 minutes; alerts on state change, recovery, and a reminder every $(_mon_cfg | jq -r '.reminder_minutes // 240') min while failing.${NC}\n"
    local id label enabled st la
    while IFS='|' read -r id label; do
        [[ -z "$id" ]] && continue
        enabled=$(jq -r --arg id "$id" '.checks[$id].enabled != false' <<<"$cfg")
        st="never run"
        [[ -f "${MONITOR_STATE_DIR}/${id}.state" ]] && st=$(cat "${MONITOR_STATE_DIR}/${id}.state" 2>/dev/null)
        la=""
        if [[ -f "${MONITOR_STATE_DIR}/${id}.lastalert" ]]; then
            la=$(cat "${MONITOR_STATE_DIR}/${id}.lastalert" 2>/dev/null)
            [[ "$la" =~ ^[0-9]+$ && "$la" -gt 0 ]] && la="last alert $(date -d "@${la}" '+%Y-%m-%d %H:%M' 2>/dev/null)" || la=""
        fi
        if [[ "$enabled" == "true" ]]; then
            printf "  ${GREEN}●${NC} %-10s %-28s ${DIM}state: %-10s %s${NC}\n" "$id" "$label" "$st" "$la"
        else
            printf "  ${DIM}○ %-10s %-28s disabled${NC}\n" "$id" "$label"
        fi
        local keys key val opts=""
        keys=$(_mon_settable_keys "$id")
        for key in $keys; do
            val=$(jq -r --arg id "$id" --arg k "$key" '.checks[$id][$k] // empty' <<<"$cfg")
            [[ -n "$val" ]] && opts="${opts} ${key}=${val}"
        done
        [[ -n "$opts" ]] && echo -e "    ${DIM}thresholds:${opts}${NC}"
    done < <(_mon_catalog)
    echo ""
    echo -e "  ${DIM}Toggle: cipi monitor enable|disable <check>   Thresholds: cipi monitor set <check> --key=value${NC}"
    echo ""
}

_mon_set_enabled() {
    local id="$1" enabled="$2"
    _mon_known_check "$id" || { error "Unknown check: ${id}"; exit 1; }
    _mon_ensure_config
    _mon_cfg | jq --arg c "$id" --argjson e "$enabled" '.checks[$c].enabled = $e' | vault_write monitor.json
    if [[ "$enabled" == "true" ]]; then
        _mon_ensure_cron
        success "Enabled: ${id} ($(_mon_check_label "$id"))"
    else
        success "Disabled: ${id} ($(_mon_check_label "$id"))"
    fi
}

_mon_set() {
    local id="${1:-}"; shift || true
    parse_args "$@"
    if [[ "$id" == "reminder" ]]; then
        local minutes="${ARG_minutes:-}"
        [[ "$minutes" =~ ^[0-9]+$ && "$minutes" -ge 15 ]] \
            || { error "Usage: cipi monitor set reminder --minutes=240 (at least 15)"; exit 1; }
        _mon_ensure_config
        _mon_cfg | jq --argjson m "$minutes" '.reminder_minutes = $m' | vault_write monitor.json
        success "Reminder interval set to ${minutes} minutes"
        return 0
    fi
    _mon_known_check "$id" || { error "Unknown check: ${id:-<missing>}"; exit 1; }
    local keys; keys=$(_mon_settable_keys "$id")
    [[ -z "$keys" ]] && { error "Check '${id}' has no thresholds to set"; exit 1; }
    local changed=false key val
    for key in $keys; do
        local varname="ARG_${key}"
        val="${!varname:-}"
        [[ -z "$val" ]] && continue
        [[ "$val" =~ ^[0-9]+$ ]] || { error "--${key} must be a whole number"; exit 1; }
        _mon_ensure_config
        _mon_cfg | jq --arg c "$id" --arg k "$key" --argjson v "$val" '.checks[$c][$k] = $v' | vault_write monitor.json
        changed=true
        success "${id}: ${key} = ${val}"
    done
    [[ "$changed" == "false" ]] && { error "Nothing to set. Keys for '${id}': ${keys}"; exit 1; }
    if [[ "$id" == "disk" ]]; then
        local w c
        w=$(_mon_cfg_val disk warn 80); c=$(_mon_cfg_val disk crit 90)
        # An `if`, not `(( w >= c )) && warn`: as the last command of the
        # function a false test was its status, and valid thresholds ended
        # cipi with "Stopped unexpectedly" after saving them (#630).
        if (( w >= c )); then
            warn "warn (${w}%) is not below crit (${c}%) — alerts escalate warn→crit, keep warn < crit"
        fi
    fi
}

_mon_test() {
    step "Sending a test alert through every configured channel (and email)..."
    cipi_notify \
        "Cipi monitor test on $(hostname)" \
        "This is how a monitor alert looks.\n\nServer: $(hostname)\nCheck: test\nSeverity: warn\nTime: $(notify_now)" \
        ""
    success "Test sent — to every enabled channel (cipi notification; add one: cipi notification add <type> …)"
}

monitor_command() {
    local sub="${1:-run}"
    # `cipi monitor --json` is the documented form: a leading flag means
    # "run now", so keep it in "$@" instead of treating it as a subcommand.
    if [[ "$sub" == --* ]]; then
        sub="run"
    else
        shift || true
    fi
    case "$sub" in
        run|check|"") _mon_run_cmd "$@" ;;
        list|ls)      _mon_list "$@" ;;
        enable)       [[ -n "${1:-}" ]] && _mon_set_enabled "$1" true  || { error "Usage: cipi monitor enable <check>"; exit 1; } ;;
        disable)      [[ -n "${1:-}" ]] && _mon_set_enabled "$1" false || { error "Usage: cipi monitor disable <check>"; exit 1; } ;;
        set)          _mon_set "$@" ;;
        test)         _mon_test ;;
        *)
            error "Use: run list enable disable set test"
            echo -e "  ${DIM}cipi monitor [--json] | set disk --warn=80 --crit=90 | set app_disk --warn=90 --minutes=30 | set reminder --minutes=240${NC}"
            exit 1
            ;;
    esac
}
