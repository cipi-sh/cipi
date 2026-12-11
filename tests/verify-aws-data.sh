#!/bin/bash
# Cipi — RDS, ElastiCache and SQS for an app (lib/aws-data.sh; aws.database,
# aws.cache, aws.queues in cipi.yml). Without AWS, without root:
#  - The IAM policies: cipi-server-data reaches cipi-* instances, users and
#    queues only, deletes network only where a Cipi server tagged it, fits
#    IAM's size; the boundary lets the apps reach *-cipi-* queues only; an
#    app's policy names its own queues and their dead-letter queues.
#  - Names: instance and user ids within ElastiCache's 40 characters for the
#    longest app name.
#  - What each framework is given (Laravel 10 and 11, Symfony, PostgreSQL),
#    and Laravel's workers: queue:work sqs for a queue on SQS.
#  - Lambda: the RDS CA travels in the package, and MYSQL_ATTR_SSL_CA points
#    at it there.
#  - cipi.yml: accepted, normalised, refused.
#  - Commands, help, completion, the panel's sudoers.
# Run from repo root: bash tests/verify-aws-data.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
for c in jq perl python3 unzip; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done

echo "=== AWS: RDS, ElastiCache and SQS ==="
for f in "${LIB}/aws-data.sh" "${LIB}/aws.sh" "${LIB}/db.sh" "${LIB}/serverless.sh" "${LIB}/common.sh" "${LIB}/yml.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -x -S warning "${LIB}/aws-data.sh" "${LIB}/aws.sh" >/dev/null 2>&1 && pass "shellcheck: aws-data.sh, aws.sh" || fail "shellcheck: $(shellcheck -x -S warning "${LIB}/aws-data.sh" "${LIB}/aws.sh" 2>&1 | head -5)"
fi

CIPI_CONFIG="${TMP}/etc"; CIPI_LIB="$LIB"; mkdir -p "$CIPI_CONFIG"
GREEN=""; RED=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
error() { echo "ERROR: $*" >&2; }; warn() { :; }; info() { :; }; step() { :; }; success() { :; }
vault_read() { [[ -f "${CIPI_CONFIG}/$1" ]] && cat "${CIPI_CONFIG}/$1" || echo '{}'; }
vault_write() { cat > "${CIPI_CONFIG}/$1"; }
ensure_apps_json_api_access() { :; }
parse_args() {
    local arg k v
    for arg in "$@"; do
        case "$arg" in
            --*=*) k="${arg%%=*}"; v="${arg#*=}"; k="${k#--}"; printf -v "ARG_${k//-/_}" '%s' "$v" ;;
            --*)   k="${arg#--}"; printf -v "ARG_${k//-/_}" '%s' true ;;
        esac
    done
}
# shellcheck source=/dev/null
source "${LIB}/aws.sh" || { fail "aws.sh does not load"; exit 1; }
declare -F _awsd_db_on >/dev/null && pass "aws.sh loads aws-data.sh" || fail "aws-data.sh not loaded"

echo "--- IAM policies"
D=$(_aws_policy_server_data 123456789012)
[[ $(jq -c . <<< "$D" | tr -d ' \n\t' | wc -c) -lt 6144 ]] && pass "cipi-server-data fits IAM's 6144 characters" || fail "data policy too big"
jq -e '[.Statement[] | select(.Sid == "Databases" or .Sid == "Caches") | .Resource[]]
       | all(test(":(db|subgrp|snapshot|replicationgroup|cluster|subnetgroup|user|usergroup):cipi-\\*$") or test(":(og|pg|parametergroup):default\\*$"))' <<< "$D" >/dev/null \
    && pass "RDS and ElastiCache: cipi-* only (and the default groups)" || fail "data resources: $(jq -c '[.Statement[].Resource]' <<< "$D")"
jq -e '.Statement[] | select(.Sid == "Queues") | .Resource == "arn:aws:sqs:*:123456789012:*-cipi-*"' <<< "$D" >/dev/null && pass "SQS: *-cipi-* queues of the account" || fail "queues resource"
jq -e '[.Statement[] | select(.Action | any(test("Delete|Revoke|Disassociate"))) | select((.Resource | type) == "string" and .Resource == "*")]
       | all(.Condition.StringLike["ec2:ResourceTag/cipi:server"] == "i-*")' <<< "$D" >/dev/null \
    && pass "network deleted only where a Cipi server tagged it" || fail "network deletes"
