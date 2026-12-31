#!/bin/bash
# Cipi 6.0.0 — the object cache of a Bedrock or Radicle app, through its .env (#645).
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

echo "--- Bedrock and Radicle: the .env, never wp-config.php"
[[ "$(OC 'for a in clas pubc bedc radc bedw lara; do ocache_dotenv $a && printf "%s " $a; done; echo')" == "bedc radc bedw " ]] && pass "the apps whose object cache goes through their .env: Bedrock and Radicle, whichever way the app was made" || fail "dotenv"
printf 'WP_ENV=production\nDB_NAME=x\n' > "$CG/home/bedc/htdocs/.env"; printf 'WP_ENV=production' > "$CG/home/radc/htdocs/.env"
printf 'WP_ENV=production\nWP_REDIS_HOST=10.0.0.5\n' > "$CG/home/bedw/shared/.env"; mkdir -p "$CG/home/bedw/current/config"; printf '%s' "$APPCONF" > "$CG/home/bedw/current/config/application.php"
cp "$CG/home/bedc/htdocs/.env" "$CG/env.bedc"; : > "$CG/valkey.log"
rc=0; out=$(oc bedw on) || rc=$?
[[ $rc -ne 0 ]] && grep -q "shared/.env sets WP_REDIS_HOST itself" <<< "$out" && [[ ! -s "$CG/valkey.log" ]] && pass "a WP_REDIS_HOST of the project's own in the .env: refused with its name, no Valkey started" || fail "conflict rc=${rc}: ${out}"
printf 'WP_ENV=production\n' > "$CG/home/bedw/shared/.env"
for pair in "bedc:Bedrock:config/application.php:htdocs/.env:htdocs/web/wp-config.php" "radc:Radicle:bedrock/application.php:htdocs/.env:htdocs/public/wp-config.php" "bedw:Bedrock:config/application.php:shared/.env:"; do
    IFS=: read -r a label in_git envf wpc <<< "$pair"
    [[ -n "$wpc" ]] && cp "$CG/home/$a/$wpc" "$CG/before.$a"
    : > "$CG/valkey.log"; rc=0; out=$(oc "$a" on) || rc=$?
    E="$CG/home/$a/$envf"
    [[ $rc -eq 0 ]] && grep -qx "WP_REDIS_HOST='127.0.0.1'" "$E" && grep -qE '^WP_REDIS_PORT=[0-9]+$' "$E" && grep -qE "^WP_REDIS_PASSWORD='[A-Za-z0-9]{40}'\$" "$E" && grep -q '^# BEGIN Cipi object cache — managed by `sudo cipi cache '"$a"' object`' "$E" && grep -qx '# END Cipi object cache' "$E" \
        && grep -q "^create $a .* cache 64mb" "$CG/valkey.log" && [[ "$(jq -r ".$a.object_cache.enabled" "$CG/apps.json")" == true ]] \
        && pass "${label} (${envf}): object on starts its Valkey and writes host, port and password between two lines of its .env" || fail "$a on rc=${rc}: ${out} / $(cat "$E")"
    if [[ -n "$wpc" ]]; then cmp -s "$CG/home/$a/$wpc" "$CG/before.$a" && pass "… its committed wp-config.php is not touched" || fail "$a wp-config touched"; fi
    grep -q "Once, in the repository.* — in ${in_git}" <<< "$out" && grep -q "Config::define('WP_REDIS_HOST', env('WP_REDIS_HOST'));" <<< "$out" && grep -q "Config::define('WP_REDIS_DISABLED', env('WP_REDIS_DISABLED') ?? false);" <<< "$out" \
        && pass "… and it prints the lines to add once to ${in_git}" || fail "$a howto: ${out}"
