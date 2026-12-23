#!/bin/bash
#############################################
# Cipi Migration 6.1.0
#
#  1. cipi api access-commands (cipi-sh/gui#50).
#  From 6.1.0 the commands that give access to the server — an SSH key of the
#  cipi user, an app sent to another server, a mesh network joined, a backup
#  destination, the backup key — are the panel's only while that is on. A
#  panel installed from now on starts with them off. One that is here already
#  keeps them on, so that nothing it does stops working by updating: "on kept"
#  in /etc/cipi/panel-access. `kept` says that the update wrote it, not a
#  person: `cipi pending` (and its mail) asks for a choice until somebody runs
#  sudo cipi api access-commands off — or on.
#  No panel here: nothing is written. Run again, it changes nothing — a choice
#  already made is never overwritten.
#
#  The sudoers of the panel are written again by self-update, right after the
#  migrations.
#
#  2. What is on the Cloudflare tunnel (cipi zt hostname add).
#  The tunnel asks nginx on :80 for what a visitor asked over HTTPS. The vhost
#  of the panel and of the API, and that of an app with a certificate until
#  something wrote it again, answered with a redirect to the same address: the
#  browser went round in circles. Those vhosts are written again, with the
#  certificate they have. And what is on the tunnel saw 127.0.0.1 for every
#  visitor: with these vhosts goes the address Cloudflare gives. nginx refuses
#  one: it stays as it was, and the update goes on. Not on a tunnel: nothing
#  is touched.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version.
set -uo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
# The colours are the cipi binary's; the library prints with them.
: "${RED:=}" "${GREEN:=}" "${YELLOW:=}" "${CYAN:=}" "${DIM:=}" "${BOLD:=}" "${NC:=}"

echo "Migration 6.1.0 — what the panel may do to the server itself..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" 2>/dev/null || true
# shellcheck source=/dev/null
source "${CIPI_LIB}/cipi-api-sudoers.sh" 2>/dev/null || true

if ! declare -f cipi_panel_access_file >/dev/null 2>&1 || ! declare -f panel_access_write >/dev/null 2>&1; then
    echo "  WARNING: Cipi's libraries could not be loaded — the panel cannot add SSH keys or start a Transfer until: sudo cipi api access-commands on"
elif ! _cipi_panel_installed; then
    echo "  No panel on this server — the next one starts with the access commands off"
elif [[ -e "$(cipi_panel_access_file)" ]]; then
    echo "  Already chosen: $(head -n 1 "$(cipi_panel_access_file)" 2>/dev/null)"
elif panel_access_write on kept; then
    echo "  The panel keeps the commands that give access to this server (SSH keys, Transfer, mesh, backup destinations)"
    echo "  Turn them off unless you use them from the panel: sudo cipi api access-commands off"
else
    echo "  WARNING: $(cipi_panel_access_file) could not be written — the panel cannot add SSH keys or start a Transfer until: sudo cipi api access-commands on"
fi

# In a shell of its own: zt.sh, app.sh and the panels' libraries are read for
# this alone, and nothing they say stops the rest.
_tunnel_vhosts() {
    [[ -f "${CIPI_CONFIG}/zt.json" ]] || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/zt.sh" 2>/dev/null || return 0
    declare -f _zt_vhosts_sync >/dev/null 2>&1 && _zt_enabled || return 0
    local t vh what how
    while IFS= read -r t; do
        case "$t" in
            gui|api)
                vh="/etc/nginx/sites-available/cipi-${t}"; what="The $([[ "$t" == gui ]] && echo panel || echo API)"
                panel_on_cf_tunnel "$t" "$(panel_domain "$t")" || continue ;;
            *)  vh="/etc/nginx/sites-available/${t}"; what="$t" ;;
        esac
        [[ -f "$vh" ]] && ! grep -qF 'cipi-tunnel-realip' "$vh" || continue
        how="sees who its visitors are"
        grep -qE '^[[:space:]]*return 301 https://\$host\$request_uri;' "$vh" && how="no longer redirected to itself, and ${how}"
        if ! _zt_vhosts_sync "$t" </dev/null >/dev/null 2>&1; then
            echo "  WARNING: ${what}: nginx refused the new vhost — as it was. See nginx -t, then: cipi zt hostname add $([[ "$t" == gui || "$t" == api ]] && echo "--${t}" || echo "$t")"
        elif grep -qF 'cipi-tunnel-realip' "$vh"; then
            echo "  ${what}: on the Cloudflare tunnel, ${how}"
        fi
    done < <(_zt_on_tunnel)
}
( _tunnel_vhosts ) || true

echo "Migration 6.1.0 complete"
exit 0
