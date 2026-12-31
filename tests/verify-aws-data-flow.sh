#!/bin/bash
# Cipi — RDS, ElastiCache and SQS for an app, end to end against a stand-in
# AWS CLI (tests/fixtures/fake-aws.py) and stand-in database clients, with
# real app users:
#  - the data network: two private /27 in two zones, a route table with no
#    way out, a security group open to this server (and the Lambda subnet
#    when there is one) on the ports in use only;
#  - database on (Laravel, shared instance): the RDS instance is encrypted,
#    private, protected; the app's database and user; maintenance around the
#    copy; DEFINERs stripped; .env switched, and back byte for byte on off;
#    a second on refuses to copy over data without --replace; backups and
#    restores of that database go to RDS;
#  - PostgreSQL (its own shared instance) and WordPress (DB_HOST host:port);
#  - a server without a database server: an empty database on RDS, data in
#    SQLite or elsewhere never left behind without --no-copy, its backups and
#    its snapshot from RDS, and off back to what the app had;
#  - cache on (shared: a user that reaches its prefix only; dedicated: all),
#    --no-wait then the same command again; sessions;
#  - queues on: refused without the boundary statement; queues with their
#    dead-letter queue; the app's IAM policy names them; QUEUE_CONNECTION;
#    the Laravel workers of those queues read SQS; Symfony's DSNs;
#  - cipi.yml: plan actions and blockers (auto, left out database);
#  - destroy: refused while in use; last dump; instances destroy with a
#    final snapshot; uninstall tears the network down.
# Needs root, useradd, sudo, jq, perl, python3, openssl, curl — a throwaway
# container: it creates eight users (dlar dsym dwp dpg dcus dlite dnew dfar)
# and removes them.
# Run from repo root: bash tests/verify-aws-data-flow.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(id -u)" -ne 0 ]] || ! command -v useradd >/dev/null 2>&1 || ! command -v sudo >/dev/null 2>&1; then
    echo "  (skipped: needs root, useradd and sudo — run it in a throwaway container)"; exit 0
fi
for c in jq perl python3 openssl curl gzip; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
USERS=(dlar dsym dwp dpg dcus dlite dnew dfar)
CREATED=()   # only the users this run made are removed
cleanup() {
    local u
    for u in "${CREATED[@]}"; do id "$u" &>/dev/null && userdel -r "$u" &>/dev/null; done
    if [[ -n "${KEEP_TMP:-}" ]]; then echo "  (kept: ${TMP})"; else rm -rf "${TMP:?}"; fi
}
trap cleanup EXIT
for u in "${USERS[@]}"; do
    id "$u" &>/dev/null && { echo "  (user $u exists already: not touching it)"; exit 1; }
    useradd -m -d "/home/${u}" -s /bin/bash "$u" || exit 1
    CREATED+=("$u")
    mkdir -p "/home/${u}/shared"; chown -R "${u}:${u}" "/home/${u}"
done

export FAKE_AWS_STATE="${TMP}/aws"; mkdir -p "$FAKE_AWS_STATE" "${TMP}/bin"
cp "${ROOT}/tests/fixtures/fake-aws.py" "${TMP}/bin/aws"; chmod 755 "${TMP}/bin/aws"
echo '{"users": {}, "identities": {}, "buckets": {}}' > "${FAKE_AWS_STATE}/state.json"

# Stand-in database clients: they log every call (and what reaches their
# stdin) and answer what lib/aws-data.sh asks.
export DBSTUB="${TMP}/db"; mkdir -p "$DBSTUB"; echo 0 > "${DBSTUB}/rds-tables"
cat > "${TMP}/bin/mariadb" <<'PY'
#!/usr/bin/env python3
import json, os, sys
d = os.environ["DBSTUB"]
args = sys.argv[1:]
if "--version" in args:
    print("mariadb from 11.4.7-MariaDB, client 15.2 for debian-linux-gnu (x86_64)"); sys.exit(0)
conf = {}
for a in args:
    if a.startswith("--defaults-extra-file="):
        for line in open(a.split("=", 1)[1]):
            if "=" in line:
                k, v = line.strip().split("=", 1)
                conf[k] = v.strip('"')
sql = args[args.index("-e") + 1] if "-e" in args else None
pos = [a for a in args if not a.startswith("-") and (args.index(a) == 0 or args[args.index(a) - 1] not in ("-e", "-u"))]
db = pos[-1] if pos else ""
host = conf.get("host", "local")
data = None if sql is not None else sys.stdin.read()
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write(json.dumps({"prog": "mariadb", "host": host, "user": conf.get("user", "root"), "db": db,
                        "ssl_ca": conf.get("ssl-ca"), "sql": sql, "stdin": (data or "")[:2000]}) + "\n")
if data is not None:
    open(os.path.join(d, "restored-%s-%s.sql" % (host.split(".")[0], db)), "w").write(data)
    sys.exit(0)
s = sql or ""
if "VERSION()" in s:
    print("11.4.5-MariaDB-ubu2404")
elif "COUNT(*) FROM information_schema.tables" in s:
    print(open(os.path.join(d, "rds-tables")).read().strip())
elif "SELECT table_name" in s:
    print("users\njobs\ntelescope_entries")
elif s.strip() == "SELECT 1":
    print(1)
PY
chmod 755 "${TMP}/bin/mariadb"; cp "${TMP}/bin/mariadb" "${TMP}/bin/mysql"
cat > "${TMP}/bin/mysqldump" <<'PY'
#!/usr/bin/env python3
import json, os, sys
d = os.environ["DBSTUB"]
conf = {}
for a in sys.argv[1:]:
    if a.startswith("--defaults-extra-file="):
        for line in open(a.split("=", 1)[1]):
            if "=" in line:
                k, v = line.strip().split("=", 1)
                conf[k] = v.strip('"')
host = conf.get("host", "local")
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write(json.dumps({"prog": "mysqldump", "host": host, "user": conf.get("user", "root"), "args": sys.argv[1:]}) + "\n")
if host == "local":
    print("DROP TABLE IF EXISTS `users`;\nCREATE TABLE `users` (id int);\n"
          "/*!50003 CREATE*/ /*!50017 DEFINER=`root`@`localhost`*/ /*!50003 TRIGGER t BEFORE INSERT ON users FOR EACH ROW SET @x = 1 */;;\n"
          "INSERT INTO `users` VALUES (1,'DEFINER=`a`@`b`');")
