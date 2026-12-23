#!/bin/bash
#############################################
# Cipi Migration 6.0.5
#
#  The page cache says why a request skipped it (#647).
#  X-Cache-Status: BYPASS does not say which rule kept a page out of the cache.
#  X-Cache-Skip, next to it, does: auth, cookie, uri, exclude or args.
#  `cipi cache <app> on` says "is on already" and writes nothing, so without
#  this an app whose cache was on would get the header only with the next change
#  of its domains, its certificate or its cache.
#
#  Written again, for the apps whose page cache is on:
#    - the app's zone (conf.d/cipi-cache-<app>.conf), which has the map now;
#    - one line in its vhost, after the X-Cache-Status one. Nothing else of the
#      vhost changes: it is what Cipi writes there from now on, byte for byte.
#  What is cached, and for whom, does not change.
#
#  nginx is tested before anything is written (failing already, nothing is)
#  and before it reloads (refused, every file goes back as it was). Run again,
#  it writes and reloads nothing.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 6.0.5 — the page cache: why a request skipped it (X-Cache-Skip)..."

# `return_` ends the subshell the work is done in.
return_() { exit 0; }

cache_skip_header() (
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || { echo "  no apps"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — nothing changed"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — nothing changed"; return_; }

    apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true) | .key' 2>/dev/null) || apps=""
    todo=()
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        v="${CACHE_SITES_DIR}/${app}"; z=$(_cache_zone_file "$app")
        [[ -f "$v" && ! -L "$v" && -f "$z" && ! -L "$z" ]] || continue
        grep -qE '^[[:space:]]*add_header X-Cache-Status \$upstream_cache_status always;$' "$v" || continue
        grep -q 'add_header X-Cache-Skip ' "$v" || todo+=("$app")
    done <<< "$apps"
    (( ${#todo[@]} > 0 )) || { echo "  nothing to write: no app has its page cache on, or they say it already"; return_; }

    # Broken before anything is written: whatever is written could not be told
    # apart from what was already wrong. Left as it is, as 5.30.0 does.
    if ! nginx -t >/dev/null 2>&1; then
        echo "  WARNING: nginx -t fails before anything is written — left as it is. Fix nginx: each app gets the header with the next change of its cache"
        return_
    fi

    bak=$(mktemp -d 2>/dev/null) || { echo "  WARNING: no temporary folder — nothing changed"; return_; }
    trap 'rm -rf "$bak"' EXIT
    put_back() {   # <app>
        cat "${bak}/${1}.vhost" > "${CACHE_SITES_DIR}/${1}" 2>/dev/null || true
        cp -p "${bak}/${1}.zone" "$(_cache_zone_file "$1")" 2>/dev/null || true
    }
    written=()
    for app in "${todo[@]}"; do
        v="${CACHE_SITES_DIR}/${app}"; z=$(_cache_zone_file "$app")
        kind=$(cache_app_kind "$app" 2>/dev/null) || kind=""
        [[ -n "$kind" ]] || continue
        if ! cp -p "$v" "${bak}/${app}.vhost" 2>/dev/null || ! cp -p "$z" "${bak}/${app}.zone" 2>/dev/null; then
            echo "  WARNING: ${app}: its files could not be copied aside — left as they are"; continue
        fi
        sed -E 's/^([[:space:]]*)add_header X-Cache-Status \$upstream_cache_status always;$/&\n\1add_header X-Cache-Skip $cipi_cache_why_'"$app"' always;/' "$v" > "${bak}/${app}.new" 2>/dev/null || continue
        # The map first: a vhost that names it without it is one nginx refuses.
        # Written into the file that is there: it keeps its owner and mode.
        if _cache_zone_ensure "$app" "$kind" 2>/dev/null && grep -q "\$cipi_cache_why_${app} {" "$z" && cat "${bak}/${app}.new" > "$v" 2>/dev/null; then
            written+=("$app")
        else
            put_back "$app"
            echo "  WARNING: ${app}: could not write its files again — left as they were"
        fi
    done
    (( ${#written[@]} > 0 )) || return_

    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: X-Cache-Skip says why a page is not cached — ${written[*]}"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 6.0.5)" log_action "MIGRATION 6.0.5: X-Cache-Skip (${written[*]})" 2>/dev/null || true
    else
        for app in "${written[@]}"; do put_back "$app"; done
        echo "  WARNING: nginx -t refused the new header — every file was put back as it was (check: nginx -t)"
    fi
    return_
)
cache_skip_header || true

echo "Migration 6.0.5 complete"
exit 0
