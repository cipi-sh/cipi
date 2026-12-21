#!/bin/bash
#############################################
# Cipi Migration 6.0.0
#
#  The page cache: WordPress in /wp/ (#646).
#  The map of the paths that are never cached named WordPress's back office at
#  the root only: /wp-admin, /wp-login.php, /wp-cron.php, /xmlrpc.php,
#  /wp-comments-post.php. Bedrock and Radicle (cipi app create --wordpress
#  --docroot=web|public) keep WordPress in /wp/: /wp/wp-admin/,
#  /wp/wp-login.php and the others matched nothing. Nothing was found cached
#  by mistake — WordPress's own headers and its login cookie keep those
#  answers out — but it was those headers that did it, not the rule written
#  for it. The rule now takes them at the root and in /wp/.
#  Written again: the maps of the server (conf.d/cipi-cache-maps.conf), only
#  where they are (an app had its page cache on) and only when they differ.
#  nginx is tested before anything is written (failing already, nothing is)
#  and before it reloads (refused, the maps go back as they were). Run again,
#  it writes and reloads nothing.
#
#  Nothing else in 6.0.0 needs a migration. Everything new — Shield and the
#  WAF, the Security Scanner, the balancer, encryption, the Optimizer,
#  analytics, point-in-time recovery, Docker services, log forwarding — is
#  off until its own command turns it on, and writes its files then. The
#  sudoers whitelist of the panel and Cipi's helpers are written again by
#  every self-update.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version, retrying
# and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 6.0.0 — the page cache: WordPress in /wp/ (Bedrock, Radicle) is never cached by rule..."

return_() { exit 0; }

cache_wp_folder_maps() (
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — maps unchanged"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — maps unchanged"; return_; }

    # A link is not Cipi's: not followed, not replaced.
    if [[ -L "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: ${CACHE_MAPS_FILE} is a link — not followed, left as it is"
        return_
    fi
    if [[ ! -f "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: no maps on this server (no app had its cache on)"
        return_
    fi

    new=$(mktemp 2>/dev/null) || { echo "  WARNING: no temporary file — maps unchanged"; return_; }
    bak=$(mktemp 2>/dev/null) || { rm -f "$new"; echo "  WARNING: no temporary file — maps unchanged"; return_; }
    trap 'rm -f "$new" "$bak"' EXIT

    # Already current (the migration ran before): nothing to test or reload.
    if ! _cache_maps_text > "$new" 2>/dev/null; then
        echo "  WARNING: could not make the new maps — left as they are"
        return_
    fi
    if cmp -s "$new" "$CACHE_MAPS_FILE"; then
        echo "  page cache: the maps are current"
        return_
    fi

    # Broken before anything is written: whatever is written could not be told
    # apart from what was already wrong. Left as it is, as 5.33.0 does.
    if ! nginx -t >/dev/null 2>&1; then
        echo "  WARNING: nginx -t fails before the maps are written — left as they are. Fix nginx, then: cipi cache <app> ttl <its ttl> (any app whose cache is on writes them)"
        return_
    fi

    cp -p "$CACHE_MAPS_FILE" "$bak" 2>/dev/null || { echo "  WARNING: ${CACHE_MAPS_FILE} could not be copied aside — left as it is"; return_; }
    if ! _cache_maps_ensure 2>/dev/null; then
        cp -p "$bak" "$CACHE_MAPS_FILE" 2>/dev/null || true
        echo "  WARNING: could not write ${CACHE_MAPS_FILE} — left as it was"
        return_
    fi

    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: /wp/wp-admin/, /wp/wp-login.php and WordPress's other files in /wp/ (Bedrock, Radicle) are never cached, as at the root"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 6.0.0)" log_action "MIGRATION 6.0.0: page cache maps (WordPress in /wp/)" 2>/dev/null || true
    else
        cp -p "$bak" "$CACHE_MAPS_FILE" 2>/dev/null || true
        echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
    fi
    return_
)
cache_wp_folder_maps || true

echo "Migration 6.0.0 complete"
