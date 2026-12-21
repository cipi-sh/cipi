#!/bin/bash
#############################################
# Cipi — Shield: what an app refuses before PHP runs
#
#   cipi shield                                   every app and what protects it      [--json]
#   cipi shield <app>                             one app                             [--json]
#   cipi shield <app> harden                      a sensible start for its kind of app
#   cipi shield <app> rate  [add <path> <rate> [--method=POST] [--burst=N] | remove <path>|--all]
#   cipi shield <app> ip    [allow <path> <ip|cidr>… [--except=<path>,…] | deny <ip|cidr>… [--path=] | remove <path|ip>|--all]
#   cipi shield <app> block [add|remove <path>… | remove --all]
#   cipi shield <app> bots  [block|allow <ai|seo|scanners|empty>… | add|remove <user agent>…]
#   cipi shield <app> waf   [on|detect|block|off|set|events|top|test|exclude|skip]
#   cipi shield <app> apply '<json>'              the whole of it at once, as the panel sends it
#   cipi shield <app> off                         none of it
#
#   cipi waf install|upgrade|status|restart|failure open|closed|uninstall
#
# Four things nginx does itself, with maps written for the app, and one it
# asks about:
#
#   rate     requests per second or minute from one address, on a path
#            (limit_req): a login form, an API, xmlrpc.php
#   ip       a path only some addresses reach, or addresses refused (geo)
#   block    a path nobody reaches
#   bots     user agents refused: AI crawlers, SEO crawlers, scanners, or the
#            app's own list
#   waf      OWASP Coraza with the OWASP Core Rule Set, in a daemon of Cipi's
#            own (lib/waf, `cipi waf install`). nginx sends it the request —
#            method, URI, headers, body — and gets a verdict: go on, or 403.
#            The daemon is never between nginx and the app: when the verdict
#            is "go on" nginx serves the request itself, exactly as without a
#            WAF, and when the daemon does not answer nginx goes on without it
#            (`cipi waf failure closed` to refuse instead).
#
# Everything is kept in apps.json under "shield" and written into the app's
# vhost: the maps and zones before its server block, the rules inside it.
# One file, written whole — there is no moment at which nginx has the rules
# without the maps. nginx -t runs before every reload; when nginx refuses,
# the settings and the vhost go back to what they were.
#
# Never touched by any rule: /.well-known/acme-challenge/ (certificates keep
# renewing), and for the WAF the routes of cipi/agent (a Git webhook carries
# code, which is what a WAF is written to refuse).
#############################################

[[ -n "${SHIELD_RATE_MAX:-}" ]] || readonly SHIELD_RATE_MAX=10
[[ -n "${SHIELD_IP_MAX:-}" ]]   || readonly SHIELD_IP_MAX=10
[[ -n "${SHIELD_IPS_MAX:-}" ]]  || readonly SHIELD_IPS_MAX=200
[[ -n "${SHIELD_BLOCK_MAX:-}" ]] || readonly SHIELD_BLOCK_MAX=50
[[ -n "${SHIELD_BOTS_MAX:-}" ]] || readonly SHIELD_BOTS_MAX=30
[[ -n "${SHIELD_SKIP_MAX:-}" ]] || readonly SHIELD_SKIP_MAX=30
[[ -n "${SHIELD_EXCL_MAX:-}" ]] || readonly SHIELD_EXCL_MAX=200

WAF_DIR="${WAF_DIR:-/etc/cipi/waf}"
WAF_LOG_DIR="${WAF_LOG_DIR:-/var/log/cipi/waf}"
WAF_SOCKET="${WAF_SOCKET:-/run/cipi-waf/waf.sock}"
WAF_BIN="${WAF_BIN:-/usr/local/bin/cipi-waf}"
WAF_UNIT="${WAF_UNIT:-/etc/systemd/system/cipi-waf.service}"
WAF_SRC="${WAF_SRC:-${CIPI_LIB:-/opt/cipi/lib}/waf}"
WAF_NGINX_CONF="${WAF_NGINX_CONF:-/etc/nginx/conf.d/cipi-waf.conf}"
WAF_LOGROTATE="${WAF_LOGROTATE:-/etc/logrotate.d/cipi-waf}"
WAF_USER="${WAF_USER:-cipi-waf}"
SHIELD_SITES_DIR="${SHIELD_SITES_DIR:-/etc/nginx/sites-available}"
SHIELD_NGINX_CONF="${SHIELD_NGINX_CONF:-/etc/nginx/nginx.conf}"

# ── The user agents of each list ─────────────────────────────────
# Names as the crawlers send them. A site that wants to be found by AI search
# keeps "ai" off: these are refused, not told to go away politely.
_shield_bots_alternation() {   # <ai|seo|scanners>
    case "$1" in
        ai)       echo 'GPTBot|ChatGPT-User|OAI-SearchBot|ClaudeBot|Claude-User|Claude-SearchBot|anthropic-ai|CCBot|PerplexityBot|Perplexity-User|Bytespider|Amazonbot|meta-externalagent|Meta-ExternalFetcher|FacebookBot|cohere-ai|cohere-training-data-crawler|Diffbot|ImagesiftBot|Omgilibot|omgili|YouBot|Timpibot|AI2Bot|DuckAssistBot|MistralAI-User|PanguBot|img2dataset' ;;
        seo)      echo 'AhrefsBot|SemrushBot|MJ12bot|DotBot|BLEXBot|DataForSeoBot|PetalBot|SeekportBot|serpstatbot|Barkrowler|MegaIndex|ZoominfoBot|SEOkicks|rogerbot|linkdexbot|SiteAuditBot|AwarioBot' ;;
        scanners) echo 'sqlmap|nikto|nmap|masscan|zgrab|nuclei|wpscan|dirbuster|gobuster|feroxbuster|ffuf|wfuzz|acunetix|nessus|openvas|whatweb|l9explore|l9tcpid' ;;
        *) return 1 ;;
    esac
}
_shield_bots_known() { [[ "$1" == ai || "$1" == seo || "$1" == scanners || "$1" == empty ]]; }

# ── Values ───────────────────────────────────────────────────────
_shield_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_shield_regex_escape() { sed -e 's/[][\.*^$?+(){}|/]/\\&/g' <<< "$1"; }

