#!/bin/bash
#############################################
# Cipi — the visitor's address behind a proxy, a CDN or a tunnel
#
#   cipi nginx real-ip sources [--json]                     what nginx can be told it is behind
#   cipi nginx real-ip cloudflare                           Cloudflare's proxy or tunnel (lib/nginx.sh, lib/zt.sh)
#   cipi nginx real-ip proxy <ip|cidr>… [--header=X-Forwarded-For]
#                                                           a load balancer, a reverse proxy, a Cipi balancer
#   cipi nginx real-ip tunnel [--header=X-Forwarded-For]    an agent on this server: ngrok, Tailscale Funnel, frp…
#   cipi nginx real-ip fastly | bunny | cloudfront          a CDN whose addresses are published, read every night
#   cipi nginx real-ip url <https://…> [--header=…]         addresses from a list of your own, read every night
#   cipi nginx real-ip proxy-protocol <ip|cidr>… [--port=8443]
#                                                           a tunnel or a balancer that forwards TCP
#   cipi nginx real-ip status | refresh | off               (lib/nginx.sh, which calls this file)
#
# Behind something that connects in the visitor's place, every request has
# its address: the logs, a rate limit, an IP rule and the app see one
# visitor, and a ban takes everyone down. nginx is told who to believe
# (set_real_ip_from) and where the visitor's address is (real_ip_header):
# a header, for whatever speaks HTTP to nginx; the PROXY protocol, for
# whatever forwards the TCP connection as it is. A request that comes from
# anyone else keeps the address of its connection — the header it sends is
# not read.
#
# One source for the server: nginx reads the address from one place. With
# Cloudflare's on (or Zero Trust, which needs it), the others are refused
# until it is off, and the other way round.
#
# The PROXY protocol needs a port of its own: a listener that expects it
# refuses a connection without it, so 443 stays what it is and every app on
# HTTPS answers on a second port too, opened in the firewall to the given
# addresses only. Written by one function at the command and at every
# rewrite of a vhost (nginx_vhost_pp, lib/common.sh), like HTTP/3's lines.
#
# The addresses that are believed are also what fail2ban and CrowdSec never
# ban: a ban on a proxy is a ban on every visitor behind it.
#############################################

[[ -z "${REALIP_CONF:-}" ]]   && readonly REALIP_CONF="/etc/nginx/conf.d/cipi-realip.conf"
[[ -z "${REALIP_STATE:-}" ]]  && readonly REALIP_STATE="${CIPI_CONFIG:-/etc/cipi}/realip.json"
[[ -z "${REALIP_F2B:-}" ]]    && readonly REALIP_F2B="/etc/fail2ban/jail.d/cipi-realip.conf"
[[ -z "${REALIP_CS_WL:-}" ]]  && readonly REALIP_CS_WL="/etc/crowdsec/parsers/s02-enrich/cipi-realip-whitelists.yaml"
[[ -z "${REALIP_CRON:-}" ]]   && readonly REALIP_CRON="/etc/cron.d/cipi-realip"
[[ -z "${REALIP_MAX:-}" ]]    && readonly REALIP_MAX=4000

# id<TAB>kind<TAB>header<TAB>label — kind: cdn (addresses fetched), proxy (given), tunnel (this server)
_realip_sources() {
    printf '%s\t%s\t%s\t%s\n' \
        cloudflare cdn CF-Connecting-IP "Cloudflare (proxy or tunnel)" \
        proxy proxy X-Forwarded-For "A proxy or load balancer of your own" \
        tunnel tunnel X-Forwarded-For "A tunnel's agent on this server (ngrok, Tailscale Funnel, frp)" \
        fastly cdn Fastly-Client-IP "Fastly" \
        bunny cdn X-Real-IP "bunny.net" \
        cloudfront cdn X-Forwarded-For "Amazon CloudFront" \
        url cdn X-Forwarded-For "Addresses from a list of your own (a URL)" \
        proxy-protocol proxy proxy_protocol "PROXY protocol (a tunnel or balancer that forwards TCP)"
}
realip_sources_json() {
    _realip_sources | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {id: .[0], kind: .[1], header: .[2], label: .[3]}]'
}
_realip_source_field() { _realip_sources | awk -F'\t' -v s="$1" -v n="$2" '$1 == s { print $n; exit }'; }

