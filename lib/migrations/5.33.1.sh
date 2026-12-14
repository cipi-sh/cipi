#!/bin/bash
#############################################
# Cipi Migration 5.33.1
#
#  Which cookies are a session, for the page cache:
#  - sbjs_session is not. WooCommerce's order attribution (on by default since
#    WooCommerce 8.5) sets it in JavaScript for every visitor, on the first
#    page, for 30 minutes: analytics. Its name ends in _session, so from the
#    second page on every visitor of a store went past the cache.
#  - <app>-session is. The cookie's name had to end in _session
#    (<app>_session). The Laravel skeleton names it with a hyphen since
#    Laravel 11 (config/session.php: Str::slug(APP_NAME).'-session'), and so
#    does Acorn, the Laravel of Sage and Radicle WordPress sites:
#    laravel-session, <app>-session. An app that sets SESSION_COOKIE keeps its
#    own name. A visitor with that cookie was served the cached page of
#    another visitor: a CSRF token, a Livewire form.
#
#  Written again: the maps of the server (conf.d/cipi-cache-maps.conf), only
#  where they are (an app had its page cache on) and only when they differ.
#  nginx is tested before anything is written (failing already, nothing is)
#  and before it reloads (refused, the maps go back as they were). The pages
#  already cached stay. Run again, it writes and reloads nothing.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.33.1 — the page cache: which cookies are a session (<app>-session is, sbjs_session is not)..."

done_() { echo "Migration 5.33.1 complete"; exit 0; }

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — maps unchanged"; done_; }
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — maps unchanged"; done_; }

if [[ ! -f "$CACHE_MAPS_FILE" || -L "$CACHE_MAPS_FILE" ]]; then
    echo "  page cache: no maps on this server (no app had its cache on)"
    done_
fi

new=$(mktemp 2>/dev/null) || { echo "  WARNING: no temporary file — maps unchanged"; done_; }
bak=$(mktemp 2>/dev/null) || { rm -f "$new"; echo "  WARNING: no temporary file — maps unchanged"; done_; }
trap 'rm -f "$new" "$bak"' EXIT

# Already current (the migration ran before): nothing to test or reload.
if ! _cache_maps_text > "$new" 2>/dev/null; then
    echo "  WARNING: could not make the new maps — left as they are"
    done_
fi
if cmp -s "$new" "$CACHE_MAPS_FILE"; then
    echo "  page cache: the maps are current"
    done_
fi

# Broken before anything is written: whatever is written could not be told
# apart from what was already wrong. Left as it is, as 5.30.0 does.
if ! nginx -t >/dev/null 2>&1; then
    echo "  WARNING: nginx -t fails before the maps are written — left as they are. Fix nginx, then: cipi cache <app> ttl <its ttl> (any app whose cache is on writes them)"
    done_
fi

cp -p "$CACHE_MAPS_FILE" "$bak" 2>/dev/null || { echo "  WARNING: ${CACHE_MAPS_FILE} could not be copied aside — left as it is"; done_; }
if ! _cache_maps_ensure 2>/dev/null; then
    cp -p "$bak" "$CACHE_MAPS_FILE" 2>/dev/null || true
    echo "  WARNING: could not write ${CACHE_MAPS_FILE} — left as it was"
    done_
fi

if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx >/dev/null 2>&1 || true
    echo "  page cache: a cookie named <app>-session (Laravel 11+, Acorn) is a session — never cached; WooCommerce's sbjs_session is not — cached"
    CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.33.1)" log_action "MIGRATION 5.33.1: page cache maps (<app>-session cookie)" 2>/dev/null || true
else
    cp -p "$bak" "$CACHE_MAPS_FILE" 2>/dev/null || true
    echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
fi

done_
