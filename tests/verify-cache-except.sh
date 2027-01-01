#!/bin/bash
# cipi-cache-clear --except=: a purge that leaves some pages where they are.
#  - the main site of a WordPress network in sub-folders: https://example.com/*
#    without the other sites, https://example.com/shop/*;
#  - an exception wins over whatever the line names, its links with tracking
#    parameters too; without a page, every page but the exceptions;
#  - each is checked as a page is: one that is not a page of the app refuses
#    the whole line, and nothing is purged;
#  - it counts among the 500 pages of a call; hundreds of them stay quick;
#  - on disk and in memory, PHP-FPM and Octane: the files are the same;
#  - warming asks for what went, never for an exception;
#  - an address with encoded letters, written in either case;
#  - --status says purge_except, so that a caller can tell beforehand.
# The helper is run for real, on folders of this test (see verify-5.20.1.sh).
# Run from repo root: bash tests/verify-cache-except.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi-cache-clear --except ==="

# ── a server in a folder ─────────────────────────────────────
S="${TMP:?}/srv"; mkdir -p "$S"/{lib,cfg,log,confd,root,sites,units}
cat > "$S/cfg/apps.json" <<'JSON'
{"network":{"domain":"example.com","aliases":["www.example.com","mapped.org","*.wild.test"],"custom":"true","php":"8.3",
            "page_cache":{"enabled":true}},
 "octane":{"domain":"octane.test","php":"8.3","runtime":"octane","page_cache":{"enabled":true,"storage":"memory"}},
 "other":{"domain":"other.test","custom":"true","php":"8.3","page_cache":{"enabled":true}},
 "off":{"domain":"off.test","custom":"true","php":"8.3","page_cache":{"enabled":false}}}
JSON
cp "${ROOT}/version.md" "$S/cfg/version"
printf 'user %s;\n' "$(id -un)" > "$S/nginx.conf"
printf 'MemTotal:        8123456 kB\nSwapTotal:             0 kB\n' > "$S/meminfo"
sed -e "s|\"/etc/nginx/conf.d\"|\"$S/confd\"|" -e "s|\"/var/cache/nginx/cipi\"|\"$S/root\"|" -e "s|\"/etc/nginx/nginx.conf\"|\"$S/nginx.conf\"|" \
    -e "s|\"/etc/nginx/sites-available\"|\"$S/sites\"|" -e "s|\"/etc/systemd/system\"|\"$S/units\"|" -e "s|\"/proc/meminfo\"|\"$S/meminfo\"|" \
    "${LIB}/cache.sh" > "$S/lib/cache.sh"
# What a purge asks the warmer for; each reading of the vault leaves a line.
printf 'cache_warm_after_purge() { shift; printf "%%s\\n" "$@" > "%s/warm"; }\n' "$S" >> "$S/lib/cache.sh"
printf 'vault_read() { echo x >> "%s/vault"; cat "${CIPI_CONFIG}/$1"; }\n' "$S" > "$S/lib/vault.sh"
sed -e "s|\"/opt/cipi/lib\"|\"$S/lib\"|" -e "s|\"/etc/cipi\"|\"$S/cfg\"|" -e "s|\"/var/log/cipi\"|\"$S/log\"|" \
    -e 's|\[\[ "$(id -u)" -ne 0 \]\]|[[ -n "" ]]|' "${LIB}/cipi-cache-clear.sh" > "$S/cipi-cache-clear"
grep -q "\"$S/lib\"" "$S/cipi-cache-clear" && grep -q "\"$S/root\"" "$S/lib/cache.sh" \
    && pass "the harness: the helper and cache.sh read this test's folders" || fail "harness: the default paths were not replaced"
H() { local app="$1"; shift; out=$(SUDO_USER="$app" bash "$S/cipi-cache-clear" "$app" "$@" 2>"$S/err"); rc=$?; err=$(cat "$S/err"); }
page() { printf 'h\nKEY: %s\n\nKEY: httpsGETexample.com/shop/ in a body' "$3" > "$S/root/$1/$2"; }
seed() {
    rm -rf "${S:?}/root"; mkdir -p "$S/root/network/a" "$S/root/octane" "$S/root/other"
    page network a/home     'httpsGETexample.com/'
    page network a/about    'httpsGETexample.com/about/'
    page network a/post     'httpsGETexample.com/blog/hello/'
    page network a/shopping 'httpsGETexample.com/shopping/'
    page network a/bare     'httpsGETexample.com/shop'
    page network shop       'httpsGETexample.com/shop/'
    page network shop-http  'httpGETexample.com/shop/'
    page network shop-head  'httpsHEADexample.com/shop/cart-info/'
    page network shop-utm   'httpsGETexample.com/shop/?cipi-tracking'
    page network shop-www   'httpsGETwww.example.com/shop/x/'
    page network news       'httpsGETexample.com/news/'
    page network mapped     'httpsGETmapped.org/shop/'
    page octane home        'httpsGEToctane.test/'
    page octane docs        'httpsGEToctane.test/docs/x'
    page other home         'httpsGETother.test/shop/'
}
left() { (cd "$S/root/$1" && find . -type f) | sed 's|^\./||' | LC_ALL=C sort | paste -sd' ' -; }
ALL="a/about a/bare a/home a/post a/shopping mapped news shop shop-head shop-http shop-utm shop-www"
seed; [[ "$(left network)" == "$ALL" ]] || fail "seed: $(left network)"

