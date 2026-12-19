#!/bin/bash
#############################################
# Cipi — the logs of this server, copied to a log server as they are written
#
#   cipi logs forward [status] [--json]
#   cipi logs forward syslog <host> [--port=514|6514] [--protocol=tcp|udp] [--tls] [--apps=all|a,b] [--system=on|off]
#   cipi logs forward test
#   cipi logs forward off
#
# rsyslog (already on the server) follows the log files and sends each new
# line to a syslog server — Graylog, Papertrail, Loki's syslog receiver,
# Datadog, a SIEM — as RFC 5424, with the app's name as the program
# (cipi-<app>) and the file the line came from:
#   - every app's logs in /var/log/cipi-apps/<app> (nginx access and error,
#     workers, deploys) and its framework's own (Laravel's storage/logs,
#     Symfony's var/log) — all the apps, or the ones named;
#   - with --system=on (the default), the server's own syslog too: logins,
#     sudo, the firewall, Cipi's audit trail.
# Over TCP a queue on disk keeps what could not be sent while the log server
# was away. --tls: the server's certificate is checked against this server's
# certificate authorities, and its name against <host>.
#
# What leaves the server are its logs: addresses of visitors, paths, errors.
# So `syslog` and `off` are root's, at the shell — the panel reads the status
# and sends the test line, and cannot point the logs somewhere else.
#############################################

[[ -z "${LOGFWD_CONF:-}" ]]     && readonly LOGFWD_CONF="/etc/rsyslog.d/60-cipi-forward.conf"
[[ -z "${LOGFWD_STATE:-}" ]]    && readonly LOGFWD_STATE="${CIPI_CONFIG:-/etc/cipi}/logforward.json"
[[ -z "${LOGFWD_LOG_ROOT:-}" ]] && readonly LOGFWD_LOG_ROOT="/var/log/cipi-apps"
[[ -z "${LOGFWD_HOME_ROOT:-}" ]] && readonly LOGFWD_HOME_ROOT="/home"
[[ -z "${LOGFWD_TEST_FILE:-}" ]] && readonly LOGFWD_TEST_FILE="/var/log/cipi/forward-test.log"
[[ -z "${LOGFWD_SPOOL:-}" ]]    && readonly LOGFWD_SPOOL="/var/spool/rsyslog"
[[ -z "${LOGFWD_CA:-}" ]]       && readonly LOGFWD_CA="/etc/ssl/certs/ca-certificates.crt"

_lf_state() { cat "$LOGFWD_STATE" 2>/dev/null || echo '{}'; }
logforward_enabled() { [[ "$(_lf_state | jq -r '.enabled // false' 2>/dev/null)" == true ]]; }