realip_state() { [[ -s "$REALIP_STATE" ]] && jq -c . "$REALIP_STATE" 2>/dev/null || echo '{}'; }
realip_active() { [[ -s "$REALIP_CONF" ]]; }
realip_source() { realip_active && realip_state | jq -r '.source // "proxy"' || true; }

# Addresses and networks, one per line on stdin → the valid ones, each
# written one way, no duplicates. python3's ipaddress decides.
_realip_normalize() {
    python3 -c '
import ipaddress, sys
seen = set()
for line in sys.stdin:
    v = line.strip()
    if not v or v.startswith("#"):
        continue
    try:
        if "/" in v:
            n = ipaddress.ip_network(v, strict=False)
            v = str(n.network_address) if n.prefixlen == n.max_prefixlen else str(n)
        else:
            v = str(ipaddress.ip_address(v))
    except ValueError:
        continue
    if v not in seen:
        seen.add(v)
        print(v)
' 2>/dev/null
}

_realip_header_ok() { [[ "${1:-}" =~ ^[A-Za-z][A-Za-z0-9-]{1,63}$ ]]; }
_realip_url_ok() { [[ "${1:-}" =~ ^https://[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?(/[A-Za-z0-9._~%/?\&=+-]{0,500})?$ ]]; }

_realip_get() {   # <url>
    if declare -f _cipi_run_timed >/dev/null 2>&1; then _cipi_run_timed 25 curl -fsSL "$1" 2>/dev/null
    else curl -fsSL --max-time 25 "$1" 2>/dev/null; fi
}

# The addresses a source publishes, one per line; nothing when they could not be read.
_realip_fetch() {   # <source> [url]
    case "$1" in
        fastly)     _realip_get "https://api.fastly.com/public-ip-list" | jq -r '(.addresses // [])[], (.ipv6_addresses // [])[]' 2>/dev/null ;;
        bunny)      { _realip_get "https://bunnycdn.com/api/system/edgeserverlist"; echo; _realip_get "https://bunnycdn.com/api/system/edgeserverlist/IPv6"; } \
                        | jq -r 'if type == "array" then .[] else empty end' 2>/dev/null ;;
        cloudfront) _realip_get "https://ip-ranges.amazonaws.com/ip-ranges.json" \
                        | jq -r '((.prefixes // [])[] | select(.service == "CLOUDFRONT" or .service == "CLOUDFRONT_ORIGIN_FACING") | .ip_prefix),
                                 ((.ipv6_prefixes // [])[] | select(.service == "CLOUDFRONT" or .service == "CLOUDFRONT_ORIGIN_FACING") | .ipv6_prefix)' 2>/dev/null ;;
        url)        _realip_get "$2" | tr ',; \t\r' '\n\n\n\n\n' ;;
    esac | _realip_normalize
}

_realip_conf_text() {   # <source> <header> <file of addresses>
    local source="$1" header="$2" file="$3" a
    echo "# Written by Cipi (cipi nginx real-ip ${source}). A request is given the address in"
    echo "# ${header} only when it comes from one of the addresses below."
    echo "real_ip_header ${header};"
    [[ "$header" == proxy_protocol ]] || echo "real_ip_recursive on;"
    echo "map \$http_x_forwarded_proto \$cipi_forwarded_proto {"
    echo "    default \$http_x_forwarded_proto;"
    echo "    ''      \$scheme;"
    echo "}"
    while IFS= read -r a; do [[ -n "$a" ]] && echo "set_real_ip_from ${a};"; done < "$file"
}

_realip_bans_write() {   # <file of addresses>
    local file="$1" cidrs="" c tmp
    if [[ -d "$(dirname "$REALIP_F2B")" ]]; then
        while IFS= read -r c; do [[ -n "$c" ]] && cidrs+=" ${c}"; done < "$file"
        printf '%s\n' "# Written by Cipi (cipi nginx real-ip). ignoreip replaces jail.local's list, so localhost stays." "[DEFAULT]" "ignoreip = 127.0.0.1/8 ::1${cidrs}" > "$REALIP_F2B"
        chmod 644 "$REALIP_F2B"
        systemctl is-active --quiet fail2ban 2>/dev/null && { fail2ban-client reload >/dev/null 2>&1 || true; }
    fi
    if [[ -d "$(dirname "$REALIP_CS_WL")" ]]; then
        tmp=$(mktemp)
        {
            echo "name: crowdsecurity/cipi-realip-whitelists"
            echo "description: \"The proxies nginx takes the visitor's address from (cipi nginx real-ip)\""
            echo "filter: \"1 == 1\""
            echo "whitelist:"
            echo "  reason: \"trusted proxy\""
            echo "  cidr:"
            while IFS= read -r c; do [[ -n "$c" ]] && echo "    - \"${c}\""; done < "$file"
        } > "$tmp"
        mv "$tmp" "$REALIP_CS_WL"; chmod 644 "$REALIP_CS_WL"
        systemctl is-active --quiet crowdsec 2>/dev/null && { systemctl reload crowdsec 2>/dev/null || true; }
    fi
    return 0
}
_realip_bans_remove() {
    local had=false
    [[ -f "$REALIP_F2B" || -f "$REALIP_CS_WL" ]] && had=true
    rm -f "$REALIP_F2B" "$REALIP_CS_WL"
    [[ "$had" == true ]] || return 0
    systemctl is-active --quiet fail2ban 2>/dev/null && { fail2ban-client reload >/dev/null 2>&1 || true; }
    systemctl is-active --quiet crowdsec 2>/dev/null && { systemctl reload crowdsec 2>/dev/null || true; }
    return 0
}

# ── the PROXY protocol's port ────────────────────────────────────
_realip_pp_ufw() {   # open|close <port> <file of addresses>
    local action="$1" port="$2" file="$3" a
    command -v ufw >/dev/null 2>&1 || return 0
    while IFS= read -r a; do
        [[ -n "$a" && "$a" != 127.* && "$a" != ::1 ]] || continue
        if [[ "$action" == open ]]; then ufw allow from "$a" to any port "$port" proto tcp comment 'cipi-proxy-protocol' >/dev/null 2>&1 || true
        else yes | ufw delete allow from "$a" to any port "$port" proto tcp >/dev/null 2>&1 || true; fi
    done < "$file"
    return 0
}

_realip_vhosts() {
    declare -f _nginx_app_vhosts >/dev/null 2>&1 && { _nginx_app_vhosts; return 0; }
    local a
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ && -f "/etc/nginx/sites-available/${a}" ]] && echo "/etc/nginx/sites-available/${a}"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ && -f "/etc/nginx/sites-available/lb-${a}" ]] && echo "/etc/nginx/sites-available/lb-${a}"
    done < <(vault_read balancers.json 2>/dev/null | jq -r 'to_entries[]? | select(.value.mode == "http") | .key' 2>/dev/null || true)
    return 0
}