else:
    print("-- dump of %s from %s\nCREATE TABLE `users` (id int);" % (sys.argv[-1], host))
PY
chmod 755 "${TMP}/bin/mysqldump"
cat > "${TMP}/bin/psql" <<'PY'
#!/usr/bin/env python3
import json, os, sys
d = os.environ["DBSTUB"]
a = sys.argv[1:]
def opt(n):
    return a[a.index(n) + 1] if n in a else ""
sql = opt("-c") or None
host = opt("-h") or "local"
db = opt("-d")
data = None if sql is not None else sys.stdin.read()
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write(json.dumps({"prog": "psql", "host": host, "user": opt("-U"), "db": db, "sql": sql,
                        "sslmode": os.environ.get("PGSSLMODE"), "stdin": (data or "")[:2000]}) + "\n")
if data is not None:
    open(os.path.join(d, "restored-%s-%s.sql" % (host.split(".")[0], db)), "w").write(data)
    sys.exit(0)
s = sql or ""
if "server_version" in s:
    print("16.6 (Ubuntu 16.6-1.pgdg24.04+1)")
elif "FROM pg_database" in s:
    print("1" if os.path.exists(os.path.join(d, "pg-db-" + s.split("'")[1])) else "")
elif s.startswith("CREATE DATABASE"):
    open(os.path.join(d, "pg-db-" + s.split('"')[1]), "w").close()
elif "count(*) FROM information_schema.tables" in s:
    print(0)
PY
chmod 755 "${TMP}/bin/psql"
cat > "${TMP}/bin/pg_dump" <<'SH'
#!/bin/bash
[[ "$1" != --version ]] || { echo "pg_dump (PostgreSQL) 17.2 (Ubuntu 17.2-1)"; exit 0; }
echo "{\"prog\":\"pg_dump\",\"args\":\"$*\"}" >> "${DBSTUB}/calls.log"
printf -- '-- pg dump of %s\nCREATE TABLE users (id int);\n' "${!#}"
SH
chmod 755 "${TMP}/bin/pg_dump"
export PATH="${TMP}/bin:${PATH}"

printf -- '-----BEGIN CERTIFICATE-----\nMIIfake\n-----END CERTIFICATE-----\n' > "${TMP}/ca-src.pem"
export AWSD_CA_FILE="${TMP}/share/rds-ca.pem" AWSD_CA_URL="file://${TMP}/ca-src.pem"
export AWSD_DUMPS="${TMP}/dumps" AWSD_SUPERVISOR="${TMP}/supervisor" AWSD_POLL=0 AWSD_WAIT=30
mkdir -p "$AWSD_SUPERVISOR"

CIPI_LIB="${ROOT}/lib"; CIPI_CONFIG="${TMP}/etc"; CIPI_LOG="${TMP}/log"
mkdir -p "$CIPI_CONFIG" "$CIPI_LOG"; chmod 700 "$CIPI_CONFIG"
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" || { echo "common.sh does not load"; exit 1; }
openssl rand -hex 32 > "${CIPI_CONFIG}/.vault_key"; chmod 600 "${CIPI_CONFIG}/.vault_key"
# shellcheck source=/dev/null
source "${CIPI_LIB}/aws.sh"
_awsd_libs
hostname() { echo testhost; }
NOSERVER=false   # true: a server without a database server
db_engine_is_installed() { [[ "$NOSERVER" == false ]]; }
db_database_exists() { [[ "$NOSERVER" == false && "$2" != nodb ]]; }
MAINT="${TMP}/maintenance.log"
_awsd_down() { echo "down $1" >> "$MAINT"; }
_awsd_up()   { echo "up $1" >> "$MAINT"; }

jq -n '{
  dlar: {domain: "lar.example.com", php: "8.4", user: "dlar"},
  dsym: {domain: "sym.example.com", php: "8.4", custom: "true", framework: "symfony", user: "dsym"},
  dwp:  {domain: "wp.example.com",  php: "8.4", custom: "true", framework: "wordpress", docroot: "", user: "dwp"},
  dpg:  {domain: "pg.example.com",  php: "8.4", engine: "pgsql", user: "dpg"},
  dcus: {domain: "cus.example.com", php: "8.4", custom: "true", user: "dcus"}
}' | vault_write apps.json
jq -n '{db_root_password: "rootpw", db_default_engine: "mariadb", db_engines: {mariadb: {installed: true, port: 3306}, pgsql: {installed: true, port: 5432, root_password: "pgroot"}}}' | vault_write server.json
jq -n '{account: "123456789012", region: "eu-south-1", instance: "i-0abc", role: "cipi-server"}' | vault_write aws.json

fake() { jq "$1" "${FAKE_AWS_STATE}/state.json"; }
cfgd() { vault_read aws-data.json | jq "$@"; }
st()   { vault_read apps.json | jq "$@"; }
sqlog() { jq -c "$1" "${DBSTUB}/calls.log"; }
run() { ( "$@" ) > "${TMP}/out" 2>&1; }
put_env() {   # <app> — .env from stdin, the app's file
    cat > "/home/$1/shared/.env"; chown "$1:$1" "/home/$1/shared/.env"; chmod 640 "/home/$1/shared/.env"
    cp "/home/$1/shared/.env" "${TMP}/$1.orig"
}