jq -e '.Statement[] | select(.Sid == "ServiceRoles") | .Condition.StringLike["iam:AWSServiceName"] == ["rds.amazonaws.com", "elasticache.amazonaws.com"]' <<< "$D" >/dev/null \
    && jq -e '[.Statement[].Action[]] | map(select(startswith("iam:"))) == ["iam:CreateServiceLinkedRole"]' <<< "$D" >/dev/null \
    && pass "IAM: the service-linked roles of RDS and ElastiCache, nothing else" || fail "iam in data policy"
B=$(_aws_policy_boundary)
jq -e '.Statement[] | select(.Sid == "AppQueues") | (.Resource == "arn:aws:sqs:*:*:*-cipi-*") and (.Action | all(startswith("sqs:")) and (index("sqs:CreateQueue") == null) and (index("sqs:DeleteQueue") == null))' <<< "$B" >/dev/null \
    && pass "boundary: the apps use *-cipi-* queues, never create or delete one" || fail "boundary AppQueues"
P=$(_aws_policy_app 123456789012 eu-south-1 "" "" shop "default,pdf")
[[ "$(jq -c '[.Statement[] | select(.Sid == "Queues") | .Resource[]]' <<< "$P")" == '["arn:aws:sqs:eu-south-1:123456789012:default-cipi-shop","arn:aws:sqs:eu-south-1:123456789012:default-cipi-shop-dlq","arn:aws:sqs:eu-south-1:123456789012:pdf-cipi-shop","arn:aws:sqs:eu-south-1:123456789012:pdf-cipi-shop-dlq"]' ]] \
    && pass "an app's policy: its queues and their dead-letter queues" || fail "app policy: $P"
[[ "$(_aws_policy_app 123456789012 eu-south-1 x.com "" | jq '[.Statement[] | select(.Sid == "Queues")] | length')" == 0 ]] && pass "no queues: no SQS" || fail "sqs without queues"
( _aws_identity_doc() { echo '{"accountId":"123456789012","region":"eu-south-1","instanceId":"i-0abc"}'; }; _aws_policy_cmd --json ) > "${TMP}/p.json" 2>&1 \
    && jq -e '.server_data_policy_name == "cipi-server-data" and (.server_data_policy.Statement | length) == 10' "${TMP}/p.json" >/dev/null \
    && pass "policy --json: the data policy" || fail "policy json: $(head -c 300 "${TMP}/p.json")"
( _aws_identity_doc() { echo '{"accountId":"123456789012","region":"eu-south-1","instanceId":"i-0abc"}'; }; _aws_policy_cmd ) > "${TMP}/p.txt" 2>&1
grep -q 'name it cipi-server-data' "${TMP}/p.txt" && grep -q 'attach cipi-server (and cipi-server-lambda, cipi-server-data)' "${TMP}/p.txt" && pass "policy: how to create and attach it" || fail "policy text"

