#!/bin/bash
#############################################
# Cipi Migration 6.1.0
#
#  cipi api access-commands (cipi-sh/gui#50).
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

echo "Migration 6.1.0 complete"
exit 0
