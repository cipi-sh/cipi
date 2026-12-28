#!/bin/bash
#############################################
# Cipi — the server's own domain, and the Git webhook of an app
#
#   cipi server domain                          what is set, and what it gives
#   cipi server domain set <*.example.com>      [--no-ssl] [--skip-dns-check]
#   cipi server domain remove                   [--yes]
#   cipi server domain status [--json]
#   cipi server domain sync                     the endpoints again, as they should be
#
#   cipi app webhook show <app> [--json]        where a push goes, and whether it deploys
#   cipi app webhook auto <app> on|off          a push deploys by itself, or not
#   cipi app webhook rotate <app>               a new secret, for every type of app
#   cipi app webhook recreate <app> [--rotate-secret]   (lib/git.sh, as before)
#
# The server's domain is a wildcard DNS record that points here — *.example.com,
# or a level down: *.cipi.example.com — saved without its "*." (server.json,
# server_domain). No app answers on it. Cipi makes names under it for what
# belongs to the server:
#
#   webhooks.<base>/<app>   Cipi's own receiver (lib/cipi-webhook.php) for the
#                           app's Git webhook. It is what makes cipi/agent
#                           optional in a Laravel app: without the agent a
#                           push used to reach nothing. One vhost, one
#                           certificate, one location per app
#                           (/etc/nginx/cipi-webhooks/<app>.conf) that hands
#                           POST /<app> to the receiver in that app's own
#                           PHP-FPM pool — it runs as the app user and can only
#                           drop ~/.deploy-trigger, as on the app's own domain.
#   api.<base>              what `cipi api` suggests when no domain is given.
#   <app>-<branch>-<rand>.<base>   the preview of a branch (lib/preview.sh).
#
# Where the agent is, the agent comes first: a Laravel app whose release has
# cipi/agent keeps its webhook on its own domain (/cipi/webhook, answered by
# the app). app_webhook_url (lib/common.sh) is the one place that decides.
#
# A custom PHP app (cipi app create --custom) has its webhook here and
# nowhere else: one made while the server has a domain gets it with its
# repository; one from before is turned on by hand, cipi app webhook auto
# <app> on, because until then a push did not deploy it.
#############################################

[[ -z "${CIPI_WEBHOOKS_VHOST:-}" ]] && readonly CIPI_WEBHOOKS_VHOST="cipi-webhooks"
[[ -z "${CIPI_WEBHOOKS_DIR:-}" ]] && readonly CIPI_WEBHOOKS_DIR="/etc/nginx/cipi-webhooks"
# Where PHP keeps its pools: /etc/php/<version>/fpm/pool.d/<app>.conf
[[ -z "${CIPI_PHP_ETC:-}" ]] && readonly CIPI_PHP_ETC="/etc/php"

# What webhook_endpoint_ensure changed and _sd_reload has still to load.
SD_FPM_RELOAD=""
SD_NGINX_RELOAD=false

# ── the domain ───────────────────────────────────────────────

# "*.Example.com" → "example.com". 1 when it is not a domain.
_sd_base() {   # <*.example.com | example.com>
    local d
    d=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    d="${d#\*.}"; d="${d%.}"
    validate_domain "$d" || return 1
    printf '%s\n' "$d"
}

# server.json holds the server's passwords: read whole, checked, then written.
_sd_store() {   # <base, or nothing to forget it>
    local sj
    sj=$(vault_read server.json 2>/dev/null) || { error "Could not read server.json"; return 1; }
    if [[ -n "${1:-}" ]]; then
        sj=$(jq -c --arg d "$1" '.server_domain = $d' <<< "$sj" 2>/dev/null) || sj=""
    else
        sj=$(jq -c 'del(.server_domain)' <<< "$sj" 2>/dev/null) || sj=""
    fi
    if [[ -z "$sj" ]] || ! jq -e 'type == "object"' <<< "$sj" >/dev/null 2>&1; then
        error "Could not update server.json — nothing was changed"
        return 1
    fi
    printf '%s\n' "$sj" | vault_write server.json
}

# The record has to be a wildcard: a name nobody made answers, and here.
_sd_dns_check() {   # <base>
    local base="$1" probe resolved
    if [[ "${ARG_skip_dns_check:-}" == "true" ]]; then
        info "DNS check skipped (--skip-dns-check): certificates and previews need *.${base} to reach this server"
        return 0
    fi
    panel_dns_check "${CIPI_WEBHOOKS_LABEL}.${base}" false || {
        echo -e "  ${DIM}The record to create is a wildcard: *.${base} → this server (A, and AAAA if it has one).${NC}"
        return 1
    }
    probe="cipi-$(generate_password 10 | tr '[:upper:]' '[:lower:]').${base}"
    resolved=$(dns_resolve_ips "$probe")
    if [[ -z "$resolved" ]]; then
        error "DNS: ${CIPI_WEBHOOKS_LABEL}.${base} resolves, but *.${base} is not a wildcard record (${probe} does not resolve)"
        echo -e "  ${DIM}Previews of a branch get a name of their own under ${base}: create *.${base} → this server,${NC}"
        echo -e "  ${DIM}then run the command again. Behind a proxy Cipi cannot see through: --skip-dns-check${NC}"
        return 1
    fi
    success "DNS: *.${base} is a wildcard"
    return 0
}

