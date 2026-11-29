#!/bin/bash
#############################################
# Cipi Migration 5.20.0
#
#  The page cache keeps one copy for the links of a campaign. A link with
#  tracking parameters only — /?fbclid=…, /?gclid=… — was cached, but under
#  its whole URI: one value of fbclid for every click on an ad, so every click
#  was a MISS and left a copy nobody asked for again. The key of such a link
#  is now the path and a mark of its own (cipi_cache_key_uri, one copy for all
#  of them, apart from the page without parameters), and the list of tracking
#  parameters is longer (srsltid, ttclid, msclkid, Matomo's, HubSpot's…).
#
#  The maps of the server (conf.d/cipi-cache-maps.conf) are written again with
#  the new key, then the vhost of every app whose page cache is on. The pages
#  already cached stay where they are: a page without a query string keeps its
#  key, and the old copies of tracking links, unreachable now, go with nginx's
#  `inactive` time — an hour at most. nginx is tested before it reloads;
#  refused, the maps and the vhosts go back as they were.
#
#  Nothing else changes until someone asks: the page cache in memory
#  (cipi cache <app> storage memory) and the WordPress object cache
#  (cipi cache <app> object on) are off. A clear is immediate from now on
#  (the old pages are deleted afterwards, at the lowest priority).
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.20.0 — the page cache: one copy for the links of a campaign..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh"

if [[ ! -f "${CIPI_CONFIG}/apps.json" ]]; then
    echo "  no apps"
    echo "Migration 5.20.0 complete"
    exit 0
fi

apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true) | .key' 2>/dev/null || true)
if [[ -z "$apps" && ! -f "$CACHE_MAPS_FILE" ]]; then
    echo "  no app has the page cache on — nothing to write"
    echo "Migration 5.20.0 complete"
    exit 0
fi

bak=$(mktemp -d)
trap 'rm -rf "$bak"' EXIT
[[ -f "$CACHE_MAPS_FILE" ]] && cp -p "$CACHE_MAPS_FILE" "${bak}/maps"
if ! _cache_maps_ensure; then
    echo "  WARNING: could not write ${CACHE_MAPS_FILE} — left as it was"
    echo "Migration 5.20.0 complete"
    exit 0
fi

# shellcheck source=/dev/null
source "${CIPI_LIB}/app.sh"
written=()
while IFS= read -r app; do
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    v="${CACHE_SITES_DIR}/${app}"
    [[ -f "$v" ]] || continue
    cp -p "$v" "${bak}/vhost-${app}"
    if _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)" >/dev/null 2>&1; then
        written+=("$app")
    else
        cp -p "${bak}/vhost-${app}" "$v"
        echo "  WARNING: ${app}: could not write its vhost again — it keeps the old key"
    fi
done <<< "$apps"

if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx >/dev/null 2>&1 || true
    if (( ${#written[@]} > 0 )); then
        echo "  page cache: one copy for the links of a campaign — ${written[*]}"
    else
        echo "  page cache: the maps of the server written again (no app has the cache on)"
    fi
    log_action "MIGRATION 5.20.0: page cache key for tracking links (${written[*]:-no app})" 2>/dev/null || true
else
    # Back as it was: the old maps with the old vhosts.
    if [[ -f "${bak}/maps" ]]; then cp -p "${bak}/maps" "$CACHE_MAPS_FILE"; else rm -f "$CACHE_MAPS_FILE"; fi
    for app in "${written[@]}"; do cp -p "${bak}/vhost-${app}" "${CACHE_SITES_DIR}/${app}"; done
    echo "  WARNING: nginx -t refused the new page cache configuration — everything was put back (check: nginx -t)"
fi

# Folders a clear moved aside on a server that rebooted before they were deleted.
cache_trash_sweep || true

echo "Migration 5.20.0 complete"
