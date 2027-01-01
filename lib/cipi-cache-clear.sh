#!/bin/bash
#############################################
# Cipi — empty an app's nginx page cache, or read how it is set up
# (sudoers-restricted)
#
# The pages nginx keeps for an app (cipi cache <app> on) belong to nginx's
# user: the app's own user cannot delete them. This is the one thing it may
# ask root for — through the rule `cipi cache <app> on` adds to
# /etc/sudoers.d/cipi-<app> — so that a deploy recipe, a script or a plugin
# can empty the cache when the content changes:
#
#   sudo /usr/local/bin/cipi-cache-clear <app>                    every page
#   sudo /usr/local/bin/cipi-cache-clear <app> /blog/post/ /blog/*  some pages
#   sudo /usr/local/bin/cipi-cache-clear <app> 'https://example.com/*' '--except=https://example.com/shop/*'
#                                                                 …but for some
#
# --except= takes the same forms as a page, as many times as needed; what it
# names is kept, whatever the rest of the line names. Without a page: every
# page but those. It counts among the pages a call may name. An older Cipi
# refuses the whole line ("not a page of …") and purges nothing; --status says
# purge_except: true where the option is known.
#
# …and so that the plugin can say how the cache it purges is set up — on or
# off, the time a page is kept, the size, on disk or in memory, the paths
# kept out, the pages it holds now:
#
#   sudo /usr/local/bin/cipi-cache-clear <app> --status            JSON, one line
#
# --status reads and nothing else: it deletes nothing, writes nothing, logs
# nothing, and answers with the cache off too. What it prints is the app's
# own part of `cipi cache <app> --json` and the version of Cipi — nothing of
# the server (its RAM, its paths) or of the other apps. It goes alone:
# `--status` next to a page is refused. No rule of its own in sudoers: the
# one for some pages (`cipi-cache-clear <app> *`) allows it already.
#
# Deploys run by Cipi (cipi deploy, the Git webhook, the panel) empty it by
# themselves; this is for everything else — a Deployer recipe of your own, a
# CI job over SSH, WordPress when a post is published.
#
# It takes the app's name and nothing else, only from that app's user or
# root, and deletes only the files under /var/cache/nginx/cipi/<app>, as
# nginx's user, without following a symlink. With the cache off it does
# nothing and says so. Prints the number of pages deleted.
#
# With `cipi cache <app> warm on`, what was purged is asked for again in the
# background, by Cipi, once this command has answered.
#
# Usage: cipi-cache-clear <app> [<path|url>…] [--except=<path|url>…]
#                                                (a trailing * : every page under it)
#        cipi-cache-clear <app> --status        how the cache is set up, as JSON
#############################################
set -uo pipefail

# sudo lets the caller's language through (LANG, LC_*), and in some of them
# [a-z] is more letters than these twenty-six. What is checked below — a name,
# a host, a path — is checked against the alphabet written here.
export LC_ALL=C
unset LANGUAGE

# Called through sudo by an app user: nothing from that environment is trusted.
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    unset CIPI_LIB CIPI_CONFIG CIPI_LOG CACHE_ROOT CACHE_CONF_DIR CACHE_NGINX_CONF CACHE_SITES_DIR \
          CACHE_UNIT_DIR CACHE_MEMINFO CACHE_TRASH_SYNC CACHE_SUDOERS_DIR \
          CACHE_WARM_PAUSE CACHE_WARM_CONNECT CACHE_WARM_HTTP_PORT CACHE_WARM_HTTPS_PORT CACHE_WARM_QUEUE_DIR CACHE_WARM_SYNC CIPI_BIN
fi