_realip_port_free() {   # <port>
    local p="$1"
    command -v ss >/dev/null 2>&1 || return 0
    ! ss -ltnH 2>/dev/null | awk '{ print $4 }' | grep -qE "[:.]${p}\$"
}

# ── on ───────────────────────────────────────────────────────────
# Put a source in place: the file, nginx -t, reload, the bans, the nightly
# read. Whatever is refused, everything is back as it was.
_realip_apply() {   # <source> <header> <file of addresses> <url> <port>
    local source="$1" header="$2" file="$3" url="$4" port="$5" had="" had_state="" bak="" f out n
    n=$(grep -c . "$file" 2>/dev/null || true); n="${n:-0}"
    (( n >= 1 )) || { error "No address to believe"; return 1; }
    (( n <= REALIP_MAX )) || { error "Too many addresses (${n}) — ${REALIP_MAX} at most; networks cover many"; return 1; }
    if ! nginx -t >/dev/null 2>&1; then error "nginx configuration is already invalid — fix it first (nginx -t)"; return 1; fi
    [[ -f "$REALIP_CONF" ]] && had=$(cat "$REALIP_CONF")
    [[ -f "$REALIP_STATE" ]] && had_state=$(cat "$REALIP_STATE")
    local old_port; old_port=$(nginx_pp_port 2>/dev/null || true)
    mkdir -p "$(dirname "$REALIP_CONF")" "$(dirname "$REALIP_STATE")"
    if [[ -n "$old_port" || -n "$port" ]]; then
        bak=$(mktemp -d) || { error "mktemp failed"; return 1; }
        while IFS= read -r f; do [[ -n "$f" ]] && cp -p "$f" "${bak}/$(basename "$f")"; done < <(_realip_vhosts)
    fi
    _realip_conf_text "$source" "$header" "$file" > "${REALIP_CONF}.tmp" && chmod 644 "${REALIP_CONF}.tmp" && mv -f "${REALIP_CONF}.tmp" "$REALIP_CONF" \
        || { error "Could not write ${REALIP_CONF}"; rm -rf "${bak:-/nonexistent}"; return 1; }
    if [[ -n "$port" ]]; then echo "$port" > "$CIPI_NGINX_PP_FILE"; else rm -f "$CIPI_NGINX_PP_FILE"; fi
    if [[ -n "$bak" ]]; then
        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            nginx_vhost_pp "$f" off || true
            [[ -n "$port" ]] && { nginx_vhost_pp "$f" on || warn "Could not write ${f} — it stays without the PROXY protocol's port"; }
        done < <(_realip_vhosts)
    fi
    if ! out=$(nginx -t 2>&1) || ! systemctl reload nginx; then
        if [[ -n "$had" ]]; then printf '%s\n' "$had" > "$REALIP_CONF"; else rm -f "$REALIP_CONF"; fi
        if [[ -n "$old_port" ]]; then echo "$old_port" > "$CIPI_NGINX_PP_FILE"; else rm -f "$CIPI_NGINX_PP_FILE"; fi
        if [[ -n "$bak" ]]; then
            while IFS= read -r f; do [[ -n "$f" && -f "${bak}/$(basename "$f")" ]] && cp -p "${bak}/$(basename "$f")" "$f"; done < <(_realip_vhosts)
            rm -rf "${bak:?}"
        fi
        nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
        error "nginx refused the configuration — nothing changed"
        printf '%s\n' "${out:-}" | grep -E 'emerg|error' | head -3 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
        return 1
    fi
    [[ -n "$bak" ]] && rm -rf "${bak:?}"
    # The firewall: the old port closed to the old addresses, the new one opened to the new.
    if [[ -n "$old_port" && -n "$had_state" ]]; then
        jq -r '.addresses[]?' <<< "$had_state" > "${file}.old" 2>/dev/null || true
        _realip_pp_ufw close "$old_port" "${file}.old"; rm -f "${file}.old"
    fi
    [[ -n "$port" ]] && _realip_pp_ufw open "$port" "$file"
    _realip_bans_write "$file"
    jq -n --arg s "$source" --arg h "$header" --arg u "$url" --arg p "$port" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --rawfile a "$file" \
        '{source: $s, header: $h, addresses: ($a | split("\n") | map(select(length > 0))), refreshed_at: $t}
         + (if $u != "" then {url: $u} else {} end) + (if $p != "" then {port: ($p | tonumber)} else {} end)' > "${REALIP_STATE}.tmp" \
        && chmod 600 "${REALIP_STATE}.tmp" && mv -f "${REALIP_STATE}.tmp" "$REALIP_STATE"
    if [[ "$(_realip_source_field "$source" 2)" == cdn ]]; then
        printf '%s\n' "# Cipi — the addresses nginx takes the visitor's address from (cipi nginx real-ip ${source}), read again every night." \
            "41 3 * * * root /usr/local/bin/cipi nginx real-ip refresh >/dev/null 2>&1" > "$REALIP_CRON"
        chmod 644 "$REALIP_CRON"
    else
        rm -f "$REALIP_CRON"
    fi
    return 0
}