done
grep -qx 'WP_ENV=production' "$CG/home/radc/htdocs/.env" && [[ "$(sed -n 2p "$CG/home/radc/htdocs/.env")" == "# BEGIN Cipi object cache"* ]] && pass "a .env without a last newline: its last line is left whole, Cipi's start on their own" || fail "newline: $(head -3 "$CG/home/radc/htdocs/.env")"
! grep -rq "$(grep -o "WP_REDIS_PASSWORD='[A-Za-z0-9]*'" "$CG/home/bedc/htdocs/.env" | cut -d"'" -f2)" "$CG/actions.log" "$CG/notify.log" 2>/dev/null && pass "the password is in the .env and nowhere else: not in the log, not in the notification" || fail "password leaked"
j=$(ocj bedc --json); jq -e '.supported and .wordpress and .layout == "bedrock" and .enabled and .instance == "running" and .config.target == ".env" and .config.state == "on" and .config.wired == false and .ready == false and (.config.path | endswith("/htdocs/.env")) and (.config.project_file | endswith("/config/application.php"))' <<< "$j" >/dev/null \
    && grep -q 'The project: does not read them yet' <<< "$(oc bedc)" && pass "object --json and the status: on, written in the .env, not read by the project yet — so not ready" || fail "json: $(jq -c '{supported, wordpress, layout, enabled, instance, config, ready}' <<< "$j")"
printf "Config::define('WP_REDIS_HOST', env('WP_REDIS_HOST'));\n" >> "$CG/home/bedc/htdocs/config/application.php"
jq -e '.config.wired == true' <<< "$(ocj bedc --json)" >/dev/null && grep -q 'The project: reads them' <<< "$(oc bedc)" && pass "once the repository has the lines: the project reads them" || fail "wired: $(oc bedc)"
grep -q 'on already' <<< "$(oc bedc on)" && pass "on again: on already" || fail "on again: $(oc bedc on)"
out=$(OC 'valkey_instance_set_maxmemory() { echo "maxmemory $1 $2" >> "'"$CG/valkey.log"'"; }; ocache_command bedc memory 128mb'); grep -q "may take 128mb" <<< "$out" && grep -qx 'maxmemory bedc 128mb' "$CG/valkey.log" && pass "object memory works for it too" || fail "memory: $out"
mv "$CG/home/radc/htdocs/.env" "$CG/radc.env"; oc radc off >/dev/null 2>&1; rc=0; out=$(oc radc on) || rc=$?; mv "$CG/radc.env" "$CG/home/radc/htdocs/.env"
[[ $rc -ne 0 ]] && grep -q "reads its settings from .*/htdocs/.env: that file is not there" <<< "$out" && pass "no .env where the project reads it: refused, and says which file" || fail "no env rc=${rc}: ${out}"
: > "$CG/valkey.log"; rc=0; out=$(oc bedc off) || rc=$?
[[ $rc -eq 0 ]] && cmp -s "$CG/home/bedc/htdocs/.env" "$CG/env.bedc" && grep -qx 'remove bedc' "$CG/valkey.log" && [[ "$(jq -c '.bedc | has("object_cache") or has("valkey_port")' "$CG/apps.json")" == false ]] \
    && pass "object off: the .env is byte for byte what it was, its Valkey removed, nothing left in apps.json" || fail "off rc=${rc}: ${out} / $(diff "$CG/env.bedc" "$CG/home/bedc/htdocs/.env")"
grep -q 'off already' <<< "$(oc bedc off)" && pass "off again: off already" || fail "off again"
printf 'WP_ENV=production\n' > "$CG/home/radc/htdocs/.env"; oc radc on >/dev/null 2>&1
printf '<?php\n/* Plugin Name: Redis Object Cache Drop-In */\n' > "$CG/home/radc/htdocs/public/content/object-cache.php"
rc=0; out=$(oc radc off) || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'WP_REDIS_DISABLED=true' "$CG/home/radc/htdocs/.env" && ! grep -q 'WP_REDIS_PORT' "$CG/home/radc/htdocs/.env" \
    && pass "object off with the plugin's drop-in still there (Radicle's content folder): the .env says WP_REDIS_DISABLED=true" || fail "radc off rc=${rc}: ${out} / $(cat "$CG/home/radc/htdocs/.env")"
rm -f "$CG/home/radc/htdocs/public/content/object-cache.php"; out=$(oc radc off); grep -q "Cipi's lines removed" <<< "$out" && [[ "$(cat "$CG/home/radc/htdocs/.env")" == "WP_ENV=production" ]] && pass "the drop-in gone since: off takes that line back too" || fail "radc cleanup: $out"