_lf_host_ok() {   # a host name, an IPv4 or an IPv6 address — nothing rsyslog's configuration would read as its own
    [[ "${1:-}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ || "${1:-}" =~ ^[0-9A-Fa-f:]{3,39}$ ]]
}

_lf_apps() {   # <all | a,b,c> → the apps to follow, one per line
    local sel="${1:-all}" a
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        [[ "$sel" == all || ",${sel}," == *",${a},"* ]] && echo "$a"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    return 0
}

# The configuration rsyslog reads, from the state.
_lf_render() {
    local st host port proto tls sel system a kind
    st=$(_lf_state)
    host=$(jq -r '.host' <<< "$st"); port=$(jq -r '.port' <<< "$st"); proto=$(jq -r '.protocol' <<< "$st")
    tls=$(jq -r '.tls // false' <<< "$st"); sel=$(jq -r 'if (.apps | type) == "array" then (.apps | join(",")) else "all" end' <<< "$st"); system=$(jq -r 'if .system == false then "false" else "true" end' <<< "$st")
    _lf_host_ok "$host" && [[ "$port" =~ ^[0-9]{1,5}$ && "$proto" =~ ^(tcp|udp)$ ]] || return 1
    echo "# Managed by Cipi (cipi logs forward) — rewritten when apps come and go, do not edit."
    echo 'module(load="imfile")'
    [[ "$tls" == true ]] && echo "global(DefaultNetstreamDriverCAFile=\"${LOGFWD_CA}\")"
    echo
    echo '# RFC 5424, with the file a line came from.'
    echo 'template(name="CipiForward" type="string" string="<%PRI%>1 %TIMESTAMP:::date-rfc3339% %HOSTNAME% %APP-NAME% %PROCID% %MSGID% [cipi@32473 file=\"%$!metadata!filename%\"] %msg%\n")'
    echo
    echo 'ruleset(name="cipi_forward") {'
    printf '    action(type="omfwd" target="%s" port="%s" protocol="%s" template="CipiForward"' "$host" "$port" "$proto"
    [[ "$tls" == true ]] && printf '\n           StreamDriver="gtls" StreamDriverMode="1" StreamDriverAuthMode="x509/name" StreamDriverPermittedPeers="%s"' "$host"
    if [[ "$proto" == tcp ]]; then
        printf '\n           queue.type="LinkedList" queue.filename="cipi_forward" queue.spoolDirectory="%s" queue.maxDiskSpace="256m" queue.saveOnShutdown="on"\n           action.resumeRetryCount="-1" action.resumeInterval="30"' "$LOGFWD_SPOOL"
    fi
    echo ')'
    echo '}'
    echo
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        echo "# ${a}"
        printf 'input(type="imfile" File="%s/%s/*.log" Tag="cipi-%s" Severity="info" Facility="local6" ruleset="cipi_forward" addMetadata="on" reopenOnTruncate="on" freshStartTail="on")\n' "$LOGFWD_LOG_ROOT" "$a" "$a"
        kind=$(app_kind "$a" 2>/dev/null || true)
        case "$kind" in
            laravel) printf 'input(type="imfile" File="%s/%s/shared/storage/logs/*.log" Tag="cipi-%s" Severity="info" Facility="local6" ruleset="cipi_forward" addMetadata="on" reopenOnTruncate="on" freshStartTail="on")\n' "$LOGFWD_HOME_ROOT" "$a" "$a" ;;
            symfony) printf 'input(type="imfile" File="%s/%s/shared/var/log/*.log" Tag="cipi-%s" Severity="info" Facility="local6" ruleset="cipi_forward" addMetadata="on" reopenOnTruncate="on" freshStartTail="on")\n' "$LOGFWD_HOME_ROOT" "$a" "$a" ;;
        esac
    done < <(_lf_apps "$sel")
    echo "# the line of: cipi logs forward test"
    printf 'input(type="imfile" File="%s" Tag="cipi-test" Severity="notice" Facility="local6" ruleset="cipi_forward" addMetadata="on" freshStartTail="on")\n' "$LOGFWD_TEST_FILE"
    if [[ "$system" == true ]]; then
        echo
        echo "# The server's own syslog: logins, sudo, the firewall, Cipi's audit trail."
        echo 'call cipi_forward'
    fi
}

# Writes the configuration and restarts rsyslog; puts the old one back if rsyslog refuses the new.
_lf_apply() {
    local tmp old=""
    command -v rsyslogd >/dev/null 2>&1 || { error "rsyslog is not installed on this server (apt-get install rsyslog)"; return 1; }
    tmp=$(mktemp) || return 1
    _lf_render > "$tmp" || { rm -f "$tmp"; error "The settings of the log forwarding cannot be read"; return 1; }
    [[ -f "$LOGFWD_CONF" ]] && { old=$(mktemp) && cp -p "$LOGFWD_CONF" "$old"; }
    install -d -m 755 "$(dirname "$LOGFWD_CONF")" "$(dirname "$LOGFWD_TEST_FILE")" 2>/dev/null || true
    install -d -m 700 "$LOGFWD_SPOOL" 2>/dev/null || true
    touch "$LOGFWD_TEST_FILE" 2>/dev/null || true
    install -m 644 "$tmp" "$LOGFWD_CONF"; rm -f "$tmp"
    local why; why=$(_lf_check 2>&1) || {
        if [[ -n "$old" ]]; then mv -f "$old" "$LOGFWD_CONF"; else rm -f "$LOGFWD_CONF"; fi
        error "rsyslog refuses that configuration — nothing is changed: $(tail -n 3 <<< "$why" | tr '\n' ' ')"; return 1; }
    [[ -n "$old" ]] && rm -f "$old"
    systemctl restart rsyslog >/dev/null 2>&1 || warn "rsyslog could not be restarted: systemctl status rsyslog"
    return 0
}
_lf_check() { if [[ -n "${LOGFWD_CHECK_FILE:-}" ]]; then rsyslogd -N1 -f "$LOGFWD_CHECK_FILE" >/dev/null; else rsyslogd -N1 >/dev/null; fi; }

