#!/bin/bash
# cipi worker redis: the queues of a Laravel app on Redis, with queue:work.
#  Before, it was a recipe by hand: QUEUE_CONNECTION in the .env, `queue:work
#   database` edited in Supervisor's file, config:cache, reread, update — and
#   the edit was lost the next time Cipi wrote the worker.
#  Now: one command, asked of the app first (nothing changes when its Redis
#   does not work), remembered (every worker written later is on Redis), and
#   undone by one command.
# worker.sh, valkey.sh and the .env functions of app.sh are real, on a copy
# whose paths are in a temp dir; the app is a fake one that a real PHP boots;
# supervisorctl, systemctl and valkey-cli are stubs that write down the calls.
# Run from repo root: bash tests/verify-worker-redis.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi worker redis ==="
for c in jq php; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
fn() { sed -n "/^${2}() {/,/^}/p" "${LIB}/${1}"; }

T="$TMP/t"; mkdir -p "$T/lib" "$T/bin" "$T/home" "$T/conf.d" "$T/config" "$T/valkey"
for f in "${LIB}"/*; do ln -s "$f" "$T/lib/"; done
for f in common.sh worker.sh valkey.sh app.sh app-status.sh; do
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
source "$T/lib/worker.sh"
vault_read() { cat "$T/config/\$1" 2>/dev/null; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$T/config/\$1"; }
ensure_apps_json_api_access() { :; }; log_action() { echo "log \$*" >> "$T/calls"; }
id() { return 0; }
app_of_path() { return 1; }; _app_own_check() { :; }
app_as() { shift; ( cd /; "\$@" ); }
app_write() { cat > "\$2"; }
sudo() { shift 2; "\$@"; }
_supervisor_log_ready() { :; }; _app_limit() { echo "\$3"; }
_valkey_cli() {
    local port="\$1"; shift 2; echo "valkey \$port \$*" >> "$T/calls"
    case "\$1" in
        PING) [[ -e "$T/valkey-down" ]] || echo PONG ;;
        CONFIG) printf '%s\n' "\$3"; if [[ "\$3" == maxmemory ]]; then echo 1048576; else cat "$T/policy" 2>/dev/null || echo noeviction; fi ;;
    esac
}
supervisorctl() { echo "supervisorctl \$*" >> "$T/calls"; [[ "\$1" != status ]] || echo "\$2 RUNNING"; }
systemctl() { echo "systemctl \$*" >> "$T/calls"; }
EOT
# The .env functions of app.sh, without the rest of it.
for f in _env_valid_key _env_value _env_escape_value _env_read_key _env_set_key _env_unset_key _env_set_or_add _env_apply_group; do
    sed -n "/^${f}() {/,/^}/p" "$T/lib/app.sh"
done > "$T/env.sh"
run() { : > "$T/calls"; OUT=$(bash -c "source '$T/h.sh'; \"\$@\"" _ "$@" 2>&1); RC=$?; }
redis() { run worker_command redis "$@"; }

# An app: a release a real PHP boots, whose queues are files with a number.
# config:cache writes what the .env says, or fails when it is told to.
app() {   # <name> [json]
    local a="$1" h="$T/home/$1" extra="${2:-}"; [[ -n "$extra" ]] || extra='{}'
    rm -rf "${h:?}"; mkdir -p "$h/shared" "$h/current/vendor" "$h/current/bootstrap/cache" "$h/q"
    echo '<?php' > "$h/current/vendor/autoload.php"
    cat > "$h/current/bootstrap/app.php" <<PHP
<?php
return new class { public \$c;
    function make(\$x) { return \$this; }
    function bootstrap() { if (getenv("APP_CONFIG_CACHE") !== "/nonexistent/config.php") throw new Exception("read the cached config"); }
    function connection(\$c) { if (is_file("$h/q/\$c.down")) throw new Exception("\$c refused\\n\\033[31m\\\\x"); \$this->c = \$c; return \$this; }
    function size(\$q) { return (int) @file_get_contents("$h/q/\$this->c.\$q"); }
};
PHP
    cat > "$h/current/artisan" <<PHP
<?php
file_put_contents("$T/calls", "artisan " . implode(" ", array_slice(\$argv, 1)) . "\\n", FILE_APPEND);
if (is_file("$h/q/cache.fails")) exit(1);
copy("$h/shared/.env", "$h/current/bootstrap/cache/config.php");
PHP
    printf 'APP_NAME="%s"\nQUEUE_CONNECTION=database\n\nREDIS_HOST=127.0.0.1\nREDIS_PASSWORD=sharedpw\nREDIS_PORT=6379\n' "$a" > "$h/shared/.env"
    jq --arg a "$a" --argjson x "$extra" '.[$a] = ({php: "8.4", domain: ($a + ".test")} + $x)' "$T/config/apps.json" > "$T/a.json" && mv "$T/a.json" "$T/config/apps.json"
    rm -f "$T/conf.d/$a.conf"
}
worker() { run _create_supervisor_worker "$@"; }
conns() { sed -nE 's/^command=.*queue:work ([a-z]+) .*--queue=(.*)$/\2:\1/p' "$T/conf.d/$1.conf" 2>/dev/null | paste -sd' ' -; }
envof() { sed -n "s/^${2}=//p" "$T/home/$1/shared/.env"; }
flag() { jq -r --arg a "$1" '.[$a].queue_redis // "off"' "$T/config/apps.json"; }
has() { grep -qF -- "$1" <<< "$OUT"; }
called() { grep -qxF -- "$1" "$T/calls"; }
echo '{}' > "$T/config/apps.json"; echo '{"valkey_password":"sharedpw"}' > "$T/config/server.json"

echo "--- enable"
app shop; worker shop 8.4 default 3 5 1800; worker shop 8.4 emails
printf '%s\n' '[program:shop-octane]' 'command=/usr/bin/php8.4 /home/shop/current/artisan octane:start' >> "$T/conf.d/shop.conf"
chmod 644 "$T/conf.d/shop.conf"; touch "$T/home/shop/current/bootstrap/cache/config.php"
[[ "$(conns shop)" == "default:database emails:database" ]] && pass "a worker starts on the database, as before" || fail "start: $(conns shop) $OUT"
echo 4 > "$T/home/shop/q/database.emails"
before=$(sed 's/queue:work database/queue:work X/' "$T/conf.d/shop.conf")
redis enable shop
[[ $RC == 0 && "$(conns shop)" == "default:redis emails:redis" ]] && pass "every worker reads Redis" || fail "enable ($RC): $(conns shop) $OUT"
[[ "$(sed 's/queue:work redis/queue:work X/' "$T/conf.d/shop.conf")" == "$before" ]] && pass "processes, tries, times and the other programs are as they were" || fail "conf changed"
[[ "$(envof shop QUEUE_CONNECTION)" == redis && "$(flag shop)" == true ]] && pass "QUEUE_CONNECTION=redis, and remembered" || fail "env or flag"
grep -qx 'QUEUE_CONNECTION=redis' "$T/home/shop/current/bootstrap/cache/config.php" && called "systemctl reload php8.4-fpm" && pass "the cached config is made again, PHP-FPM reloaded" || fail "config cache: $(cat "$T/calls")"
called "supervisorctl update" && called "supervisorctl restart shop-octane" && pass "Supervisor reads the file again, Octane starts with the new config" || fail "supervisor: $(cat "$T/calls")"
[[ "$(stat -c %a "$T/conf.d/shop.conf")" == 644 ]] && pass "Supervisor's file keeps its mode" || fail "mode"
has "4 job(s) queued before are still in the database" && has "cipi app artisan shop queue:work database --queue=default,emails --stop-when-empty" && pass "the jobs left in the database are named, with the command that runs them" || fail "left: $OUT"
redis enable shop
[[ $RC == 0 ]] && has "on Redis already" && ! called "supervisorctl update" && pass "a second time changes nothing" || fail "twice: $OUT"

echo "--- it stays"
worker shop 8.4 pdf
[[ "$(conns shop)" == "default:redis emails:redis pdf:redis" ]] && pass "a worker written later is on Redis (worker add, cipi.yml, app limits)" || fail "later: $(conns shop)"
sed -i 's/queue:work redis\(.*--queue=pdf\)/queue:work database\1/' "$T/conf.d/shop.conf"
redis status shop
has "Worker pdf: database" && has "Repair: cipi worker redis enable shop" && pass "status names a worker that is elsewhere, and the repair" || fail "status: $OUT"
redis enable shop
[[ "$(conns shop)" == "default:redis emails:redis pdf:redis" ]] && pass "enable repairs it" || fail "repair: $(conns shop)"
echo 7 > "$T/home/shop/q/redis.default"; redis status shop
[[ $RC == 0 ]] && has "enabled" && has "shared, 127.0.0.1:6379" && has "Waiting on Redis: 7 job(s)" && ! has "Repair" && pass "status: which Valkey, and the jobs waiting" || fail "status: $OUT"

echo "--- disable"
redis disable shop
[[ $RC == 0 && "$(conns shop)" == "default:database emails:database pdf:database" && "$(envof shop QUEUE_CONNECTION)" == database && "$(flag shop)" == off ]] && pass "back to the database: .env, workers, apps.json" || fail "disable: $OUT"
has "7 job(s) queued before are still on Redis" && has "queue:work redis --queue=default,emails,pdf --stop-when-empty" && pass "the jobs left on Redis are named" || fail "left on redis: $OUT"
redis disable shop; [[ $RC == 0 ]] && has "not on Redis" && pass "a second time changes nothing" || fail "disable twice: $OUT"

echo "--- nothing changes when it cannot work"
same() { cmp -s "$T/before.env" "$T/home/$1/shared/.env" && cmp -s "$T/before.conf" "$T/conf.d/$1.conf" && [[ "$(flag "$1")" == "$2" ]]; }
keep() { cp "$T/home/$1/shared/.env" "$T/before.env"; cp "$T/conf.d/$1.conf" "$T/before.conf"; }
app two; worker two 8.4 default; keep two
touch "$T/home/two/q/redis.down"; redis enable two
[[ $RC == 1 ]] && has "'two' cannot use Redis: redis refused" && same two off && pass "the app says its Redis does not work: nothing changed" || fail "refused: $OUT"
[[ "$OUT" != *$'\033'* && "$OUT" != *'\x'* ]] && pass "what the app says reaches the terminal as plain text" || fail "raw text"
rm "$T/home/two/q/redis.down"; touch "$T/valkey-down"; redis enable two; rm "$T/valkey-down"
[[ $RC == 1 ]] && has "does not answer on 127.0.0.1:6379" && same two off && pass "the Valkey is down: nothing changed" || fail "down: $OUT"
touch "$T/home/two/current/bootstrap/cache/config.php" "$T/home/two/q/cache.fails"; redis enable two; rm "$T/home/two/q/cache.fails"
[[ $RC == 1 ]] && has "config:cache failed" && same two off && pass "config:cache fails: the .env goes back" || fail "cache: $OUT"
redis enable two; keep two; touch "$T/home/two/q/database.down"; redis disable two
[[ $RC == 1 ]] && has "make:queue-table" && same two true && pass "no jobs table to go back to: it stays on Redis" || fail "no table: $OUT"

echo "--- apps of every state"
app fresh; rm -rf "${T:?}/home/fresh/current"; redis enable fresh
[[ $RC == 0 && "$(conns fresh)" == "default:redis" ]] && has "cipi deploy fresh" && pass "never deployed, without a worker: it gets one, on Redis" || fail "fresh: $OUT"
app old; sed -i '/^REDIS_/d' "$T/home/old/shared/.env"; worker old 8.4 default; redis enable old
[[ $RC == 0 && "$(envof old REDIS_PASSWORD)" == sharedpw && "$(envof old REDIS_PORT)" == 6379 ]] && pass "a .env without REDIS_* gets the server's Valkey" || fail "old: $OUT"
app bare; sed -i '/^REDIS_/d' "$T/home/bare/shared/.env"; worker bare 8.4 default; keep bare; touch "$T/home/bare/q/redis.down"; redis enable bare
[[ $RC == 1 ]] && has "redis refused" && same bare off && pass "and is as it was when the app cannot use it" || fail "bare: $OUT"
app own; printf 'port 6390\nrequirepass ownpw\n' > "$T/valkey/own.conf"; sed -i 's/6379/6390/' "$T/home/own/shared/.env"; worker own 8.4 default
echo allkeys-lru > "$T/policy"; redis enable own; rm "$T/policy"
[[ $RC == 0 ]] && called "valkey 6390 PING" && has "drops keys when its memory is full" && pass "a Valkey of its own is the one tried; one that evicts any key is named" || fail "own: $OUT"
app away; sed -i 's/^REDIS_HOST=.*/REDIS_HOST=redis.example.com/' "$T/home/away/shared/.env"; worker away 8.4 default; redis enable away
[[ $RC == 0 && "$(envof away REDIS_HOST)" == redis.example.com ]] && ! grep -q '^valkey' "$T/calls" && pass "a Redis elsewhere is used as it is" || fail "away: $OUT"
app twin; sed -i 's/^APP_NAME=.*/APP_NAME="old"/' "$T/home/twin/shared/.env"; worker twin 8.4 default; keep twin; redis enable twin
[[ $RC == 1 ]] && has "each would run the other's jobs" && has "cipi valkey isolate twin --no-copy" && same twin off && pass "two apps with one key prefix on the shared Valkey: refused" || fail "twin: $OUT"
echo 'REDIS_PREFIX=twin_' >> "$T/home/twin/shared/.env"; redis enable twin
[[ $RC == 0 ]] && pass "with a prefix of its own it goes" || fail "twin prefix: $OUT"