echo "--- the main site of a network in sub-folders"
H network 'https://example.com/*'
[[ $rc -eq 0 && "$(left network)" == "mapped shop-www" && "$out" == "Page cache of 'network': 10 file(s) purged for 1 page(s)" ]] \
    && pass "without exceptions: as before — the other sites' pages go along, and the answer's words are the same" || fail "plain prefix: ${rc} ${out} ${err} left: $(left network)"
seed; H network 'https://example.com/*' '--except=https://example.com/shop/*' '--except=https://example.com/news/*'
[[ $rc -eq 0 && "$(left network)" == "mapped news shop shop-head shop-http shop-utm shop-www" && "$out" == "Page cache of 'network': 5 file(s) purged for 1 page(s), 2 exception(s) kept" ]] \
    && pass "its pages go, /blog/ and /shopping/ too; /shop/ and /news/ stay — http, HEAD and tracking links as well" || fail "except: ${rc} ${out} ${err} left: $(left network)"
[[ "$(left other)" == home ]] && pass "another app's pages: not touched" || fail "other app: $(left other)"
grep -q "PAGE CACHE PURGED: network (5) https://example.com/\* but 2 exception(s) by network$" "$S/log/cipi.log" && pass "cipi.log says the pages, and that there were exceptions" || fail "log: $(cat "$S/log/cipi.log")"
[[ "$(cat "$S/warm")" == 'https://example.com/*' ]] && pass "warming is told what was purged, never the exceptions" || fail "warm: $(cat "$S/warm")"
seed; H network '--except=https://example.com/shop/*' 'https://example.com/*' '--except=https://example.com/news/*'
[[ "$(left network)" == "mapped news shop shop-head shop-http shop-utm shop-www" ]] && pass "the order of the line does not matter" || fail "order: $(left network)"

echo "--- what an exception is"
seed; H network '/*' '--except=/shop/*'
[[ "$(left network)" == "mapped shop shop-head shop-http shop-utm shop-www" ]] && pass "a path: on every domain of the app" || fail "path: $(left network)"
seed; H network 'https://example.com/*' '--except=https://example.com/shop/'
[[ "$(left network)" == "mapped shop shop-http shop-utm shop-www" ]] && pass "one page: it stays, with its tracking links; the pages under it go" || fail "exact: $(left network)"
seed; H network 'https://example.com/*' '--except=https://EXAMPLE.com:443/shop/*'
[[ "$(left network)" == "mapped shop shop-head shop-http shop-utm shop-www" ]] && pass "the host in capitals, with a port: as for a page" || fail "host: $(left network)"
seed; H network '/shop/' '/news/' '--except=https://example.com/shop/*'
[[ "$(left network)" == "a/about a/bare a/home a/post a/shopping shop shop-head shop-http shop-utm shop-www" ]] && pass "an exception wins over a page the line names, on its host only" || fail "wins: $(left network)"
seed; H network '--except=/shop/*'
[[ $rc -eq 0 && "$(left network)" == "mapped shop shop-head shop-http shop-utm shop-www" && "$out" == *"6 file(s) purged for 1 page(s), 1 exception(s) kept" && "$(cat "$S/warm")" == '/*' ]] \
    && pass "without a page: every page but the exceptions, and warmed as every page" || fail "only except: ${rc} ${out} ${err} left: $(left network)"
seed; page network dot 'httpsGETexample.com/a.b/x'; page network dash 'httpsGETexample.com/aXb/x'
H network '/a.b/*' '/aXb/*' '--except=/a.b/*'
[[ -f "$S/root/network/dot" && ! -f "$S/root/network/dash" ]] && pass "a dot in an exception is a dot, not any character" || fail "pattern: $(left network)"

echo "--- encoded letters, in either case"
codes() { seed; page network up 'httpsGETexample.com/caff%C3%A8/'; page network low 'httpsGETexample.com/caff%c3%a8/'; }
# One purge takes both copies where the case of the codes is ignored: there an
# exception has to keep both too, or a purge would delete a page it was told to keep.
codes; H network '/caff%c3%a8/'
both=no; [[ ! -e "$S/root/network/up" && ! -e "$S/root/network/low" ]] && both=yes
for t in 'up %C3%A8 capitals' 'low %c3%a8 small'; do
    read -r copy code letters <<< "$t"
    codes; H network 'https://example.com/*' "--except=https://example.com/caff${code}/*"
    [[ $rc -eq 0 && -e "$S/root/network/$copy" && ! -e "$S/root/network/a/about" ]] \
        && { [[ $both == no ]] || [[ -e "$S/root/network/up" && -e "$S/root/network/low" ]]; } \
        && pass "codes in ${letters} letters: the page written so stays; where a purge ignores their case, both copies" \
        || fail "codes ${code} (case ignored: ${both}): ${rc} ${out} ${err} left: $(left network)"