echo "--- the plugin, by the name the project's Composer repository gives it"
WPPKG='{"repositories":[{"name":"wp-packages","type":"composer","url":"https://repo.wp-packages.org"}]}'
WPACK='{"repositories":[{"type":"composer","url":"https:\/\/wpackagist.org","only":["wpackagist-plugin/*","wpackagist-theme/*"]}]}'
BOTH='{"repositories":[{"type":"composer","url":"https://wpackagist.org"},{"type":"composer","url":"https://repo.wp-packages.org"}]}'
oc bedc off >/dev/null 2>&1; oc radc off >/dev/null 2>&1
for t in "bedc|WP Packages, Bedrock since March 2026|${WPPKG}|wp-plugin/redis-cache" "bedc|WPackagist, a Bedrock from before|${WPACK}|wpackagist-plugin/redis-cache" \
         "bedc|both|${BOTH}|wp-plugin/redis-cache" "bedc|no composer.json to read||wp-plugin/redis-cache" \
         "radc|WP Packages, Radicle|${WPPKG}|wp-plugin/redis-cache" "radc|WPackagist, Radicle|${WPACK}|wpackagist-plugin/redis-cache"; do
    IFS='|' read -r a what json want <<< "$t"
    if [[ "$a" == bedc ]]; then cfgf="$CG/home/$a/htdocs/config/application.php"; else cfgf="$CG/home/$a/htdocs/bedrock/application.php"; fi
    rm -f "$CG/home/$a/htdocs/composer.json"; [[ -n "$json" ]] && printf '%s\n' "$json" > "$CG/home/$a/htdocs/composer.json"
    printf '%s' "$APPCONF" > "$cfgf"
    out=$(oc "$a" on)
    printf "Config::define('WP_REDIS_HOST', env('WP_REDIS_HOST'));\n" >> "$cfgf"
    oc "$a" off >/dev/null 2>&1; out2=$(oc "$a" on); oc "$a" off >/dev/null 2>&1
    [[ "$(grep -o 'composer require [a-z/-]*' <<< "$out")" == "composer require ${want}" && "$(grep -o 'composer require [a-z/-]*' <<< "$out2")" == "composer require ${want}" ]] \
        && pass "${what}: composer require ${want}, before the project reads the .env and after" || fail "${what}: '$(grep -o 'composer require [a-z/-]*' <<< "$out")' / '$(grep -o 'composer require [a-z/-]*' <<< "$out2")'"
    printf '%s' "$APPCONF" > "$cfgf"; rm -f "$CG/home/$a/htdocs/composer.json"
done

echo "--- the drop-in: the command, not a button wp-admin has off"
# Bedrock and Radicle set DISALLOW_FILE_MODS: Redis Object Cache shows Enable Object Cache disabled, and wp redis enable works.
for t in "bedc:Bedrock, a custom app:htdocs/config" "radc:Radicle, a custom app:htdocs/bedrock" "bedw:Bedrock, made with --wordpress:current/config"; do
    IFS=: read -r a what dir <<< "$t"; cfgf="$CG/home/$a/$dir/application.php"; cmd="sudo cipi app run ${a} wp redis enable"
    oc "$a" off >/dev/null 2>&1; printf '%s' "$APPCONF" > "$cfgf"
    out=$(oc "$a" on); st=$(oc "$a")
    printf "Config::define('WP_REDIS_HOST', env('WP_REDIS_HOST'));\n" >> "$cfgf"
    oc "$a" off >/dev/null 2>&1; out2=$(oc "$a" on); st2=$(oc "$a"); oc "$a" off >/dev/null 2>&1; printf '%s' "$APPCONF" > "$cfgf"
    grep -qF "$cmd" <<< "$out" && grep -qF "$cmd" <<< "$out2" && ! grep -q 'Enable Object Cache' <<< "${out}${out2}" \
        && pass "${what}: object on ends with ${cmd}, before the project reads the .env and after" || fail "${what}: object on: ${out} / ${out2}"
    [[ "$(grep -cF "$cmd" <<< "$st")" == 2 ]] && grep -qF "$cmd" <<< "$st2" && ! grep -q 'Enable Object Cache' <<< "${st}${st2}" \
        && pass "… and the status says the same" || fail "${what}: status: ${st} / ${st2}"