echo "--- not for these"
app wpress '{"custom": "true", "framework": "wordpress"}'; redis enable wpress
[[ $RC == 1 ]] && has "Only for Laravel" && pass "WordPress: refused" || fail "wp: $OUT"
app hz '{"horizon": "true"}'; redis enable hz
[[ $RC == 1 ]] && has "runs Horizon" && pass "Horizon: it is on Redis already" || fail "hz: $OUT"
app sqs '{"aws": {"queues": {"attached": true, "names": ["pdf"]}}}'; redis enable sqs
[[ $RC == 1 ]] && has "cipi aws queues sqs off" && pass "queues on SQS: refused" || fail "sqs: $OUT"
app mix '{"queue_redis": "true", "aws": {"queues": {"attached": true, "names": ["pdf"]}}}'; worker mix 8.4 pdf; worker mix 8.4 default
[[ "$(conns mix)" == "pdf:sqs default:redis" ]] && pass "a queue on SQS stays there, the others are on Redis" || fail "mix: $(conns mix)"
redis enable; [[ $RC == 1 ]] && has "Usage: cipi worker redis enable <app>" && pass "no app: the usage" || fail "usage: $OUT"
redis enable nobody; [[ $RC == 1 ]] && has "Not found" && pass "an app that is not there" || fail "nobody: $OUT"

