#!/bin/bash
#############################################
# Cipi — nginx page cache per app (cipi cache)
#
# OPcache, which every PHP on a Cipi server has on, keeps the compiled code
# of an app in memory: PHP no longer parses its files at every request, but
# it still runs — WordPress boots, loads its plugins, asks the database, and
# builds the same page again for every visitor. That is what takes the time.
#
# This is the other cache: nginx keeps the page PHP made and answers the
# next visitors with it, without starting PHP at all. For a WordPress site, a
# blog, a brochure site or any app whose pages are the same for everyone who
# is not signed in, a page comes back in a millisecond instead of a few
# hundred, and a small server holds a traffic peak that would have filled its
# PHP pool. It does nothing for pages that are different for each visitor,
# and it is not asked to: those are never cached.
#
#   cipi cache <app> on [--ttl=10m] [--size=256m] [--storage=disk|memory]
#   cipi cache <app> off
#   cipi cache <app> ttl 10m
#   cipi cache <app> size 512m
#   cipi cache <app> storage memory|disk
#   cipi cache <app> clear
#   cipi cache <app> exclude [add|remove|set <path>…]
#   cipi cache <app> cookies [add|remove|set <name>…]
#   cipi cache <app> object [on|off|memory|flush|status]   (WordPress: lib/object-cache.sh)
#   cipi cache <app> [status] [--json]
#   cipi cache [list] [--json]
#
# One zone per app (fastcgi_cache for PHP-FPM, proxy_cache for Octane), its
# files in /var/cache/nginx/cipi/<app> — on disk, or in a tmpfs of its own
# (storage memory). Off unless turned on.
#
# What is never cached — every rule fails towards "not cached", a page that
# is slower, never towards a private page shown to someone else:
#   - anything but GET and HEAD (nginx's own rule);
#   - a request with a session or login cookie: WordPress and WooCommerce
#     (wordpress_logged_in_, wp-postpass_, comment_author_, the cart), PHP's
#     PHPSESSID, Laravel's <app>_session or <app>-session (the skeleton's
#     default since Laravel 11, and Acorn's) and remember_web_. Not
#     sbjs_session: WooCommerce's order attribution sets it in JavaScript for
#     every visitor — analytics, not a session;
#   - a request with an Authorization header (API tokens, basic auth);
#   - /wp-admin, wp-login.php, xmlrpc.php, wp-cron.php, wp-comments-post.php
#     — at the root, or in /wp/ where Bedrock and Radicle keep WordPress —
#     /wp-json and the routes of cipi/agent;
#   - a URL with a query string, unless it only carries tracking parameters
#     (utm_*, fbclid, gclid… — CACHE_TRACKING_PARAMS): searches, filters and
#     previews stay live. The links of a campaign are cached, and as one page:
#     /?fbclid=AAA and /?fbclid=BBB are the same copy (the path and a mark of
#     its own, never the page without parameters — what PHP made for an ad
#     click is not shown to the visitors who came without one);
#   - a response that sets a cookie, or says Cache-Control: private, no-cache
#     or no-store. The app's headers are respected — nothing here ignores
#     them — so what WordPress and WooCommerce mark as private stays private,
#     and a Laravel app, which marks every response "no-cache, private" by
#     default, caches only the responses it marks public itself;
#   - the paths the app adds itself (cipi cache <app> exclude add '/cart*'):
#     a page that is different for each visitor without a cookie or a header
#     saying so, a feed, a page with a counter;
#   - a request with a cookie the app names itself (cipi cache <app> cookies
#     add wmc_current_currency): a currency or a language chosen through a
#     cookie makes another page, and Cipi cannot know every plugin's. Such a
#     visitor reaches PHP; the others keep the cached page.
#
# The time to live is for pages that say nothing: a response with its own
# Cache-Control max-age (or X-Accel-Expires) is kept that long instead. A
# page that expired is served once more while nginx fetches the new one, and
# when PHP is down the cached copy keeps answering.
#
# Emptied by `cipi cache <app> clear`, by the panel, after every successful
# deploy and rollback, and — as the app's own user, for a recipe, a script or
# a plugin — by `sudo /usr/local/bin/cipi-cache-clear <app>`. The same user
# reads how its cache is set up with `… cipi-cache-clear <app> --status`.
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

[[ -z "${CACHE_CONF_DIR:-}" ]] && CACHE_CONF_DIR="/etc/nginx/conf.d"
[[ -z "${CACHE_ROOT:-}" ]] && CACHE_ROOT="/var/cache/nginx/cipi"
[[ -z "${CACHE_NGINX_CONF:-}" ]] && CACHE_NGINX_CONF="/etc/nginx/nginx.conf"
[[ -z "${CACHE_SITES_DIR:-}" ]] && CACHE_SITES_DIR="/etc/nginx/sites-available"
CACHE_MAPS_FILE="${CACHE_CONF_DIR}/cipi-cache-maps.conf"
CACHE_DEFAULT_TTL="10m"
CACHE_DEFAULT_SIZE="256m"
# Paths of its own an app may keep out of its cache.
CACHE_EXCLUDE_MAX=50
# Cookies of its own that keep a request out of its cache.
CACHE_COOKIES_MAX=20
# The tracking parameters an app adds to the server's own (cipi cache <app> params).
CACHE_PARAMS_MAX=20
# Warming (cipi cache <app> warm): how many pages at most, and the pause between two.
CACHE_WARM_MAX=200
[[ -z "${CACHE_WARM_PAUSE:-}" ]] && CACHE_WARM_PAUSE="0.3"
[[ -z "${CACHE_WARM_CONNECT:-}" ]] && CACHE_WARM_CONNECT="127.0.0.1"
[[ -z "${CACHE_WARM_QUEUE_DIR:-}" ]] && CACHE_WARM_QUEUE_DIR="/run/cipi-cache-warm"
[[ -z "${CACHE_WARM_HTTP_PORT:-}" ]] && CACHE_WARM_HTTP_PORT="80"
[[ -z "${CACHE_WARM_HTTPS_PORT:-}" ]] && CACHE_WARM_HTTPS_PORT="443"
# The parameters a link carries for an analytics or an ad platform, and that
# change nothing in the page: a URL whose query string is made of these only
# is cached, as one copy for all of them. Each is a name, or a name and
# [a-z0-9_]+ for a family (utm_source, utm_medium…). What a page reads to
# change itself is not here: ref and aff (affiliate plugins read them on the
# server and set a cookie), ao_noptimize (Autoptimize), age-verified, s, p.
# One name that is missing keeps the whole link out: Google Ads adds gad_source
# and gad_campaignid next to gclid, and every click reached PHP (#685). The
# last line: Snapchat (ScCid), Reddit, Nextdoor, Taboola, Outbrain, Yandex's
# search, the names Campaign Manager 360 passes on for TikTok and Yahoo, and
# Adobe Advertising (ef_id, s_kwcid). The maps match whatever the case.
CACHE_TRACKING_PARAMS=(
    'utm_[a-z0-9_]+' fbclid gclid gbraid wbraid dclid msclkid yclid twclid ttclid
    'gad_[a-z0-9_]+' gclsrc
    li_fat_id srsltid epik igshid igsh _kx mc_cid mc_eid _ga _gl
    'mtm_[a-z0-9_]+' 'pk_[a-z0-9_]+' _hsenc _hsmi 'hsa_[a-z0-9_]+'
    cn-reloaded usqp fb_action_ids fb_action_types fb_source
    sccid rdt_cid ndclid tblci dicbo ysclid ttcid vmcid ef_id s_kwcid
)
# What the value of such a parameter may be made of, for the link to be one of
# them. The first click on a link writes the copy every other click gets, and
# PHP made it with that click's values in front of it: a page that prints
# utm_source would print the first visitor's to everyone. So only values that
# say nothing to a browser share the copy — letters, digits, . _ ~ * , : @ ! /
# + | -, a space or one of those written as %XX, the bytes of an accented
# letter, and the = that pads the end of an encoded id (igshid=…==). No < > "
# ' & ( ) ; \ and no % of anything else: a link that carries one is a query
# string like any other — never cached, PHP answers it. Lower case here; the
# maps match it whatever the case.
CACHE_TRACKING_VALUE='(?:[a-z0-9._~*,:@!/+|-]|%(?:2[01a-f]|3a|40|5f|7[ce]|[89a-f][0-9a-f]))*(?:={1,2}|(?:%3d){1,2})?'
# What the path of such a link is kept under, instead of its query string: a
# query string no request can send as tracking only (no "="), so the copy is
# found by nothing else, and `purge /page/` takes it along with the page.
CACHE_TRACKING_MARK="cipi-tracking"
# Set by cache_render for the vhost being written.
CACHE_FPM_BLOCK=""
CACHE_PROXY_BLOCK=""
CACHE_HEADER_LINE=""

_cache_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_cache_zone_file() { echo "${CACHE_CONF_DIR}/cipi-cache-${1}.conf"; }
_cache_dir() { echo "${CACHE_ROOT}/${1}"; }

# The user nginx's workers run as: the owner of what is in the cache.
_cache_nginx_user() {
    local u
    u=$(awk '$1 == "user" { gsub(/;/, "", $2); print $2; exit }' "$CACHE_NGINX_CONF" 2>/dev/null || true)
    [[ "$u" =~ ^[a-z_][a-z0-9_-]*$ ]] || u="www-data"
    echo "$u"
}

# "10m" → 600. Seconds, minutes, hours, days; one second to thirty days.
cache_ttl_seconds() {
    local t="${1:-}" n
    [[ "$t" =~ ^([1-9][0-9]{0,6})(s|m|h|d)$ ]] || return 1
    n="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in
        m) n=$((n * 60)) ;;
        h) n=$((n * 3600)) ;;
        d) n=$((n * 86400)) ;;
    esac
    (( n >= 1 && n <= 2592000 )) || return 1
    echo "$n"
}

# "256m", "2g": 16 MB to 100 GB.
cache_size_valid() {
    local s="${1:-}" mb
    [[ "$s" =~ ^([1-9][0-9]{0,5})(m|g)$ ]] || return 1
    mb="${BASH_REMATCH[1]}"
    [[ "${BASH_REMATCH[2]}" == g ]] && mb=$((mb * 1024))
    (( mb >= 16 && mb <= 102400 ))
}

# What serves the app's pages: fastcgi (PHP-FPM: Laravel, WordPress, any PHP
# app), proxy (Octane), or nothing a page cache is written for (Node).
cache_app_kind() {   # <app>
    local app="$1"
    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        return 0
    elif [[ -n "$(app_get "$app" octane)" && -n "$(app_get "$app" octane_port)" && "$(app_get "$app" custom)" != "true" ]]; then
        echo proxy
    else
        echo fastcgi
    fi
}

# Not `// empty`: jq reads false as nothing there, and "off" is a setting.
_cache_setting() {   # <app> <key>
    vault_read apps.json 2>/dev/null | jq -r --arg a "$1" --arg k "$2" \
        '(.[$a].page_cache // {})[$k] | if . == null then empty else tostring end' 2>/dev/null || true
}

cache_enabled() { [[ "$(_cache_setting "$1" enabled)" == "true" ]]; }

cache_ttl() {
    local t; t=$(_cache_setting "$1" ttl)
    cache_ttl_seconds "$t" >/dev/null 2>&1 || t="$CACHE_DEFAULT_TTL"
    echo "$t"
}

cache_size() {
    local s; s=$(_cache_setting "$1" size)
    cache_size_valid "$s" || s="$CACHE_DEFAULT_SIZE"
    echo "$s"
}

# Emptied after a successful deploy unless the app said no.
cache_clear_on_deploy() { [[ "$(_cache_setting "$1" clear_on_deploy)" != "false" ]]; }