# Who else holds nginx's real_ip: nothing to say, or the reason to refuse.
_realip_blocked_by() {
    if [[ -s "${ZT_REALIP:-/etc/nginx/conf.d/cipi-cloudflare-realip.conf}" ]]; then
        echo "nginx takes the visitor's address from Cloudflare now (cipi nginx real-ip status) — one source for the server: cipi nginx real-ip off first"
        return 0
    fi
    local f
    f=$(grep -rlsE '^[[:space:]]*(set_real_ip_from|real_ip_header)[[:space:]]' "$(dirname "$(dirname "$REALIP_CONF")")/nginx.conf" "$(dirname "$REALIP_CONF")" 2>/dev/null | grep -vxF "$REALIP_CONF" | head -1 || true)
    [[ -n "$f" ]] && echo "nginx already has a real_ip configuration that Cipi did not write (${f}) — remove it first"
    return 0
}

realip_enable() {   # <source> [args…]
    local source="$1"; shift
    local header port="" url="" tmp why a args=() n
    unset ARG_header ARG_port 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    why=$(_realip_blocked_by); [[ -z "$why" ]] || { error "$why"; exit 1; }
    header=$(_realip_source_field "$source" 3)
    [[ -n "$header" ]] || { error "Unknown source '${source}' — cipi nginx real-ip sources"; exit 1; }
    if [[ -n "${ARG_header:-}" ]]; then
        [[ "$source" == proxy || "$source" == tunnel || "$source" == url ]] || { error "--header is for proxy, tunnel and url: ${source} has its own (${header})"; exit 1; }
        _realip_header_ok "$ARG_header" || { error "--header is a header's name: X-Forwarded-For, X-Real-IP, True-Client-IP"; exit 1; }
        header="$ARG_header"
    fi
    tmp=$(mktemp) || { error "mktemp failed"; exit 1; }
    case "$source" in
        proxy|proxy-protocol)
            (( ${#args[@]} >= 1 )) || { rm -f "$tmp"; error "Which addresses does it connect from? cipi nginx real-ip ${source} 203.0.113.10 10.0.0.0/24"; exit 1; }
            printf '%s\n' "${args[@]}" | tr ',' '\n' > "${tmp}.in"
            _realip_normalize < "${tmp}.in" > "$tmp"
            n=$(grep -c . "${tmp}.in" || true)
            [[ "$(grep -c . "$tmp" || true)" == "$n" ]] || { rm -f "$tmp" "${tmp}.in"; error "Not an address or a network among: ${args[*]}  (203.0.113.10, 10.0.0.0/24, 2001:db8::/32)"; exit 1; }
            rm -f "${tmp}.in"
            if grep -qxE '0\.0\.0\.0/0|::/0' "$tmp"; then rm -f "$tmp"; error "That is everyone: any visitor could then say who they are. Name the proxy's own addresses."; exit 1; fi
            if [[ "$source" == proxy-protocol ]]; then
                port="${ARG_port:-8443}"
                [[ "$port" =~ ^[0-9]{2,5}$ ]] && (( port >= 1024 && port <= 65535 )) || { rm -f "$tmp"; error "--port is 1024 to 65535 (8443 by default)"; exit 1; }
                if [[ "$(nginx_pp_port 2>/dev/null || true)" != "$port" ]] && ! _realip_port_free "$port"; then rm -f "$tmp"; error "Port ${port} is taken on this server (ss -ltnp) — another: --port="; exit 1; fi
            fi ;;
        tunnel) printf '%s\n' 127.0.0.1 ::1 > "$tmp" ;;
        url)
            url="${args[0]:-}"
            _realip_url_ok "$url" || { rm -f "$tmp"; error "Which list? cipi nginx real-ip url https://example.com/proxies.txt  (https, one address or network per line)"; exit 1; }
            step "Reading ${url}..."
            _realip_fetch url "$url" > "$tmp" || true
            [[ -s "$tmp" ]] || { rm -f "$tmp"; error "No address could be read from ${url}"; exit 1; } ;;
        fastly|bunny|cloudfront)
            step "Reading the addresses of $(_realip_source_field "$source" 4)..."
            _realip_fetch "$source" > "$tmp" || true
            [[ -s "$tmp" ]] || { rm -f "$tmp"; error "Could not read the addresses of $(_realip_source_field "$source" 4) — is the server online?"; exit 1; } ;;
        *) rm -f "$tmp"; error "Use: cipi nginx real-ip proxy|tunnel|fastly|bunny|cloudfront|url|proxy-protocol|cloudflare"; exit 1 ;;
    esac
    _realip_apply "$source" "$header" "$tmp" "$url" "$port" || { rm -f "$tmp"; exit 1; }
    n=$(grep -c . "$tmp" || true); rm -f "$tmp"
    log_action "NGINX REAL-IP: ${source} (${header}, ${n} addresses${port:+, port ${port}})"
    if [[ "$source" == proxy-protocol ]]; then
        success "Every app on HTTPS also answers on port ${port}, with the PROXY protocol, to ${n} address(es) — the visitor's address is the one the tunnel hands over"
        echo -e "  ${DIM}Point the tunnel or the balancer at <this server>:${port} with the PROXY protocol on (v1 or v2). 443 is as it was.${NC}"
    else
        success "nginx takes the visitor's address from ${header}, when the request comes from $(_realip_source_field "$source" 4 | sed 's/ (.*//') (${n} address(es)$([[ -f "$REALIP_CRON" ]] && echo ", read again every night"))"
        echo -e "  ${DIM}Logs, rate limits, IP rules, fail2ban, CrowdSec and the apps see the visitor. A request that comes${NC}"
        echo -e "  ${DIM}from anyone else keeps the address of its connection. PHP-FPM apps read it as REMOTE_ADDR.${NC}"
    fi
}

