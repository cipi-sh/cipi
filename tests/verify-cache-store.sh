#!/bin/bash
# cipi cache <app> store: a Laravel app's own cache on Redis, file or database.
#  Before, it was CACHE_STORE by hand in the .env, then config:cache, then the
#   workers and Octane: with one of the three forgotten the site wrote to one
#   cache and the workers read another.
#  Now: one command, asked of the app first (which variable its config reads,
#   whether the store gives back what is put in it); nothing changes when it
#   does not work.
# cache-store.sh, valkey.sh and the .env functions of app.sh are real, on a
# copy whose paths are in a temp dir; the app is a fake one that a real PHP
# boots; supervisorctl, systemctl and valkey-cli are stubs that write down the
# calls. No root, no network.
# Run from repo root: bash tests/verify-cache-store.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi cache <app> store ==="
for c in jq php; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done

T="$TMP/t"; mkdir -p "$T/lib" "$T/bin" "$T/home" "$T/conf.d" "$T/config" "$T/valkey"
for f in "${LIB}"/*; do ln -s "$f" "$T/lib/"; done
for f in common.sh cache.sh cache-store.sh valkey.sh app.sh; do
    rm "$T/lib/${f}"
    sed -e "s#/home/\\\$#${T}/home/\$#g" -e "s#/etc/supervisor/conf.d#${T}/conf.d#g" -e "s#/usr/bin/php#${T}/bin/php#g" "${LIB}/${f}" > "$T/lib/${f}"
done
ln -s "$(command -v php)" "$T/bin/php8.4"
cat > "$T/h.sh" <<EOT
set -euo pipefail
RED="" GREEN="" YELLOW="" BLUE="" CYAN="" BOLD="" DIM="" NC=""
CIPI_CONFIG="$T/config"; CIPI_LIB="$T/lib"; CIPI_LOG="$T"; VALKEY_CONF_DIR="$T/valkey"
source "$T/lib/common.sh"; source "$T/lib/valkey.sh"
source "$T/env.sh"
source "$T/lib/cache.sh"
_create_nginx_vhost() { :; }
vault_read() { cat "$T/config/\$1" 2>/dev/null; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$T/config/\$1"; }
log_action() { echo "log \$*" >> "$T/calls"; }
app_of_path() { return 1; }; _app_own_check() { :; }
app_as() { shift; ( cd /; "\$@" ); }
app_write() { cat > "\$2"; }
sudo() { shift 2; "\$@"; }
_valkey_cli() { echo "valkey \$1 \$3" >> "$T/calls"; [[ -e "$T/valkey-down" ]] || echo PONG; }
supervisorctl() { echo "supervisorctl \$*" >> "$T/calls"; }
systemctl() { echo "systemctl \$*" >> "$T/calls"; }
_sls_env_cmd() { echo "lambda \$*" >> "$T/calls"; }
EOT
# The .env functions of app.sh, without the rest of it.
for f in _env_valid_key _env_value _env_escape_value _env_read_key _env_set_key _env_unset_key _env_set_or_add _env_apply_group; do
    sed -n "/^${f}() {/,/^}/p" "$T/lib/app.sh"
done > "$T/env.sh"
run() { : > "$T/calls"; OUT=$(bash -c "source '$T/h.sh'; \"\$@\"" _ "$@" 2>&1); RC=$?; }
store() { local a="$1"; shift; run cache_command "$a" store "$@"; }

# An app: a release a real PHP boots. Its config reads the variables named in
# reads (as Laravel 11's CACHE_STORE), or says a store itself; a store gives
# back what is put in it unless <store>.down is there, or loses it (.lossy).
app() {   # <name> [json] [reads]
    local a="$1" h="$T/home/$1" extra="${2:-}"; [[ -n "$extra" ]] || extra='{}'
    rm -rf "${h:?}"; mkdir -p "$h/shared" "$h/current/vendor" "$h/current/bootstrap/cache" "$h/s"
    echo "${3:-CACHE_STORE}" > "$h/s/reads"; echo '<?php' > "$h/current/vendor/autoload.php"
    cat > "$h/current/bootstrap/app.php" <<PHP
<?php
return new class { public \$s; public \$v = []; public \$booted = false;
    function bootstrapWith(\$x) { if (count(\$x) !== 2) throw new Exception("the app was started to read its config"); }
    function bootstrap() { \$this->booted = true; }
    function make(\$x) { if (getenv("APP_CONFIG_CACHE") !== "/nonexistent/config.php") throw new Exception("read the cached config"); return \$this; }
    function get(\$k) { if (\$k !== "cache.default") return is_file("$h/s/\$this->s.lossy") ? null : (\$this->v[\$k] ?? null);
        \$r = trim(file_get_contents("$h/s/reads")); return str_starts_with(\$r, "CACHE_") ? getenv(\$r) : \$r; }
    function store(\$s) { if (!\$this->booted) throw new Exception("not started"); if (is_file("$h/s/\$s.down")) throw new Exception("\$s refused\\n\\033[31m\\\\x"); \$this->s = \$s; return \$this; }
    function put(\$k, \$v, \$t) { \$this->v[\$k] = \$v; file_put_contents("$h/s/used", "\$this->s\\n", FILE_APPEND); return true; }
    function forget(\$k) { unset(\$this->v[\$k]); }
};
PHP
    cat > "$h/current/artisan" <<PHP
<?php
file_put_contents("$T/calls", "artisan " . implode(" ", array_slice(\$argv, 1)) . "\\n", FILE_APPEND);
if (is_file("$h/s/cache.fails")) exit(1);
preg_match("/^CACHE_STORE=(.*)\$/m", file_get_contents("$h/shared/.env"), \$m);
file_put_contents("$h/current/bootstrap/cache/config.php", "<?php return ['cache' => ['default' => '" . (\$m[1] ?? "file") . "']];");
PHP
    printf 'APP_NAME="Shop"\nCACHE_STORE=database\nQUEUE_CONNECTION=database\n\nREDIS_HOST=127.0.0.1\nREDIS_PASSWORD=sharedpw\nREDIS_PORT=6379\n' > "$h/shared/.env"
    jq --arg a "$a" --argjson x "$extra" '.[$a] = ({php: "8.4", domain: ($a + ".test")} + $x)' "$T/config/apps.json" > "$T/a.json" && mv "$T/a.json" "$T/config/apps.json"
    rm -f "$T/conf.d/$a.conf"
}
cached() { printf "<?php return ['cache' => ['default' => '%s']];" "$2" > "$T/home/$1/current/bootstrap/cache/config.php"; }
envof() { sed -n "s/^${2}=//p" "$T/home/$1/shared/.env"; }
has() { grep -qF -- "$1" <<< "$OUT"; }
called() { grep -qxF -- "$1" "$T/calls"; }
keep() { cp "$T/home/$1/shared/.env" "$T/before.env"; }
same() { cmp -s "$T/before.env" "$T/home/$1/shared/.env"; }
echo '{}' > "$T/config/apps.json"; echo '{"valkey_password":"sharedpw"}' > "$T/config/server.json"

echo "--- to Redis, file and database"
app shop; cached shop database; printf '%s\n' '[program:shop-worker-default]' 'command=x' '[program:shop-octane]' 'command=x' > "$T/conf.d/shop.conf"
store shop redis
[[ $RC == 0 && "$(envof shop CACHE_STORE)" == redis ]] && has "The cache of 'shop' is on redis" && pass "redis: CACHE_STORE in the .env" || fail "redis ($RC): $OUT"
[[ "$(envof shop CACHE_PREFIX)" == shop-cache- ]] && pass "on the server's Valkey, with keys of the app's own" || fail "prefix: $(envof shop CACHE_PREFIX)"
[[ "$(cat "$T/home/shop/s/used")" == redis ]] && called "valkey 6379 PING" && pass "the app tried it first" || fail "tried: $(cat "$T/calls")"
grep -q "'redis'" "$T/home/shop/current/bootstrap/cache/config.php" && called "systemctl reload php8.4-fpm" && pass "the cached config is made again, PHP-FPM reloaded" || fail "config: $(cat "$T/calls")"
called "supervisorctl restart shop-worker-default:*" && called "supervisorctl restart shop-octane:*" && pass "workers and Octane start with the new one" || fail "workers: $(cat "$T/calls")"
has "what was on database stays there" && has "cipi app artisan shop cache:clear database" && pass "what is left behind is said, with the command that deletes it" || fail "left: $OUT"
[[ "$(envof shop QUEUE_CONNECTION)" == database ]] && pass "the queues are where they were" || fail "queues"
store shop redis; [[ $RC == 0 ]] && has "on redis already" && ! called "systemctl reload php8.4-fpm" && pass "a second time changes nothing" || fail "twice: $OUT"
store shop file; [[ $RC == 0 && "$(envof shop CACHE_STORE)" == file ]] && ! grep -q '^valkey' "$T/calls" && ! has "cache:clear" && pass "file; from Redis no command that would empty the other apps' cache" || fail "file: $OUT"
store shop database; [[ $RC == 0 && "$(envof shop CACHE_STORE)" == database ]] && pass "and back in the database" || fail "database: $OUT"

echo "--- where it is"
store shop; [[ $RC == 0 ]] && has "Cache of 'shop': database (CACHE_STORE in the .env)" && pass "with no store named: where it is" || fail "status: $OUT"
store shop redis; store shop --json
jq -e '. == {app: "shop", store: "redis", variable: "CACHE_STORE", cached_config: "redis", redis: {at: "shared", host: "127.0.0.1", port: 6379, answers: true}}' <<< "$OUT" >/dev/null && pass "--json, without the password" || fail "json: $OUT"
sed -i 's/^CACHE_STORE=.*/CACHE_STORE=file/' "$T/home/shop/shared/.env"; store shop status
has "The site still uses redis" && has "Repair: cipi cache shop store file" && pass "an .env changed by hand and a config cached before: said" || fail "drift: $OUT"
store shop file; [[ $RC == 0 ]] && called "artisan config:cache" && pass "and repaired" || fail "drift repair: $OUT"
store shop redis; touch "$T/valkey-down"; store shop status; rm "$T/valkey-down"; has "does not answer on 127.0.0.1:6379" && pass "a Valkey that is down is named" || fail "down status: $OUT"