# A path the app keeps out of its cache, as it is kept: "/cart*", "/feed",
# "/shop/*/reviews". It starts with / (added when missing) and is made of
# letters, digits, . _ ~ % - / and of * for "anything, slashes included" —
# nothing nginx's configuration or a regular expression could read as its
# own. 1 when it is not one; "/*" is every page, which is `cache <app> off`.
cache_exclude_normalize() {   # <path>
    local p="${1:-}"
    [[ -n "$p" ]] || return 1
    [[ "$p" == /* ]] || p="/${p}"
    [[ "$p" =~ ^/[A-Za-z0-9._~%/*-]{0,127}$ ]] || return 1
    while [[ "$p" == *'**'* ]]; do p="${p//\*\*/*}"; done
    [[ "$p" != "/*" ]] || return 1
    printf '%s\n' "$p"
}

# What nginx matches $request_uri with (case does not count). Without a
# final *, the path itself — with or without its last slash, and whatever
# its query string; with it, everything that starts so.
_cache_exclude_regex() {   # <normalized path>
    local p="$1" r
    r="${p//./\\.}"
    r="${r//\*/[^?]*}"
    if [[ "$p" == *'*' ]]; then
        printf '^%s\n' "$r"
    else
        printf '^%s/?(\\?|$)\n' "${r%/}"
    fi
}

# The app's own paths, one per line — only what is one (the file is the
# app's settings, not something to trust).
cache_excludes() {   # <app>
    local p n
    while IFS= read -r p; do
        n=$(cache_exclude_normalize "$p") || continue
        printf '%s\n' "$n"
    done < <(vault_read apps.json 2>/dev/null | jq -r --arg a "$1" \
        '(.[$a].page_cache.exclude // []) | if type == "array" then .[] else empty end | strings' 2>/dev/null || true)
}

# A cookie the app names, as it is kept: "wmc_current_currency", or
# "pll_*" for every cookie whose name starts so. Letters, digits, _ and - —
# what a cookie's name is made of in practice, and nothing a regular
# expression or nginx's configuration could read as its own — 64 at most, a
# * at its end only. 1 when it is not one; "*" alone is every cookie.
cache_cookie_normalize() {   # <name>
    local n="${1:-}"
    [[ "$n" =~ ^[A-Za-z0-9_-]{1,64}\*?$ ]] || return 1
    printf '%s\n' "$n"
}

# What nginx matches in the Cookie header for it: the name, then "="; with a
# * at its end, any name that starts so.
_cache_cookie_regex() {   # <normalized name>
    if [[ "$1" == *'*' ]]; then printf '%s[^=;]*\n' "${1%\*}"; else printf '%s\n' "$1"; fi
}

# The app's own cookies, one per line — only what is one (the file is the
# app's settings, not something to trust).
cache_cookies() {   # <app>
    local c n
    while IFS= read -r c; do
        n=$(cache_cookie_normalize "$c") || continue
        printf '%s\n' "$n"
    done < <(vault_read apps.json 2>/dev/null | jq -r --arg a "$1" \
        '(.[$a].page_cache.cookies // []) | if type == "array" then .[] else empty end | strings' 2>/dev/null || true)
}

# A tracking parameter of the app's own: a name as a query string carries
# it. Letters, digits, _ and - — nothing nginx's regular expression would read
# as its own — 64 at most. 1 when it is not one.
cache_param_normalize() {   # <name>
    local n="${1:-}"
    [[ "$n" =~ ^[A-Za-z_][A-Za-z0-9_-]{0,63}$ ]] || return 1
    printf '%s\n' "$n"
}

# The app's own tracking parameters, one per line.
cache_params() {   # <app>
    local c n
    while IFS= read -r c; do
        n=$(cache_param_normalize "$c") || continue
        printf '%s\n' "$n"
    done < <(vault_read apps.json 2>/dev/null | jq -r --arg a "$1" \
        '(.[$a].page_cache.params // []) | if type == "array" then .[] else empty end | strings' 2>/dev/null || true)
}

# ── what nginx reads ─────────────────────────────────────────

# "(utm_[a-z0-9_]+|fbclid|…)": the names of CACHE_TRACKING_PARAMS as one
# alternation. Only names nginx's regular expression reads as they are.
_cache_tracking_alternation() {
    local p out=""
    for p in "${CACHE_TRACKING_PARAMS[@]}"; do
        [[ "$p" =~ ^[a-z_][a-z0-9_-]*(\[a-z0-9_\]\+)?$ ]] || continue
        out+="${out:+|}${p}"
    done
    printf '(%s)' "$out"
}

# The rules that keep a request out of the cache, once for the server: a map
# is global in nginx, so it cannot be written in each vhost.
_cache_maps_text() {
    local text tracking
    tracking=$(_cache_tracking_alternation)
    text=$(cat <<'EOF'
# Managed by Cipi (cipi cache) — rewritten on update, do not edit.
# A request any of the cipi_cache_skip_ maps answers 1 for is neither served
# from an app's page cache nor stored in it.

# A session or a login: WordPress, WooCommerce, PHP's own session, Laravel
# (<app>_session, or <app>-session: Laravel 11+ and Acorn). sbjs_session is
# WooCommerce's order attribution, not a session: it would skip every visitor.
map $http_cookie $cipi_cache_skip_cookie {
    default 0;
    "~*(^|;\s*)(wordpress_logged_in_|wordpress_sec_|wp-postpass_|comment_author_|woocommerce_items_in_cart|woocommerce_cart_hash|wp_woocommerce_session_|edd_items_in_cart)" 1;
    "~*(^|;\s*)(?!sbjs_session=)(PHPSESSID|remember_web_[a-z0-9]*|[a-z0-9_-]*[_-]session)=" 1;
}

# Back offices, and what must reach PHP every time. WordPress's own files at
# the root, or in /wp/ where Bedrock and Radicle keep it (/wp/wp-admin/,
# /wp/wp-login.php); /wp-json is at the root there too.
map $request_uri $cipi_cache_skip_uri {
    default 0;
    "~*^/((wp/)?(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php)|wp-json(/|$)|cipi/)" 1;
}

# A query string — unless it is made of tracking parameters only, with
# values that say nothing to a browser (CACHE_TRACKING_VALUE in lib/cache.sh).
map $args $cipi_cache_skip_args {
    default 1;
    "" 0;
    "~*^(@TRACKING@=@VALUE@(&|$))+$" 0;
}

# An API token, basic auth.
map $http_authorization $cipi_cache_skip_auth {
    default 1;
    "" 0;
}

# What a page is kept under. A link with tracking parameters only — one value
# of fbclid for every click on an ad — is the path and a mark of its own: one
# copy for all of them, apart from the page without parameters. Anything
# else is the URI as the browser sent it. The path is taken from
# $request_uri, never from $uri: in the location that reaches PHP, $uri is
# /index.php already (try_files), and every page would share one key.
map $args $cipi_cache_tracking_only {
    default 0;
    "~*^(@TRACKING@=@VALUE@(&|$))+$" 1;
}

map $request_uri $cipi_cache_path {
    "~^(?<cipi_cache_p>[^?]*)" $cipi_cache_p;
}

map $cipi_cache_tracking_only $cipi_cache_key_uri {
    default $request_uri;
    1 "$cipi_cache_path?@MARK@";
}
EOF
)
    text="${text//@TRACKING@/$tracking}"
    text="${text//@VALUE@/$CACHE_TRACKING_VALUE}"
    printf '%s\n' "${text//@MARK@/$CACHE_TRACKING_MARK}"
}

_cache_maps_ensure() {
    local tmp
    install -d -m 755 "$CACHE_CONF_DIR" 2>/dev/null || return 1
    tmp=$(mktemp) || return 1
    _cache_maps_text > "$tmp"
    if [[ -f "$CACHE_MAPS_FILE" && ! -L "$CACHE_MAPS_FILE" ]] && cmp -s "$tmp" "$CACHE_MAPS_FILE"; then
        rm -f "$tmp"; return 0
    fi
    [[ -L "$CACHE_MAPS_FILE" ]] && rm -f "$CACHE_MAPS_FILE"
    install -m 644 "$tmp" "$CACHE_MAPS_FILE" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# WordPress' own addresses for the sites of a network in folders (cipi wp
# <app> multisite folders): the server's rule knows them at the root and in
# /wp/, and /one/wp-json/ was cached — a visitor got the old title from it until
# the copy expired (#678). In the app's own map, next to its paths: on any
# other app /one/wp-json/ is a page like the others. Nothing when it has none.
_cache_network_regex() {   # <app>
    [[ -n "$(app_get "$1" wp_multisite 2>/dev/null || true)" ]] || return 0
    printf '%s' '^/[^/?]+/((wp/)?(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php)|wp-json(/|$))'
}

# Why a request is kept out of the app's cache, for X-Cache-Skip (#647):
# X-Cache-Status says BYPASS, and not which rule. The first that applies, from
# the variables cache_render gives to nginx: auth, cookie, uri, exclude, args.
# Args is last: the back office with a query string is skipped for being the
# back office. The word is the rule's, never what matched it: the name of a
# cookie or a path would tell every visitor what the site runs. Only next to a
# BYPASS: a static file never asked the cache, whatever cookies came with it.
# Otherwise empty, and nginx sends no header with an empty value.
# The braces: in "$name0" the 0 is part of the name.
_cache_why_map() {   # <app> <excludes> <cookies> <params>
    local app="$1" own_uri="0" own_cookie="0" args="\${cipi_cache_skip_args}"
    if [[ -n "$2" ]]; then own_uri="\${cipi_cache_skip_${app}}"; fi
    if [[ -n "$3" ]]; then own_cookie="\${cipi_cache_own_cookie_${app}}"; fi
    if [[ -n "$4" ]]; then args="\${cipi_cache_skip_args_${app}}"; fi
    echo
    echo "map \"\${upstream_cache_status}:\${cipi_cache_skip_auth}\${cipi_cache_skip_cookie}${own_cookie}\${cipi_cache_skip_uri}${own_uri}${args}\" \$cipi_cache_why_${app} {"
    echo "    default \"\";"
    echo "    ~^BYPASS:1 auth;"
    echo "    ~^BYPASS:0(1|01) cookie;"
    echo "    ~^BYPASS:0001 uri;"
    echo "    ~^BYPASS:00001 exclude;"
    echo "    ~^BYPASS:000001 args;"
    echo "}"
}

# The app's zone: where its pages are kept, how much of the disk they may
# take, and room in memory for as many keys as that size holds. `inactive` is
# how long a page nobody asks for stays: an hour, or the time to live when
# that is longer. With it, the map of the paths the app keeps out of its
# cache and the one of its cookies — maps of its own, since a map is global
# in nginx.
_cache_zone_ensure() {   # <app> <fastcgi|proxy>
    local app="$1" kind="$2" file dir size ttl_s inactive nuser tmp excludes ex min_free="" cookies ck names="" params pm own="" alt network
    file=$(_cache_zone_file "$app"); dir=$(_cache_dir "$app")
    excludes=$(cache_excludes "$app")
    network=$(_cache_network_regex "$app")
    cookies=$(cache_cookies "$app")
    params=$(cache_params "$app")
    size=$(cache_size "$app")
    ttl_s=$(cache_ttl_seconds "$(cache_ttl "$app")")
    inactive=3600; (( ttl_s > inactive )) && inactive="$ttl_s"
    nuser=$(_cache_nginx_user)
    # In memory: the cache manager deletes the oldest pages before the tmpfs
    # is full, whatever max_size thinks is there.
    if _cache_is_mount "$dir"; then min_free=" min_free=$(_cache_tmpfs_margin_mb "$size")m"; fi
    # nginx makes the last directory itself, not its parents.
    install -d -m 755 "$CACHE_ROOT" 2>/dev/null || return 1
    if [[ ! -d "$dir" ]]; then
        install -d -m 700 -o "$nuser" -g "$nuser" "$dir" 2>/dev/null || install -d -m 700 "$dir" 2>/dev/null || return 1
    fi
    tmp=$(mktemp) || return 1
    {
        echo "# Managed by Cipi (cipi cache ${app}) — rewritten with the app's vhost."
        echo "${kind}_cache_path ${dir} levels=1:2 keys_zone=cipi_${app}:$(_cache_keys_zone_mb "$size")m max_size=${size}${min_free} inactive=${inactive}s use_temp_path=off;"
        # The paths the app keeps out of its cache (cipi cache <app> exclude).
        if [[ -n "$excludes$network" ]]; then
            echo
            echo "map \$request_uri \$cipi_cache_skip_${app} {"
            echo "    default 0;"
            while IFS= read -r ex; do
                if [[ -n "$ex" ]]; then echo "    \"~*$(_cache_exclude_regex "$ex")\" 1;"; fi
            done <<< "$excludes"
            if [[ -n "$network" ]]; then echo "    \"~*${network}\" 1;"; fi
            echo "}"
        fi
        # The cookies that keep a request out of it (cipi cache <app> cookies):
        # they add reasons to skip, and take none of the server's away.
        if [[ -n "$cookies" ]]; then
            while IFS= read -r ck; do
                if [[ -n "$ck" ]]; then names+="${names:+|}$(_cache_cookie_regex "$ck")"; fi
            done <<< "$cookies"
            echo
            echo "map \$http_cookie \$cipi_cache_own_cookie_${app} {"
            echo "    default 0;"
            echo "    \"~*(^|;\\s*)(${names})=\" 1;"
            echo "}"
        fi
        # Its own tracking parameters (cipi cache <app> params), next to the
        # server's: a link made of them only is cached as the page without them.
        # The server's maps are for every app, so this one has its own three.
        if [[ -n "$params" ]]; then
            while IFS= read -r pm; do
                if [[ -n "$pm" ]]; then own+="|${pm}"; fi
            done <<< "$params"
            alt=$(_cache_tracking_alternation); alt="${alt%)}${own})"
            echo
            echo "map \$args \$cipi_cache_skip_args_${app} {"
            echo "    default 1;"
            echo "    \"\" 0;"
            echo "    \"~*^(${alt}=${CACHE_TRACKING_VALUE}(&|\$))+\$\" 0;"
            echo "}"
            echo
            echo "map \$args \$cipi_cache_tracking_only_${app} {"
            echo "    default 0;"
            echo "    \"~*^(${alt}=${CACHE_TRACKING_VALUE}(&|\$))+\$\" 1;"
            echo "}"
            echo
            echo "map \$cipi_cache_tracking_only_${app} \$cipi_cache_key_uri_${app} {"
            echo "    default \$request_uri;"
            echo "    1 \"\$cipi_cache_path?${CACHE_TRACKING_MARK}\";"
            echo "}"
        fi
        _cache_why_map "$app" "$excludes$network" "$cookies" "$params"
    } > "$tmp"
    if [[ -f "$file" && ! -L "$file" ]] && cmp -s "$tmp" "$file"; then
        rm -f "$tmp"; return 0
    fi
    [[ -L "$file" ]] && rm -f "$file"
    install -m 644 "$tmp" "$file" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# A cache that is off keeps nothing in memory. Only a unit file left says
# there is something to undo: the check costs nothing for the other apps.
_cache_render_off_storage() {   # <app>
    local f; f=$(_cache_unit_file "$1" 2>/dev/null) || return 0
    if [[ -e "$f" || -L "$f" ]]; then _cache_storage_unmount "$1"; fi
    return 0
}

# For _create_nginx_vhost_http: writes the server's maps and the app's zone,
# and sets what goes in the vhost —
#   CACHE_HEADER_LINE   in the server block (X-Cache-Status: HIT, MISS, BYPASS…
#                       and X-Cache-Skip: the rule that kept a request out);
#   CACHE_FPM_BLOCK     in `location ~ \.php$`;
#   CACHE_PROXY_BLOCK   in `location @octane`.
# All empty, and the zone removed, when the app's cache is off. The header
# is at server level on purpose: an add_header inside a location would drop
# every header the server block sets there (nginx does not merge them).
cache_render() {   # <app>
    local app="$1" kind ttl_s nf skip file keyuri='$cipi_cache_key_uri'
    CACHE_FPM_BLOCK=""; CACHE_PROXY_BLOCK=""; CACHE_HEADER_LINE=""
    _cache_app_ok "$app" || return 0
    file=$(_cache_zone_file "$app")
    # Off for almost every app: one read of the settings, and done.
    if ! cache_enabled "$app"; then
        rm -f "$file" 2>/dev/null || true
        _cache_render_off_storage "$app"
        return 0
    fi
    kind=$(cache_app_kind "$app")
    if [[ -z "$kind" ]]; then
        rm -f "$file" 2>/dev/null || true
        _cache_render_off_storage "$app"
        return 0
    fi
    _cache_maps_ensure || return 1
    if ! _cache_storage_ensure "$app"; then
        warn "The page cache of '${app}' could not be put in memory — it is kept on disk meanwhile (cipi cache ${app} storage)"
    fi
    _cache_zone_ensure "$app" "$kind" || return 1
    ttl_s=$(cache_ttl_seconds "$(cache_ttl "$app")")
    # A page that is not there is cached for a minute at most: bots ask for
    # thousands of them, and a page created meanwhile must show up soon.
    nf=60; (( ttl_s < nf )) && nf="$ttl_s"
    skip='$cipi_cache_skip_cookie $cipi_cache_skip_uri $cipi_cache_skip_args $cipi_cache_skip_auth'
    if [[ -n "$(cache_excludes "$app")$(_cache_network_regex "$app")" ]]; then skip+=" \$cipi_cache_skip_${app}"; fi
    if [[ -n "$(cache_cookies "$app")" ]]; then skip+=" \$cipi_cache_own_cookie_${app}"; fi
    if [[ -n "$(cache_params "$app")" ]]; then
        skip="${skip/\$cipi_cache_skip_args /\$cipi_cache_skip_args_${app} }"
        keyuri="\$cipi_cache_key_uri_${app}"
    fi
    CACHE_HEADER_LINE='    add_header X-Cache-Status $upstream_cache_status always;'$'\n'
    CACHE_HEADER_LINE+="    add_header X-Cache-Skip \$cipi_cache_why_${app} always;"$'\n'
    if [[ "$kind" == fastcgi ]]; then
        CACHE_FPM_BLOCK="        fastcgi_cache cipi_${app};
        fastcgi_cache_key \"\$scheme\$request_method\$host${keyuri}\";
        fastcgi_cache_valid 200 301 ${ttl_s}s;
        fastcgi_cache_valid 404 ${nf}s;
        fastcgi_cache_bypass ${skip};
        fastcgi_no_cache ${skip};
        fastcgi_cache_lock on;
        fastcgi_cache_lock_timeout 10s;
        fastcgi_cache_use_stale updating error timeout http_500 http_503;
        fastcgi_cache_background_update on;
"
    else
        # \$http_upgrade: a WebSocket handshake is not a page.
        CACHE_PROXY_BLOCK="        proxy_cache cipi_${app};
        proxy_cache_key \"\$scheme\$request_method\$host${keyuri}\";
        proxy_cache_valid 200 301 ${ttl_s}s;
        proxy_cache_valid 404 ${nf}s;
        proxy_cache_bypass ${skip} \$http_upgrade;
        proxy_no_cache ${skip} \$http_upgrade;
        proxy_cache_lock on;
        proxy_cache_lock_timeout 10s;
        proxy_cache_use_stale updating error timeout http_500 http_503;
        proxy_cache_background_update on;
"
    fi
    return 0
}

# ── the files ────────────────────────────────────────────────

# As nginx's user: what is in the directory is that user's, and root does
# not walk a tree another user controls. Nothing follows a symlink.
_cache_as_nginx() {
    local nuser; nuser=$(_cache_nginx_user)
    if [[ "${EUID:-$(id -u)}" -eq 0 ]] && command -v runuser >/dev/null 2>&1 && id "$nuser" &>/dev/null; then
        ( cd / && runuser -u "$nuser" -- "$@" )
    else
        ( cd / && "$@" )
    fi
}

# "<files> <bytes>" of what nginx holds for the app.
cache_usage() {   # <app>
    local dir files=0 bytes=0
    _cache_app_ok "${1:-}" || { echo "0 0"; return 0; }
    dir=$(_cache_dir "$1")
    if [[ -d "$dir" && ! -L "$dir" ]]; then
        files=$(_cache_as_nginx find "$dir" -xdev -type f 2>/dev/null | wc -l | tr -d ' ' || echo 0)
        bytes=$(_cache_as_nginx du -sb "$dir" 2>/dev/null | awk '{ print $1 }' || echo 0)
    fi
    [[ "$files" =~ ^[0-9]+$ ]] || files=0
    [[ "$bytes" =~ ^[0-9]+$ ]] || bytes=0
    echo "${files} ${bytes}"
}

# A mount point: the folder of an app whose pages are in memory.
_cache_is_mount() {   # <dir>
    [[ -d "${1:-}" && ! -L "${1:-}" ]] || return 1
    if command -v mountpoint >/dev/null 2>&1; then
        mountpoint -q -- "$1" 2>/dev/null
    else
        [[ "$(stat -c %d -- "$1" 2>/dev/null)" != "$(stat -c %d -- "$1/.." 2>/dev/null)" ]]
    fi
}

# Deletes every page nginx holds for the app and prints how many there were.
# nginx finds a page gone the next time it is asked for and fetches it again:
# nothing to reload. Safe to call for an app without a cache.
#
# On disk the folder is not emptied file by file while the visitors wait: it
# is moved aside in one rename — in CACHE_ROOT, which only root writes — an
# empty one takes its place, and what was moved is deleted afterwards, as
# nginx's user, at the lowest CPU and disk priority (cache_trash_sweep). A
# cache of a hundred thousand pages is empty at once, after a deploy too, and
# its deletions do not compete with the database for a slow disk. In memory
# (storage memory) the files are deleted where they are: a mount point is not
# moved, and deleting in RAM costs nothing.
cache_clear() {   # <app>
    local app="${1:-}" dir files=0 trash
    _cache_app_ok "$app" || return 1
    dir=$(_cache_dir "$app")
    if [[ -d "$dir" && ! -L "$dir" ]]; then
        if trash=$(_cache_trash_move "$app" .counting); then
            # Counted under a name no sweep takes, then handed to the sweep.
            files=$(_cache_as_nginx find "$trash" -xdev -type f 2>/dev/null | wc -l | tr -d ' ' || echo 0)
            mv -T -- "$trash" "${trash/\/.counting-//.trash-}" 2>/dev/null || true
            _cache_trash_sweep_later
        else
            files=$(_cache_as_nginx find "$dir" -xdev -type f 2>/dev/null | wc -l | tr -d ' ' || echo 0)
            _cache_as_nginx find "$dir" -xdev -mindepth 1 -type f -delete 2>/dev/null || true
        fi
    fi
    [[ "$files" =~ ^[0-9]+$ ]] || files=0
    echo "$files"
}

# Moves the app's folder aside and puts an empty one in its place; prints
# where it went: .trash-<app>-…, which the sweep deletes, or .counting-<app>-…
# for a caller that reads it first. 1 when it cannot be moved — a mount point,
# a folder that is not there, a CACHE_ROOT this user cannot write: the caller
# deletes in place. The name starts with a dot, which no app name does.
_cache_trash_move() {   # <app> [.trash|.counting]
    local app="$1" kind="${2:-.trash}" dir trash nuser
    [[ "$kind" == .trash || "$kind" == .counting ]] || return 1
    dir=$(_cache_dir "$app")
    [[ -d "$dir" && ! -L "$dir" ]] || return 1
    _cache_is_mount "$dir" && return 1
    trash="${CACHE_ROOT}/${kind}-${app}-$(date +%s%N)-$$"
    mv -T -- "$dir" "$trash" 2>/dev/null || return 1
    nuser=$(_cache_nginx_user)
    install -d -m 700 -o "$nuser" -g "$nuser" "$dir" 2>/dev/null || install -d -m 700 "$dir" 2>/dev/null || true
    printf '%s\n' "$trash"
}

# Deletes what the clears moved aside, folder after folder until none is left
# (one moved meanwhile included): the files as nginx's user, the empty folder
# as root, which owns CACHE_ROOT. One sweep at a time; a second one finds the
# lock taken and leaves the work to the first.
cache_trash_sweep() {
    local d pass pri=() found
    [[ -d "$CACHE_ROOT" && ! -L "$CACHE_ROOT" ]] || return 0
    command -v nice >/dev/null 2>&1 && pri+=(nice -n 19)
    command -v ionice >/dev/null 2>&1 && pri+=(ionice -c 3)
    (
        if command -v flock >/dev/null 2>&1; then flock -n 9 || exit 0; fi
        # A clear stopped while it counted (an hour ago) left its folder.
        while IFS= read -r d; do
            if [[ -n "$d" && -d "$d" && ! -L "$d" ]]; then mv -T -- "$d" "${d/\/.counting-//.trash-}" 2>/dev/null || true; fi
        done < <(find "$CACHE_ROOT" -mindepth 1 -maxdepth 1 -type d -name '.counting-*' -mmin +60 2>/dev/null || true)
        for pass in 1 2 3 4 5 6 7 8 9 10; do
            found=0
            for d in "${CACHE_ROOT}"/.trash-*; do
                [[ -d "$d" && ! -L "$d" ]] || continue
                found=1
                _cache_as_nginx "${pri[@]}" find "$d" -xdev -mindepth 1 -delete 2>/dev/null || true
                rmdir -- "$d" 2>/dev/null || true
            done
            (( found )) || break
        done
        exit 0
    ) 9> "${CACHE_ROOT}/.trash.lock"
    return 0
}

# The sweep, detached: a deploy, the panel or a WordPress plugin that empties
# the cache does not wait for the deletions. A transient systemd unit of its
# own, so that it is not a child of the PHP-FPM worker that asked (whose
# output pipe it would hold open, and whose restart would stop it).
_cache_trash_sweep_later() {
    local lib="${CIPI_LIB:-/opt/cipi/lib}"
    if [[ -n "${CACHE_TRASH_SYNC:-}" ]]; then cache_trash_sweep; return 0; fi
    if [[ "${EUID:-$(id -u)}" -eq 0 ]] && command -v systemd-run >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        if systemd-run --quiet --collect --no-block --unit="cipi-cache-sweep-$(date +%s%N)" \
                -p Nice=19 -p IOSchedulingClass=idle \
                --setenv=CACHE_ROOT="$CACHE_ROOT" --setenv=CACHE_NGINX_CONF="$CACHE_NGINX_CONF" \
                /bin/bash -c 'source "$1" && cache_trash_sweep' _ "${lib}/cache.sh" >/dev/null 2>&1; then
            return 0
        fi
    fi
    ( setsid /bin/bash -c 'source "$1" && cache_trash_sweep' _ "${lib}/cache.sh" </dev/null >/dev/null 2>&1 & ) 2>/dev/null || true
    return 0
}

# ── storage: disk or memory ──────────────────────────────────
#
# A page that is read often is in RAM already — the kernel keeps it there —
# so on a fast disk the page cache gains little from memory. It does on a slow
# or shared disk (a small VPS, network storage), where every MISS is a write
# that waits next to MariaDB's. `cipi cache <app> storage memory` mounts a
# tmpfs of its own on the app's folder: the path does not change, nor do the
# zone, the purge, cipi-cache-clear or the WordPress plugin.
#
#   one per app      what one app fills does not stop the others from caching,
#                    and the RAM it may take is the size it was given;
#   the size + 25%   (32 MB at least): room for what nginx writes before its
#                    cache manager deletes the oldest pages; with min_free on
#                    the zone, the manager makes room before the tmpfs is full
#                    — a full one would stop the caching ("No space left");
#   systemd          var-cache-nginx-cipi-<app>.mount, before nginx, mounted
#                    again at boot (empty: a cache may be); LazyUnmount, so it
#                    goes even while nginx has files open; noexec, nosuid,
#                    nodev, 0700 and nginx's user, like the folder on disk;
#   the RAM          every cache Cipi keeps in memory — page caches and
#                    WordPress object caches — together, at most a quarter of
#                    the server's (CACHE_MEMORY_SHARE): what is in a tmpfs is
#                    taken from PHP-FPM and MariaDB, and without swap it
#                    cannot be moved out.
# Disk is the default. What was on disk is moved aside before the mount (it
# would stay hidden under it, taking space).

CACHE_MEMORY_SHARE=25
[[ -z "${CACHE_UNIT_DIR:-}" ]] && CACHE_UNIT_DIR="/etc/systemd/system"
[[ -z "${CACHE_MEMINFO:-}" ]] && CACHE_MEMINFO="/proc/meminfo"

cache_storage() { [[ "$(_cache_setting "$1" storage)" == "memory" ]] && echo memory || echo disk; }

# Megabytes of a size as `cipi cache` writes it ("256m", "2g") or Valkey does
# ("64mb", "1gb"). 0 when it is neither.
_cache_size_mb() {   # <size>
    local s="${1:-}"
    if [[ "$s" =~ ^([1-9][0-9]{0,6})(m|mb)$ ]]; then echo "${BASH_REMATCH[1]}"
    elif [[ "$s" =~ ^([1-9][0-9]{0,4})(g|gb)$ ]]; then echo $(( BASH_REMATCH[1] * 1024 ))
    else echo 0; fi
}

_cache_tmpfs_margin_mb() {   # <size>
    local mb m; mb=$(_cache_size_mb "$1"); m=$(( mb / 4 ))
    (( m < 32 )) && m=32
    echo "$m"
}

# Megabytes of the zone that holds the keys: nginx keeps about 8,000 pages in
# one, and deletes the oldest when it is full, whatever is left of max_size.
# 10 MB (80,000 pages) as before, and 1 MB for every 100 MB of cache above
# 1 GB — pages of 12 KB on average, smaller than a page of WordPress — so a
# cache given more room can use it. 1 GB of keys at the largest size (100 GB).
_cache_keys_zone_mb() {   # <size>
    local k; k=$(( $(_cache_size_mb "$1") / 100 ))
    (( k < 10 )) && k=10
    echo "$k"
}

_cache_tmpfs_mb() {   # <size>
    echo $(( $(_cache_size_mb "$1") + $(_cache_tmpfs_margin_mb "$1") ))
}

_cache_ram_mb()  { awk '/^MemTotal:/ { printf "%d", $2 / 1024; exit }' "$CACHE_MEMINFO" 2>/dev/null || echo 0; }
_cache_swap_mb() { awk '/^SwapTotal:/ { printf "%d", $2 / 1024; exit }' "$CACHE_MEMINFO" 2>/dev/null || echo 0; }
cache_memory_limit_mb() { local r; r=$(_cache_ram_mb); echo $(( ${r:-0} * CACHE_MEMORY_SHARE / 100 )); }

# MB of RAM the caches Cipi keeps in memory take, every app's page cache in
# memory (its tmpfs) and WordPress object cache (its Valkey's maxmemory) —
# but the one of <app> that is being changed (page or object), so that it can
# be counted at its new size.
cache_memory_committed_mb() {   # [<app> <page|object>]
    local skip="${1:-}" kind="${2:-}" total=0 a p o
    # "|", not a tab: read joins empty fields between tabs (whitespace).
    while IFS='|' read -r a p o; do
        [[ -n "$a" ]] || continue
        if [[ -n "$p" && ! ( "$a" == "$skip" && "$kind" == page ) ]]; then total=$(( total + $(_cache_tmpfs_mb "$p") )); fi
        if [[ -n "$o" && ! ( "$a" == "$skip" && "$kind" == object ) ]]; then total=$(( total + $(_cache_size_mb "$o") )); fi
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | [.key,
            (if ((.value.page_cache.enabled // false) == true and (.value.page_cache.storage // "") == "memory") then (.value.page_cache.size // "256m") else "" end),
            (if ((.value.object_cache.enabled // false) == true) then (.value.object_cache.memory // "64mb") else "" end)] | map(tostring) | join("|")' 2>/dev/null || true)
    echo "$total"
}

# Whether <need> MB more fit in the share of the RAM for caches: says why
# not and returns 1; warns about a small server or one without swap. Quiet
# with --quiet (a vhost written again, an import).
cache_memory_check() {   # <app> <page|object> <need MB> [--quiet]
    local app="$1" kind="$2" need="$3" quiet="${4:-}" ram limit others total
    ram=$(_cache_ram_mb); [[ "$ram" =~ ^[0-9]+$ ]] || ram=0
    (( ram > 0 )) || return 0
    limit=$(( ram * CACHE_MEMORY_SHARE / 100 ))
    others=$(cache_memory_committed_mb "$app" "$kind")
    total=$(( others + need ))
    if (( total > limit )); then
        [[ "$quiet" == --quiet ]] || error "In memory, the caches of this server would take ${total} MB of its ${ram} MB of RAM — more than the ${CACHE_MEMORY_SHARE}% (${limit} MB) Cipi lets them have. Give it less (${need} MB asked, ${others} MB taken by the others) or keep it on disk"
        return 1
    fi
    if [[ "$quiet" != --quiet ]]; then
        (( ram < 2048 )) && warn "This server has ${ram} MB of RAM: what a cache keeps in memory is taken from PHP-FPM and MariaDB"
        [[ "$(_cache_swap_mb)" == 0 ]] && warn "No swap on this server: what is in memory cannot be moved out when the RAM runs short"
    fi
    return 0
}

# The name systemd gives the mount of the app's folder: var-cache-nginx-cipi-<app>.mount.
_cache_unit_name() {   # <app>
    local p; p=$(_cache_dir "$1"); p="${p#/}"
    if [[ "$p" =~ ^[A-Za-z0-9_/]+$ ]]; then printf '%s.mount\n' "${p//\//-}"; return 0; fi
    command -v systemd-escape >/dev/null 2>&1 || return 1
    systemd-escape --path --suffix=mount -- "/${p}"
}

_cache_unit_file() {   # <app>
    local n; n=$(_cache_unit_name "$1") || return 1
    printf '%s/%s\n' "$CACHE_UNIT_DIR" "$n"
}

_cache_wants_memory() {   # <app>
    cache_enabled "$1" && [[ "$(cache_storage "$1")" == memory && -n "$(cache_app_kind "$1")" ]]
}

_cache_mount_unit_text() {   # <app>
    local app="$1" dir mb uid gid nuser
    dir=$(_cache_dir "$app"); nuser=$(_cache_nginx_user)
    uid=$(id -u "$nuser" 2>/dev/null) || return 1
    gid=$(id -g "$nuser" 2>/dev/null) || return 1
    mb=$(_cache_tmpfs_mb "$(cache_size "$app")")
    cat <<EOF
# Managed by Cipi (cipi cache ${app} storage memory) — removed by
# \`cipi cache ${app} storage disk\`, \`off\` and with the app. The page cache
# of ${app} in RAM: ${mb} MB at most, its size and room for what nginx writes
# before its cache manager deletes the oldest pages. Empty after a reboot.
[Unit]
Description=Cipi page cache of ${app}, in memory
Documentation=https://cipi.sh/docs/page-cache
Before=nginx.service

[Mount]
What=tmpfs
Where=${dir}
Type=tmpfs
Options=size=${mb}m,mode=0700,uid=${uid},gid=${gid},noexec,nosuid,nodev
LazyUnmount=yes

[Install]
WantedBy=local-fs.target
EOF
}

# Unmounts the app's tmpfs and removes its unit. What it held goes with it.
_cache_storage_unmount() {   # <app>
    local app="$1" dir file unit
    dir=$(_cache_dir "$app")
    file=$(_cache_unit_file "$app" 2>/dev/null) || file=""
    unit="${file##*/}"
    if [[ -n "$file" && ( -f "$file" || -L "$file" ) ]]; then
        systemctl disable --now "$unit" >/dev/null 2>&1 || true
        rm -f -- "$file"
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    if _cache_is_mount "$dir"; then
        umount -l -- "$dir" 2>/dev/null || true
    fi
    return 0
}

# The tmpfs is there when the app keeps its pages in memory, and gone when it
# does not; called each time the vhost is written (cache_render), before the
# zone, which says min_free when the folder is a tmpfs. Idempotent. 1 when it
# should be mounted and is not: the pages are kept on disk meanwhile.
_cache_storage_ensure() {   # <app>
    local app="$1" dir file unit tmp changed=0 need
    dir=$(_cache_dir "$app")
    if ! _cache_wants_memory "$app"; then
        _cache_storage_unmount "$app"
        return 0
    fi
    command -v systemctl >/dev/null 2>&1 || return 1
    file=$(_cache_unit_file "$app") || return 1
    unit="${file##*/}"
    if ! _cache_is_mount "$dir"; then
        # A first mount: on this server's RAM (an imported app, a size given
        # elsewhere), quietly — the explicit commands said why already.
        need=$(_cache_tmpfs_mb "$(cache_size "$app")")
        cache_memory_check "$app" page "$need" --quiet || return 1
    fi
    tmp=$(mktemp) || return 1
    if ! _cache_mount_unit_text "$app" > "$tmp"; then rm -f "$tmp"; return 1; fi
    if [[ -L "$file" ]] || ! cmp -s "$tmp" "$file" 2>/dev/null; then
        rm -f -- "$file"
        install -d -m 755 "$CACHE_UNIT_DIR" 2>/dev/null || true
        install -m 644 "$tmp" "$file" 2>/dev/null || { rm -f "$tmp"; return 1; }
        changed=1
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    rm -f "$tmp"
    if _cache_is_mount "$dir"; then
        # Mounted already: only the size can be new, and a remount keeps the
        # pages. One that does not fit what is there now (a smaller size) is
        # made after emptying it.
        if (( changed )); then
            if ! systemctl reload "$unit" >/dev/null 2>&1; then
                _cache_as_nginx find "$dir" -xdev -mindepth 1 -delete 2>/dev/null || true
                systemctl reload "$unit" >/dev/null 2>&1 || true
            fi
        fi
        systemctl enable "$unit" >/dev/null 2>&1 || true
        return 0
    fi
    # What was cached on disk would stay under the mount, hidden, taking space.
    if [[ -d "$dir" && ! -L "$dir" && -n "$(ls -A -- "$dir" 2>/dev/null)" ]]; then
        if _cache_trash_move "$app" >/dev/null; then _cache_trash_sweep_later; fi
    fi
    systemctl enable --now "$unit" >/dev/null 2>&1 || true
    _cache_is_mount "$dir"
}

# ── purge: some pages, not all ───────────────────────────────
#
# A page is kept under the key  $scheme$request_method$host$cipi_cache_key_uri
# — the URI as it was asked for, or the path and ?cipi-tracking for a link
# with tracking parameters only — and every file of the zone starts with a
# "KEY: …" line. A purge deletes the files whose key is one of the pages
# asked for:
#
#   /blog/hello-world/          that page — http and https, GET and HEAD, every
#                               domain and alias of the app, and its variants
#                               with a query string (the copy that answers its
#                               links with ?fbclid=…, ?utm_source=…)
#   /blog/*                     every page whose path starts so
#   https://www.example.com/x/  that page on that host only (a host of the app)
#   --except=<any of these>     not that one: kept, whatever the others name
#
# An encoded letter is the same in either case: /caff%c3%a8/ is /caff%C3%A8/.
#
# An exception is for a prefix that holds more than what changed: the main site
# of a WordPress network in sub-folders is https://example.com/*, and so are
# the other sites, https://example.com/shop/*. It only ever leaves pages where
# they are, and one that is not a page of the app refuses the whole purge.
#
# At most CACHE_PURGE_MAX targets at once, the exceptions among them. A path is
# what the browser sends: letters, digits, . _ ~ % - / : @ ! , ; = + — and one *
# at its end.

CACHE_PURGE_MAX=500
# The app's hosts, read once by a caller that checks many targets (each reading
# opens the vault). Emptied here: never the caller's environment.
CACHE_HOSTS_KNOWN=""

# "<host>|<path>|<prefix 0/1>" of one target, or nothing when it is not one.
_cache_purge_target() {   # <app> <target>
    local app="$1" t="$2" host="" path prefix=0 h ok
    if [[ "$t" =~ ^https?://([^/]+)(/.*)?$ ]]; then
        host="${BASH_REMATCH[1],,}"; path="${BASH_REMATCH[2]:-/}"
        host="${host%%:*}"
        # A host name and nothing else: no user@, no newline (it is logged), no
        # character a pattern could read.
        [[ "$host" =~ ^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$ ]] || return 1
        ok=0
        for h in ${CACHE_HOSTS_KNOWN:-$(_cache_app_hosts "$app")}; do
            [[ "$h" == "$host" ]] && ok=1
            # A wildcard alias (*.example.com) answers for its subdomains.
            [[ "$h" == '*.'* && "$host" == *".${h#\*.}" ]] && ok=1
        done
        (( ok )) || return 1
    else
        path="$t"
    fi
    [[ "$path" == /* ]] || return 1
    if [[ "$path" == *'*' ]]; then prefix=1; path="${path%\*}"; fi
    [[ "$path" =~ ^/[A-Za-z0-9._~%:@!,\;=+/-]*$ ]] || return 1
    [[ ${#path} -le 2048 ]] || return 1
    echo "${host}|${path}|${prefix}"
}

# The hosts the app answers on: its domain and its aliases, in lower case.
_cache_app_hosts() {   # <app>
    { app_get "$1" domain; vault_read apps.json 2>/dev/null | jq -r --arg a "$1" '.[$a].aliases // [] | .[]' 2>/dev/null; } \
        | tr 'A-Z' 'a-z' | grep -E '^[a-z0-9.*-]+$' | sort -u
}

_cache_regex_escape() { sed -e 's/[][\.*^$?+(){}|/]/\\&/g' <<< "$1"; }

# Deletes the pages of the targets, but for the exceptions, and prints how many
# files went.
cache_purge() {   # <app> [--except=<target>…] <target>…
    local app="${1:-}"; shift || true
    _cache_app_ok "$app" || return 1
    (( $# > 0 && $# <= CACHE_PURGE_MAX )) || return 1
    local dir t parsed host path prefix hosts_re re patterns=() keep=() list
    local CACHE_HOSTS_KNOWN; CACHE_HOSTS_KNOWN=$(_cache_app_hosts "$app")
    dir=$(_cache_dir "$app")
    local all_hosts; all_hosts=$(while read -r h; do [[ -z "$h" ]] || _cache_regex_escape "$h"; done <<< "$CACHE_HOSTS_KNOWN" | sed 's/\\\*/[a-z0-9-]+(\\.[a-z0-9-]+)*/g' | paste -sd'|' -)
    for t in "$@"; do
        parsed=$(_cache_purge_target "$app" "${t#--except=}") || return 2
        [[ "$t" == --except=* ]] && { keep+=("$parsed"); continue; }
        IFS='|' read -r host path prefix <<< "$parsed"
        if [[ -n "$host" ]]; then hosts_re=$(_cache_regex_escape "$host"); else hosts_re="$all_hosts"; fi
        [[ -n "$hosts_re" ]] || continue
        re="^KEY: https?(GET|HEAD)(${hosts_re})$(_cache_regex_escape "$path")"
        if [[ "$prefix" == 1 ]]; then re+='.*$'; else re+='(\?.*)?$'; fi
        patterns+=("$re")
    done
    [[ -d "$dir" && ! -L "$dir" && ${#patterns[@]} -gt 0 ]] || { echo 0; return 0; }
    # The files whose own key matches. Only the head of each file is read —
    # the key is written there, before the response — so a purge costs the
    # same whether the zone holds 100 MB or 100 GB, and a page whose body
    # happens to quote another page's key is not taken for it.
    # %d0 and %D0 are one byte: WordPress writes its links with the first, a
    # browser given the letters asks for the second, and nginx keeps both. The
    # codes of the key and of the pages asked for are compared in lower case —
    # the codes alone: nothing is decoded, and /A is still not /a. One or two
    # digits, for a prefix that stops in the middle of a code.
    # The exceptions come first, as "<host>|<path>|<prefix>", and are one
    # pattern, tried once for each file before the pages. Their codes are put in
    # lower case with the rest: an exception left in capitals would keep neither
    # copy of its page.
    list=$(mktemp) || return 1
    _cache_as_nginx find "$dir" -xdev -type f -print0 2>/dev/null \
        | _cache_as_nginx perl -0 -e '
            s/(%[0-9A-Fa-f]{1,2})/\L$1/g for @ARGV;
            my $n = shift @ARGV;
            my @keep = map {
                my ($h, $p, $prefix) = split /\|/, $_;
                ($h eq "" ? "[^/]*" : quotemeta $h) . quotemeta($p) . ($prefix ? "" : "(?:\\?.*)?\$")
            } splice(@ARGV, 0, $n);
            my $keep = join "|", @keep;
            $keep = qr/^KEY: https?(?:GET|HEAD)(?:$keep)/ if $n;
            my @re = map { qr/$_/ } @ARGV; @ARGV = ();
            while (my $f = <STDIN>) {
                chomp $f;
                open(my $fh, "<", $f) or next; binmode $fh;
                my $head = ""; read($fh, $head, 8192); close $fh;
                $head =~ /\nKEY: ([^\n]*)\n/ or next;
                (my $key = "KEY: $1") =~ s/(%[0-9A-Fa-f]{1,2})/\L$1/g;
                next if $n && $key =~ $keep;
                for my $r (@re) { if ($key =~ $r) { print $f, "\0"; last } }
            }' "${#keep[@]}" "${keep[@]}" "${patterns[@]}" > "$list" 2>/dev/null || true
    tr -cd '\0' < "$list" | wc -c | tr -d ' '
    _cache_as_nginx xargs -0 -r rm -f -- < "$list" 2>/dev/null || true
    rm -f "$list"
}

# After a successful deploy or rollback: the pages of the release before
# name its assets. One line to show when something was emptied, nothing
# otherwise. Never fails the deploy.
cache_after_deploy() {   # <app>
    local app="${1:-}" n
    _cache_app_ok "$app" || return 0
    cache_enabled "$app" || return 0
    cache_clear_on_deploy "$app" || return 0
    n=$(cache_clear "$app" 2>/dev/null) || return 0
    if cache_warm_enabled "$app"; then
        cache_warm_later "$app"
        echo "Page cache: emptied (${n} page(s)) — its pages are asked for again in the background"
    else
        echo "Page cache: emptied (${n} page(s))"
    fi
}

# ── warming ──────────────────────────────────────────────────
# After the cache is emptied, the first visitor of each page waits for PHP.
# With warm on, Cipi is that first visitor: it asks this server (never
# another one) for the home page and for what the sitemap names, one page at
# a time, slowly, in the background.
cache_warm_enabled() { [[ "$(_cache_setting "$1" warm)" == "true" ]]; }
cache_warm_limit() {   # <app>
    local n; n=$(_cache_setting "$1" warm_max)
    if [[ "$n" =~ ^[0-9]{1,3}$ ]] && (( 10#$n >= 1 && 10#$n <= CACHE_WARM_MAX )); then echo $((10#$n)); else echo 30; fi
}

# "<scheme> <port>" the app is asked on, here.
_cache_warm_target() {   # <app>
    # On the Cloudflare tunnel visitors come in on :80, and the scheme is in the
    # key: a page asked for on :443 would have been cached for nobody.
    if app_on_cf_tunnel "$1"; then echo "http ${CACHE_WARM_HTTP_PORT}"
    elif app_tls_files "$1" >/dev/null 2>&1; then echo "https ${CACHE_WARM_HTTPS_PORT}"; else echo "http ${CACHE_WARM_HTTP_PORT}"; fi
}

# One request to this server: a path as the app's domain, a URL as its own host
# (a site of a WordPress network) — which --resolve keeps on this server too.
_cache_warm_curl() {   # <app> <path|url> [curl options…]
    local app="$1" path="$2" domain scheme port url; local -a via=(); shift 2
    domain=$(app_get "$app" domain)
    app_on_cf_tunnel "$app" && via=(-H 'X-Forwarded-Proto: https')
    if [[ "$path" =~ ^https?://([A-Za-z0-9.-]+)(/.*)$ ]]; then domain="${BASH_REMATCH[1]}"; path="${BASH_REMATCH[2]}"; fi
    [[ "$domain" =~ ^[A-Za-z0-9.-]+$ ]] || return 1
    read -r scheme port <<< "$(_cache_warm_target "$app")"
    url="${scheme}://${domain}"
    if [[ ( "$scheme" == https && "$port" != 443 ) || ( "$scheme" == http && "$port" != 80 ) ]]; then url+=":${port}"; fi
    curl -sS -k --noproxy '*' --max-time 20 --max-filesize 5000000 -A "cipi-cache-warm" "${via[@]}" --resolve "${domain}:${port}:${CACHE_WARM_CONNECT}" "$@" "${url}${path}"
}

# The pages to ask for: the home page, then the sitemap's — the app's own domain only.
cache_warm_urls() {   # <app> <max>
    local app="$1" max="$2" domain sm body locs child n=0
    domain=$(app_get "$app" domain | tr 'A-Z' 'a-z')
    {
        echo "/"
        for sm in /sitemap.xml /wp-sitemap.xml /sitemap_index.xml; do
            body=$(_cache_warm_curl "$app" "$sm" 2>/dev/null || true)
            locs=$(grep -oiE '<loc>[^<]{1,2000}</loc>' <<< "$body" | sed -E 's#</?loc>##gi; s#&amp;#\&#g' || true)
            [[ -n "$locs" ]] || continue
            if grep -qi '<sitemapindex' <<< "$body"; then
                # An index of sitemaps: the first few of them.
                while IFS= read -r child; do
                    child=$(sed -E 's#^https?://[^/]+##' <<< "$child"); [[ "$child" == /* ]] || continue
                    _cache_warm_curl "$app" "$child" 2>/dev/null | grep -oiE '<loc>[^<]{1,2000}</loc>' | sed -E 's#</?loc>##gi; s#&amp;#\&#g' || true
                    n=$((n + 1)); (( n >= 5 )) && break
                done <<< "$locs"
            else
                printf '%s\n' "$locs"
            fi
            break
        done
    } | tr -d '\r' | awk -v d="$domain" '
        { u = $0; host = ""; if (match(u, /^https?:\/\/[^\/]+/)) { host = tolower(substr(u, RSTART, RLENGTH)); sub(/^https?:\/\//, "", host); sub(/:.*/, "", host); u = substr($0, RLENGTH + 1) }
          if (u == "") u = "/"
          if (host != "" && host != d) next
          if (u !~ /^\// || u ~ /[[:space:]"<>\\]/ || u ~ /\?/) next
          if (!seen[u]++) print u }' | head -n "$max"
}

# Asks for the pages. Prints "<asked> <now cached>". A page nginx fetched (MISS)
# is in the cache only if the app let it be kept, and nginx does not say:
# it is asked for once more — the cache answers that one, not PHP — unless
# CACHE_WARM_NO_VERIFY is set (in the background nobody reads the count).
cache_warm() {   # <app> [path…] — without paths: the home page and the sitemap
    local app="$1" max p st asked=0 cached=0; shift || true
    _cache_app_ok "$app" && cache_enabled "$app" || { echo "0 0"; return 0; }
    [[ "$(app_get "$app" suspended)" == "true" ]] && { echo "0 0"; return 0; }
    max=$(cache_warm_limit "$app")
    while IFS= read -r p; do
        [[ ( "$p" == /* || "$p" =~ ^https?://[A-Za-z0-9.-]+/ ) && "$p" != *'*'* && "$p" != *[[:space:]]* ]] || continue
        st=$(_cache_warm_curl "$app" "$p" -o /dev/null -D - 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "x-cache-status:" { print toupper($2) }' | tail -1 || true)
        asked=$((asked + 1))
        case "$st" in
            HIT|STALE|UPDATING|REVALIDATED) cached=$((cached + 1)) ;;
            MISS|EXPIRED)
                if [[ -z "${CACHE_WARM_NO_VERIFY:-}" ]]; then
                    st=$(_cache_warm_curl "$app" "$p" -o /dev/null -D - 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "x-cache-status:" { print toupper($2) }' | tail -1 || true)
                    [[ "$st" == HIT ]] && cached=$((cached + 1))
                fi ;;
        esac
        (( asked >= max )) && break
        sleep "$CACHE_WARM_PAUSE" 2>/dev/null || true
    done < <(if (( $# > 0 )); then printf '%s\n' "$@"; else cache_warm_urls "$app" "$max"; fi)
    echo "${asked} ${cached}"
}

# What to ask for after a purge, one per line: the exact pages that went, and
# for a /section/* the page it starts at, /section/ — not a feed, nor the
# pagination of a listing, which visitors ask for less than Cipi would. The
# page the plugins purge to see if Cipi answers does not exist: never that one.
cache_warm_targets() {   # <page|url>…
    local t path
    for t in "$@"; do
        [[ "$t" == */cipi-cache-check* ]] && continue
        [[ "$t" =~ ^https?://[^/]+$ ]] && t+="/"
        if [[ "$t" == *'*' ]]; then
            t="${t%\*}"; path=$(sed -E 's#^https?://[^/]+##' <<< "$t")
            [[ "$path" == */ && "$path" != */page/ && "$path" != */feed/ ]] || continue
        fi
        [[ "$t" != *'*'* ]] && printf '%s\n' "$t"
    done | awk '!seen[$0]++'
}

# After a purge of some pages, or of every page (without one): warmed in the
# background when the app has it on. Never a reason for the purge to fail.
cache_warm_after_purge() {   # <app> [page|url…]
    local app="$1" pages=() domain t; shift || true
    cache_warm_enabled "$app" || return 0
    if (( $# == 0 )); then cache_warm_later "$app" || true; return 0; fi
    domain=$(app_get "$app" domain)
    for t in "$@"; do
        # Every page, said as one: /*, or the same of the app's own address.
        case "$t" in "/*"|"https://${domain}/*"|"http://${domain}/*") cache_warm_later "$app" || true; return 0 ;; esac
    done
    mapfile -t pages < <(cache_warm_targets "$@")
    (( ${#pages[@]} == 0 )) || cache_warm_later "$app" "${pages[@]}" || true
    return 0
}

# The same, detached: whoever emptied the cache does not wait for it. One
# warmer for an app, whoever asks: the pages go in a queue (root's, in /run),
# each once however many purges name it and no more than the app's --max, and
# are taken from it a few at a time.
# Fifty posts saved one after the other are fifty purges — not fifty warmers
# at work on the same site (cache-wp #26).
cache_warm_later() {   # <app> [path|url…] — without pages: the home page and the sitemap
    local app="$1" q running=false p max; shift || true
    if [[ -n "${CACHE_WARM_SYNC:-}" ]]; then CACHE_WARM_NO_VERIFY=1 cache_warm "$app" "$@" >/dev/null 2>&1 || true; return 0; fi
    q=$(_cache_warm_queue "$app") || return 0
    max=$(cache_warm_limit "$app")
    {
        flock 8
        if (( $# == 0 )); then echo 'everything' > "$q"
        # Everything is waiting: these are among it, or matter less.
        elif ! grep -qxF everything "$q" 2>/dev/null; then
            for p in "$@"; do
                [[ "$p" != *$'\n'* ]] || continue
                grep -qxF -- "$p" "$q" 2>/dev/null && continue
                (( $(cat "$q" 2>/dev/null | wc -l) < max )) || break
                printf '%s\n' "$p" >> "$q"
            done
        fi
        # A warmer at work holds .run, and looks at the queue once more before
        # it lets go of it — under this same lock: it will see these.
        ( flock -n 9 ) 9>>"${q}.run" || running=true
    } 8>>"${q}.lock"
    [[ "$running" == true ]] && return 0
    if [[ "${EUID:-$(id -u)}" -eq 0 ]] && command -v systemd-run >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        systemd-run --quiet --collect --no-block --unit="cipi-cache-warm-${app}-$(date +%s%N)" -p Nice=15 \
            /usr/local/bin/cipi cache "$app" warm queue >/dev/null 2>&1 && return 0
    fi
    ( setsid "${CIPI_BIN:-/usr/local/bin/cipi}" cache "$app" warm queue </dev/null >/dev/null 2>&1 & ) 2>/dev/null || true
    return 0
}

_cache_warm_queue() {   # <app> — the queue's file, its folder made
    _cache_app_ok "${1:-}" || return 1
    [[ -d "$CACHE_WARM_QUEUE_DIR" ]] || mkdir -p -m 700 "$CACHE_WARM_QUEUE_DIR" 2>/dev/null || return 1
    [[ ! -L "$CACHE_WARM_QUEUE_DIR" ]] || return 1
    printf '%s/%s' "$CACHE_WARM_QUEUE_DIR" "$1"
}

# What the warmer runs: the queue, until it is empty. A second one has nothing
# to do. With warming, or the cache, turned off meanwhile: the queue is dropped.
cache_warm_drain() {   # <app>
    local app="$1" q batch=()
    q=$(_cache_warm_queue "$app") || return 0
    exec 9>>"${q}.run"
    flock -n 9 || { exec 9>&-; return 0; }
    while true; do
        {
            flock 8
            mapfile -t batch < <(head -n 10 "$q" 2>/dev/null)
            if (( ${#batch[@]} == 0 )) || ! cache_warm_enabled "$app" || ! cache_enabled "$app"; then
                rm -f "$q"
                exec 9>&-   # before the lock goes: who comes next starts its own
                return 0
            fi
            sed -i '1,10d' "$q" 2>/dev/null || rm -f "$q"
        } 8>>"${q}.lock"
        if [[ "${batch[0]}" == everything ]]; then batch=(); fi
        # 8 and 9 are the locks: not for curl, nor for anything it leaves behind.
        CACHE_WARM_NO_VERIFY=1 cache_warm "$app" "${batch[@]}" 8>&- 9>&- >/dev/null 2>&1 || true
        sleep "$CACHE_WARM_PAUSE" 2>/dev/null || true
    done
}

# With the app: its zone and its pages.
cache_remove_app() {   # <app>
    _cache_app_ok "${1:-}" || return 0
    rm -f "$(_cache_zone_file "$1")" 2>/dev/null || true
    _cache_storage_unmount "$1"
    rm -rf "${CACHE_ROOT:?}/${1}" 2>/dev/null || true
}

# The per-app sudoers rule that lets the app's own user empty its cache —
# from a deploy recipe, a script, a WordPress plugin. Added when the cache is
# turned on; checked by visudo before it replaces the file.
_cache_sudoers_ensure() {   # <app>
    local app="$1" f tmp line
    f="${CACHE_SUDOERS_DIR:-/etc/sudoers.d}/cipi-${app}"
    line="${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app}"
    # …and some pages of it: cipi-cache-clear <app> <path>… (a plugin, a script).
    local line2="${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app} *"
    [[ -f "$f" && ! -L "$f" ]] || return 0
    grep -qxF "$line" "$f" 2>/dev/null && grep -qxF "$line2" "$f" 2>/dev/null && return 0
    tmp=$(mktemp) || return 1
    { cat "$f"; grep -qxF "$line" "$f" || echo "$line"; grep -qxF "$line2" "$f" || echo "$line2"; } > "$tmp"
    chmod 440 "$tmp"
    if command -v visudo >/dev/null 2>&1 && ! visudo -c -f "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"; return 1
    fi
    install -m 440 "$tmp" "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# May the app's own user change its cookies, its tracking parameters and its
# paths (cipi cache <app> app-rules, #684)? Root's choice, kept next to the
# rest of the page cache, and a file of its own in sudoers.d, there only while
# it is on. Both: a setting that came from elsewhere opens nothing by itself.
_cache_app_rules_file() { echo "${CACHE_SUDOERS_DIR:-/etc/sudoers.d}/cipi-${1}-cache-rules"; }
cache_app_rules() {   # <app>
    [[ "$(_cache_setting "$1" app_rules)" == "true" && -f "$(_cache_app_rules_file "$1")" ]]
}

# The file as the setting says. visudo refuses it: no file, and 1.
cache_app_rules_sync() {   # <app>
    local app="$1" f tmp
    _cache_app_ok "$app" || return 1
    f=$(_cache_app_rules_file "$app")
    if [[ "$(_cache_setting "$app" app_rules)" != "true" ]]; then rm -f "$f"; return 0; fi
    tmp=$(mktemp) || return 1
    echo "${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-rules ${app}" > "$tmp"
    echo "${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-rules ${app} *" >> "$tmp"
    if command -v visudo >/dev/null 2>&1 && ! visudo -c -f "$tmp" >/dev/null 2>&1; then rm -f "$tmp" "$f"; return 1; fi
    rm -f "$f"
    install -m 440 "$tmp" "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# ── commands ─────────────────────────────────────────────────

# The app's own paths as a JSON array.
_cache_excludes_json() {   # <app>
    cache_excludes "$1" | jq -Rnc '[inputs | select(length > 0)]' 2>/dev/null || echo '[]'
}

# The app's own cookies as a JSON array.
_cache_cookies_json() {   # <app>
    cache_cookies "$1" | jq -Rnc '[inputs | select(length > 0)]' 2>/dev/null || echo '[]'
}

# The app's own tracking parameters as a JSON array.
_cache_params_json() {   # <app>
    cache_params "$1" | jq -Rnc '[inputs | select(length > 0)]' 2>/dev/null || echo '[]'
}

_cache_status_json() {   # <app>
    local app="$1" kind files bytes active=false storage in_memory=false
    kind=$(cache_app_kind "$app")
    read -r files bytes <<< "$(cache_usage "$app")"
    cache_enabled "$app" && grep -qE "(fastcgi|proxy)_cache cipi_${app};" "${CACHE_SITES_DIR}/${app}" 2>/dev/null && active=true
    storage=$(cache_storage "$app")
    _cache_is_mount "$(_cache_dir "$app")" && in_memory=true
    jq -n --arg app "$app" --arg kind "$kind" --arg ttl "$(cache_ttl "$app")" --arg size "$(cache_size "$app")" \
        --arg storage "$storage" --argjson in_memory "$in_memory" \
        --argjson memory_mb "$(_cache_tmpfs_mb "$(cache_size "$app")")" \
        --argjson ram_mb "$(_cache_ram_mb)" --argjson limit_mb "$(cache_memory_limit_mb)" \
        --argjson committed_mb "$(cache_memory_committed_mb "$app" page)" --argjson share "$CACHE_MEMORY_SHARE" \
        --argjson enabled "$(cache_enabled "$app" && echo true || echo false)" \
        --argjson cod "$(cache_clear_on_deploy "$app" && echo true || echo false)" \
        --argjson active "$active" --argjson files "$files" --argjson bytes "$bytes" \
        --argjson ttl_s "$(cache_ttl_seconds "$(cache_ttl "$app")")" \
        --argjson suspended "$([[ "$(app_get "$app" suspended)" == "true" ]] && echo true || echo false)" \
        --arg dir "$(_cache_dir "$app")" \
        --argjson exclude "$(_cache_excludes_json "$app")" --argjson exmax "$CACHE_EXCLUDE_MAX" \
        --argjson cookies "$(_cache_cookies_json "$app")" --argjson ckmax "$CACHE_COOKIES_MAX" \
        --argjson params "$(_cache_params_json "$app")" --argjson pmmax "$CACHE_PARAMS_MAX" \
        --argjson warm "$(cache_warm_enabled "$app" && echo true || echo false)" --argjson warmmax "$(cache_warm_limit "$app")" \
        --argjson rules "$(cache_app_rules "$app" && echo true || echo false)" \
        '{app: $app, supported: ($kind != ""), kind: (if $kind == "" then null else $kind end),
          enabled: $enabled, active: $active, ttl: $ttl, ttl_seconds: $ttl_s, size: $size,
          storage: $storage, in_memory: $in_memory,
          memory: {tmpfs_mb: $memory_mb, ram_mb: $ram_mb, share_percent: $share, limit_mb: $limit_mb, others_mb: $committed_mb},
          clear_on_deploy: $cod, exclude: $exclude, exclude_max: $exmax, cookies: $cookies, cookies_max: $ckmax,
          params: $params, params_max: $pmmax, warm: $warm, warm_max: $warmmax, app_rules: $rules,
          files: $files, bytes: $bytes, path: $dir, suspended: $suspended,
          clear_command: ("sudo /usr/local/bin/cipi-cache-clear " + $app),
          purge_command: ("sudo /usr/local/bin/cipi-cache-clear " + $app + " /a-page/ /a-section/*")}'
}

# What an app may read about its own cache, as its own user, through
# `sudo /usr/local/bin/cipi-cache-clear <app> --status`: how it is set up and
# what it holds now — for a plugin to show, for a script to check. The app's
# own part of the status and nothing else: not the server's RAM, not what the
# other apps keep in memory, no path of the server. It reads, and only reads:
# the app's settings, its vhost, its folder (counted as nginx's user).
cache_status_own_json() {   # <app>
    local app="$1" kind files bytes active=false in_memory=false version
    _cache_app_ok "$app" || return 1
    kind=$(cache_app_kind "$app")
    read -r files bytes <<< "$(cache_usage "$app")"
    cache_enabled "$app" && grep -qE "(fastcgi|proxy)_cache cipi_${app};" "${CACHE_SITES_DIR}/${app}" 2>/dev/null && active=true
    _cache_is_mount "$(_cache_dir "$app")" && in_memory=true
    version=$(tr -d '[:space:]' < "${CIPI_CONFIG:-/etc/cipi}/version" 2>/dev/null || true)
    [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || version=""
    jq -nc --arg app "$app" --arg version "$version" --arg kind "$kind" \
        --arg ttl "$(cache_ttl "$app")" --argjson ttl_s "$(cache_ttl_seconds "$(cache_ttl "$app")")" \
        --arg size "$(cache_size "$app")" --arg storage "$(cache_storage "$app")" --argjson in_memory "$in_memory" \
        --argjson enabled "$(cache_enabled "$app" && echo true || echo false)" --argjson active "$active" \
        --argjson cod "$(cache_clear_on_deploy "$app" && echo true || echo false)" \
        --argjson exclude "$(_cache_excludes_json "$app")" --argjson exmax "$CACHE_EXCLUDE_MAX" \
        --argjson cookies "$(_cache_cookies_json "$app")" --argjson ckmax "$CACHE_COOKIES_MAX" \
        --argjson params "$(_cache_params_json "$app")" --argjson pmmax "$CACHE_PARAMS_MAX" \
        --argjson warm "$(cache_warm_enabled "$app" && echo true || echo false)" \
        --argjson files "$files" --argjson bytes "$bytes" --argjson rules "$(cache_app_rules "$app" && echo true || echo false)" \
        --argjson suspended "$([[ "$(app_get "$app" suspended)" == "true" ]] && echo true || echo false)" \
        '{app: $app, cipi: (if $version == "" then null else $version end),
          supported: ($kind != ""), kind: (if $kind == "" then null else $kind end),
          enabled: $enabled, active: $active, ttl: $ttl, ttl_seconds: $ttl_s, size: $size,
          storage: $storage, in_memory: $in_memory, clear_on_deploy: $cod,
          exclude: $exclude, exclude_max: $exmax, cookies: $cookies, cookies_max: $ckmax,
          params: $params, params_max: $pmmax, warm: $warm,
          purge_except: true, app_rules: $rules,
          files: $files, bytes: $bytes, suspended: $suspended}'
}

_cache_human() {   # <bytes>
    awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.1f GB", b / 1073741824; else if (b >= 1048576) printf "%.1f MB", b / 1048576; else if (b >= 1024) printf "%.0f KB", b / 1024; else printf "%d B", b }'
}

_cache_status() {   # <app> [--json]
    local app="$1"; shift
    parse_args "$@"
    if [[ "${ARG_json:-}" == "true" ]]; then _cache_status_json "$app"; return 0; fi
    local kind files bytes
    kind=$(cache_app_kind "$app")
    echo -e "\n${BOLD}Page cache — ${app}${NC}"
    if [[ -z "$kind" ]]; then
        echo -e "  ${DIM}Not available for a Node app: its pages come from its own server.${NC}\n"
        return 0
    fi
    if ! cache_enabled "$app"; then
        echo -e "  ${YELLOW}off${NC}  ${DIM}— every request runs PHP. Turn it on: ${CYAN}cipi cache ${app} on${NC}"
        echo -e "  ${DIM}OPcache is on already, and it is another cache: it keeps the compiled code, PHP still builds each page.${NC}\n"
        return 0
    fi
    read -r files bytes <<< "$(cache_usage "$app")"
    local where="on disk"
    if [[ "$(cache_storage "$app")" == memory ]]; then
        if _cache_is_mount "$(_cache_dir "$app")"; then where="in memory"; else where="on disk ${YELLOW}(memory asked, not mounted)${NC}"; fi
    fi
    echo -e "  ${GREEN}on${NC}   pages kept ${BOLD}$(cache_ttl "$app")${NC}, up to $(cache_size "$app") ${where}  ${DIM}(${kind}_cache, $(_cache_dir "$app"))${NC}"
    echo -e "  Now: ${files} page(s), $(_cache_human "$bytes")"
    if [[ "$where" == "in memory" ]]; then
        echo -e "  ${DIM}A tmpfs of $(_cache_tmpfs_mb "$(cache_size "$app")") MB, empty after a reboot — back on disk: cipi cache ${app} storage disk${NC}"
    fi
    if cache_clear_on_deploy "$app"; then
        echo -e "  Emptied after every successful deploy and rollback"
    else
        echo -e "  ${YELLOW}Not emptied after a deploy${NC} ${DIM}(cipi cache ${app} on --deploy-clear)${NC}"
    fi
    local own; own=$(cache_excludes "$app" | paste -sd' ' -)
    if [[ -n "$own" ]]; then
        echo -e "  Never cached, of its own: ${BOLD}${own}${NC}  ${DIM}(cipi cache ${app} exclude)${NC}"
    fi
    own=$(cache_cookies "$app" | paste -sd' ' -)
    if [[ -n "$own" ]]; then
        echo -e "  Never cached with one of its cookies: ${BOLD}${own}${NC}  ${DIM}(cipi cache ${app} cookies)${NC}"
    fi
    if cache_app_rules "$app"; then echo -e "  The app changes these lists itself  ${DIM}(cipi cache ${app} app-rules)${NC}"; fi
    [[ "$(app_get "$app" suspended)" == "true" ]] && echo -e "  ${YELLOW}The app is suspended${NC} ${DIM}— the cache is back with: cipi app unsuspend ${app}${NC}"
    echo -e "  ${DIM}Look at a response: curl -sI https://$(app_get "$app" domain)/ | grep -i x-cache-status   (HIT, MISS, BYPASS, EXPIRED, STALE)${NC}"
    echo -e "  ${DIM}Empty it: ${CYAN}cipi cache ${app} clear${NC}${DIM} — as the app's user, in a recipe or a script: ${CYAN}sudo /usr/local/bin/cipi-cache-clear ${app}${NC}\n"
}

_cache_list() {
    parse_args "$@"
    local app rows="[]"
    while IFS= read -r app; do
        [[ -n "$app" ]] || continue
        rows=$(jq -c --argjson r "$(_cache_status_json "$app")" '. + [$r]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null || true)
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq '{apps: .}' <<< "$rows"
        return 0
    fi
    echo -e "\n${BOLD}Page cache${NC} ${DIM}— nginx answers with the page PHP made, without running PHP again${NC}"
    if [[ "$(jq 'length' <<< "$rows")" -eq 0 ]]; then
        echo -e "  ${DIM}No apps.${NC}\n"; return 0
    fi
    tbl_start
    tbl_head "APP" "CACHE" "KEPT" "IN" "PAGES" "SIZE"
    local en ttl files bytes sup store inmem where
    while IFS=$'\t' read -r app en ttl files bytes sup store inmem; do
        if [[ "$sup" != "true" ]]; then
            tbl_row "$app" "${DIM}n/a (Node)${NC}" "—" "—" "—" "—"
        elif [[ "$en" == "true" ]]; then
            where="disk"
            if [[ "$store" == memory ]]; then if [[ "$inmem" == true ]]; then where="memory"; else where="${YELLOW}disk*${NC}"; fi; fi
            tbl_row "$app" "${GREEN}on${NC}" "$ttl" "$where" "$files" "$(_cache_human "$bytes")"
        else
            tbl_row "$app" "${DIM}off${NC}" "—" "—" "—" "—"
        fi
    done < <(jq -r '.[] | [.app, (.enabled | tostring), .ttl, (.files | tostring), (.bytes | tostring), (.supported | tostring), (.storage // "disk"), (.in_memory // false | tostring)] | @tsv' <<< "$rows")
    tbl_print
    if jq -e 'any(.[]; .enabled == true and .storage == "memory" and .in_memory != true)' <<< "$rows" >/dev/null 2>&1; then
        echo -e "  ${YELLOW}disk*${NC} ${DIM}memory asked, not mounted — the pages are kept on disk meanwhile (cipi cache <app> storage)${NC}"
    fi
    echo -e "  ${DIM}cipi cache <app> on [--ttl=10m] · off · ttl <time> · storage memory|disk · clear · exclude add '/cart*' · cookies add <name>${NC}\n"
}

# Saves the settings ($2: a jq filter on the app's page_cache), writes the
# vhost again and reloads nginx. nginx refuses: everything back as it was.
_cache_apply() {   # <app> <jq filter> [--arg …]
    local app="$1" filter="$2" before out; shift 2
    declare -f _routes_app_json >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    _routes_preflight || return 1
    before=$(_routes_app_json "$app")
    vault_read apps.json | jq --arg a "$app" "$@" ".[\$a].page_cache = ((.[\$a].page_cache // {}) | ${filter})" | vault_write apps.json
    ensure_apps_json_api_access
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    if out=$(nginx -t 2>&1); then
        systemctl reload nginx || { error "systemctl reload nginx failed"; return 1; }
        return 0
    fi
    error "nginx refused the configuration — nothing changed"
    printf '%s\n' "$out" | grep -E 'emerg|error' | head -5 | sed -e 's/^nginx: //' -e 's/^/  /' >&2
    app_save "$app" "$before" || true
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    nginx -t >/dev/null 2>&1 || warn "nginx -t still fails after putting the vhost back — run: nginx -t"
    return 1
}

_cache_need_supported() {
    local app="$1"
    if [[ -z "$(cache_app_kind "$app")" ]]; then
        error "'${app}' is a Node app: its pages come from its own server, and the page cache is written for PHP apps (PHP-FPM and Octane)"
        exit 1
    fi
}

# "on disk", "in memory": where <storage> keeps the pages, for a message.
_cache_where() { [[ "${1:-}" == memory ]] && echo "in memory" || echo "on disk"; }

# "memory", "disk" from what a user may type; nothing when it is neither.
_cache_storage_word() {
    case "${1:-}" in
        memory|ram|tmpfs) echo memory ;;
        disk) echo disk ;;
    esac
}

# Before the pages go in memory: systemd is there to mount it, the RAM has room.
_cache_memory_preflight() {   # <app> <size>
    if ! command -v systemctl >/dev/null 2>&1; then
        error "The page cache in memory is a tmpfs mounted by systemd, and this server has no systemctl — keep it on disk"
        return 1
    fi
    cache_memory_check "$1" page "$(_cache_tmpfs_mb "$2")"
}

_cache_on() {
    local app="$1"; shift
    unset ARG_ttl ARG_size ARG_deploy_clear ARG_no_deploy_clear ARG_exclude ARG_storage 2>/dev/null || true
    parse_args "$@"
    _cache_need_supported "$app"
    local ttl size cod was=false ex ex_now storage storage_now
    ex_now=$(_cache_excludes_json "$app"); ex="$ex_now"
    # --exclude=/cart*,/checkout* is the whole list; --exclude= is none.
    if [[ -n "${ARG_exclude+x}" ]]; then
        [[ "$ARG_exclude" == "true" ]] && { error "--exclude wants paths: --exclude='/cart*,/checkout*' (or --exclude= for none)"; exit 1; }
        ex=$(_cache_exclude_list "$ARG_exclude") || exit 1
    fi
    ttl="${ARG_ttl:-$(cache_ttl "$app")}"; size="${ARG_size:-$(cache_size "$app")}"
    cache_ttl_seconds "$ttl" >/dev/null || { error "Invalid --ttl '${ttl}' — a number and s, m, h or d (30s, 10m, 1h, 7d), thirty days at most"; exit 1; }
    cache_size_valid "$size" || { error "Invalid --size '${size}' — megabytes or gigabytes, 16m to 100g (256m, 2g)"; exit 1; }
    cod=$(cache_clear_on_deploy "$app" && echo true || echo false)
    [[ "${ARG_deploy_clear:-}" == "true" ]] && cod=true
    [[ "${ARG_no_deploy_clear:-}" == "true" ]] && cod=false
    storage_now=$(cache_storage "$app"); storage="$storage_now"
    if [[ -n "${ARG_storage:-}" ]]; then
        storage=$(_cache_storage_word "$ARG_storage")
        [[ -n "$storage" ]] || { error "Invalid --storage '${ARG_storage}' — memory or disk"; exit 1; }
    fi
    cache_enabled "$app" && was=true
    if [[ "$was" == true && "$ttl" == "$(cache_ttl "$app")" && "$size" == "$(cache_size "$app")" && "$ex" == "$ex_now" \
          && "$storage" == "$storage_now" && "$cod" == "$(cache_clear_on_deploy "$app" && echo true || echo false)" ]]; then
        info "The page cache of '${app}' is on already (pages kept ${ttl}, $(_cache_where "$storage"))"
        return 0
    fi
    if [[ "$storage" == memory ]]; then _cache_memory_preflight "$app" "$size" || exit 1; fi
    _cache_apply "$app" '.enabled = true | .ttl = $ttl | .size = $size | .clear_on_deploy = $cod | .exclude = $ex | .storage = $storage' \
        --arg ttl "$ttl" --arg size "$size" --argjson cod "$cod" --argjson ex "$ex" --arg storage "$storage" || exit 1
    if [[ "$storage" == memory ]] && ! _cache_is_mount "$(_cache_dir "$app")"; then
        _cache_apply "$app" '.storage = "disk"' >/dev/null 2>&1 || true
        storage=disk
        warn "The memory for the cache of '${app}' could not be mounted (journalctl -u $(_cache_unit_name "$app")) — its pages are kept on disk"
    fi
    _cache_sudoers_ensure "$app" || warn "Could not add cipi-cache-clear to /etc/sudoers.d/cipi-${app} — the app's user cannot empty the cache itself (cipi cache ${app} clear still does)"
    log_action "PAGE CACHE ON: ${app} ttl=${ttl} size=${size} storage=${storage} exclude=$(jq -r 'join(",")' <<< "$ex")"
    if [[ "$was" == true ]]; then
        success "Page cache of '${app}': pages kept ${ttl}, up to ${size} $(_cache_where "$storage")$(_cache_exclude_tail "$ex")"
        return 0
    fi
    cipi_notify \
        "Cipi page cache on: ${app} on $(hostname)" \
        "The nginx page cache was turned on for an app.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nPages kept: ${ttl}\nTime: $(notify_now)" \
        app_cache
    success "Page cache on for '${app}' — pages kept ${ttl}, up to ${size} $(_cache_where "$storage")$(_cache_exclude_tail "$ex")"
    echo -e "  ${DIM}Not cached: signed-in visitors, carts, admin pages, query strings, anything the app marks private.${NC}"
    echo -e "  ${DIM}A path of your own to keep out: ${CYAN}cipi cache ${app} exclude add '/cart*'${NC}"
    echo -e "  ${DIM}Check: curl -sI https://$(app_get "$app" domain)/ | grep -i x-cache-status   (MISS first, HIT after)${NC}"
    if [[ "$(app_get "$app" custom)" != "true" ]]; then
        echo -e "  ${DIM}A Laravel app marks its responses \"no-cache, private\": only those it marks public are cached (the cache.headers middleware).${NC}"
    elif [[ "$(app_get "$app" runtime)" != "node" ]]; then
        echo -e "  ${DIM}WordPress: the plugin that purges what a change touches — github.com/cipi-sh/cache-wp; and for what is never cached (wp-admin, carts): ${CYAN}cipi cache ${app} object on${NC}"
    fi
    if [[ "$(app_get "$app" suspended)" == "true" ]]; then warn "'${app}' is suspended — the cache starts with: cipi app unsuspend ${app}"; fi
}

_cache_off() {
    local app="$1" n
    if ! cache_enabled "$app"; then
        info "The page cache of '${app}' is off already"
        return 0
    fi
    # Counted first: a cache in memory is unmounted with the vhost.
    read -r n _ <<< "$(cache_usage "$app")"
    _cache_apply "$app" '.enabled = false' || exit 1
    cache_clear "$app" >/dev/null 2>&1 || true
    rm -rf "${CACHE_ROOT:?}/${app}" 2>/dev/null || true
    log_action "PAGE CACHE OFF: ${app}"
    cipi_notify \
        "Cipi page cache off: ${app} on $(hostname)" \
        "The nginx page cache was turned off for an app.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        app_cache
    success "Page cache off for '${app}' — ${n} cached page(s) deleted, every request runs PHP again"
}

# cipi cache <app> storage [memory|disk]: where the pages are kept. With the
# cache off it is kept for when it is turned on.
_cache_storage_cmd() {   # <app> [memory|disk]
    local app="$1" arg="${2:-}" want now dir
    now=$(cache_storage "$app"); dir=$(_cache_dir "$app")
    if [[ -z "$arg" || "$arg" == --* ]]; then
        echo -e "  The page cache of '${app}' is kept ${BOLD}$(_cache_where "$now")${NC}$(cache_enabled "$app" || echo " ${DIM}(the cache is off)${NC}")"
        if [[ "$now" == memory ]] && cache_enabled "$app" && ! _cache_is_mount "$dir"; then
            warn "Memory was asked and is not mounted: the pages are on disk meanwhile (journalctl -u $(_cache_unit_name "$app"))"
        fi
        echo -e "  ${DIM}cipi cache ${app} storage memory   — a tmpfs of its own: for a slow or shared disk${NC}"
        echo -e "  ${DIM}cipi cache ${app} storage disk     — the default: the kernel keeps the pages read most in RAM already${NC}"
        return 0
    fi
    want=$(_cache_storage_word "$arg")
    case "$arg" in
        redis|file|database) error "nginx keeps its pages in memory or on disk. The app's own cache: cipi cache ${app} store ${arg}"; exit 1 ;;
    esac
    [[ -n "$want" ]] || { error "Use: cipi cache ${app} storage memory|disk"; exit 1; }
    _cache_need_supported "$app"
    if [[ "$want" == "$now" ]] && { [[ "$want" == disk ]] || ! cache_enabled "$app" || _cache_is_mount "$dir"; }; then
        info "The page cache of '${app}' is kept $(_cache_where "$want") already"
        return 0
    fi
    if [[ "$want" == memory ]]; then _cache_memory_preflight "$app" "$(cache_size "$app")" || exit 1; fi
    if cache_enabled "$app"; then
        _cache_apply "$app" '.storage = $s' --arg s "$want" || exit 1
        if [[ "$want" == memory ]] && ! _cache_is_mount "$dir"; then
            _cache_apply "$app" '.storage = "disk"' >/dev/null 2>&1 || true
            error "Could not mount the memory for the cache of '${app}' (journalctl -u $(_cache_unit_name "$app")) — its pages stay on disk"
            exit 1
        fi
    else
        vault_read apps.json | jq --arg a "$app" --arg s "$want" '.[$a].page_cache = ((.[$a].page_cache // {}) | .storage = $s)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE STORAGE: ${app} ${want}"
    if ! cache_enabled "$app"; then
        success "The page cache of '${app}' will keep its pages $(_cache_where "$want") — when it is turned on (cipi cache ${app} on)"
    elif [[ "$want" == memory ]]; then
        success "The page cache of '${app}' is in memory — a tmpfs of $(_cache_tmpfs_mb "$(cache_size "$app")") MB, empty now and after a reboot"
    else
        success "The page cache of '${app}' is on disk again — its memory was freed, the pages are cached again as they are asked for"
    fi
}

_cache_ttl_cmd() {
    local app="$1" ttl="${2:-}"
    if [[ -z "$ttl" || "$ttl" == --* ]]; then
        echo -e "  Pages of '${app}' are kept ${BOLD}$(cache_ttl "$app")${NC}$(cache_enabled "$app" || echo " ${DIM}(the cache is off)${NC}")"
        return 0
    fi
    cache_ttl_seconds "$ttl" >/dev/null || { error "Invalid time '${ttl}' — a number and s, m, h or d (30s, 10m, 1h, 7d), thirty days at most"; exit 1; }
    if [[ "$ttl" == "$(cache_ttl "$app")" ]]; then
        info "Pages of '${app}' are kept ${ttl} already"
        return 0
    fi
    if cache_enabled "$app"; then
        _cache_apply "$app" '.ttl = $ttl' --arg ttl "$ttl" || exit 1
    else
        vault_read apps.json | jq --arg a "$app" --arg ttl "$ttl" '.[$a].page_cache = ((.[$a].page_cache // {}) | .ttl = $ttl)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE TTL: ${app} ${ttl}"
    success "Pages of '${app}' are kept ${ttl}$(cache_enabled "$app" || echo " — when the cache is turned on (cipi cache ${app} on)")"
}

_cache_size_cmd() {
    local app="$1" size="${2:-}"
    local where; where=$(_cache_where "$(cache_storage "$app")")
    if [[ -z "$size" || "$size" == --* ]]; then
        echo -e "  The cache of '${app}' may take ${BOLD}$(cache_size "$app")${NC} ${where}"
        return 0
    fi
    cache_size_valid "$size" || { error "Invalid size '${size}' — megabytes or gigabytes, 16m to 100g (256m, 2g)"; exit 1; }
    [[ "$size" == "$(cache_size "$app")" ]] && { info "The cache of '${app}' may take ${size} already"; return 0; }
    if cache_enabled "$app" && [[ "$(cache_storage "$app")" == memory ]]; then
        cache_memory_check "$app" page "$(_cache_tmpfs_mb "$size")" || exit 1
    fi
    if cache_enabled "$app"; then
        _cache_apply "$app" '.size = $size' --arg size "$size" || exit 1
    else
        vault_read apps.json | jq --arg a "$app" --arg size "$size" '.[$a].page_cache = ((.[$a].page_cache // {}) | .size = $size)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE SIZE: ${app} ${size}"
    success "The cache of '${app}' may take ${size} ${where}"
}

# ", never cached: /cart* /feed" — or nothing.
_cache_exclude_tail() {   # <json array>
    local l; l=$(jq -r 'join(" ")' <<< "${1:-[]}" 2>/dev/null || true)
    [[ -n "$l" ]] && printf '; never cached: %s' "$l"
    return 0
}

# Paths given as arguments or in one comma-separated value → a JSON array,
# each as it is kept, once. Says which one is not a path, and returns 1.
_cache_exclude_list() {   # <path|a,b,c>…
    local arg p n out="[]" parts
    for arg in "$@"; do
        IFS=',' read -ra parts <<< "$arg"
        for p in "${parts[@]}"; do
            p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
            [[ -n "$p" ]] || continue
            if ! n=$(cache_exclude_normalize "$p"); then
                if [[ "$p" == "*" || "$p" == "/*" ]]; then
                    error "'${p}' is every page — turn the cache off instead: cipi cache <app> off"
                else
                    error "'${p}' is not a path to exclude — letters, digits, . _ ~ % - / and * for anything: /cart*, /feed, /shop/*/reviews (128 characters at most)"
                fi
                return 1
            fi
            out=$(jq -c --arg p "$n" 'if index($p) then . else . + [$p] end' <<< "$out")
        done
    done
    if (( $(jq 'length' <<< "$out") > CACHE_EXCLUDE_MAX )); then
        error "Too many paths — ${CACHE_EXCLUDE_MAX} at most. One with a * covers many: /shop/*"
        return 1
    fi
    printf '%s\n' "$out"
}

# Keeps the list: with the cache on the vhost is written again and nginx
# reloaded (and everything goes back when nginx refuses); off, it waits.
_cache_exclude_save() {   # <app> <json array>
    local app="$1" ex="$2"
    if cache_enabled "$app"; then
        _cache_apply "$app" '.exclude = $ex' --argjson ex "$ex" || return 1
    else
        vault_read apps.json | jq --arg a "$app" --argjson ex "$ex" '.[$a].page_cache = ((.[$a].page_cache // {}) | .exclude = $ex)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE EXCLUDE: ${app} $(jq -r 'join(",")' <<< "$ex")"
}

_cache_exclude_show() {   # <app>
    local app="$1" own
    echo -e "\n${BOLD}Never cached — ${app}${NC}"
    echo -e "  ${DIM}Always, for every app:${NC} signed-in visitors and carts (cookies), anything but GET and HEAD, an Authorization header,"
    echo -e "  query strings (tracking parameters apart), what the app marks private or answers with a cookie, and"
    echo -e "  /wp-admin  /wp-login.php  /wp-cron.php  /xmlrpc.php  /wp-comments-post.php  (in /wp/ too: Bedrock, Radicle)  /wp-json  /cipi/"
    if [[ -n "$(_cache_network_regex "$app")" ]]; then echo -e "  ${DIM}The same of WordPress under the folder of each site of its network: /one/wp-json, /one/wp-admin${NC}"; fi
    own=$(cache_excludes "$app")
    if [[ -z "$own" ]]; then
        echo -e "  ${DIM}Of its own:${NC} none  ${DIM}— cipi cache ${app} exclude add '/cart*' '/checkout*'${NC}\n"
        return 0
    fi
    echo -e "  ${DIM}Of its own:${NC}"
    while IFS= read -r own; do echo -e "    ${BOLD}${own}${NC}"; done < <(cache_excludes "$app")
    cache_enabled "$app" || echo -e "  ${DIM}(the cache is off: they apply when it is turned on)${NC}"
    echo -e "  ${DIM}* is anything; without it, the path itself. cipi cache ${app} exclude add|remove <path>…${NC}\n"
}

_cache_exclude_cmd() {
    local app="$1"; shift || true
    local action="${1:-list}" now new args=() a all=false
    [[ "$action" == --* ]] && action=list || { shift || true; }
    for a in "$@"; do
        case "$a" in
            --all) all=true ;;
            --json|--yes) ;;
            *) args+=("$a") ;;
        esac
    done
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    now=$(_cache_excludes_json "$app")
    case "$action" in
        list|ls|show)
            if [[ "${ARG_json:-}" == "true" || " $* " == *" --json "* ]]; then
                jq -n --arg app "$app" --argjson ex "$now" --argjson max "$CACHE_EXCLUDE_MAX" --argjson en "$(cache_enabled "$app" && echo true || echo false)" \
                    '{app: $app, enabled: $en, exclude: $ex, exclude_max: $max}'
            else
                _cache_exclude_show "$app"
            fi
            return 0 ;;
        add)
            _cache_need_supported "$app"
            [[ ${#args[@]} -gt 0 ]] || { error "Which path? cipi cache ${app} exclude add '/cart*' '/checkout*'"; exit 1; }
            new=$(_cache_exclude_list "${args[@]}") || exit 1
            new=$(jq -c --argjson add "$new" '. + ($add - .)' <<< "$now")
            if (( $(jq 'length' <<< "$new") > CACHE_EXCLUDE_MAX )); then
                error "Too many paths — ${CACHE_EXCLUDE_MAX} at most. One with a * covers many: /shop/*"; exit 1
            fi
            ;;
        remove|rm|delete)
            if [[ "$all" == true ]]; then
                new='[]'
            else
                [[ ${#args[@]} -gt 0 ]] || { error "Which path? cipi cache ${app} exclude remove '/cart*' (or --all)"; exit 1; }
                new=$(_cache_exclude_list "${args[@]}") || exit 1
                if [[ "$(jq -c --argjson rm "$new" '. - $rm' <<< "$now")" == "$now" ]]; then
                    info "Not in the list of '${app}': $(jq -r 'join(" ")' <<< "$new")  ${DIM}(cipi cache ${app} exclude)${NC}"
                    return 0
                fi
                new=$(jq -c --argjson rm "$new" '. - $rm' <<< "$now")
            fi
            ;;
        set)
            _cache_need_supported "$app"
            new=$(_cache_exclude_list "${args[@]}") || exit 1
            ;;
        *) error "Use: cipi cache ${app} exclude [add|remove|set <path>…] — remove --all for none"; exit 1 ;;
    esac
    if [[ "$new" == "$now" ]]; then
        info "Nothing to change — never cached for '${app}', of its own: $(jq -r 'if length == 0 then "none" else join(" ") end' <<< "$now")"
        return 0
    fi
    _cache_exclude_save "$app" "$new" || exit 1
    if [[ "$(jq 'length' <<< "$new")" -eq 0 ]]; then
        success "'${app}' keeps no path of its own out of its cache any more — Cipi's own rules stay"
    else
        success "Never cached for '${app}': $(jq -r 'join(" ")' <<< "$new")$(cache_enabled "$app" || echo " — when the cache is turned on (cipi cache ${app} on)")"
    fi
}

# ── the app's own cookies ────────────────────────────────────

# Names given as arguments or in one comma-separated value → a JSON array,
# each as it is kept, once. Says which one is not a name, and returns 1.
_cache_cookies_list() {   # <name|a,b,c>…
    local arg c n out="[]" parts
    for arg in "$@"; do
        IFS=',' read -ra parts <<< "$arg"
        for c in "${parts[@]}"; do
            c="${c#"${c%%[![:space:]]*}"}"; c="${c%"${c##*[![:space:]]}"}"
            [[ -n "$c" ]] || continue
            if ! n=$(cache_cookie_normalize "$c"); then
                if [[ "$c" == "*" ]]; then
                    error "'*' is every cookie — a visitor with any cookie would skip the cache. Name the cookie that changes the page: wmc_current_currency, pll_*"
                else
                    error "'${c}' is not the name of a cookie — letters, digits, _ and -, with a * at its end for every name that starts so: wmc_current_currency, pll_* (64 characters at most)"
                fi
                return 1
            fi
            out=$(jq -c --arg c "$n" 'if index($c) then . else . + [$c] end' <<< "$out")
        done
    done
    if (( $(jq 'length' <<< "$out") > CACHE_COOKIES_MAX )); then
        error "Too many cookies — ${CACHE_COOKIES_MAX} at most. One with a * covers a family: pll_*"
        return 1
    fi
    printf '%s\n' "$out"
}

# Keeps the list: with the cache on the vhost is written again and nginx
# reloaded (and everything goes back when nginx refuses); off, it waits.
_cache_cookies_save() {   # <app> <json array>
    local app="$1" ck="$2"
    if cache_enabled "$app"; then
        _cache_apply "$app" '.cookies = $ck' --argjson ck "$ck" || return 1
    else
        vault_read apps.json | jq --arg a "$app" --argjson ck "$ck" '.[$a].page_cache = ((.[$a].page_cache // {}) | .cookies = $ck)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE COOKIES: ${app} $(jq -r 'join(",")' <<< "$ck")"
}

_cache_cookies_show() {   # <app>
    local app="$1" own
    echo -e "\n${BOLD}Cookies that skip the cache — ${app}${NC}"
    echo -e "  ${DIM}Always, for every app:${NC} a login or a session — WordPress (wordpress_logged_in_, wp-postpass_, comment_author_),"
    echo -e "  WooCommerce (the cart, its session), PHPSESSID, Laravel's <app>_session, <app>-session and remember_web_"
    own=$(cache_cookies "$app")
    if [[ -z "$own" ]]; then
        echo -e "  ${DIM}Of its own:${NC} none  ${DIM}— cipi cache ${app} cookies add wmc_current_currency${NC}\n"
        return 0
    fi
    echo -e "  ${DIM}Of its own:${NC}"
    while IFS= read -r own; do echo -e "    ${BOLD}${own}${NC}"; done < <(cache_cookies "$app")
    cache_enabled "$app" || echo -e "  ${DIM}(the cache is off: they apply when it is turned on)${NC}"
    echo -e "  ${DIM}A visitor who sends one reaches PHP, and what PHP answers is not kept. * at the end: every name that starts so.${NC}"
    echo -e "  ${DIM}cipi cache ${app} cookies add|remove <name>…${NC}\n"
}

# cipi cache <app> cookies [add|remove|set <name>…] [--json]
_cache_cookies_cmd() {
    local app="$1"; shift || true
    local action="${1:-list}" now new args=() a all=false
    [[ "$action" == --* ]] && action=list || { shift || true; }
    for a in "$@"; do
        case "$a" in
            --all) all=true ;;
            --json|--yes) ;;
            *) args+=("$a") ;;
        esac
    done
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    now=$(_cache_cookies_json "$app")
    case "$action" in
        list|ls|show)
            if [[ "${ARG_json:-}" == "true" || " $* " == *" --json "* ]]; then
                jq -n --arg app "$app" --argjson ck "$now" --argjson max "$CACHE_COOKIES_MAX" --argjson en "$(cache_enabled "$app" && echo true || echo false)" \
                    '{app: $app, enabled: $en, cookies: $ck, cookies_max: $max}'
            else
                _cache_cookies_show "$app"
            fi
            return 0 ;;
        add)
            _cache_need_supported "$app"
            [[ ${#args[@]} -gt 0 ]] || { error "Which cookie? cipi cache ${app} cookies add wmc_current_currency"; exit 1; }
            new=$(_cache_cookies_list "${args[@]}") || exit 1
            new=$(jq -c --argjson add "$new" '. + ($add - .)' <<< "$now")
            if (( $(jq 'length' <<< "$new") > CACHE_COOKIES_MAX )); then
                error "Too many cookies — ${CACHE_COOKIES_MAX} at most. One with a * covers a family: pll_*"; exit 1
            fi
            ;;
        remove|rm|delete)
            if [[ "$all" == true ]]; then
                new='[]'
            else
                [[ ${#args[@]} -gt 0 ]] || { error "Which cookie? cipi cache ${app} cookies remove wmc_current_currency (or --all)"; exit 1; }
                new=$(_cache_cookies_list "${args[@]}") || exit 1
                if [[ "$(jq -c --argjson rm "$new" '. - $rm' <<< "$now")" == "$now" ]]; then
                    info "Not in the list of '${app}': $(jq -r 'join(" ")' <<< "$new")  ${DIM}(cipi cache ${app} cookies)${NC}"
                    return 0
                fi
                new=$(jq -c --argjson rm "$new" '. - $rm' <<< "$now")
            fi
            ;;
        set)
            _cache_need_supported "$app"
            new=$(_cache_cookies_list "${args[@]}") || exit 1
            ;;
        *) error "Use: cipi cache ${app} cookies [add|remove|set <name>…] — remove --all for none"; exit 1 ;;
    esac
    if [[ "$new" == "$now" ]]; then
        info "Nothing to change — cookies of its own that skip the cache of '${app}': $(jq -r 'if length == 0 then "none" else join(" ") end' <<< "$now")"
        return 0
    fi
    _cache_cookies_save "$app" "$new" || exit 1
    if [[ "$(jq 'length' <<< "$new")" -eq 0 ]]; then
        success "'${app}' names no cookie of its own any more — Cipi's own rules stay"
    else
        success "A request with one of these skips the cache of '${app}': $(jq -r 'join(" ")' <<< "$new")$(cache_enabled "$app" || echo " — when the cache is turned on (cipi cache ${app} on)")"
    fi
}

# cipi cache <app> params [add|remove|set <name>…] [--json] — the app's own tracking parameters
_cache_params_cmd() {
    local app="$1"; shift || true
    local action="${1:-list}" now new args=() a all=false c n
    [[ "$action" == --* ]] && action=list || { shift || true; }
    for a in "$@"; do
        case "$a" in --all) all=true ;; --json|--yes) ;; *) args+=("$a") ;; esac
    done
    now=$(_cache_params_json "$app")
    _cache_params_list() {
        local arg parts out="[]"
        for arg in "$@"; do
            IFS=',' read -ra parts <<< "$arg"
            for c in "${parts[@]}"; do
                c="${c#"${c%%[![:space:]]*}"}"; c="${c%"${c##*[![:space:]]}"}"
                [[ -n "$c" ]] || continue
                n=$(cache_param_normalize "$c") || { error "'${c}' is not the name of a parameter — letters, digits, _ and - (64 at most): aff_id, ref"; return 1; }
                out=$(jq -c --arg c "$n" 'if index($c) then . else . + [$c] end' <<< "$out")
            done
        done
        printf '%s\n' "$out"
    }
    case "$action" in
        list|ls|show)
            if [[ " $* " == *" --json "* ]]; then
                jq -n --arg app "$app" --argjson pm "$now" --argjson max "$CACHE_PARAMS_MAX" --argjson en "$(cache_enabled "$app" && echo true || echo false)" \
                    '{app: $app, enabled: $en, params: $pm, params_max: $max}'
                return 0
            fi
            echo -e "\n${BOLD}Tracking parameters — ${app}${NC}"
            echo -e "  ${DIM}Always, for every app:${NC} utm_*, gad_*, fbclid, gclid, ttclid, msclkid and the like — a link made of them only is the page without them"
            echo -e "  ${DIM}Of its own:${NC} $(jq -r 'if length == 0 then "none" else join(" ") end' <<< "$now")"
            echo -e "  ${DIM}A parameter that does not change the page (an affiliate id, a campaign): with it here, its links are cached as the page itself.${NC}"
            echo -e "  ${DIM}Never one the page reads (a currency, a language, a page number): every visitor would get the first one's page.${NC}"
            echo -e "  ${DIM}cipi cache ${app} params add|remove <name>…${NC}\n"
            return 0 ;;
        add)
            _cache_need_supported "$app"
            [[ ${#args[@]} -gt 0 ]] || { error "Which parameter? cipi cache ${app} params add aff_id"; exit 1; }
            new=$(_cache_params_list "${args[@]}") || exit 1
            new=$(jq -c --argjson add "$new" '. + ($add - .)' <<< "$now") ;;
        remove|rm|delete)
            if [[ "$all" == true ]]; then new='[]'
            else
                [[ ${#args[@]} -gt 0 ]] || { error "Which parameter? cipi cache ${app} params remove aff_id (or --all)"; exit 1; }
                new=$(_cache_params_list "${args[@]}") || exit 1
                new=$(jq -c --argjson rm "$new" '. - $rm' <<< "$now")
            fi ;;
        set) _cache_need_supported "$app"; new=$(_cache_params_list "${args[@]}") || exit 1 ;;
        *) error "Use: cipi cache ${app} params [add|remove|set <name>…] — remove --all for none"; exit 1 ;;
    esac
    if (( $(jq 'length' <<< "$new") > CACHE_PARAMS_MAX )); then error "Too many parameters — ${CACHE_PARAMS_MAX} at most"; exit 1; fi
    if [[ "$new" == "$now" ]]; then info "Nothing to change — tracking parameters of '${app}': $(jq -r 'if length == 0 then "none" else join(" ") end' <<< "$now")"; return 0; fi
    if cache_enabled "$app"; then
        _cache_apply "$app" '.params = $pm' --argjson pm "$new" || exit 1
    else
        vault_read apps.json | jq --arg a "$app" --argjson pm "$new" '.[$a].page_cache = ((.[$a].page_cache // {}) | .params = $pm)' | vault_write apps.json
        ensure_apps_json_api_access
    fi
    log_action "PAGE CACHE PARAMS: ${app} $(jq -r 'join(",")' <<< "$new")"
    if [[ "$(jq 'length' <<< "$new")" -eq 0 ]]; then success "'${app}' names no tracking parameter of its own any more — the server's own stay"
    else success "Links to '${app}' that carry only these (and the server's own) are cached as the page without them: $(jq -r 'join(" ")' <<< "$new")$(cache_enabled "$app" || echo " — when the cache is turned on (cipi cache ${app} on)")"; fi
}

# cipi cache <app> app-rules [on|off] [--json]
_cache_app_rules_cmd() {
    local app="$1" action="${2:-status}" on
    [[ "$action" == --* ]] && action=status
    on=$(cache_app_rules "$app" && echo true || echo false)
    case "$action" in
        status|show) ;;
        on|enable)
            _cache_need_supported "$app"
            vault_read apps.json | jq --arg a "$app" '.[$a].page_cache = ((.[$a].page_cache // {}) | .app_rules = true)' | vault_write apps.json
            ensure_apps_json_api_access
            if ! cache_app_rules_sync "$app"; then
                vault_read apps.json | jq --arg a "$app" 'del(.[$a].page_cache.app_rules)' | vault_write apps.json
                ensure_apps_json_api_access
                error "The sudo rule was refused — nothing changed"; exit 1
            fi
            [[ "$on" == true ]] || log_action "PAGE CACHE APP RULES: ${app} on" ;;
        off|disable)
            vault_read apps.json | jq --arg a "$app" 'if .[$a].page_cache then del(.[$a].page_cache.app_rules) else . end' | vault_write apps.json
            ensure_apps_json_api_access
            cache_app_rules_sync "$app" || true
            [[ "$on" == false ]] || log_action "PAGE CACHE APP RULES: ${app} off" ;;
        *) error "Use: cipi cache ${app} app-rules [on|off] [--json]"; exit 1 ;;
    esac
    on=$(cache_app_rules "$app" && echo true || echo false)
    if [[ " $* " == *" --json "* ]]; then jq -n --arg app "$app" --argjson r "$on" '{app: $app, app_rules: $r}'; return 0; fi
    if [[ "$on" == false ]]; then
        if [[ "$action" == status || "$action" == show ]]; then echo -e "\n  The cookies, the tracking parameters and the paths of '${app}' are changed by root and the panel only.  ${DIM}cipi cache ${app} app-rules on${NC}\n"
        else success "'${app}' does not change its cache rules any more — the ones it has stay (cipi cache ${app} cookies, params, exclude)"; fi
        return 0
    fi
    if [[ "$action" == status || "$action" == show ]]; then echo -e "\n  '${app}' may change its own cookies, tracking parameters and paths.  ${DIM}cipi cache ${app} app-rules off${NC}"
    else success "'${app}' may change its own cookies, tracking parameters and paths — not the time, the size, on and off"; fi
    echo -e "  ${DIM}As its user: ${CYAN}sudo /usr/local/bin/cipi-cache-rules ${app} cookies add wmc_current_currency${NC}"
    echo -e "  ${DIM}Each change reloads nginx: 10 in 10 minutes. Who takes over the site could change them too: for this app only, and Cipi's own rules stay.${NC}\n"
}

# cipi cache <app> warm [on [--max=30] | off | now [-- path…]] [--json]
_cache_warm_cmd() {
    local app="$1"; shift || true
    local action="${1:-status}" paths=() a seen=false quiet=false
    [[ "$action" == --* ]] && action=status || { shift || true; }
    for a in "$@"; do
        if [[ "$seen" == true ]]; then paths+=("$a"); continue; fi
        case "$a" in --) seen=true ;; --quiet) quiet=true ;; esac
    done
    unset ARG_max 2>/dev/null || true; parse_args "$@"
    case "$action" in
        status)
            if [[ " $* " == *" --json "* ]]; then
                jq -n --arg app "$app" --argjson w "$(cache_warm_enabled "$app" && echo true || echo false)" --argjson m "$(cache_warm_limit "$app")" --argjson mm "$CACHE_WARM_MAX" \
                    --argjson en "$(cache_enabled "$app" && echo true || echo false)" '{app: $app, enabled: $en, warm: $w, warm_max: $m, warm_limit: $mm}'
                return 0
            fi
            if cache_warm_enabled "$app"; then echo -e "\n  Warming is ${BOLD}on${NC} for '${app}': after the cache is emptied (a deploy, clear, a purge), up to $(cache_warm_limit "$app") pages are asked for again — the home page and the sitemap's, or the pages purged.\n"
            else echo -e "\n  Warming is off for '${app}': after the cache is emptied, the first visitor of each page waits for PHP.  ${DIM}cipi cache ${app} warm on${NC}\n"; fi
            return 0 ;;
        on)
            _cache_need_supported "$app"
            local max="${ARG_max:-$(cache_warm_limit "$app")}"
            [[ "$max" =~ ^[0-9]{1,3}$ ]] && (( 10#$max >= 1 && 10#$max <= CACHE_WARM_MAX )) || { error "--max is 1 to ${CACHE_WARM_MAX} pages"; exit 1; }
            vault_read apps.json | jq --arg a "$app" --argjson m "$((10#$max))" '.[$a].page_cache = ((.[$a].page_cache // {}) | .warm = true | .warm_max = $m)' | vault_write apps.json
            ensure_apps_json_api_access
            log_action "PAGE CACHE WARM: ${app} on (${max})"
            success "After the cache of '${app}' is emptied, up to ${max} pages are asked for again in the background: the home page and what its sitemap names$(cache_enabled "$app" || echo " — when the cache is turned on")" ;;
        off)
            vault_read apps.json | jq --arg a "$app" '.[$a].page_cache = ((.[$a].page_cache // {}) | .warm = false)' | vault_write apps.json
            ensure_apps_json_api_access
            log_action "PAGE CACHE WARM: ${app} off"
            success "Warming is off for '${app}'" ;;
        now)
            if ! cache_enabled "$app"; then [[ "$quiet" == true ]] || info "The page cache of '${app}' is off — nothing to warm"; return 0; fi
            local res asked cached
            if [[ "$quiet" == true ]]; then CACHE_WARM_NO_VERIFY=1 cache_warm "$app" "${paths[@]}" >/dev/null 2>&1 || true; return 0; fi
            res=$(cache_warm "$app" "${paths[@]}"); read -r asked cached <<< "$res"
            if [[ " $* " == *" --json "* ]]; then jq -n --arg app "$app" --argjson a "${asked:-0}" --argjson c "${cached:-0}" '{app: $app, asked: $a, cached: $c}'; return 0; fi
            success "Asked for ${asked} page(s) of '${app}': ${cached} are in the cache now$( (( asked > cached )) && echo " — the others are not pages the cache keeps (a cookie, a no-cache header, a redirect)" || true)" ;;
        # What warms in the background runs (cache_warm_later): not a command to type.
        queue) cache_warm_drain "$app" ;;
        *) error "Use: cipi cache ${app} warm [on [--max=30] | off | now]"; exit 1 ;;
    esac
}

# cipi cache <app> purge <path|url>… [--json]: some pages. Without one: all of them.
_cache_purge_cmd() {
    local app="$1"; shift
    local targets=() a json=false n rc=0
    for a in "$@"; do
        case "$a" in
            --json) json=true ;;
            --*) error "Unknown option ${a} (cipi cache ${app} purge <path|url>… [--json])"; exit 1 ;;
            *) targets+=("$a") ;;
        esac
    done
    if (( ${#targets[@]} == 0 )); then
        [[ "$json" == true ]] && { _cache_clear_json "$app"; return 0; }
        _cache_clear_cmd "$app"; return 0
    fi
    if (( ${#targets[@]} > CACHE_PURGE_MAX )); then
        error "At most ${CACHE_PURGE_MAX} pages at once (got ${#targets[@]})"; exit 1
    fi
    for a in "${targets[@]}"; do
        _cache_purge_target "$app" "$a" >/dev/null || {
            error "Not a page of '${app}': ${a} — a path (/blog/post/, /blog/* for every page under it) or a URL on one of its domains"; exit 1; }
    done
    if ! cache_enabled "$app"; then
        [[ "$json" == true ]] && { jq -n --arg app "$app" '{app: $app, enabled: false, purged: 0, targets: $ARGS.positional}' --args "${targets[@]}"; return 0; }
        info "The page cache of '${app}' is off — nothing to purge"; return 0
    fi
    n=$(cache_purge "$app" "${targets[@]}") || rc=$?
    (( rc == 0 )) || { error "Could not purge the pages of '${app}'"; exit 1; }
    log_action "PAGE CACHE PURGED: ${app} (${n}) ${targets[*]:0:5}"
    cache_warm_after_purge "$app" "${targets[@]}"
    if [[ "$json" == true ]]; then
        jq -n --arg app "$app" --argjson n "${n:-0}" '{app: $app, enabled: true, purged: $n, targets: $ARGS.positional}' --args "${targets[@]}"
        return 0
    fi
    success "Purged ${n} cached file(s) of '${app}' for ${#targets[@]} page(s); the next visit runs PHP and caches them again"
}

_cache_clear_json() {   # <app>
    local app="$1" n=0
    cache_enabled "$app" && { n=$(cache_clear "$app") || n=0; log_action "PAGE CACHE CLEARED: ${app} (${n})"; cache_warm_enabled "$app" && cache_warm_later "$app"; }
    jq -n --arg app "$app" --argjson e "$(cache_enabled "$app" && echo true || echo false)" --argjson n "$n" '{app: $app, enabled: $e, purged: $n, targets: []}'
}

_cache_clear_cmd() {
    local app="$1" n
    if ! cache_enabled "$app"; then
        info "The page cache of '${app}' is off — nothing to empty"
        return 0
    fi
    n=$(cache_clear "$app") || { error "Could not empty the cache of '${app}'"; exit 1; }
    log_action "PAGE CACHE CLEARED: ${app} (${n})"
    if cache_warm_enabled "$app"; then
        cache_warm_later "$app"
        success "Page cache of '${app}' emptied — ${n} page(s); its home page and the pages of its sitemap are asked for again in the background (cipi cache ${app} warm)"
        return 0
    fi
    success "Page cache of '${app}' emptied — ${n} page(s); the next visit to each page runs PHP and caches it again"
}

cache_command() {
    declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    local app="${1:-}"
    # `cipi cache`, `cipi cache list` — unless an app is called that.
    if [[ -z "$app" || "$app" == --* ]] || { [[ "$app" == list || "$app" == ls || "$app" == status ]] && ! app_exists "$app"; }; then
        [[ "$app" == --* || -z "$app" ]] || shift
        _cache_list "$@"
        return 0
    fi
    shift
    _cache_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found (cipi cache — the list)"; exit 1; }
    local sub="${1:-status}"
    [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status|show)          _cache_status "$app" "$@" ;;
        on|enable)            _cache_on "$app" "$@" ;;
        off|disable)          _cache_off "$app" ;;
        ttl)                  _cache_ttl_cmd "$app" "$@" ;;
        size)                 _cache_size_cmd "$app" "$@" ;;
        clear|flush)          _cache_clear_cmd "$app" ;;
        purge)                _cache_purge_cmd "$app" "$@" ;;
        exclude|excludes)     _cache_exclude_cmd "$app" "$@" ;;
        cookies|cookie)       _cache_cookies_cmd "$app" "$@" ;;
        params|param)         _cache_params_cmd "$app" "$@" ;;
        app-rules)            _cache_app_rules_cmd "$app" "$@" ;;
        warm)                 _cache_warm_cmd "$app" "$@" ;;
        storage)              _cache_storage_cmd "$app" "$@" ;;
        object|object-cache)
            # shellcheck source=/dev/null
            declare -f ocache_command >/dev/null 2>&1 || source "${CIPI_LIB}/object-cache.sh"
            ocache_command "$app" "$@" ;;
        store)
            # shellcheck source=/dev/null
            declare -f cstore_command >/dev/null 2>&1 || source "${CIPI_LIB}/cache-store.sh"
            cstore_command "$app" "$@" ;;
        *) error "Use: cipi cache <app> on [--ttl=10m] [--size=256m] [--storage=disk|memory] [--exclude=/cart*,/feed] | off | ttl <time> | size <size> | storage memory|disk | clear | purge <path|url>… | exclude [add|remove|set <path>…] | cookies [add|remove|set <name>…] | params [add|remove|set <name>…] | app-rules [on|off] | object [on|off|memory|flush|status] | store [redis|file|database] | status [--json]"; exit 1 ;;
    esac
}