realip_disable() {
    local st had_conf had_state port bak="" f
    realip_active || { rm -f "$REALIP_CRON"; info "real-ip is already off"; return 0; }
    st=$(realip_state); had_conf=$(cat "$REALIP_CONF"); port=$(nginx_pp_port 2>/dev/null || true)
    if [[ -n "$port" ]]; then
        bak=$(mktemp -d) || { error "mktemp failed"; exit 1; }
        while IFS= read -r f; do [[ -n "$f" ]] && cp -p "$f" "${bak}/$(basename "$f")"; done < <(_realip_vhosts)
        rm -f "$CIPI_NGINX_PP_FILE"
        while IFS= read -r f; do [[ -n "$f" ]] && { nginx_vhost_pp "$f" off || true; }; done < <(_realip_vhosts)
    fi
    rm -f "$REALIP_CONF"
    if ! nginx -t >/dev/null 2>&1 || ! systemctl reload nginx; then
        printf '%s\n' "$had_conf" > "$REALIP_CONF"
        if [[ -n "$port" ]]; then
            echo "$port" > "$CIPI_NGINX_PP_FILE"
            while IFS= read -r f; do [[ -n "$f" && -f "${bak}/$(basename "$f")" ]] && cp -p "${bak}/$(basename "$f")" "$f"; done < <(_realip_vhosts)
        fi
        [[ -n "$bak" ]] && rm -rf "${bak:?}"
        error "nginx refuses its configuration without the file — nothing changed (nginx -t)"; exit 1
    fi
    [[ -n "$bak" ]] && rm -rf "${bak:?}"
    if [[ -n "$port" ]]; then
        local tmp; tmp=$(mktemp); jq -r '.addresses[]?' <<< "$st" > "$tmp"; _realip_pp_ufw close "$port" "$tmp"; rm -f "$tmp"
    fi
    _realip_bans_remove
    rm -f "$REALIP_STATE" "$REALIP_CRON"
    log_action "NGINX REAL-IP: off"
    success "real-ip is off — nginx sees the address of each connection"
}

