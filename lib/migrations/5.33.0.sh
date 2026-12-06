#!/bin/bash
#############################################
# Cipi Migration 5.33.0
#
#  The zone of an app's page cache holds the keys of its pages, and was 10 MB
#  whatever the size of the cache: about 80,000 pages. An app given 2g or
#  more filled its keys before its disk, and nginx deleted pages long before
#  the size it was given. The zone is now 1 MB for every 100 MB of cache, 10 MB
#  at least: the same as before up to 1g.
#
#  Written again: the zone (conf.d/cipi-cache-<app>.conf) of every app whose
#  page cache is on with a size that gets more than 10 MB of keys (1100m and
#  up) — the only ones it changes for. The pages already cached stay: nginx
#  makes the larger zone empty, and finds each page in its file on disk
#  (verified: HIT right after the reload). nginx is tested before anything is
#  written (failing already, nothing is) and before it reloads (refused, the
#  zones go back as they were). Run again, it writes and reloads nothing.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.33.0 — the page cache: room for the keys of a larger cache..."

done_() { echo "Migration 5.33.0 complete"; exit 0; }

[[ -f "${CIPI_CONFIG}/apps.json" ]] || { echo "  no apps"; done_; }
# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — zones unchanged"; done_; }
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — zones unchanged"; done_; }

apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true) | .key' 2>/dev/null) || apps=""

[[ -n "$apps" ]] || { echo "  no app has its page cache on — nothing to write"; done_; }
# Broken before anything is written: whatever is written could not be told
# apart from what was already wrong. Left as it is, as 5.30.0 does.
if ! nginx -t >/dev/null 2>&1; then
    echo "  WARNING: nginx -t fails before any zone is written — the zones are left as they are. Fix nginx, then: cipi cache <app> size <its size>"
    done_
fi

bak=$(mktemp -d 2>/dev/null) || { echo "  WARNING: no temporary folder — zones unchanged"; done_; }
trap 'rm -rf "$bak"' EXIT
written=()
while IFS= read -r app; do
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    keys=$(_cache_keys_zone_mb "$(cache_size "$app" 2>/dev/null)" 2>/dev/null) || keys=10
    [[ "$keys" =~ ^[0-9]+$ ]] && (( keys > 10 )) || continue
    kind=$(cache_app_kind "$app" 2>/dev/null) || kind=""
    [[ -n "$kind" ]] || continue
    z=$(_cache_zone_file "$app")
    [[ -f "$z" ]] || continue
    cp -p "$z" "${bak}/${app}" 2>/dev/null || { echo "  WARNING: ${app}: its zone could not be copied aside — left as it is"; continue; }
    if _cache_zone_ensure "$app" "$kind" 2>/dev/null; then
        # Already of its size (the migration ran before): nothing to reload for.
        cmp -s "${bak}/${app}" "$z" || written+=("$app")
    else
        cp -p "${bak}/${app}" "$z" 2>/dev/null || true
        echo "  WARNING: ${app}: could not write its zone again — it keeps 10 MB of keys"
    fi
done <<< "$apps"

(( ${#written[@]} > 0 )) || { echo "  no zone to change: no page cache larger than 1g, or already of its size"; done_; }

if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx >/dev/null 2>&1 || true
    echo "  page cache: room for the keys of its size — ${written[*]}"
    CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.33.0)" log_action "MIGRATION 5.33.0: page cache keys zone by size (${written[*]})" 2>/dev/null || true
else
    for app in "${written[@]}"; do cp -p "${bak}/${app}" "$(_cache_zone_file "$app")" 2>/dev/null || true; done
    echo "  WARNING: nginx -t refused the new zones — they were put back (check: nginx -t)"
fi

done_
