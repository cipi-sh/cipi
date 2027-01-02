#!/bin/bash
#############################################
# Cipi Migration 6.4.0
#
#  Root of MariaDB or MySQL was let in through the socket only: the
#  connection `cipi credentials` prints, which goes through SSH to
#  127.0.0.1:3306, was refused whatever the password. 'root'@'127.0.0.1' is
#  made with the password root has. One that is there already is somebody's:
#  it is left as it is.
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

echo "Migration 6.4.0 — root of the database through an SSH tunnel..."

# In a shell of its own: what the libraries define or stop at is not this one's.
_root_tcp() {
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null && source "${CIPI_LIB}/db.sh" 2>/dev/null \
        || { echo "  WARNING: Cipi's libraries could not be read — nothing changed"; return 0; }
    db_engine_is_installed mariadb >/dev/null 2>&1 || { echo "  No MariaDB or MySQL on this server"; return 0; }
    local pass n cli
    pass=$(db_get_root_password mariadb 2>/dev/null)
    cli=$(db_mysql_client)
    n=$(db_mysql_as_root "$pass" "$cli" -N -B -e "SELECT COUNT(*) FROM mysql.user WHERE User='root' AND Host='127.0.0.1'" 2>/dev/null < /dev/null)
    case "$n" in
        0) ;;
        1) echo "  root at 127.0.0.1 is there already"; return 0 ;;
        *) echo "  WARNING: $(db_mysql_label) did not answer — later: sudo bash ${CIPI_LIB}/migrations/6.4.0.sh"; return 0 ;;
    esac
    if db_mysql_root_tcp_sql "$pass" | db_mysql_as_root "$pass" "$cli" 2>/dev/null; then
        echo "  $(db_mysql_label): root is let in at 127.0.0.1 too, with its password"
    else
        echo "  WARNING: root at 127.0.0.1 could not be made — later: sudo bash ${CIPI_LIB}/migrations/6.4.0.sh"
    fi
}
( _root_tcp ) || true

echo "Migration 6.4.0 complete"
exit 0