# The nightly read, for a source whose addresses are published.
realip_refresh() {
    realip_active || return 0
    local st source header url tmp
    st=$(realip_state); source=$(jq -r '.source // ""' <<< "$st"); header=$(jq -r '.header // ""' <<< "$st"); url=$(jq -r '.url // ""' <<< "$st")
    [[ "$(_realip_source_field "$source" 2)" == cdn && "$source" != cloudflare ]] || { info "The addresses of '${source}' are the ones given: nothing to read again"; return 0; }
    tmp=$(mktemp) || return 1
    _realip_fetch "$source" "$url" > "$tmp" || true
    if [[ ! -s "$tmp" ]]; then rm -f "$tmp"; warn "Could not read the addresses of ${source} — the list of before is kept"; return 0; fi
    if [[ "$(jq -r '.addresses[]?' <<< "$st")" == "$(cat "$tmp")" ]]; then
        rm -f "$tmp"; info "The addresses of ${source} have not changed"; return 0
    fi
    _realip_apply "$source" "$header" "$tmp" "$url" "" || { rm -f "$tmp"; return 1; }
    log_action "NGINX REAL-IP: ${source} refreshed ($(grep -c . "$tmp" || true) addresses)"
    success "The addresses of ${source} read again: $(grep -c . "$tmp" || true)"
    rm -f "$tmp"
}