done

echo "--- off: the command that takes the drop-in away, then off once more"
for t in "bedc:Bedrock, a custom app:htdocs/web/app:htdocs/.env" "radc:Radicle, a custom app:htdocs/public/content:htdocs/.env" "bedw:Bedrock, made with --wordpress:current/web/app:shared/.env"; do
    IFS=: read -r a what dir envf <<< "$t"; d="$CG/home/$a/$dir/object-cache.php"; mkdir -p "$CG/home/$a/$dir"
    oc "$a" off >/dev/null 2>&1; oc "$a" on >/dev/null 2>&1; printf '<?php\n/* Plugin Name: Redis Object Cache Drop-In */\n' > "$d"
    # In this order: the command first, the second off after it.
    want="sudo cipi app run ${a} wp redis disable.*, then: sudo cipi cache ${a} object off"
    out=$(oc "$a" off); st=$(oc "$a")
    grep -q "$want" <<< "$out" && ! grep -q 'Disable Object Cache' <<< "$out" \
        && pass "${what}: object off ends with wp redis disable, then off once more" || fail "${what}: object off: ${out}"
    grep -q "$want" <<< "$st" && ! grep -q 'Disable Object Cache\|wp-config.php' <<< "$st" \
        && pass "… and the status says the same, and names the .env" || fail "${what}: status off: ${st}"
    rm -f "$d"; st=$(oc "$a"); out=$(oc "$a" off)
    ! grep -q 'wp redis disable' <<< "$st" && grep -q "the drop-in is gone.*sudo cipi cache ${a} object off" <<< "$st" && grep -q "Cipi's lines removed" <<< "$out" && ! grep -q 'WP_REDIS_' "$CG/home/$a/$envf" \
        && pass "… the drop-in gone, the status asks only for off, which takes the line away" || fail "${what}: gone: ${st} / ${out}"
done

echo "--- classic WordPress: as before"
D="$CG/home/clas/htdocs/wp-content/object-cache.php"; mkdir -p "${D%/*}"; oc clas on >/dev/null 2>&1; printf '<?php\n/* Plugin Name: Redis Object Cache Drop-In */\n' > "$D"
out=$(oc clas off); st=$(oc clas); rm -f "$D"; oc clas off >/dev/null 2>&1
grep -qxF '  The drop-in of Redis Object Cache is still in wp-content: wp-config.php says WP_REDIS_DISABLED, so it stays quiet. In WordPress: Settings → Redis → Disable Object Cache, then: sudo cipi cache clas object off' <<< "$out" \
    && grep -qxF "  wp-config.php says WP_REDIS_DISABLED (Cipi's lines) while the drop-in is there: remove it in WordPress (Settings → Redis → Disable Object Cache), then: sudo cipi cache clas object off" <<< "$st" \
    && pass "off with the drop-in there: the same words, from off and from the status" || fail "clas off: ${out} / ${st}"
: > "$CG/valkey.log"
rc=0; out=$(oc clas on) || rc=$?
grep -qF 'One step in WordPress: Plugins → Add New → Redis Object Cache → Install, Activate; then Settings → Redis → Enable Object Cache' <<< "$out" \
    && grep -qF 'WordPress: one step left — install and activate the plugin Redis Object Cache, then Settings → Redis → Enable Object Cache' <<< "$(oc clas)" \
    && pass "the step left in WordPress is the button, word for word" || fail "clas step: ${out} / $(oc clas)"
[[ $rc -eq 0 ]] && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/clas/htdocs/wp-config.php" && grep -q '^create clas ' "$CG/valkey.log" && [[ "$(jq -r '.clas.object_cache.enabled' "$CG/apps.json")" == true ]] \
    && pass "at the root of htdocs: its Valkey, its lines in wp-config.php" || fail "clas rc=${rc}: ${out}"