put_env dlar <<'EOF'
APP_NAME=Lar
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=dlar
DB_USERNAME=dlar
DB_PASSWORD=localpw
REDIS_HOST=127.0.0.1
REDIS_PASSWORD=valkeypw
REDIS_PORT=6379
CACHE_STORE=database
SESSION_DRIVER=file
QUEUE_CONNECTION=database
EOF
put_env dsym <<'EOF'
APP_ENV=prod
DATABASE_URL="mysql://dsym:x@127.0.0.1:3306/dsym?serverVersion=11.4.5-MariaDB"
REDIS_HOST=127.0.0.1
REDIS_PASSWORD=valkeypw
REDIS_PORT=6379
REDIS_URL=redis://${REDIS_PASSWORD}@${REDIS_HOST}:${REDIS_PORT}
MESSENGER_TRANSPORT_DSN=doctrine://default
EOF
put_env dwp <<'EOF'
WP_ENV=production
DB_NAME=dwp
DB_USER=dwp
DB_PASSWORD=wplocal
DB_HOST=127.0.0.1:3306
DB_PREFIX=wp_
EOF
put_env dpg <<'EOF'
DB_CONNECTION=pgsql
DB_HOST=127.0.0.1
DB_PORT=5432
DB_DATABASE=dpg
DB_USERNAME=dpg
DB_PASSWORD=pglocal
EOF
cat > "${AWSD_SUPERVISOR}/dlar.conf" <<'EOF'
[program:dlar-worker-default]
process_name=%(program_name)s_%(process_num)02d
command=/usr/bin/php8.4 /home/dlar/current/artisan queue:work database --sleep=3 --tries=3 --max-time=3600 --queue=default
user=dlar

[program:dlar-worker-emails]
process_name=%(program_name)s_%(process_num)02d
command=/usr/bin/php8.4 /home/dlar/current/artisan queue:work database --sleep=3 --tries=3 --max-time=3600 --queue=emails
user=dlar
EOF

echo "=== AWS data flow ==="
echo "--- refusals"
run _awsd_db_cmd dcus on && fail "a custom app accepted" || { grep -q "wired into Laravel, Symfony and WordPress" "${TMP}/out" && pass "custom app refused" || fail "custom: $(cat "${TMP}/out")"; }
run _awsd_cache_cmd dwp on && fail "WordPress cache accepted" || pass "ElastiCache refused for WordPress"
run _awsd_db_cmd dlar on --class=t4g.micro && fail "bad class accepted" || pass "invalid class refused"
run _awsd_db_cmd dsym on && fail "Symfony copy without --force" || { grep -q "no maintenance\|cannot put it in maintenance" "${TMP}/out" && pass "Symfony: copying needs --force" || fail "symfony: $(cat "${TMP}/out")"; }
run _awsd_queues_cmd dlar on --names=Bad! && fail "bad queue accepted" || pass "invalid queue name refused"
run _awsd_queues_cmd dlar on --names=default && fail "queues without the boundary statement" \
    || { grep -q "no AppQueues statement" "${TMP}/out" && [[ "$(fake '.queues | length')" == 0 ]] && pass "queues: the boundary must have AppQueues first, nothing created" || fail "boundary: $(cat "${TMP}/out")"; }
[[ "$(fake '.subnets | length')" == 0 && "$(fake '.dbs | length')" == 0 ]] && pass "nothing created by the refusals" || fail "created: $(fake '{subnets, dbs}')"

