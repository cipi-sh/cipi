#!/bin/bash
#############################################
# Cipi Migration 6.3.1
#
#  The page cache: the parameters ad platforms add to a link (#685).
#  A link made of tracking parameters only is one cached copy for every click.
#  Google Ads adds gad_source and gad_campaignid next to gclid: they were not
#  on Cipi's list, and one unknown parameter keeps the whole link out, so each
#  of those clicks reached PHP. They are on it now, with gclsrc and the click
#  ids of Snapchat, Reddit, Nextdoor, Taboola, Outbrain, Yandex, Yahoo and
#  Adobe Advertising.
#  Written again, only where they differ:
#   - the maps of the server (conf.d/cipi-cache-maps.conf);
#   - the zone (conf.d/cipi-cache-<app>.conf) of each app with tracking
#     parameters of its own (cipi cache <app> params): it has the server's
#     list in maps of its own, next to the app's.
#  The new files are made aside first. nginx is tested before anything is
#  written (failing already, nothing is) and before it reloads (refused, all
#  of them go back as they were). The cached pages stay. A link is not
#  followed. Run again, it writes and reloads nothing.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version, retrying
# and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 6.3.1 — the page cache: the parameters Google Ads and other ad platforms add to a link..."

return_() { exit 0; }

cache_ad_params() (
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — maps unchanged"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — maps unchanged"; return_; }

    if [[ -L "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: ${CACHE_MAPS_FILE} is a link — not followed, left as it is"
        return_
    fi
    if [[ ! -f "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: no maps on this server (no app had its cache on)"
        return_
    fi

    work=$(mktemp -d 2>/dev/null) || { echo "  WARNING: no temporary folder — maps unchanged"; return_; }
    trap 'rm -rf "$work"' EXIT
    mkdir -p "${work}/new" "${work}/old"

    # Made aside, then compared: what is already current is not written.
    files=()
    maps=$(basename "$CACHE_MAPS_FILE")
    if ! _cache_maps_text > "${work}/new/${maps}" 2>/dev/null; then
        echo "  WARNING: could not make the new maps — left as they are"
        return_
    fi
    cmp -s "${work}/new/${maps}" "$CACHE_MAPS_FILE" || files+=("$maps")

    apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true and ((.value.page_cache.params // []) | length) > 0) | .key' 2>/dev/null) || apps=""
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        zone=$(_cache_zone_file "$app")
        [[ -f "$zone" && ! -L "$zone" ]] || continue
        kind=$(cache_app_kind "$app" 2>/dev/null) || kind=""
        [[ -n "$kind" ]] || continue
        name=$(basename "$zone")
        if ! CACHE_CONF_DIR="${work}/new" _cache_zone_ensure "$app" "$kind" 2>/dev/null || [[ ! -s "${work}/new/${name}" ]]; then
            echo "  WARNING: ${app}: could not make its rules again — left as they are (then: cipi cache ${app} ttl <its ttl>)"
            continue
        fi
        cmp -s "${work}/new/${name}" "$zone" || files+=("$name")
    done <<< "$apps"

    (( ${#files[@]} > 0 )) || { echo "  page cache: the maps are current"; return_; }

    # Broken before anything is written: whatever is written could not be told
    # apart from what was already wrong. Left as it is, as 6.0.0 does.
    if ! nginx -t >/dev/null 2>&1; then
        echo "  WARNING: nginx -t fails before the maps are written — left as they are. Fix nginx, then: cipi cache <app> ttl <its ttl> (for each app whose cache is on)"
        return_
    fi

    for name in "${files[@]}"; do
        cp -p "${CACHE_CONF_DIR}/${name}" "${work}/old/${name}" 2>/dev/null || { echo "  WARNING: ${CACHE_CONF_DIR}/${name} could not be copied aside — nothing changed"; return_; }
    done
    put_back() { local n; for n in "${files[@]}"; do cp -p "${work}/old/${n}" "${CACHE_CONF_DIR}/${n}" 2>/dev/null || true; done; }
    for name in "${files[@]}"; do
        if ! install -m 644 "${work}/new/${name}" "${CACHE_CONF_DIR}/${name}" 2>/dev/null; then
            put_back
            echo "  WARNING: could not write ${CACHE_CONF_DIR}/${name} — everything left as it was"
            return_
        fi
    done

    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: a link with gad_source, gad_campaignid, ScCid, rdt_cid and the like shares the page's copy, as with gclid"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 6.3.1)" log_action "MIGRATION 6.3.1: page cache maps (ad parameters)" 2>/dev/null || true
    else
        put_back
        echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
    fi
    return_
)
cache_ad_params || true

echo "Migration 6.3.1 complete"
