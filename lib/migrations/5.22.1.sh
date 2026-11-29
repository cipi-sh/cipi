#!/bin/bash
#############################################
# Cipi Migration 5.22.1
#
#  The PHP-FPM error log of every app, there from the start. PHP creates
#  ~/logs/php-fpm-error.log at the first error a request raises, and a
#  Laravel app, whose errors go to storage/logs, may never raise one: the
#  panel's PHP-FPM filter then found no file and told to update the server.
#  From this release the file is created with the pool (app create, PHP
#  switch, limits); this creates it for the apps that already have a pool.
#
#  Every PHP app (Laravel or custom), none named: a Node app has no pool. The
#  file is created empty, as the app user — ~/logs is the app's, and root
#  does not create files there — with the mode PHP itself gives it. A file
#  or a link already there is left as it is. Nothing here stops the update.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
RED="${RED:-}"; GREEN="${GREEN:-}"; YELLOW="${YELLOW:-}"; CYAN="${CYAN:-}"; DIM="${DIM:-}"; NC="${NC:-}"; BOLD="${BOLD:-}"

echo "Migration 5.22.1 — the PHP-FPM error log of every PHP app..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

apps=$(vault_read apps.json 2>/dev/null \
    | jq -r 'to_entries[] | select((.value.runtime // "") != "node") | .key' 2>/dev/null) || apps=""

made=0; had=0; left=""
while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    [[ -d "/home/${app}/logs" ]] || continue
    f="/home/${app}/logs/php-fpm-error.log"
    if [[ -e "$f" || -L "$f" ]]; then had=$((had + 1)); continue; fi
    if app_php_error_log "$app"; then made=$((made + 1)); else left="${left} ${app}"; fi
done <<< "$apps"

echo "  php-fpm-error.log: created for ${made} app(s), already there for ${had}"
[[ -z "$left" ]] || echo "  WARNING: not created for:${left} — PHP creates it at the first error; the panel shows it from then on"
echo "Migration 5.22.1 complete"
exit 0
