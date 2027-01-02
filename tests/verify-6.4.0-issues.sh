#!/bin/bash
# Small faults reported on 6.3, fixed in 6.4.0.
#  #681  cipi auth create on a WordPress or a Symfony app: auth.json is linked
#        into the releases; cipi sync brings it; migration 6.4.0
#  #682  cipi yml on a custom app released by its own Deployer (htdocs/current)
#  #683  cipi app env on an app whose pages are cached
# Run from repo root: bash tests/verify-6.4.0-issues.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 6.4.0: reported faults ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
B="$TMP/bin"; H="$TMP/home"; C="$TMP/cfg"; LIB="$TMP/lib"; mkdir -p "$B" "$H" "$C" "$TMP/log"
cp -R "${ROOT}/lib" "$LIB"
grep -rlE '/home/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/home/#\1${H}/#g"
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done; exec "$@"' > "$B/sudo"
for c in chown systemctl; do printf '#!/bin/bash\nexit 0\n' > "$B/$c"; done
# The editor: it changes nothing.
printf '#!/bin/bash\nexit 0\n' > "$B/editor"; chmod +x "$B"/*
export CIPI_LIB="$LIB" CIPI_CONFIG="$C" CIPI_LOG="$TMP/log" EDITOR="$B/editor"
RUNC=$(cat <<'EOS'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""; CIPI_VERSION=6.4.0
source "$CIPI_LIB/common.sh"; source "$CIPI_LIB/app.sh"; source "$CIPI_LIB/frameworks.sh"; source "$CIPI_LIB/yml.sh"; source "$CIPI_LIB/sync.sh"
ensure_apps_json_api_access() { :; }; log_action() { :; }; cipi_notify() { :; }; confirm() { return 0; }; _app_env_db_mark() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }; vault_write() { cat > "${CIPI_CONFIG}/w" && mv "${CIPI_CONFIG}/w" "${CIPI_CONFIG}/$1"; }
EOS
)
G() { PATH="$B:$PATH" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
cat > "$C/apps.json" <<'JSON'
{"wpc":{"domain":"wpc.test","custom":"true","framework":"wordpress","docroot":"","php":"8.4","page_cache":{"enabled":true}},
 "bed":{"domain":"bed.test","custom":"true","framework":"wordpress","docroot":"web","php":"8.4"},
 "rad":{"domain":"rad.test","custom":"true","framework":"wordpress","docroot":"public","php":"8.4","page_cache":{"enabled":true}},
 "sym":{"domain":"sym.test","custom":"true","framework":"symfony","docroot":"public","php":"8.4"},
 "lara":{"domain":"lara.test","php":"8.4","page_cache":{"enabled":false}},
 "cust":{"domain":"cust.test","custom":"true","docroot":"","php":"8.4"},
 "own":{"domain":"own.test","custom":"true","docroot":"current/public","php":"8.4"}}
JSON
for a in wpc bed rad sym lara cust own; do mkdir -p "$H/$a/.deployer" "$H/$a/shared"; done
shared() { grep -m1 "shared_files'" "$H/$1/.deployer/deploy.php"; }
recipe() { G '_create_deployer_config_for_app "$1" 8.4 "git@github.com:acme/$1.git" main' "$1" >/dev/null; }
no_auth() { rm -f "${H:?}/${1:?}/shared/auth.json"; }

echo "--- #681: auth.json"
for a in wpc bed rad sym lara; do recipe $a || true; [[ -s "$H/$a/.deployer/deploy.php" ]] || fail "recipe of $a"; done
[[ "$(shared wpc)|$(shared bed)|$(shared rad)|$(shared sym)" == "set('shared_files', ['wp-config.php']);|set('shared_files', ['.env']);|set('shared_files', ['.env']);|set('shared_files', []);" ]] \
    && pass "the recipes without auth.json: as they were" || fail "recipes: $(shared wpc) $(shared bed) $(shared rad) $(shared sym)"
l0=$(shared lara)
ok=true
for a in wpc:"['wp-config.php', 'auth.json']" bed:"['.env', 'auth.json']" rad:"['.env', 'auth.json']" sym:"['auth.json']" lara:"['.env', 'auth.json']"; do
    w="${a#*:}"; a="${a%%:*}"; o=$(G 'auth_create "$1"' $a)
    [[ "$(shared $a)" == *"('shared_files', ${w});" && "$o" == *"auth.json is linked into each release"* && -f "$H/$a/shared/auth.json" ]] || { ok=false; fail "create $a: $(shared $a) $o"; }
    before=$(cat "$H/$a/.deployer/deploy.php"); G 'auth_create "$1" --force' $a >/dev/null; [[ "$(cat "$H/$a/.deployer/deploy.php")" == "$before" ]] || { ok=false; fail "create twice $a"; }
    recipe $a; [[ "$(shared $a)" == *"${w});" ]] || { ok=false; fail "recipe written again, $a: $(shared $a)"; }
done
[[ "$ok" == true ]] && pass "create: linked on WordPress, Bedrock, Radicle, Symfony and Laravel; once; and still there when the recipe is written again"
if command -v php >/dev/null 2>&1; then for a in wpc bed rad sym lara; do php -n -l "$H/$a/.deployer/deploy.php" >/dev/null 2>&1 || fail "php -l: $a"; done; pass "the recipes: php -l"; fi
for a in wpc bed rad sym lara; do G 'auth_delete "$1" --yes' $a >/dev/null; done
[[ "$(shared wpc)|$(shared bed)|$(shared sym)|$(shared lara)" == "set('shared_files', ['wp-config.php']);|set('shared_files', ['.env']);|set('shared_files', []);|${l0}" && ! -e "$H/sym/shared/auth.json" ]] && pass "delete: the list is as it was" || fail "delete: $(shared wpc) $(shared bed) $(shared sym) $(shared lara)"
o=$(G 'auth_create cust'); [[ "$o" == *"no releases for Cipi to link auth.json into"*"composer/auth.json"* && "$o" != *"is linked into each release"* ]] && pass "a custom app: said that it is not linked, and where Composer reads it" || fail "custom: $o"
echo "<?php set('shared_files', \$mine);" > "$H/wpc/.deployer/deploy.php"; o=$(G 'auth_create wpc --force'); [[ "$o" == *"auth.json is not linked"*"Add 'auth.json'"* && "$(shared wpc)" == "<?php set('shared_files', \$mine);" ]] && pass "a recipe that is not Cipi's: left as it is, and said" || fail "own recipe: $o"

mkdir -p "$TMP/ad" "$TMP/sd/config"; echo '{"http-basic":{"repo.example.com":{"username":"u","password":"p"}}}' > "$TMP/ad/auth.json"; no_auth bed; echo 'A=1' > "$H/bed/shared/.env"; cp "$C/apps.json" "$TMP/sd/config/"
o=$(G '_create_nginx_vhost() { :; }; reload_nginx() { :; }; _sync_import_extra_shared() { :; }; _sync_yml_auto_sudoers() { :; }; yml_auto_sudoers_sync() { :; }; crontab() { cat >/dev/null; }; reload_php_fpm() { :; }; _create_fpm_pool() { :; }; _sync_typed_overlay bed "$1" "$2" wordpress false' "$TMP/ad" "$TMP/sd") || true
cmp -s "$TMP/ad/auth.json" "$H/bed/shared/auth.json" && [[ "$(stat -c %a "$H/bed/shared/auth.json")" == 640 ]] && pass "cipi sync import: the auth.json of a WordPress app comes too" || fail "sync: $o"

M=$(sed -n '/^_auth_json() {/,/^}/p' "${LIB}/migrations/6.4.0.sh")
mig() { G "export CIPI_HOME_ROOT='$H'; $M
source() { :; }; _auth_json"; }
for a in wpc bed rad sym lara; do no_auth $a; recipe $a; done
cp "$TMP/ad/auth.json" "$H/wpc/shared/auth.json"; printf '{\n    "users": [\n    ]\n}\n' > "$H/bed/shared/auth.json"; cp "$TMP/ad/auth.json" "$H/sym/shared/auth.json"; mkdir -p "$H/sym/current"; echo '{}' > "$H/sym/current/auth.json"
o=$(mig)
[[ "$(shared wpc)" == *"['wp-config.php', 'auth.json']"* && "$o" == *"wpc: ~/shared/auth.json is linked into the next releases"* ]] && pass "migration: credentials that were never linked are" || fail "migration: $o"
[[ "$(shared bed)" != *auth.json* ]] && pass "… an auth.json nobody filled in is not" || fail "empty: $(shared bed)"
[[ "$(shared sym)" != *auth.json* && "$o" == *"sym: its repository has an auth.json"* ]] && pass "… nor one where the repository has its own, which the deploys use: said" || fail "repository's: $(shared sym) $o"
b=$(cat "$H/wpc/.deployer/deploy.php"); o=$(mig); [[ "$(cat "$H/wpc/.deployer/deploy.php")" == "$b" && "$o" != *"wpc:"* ]] && pass "… again: nothing" || fail "twice: $o"

echo "--- #682: cipi.yml in htdocs/current"
find_() { G '_yml_find_file "$1" || echo none' "$1"; }
REL="$H/own/htdocs/releases/2"; mkdir -p "$REL"; echo 'version: 1' > "$REL/cipi.yml"; ln -s releases/2 "$H/own/htdocs/current"
[[ "$(find_ own)" == "$H/own/htdocs/current/cipi.yml" ]] && pass "a custom app with a Deployer of its own: the live release's cipi.yml is found" || fail "find: $(find_ own)"
[[ "$(G '_yml_post_deploy_workdir own')" == "$H/own/htdocs/current" ]] && pass "… and its steps run in that release" || fail "workdir: $(G '_yml_post_deploy_workdir own')"
echo 'version: 1' > "$H/own/htdocs/cipi.yml"; [[ "$(find_ own)" == "$H/own/htdocs/cipi.yml" && "$(G '_yml_post_deploy_workdir own')" == "$H/own/htdocs" ]] && pass "one in htdocs/ itself wins, as before" || fail "order: $(find_ own)"
mkdir -p "$H/cust/htdocs/current"; echo 'version: 1' > "$H/cust/htdocs/current/cipi.yml"; [[ "$(find_ cust)" == none ]] && pass "a folder called current that is no link: not looked at" || fail "folder: $(find_ cust)"
mv "$H/own/htdocs/cipi.yml" "$TMP/1.yml"; mv "$REL/cipi.yml" "$TMP/2.yml"; o=$(G 'yml_command validate own' || true); [[ "$o" == *"htdocs, htdocs/current and shared"* ]] && pass "not found: where it was looked for, that folder too" || fail "looked: $o"

echo "--- #683: cipi app env and the page cache"
for a in wpc bed rad lara; do echo 'A=1' > "$H/$a/shared/.env"; chmod 640 "$H/$a/shared/.env"; done
o=$(G 'app_env rad --set=A=2'); [[ "$o" == *".env updated"*"cipi cache rad clear"*"cipi app run rad wp acorn config:cache"* ]] && pass "Radicle with its page cache on: how to empty it, and Acorn's configuration" || fail "rad: $o"
o=$(G 'app_env wpc --set=A=2'); [[ "$o" == *"cipi cache wpc clear"* && "$o" != *acorn* ]] && pass "classic WordPress: the page cache" || fail "wpc: $o"
o=$(G 'app_env bed --set=A=2'); o2=$(G 'app_env lara --set=A=2'); [[ "$o$o2" == *".env updated"* && "$o$o2" != *"cipi cache"* && "$o$o2" != *acorn* ]] && pass "no page cache: nothing more is said" || fail "bed, lara: $o $o2"
o=$(G 'app_env rad --set=A=3 --json'); jq -e . <<< "$o" >/dev/null 2>&1 && pass "--json: JSON and nothing else" || fail "json: $o"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
