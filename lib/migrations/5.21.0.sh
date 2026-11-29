#!/bin/bash
#############################################
# Cipi Migration 5.21.0
#
#  1. OPcache. Every PHP installed gets
#     /etc/php/<ver>/fpm/conf.d/90-cipi-opcache.ini: the sizes for the RAM of
#     this server (PHP's own are the same on 1 GB and on 64 GB), and
#     opcache.validate_permission = 1 — the cache is one for every pool of a
#     PHP-FPM, and a script in it is from now on given only to a pool whose
#     user may read the file. The file is read before 99-cipi.ini: a size set
#     with `cipi ini set` stays as it is.
#     The sizes are the PHP-FPM master's, so each PHP-FPM that is running is
#     restarted once — after `php-fpm -t` accepted the configuration. Refused,
#     the file is removed and PHP-FPM is left as it runs.
#
#  2. The page cache. A link with tracking parameters only (?fbclid=…,
#     ?utm_source=…) is one cached copy for all of them — now only when the
#     values say nothing to a browser: no < > " ' & ( ) ; and no %XX of
#     anything but a space, an accented letter and the like. Any other is a
#     query string like any other, answered by PHP. The maps of the server
#     (conf.d/cipi-cache-maps.conf) are written again, nginx is tested before
#     it reloads; refused, the maps as they were. The cached pages stay.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.21.0 — OPcache sized to the server and checked per pool; tracking links with plain values only..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/opcache.sh"

# ── 1. OPcache ───────────────────────────────────────────────
read -r mem str files <<< "$(opcache_sizes_for "$(opcache_ram_mb)")"
sized=() kept=()
for v in $(opcache_versions); do
    f=$(opcache_file "$v")
    # The file as it is now, to put back when PHP-FPM says no.
    before="-"
    if [[ -f "$f" ]]; then before=$(mktemp); cat "$f" > "$before"; fi
    state=$(opcache_defaults_write "$v" 2>/dev/null) || state=failed
    if [[ "$state" == failed ]]; then
        echo "  WARNING: php ${v}: could not write ${f}"
    elif [[ "$state" != changed ]]; then
        :
    elif ! systemctl is-active --quiet "php${v}-fpm" 2>/dev/null; then
        # Not running: it takes the file when it starts.
        sized+=("$v")
    elif opcache_restart_fpm "$v" "$before"; then
        sized+=("$v")
    else
        echo "  WARNING: php ${v}: PHP-FPM refused its configuration or did not restart — the OPcache file is as it was (php-fpm${v} -t; systemctl status php${v}-fpm)"
    fi
    if [[ "$before" != "-" ]]; then rm -f "$before"; fi
    for key in $OPCACHE_SIZE_KEYS; do
        read -r _ by <<< "$(opcache_setting "$v" "$key")"
        if [[ "$by" == ini ]]; then kept+=("${key} on PHP ${v}"); fi
    done
done
if (( ${#sized[@]} > 0 )); then
    echo "  OPcache: ${mem} MB, ${str} MB of strings, ${files} files for $(opcache_ram_mb) MB of RAM — PHP ${sized[*]}"
    echo "  OPcache: a cached script is given only to a pool whose user may read the file"
    if (( ${#kept[@]} > 0 )); then echo "  OPcache: set with cipi ini, and left as it is: ${kept[*]}"; fi
    log_action "MIGRATION 5.21.0: OPcache sized (${mem} MB) and validate_permission on PHP ${sized[*]}" 2>/dev/null || true
else
    echo "  OPcache: nothing to write"
fi

# ── 2. The page cache maps ───────────────────────────────────
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh"
if [[ -f "$CACHE_MAPS_FILE" && ! -L "$CACHE_MAPS_FILE" ]]; then
    bak=$(mktemp)
    trap 'rm -f "$bak"' EXIT
    cp -p "$CACHE_MAPS_FILE" "$bak"
    if ! _cache_maps_ensure; then
        echo "  WARNING: could not write ${CACHE_MAPS_FILE} — left as it was"
    elif cmp -s "$bak" "$CACHE_MAPS_FILE"; then
        echo "  page cache: the maps are current"
    elif nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: a link with tracking parameters shares its copy only with plain values"
        log_action "MIGRATION 5.21.0: page cache maps (tracking values)" 2>/dev/null || true
    else
        cp -p "$bak" "$CACHE_MAPS_FILE"
        echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
    fi
else
    echo "  page cache: no maps on this server (no app had its cache on)"
fi

echo "Migration 5.21.0 complete"