echo "--- names"
jq -n '{account: "123456789012", region: "eu-south-1", instance: "i-0123456789abcdef0"}' > "${CIPI_CONFIG}/aws.json"
LONG=abcdefghijklmnopqrstuvwxyz012345
[[ "$(_awsd_sid)" == 0123456789abcdef0 ]] && pass "server id: the instance's" || fail "sid $(_awsd_sid)"
for kind in database cache; do
    id=$(_awsd_id_for "$kind" "$LONG" true mariadb)
    _awsd_id_ok "$id" && (( ${#id} <= 40 )) && pass "dedicated ${kind} id ${id} (${#id} ≤ 40)" || fail "id ${id}"
done
[[ "$(_awsd_id_for database x false mariadb)" == cipi-0123456789abcdef0-db && "$(_awsd_id_for database x false postgres)" == cipi-0123456789abcdef0-pg \
   && "$(_awsd_id_for cache x false valkey)" == cipi-0123456789abcdef0-cache ]] && pass "shared ids: one per server (and engine family)" || fail "shared ids"
U=$(_awsd_cache_user_id "$LONG"); (( ${#U} <= 40 )) && [[ "$U" =~ ^cipi-01234567- ]] && pass "Valkey user id ${U} (≤ 40)" || fail "user id ${U}"
[[ "$(_awsd_access shop true)" == 'on ~cipi_shop:* &cipi_shop:* +@all -@dangerous' && "$(_awsd_access shop false)" == 'on ~* &* +@all' ]] \
    && pass "access: the app's keys and channels on a shared cache, everything on its own" || fail "access strings"
_awsd_queue_ok default && _awsd_queue_ok pdf-high_1 && ! _awsd_queue_ok Pdf && ! _awsd_queue_ok "$(printf 'q%.0s' {1..37})" && pass "queue names" || fail "queue names"
[[ "$(_awsd_q_name pdf shop)" == pdf-cipi-shop ]] && pass "queue pdf of shop: pdf-cipi-shop (SQS_SUFFIX)" || fail "q name"

echo "--- what the apps read"
app_kind() { case "$1" in sym*) echo symfony ;; wp*) echo wordpress ;; *) echo laravel ;; esac; }
app_get() { case "$2" in horizon) [[ "$1" == hz ]] && echo true ;; *) echo "" ;; esac; }
_env_read_key() { [[ -f "$1" ]] && grep -m1 "^$2=" "$1" | cut -d= -f2- ; }
_aws_env_file() { printf '%s/%s.env\n' "$TMP" "$1"; }
_awsd_rel() { echo "${TMP}/rel-$1"; }
_aws_region() { echo eu-south-1; }; _aws_account() { echo 123456789012; }
printf 'DB_CONNECTION=mariadb\nDB_URL=mysql://x@127.0.0.1/y\n' > "${TMP}/lar.env"
mkdir -p "${TMP}/rel-lar10"; echo '{"packages":[{"name":"laravel/framework","version":"v10.48.2"}]}' > "${TMP}/rel-lar10/composer.lock"
jq -n '{
  "cipi-x-db": {kind: "database", engine: "mariadb", version: "11.4.5", endpoint: "db.rds", port: 3306},
  "cipi-x-pg": {kind: "database", engine: "postgres", version: "16.8", endpoint: "pg.rds", port: 5432},
  "cipi-x-cache": {kind: "cache", endpoint: "ec.cache", port: 6379}}' | jq '{instances: .}' > "${CIPI_CONFIG}/aws-data.json"
jq -n '{
  lar: {aws: {database: {instance: "cipi-x-db", name: "lar", user: "lar", password: "p1", attached: true},
              cache: {instance: "cipi-x-cache", user: "lar", password: "p2", prefix: "cipi_lar:", sessions: true, attached: true},
              queues: {names: ["default", "pdf"], attached: true}}},
  lar10: {aws: {cache: {instance: "cipi-x-cache", user: "lar10", password: "p", prefix: "cipi_lar10:", attached: true}}},
  hz: {aws: {cache: {instance: "cipi-x-cache", user: "hz", password: "p", prefix: "cipi_hz:", attached: true}}},
  sympg: {aws: {database: {instance: "cipi-x-pg", name: "sympg", user: "sympg", password: "p/1", attached: true},
                queues: {names: ["pdf-high"], attached: true}}},
  wp: {aws: {database: {instance: "cipi-x-db", name: "wp", user: "wp", password: "p", attached: true}}},
  off: {aws: {database: {instance: "cipi-x-db", name: "off", user: "off", password: "p", attached: false}}}
}' > "${CIPI_CONFIG}/apps.json"
E=$(_awsd_env_lines lar laravel AKIA0 'se/cr+t')
want='DB_CONNECTION=mariadb
DB_HOST=db.rds
DB_PORT=3306
DB_DATABASE=lar
DB_USERNAME=lar
DB_PASSWORD=p1
MYSQL_ATTR_SSL_CA=/usr/local/share/cipi/rds-ca.pem
DB_URL=
REDIS_URL=tls://lar:p2@ec.cache:6379
REDIS_HOST=ec.cache
REDIS_PORT=6379
REDIS_USERNAME=lar
REDIS_PASSWORD=p2
REDIS_PREFIX=cipi_lar:
CACHE_STORE=redis
SESSION_DRIVER=redis
QUEUE_CONNECTION=sqs
SQS_PREFIX=https://sqs.eu-south-1.amazonaws.com/123456789012
SQS_QUEUE=default
SQS_SUFFIX=-cipi-lar'
[[ "$E" == "$want" ]] && pass "Laravel: DB (connection kept, URL emptied), Redis over TLS with its prefix, sessions, SQS" || fail "laravel lines: $(diff <(echo "$want") <(echo "$E"))"
E10=$(_awsd_env_lines lar10 laravel "" "")
grep -qx 'CACHE_DRIVER=redis' <<< "$E10" && ! grep -q SESSION_DRIVER <<< "$E10" && pass "Laravel 10: CACHE_DRIVER; sessions stay" || fail "laravel 10"
grep -qx 'HORIZON_PREFIX=cipi_hz:horizon:' <<< "$(_awsd_env_lines hz laravel "" "")" && pass "Horizon: its prefix inside the app's" || fail "horizon prefix"
E=$(_awsd_env_lines sympg symfony AKIA0 'se/cr+t')
grep -qx 'DATABASE_URL=postgresql://sympg:p/1@pg.rds:5432/sympg?serverVersion=16&charset=utf8&sslmode=require' <<< "$E" \
    && grep -qx 'MESSENGER_TRANSPORT_DSN=https://sqs.eu-south-1.amazonaws.com/123456789012/pdf-high-cipi-sympg?access_key=AKIA0&secret_key=se%2Fcr%2Bt&auto_setup=false' <<< "$E" \
    && grep -q '^SQS_PDF_HIGH_DSN=' <<< "$E" && pass "Symfony: DATABASE_URL (PostgreSQL), Messenger DSNs, secret percent-encoded" || fail "symfony lines: $E"