realip_status_json() {
    local st bans=false
    st=$(realip_state)
    if systemctl is-active --quiet crowdsec 2>/dev/null || systemctl is-active --quiet fail2ban 2>/dev/null; then bans=true; fi
    jq -n -c --argjson st "$st" --argjson bans "$bans" --argjson nightly "$([[ -f "$REALIP_CRON" ]] && echo true || echo false)" \
        --argjson sources "$(realip_sources_json)" '
        { locked: false, lock_by: null, enabled: true, provider: ($st.source // "proxy"), header: ($st.header // null), kept_by: "real-ip",
          ranges: (($st.addresses // []) | length), refreshed_at: ($st.refreshed_at // null), nightly_refresh: $nightly,
          can_disable: true, bans_active: $bans,
          addresses: (if (($st.addresses // []) | length) <= 50 then ($st.addresses // []) else null end),
          url: ($st.url // null), port: ($st.port // null), sources: $sources }'
}

realip_status() {
    local j; j=$(realip_status_json)
    echo -e "\n${BOLD}nginx — the visitor's address${NC}"
    printf "  %-14s %b\n" "real-ip" "${GREEN}on${NC} — $(_realip_source_field "$(jq -r '.provider' <<< "$j")" 4) ($(jq -r '.header' <<< "$j"))"
    printf "  %-14s %s\n" "Believed" "$(jq -r 'if .addresses then (.addresses | join(" ")) else "\(.ranges) addresses" end' <<< "$j")$(jq -r 'if .nightly_refresh then ", read again every night" else "" end' <<< "$j")"
    jq -e '.port' <<< "$j" >/dev/null && printf "  %-14s %s\n" "Port" "$(jq -r '.port' <<< "$j") — every app on HTTPS answers there with the PROXY protocol"
    jq -e '.url' <<< "$j" >/dev/null && printf "  %-14s %s\n" "List" "$(jq -r '.url' <<< "$j")"
    printf "  %-14s %s\n" "File" "$REALIP_CONF"
    echo ""
}

realip_sources_cmd() {
    if [[ " $* " == *" --json "* ]]; then jq -n --argjson s "$(realip_sources_json)" '{sources: $s}'; return 0; fi
    echo -e "\n${BOLD}What nginx can be told it is behind${NC}  ${DIM}cipi nginx real-ip <source>${NC}"
    _realip_sources | while IFS=$'\t' read -r id kind header label; do printf "  %-16s %-18s %s\n" "$id" "$header" "$label"; done
    echo -e "\n  ${DIM}One for the server. Tailscale and NetBird need none: a device of the mesh connects with its own address.${NC}\n"
}