_sd_vhost_write() {   # <base>
    local host="${CIPI_WEBHOOKS_LABEL}.${1}"
    install -d -m 755 -o root -g root "$CIPI_WEBHOOKS_DIR"
    cat > "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" <<EOF
# Cipi — Git webhooks on the server's domain (cipi server domain).
# One location per app, in ${CIPI_WEBHOOKS_DIR}/<app>.conf: POST /<app> goes
# to Cipi's receiver in that app's own PHP-FPM pool. Written once — certbot
# adds the certificate to this file; what changes afterwards is the folder.
server {
    listen 80;
    listen [::]:80;
    server_name ${host};
    access_log /var/log/nginx/cipi-webhooks-access.log;
    error_log /var/log/nginx/cipi-webhooks-error.log;
    add_header X-Content-Type-Options "nosniff" always;
    client_max_body_size 2m;
    include ${CIPI_WEBHOOKS_DIR}/*.conf;
    location / { return 404; }
}
EOF
    ln -sf "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" "${CIPI_NGINX_ENABLED}/${CIPI_WEBHOOKS_VHOST}"
}

_sd_ssl_issue() {   # <base>
    local host="${CIPI_WEBHOOKS_LABEL}.${1}"
    local -a ca=()
    mapfile -t ca < <(certbot_ca_args)
    step "Certificate for ${host} ($(certbot_ca_label))..."
    if certbot --nginx -d "$host" "${ca[@]}" --cert-name "$host" --non-interactive --agree-tos \
        --register-unsafely-without-email --redirect >/dev/null 2>&1; then
        nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
        success "Certificate installed for ${host}"
        return 0
    fi
    warn "No certificate for ${host} yet: a Git provider calls https, so webhooks there fail until it is issued"
    echo -e "  ${DIM}Check that the name reaches this server on port 80, then: cipi server domain set *.${1}${NC}"
    return 1
}

_sd_has_cert() {   # <base>
    [[ -f "/etc/letsencrypt/live/${CIPI_WEBHOOKS_LABEL}.${1}/fullchain.pem" ]]
}

# The previews under the server's domain, one name per line.
_sd_previews() {
    vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.preview_of // "") != "") | .key' 2>/dev/null || true
}

# ── the endpoint of one app ──────────────────────────────────

_sd_receiver_install() {
    if [[ -f "${CIPI_LIB}/cipi-webhook.php" ]]; then
        install -d -m 755 -o root -g root "$(dirname "$CIPI_WEBHOOK_RECEIVER")"
        install -m 644 -o root -g root "${CIPI_LIB}/cipi-webhook.php" "$CIPI_WEBHOOK_RECEIVER"
        return 0
    fi
    [[ -f "$CIPI_WEBHOOK_RECEIVER" ]]
}

# A pool that exists only for the receiver: an Octane app has none of its
# own. On demand, two children at most, open_basedir limited to the app's
# home and the receiver — what a Node app has (lib/node.sh).
_sd_webhook_pool() {   # <app> <php version>
    local app="$1" v="$2"
    cat > "${CIPI_PHP_ETC}/${v}/fpm/pool.d/${app}.conf" <<EOF
[${app}]
; Cipi — webhook receiver only (Octane app). The site itself is served by Octane.
user = ${app}
group = ${app}
listen = /run/php/${app}.sock
listen.owner = ${app}
listen.group = www-data
listen.mode = 0660
pm = ondemand
pm.max_children = 2
pm.process_idle_timeout = 20s
pm.max_requests = 200
security.limit_extensions = .php
php_admin_value[open_basedir] = /home/${app}/:$(dirname "$CIPI_WEBHOOK_RECEIVER")/:/tmp/
php_admin_value[disable_functions] = exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec
php_admin_value[upload_max_filesize] = 2M
php_admin_value[post_max_size] = 2M
php_admin_flag[file_uploads] = off
php_admin_flag[log_errors] = on
php_admin_value[error_log] = /home/${app}/logs/webhook-error.log
$(fpm_pool_hardening "$v")
EOF
}

# The app's pool can run the receiver: it exists (an Octane app gets one for
# this alone) and its open_basedir lets it read the receiver's folder.
_sd_pool_ensure() {   # <app>
    local app="$1" v pool other dir
    v=$(app_get "$app" php)
    [[ -n "$v" && -d "${CIPI_PHP_ETC}/${v}/fpm/pool.d" ]] || return 1
    pool="${CIPI_PHP_ETC}/${v}/fpm/pool.d/${app}.conf"
    dir="$(dirname "$CIPI_WEBHOOK_RECEIVER")/"
    if [[ -n "$(app_get "$app" octane)" ]]; then
        # The receiver's pool of an Octane app, left under the PHP it had before.
        for other in "${CIPI_PHP_ETC}"/*/fpm/pool.d/"${app}".conf; do
            [[ -f "$other" && "$other" != "$pool" ]] || continue
            grep -q '^; Cipi — webhook receiver only' "$other" 2>/dev/null || continue
            rm -f "$other"
            other="${other#"${CIPI_PHP_ETC}"/}"; SD_FPM_RELOAD+=" ${other%%/*}"
        done
    fi
    if [[ ! -f "$pool" ]]; then
        _sd_webhook_pool "$app" "$v" || return 1
        SD_FPM_RELOAD+=" ${v}"
        return 0
    fi
    if grep -q '^php_admin_value\[open_basedir\] = ' "$pool" && ! grep -qE "^php_admin_value\[open_basedir\] = .*${dir}" "$pool"; then
        sed -i -E "/^php_admin_value\[open_basedir\] = /s|:?\$|:${dir}|" "$pool" || return 1
        SD_FPM_RELOAD+=" ${v}"
    fi
    return 0
}

_sd_location_write() {   # <app>
    install -d -m 755 -o root -g root "$CIPI_WEBHOOKS_DIR"
    cat > "${CIPI_WEBHOOKS_DIR}/${1}.conf" <<EOF
# ${1} — written by Cipi (cipi server domain). A Git provider's push, POST only.
location = /${1} {
    limit_except POST { deny all; }
    client_max_body_size 2m;
    fastcgi_pass unix:/run/php/${1}.sock;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME ${CIPI_WEBHOOK_RECEIVER};
    fastcgi_param CIPI_APP ${1};
}
EOF
}

# The endpoint of one app on the server's domain, in place — or gone, when
# the app has no webhook or the server no domain. Never fails the caller:
# what could not be done is said. What changed is left in SD_FPM_RELOAD and
# SD_NGINX_RELOAD for _sd_reload.
webhook_endpoint_ensure() {   # <app>
    local app="$1" conf="${CIPI_WEBHOOKS_DIR}/${1}.conf" before="" base
    base=$(server_domain)
    if [[ -z "$base" || -z "$(app_get "$app" webhook_token 2>/dev/null || true)" ]]; then
        if [[ -f "$conf" ]]; then rm -f "$conf"; SD_NGINX_RELOAD=true; fi
        return 0
    fi
    _sd_receiver_install || { warn "${app}: Cipi's webhook receiver is missing (${CIPI_LIB}/cipi-webhook.php)"; return 0; }
    _sd_pool_ensure "$app" || { warn "${app}: no PHP-FPM pool for the webhook receiver (PHP $(app_get "$app" php))"; return 0; }
    app_webhook_config_write "$app" || warn "${app}: could not write ~/.cipi/webhook.json"
    # Every other type has the deploy trigger in the crontab Cipi writes for it.
    if app_is_generic_php "$app"; then
        app_deploy_trigger_cron_ensure "$app" || warn "${app}: could not add the deploy trigger to its crontab — a push will not deploy"
    fi
    [[ -f "$conf" ]] && before=$(cat "$conf" 2>/dev/null || true)
    _sd_location_write "$app" || { warn "${app}: could not write ${conf}"; return 0; }
    [[ "$before" == "$(cat "$conf" 2>/dev/null || true)" ]] || SD_NGINX_RELOAD=true
    return 0
}

_sd_reload() {
    local v
    for v in $(printf '%s\n' $SD_FPM_RELOAD | sort -u); do
        [[ "$v" =~ ^[0-9]\.[0-9]$ ]] || continue
        reload_php_fpm "$v" 2>/dev/null || warn "Could not restart php${v}-fpm"
    done
    if [[ "$SD_NGINX_RELOAD" == true ]]; then
        reload_nginx || warn "nginx was not reloaded — the webhook endpoints load at the next reload"
    fi
    SD_FPM_RELOAD=""; SD_NGINX_RELOAD=false
}

# One app, with the reloads it needs: after create, edit, convert.
webhook_endpoint_sync_app() {   # <app>
    webhook_endpoint_ensure "$1"
    _sd_reload
}

# Every app.
webhook_endpoints_sync() {
    local app n=0
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || return 0
    while IFS= read -r app; do
        [[ -n "$app" ]] || continue
        webhook_endpoint_ensure "$app"
        [[ -f "${CIPI_WEBHOOKS_DIR}/${app}.conf" ]] && n=$((n + 1))
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null || true)
    # A location left by an app that is gone.
    local f name
    for f in "${CIPI_WEBHOOKS_DIR}"/*.conf; do
        [[ -f "$f" ]] || continue
        name="${f##*/}"; name="${name%.conf}"
        app_exists "$name" || { rm -f "$f"; SD_NGINX_RELOAD=true; }
    done
    _sd_reload
    SD_ENDPOINTS="$n"
}

