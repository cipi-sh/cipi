#!/bin/bash
# Cipi 5.35.0 — the object cache and a Bedrock or Radicle repository (#645).
#  A custom app (htdocs, no --wordpress) whose repository is Bedrock or
#  Radicle was taken by `cipi cache <app> object on`: Cipi's lines went into
#  web/wp-config.php or public/wp-config.php, which is committed — the next
#  deploy (git reset --hard) removed them, `object status` said to turn it on
#  again, and the next deploy undid that too. And an app made with
#  `--wordpress --docroot=web|public` was refused, rightly, with a hint to
#  read WP_REDIS_* from its .env: values Cipi had no way to give.
#  - a custom app with such a repository is refused as the --wordpress one
#    is, told by what the two keep in Git above the folder nginx serves
#    (bedrock/application.php; config/application.php that applies
#    Roots\WPConfig);
#  - neither message asks for values Cipi does not make;
#  - an app it was turned on for before: `object off` still takes Cipi's
#    lines back and removes its Valkey; `object on` and the status say so;
#    `cipi sync` turns it off on the server it arrives on;
#  - classic WordPress, at the root or in a folder: as before.
# Valkey and systemctl are stand-ins; object-cache.sh, cache.sh, app.sh and
# common.sh are real. Run from repo root: bash tests/verify-object-cache-bedrock.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The object cache: a Bedrock or Radicle repository in a custom app ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
command -v php >/dev/null 2>&1 || { echo "  (php not installed)"; exit 1; }
for f in object-cache.sh cache.sh valkey.sh frameworks.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

CG="${TMP}/cg"
mkdir -p "$CG/bin" "$CG/cfg" "$CG/log" "$CG/vk" "$CG/vkdata" "$CG/home"
printf '%s\n' '#!/bin/bash' "echo \"\$*\" >> '$CG/systemctl.log'" 'exit 0' > "$CG/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'echo box' > "$CG/bin/hostname"
chmod +x "$CG/bin/"*
printf 'MemTotal:       16000000 kB\nSwapTotal:             0 kB\n' > "$CG/meminfo"

# The sites. clas: WordPress at the root of htdocs. pubc: classic WordPress in
# htdocs/public, beside a config/application.php that is another project's.
# bedc, radc: a Bedrock and a Radicle repository in htdocs. bedw: Bedrock made
# with --wordpress. lara: a Laravel app.
WPCONF=$'<?php\ndefine( \'DB_NAME\', \'x\' );\n\n/* That\'s all, stop editing! Happy publishing. */\nrequire_once ABSPATH . \'wp-settings.php\';\n'
BEDCONF=$'<?php\nrequire_once dirname(__DIR__) . \'/vendor/autoload.php\';\nrequire_once dirname(__DIR__) . \'/config/application.php\';\nrequire_once ABSPATH . \'wp-settings.php\';\n'
RADCONF=$'<?php\nrequire_once dirname(__DIR__) . \'/vendor/autoload.php\';\nrequire_once dirname(__DIR__) . \'/bedrock/application.php\';\nrequire_once ABSPATH . \'wp-settings.php\';\n'
APPCONF=$'<?php\nuse Roots\\WPConfig\\Config;\nuse function Env\\env;\nConfig::define(\'WP_ENV\', env(\'WP_ENV\') ?: \'production\');\nConfig::apply();\n'
mkdir -p "$CG/home/clas/htdocs" "$CG/home/pubc/htdocs/public" "$CG/home/pubc/htdocs/config" \
         "$CG/home/bedc/htdocs/web/app" "$CG/home/bedc/htdocs/config" "$CG/home/radc/htdocs/public/content" "$CG/home/radc/htdocs/bedrock" \
         "$CG/home/bedw/current/web" "$CG/home/bedw/shared" "$CG/home/lara/current/public"
printf '%s' "$WPCONF" > "$CG/home/clas/htdocs/wp-config.php"
printf '%s' "$WPCONF" > "$CG/home/pubc/htdocs/public/wp-config.php"
printf '<?php\nreturn ["name" => "another project"];\n' > "$CG/home/pubc/htdocs/config/application.php"
printf '%s' "$BEDCONF" > "$CG/home/bedc/htdocs/web/wp-config.php"
printf '%s' "$APPCONF" > "$CG/home/bedc/htdocs/config/application.php"
printf '%s' "$RADCONF" > "$CG/home/radc/htdocs/public/wp-config.php"
printf '%s' "$APPCONF" > "$CG/home/radc/htdocs/bedrock/application.php"
APPS='{"clas":{"custom":"true","domain":"clas.test"},"pubc":{"custom":"true","docroot":"public","domain":"pubc.test"},
 "bedc":{"custom":"true","docroot":"web","domain":"bedc.test"},"radc":{"custom":"true","docroot":"public","domain":"radc.test"},
 "bedw":{"custom":"true","framework":"wordpress","docroot":"web","domain":"bedw.test"},"lara":{"domain":"lara.test"}}'
