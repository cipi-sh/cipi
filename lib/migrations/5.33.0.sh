#!/bin/bash
#############################################
# Cipi Migration 5.33.0
#
#  1. The page cache: room for the keys of a larger cache (#637).
#     The zone of an app's page cache holds the keys of its pages, and was
#     10 MB whatever the size of the cache: about 80,000 pages. An app given
#     2g or more filled its keys before its disk, and nginx deleted pages long
#     before the size it was given. The zone is now 1 MB for every 100 MB of
#     cache, 10 MB at least: the same as before up to 1g.
#     Written again: the zone (conf.d/cipi-cache-<app>.conf) of every app
#     whose page cache is on with a size that gets more than 10 MB of keys
#     (1100m and up) — the only ones it changes for. The pages already cached
#     stay: nginx makes the larger zone empty, and finds each page in its file
#     on disk (verified: HIT right after the reload).
#
#  2. The page cache: which cookies are a session (#639).
#     - sbjs_session is not. WooCommerce's order attribution (on by default
#       since WooCommerce 8.5) sets it in JavaScript for every visitor, on the
#       first page, for 30 minutes: analytics. Its name ends in _session, so
#       from the second page on every visitor of a store went past the cache.
#     - <app>-session is. The cookie's name had to end in _session
#       (<app>_session). The Laravel skeleton names it with a hyphen since
#       Laravel 11 (config/session.php: Str::slug(APP_NAME).'-session'), and
#       so does Acorn, the Laravel of Sage and Radicle WordPress sites. A
#       visitor with that cookie was served the cached page of another
#       visitor: a CSRF token, a Livewire form.
#     Written again: the maps of the server (conf.d/cipi-cache-maps.conf),
#     only where they are (an app had its page cache on) and only when they
#     differ.
#
#  In 1 and 2 nginx is tested before anything is written (failing already,
#  nothing is) and before it reloads (refused, what was written goes back as
#  it was). Run again, they write and reload nothing.
#
#  3. logrotate.service no longer fails every night (#640).
#     Cipi's rule for the security logs (cipi-security-logs) names
#     /var/log/auth.log and /var/log/ufw.log, and so do Ubuntu's rules for
#     rsyslog and ufw. logrotate refuses a log named twice — "duplicate log
#     entry" — and ends with an error. Ubuntu's rules lose those two names
#     (rsyslog's keeps its other logs; ufw's, left with none, is set aside as
#     ufw.disabled, a name logrotate does not read): the logs stay Cipi's,
#     kept as `cipi compliance retention` says.
#
#  The three parts are independent: one that cannot do its work says why and
#  the next one runs.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.33.0 — the page cache (the keys of a larger cache; which cookies are a session) and logrotate..."

# Each part runs in a subshell of its own: `return_` ends that part, and the
# libraries one part reads are not the next one's concern.
return_() { exit 0; }

# ── 1. The keys zone of a larger page cache ───────────────────
cache_keys_zone() (
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || { echo "  no apps"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — zones unchanged"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — zones unchanged"; return_; }

    apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true) | .key' 2>/dev/null) || apps=""

    [[ -n "$apps" ]] || { echo "  no app has its page cache on — nothing to write"; return_; }
    # Broken before anything is written: whatever is written could not be told
    # apart from what was already wrong. Left as it is, as 5.30.0 does.
    if ! nginx -t >/dev/null 2>&1; then
        echo "  WARNING: nginx -t fails before any zone is written — the zones are left as they are. Fix nginx, then: cipi cache <app> size <its size>"
        return_
    fi

    bak=$(mktemp -d 2>/dev/null) || { echo "  WARNING: no temporary folder — zones unchanged"; return_; }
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

    (( ${#written[@]} > 0 )) || { echo "  no zone to change: no page cache larger than 1g, or already of its size"; return_; }

    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: room for the keys of its size — ${written[*]}"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.33.0)" log_action "MIGRATION 5.33.0: page cache keys zone by size (${written[*]})" 2>/dev/null || true
    else
        for app in "${written[@]}"; do cp -p "${bak}/${app}" "$(_cache_zone_file "$app")" 2>/dev/null || true; done
        echo "  WARNING: nginx -t refused the new zones — they were put back (check: nginx -t)"
    fi
    return_
)

# ── 2. Which cookies are a session ────────────────────────────
cache_session_maps() (
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — maps unchanged"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — maps unchanged"; return_; }

    if [[ ! -f "$CACHE_MAPS_FILE" || -L "$CACHE_MAPS_FILE" ]]; then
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
    # apart from what was already wrong. Left as it is, as 5.30.0 does.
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
        echo "  page cache: a cookie named <app>-session (Laravel 11+, Acorn) is a session — never cached; WooCommerce's sbjs_session is not — cached"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.33.0)" log_action "MIGRATION 5.33.0: page cache maps (<app>-session cookie)" 2>/dev/null || true
    else
        cp -p "$bak" "$CACHE_MAPS_FILE" 2>/dev/null || true
        echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
    fi
    return_
)

# ── 3. logrotate: a log named by Cipi's rule and by Ubuntu's ─
logrotate_duplicates() (
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — logrotate rules unchanged"; return_; }
    declare -f logrotate_distro_dedupe >/dev/null 2>&1 || return_
    changed=$(logrotate_distro_dedupe 2>/dev/null || true)
    if [[ -n "$changed" ]]; then
        while IFS= read -r l; do echo "  logrotate: ${l}"; done <<< "$changed"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.33.0)" log_action "MIGRATION 5.33.0: logrotate duplicates — $(paste -sd';' - <<< "$changed")" 2>/dev/null || true
    else
        echo "  logrotate: no log named by Cipi's rules and by another"
    fi
    if lr_err=$(logrotate_cipi_check 2>/dev/null); then :; else
        echo "  WARNING: logrotate still reports:"
        printf '%s\n' "$lr_err" | sed 's/^/    /'
    fi
    return_
)

cache_keys_zone || true
cache_session_maps || true
logrotate_duplicates || true

echo "Migration 5.33.0 complete"