# ── the provider's webhook, where a push should go now ───────
#
# The URL changes when the server gets or loses its domain, and when
# cipi/agent appears in (or leaves) the release of a Laravel app. A webhook
# Cipi registered is moved; one made by hand is said. Called where root is at
# work on the app: cipi deploy, cipi git refresh, cipi server domain. Returns
# 1 only when a webhook that should have moved could not be.
webhook_reconcile() {   # <app>
    local app="$1" want have token provider hook_id repository repo_id new_id legacy
    token=$(app_get "$app" webhook_token 2>/dev/null || true)
    [[ -n "$token" ]] || return 0
    [[ "$(app_get "$app" git_public)" == "true" ]] && return 0
    want=$(app_webhook_url "$app")
    if [[ -z "$want" ]]; then
        if app_is_generic_php "$app"; then _webhook_gone "$app"; fi
        return 0
    fi
    # A custom PHP app had no address before this one: it is added, not moved.
    if app_is_generic_php "$app" && [[ -z "$(app_get "$app" webhook_url)" ]]; then
        _webhook_register "$app"
        return
    fi
    have=$(app_get "$app" webhook_url)
    # An app from before this was recorded: what its provider has is the URL
    # on the app's own domain.
    legacy="https://$(domain_url_host "$(app_get "$app" domain)")/cipi/webhook"
    [[ -n "$have" ]] || have="$legacy"
    if [[ "$have" == "$want" ]]; then
        [[ -n "$(app_get "$app" webhook_url)" ]] || app_set "$app" webhook_url "$want"
        return 0
    fi
    repository=$(app_get "$app" repository)
    hook_id=$(app_get "$app" git_webhook_id)
    provider=$(app_get "$app" git_provider)
    declare -f _git_provider_ready >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    [[ -n "$provider" ]] || provider=$(_git_detect_provider "$repository")
    if [[ -n "$hook_id" && -n "$provider" ]] && _git_provider_webhooks "$provider" && _git_provider_ready "$provider"; then
        repo_id=$(_git_parse_repo "$provider" "$repository")
        _git_remove_webhook "$provider" "$repo_id" "$hook_id" 2>/dev/null || true
        if new_id=$(_git_add_webhook "$provider" "$repo_id" "$want" "$token" 2>&1) && [[ -n "$new_id" && "$new_id" != "null" ]]; then
            _git_app_set_id "$app" git_webhook_id "$new_id"
            app_set "$app" webhook_url "$want"
            success "${app}: $(_git_provider_label "$provider") webhook → ${want}"
            return 0
        fi
        warn "${app}: could not move the $(_git_provider_label "$provider") webhook to ${want} — $(_git_last_message "$new_id")"
        info "Once the token is right: cipi git refresh ${app}"
        return 1
    fi
    app_set "$app" webhook_url "$want"
    info "${app}: its webhook is now ${want} — change it on the Git provider (cipi app webhook show ${app})"
    return 0
}