echo "--- nothing changes when it cannot work"
app two; cached two database; keep two; touch "$T/home/two/s/redis.down"; store two redis
[[ $RC == 1 ]] && has "'two' cannot keep its cache on redis: redis refused" && same two && [[ "$OUT" != *$'\033'* && "$OUT" != *'\x'* ]] && pass "the app cannot use it: the reason, as plain text" || fail "refused: $OUT"
rm "$T/home/two/s/redis.down"; touch "$T/home/two/s/redis.lossy"; store two redis; rm "$T/home/two/s/redis.lossy"
[[ $RC == 1 ]] && has "does not come back" && same two && pass "a store that loses what is put in it" || fail "lossy: $OUT"
touch "$T/valkey-down"; store two redis; rm "$T/valkey-down"; [[ $RC == 1 ]] && has "does not answer on 127.0.0.1:6379: nothing was changed" && same two && pass "the Valkey is down" || fail "down: $OUT"
touch "$T/home/two/s/cache.fails"; store two redis; rm "$T/home/two/s/cache.fails"
[[ $RC == 1 ]] && has "config:cache failed" && same two && ! grep -q '^supervisorctl' "$T/calls" && pass "config:cache fails: the .env goes back, no worker is restarted" || fail "cache fails: $OUT"
store two file; keep two; touch "$T/home/two/s/database.down"; store two database
[[ $RC == 1 ]] && has "make:cache-table" && same two && pass "no cache table: how to make it" || fail "table: $OUT"
app fixed '{}' array; keep fixed; store fixed redis
[[ $RC == 1 ]] && has "says 'array' itself" && has "env('CACHE_STORE', 'redis')" && same fixed && pass "a config that names its store: said, with the line to write" || fail "fixed: $OUT"