# A path: /login, /wp-admin/* (everything under it), /* (the whole app).
# Letters, digits and . _ ~ % - / only; a * as the last character only.
shield_path_normalize() {   # <path>
    local p="${1:-}"
    [[ "$p" == /* ]] || return 1
    (( ${#p} <= 200 )) || return 1
    [[ "$p" =~ ^/[A-Za-z0-9._~%/-]*\*?$ ]] || return 1
    [[ "$p" == *//* ]] && return 1
    printf '%s\n' "$p"
}

# What follows ^ in a regex for the path: the path and $, or its start.
_shield_path_regex() {   # <normalized path>
    local p="$1"
    if [[ "$p" == *'*' ]]; then
        _shield_regex_escape "${p%\*}"
    else
        printf '%s$\n' "$(_shield_regex_escape "$p")"
    fi
}

shield_rate_valid() { [[ "${1:-}" =~ ^[1-9][0-9]{0,4}r/[sm]$ ]]; }

# An address or a network, as nginx's geo takes it. python3's ipaddress
# says what is one and writes it in one form (203.0.113.7, 203.0.113.0/24).
shield_ip_normalize() {   # <ip|cidr>
    local v="${1:-}"
    [[ "$v" =~ ^[0-9A-Fa-f:./]{2,49}$ ]] || return 1
    python3 - "$v" <<'PY' 2>/dev/null
import ipaddress, sys
v = sys.argv[1]
try:
    if "/" in v:
        n = ipaddress.ip_network(v, strict=False)
        print(n.network_address if n.prefixlen == n.max_prefixlen else n)
    else:
        print(ipaddress.ip_address(v))
except ValueError:
    sys.exit(1)
PY
}

# A user agent of the app's own list: a word or a short name, matched
# anywhere in the header, upper and lower case the same.
shield_bot_normalize() {   # <text>
    local b="${1:-}"
    [[ "$b" =~ ^[A-Za-z0-9][A-Za-z0-9\ ._/+:-]{1,63}$ ]] || return 1
    printf '%s\n' "$b"
}

# "128k", "2m", 131072 → bytes.
_shield_bytes() {   # <size>
    local s="${1,,}" n
    [[ "$s" =~ ^([0-9]{1,10})(k|m|g)?b?$ ]] || return 1
    n="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in k) n=$(( n * 1024 )) ;; m) n=$(( n * 1048576 )) ;; g) n=$(( n * 1073741824 )) ;; esac
    echo "$n"
}
_shield_human() {   # <bytes>
    awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.4g GB", b/1073741824; else if (b >= 1048576) printf "%.4g MB", b/1048576; else if (b >= 1024) printf "%.4g KB", b/1024; else printf "%d B", b }'
}

# ── What an app has ──────────────────────────────────────────────
shield_get() {   # <app> → its settings, every key present
    vault_read apps.json 2>/dev/null | jq -c --arg a "$1" '
        (.[$a].shield // {}) as $s
        | { rate: ($s.rate // []), ip: ($s.ip // []), block: ($s.block // []),
            bots: { lists: ($s.bots.lists // []), custom: ($s.bots.custom // []) },
            waf: ({ mode: "off", paranoia: 1, threshold: 5, preset: "", body_limit: 131072, upload_limit: 33554432,
                    oversize: "pass", exclusions: [], skip: [] } + ($s.waf // {})) }' 2>/dev/null \
        || echo '{"rate":[],"ip":[],"block":[],"bots":{"lists":[],"custom":[]},"waf":{"mode":"off","paranoia":1,"threshold":5,"preset":"","body_limit":131072,"upload_limit":33554432,"oversize":"pass","exclusions":[],"skip":[]}}'
}
shield_waf_mode() { shield_get "$1" | jq -r '.waf.mode'; }
# Nothing nginx is told: no rule, and the WAF off.
shield_inactive() {   # <settings json>
    jq -e '(.rate | length) == 0 and (.ip | length) == 0 and (.block | length) == 0
           and (.bots.lists | length) == 0 and (.bots.custom | length) == 0 and .waf.mode == "off"' <<< "$1" >/dev/null 2>&1
}
# Nothing worth keeping: inactive, and no exclusion or skipped path of the
# WAF either — those are work, kept for the day it is turned on again.
shield_empty() {   # <settings json>
    shield_inactive "$1" && jq -e '(.waf.exclusions | length) == 0 and (.waf.skip | length) == 0' <<< "$1" >/dev/null 2>&1
}

# ── The WAF engine ───────────────────────────────────────────────
waf_installed() { [[ -x "$WAF_BIN" && -f "$WAF_NGINX_CONF" ]]; }
waf_running() { systemctl is-active --quiet cipi-waf 2>/dev/null; }
waf_failure_mode() { [[ "$(cat "${WAF_DIR}/failure" 2>/dev/null)" == "closed" ]] && echo closed || echo open; }
_waf_settings_file() { echo "${WAF_DIR}/apps/${1}.json"; }
_waf_nginx_user() {
    local u
    u=$(awk '$1 == "user" { gsub(/;/, "", $2); print $2; exit }' "$SHIELD_NGINX_CONF" 2>/dev/null || true)
    [[ "$u" =~ ^[a-z_][a-z0-9_-]*$ ]] || u="www-data"
    echo "$u"
}

# The daemon's settings for one app, from what apps.json says. Data only: a
# mode, numbers, and exclusions made of a rule number, a path and a name.
_waf_settings_json() {   # <app> <settings json>
    jq -c --arg a "$1" '.waf | { app: $a, mode, paranoia, threshold, preset, body_limit, upload_limit, oversize,
        exclusions: [ .exclusions[] | { rule } + (if (.path // "") != "" then { path } else {} end) + (if (.param // "") != "" then { param } else {} end) ] }' <<< "$2"
}

# Write or remove the daemon's file for an app, to match its settings, and
# have the daemon read it. Says nothing when the engine is not installed:
# the settings wait in apps.json for `cipi waf install`.
_waf_sync() {   # <app> <settings json> → 0, or 1 when the daemon refuses the settings
    local app="$1" s="$2" file tmp out
    file=$(_waf_settings_file "$app")
    waf_installed || return 0
    if [[ "$(jq -r '.waf.mode' <<< "$s")" == "off" ]]; then
        [[ -f "$file" ]] || return 0
        rm -f "$file"
        _waf_reload
        return 0
    fi
    mkdir -p "${WAF_DIR}/apps" 2>/dev/null || true
    tmp=$(mktemp -d "${WAF_DIR}/.check.XXXXXX" 2>/dev/null) || { error "Could not write under ${WAF_DIR}"; return 1; }
    mkdir -p "${tmp}/apps"
    _waf_settings_json "$app" "$s" > "${tmp}/apps/${app}.json"
    if ! out=$("$WAF_BIN" -check -config "$tmp" 2>&1); then
        rm -rf "${tmp:?}"
        error "The WAF refused these settings — nothing changed"
        printf '%s\n' "$out" | head -5 | sed 's/^/  /' >&2
        return 1
    fi
    install -m 640 -o root -g "$(id -gn "$WAF_USER" 2>/dev/null || echo root)" "${tmp}/apps/${app}.json" "$file" 2>/dev/null \
        || cp "${tmp}/apps/${app}.json" "$file"
    rm -rf "${tmp:?}"
    _waf_reload
}
_waf_reload() {
    waf_running || return 0
    systemctl reload cipi-waf 2>/dev/null || systemctl restart cipi-waf 2>/dev/null || warn "Could not reload cipi-waf — run: systemctl restart cipi-waf"
}

# ── What nginx is given ──────────────────────────────────────────
# The prefix of cipi/agent's routes for this app, "" when it has none here.
_shield_agent_prefix() {
    declare -f _basicauth_agent_prefix >/dev/null 2>&1 || return 0
    _basicauth_agent_prefix "$1" 2>/dev/null || true
}

# The maps and zones: http level, written before the app's server block.
_shield_http_text() {   # <app> <settings json> <waf: true|false>
    local app="$1" s="$2" waf="$3" v="cipi_sh_${1}" n=0 row path rate method rx key pre agent
    echo "# cipi-shield: ${app} — written by \`cipi shield\`, with the vhost: do not edit."
    if [[ "$waf" == true ]]; then
        # The URI as the client asked it, also while the request is with the WAF.
        echo "map \$cipi_waf_uri \$${v}_uri { volatile; \"\" \$uri; default \$cipi_waf_uri; }"
        echo "map \"\$cipi_waf_done:\$uri\" \$${v}_waf {"
        echo "    volatile;"
        echo "    default 1;"
        echo "    \"~^1:\" 0;"
        echo "    \"~^:/\\.cipi-waf/\" 0;"
        echo "    \"~^:/\\.well-known/acme-challenge/\" 0;"
        agent=$(_shield_agent_prefix "$app")
        [[ -n "$agent" ]] && echo "    \"~*^:/$(_shield_regex_escape "$agent")(/|\$)\" 0;"
        while IFS= read -r path; do
            [[ -n "$path" ]] && echo "    \"~*^:$(_shield_path_regex "$path")\" 0;"
        done < <(jq -r '.waf.skip[]' <<< "$s")
        echo "}"
        key="\"\$cipi_waf_done:\$request_method \$${v}_uri\""; pre=":"
    else
        key="\"\$request_method \$uri\""; pre=""
    fi
    while IFS=$'\t' read -r path rate method; do
        [[ -n "$path" ]] || continue
        n=$(( n + 1 ))
        [[ "$method" == ANY || -z "$method" ]] && method='[A-Z]+'
        rx=$(_shield_path_regex "$path")
        echo "map ${key} \$${v}_r${n} { $([[ "$waf" == true ]] && echo 'volatile; ')default \"\"; \"~*^${pre}${method} ${rx}\" \$binary_remote_addr; }"
        echo "limit_req_zone \$${v}_r${n} zone=${v}_r${n}:1m rate=${rate};"
    done < <(jq -r '.rate[] | [.path, .rate, (.method // "ANY")] | @tsv' <<< "$s")
    n=0
    while IFS= read -r row; do
        [[ -n "$row" ]] || continue
        n=$(( n + 1 ))
        echo "geo \$${v}_g${n} {"
        echo "    default 0;"
        jq -r '.ips[] | "    \(.) 1;"' <<< "$row"
        echo "}"
        echo "map \"\$${v}_g${n}:\$uri\" \$${v}_i${n} {"
        echo "    default 0;"
        echo "    \"~^[01]:/\\.well-known/acme-challenge/\" 0;"
        while IFS= read -r path; do
            [[ -n "$path" ]] && echo "    \"~*^[01]:$(_shield_path_regex "$path")\" 0;"
        done < <(jq -r '(.except // [])[]' <<< "$row")
        path=$(jq -r '.path' <<< "$row")
        # allow: who is not in the list is refused. deny: who is in it.
        if [[ "$(jq -r '.type' <<< "$row")" == "allow" ]]; then
            echo "    \"~*^0:$(_shield_path_regex "$path")\" 1;"
        else
            echo "    \"~*^1:$(_shield_path_regex "$path")\" 1;"
        fi
        echo "}"
    done < <(jq -c '.ip[]' <<< "$s")
    if jq -e '.block | length > 0' <<< "$s" >/dev/null; then
        echo "map \$uri \$${v}_blk {"
        echo "    default 0;"
        while IFS= read -r path; do
            [[ -n "$path" ]] && echo "    \"~*^$(_shield_path_regex "$path")\" 1;"
        done < <(jq -r '.block[]' <<< "$s")
        echo "}"
    fi
    if jq -e '(.bots.lists | length) + (.bots.custom | length) > 0' <<< "$s" >/dev/null; then
        local alt="" list b
        while IFS= read -r list; do
            [[ "$list" == empty || -z "$list" ]] && continue
            alt+="${alt:+|}$(_shield_bots_alternation "$list")"
        done < <(jq -r '.bots.lists[]' <<< "$s")
        while IFS= read -r b; do
            [[ -n "$b" ]] && alt+="${alt:+|}$(_shield_regex_escape "$b")"
        done < <(jq -r '.bots.custom[]' <<< "$s")
        echo "map \$http_user_agent \$${v}_bot {"
        echo "    default 0;"
        jq -e '.bots.lists | index("empty")' <<< "$s" >/dev/null && echo "    \"\" 1;"
        [[ -n "$alt" ]] && echo "    \"~*(${alt})\" 1;"
        echo "}"
    fi
    return 0
}

# The rules: inside the app's server block.
_shield_server_text() {   # <app> <settings json> <waf: true|false>
    local app="$1" s="$2" waf="$3" v="cipi_sh_${1}" n=0 i burst
    echo "    # cipi-shield: ${app}"
    [[ "$waf" == true ]] && echo "    uninitialized_variable_warn off;"
    n=$(jq '.ip | length' <<< "$s")
    for (( i = 1; i <= n; i++ )); do echo "    if (\$${v}_i${i}) { return 403; }"; done
    jq -e '.block | length > 0' <<< "$s" >/dev/null && echo "    if (\$${v}_blk) { return 403; }"
    jq -e '(.bots.lists | length) + (.bots.custom | length) > 0' <<< "$s" >/dev/null && echo "    if (\$${v}_bot) { return 403; }"
    n=0
    while IFS= read -r burst; do
        [[ -n "$burst" ]] || continue
        n=$(( n + 1 ))
        if [[ "$burst" == 0 ]]; then
            echo "    limit_req zone=${v}_r${n};"
        else
            echo "    limit_req zone=${v}_r${n} burst=${burst} nodelay;"
        fi
    done < <(jq -r '.rate[] | (.burst // 5)' <<< "$s")
    (( n > 0 )) && { echo "    limit_req_status 429;"; echo "    limit_req_log_level warn;"; }
    [[ "$waf" == true ]] || return 0
    cat <<EOF
    if (\$${v}_waf) { set \$cipi_waf_uri \$uri; rewrite ^ /.cipi-waf/in last; }
    location = /.cipi-waf/in {
        internal;
$([[ "$(waf_failure_mode)" == open ]] && echo '        error_page 502 503 504 = @cipi_waf_ok;')
        proxy_pass http://cipi_waf\$request_uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host \$host;
        proxy_set_header X-Cipi-Waf-App ${app};
        proxy_set_header X-Cipi-Waf-Client \$remote_addr;
        proxy_set_header X-Cipi-Waf-Scheme \$scheme;
        proxy_set_header X-Cipi-Waf-Explain "";
        proxy_connect_timeout 1s;
        proxy_send_timeout 10s;
        proxy_read_timeout 10s;
    }
    location @cipi_waf_ok {
        set \$cipi_waf_done 1;
        if (\$cipi_waf_uri ~ "\\?") { return 400; }
        try_files /.cipi-waf/none \$cipi_waf_uri\$is_args\$args;
    }
EOF
}

# Called while the vhost of an app is written (lib/app.sh): prints the rules
# for its server block and leaves the maps next to the vhost, for
# shield_vhost_finish to put at its top. An app with nothing: nothing.
shield_render() {   # <app>
    local app="$1" s waf=false http="${SHIELD_SITES_DIR}/${1}.cipi-shield"
    rm -f "$http" 2>/dev/null || true
    _shield_app_ok "$app" || return 0
    s=$(shield_get "$app")
    [[ "$(jq -r '.waf.mode' <<< "$s")" != "off" ]] && waf_installed && waf=true
    if [[ "$waf" == false ]]; then
        s=$(jq -c '.waf.mode = "off"' <<< "$s")
        shield_inactive "$s" && return 0
    fi
    _shield_http_text "$app" "$s" "$waf" > "$http" 2>/dev/null || { rm -f "$http"; return 0; }
    _shield_server_text "$app" "$s" "$waf"
}

# After the vhost is written: the maps go at its top, if its server block
# carries the rules (a suspended app's does not). One file, moved into place.
shield_vhost_finish() {   # <app>
    local app="$1" vhost="${SHIELD_SITES_DIR}/${1}" http="${SHIELD_SITES_DIR}/${1}.cipi-shield"
    [[ -f "$http" ]] || return 0
    if [[ -f "$vhost" ]] && grep -qF "    # cipi-shield: ${app}" "$vhost" 2>/dev/null; then
        { cat "$http"; echo; cat "$vhost"; } > "${vhost}.cipi-shield-new" 2>/dev/null \
            && mv -f "${vhost}.cipi-shield-new" "$vhost"
    fi
    rm -f "$http" "${vhost}.cipi-shield-new" 2>/dev/null || true
    return 0
}

shield_remove_app() {   # <app>
    rm -f "${SHIELD_SITES_DIR}/${1}.cipi-shield" "$(_waf_settings_file "$1")" 2>/dev/null || true
    rm -f "${WAF_LOG_DIR}/${1}.jsonl" "${WAF_LOG_DIR}/${1}".jsonl.* 2>/dev/null || true
    waf_installed && _waf_reload
    return 0
}

# ── Saving ───────────────────────────────────────────────────────
# Save new settings and give them to nginx. The order keeps the app served
# at every step: when the WAF is turned on the daemon learns the app first;
# when it is turned off nginx stops asking first.
_shield_apply() {   # <app> <new settings json>
    local app="$1" new="$2" before now out was_on is_on
    declare -f _routes_app_json >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    _routes_preflight || return 1
    now=$(shield_get "$app")
    [[ "$(jq -cS . <<< "$now")" == "$(jq -cS . <<< "$new")" ]] && return 2
    was_on=$([[ "$(jq -r '.waf.mode' <<< "$now")" != off ]] && echo true || echo false)
    is_on=$([[ "$(jq -r '.waf.mode' <<< "$new")" != off ]] && echo true || echo false)
    if [[ "$is_on" == true ]]; then
        _waf_sync "$app" "$new" || return 1
    fi
    before=$(_routes_app_json "$app")
    if shield_empty "$new"; then
        vault_read apps.json | jq --arg a "$app" 'del(.[$a].shield)' | vault_write apps.json
    else
        vault_read apps.json | jq --arg a "$app" --argjson s "$new" '.[$a].shield = $s' | vault_write apps.json
    fi
    ensure_apps_json_api_access
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    if out=$(nginx -t 2>&1); then
        systemctl reload nginx || { error "systemctl reload nginx failed"; return 1; }
        [[ "$was_on" == true && "$is_on" == false ]] && _waf_sync "$app" "$new"
        return 0
    fi
    error "nginx refused the configuration — nothing changed"
    printf '%s\n' "$out" | grep -E 'emerg|error' | head -5 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
    app_save "$app" "$before" || true
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    nginx -t >/dev/null 2>&1 || warn "nginx -t still fails after putting the vhost back — run: nginx -t"
    _waf_sync "$app" "$now" >/dev/null 2>&1 || true
    return 1
}

# _shield_apply, with what the three outcomes mean for a command.
_shield_save() {   # <app> <new settings json> <log line> → 0 saved, 2 nothing to change; exits on refusal
    local rc=0
    _shield_apply "$1" "$2" || rc=$?
    case $rc in
        0) log_action "SHIELD: ${1} ${3}"; return 0 ;;
        2) return 2 ;;
        *) exit 1 ;;
    esac
}

_shield_need_app() {   # <app>
    _shield_app_ok "${1:-}" && app_exists "$1" || { error "App '${1:-}' not found"; exit 1; }
}
_shield_is_json() { [[ " $* " == *" --json "* ]]; }

# ── Reading the WAF's events ─────────────────────────────────────
_waf_events_file() { echo "${WAF_LOG_DIR}/${1}.jsonl"; }

# Counts by action since <seconds> ago, as JSON.
_waf_counts_json() {   # <app> <seconds>
    local f; f=$(_waf_events_file "$1")
    [[ -s "$f" ]] || { echo '{"blocked":0,"would_block":0,"flagged":0}'; return 0; }
    tail -n 20000 "$f" 2>/dev/null | jq -c -s --argjson since "$(( $(date +%s) - ${2:-86400} ))" '
        [ .[] | select((.time | fromdateiso8601? // 0) >= $since) ] as $e
        | { blocked: ([$e[] | select(.action == "blocked")] | length),
            would_block: ([$e[] | select(.action == "would-block")] | length),
            flagged: ([$e[] | select(.action == "flagged")] | length) }' 2>/dev/null \
        || echo '{"blocked":0,"would_block":0,"flagged":0}'
}

_shield_range_seconds() {   # <1h|24h|7d|30d>
    case "${1:-24h}" in
        *h) [[ "${1%h}" =~ ^[0-9]{1,3}$ ]] && echo $(( ${1%h} * 3600 )) || return 1 ;;
        *d) [[ "${1%d}" =~ ^[0-9]{1,2}$ ]] && echo $(( ${1%d} * 86400 )) || return 1 ;;
        *) return 1 ;;
    esac
}

# ── Status ───────────────────────────────────────────────────────
shield_status_json() {   # <app>
    local app="$1" s counts
    s=$(shield_get "$app")
    counts=$(_waf_counts_json "$app" 86400)
    jq -n --arg app "$app" --arg domain "$(app_get "$app" domain)" --argjson s "$s" --argjson counts "$counts" \
        --argjson installed "$(waf_installed && echo true || echo false)" \
        --argjson running "$(waf_installed && waf_running && echo true || echo false)" \
        --arg failure "$(waf_failure_mode)" --arg agent "$(_shield_agent_prefix "$app")" \
        --argjson rmax "$SHIELD_RATE_MAX" --argjson imax "$SHIELD_IP_MAX" --argjson bmax "$SHIELD_BLOCK_MAX" \
        --argjson umax "$SHIELD_BOTS_MAX" --argjson kmax "$SHIELD_SKIP_MAX" --argjson emax "$SHIELD_EXCL_MAX" '
        { app: $app, domain: $domain,
          active: (($s.rate | length) + ($s.ip | length) + ($s.block | length) + ($s.bots.lists | length) + ($s.bots.custom | length) > 0
                   or ($s.waf.mode != "off" and $installed)),
          rate: $s.rate, ip: $s.ip, block: $s.block, bots: $s.bots,
          waf: ($s.waf + { installed: $installed, running: $running, failure: $failure, last_24h: $counts,
                           always_skipped: (["/.well-known/acme-challenge/"] + (if $agent != "" then ["/" + $agent + "/"] else [] end)) }),
          bot_lists: ["ai", "seo", "scanners", "empty"],
          limits: { rate: $rmax, ip: $imax, block: $bmax, bots: $umax, skip: $kmax, exclusions: $emax } }'
}

_shield_status() {   # <app>
    local app="$1" j mode
    j=$(shield_status_json "$app")
    echo -e "\n${BOLD}Shield — ${app}${NC}  ${DIM}$(jq -r '.domain' <<< "$j")${NC}"
    if ! jq -e '.active' <<< "$j" >/dev/null && [[ "$(jq -r '.waf.mode' <<< "$j")" == off ]]; then
        echo -e "  ${DIM}Nothing yet. A sensible start for this app: cipi shield ${app} harden${NC}\n"
        return 0
    fi
    printf "  %-12s %b\n" "Rate limits" "$(jq -r 'if (.rate | length) == 0 then "none" else [.rate[] | "\(.path) \(.rate)\(if (.method // "ANY") != "ANY" then " " + .method else "" end)"] | join(" · ") end' <<< "$j")"
    printf "  %-12s %b\n" "IP rules" "$(jq -r 'if (.ip | length) == 0 then "none" else [.ip[] | if .type == "allow" then "\(.path) only \(.ips | length) address(es)" else "\(.ips | length) address(es) refused on \(.path)" end] | join(" · ") end' <<< "$j")"
    printf "  %-12s %b\n" "Blocked" "$(jq -r 'if (.block | length) == 0 then "none" else .block | join(" ") end' <<< "$j")"
    printf "  %-12s %b\n" "Bots" "$(jq -r '(.bots.lists + .bots.custom) | if length == 0 then "none" else join(" ") end' <<< "$j")"
    mode=$(jq -r '.waf.mode' <<< "$j")
    case "$mode" in
        off) printf "  %-12s %b\n" "WAF" "off" ;;
        *)
            if jq -e '.waf.installed | not' <<< "$j" >/dev/null; then
                printf "  %-12s %b\n" "WAF" "${YELLOW}${mode}, but the engine is not installed${NC} — cipi waf install"
            else
                printf "  %-12s %b\n" "WAF" "$([[ "$mode" == block ]] && echo "${GREEN}blocking${NC}" || echo "${YELLOW}detecting only${NC}") · paranoia $(jq -r '.waf.paranoia' <<< "$j") · threshold $(jq -r '.waf.threshold' <<< "$j")$(jq -r 'if .waf.preset != "" then " · " + .waf.preset + " exclusions" else "" end' <<< "$j")$(jq -e '.waf.running' <<< "$j" >/dev/null || echo " · ${RED}daemon not running${NC}")"
                printf "  %-12s %b\n" "" "${DIM}last 24h: $(jq -r '.waf.last_24h | "\(.blocked) blocked, \(.would_block) would be blocked, \(.flagged) flagged"' <<< "$j") — cipi shield ${app} waf events${NC}"
            fi ;;
    esac
    echo ""
}

_shield_list_json() {
    local a out="[]"
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        out=$(jq -c --argjson s "$(shield_status_json "$a" | jq -c '{app, domain, active, rate: (.rate | length), ip: (.ip | length), block: (.block | length), bots: ((.bots.lists | length) + (.bots.custom | length)), waf: .waf.mode, last_24h: .waf.last_24h}')" '. + [$s]' <<< "$out")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    jq -n --argjson apps "$out" --argjson installed "$(waf_installed && echo true || echo false)" \
        --argjson running "$(waf_installed && waf_running && echo true || echo false)" --arg failure "$(waf_failure_mode)" \
        '{ waf: { installed: $installed, running: $running, failure: $failure }, apps: $apps }'
}

_shield_list() {
    local j; j=$(_shield_list_json)
    echo -e "\n${BOLD}Shield${NC}  ${DIM}WAF engine: $(jq -r 'if .waf.installed then (if .waf.running then "running" else "installed, not running" end) else "not installed (cipi waf install)" end' <<< "$j")${NC}"
    printf "  ${BOLD}%-16s %-6s %-5s %-7s %-5s %-8s %s${NC}\n" "APP" "RATE" "IP" "BLOCKED" "BOTS" "WAF" "LAST 24H"
    jq -r '.apps[] | [.app, .rate, .ip, .block, .bots, .waf, (if .waf == "off" then "-" else "\(.last_24h.blocked) blocked" end)] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r a r i b u w l; do printf "  %-16s %-6s %-5s %-7s %-5s %-8s %s\n" "$a" "$r" "$i" "$b" "$u" "$w" "$l"; done
    echo ""
}

# ── cipi shield <app> rate ───────────────────────────────────────
_shield_rate_cmd() {
    local app="$1"; shift
    local action="${1:-list}" s new path rate method burst args=() a
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_method ARG_burst ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then jq -c --arg a "$app" --argjson max "$SHIELD_RATE_MAX" '{app: $a, rate: .rate, max: $max}' <<< "$s"; return 0; fi
            if jq -e '.rate | length == 0' <<< "$s" >/dev/null; then
                echo -e "  No rate limit on '${app}'. ${DIM}cipi shield ${app} rate add /login 10r/m --method=POST${NC}"
            else
                jq -r '.rate[] | "  \(.path)  \(.rate)  \(.method // "ANY")  burst \(.burst // 5)"' <<< "$s"
            fi
            return 0 ;;
        add|set)
            path=$(shield_path_normalize "${args[0]:-}") || { error "Which path? cipi shield ${app} rate add /login 10r/m  (a path, or /api/* for everything under it)"; exit 1; }
            rate="${args[1]:-}"
            shield_rate_valid "$rate" || { error "The rate is requests per second or per minute from one address: 10r/m, 5r/s"; exit 1; }
            method="${ARG_method:-ANY}"; method="${method^^}"
            [[ "$method" =~ ^(ANY|GET|POST|PUT|PATCH|DELETE|HEAD)$ ]] || { error "--method is GET, POST, PUT, PATCH, DELETE or HEAD (none: every method)"; exit 1; }
            burst="${ARG_burst:-5}"
            [[ "$burst" =~ ^[0-9]{1,4}$ ]] || { error "--burst is how many requests may arrive at once before the limit applies: 0 to 9999"; exit 1; }
            new=$(jq -c --arg p "$path" --arg r "$rate" --arg m "$method" --argjson b "$burst" \
                '.rate = ([.rate[] | select(.path != $p)] + [{path: $p, rate: $r, method: $m, burst: $b}])' <<< "$s")
            (( $(jq '.rate | length' <<< "$new") <= SHIELD_RATE_MAX )) || { error "Too many rate limits — ${SHIELD_RATE_MAX} at most for an app"; exit 1; }
            _shield_save "$app" "$new" "rate ${path} ${rate} ${method}" || { info "Nothing to change"; return 0; }
            success "'${app}': ${rate} from one address on ${path}$([[ "$method" != ANY ]] && echo " (${method})") — more than that gets a 429" ;;
        remove|rm|delete)
            if [[ "${ARG_all:-}" == true ]]; then
                new=$(jq -c '.rate = []' <<< "$s")
            else
                path=$(shield_path_normalize "${args[0]:-}") || { error "Which path? cipi shield ${app} rate remove /login  (or --all)"; exit 1; }
                new=$(jq -c --arg p "$path" '.rate = [.rate[] | select(.path != $p)]' <<< "$s")
            fi
            _shield_save "$app" "$new" "rate removed ${path:-all}" || { info "No such rate limit on '${app}'"; return 0; }
            success "Rate limit removed from '${app}'" ;;
        *) error "Use: cipi shield ${app} rate [add <path> <rate> [--method=POST] [--burst=N] | remove <path>|--all]"; exit 1 ;;
    esac
}

# ── cipi shield <app> ip ─────────────────────────────────────────
_shield_ips_list() {   # <ip|a,b>… → JSON array, or 1
    local out="[]" a v n
    for a in "$@"; do
        while IFS= read -r v; do
            [[ -n "$v" ]] || continue
            n=$(shield_ip_normalize "$v") || { error "Not an address or a network: ${v}  (203.0.113.7, 203.0.113.0/24, 2001:db8::/32)"; return 1; }
            out=$(jq -c --arg v "$n" 'if index($v) then . else . + [$v] end' <<< "$out")
        done < <(tr ',' '\n' <<< "$a")
    done
    (( $(jq 'length' <<< "$out") <= SHIELD_IPS_MAX )) || { error "Too many addresses in one rule — ${SHIELD_IPS_MAX} at most; a network covers many"; return 1; }
    echo "$out"
}

_shield_ip_cmd() {
    local app="$1"; shift
    local action="${1:-list}" s new path ips except="[]" e args=() a
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_except ARG_path ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then jq -c --arg a "$app" --argjson max "$SHIELD_IP_MAX" '{app: $a, ip: .ip, max: $max}' <<< "$s"; return 0; fi
            if jq -e '.ip | length == 0' <<< "$s" >/dev/null; then
                echo -e "  No IP rule on '${app}'. ${DIM}cipi shield ${app} ip allow '/wp-admin/*' 203.0.113.7 --except=/wp-admin/admin-ajax.php${NC}"
            else
                jq -r '.ip[] | if .type == "allow" then "  \(.path)  only: \(.ips | join(" "))\(if ((.except // []) | length) > 0 then "  (open to all: " + (.except | join(" ")) + ")" else "" end)" else "  \(.path)  refused: \(.ips | join(" "))" end' <<< "$s"
            fi
            return 0 ;;
        allow)
            path=$(shield_path_normalize "${args[0]:-}") || { error "Which path? cipi shield ${app} ip allow '/wp-admin/*' 203.0.113.7"; exit 1; }
            (( ${#args[@]} >= 2 )) || { error "Which addresses may reach ${path}? cipi shield ${app} ip allow '${path}' 203.0.113.7 198.51.100.0/24"; exit 1; }
            ips=$(_shield_ips_list "${args[@]:1}") || exit 1
            if [[ -n "${ARG_except:-}" ]]; then
                while IFS= read -r e; do
                    [[ -n "$e" ]] || continue
                    e=$(shield_path_normalize "$e") || { error "--except takes paths: --except=/wp-admin/admin-ajax.php"; exit 1; }
                    except=$(jq -c --arg e "$e" '. + [$e] | unique' <<< "$except")
                done < <(tr ',' '\n' <<< "$ARG_except")
            fi
            new=$(jq -c --arg p "$path" --argjson ips "$ips" --argjson ex "$except" \
                '.ip = ([.ip[] | select((.type == "allow" and .path == $p) | not)] + [{type: "allow", path: $p, ips: $ips, except: $ex}])' <<< "$s")
            (( $(jq '.ip | length' <<< "$new") <= SHIELD_IP_MAX )) || { error "Too many IP rules — ${SHIELD_IP_MAX} at most for an app"; exit 1; }
            _shield_save "$app" "$new" "ip allow ${path} $(jq -r 'join(",")' <<< "$ips")" || { info "Nothing to change"; return 0; }
            success "'${app}': ${path} answers only $(jq -r 'join(", ")' <<< "$ips") — everyone else gets a 403"
            [[ "$path" == "/*" ]] && warn "That is the whole app. Certificates keep renewing; a Git webhook comes from your provider's addresses, which are not in the list  ${DIM}(--except=/cipi/*)${NC}"
            return 0 ;;
        deny)
            (( ${#args[@]} >= 1 )) || { error "Which addresses? cipi shield ${app} ip deny 198.51.100.0/24  (--path=/api/* for a part of the app)"; exit 1; }
            path=$(shield_path_normalize "${ARG_path:-/*}") || { error "--path takes a path: --path=/api/*"; exit 1; }
            ips=$(_shield_ips_list "${args[@]}") || exit 1
            new=$(jq -c --arg p "$path" --argjson ips "$ips" '
                ([.ip[] | select(.type == "deny" and .path == $p) | .ips[]]) as $old
                | .ip = ([.ip[] | select((.type == "deny" and .path == $p) | not)] + [{type: "deny", path: $p, ips: ($old + ($ips - $old))}])' <<< "$s")
            (( $(jq '.ip | length' <<< "$new") <= SHIELD_IP_MAX )) || { error "Too many IP rules — ${SHIELD_IP_MAX} at most for an app"; exit 1; }
            (( $(jq '[.ip[] | .ips | length] | max // 0' <<< "$new") <= SHIELD_IPS_MAX )) || { error "Too many addresses in one rule — ${SHIELD_IPS_MAX} at most; a network covers many"; exit 1; }
            _shield_save "$app" "$new" "ip deny ${path} $(jq -r 'join(",")' <<< "$ips")" || { info "Already refused"; return 0; }
            success "'${app}' refuses $(jq -r 'join(", ")' <<< "$ips")$([[ "$path" != "/*" ]] && echo " on ${path}")"
            echo -e "  ${DIM}For the whole server, and for a while only: cipi ban <ip>${NC}" ;;
        remove|rm|delete)
            if [[ "${ARG_all:-}" == true ]]; then
                new=$(jq -c '.ip = []' <<< "$s")
            else
                (( ${#args[@]} >= 1 )) || { error "Which rule? cipi shield ${app} ip remove '/wp-admin/*'  — or an address: ip remove 198.51.100.0/24  — or --all"; exit 1; }
                if path=$(shield_path_normalize "${args[0]}"); then
                    new=$(jq -c --arg p "$path" '.ip = [.ip[] | select(.path != $p)]' <<< "$s")
                else
                    ips=$(_shield_ips_list "${args[@]}") || exit 1
                    new=$(jq -c --argjson ips "$ips" '.ip = [.ip[] | .ips -= $ips | select((.ips | length) > 0)]' <<< "$s")
                fi
            fi
            _shield_save "$app" "$new" "ip rule removed" || { info "No such IP rule on '${app}'"; return 0; }
            success "IP rule removed from '${app}'" ;;
        *) error "Use: cipi shield ${app} ip [allow <path> <ip|cidr>… [--except=<path>,…] | deny <ip|cidr>… [--path=] | remove <path|ip>|--all]"; exit 1 ;;
    esac
}

# ── cipi shield <app> block ──────────────────────────────────────
_shield_block_cmd() {
    local app="$1"; shift
    local action="${1:-list}" s new paths="[]" p a args=()
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    for a in "${args[@]}"; do
        p=$(shield_path_normalize "$a") || { error "Not a path: ${a}  (/xmlrpc.php, or /private/* for everything under it)"; exit 1; }
        [[ "$p" == "/*" ]] && { error "/* is the whole app: cipi app suspend ${app} does that, with a page of its own"; exit 1; }
        paths=$(jq -c --arg p "$p" '. + [$p] | unique' <<< "$paths")
    done
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then jq -c --arg a "$app" --argjson max "$SHIELD_BLOCK_MAX" '{app: $a, block: .block, max: $max}' <<< "$s"; return 0; fi
            jq -r 'if (.block | length) == 0 then "  No path is blocked." else .block[] | "  " + . end' <<< "$s"
            return 0 ;;
        add)
            (( ${#args[@]} >= 1 )) || { error "Which path? cipi shield ${app} block add /xmlrpc.php"; exit 1; }
            new=$(jq -c --argjson p "$paths" '.block = (.block + ($p - .block))' <<< "$s")
            (( $(jq '.block | length' <<< "$new") <= SHIELD_BLOCK_MAX )) || { error "Too many blocked paths — ${SHIELD_BLOCK_MAX} at most; a * covers what is under a folder"; exit 1; }
            _shield_save "$app" "$new" "block $(jq -r 'join(",")' <<< "$paths")" || { info "Already blocked"; return 0; }
            success "'${app}' answers 403 on: $(jq -r 'join(" ")' <<< "$paths")" ;;
        remove|rm|delete)
            if [[ "${ARG_all:-}" == true ]]; then new=$(jq -c '.block = []' <<< "$s")
            else
                (( ${#args[@]} >= 1 )) || { error "Which path? cipi shield ${app} block remove /xmlrpc.php  (or --all)"; exit 1; }
                new=$(jq -c --argjson p "$paths" '.block -= $p' <<< "$s")
            fi
            _shield_save "$app" "$new" "block removed" || { info "Not blocked on '${app}'"; return 0; }
            success "No longer blocked on '${app}'" ;;
        *) error "Use: cipi shield ${app} block [add|remove <path>… | remove --all]"; exit 1 ;;
    esac
}

# ── cipi shield <app> bots ───────────────────────────────────────
_shield_bots_cmd() {
    local app="$1"; shift
    local action="${1:-list}" s new a b args=() lists="[]" custom="[]"
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then
                jq -c --arg a "$app" --argjson max "$SHIELD_BOTS_MAX" '{app: $a, lists: .bots.lists, custom: .bots.custom, known: ["ai", "seo", "scanners", "empty"], max: $max}' <<< "$s"; return 0
            fi
            echo -e "  Refused on '${app}': $(jq -r '(.bots.lists + .bots.custom) | if length == 0 then "none" else join(" ") end' <<< "$s")"
            echo -e "  ${DIM}Lists: ai (AI crawlers) · seo (SEO crawlers) · scanners (sqlmap, nikto, wpscan…) · empty (no User-Agent at all)${NC}"
            return 0 ;;
        block|allow)
            (( ${#args[@]} >= 1 )) || { error "Which list? cipi shield ${app} bots ${action} ai seo scanners empty"; exit 1; }
            for a in "${args[@]}"; do
                while IFS= read -r b; do
                    [[ -n "$b" ]] || continue
                    _shield_bots_known "$b" || { error "No list named '${b}' — ai, seo, scanners, empty. One user agent of your own: cipi shield ${app} bots add '${b}'"; exit 1; }
                    lists=$(jq -c --arg b "$b" '. + [$b] | unique' <<< "$lists")
                done < <(tr ',' '\n' <<< "$a")
            done
            if [[ "$action" == block ]]; then new=$(jq -c --argjson l "$lists" '.bots.lists = (.bots.lists + ($l - .bots.lists))' <<< "$s")
            else new=$(jq -c --argjson l "$lists" '.bots.lists -= $l' <<< "$s"); fi
            _shield_save "$app" "$new" "bots ${action} $(jq -r 'join(",")' <<< "$lists")" || { info "Nothing to change"; return 0; }
            [[ "$action" == block ]] && success "'${app}' refuses: $(jq -r 'join(" ")' <<< "$lists")" || success "'${app}' answers again: $(jq -r 'join(" ")' <<< "$lists")" ;;
        add|remove|rm)
            if [[ "$action" != add && "${ARG_all:-}" == true ]]; then
                new=$(jq -c '.bots = {lists: [], custom: []}' <<< "$s")
            else
                (( ${#args[@]} >= 1 )) || { error "Which user agent? cipi shield ${app} bots ${action} 'BadBot'"; exit 1; }
                for a in "${args[@]}"; do
                    b=$(shield_bot_normalize "$a") || { error "A user agent to refuse is a word or a short name (letters, digits, space . _ / + : -): '${a}'"; exit 1; }
                    custom=$(jq -c --arg b "$b" '. + [$b] | unique' <<< "$custom")
                done
                if [[ "$action" == add ]]; then new=$(jq -c --argjson c "$custom" '.bots.custom = (.bots.custom + ($c - .bots.custom))' <<< "$s")
                else new=$(jq -c --argjson c "$custom" '.bots.custom -= $c' <<< "$s"); fi
            fi
            (( $(jq '.bots.custom | length' <<< "$new") <= SHIELD_BOTS_MAX )) || { error "Too many user agents — ${SHIELD_BOTS_MAX} at most"; exit 1; }
            _shield_save "$app" "$new" "bots ${action} $(jq -r 'join(",")' <<< "$custom")" || { info "Nothing to change"; return 0; }
            success "User agents refused on '${app}': $(jq -r '(.bots.lists + .bots.custom) | if length == 0 then "none" else join(" ") end' <<< "$new")" ;;
        *) error "Use: cipi shield ${app} bots [block|allow <ai|seo|scanners|empty>… | add|remove <user agent>… | remove --all]"; exit 1 ;;
    esac
}

# ── cipi shield <app> waf ────────────────────────────────────────
_waf_need_engine() {
    waf_installed && return 0
    error "The WAF engine is not on this server yet"
    echo -e "  It is built here from Cipi's own source, with the Go toolchain Cipi installs: ${BOLD}cipi waf install${NC}" >&2
    exit 1
}

# --paranoia= --threshold= --preset= --body-limit= --upload-limit= --oversize= on top of <settings json>.
_waf_options() {   # <app> <settings json> → new settings json, or exits
    local app="$1" s="$2" v
    if [[ -n "${ARG_paranoia:-}" ]]; then
        [[ "$ARG_paranoia" =~ ^[1-4]$ ]] || { error "--paranoia is 1 to 4: 1 is the rules with almost no false positives, each level adds stricter ones"; exit 1; }
        s=$(jq -c --argjson v "$ARG_paranoia" '.waf.paranoia = $v' <<< "$s")
    fi
    if [[ -n "${ARG_threshold:-}" ]]; then
        [[ "$ARG_threshold" =~ ^[1-9][0-9]{0,2}$ ]] || { error "--threshold is the score that blocks a request: 5 is one critical finding, 1 to 999"; exit 1; }
        s=$(jq -c --argjson v "$ARG_threshold" '.waf.threshold = $v' <<< "$s")
    fi
    if [[ -n "${ARG_preset:-}" ]]; then
        case "$ARG_preset" in
            wordpress) s=$(jq -c '.waf.preset = "wordpress"' <<< "$s") ;;
            none|"") s=$(jq -c '.waf.preset = ""' <<< "$s") ;;
            *) error "--preset is wordpress (the Core Rule Set's exclusions for it), or none"; exit 1 ;;
        esac
    fi
    if [[ -n "${ARG_body_limit:-}" ]]; then
        v=$(_shield_bytes "$ARG_body_limit") && (( v >= 8192 && v <= 16777216 )) || { error "--body-limit is how much of a form or a JSON body is read: 8k to 16m (128k by default)"; exit 1; }
        s=$(jq -c --argjson v "$v" '.waf.body_limit = $v' <<< "$s")
    fi
    if [[ -n "${ARG_upload_limit:-}" ]]; then
        v=$(_shield_bytes "$ARG_upload_limit") && (( v <= 1073741824 )) || { error "--upload-limit is how large an upload is read (its fields and file names, not the files): up to 1g (32m by default)"; exit 1; }
        s=$(jq -c --argjson v "$v" '.waf.upload_limit = $v' <<< "$s")
    fi
    (( $(jq '.waf.upload_limit' <<< "$s") >= $(jq '.waf.body_limit' <<< "$s") )) || { error "--upload-limit cannot be below --body-limit"; exit 1; }
    if [[ -n "${ARG_oversize:-}" ]]; then
        [[ "$ARG_oversize" == pass || "$ARG_oversize" == block ]] || { error "--oversize is what happens to a body larger than what is read: pass (by default) or block"; exit 1; }
        s=$(jq -c --arg v "$ARG_oversize" '.waf.oversize = $v' <<< "$s")
    fi
    echo "$s"
}

_waf_events_cmd() {   # <app> [--limit=] [--action=] [--path=] [--json]
    local app="$1" f limit action path; shift
    unset ARG_limit ARG_action ARG_path 2>/dev/null || true
    parse_args "$@"
    # --path=/admin/*: only the events of the addresses that start so.
    path="${ARG_path:-}"; path="${path%\*}"
    [[ -z "$path" || "$path" =~ ^/[A-Za-z0-9._~%/?\&=+:@,!-]{0,500}$ ]] || { error "--path is the start of an address: /admin/"; exit 1; }
    limit="${ARG_limit:-30}"; [[ "$limit" =~ ^[0-9]{1,4}$ ]] && (( limit >= 1 && limit <= 1000 )) || { error "--limit is 1 to 1000"; exit 1; }
    action="${ARG_action:-}"
    [[ -z "$action" || "$action" == blocked || "$action" == would-block || "$action" == flagged ]] || { error "--action is blocked, would-block or flagged"; exit 1; }
    f=$(_waf_events_file "$app")
    local events='[]'
    [[ -s "$f" ]] && events=$(tail -n 20000 "$f" 2>/dev/null | jq -c -s --arg act "$action" --arg p "$path" --argjson n "$limit" '[ .[] | select(($act == "" or .action == $act) and ($p == "" or ((.uri // "") | startswith($p)))) ] | reverse | .[:$n]' 2>/dev/null || echo '[]')
    if _shield_is_json "$@"; then jq -n --arg a "$app" --argjson e "$events" '{app: $a, events: $e}'; return 0; fi
    if [[ "$(jq 'length' <<< "$events")" -eq 0 ]]; then echo -e "  No events for '${app}'$([[ -n "$action" ]] && echo " (${action})")."; return 0; fi
    jq -r '.[] | "  \(.time)  \(.action)  \(.ip)  \(.method) \(.uri[:70])\n      \([.rules[] | "\(.id) \(.msg)"] | join("\n      "))"' <<< "$events"
    echo -e "\n  ${DIM}A rule that fires on what is not an attack: cipi shield ${app} waf exclude add <rule> --path=<path>${NC}"
}

_waf_top_cmd() {   # <app> [--range=24h] [--json]
    local app="$1" f secs out; shift
    unset ARG_range 2>/dev/null || true
    parse_args "$@"
    secs=$(_shield_range_seconds "${ARG_range:-24h}") || { error "--range is hours or days: 1h, 24h, 7d, 30d"; exit 1; }
    f=$(_waf_events_file "$app")
    out='{"total":0,"blocked":0,"would_block":0,"flagged":0,"rules":[],"ips":[],"paths":[],"hours":[]}'
    [[ -s "$f" ]] && out=$(tail -n 50000 "$f" 2>/dev/null | jq -c -s --argjson since "$(( $(date +%s) - secs ))" '
        [ .[] | select((.time | fromdateiso8601? // 0) >= $since) ] as $e
        | { total: ($e | length),
            blocked: ([$e[] | select(.action == "blocked")] | length),
            would_block: ([$e[] | select(.action == "would-block")] | length),
            flagged: ([$e[] | select(.action == "flagged")] | length),
            rules: ([$e[] | .rules[] | {id, msg}] | group_by(.id) | map({id: .[0].id, msg: .[0].msg, count: length}) | sort_by(-.count) | .[:10]),
            ips: ([$e[] | .ip] | group_by(.) | map({ip: .[0], count: length}) | sort_by(-.count) | .[:10]),
            paths: ([$e[] | (.uri | split("?")[0])] | group_by(.) | map({path: .[0], count: length}) | sort_by(-.count) | .[:10]),
            hours: ([$e[] | {h: (.time[:13] + ":00:00Z"), a: .action}] | group_by(.h) | map({hour: .[0].h, blocked: ([.[] | select(.a == "blocked")] | length), other: ([.[] | select(.a != "blocked")] | length)})) }' 2>/dev/null || echo "$out")
    if _shield_is_json "$@"; then jq -n --arg a "$app" --arg r "${ARG_range:-24h}" --argjson o "$out" '{app: $a, range: $r} + $o'; return 0; fi
    echo -e "\n${BOLD}WAF — ${app}, last ${ARG_range:-24h}${NC}  $(jq -r '"\(.blocked) blocked · \(.would_block) would be blocked · \(.flagged) flagged"' <<< "$out")"
    echo -e "  ${BOLD}Rules${NC}";     jq -r '.rules[] | "    \(.count)×  \(.id)  \(.msg)"' <<< "$out"
    echo -e "  ${BOLD}Addresses${NC}"; jq -r '.ips[] | "    \(.count)×  \(.ip)"' <<< "$out"
    echo -e "  ${BOLD}Paths${NC}";     jq -r '.paths[] | "    \(.count)×  \(.path)"' <<< "$out"
    echo ""
}

# Ask the engine about a request without sending it to the app.
_waf_test_cmd() {   # <app> <path?query> [--method=] [--data=] [--type=] [--ip=] [--agent=] [--json]
    local app="$1" target="${2:-}" out; shift; shift || true
    unset ARG_method ARG_data ARG_type ARG_ip ARG_agent 2>/dev/null || true
    parse_args "$@"
    _waf_need_engine
    [[ "$target" == /* ]] || { error "Which request? cipi shield ${app} waf test \"/?id=1' OR '1'='1\"  [--method=POST --data='a=b']"; exit 1; }
    [[ "$(shield_waf_mode "$app")" != off ]] || { error "The WAF is off for '${app}': cipi shield ${app} waf detect"; exit 1; }
    waf_running || { error "cipi-waf is not running: cipi waf restart"; exit 1; }
    # As a browser would send it: a space, a quote or an accent in what was
    # typed becomes %XX; what is already encoded stays as it is.
    target=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe="/?&=:%+,;@!$()*~-._[]"))' "$target" 2>/dev/null) \
        || { error "Could not read that request"; exit 1; }
    local method="${ARG_method:-GET}" curl_args=()
    [[ "${method^^}" =~ ^(GET|POST|PUT|PATCH|DELETE|HEAD)$ ]] || { error "--method is GET, POST, PUT, PATCH or DELETE"; exit 1; }
    [[ -n "${ARG_data:-}" ]] && curl_args+=(--data-binary "$ARG_data" -H "Content-Type: ${ARG_type:-application/x-www-form-urlencoded}")
    out=$(command curl -s --max-time 20 --unix-socket "$WAF_SOCKET" -X "${method^^}" --path-as-is -g \
        -H "X-Cipi-Waf-App: ${app}" -H "X-Cipi-Waf-Explain: 1" -H "X-Cipi-Waf-Client: ${ARG_ip:-203.0.113.1}" -H "X-Cipi-Waf-Scheme: https" \
        -H "Host: $(app_get "$app" domain)" -A "${ARG_agent:-Mozilla/5.0 (cipi shield test)}" "${curl_args[@]}" "http://localhost${target}" 2>/dev/null) \
        && jq -e '.mode' <<< "$out" >/dev/null 2>&1 || { error "The engine did not answer — cipi waf status"; exit 1; }
    if _shield_is_json "$@"; then echo "$out"; return 0; fi
    if jq -e '.would_block' <<< "$out" >/dev/null; then
        if jq -e '.blocked' <<< "$out" >/dev/null; then echo -e "  ${RED}Blocked${NC}  score $(jq -r '.score' <<< "$out") (threshold $(jq -r '.threshold' <<< "$out"))"
        else echo -e "  ${YELLOW}Would be blocked${NC} — the WAF of '${app}' only detects  score $(jq -r '.score' <<< "$out") (threshold $(jq -r '.threshold' <<< "$out"))"; fi
    else
        echo -e "  ${GREEN}Passes${NC}$(jq -r 'if (.rules | length) > 0 then "  — flagged, below the threshold" else "" end' <<< "$out")"
    fi
    jq -r '.rules[] | "    \(.id)  \(.msg)\(if (.data // "") != "" then "\n           " + .data else "" end)"' <<< "$out"
    jq -e '.oversized' <<< "$out" >/dev/null && echo -e "  ${DIM}The body is larger than what the WAF reads.${NC}"
    echo -e "  ${DIM}$(jq -r '.ms' <<< "$out") ms${NC}"
}

_waf_exclude_cmd() {   # <app> [add|remove <rule> [--path=] [--param=] | remove --all]
    local app="$1"; shift
    local action="${1:-list}" s new rule path="" param="" a args=()
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_path ARG_param ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then jq -c --arg a "$app" --argjson max "$SHIELD_EXCL_MAX" '{app: $a, exclusions: .waf.exclusions, preset: .waf.preset, max: $max}' <<< "$s"; return 0; fi
            jq -r 'if (.waf.exclusions | length) == 0 then "  No exclusion of its own." else .waf.exclusions[] | "  rule \(.rule)\(if (.path // "") != "" then "  under \(.path)" else "  everywhere" end)\(if (.param // "") != "" then "  for the parameter \(.param)" else "" end)" end' <<< "$s"
            jq -e '.waf.preset == "wordpress"' <<< "$s" >/dev/null && echo -e "  ${DIM}Plus the Core Rule Set's exclusions for WordPress (--preset=wordpress).${NC}"
            return 0 ;;
        add|remove|rm)
            if [[ "$action" != add && "${ARG_all:-}" == true ]]; then
                new=$(jq -c '.waf.exclusions = []' <<< "$s")
            else
                rule="${args[0]:-}"
                [[ "$rule" =~ ^[1-9][0-9]{2,6}$ ]] || { error "Which rule? Its number is in the events: cipi shield ${app} waf exclude ${action} 942100 [--path=/admin/*] [--param=content]"; exit 1; }
                if [[ -n "${ARG_path:-}" ]]; then path=$(shield_path_normalize "$ARG_path") || { error "--path takes a path: --path=/admin/*"; exit 1; }; fi
                if [[ -n "${ARG_param:-}" ]]; then
                    param="$ARG_param"
                    [[ "$param" =~ ^[][A-Za-z0-9_.-]{1,64}$ ]] || { error "--param is the name of a field: letters, digits, _ . - [ ]"; exit 1; }
                fi
                local ex; ex=$(jq -nc --argjson r "$rule" --arg p "$path" --arg q "$param" '{rule: $r} + (if $p != "" then {path: $p} else {} end) + (if $q != "" then {param: $q} else {} end)')
                if [[ "$action" == add ]]; then new=$(jq -c --argjson e "$ex" '.waf.exclusions = (.waf.exclusions - [$e] + [$e])' <<< "$s")
                else new=$(jq -c --argjson e "$ex" '.waf.exclusions -= [$e]' <<< "$s"); fi
            fi
            (( $(jq '.waf.exclusions | length' <<< "$new") <= SHIELD_EXCL_MAX )) || { error "Too many exclusions — ${SHIELD_EXCL_MAX} at most"; exit 1; }
            _shield_save "$app" "$new" "waf exclude ${action} ${rule:-all}" || { info "Nothing to change"; return 0; }
            if [[ "$action" == add ]]; then
                success "Rule ${rule} no longer applies on '${app}'$([[ -n "$path" ]] && echo " under ${path}")$([[ -n "$param" ]] && echo " to the parameter ${param}")"
            else success "Exclusion removed from '${app}'"; fi ;;
        *) error "Use: cipi shield ${app} waf exclude [add|remove <rule> [--path=] [--param=] | remove --all]"; exit 1 ;;
    esac
}

_waf_skip_cmd() {   # <app> [add|remove <path>… | remove --all]
    local app="$1"; shift
    local action="${1:-list}" s new paths="[]" p a args=()
    [[ "$action" == --* ]] && action=list || { shift || true; }
    unset ARG_all 2>/dev/null || true
    parse_args "$@"
    for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
    s=$(shield_get "$app")
    for a in "${args[@]}"; do
        p=$(shield_path_normalize "$a") || { error "Not a path: ${a}"; exit 1; }
        [[ "$p" == "/*" ]] && { error "/* is the whole app: cipi shield ${app} waf off"; exit 1; }
        paths=$(jq -c --arg p "$p" '. + [$p] | unique' <<< "$paths")
    done
    case "$action" in
        list|ls|show)
            if _shield_is_json "$@"; then jq -c --arg a "$app" --argjson max "$SHIELD_SKIP_MAX" '{app: $a, skip: .waf.skip, max: $max}' <<< "$s"; return 0; fi
            jq -r 'if (.waf.skip | length) == 0 then "  No path of its own is skipped." else .waf.skip[] | "  " + . end' <<< "$s"
            echo -e "  ${DIM}Never sent to the WAF: /.well-known/acme-challenge/ and the routes of cipi/agent.${NC}"
            return 0 ;;
        add)
            (( ${#args[@]} >= 1 )) || { error "Which path? cipi shield ${app} waf skip add '/api/webhooks/*'"; exit 1; }
            new=$(jq -c --argjson p "$paths" '.waf.skip = (.waf.skip + ($p - .waf.skip))' <<< "$s") ;;
        remove|rm|delete)
            if [[ "${ARG_all:-}" == true ]]; then new=$(jq -c '.waf.skip = []' <<< "$s")
            else
                (( ${#args[@]} >= 1 )) || { error "Which path? cipi shield ${app} waf skip remove '/api/webhooks/*'  (or --all)"; exit 1; }
                new=$(jq -c --argjson p "$paths" '.waf.skip -= $p' <<< "$s")
            fi ;;
        *) error "Use: cipi shield ${app} waf skip [add|remove <path>… | remove --all]"; exit 1 ;;
    esac
    (( $(jq '.waf.skip | length' <<< "$new") <= SHIELD_SKIP_MAX )) || { error "Too many skipped paths — ${SHIELD_SKIP_MAX} at most"; exit 1; }
    _shield_save "$app" "$new" "waf skip ${action}" || { info "Nothing to change"; return 0; }
    success "Not sent to the WAF on '${app}': $(jq -r '.waf.skip | if length == 0 then "nothing of its own" else join(" ") end' <<< "$new")"
}

_shield_waf_cmd() {
    local app="$1"; shift
    local action="${1:-status}" s new mode
    [[ "$action" == --* ]] && action=status || { shift || true; }
    s=$(shield_get "$app")
    case "$action" in
        status|show)
            if _shield_is_json "$@"; then shield_status_json "$app" | jq -c '{app, waf}'; return 0; fi
            _shield_status "$app" ;;
        on|detect|block|set)
            _waf_need_engine
            unset ARG_mode ARG_paranoia ARG_threshold ARG_preset ARG_body_limit ARG_upload_limit ARG_oversize 2>/dev/null || true
            parse_args "$@"
            mode=$(jq -r '.waf.mode' <<< "$s")
            case "$action" in
                detect|block) mode="$action" ;;
                on) mode="${ARG_mode:-$([[ "$mode" == off ]] && echo detect || echo "$mode")}" ;;
                set) [[ "$mode" != off ]] || { error "The WAF is off for '${app}': cipi shield ${app} waf detect"; exit 1; }
                     mode="${ARG_mode:-$mode}" ;;
            esac
            [[ "$mode" == detect || "$mode" == block ]] || { error "--mode is detect (log what would be blocked) or block"; exit 1; }
            new=$(jq -c --arg m "$mode" '.waf.mode = $m' <<< "$s")
            # The first time on a WordPress app: the Core Rule Set's exclusions for it.
            if [[ "$(jq -r '.waf.mode' <<< "$s")" == off && -z "${ARG_preset:-}" && "$(app_framework "$app")" == wordpress ]]; then
                new=$(jq -c '.waf.preset = "wordpress"' <<< "$new")
            fi
            new=$(_waf_options "$app" "$new") || exit 1
            _shield_save "$app" "$new" "waf ${mode}" || { info "Nothing to change — the WAF of '${app}' is $([[ "$mode" == block ]] && echo blocking || echo "detecting only")"; return 0; }
            if [[ "$mode" == block ]]; then
                success "The WAF of '${app}' blocks: a request the Core Rule Set reads as an attack gets a 403"
            else
                success "The WAF of '${app}' detects: nothing is blocked, what would be is written down"
                echo -e "  ${DIM}Look at it after a few days of real traffic (cipi shield ${app} waf events), exclude what is not an attack, then: cipi shield ${app} waf block${NC}"
            fi
            waf_running || warn "cipi-waf is not running — nginx goes on without it. Start it: cipi waf restart" ;;
        off)
            new=$(jq -c '.waf.mode = "off"' <<< "$s")
            _shield_save "$app" "$new" "waf off" || { info "The WAF of '${app}' is already off"; return 0; }
            success "WAF off for '${app}' — its settings and exclusions are kept" ;;
        events) _waf_events_cmd "$app" "$@" ;;
        top)    _waf_top_cmd "$app" "$@" ;;
        test)   _waf_test_cmd "$app" "$@" ;;
        exclude|exclusions) _waf_exclude_cmd "$app" "$@" ;;
        skip)   _waf_skip_cmd "$app" "$@" ;;
        *) error "Use: cipi shield ${app} waf [on|detect|block|off|set|events|top|test|exclude|skip]"; exit 1 ;;
    esac
}

# ── cipi shield <app> harden ─────────────────────────────────────
# A start that breaks nothing: limits on the forms a robot tries first,
# scanners refused, the WAF detecting only. No address is locked out and no
# request is blocked by the WAF until its owner says so.
_shield_harden_cmd() {
    local app="$1"; shift
    local s new kind did=()
    s=$(shield_get "$app"); new="$s"
    add_rate() {   # <path> <rate> <method>
        jq -e --arg p "$1" '.rate | any(.path == $p)' <<< "$new" >/dev/null && return 0
        new=$(jq -c --arg p "$1" --arg r "$2" --arg m "$3" '.rate += [{path: $p, rate: $r, method: $m, burst: 5}]' <<< "$new")
        did+=("rate limit: ${2} on ${3} ${1}")
    }
    kind=$(app_framework "$app")
    if [[ "$kind" == wordpress ]]; then
        local wp=""
        [[ "$(app_get "$app" docroot)" == web || "$(app_get "$app" docroot)" == public ]] && wp="/wp"
        add_rate "${wp}/wp-login.php" 10r/m POST
        add_rate "${wp}/xmlrpc.php" 5r/m ANY
        add_rate "${wp}/wp-comments-post.php" 10r/m POST
    else
        add_rate /login 10r/m POST
        add_rate /register 10r/m POST
        add_rate /forgot-password 5r/m POST
    fi
    if ! jq -e '.bots.lists | index("scanners")' <<< "$new" >/dev/null; then
        new=$(jq -c '.bots.lists += ["scanners"]' <<< "$new"); did+=("user agents of scanners refused")
    fi
    if waf_installed && [[ "$(jq -r '.waf.mode' <<< "$new")" == off ]]; then
        new=$(jq -c '.waf.mode = "detect"' <<< "$new")
        [[ "$kind" == wordpress ]] && new=$(jq -c '.waf.preset = "wordpress"' <<< "$new")
        did+=("WAF: detecting only$([[ "$kind" == wordpress ]] && echo ", with the exclusions for WordPress" || true)")
    fi
    if _shield_is_json "$@" && [[ " $* " == *" --dry-run "* ]]; then jq -n --arg a "$app" --args '{app: $a, would: $ARGS.positional}' "${did[@]}"; return 0; fi
    if (( ${#did[@]} == 0 )); then
        info "'${app}' already has this start$(waf_installed || echo " — the WAF is the next step: cipi waf install")"
        return 0
    fi
    if [[ " $* " == *" --dry-run "* ]]; then printf '  would add — %s\n' "${did[@]}"; return 0; fi
    _shield_save "$app" "$new" "harden" || true
    success "'${app}' has a start:"
    printf '    %s\n' "${did[@]}"
    waf_installed || echo -e "  ${DIM}Not yet: the WAF. Install its engine once for the server (cipi waf install), then: cipi shield ${app} waf detect${NC}"
    echo -e "  ${DIM}Yours to add, because they lock someone out: an admin area only you reach (cipi shield ${app} ip allow …), paths nobody needs (… block add …).${NC}"
}

# ── cipi shield <app> apply '<json>' ─────────────────────────────
# The whole of it at once, as the panel sends it. A part that is given —
# rate, ip, block, bots, waf — replaces that part; a part that is not stays
# as it is. Every value is checked the way its own command checks it, then
# nginx is given the result once.
_shield_bad() { error "$1"; exit 1; }

_shield_apply_cmd() {
    local app="$1" raw="${2:-}" s new row v p list out
    shift; shift || true
    [[ -n "$raw" && "$raw" != --* ]] || _shield_bad "Use: cipi shield ${app} apply '<json>'  — {\"rate\": […], \"ip\": […], \"block\": […], \"bots\": {…}, \"waf\": {…}}"
    jq -e 'type == "object"' <<< "$raw" >/dev/null 2>&1 || _shield_bad "Not a JSON object"
    v=$(jq -r '(keys - ["rate", "ip", "block", "bots", "waf"]) | join(", ")' <<< "$raw")
    [[ -z "$v" ]] || _shield_bad "Unknown part: ${v}  (rate, ip, block, bots, waf)"
    s=$(shield_get "$app"); new="$s"

    if jq -e 'has("rate")' <<< "$raw" >/dev/null; then
        jq -e '.rate | type == "array" and all(.[]; type == "object")' <<< "$raw" >/dev/null || _shield_bad "rate: a list of {path, rate, method, burst}"
        (( $(jq '.rate | length' <<< "$raw") <= SHIELD_RATE_MAX )) || _shield_bad "rate: ${SHIELD_RATE_MAX} at most"
        list="[]"
        while IFS= read -r row; do
            p=$(shield_path_normalize "$(jq -r '.path // "" | tostring' <<< "$row")") || _shield_bad "rate: not a path: $(jq -r '.path // "" | tostring' <<< "$row")"
            v=$(jq -r '.rate // "" | tostring' <<< "$row"); shield_rate_valid "$v" || _shield_bad "rate: ${p}: requests per second or per minute, as 10r/m or 5r/s"
            jq -e '((.method // "ANY") | tostring | ascii_upcase) as $m | ["ANY", "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"] | index($m)' <<< "$row" >/dev/null || _shield_bad "rate: ${p}: method is GET, POST, PUT, PATCH, DELETE, HEAD or ANY"
            jq -e '(.burst // 5) | type == "number" and . == floor and . >= 0 and . <= 9999' <<< "$row" >/dev/null || _shield_bad "rate: ${p}: burst is 0 to 9999"
            jq -e --arg p "$p" 'any(.[]; .path == $p)' <<< "$list" >/dev/null && _shield_bad "rate: ${p} twice"
            list=$(jq -c --arg p "$p" --arg r "$v" --argjson row "$row" '. + [{path: $p, rate: $r, method: (($row.method // "ANY") | tostring | ascii_upcase), burst: ($row.burst // 5)}]' <<< "$list")
        done < <(jq -c '.rate[]' <<< "$raw")
        new=$(jq -c --argjson v "$list" '.rate = $v' <<< "$new")
    fi

    if jq -e 'has("ip")' <<< "$raw" >/dev/null; then
        jq -e '.ip | type == "array" and all(.[]; type == "object" and ((.ips // null) | type == "array") and all(.ips[]; type == "string") and (((.except // []) | type) == "array"))' <<< "$raw" >/dev/null \
            || _shield_bad "ip: a list of {type: allow|deny, path, ips: […], except: […]}"
        (( $(jq '.ip | length' <<< "$raw") <= SHIELD_IP_MAX )) || _shield_bad "ip: ${SHIELD_IP_MAX} rules at most"
        list="[]"
        while IFS= read -r row; do
            v=$(jq -r '.type // "" | tostring' <<< "$row"); [[ "$v" == allow || "$v" == deny ]] || _shield_bad "ip: type is allow or deny"
            p=$(shield_path_normalize "$(jq -r '.path // "/*" | tostring' <<< "$row")") || _shield_bad "ip: not a path: $(jq -r '.path | tostring' <<< "$row")"
            mapfile -t out < <(jq -r '.ips[]' <<< "$row")
            (( ${#out[@]} >= 1 )) || _shield_bad "ip: ${p}: no address"
            local ips; ips=$(_shield_ips_list "${out[@]}") || exit 1
            local ex="[]" e
            while IFS= read -r e; do
                [[ -n "$e" ]] || continue
                e=$(shield_path_normalize "$e") || _shield_bad "ip: ${p}: except takes paths"
                ex=$(jq -c --arg e "$e" '. + [$e] | unique' <<< "$ex")
            done < <(jq -r '(.except // [])[] | tostring' <<< "$row")
            jq -e --arg t "$v" --arg p "$p" 'any(.[]; .type == $t and .path == $p)' <<< "$list" >/dev/null && _shield_bad "ip: ${v} ${p} twice"
            if [[ "$v" == allow ]]; then list=$(jq -c --arg p "$p" --argjson ips "$ips" --argjson ex "$ex" '. + [{type: "allow", path: $p, ips: $ips, except: $ex}]' <<< "$list")
            else list=$(jq -c --arg p "$p" --argjson ips "$ips" '. + [{type: "deny", path: $p, ips: $ips}]' <<< "$list"); fi
        done < <(jq -c '.ip[]' <<< "$raw")
        new=$(jq -c --argjson v "$list" '.ip = $v' <<< "$new")
    fi

    if jq -e 'has("block")' <<< "$raw" >/dev/null; then
        jq -e '.block | type == "array" and all(.[]; type == "string")' <<< "$raw" >/dev/null || _shield_bad "block: a list of paths"
        (( $(jq '.block | length' <<< "$raw") <= SHIELD_BLOCK_MAX )) || _shield_bad "block: ${SHIELD_BLOCK_MAX} paths at most"
        list="[]"
        while IFS= read -r v; do
            p=$(shield_path_normalize "$v") || _shield_bad "block: not a path: ${v}"
            [[ "$p" == "/*" ]] && _shield_bad "block: /* is the whole app — that is cipi app suspend"
            list=$(jq -c --arg p "$p" 'if index($p) then . else . + [$p] end' <<< "$list")
        done < <(jq -r '.block[]' <<< "$raw")
        new=$(jq -c --argjson v "$list" '.block = $v' <<< "$new")
    fi

    if jq -e 'has("bots")' <<< "$raw" >/dev/null; then
        jq -e '.bots | type == "object" and (((.lists // []) | type) == "array") and (((.custom // []) | type) == "array") and all((.lists // [])[]; type == "string") and all((.custom // [])[]; type == "string")' <<< "$raw" >/dev/null \
            || _shield_bad "bots: {lists: [ai, seo, scanners, empty], custom: [user agents]}"
        list="[]"
        while IFS= read -r v; do
            _shield_bots_known "$v" || _shield_bad "bots: no list named '${v}' — ai, seo, scanners, empty"
            list=$(jq -c --arg v "$v" 'if index($v) then . else . + [$v] end' <<< "$list")
        done < <(jq -r '(.bots.lists // [])[]' <<< "$raw")
        new=$(jq -c --argjson v "$list" '.bots.lists = $v' <<< "$new")
        (( $(jq '(.bots.custom // []) | length' <<< "$raw") <= SHIELD_BOTS_MAX )) || _shield_bad "bots: ${SHIELD_BOTS_MAX} user agents at most"
        list="[]"
        while IFS= read -r v; do
            p=$(shield_bot_normalize "$v") || _shield_bad "bots: a user agent is a word or a short name (letters, digits, space . _ / + : -): '${v}'"
            list=$(jq -c --arg v "$p" 'if index($v) then . else . + [$v] end' <<< "$list")
        done < <(jq -r '(.bots.custom // [])[]' <<< "$raw")
        new=$(jq -c --argjson v "$list" '.bots.custom = $v' <<< "$new")
    fi

    if jq -e 'has("waf")' <<< "$raw" >/dev/null; then
        jq -e '.waf | type == "object"' <<< "$raw" >/dev/null || _shield_bad "waf: {mode, paranoia, threshold, preset, body_limit, upload_limit, oversize, exclusions, skip}"
        v=$(jq -r '.waf | (keys - ["mode", "paranoia", "threshold", "preset", "body_limit", "upload_limit", "oversize", "exclusions", "skip"]) | join(", ")' <<< "$raw")
        [[ -z "$v" ]] || _shield_bad "waf: unknown setting: ${v}"
        jq -e '.waf | ((.mode // "off") | IN("off", "detect", "block"))
                  and ((.paranoia // 1) | type == "number" and . == floor and . >= 1 and . <= 4)
                  and ((.threshold // 5) | type == "number" and . == floor and . >= 1 and . <= 999)
                  and ((.preset // "") | IN("", "wordpress"))
                  and ((.body_limit // 131072) | type == "number" and . == floor and . >= 8192 and . <= 16777216)
                  and ((.upload_limit // 33554432) | type == "number" and . == floor and . <= 1073741824)
                  and ((.oversize // "pass") | IN("pass", "block"))
                  and (((.exclusions // []) | type) == "array") and (((.skip // []) | type) == "array")
                  and all((.exclusions // [])[]; type == "object" and (.rule | type == "number" and . == floor and . >= 100 and . <= 9999999))
                  and all((.skip // [])[]; type == "string")' <<< "$raw" >/dev/null \
            || _shield_bad "waf: mode is off, detect or block; paranoia 1 to 4; threshold 1 to 999; preset wordpress or none; body_limit 8192 to 16777216; oversize pass or block; exclusions are {rule, path, param}"
        new=$(jq -c --argjson w "$(jq -c '.waf | del(.exclusions, .skip)' <<< "$raw")" '.waf += $w' <<< "$new")
        (( $(jq '.waf.upload_limit' <<< "$new") >= $(jq '.waf.body_limit' <<< "$new") )) || _shield_bad "waf: upload_limit cannot be below body_limit"
        if jq -e '.waf | has("exclusions")' <<< "$raw" >/dev/null; then
            (( $(jq '.waf.exclusions | length' <<< "$raw") <= SHIELD_EXCL_MAX )) || _shield_bad "waf: ${SHIELD_EXCL_MAX} exclusions at most"
            list="[]"
            while IFS= read -r row; do
                local ep="" eq=""
                v=$(jq -r '.path // "" | tostring' <<< "$row"); if [[ -n "$v" ]]; then ep=$(shield_path_normalize "$v") || _shield_bad "waf: exclusion of rule $(jq -r '.rule' <<< "$row"): not a path: ${v}"; fi
                eq=$(jq -r '.param // "" | tostring' <<< "$row"); [[ -z "$eq" || "$eq" =~ ^[][A-Za-z0-9_.-]{1,64}$ ]] || _shield_bad "waf: exclusion of rule $(jq -r '.rule' <<< "$row"): param is the name of a field"
                list=$(jq -c --argjson r "$(jq '.rule' <<< "$row")" --arg p "$ep" --arg q "$eq" '({rule: $r} + (if $p != "" then {path: $p} else {} end) + (if $q != "" then {param: $q} else {} end)) as $e | if index([$e]) then . else . + [$e] end' <<< "$list")
            done < <(jq -c '.waf.exclusions[]' <<< "$raw")
            new=$(jq -c --argjson v "$list" '.waf.exclusions = $v' <<< "$new")
        fi
        if jq -e '.waf | has("skip")' <<< "$raw" >/dev/null; then
            (( $(jq '.waf.skip | length' <<< "$raw") <= SHIELD_SKIP_MAX )) || _shield_bad "waf: ${SHIELD_SKIP_MAX} skipped paths at most"
            list="[]"
            while IFS= read -r v; do
                p=$(shield_path_normalize "$v") || _shield_bad "waf: skip: not a path: ${v}"
                [[ "$p" == "/*" ]] && _shield_bad "waf: skip /* is the whole app — mode off does that"
                list=$(jq -c --arg p "$p" 'if index($p) then . else . + [$p] end' <<< "$list")
            done < <(jq -r '.waf.skip[]' <<< "$raw")
            new=$(jq -c --argjson v "$list" '.waf.skip = $v' <<< "$new")
        fi
        if [[ "$(jq -r '.waf.mode' <<< "$new")" != off && "$(jq -r '.waf.mode' <<< "$s")" == off ]]; then
            waf_installed || _shield_bad "waf: the engine is not on this server yet — cipi waf install"
        fi
    fi

    local rc=0
    _shield_save "$app" "$new" "apply" || rc=$?
    if _shield_is_json "$@"; then shield_status_json "$app"; return 0; fi
    [[ $rc -eq 2 ]] && { info "Nothing to change"; return 0; }
    success "Shield of '${app}' saved"
}

shield_command() {
    local app="${1:-}"
    if [[ -z "$app" || "$app" == --* || "$app" == list || "$app" == ls ]]; then
        _shield_is_json "$@" && { _shield_list_json; return 0; }
        _shield_list; return 0
    fi
    shift
    _shield_need_app "$app"
    local sub="${1:-status}"
    [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status|show)
            _shield_is_json "$@" && { shield_status_json "$app"; return 0; }
            _shield_status "$app" ;;
        rate|rates)   _shield_rate_cmd "$app" "$@" ;;
        ip|ips)       _shield_ip_cmd "$app" "$@" ;;
        block|blocked) _shield_block_cmd "$app" "$@" ;;
        bots|bot)     _shield_bots_cmd "$app" "$@" ;;
        waf)          _shield_waf_cmd "$app" "$@" ;;
        harden)       _shield_harden_cmd "$app" "$@" ;;
        apply)        _shield_apply_cmd "$app" "$@" ;;
        off|clear)
            local s; s=$(shield_get "$app")
            shield_inactive "$s" && { info "'${app}' has no shield"; return 0; }
            [[ " $* " == *" --yes "* ]] || confirm "Remove every rate limit, IP rule, blocked path and bot rule of '${app}', and turn its WAF off?" || { info "Cancelled"; return 0; }
            _shield_save "$app" "$(jq -c '.rate = [] | .ip = [] | .block = [] | .bots = {lists: [], custom: []} | .waf.mode = "off"' <<< "$s")" "off" || true
            success "'${app}' has no shield any more — the WAF's exclusions are kept for the next time" ;;
        *) error "Use: cipi shield ${app} [harden|rate|ip|block|bots|waf|off]  (cipi help shield)"; exit 1 ;;
    esac
}

# ══ cipi waf: the engine ═════════════════════════════════════════
_waf_source_id() {   # what the source in lib/waf is: a hash of what is built
    [[ -f "${WAF_SRC}/main.go" ]] || return 1
    cat "${WAF_SRC}/main.go" "${WAF_SRC}/go.mod" "${WAF_SRC}/go.sum" "${WAF_SRC}"/plugins/*.conf 2>/dev/null | sha256sum | cut -c1-16
}
_waf_built_id() { cat "${WAF_DIR}/build" 2>/dev/null || true; }
_waf_versions() { "$WAF_BIN" -version 2>/dev/null | head -1; }

_waf_unit_text() {
    local group; group=$(id -gn "$(_waf_nginx_user)" 2>/dev/null || echo www-data)
    cat <<EOF
# Written by Cipi (cipi waf install). The daemon nginx asks about a request:
# OWASP Coraza with the OWASP Core Rule Set, one engine per app.
[Unit]
Description=Cipi WAF (OWASP Coraza, OWASP Core Rule Set)
After=network.target
Before=nginx.service

[Service]
User=${WAF_USER}
Group=${group}
ExecStart=${WAF_BIN} -socket ${WAF_SOCKET} -config ${WAF_DIR} -log ${WAF_LOG_DIR}
ExecReload=/bin/kill -HUP \$MAINPID
RuntimeDirectory=cipi-waf
RuntimeDirectoryMode=0750
Restart=always
RestartSec=1
UMask=0027
LimitNOFILE=65536
MemoryMax=1G
# It reads requests that are attacks: it gets nothing but its socket, its
# settings and its log.
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_UNIX
RestrictNamespaces=yes
RestrictRealtime=yes
LockPersonality=yes
SystemCallArchitectures=native
CapabilityBoundingSet=
AmbientCapabilities=
ReadWritePaths=${WAF_LOG_DIR}

[Install]
WantedBy=multi-user.target
EOF
}

_waf_nginx_text() {
    cat <<EOF
# Written by Cipi (cipi waf install): where nginx asks the WAF about a request.
upstream cipi_waf {
    server unix:${WAF_SOCKET};
    keepalive 16;
}
EOF
}

# Build cipi-waf from Cipi's source, as its own unprivileged user. The
# modules are the ones go.sum names, by hash: what is built is what is in
# the repository, on every server.
_waf_build() {   # → path of the binary on stdout
    local bdir out gobin
    declare -f go_install >/dev/null 2>&1 || source "${CIPI_LIB}/go.sh"
    if ! go_is_installed; then
        step "Go toolchain..." >&2
        go_install >&2 || { error "Could not install Go — the WAF is built with it (cipi go install)"; return 1; }
    fi
    gobin="${CIPI_GO_BIN:-/opt/cipi/go/bin}"
    bdir=$(mktemp -d /var/tmp/cipi-waf-build.XXXXXX) || return 1
    cp -r "${WAF_SRC}/." "${bdir}/src" 2>/dev/null || { mkdir -p "${bdir}/src" && cp -r "${WAF_SRC}/." "${bdir}/src/"; }
    mkdir -p "${bdir}/home" "${bdir}/out"
    chown -R "${WAF_USER}:" "$bdir" 2>/dev/null || true
    step "Building cipi-waf (a minute or two; the modules are checked against go.sum)..." >&2
    if ! out=$(cd "${bdir}/src" && sudo -u "$WAF_USER" env -i HOME="${bdir}/home" PATH="${gobin}:/usr/bin:/bin" \
            GOFLAGS=-mod=readonly GOCACHE="${bdir}/home/cache" GOPATH="${bdir}/home/go" CGO_ENABLED=0 \
            HTTPS_PROXY="${HTTPS_PROXY:-}" https_proxy="${https_proxy:-}" SSL_CERT_FILE="${SSL_CERT_FILE:-}" \
            go build -trimpath -ldflags="-s -w" -o "${bdir}/out/cipi-waf" . 2>&1); then
        error "The build failed"
        printf '%s\n' "$out" | tail -8 | sed 's/^/  /' >&2
        echo -e "  A server that cannot reach proxy.golang.org builds elsewhere: ${BOLD}cipi waf install --binary=<file>${NC}" >&2
        rm -rf "${bdir:?}"
        return 1
    fi
    echo "${bdir}/out/cipi-waf"
}

_waf_install_cmd() {
    local bin built="" upgrade="${1:-}"
    unset ARG_binary 2>/dev/null || true
    parse_args "$@"
    [[ -f "${WAF_SRC}/main.go" ]] || { error "The WAF's source is not in ${WAF_SRC} — update Cipi: cipi self-update"; exit 1; }
    if waf_installed && [[ "$upgrade" != upgrade && -z "${ARG_binary:-}" ]]; then
        info "The WAF engine is installed: $(_waf_versions)  ${DIM}(cipi waf status · cipi waf upgrade)${NC}"
        return 0
    fi
    if [[ "$upgrade" == upgrade ]]; then
        waf_installed || { error "The WAF engine is not installed: cipi waf install"; exit 1; }
        if [[ -z "${ARG_binary:-}" && "$(_waf_built_id)" == "$(_waf_source_id)" && " $* " != *" --force "* ]]; then
            info "The engine is the one this Cipi ships: $(_waf_versions)"; return 0
        fi
    fi
    id "$WAF_USER" >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$WAF_USER" \
        || { error "Could not create the user ${WAF_USER}"; exit 1; }
    if [[ -n "${ARG_binary:-}" ]]; then
        [[ -f "$ARG_binary" ]] || { error "No such file: ${ARG_binary}"; exit 1; }
        bin="$ARG_binary"
    else
        bin=$(_waf_build) || exit 1
        built=$(dirname "$(dirname "$bin")")
    fi
    "$bin" -version 2>/dev/null | grep -q '^cipi-waf ' || { error "That is not a cipi-waf for this machine: ${bin}"; [[ -n "$built" ]] && rm -rf "${built:?}"; exit 1; }
    install -o root -g root -m 755 "$bin" "${WAF_BIN}.new" && mv -f "${WAF_BIN}.new" "$WAF_BIN" || { error "Could not install ${WAF_BIN}"; exit 1; }
    [[ -n "$built" ]] && rm -rf "${built:?}"
    mkdir -p "${WAF_DIR}/apps" "$WAF_LOG_DIR"
    chown root:"$WAF_USER" "$WAF_DIR" "${WAF_DIR}/apps" 2>/dev/null; chmod 750 "$WAF_DIR" "${WAF_DIR}/apps"
    chown "$WAF_USER":adm "$WAF_LOG_DIR" 2>/dev/null; chmod 750 "$WAF_LOG_DIR"
    [[ -n "${ARG_binary:-}" ]] && echo "binary" > "${WAF_DIR}/build" || _waf_source_id > "${WAF_DIR}/build"
    _waf_unit_text > "$WAF_UNIT"
    cat > "$WAF_LOGROTATE" <<EOF
${WAF_LOG_DIR}/*.jsonl {
    weekly
    rotate 8
    missingok
    notifempty
    compress
    delaycompress
    create 0640 ${WAF_USER} adm
}
EOF
    systemctl daemon-reload
    # Every app that has the WAF on in apps.json (a server restored from another): its settings.
    local a s
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        s=$(shield_get "$a")
        [[ "$(jq -r '.waf.mode' <<< "$s")" == off ]] && continue
        _waf_settings_json "$a" "$s" > "$(_waf_settings_file "$a")" 2>/dev/null && chgrp "$WAF_USER" "$(_waf_settings_file "$a")" 2>/dev/null && chmod 640 "$(_waf_settings_file "$a")"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    systemctl enable cipi-waf >/dev/null 2>&1 || true
    systemctl restart cipi-waf || { error "cipi-waf did not start — journalctl -u cipi-waf"; exit 1; }
    local i; for i in 1 2 3 4 5 6 7 8 9 10; do [[ -S "$WAF_SOCKET" ]] && break; sleep 0.5; done
    [[ -S "$WAF_SOCKET" ]] || { error "cipi-waf is running but its socket is not there: ${WAF_SOCKET} — journalctl -u cipi-waf"; exit 1; }
    if [[ ! -f "$WAF_NGINX_CONF" ]]; then
        _waf_nginx_text > "$WAF_NGINX_CONF"
        if ! nginx -t >/dev/null 2>&1; then
            rm -f "$WAF_NGINX_CONF"
            error "nginx refused the WAF's upstream — nothing changed in nginx (nginx -t)"; exit 1
        fi
    fi
    # The vhosts of the apps that were waiting for the engine.
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        [[ "$(shield_waf_mode "$a")" == off ]] && continue
        _create_nginx_vhost "$a" "$(app_get "$a" domain)" "$(app_get "$a" php)" || true
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    nginx -t >/dev/null 2>&1 && systemctl reload nginx || warn "nginx -t fails — run: nginx -t"
    log_action "WAF: engine $([[ "$upgrade" == upgrade ]] && echo upgraded || echo installed) — $(_waf_versions)"
    success "WAF engine $([[ "$upgrade" == upgrade ]] && echo upgraded || echo installed): $(_waf_versions)"
    [[ "$upgrade" == upgrade ]] || echo -e "  It protects no app yet. For one: ${BOLD}cipi shield <app> waf detect${NC}  ${DIM}(or cipi shield <app> harden)${NC}"
}

_waf_status_json() {
    local live='{}' apps="[]"
    if waf_installed && waf_running; then
        live=$(command curl -s --max-time 3 --unix-socket "$WAF_SOCKET" http://localhost/ 2>/dev/null) || live='{}'
        jq -e . <<< "$live" >/dev/null 2>&1 || live='{}'
    fi
    apps=$(vault_read apps.json 2>/dev/null | jq -c '[to_entries[] | select((.value.shield.waf.mode // "off") != "off") | .key]' 2>/dev/null || echo '[]')
    jq -n --argjson installed "$(waf_installed && echo true || echo false)" --argjson running "$(waf_installed && waf_running && echo true || echo false)" \
        --arg failure "$(waf_failure_mode)" --arg built "$(_waf_built_id)" --arg source "$(_waf_source_id 2>/dev/null || true)" \
        --argjson live "$live" --argjson apps "$apps" --arg socket "$WAF_SOCKET" '
        { installed: $installed, running: $running, failure: $failure, socket: $socket,
          version: ($live.version // null), coraza: ($live.coraza // null), crs: ($live.crs // null), started: ($live.started // null),
          upgrade: ($installed and $built != "binary" and $source != "" and $built != $source),
          apps_on: $apps, apps: ($live.apps // {}) }'
}

_waf_status_cmd() {
    local j; j=$(_waf_status_json)
    _shield_is_json "$@" && { echo "$j"; return 0; }
    echo -e "\n${BOLD}WAF engine${NC}"
    if jq -e '.installed | not' <<< "$j" >/dev/null; then
        echo -e "  Not installed. ${DIM}cipi waf install — built here from Cipi's source: OWASP Coraza with the OWASP Core Rule Set${NC}\n"; return 0
    fi
    printf "  %-12s %b\n" "Daemon" "$(jq -e '.running' <<< "$j" >/dev/null && echo "${GREEN}running${NC}" || echo "${RED}not running${NC} — cipi waf restart")"
    printf "  %-12s %s\n" "Version" "$(jq -r 'if .version then "cipi-waf \(.version) · Coraza \(.coraza) · Core Rule Set \(.crs)" else "?" end' <<< "$j")"
    printf "  %-12s %s\n" "If it stops" "$(jq -r 'if .failure == "closed" then "requests are refused (closed)" else "nginx goes on without it (open)" end' <<< "$j")"
    jq -e '.upgrade' <<< "$j" >/dev/null && printf "  %-12s %b\n" "Upgrade" "${YELLOW}this Cipi ships a newer engine${NC} — cipi waf upgrade"
    printf "  %-12s %s\n" "Apps" "$(jq -r '.apps_on | if length == 0 then "none — cipi shield <app> waf detect" else join(" ") end' <<< "$j")"
    jq -r '.apps | to_entries[] | "    \(.key): \(.value.mode), \(.value.requests) requests, \(.value.blocked) blocked, \(.value.flagged) flagged, \(.value.avg_ms) ms on average"' <<< "$j"
    echo ""
}

_waf_failure_cmd() {
    local mode="${1:-}" a
    if [[ -z "$mode" || "$mode" == --* ]]; then
        _shield_is_json "$@" && { jq -n --arg f "$(waf_failure_mode)" '{failure: $f}'; return 0; }
        echo -e "  When the WAF does not answer: $([[ "$(waf_failure_mode)" == closed ]] && echo "requests are refused (closed)" || echo "nginx goes on without it (open)")"; return 0
    fi
    [[ "$mode" == open || "$mode" == closed ]] || { error "Use: cipi waf failure open|closed"; exit 1; }
    waf_installed || { error "The WAF engine is not installed: cipi waf install"; exit 1; }
    [[ "$(waf_failure_mode)" == "$mode" ]] && { info "Already ${mode}"; return 0; }
    declare -f _routes_preflight >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    _routes_preflight || exit 1
    local before; before=$(waf_failure_mode)
    echo "$mode" > "${WAF_DIR}/failure"
    while IFS= read -r a; do
        [[ -n "$a" && "$(shield_waf_mode "$a")" != off ]] && _create_nginx_vhost "$a" "$(app_get "$a" domain)" "$(app_get "$a" php)"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx
        log_action "WAF: failure ${mode}"
        [[ "$mode" == closed ]] && success "When the WAF does not answer, the apps it protects answer 502 until it is back" \
            || success "When the WAF does not answer, nginx goes on without it"
        return 0
    fi
    echo "$before" > "${WAF_DIR}/failure"
    while IFS= read -r a; do
        [[ -n "$a" && "$(shield_waf_mode "$a")" != off ]] && _create_nginx_vhost "$a" "$(app_get "$a" domain)" "$(app_get "$a" php)"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    error "nginx refused the configuration — nothing changed"; exit 1
}

_waf_uninstall_cmd() {
    local on a
    waf_installed || [[ -f "$WAF_UNIT" ]] || { info "The WAF engine is not installed"; return 0; }
    on=$(vault_read apps.json 2>/dev/null | jq -r '[to_entries[] | select((.value.shield.waf.mode // "off") != "off") | .key] | join(" ")' 2>/dev/null || true)
    if [[ -n "$on" && " $* " != *" --force "* ]]; then
        error "The WAF is on for: ${on}"
        echo -e "  Turn it off there first (cipi shield <app> waf off), or all at once: cipi waf uninstall --force" >&2
        exit 1
    fi
    [[ " $* " == *" --yes "* || " $* " == *" --force "* ]] || confirm "Remove the WAF engine from this server?" || { info "Cancelled"; return 0; }
    for a in $on; do
        _shield_apply "$a" "$(shield_get "$a" | jq -c '.waf.mode = "off"')" >/dev/null || warn "Could not turn the WAF off for '${a}'"
    done
    systemctl disable --now cipi-waf >/dev/null 2>&1 || true
    rm -f "$WAF_UNIT" "$WAF_BIN" "$WAF_LOGROTATE" "$WAF_NGINX_CONF" "${WAF_DIR}/build"
    rm -rf "${WAF_DIR:?}/apps"
    systemctl daemon-reload
    nginx -t >/dev/null 2>&1 && systemctl reload nginx || warn "nginx -t fails — run: nginx -t"
    log_action "WAF: engine uninstalled"
    success "WAF engine removed — the events stay in ${WAF_LOG_DIR}, the apps' exclusions in their settings"
}

waf_command() {
    local sub="${1:-status}"
    [[ "$sub" == --* ]] && sub=status || { shift || true; }
    declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    case "$sub" in
        status|show) _waf_status_cmd "$@" ;;
        install)     _waf_install_cmd install "$@" ;;
        upgrade|update) _waf_install_cmd upgrade "$@" ;;
        restart)
            waf_installed || { error "The WAF engine is not installed: cipi waf install"; exit 1; }
            systemctl restart cipi-waf && success "cipi-waf restarted" || { error "cipi-waf did not start — journalctl -u cipi-waf"; exit 1; } ;;
        failure)     _waf_failure_cmd "$@" ;;
        uninstall|remove) _waf_uninstall_cmd "$@" ;;
        *) error "Use: cipi waf [status|install|upgrade|restart|failure open|closed|uninstall]"; exit 1 ;;
    esac
}