# The webhook of an app put on its provider for the first time, or the URL to
# add by hand. 1 when the provider was asked and refused.
_webhook_register() {   # <app>
    local app="$1" url token repository provider label repo_id id new_id
    url=$(app_webhook_url "$app"); token=$(app_get "$app" webhook_token)
    [[ -n "$url" && -n "$token" ]] || return 0
    declare -f _git_provider_ready >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    repository=$(app_get "$app" repository)
    provider=$(_git_detect_provider "$repository")
    if [[ -n "$provider" ]] && ! _git_provider_webhooks "$provider"; then return 0; fi
    if [[ -z "$provider" ]] || ! _git_provider_ready "$provider"; then
        app_set "$app" webhook_url "$url"
        info "${app}: its webhook is ${url} — add it to the repository, with its secret (cipi app webhook show ${app})"
        return 0
    fi
    label=$(_git_provider_label "$provider")
    repo_id=$(_git_parse_repo "$provider" "$repository")
    # One left there with this address would start every deploy twice.
    for id in $(_git_find_webhook_ids "$provider" "$repo_id" "$url" 2>/dev/null || true); do
        _git_remove_webhook "$provider" "$repo_id" "$id" 2>/dev/null || true
    done
    if new_id=$(_git_add_webhook "$provider" "$repo_id" "$url" "$token" 2>&1) && [[ -n "$new_id" && "$new_id" != "null" ]]; then
        app_set "$app" git_provider "$provider"
        _git_app_set_id "$app" git_webhook_id "$new_id"
        app_set "$app" webhook_url "$url"
        success "${app}: ${label} webhook → ${url}"
        return 0
    fi
    warn "${app}: could not add the webhook to ${label} — $(_git_last_message "$new_id")"
    info "Once the token is right: cipi git refresh ${app}. By hand: cipi app webhook show ${app}"
    return 1
}

# The server's domain went, and with it the only address of a custom PHP
# app's webhook: off its provider, or said. Its secret stays, for the next one.
_webhook_gone() {   # <app>
    local app="$1" had hook_id provider
    had=$(app_get "$app" webhook_url); hook_id=$(app_get "$app" git_webhook_id)
    [[ -n "$had" || -n "$hook_id" ]] || return 0
    provider=$(app_get "$app" git_provider)
    declare -f _git_provider_ready >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    if [[ -n "$hook_id" && -n "$provider" ]] && _git_provider_ready "$provider"; then
        _git_remove_webhook "$provider" "$(_git_parse_repo "$provider" "$(app_get "$app" repository)")" "$hook_id" 2>/dev/null || true
        info "${app}: its webhook was taken off $(_git_provider_label "$provider") — a push no longer deploys it: cipi deploy ${app}"
    else
        info "${app}: a push no longer deploys it — remove ${had:-its webhook} from the repository, and deploy with: cipi deploy ${app}"
    fi
    app_unset "$app" webhook_url; app_unset "$app" git_webhook_id
}

# A webhook for a custom PHP app that has none yet: a secret, the endpoint on
# the server's domain, the deploy trigger, the provider's webhook.
webhook_generic_enable() {   # <app>
    local app="$1"
    step "Webhook of '${app}' on the server's domain..."
    app_set "$app" webhook_token "$(generate_token)"
    webhook_endpoint_sync_app "$app"
    success "$(app_webhook_url "$app")"
    webhook_reconcile "$app" || true
}

