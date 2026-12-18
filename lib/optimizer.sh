#!/bin/bash
#############################################
# Cipi Optimizer — change what an app answers, without touching the app
#
#   cipi optimizer [list] [--json]
#   cipi optimizer engine [status|install] [--json]       nginx's JavaScript module, which rewrites pages
#   cipi optimizer <app> [status] [--json]
#   cipi optimizer <app> init                             a first optimizer.json in the app's home
#   cipi optimizer <app> check [--file=…]                 are the rules well written? what would they do?
#   cipi optimizer <app> apply ['<json>'] [--file=…] [--json]
#                                                         compile the rules and give them to nginx
#   cipi optimizer <app> on | off
#   cipi optimizer <app> show [--json]                    the rules as they are applied
#   cipi optimizer <app> preview <path> ['<json>'] [--file=…] [--json]
#                                                         the page as the app makes it and as a visitor gets
#                                                         it (or would, with rules not applied yet): a diff
#   cipi optimizer <app> versions [--json]                what was applied, and when
#   cipi optimizer <app> rollback [<n>]                   apply an earlier version again
#   cipi optimizer <app> tm <lang> [--json]               a language's translation memory
#   cipi optimizer <app> tm <lang> set '<json>'           add or change translations (null takes one away)
#   cipi optimizer <app> missing [--lang=…] [--clear] [--json]
#                                                         texts a visitor saw that had no translation
#   cipi optimizer <app> images [--formats=webp,avif] [--quality=80]
#                                                         make the .webp / .avif copies nginx serves
#
# The rules live in the app's home — /home/<app>/optimizer.json, with the
# translations in /home/<app>/optimizer/tm/<lang>.json — written by hand, by
# a deploy, or by the panel. They are data, never code: `apply` checks them,
# compiles them into a file of root's that nginx loads with its
# configuration, and reloads nginx. A change to the file does nothing until
# it is applied; a rule nginx or the compiler refuses changes nothing.
#
# Four things, each on its own:
#   redirects      nginx's own, before the app is asked;
#   pages          title, description, canonical, any element by a CSS
#                  selector (attributes, text, HTML, removal, insertion),
#                  texts replaced, response headers — rules by address, and
#                  rules inside rules that narrow the address;
#   translations   a language is a folder in front of the address (/en/…):
#                  the app is asked for the page it knows, its texts are
#                  looked up in a translation memory, its links follow;
#   performance    lazy images, deferred scripts, preconnect, a critical CSS
#                  of yours inlined, and .webp/.avif copies served to the
#                  browsers that take them.
# Pages are rewritten inside nginx by its JavaScript module (njs): no
# process more, no hop more. An answer that is not an HTML page in UTF-8, or
# is bigger than 3 MB, goes through byte for byte.
#############################################

[[ -z "${OPT_DIR:-}" ]]       && readonly OPT_DIR="${CIPI_CONFIG:-/etc/cipi}/optimizer"
[[ -z "${OPT_NGX_DIR:-}" ]]   && readonly OPT_NGX_DIR="/etc/nginx/cipi-optimizer"
[[ -z "${OPT_NGX_CONF:-}" ]]  && readonly OPT_NGX_CONF="/etc/nginx/conf.d/cipi-optimizer.conf"
[[ -z "${OPT_NGX_MAIN:-}" ]]  && readonly OPT_NGX_MAIN="/etc/nginx/nginx.conf"
[[ -z "${OPT_ENGINE:-}" ]]    && readonly OPT_ENGINE="${CIPI_LIB:-/opt/cipi/lib}/optimizer/engine.js"
[[ -z "${OPT_PY:-}" ]]        && readonly OPT_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-optimizer.py"
[[ -z "${OPT_HOME_ROOT:-}" ]] && readonly OPT_HOME_ROOT="/home"
[[ -z "${OPT_SITES:-}" ]]     && readonly OPT_SITES="/etc/nginx/sites-available"
[[ -z "${OPT_KEEP_VERSIONS:-}" ]] && readonly OPT_KEEP_VERSIONS=20

_opt_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_opt_need_app() { _opt_app_ok "${1:-}" && app_exists "$1" || { error "App '${1:-}' not found"; exit 1; }; }
_opt_source_file() { echo "${OPT_HOME_ROOT}/$1/optimizer.json"; }
_opt_tm_file() { echo "${OPT_HOME_ROOT}/$1/optimizer/tm/$2.json"; }
_opt_state() { vault_read apps.json 2>/dev/null | jq -c --arg a "$1" '.[$a].optimizer // {}' 2>/dev/null || echo '{}'; }
optimizer_enabled() { [[ "$(_opt_state "$1" | jq -r '.enabled // false')" == true ]]; }