printf '%s\n' "$APPS" > "$CG/apps.json"

cat > "$CG/h.sh" <<HARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$CG/cfg" CIPI_LOG="$CG/log" PATH="$CG/bin:\$PATH"
export CACHE_MEMINFO="$CG/meminfo" VALKEY_CONF_DIR="$CG/vk" VALKEY_DATA_DIR="$CG/vkdata"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$CG/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$CG/apps.json"; }
ensure_apps_json_api_access() { :; }
cipi_notify() { echo "NOTIFY [\$3] \$1" >> "$CG/notify.log"; }; log_action() { echo "\$*" >> "$CG/actions.log"; }
source "${LIB}/app.sh"
source "${LIB}/cache.sh"
source "${LIB}/object-cache.sh"
# The app's files as the app's user: here, this user.
app_as() { local app="\$1"; shift; ( cd / && "\$@" ); }
_ocache_home() { echo "$CG/home/\$1"; }
valkey_available() { return 0; }
valkey_instance_create() {
    local app="\$1" port="\${2:-}" pass="\${3:-}" mm="\${4:-}" pol="\${5:-}" profile="\${6:-data}"
    [[ -f "\$(_valkey_conf "\$app")" ]] && return 1
    [[ -n "\$port" ]] || port=\$(( 6401 + \$(ls "$CG/vk" | wc -l) ))
    [[ "\$pass" =~ ^[A-Za-z0-9]{16,128}\$ ]] || pass=\$(generate_password 40)
    _valkey_conf_text "\$app" "\$port" "\$pass" "\$mm" "\$pol" "\$profile" > "\$(_valkey_conf "\$app")"
    echo "create \$app \$port \$profile \$mm" >> "$CG/valkey.log"
    VALKEY_NEW_PORT="\$port"; VALKEY_NEW_PASS="\$pass"
}
valkey_instance_remove() { echo "remove \$1" >> "$CG/valkey.log"; rm -f "\$(_valkey_conf "\$1")"; }
_valkey_wait() { return 0; }
_valkey_cli() { case "\${*:3}" in PING) echo PONG ;; *) echo OK ;; esac; }
HARNESS
CH="source '$CG/h.sh';"
OC() { bash -c "$CH $1" 2>&1; }
oc() { bash -c "$CH ocache_command \"\$@\"" _ "$@" 2>&1; }
ocj() { bash -c "$CH ocache_command \"\$@\"" _ "$@" 2>/dev/null; }

echo "--- which layout"
[[ "$(OC 'for a in clas pubc bedc radc bedw lara; do printf "%s=%s " $a "$(ocache_custom_layout $a)"; done')" == "clas= pubc= bedc=bedrock radc=radicle bedw= lara= " ]] \
    && pass "a custom app: Bedrock by config/application.php that applies Roots\\WPConfig, Radicle by bedrock/application.php; a config/application.php of another project is not one" \
    || fail "custom layout: $(OC 'for a in clas pubc bedc radc bedw lara; do printf "%s=%s " $a "$(ocache_custom_layout $a)"; done')"
[[ "$(OC 'for a in clas pubc bedc radc bedw lara; do printf "%s=%s " $a "$(ocache_layout $a)"; done')" == "clas=classic pubc=classic bedc=bedrock radc=radicle bedw=bedrock lara= " ]] \
    && pass "the layout of either kind of app: classic, bedrock, radicle; none for a Laravel app" || fail "layout: $(OC 'for a in clas pubc bedc radc bedw lara; do printf "%s=%s " $a "$(ocache_layout $a)"; done')"
[[ "$(OC 'for a in clas pubc bedc radc bedw lara; do ocache_supported $a && printf "%s " $a; done; echo')" == "clas pubc " ]] \
    && pass "the object cache: classic WordPress, at the root or in a folder; not Bedrock, not Radicle — whichever way the app was made" || fail "supported: $(OC 'for a in clas pubc bedc radc bedw lara; do ocache_supported $a && printf "%s " $a; done; echo')"