# The custom PHP apps a push could deploy and does not, one per line: they
# have a repository of one's own, and no webhook yet.
_webhook_generic_without() {
    local app
    while IFS= read -r app; do
        [[ -n "$app" ]] || continue
        if app_is_generic_php "$app"; then printf '%s\n' "$app"; fi
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.custom // false) == true and (.value.repository // "") != ""
        and (.value.git_public // false) != true and (.value.webhook_token // "") == "") | .key' 2>/dev/null || true)
    return 0
}

# ── cipi server domain … ─────────────────────────────────────

server_domain_set() {
    local arg="" a
    for a in "$@"; do [[ "$a" == --* ]] || { arg="$a"; break; }; done
    unset ARG_no_ssl ARG_skip_dns_check
    parse_args "$@"
    [[ -n "$arg" ]] || { error "Usage: cipi server domain set <*.example.com> [--no-ssl] [--skip-dns-check]"; exit 1; }
    local base cur host
    base=$(_sd_base "$arg") || { error "Invalid domain '${arg}'. A wildcard record that points here: *.example.com, or *.cipi.example.com"; exit 1; }
    host="${CIPI_WEBHOOKS_LABEL}.${base}"
    cur=$(server_domain)
    if [[ -n "$cur" && "$cur" != "$base" ]]; then
        local previews; previews=$(_sd_previews | paste -sd, - | sed 's/,/, /g')
        if [[ -n "$previews" ]]; then
            error "The server's domain is ${cur}, and previews live under it: ${previews}"
            echo -e "  ${DIM}Delete them first (cipi preview delete <name>), then set the new domain.${NC}"
            exit 1
        fi
    fi
    if domain_is_used_by_other_app "$host"; then
        error "${host} is a domain of app '${DOMAIN_USED_BY_APP}': Cipi needs that name for the webhooks"
        exit 1
    fi
    if domain_is_used_by_panel "$host"; then
        error "${host} is used by ${DOMAIN_USED_BY_PANEL}: Cipi needs that name for the webhooks"
        exit 1
    fi
    command -v nginx >/dev/null 2>&1 || { error "nginx is not installed"; exit 1; }

    echo ""; info "Server domain: *.${base}"; echo ""
    [[ "${ARG_no_ssl:-}" == "true" ]] || _sd_dns_check "$base" || exit 1

    # The vhost of the domain before: its certificate goes with it.
    if [[ -n "$cur" && "$cur" != "$base" ]]; then
        rm -f "${CIPI_NGINX_ENABLED}/${CIPI_WEBHOOKS_VHOST}" "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}"
        certbot delete --cert-name "${CIPI_WEBHOOKS_LABEL}.${cur}" --non-interactive >/dev/null 2>&1 || true
    fi
    _sd_store "$base" || exit 1
    success "Saved"

    step "Webhook endpoint (${host})..."
    # Written once: certbot's lines are in it afterwards.
    if [[ ! -f "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" ]] || ! grep -q "server_name ${host};" "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}"; then
        _sd_vhost_write "$base"
    else
        ln -sf "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" "${CIPI_NGINX_ENABLED}/${CIPI_WEBHOOKS_VHOST}"
    fi
    SD_NGINX_RELOAD=true
    SD_ENDPOINTS=0
    webhook_endpoints_sync
    success "Webhook endpoint ready — ${SD_ENDPOINTS:-0} app(s)"

    if [[ "${ARG_no_ssl:-}" == "true" ]]; then
        info "No certificate requested (--no-ssl): Git providers call https — run the command again without it"
    elif _sd_has_cert "$base" && grep -q 'listen 443' "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" 2>/dev/null; then
        success "Certificate for ${host} already installed"
    else
        _sd_ssl_issue "$base" || true
    fi

    # Webhooks Cipi registered follow; the ones made by hand are named.
    local app
    while IFS= read -r app; do
        [[ -n "$app" ]] || continue
        webhook_reconcile "$app" || true
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.webhook_token // "") != "") | .key' 2>/dev/null || true)

    _sd_cron_write
    log_action "SERVER DOMAIN SET: ${base}"
    echo ""
    echo -e "  ${BOLD}Webhooks${NC}   ${CYAN}https://${host}/<app>${NC}  ${DIM}— no cipi/agent needed; where the agent is, it comes first${NC}"
    # Custom PHP apps from before: a push did not deploy them, and does not
    # start to because the server has a domain.
    local without; without=$(_webhook_generic_without | paste -sd' ' -)
    if [[ -n "$without" ]]; then
        echo -e "  ${BOLD}Custom PHP${NC} ${DIM}a push does not deploy these yet:${NC} ${without// /, }"
        echo -e "             ${DIM}to turn it on, for each:${NC} ${CYAN}cipi app webhook auto <app> on${NC}"
    fi
    if ! panel_domain api >/dev/null 2>&1; then
        echo -e "  ${BOLD}API${NC}        ${DIM}not installed — cipi api suggests${NC} ${CYAN}api.${base}${NC}"
    fi
    echo -e "  ${BOLD}Previews${NC}   ${DIM}cipi preview create <app> <branch> →${NC} ${CYAN}<app>-<branch>-<random>.${base}${NC}"
    echo ""
}

server_domain_remove() {
    unset ARG_yes ARG_force
    parse_args "$@"
    local base previews
    base=$(server_domain)
    [[ -n "$base" ]] || { info "No server domain is set"; return 0; }
    previews=$(_sd_previews | paste -sd, - | sed 's/,/, /g')
    if [[ -n "$previews" ]]; then
        error "Previews live under ${base}: ${previews}"
        echo -e "  ${DIM}Delete them first: cipi preview delete <name>${NC}"
        exit 1
    fi
    if [[ "${ARG_yes:-}" != "true" && "${ARG_force:-}" != "true" ]]; then
        echo ""; warn "The webhooks on ${CIPI_WEBHOOKS_LABEL}.${base} stop answering. A Laravel app without cipi/agent and a custom PHP app no longer deploy on push."
        confirm "Remove the server domain ${base}?" || { info "Cancelled"; return 0; }
    fi
    _sd_store "" || exit 1
    rm -f "${CIPI_NGINX_ENABLED}/${CIPI_WEBHOOKS_VHOST}" "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}"
    rm -rf "${CIPI_WEBHOOKS_DIR:?}"
    reload_nginx || true
    certbot delete --cert-name "${CIPI_WEBHOOKS_LABEL}.${base}" --non-interactive >/dev/null 2>&1 || true
    # Back to the app's own domain, where there is something to answer.
    local app
    while IFS= read -r app; do
        [[ -n "$app" ]] || continue
        webhook_reconcile "$app" || true
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.webhook_token // "") != "") | .key' 2>/dev/null || true)
    rm -f /etc/cron.d/cipi-preview
    log_action "SERVER DOMAIN REMOVED: ${base}"
    success "Server domain removed"
}

_sd_cron_write() {
    [[ -d /etc/cron.d ]] || return 0
    cat > /etc/cron.d/cipi-preview <<'EOF'
# Cipi — previews of a branch (cipi preview): one whose branch was deleted
# from its repository is removed, with its host and its database.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/local/bin/cipi preview sweep --cron >> /var/log/cipi/preview.log 2>&1
EOF
    chmod 644 /etc/cron.d/cipi-preview
}

_sd_status_json() {
    local base host cert=false api="" https=false
    base=$(server_domain)
    if [[ -z "$base" ]]; then
        jq -n '{configured: false, domain: null, wildcard: null, webhooks: null, api_suggestion: null, previews: []}'
        return 0
    fi
    host="${CIPI_WEBHOOKS_LABEL}.${base}"
    _sd_has_cert "$base" && cert=true
    grep -q 'listen 443' "${CIPI_NGINX_AVAILABLE}/${CIPI_WEBHOOKS_VHOST}" 2>/dev/null && https=true
    api=$(panel_domain api 2>/dev/null || true)
    local endpoints previews
    endpoints=$(find "$CIPI_WEBHOOKS_DIR" -maxdepth 1 -name '*.conf' -printf '%f\n' 2>/dev/null | sed 's/\.conf$//' | sort | jq -R . | jq -sc . 2>/dev/null) || endpoints="[]"
    [[ -n "$endpoints" ]] || endpoints="[]"
    previews=$(vault_read apps.json 2>/dev/null | jq -c '[to_entries[] | select((.value.preview_of // "") != "")
        | {name: .key, app: .value.preview_of, branch: (.value.branch // ""), domain: (.value.domain // "")}]' 2>/dev/null) || previews="[]"
    [[ -n "$previews" ]] || previews="[]"
    jq -n --arg base "$base" --arg host "$host" --argjson cert "$cert" --argjson https "$https" --arg api "$api" \
        --argjson endpoints "$endpoints" --argjson previews "$previews" '{
        configured: true,
        domain: $base,
        wildcard: ("*." + $base),
        webhooks: {host: $host, url: ("https://" + $host + "/<app>"), certificate: $cert, https: $https, apps: $endpoints},
        api_suggestion: ("api." + $base),
        api_domain: (if $api == "" then null else $api end),
        preview_pattern: ("<app>-<branch>-<random>." + $base),
        previews: $previews
    }'
}

server_domain_status() {
    unset ARG_json
    parse_args "$@"
    if [[ "${ARG_json:-}" == "true" ]]; then _sd_status_json; return 0; fi
    local base host
    base=$(server_domain)
    echo -e "\n${BOLD}Server domain${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ -z "$base" ]]; then
        echo -e "  ${DIM}Not set.${NC}"
        echo ""
        server_domain_advice
        echo -e "              ${DIM}It also names the API (api.example.com) and the previews of a branch (cipi preview).${NC}"
        echo ""
        return 0
    fi
    host="${CIPI_WEBHOOKS_LABEL}.${base}"
    printf "  %-12s ${CYAN}*.%s${NC}\n" "Wildcard" "$base"
    printf "  %-12s ${CYAN}https://%s/<app>${NC}  %b\n" "Webhooks" "$host" \
        "$(_sd_has_cert "$base" && echo "${GREEN}certificate ✓${NC}" || echo "${YELLOW}no certificate — cipi server domain set *.${base}${NC}")"
    local api; api=$(panel_domain api 2>/dev/null || true)
    if [[ -n "$api" ]]; then printf "  %-12s ${CYAN}%s${NC}\n" "API" "$api"
    else printf "  %-12s ${DIM}not installed — cipi api suggests${NC} ${CYAN}api.%s${NC}\n" "API" "$base"; fi
    local n; n=$(_sd_previews | grep -c . || true)
    printf "  %-12s ${CYAN}%s${NC}  ${DIM}<app>-<branch>-<random>.%s — cipi preview list${NC}\n" "Previews" "${n:-0}" "$base"
    echo ""
}

server_command() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        domain)
            local act="${1:-status}"
            case "$act" in
                set)            shift || true; server_domain_set "$@" ;;
                remove|unset)   shift || true; server_domain_remove "$@" ;;
                status|show)    shift || true; server_domain_status "$@" ;;
                sync)
                    [[ -n "$(server_domain)" ]] || { error "No server domain is set: cipi server domain set <*.example.com>"; exit 1; }
                    SD_NGINX_RELOAD=true; webhook_endpoints_sync
                    success "Webhook endpoints written again — ${SD_ENDPOINTS:-0} app(s)" ;;
                --json)         server_domain_status "$@" ;;
                \*.*|*.*)       server_domain_set "$@" ;;
                *) error "Unknown: cipi server domain ${act}"; echo "Use: cipi server domain [status [--json]] | set <*.example.com> [--no-ssl] [--skip-dns-check] | remove [--yes] | sync"; exit 1 ;;
            esac ;;
        ip)     server_ip_command "$@" ;;
        status|"") show_status ;;
        *) error "Unknown: cipi server ${sub}"; echo "Use: cipi server domain [status|set|remove|sync] | cipi server ip [<address>|auto]"; exit 1 ;;
    esac
}