echo "--- around it"
sed -i 's/^QUEUE_CONNECTION=.*/QUEUE_CONNECTION=redis/' "$T/home/hz/shared/.env"; run worker_command horizon disable hz
[[ $RC == 0 && "$(conns hz)" == "default:redis" ]] && pass "Horizon off with QUEUE_CONNECTION=redis: the worker reads Redis, not the database" || fail "horizon off: $(conns hz) $OUT"
app hz2 '{"horizon": "true"}'; run worker_command horizon disable hz2
[[ $RC == 0 && "$(conns hz2)" == "default:database" ]] && pass "Horizon off with another connection: the database, as before" || fail "horizon off 2: $(conns hz2) $OUT"
printf 'QUEUE_CONNECTION=redis\nMAIL_MAILER=smtp\n' > "$T/src.env"
for pair in "preview.sh _preview_env_copy" "app.sh _app_clone_env_copy"; do
    read -r f name <<< "$pair"; printf 'QUEUE_CONNECTION=database\n' > "$T/dst.env"
    ( app_of_path() { return 1; }; eval "$(fn app.sh _env_set_or_add)"; eval "$(fn "$f" "$name")"; "$name" "$T/dst.env" < "$T/src.env" )
    grep -qx 'QUEUE_CONNECTION=database' "$T/dst.env" && grep -qx 'MAIL_MAILER=smtp' "$T/dst.env" && pass "${name}: a copy keeps its jobs where its worker reads" || fail "${name}: $(cat "$T/dst.env")"