echo "--- database on: Laravel, shared"
run _awsd_db_cmd dlar on && pass "database on" || fail "database on: $(cat "${TMP}/out")"
S1=$(cfgd -r '.net.subnets["eu-south-1a"]'); S2=$(cfgd -r '.net.subnets["eu-south-1b"]')
[[ "$(fake ".subnets[\"$S1\"].az")" == '"eu-south-1a"' && "$(fake ".subnets[\"$S2\"].az")" == '"eu-south-1b"' ]] \
    && fake ".subnets[\"$S1\"].cidr" | grep -q '/27' && pass "two private /27 subnets in two zones" || fail "subnets: $(fake '.subnets')"
RT=$(cfgd -r '.net.route_table')
[[ "$(fake ".rtbs[\"$RT\"].routes | length")" == 0 && "$(fake ".rtbs[\"$RT\"].assoc | length")" == 2 ]] && pass "their route table has no way out" || fail "rtb: $(fake '.rtbs')"
SG=$(cfgd -r '.net.sg')
[[ "$(fake ".sgs[\"$SG\"].ingress | map(.[0] | {p: .FromPort, c: .IpRanges[0].CidrIp}) | sort_by(.p)")" == "$(jq -n '[{p: 3306, c: "172.31.5.10/32"}]')" ]] \
    && pass "security group: 3306 from this server only" || fail "sg: $(fake ".sgs[\"$SG\"]")"
DB=cipi-0abc-db
fake ".dbs[\"$DB\"] | (.engine == \"mariadb\") and (.version == \"11.4.5\") and (.class == \"db.t4g.micro\") and .encrypted and .protected
    and (.public | not) and .backups == 7 and .subnet_group == \"cipi-0abc\" and .sgs == [\"$SG\"] and .tags[\"cipi:server\"] == \"i-0abc\"" | grep -q true \
    && pass "RDS ${DB}: MariaDB 11.4 as the server, encrypted, private, protected, 7 days of backups" || fail "rds: $(fake '.dbs')"
fake '.db_subnet_groups["cipi-0abc"].subnets | length' | grep -qx 2 && pass "subnet group over both zones" || fail "subnet group: $(fake '.db_subnet_groups')"
MPW=$(cfgd -r ".instances[\"$DB\"].master_password")
[[ "$(fake ".dbs[\"$DB\"].password")" == "\"$MPW\"" && ${#MPW} == 48 ]] && pass "master password: the vault's" || fail "master password"
sqlog "select(.host | startswith(\"$DB\")) | .sql // empty" | grep -q "CREATE USER IF NOT EXISTS 'dlar'@'%'" \
    && sqlog "select(.host | startswith(\"$DB\")) | .ssl_ca" | grep -q "$AWSD_CA_FILE" && pass "database and user dlar on RDS, over TLS with the RDS CA" || fail "sql: $(cat "${DBSTUB}/calls.log")"
[[ -s "$AWSD_CA_FILE" && "$(stat -c %a "$AWSD_CA_FILE")" == 644 ]] && pass "RDS CA installed, readable by the apps" || fail "ca: $(ls -l "$AWSD_CA_FILE" 2>&1)"
R="${DBSTUB}/restored-${DB}-dlar.sql"
[[ -f "$R" ]] && grep -q 'CREATE TABLE `users`' "$R" && ! grep -q '/\*!50017 DEFINER' "$R" && grep -q "'DEFINER=\`a\`@\`b\`'" "$R" \
    && pass "copied: DEFINER gone from the trigger, data untouched" || fail "restore: $(cat "$R" 2>&1)"
[[ "$(cat "$MAINT")" == $'down dlar\nup dlar' ]] && pass "maintenance around the copy" || fail "maintenance: $(cat "$MAINT")"
L=/home/dlar/shared/.env; PW=$(st -r '.dlar.aws.database.password')
grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com" "$L" && grep -qx 'DB_CONNECTION=mysql' "$L" && grep -qx 'DB_DATABASE=dlar' "$L" \
    && grep -qx "DB_PASSWORD=${PW}" "$L" && grep -qx "MYSQL_ATTR_SSL_CA=${AWSD_CA_FILE}" "$L" && [[ ${#PW} == 48 ]] \
    && pass ".env: RDS host, its own password, TLS CA, DB_CONNECTION kept" || fail ".env: $(cat "$L")"
[[ "$(stat -c %U "$L")" == dlar ]] && pass ".env still the app's file" || fail "owner"
_update_apps_public
jq -e '.dlar.aws.database | (.instance == "cipi-0abc-db") and .attached and (has("password") | not)' "${CIPI_CONFIG}/apps-public.json" >/dev/null \
    && pass "apps-public.json: no password" || fail "apps-public: $(jq -c '.dlar.aws' "${CIPI_CONFIG}/apps-public.json")"
run _aws_status dlar --json && jq -e '.database.instance == "cipi-0abc-db" and .database.attached and .database.shared and .database.endpoint != null
    and (tostring | test("password|master") | not)' "${TMP}/out" >/dev/null && pass "status --json: the database, no password" || fail "status: $(cat "${TMP}/out")"
run _aws_status --json && jq -e '(.instances | length == 1) and .instances[0].apps == ["dlar"] and (tostring | test("master_password") | not)' "${TMP}/out" >/dev/null \
    && pass "server status: the instance and its app, no master password" || fail "server status: $(cat "${TMP}/out")"
run _awsd_db_cmd dlar on && grep -q "already uses" "${TMP}/out" && pass "on again: nothing to do" || fail "on again: $(cat "${TMP}/out")"

echo "--- backups and restores of that database: RDS"
: > "${DBSTUB}/calls.log"
db_dump_database mariadb dlar "${TMP}/b.sql.gz" && gzip -dc "${TMP}/b.sql.gz" | grep -q "from ${DB}" && pass "a backup dumps it from RDS" || fail "backup: $(gzip -dc "${TMP}/b.sql.gz" 2>&1)"
db_dump_database_ex mariadb dlar "${TMP}/b2.sql.gz" "telescope_*" && sqlog 'select(.prog == "mysqldump") | .args' | grep -q 'ignore-table=dlar.telescope_entries' \
    && pass "with the profile's excluded tables" || fail "excludes: $(cat "${DBSTUB}/calls.log")"
db_dump_database mariadb other "${TMP}/b3.sql.gz" 2>/dev/null; sqlog 'select(.prog == "mysqldump") | .host' | tail -n1 | grep -q local && pass "another database: still this server's" || fail "other db"
printf 'CREATE TABLE r (id int);\n' | gzip > "${TMP}/r.sql.gz"
db_restore_database mariadb dlar "${TMP}/r.sql.gz" >/dev/null 2>&1 && grep -q 'CREATE TABLE r' "${DBSTUB}/restored-${DB}-dlar.sql" && pass "a restore goes to RDS" || fail "restore route"

echo "--- off, and on again"
run _awsd_db_cmd dlar off && fail "off without --yes" || { grep -q "stays on RDS only" "${TMP}/out" && pass "off asks for --yes, and says why" || fail "off: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlar off --yes && cmp -s "$L" "${TMP}/dlar.orig" && pass "off: .env back byte for byte" || fail "off: $(diff "${TMP}/dlar.orig" "$L")"
[[ "$(fake ".dbs | has(\"$DB\")")" == true ]] && pass "the RDS database is kept" || fail "deleted by off"
echo 3 > "${DBSTUB}/rds-tables"
: > "$MAINT"
run _awsd_db_cmd dlar on && fail "copied over data on RDS" || { grep -q -- "--replace" "${TMP}/out" && [[ ! -s "$MAINT" ]] && pass "on again: refuses to copy over 3 tables without --replace" || fail "replace: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlar on --no-copy && grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com" "$L" && [[ ! -s "$MAINT" ]] \
    && pass "--no-copy: what RDS holds, no maintenance" || fail "no-copy: $(cat "${TMP}/out")"
echo 0 > "${DBSTUB}/rds-tables"

echo "--- security group and Lambda"
jq -n '{cidr: "172.31.255.192/26", subnet: "subnet-l"}' | vault_write serverless.json
_awsd_sg_sync && fake ".sgs[\"$SG\"].ingress | map(.[0].IpRanges[0].CidrIp)" | grep -q '172.31.255.192/26' && pass "the Lambda subnet let in" || fail "lambda rule: $(fake ".sgs[\"$SG\"]")"
rm -f "${CIPI_CONFIG}/serverless.json"
_awsd_sg_sync && ! fake ".sgs[\"$SG\"].ingress | map(.[0].IpRanges[0].CidrIp)" | grep -q '172.31.255.192/26' && pass "and out again with Lambda gone" || fail "lambda rule left"

echo "--- PostgreSQL and WordPress"
run _awsd_db_cmd dpg on && pass "database on (PostgreSQL)" || fail "pg on: $(cat "${TMP}/out")"
fake '.dbs["cipi-0abc-pg"] | (.engine == "postgres") and (.version == "16.8")' | grep -q true && pass "its own shared instance: PostgreSQL 16, the server's major" || fail "pg rds: $(fake '.dbs')"
sqlog 'select(.prog == "psql" and (.host | startswith("cipi-0abc-pg"))) | .sql // empty' | grep -q 'CREATE ROLE \\"dpg\\" LOGIN' \
    && sqlog 'select(.prog == "psql" and (.host | startswith("cipi-0abc-pg"))) | .sslmode' | grep -q verify-full && pass "role and database dpg, verify-full" || fail "pg sql: $(cat "${DBSTUB}/calls.log")"
grep -q 'DROP SCHEMA public CASCADE' "${DBSTUB}/restored-cipi-0abc-pg-dpg.sql" && grep -q 'pg dump of dpg' "${DBSTUB}/restored-cipi-0abc-pg-dpg.sql" \
    && grep -q '^COMMIT;' "${DBSTUB}/restored-cipi-0abc-pg-dpg.sql" && pass "restored in one transaction" || fail "pg restore"
grep -qx 'DB_CONNECTION=pgsql' /home/dpg/shared/.env && grep -qx 'DB_PORT=5432' /home/dpg/shared/.env && grep -qx 'DB_SSLMODE=require' /home/dpg/shared/.env \
    && pass ".env: pgsql, sslmode require" || fail "pg env: $(cat /home/dpg/shared/.env)"
fake ".sgs[\"$SG\"].ingress | map(.[0].FromPort) | sort" | grep -q 5432 && pass "5432 opened too" || fail "pg port"
run _awsd_db_cmd dwp on --force && grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com:3306" /home/dwp/shared/.env \
    && grep -qx 'DB_NAME=dwp' /home/dwp/shared/.env && ! grep -q MYSQL_ATTR /home/dwp/shared/.env \
    && pass "WordPress: DB_HOST host:port on the shared instance" || fail "wp: $(cat "${TMP}/out"; cat /home/dwp/shared/.env)"

echo "--- a server without a database server"
NOSERVER=true
vault_read apps.json | jq '. + {
  dlite: {domain: "lite.example.com", php: "8.4", engine: "mariadb", user: "dlite", db_at: "sqlite"},
  dnew:  {domain: "new.example.com",  php: "8.4", custom: "true", framework: "wordpress", docroot: "", user: "dnew"},
  dfar:  {domain: "far.example.com",  php: "8.4", engine: "pgsql", user: "dfar", db_at: "external"}}' > "${TMP}/apps.new" && vault_write apps.json < "${TMP}/apps.new"
mkdir -p /home/dlite/shared/storage; : > /home/dlite/shared/storage/database.sqlite; chown -R dlite:dlite /home/dlite/shared
printf 'DB_CONNECTION=sqlite\nDB_DATABASE=/home/dlite/shared/storage/database.sqlite\nCACHE_STORE=redis\n' | put_env dlite
printf 'WP_ENV=production\nDB_PREFIX=wp_\n' | put_env dnew
printf 'DB_CONNECTION=pgsql\nDB_HOST=pg.example.com\nDB_PORT=5432\nDB_DATABASE=main\nDB_USERNAME=u\nDB_PASSWORD=hush1234\n' | put_env dfar
LE=/home/dlite/shared/.env
: > "$MAINT"; : > "${DBSTUB}/calls.log"
run _awsd_db_cmd dlite on && grep -q "has no data yet, and this server no" "${TMP}/out" && grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com" "$LE" && grep -qx 'DB_CONNECTION=mysql' "$LE" && grep -qx 'DB_DATABASE=dlite' "$LE" \
    && pass "a new app on SQLite: an empty database on RDS, in its .env" || fail "dlite on: $(cat "${TMP}/out" "$LE")"
[[ ! -s "$MAINT" ]] && [[ -z "$(sqlog 'select(.prog == "mysqldump")')" ]] && grep -q "sudo cipi deploy dlite" "${TMP}/out" && pass "nothing copied, no maintenance; the next step is said" || fail "dlite copy: $(cat "${TMP}/out" "${DBSTUB}/calls.log")"
[[ "$(st -r '.dlite.db_at')" == external && "$(st -r '.dlite.aws.database.before.from')" == none && "$(st -r '.dlite.aws.database.before.db_at')" == sqlite ]] && pass "its entry says the data is not here" || fail "dlite entry: $(st -c .dlite)"
[[ "$(_db_rds_only | sort | tr '\t\n' '/ ')" == *"mariadb/dlite "* ]] && NOSERVER=false && [[ -z "$(_db_rds_only)" ]] && NOSERVER=true && pass "a backup takes it although no engine here lists it; with a database here of that name, once" || fail "rds only: $(_db_rds_only)"
( source "${CIPI_LIB}/backup.sh"; _bk_profile_list_field() { [[ "$2" == databases ]] && echo '*'; return 0; }; _bk_select_databases all ) > "${TMP}/sel" 2>&1; grep -qx $'mariadb\tdlite' "${TMP}/sel" && ! grep -q $'sqlite\tdlite' "${TMP}/sel" && pass "a backup profile: from RDS, not the SQLite file it left" || fail "profile: $(cat "${TMP}/sel")"
run _db_backup dlite && f=$(ls "${CIPI_LOG}"/backups/mariadb_dlite_*.sql.gz 2>/dev/null) && grep -q "from ${DB}" <<< "$(gzip -dc "$f")" && pass "cipi db backup: a dump from RDS" || fail "db backup: $(cat "${TMP}/out")"
run _db_restore dlite "$f" --force && grep -q "CREATE TABLE" "${DBSTUB}/restored-${DB}-dlite.sql" && pass "cipi db restore: into RDS" || fail "db restore: $(cat "${TMP}/out")"
( source "${CIPI_LIB}/deploy.sh"; ARG_snapshot=true; _deploy_predeploy_snapshot dlite && echo "snap=${CIPI_PREDEPLOY_SNAPSHOT}" ) > "${TMP}/out" 2>&1; f=$(sed -n 's/^snap=//p' "${TMP}/out")
[[ "$f" == */mariadb_dlite_predeploy_*.sql.gz ]] && grep -q "from ${DB}" <<< "$(gzip -dc "$f")" && pass "the pre-deploy snapshot: from RDS" || fail "snapshot: $(cat "${TMP}/out")"
run _awsd_db_cmd dlite off && fail "off without --yes" || { grep -q "goes back to the .env it had" "${TMP}/out" && pass "off says what it goes back to" || fail "dlite off: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlite off --yes && cmp -s "$LE" "${TMP}/dlite.orig" && [[ "$(st -r '.dlite.db_at')" == sqlite ]] && pass "off: SQLite again, .env byte for byte, and its entry" || fail "dlite back: $(cat "${TMP}/out"; diff "${TMP}/dlite.orig" "$LE")"
echo data > /home/dlite/shared/storage/database.sqlite; a=$(cat "$LE")
run _awsd_db_cmd dlite on && fail "data in SQLite left behind" || { grep -q "has its data in SQLite" "${TMP}/out" && grep -q -- "--no-copy" "${TMP}/out" && [[ "$(cat "$LE")" == "$a" ]] && pass "data in SQLite: refused without --no-copy, nothing changed" || fail "sqlite data: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlite on --no-copy && grep -q "goes back to its SQLite database" "${TMP}/out" && [[ "$(cat /home/dlite/shared/storage/database.sqlite)" == data ]] && pass "--no-copy: on RDS, the file as it was" || fail "sqlite no-copy: $(cat "${TMP}/out")"
run _awsd_db_cmd dnew on && grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com:3306" /home/dnew/shared/.env && grep -q "install WordPress" "${TMP}/out" && pass "WordPress without a database: no --force to copy nothing" || fail "dnew: $(cat "${TMP}/out")"
run _awsd_db_cmd dnew off --yes && cmp -s /home/dnew/shared/.env "${TMP}/dnew.orig" && [[ "$(st -r '.dnew.db_at // "none"')" == none ]] && pass "and back" || fail "dnew off: $(cat "${TMP}/out")"
run _awsd_db_cmd dnew on --engine=pgsql && fail "WordPress on PostgreSQL" || { grep -q "MySQL or MariaDB only\|has a mariadb database" "${TMP}/out" && pass "WordPress: PostgreSQL refused" || fail "dnew pg: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dfar on && fail "a database elsewhere left behind" || { grep -q "main on pg.example.com:5432" "${TMP}/out" && ! grep -q hush1234 "${TMP}/out" && pass "a database elsewhere: refused without --no-copy, named without its password" || fail "dfar: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dfar on --no-copy --dedicated && grep -q '17.4' <<< "$(fake '.dbs[] | select(.tags["cipi:app"] == "dfar") | .version')" && grep -qx 'DB_CONNECTION=pgsql' /home/dfar/shared/.env && pass "PostgreSQL: the version of the client that is here" || fail "dfar no-copy: $(cat "${TMP}/out"; fake .dbs)"
[[ "$(_awsd_rds_version postgres 18 older)" == 17.4 && "$(_awsd_rds_version mariadb 11.6 older)" == 11.4.5 && -z "$(_awsd_rds_version postgres 18)" && -z "$(_awsd_rds_version mariadb 9.1 older)" ]] && pass "no such version on RDS: the newest below it, only where nothing is copied" || fail "versions: $(_awsd_rds_version postgres 18 older) $(_awsd_rds_version mariadb 11.6 older)"
( _awsd_client_version() { return 0; }; _awsd_db_cmd dnew on ) > "${TMP}/out" 2>&1 && fail "no client" || { grep -q "apt-get install -y mariadb-client" "${TMP}/out" && pass "no client here: said before anything is made" || fail "client: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlar off --yes && fail "off to a database that is gone" || { grep -q "no database to go back to" "${TMP}/out" && grep -qx "DB_HOST=${DB}.abc123.eu-south-1.rds.amazonaws.com" "$L" && pass "copied from here, and the server uninstalled since: off is refused, the app stays on RDS" || fail "dlar off: $(cat "${TMP}/out")"; }
yp() { _YML_ACTIONS=(); _YML_BLOCKERS=(); _awsd_yml_plan "$1" '{"database": {}}' false; printf 'A %s\n' "${_YML_ACTIONS[@]}"; printf 'B %s\n' "${_YML_BLOCKERS[@]}"; }
run _awsd_db_cmd dfar off --yes; run _awsd_db_cmd dfar destroy --confirm=dfar
grep -q '^A aws-database|on:false,db.t4g.micro|AWS RDS: an empty database' <<< "$(yp dnew)" && grep -q '^B aws.database: the data of .dfar. is not in a database of this server' <<< "$(yp dfar)" && pass "cipi.yml: an empty database is planned, data elsewhere blocks" || fail "yml: $(yp dnew; yp dfar)"
for a in dlite dnew; do run _awsd_db_cmd "$a" off --yes; run _awsd_db_cmd "$a" destroy --confirm="$a" || fail "destroy ${a}: $(cat "${TMP}/out")"; done
NOSERVER=false

echo "--- cache on"
run _awsd_cache_cmd dlar on --sessions && pass "cache on (shared, sessions)" || fail "cache on: $(cat "${TMP}/out")"
C=cipi-0abc-cache
fake ".caches[\"$C\"] | .engine == \"valkey\" and .tls and .at_rest and .nodes == 1 and .user_groups == [\"$C\"] and .sgs == [\"$SG\"]" | grep -q true \
    && pass "ElastiCache ${C}: Valkey, TLS, encrypted, one node" || fail "cache: $(fake '.caches')"
fake ".ec_users[\"${C}-default\"] | .UserName == \"default\" and .AccessString == \"off -@all\"" | grep -q true && pass "its default user can do nothing" || fail "default user: $(fake '.ec_users')"
U=cipi-0abc-dlar
[[ "$(fake ".ec_users[\"$U\"].AccessString")" == '"on ~cipi_dlar:* &cipi_dlar:* +@all -@dangerous"' ]] && fake ".ec_groups[\"$C\"].UserIds | index(\"$U\") != null" | grep -q true \
    && pass "the app's user reaches its prefix only, in the group" || fail "user: $(fake '.ec_users'; fake '.ec_groups')"
CPW=$(st -r '.dlar.aws.cache.password')
grep -qx "REDIS_URL=tls://dlar:${CPW}@master.${C}.abc123.euw1.cache.amazonaws.com:6379" "$L" && grep -qx 'CACHE_STORE=redis' "$L" && grep -qx 'SESSION_DRIVER=redis' "$L" \
    && grep -qx 'REDIS_PREFIX=cipi_dlar:' "$L" && grep -qx 'REDIS_USERNAME=dlar' "$L" && pass ".env: tls URL, prefix, cache and sessions" || fail "cache env: $(cat "$L")"
grep -q "everyone signed in signs in again" "${TMP}/out" && pass "sessions: says users sign in again" || fail "no sessions note"
fake ".sgs[\"$SG\"].ingress | map(.[0].FromPort)" | grep -q 6379 && pass "6379 opened" || fail "6379"
echo 3 > "${FAKE_AWS_STATE}/ready-after"
run _awsd_cache_cmd dsym on --dedicated --no-wait && grep -q "being created" "${TMP}/out" && [[ "$(st -r '.dsym.aws.cache.pending')" == true ]] \
    && pass "--no-wait: started, state pending" || fail "no-wait: $(cat "${TMP}/out")"
CD=$(st -r '.dsym.aws.cache.instance')
[[ "$CD" =~ ^cipi-dsym-[0-9a-f]{4}$ && ${#CD} -le 40 ]] && pass "dedicated id ${CD}" || fail "id ${CD}"
run _aws_doctor dsym --json; run _awsd_cache_cmd dsym on && [[ "$(st -r '.dsym.aws.cache.attached')" == true ]] && pass "the same command again finishes" || fail "finish: $(cat "${TMP}/out")"
[[ "$(fake ".ec_users[\"cipi-0abc-dsym\"].AccessString")" == '"on ~* &* +@all"' ]] && pass "dedicated: the user reaches everything" || fail "ded user: $(fake '.ec_users')"
grep -q "^REDIS_URL=rediss://dsym:" /home/dsym/shared/.env && pass "Symfony: rediss URL" || fail "sym env: $(cat /home/dsym/shared/.env)"
rm -f "${FAKE_AWS_STATE}/ready-after"

echo "--- queues on"
jq --argjson b "$(_aws_policy_boundary)" '.boundary_doc = $b' "${FAKE_AWS_STATE}/state.json" > "${TMP}/s" && mv "${TMP}/s" "${FAKE_AWS_STATE}/state.json"
run _awsd_queues_cmd dlar on --names=default,pdf && pass "queues on" || fail "queues on: $(cat "${TMP}/out")"
fake '.queues["default-cipi-dlar"].attributes | .VisibilityTimeout == "900" and (.RedrivePolicy | fromjson | .maxReceiveCount == "5" and (.deadLetterTargetArn | endswith(":default-cipi-dlar-dlq")))' | grep -q true \
    && fake '.queues["pdf-cipi-dlar-dlq"].attributes.MessageRetentionPeriod' | grep -q 1209600 && fake '.queues["pdf-cipi-dlar"].tags["cipi:app"]' | grep -q dlar \
    && pass "queues with a dead-letter queue after 5 receives, tagged" || fail "queues: $(fake '.queues')"
fake '.users["cipi-dlar"].policies["cipi-app"].Statement[] | select(.Sid == "Queues") | .Resource | length' | grep -qx 4 \
    && fake '.users["cipi-dlar"].boundary' | grep -q cipi-app-boundary && pass "IAM user: its four queues, with the boundary" || fail "policy: $(fake '.users')"
grep -qx 'QUEUE_CONNECTION=sqs' "$L" && grep -qx 'SQS_PREFIX=https://sqs.eu-south-1.amazonaws.com/123456789012' "$L" && grep -qx 'SQS_QUEUE=default' "$L" \
    && grep -qx 'SQS_SUFFIX=-cipi-dlar' "$L" && grep -qE '^AWS_ACCESS_KEY_ID=AKIA' "$L" && pass ".env: sqs connection, prefix, suffix, keys" || fail "sqs env: $(cat "$L")"
grep -q 'queue:work sqs --sleep=3 --tries=3 --max-time=3600 --queue=default' "${AWSD_SUPERVISOR}/dlar.conf" \
    && grep -q 'queue:work database --sleep=3 --tries=3 --max-time=3600 --queue=emails' "${AWSD_SUPERVISOR}/dlar.conf" \
    && pass "workers: default reads SQS, emails stays on the database" || fail "workers: $(cat "${AWSD_SUPERVISOR}/dlar.conf")"
[[ "$(_worker_queue_connection dlar pdf)" == sqs && "$(_worker_queue_connection dlar emails)" == database ]] && pass "a worker added later picks the connection" || fail "worker connection"
run _awsd_queues_cmd dsym on --names=default,pdf-high && grep -q '^MESSENGER_TRANSPORT_DSN="\?https://sqs.eu-south-1.amazonaws.com/123456789012/default-cipi-dsym?access_key=AKIA' /home/dsym/shared/.env \
    && grep -q '^SQS_PDF_HIGH_DSN="\?https://sqs.eu-south-1.amazonaws.com/123456789012/pdf-high-cipi-dsym?access_key=' /home/dsym/shared/.env \
    && grep -q 'auto_setup=false' /home/dsym/shared/.env && pass "Symfony: transport DSNs, auto_setup off" || fail "sym queues: $(cat "${TMP}/out"; cat /home/dsym/shared/.env)"

echo "--- cipi.yml"
plan() {   # <app> <aws json> [auto]
    _YML_ACTIONS=(); _YML_BLOCKERS=()
    ARG_auto="${3:-false}" _aws_yml_plan "$1" "$2"
    printf 'A %s\n' "${_YML_ACTIONS[@]}"; printf 'B %s\n' "${_YML_BLOCKERS[@]}"
}
P=$(plan dlar '{"database":{"dedicated":false,"class":"db.t4g.micro"},"cache":{"dedicated":false,"class":"cache.t4g.micro","sessions":true},"queues":["default","pdf"]}')
! grep -q '^A aws-\(database\|cache\|queues\)' <<< "$P" && ! grep -q '^B .' <<< "$P" && pass "plan: nothing to do when the file says what is there" || fail "plan same: $P"
P=$(plan dlar '{"cache":{"dedicated":false,"class":"cache.t4g.micro","sessions":true},"queues":["default"]}')
grep -q "^B aws.database left out" <<< "$P" && grep -q '^A aws-queues|on:default|' <<< "$P" && pass "plan: a database left out blocks; the queues change" || fail "plan out: $P"
P=$(plan dlar '{"database":{"dedicated":false,"class":"db.t4g.micro"},"cache":{"dedicated":false,"class":"cache.t4g.micro","sessions":true}}')
grep -q '^A aws-queues|off:|' <<< "$P" && pass "plan: queues left out → off" || fail "plan queues off: $P"
P=$(plan dpg '{"database":{"dedicated":false,"class":"db.t4g.micro"},"cache":{"dedicated":true,"class":"cache.t4g.micro","sessions":false}}' true)
grep -q '^B aws.cache: creating an ElastiCache instance' <<< "$P" && pass "plan --auto: a new instance blocks" || fail "plan auto: $P"
_awsd_db_cmd dpg off --yes >/dev/null 2>&1
P=$(plan dpg '{"database":{"dedicated":false,"class":"db.t4g.micro"}}' true)
grep -q '^B aws.database: moving the database' <<< "$P" && pass "plan --auto: moving a database blocks" || fail "plan auto db: $P"

echo "--- off and destroy"
run _awsd_queues_cmd dlar off && grep -q 'queue:work database --sleep=3 --tries=3 --max-time=3600 --queue=default' "${AWSD_SUPERVISOR}/dlar.conf" \
    && grep -qx 'QUEUE_CONNECTION=database' "$L" && pass "queues off: workers and .env back" || fail "queues off: $(cat "${TMP}/out")"
[[ "$(fake '.users | has("cipi-dlar")')" == false ]] && pass "the IAM user goes with the last thing that needed it" || fail "user left: $(fake '.users | keys')"
run _awsd_cache_cmd dlar off && run _awsd_db_cmd dlar off --yes && cmp -s "$L" "${TMP}/dlar.orig" && pass ".env back byte for byte after all three" || fail "env: $(diff "${TMP}/dlar.orig" "$L")"
run _awsd_db_cmd dlar destroy && fail "destroy without --confirm" || pass "destroy needs --confirm"
( SUDO_USER=www-data; _awsd_db_destroy dlar --confirm=dlar ) > "${TMP}/out" 2>&1 && fail "destroy from the panel" || pass "destroy refused from the panel"
run _awsd_db_cmd dwp destroy --confirm=dwp && fail "destroy while in use" || { grep -q "off --yes first" "${TMP}/out" && pass "destroy refused while in use" || fail "in use: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dlar destroy --confirm=dlar && pass "database destroy" || fail "destroy: $(cat "${TMP}/out")"
ls "${AWSD_DUMPS}"/dlar-*.sql.gz >/dev/null 2>&1 && gzip -dc "${AWSD_DUMPS}"/dlar-*.sql.gz | grep -q "from ${DB}" && [[ "$(stat -c %a "$(ls "${AWSD_DUMPS}"/dlar-*.sql.gz)")" == 600 ]] \
    && sqlog 'select(.host | startswith("cipi-0abc-db")) | .sql // empty' | grep -q 'DROP DATABASE IF EXISTS `dlar`' && pass "a last dump, then the database dropped" || fail "last dump: $(ls -l "$AWSD_DUMPS" 2>&1)"
[[ "$(st '.dlar.aws.database')" == null && "$(fake ".dbs | has(\"$DB\")")" == true ]] && pass "the shared instance stays" || fail "state"
run _awsd_instances_cmd destroy "$DB" --confirm="$DB" && fail "instance in use deleted" || { grep -q "used by: dwp" "${TMP}/out" && pass "instances destroy: refused while an app uses it" || fail "used: $(cat "${TMP}/out")"; }
run _awsd_db_cmd dwp off --yes && run _awsd_db_cmd dwp destroy --confirm=dwp && run _awsd_instances_cmd destroy "$DB" --confirm="$DB" \
    && [[ "$(fake ".dbs | has(\"$DB\")")" == false ]] && fake '.snapshots | keys[0]' | grep -q "${DB}-final-" && pass "instance deleted: protection off first, final snapshot" || fail "instance destroy: $(cat "${TMP}/out")"
fake ".sgs[\"$SG\"].ingress | map(.[0].FromPort)" | grep -q 3306 && fail "3306 still open" || pass "3306 closed with the instance"
run _awsd_cache_cmd dsym destroy --confirm=dsym && [[ "$(fake ".caches | has(\"$CD\")")" == false && "$(fake ".ec_groups | has(\"$CD\")")" == false ]] \
    && [[ "$(fake '.ec_users | has("cipi-0abc-dsym")')" == false ]] && pass "dedicated cache destroy: instance, group, users" || fail "cache destroy: $(cat "${TMP}/out")"
run _awsd_queues_cmd dsym destroy --confirm=dsym && [[ "$(fake '.queues | keys | map(select(test("dsym"))) | length')" == 0 ]] && pass "queues destroy" || fail "q destroy: $(cat "${TMP}/out")"
run _aws_uninstall && fail "uninstall with instances left" || { grep -q "instances are left\|still have AWS resources" "${TMP}/out" && pass "uninstall refused while something is left" || fail "uninstall: $(cat "${TMP}/out")"; }
_awsd_cache_cmd dlar destroy --confirm=dlar >/dev/null 2>&1; _awsd_queues_cmd dlar destroy --confirm=dlar >/dev/null 2>&1
_awsd_db_cmd dpg destroy --confirm=dpg >/dev/null 2>&1
_awsd_instances_cmd destroy cipi-0abc-pg --confirm=cipi-0abc-pg >/dev/null 2>&1; _awsd_instances_cmd destroy "$C" --confirm="$C" >/dev/null 2>&1
_aws_guard_off() { :; }
run _aws_uninstall && [[ "$(fake '.subnets | length')" == 0 && "$(fake ".sgs | has(\"$SG\")")" == false && "$(fake ".rtbs | has(\"$RT\")")" == false ]] \
    && [[ ! -f "${CIPI_CONFIG}/aws-data.json" ]] && pass "uninstall: the data network is gone" || fail "uninstall: $(cat "${TMP}/out"; fake '{subnets, rtbs, sgs}')"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ $FAIL -eq 0 ]]