echo "--- apps of every state"
app ten '{}' CACHE_DRIVER; store ten redis
[[ $RC == 0 && "$(envof ten CACHE_DRIVER)" == redis && "$(envof ten CACHE_STORE)" == redis ]] && pass "Laravel 10: the variable its config reads, CACHE_DRIVER" || fail "ten: $OUT"
app fresh; rm -rf "${T:?}/home/fresh/current"; store fresh redis
[[ $RC == 0 && "$(envof fresh CACHE_STORE)" == redis ]] && pass "never deployed: in the .env the first deploy reads" || fail "fresh: $OUT"
app old; sed -i '/^REDIS_/d' "$T/home/old/shared/.env"; store old redis
[[ $RC == 0 && "$(envof old REDIS_PASSWORD)" == sharedpw && "$(envof old CACHE_PREFIX)" == old-cache- ]] && pass "an .env without REDIS_* gets the server's Valkey" || fail "old: $OUT"
app bare; sed -i '/^REDIS_/d' "$T/home/bare/shared/.env"; keep bare; touch "$T/home/bare/s/redis.down"; store bare redis
[[ $RC == 1 ]] && has "redis refused" && same bare && pass "and is as it was when the app cannot use it" || fail "bare: $OUT"
app own; printf 'port 6390\nrequirepass ownpw\n' > "$T/valkey/own.conf"; sed -i 's/6379/6390/' "$T/home/own/shared/.env"; store own redis
[[ $RC == 0 && -z "$(envof own CACHE_PREFIX)" ]] && called "valkey 6390 PING" && pass "a Valkey of its own: the one tried, and no prefix needed" || fail "own: $OUT"
app away; sed -i 's/^REDIS_HOST=.*/REDIS_HOST=redis.example.com/' "$T/home/away/shared/.env"; store away redis
[[ $RC == 0 && "$(envof away REDIS_HOST)" == redis.example.com ]] && ! grep -q '^valkey' "$T/calls" && pass "a Redis elsewhere is used as it is" || fail "away: $OUT"
app pre; echo 'CACHE_PREFIX=mine_' >> "$T/home/pre/shared/.env"; store pre redis; [[ $RC == 0 && "$(envof pre CACHE_PREFIX)" == mine_ ]] && pass "a prefix that is yours stays" || fail "pre: $OUT"
app lam '{"serverless": {"mode": "primary"}}'; store lam file; [[ $RC == 0 ]] && has "each has a cache of its own" && called "lambda sync lam" && pass "on Lambda too: it gets the setting, and file is warned about" || fail "lambda: $OUT"

