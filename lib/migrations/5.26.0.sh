#!/bin/bash
#############################################
# Cipi Migration 5.26.0
#
#  1. Octane apps. A deploy restarts the Octane server on the release that
#     went live, and nginx answered 502 until the new process listened. The
#     vhost of each Octane app is written again: it proxies to an upstream,
#     Octane first and the app's PHP-FPM pool as its backup
#     (/etc/nginx/conf.d/cipi-octane-app-<app>.conf), which answers with the
#     same release while Octane restarts. The octane:reload hook after the
#     restart goes from deploy.php: it reloaded a server that was starting.
#     nginx -t refuses the new vhosts: every one of them is put back.
#  2. Apps deployed in releases with PHP's recipes (Laravel, Octane, Symfony,
#     WordPress, Laravel Rust, Laravel Go): deploy.php gets cipi:shared-dirs
#     (lib/deployer/shared.php) — the directories an app shares beyond its
#     type (cipi app edit --shared-dirs) and the SQLite guard — and
#     ~/.deployer/shared.json is written. Nothing is shared that was not:
#     the list is empty until it is set.
#  3. Crontabs: every `schedule:run` line Cipi wrote records when it ended and
#     how (~/logs/.schedule-last), for `cipi app status`.
#  4. The panel's sudoers: `cipi app status`.
#
# Nothing restarts and nothing is deployed. A deploy.php edited by hand is
# left as it is and named.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.26.0 — Octane behind PHP-FPM, shared directories, scheduler heartbeat..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

if [[ ! -f "${CIPI_CONFIG}/apps.json" ]]; then
    echo "  no apps"
    echo "Migration 5.26.0 complete"
    exit 0
fi
# shellcheck source=/dev/null
source "${CIPI_LIB}/app.sh"

apps_json=$(vault_read apps.json 2>/dev/null || echo '{}')

# ── 1. Octane ────────────────────────────────────────────────
octane_apps=$(jq -r 'to_entries[] | select((.value.octane // "") != "" and (.value.octane_port // "") != "") | .key' <<< "$apps_json" 2>/dev/null || true)
if [[ -n "$octane_apps" ]]; then
    bk=$(mktemp -d /tmp/cipi-mig-5260.XXXXXX)
    done_apps=()
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        id "$a" &>/dev/null || continue
        [[ -f "/etc/nginx/sites-available/${a}" ]] && cp -p "/etc/nginx/sites-available/${a}" "${bk}/${a}.vhost"
        if _create_nginx_vhost "$a" "$(app_get "$a" domain)" "$(app_get "$a" php)" >/dev/null 2>&1; then
            done_apps+=("$a")
        else
            echo "  WARNING: ${a}: vhost not written again (cipi app edit ${a} --domain=$(app_get "$a" domain) does it)"
        fi
        # The reload after the restart, out of the recipe.
        df="/home/${a}/.deployer/deploy.php"
        if [[ -f "$df" ]] && app_read "$a" "$df" 2>/dev/null | grep -qx "after('deploy:symlink', 'octane:reload');"; then
            app_sed "$a" "$df" "/^after('deploy:symlink', 'octane:reload');\$/d" 2>/dev/null \
                || echo "  WARNING: ${a}: octane:reload left in ${df}"
        fi
    done <<< "$octane_apps"
    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        (( ${#done_apps[@]} )) && echo "  Octane: ${#done_apps[@]} app(s) answered by PHP-FPM while Octane restarts (${done_apps[*]})"
    else
        for a in ${done_apps[@]+"${done_apps[@]}"}; do
            [[ -f "${bk}/${a}.vhost" ]] && cp -p "${bk}/${a}.vhost" "/etc/nginx/sites-available/${a}"
            nginx_octane_upstream_remove "$a"
        done
        nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1 || true
        echo "  WARNING: nginx -t refused the new Octane vhosts — every one was put back (check: nginx -t)"
    fi
    rm -rf "$bk"
fi

# ── 2. shared directories ────────────────────────────────────
n=0
while IFS= read -r a; do
    [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    id "$a" &>/dev/null || continue
    [[ -f "/home/${a}/.deployer/deploy.php" ]] || continue
    rc=0
    deployer_shared_ensure_hook "$a" || rc=$?
    case "$rc" in
        0) shared_dirs_recipe_write "$a" >/dev/null 2>&1 || true; n=$((n + 1)) ;;
        1) echo "  ${a}: deploy.php not updated (edited by hand?) — written again by: $(deployer_recipe_again_cmd "$a" 2>/dev/null || echo "cipi app deploy-config ${a} --regenerate")" ;;
    esac
done < <(jq -r 'keys[]' <<< "$apps_json" 2>/dev/null || true)
(( n > 0 )) && echo "  deploy.php: ${n} app(s) can share more directories (cipi app edit <app> --shared-dirs=…) and stop a deploy that would lose a SQLite file"

# ── 3. scheduler heartbeat ───────────────────────────────────
n=0
while IFS= read -r a; do
    [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    id "$a" &>/dev/null || continue
    cur=$(crontab -u "$a" -l 2>/dev/null || true)
    grep -qE 'schedule:run >> /dev/null 2>&1$' <<< "$cur" || continue
    hb=$(schedule_heartbeat "/home/${a}")
    new=$(while IFS= read -r line; do
        if [[ "$line" =~ ^[^#].*schedule:run\ \>\>\ /dev/null\ 2\>\&1$ ]]; then printf '%s%s\n' "$line" "$hb"; else printf '%s\n' "$line"; fi
    done <<< "$cur")
    printf '%s\n' "$new" | crontab -u "$a" - && n=$((n + 1))
done < <(jq -r 'keys[]' <<< "$apps_json" 2>/dev/null || true)
(( n > 0 )) && echo "  crontab: ${n} scheduler(s) record their last run (cipi app status <app>)"

# ── 4. the panel ─────────────────────────────────────────────
if [[ -f "${CIPI_LIB}/cipi-api-sudoers.sh" ]]; then
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cipi-api-sudoers.sh"
    if _cipi_panel_installed 2>/dev/null; then
        write_cipi_api_sudoers && echo "  wrote /etc/sudoers.d/cipi-api — the panel may also run: app status" \
            || echo "  WARNING: /etc/sudoers.d/cipi-api kept as it was — the panel cannot read app status until it is rewritten"
    fi
fi
_update_apps_public 2>/dev/null || true

echo "Migration 5.26.0 complete"
