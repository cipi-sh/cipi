#!/bin/bash
#############################################
# Cipi Migration 6.3.1
#
#  Jirafeau from the marketplace had no style: its style sheets are PHP files,
#  and were not among the ones its vhost runs (cipi php entry), so they
#  answered 404. An app with the list 6.3.0 wrote gets the two that are
#  missing, and its vhost is written again. A list somebody changed is left as
#  it is. nginx refuses the vhost: the old one is put back.
#
#  Run again, it changes nothing.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version.
set -uo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
# The colours are the cipi binary's; the library prints with them.
: "${RED:=}" "${GREEN:=}" "${YELLOW:=}" "${CYAN:=}" "${DIM:=}" "${BOLD:=}" "${NC:=}"

echo "Migration 6.3.1 — the style of Jirafeau..."

# In a shell of its own: what the libraries define or stop at is not this one's.
_jirafeau_style() {
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || { echo "  No apps"; return 0; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null && source "${CIPI_LIB}/php.sh" 2>/dev/null \
        || { echo "  WARNING: Cipi's libraries could not be read — no app changed"; return 0; }
    local app n=0 old="index.php,admin.php,f.php,script.php,tos.php,lib/functions.js.php"
    local new="${old},media/courgette/style.css.php,media/dark-courgette/style.css.php"
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        n=$((n + 1))
        # It writes the vhost, asks nginx, and puts both back when it says no.
        if ( _php_entry "$app" "$new" ) >/dev/null 2>&1 < /dev/null; then
            echo "  ${app}: its style sheets are served"
        else
            echo "  WARNING: ${app}: its vhost could not be written — it has no style until: sudo cipi php entry ${app} ${new}"
        fi
    done < <(vault_read apps.json 2>/dev/null | jq -r --arg old "$old" 'to_entries[] | select(.value.marketplace == "jirafeau" and .value.php_entry == $old) | .key' 2>/dev/null)
    (( n > 0 )) || echo "  No app to change"
}
( _jirafeau_style ) || true

echo "Migration 6.3.1 complete"
exit 0
