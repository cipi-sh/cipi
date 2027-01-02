#!/bin/bash
# An app that changes its own cookies, tracking parameters and paths (#684).
#  - cipi cache <app> app-rules: off until root says so; a sudo rule of its own
#    while it is on, gone with it and with the app; cipi sync brings it;
#  - cipi-cache-rules, as the app's user: the three lists and nothing else, for
#    its own app, with the checks and the maximums of cipi cache; the answer
#    says whether nginx has the rule; back as it was when nginx refuses;
#  - how often: a change reloads nginx for every app; one that changes nothing
#    does not count;
#  - nothing of the caller's environment, no option passed on.
# Run from repo root: bash tests/verify-cache-app-rules.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: rules an app changes itself ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in cache.sh cipi-cache-rules.sh completion.sh sync.sh app.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

# ── a server in a folder ─────────────────────────────────────
G="$TMP/g"; mkdir -p "$G"/{bin,cfg,log,confd,root,sites,custom,sudoers,units,lib,rules}
printf 'user %s;\n' "$(id -un)" > "$G/nginx.conf"; cp "${ROOT}/version.md" "$G/cfg/version"
# nginx refuses a zone that names refused_one.
printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$G/calls.log'" "[[ \"\${1:-}\" == -t ]] && grep -qs refused_one '$G/confd/'*.conf && { echo 'nginx: [emerg] refused' >&2; exit 1; }" 'exit 0' > "$G/bin/nginx"
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$G/calls.log'" > "$G/bin/systemctl"
printf '%s\n' '#!/bin/bash' "[[ -e '$G/visudo-refuses' ]] && exit 1" 'exit 0' > "$G/bin/visudo"
chmod +x "$G/bin/"*
echo '{"shop":{"php":"8.5","domain":"shop.test","custom":"true","page_cache":{"enabled":true,"cookies":["root_one"]}},"blog":{"php":"8.5","domain":"blog.test","custom":"true"},"spa":{"php":"8.5","domain":"spa.test","runtime":"node"}}' > "$G/cfg/apps.json"
cat > "$G/h.sh" <<H
export CIPI_LIB="${LIB}" CIPI_CONFIG="$G/cfg" CIPI_LOG="$G/log" PATH="$G/bin:\$PATH"
export CACHE_CONF_DIR="$G/confd" CACHE_ROOT="$G/root" CACHE_NGINX_CONF="$G/nginx.conf" CACHE_SITES_DIR="$G/sites" CACHE_SUDOERS_DIR="$G/sudoers" CACHE_TRASH_SYNC=1 CACHE_UNIT_DIR="$G/units"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$G/cfg/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$G/cfg/apps.json"; }
ensure_apps_json_api_access() { :; }; _ensure_nginx_octane_map() { :; }; app_log_dir_ensure() { :; }; app_log_links_default() { :; }
cipi_notify() { :; }; log_action() { echo "\$*" >> "$G/actions.log"; }; curl() { return 0; }
source "${LIB}/routes.sh"; source "${LIB}/app.sh"; source "${LIB}/cache.sh"; source "${LIB}/sync.sh"
eval "\$(declare -f _create_nginx_vhost _create_nginx_vhost_http _nginx_vhost_tls | sed 's|/etc/nginx/sites-available/|$G/sites/|g')"
_nginx_custom_dir() { echo "$G/custom"; }
H
cache() { bash -c "source '$G/h.sh'; cache_command \"\$@\"" _ "$@" 2>&1; }
cachej() { bash -c "source '$G/h.sh'; cache_command \"\$@\"" _ "$@" 2>/dev/null; }
# The cipi the helper runs: the real cache_command; it keeps what it was given.
printf '%s\n' '#!/bin/bash' "printf '%s\\n' \"\$*\" >> '$G/cipi.log'; env > '$G/cipi.env'" '[[ "$1" == cache ]] || exit 9; shift' "source '$G/h.sh'" 'cache_command "$@"' > "$G/bin/cipi"; chmod +x "$G/bin/cipi"
printf 'vault_read() { cat "%s/cfg/$1"; }\n' "$G" > "$G/lib/vault.sh"
sed -e "s|\"/etc/nginx/conf.d\"|\"$G/confd\"|" -e "s|\"/var/cache/nginx/cipi\"|\"$G/root\"|" -e "s|\"/etc/nginx/nginx.conf\"|\"$G/nginx.conf\"|" -e "s|\"/etc/nginx/sites-available\"|\"$G/sites\"|" \
    -e "s|\"/etc/systemd/system\"|\"$G/units\"|" -e "s|:-/etc/sudoers.d|:-$G/sudoers|" "${LIB}/cache.sh" > "$G/lib/cache.sh"