logforward_status_json() {
    local st active=false; st=$(_lf_state)
    systemctl is-active --quiet rsyslog 2>/dev/null && active=true
    jq -n --argjson st "$st" --argjson a "$active" --argjson c "$([[ -f "$LOGFWD_CONF" ]] && echo true || echo false)" \
        --argjson n "$(_lf_apps "$(jq -r 'if (.apps | type) == "array" then (.apps | join(",")) else "all" end' <<< "$st")" | jq -Rnc '[inputs | select(length > 0)]')" \
        '{enabled: ($st.enabled // false), host: ($st.host // null), port: ($st.port // null), protocol: ($st.protocol // null), tls: ($st.tls // false),
          apps: (if ($st.apps | type) == "array" then $st.apps else "all" end), following: (if ($st.enabled // false) then $n else [] end),
          system: (if $st.system == false then false else true end), since: ($st.since // null), rsyslog_running: $a, configured: $c}'
}

_lf_syslog() {
    local host="" a
    for a in "$@"; do [[ "$a" != --* && -z "$host" ]] && host="$a"; done
    unset ARG_port ARG_protocol ARG_tls ARG_apps ARG_system 2>/dev/null || true; parse_args "$@"
    [[ -n "$host" ]] || { error "Where? cipi logs forward syslog logs.example.com [--port=6514 --tls]"; exit 1; }
    _lf_host_ok "$host" || { error "'${host}' is not a host name or an address"; exit 1; }
    local tls=false proto="${ARG_protocol:-tcp}" port sel="${ARG_apps:-all}" system="${ARG_system:-on}" apps_json
    [[ "${ARG_tls:-}" == true ]] && tls=true
    [[ "$proto" == tcp || "$proto" == udp ]] || { error "--protocol is tcp or udp"; exit 1; }
    [[ "$tls" == true && "$proto" == udp ]] && { error "--tls is over TCP: not with --protocol=udp"; exit 1; }
    port="${ARG_port:-$([[ "$tls" == true ]] && echo 6514 || echo 514)}"
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && (( 10#$port >= 1 && 10#$port <= 65535 )) || { error "--port is 1 to 65535"; exit 1; }
    [[ "$system" == on || "$system" == off ]] || { error "--system is on or off"; exit 1; }
    if [[ "$sel" == all ]]; then apps_json='"all"'
    else
        for a in ${sel//,/ }; do [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$a" || { error "App '${a}' not found (--apps=all, or names with commas)"; exit 1; }; done
        apps_json=$(tr ',' '\n' <<< "$sel" | jq -Rnc '[inputs | select(length > 0)] | unique')
    fi
    if [[ "$tls" == true ]] && ! ls /usr/lib/*/rsyslog/lmnsd_gtls.so >/dev/null 2>&1 && [[ -z "${LOGFWD_SKIP_TLS_CHECK:-}" ]]; then
        step "Installing rsyslog's TLS driver (rsyslog-gnutls)..."
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q rsyslog-gnutls >/dev/null 2>&1 || { error "rsyslog-gnutls could not be installed: --tls needs it (apt-get install rsyslog-gnutls)"; exit 1; }
    fi
    local before; before=$(_lf_state)
    jq -n --arg h "$host" --argjson p "$((10#$port))" --arg pr "$proto" --argjson t "$tls" --argjson apps "$apps_json" --argjson s "$([[ "$system" == on ]] && echo true || echo false)" \
        --arg since "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{enabled: true, host: $h, port: $p, protocol: $pr, tls: $t, apps: $apps, system: $s, since: $since}' > "$LOGFWD_STATE"
    chmod 600 "$LOGFWD_STATE" 2>/dev/null || true
    if ! _lf_apply; then printf '%s\n' "$before" > "$LOGFWD_STATE"; exit 1; fi
    log_action "LOG FORWARDING: syslog ${host}:${port}/${proto}$([[ "$tls" == true ]] && echo " tls" || true), apps=${sel}, system=${system}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi log forwarding on: $(hostname)" "The logs of this server are now copied to ${host}:${port} (${proto}$([[ "$tls" == true ]] && echo ", TLS" || echo ", not encrypted")).\n\nApps: ${sel}\nThe server's own syslog: ${system}\nTime: $(notify_now 2>/dev/null || date)" log_forward || true
    success "Logs are forwarded to ${host}:${port} (${proto}$([[ "$tls" == true ]] && echo ", TLS" || true)): $(_lf_apps "$sel" | wc -l | tr -d ' ') app(s)$([[ "$system" == on ]] && echo ", and the server's own syslog" || true)"
    [[ "$tls" == true ]] || echo -e "  ${YELLOW}Not encrypted: whoever sits between the two servers reads the logs. Over a private network, or with --tls --port=6514.${NC}"
    echo -e "  ${DIM}A line to look for on the other side: cipi logs forward test${NC}"
}

_lf_off() {
    logforward_enabled || [[ -f "$LOGFWD_CONF" ]] || { info "Logs are not forwarded"; return 0; }
    rm -f "$LOGFWD_CONF"
    jq -n '{enabled: false}' > "$LOGFWD_STATE"
    systemctl restart rsyslog >/dev/null 2>&1 || true
    log_action "LOG FORWARDING: off"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi log forwarding off: $(hostname)" "The logs of this server are no longer copied to a log server.\n\nTime: $(notify_now 2>/dev/null || date)" log_forward || true
    success "Logs are no longer forwarded: they stay on this server"
}

_lf_test() {
    logforward_enabled || { error "Logs are not forwarded: cipi logs forward syslog <host>"; exit 1; }
    local id; id="cipi-test-$(date +%s)"
    install -d -m 755 "$(dirname "$LOGFWD_TEST_FILE")" 2>/dev/null || true
    echo "Cipi log forwarding test ${id} from $(hostname)" >> "$LOGFWD_TEST_FILE" || { error "Could not write the test line"; exit 1; }
    if [[ " $* " == *" --json "* ]]; then jq -n --arg id "$id" --arg h "$(_lf_state | jq -r '.host')" '{sent: true, id: $id, host: $h}'; return 0; fi
    success "Sent: look for \"${id}\" (program cipi-test) on $(_lf_state | jq -r '"\(.host):\(.port)"')"
    echo -e "  ${DIM}Cipi cannot see the other side. Nothing there after a minute: the port, a firewall between the two, the certificate's name with --tls — journalctl -u rsyslog${NC}"
}

_lf_status() {
    local j; j=$(logforward_status_json)
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Log forwarding${NC}"
    if [[ "$(jq -r '.enabled' <<< "$j")" != true ]]; then echo -e "  Off: the logs stay on this server.  ${DIM}cipi logs forward syslog <host> [--port=6514 --tls]${NC}\n"; return 0; fi
    printf "  %-9s %s\n" "To" "$(jq -r '"\(.host):\(.port) (\(.protocol)\(if .tls then ", TLS" else ", not encrypted" end)) since \(.since)"' <<< "$j")" \
        "Apps" "$(jq -r 'if (.following | length) == 0 then "none" else (.following | join(" ")) end' <<< "$j")$(jq -r 'if .apps == "all" then "  (all: new apps are followed too)" else "" end' <<< "$j")" \
        "Server" "$(jq -r 'if .system then "its own syslog too" else "not its own syslog" end' <<< "$j")"
    [[ "$(jq -r '.rsyslog_running' <<< "$j")" == true ]] || warn "rsyslog is not running: nothing is sent — systemctl status rsyslog"
    echo ""
}

# When an app is created or deleted: the files to follow change.
logforward_refresh() {
    logforward_enabled || return 0
    _lf_apply >/dev/null 2>&1 || true
    return 0
}

logs_command() {
    local what="${1:-}"; shift || true
    case "$what" in
        forward|forwarding) ;;
        ""|help) echo -e "  cipi logs forward [status] | syslog <host> [--port=] [--protocol=tcp|udp] [--tls] [--apps=all|a,b] [--system=on|off] | test | off\n  ${DIM}An app's own logs: cipi app logs <app>${NC}"; return 0 ;;
        *) error "Use: cipi logs forward … — an app's own logs: cipi app logs <app>"; exit 1 ;;
    esac
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status) _lf_status "$@" ;;
        syslog) _lf_syslog "$@" ;;
        off)    _lf_off ;;
        test)   _lf_test "$@" ;;
        *) error "Use: cipi logs forward [status] | syslog <host> [--port=] [--protocol=tcp|udp] [--tls] [--apps=] [--system=on|off] | test | off"; exit 1 ;;
    esac
}