APP="${1:-}"
[[ $# -ge 1 && -n "$APP" ]] || { echo "Usage: cipi-cache-clear <app> [<path|url>…] [--except=<path|url>…] | <app> --status" >&2; exit 2; }
shift
TARGETS=("$@")
[[ "$APP" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { echo "cipi-cache-clear: invalid app name" >&2; exit 2; }
# --status: how the cache is set up. Alone — never with a page to purge.
STATUS=false
for t in "$@"; do
    [[ "$t" == "--status" ]] || continue
    [[ $# -eq 1 ]] || { echo "cipi-cache-clear: --status goes alone — cipi-cache-clear ${APP} --status" >&2; exit 2; }
    STATUS=true
done
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" && "${SUDO_USER}" != "$APP" ]]; then
    if [[ "$STATUS" == true ]]; then
        echo "cipi-cache-clear: only '${APP}' (or root) may read the cache of '${APP}'" >&2
    else
        echo "cipi-cache-clear: only '${APP}' (or root) may empty the cache of '${APP}'" >&2
    fi
    exit 2
fi
if [[ "$(id -u)" -ne 0 ]]; then
    echo "cipi-cache-clear: run it with sudo — sudo /usr/local/bin/cipi-cache-clear ${APP}$([[ "$STATUS" == true ]] && echo ' --status')" >&2
    exit 2
fi

if [[ -z "${CIPI_LIB:-}" ]]; then readonly CIPI_LIB="/opt/cipi/lib"; fi
if [[ -z "${CIPI_CONFIG:-}" ]]; then readonly CIPI_CONFIG="/etc/cipi"; fi
if [[ -z "${CIPI_LOG:-}" ]]; then readonly CIPI_LOG="/var/log/cipi"; fi

# shellcheck source=/dev/null
source "${CIPI_LIB}/vault.sh" || { echo "cipi-cache-clear: Cipi's libraries are not readable" >&2; exit 1; }
app_get() { vault_read apps.json | jq -r --arg a "$1" --arg k "$2" '.[$a][$k] // empty'; }
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh" || { echo "cipi-cache-clear: lib/cache.sh is missing — cipi self-update" >&2; exit 1; }

if [[ "$STATUS" == true ]]; then
    vault_read apps.json 2>/dev/null | jq -e --arg a "$APP" 'type == "object" and has($a)' >/dev/null 2>&1 \
        || { echo "cipi-cache-clear: no app called '${APP}'" >&2; exit 2; }
    cache_status_own_json "$APP" || { echo "cipi-cache-clear: could not read the cache of '${APP}'" >&2; exit 1; }
    exit 0
fi

if ! cache_enabled "$APP"; then
    echo "The page cache of '${APP}' is off — nothing to empty (cipi cache ${APP} on)"
    exit 0
fi
mkdir -p "$CIPI_LOG" 2>/dev/null || true
if (( ${#TARGETS[@]} > 0 )); then
    PAGES=(); EXCEPT=(); but=""; kept=""
    for t in "${TARGETS[@]}"; do
        if [[ "$t" == --except=* ]]; then EXCEPT+=("${t#--except=}"); else PAGES+=("$t"); fi
    done
    # Exceptions and no page: every page but those — never a clear of them all.
    if (( ${#PAGES[@]} == 0 )); then PAGES=("/*"); TARGETS+=("/*"); fi
    if (( ${#EXCEPT[@]} > 0 )); then but=" but ${#EXCEPT[@]} exception(s)"; kept=", ${#EXCEPT[@]} exception(s) kept"; fi
    (( ${#TARGETS[@]} <= CACHE_PURGE_MAX )) || { echo "cipi-cache-clear: at most ${CACHE_PURGE_MAX} pages at once${but:+, the exceptions among them}" >&2; exit 2; }
    # shellcheck disable=SC2034  # _cache_purge_target reads it
    CACHE_HOSTS_KNOWN=$(_cache_app_hosts "$APP")
    for t in "${PAGES[@]}"; do
        _cache_purge_target "$APP" "$t" >/dev/null || { echo "cipi-cache-clear: not a page of '${APP}': ${t}" >&2; exit 2; }
    done
    # Named with its option, and it stays so: the WordPress plugin reads '--except=' in
    # this message, to ask a Cipi without the option again with no exceptions.
    for t in "${EXCEPT[@]}"; do
        _cache_purge_target "$APP" "$t" >/dev/null || { echo "cipi-cache-clear: not a page of '${APP}': --except=${t}" >&2; exit 2; }
    done
    n=$(cache_purge "$APP" "${TARGETS[@]}") || { echo "cipi-cache-clear: could not purge the pages of '${APP}'" >&2; exit 1; }
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] PAGE CACHE PURGED: ${APP} (${n}) ${PAGES[*]:0:5}${but} by ${SUDO_USER:-root}" >> "${CIPI_LOG}/cipi.log" 2>/dev/null || true
    # Until 6.1.0 only `cipi cache <app> purge` warmed: a purge from WordPress,
    # which comes here, left the first visitor waiting whatever the setting.
    cache_warm_after_purge "$APP" "${PAGES[@]}"
    echo "Page cache of '${APP}': ${n} file(s) purged for ${#PAGES[@]} page(s)${kept}"
    exit 0
fi
n=$(cache_clear "$APP") || { echo "cipi-cache-clear: could not empty the cache of '${APP}'" >&2; exit 1; }
echo "[$(date '+%Y-%m-%d %H:%M:%S')] PAGE CACHE CLEARED: ${APP} (${n}) by ${SUDO_USER:-root}" >> "${CIPI_LOG}/cipi.log" 2>/dev/null || true
cache_warm_after_purge "$APP"
echo "Page cache of '${APP}' emptied — ${n} page(s)"
exit 0