sed -e "s|\"/opt/cipi/lib\"|\"$G/lib\"|" -e "s|\"/etc/cipi\"|\"$G/cfg\"|" -e "s|\"/var/log/cipi\"|\"$G/log\"|" -e "s|:-/usr/local/bin/cipi}|:-$G/bin/cipi}|" -e "s|:-/var/lib/cipi/cache-rules|:-$G/rules|" \
    -e 's|\[\[ "$(id -u)" -eq 0 \]\]|[[ -z "" ]]|' "${LIB}/cipi-cache-rules.sh" > "$G/cipi-cache-rules"
R() { local a="$1"; out=$(SUDO_USER="${AS:-$a}" bash "$G/cipi-cache-rules" "$@" 2>"$G/err"); rc=$?; err=$(cat "$G/err"); }
list() { jq -c --arg a "$1" --arg l "$2" '.[$a].page_cache[$l] // []' "$G/cfg/apps.json"; }
reloads() { grep -c 'reload nginx' "$G/calls.log" 2>/dev/null || true; }
for a in shop blog; do bash -c "source '$G/h.sh'; _create_nginx_vhost $a $a.test 8.5" >/dev/null 2>&1; done
SUD="$G/sudoers/cipi-shop-cache-rules"

echo "--- off, until root says so"
jq -e '.app_rules == false' <<< "$(cachej shop --json)" >/dev/null && jq -e '.app_rules == false' <<< "$(bash -c "source '$G/h.sh'; cache_status_own_json shop")" >/dev/null && pass "status, and what the app reads of itself: app_rules false" || fail "status"
R shop cookies add mine; [[ $rc -eq 2 && -z "$out" && "$err" == *"cipi cache shop app-rules on"* && "$(list shop cookies)" == '["root_one"]' ]] && pass "the app is refused, and told what to ask for" || fail "off: ${rc} ${out} ${err}"
touch "$G/visudo-refuses"; o=$(cache shop app-rules on); rc=$?; rm -f "$G/visudo-refuses"; [[ $rc -ne 0 && "$o" == *"nothing changed"* && ! -e "$SUD" && "$(list shop app_rules)" == '[]' ]] && pass "visudo refuses the rule: nothing changed" || fail "visudo: $o"
o=$(cache shop app-rules on); [[ "$o" == *"may change its own cookies, tracking parameters and paths"* && "$(stat -c %a "$SUD")" == 440 && "$(cat "$SUD")" == $'shop ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-rules shop\nshop ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-rules shop *' ]] \
    && pass "app-rules on: a sudo rule for its user, mode 440, for its app only" || fail "on: $o $(cat "$SUD" 2>&1)"
jq -e '. == {app: "shop", app_rules: true}' <<< "$(cachej shop app-rules --json)" >/dev/null && jq -e '.app_rules == true' <<< "$(cachej shop --json)" >/dev/null && pass "--json" || fail "json: $(cachej shop app-rules --json)"
o=$(cache spa app-rules on); [[ "$o" == *"Node app"* && ! -e "$G/sudoers/cipi-spa-cache-rules" ]] && pass "a Node app has no page cache: refused" || fail "node: $o"

echo "--- the app changes its lists"
: > "$G/calls.log"; R shop cookies add wmc_current_currency 'pll_*'
[[ $rc -eq 0 && "$(list shop cookies)" == '["root_one","wmc_current_currency","pll_*"]' ]] && jq -e '.changed and .active and .enabled and .app_rules and .cookies == ["root_one","wmc_current_currency","pll_*"] and .cookies_max == 20' <<< "$out" >/dev/null && [[ "$(wc -l <<< "$out")" -eq 1 ]] \
    && pass "add: kept, and the answer is one line of JSON — changed, active, the list" || fail "add: ${rc} ${out} ${err}"