# ── cipi server ip ───────────────────────────────────────────

# The address this server is reached at. Cipi finds it by itself — what the
# outside sees, or the server's own address on a private network — and that
# is wrong in one case only the operator can know: a server behind a NAT
# gateway or a load balancer, where the address the outside sees belongs to
# something else. `cipi server ip <address>` says which one it is (what the
# credentials, the DNS checks and the summaries then show); `auto` goes back
# to finding it.
server_ip_command() {
    local arg="${1:-}"
    case "$arg" in
        ""|status|show|--json)
            local declared public internal
            declared=$(server_declared_ip); public=$(server_public_ip); internal=$(server_internal_ip)
            if [[ "$arg" == "--json" || "${2:-}" == "--json" ]]; then
                jq -n --arg d "$declared" --arg p "$public" --arg i "$internal" --arg ip "$(server_ip)" \
                    '{ip: (if $ip == "" then null else $ip end), declared: (if $d == "" then null else $d end),
                      public: (if $p == "" then null else $p end), internal: (if $i == "" then null else $i end)}'
                return 0
            fi
            printf "  %-14s ${CYAN}%s${NC}\n" "Server IP" "$(ip=$(server_ip); echo "${ip:-unknown}")"
            printf "  %-14s ${CYAN}%s${NC}\n" "Declared" "${declared:-— (found by Cipi)}"
            printf "  %-14s ${CYAN}%s${NC}\n" "Public" "${public:-— (none found: no way out to ask, or a private network)}"
            printf "  %-14s ${CYAN}%s${NC}\n" "Internal" "${internal:-—}"
            if [[ -z "$declared" && -n "$public" && -n "$internal" && "$public" != "$internal" ]] \
               && ! grep -Fxq "$public" <<< "$(server_local_ips)"; then
                echo -e "  ${DIM}The public address is not on an interface of this server (a cloud's public address, or a NAT).${NC}"
                echo -e "  ${DIM}If it is not this server's own — a shared gateway — say which one is: cipi server ip <address>${NC}"
            fi
            ;;
        auto|unset|remove)
            local tmp; tmp=$(mktemp)
            vault_read server.json | jq 'del(.server_ip)' > "$tmp" && vault_write server.json < "$tmp"; rm -f "$tmp"
            log_action "SERVER IP: auto"
            success "Server IP → found by Cipi ($(ip=$(server_ip); echo "${ip:-unknown}"))"
            ;;
        *)
            ip4_valid "$arg" || { error "Not an IPv4 address: ${arg}"; echo "Use: cipi server ip [<address>|auto]"; exit 1; }
            local tmp; tmp=$(mktemp)
            vault_read server.json | jq --arg ip "$arg" '.server_ip = $ip' > "$tmp" && vault_write server.json < "$tmp"; rm -f "$tmp"
            log_action "SERVER IP: ${arg}"
            success "Server IP → ${arg} (declared)"
            ;;
    esac
}

# ── cipi app webhook show|auto|rotate ────────────────────────