done
printf '%s\n' '[program:mix-worker-pdf]' 'command=php /home/mix/current/artisan queue:work redis --queue=pdf' '[program:mix-worker-default]' 'command=php /home/mix/current/artisan queue:work sqs --queue=default' > "$T/conf.d/mix.conf"
# shellcheck disable=SC2034,SC2329
( AWSD_SUPERVISOR="$T/conf.d"; _awsd_kind() { echo laravel; }; _aws_state() { :; }; _awsd_q_names() { echo pdf; }; app_get() { echo true; }; reload_supervisor() { :; }
  eval "$(fn aws-data.sh _awsd_workers_sync)"; _awsd_workers_sync mix )
[[ "$(grep -o 'queue:work [a-z]*' "$T/conf.d/mix.conf" | paste -sd, -)" == "queue:work sqs,queue:work redis" ]] && pass "cipi aws queues on|off leaves the others on Redis" || fail "aws sync: $(cat "$T/conf.d/mix.conf")"

# cipi app status: the .env says one connection and the workers read another.
split() { run bash -c "source '$T/h.sh'; source '$T/lib/app-status.sh'; _as_checks shop laravel \"\$1\" '[{\"name\":\"shop-worker-default\",\"role\":\"worker\",\"state\":\"RUNNING\"}]' '{\"target\":\"shared\",\"reachable\":true,\"port\":6379}' '{\"state\":\"ok\",\"enabled\":true}'" _ "QUEUE_CONNECTION=$1"; }
split redis; has "QUEUE_CONNECTION=redis and the workers read database: queued jobs wait for good — cipi worker redis enable shop" && pass "cipi app status: the .env alone was changed, and the command that ends it" || fail "split: $OUT"
split database; [[ -n "$OUT" ]] && ! has "the workers read" && pass "cipi app status: both on the database, nothing said" || fail "no split: $OUT"

echo "--- the command is known"
grep -q 'cipi worker redis' "${ROOT}/cipi" && grep -q 'restart horizon redis' "${LIB}/completion.sh" && grep -q 'horizon|redis) echo 3' "${LIB}/use.sh" && pass "help, completion and cipi use" || fail "help"
fn common.sh _update_apps_public | grep -q 'queue_redis' && pass "the panel's copy of apps.json has it" || fail "public"
grep -q 'worker redis' "${LIB}/cipi-api-sudoers.sh" && fail "sudoers" || pass "the panel cannot run it"

echo ""
echo "=== $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]]