echo "--- object on: refused, nothing touched"
for pair in "bedc:Bedrock:config/application.php:web" "radc:Radicle:bedrock/application.php:public"; do
    IFS=: read -r a label in_git doc <<< "$pair"
    cp "$CG/home/$a/htdocs/$doc/wp-config.php" "$CG/before.$a"; cp "$CG/apps.json" "$CG/apps.before"; : > "$CG/valkey.log"
    rc=0; out=$(oc "$a" on) || rc=$?
    [[ $rc -ne 0 ]] && grep -q "'$a' is a ${label} app: its configuration is in Git (${in_git})" <<< "$out" \
        && pass "${label} in a custom app: refused, with where its configuration is" || fail "$a on rc=${rc}: ${out}"
    cmp -s "$CG/home/$a/htdocs/$doc/wp-config.php" "$CG/before.$a" && cmp -s "$CG/apps.json" "$CG/apps.before" && [[ ! -s "$CG/valkey.log" ]] \
        && pass "… its committed wp-config.php is not written, no Valkey is started, nothing saved" || fail "$a touched: $(cat "$CG/valkey.log")"
    grep -q "Cipi has no object cache for ${label} yet" <<< "$out" && ! grep -q 'Read WP_REDIS_HOST' <<< "$out" && ! grep -q 'turned on for' <<< "$out" \
        && pass "… and it says Cipi has none for it yet — not to read values nobody wrote" || fail "$a hint: ${out}"
done
rc=0; out=$(oc bedw on) || rc=$?
[[ $rc -ne 0 ]] && grep -q "'bedw' is a Bedrock app: its configuration is in Git (config/application.php)" <<< "$out" && grep -q 'Cipi has no object cache for Bedrock yet' <<< "$out" && ! grep -q 'Read WP_REDIS_HOST' <<< "$out" \
    && pass "an app made with --wordpress --docroot=web: refused as before, without the hint to values Cipi cannot give" || fail "bedw rc=${rc}: ${out}"
jq -e '.supported == false and .wordpress == false and .layout == "bedrock" and .enabled == false and .instance == null' <<< "$(ocj bedc --json)" >/dev/null \
    && pass "object --json: supported false, layout bedrock" || fail "json: $(ocj bedc --json | jq -c '{supported, wordpress, layout, enabled, instance}')"
grep -q 'Not for Bedrock or Radicle yet' <<< "$(oc radc)" && ! grep -q 'turned on' <<< "$(oc radc)" && pass "object: says so" || fail "status: $(oc radc)"

echo "--- classic WordPress: as before"
: > "$CG/valkey.log"
rc=0; out=$(oc clas on) || rc=$?
[[ $rc -eq 0 ]] && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/clas/htdocs/wp-config.php" && grep -q '^create clas ' "$CG/valkey.log" && [[ "$(jq -r '.clas.object_cache.enabled' "$CG/apps.json")" == true ]] \
    && pass "at the root of htdocs: its Valkey, its lines in wp-config.php" || fail "clas rc=${rc}: ${out}"
rc=0; out=$(oc pubc on) || rc=$?
[[ $rc -eq 0 ]] && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/pubc/htdocs/public/wp-config.php" && pass "in htdocs/public, beside another project's config/: the same" || fail "pubc rc=${rc}: ${out}"
jq -e '.supported and .wordpress and .layout == "classic" and .enabled and .config.state == "on"' <<< "$(ocj clas --json)" >/dev/null && pass "object --json: supported, layout classic, on" || fail "clas json: $(ocj clas --json | jq -c .)"

echo "--- an app it was turned on for before"
# As 5.34 left a Bedrock repository in htdocs: Cipi's lines in web/wp-config.php, a Valkey, object_cache in apps.json.
cp "$CG/home/bedc/htdocs/web/wp-config.php" "$CG/bedc.orig"
OC 'OC_BLOCK="$(_ocache_block bedc on 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd)"$'"'"'\n'"'"' _ocache_insert "'"$CG/bedc.orig"'" "'"$CG/home/bedc/htdocs/web/wp-config.php"'"; valkey_instance_create bedc 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd 64mb "" cache' >/dev/null
jq '.bedc.object_cache = {enabled: true, memory: "64mb"} | .bedc.valkey_port = 6477' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
grep -q "'WP_REDIS_PORT', 6477" "$CG/home/bedc/htdocs/web/wp-config.php" && [[ -f "$CG/vk/bedc.conf" || -n "$(ls "$CG/vk" | grep bedc)" ]] && pass "made for the test: on, as 5.34 left it" || fail "setup: $(ls "$CG/vk")"
rc=0; out=$(oc bedc on) || rc=$?
[[ $rc -ne 0 ]] && grep -q "turned on for 'bedc' before Cipi refused it: turn it off — sudo cipi cache bedc object off" <<< "$out" && pass "object on: refused, and says to turn it off" || fail "on again rc=${rc}: ${out}"
jq -e '.supported == false and .layout == "bedrock" and .enabled == true and .instance == "running"' <<< "$(ocj bedc --json)" >/dev/null && grep -q 'turn it off: sudo cipi cache bedc object off' <<< "$(oc bedc)" \
    && pass "the status says it is on where Cipi no longer gives it, and how to turn it off" || fail "status: $(oc bedc) / $(ocj bedc --json | jq -c '{supported, layout, enabled, instance}')"