done

echo "--- refused: nothing is purged"
bad=0
for a in '--except=' '--except' '--except=shop' '--except=https://evil.test/*' '--except=https://evil@example.com/' '--except=/a b' "--except=/x'" '--except=/a*b' \
         '--except=/$(id)' '--except=/a?b=1' '--except=/x|/' '--except=/(.*)' $'--except=/x\n/y' $'--except=https://a\n.wild.test/x' '--except=../../etc' '--except=--except=/shop/*' \
         '--Except=/shop/*' '--except:/shop/*' '-except=/shop/*' "--except=/$(printf 'a%.0s' {1..2100})"; do
    seed; H network 'https://example.com/*' "$a"
    [[ $rc -eq 2 && -z "$out" && "$err" == *"not a page of 'network': ${a}"* && "$(left network)" == "$ALL" ]] || { fail "took '${a:0:60}': rc=${rc} ${out} ${err:0:200}"; bad=1; }
    H network "$a"
    [[ $rc -eq 2 && "$(left network)" == "$ALL" ]] || { fail "alone, took '${a:0:60}': rc=${rc} ${out}"; bad=1; }
done
[[ $bad -eq 0 ]] && pass "an empty one, one without =, another host, user@, a pattern, a newline, a query, a path out: refused, next to a page or alone — never a clear of everything"
H network --status '--except=/shop/*'
[[ $rc -eq 2 && "$err" == *"--status goes alone"* && "$(left network)" == "$ALL" ]] && pass "--status goes alone, with an exception too" || fail "status+except: ${rc} ${err}"
out=$(SUDO_USER=other bash "$S/cipi-cache-clear" network '/*' '--except=/shop/*' 2>&1); rc=$?
[[ $rc -eq 2 && "$(left network)" == "$ALL" ]] && pass "another app's user: refused" || fail "other user: ${rc} ${out}"
out=$(SUDO_USER=network CACHE_HOSTS_KNOWN=evil.test bash "$S/cipi-cache-clear" network '/*' '--except=https://evil.test/*' 2>&1); rc=$?
[[ $rc -eq 2 && "$(left network)" == "$ALL" ]] && pass "the hosts are the app's, whatever the caller's environment says" || fail "env hosts: ${rc} ${out}"
H off '/*' '--except=/shop/*'
[[ $rc -eq 0 && "$out" == *"is off — nothing to empty"* ]] && pass "with the cache off: nothing to empty, as before" || fail "off: ${rc} ${out} ${err}"

echo "--- many"
mapfile -t many < <(seq 1 499 | sed 's|^|--except=https://example.com/s|; s|$|/*|')
seed; page network s1 'httpsGETexample.com/s1/'; page network s499 'httpsGETexample.com/s499/x/'; page network s500 'httpsGETexample.com/s500/'
: > "$S/vault"; H network 'https://example.com/*' "${many[@]}"
[[ $rc -eq 0 && "$(left network)" == "mapped s1 s499 shop-www" ]] && pass "499 exceptions and a page: taken, each one kept" || fail "499: ${rc} ${out} ${err} left: $(left network)"
reads=$(wc -l < "$S/vault" | tr -d ' ')
(( reads <= 10 )) && pass "the vault is read a few times, not once for each of them" || fail "vault read ${reads} times"
seed; H network 'https://example.com/*' "${many[@]}" '--except=/news/*'
[[ $rc -eq 2 && "$err" == *"at most 500 pages at once, the exceptions among them"* && "$(left network)" == "$ALL" ]] && pass "one more: refused, nothing purged" || fail "501: ${rc} ${out} ${err}"
H network "${many[@]}" '--except=/news/*'
[[ $rc -eq 2 && "$(left network)" == "$ALL" ]] && pass "500 exceptions and no page: refused too — every page is one more" || fail "500 alone: ${rc} ${out} ${err}"

echo "--- in memory, Octane; the plain clear"
seed; H octane '/*' '--except=/docs/*'
[[ $rc -eq 0 && "$(left octane)" == docs ]] && pass "Octane, in memory: the same" || fail "octane: ${rc} ${out} ${err} left: $(left octane)"
seed; H network
[[ $rc -eq 0 && -z "$(left network)" && "$out" == "Page cache of 'network' emptied — 12 page(s)" ]] && pass "no page and no exception: every page, as before" || fail "clear: ${rc} ${out} ${err}"

echo "--- what a caller is told, and the help"
H network --status
jq -e '.purge_except == true' <<< "$out" >/dev/null 2>&1 && pass "--status: purge_except true" || fail "status: ${out} ${err}"
grep -q -- "--except=/shop/\*" "${ROOT}/cipi" && pass "cipi help cache names it" || fail "help"

echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
