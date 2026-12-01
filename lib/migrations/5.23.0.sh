#!/bin/bash
#############################################
# Cipi Migration 5.23.0
#
#  Exact names under another app's wildcard. nginx answers a request with the
#  servers of the socket it came in on: an app on *.example.com with HTTPS
#  answered https://crm.example.com when the app of crm.example.com had no
#  HTTPS of its own (or, with HTTP/3 on, a vhost that does not answer QUIC —
#  the panel's). From this release Cipi writes a guard before every reload:
#  such a name is held on that socket, and refused there, so it never reaches
#  the wildcard's app (nginx_wildcard_guard_sync, lib/common.sh). This writes
#  it once now, from what nginx loads, and reloads nginx when it is needed.
#
#  Nothing changes on a server without a wildcard, or where every name under
#  one has HTTPS. Nothing here stops the update.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
RED="${RED:-}"; GREEN="${GREEN:-}"; YELLOW="${YELLOW:-}"; CYAN="${CYAN:-}"; DIM="${DIM:-}"; NC="${NC:-}"; BOLD="${BOLD:-}"

echo "Migration 5.23.0 — names under another app's wildcard..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

if ! command -v nginx >/dev/null 2>&1; then
    echo "  nginx is not installed — nothing to do"
    echo "Migration 5.23.0 complete"
    exit 0
fi

link="${CIPI_NGINX_ENABLED}/${CIPI_WILDCARD_GUARD}"
before=""; [[ -L "$link" ]] && before=$(cat "$link" 2>/dev/null || true)
nginx_wildcard_guard_sync || true
after=""; [[ -L "$link" ]] && after=$(cat "$link" 2>/dev/null || true)

held=$(nginx_wildcard_guard_plan 2>/dev/null | awk -F'\t' '{ print $2 " (under " $3 ")" }' | paste -sd, - | sed 's/,/, /g' || true)
if [[ "$before" == "$after" ]]; then
    if [[ -n "$held" ]]; then echo "  Guard already in place: ${held}"; else echo "  No name under another app's wildcard needs it"; fi
elif nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1; then
    if [[ -n "$held" ]]; then
        echo "  Held on 443, no longer answered by the wildcard's app: ${held}"
        echo "  HTTPS of their own: sudo cipi ssl install <app> — report: sudo cipi nginx wildcards"
    else
        echo "  Guard removed: nothing to hold"
    fi
else
    echo "  WARNING: nginx was not reloaded (nginx -t) — the guard is written and loads at the next reload"
fi
echo "Migration 5.23.0 complete"
exit 0
