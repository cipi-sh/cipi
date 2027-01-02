#!/bin/bash
#############################################
# Cipi — an app changes what its page cache keeps out (sudoers-restricted)
#
# Which cookie makes a page another page, which parameter of a campaign does
# not: who manages the site knows, and could not say it to nginx. `cipi cache
# <app> cookies|params|exclude` are root's and the panel's. With
# `cipi cache <app> app-rules on` — root's choice, app by app, off until then —
# the app's own user changes those three lists through this command (#684):
#
#   sudo /usr/local/bin/cipi-cache-rules <app>                         the lists
#   sudo /usr/local/bin/cipi-cache-rules <app> cookies add pll_language
#   sudo /usr/local/bin/cipi-cache-rules <app> params  set aff_id ref
#   sudo /usr/local/bin/cipi-cache-rules <app> exclude remove '/cart*'
#   sudo /usr/local/bin/cipi-cache-rules <app> cookies set             none
#
# The three lists and nothing else: not the time, the size, the storage, on
# and off. Cipi's own rules stay: a cookie and a path only add reasons to skip
# the cache. A parameter does the opposite — links that carry it share one
# page — and stays within the app; the names WordPress and WooCommerce read
# (s, p, add-to-cart…) are refused here, because every visitor would get the
# first one's page. Root may still add one: cipi cache <app> params add.
#
# It takes the app's name, only from that app's user or root. Each name is
# checked as `cipi cache` checks it, with the same maximums, and `cipi cache`
# makes the change: nginx -t, and everything back when nginx refuses.
#
# A change reloads nginx, which serves every app of the server: one at a
# time, and CACHE_RULES_MAX in CACHE_RULES_WINDOW seconds for an app. One that
# leaves the list as it is changes nothing and does not count.
#
# The answer is one line of JSON: what `cipi-cache-clear <app> --status` says,
# after the change, and "changed". "active" is true when nginx has these rules
# in the app's vhost, false when they wait for the cache to be turned on.
# On error: nothing on standard output, a line on standard error, and
#   1  not done (nginx refused it, and it is as it was)
#   2  refused: another app, not allowed by root, not a name, too many
#   3  too many changes: the line says for how many seconds
#
# Usage: cipi-cache-rules <app> [cookies|params|exclude add|remove|set <name|path>…]
#############################################
set -uo pipefail

# What is checked below is checked against the alphabet written here, not
# against the caller's language (see cipi-cache-clear).
export LC_ALL=C
unset LANGUAGE

say() { echo "cipi-cache-rules: $*" >&2; }

# Called through sudo by an app user: nothing from that environment is trusted.
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    unset CIPI_LIB CIPI_CONFIG CIPI_LOG CIPI_BIN CACHE_ROOT CACHE_CONF_DIR CACHE_NGINX_CONF CACHE_SITES_DIR \
          CACHE_UNIT_DIR CACHE_MEMINFO CACHE_SUDOERS_DIR CACHE_RULES_DIR CACHE_RULES_MAX CACHE_RULES_WINDOW
fi

APP="${1:-}"; LIST="${2:-}"; ACTION="${3:-}"
USAGE="Usage: cipi-cache-rules <app> [cookies|params|exclude add|remove|set <name|path>…]"
[[ -n "$APP" ]] || { echo "$USAGE" >&2; exit 2; }
[[ "$APP" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { say "invalid app name"; exit 2; }
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" && "${SUDO_USER}" != "$APP" ]]; then
    say "only '${APP}' (or root) may change the cache rules of '${APP}'"; exit 2
fi
[[ "$(id -u)" -eq 0 ]] || { say "run it with sudo — sudo /usr/local/bin/cipi-cache-rules ${APP}"; exit 2; }

if [[ -z "${CIPI_LIB:-}" ]]; then readonly CIPI_LIB="/opt/cipi/lib"; fi
if [[ -z "${CIPI_CONFIG:-}" ]]; then readonly CIPI_CONFIG="/etc/cipi"; fi
if [[ -z "${CIPI_LOG:-}" ]]; then readonly CIPI_LOG="/var/log/cipi"; fi
CIPI_BIN="${CIPI_BIN:-/usr/local/bin/cipi}"
CACHE_RULES_DIR="${CACHE_RULES_DIR:-/var/lib/cipi/cache-rules}"
CACHE_RULES_MAX="${CACHE_RULES_MAX:-10}"
CACHE_RULES_WINDOW="${CACHE_RULES_WINDOW:-600}"

# shellcheck source=/dev/null
source "${CIPI_LIB}/vault.sh" || { say "Cipi's libraries are not readable"; exit 1; }
app_get() { vault_read apps.json | jq -r --arg a "$1" --arg k "$2" '.[$a][$k] // empty'; }
# shellcheck source=/dev/null
source "${CIPI_LIB}/cache.sh" || { say "lib/cache.sh is missing — cipi self-update"; exit 1; }

vault_read apps.json 2>/dev/null | jq -e --arg a "$APP" 'type == "object" and has($a)' >/dev/null 2>&1 \
    || { say "no app called '${APP}'"; exit 2; }
cache_app_rules "$APP" || { say "'${APP}' may not change its cache rules. Root allows it: cipi cache ${APP} app-rules on"; exit 2; }

answer() {   # <changed: true|false>
    cache_status_own_json "$APP" | jq -c --argjson c "$1" '. + {changed: $c}'
}

if [[ -z "$LIST" ]]; then answer false; exit 0; fi
case "$LIST" in
    cookies) now=$(_cache_cookies_json "$APP");  norm=cache_cookie_normalize;  max=$CACHE_COOKIES_MAX; what="the name of a cookie (letters, digits, _ and -, a * at its end)" ;;
    params)  now=$(_cache_params_json "$APP");   norm=cache_param_normalize;   max=$CACHE_PARAMS_MAX;  what="the name of a parameter (letters, digits, _ and -)" ;;
    exclude) now=$(_cache_excludes_json "$APP"); norm=cache_exclude_normalize; max=$CACHE_EXCLUDE_MAX; what="a path (/cart*, /feed)" ;;
    *) say "no list called '${LIST}'"; echo "$USAGE" >&2; exit 2 ;;