# Is nginx's JavaScript module loaded? (nginx.org: nginx-module-njs and a
# load_module line; Ubuntu's nginx: libnginx-mod-http-js, enabled by its package)
optimizer_engine_ready() {
    grep -qsE '^[[:space:]]*load_module[[:space:]].*ngx_http_js_module' "$OPT_NGX_MAIN" "$(dirname "$OPT_NGX_MAIN")"/modules-enabled/*.conf 2>/dev/null
}

_opt_engine_cmd() {
    local act="${1:-status}"; shift || true
    case "$act" in
        status|--json)
            local ready=false v=""; optimizer_engine_ready && ready=true
            v=$(dpkg-query -W -f='${Version}' nginx-module-njs 2>/dev/null || dpkg-query -W -f='${Version}' libnginx-mod-http-js 2>/dev/null || true)
            if [[ "$act" == --json || " $* " == *" --json "* ]]; then jq -n --argjson r "$ready" --arg v "$v" '{installed: $r, version: (if $v == "" then null else $v end)}'; return 0; fi
            echo -e "\n${BOLD}Optimizer engine${NC} (nginx's JavaScript module)"
            if [[ "$ready" == true ]]; then printf "  %-8s %b\n" "State" "${GREEN}installed${NC}${v:+ — njs ${v}}"
            else printf "  %-8s %s\n" "State" "not installed — redirects and image formats work without it; pages, translations and performance need it: cipi optimizer engine install"; fi
            echo "" ;;
        install)
            optimizer_engine_ready && { info "The engine is already installed"; return 0; }
            nginx -t >/dev/null 2>&1 || { error "nginx configuration is already invalid — fix it first (nginx -t)"; exit 1; }
            step "Installing nginx's JavaScript module..."
            local pkg=""
            # nginx.org's packages name it nginx-module-njs; Ubuntu's own nginx, libnginx-mod-http-js.
            if apt-cache policy nginx 2>/dev/null | grep -q 'nginx\.org'; then pkg=nginx-module-njs; else pkg=libnginx-mod-http-js; fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$pkg" >/dev/null 2>&1 \
                || { [[ "$pkg" == nginx-module-njs ]] && pkg=libnginx-mod-http-js || pkg=nginx-module-njs; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$pkg" >/dev/null 2>&1; } \
                || { error "Could not install the module (apt-get install nginx-module-njs)"; exit 1; }
            if ! optimizer_engine_ready; then
                # nginx.org's package does not turn the module on: one line at the top of nginx.conf does.
                local had; had=$(cat "$OPT_NGX_MAIN")
                { echo "load_module modules/ngx_http_js_module.so;  # cipi-optimizer"; printf '%s\n' "$had"; } > "$OPT_NGX_MAIN"
                if ! nginx -t >/dev/null 2>&1; then
                    printf '%s\n' "$had" > "$OPT_NGX_MAIN"
                    error "nginx does not load the module (nginx -t) — nginx.conf is as it was"; exit 1
                fi
            fi
            systemctl reload nginx || systemctl restart nginx || { error "nginx did not reload"; exit 1; }
            log_action "OPTIMIZER: engine installed (${pkg})"
            success "The engine is installed: pages, translations and performance rules can be applied" ;;
        *) error "Use: cipi optimizer engine status|install"; exit 1 ;;
    esac
}

# What every app with the Optimizer shares, in nginx: the engine, the list of
# texts without a translation, which image format a browser takes.
_opt_global_sync() {   # <store of apps.json after the change>
    local n; n=$(jq '[.[] | select((.optimizer.enabled // false) == true)] | length' <<< "$1")
    if (( n == 0 )); then rm -f "$OPT_NGX_CONF"; return 0; fi
    mkdir -p "$(dirname "$OPT_NGX_CONF")" "$OPT_NGX_DIR"
    {
        echo "# Written by Cipi (cipi optimizer)."
        if optimizer_engine_ready; then
            echo "js_import cipi_opt from ${OPT_ENGINE};"
            echo "js_shared_dict_zone zone=cipi_opt_missing:2m timeout=30d evict;"
        fi
        echo 'map $http_accept $cipi_opt_avif { default ".cipi-none"; "~image/avif" ".avif"; }'
        echo 'map $http_accept $cipi_opt_webp { default ".cipi-none"; "~image/webp" ".webp"; }'
        echo '# A translated address: the app is asked for the one it knows.'
        echo 'map $cipi_opt_lang $cipi_opt_request_uri { "" $request_uri; default "$cipi_opt_path$is_args$args"; }'
        echo "include ${OPT_NGX_DIR}/*.http.conf;"
    } > "${OPT_NGX_CONF}.tmp" && chmod 644 "${OPT_NGX_CONF}.tmp" && mv -f "${OPT_NGX_CONF}.tmp" "$OPT_NGX_CONF"
}

# The lines of an app's vhost: put in when the Optimizer is on for it. Called
# on the vhost just written, before its certificate is applied (lib/app.sh).
#   - at the top of each server: who the app is, and the images' location;
#   - at its end: the redirects and the languages (after the WAF's own gate —
#     a translated address is inspected before it is turned into the app's);
#   - in each location that answers (PHP-FPM, a proxy, a file): the engine.
optimizer_vhost_finish() {   # <app>
    local app="$1" f="${OPT_SITES}/$1" st engine=false i18n=false tmp
    [[ -f "$f" ]] || return 0
    st=$(_opt_state "$app")
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true && -f "${OPT_NGX_DIR}/${app}.server.conf" ]] || return 0
    [[ "$(jq -r '.summary.engine // false' <<< "$st")" == true ]] && optimizer_engine_ready && engine=true
    [[ "$(jq -r '.summary.i18n // false' <<< "$st")" == true ]] && i18n=true
    tmp="${f}.cipi-opt"
    awk -v dir="$OPT_NGX_DIR" -v app="$app" -v engine="$engine" -v i18n="$i18n" '
        function flush_location() {
            if (in_loc && want_param && !skip_loc) print loc_indent "    fastcgi_param REQUEST_URI $cipi_opt_request_uri;"
            in_loc = 0; want_param = 0; done = 0
        }
        /^server \{$/ { in_server = 1 }
        {
            line = $0
            if (in_server && line ~ /^    server_name /) { print line; print "    include " dir "/" app ".server.conf;"; next }
            if (line ~ /^[ ]+location[ ].*\{$/ && !in_loc) {
                in_loc = 1; done = 0; want_param = 0
                loc_indent = line; sub(/location.*$/, "", loc_indent)
                skip_loc = (line ~ /acme-challenge|cipi-waf|cipi_waf|well-known|cipi-optimizer/)
                print line; next
            }
            if (in_loc && line == loc_indent "}") { flush_location(); print line; next }
            if (in_loc && !skip_loc && !done && engine == "true" && line ~ /^[ ]+(fastcgi_pass|proxy_pass|try_files)[ ]/) {
                print line
                ind = line; sub(/[^ ].*$/, "", ind)
                print ind "js_header_filter cipi_opt.header;"
                print ind "js_body_filter cipi_opt.body buffer_type=buffer;"
                done = 1
                if (i18n == "true" && line ~ /fastcgi_pass/) want_param = 1
                next
            }
            if (in_loc && !skip_loc && i18n == "true" && line ~ /^[ ]+fastcgi_pass[ ]/) want_param = 1
            if (in_server && line == "}") { print "    include " dir "/" app ".rewrite.conf;"; in_server = 0 }
            print line
        }' "$f" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    [[ -s "$tmp" ]] || { rm -f "$tmp"; return 1; }
    chmod 644 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$f"
}

optimizer_remove_app() {   # <app> — its files, when the app is deleted
    _opt_app_ok "${1:-}" || return 0
    rm -f "${OPT_DIR}/$1.json" "${OPT_DIR}/$1_draft.json" "${OPT_NGX_DIR}/$1".*.conf 2>/dev/null || true
    [[ -d "${OPT_DIR}/versions/$1" ]] && rm -rf "${OPT_DIR:?}/versions/${1:?}"
    return 0
}

# ── the source, as the app's own user reads and writes it ────────
_opt_read_source() {   # <app> [file] → the JSON; 1 with the reason said
    local app="$1" f="${2:-}" j
    [[ -n "$f" ]] || f=$(_opt_source_file "$app")
    j=$(app_read "$app" "$f" 2>/dev/null) || j=""
    [[ -n "$j" ]] || { error "No rules in ${f} — cipi optimizer ${app} init writes a first file"; return 1; }
    jq -e 'type == "object"' <<< "$j" >/dev/null 2>&1 || { error "${f} is not JSON (an object): $(jq . <<< "$j" 2>&1 | head -n 1)"; return 1; }
    printf '%s' "$j"
}

# What the compiler is given: the rules, the app's key, the translation
# memories of the languages they name, the critical CSS they name.
_opt_compile() {   # <app> <source json> → the compiler's answer; 1 with the reason said
    local app="$1" src="$2" key tm="{}" l j css="" p why out
    key=$(_opt_state "$app" | jq -r '.key // empty'); [[ -n "$key" ]] || key=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
    while IFS= read -r l; do
        [[ "$l" =~ ^[a-z]{2}(-[a-z]{2})?$ ]] || continue
        j=$(app_read "$app" "$(_opt_tm_file "$app" "$l")" 2>/dev/null) || j=""
        if [[ -n "$j" ]]; then
            jq -e 'type == "object"' <<< "$j" >/dev/null 2>&1 || { error "$(_opt_tm_file "$app" "$l") is not JSON (an object of text: translation)"; return 1; }
            tm=$(jq -c --arg l "$l" --argjson t "$j" '.[$l] = $t' <<< "$tm")
        fi
    done < <(jq -r '.translations.languages[]? // empty' <<< "$src" 2>/dev/null)
    p=$(jq -r '.performance.critical_css // empty' <<< "$src" 2>/dev/null)
    if [[ -n "$p" && "$p" =~ ^[A-Za-z0-9._/-]{1,200}$ && "$p" != *..* ]]; then css=$(app_read "$app" "${OPT_HOME_ROOT}/${app}/current/${p}" 2>/dev/null | head -c 200000) || css=""; fi
    why="${TMPDIR:-/tmp}/.cipi-opt.$$"
    if ! out=$(jq -n -c --argjson s "$src" --arg k "$key" --argjson tm "$tm" --arg css "$css" --argjson e "$(optimizer_engine_ready && echo true || echo false)" \
            '{source: $s, key: $k, tm: $tm, critical: $css, engine: $e}' | python3 -I "$OPT_PY" compile "$app" 2> "$why"); then
        error "$(cat "$why" 2>/dev/null || echo "the rules were refused")"; rm -f "$why"; return 1
    fi
    rm -f "$why"
    jq -c --arg k "$key" '. + {key: $k}' <<< "$out"
}

_opt_write_nginx() {   # <app> <compiler's answer> <draft: true|false>
    local app="$1" c="$2" draft="${3:-false}"
    mkdir -p "$OPT_DIR" "$OPT_NGX_DIR"; chmod 700 "$OPT_DIR"
    if [[ "$draft" == true ]]; then
        ( umask 077; jq -c '.compiled' <<< "$c" > "${OPT_DIR}/${app}_draft.json.tmp" ) && mv -f "${OPT_DIR}/${app}_draft.json.tmp" "${OPT_DIR}/${app}_draft.json"
        return 0
    fi
    ( umask 077; jq -c '.compiled' <<< "$c" > "${OPT_DIR}/${app}.json.tmp" ) && mv -f "${OPT_DIR}/${app}.json.tmp" "${OPT_DIR}/${app}.json" || return 1
    [[ -f "${OPT_DIR}/${app}_draft.json" ]] || ( umask 077; echo '{"v":1,"on":false,"rules":[]}' > "${OPT_DIR}/${app}_draft.json" )
    jq -r '.http' <<< "$c" | sed -e "s#__COMPILED__#${OPT_DIR}/${app}.json#" -e "s#__DRAFT__#${OPT_DIR}/${app}_draft.json#" > "${OPT_NGX_DIR}/${app}.http.conf"
    {
        echo "# Written by Cipi (cipi optimizer ${app})."
        echo "set \$cipi_opt_app ${app};"
        if [[ "$(jq -r '.summary.i18n' <<< "$c")" == true ]]; then
            echo "set \$cipi_opt_lang \$cipi_opt_${app}_lang;"
            echo "set \$cipi_opt_path \$cipi_opt_${app}_path;"
        else
            echo "set \$cipi_opt_lang '';"
            echo "set \$cipi_opt_path '';"
        fi
        jq -r '.server' <<< "$c"
        if [[ "$(jq -r '.needs_engine' <<< "$c")" == true ]]; then
            echo "location = /.cipi-optimizer/missing { js_content cipi_opt.missingList; }"
        fi
    } > "${OPT_NGX_DIR}/${app}.server.conf"
    { echo "# Written by Cipi (cipi optimizer ${app})."; jq -r '.rewrite' <<< "$c"; } > "${OPT_NGX_DIR}/${app}.rewrite.conf"
    chmod 644 "${OPT_NGX_DIR}/${app}".*.conf
}

# Put an app's Optimizer as asked: on with these rules, or off. nginx -t
# decides; refused, everything is as it was. <app> <compiler's answer | ""> <what to log>
_opt_commit() {
    local app="$1" c="$2" what="$3" store new old bak out p i=0 n ver
    store=$(vault_read apps.json); old=$(jq -c --arg a "$app" '.[$a].optimizer // null' <<< "$store")
    nginx -t >/dev/null 2>&1 || { error "nginx configuration is already invalid — fix it first (nginx -t)"; return 1; }
    bak=$(mktemp -d) || { error "mktemp failed"; return 1; }
    local -a files=("${OPT_DIR}/${app}.json" "${OPT_NGX_DIR}/${app}.http.conf" "${OPT_NGX_DIR}/${app}.server.conf" "${OPT_NGX_DIR}/${app}.rewrite.conf" "$OPT_NGX_CONF" "${OPT_SITES}/${app}")
    for p in "${files[@]}"; do [[ -e "$p" ]] && cp -p "$p" "${bak}/${i}"; i=$((i + 1)); done
    _opt_undo() {
        local i=0 p
        for p in "${files[@]}"; do if [[ -e "${bak}/${i}" ]]; then cp -p "${bak}/${i}" "$p"; else rm -f "$p"; fi; i=$((i + 1)); done
        rm -rf "${bak:?}"
        # Read first, then written: never the two ends of one pipe on the same file.
        local now back
        now=$(vault_read apps.json)
        back=$(jq -c --arg a "$app" --argjson o "$old" 'if $o == null then del(.[$a].optimizer) else .[$a].optimizer = $o end' <<< "$now") || return 0
        [[ -n "$back" ]] && printf '%s\n' "$back" | vault_write apps.json
        return 0
    }
    if [[ -n "$c" ]]; then
        ver=$(( $(jq -r '.version // 0' <<< "${old:-null}" 2>/dev/null || echo 0) + 1 ))
        _opt_write_nginx "$app" "$c" false || { _opt_undo; error "Could not write the Optimizer's files"; return 1; }
        new=$(jq -c --arg a "$app" --argjson s "$(jq -c '.summary' <<< "$c")" --arg k "$(jq -r '.key' <<< "$c")" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson v "$ver" \
            '.[$a].optimizer = {enabled: true, key: $k, applied_at: $t, version: $v, summary: $s}' <<< "$store")
    else
        new=$(jq -c --arg a "$app" 'if .[$a].optimizer then .[$a].optimizer.enabled = false else . end' <<< "$store")
        rm -f "${OPT_NGX_DIR}/${app}".*.conf
    fi
    printf '%s\n' "$new" | vault_write apps.json
    _opt_global_sync "$new"
    # The vhost, written again: with the Optimizer's lines, or without.
    if ! _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)" >/dev/null 2>&1; then
        _opt_undo; error "Could not write the vhost of '${app}' — nothing changed"; return 1
    fi
    if ! out=$(nginx -t 2>&1); then
        _opt_undo
        error "nginx refused the configuration — nothing changed"
        printf '%s\n' "$out" | grep -E 'emerg|error' | head -3 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
        return 1
    fi
    if ! systemctl reload nginx; then _opt_undo; nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true; error "systemctl reload nginx failed — everything is as it was"; return 1; fi
    rm -rf "${bak:?}"
    if [[ -n "$c" ]]; then
        # A copy of what was applied, to go back to.
        mkdir -p "${OPT_DIR}/versions/${app}"
        ( umask 077; jq -c --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson v "$ver" '{version: $v, applied_at: $t, summary: .summary, source: .source}' <<< "$c" > "${OPT_DIR}/versions/${app}/${ver}.json" )
        n=0
        while IFS= read -r p; do n=$((n + 1)); (( n > OPT_KEEP_VERSIONS )) && rm -f "${OPT_DIR}/versions/${app}/${p}.json"; done < <(ls "${OPT_DIR}/versions/${app}" 2>/dev/null | sed 's/\.json$//' | sort -rn)
    fi
    log_action "OPTIMIZER: ${app} ${what}"
    return 0
}

_opt_summary_line() {   # <summary json>
    jq -r '[ (if .rules > 0 then "\(.rules) rule(s)" else empty end), (if .redirects > 0 then "\(.redirects) redirect(s)" else empty end),
             (if (.languages | length) > 0 then "translated into " + (.languages | join(", ")) else empty end),
             (if (.performance | length) > 0 then "performance: " + (.performance | join(", ")) else empty end) ] | if length == 0 then "no rule yet" else join(" · ") end' <<< "$1"
}

# ── commands ─────────────────────────────────────────────────────
_opt_init() {
    local app="$1" f; f=$(_opt_source_file "$app")
    [[ -z "$(app_read "$app" "$f" 2>/dev/null || true)" ]] || { info "${f} is already there"; return 0; }
    printf '%s\n' '{' '  "enabled": true,' '  "rules": [' \
        '    { "id": "canonical", "match": "/*", "canonical": "no-query" },' \
        '    { "id": "images", "match": "/*", "select": "img:not([loading])", "attr": { "loading": "lazy", "decoding": "async" } }' \
        '  ],' '  "redirects": [],' '  "performance": { "preconnect": true }' '}' | app_write "$app" "$f" 644 \
        || { error "Could not write ${f}"; exit 1; }
    success "${f} written — two rules to start from. Then: cipi optimizer ${app} check, cipi optimizer ${app} apply"
}

_opt_check() {
    local app="$1"; shift
    unset ARG_file 2>/dev/null || true; parse_args "$@"
    local src c; src=$(_opt_read_source "$app" "${ARG_file:-}") || exit 1
    c=$(_opt_compile "$app" "$src") || exit 1
    if [[ "${ARG_json:-}" == true ]]; then jq '{ok: true, summary, source}' <<< "$c"; return 0; fi
    success "The rules are well written: $(_opt_summary_line "$(jq -c '.summary' <<< "$c")")"
    [[ "$(jq -r '.needs_engine' <<< "$c")" == true ]] && ! optimizer_engine_ready && warn "They need the engine: cipi optimizer engine install"
    return 0
}

_opt_apply() {
    local app="$1"; shift
    unset ARG_file 2>/dev/null || true; parse_args "$@"
    local json="" a src c as_json=false
    for a in "$@"; do [[ "$a" == --* ]] || { json="$a"; break; }; done
    [[ "${ARG_json:-}" == true ]] && as_json=true
    if [[ -n "$json" ]]; then
        jq -e 'type == "object"' <<< "$json" >/dev/null 2>&1 || { error "cipi optimizer ${app} apply '<json>' — the rules, an object"; exit 1; }
        src="$json"
    else
        src=$(_opt_read_source "$app" "${ARG_file:-}") || exit 1
    fi
    c=$(_opt_compile "$app" "$src") || exit 1
    _opt_commit "$app" "$c" "applied ($(_opt_summary_line "$(jq -c '.summary' <<< "$c")"))" || exit 1
    # Rules given here (the panel) become the app's file, written as its user: one place holds them.
    if [[ -n "$json" || -n "${ARG_file:-}" ]]; then
        jq '.source' <<< "$c" | app_write "$app" "$(_opt_source_file "$app")" 644 || warn "The rules are applied, but $(_opt_source_file "$app") could not be written"
    fi
    if [[ "$as_json" == true ]]; then optimizer_status_json "$app" | jq '. + {applied: true}'; return 0; fi
    success "Optimizer of '${app}': $(_opt_summary_line "$(jq -c '.summary' <<< "$c")")"
    echo -e "  ${DIM}See what a page becomes: cipi optimizer ${app} preview /${NC}"
}

_opt_on() {
    local app="$1" f src c; f=$(_opt_source_file "$app")
    [[ -n "$(app_read "$app" "$f" 2>/dev/null || true)" ]] || { echo '{"enabled": true, "rules": []}' | app_write "$app" "$f" 644 || true; }
    src=$(_opt_read_source "$app") || exit 1
    c=$(_opt_compile "$app" "$src") || exit 1
    _opt_commit "$app" "$c" "on" || exit 1
    success "Optimizer is on for '${app}': $(_opt_summary_line "$(jq -c '.summary' <<< "$c")")"
}

_opt_off() {
    local app="$1"
    optimizer_enabled "$app" || { info "The Optimizer is already off for '${app}'"; return 0; }
    _opt_commit "$app" "" "off" || exit 1
    success "Optimizer is off for '${app}': its pages are the app's own again. The rules stay in $(_opt_source_file "$app")."
}

optimizer_status_json() {   # <app>
    local app="$1" st f has=false src="null" j
    st=$(_opt_state "$app"); f=$(_opt_source_file "$app")
    j=$(app_read "$app" "$f" 2>/dev/null || true)
    if [[ -n "$j" ]]; then has=true; jq -e 'type == "object"' <<< "$j" >/dev/null 2>&1 && src=$(jq -c . <<< "$j"); fi
    jq -n -c --arg a "$app" --argjson st "$st" --arg f "$f" --argjson has "$has" --argjson src "$src" --argjson e "$(optimizer_engine_ready && echo true || echo false)" \
        --argjson langs "$(jq -c '.summary.languages // []' <<< "$st")" '
        {app: $a, enabled: ($st.enabled // false), engine: $e, applied_at: ($st.applied_at // null), version: ($st.version // 0),
         summary: ($st.summary // null), file: $f, has_file: $has, source: $src, languages: $langs}'
}

_opt_status() {
    local app="$1"; shift
    local j; j=$(optimizer_status_json "$app")
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Optimizer of ${app}${NC}"
    if [[ "$(jq -r '.enabled' <<< "$j")" == true ]]; then
        printf "  %-9s %b\n" "State" "${GREEN}on${NC} — $(_opt_summary_line "$(jq -c '.summary' <<< "$j")")"
        printf "  %-9s %s\n" "Applied" "$(jq -r '.applied_at' <<< "$j") (version $(jq -r '.version' <<< "$j"))"
    else
        printf "  %-9s %s\n" "State" "off — cipi optimizer ${app} on"
    fi
    printf "  %-9s %s\n" "Rules" "$(jq -r '.file + (if .has_file then "" else "  (not there yet: cipi optimizer '"$app"' init)" end)' <<< "$j")"
    printf "  %-9s %s\n" "Engine" "$(jq -r 'if .engine then "installed" else "not installed — cipi optimizer engine install" end' <<< "$j")"
    echo ""
}

_opt_show() {
    local app="$1"; shift
    local v f; v=$(_opt_state "$app" | jq -r '.version // 0'); f="${OPT_DIR}/versions/${app}/${v}.json"
    [[ -f "$f" ]] || { error "Nothing has been applied for '${app}' yet"; exit 1; }
    jq '.source' "$f"
}

_opt_versions() {
    local app="$1"; shift
    local rows="[]" p cur; cur=$(_opt_state "$app" | jq -r '.version // 0')
    while IFS= read -r p; do [[ -n "$p" ]] && rows=$(jq -c --argjson r "$(jq -c '{version, applied_at, summary}' "${OPT_DIR}/versions/${app}/${p}.json")" '. + [$r]' <<< "$rows"); done \
        < <(ls "${OPT_DIR}/versions/${app}" 2>/dev/null | sed 's/\.json$//' | sort -rn)
    if [[ " $* " == *" --json "* ]]; then jq -n --argjson c "$cur" --argjson v "$rows" '{current: $c, versions: $v}'; return 0; fi
    [[ "$(jq 'length' <<< "$rows")" -gt 0 ]] || { echo -e "\n  Nothing has been applied for '${app}' yet.\n"; return 0; }
    echo -e "\n${BOLD}Optimizer of ${app}${NC} — what was applied\n"
    jq -r '.[] | [(.version | tostring), .applied_at, "\(.summary.rules) rules, \(.summary.redirects) redirects"] | @tsv' <<< "$rows" | while IFS=$'\t' read -r v t s; do
        printf "  %-4s %-22s %s%s\n" "$v" "$t" "$s" "$([[ "$v" == "$cur" ]] && echo "   ← now" || true)"
    done
    echo -e "\n  ${DIM}Go back to one: cipi optimizer ${app} rollback <n>${NC}\n"
}

_opt_rollback() {
    local app="$1" n="${2:-}" cur f c; cur=$(_opt_state "$app" | jq -r '.version // 0')
    if [[ -z "$n" ]]; then n=$(ls "${OPT_DIR}/versions/${app}" 2>/dev/null | sed 's/\.json$//' | sort -rn | awk -v c="$cur" '$1 < c && !f { print; f = 1 }'); fi
    [[ "$n" =~ ^[0-9]+$ ]] && f="${OPT_DIR}/versions/${app}/${n}.json" && [[ -f "$f" ]] || { error "No such version — cipi optimizer ${app} versions"; exit 1; }
    c=$(_opt_compile "$app" "$(jq -c '.source' "$f")") || exit 1
    _opt_commit "$app" "$c" "rolled back to version ${n}" || exit 1
    jq '.source' "$f" | app_write "$app" "$(_opt_source_file "$app")" 644 || warn "$(_opt_source_file "$app") could not be written"
    success "Optimizer of '${app}' is as it was at version ${n} (applied again as a new version)"
}

# One page of the app, asked of this server itself. <app> <path> <off|draft|""> → the body
_opt_fetch() {
    local app="$1" path="$2" mode="${3:-}" key dom url; local -a args=()
    key=$(_opt_state "$app" | jq -r '.key // empty'); dom=$(app_get "$app" domain)
    if [[ -n "${OPT_PREVIEW_BASE:-}" ]]; then url="${OPT_PREVIEW_BASE}${path}"; args=(-H "Host: ${dom}")
    elif app_has_tls "$app" 2>/dev/null; then url="https://${dom}${path}"; args=(--resolve "${dom}:443:127.0.0.1" -k)
    else url="http://${dom}${path}"; args=(--resolve "${dom}:80:127.0.0.1"); fi
    [[ -z "$mode" ]] || args+=(-H "X-Cipi-Optimizer: ${mode}:${key}")
    curl -s --noproxy '*' --max-time 20 -A "cipi-optimizer-preview" "${args[@]}" "$url"
}

_opt_preview() {
    local app="$1"; shift
    unset ARG_file 2>/dev/null || true; parse_args "$@"
    local path="" json="" a before after mode="" src c d
    for a in "$@"; do [[ "$a" == --* ]] && continue; if [[ -z "$path" ]]; then path="$a"; else json="$a"; fi; done
    [[ "$path" =~ ^/[A-Za-z0-9._~%/?\&=+:@,!-]{0,500}$ ]] || { error "cipi optimizer ${app} preview <path>  — /, /blog/post, /en/about?x=1"; exit 1; }
    optimizer_enabled "$app" || { error "The Optimizer is off for '${app}': cipi optimizer ${app} on (with no rule it changes nothing), then preview"; exit 1; }
    if [[ -n "$json" || -n "${ARG_file:-}" ]]; then
        # Rules that are not applied: compiled apart, and shown only to who asks with the app's key.
        if [[ -n "$json" ]]; then jq -e 'type == "object"' <<< "$json" >/dev/null 2>&1 || { error "The draft is not JSON (an object)"; exit 1; }; src="$json"
        else src=$(_opt_read_source "$app" "$ARG_file") || exit 1; fi
        c=$(_opt_compile "$app" "$src") || exit 1
        _opt_write_nginx "$app" "$c" true
        nginx -t >/dev/null 2>&1 && systemctl reload nginx || { error "nginx did not take the draft"; exit 1; }
        sleep 0.3; mode=draft
    fi
    before=$(_opt_fetch "$app" "$path" off) || { error "The page could not be asked of this server (curl)"; exit 1; }
    after=$(_opt_fetch "$app" "$path" "$mode") || { error "The page could not be asked of this server (curl)"; exit 1; }
    d=$(diff -u --label "the app's page" --label "what a visitor gets" <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -n 400 || true)
    if [[ "${ARG_json:-}" == true ]]; then
        jq -n --arg a "$app" --arg p "$path" --arg b "$before" --arg f "$after" --arg d "$d" --argjson draft "$([[ "$mode" == draft ]] && echo true || echo false)" \
            '{app: $a, path: $p, draft: $draft, changed: ($b != $f), before_bytes: ($b | utf8bytelength), after_bytes: ($f | utf8bytelength),
              added: ([$d | split("\n")[] | select(startswith("+") and (startswith("+++") | not))] | length),
              removed: ([$d | split("\n")[] | select(startswith("-") and (startswith("---") | not))] | length), diff: $d,
              before: (if ($b | length) <= 400000 then $b else null end), after: (if ($f | length) <= 400000 then $f else null end)}'
        return 0
    fi
    if [[ -z "$d" ]]; then info "No rule changes ${path}$([[ "$mode" == draft ]] && echo " (with the draft)" || true): a visitor gets the app's page"; return 0; fi
    printf '%s\n' "$d"
}

_opt_tm() {
    local app="$1" lang="${2:-}" act="${3:-}" json="${4:-}" f cur new
    [[ "$lang" =~ ^[a-z]{2}(-[a-z]{2})?$ ]] || { error "cipi optimizer ${app} tm <language>  — en, de, pt-br"; exit 1; }
    f=$(_opt_tm_file "$app" "$lang"); cur=$(app_read "$app" "$f" 2>/dev/null || true); [[ -n "$cur" ]] || cur='{}'
    jq -e 'type == "object"' <<< "$cur" >/dev/null 2>&1 || { error "${f} is not JSON (an object of text: translation)"; exit 1; }
    if [[ "$act" == set ]]; then
        jq -e 'type == "object" and (to_entries | all((.value | type) == "string" or .value == null))' <<< "$json" >/dev/null 2>&1 \
            || { error "cipi optimizer ${app} tm ${lang} set '{\"Text of the page\": \"Its translation\"}'  (null takes one away)"; exit 1; }
        new=$(jq -S --argjson n "$json" '. + $n | with_entries(select(.value != null))' <<< "$cur")
        app_as "$app" mkdir -p "$(dirname "$f")" 2>/dev/null || true
        printf '%s\n' "$new" | app_write "$app" "$f" 644 || { error "Could not write ${f}"; exit 1; }
        log_action "OPTIMIZER: ${app} translations ${lang} ($(jq 'length' <<< "$json") changed)"
        success "$(jq 'length' <<< "$new") translations in ${lang} — in the pages after: cipi optimizer ${app} apply"
        return 0
    fi
    if [[ " $* " == *" --json "* ]]; then jq -n --arg l "$lang" --arg f "$f" --argjson t "$cur" '{language: $l, file: $f, count: ($t | length), translations: $t}'; return 0; fi
    echo -e "\n${BOLD}Translations of ${app}${NC} — ${lang}: $(jq 'length' <<< "$cur") texts (${f})\n"
    jq -r 'to_entries[:30][] | "  \(.key | .[0:60])  →  \(.value | .[0:60])"' <<< "$cur"
    echo ""
}

_opt_missing() {
    local app="$1"; shift
    unset ARG_lang ARG_clear 2>/dev/null || true; parse_args "$@"
    optimizer_enabled "$app" || { error "The Optimizer is off for '${app}'"; exit 1; }
    local j; j=$(_opt_fetch "$app" "/.cipi-optimizer/missing$([[ "${ARG_clear:-}" == true ]] && echo "?clear=1" || true)" missing) || j=""
    jq -e 'type == "array"' <<< "$j" >/dev/null 2>&1 || { error "The list could not be read — are translations on, with \"collect\": true? (cipi optimizer ${app} show)"; exit 1; }
    [[ -z "${ARG_lang:-}" ]] || j=$(jq -c --arg l "$ARG_lang" 'map(select(.lang == $l))' <<< "$j")
    j=$(jq -c 'sort_by(.lang, .text)' <<< "$j")
    if [[ "${ARG_json:-}" == true ]]; then jq -n --arg a "$app" --argjson m "$j" '{app: $a, count: ($m | length), missing: $m}'; return 0; fi
    [[ "$(jq 'length' <<< "$j")" -gt 0 ]] || { info "No text without a translation was seen (it takes visits to translated pages, with \"collect\": true)"; return 0; }
    echo -e "\n${BOLD}Texts without a translation${NC} — ${app}\n"
    jq -r '.[] | "  [\(.lang)]  \(.text)"' <<< "$j"
    echo -e "\n  ${DIM}Add them: cipi optimizer ${app} tm <lang> set '{\"text\": \"translation\"}', then apply.${NC}\n"
}

# The .webp and .avif copies nginx serves in place of a .png or .jpg, made
# next to the originals by the app's own user. A copy that is not smaller is not kept.
_opt_images() {
    local app="$1"; shift
    unset ARG_formats ARG_quality ARG_max 2>/dev/null || true; parse_args "$@"
    local formats="${ARG_formats:-webp}" q="${ARG_quality:-80}" max="${ARG_max:-5000}" root f need=""
    [[ "$formats" =~ ^(webp|avif)(,(webp|avif))?$ ]] || { error "--formats is webp, avif, or webp,avif"; exit 1; }
    [[ "$q" =~ ^[0-9]{1,3}$ ]] && (( q >= 30 && q <= 100 )) || { error "--quality is 30 to 100"; exit 1; }
    [[ "$max" =~ ^[0-9]{1,6}$ ]] || { error "--max is a number of files"; exit 1; }
    [[ "$formats" == *webp* ]] && ! command -v cwebp >/dev/null 2>&1 && need+=" webp"
    [[ "$formats" == *avif* ]] && ! command -v avifenc >/dev/null 2>&1 && need+=" libavif-bin"
    if [[ -n "$need" ]]; then
        step "Installing${need}..."
        # shellcheck disable=SC2086
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need >/dev/null 2>&1 || { error "Could not install:${need} (apt-get install${need})"; exit 1; }
    fi
    root="${OPT_HOME_ROOT}/${app}/current"; [[ -d "$root" ]] || root="${OPT_HOME_ROOT}/${app}"
    step "Looking for .png and .jpg under ${root}..."
    local out
    out=$(app_as "$app" bash -c '
        root="$1"; formats="$2"; q="$3"; max="$4"; made=0; kept=0; seen=0; saved=0
        while IFS= read -r -d "" f; do
            seen=$((seen + 1)); [ "$seen" -gt "$max" ] && break
            for fmt in ${formats//,/ }; do
                t="${f}.${fmt}"
                [ -e "$t" ] && [ "$t" -nt "$f" ] && continue
                tmp="${t}.cipi-tmp.${fmt}"
                if [ "$fmt" = webp ]; then cwebp -quiet -q "$q" "$f" -o "$tmp" 2>/dev/null || { rm -f "$tmp"; continue; }
                else avifenc --min 0 --max 63 -a end-usage=q -a cq-level=$(( (100 - q) * 63 / 100 )) "$f" "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; continue; }; fi
                made=$((made + 1))
                a=$(stat -c %s "$f"); b=$(stat -c %s "$tmp" 2>/dev/null || echo "$a")
                if [ "$b" -lt "$a" ]; then mv -f "$tmp" "$t"; kept=$((kept + 1)); saved=$((saved + a - b)); else rm -f "$tmp"; fi
            done
        done < <(find -L "$root" -xdev -type f \( -iname "*.png" -o -iname "*.jpg" -o -iname "*.jpeg" \) -size +2k -not -path "*/node_modules/*" -not -path "*/vendor/*" -print0 2>/dev/null)
        echo "$seen $made $kept $saved"' _ "$root" "$formats" "$q" "$max" 2>/dev/null) || out="0 0 0 0"
    local seen made kept saved; read -r seen made kept saved <<< "$out"
    log_action "OPTIMIZER: ${app} images (${formats}): ${kept} copies"
    success "${seen:-0} images looked at, ${kept:-0} smaller copies kept (${formats}) — $(( ${saved:-0} / 1024 )) KB less to send"
    jq -e '.summary.images | length > 0' <<< "$(_opt_state "$app")" >/dev/null 2>&1 \
        || echo -e "  ${DIM}nginx serves them once the rules say so: \"performance\": { \"images\": [\"${formats//,/\", \"}\"] } — then cipi optimizer ${app} apply${NC}"
}

_opt_list() {
    local rows="[]" a
    while IFS= read -r a; do
        _opt_app_ok "$a" || continue
        rows=$(jq -c --argjson r "$(_opt_state "$a" | jq -c --arg a "$a" '{app: $a, enabled: (.enabled // false), applied_at: (.applied_at // null), version: (.version // 0), summary: (.summary // null)}')" '. + [$r]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    if [[ " $* " == *" --json "* ]]; then jq -n --argjson a "$rows" --argjson e "$(optimizer_engine_ready && echo true || echo false)" '{engine: $e, apps: $a}'; return 0; fi
    echo ""
    printf "  %-18s %-6s %s\n" "APP" "STATE" "WHAT IT DOES"
    while IFS=$'\t' read -r a e s; do
        printf "  %-18s %-6s %s\n" "$a" "$([[ "$e" == true ]] && echo on || echo off)" "$([[ "$e" == true ]] && _opt_summary_line "$s" || echo "-")"
    done < <(jq -r '.[] | [.app, (.enabled | tostring), (.summary // {rules: 0, redirects: 0, languages: [], performance: []} | tojson)] | @tsv' <<< "$rows")
    optimizer_engine_ready || echo -e "\n  ${DIM}The engine that rewrites pages is not installed: cipi optimizer engine install${NC}"
    echo ""
}

optimizer_command() {
    local first="${1:-list}"
    case "$first" in
        list|--json) [[ "$first" == list ]] && shift || true; _opt_list "$@"; return 0 ;;
        engine) shift; _opt_engine_cmd "$@"; return 0 ;;
    esac
    local app="$first"; shift
    _opt_need_app "$app"
    local sub="${1:-status}"; [[ $# -gt 0 ]] && shift || true
    case "$sub" in
        status|--json) [[ "$sub" == --json ]] && set -- --json "$@"; _opt_status "$app" "$@" ;;
        init)     _opt_init "$app" ;;
        check)    _opt_check "$app" "$@" ;;
        apply)    _opt_apply "$app" "$@" ;;
        on)       _opt_on "$app" ;;
        off)      _opt_off "$app" ;;
        show)     _opt_show "$app" "$@" ;;
        preview|diff) _opt_preview "$app" "$@" ;;
        versions) _opt_versions "$app" "$@" ;;
        rollback) _opt_rollback "$app" "$@" ;;
        tm)       _opt_tm "$app" "$@" ;;
        missing)  _opt_missing "$app" "$@" ;;
        images)   _opt_images "$app" "$@" ;;
        *) error "Use: cipi optimizer <app> status|init|check|apply|on|off|show|preview|versions|rollback|tm|missing|images"; exit 1 ;;
    esac
}
