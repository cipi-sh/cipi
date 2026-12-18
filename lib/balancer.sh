#!/bin/bash
#############################################
# Cipi — Balancer: one name, several servers behind it
#
#   cipi balancer [list] [--json]
#   cipi balancer create <name> --domain=<domain> --backends=<host[:port]>,… [--aliases=a,b]
#                               [--scheme=http|https] [--method=…] [--health=/up]
#   cipi balancer create <name> --tcp --port=<port> --backends=<host:port>,… [--method=…]
#                               [--proxy-protocol] [--allow=<ip|cidr>,…] [--health]
#   cipi balancer show <name> [--json]
#   cipi balancer backend <name> add <host[:port]> [--weight=N] [--backup] [--max-conns=N] [--label=…]
#   cipi balancer backend <name> set <backend> [--weight=N] [--backup|--no-backup] [--max-conns=N] [--label=…]
#   cipi balancer backend <name> remove <backend>
#   cipi balancer drain|undrain <name> <backend>
#   cipi balancer method <name> round-robin|least-conn|ip-hash|uri-hash|random|sticky
#   cipi balancer health <name> <path>|on|off [--interval=10] [--rise=2] [--fall=3] [--timeout=3] [--expect=200-399]
#   cipi balancer canary <name> <backend> <percent> | off
#   cipi balancer route <name> add <path> <backend>[,…] | remove <path>
#   cipi balancer set <name> key=value…     timeout, connect_timeout, body, buffering, websocket, retries,
#                                           keepalive, verify, expose, host, max_fails, fail_timeout,
#                                           sticky_cookie, sticky_ttl
#   cipi balancer domain <name> <domain> [--aliases=a,b]
#   cipi balancer ssl <name> [--force-https=on|off]
#   cipi balancer maintenance <name> on|off
#   cipi balancer stats <name> [--lines=20000] [--json]
#   cipi balancer check [name] [--force]    the health checks (a timer runs them)
#   cipi balancer apply <name> '<json>' [--json]
#   cipi balancer delete <name> [--yes]
#
# A balancer is not an app: no user, no code, no PHP. It is nginx in front of
# other servers — Cipi servers with the same app on each, or anything that
# answers HTTP or TCP — kept in balancers.json and written as a vhost of its
# own (lb-<name>), with its certificate.
#
# What nginx does by itself: the method, weights, backups, a backend left
# alone after failed requests (max_fails), the next one tried. What Cipi adds:
#   sticky   a cookie that keeps a visitor on one backend — a group for each
#            backend, with the others as its backups;
#   health   a request to every backend, every few seconds: after <fall>
#            failures it is taken out, after <rise> good answers it is back.
#            If the check would take out every one, none is: a check that is
#            itself wrong must not empty the balancer;
#   drain    a backend out for a deploy: no new request, the ones under way end;
#   canary   a share of the visitors to one backend, the same visitors every
#            time (X-Cipi-Canary: always|never to choose);
#   routes   a path to some of the backends (/wp-admin/* to the one that
#            holds the uploads).
# A backend sees the balancer's address: on each of them,
#   cipi nginx real-ip proxy <this server's address>
# and the visitor's is back (X-Forwarded-For). A TCP balancer hands it over
# with --proxy-protocol (cipi nginx real-ip proxy-protocol on the backend).
#############################################

[[ -z "${BAL_SITES:-}" ]]      && readonly BAL_SITES="${CIPI_NGINX_SITES:-/etc/nginx/sites-available}"
[[ -z "${BAL_ENABLED:-}" ]]    && readonly BAL_ENABLED="/etc/nginx/sites-enabled"
[[ -z "${BAL_STREAM_DIR:-}" ]] && readonly BAL_STREAM_DIR="/etc/nginx/cipi-stream.d"
[[ -z "${BAL_NGINX_MAIN:-}" ]] && readonly BAL_NGINX_MAIN="/etc/nginx/nginx.conf"
[[ -z "${BAL_HTTP_CONF:-}" ]]  && readonly BAL_HTTP_CONF="/etc/nginx/conf.d/cipi-balancer.conf"
[[ -z "${BAL_STATE_DIR:-}" ]]  && readonly BAL_STATE_DIR="/var/lib/cipi/balancer"
[[ -z "${BAL_LOG_DIR:-}" ]]    && readonly BAL_LOG_DIR="/var/log/cipi-balancers"
[[ -z "${BAL_TIMER:-}" ]]      && readonly BAL_TIMER="/etc/systemd/system/cipi-balancer-check.timer"
[[ -z "${BAL_SERVICE:-}" ]]    && readonly BAL_SERVICE="/etc/systemd/system/cipi-balancer-check.service"
[[ -z "${BAL_LOGROTATE:-}" ]]  && readonly BAL_LOGROTATE="/etc/logrotate.d/cipi-balancers"
[[ -z "${BAL_PY:-}" ]]         && readonly BAL_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-balancer.py"
[[ -z "${BAL_LE_LIVE:-}" ]]    && readonly BAL_LE_LIVE="${CIPI_LE_LIVE:-/etc/letsencrypt/live}"

_bal_py() { python3 -I "$BAL_PY" "$@"; }
bal_all() { local j; j=$(vault_read balancers.json 2>/dev/null) || j=""; [[ -n "$j" ]] || j='{}'; jq -c 'if type == "object" then . else {} end' <<< "$j" 2>/dev/null || echo '{}'; }
bal_exists() { bal_all | jq -e --arg n "$1" 'has($n)' >/dev/null 2>&1; }
bal_get() { bal_all | jq -c --arg n "$1" '.[$n] // empty'; }
_bal_name_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_bal_vhost() { echo "${BAL_SITES}/lb-$1"; }
_bal_stream_file() { echo "${BAL_STREAM_DIR}/lb-$1.conf"; }
_bal_logs() { echo "${BAL_LOG_DIR}/$1"; }
_bal_state() { if [[ -s "${BAL_STATE_DIR}/$1.json" ]]; then jq -c . "${BAL_STATE_DIR}/$1.json" 2>/dev/null || echo '{}'; else echo '{}'; fi; }
_bal_need() {   # <name> — exits when it is not a balancer
    _bal_name_ok "${1:-}" || { error "Which balancer? cipi balancer list"; exit 1; }
    bal_exists "$1" || { error "There is no balancer '${1}' — cipi balancer list"; exit 1; }
}

# The certificate of a balancer's domain, when there is one: "<cert>\t<key>".
_bal_tls_files() {   # <entry>
    local d live
    d=$(jq -r '.domain // empty' <<< "$1"); [[ -n "$d" ]] || return 1
    live="${BAL_LE_LIVE}/${d}"
    [[ -e "${live}/fullchain.pem" && -e "${live}/privkey.pem" ]] || return 1
    printf '%s\t%s\n' "${live}/fullchain.pem" "${live}/privkey.pem"
}

# Is this domain a balancer's? Sets BAL_DOMAIN_OWNER. <domain> [balancer to leave out]
bal_domain_owner() {
    BAL_DOMAIN_OWNER=$(bal_all | jq -r --arg d "$(tr '[:upper:]' '[:lower:]' <<< "$1")" --arg e "${2:-}" \
        'to_entries[] | select(.key != $e) | select(.value.domain == $d or ((.value.aliases // []) | index($d) != null)) | .key' 2>/dev/null | head -1)
    [[ -n "$BAL_DOMAIN_OWNER" ]]
}
_bal_domain_free() {   # <domain> [this balancer]
    local d="$1"
    if declare -f domain_is_used_by_other_app >/dev/null 2>&1 && _bal_apps_domain "$d"; then
        error "Domain '${d}' is already used by app '${DOMAIN_USED_BY_APP}'"; return 1
    fi
    if declare -f domain_is_used_by_panel >/dev/null 2>&1 && domain_is_used_by_panel "$d"; then
        error "Domain '${d}' is ${DOMAIN_USED_BY_PANEL}'s"; return 1
    fi
    if bal_domain_owner "$d" "${2:-}"; then error "Domain '${d}' is already the balancer '${BAL_DOMAIN_OWNER}''s"; return 1; fi
    return 0
}
# Among the apps only (domain_is_used_by_other_app also answers for balancers).
_bal_apps_domain() {
    DOMAIN_USED_BY_APP=$(vault_read apps.json 2>/dev/null | jq -r --arg d "$1" 'to_entries[] | select(.value.domain == $d or ((.value.aliases // []) | index($d) != null)) | .key' 2>/dev/null | head -1)
    [[ -n "$DOMAIN_USED_BY_APP" ]]
}

