#!/bin/bash
# The page cache: the parameters ad platforms add to a link (#685).
#  - a link made of tracking parameters only is one cached copy for every
#    click. One unknown name keeps the whole link out: Google Ads adds
#    gad_source and gad_campaignid next to gclid, and every click reached PHP.
#  - what a page reads to change itself still reaches PHP, next to them or not.
#  - migration 6.4.0, run for real as self-update runs it: the server's maps
#    and the zone of each app with parameters of its own, written again only
#    where they differ; nginx -t before anything is written and before the
#    reload, everything put back when it refuses; it never fails the update.
# nginx and systemctl are stubs in the migration; cache.sh is real. perl stands
# in for PCRE. With an nginx installed, the maps are asked there too.
# Run from repo root: bash tests/verify-cache-ad-params.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
M="${LIB}/migrations/6.4.0.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
NGX_PID=""
trap '[[ -n "$NGX_PID" ]] && kill "$NGX_PID" 2>/dev/null; rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: the parameters of ad platforms ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"
bash -n "$M" && pass "migration 6.4.0 parses" || fail "migration 6.4.0 parse"

echo "--- the links"
MAPS=$(bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_maps_text' _ "$LIB")
RE=$(awk '/^map \$args \$cipi_cache_tracking_only/ { f = 1 } f && /~\*/ { print; exit }' <<< "$MAPS" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
SK=$(awk '/^map \$args \$cipi_cache_skip_args/ { f = 1 } f && /~\*/ { print; exit }' <<< "$MAPS" | sed -E 's/^ *"~\*(.*)" 0;$/\1/')
[[ -n "$RE" && "$RE" == "$SK" ]] && pass "what is served from the cache and what it is kept under: the same names" || fail "the two maps differ"
shared() { perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$RE" "$1"; }
each() {   # <yes|no> <what> <query…>
    local want="$1" what="$2" q ok=1; shift 2
    for q in "$@"; do
        if shared "$q"; then [[ "$want" == yes ]] || { ok=0; fail "shares the copy: ${q}"; }
        else [[ "$want" == no ]] || { ok=0; fail "does not share the copy: ${q}"; }; fi
    done
    (( ok )) && pass "$what"
}
GOOGLE='gad_source=1&gad_campaignid=21234567890&gbraid=0AAAAAo4mICF_x-1&gclid=Cj0KCQiA_x-Y9_BwE'
SHARED=("$GOOGLE" 'gad_source=1' 'gad_source=5&gad_campaignid=1' "utm_source=google&utm_medium=cpc&${GOOGLE}" 'GAD_SOURCE=1&GCLID=A' 'gclid=Cj0&gclsrc=aw.ds'
    'utm_source=tiktok&utm_medium=paid&utm_id=1&utm_campaign=sale&ttclid=E.C.P.abc' 'ttcid=abc' 'ScCid=1a2b-3c' 'sccid=1a2b' 'rdt_cid=123' 'vmcid=abc' 'ndclid=abc' 'tblci=GiAbc' 'dicbo=v2-abc' 'ysclid=l1abc'
    'ef_id=Cj0KCQ:G:s&s_kwcid=AL!1234!3!567!e!!g!!running%20shoes!89!' 'fbclid=IwZXh0bg&utm_source=facebook')
each yes "one copy: Google Ads (gad_*, gclsrc), TikTok, Snapchat, Reddit, Yahoo, Nextdoor, Taboola, Outbrain, Yandex, Adobe — alone, together, any case" "${SHARED[@]}"
APART=('color=red&gad_source=1' 'gad_source=1&page=2' 's=shoes&gclid=A' 'add-to-cart=12&gad_campaignid=1' 'gad_=1' 'gad=1' 'xgad_source=1' 'gad_source' 'gad-source=1' 'ef_idx=1' 'cid=1' 'click_id=1' 'ref=a&gad_source=1' 'aff=1' 'irclickid=abc')
each no "PHP answers, as before: a filter, a search, a page number or the cart next to them; names that only look like them; ref, aff and irclickid, of affiliates" "${APART[@]}"
each no "a value that says something to a browser: PHP answers" 'gad_source=<script>' 'gad_campaignid=%22x' 'ScCid=a%3Cb' "s_kwcid=a'b" 'ef_id=a(b)'

NGX=$(command -v nginx 2>/dev/null || true)
if [[ -n "$NGX" ]]; then
    echo "--- a real nginx"
    N="${TMP}/ngx"; mkdir -p "$N"; printf '%s\n' "$MAPS" > "$N/maps.conf"
    PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
    cat > "$N/nginx.conf" <<CONF
pid $N/nginx.pid; error_log $N/error.log; events { worker_connections 64; }
http { access_log off; client_body_temp_path $N/b; proxy_temp_path $N/p; fastcgi_temp_path $N/f; uwsgi_temp_path $N/u; scgi_temp_path $N/s;
include $N/maps.conf;
server { listen 127.0.0.1:${PORT}; location / { return 200 "\$cipi_cache_skip_args \$cipi_cache_key_uri"; } } }
CONF
    if "$NGX" -t -c "$N/nginx.conf" >"$N/t.log" 2>&1 && "$NGX" -c "$N/nginx.conf" >/dev/null 2>&1; then
        sleep 0.4; NGX_PID=$(cat "$N/nginx.pid" 2>/dev/null || true)
        ok=1
        for q in "${SHARED[@]}"; do [[ "$(curl -gs --noproxy '*' "http://127.0.0.1:${PORT}/p/?${q}")" == '0 /p/?cipi-tracking' ]] || { ok=0; fail "nginx keeps it apart: ${q}"; }; done
        for q in "${APART[@]}"; do [[ "$(curl -gs --noproxy '*' "http://127.0.0.1:${PORT}/p/?${q}")" == "1 /p/?${q}" ]] || { ok=0; fail "nginx shares it: ${q}"; }; done
        (( ok )) && pass "nginx says the same of each of these links: one key for the first, never cached the others"
    else
        fail "nginx refused the maps: $(cat "$N/t.log")"
    fi
else
    echo "  (no nginx here: the maps were read with perl only)"
fi

echo "--- migration 6.4.0"
MG="${TMP}/mig"; mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/oldlib" "$MG/seed/old" "$MG/seed/new"
# shop names a parameter of its own, blog none; gone names one, its cache off.
cat > "$MG/cfg/apps.json" <<'JSON'
{"shop":{"domain":"shop.test","page_cache":{"enabled":true,"params":["aff_id"]}},
 "blog":{"domain":"blog.test","page_cache":{"enabled":true}},
 "gone":{"domain":"gone.test","page_cache":{"enabled":false,"params":["aff_id"]}}}
JSON
cat > "$MG/bin/nginx" <<CONF
#!/bin/bash
echo "nginx \$*" >> "$MG/calls.log"
[[ "\${1:-}" == "-t" && -f "$MG/refuse" ]] && exit 1
# refuse-after: only what the migration writes is refused.
[[ "\${1:-}" == "-t" && -f "$MG/refuse-after" ]] && grep -qsF 'gad_' "$MG/confd/cipi-cache-maps.conf" && exit 1
exit 0
CONF
printf '#!/bin/bash\n[[ "$*" != *nginx* ]] || echo "systemctl $*" >> "%s/calls.log"\n' "$MG" > "$MG/bin/systemctl"
# The same migration makes root of MariaDB at 127.0.0.1 (verify-db-root-tunnel.sh): never on this machine's.
for c in mariadb mysql; do printf '#!/bin/bash\nexit 1\n' > "$MG/bin/$c"; chmod +x "$MG/bin/$c"; done
# install: the real one, unless no-write — then not the app's zone, the second file.
REAL_INSTALL=$(command -v install)
cat > "$MG/bin/install" <<CONF
#!/bin/bash
if [[ -f "$MG/no-write" && "\${!#}" == "$MG/confd/cipi-cache-shop.conf" ]]; then exit 1; fi
exec "$REAL_INSTALL" "\$@"
CONF
chmod +x "$MG/bin/"*
cp -R "$LIB/." "$MG/oldlib/"
# The list as 6.3.0 had it: without the two lines of #685.
grep -v -e "^    'gad_\[a-z0-9_\]+' gclsrc$" -e '^    sccid rdt_cid ' "${LIB}/cache.sh" > "$MG/oldlib/cache.sh"
seed() {   # <lib> <folder> — what Cipi writes for shop and blog
    env PATH="$MG/bin:$PATH" CIPI_LIB="$1" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" CACHE_CONF_DIR="$2" CACHE_ROOT="$MG/root" CACHE_NGINX_CONF="$MG/none" \
        "$BASH" -c 'source "$CIPI_LIB/common.sh" 2>/dev/null; source "$CIPI_LIB/cache.sh"; _cache_maps_ensure && _cache_zone_ensure shop fastcgi && _cache_zone_ensure blog fastcgi'
}
seed "$MG/oldlib" "$MG/seed/old" >/dev/null 2>&1; seed "$LIB" "$MG/seed/new" >/dev/null 2>&1
! grep -rq 'gad_\|sccid' "$MG/seed/old" && grep -q 'gad_' "$MG/seed/new/cipi-cache-maps.conf" && grep -q 'gad_.*|aff_id)' "$MG/seed/new/cipi-cache-shop.conf" && cmp -s "$MG/seed/old/cipi-cache-blog.conf" "$MG/seed/new/cipi-cache-blog.conf" \
    && pass "the files of 6.3.0 and the new ones: the server's maps and shop's zone differ, blog's does not" || fail "seed: $(command ls "$MG/seed/old" "$MG/seed/new")"
setup() { rm -rf "$MG/confd" "$MG/log" "$MG/refuse" "$MG/refuse-after" "$MG/no-write"; : > "$MG/calls.log"; mkdir -p "$MG/log"; cp -Rp "$MG/seed/${1:-old}" "$MG/confd"; }
migrate() {   # as self-update runs a migration: a child bash under set -euo pipefail
    env -i PATH="$MG/bin:$(dirname "$BASH"):$PATH" HOME="$MG" CIPI_LIB="${CIPI_LIB_T:-$LIB}" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" \
        CACHE_CONF_DIR="$MG/confd" CACHE_ROOT="$MG/root" CACHE_NGINX_CONF="$MG/none" \
        "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "$M" 2>&1
}
same() { diff -r "$MG/seed/$1" "$MG/confd" >/dev/null; }
no_reload() { ! grep -q reload "$MG/calls.log"; }

setup; out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && same new && grep -q 'Migration 6.4.0 complete' <<< "$out" && pass "the server's maps and shop's own are written again, byte for byte what cache.sh writes" || fail "rc=${rc}: ${out} $(diff -r "$MG/seed/new" "$MG/confd")"
[[ "$(paste -sd, "$MG/calls.log")" == 'nginx -t,nginx -t,systemctl reload nginx' ]] && pass "nginx -t before and after, then one reload" || fail "calls: $(cat "$MG/calls.log")"
: > "$MG/calls.log"; out=$(migrate); rc=$?
[[ $rc -eq 0 && ! -s "$MG/calls.log" ]] && same new && grep -q 'the maps are current' <<< "$out" && pass "run again: nothing written, nginx not touched" || fail "second run: rc=${rc} ${out}"
setup; cp -p "$MG/seed/new/cipi-cache-maps.conf" "$MG/confd/"; out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && same new && grep -q reload "$MG/calls.log" && pass "the server's maps current, shop's not: shop's are written" || fail "zone only: rc=${rc} ${out}"

setup; touch "$MG/refuse-after"; out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && same old && no_reload && grep -q 'put back as they were' <<< "$out" && pass "nginx refuses them: both files put back, no reload, exit 0" || fail "refused: rc=${rc} ${out}"
setup; touch "$MG/refuse"; out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && same old && no_reload && grep -q 'nginx -t fails before' <<< "$out" && pass "nginx already failing: nothing written, exit 0" || fail "broken before: rc=${rc} ${out}"
setup; touch "$MG/no-write"; out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && same old && no_reload && grep -q 'everything left as it was' <<< "$out" && pass "the second file cannot be written: the first goes back too, exit 0" || fail "unwritable: rc=${rc} ${out}"

setup; rm "$MG/confd/cipi-cache-maps.conf"; out=$(migrate); rc=$?
[[ $rc -eq 0 && ! -e "$MG/confd/cipi-cache-maps.conf" && ! -s "$MG/calls.log" ]] && grep -q 'no maps on this server' <<< "$out" && pass "no maps (no app had its cache on): none written" || fail "no maps: rc=${rc} ${out}"
setup; mv "$MG/confd/cipi-cache-maps.conf" "$MG/elsewhere"; ln -s "$MG/elsewhere" "$MG/confd/cipi-cache-maps.conf"; out=$(migrate); rc=$?
[[ $rc -eq 0 && -L "$MG/confd/cipi-cache-maps.conf" && ! -s "$MG/calls.log" ]] && cmp -s "$MG/elsewhere" "$MG/seed/old/cipi-cache-maps.conf" && pass "maps that are a link: not followed, not touched" || fail "link: rc=${rc} ${out}"
setup; mv "$MG/confd/cipi-cache-shop.conf" "$MG/elsewhere"; ln -s "$MG/elsewhere" "$MG/confd/cipi-cache-shop.conf"; out=$(migrate); rc=$?
[[ $rc -eq 0 && -L "$MG/confd/cipi-cache-shop.conf" ]] && cmp -s "$MG/elsewhere" "$MG/seed/old/cipi-cache-shop.conf" && cmp -s "$MG/confd/cipi-cache-maps.conf" "$MG/seed/new/cipi-cache-maps.conf" && pass "a zone that is a link: left alone, the server's maps are written" || fail "zone link: rc=${rc} ${out}"
mkdir -p "$MG/nolib"; cp "$LIB/common.sh" "$MG/nolib/"; setup; out=$(CIPI_LIB_T="$MG/nolib" migrate); rc=$?
[[ $rc -eq 0 ]] && same old && grep -q 'could not be read' <<< "$out" && pass "no cache.sh to read: nothing touched, exit 0" || fail "no cache.sh: rc=${rc} ${out}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