esac
[[ "$ACTION" == add || "$ACTION" == remove || "$ACTION" == set ]] || { echo "$USAGE" >&2; exit 2; }
shift 3
if [[ "$ACTION" != set && $# -eq 0 ]]; then say "nothing to ${ACTION}"; exit 2; fi
# Before each is looked at: a line with a million names is not read through.
(( $# <= max )) || { say "at most ${max} in the list '${LIST}'"; exit 2; }
# The query of a WordPress page, a shop's and a language's: never tracking.
RESERVED=' s p page page_id paged cpage pagename name m year monthnum day w hour minute second cat category_name tag tag_id author author_name taxonomy term post_type attachment attachment_id feed preview preview_id preview_nonce replytocom rest_route wc-ajax wc-api add-to-cart remove_item undo_item quantity variation_id product_id orderby order min_price max_price rating_filter product_cat product_tag product-page order-received order-pay key lang language currency '
given='[]'
for n in "$@"; do
    k=$("$norm" "$n") || { say "not ${what}: ${n:0:80}"; exit 2; }
    if [[ "$LIST" == params && "$ACTION" != remove ]] && [[ "$RESERVED" == *" ${k,,} "* || "${k,,}" == filter_* ]]; then
        say "'${k}' changes the page (WordPress or WooCommerce reads it): not a tracking parameter"; exit 2
    fi
    given=$(jq -c --arg k "$k" 'if index($k) then . else . + [$k] end' <<< "$given")
done
case "$ACTION" in
    add)    new=$(jq -c --argjson g "$given" '. + ($g - .)' <<< "$now") ;;
    remove) new=$(jq -c --argjson g "$given" '. - $g' <<< "$now") ;;
    set)    new="$given" ;;
esac
(( $(jq 'length' <<< "$new") <= max )) || { say "at most ${max} in the list '${LIST}'"; exit 2; }
if [[ "$new" == "$now" ]]; then answer false; exit 0; fi

# One change at a time on the whole server, counted before it is made.
install -d -m 700 "$CACHE_RULES_DIR" 2>/dev/null || { say "could not use ${CACHE_RULES_DIR}"; exit 1; }
exec 9>"${CACHE_RULES_DIR}/.lock"
flock -w 30 9 || { say "another change is being made — try again"; exit 3; }
seen="${CACHE_RULES_DIR}/${APP}"; t=$(date +%s)
mapfile -t times < <(awk -v from=$((t - CACHE_RULES_WINDOW)) '/^[0-9]+$/ && $1 > from' "$seen" 2>/dev/null)
if (( ${#times[@]} >= CACHE_RULES_MAX )); then
    say "${#times[@]} changes in $((CACHE_RULES_WINDOW / 60)) minutes — each one reloads nginx. Again in $(( times[0] + CACHE_RULES_WINDOW - t + 1 )) seconds"
    exit 3
fi
printf '%s\n' ${times[@]+"${times[@]}"} "$t" | sed '/^$/d' > "${seen}.new" && mv -f "${seen}.new" "$seen"

# `cipi cache` makes it, with an environment of its own and no name of an
# option among the arguments: a path starts with /, and the two names cannot
# start with two hyphens here.
mapfile -t args < <(jq -r '.[]' <<< "$new")
for n in ${args[@]+"${args[@]}"}; do [[ "$n" != --* ]] || { say "not ${what}: ${n}"; exit 2; }; done
if ! out=$(env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 TERM=dumb \
        "$CIPI_BIN" cache "$APP" "$LIST" set ${args[@]+"${args[@]}"} 2>&1 9>&- < /dev/null); then
    say "$(sed 's/\x1b\[[0-9;]*m//g' <<< "$out" | grep -m1 'ERROR' | sed 's/^.*\[ERROR\] *//' | head -c 300 || true)"
    exit 1
fi
mkdir -p "$CIPI_LOG" 2>/dev/null || true
echo "[$(date '+%Y-%m-%d %H:%M:%S')] PAGE CACHE RULES: ${APP} ${LIST} $(jq -r 'join(",")' <<< "$new") by ${SUDO_USER:-root}" >> "${CIPI_LOG}/cipi.log" 2>/dev/null || true
answer true