# The address the backends see this server come from, as far as it can be
# known without asking outside: the one the route to the first backend leaves
# from when that backend is on a private network or a mesh; else the address
# the operator declared (cipi server ip), or the public one found at create.
_bal_private() { [[ "$1" =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|127\.) ]]; }
_bal_self_ip() {   # <entry>
    local b src="" ip=""
    b=$(jq -r '.backends[0].address // ""' <<< "$1")
    if [[ "$b" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then src=$(ip -4 route get "$b" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1) || src=""; fi
    if [[ -n "$src" ]] && _bal_private "$b"; then printf '%s' "$src"; return 0; fi
    declare -f server_declared_ip >/dev/null 2>&1 && ip=$(server_declared_ip 2>/dev/null || true)
    [[ -n "$ip" ]] || ip=$(cat "${BAL_STATE_DIR}/.public-ip" 2>/dev/null || true)
    printf '%s' "${ip:-$src}"
}

# "host", "host:port", "[v6]:port" → {"address":…, "port":…}
_bal_backend_json() {   # <spec>
    local s="$1" a p=""
    if [[ "$s" == \[*\]:* ]]; then a="${s%%]*}"; a="${a#[}"; p="${s##*]:}"
    elif [[ "$s" == \[*\] ]]; then a="${s#[}"; a="${a%]}"
    elif [[ "$s" == *:*:* ]]; then a="$s"
    elif [[ "$s" == *:* ]]; then a="${s%%:*}"; p="${s##*:}"
    else a="$s"; fi
    [[ -z "$p" || "$p" =~ ^[0-9]{1,5}$ ]] || { error "'${s}' — a backend is host or host:port (IPv6: [2001:db8::1]:443)"; return 1; }
    jq -n -c --arg a "$a" --arg p "$p" '{address: $a} + (if $p != "" then {port: ($p | tonumber)} else {} end)'
}

# A backend by its number, its label, or its address (with the port when two share it) → its id.
_bal_ref() {   # <entry> <ref>
    local e="$1" r="$2" ids
    r="${r#\#}"
    ids=$(jq -r --arg r "$r" '
        .backends[] | (if (.address | contains(":")) then "[\(.address)]:\(.port)" else "\(.address):\(.port)" end) as $hp
        | select((.id | tostring) == $r or (.label != "" and .label == $r) or .address == ($r | ascii_downcase) or $hp == ($r | ascii_downcase)) | .id' <<< "$e")
    if [[ -z "$ids" ]]; then error "No backend '${2}' here — by its number, its label or its address: $(jq -r '[.backends[] | "#\(.id) \(if .label != "" then .label + " " else "" end)\(.address):\(.port)"] | join(", ")' <<< "$e")"; return 1; fi
    if [[ "$(wc -l <<< "$ids")" -gt 1 ]]; then error "'${2}' is more than one backend — add the port (${2}:8080), or use its number"; return 1; fi
    echo "$ids"
}

_bal_render() {   # <name> <entry>
    jq -n -c --argjson e "$2" --argjson s "$(_bal_state "$1")" --arg l "$(_bal_logs "$1")" '{entry: $e, state: $s, logs: $l}' | _bal_py render "$1"
}

# The files of one balancer, as its entry says. 1 = not written.
_bal_install_files() {   # <name> <entry>
    local name="$1" e="$2" text mode f tls cert key
    text=$(_bal_render "$name" "$e") || return 1
    [[ -n "$text" ]] || return 1
    mode=$(jq -r '.mode' <<< "$e")
    mkdir -p "$BAL_STATE_DIR" 2>/dev/null || true
    if [[ "$mode" == tcp ]]; then
        mkdir -p "$BAL_STREAM_DIR" || return 1
        f=$(_bal_stream_file "$name")
        printf '%s' "$text" > "${f}.tmp" && chmod 644 "${f}.tmp" && mv -f "${f}.tmp" "$f" || return 1
    else
        mkdir -p "$(_bal_logs "$name")" "$BAL_SITES" "$BAL_ENABLED" || return 1
        f=$(_bal_vhost "$name")
        printf '%s' "$text" > "${f}.new" && chmod 644 "${f}.new" || return 1
        if tls=$(_bal_tls_files "$e"); then
            IFS=$'\t' read -r cert key <<< "$tls"
            if nginx_ensure_ssl_snippet; then
                nginx_vhost_apply_tls "${f}.new" "$cert" "$key" "$([[ "$(jq -r '.force_https' <<< "$e")" == false ]] && echo plain || echo redirect)" "$(_bal_logs "$name")" \
                    || warn "Could not add HTTPS to the balancer's vhost — it answers over HTTP only"
            fi
        fi
        mv -f "${f}.new" "$f" || return 1
        ln -sf "$f" "${BAL_ENABLED}/lb-${name}"
    fi
    printf '%s' "$text" | sha256sum | cut -d' ' -f1 > "${BAL_STATE_DIR}/${name}.sha" 2>/dev/null || true
    return 0
}

# What every balancer shares: the log's format (HTTP), the stream block of
# nginx.conf (TCP) — there while one needs it. <store>
_bal_shared_sync() {
    local store="$1" http tcp
    http=$(jq '[.[] | select(.mode == "http")] | length' <<< "$store"); tcp=$(jq '[.[] | select(.mode == "tcp")] | length' <<< "$store")
    if (( http > 0 )); then
        mkdir -p "$(dirname "$BAL_HTTP_CONF")" "$BAL_LOG_DIR"
        printf '%s\n' "# Written by Cipi (cipi balancer): the access log of a balancer says which backend answered." \
            "log_format cipi_balancer '\$remote_addr - \$remote_user [\$time_local] \"\$request\" \$status \$body_bytes_sent \"\$http_referer\" \"\$http_user_agent\" up=\$upstream_addr us=\$upstream_status ut=\$upstream_response_time rt=\$request_time';" > "$BAL_HTTP_CONF"
        chmod 644 "$BAL_HTTP_CONF"
        if [[ -d "$(dirname "$BAL_LOGROTATE")" && ! -f "$BAL_LOGROTATE" ]]; then
            printf '%s\n' "${BAL_LOG_DIR}/*/*.log {" "    daily" "    rotate 14" "    missingok" "    notifempty" "    compress" "    delaycompress" "    sharedscripts" \
                "    postrotate" "        [ -f /run/nginx.pid ] && kill -USR1 \$(cat /run/nginx.pid) 2>/dev/null || true" "    endscript" "}" > "$BAL_LOGROTATE" 2>/dev/null || true
        fi
    else
        rm -f "$BAL_HTTP_CONF" "$BAL_LOGROTATE"
    fi
    if (( tcp > 0 )); then
        mkdir -p "$BAL_STREAM_DIR"
        if ! grep -q '^# cipi-balancer-stream$' "$BAL_NGINX_MAIN" 2>/dev/null; then
            if grep -qE '^[[:space:]]*stream[[:space:]]*\{' "$BAL_NGINX_MAIN" 2>/dev/null; then
                error "${BAL_NGINX_MAIN} already has a stream block that Cipi did not write"
                echo "  Add this line inside it, and run the command again:  include ${BAL_STREAM_DIR}/*.conf;  — then:  echo '# cipi-balancer-stream' >> ${BAL_NGINX_MAIN}" >&2
                return 1
            fi
            printf '%s\n' "# cipi-balancer-stream" "# Added by Cipi (cipi balancer … --tcp): the balancers that forward TCP." "stream {" "    include ${BAL_STREAM_DIR}/*.conf;" "}" "# cipi-balancer-stream-end" >> "$BAL_NGINX_MAIN" || return 1
        fi
    elif grep -q '^# cipi-balancer-stream$' "$BAL_NGINX_MAIN" 2>/dev/null && grep -q '^# cipi-balancer-stream-end$' "$BAL_NGINX_MAIN"; then
        sed -i -e '/^# cipi-balancer-stream$/,/^# cipi-balancer-stream-end$/d' "$BAL_NGINX_MAIN"
    fi
    return 0
}

_bal_ufw() {   # open|close <port>
    command -v ufw >/dev/null 2>&1 || return 0
    if [[ "$1" == open ]]; then ufw allow "$2/tcp" comment 'cipi-balancer' >/dev/null 2>&1 || true
    else yes | ufw delete allow "$2/tcp" >/dev/null 2>&1 || true; fi
    return 0
}

# The timer of the health checks: there while a balancer has one.
_bal_timer_sync() {   # <store>
    local n; n=$(jq '[.[] | select(.health != null)] | length' <<< "$1")
    if (( n > 0 )); then
        if [[ ! -f "$BAL_TIMER" || ! -f "$BAL_SERVICE" ]]; then
            printf '%s\n' "[Unit]" "Description=Cipi — health checks of the balancers' backends" "After=nginx.service" "" "[Service]" "Type=oneshot" \
                "ExecStart=/usr/local/bin/cipi balancer check" "Nice=5" > "$BAL_SERVICE"
            printf '%s\n' "[Unit]" "Description=Cipi — health checks of the balancers' backends, every 5 seconds (each balancer at its own interval)" "" "[Timer]" \
                "OnBootSec=20s" "OnUnitInactiveSec=5s" "AccuracySec=1s" "" "[Install]" "WantedBy=timers.target" > "$BAL_TIMER"
            chmod 644 "$BAL_SERVICE" "$BAL_TIMER"
            systemctl daemon-reload >/dev/null 2>&1 || true
        fi
        systemctl enable --now "$(basename "$BAL_TIMER")" >/dev/null 2>&1 || true
    elif [[ -f "$BAL_TIMER" ]]; then
        systemctl disable --now "$(basename "$BAL_TIMER")" >/dev/null 2>&1 || true
        rm -f "$BAL_TIMER" "$BAL_SERVICE"
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    return 0
}

# Put one balancer as its entry says ("" = gone): files, nginx -t, the store,
# reload, firewall, timer. Refused by nginx: everything as it was. 1 = nothing changed.
_bal_commit() {   # <name> <entry> | <name> "" delete
    local name="$1" e="$2" store new old bak p out
    [[ -n "$e" || "${3:-}" == delete ]] || { error "Nothing to write for the balancer '${name}'"; return 1; }
    store=$(bal_all); old=$(jq -c --arg n "$name" '.[$n] // empty' <<< "$store")
    if [[ -n "$e" ]]; then new=$(jq -c --arg n "$name" --argjson e "$e" '.[$n] = $e' <<< "$store"); else new=$(jq -c --arg n "$name" 'del(.[$n])' <<< "$store"); fi
    if ! nginx -t >/dev/null 2>&1; then error "nginx configuration is already invalid — fix it first (nginx -t)"; return 1; fi
    bak=$(mktemp -d) || { error "mktemp failed"; return 1; }
    local -a files=("$(_bal_vhost "$name")" "${BAL_ENABLED}/lb-${name}" "$(_bal_stream_file "$name")" "$BAL_HTTP_CONF" "$BAL_NGINX_MAIN" "${BAL_STATE_DIR}/${name}.sha")
    local i=0
    for p in "${files[@]}"; do [[ -e "$p" || -L "$p" ]] && cp -P "$p" "${bak}/${i}"; i=$((i + 1)); done
    _bal_restore() {
        local i=0 p
        for p in "${files[@]}"; do
            if [[ -e "${bak}/${i}" || -L "${bak}/${i}" ]]; then cp -P "${bak}/${i}" "$p"; else rm -f "$p"; fi
            i=$((i + 1))
        done
        rm -f "$(_bal_vhost "$name").new" "$(_bal_stream_file "$name").tmp"; rm -rf "${bak:?}"
    }
    if [[ -n "$e" ]]; then
        _bal_install_files "$name" "$e" || { _bal_restore; error "Could not write the balancer's configuration"; return 1; }
    else
        rm -f "$(_bal_vhost "$name")" "${BAL_ENABLED}/lb-${name}" "$(_bal_stream_file "$name")" "${BAL_STATE_DIR}/${name}.sha"
    fi
    _bal_shared_sync "$new" || { _bal_restore; return 1; }
    declare -f nginx_wildcard_guard_sync >/dev/null 2>&1 && { nginx_wildcard_guard_sync || true; }
    if ! out=$(nginx -t 2>&1); then
        _bal_restore
        error "nginx refused the configuration — nothing changed"
        printf '%s\n' "$out" | grep -E 'emerg|error' | head -3 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
        grep -q 'unknown directive "stream"' <<< "$out" && echo "  This nginx has no stream module: a TCP balancer needs it (nginx.org's packages have it; on Ubuntu's, apt install libnginx-mod-stream)." >&2
        return 1
    fi
    printf '%s\n' "$new" | vault_write balancers.json
    if ! systemctl reload nginx; then
        _bal_restore; printf '%s\n' "$store" | vault_write balancers.json
        error "systemctl reload nginx failed — the files are back as they were"; return 1
    fi
    rm -rf "${bak:?}"
    local op="" np=""
    [[ -n "$old" ]] && op=$(jq -r 'if .mode == "tcp" then .port else "" end' <<< "$old")
    [[ -n "$e" ]] && np=$(jq -r 'if .mode == "tcp" then .port else "" end' <<< "$e")
    if [[ "$op" != "$np" ]]; then [[ -n "$op" ]] && _bal_ufw close "$op"; [[ -n "$np" ]] && _bal_ufw open "$np"; fi
    if [[ -z "$e" ]]; then rm -f "${BAL_STATE_DIR}/${name}.json"; fi
    _bal_timer_sync "$new"
    return 0
}

# Change one balancer: a jq program over its entry, checked whole, then put.
_bal_edit() {   # <name> <what was done, for the log> <jq filter> [jq args…]
    local name="$1" what="$2" filter="$3" e n why; shift 3
    e=$(bal_get "$name")
    n=$(jq -c "$@" "$filter" <<< "$e") || { error "Could not change the balancer's entry"; return 1; }
    [[ -n "$n" ]] || { error "Could not change the balancer's entry"; return 1; }
    if ! n=$(_bal_py validate "$name" <<< "$n" 2> "${TMPDIR:-/tmp}/.cipi-bal.$$"); then
        why=$(cat "${TMPDIR:-/tmp}/.cipi-bal.$$" 2>/dev/null); rm -f "${TMPDIR:-/tmp}/.cipi-bal.$$"
        error "${why:-not a valid balancer}"; return 1
    fi
    rm -f "${TMPDIR:-/tmp}/.cipi-bal.$$"
    if [[ "$n" == "$e" ]]; then BAL_UNCHANGED=true; return 0; fi
    BAL_UNCHANGED=false
    _bal_commit "$name" "$n" || return 1
    log_action "BALANCER ${name}: ${what}"
    return 0
}

_bal_validate_or_exit() {   # <name> <entry> → the checked entry
    local why n
    if ! n=$(_bal_py validate "$1" <<< "$2" 2> "${TMPDIR:-/tmp}/.cipi-bal.$$"); then
        why=$(cat "${TMPDIR:-/tmp}/.cipi-bal.$$" 2>/dev/null); rm -f "${TMPDIR:-/tmp}/.cipi-bal.$$"
        error "${why:-not a valid balancer}"; exit 1
    fi
    rm -f "${TMPDIR:-/tmp}/.cipi-bal.$$"; echo "$n"
}

_bal_port_free() {   # <port> [this balancer]
    local p="$1" o
    o=$(bal_all | jq -r --arg p "$p" --arg e "${2:-}" 'to_entries[] | select(.key != $e and .value.mode == "tcp" and (.value.port | tostring) == $p) | .key' | head -1)
    [[ -z "$o" ]] || { error "Port ${p} is the balancer '${o}''s"; return 1; }
    [[ "$(nginx_pp_port 2>/dev/null || true)" != "$p" ]] || { error "Port ${p} is the PROXY protocol's (cipi nginx real-ip status)"; return 1; }
    if command -v ss >/dev/null 2>&1 && ss -ltnH 2>/dev/null | awk '{ print $4 }' | grep -qE "[:.]${p}\$"; then
        error "Port ${p} is taken on this server (ss -ltnp)"; return 1
    fi
    return 0
}

# ── create, delete ───────────────────────────────────────────────
_bal_create() {
    local name="${1:-}"; shift || true
    unset ARG_domain ARG_aliases ARG_backends ARG_scheme ARG_method ARG_health ARG_tcp ARG_port ARG_proxy_protocol ARG_allow 2>/dev/null || true
    parse_args "$@"
    _bal_name_ok "$name" || { error "A balancer's name: 3 to 32 lower-case letters and digits, a letter first — cipi balancer create shoplb --domain=… --backends=…"; exit 1; }
    bal_exists "$name" && { error "There is already a balancer '${name}'"; exit 1; }
    [[ -n "${ARG_backends:-}" ]] || { error "Which servers are behind it? --backends=10.0.0.11,10.0.0.12  (host or host:port, a comma between them)"; exit 1; }
    local b one backs="[]" e mode=http
    while IFS= read -r b; do
        [[ -n "$b" ]] || continue
        one=$(_bal_backend_json "$b") || exit 1
        backs=$(jq -c --argjson o "$one" '. + [$o]' <<< "$backs")
    done < <(tr ',' '\n' <<< "$ARG_backends")
    [[ "${ARG_tcp:-}" == true ]] && mode=tcp
    if [[ "$mode" == tcp ]]; then
        [[ -z "${ARG_domain:-}" ]] || { error "--tcp forwards a port, not a domain: --port=3307"; exit 1; }
        [[ "${ARG_port:-}" =~ ^[0-9]{4,5}$ ]] || { error "Which port does it listen on? --port=3307  (1024 to 65535)"; exit 1; }
        _bal_port_free "$ARG_port" || exit 1
        e=$(jq -n -c --argjson b "$backs" --arg p "$ARG_port" --arg m "${ARG_method:-round-robin}" --arg pp "${ARG_proxy_protocol:-false}" --arg allow "${ARG_allow:-}" --arg h "${ARG_health:-}" \
            '{mode: "tcp", port: ($p | tonumber), method: $m, backends: $b, proxy_protocol: ($pp == "true"),
              allow: ($allow | split(",") | map(select(length > 0))), health: (if $h != "" and $h != "off" then {} else null end)}')
    else
        [[ -n "${ARG_domain:-}" ]] || { error "Which domain does it answer? --domain=shop.example.com  (a TCP balancer: --tcp --port=…)"; exit 1; }
        local d; d=$(tr '[:upper:]' '[:lower:]' <<< "$ARG_domain")
        validate_domain "$d" || { error "'${ARG_domain}' is not a domain"; exit 1; }
        _bal_domain_free "$d" || exit 1
        local a
        while IFS= read -r a; do [[ -z "$a" ]] || _bal_domain_free "$a" || exit 1; done < <(tr ',' '\n' <<< "${ARG_aliases:-}" | tr '[:upper:]' '[:lower:]')
        e=$(jq -n -c --argjson b "$backs" --arg d "$d" --arg al "${ARG_aliases:-}" --arg s "${ARG_scheme:-http}" --arg m "${ARG_method:-round-robin}" --arg h "${ARG_health:-}" \
            '{mode: "http", domain: $d, aliases: ($al | split(",") | map(select(length > 0))), scheme: $s, method: $m, backends: $b,
              health: (if $h != "" and $h != "off" then {path: (if $h == "true" or $h == "on" then "/" else $h end)} else null end)}')
    fi
    e=$(jq -c --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {created_at: $t}' <<< "$e")
    e=$(_bal_validate_or_exit "$name" "$e") || exit 1
    [[ -n "$e" ]] || exit 1
    _bal_commit "$name" "$e" || exit 1
    log_action "BALANCER ${name}: created ($(jq -r 'if .mode == "tcp" then "tcp :\(.port)" else .domain end' <<< "$e"), $(jq '.backends | length' <<< "$e") backends)"
    success "Balancer '${name}' is up: $(jq -r 'if .mode == "tcp" then "port \(.port)" else "http://\(.domain)" end' <<< "$e") → $(jq -r '[.backends[] | "\(.address):\(.port)"] | join(", ")' <<< "$e")"
    if [[ "$mode" == http ]]; then
        local ip
        if ! _bal_private "$(jq -r '.backends[0].address' <<< "$e")" && declare -f server_public_ip >/dev/null 2>&1; then
            ip=$(server_public_ip 2>/dev/null || true); [[ -n "$ip" ]] && { printf '%s' "$ip" > "${BAL_STATE_DIR}/.public-ip" 2>/dev/null || true; }
        fi
        ip=$(_bal_self_ip "$e"); [[ -n "$ip" ]] || ip="<this server's address>"
        echo -e "  ${DIM}Point the domain's DNS at this server, then:${NC} ${CYAN}cipi balancer ssl ${name}${NC}"
        echo -e "  ${DIM}On every backend, so that it sees the visitor and not this server:${NC} ${CYAN}cipi nginx real-ip proxy ${ip}${NC}"
        [[ "$(jq -r '.health' <<< "$e")" == null ]] && echo -e "  ${DIM}Health checks are off:${NC} ${CYAN}cipi balancer health ${name} /up${NC}"
    else
        [[ "$(jq -r '.proxy_protocol' <<< "$e")" == true ]] && echo -e "  ${DIM}On every backend:${NC} ${CYAN}cipi nginx real-ip proxy-protocol <this server's address>${NC}"
    fi
    return 0
}

_bal_delete() {
    local name="${1:-}"; shift || true
    _bal_need "$name"; parse_args "$@"
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "Deleting a balancer takes its name out of service: --yes to confirm"; exit 1; }
        confirm "Delete the balancer '${name}'? Whoever reaches it gets no answer until its DNS points elsewhere." || { info "Left as it is"; return 0; }
    fi
    _bal_commit "$name" "" delete || exit 1
    log_action "BALANCER ${name}: deleted"
    success "Balancer '${name}' deleted"
    echo -e "  ${DIM}Its certificate, if it had one, is still in /etc/letsencrypt (certbot delete --cert-name <domain>); its logs in $(_bal_logs "$name").${NC}"
}

# ── the commands that change one thing ───────────────────────────
_bal_done() { if [[ "${BAL_UNCHANGED:-false}" == true ]]; then info "Already so — nothing changed"; else success "$1"; fi; }

_bal_backend_cmd() {
    local name="${1:-}" act="${2:-}"; shift 2 2>/dev/null || true
    _bal_need "$name"
    local e spec="" a one id; e=$(bal_get "$name")
    for a in "$@"; do [[ "$a" == --* ]] || { spec="$a"; break; }; done
    unset ARG_weight ARG_backup ARG_no_backup ARG_max_conns ARG_label 2>/dev/null || true
    parse_args "$@"
    case "$act" in
        add)
            [[ -n "$spec" ]] || { error "Which server? cipi balancer backend ${name} add 10.0.0.13  (host or host:port)"; exit 1; }
            one=$(_bal_backend_json "$spec") || exit 1
            one=$(jq -c --arg w "${ARG_weight:-1}" --arg b "${ARG_backup:-false}" --arg m "${ARG_max_conns:-0}" --arg l "${ARG_label:-}" \
                '. + {weight: ($w | tonumber? // $w), backup: ($b == "true"), max_conns: ($m | tonumber? // $m), label: $l}' <<< "$one")
            _bal_edit "$name" "backend ${spec} added" '.backends += [$o]' --argjson o "$one" || exit 1
            _bal_done "Backend ${spec} takes traffic of '${name}'" ;;
        set)
            [[ -n "$spec" ]] || { error "Which backend? cipi balancer backend ${name} set <backend> --weight=3"; exit 1; }
            id=$(_bal_ref "$e" "$spec") || exit 1
            [[ -n "${ARG_weight:-}${ARG_backup:-}${ARG_no_backup:-}${ARG_max_conns:-}${ARG_label+x}" ]] || { error "What to change: --weight=N, --backup or --no-backup, --max-conns=N, --label=…"; exit 1; }
            _bal_edit "$name" "backend ${spec} changed" '
                .backends |= map(if .id == $id then
                    (if $w != "" then .weight = ($w | tonumber? // $w) else . end)
                    | (if $b == "true" then .backup = true elif $nb == "true" then .backup = false else . end)
                    | (if $m != "" then .max_conns = ($m | tonumber? // $m) else . end)
                    | (if $hl == "1" then .label = $l else . end) else . end)' \
                --argjson id "$id" --arg w "${ARG_weight:-}" --arg b "${ARG_backup:-}" --arg nb "${ARG_no_backup:-}" --arg m "${ARG_max_conns:-}" --arg l "${ARG_label:-}" --arg hl "${ARG_label+1}" || exit 1
            _bal_done "Backend ${spec} of '${name}' changed" ;;
        remove|rm|delete)
            [[ -n "$spec" ]] || { error "Which backend? cipi balancer backend ${name} remove <backend>"; exit 1; }
            id=$(_bal_ref "$e" "$spec") || exit 1
            [[ "$(jq '.backends | length' <<< "$e")" -gt 1 ]] || { error "It is the only backend of '${name}': add another first, or delete the balancer"; exit 1; }
            _bal_edit "$name" "backend ${spec} removed" '
                .backends |= map(select(.id != $id)) | (if .canary != null and .canary.backend == $id then .canary = null else . end)
                | .routes |= (map(.backends -= [$id]) | map(select((.backends | length) > 0)))' --argjson id "$id" || exit 1
            rm -f "${BAL_STATE_DIR}/${name}.json.tmp"
            _bal_done "Backend ${spec} is out of '${name}'" ;;
        *) error "Use: cipi balancer backend ${name} add|set|remove …"; exit 1 ;;
    esac
}

_bal_drain_cmd() {   # drain|undrain <name> <backend>
    local on="$1" name="${2:-}" ref="${3:-}" e id
    _bal_need "$name"; e=$(bal_get "$name")
    [[ -n "$ref" ]] || { error "Which backend? cipi balancer ${on} ${name} <backend>"; exit 1; }
    id=$(_bal_ref "$e" "$ref") || exit 1
    if [[ "$on" == drain ]]; then
        [[ "$(jq --argjson id "$id" '[.backends[] | select(.id != $id and .drain == false and .backup == false)] | length' <<< "$e")" -ge 1 ]] \
            || warn "No other backend takes traffic: only the backups answer while it is drained"
        _bal_edit "$name" "backend ${ref} drained" '.backends |= map(if .id == $id then .drain = true else . end)' --argjson id "$id" || exit 1
        _bal_done "Backend ${ref} gets no new request — the ones under way end on their own. Back with: cipi balancer undrain ${name} ${ref}"
    else
        _bal_edit "$name" "backend ${ref} back" '.backends |= map(if .id == $id then .drain = false else . end)' --argjson id "$id" || exit 1
        _bal_done "Backend ${ref} takes traffic again"
    fi
}

_bal_method_cmd() {
    local name="${1:-}" m="${2:-}"; _bal_need "$name"
    [[ -n "$m" ]] || { error "Which method? round-robin, least-conn, ip-hash, uri-hash, random, sticky"; exit 1; }
    _bal_edit "$name" "method ${m}" '.method = $m' --arg m "$m" || exit 1
    _bal_done "Balancer '${name}' now uses ${m}"
}

_bal_health_cmd() {
    local name="${1:-}" what="${2:-}"; shift 2 2>/dev/null || true
    _bal_need "$name"
    unset ARG_interval ARG_rise ARG_fall ARG_timeout ARG_expect 2>/dev/null || true
    parse_args "$@"
    case "$what" in
        off)
            _bal_edit "$name" "health checks off" '.health = null' || exit 1
            rm -f "${BAL_STATE_DIR}/${name}.json"
            _bal_done "Health checks of '${name}' are off — nginx still leaves alone a backend that fails requests" ;;
        ""|--*) error "Which path answers when a backend is well? cipi balancer health ${name} /up  (a TCP balancer: on)"; exit 1 ;;
        *)
            [[ "$what" == on ]] && what=""
            _bal_edit "$name" "health checks ${what:-on}" '
                .health = ((.health // {}) + (if $p != "" then {path: $p} else {} end)
                  + (if $i != "" then {interval: ($i | tonumber? // $i)} else {} end) + (if $r != "" then {rise: ($r | tonumber? // $r)} else {} end)
                  + (if $f != "" then {fall: ($f | tonumber? // $f)} else {} end) + (if $t != "" then {timeout: ($t | tonumber? // $t)} else {} end)
                  + (if $x != "" then {expect: $x} else {} end))' \
                --arg p "$what" --arg i "${ARG_interval:-}" --arg r "${ARG_rise:-}" --arg f "${ARG_fall:-}" --arg t "${ARG_timeout:-}" --arg x "${ARG_expect:-}" || exit 1
            local h; h=$(bal_get "$name" | jq -c '.health')
            _bal_done "Every backend of '${name}' is asked $(jq -r 'if .path != "" then .path else "for a connection" end' <<< "$h") every $(jq -r '.interval' <<< "$h")s: out after $(jq -r '.fall' <<< "$h") failures, back after $(jq -r '.rise' <<< "$h") good answers"
            bal_check "$name" --force --quiet || true ;;
    esac
}

_bal_canary_cmd() {
    local name="${1:-}" ref="${2:-}" pct="${3:-}" e id; _bal_need "$name"; e=$(bal_get "$name")
    if [[ "$ref" == off ]]; then
        _bal_edit "$name" "canary off" '.canary = null' || exit 1
        _bal_done "No canary: every backend of '${name}' takes its share"; return 0
    fi
    [[ -n "$ref" && "$pct" =~ ^[0-9]{1,3}$ ]] || { error "cipi balancer canary ${name} <backend> <percent>   (0 to 100; off to end it)"; exit 1; }
    id=$(_bal_ref "$e" "$ref") || exit 1
    _bal_edit "$name" "canary ${ref} ${pct}%" '.canary = {backend: $id, percent: $p}' --argjson id "$id" --argjson p "$pct" || exit 1
    _bal_done "${pct}% of the visitors of '${name}' go to ${ref} — the same ones every time. X-Cipi-Canary: always (or never) chooses for one request"
}

_bal_route_cmd() {
    local name="${1:-}" act="${2:-}" path="${3:-}" refs="${4:-}" e r id ids="[]"; _bal_need "$name"; e=$(bal_get "$name")
    case "$act" in
        add)
            [[ -n "$path" && -n "$refs" ]] || { error "cipi balancer route ${name} add <path> <backend>[,<backend>…]   — /wp-admin/* web1"; exit 1; }
            while IFS= read -r r; do [[ -n "$r" ]] || continue; id=$(_bal_ref "$e" "$r") || exit 1; ids=$(jq -c --argjson i "$id" '. + [$i]' <<< "$ids"); done < <(tr ',' '\n' <<< "$refs")
            _bal_edit "$name" "route ${path}" '.routes = ([.routes[] | select(.path != $p)] + [{path: $p, backends: $ids}])' --arg p "$path" --argjson ids "$ids" || exit 1
            _bal_done "${path} of '${name}' goes to ${refs}" ;;
        remove|rm|delete)
            [[ -n "$path" ]] || { error "Which path? cipi balancer route ${name} remove <path>"; exit 1; }
            jq -e --arg p "$path" '[.routes[] | select(.path == $p)] | length > 0' <<< "$e" >/dev/null || { error "No route ${path} on '${name}'"; exit 1; }
            _bal_edit "$name" "route ${path} removed" '.routes |= map(select(.path != $p))' --arg p "$path" || exit 1
            _bal_done "${path} of '${name}' goes to every backend again" ;;
        *) error "Use: cipi balancer route ${name} add <path> <backends> | remove <path>"; exit 1 ;;
    esac
}

_bal_set_cmd() {
    local name="${1:-}"; shift || true; _bal_need "$name"
    local kv k v o="{}"
    (( $# >= 1 )) || { error "cipi balancer set ${name} key=value…  — timeout, connect_timeout, body, buffering, websocket, retries, keepalive, verify, expose, host, max_fails, fail_timeout, sticky_cookie, sticky_ttl"; exit 1; }
    for kv in "$@"; do
        [[ "$kv" == *=* ]] || { error "'${kv}' — key=value"; exit 1; }
        k="${kv%%=*}"; v="${kv#*=}"; k="${k#--}"; k="${k//-/_}"
        [[ "$k" =~ ^[a-z_]{2,32}$ ]] || { error "'${k}' is not an option"; exit 1; }
        o=$(jq -c --arg k "$k" --arg v "$v" '.[$k] = ($v | if test("^[0-9]+$") then tonumber else . end)' <<< "$o")
    done
    _bal_edit "$name" "options $(jq -r 'keys | join(",")' <<< "$o")" '.options += $o' --argjson o "$o" || exit 1
    _bal_done "Balancer '${name}': $(jq -r 'to_entries | map("\(.key)=\(.value)") | join(", ")' <<< "$o")"
}

_bal_domain_cmd() {
    local name="${1:-}" d="${2:-}"; shift 2 2>/dev/null || true; _bal_need "$name"
    unset ARG_aliases 2>/dev/null || true; parse_args "$@"
    [[ "$(bal_get "$name" | jq -r '.mode')" == http ]] || { error "'${name}' forwards TCP: it has a port, not a domain"; exit 1; }
    d=$(tr '[:upper:]' '[:lower:]' <<< "$d")
    validate_domain "$d" || { error "cipi balancer domain ${name} <domain> [--aliases=a,b]"; exit 1; }
    _bal_domain_free "$d" "$name" || exit 1
    local a
    while IFS= read -r a; do [[ -z "$a" ]] || _bal_domain_free "$a" "$name" || exit 1; done < <(tr ',' '\n' <<< "${ARG_aliases:-}" | tr '[:upper:]' '[:lower:]')
    _bal_edit "$name" "domain ${d}" '.domain = $d | (if $ha == "1" then .aliases = ($al | split(",") | map(select(length > 0))) else . end)' --arg d "$d" --arg al "${ARG_aliases:-}" --arg ha "${ARG_aliases+1}" || exit 1
    _bal_done "Balancer '${name}' answers ${d}$([[ -n "${ARG_aliases:-}" ]] && echo " and ${ARG_aliases}") — its certificate: cipi balancer ssl ${name}"
}

_bal_maintenance_cmd() {
    local name="${1:-}" v="${2:-}"; _bal_need "$name"
    [[ "$v" == on || "$v" == off ]] || { error "cipi balancer maintenance ${name} on|off"; exit 1; }
    _bal_edit "$name" "maintenance ${v}" '.maintenance = ($v == "on")' --arg v "$v" || exit 1
    if [[ "$v" == on ]]; then _bal_done "'${name}' answers 503 with a page: no request reaches a backend"; else _bal_done "'${name}' sends requests to its backends again"; fi
}

_bal_ssl_cmd() {
    local name="${1:-}"; shift || true; _bal_need "$name"
    unset ARG_force_https 2>/dev/null || true; parse_args "$@"
    local e d; e=$(bal_get "$name")
    [[ "$(jq -r '.mode' <<< "$e")" == http ]] || { error "'${name}' forwards TCP as it is: whatever TLS there is, the backends hold it"; exit 1; }
    if [[ -n "${ARG_force_https:-}" ]]; then
        [[ "$ARG_force_https" == on || "$ARG_force_https" == off ]] || { error "--force-https=on|off"; exit 1; }
        _bal_edit "$name" "force https ${ARG_force_https}" '.force_https = ($v == "on")' --arg v "$ARG_force_https" || exit 1
        _bal_done "'${name}': HTTP $([[ "$ARG_force_https" == on ]] && echo "is redirected to HTTPS" || echo "is answered as it is, next to HTTPS")"
        return 0
    fi
    command -v certbot >/dev/null 2>&1 || { error "certbot not found"; exit 1; }
    d=$(jq -r '.domain' <<< "$e")
    local -a dargs=(-d "$d") ca=()
    local a; while IFS= read -r a; do [[ -n "$a" ]] && dargs+=(-d "$a"); done < <(jq -r '.aliases[]?' <<< "$e")
    declare -f certbot_ca_args >/dev/null 2>&1 && mapfile -t ca < <(certbot_ca_args)
    step "Requesting a certificate for ${d}$([[ ${#dargs[@]} -gt 2 ]] && echo " + $(( ${#dargs[@]} / 2 - 1 )) alias(es)")..."
    # certbot's own status, whatever the shell does with a pipeline's.
    local rcf rc; rcf=$(mktemp)
    { certbot certonly --nginx "${dargs[@]}" "${ca[@]}" --cert-name "$d" --expand --non-interactive --agree-tos --register-unsafely-without-email 2>&1; echo $? > "$rcf"; } \
        | { if declare -f certbot_output_filter >/dev/null 2>&1; then certbot_output_filter; else cat; fi; } || true
    rc=$(cat "$rcf" 2>/dev/null || echo 1); rm -f "$rcf"
    if [[ "$rc" != 0 ]]; then
        error "No certificate. Check: the DNS of every name points to this server, port 80 is open."; exit 1
    fi
    declare -f certbot_ensure_reload_hook >/dev/null 2>&1 && { certbot_ensure_reload_hook || true; }
    _bal_commit "$name" "$e" || exit 1
    log_action "BALANCER ${name}: certificate for ${d}"
    success "https://${d} is served by the balancer '${name}'"
}

# ── show, list, stats ────────────────────────────────────────────
bal_show_json() {   # <name>
    local e st tls=false ip
    e=$(bal_get "$1"); st=$(_bal_state "$1")
    _bal_tls_files "$e" >/dev/null 2>&1 && tls=true
    ip=$(_bal_self_ip "$e")
    jq -n -c --arg n "$1" --argjson e "$e" --argjson st "$st" --argjson tls "$tls" --arg ip "$ip" '
        ($e.backends | map(select(.backup == false and .drain == false))) as $live
        | ($e.health != null and ($live | length) > 0 and ($live | all(($st[(.id | tostring)].status // "") == "down"))) as $failsafe
        | {name: $n} + $e + {
            tls: $tls, failsafe: $failsafe, server_ip: (if $ip == "" then null else $ip end),
            url: (if $e.mode == "http" then ((if $tls then "https://" else "http://" end) + $e.domain) else null end),
            backends: ($e.backends | map(. + ($st[(.id | tostring)] // {}) as $s | {
                state: (if .drain then "drained" elif $e.health == null then "unchecked" elif ($s.status // "") == "" then "unknown" else $s.status end),
                serving: ((.drain | not) and ($e.health == null or $failsafe or ($s.status // "up") != "down")),
                code: ($s.code // null), ms: ($s.ms // null), checked_at: ($s.checked_at // null), changed_at: ($s.changed_at // null)})),
            trust_command: (if $e.mode == "http" then "cipi nginx real-ip proxy " + (if $ip == "" then "<balancer address>" else $ip end)
                            elif $e.proxy_protocol then "cipi nginx real-ip proxy-protocol " + (if $ip == "" then "<balancer address>" else $ip end) else null end)}'
}

_bal_show() {
    local name="${1:-}"; shift || true; _bal_need "$name"
    local j; j=$(bal_show_json "$name")
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Balancer ${name}${NC}"
    if [[ "$(jq -r '.mode' <<< "$j")" == http ]]; then
        printf "  %-13s %s\n" "Answers" "$(jq -r '.url + (if (.aliases | length) > 0 then "  (+ " + (.aliases | join(", ")) + ")" else "" end)' <<< "$j")"
        printf "  %-13s %s\n" "Backends over" "$(jq -r '.scheme' <<< "$j")"
    else
        printf "  %-13s %s\n" "Listens on" "port $(jq -r '.port' <<< "$j") (TCP)$(jq -r 'if .proxy_protocol then ", hands the visitor over with the PROXY protocol" else "" end' <<< "$j")"
        jq -e '(.allow | length) > 0' <<< "$j" >/dev/null && printf "  %-13s %s\n" "Open to" "$(jq -r '.allow | join(", ")' <<< "$j")"
    fi
    printf "  %-13s %s\n" "Method" "$(jq -r '.method' <<< "$j")"
    printf "  %-13s %s\n" "Health" "$(jq -r 'if .health == null then "off (nginx leaves alone a backend that fails requests)" else (if .health.path != "" then .health.path else "a connection" end) + " every \(.health.interval)s, out after \(.health.fall), back after \(.health.rise)" end' <<< "$j")"
    jq -e '.canary != null' <<< "$j" >/dev/null && printf "  %-13s %s\n" "Canary" "$(jq -r '.canary as $c | "\($c.percent)% to #\($c.backend)"' <<< "$j")"
    jq -e '.maintenance' <<< "$j" >/dev/null && printf "  %-13s %b\n" "Maintenance" "${YELLOW}on — every request gets a 503 page${NC}"
    jq -e '.failsafe' <<< "$j" >/dev/null && printf "  %-13s %b\n" "" "${YELLOW}every backend fails its check: none is taken out (is the check's path right?)${NC}"
    echo ""
    printf "  %-4s %-12s %-28s %-7s %-9s %s\n" "#" "LABEL" "ADDRESS" "WEIGHT" "STATE" "LAST CHECK"
    jq -r '.backends[] | [(.id | tostring), (if .label == "" then "-" else .label end), "\(.address):\(.port)", ((.weight | tostring) + (if .backup then " backup" else "" end)), .state,
        (if .checked_at then "\(.code // "-") in \(.ms // "-")ms" else "-" end)] | @tsv' <<< "$j" | while IFS=$'\t' read -r id label addr w state last; do
        printf "  %-4s %-12s %-28s %-7s %-9s %s\n" "$id" "$label" "$addr" "$w" "$state" "$last"
    done
    jq -e '(.routes | length) > 0' <<< "$j" >/dev/null && { echo ""; jq -r '.routes[] | "  \(.path)  →  " + (.backends | map("#" + tostring) | join(", "))' <<< "$j"; }
    jq -e '.trust_command != null' <<< "$j" >/dev/null && echo -e "\n  ${DIM}On every backend, for the visitor's address:${NC} ${CYAN}$(jq -r '.trust_command' <<< "$j")${NC}"
    echo ""
}

_bal_list() {
    local store names n rows="[]"
    store=$(bal_all); names=$(jq -r 'keys[]' <<< "$store")
    while IFS= read -r n; do
        [[ -n "$n" ]] || continue
        rows=$(jq -c --argjson r "$(bal_show_json "$n" | jq -c '{name, mode, domain: (.domain // null), port: (.port // null), url, method, tls, maintenance, failsafe,
            health: (.health != null), canary: (.canary != null), backends: (.backends | length),
            serving: ([.backends[] | select(.serving)] | length), down: ([.backends[] | select(.state == "down")] | length), drained: ([.backends[] | select(.state == "drained")] | length)}')" '. + [$r]' <<< "$rows")
    done <<< "$names"
    if [[ " $* " == *" --json "* ]]; then jq -n --argjson b "$rows" '{balancers: $b}'; return 0; fi
    if [[ "$(jq 'length' <<< "$rows")" == 0 ]]; then
        echo -e "\n  No balancer on this server.\n  ${DIM}cipi balancer create shoplb --domain=shop.example.com --backends=10.0.0.11,10.0.0.12${NC}\n"; return 0
    fi
    echo ""
    printf "  %-14s %-34s %-12s %-10s %s\n" "NAME" "ANSWERS" "METHOD" "BACKENDS" "HEALTH"
    jq -r '.[] | [.name, (if .mode == "tcp" then "tcp :\(.port)" else .url end), .method, "\(.serving)/\(.backends)",
        (if .maintenance then "maintenance" elif .health then (if .down > 0 then "\(.down) down" else "ok" end) else "off" end)] | @tsv' <<< "$rows" \
        | while IFS=$'\t' read -r a b c d e; do printf "  %-14s %-34s %-12s %-10s %s\n" "$a" "$b" "$c" "$d" "$e"; done
    echo ""
}

# Who answered, from the balancer's own access log: requests, statuses and time for each backend.
_bal_stats() {
    local name="${1:-}"; shift || true; _bal_need "$name"
    unset ARG_lines 2>/dev/null || true; parse_args "$@"
    local lines="${ARG_lines:-20000}" log j e
    [[ "$lines" =~ ^[0-9]{1,7}$ ]] && (( lines >= 1 && lines <= 1000000 )) || { error "--lines is 1 to 1000000"; exit 1; }
    e=$(bal_get "$name")
    [[ "$(jq -r '.mode' <<< "$e")" == http ]] || { error "'${name}' forwards TCP: nginx keeps no request log of it"; exit 1; }
    log="$(_bal_logs "$name")/nginx-access.log"
    j=$( { tail -n "$lines" "$log" 2>/dev/null || true; } | awk '
        { up = ""; us = ""; rt = ""
          for (i = NF; i > 0; i--) { if ($i ~ /^up=/) up = substr($i, 4); else if ($i ~ /^us=/) us = substr($i, 4); else if ($i ~ /^rt=/) rt = substr($i, 4) }
          if (up == "" && us == "") next
          # A request tried on two backends names both: the last one answered.
          for (i = NF; i > 0; i--) if ($i ~ /^us=/) { k = i; break }
          line = $0; sub(/^.* up=/, "", line); sub(/ us=.*$/, "", line); n = split(line, a, /, |,| : /); up = a[n]
          m = split(us, b, /, |,| : /); us = b[m]
          if (up == "" || up == "-") up = "-"
          total++; req[up]++; t[up] += rt + 0
          c = substr(us, 1, 1); if (c == "2") s2[up]++; else if (c == "3") s3[up]++; else if (c == "4") s4[up]++; else if (c == "5") s5[up]++
          if (n > 1) retried++
        }
        END {
          printf "{\"requests\":%d,\"retried\":%d,\"backends\":[", total, retried
          sep = ""
          for (u in req) { printf "%s{\"address\":\"%s\",\"requests\":%d,\"share\":%.1f,\"s2xx\":%d,\"s3xx\":%d,\"s4xx\":%d,\"s5xx\":%d,\"avg_ms\":%d}", sep, u, req[u], (total ? 100 * req[u] / total : 0), s2[u], s3[u], s4[u], s5[u], (req[u] ? 1000 * t[u] / req[u] : 0); sep = "," }
          printf "]}\n"
        }')
    [[ -n "$j" ]] || j='{"requests":0,"retried":0,"backends":[]}'
    j=$(jq -c --arg n "$name" --argjson l "$lines" '{name: $n, lines: $l} + . | .backends |= sort_by(-.requests)' <<< "$j")
    if [[ "${ARG_json:-}" == true ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Balancer ${name}${NC} — the last $(jq -r '.requests' <<< "$j") requests ($(jq -r '.retried' <<< "$j") tried on a second backend)\n"
    printf "  %-28s %-9s %-7s %-7s %-7s %-7s %-7s %s\n" "BACKEND" "REQUESTS" "SHARE" "2xx" "3xx" "4xx" "5xx" "AVG"
    jq -r '.backends[] | [.address, .requests, "\(.share)%", .s2xx, .s3xx, .s4xx, .s5xx, "\(.avg_ms)ms"] | @tsv' <<< "$j" | while IFS=$'\t' read -r a b c d e f g h; do
        printf "  %-28s %-9s %-7s %-7s %-7s %-7s %-7s %s\n" "$a" "$b" "$c" "$d" "$e" "$f" "$g" "$h"
    done
    echo ""
}

# ── health checks ────────────────────────────────────────────────
_bal_expect_ok() {   # <code> <expect>
    local code="$1" part lo hi
    [[ "$code" =~ ^[0-9]{3}$ ]] || return 1
    while IFS= read -r part; do
        lo="${part%%-*}"; hi="${part##*-}"
        (( 10#$code >= 10#$lo && 10#$code <= 10#$hi )) && return 0
    done < <(tr ',' '\n' <<< "$2")
    return 1
}

# One backend asked once: "<ok|fail> <code> <ms>"
_bal_probe() {   # <entry> <address> <port>
    local e="$1" addr="$2" port="$3" mode t out code ms host scheme path hp
    mode=$(jq -r '.mode' <<< "$e"); t=$(jq -r '.health.timeout' <<< "$e")
    hp="$addr"; [[ "$addr" == *:* ]] && hp="[${addr}]"
    if [[ "$mode" == tcp ]]; then
        local s e2; s=$(date +%s%N)
        if timeout "$t" bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$addr" "$port" 2>/dev/null; then
            e2=$(date +%s%N); echo "ok open $(( (e2 - s) / 1000000 ))"
        else echo "fail closed 0"; fi
        return 0
    fi
    host=$(jq -r 'if .options.host != "" then .options.host else .domain end' <<< "$e"); scheme=$(jq -r '.scheme' <<< "$e"); path=$(jq -r '.health.path' <<< "$e")
    local -a k=(); [[ "$scheme" == https && "$(jq -r '.options.verify' <<< "$e")" != on ]] && k=(-k)
    out=$(curl -s --noproxy '*' -o /dev/null -w '%{http_code} %{time_total}' --max-time "$t" --connect-timeout "$t" "${k[@]}" -A "cipi-balancer-health" \
        --connect-to "${host}:${port}:${hp}:${port}" "${scheme}://${host}:${port}${path}" 2>/dev/null) || true
    code="${out%% *}"; ms=$(awk -v s="${out##* }" 'BEGIN { printf "%d", s * 1000 }' 2>/dev/null || echo 0)
    if _bal_expect_ok "$code" "$(jq -r '.health.expect' <<< "$e")"; then echo "ok ${code} ${ms}"; else echo "fail ${code:-000} ${ms}"; fi
}

# The checks of every balancer that has them (or of one), each at its own
# interval. A backend that changes side is written into nginx, and said.
bal_check() {
    local only="" force=false quiet=false a
    for a in "$@"; do case "$a" in --force) force=true ;; --quiet) quiet=true ;; --*) ;; *) only="$a" ;; esac; done
    local store names name e st now last interval changed
    store=$(bal_all); now=$(date +%s); mkdir -p "$BAL_STATE_DIR" 2>/dev/null || true
    names=$(jq -r 'to_entries[] | select(.value.health != null) | .key' <<< "$store")
    [[ -n "$only" ]] && names=$(grep -x "$only" <<< "$names" || true)
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        e=$(jq -c --arg n "$name" '.[$n]' <<< "$store"); st=$(_bal_state "$name")
        interval=$(jq -r '.health.interval' <<< "$e"); last=$(jq -r '._checked // 0' <<< "$st")
        [[ "$force" == true ]] || (( now - last >= interval )) || continue
        local id addr port res ok code ms rise fall ts events=""
        rise=$(jq -r '.health.rise' <<< "$e"); fall=$(jq -r '.health.fall' <<< "$e"); ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        while IFS=$'\t' read -r id addr port; do
            [[ -n "$id" ]] || continue
            res=$(_bal_probe "$e" "$addr" "$port"); read -r ok code ms <<< "$res"
            st=$(jq -c --arg id "$id" --arg ok "$ok" --arg code "$code" --argjson ms "${ms:-0}" --arg ts "$ts" --argjson rise "$rise" --argjson fall "$fall" '
                (.[$id] // {status: "", ok: 0, fail: 0}) as $b
                | (if $ok == "ok" then {ok: (($b.ok // 0) + 1), fail: 0} else {ok: 0, fail: (($b.fail // 0) + 1)} end) as $c
                | (if $ok == "ok" and ($b.status == "" or $c.ok >= $rise) then "up"
                   elif $ok != "ok" and (($b.status == "" and $c.fail >= 1 and $fall <= 1) or $c.fail >= $fall) then "down"
                   elif $b.status == "" then (if $ok == "ok" then "up" else "" end) else $b.status end) as $new
                | .[$id] = ($c + {status: $new, code: $code, ms: $ms, checked_at: $ts,
                     changed_at: (if $new != ($b.status // "") then $ts else ($b.changed_at // null) end), was: ($b.status // "")})' <<< "$st")
            case "$(jq -r --arg id "$id" '.[$id] | "\(.was)>\(.status)"' <<< "$st")" in
                "up>down"|">down") events+="DOWN ${addr}:${port} (answered ${code})"$'\n' ;;
                "down>up") events+="UP ${addr}:${port}"$'\n' ;;
            esac
        done < <(jq -r '.backends[] | [.id, .address, .port] | @tsv' <<< "$e")
        st=$(jq -c --argjson now "$now" --argjson ids "$(jq -c '[.backends[].id | tostring]' <<< "$e")" 'with_entries(select(.key as $k | $ids | index($k))) | map_values(del(.was)) | ._checked = $now' <<< "$st")
        printf '%s\n' "$st" > "${BAL_STATE_DIR}/${name}.json.tmp" && mv -f "${BAL_STATE_DIR}/${name}.json.tmp" "${BAL_STATE_DIR}/${name}.json"
        # What nginx is told changes only when a backend changes side.
        local text sha
        text=$(_bal_render "$name" "$e") || continue
        sha=$(printf '%s' "$text" | sha256sum | cut -d' ' -f1)
        if [[ "$sha" != "$(cat "${BAL_STATE_DIR}/${name}.sha" 2>/dev/null || true)" ]]; then
            local f bakf; f=$(_bal_vhost "$name"); [[ "$(jq -r '.mode' <<< "$e")" == tcp ]] && f=$(_bal_stream_file "$name")
            bakf=$(mktemp); cp -p "$f" "$bakf" 2>/dev/null || true
            if _bal_install_files "$name" "$e" && nginx -t >/dev/null 2>&1 && systemctl reload nginx; then
                changed=true
            else
                cp -p "$bakf" "$f" 2>/dev/null || true; rm -f "${BAL_STATE_DIR}/${name}.sha"
                declare -f log_event >/dev/null 2>&1 && log_event "BALANCER ${name}: a health change could not be written into nginx" || true
            fi
            rm -f "$bakf"
        fi
        if [[ -n "$events" ]]; then
            declare -f log_action >/dev/null 2>&1 && log_action "BALANCER ${name}: $(tr '\n' ';' <<< "$events")"
            [[ "$quiet" == true ]] || printf '%s' "$events" | sed "s/^/  ${name}: /"
            declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Balancer ${name}: $(head -1 <<< "$events")" "Balancer ${name} on $(hostname 2>/dev/null || echo this server):\n\n${events}\nNow: $(bal_show_json "$name" | jq -r '[.backends[] | select(.serving)] | length') of $(jq '.backends | length' <<< "$e") backends take traffic." "balancer" >/dev/null 2>&1 || true
        fi
    done <<< "$names"
    return 0
}

# ── the panel: a whole change at once ────────────────────────────
# cipi balancer apply <name> '<json>' — any of: aliases, scheme, method,
# backends, health, canary, routes, options, maintenance, force_https, allow,
# proxy_protocol. A part that is given replaces that part. A backend of
# before keeps its number (same address and port); canary and routes name
# backends by number, label or address.
_bal_apply_cmd() {
    local name="${1:-}" json="${2:-}"; shift 2 2>/dev/null || true; _bal_need "$name"
    local e n p as_json=false; [[ " $* " == *" --json "* ]] && as_json=true
    jq -e 'type == "object"' <<< "$json" >/dev/null 2>&1 || { error "cipi balancer apply ${name} '<json>'  — an object: method, backends, health, canary, routes, options…"; exit 1; }
    p=$(jq -r 'keys - ["aliases","scheme","method","backends","health","canary","routes","options","maintenance","force_https","allow","proxy_protocol"] | join(", ")' <<< "$json")
    [[ -z "$p" ]] || { error "Not a part of a balancer: ${p}"; exit 1; }
    e=$(bal_get "$name")
    n=$(jq -c --argjson p "$json" '
        . as $old
        | (if $p | has("backends") then .backends = [$p.backends[] | . as $b
              | ($old.backends | map(select(.address == (($b.address // "") | ascii_downcase) and (($b.port // null) == null or .port == $b.port))) | first) as $was
              | (if $was != null and (($b.id // null) == null) then $b + {id: $was.id} else $b end)] else . end)
        | reduce ("aliases","scheme","method","maintenance","force_https","allow","proxy_protocol") as $k (.; if $p | has($k) then .[$k] = $p[$k] else . end)
        | (if $p | has("health") then .health = (if $p.health == null or $p.health == false then null else ((.health // {}) + $p.health) end) else . end)
        | (if $p | has("options") then .options += $p.options else . end)
        | (if $p | has("canary") then .canary = $p.canary else . end)
        | (if $p | has("routes") then .routes = $p.routes else . end)' <<< "$e") || { error "Could not read the change"; exit 1; }
    # Numbers for the new backends first, then the names canary and routes use.
    local staged ref id
    staged=$(_bal_validate_or_exit "$name" "$(jq -c '.canary = null | .routes = []' <<< "$n")") || exit 1
    n=$(jq -c --argjson s "$staged" '.backends = $s.backends | .next_id = $s.next_id' <<< "$n")
    if jq -e '.canary != null and (.canary.backend | type) == "string"' <<< "$n" >/dev/null; then
        id=$(_bal_ref "$n" "$(jq -r '.canary.backend' <<< "$n")") || exit 1
        n=$(jq -c --argjson id "$id" '.canary.backend = $id' <<< "$n")
    fi
    local i=0 total refs resolved
    total=$(jq '.routes | length' <<< "$n")
    while (( i < total )); do
        resolved="[]"
        while IFS= read -r ref; do
            [[ -n "$ref" ]] || continue
            if [[ "$ref" =~ ^[0-9]+$ ]]; then id="$ref"; else id=$(_bal_ref "$n" "$ref") || exit 1; fi
            resolved=$(jq -c --argjson id "$id" '. + [$id]' <<< "$resolved")
        done < <(jq -r --argjson i "$i" '.routes[$i].backends[]? | tostring' <<< "$n")
        n=$(jq -c --argjson i "$i" --argjson r "$resolved" '.routes[$i].backends = $r' <<< "$n"); i=$((i + 1))
    done
    n=$(_bal_validate_or_exit "$name" "$n") || exit 1
    [[ -n "$n" ]] || exit 1
    if [[ "$n" == "$e" ]]; then
        if [[ "$as_json" == true ]]; then bal_show_json "$name" | jq '. + {changed: false}'; else info "Already so — nothing changed"; fi
        return 0
    fi
    if [[ "$(jq -c '[.domain] + .aliases' <<< "$n")" != "$(jq -c '[.domain] + .aliases' <<< "$e")" ]]; then
        local a; while IFS= read -r a; do [[ -z "$a" ]] || _bal_domain_free "$a" "$name" || exit 1; done < <(jq -r '.aliases[]?' <<< "$n")
    fi
    _bal_commit "$name" "$n" || exit 1
    log_action "BALANCER ${name}: applied ($(jq -r 'keys | join(",")' <<< "$json"))"
    [[ "$(jq -c '.health' <<< "$n")" != null ]] && { bal_check "$name" --force --quiet || true; }
    if [[ "$as_json" == true ]]; then bal_show_json "$name" | jq '. + {changed: true}'; else success "Balancer '${name}' changed: $(jq -r 'keys | join(", ")' <<< "$json")"; fi
}

balancer_command() {
    local sub="${1:-list}"; shift || true
    case "$sub" in
        list|ls|--json) [[ "$sub" == --json ]] && set -- --json "$@"; _bal_list "$@" ;;
        create)      _bal_create "$@" ;;
        show|status) _bal_show "$@" ;;
        delete|rm)   _bal_delete "$@" ;;
        backend)     _bal_backend_cmd "$@" ;;
        drain|undrain) _bal_drain_cmd "$sub" "$@" ;;
        method)      _bal_method_cmd "$@" ;;
        health)      _bal_health_cmd "$@" ;;
        canary)      _bal_canary_cmd "$@" ;;
        route)       _bal_route_cmd "$@" ;;
        set)         _bal_set_cmd "$@" ;;
        domain)      _bal_domain_cmd "$@" ;;
        ssl)         _bal_ssl_cmd "$@" ;;
        maintenance) _bal_maintenance_cmd "$@" ;;
        stats)       _bal_stats "$@" ;;
        check)       bal_check "$@" ;;
        apply)       _bal_apply_cmd "$@" ;;
        *) error "Use: cipi balancer list|create|show|backend|drain|undrain|method|health|canary|route|set|domain|ssl|maintenance|stats|check|apply|delete"; exit 1 ;;
    esac
}