grep -qF 'wmc_current_currency|pll_[^=;]*' "$G/confd/cipi-cache-shop.conf" && [[ "$(reloads)" -eq 1 ]] && pass "nginx has it, after one reload" || fail "zone: $(reloads) $(grep cookie "$G/confd/cipi-cache-shop.conf")"
R shop params set aff_id ref; [[ $rc -eq 0 && "$(list shop params)" == '["aff_id","ref"]' ]] && pass "set: the tracking parameters" || fail "params: ${rc} ${err}"
R shop exclude add '/cart*' feed; [[ $rc -eq 0 && "$(list shop exclude)" == '["/cart*","/feed"]' ]] && pass "add: the paths, written as cipi cache writes them" || fail "exclude: ${rc} ${err} $(list shop exclude)"
R shop exclude remove /feed; R shop cookies set; [[ $rc -eq 0 && "$(list shop exclude)" == '["/cart*"]' && "$(list shop cookies)" == '[]' ]] && pass "remove one; set with nothing: none" || fail "remove: ${rc} ${err} $(list shop cookies)"
grep -q "PAGE CACHE RULES: shop params aff_id,ref by shop$" "$G/log/cipi.log" && pass "cipi.log says what, and that it was the app" || fail "log: $(cat "$G/log/cipi.log")"
n=$(reloads); R shop params add ref aff_id; [[ $rc -eq 0 && "$(reloads)" -eq "$n" ]] && jq -e '.changed == false' <<< "$out" >/dev/null && pass "what is there already: changed false, nginx not reloaded" || fail "same: ${rc} ${out}"
R shop; [[ $rc -eq 0 && "$(reloads)" -eq "$n" ]] && jq -e '.params == ["aff_id","ref"] and .changed == false' <<< "$out" >/dev/null && pass "without a list: the three of them" || fail "read: ${rc} ${out} ${err}"
cache blog app-rules on >/dev/null; n=$(reloads); R blog cookies add a_cookie; [[ $rc -eq 0 && "$(reloads)" -eq "$n" && "$(list blog cookies)" == '["a_cookie"]' ]] && jq -e '.changed and (.active | not) and (.enabled | not)' <<< "$out" >/dev/null && pass "its cache is off: kept for later, active false" || fail "cache off: ${rc} ${out} ${err}"

echo "--- what it may not"
before=$(cat "$G/cfg/apps.json"); : > "$G/cipi.log"; ok=true
refused() { [[ $rc -eq 2 && -z "$out" && "$err" == "cipi-cache-rules: "* || "$err" == Usage* ]] && [[ "$(cat "$G/cfg/apps.json")" == "$before" ]] || { ok=false; fail "not refused: $* (${rc} ${out} ${err})"; }; }
for c in 'ttl set 1h' 'on' 'off' 'size set 1g' 'app-rules on' 'cookies' 'cookies list' 'cookies drop x' 'cookies add' 'params remove' 'storage set memory'; do
    # shellcheck disable=SC2086
    R shop $c; refused "$c"
done
for v in '*' 'a b' 'a;b' 'a=b' 'a"b' $'a\nb' '--all' '--json' 'x}' '$x' ''; do R shop cookies add "$v"; refused "cookie '$v'"; done
for v in 'a b' '9x' 'a[]' '--all' 'utm|x'; do R shop params set "$v"; refused "param '$v'"; done
for v in '*' '/*' '/a b' '/a"b' '/a;b' '/../x y' "$(printf '/%0200d' 0)"; do R shop exclude set "$v"; refused "path '$v'"; done
for v in s p S add-to-cart paged filter_color lang wc-ajax; do R shop params add "$v"; refused "param '$v'"; done
# shellcheck disable=SC2046
R shop cookies set $(seq -f 'c%.0f' 21); refused "21 cookies"
# shellcheck disable=SC2046
R shop params add $(seq -f 'p%.0f' 19); refused "19 parameters next to 2"
[[ "$ok" == true && ! -s "$G/cipi.log" ]] && pass "another setting, another word, a name that is not one, one WordPress reads (s, add-to-cart), too many: refused before cipi is asked" || fail "cipi was asked: $(cat "$G/cipi.log")"
AS=blog R shop cookies add x; [[ $rc -eq 2 && "$err" == *"only 'shop' (or root)"* ]] && pass "another app's user: refused" || fail "other: ${rc} ${err}"
CIPI_BIN=/bin/false CIPI_LIB=/nowhere CACHE_RULES_MAX=99999 CIPI_CONFIG=/nowhere BASH_ENV_X=evil R shop cookies add envtest; [[ $rc -eq 0 ]] && ! grep -q 'BASH_ENV_X\|SUDO_USER' "$G/cipi.env" && grep -q '^HOME=/root$' "$G/cipi.env" && pass "nothing of the caller's environment is read, or handed on" || fail "env: ${rc} ${err}"