[[ "$(_awsd_env_lines wp wordpress "" "")" == $'DB_HOST=db.rds:3306\nDB_NAME=wp\nDB_USER=wp\nDB_PASSWORD=p' ]] && pass "WordPress: DB_HOST host:port" || fail "wp lines"
[[ -z "$(_awsd_env_lines off laravel "" "")" ]] && pass "not in use: nothing" || fail "off lines"
grep -q 'MYSQL_ATTR_SSL_CA' <<< "$(_awsd_env_lines lar laravel AKIA0 x)" && ! grep -q 'MYSQL_ATTR' <<< "$(_awsd_env_lines sympg symfony A x)" && pass "TLS CA for Laravel on MariaDB/MySQL" || fail "ca lines"

echo "--- workers"
_worker_queue_connection() { vault_read apps.json | jq -r --arg a "$1" --arg q "$2" 'if ((.[$a].aws.queues.attached // false) and ((.[$a].aws.queues.names // []) | index($q)) != null) then "sqs" else "database" end'; }
grep -q '_worker_queue_connection "\$app" "\$queue"' "${LIB}/common.sh" && grep -q 'artisan queue:work ${conn} --sleep=3' "${LIB}/common.sh" \
    && pass "a new worker asks which connection" || fail "worker writer"
[[ "$(_worker_queue_connection lar pdf)" == sqs && "$(_worker_queue_connection lar emails)" == database && "$(_worker_queue_connection wp default)" == database ]] \
    && pass "sqs for a queue on SQS, database otherwise" || fail "connection"

echo "--- Lambda"
mkdir -p "${TMP}/rel/app"; echo '<?php' > "${TMP}/rel/app/x.php"; printf -- '-----BEGIN CERTIFICATE-----\nX\n-----END CERTIFICATE-----\n' > "${TMP}/ca.pem"
python3 -I "${LIB}/cipi-serverless.py" package "${TMP}/rel" "${TMP}/p.zip" --ext redis --ca "${TMP}/ca.pem" .cipi-rds-ca.pem > "${TMP}/pk.json" \
    && unzip -p "${TMP}/p.zip" .cipi-rds-ca.pem | grep -q 'BEGIN CERTIFICATE' && unzip -p "${TMP}/p.zip" php/conf.d/zz-cipi.ini | grep -q 'extension=redis' \
    && pass "the RDS CA in the package, next to the extensions" || fail "package: $(cat "${TMP}/pk.json")"
python3 -I "${LIB}/cipi-serverless.py" package "${TMP}/rel" "${TMP}/p2.zip" > /dev/null && ! unzip -l "${TMP}/p2.zip" | grep -q rds-ca && pass "without it: no CA" || fail "package without CA"
grep -q 'MYSQL_ATTR_SSL_CA: ("/var/task/" + \$pca)' "${LIB}/serverless.sh" && grep -q 'SLS_PACKAGE_CA=".cipi-rds-ca.pem"' "${LIB}/serverless.sh" \
    && pass "on Lambda MYSQL_ATTR_SSL_CA is the packaged CA" || fail "lambda CA mapping"
grep -q '_aws_policy_app "\$acct" "\$region" "\$md" "\$bk" "\$app" "\$qs"' "${LIB}/serverless.sh" && pass "the functions' role reaches the app's queues" || fail "lambda role queues"
grep -q '_awsd_sg_sync' "${LIB}/serverless.sh" && pass "serverless setup and uninstall let the functions in, and out" || fail "sg sync hook"

