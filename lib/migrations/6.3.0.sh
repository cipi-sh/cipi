#!/bin/bash
#############################################
# Cipi Migration 6.3.0
#
#  1. A server without a database server (installed with DATABASE=none, or
#  after `cipi db uninstall … --remove`). `cipi app create` wrote its Laravel
#  apps an .env for a database on 127.0.0.1 that nobody had made: the first
#  deploy stopped at the migrations. A new app now has SQLite, or a database
#  elsewhere (lib/app-db.sh). The ones that are here:
#    - never deployed, and with the .env Cipi wrote: SQLite, as a new one. The
#      next `cipi deploy <app>` finds a database;
#    - with an .env that names SQLite or another server already: nothing is
#      changed in it, and Cipi writes down that the data is not here;
#    - live, and still pointed at 127.0.0.1: not touched — it is named, with
#      the command.
#  Where something listens on port 3306 or 5432 all the same (a container, a
#  tunnel) no .env is changed. A server with MariaDB, MySQL or PostgreSQL:
#  nothing to do.
#
#  2. $EDITOR. `cipi app env` opened nano whatever EDITOR said: sudo drops the
#  variable. It keeps it for the cipi user now, as on a new server. And
#  /etc/profile.d/cipi-env.sh, when it is as Cipi wrote it, no longer replaces
#  an EDITOR that is set.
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
CIPI_SUDOERS_FILE="${CIPI_SUDOERS_FILE:-/etc/sudoers.d/cipi-sudo}"
CIPI_PROFILE_FILE="${CIPI_PROFILE_FILE:-/etc/profile.d/cipi-env.sh}"

echo "Migration 6.3.0 — apps on a server without a database server, and \$EDITOR..."

# In a shell of its own: what the libraries define or stop at is not this one's.
_apps_without_server() {
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || { echo "  No apps"; return 0; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null && source "${CIPI_LIB}/db.sh" 2>/dev/null && source "${CIPI_LIB}/app-db.sh" 2>/dev/null \
        || { echo "  WARNING: Cipi's libraries could not be read — no app changed"; return 0; }
    if db_engine_is_installed mariadb || db_engine_is_installed pgsql; then
        echo "  This server has a database server: nothing to do"
        return 0
    fi
    local app at port busy n=0
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ && -f "/home/${app}/shared/.env" ]] || continue
        [[ -z "$(app_get "$app" db_at)" ]] || continue
        if app_db_never_there "$app"; then
            port=$(app_db_json "$app" | jq -r .port)
            busy=$(ss -Hltn 2>/dev/null | awk -v p=":${port}\$" '$4 ~ p { print "yes"; exit }')
            if [[ -n "$busy" ]]; then
                echo "  ${app}: something that is not Cipi's listens on port ${port} — its .env is left as it is"
            elif [[ -e "/home/${app}/current" || -L "/home/${app}/current" ]]; then
                echo "  WARNING: ${app} is live and its .env names a database on this server, which has none: put the right one in it (DB_*): sudo cipi app env ${app}"
            elif app_db_to_sqlite "$app" >/dev/null 2>&1; then
                echo "  ${app}: never deployed, and its database was never there — SQLite now ($(app_db_sqlite_path "$app" laravel)). For one elsewhere: sudo cipi app env ${app}"
            else
                echo "  WARNING: ${app}: its .env could not be written — it still names a database that is not there: sudo cipi app env ${app}"
            fi
            n=$((n + 1))
            continue
        fi
        app_db_mark "$app" >/dev/null 2>&1 || true
        at=$(app_get "$app" db_at)
        [[ -n "$at" ]] || continue
        echo "  ${app}: $(app_db_words "$app"), noted"
        n=$((n + 1))
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    (( n > 0 )) || echo "  No app to change"
}
( _apps_without_server ) || true

_editor_kept() {
    local f="$CIPI_SUDOERS_FILE" tmp
    if [[ ! -f "$f" || -L "$f" ]]; then
        echo "  No ${f}: EDITOR not kept through sudo"
    elif grep -qE '^Defaults:cipi env_keep \+= .*[" ]EDITOR[" ]' "$f"; then
        echo "  EDITOR is kept through sudo already"
    else
        # Beside it, under a name sudo does not read (it has a dot), and checked
        # before it takes its place: a broken file there breaks sudo.
        tmp=$(mktemp "${f}.XXXXXX") || return 0
        if grep -qE '^Defaults:cipi env_keep \+= "[A-Z_ ]+"$' "$f"; then
            sed -E 's/^(Defaults:cipi env_keep \+= "[A-Z_ ]+)"$/\1 EDITOR"/' "$f" > "$tmp"
        else
            { echo 'Defaults:cipi env_keep += "EDITOR"'; cat "$f"; } > "$tmp"
        fi
        chmod 440 "$tmp"; chown root:root "$tmp" 2>/dev/null || true
        if visudo -cf "$tmp" >/dev/null 2>&1 && mv -f "$tmp" "$f"; then
            echo "  EDITOR is kept through sudo: cipi app env opens the editor it names, nano when it is not set"
        else
            rm -f "$tmp"
            echo "  WARNING: ${f} could not be changed — cipi app env opens nano"
        fi
    fi
    f="$CIPI_PROFILE_FILE"
    if [[ -f "$f" && ! -L "$f" && "$(cat "$f")" == $'export EDITOR=nano\nexport VISUAL=nano' ]]; then
        # shellcheck disable=SC2016
        printf '%s\n' 'export EDITOR="${EDITOR:-nano}"' 'export VISUAL="${VISUAL:-$EDITOR}"' > "$f"
        chmod 755 "$f"
    fi
}
( _editor_kept ) || true

echo "Migration 6.3.0 complete"
exit 0