# Why an app has no webhook to speak of — nothing when it has one.
_webhook_unavailable() {   # <app>
    local app="$1" repository provider
    repository=$(app_get "$app" repository)
    if [[ -z "$repository" && -z "$(app_get "$app" webhook_token)" ]]; then
        echo "the app has no Git repository"
        return 0
    fi
    if [[ "$(app_get "$app" git_public)" == "true" ]]; then
        echo "the repository is public and not yours: nobody but its owner can add a webhook to it — deploy by hand"
        return 0
    fi
    if app_is_generic_php "$app"; then
        if [[ -z "$(server_domain)" ]]; then
            echo "a custom PHP app has its webhook on the server's domain, and this server has none (cipi server domain set *.example.com)"
            return 0
        elif [[ -z "$(app_get "$app" webhook_token)" ]]; then
            echo "it is not turned on for this app (cipi app webhook auto ${app} on)"
            return 0
        fi
    elif [[ -z "$(app_get "$app" webhook_token)" ]]; then
        echo "the app has no webhook secret"
        return 0
    fi
    declare -f _git_detect_provider >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    provider=$(_git_detect_provider "$repository")
    if [[ -n "$provider" ]] && ! _git_provider_webhooks "$provider"; then
        echo "$(_git_provider_label "$provider") has no HTTP webhook for a repository — deploy by hand"
    fi
    return 0
}

_webhook_show_json() {   # <app>
    local app="$1" why mode url token provider hook_id registered_url agent=false auto=true base in_sync=true
    why=$(_webhook_unavailable "$app")
    mode=$(app_webhook_mode "$app")
    url=$(app_webhook_url "$app")
    token=$(app_get "$app" webhook_token)
    provider=$(app_get "$app" git_provider)
    hook_id=$(app_get "$app" git_webhook_id)
    registered_url=$(app_get "$app" webhook_url)
    app_has_agent "$app" && agent=true
    app_webhook_auto_on "$app" || auto=false
    base=$(server_domain)
    [[ -z "$registered_url" || "$registered_url" == "$url" ]] || in_sync=false
    # A Laravel app on its own domain is answered by the agent alone.
    local ready=true needs=""
    if [[ "$mode" == "agent" && "$agent" != true ]]; then
        ready=false; needs="cipi/agent in the app (composer require cipi/agent), or a server domain (cipi server domain set)"
    fi
    if [[ "$mode" == "server" ]] && ! _sd_has_cert "$base"; then
        ready=false; needs="a certificate for ${CIPI_WEBHOOKS_LABEL}.${base} (cipi server domain set *.${base})"
    fi
    # A custom PHP app without a webhook that "auto on" gives one: the panel
    # offers the switch where there is one to turn.
    local can_enable=false
    if [[ -z "$token" && -n "$base" && -n "$(app_get "$app" repository)" && "$(app_get "$app" git_public)" != "true" ]] && app_is_generic_php "$app"; then can_enable=true; fi
    jq -n --arg app "$app" --arg why "$why" --arg mode "$mode" --arg url "$url" --arg token "$token" --argjson can_enable "$can_enable" \
        --arg branch "$(app_get "$app" branch)" --arg provider "$provider" --arg hook "$hook_id" \
        --arg registered_url "$registered_url" --argjson agent "$agent" --argjson auto "$auto" \
        --arg base "$base" --argjson in_sync "$in_sync" --argjson ready "$ready" --arg needs "$needs" \
        --argjson public "$([[ "$(app_get "$app" git_public)" == "true" ]] && echo true || echo false)" '{
        app: $app,
        available: ($why == ""),
        reason: (if $why == "" then null else $why end),
        mode: $mode,
        url: (if $url == "" or $why != "" then null else $url end),
        token: (if $token == "" then null else $token end),
        branch: (if $branch == "" then null else $branch end),
        auto: $auto,
        agent: $agent,
        ready: ($why == "" and $ready),
        needs: (if $needs == "" then null else $needs end),
        server_domain: (if $base == "" then null else $base end),
        provider: (if $provider == "" then null else $provider end),
        registered: ($hook != ""),
        hook_id: (if $hook == "" then null else $hook end),
        registered_url: (if $registered_url == "" then null else $registered_url end),
        in_sync: $in_sync,
        public: $public,
        can_enable: $can_enable
    }'
}

app_webhook_show() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app webhook show <app> [--json]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    unset ARG_json
    parse_args "$@"
    local j; j=$(_webhook_show_json "$app")
    if [[ "${ARG_json:-}" == "true" ]]; then printf '%s\n' "$j"; return 0; fi
    echo -e "\n${BOLD}Webhook of '${app}'${NC}"
    if [[ "$(jq -r '.available' <<< "$j")" != "true" ]]; then
        echo -e "  ${YELLOW}Not available${NC}: $(jq -r '.reason' <<< "$j")"
        echo -e "  ${DIM}Deploy with: cipi deploy ${app}${NC}"
        echo ""
        if app_is_generic_php "$app" && [[ -n "$(app_get "$app" repository)" && "$(jq -r '.public' <<< "$j")" != "true" && -z "$(server_domain)" ]]; then
            server_domain_advice; echo ""
        fi
        return 0
    fi
    local mode; mode=$(jq -r '.mode' <<< "$j")
    printf "  %-10s ${CYAN}%s${NC}\n" "URL" "$(jq -r '.url' <<< "$j")"
    case "$mode" in
        agent)  printf "  %-10s %s\n" "Answered" "by cipi/agent, in the app$([[ "$(jq -r '.agent' <<< "$j")" == "true" ]] || echo " — not in its release yet")" ;;
        server) printf "  %-10s %s\n" "Answered" "by Cipi, on the server's domain (no cipi/agent needed)" ;;
        app)    printf "  %-10s %s\n" "Answered" "by Cipi, on the app's domain" ;;
    esac
    printf "  %-10s ${CYAN}%s${NC}\n" "Secret" "$(jq -r '.token' <<< "$j")"
    if [[ "$(jq -r '.auto' <<< "$j")" == "true" ]]; then
        printf "  %-10s ${GREEN}on${NC} — a push to '%s' deploys  ${DIM}(off: cipi app webhook auto %s off)${NC}\n" "Automatic" "$(jq -r '.branch // "main"' <<< "$j")" "$app"
    else
        printf "  %-10s ${YELLOW}off${NC} — a push is ignored; deploy with: cipi deploy %s  ${DIM}(on: cipi app webhook auto %s on)${NC}\n" "Automatic" "$app" "$app"
    fi
    if [[ "$(jq -r '.registered' <<< "$j")" == "true" ]]; then
        printf "  %-10s ${GREEN}%s ✓${NC} ${DIM}(hook %s)${NC}\n" "Provider" "$(jq -r '.provider' <<< "$j")" "$(jq -r '.hook_id' <<< "$j")"
        [[ "$(jq -r '.in_sync' <<< "$j")" == "true" ]] || echo -e "             ${YELLOW}registered at $(jq -r '.registered_url' <<< "$j")${NC} ${DIM}— move it: cipi git refresh ${app}${NC}"
    else
        printf "  %-10s ${DIM}%s${NC}\n" "Provider" "not registered by Cipi — add the URL and the secret to the repository (push events), or save a token: cipi git status"
    fi
    [[ "$(jq -r '.ready' <<< "$j")" == "true" ]] || echo -e "  ${YELLOW}Needs${NC}      $(jq -r '.needs' <<< "$j")"
    echo ""
    if [[ -z "$(server_domain)" ]]; then server_domain_advice; echo ""; fi
}