echo "--- backups"
grep -q 'if rds=$(_db_on_rds "$engine" "$name"); then _db_dump_rds' "${LIB}/db.sh" && grep -q '_awsd_db_restore_app "\$rds" "\$file"' "${LIB}/db.sh" \
    && pass "dumps and restores of a database on RDS go there" || fail "db hooks"

echo "--- cipi.yml"
awk '/<<'"'"'CIPIYAMLPY'"'"'/{f=1;next} /^CIPIYAMLPY$/{f=0} f' "${LIB}/yml.sh" > "${TMP}/yamlval.py"
yv() { printf '%s\n' "$@" > "${TMP}/c.yml"; python3 -I "${TMP}/yamlval.py" "${TMP}/c.yml" myapp; }
OUT=$(yv 'version: 1' 'aws:' '  database: true' '  cache:' '    sessions: true' '  queues: [default, pdf, default]')
jq -e '.ok and .data.aws == {database: {dedicated: false, class: "db.t4g.micro"}, cache: {dedicated: false, class: "cache.t4g.micro", sessions: true}, queues: ["default", "pdf"]}' <<< "$OUT" >/dev/null \
    && pass "database, cache and queues accepted, normalised" || fail "valid: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  database:' '    dedicated: true' '    class: db.m7g.large')
jq -e '.ok and .data.aws.database == {dedicated: true, class: "db.m7g.large"}' <<< "$OUT" >/dev/null && pass "a dedicated instance of a class" || fail "dedicated: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  database: false' '  cache: false')
jq -e '.ok and .data.aws == {}' <<< "$OUT" >/dev/null && pass "false: not declared" || fail "false: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  database:' '    class: m7g.large' '  cache:' '    sessions: yes please' '  queues: [Bad!]')
jq -e '(.ok | not) and (.errors | any(test("aws.database.class"))) and (.errors | any(test("aws.cache.sessions"))) and (.errors | any(test("aws.queues\\[0\\]")))' <<< "$OUT" >/dev/null \
    && pass "bad class, sessions, queue refused" || fail "invalid: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  queues: [a, b, c, d, e, f, g, h, i, j, k]')
jq -e '(.ok | not) and (.errors | any(test("at most 10 queues")))' <<< "$OUT" >/dev/null && pass "at most 10 queues" || fail "11 queues: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  queues: [default]')
jq -e '(.ok | not) and (.errors | any(test("serverless.queues: not available yet")))' <<< "$OUT" >/dev/null && pass "serverless.queues still refused (Lambda workers come later)" || fail "serverless queues: $OUT"

echo "--- command, help, completion, panel"
grep -q 'database|db) _awsd_db_cmd' "${LIB}/aws.sh" && grep -q 'instances) _awsd_instances_cmd' "${LIB}/aws.sh" && pass "cipi aws database|cache|queues|instances" || fail "dispatch"
grep -q 'cipi aws database <app> on' "${ROOT}/cipi" && grep -q 'cipi aws instances destroy <id> --confirm=<id>' "${ROOT}/cipi" && pass "help" || fail "help"
grep -q 'database|cache|queues) sub="on off status destroy"' "${LIB}/completion.sh" && pass "completion" || fail "completion"
SUD="${LIB}/cipi-api-sudoers.sh"
for c in "aws database *" "aws cache *" "aws queues *" "aws instances" "aws instances --json"; do
    grep -qF "/usr/local/bin/cipi ${c}, " "$SUD" && pass "sudoers: cipi ${c}" || fail "sudoers misses cipi ${c}"
done
grep -qF "cipi aws instances destroy" "$SUD" && fail "the panel may delete an instance" || pass "sudoers: no instances destroy"
[[ "$(grep -c '_aws_refuse_panel "' "${LIB}/aws-data.sh")" == 4 ]] && pass "destroy (database, cache, queues) and instances destroy refuse www-data" || fail "panel refusals"
if command -v visudo >/dev/null 2>&1; then
    sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "$SUD" | sed '1d;$d' > "${TMP}/sudoers"
    visudo -cf "${TMP}/sudoers" >/dev/null 2>&1 && pass "the panel's whitelist passes visudo" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -2)"
fi
grep -q '^### Added — `cipi aws database|cache|queues`' "${ROOT}/CHANGELOG.md" && pass "changelog" || fail "changelog"

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