echo "--- not for these"
app wpress '{"custom": "true", "framework": "wordpress"}'; store wpress redis; [[ $RC == 1 ]] && has "cipi cache wpress object on" && pass "WordPress: its object cache" || fail "wp: $OUT"
app plain '{"custom": "true"}'; store plain redis; [[ $RC == 1 ]] && has "Only for Laravel" && pass "a custom app: refused" || fail "custom: $OUT"
app elasti '{"aws": {"cache": {"attached": true}}}'; keep elasti; store elasti file; [[ $RC == 1 ]] && has "cipi aws cache elasti off" && same elasti && pass "a cache on ElastiCache: refused, with the command that brings it back" || fail "elasticache: $OUT"
store shop memory; [[ $RC == 1 ]] && has "cipi cache shop storage memory" && pass "store memory: that is the page cache's storage" || fail "memory: $OUT"
run cache_command shop storage redis; [[ $RC == 1 ]] && has "cipi cache shop store redis" && pass "storage redis: that is the app's store" || fail "storage: $OUT"
store shop memcached; [[ $RC == 1 ]] && has "store redis|file|database" && pass "another word: the usage" || fail "word: $OUT"

echo "--- the command is known"
grep -q 'cipi cache <app> store redis' "${ROOT}/cipi" && grep -q 'store)   sub="redis file database' "${LIB}/completion.sh" && pass "help and completion" || fail "help"

echo ""
echo "=== $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]]