echo "--- nginx refuses"
: > "$G/rules/shop"; before=$(list shop cookies); R shop cookies add refused_one; [[ $rc -eq 1 && -z "$out" && "$err" == *"nginx refused"* && "$(list shop cookies)" == "$before" ]] && ! grep -q refused_one "$G/confd/cipi-cache-shop.conf" && pass "everything back as it was, and the caller knows" || fail "refused: ${rc} ${out} ${err} $(list shop cookies)"

echo "--- how often"
: > "$G/rules/shop"; n=$(reloads); for i in 1 2 3 4 5 6 7 8 9 10; do R shop cookies set "n$i"; [[ $rc -eq 0 ]] || fail "change ${i}: ${err}"; done
R shop cookies set n11; [[ $rc -eq 3 && -z "$out" && "$err" == *"10 changes in 10 minutes"*"Again in "*" seconds" && "$(list shop cookies)" == '["n10"]' && $(( $(reloads) - n )) -eq 10 ]] && pass "ten in ten minutes; then for how long to wait, and no reload" || fail "limit: ${rc} ${err} $(reloads)"
R shop cookies set n10; [[ $rc -eq 0 ]] && R shop && [[ $rc -eq 0 ]] && pass "… reading, and what changes nothing, still answer" || fail "limit read: ${rc} ${err}"
R blog cookies add b2; [[ $rc -eq 0 ]] && pass "… another app is not held back" || fail "other app: ${rc} ${err}"
awk '{ print $1 - 601 }' "$G/rules/shop" > "$G/old" && cp "$G/old" "$G/rules/shop"; R shop cookies set n12; [[ $rc -eq 0 && "$(wc -l < "$G/rules/shop")" -eq 1 ]] && pass "… and ten minutes later it may again" || fail "later: ${rc} ${err}"

echo "--- off"
o=$(cache shop app-rules off); R shop cookies add z; [[ "$o" == *"does not change its cache rules any more"* && ! -e "$SUD" && $rc -eq 2 && "$(list shop cookies)" == '["n12"]' ]] && pass "the sudo rule goes, the lists stay" || fail "off: ${o} ${rc}"
jq '.shop.page_cache.app_rules = true' "$G/cfg/apps.json" > "$G/a" && cp "$G/a" "$G/cfg/apps.json"; jq -e '.app_rules == false' <<< "$(cachej shop --json)" >/dev/null; x=$?
bash -c "source '$G/h.sh'; _sync_cache_app_rules shop" >/dev/null 2>&1; [[ $x -eq 0 && -f "$SUD" ]] && jq -e '.app_rules == true' <<< "$(cachej shop --json)" >/dev/null && pass "an app that cipi sync brings with it on: the sudo rule is written here" || fail "sync: $x"
grep -q 'cipi-${app}-cache-rules' "${LIB}/app.sh" && grep -q 'cipi-${u}-cache-rules' "${LIB}/common.sh" && pass "the app is deleted: its sudo rule goes with it" || fail "delete"
grep -q 'cp cipi-install/lib/cipi-cache-rules.sh /usr/local/bin/cipi-cache-rules' "${ROOT}/setup.sh" && grep -q '/usr/local/bin/cipi-cache-rules /opt/cipi' "${ROOT}/setup.sh" && grep -q 'chown root:root /usr/local/bin/cipi-cache-rules && chmod 755' "${LIB}/self-update.sh" && pass "installed on a new server and on update, root's" || fail "install"

echo "--- a server that updates"
# The self-update that runs is the old release's: it does not know the new command.
M=$(sed -n '/^_cache_rules_command() {/,/^}/p' "${LIB}/migrations/6.4.0.sh"); mkdir -p "$G/ubin"
mig() { CIPI_LIB="$LIB" CIPI_BIN_DIR="$G/ubin" bash -c "set -uo pipefail; ${M}; _cache_rules_command"; }
o=$(umask 000; mig); [[ "$o" == *"cipi-cache-rules is installed"* && "$(stat -c %a "$G/ubin/cipi-cache-rules")" == 755 ]] && cmp -s "$LIB/cipi-cache-rules.sh" "$G/ubin/cipi-cache-rules" && pass "the migration installs cipi-cache-rules, 755 whatever the umask" || fail "migration: $o"
[[ -z "$(mig)" ]] && pass "… run again, nothing" || fail "migration twice"
grep -q '^( _cache_rules_command ) || true$' "${LIB}/migrations/6.4.0.sh" && ! grep -q 'migrations/6.4.0.sh' "${LIB}/migrations/6.4.0.sh" && pass "… it runs, and names no file the server does not have" || fail "migration call"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