app_webhook_auto_set() {
    local app="${1:-}" state="${2:-}"
    [[ -z "$app" || -z "$state" ]] && { error "Usage: cipi app webhook auto <app> on|off"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    case "$state" in
        on|enable|true)   state=on ;;
        off|disable|false) state=off ;;
        *) error "Usage: cipi app webhook auto <app> on|off"; exit 1 ;;
    esac
    # A custom PHP app from before the server had its domain, or from before
    # Cipi gave it a webhook: "on" is what makes it one.
    if [[ "$state" == "on" && -z "$(app_get "$app" webhook_token)" && -n "$(server_domain)" && -n "$(app_get "$app" repository)" ]] \
        && [[ "$(app_get "$app" git_public)" != "true" ]] && app_is_generic_php "$app"; then
        webhook_generic_enable "$app"
    fi
    local why; why=$(_webhook_unavailable "$app")
    [[ -z "$why" ]] || { error "'${app}' has no webhook: ${why}"; exit 1; }
    if [[ "$state" == "off" ]]; then app_set "$app" webhook_auto off; else app_unset "$app" webhook_auto; fi
    app_webhook_config_write "$app" || { error "Could not write ~/.cipi/webhook.json of '${app}'"; exit 1; }
    log_action "WEBHOOK AUTO: $app $state"
    if [[ "$state" == "off" ]]; then
        success "Automatic deploys off for '${app}': a push is ignored. Deploy with: cipi deploy ${app}"
    else
        success "Automatic deploys on for '${app}': a push to '$(app_get "$app" branch)' deploys"
    fi
}

# A new secret, for every type of app, whether Cipi registered the webhook
# or somebody did by hand. Prints WEBHOOK_URL / WEBHOOK_TOKEN / WEBHOOK_ID /
# WEBHOOK_ROTATED / WEBHOOK_REGISTERED lines for the API, as recreate does.
app_webhook_rotate() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi app webhook rotate <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local why; why=$(_webhook_unavailable "$app")
    if [[ -n "$why" && -z "$(app_get "$app" webhook_token)" ]]; then error "'${app}' has no webhook: ${why}"; exit 1; fi
    declare -f _git_provider_ready >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"

    local wt url repository provider hook_id repo_id new_id="" registered=false
    wt=$(generate_token)
    step "New webhook secret..."
    app_set "$app" webhook_token "$wt"
    app_webhook_config_write "$app" || warn "Could not write ~/.cipi/webhook.json"
    # cipi/agent reads it from the app's .env.
    if [[ "$(app_get "$app" custom)" != "true" && -f "/home/${app}/shared/.env" ]]; then
        _git_env_webhook_token "$app" "$wt" || warn "Could not write CIPI_WEBHOOK_TOKEN to shared/.env"
    fi
    success "Secret saved"

    url=$(app_webhook_url "$app")
    repository=$(app_get "$app" repository)
    provider=$(app_get "$app" git_provider); [[ -n "$provider" ]] || provider=$(_git_detect_provider "$repository")
    hook_id=$(app_get "$app" git_webhook_id)
    if [[ -z "$why" && -n "$provider" ]] && _git_provider_webhooks "$provider" && _git_provider_ready "$provider"; then
        step "$(_git_provider_label "$provider") webhook..."
        repo_id=$(_git_parse_repo "$provider" "$repository")
        [[ -n "$hook_id" ]] && { _git_remove_webhook "$provider" "$repo_id" "$hook_id" 2>/dev/null || true; }
        if new_id=$(_git_add_webhook "$provider" "$repo_id" "$url" "$wt" 2>&1) && [[ -n "$new_id" && "$new_id" != "null" ]]; then
            app_set "$app" git_provider "$provider"
            _git_app_set_id "$app" git_webhook_id "$new_id"
            app_set "$app" webhook_url "$url"
            registered=true
            success "$(_git_provider_label "$provider") webhook has the new secret"
        else
            warn "Could not update the $(_git_provider_label "$provider") webhook: $(_git_last_message "$new_id")"
            new_id=""
        fi
    fi
    if [[ "$registered" != true && -z "$why" ]]; then
        warn "The Git provider still has the old secret: pushes are refused until it has the new one"
        echo -e "  ${DIM}Set it in the repository's webhook (${url}), or save a token and run: cipi git refresh ${app}${NC}"
    fi
    if [[ "$(app_get "$app" custom)" != "true" ]] && app_has_agent "$app"; then
        info "cipi/agent reads the secret from the app's configuration: a cached one (artisan optimize) has it after the next deploy"
    fi
    log_action "WEBHOOK SECRET ROTATED: $app registered=${registered}"
    echo "WEBHOOK_URL: ${url}"
    echo "WEBHOOK_TOKEN: ${wt}"
    echo "WEBHOOK_ID: ${new_id}"
    echo "WEBHOOK_ROTATED: true"
    echo "WEBHOOK_REGISTERED: ${registered}"
}