rc=0; out=$(oc pubc on) || rc=$?
[[ $rc -eq 0 ]] && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/pubc/htdocs/public/wp-config.php" && pass "in htdocs/public, beside another project's config/: the same" || fail "pubc rc=${rc}: ${out}"
jq -e '.supported and .wordpress and .layout == "classic" and .enabled and .config.state == "on"' <<< "$(ocj clas --json)" >/dev/null && pass "object --json: supported, layout classic, on" || fail "clas json: $(ocj clas --json | jq -c .)"

echo "--- an app it was turned on for before 6.0: Cipi's lines in a committed wp-config.php"
cp "$CG/home/bedc/htdocs/web/wp-config.php" "$CG/bedc.orig"
OC 'OC_BLOCK="$(_ocache_block bedc on 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd)"$'"'"'\n'"'"' _ocache_insert "'"$CG/bedc.orig"'" "'"$CG/home/bedc/htdocs/web/wp-config.php"'"; valkey_instance_create bedc 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd 64mb "" cache' >/dev/null
jq '.bedc.object_cache = {enabled: true, memory: "64mb"} | .bedc.valkey_port = 6477' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
grep -q "'WP_REDIS_PORT', 6477" "$CG/home/bedc/htdocs/web/wp-config.php" && pass "made for the test: on, as 5.34 left it" || fail "setup"
: > "$CG/valkey.log"; rc=0; out=$(oc bedc on) || rc=$?
[[ $rc -eq 0 ]] && cmp -s "$CG/home/bedc/htdocs/web/wp-config.php" "$CG/bedc.orig" && grep -qx 'WP_REDIS_PORT=6477' "$CG/home/bedc/htdocs/.env" && ! grep -q '^create bedc' "$CG/valkey.log" \
    && pass "object on moves it: the lines leave wp-config.php (as the repository has it), the same Valkey is named in the .env" || fail "migrate rc=${rc}: ${out}"
oc bedc off >/dev/null

echo "--- cipi sync: the app arrives on another server"
printf 'WP_ENV=production\nDB_NAME=x\n' > "$CG/home/bedc/htdocs/.env"
OC '{ cat "'"$CG/home/bedc/htdocs/.env"'"; _ocache_env_block bedc on 6477 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd; } > "'"$CG/e.n"'" && mv "'"$CG/e.n"'" "'"$CG/home/bedc/htdocs/.env"'"' >/dev/null
jq '.bedc.object_cache = {enabled: true, memory: "64mb"} | .bedc.valkey_port = 6477' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
cp "$CG/home/bedc/htdocs/.env" "$CG/env.sync"; : > "$CG/valkey.log"
OC 'ocache_sync_adopt bedc' >/dev/null
grep -q '^create bedc 6477 cache' "$CG/valkey.log" && cmp -s "$CG/home/bedc/htdocs/.env" "$CG/env.sync" && pass "a Bedrock app that had it on: its Valkey is started here on the port and with the password its .env names — the file stays as it came" || fail "adopt: $(cat "$CG/valkey.log")"
oc bedc off >/dev/null; cp "$CG/env.sync" "$CG/home/bedc/htdocs/.env"
jq '.bedc.object_cache = {enabled: true, memory: "64mb"} | .bedc.valkey_port = 6477' "$CG/apps.json" > "$CG/apps.n" && mv "$CG/apps.n" "$CG/apps.json"
OC 'valkey_available() { return 1; }; ocache_sync_adopt bedc' >/dev/null
grep -qx 'WP_REDIS_DISABLED=true' "$CG/home/bedc/htdocs/.env" && ! grep -q 'WP_REDIS_PORT' "$CG/home/bedc/htdocs/.env" && [[ "$(jq -c '.bedc | has("object_cache")' "$CG/apps.json")" == false ]] \
    && pass "where no Valkey can be started: its .env says off, off in apps.json" || fail "adopt no valkey: $(cat "$CG/home/bedc/htdocs/.env")"
rm -f "$CG/vk/"*clas* 2>/dev/null; : > "$CG/valkey.log"
OC 'ocache_sync_adopt clas' >/dev/null
grep -q '^create clas ' "$CG/valkey.log" && grep -q "define( 'WP_REDIS_PORT'" "$CG/home/clas/htdocs/wp-config.php" && pass "classic WordPress that had it on: its Valkey is started here, as before" || fail "adopt clas: $(cat "$CG/valkey.log")"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