: > "$CG/valkey.log"
rc=0; out=$(oc bedc off) || rc=$?
[[ $rc -eq 0 ]] && cmp -s "$CG/home/bedc/htdocs/web/wp-config.php" "$CG/bedc.orig" && pass "object off: Cipi's lines taken back, wp-config.php as the repository has it" || fail "off rc=${rc}: ${out} / $(diff "$CG/bedc.orig" "$CG/home/bedc/htdocs/web/wp-config.php")"
grep -qx 'remove bedc' "$CG/valkey.log" && [[ "$(jq -c '.bedc | has("object_cache") or has("valkey_port")' "$CG/apps.json")" == false ]] && pass "… its Valkey removed, nothing left in apps.json" || fail "off: $(cat "$CG/valkey.log") $(jq -c .bedc "$CG/apps.json")"
grep -q 'off already' <<< "$(oc bedc off)" && pass "off again: off already" || fail "off again: $(oc bedc off)"

# The same with the drop-in of Redis Object Cache in the content folder: the lines say WP_REDIS_DISABLED.
OC 'OC_BLOCK="$(_ocache_block radc on 6478 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd)"$'"'"'\n'"'"' _ocache_insert "'"$CG/before.radc"'" "'"$CG/home/radc/htdocs/public/wp-config.php"'"; valkey_instance_create radc 6478 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd 64mb "" cache' >/dev/null
jq '.radc.object_cache = {enabled: true, memory: "64mb"} | .radc.valkey_port = 6478' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
printf '<?php\n/* Plugin Name: Redis Object Cache Drop-In */\n' > "$CG/home/radc/htdocs/public/content/object-cache.php"
rc=0; out=$(oc radc off) || rc=$?
[[ $rc -eq 0 ]] && grep -q "define( 'WP_REDIS_DISABLED', true )" "$CG/home/radc/htdocs/public/wp-config.php" && ! grep -q 'WP_REDIS_PORT' "$CG/home/radc/htdocs/public/wp-config.php" \
    && pass "object off with the plugin's drop-in still there (Radicle's content folder): WP_REDIS_DISABLED, so WordPress does not knock at a Valkey that is gone" || fail "radc off rc=${rc}: ${out}"

echo "--- cipi sync: the app arrives on another server"
OC 'OC_BLOCK="$(_ocache_block bedc on 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd)"$'"'"'\n'"'"' _ocache_insert "'"$CG/bedc.orig"'" "'"$CG/home/bedc/htdocs/web/wp-config.php"'"' >/dev/null
jq '.bedc.object_cache = {enabled: true, memory: "64mb"} | .bedc.valkey_port = 6477' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
: > "$CG/valkey.log"
out=$(OC 'ocache_sync_adopt bedc; echo "rc=$?"')
! grep -q '^create bedc' "$CG/valkey.log" && grep -q "define( 'WP_REDIS_DISABLED', true )" "$CG/home/bedc/htdocs/web/wp-config.php" && [[ "$(jq -c '.bedc | has("object_cache")' "$CG/apps.json")" == false ]] \
    && pass "a Bedrock repository that had it on: no Valkey started here, its lines say off, off in apps.json" || fail "adopt: ${out} / $(cat "$CG/valkey.log")"
rm -f "$CG/vk/"*clas* 2>/dev/null; : > "$CG/valkey.log"
OC 'ocache_sync_adopt clas' >/dev/null
grep -q '^create clas ' "$CG/valkey.log" && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/clas/htdocs/wp-config.php" && pass "classic WordPress that had it on: its Valkey is started here, as before" || fail "adopt clas: $(cat "$CG/valkey.log")"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
