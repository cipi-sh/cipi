#!/bin/bash
# A server without a database server (installed with DATABASE=none), and an app
# whose database is not on this one.
#  - cipi app create, every type whose .env Cipi writes: SQLite when nobody can
#    be asked, a database elsewhere with --db-host= (tried before anything is
#    made); WordPress, which has no SQLite, is told what to give;
#  - what reads an app's database knows it is not here: show, status, delete,
#    reset-db-password, the pre-deploy snapshot, clone, cipi db list and backup;
#  - migration 6.3.0: the apps made before it.
# cipi app create runs for real on a copy of lib/ whose /home, /etc and /var are a
# temporary folder; the commands that touch the system are stubs. No root, no
# network. Run from repo root: bash tests/verify-no-database-server.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Apps without a database server ==="
for c in jq php sqlite3 python3; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; F="${TMP}/root"; LIB="${TMP}/lib"; H="${F}/home"
mkdir -p "$B" "${TMP}/cfg" "${TMP}/log" "$F"/home "$F"/etc/{sudoers.d,supervisor/conf.d,nginx/{sites-available,sites-enabled},php/8.4/fpm/pool.d,cron.d} "$F"/var/{log,lib}/cipi "$F"/usr/local/share/cipi
cp -R "${ROOT}/lib" "$LIB"
# The system's folders are the temporary one, in the code that runs.
grep -rlE '/(home|etc|var)/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/(home|etc|var)/#\1${F}/\2/#g"
cat >> "${LIB}/git.sh" <<'EOS'
_git_provider_ready() { return 1; }
_git_ls_remote() { return 0; }
git_public_readable() { return 1; }
EOS
cat >> "${LIB}/db.sh" <<'EOS'
db_create_database() { echo "CREATE $1 $2" >> "${CIPI_CONFIG}/calls"; }
db_drop_database() { echo "DROP $1 $2" >> "${CIPI_CONFIG}/calls"; }
db_database_exists() { return 1; }
db_list_databases() { return 0; }
db_dump_database() { echo "DUMP $1 $2" >> "${CIPI_CONFIG}/calls"; echo x | gzip > "$3"; }
EOS
echo 'rust_install() { :; }' >> "${LIB}/rust.sh"
echo 'go_install() { :; }' >> "${LIB}/go.sh"
printf '%s\n' '_node_install_major() { :; }' 'node_is_installed() { return 0; }' '_node_allocate_ports() { echo "4100 4101"; }' >> "${LIB}/node.sh"

stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
stub sudo 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done; exec "$@"'
stub useradd 'mkdir -p "$FAKE_ROOT/home/${!#}"; echo "$*" >> "$CIPI_CONFIG/useradd.log"'
stub id 'exit 1'
stub curl 'echo "curl $*" >> "$CIPI_CONFIG/network.log"; exit 7'
stub crontab 'case "${!#}" in -l) exit 1 ;; -) cat >/dev/null ;; esac; exit 0'
# A server without a database server has no unit of one.
stub systemctl 'case "$*" in *mariadb*|*mysql*|*postgresql*) grep -q "\"installed\":true" "$CIPI_CONFIG/server.json" || exit 1; echo "${!#} enabled" ;; esac; exit 0'
stub chpasswd 'cat >/dev/null'
for c in usermod userdel chown chgrp supervisorctl nginx setfacl certbot pkill visudo; do stub "$c" 'exit 0'; done
stub ss '[[ -z "${BUSY:-}" ]] || echo "LISTEN 0 80 127.0.0.1:${BUSY} 0.0.0.0:*"'
stub hostname 'echo server.test'
stub ssh-keygen 'while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done; echo private > "$f"; echo "ssh-ed25519 AAAAC3Nzatest app@cipi" > "$f.pub"'
# PHP as the probe runs it: the login is on standard input, and nothing connects.
stub probe-php 'tr "\0" "|" > "$CIPI_CONFIG/probe.in"; echo "$*" > "$CIPI_CONFIG/probe.args"; printf "%b\n" "${PROBE:-OK\\t8.4.3\\t0}"'
export FAKE_ROOT="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" APPDB_PHP="${B}/probe-php"
export CIPI_NGINX_AVAILABLE="${F}/etc/nginx/sites-available" CIPI_NGINX_ENABLED="${F}/etc/nginx/sites-enabled"
export CIPI_PHP_ETC="${F}/etc/php" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

NODB='{"db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":false,"port":3306},"pgsql":{"installed":false,"port":5432}}}'
WITHDB='{"db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":true,"port":3306},"pgsql":{"installed":false,"port":5432}}}'
reset() {
    echo '{}' > "${TMP}/cfg/apps.json"; echo '{}' > "${TMP}/cfg/databases.json"; echo "${1:-$NODB}" > "${TMP}/cfg/server.json"
    : > "${TMP}/cfg/useradd.log"; : > "${TMP}/cfg/calls"; rm -f "${TMP}/cfg/probe.in" "${TMP}/cfg/probe.args"
    rm -rf "${H:?}"; mkdir -p "$H"
}
RUNC=$(cat <<'EOS'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
source "$CIPI_LIB/db.sh"
source "$CIPI_LIB/app.sh"
source "$CIPI_LIB/git.sh"
ensure_apps_json_api_access() { :; }
log_action() { echo "$*" >> "${CIPI_CONFIG}/calls"; }
cipi_notify() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
reload_nginx() { :; }
reload_php_fpm() { :; }
reload_supervisor() { :; }
install() { local d=0 a last=""; for a in "$@"; do [[ "$a" == -d ]] && d=1; last="$a"; done; if (( d )); then mkdir -p "$last"; else mkdir -p "$(dirname "$last")"; cp "${@: -2:1}" "$last"; fi; }
fpm_pool_hardening() { echo "; hardening"; }
server_ip() { echo 203.0.113.7; }
php_is_installed() { return 0; }
_create_nginx_vhost() { :; }; _create_deployer_config_from_template() { :; }; ensure_app_logs_permissions() { :; }
app_ssh_apply_default() { :; }; git_seed_app_known_hosts() { touch "$1"; }
EOS
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
# With something on standard input: a password.
GI() { local in="$1"; shift; printf '%s\n' "$in" | PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G 2>&1; }
create() { G 'app_create '"$2"' --user='"$1"' --domain='"$1"'.test --php=8.4 --branch=main --repository=git@github.com:acme/'"$1"'.git --valkey=shared' ; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
env_of() { cat "${H}/$1/shared/.env" 2>/dev/null; }
line() { env_of "$1" | grep -E "^$2=" | head -n 1; }
made() { ! grep -q . "${TMP}/cfg/useradd.log" && [[ "$(cat "${TMP}/cfg/apps.json")" == '{}' ]] && return 1; return 0; }

for f in app-db.sh app.sh db.sh deploy.sh sync.sh preview.sh backup.sh app-status.sh migrations/6.3.0.sh; do
    bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"
done

echo "--- cipi app create on a server without a database server, nobody to ask"
reset
out=$(create shop '')
[[ "$out" == *"APP CREATED: shop"* ]] && pass "Laravel: created" || fail "laravel: ${out}"
[[ "$(line shop DB_CONNECTION)" == "DB_CONNECTION=sqlite" && "$(line shop DB_DATABASE)" == "DB_DATABASE=${H}/shop/shared/storage/database.sqlite" ]] && ! env_of shop | grep -qE '^DB_(HOST|USERNAME|PASSWORD)=' \
    && pass "…its .env names a SQLite file in ~/shared, and no 127.0.0.1" || fail "laravel env: $(env_of shop | grep DB_)"
[[ -f "${H}/shop/shared/storage/database.sqlite" && "$(stat -c %a "${H}/shop/shared/storage/database.sqlite")" == 640 ]] && pass "…and the file is there before the first deploy" || fail "sqlite file"
[[ "$(J .shop.db_at)" == sqlite && "$(J .shop.engine)" == mariadb ]] && pass "…noted in its entry; the engine stays one the API knows" || fail "entry: $(J .shop)"
grep -q 'SQLite' <<< "$out" && ! grep -qP 'Database\s+(\S+)\s*/\s*(\S+)' <<< "$out" && grep -q -- '--db-host=' <<< "$out" && ! grep -q '^CREATE' "${TMP}/cfg/calls" && pass "…the summary says it, and how to have one elsewhere, with no line the API takes for a login; no database is made" || fail "laravel summary: ${out}"
out=$(create api --symfony)
[[ "$(line api DATABASE_URL)" == *"sqlite:///${H}/api/shared/data/database.sqlite"* && -f "${H}/api/shared/data/database.sqlite" && "$(J .api.db_at)" == sqlite ]] && pass "Symfony: DATABASE_URL on SQLite" || fail "symfony: $(line api DATABASE_URL) ${out}"
out=$(create rusty --rust)
[[ "$(line rusty DATABASE_URL)" == *"sqlite://storage/database.sqlite?mode=rwc"* && -f "${H}/rusty/shared/storage/database.sqlite" && "$(J '.rusty.deploy_migrate // "on"')" == on ]] && pass "Laravel Rust: the same, and its deploys migrate" || fail "rust: $(line rusty DATABASE_URL) ${out}"
out=$(create gopher --go)
[[ "$(line gopher DATABASE_URL)" == *"sqlite:storage/database.sqlite"* && "$(J '.gopher.deploy_migrate // "on"')" == on ]] && pass "Laravel Go: the same" || fail "go: $(line gopher DATABASE_URL) ${out}"
: > "${TMP}/cfg/useradd.log"
out=$(create blog --wordpress); rc=$?
[[ $rc -ne 0 && "$out" == *"WordPress needs MySQL or MariaDB"* && "$out" == *"--db-host="* && "$(J '.blog // "none"')" == none && ! -s "${TMP}/cfg/useradd.log" ]] && pass "WordPress: refused before anything is made, with the flags to give" || fail "wordpress: rc=${rc} ${out}"
out=$(create blog '--wordpress --no-db')
[[ "$out" == *"APP CREATED: blog"* && "$(J '.blog.db_at // "none"')" == none ]] && pass "…and with --no-db it is made, its database to be set later" || fail "wordpress --no-db: ${out}"
out=$(create static --custom)
[[ "$out" == *"APP CREATED: static"* && "$(J '.static.db_at // "none"')" == none ]] && pass "a custom app: as before, nothing asked" || fail "custom: ${out}"
out=$(create other '--symfony --db=named'); rc=$?
[[ $rc -ne 0 && "$out" == *"No database server on this machine: 'named' cannot be made here."* ]] && pass "--db=NAME asks for one here: refused, with the ways out" || fail "--db: ${out}"

echo "--- its cache"
[[ "$(line shop CACHE_STORE)" == "CACHE_STORE=database" ]] && pass "no Valkey on the server: the cache stays in the database" || fail "cache none: $(line shop CACHE_STORE)"
VK=$(jq -c '. + {valkey_password: "vkpw"}' <<< "$NODB"); reset "$VK"; out=$(create shop '')
[[ "$(line shop CACHE_STORE)" == "CACHE_STORE=redis" && "$(line shop CACHE_PREFIX)" == "CACHE_PREFIX=shop-cache-" && "$(line shop REDIS_PASSWORD)" == "REDIS_PASSWORD=vkpw" && "$(line shop SESSION_DRIVER)" == "SESSION_DRIVER=database" && "$(line shop QUEUE_CONNECTION)" == "QUEUE_CONNECTION=database" ]] \
    && pass "Laravel on SQLite: the cache on Redis, with keys of the app's own; sessions and queues as they were" || fail "cache sqlite: $(env_of shop)"
create far '--db-host=db.example.com --db-password=pw' >/dev/null; [[ "$(line far CACHE_STORE)" == "CACHE_STORE=redis" && "$(line far CACHE_PREFIX)" == "CACHE_PREFIX=far-cache-" ]] && pass "…and with its database elsewhere" || fail "cache external: $(env_of far)"
sed -i 's/^CACHE_PREFIX=.*/CACHE_PREFIX=mine-/;s/^APP_NAME=.*/APP_NAME="One Name"/' "${H}/shop/shared/.env"
G 'source "$CIPI_LIB/deploy.sh"; app_clone shop --domain=twin.test --yes --no-deploy' >/dev/null
[[ "$(line twintest CACHE_STORE)" == "CACHE_STORE=redis" && "$(line twintest CACHE_PREFIX)" == "CACHE_PREFIX=twintest-cache-" && "$(line twintest APP_NAME)" == "$(line shop APP_NAME)" ]] && pass "a clone: keys of its own, not its source's" || fail "cache clone: $(env_of twintest)"
printf 'APP_NAME=Shop\nCACHE_STORE=database\n' > "${TMP}/pv.env"; mkdir -p "${H}/pvone/shared"; cp "${TMP}/pv.env" "${H}/pvone/shared/.env"
printf 'APP_NAME=Shop\nCACHE_STORE=redis\nCACHE_PREFIX=mine-\n' > "${TMP}/pv.env"
out=$(G 'source "$CIPI_LIB/preview.sh"; _preview_env_copy '"${H}/pvone/shared/.env < ${TMP}/pv.env")
[[ "$(line pvone CACHE_STORE)" == "CACHE_STORE=redis" && "$(line pvone CACHE_PREFIX)" == "CACHE_PREFIX=pvone-cache-" ]] && pass "a preview of an app on Redis, on the shared Valkey: keys of its own" || fail "cache preview: ${out} $(env_of pvone)"
reset "$(jq -c '. + {valkey_password: "vkpw"}' <<< "$WITHDB")"; create shop '' >/dev/null
[[ "$(line shop CACHE_STORE)" == "CACHE_STORE=database" && -z "$(line shop CACHE_PREFIX)" ]] && pass "a server with a database server: the cache where it was" || fail "cache with db: $(env_of shop)"
reset

echo "--- a database elsewhere"
reset
P="p'a\"s \$x\\#%"
out=$(GI "$P" 'app_create --user=shop --domain=shop.test --php=8.4 --branch=main --repository=git@github.com:acme/shop.git --valkey=shared --db-host=db.example.com:3307 --db-name=prod --db-user=shopper --db-password-stdin')
[[ "$out" == *"APP CREATED: shop"* && "$(line shop DB_HOST)" == "DB_HOST=db.example.com" && "$(line shop DB_PORT)" == "DB_PORT=3307" && "$(line shop DB_DATABASE)" == "DB_DATABASE=prod" && "$(line shop DB_USERNAME)" == "DB_USERNAME=shopper" ]] \
    && pass "Laravel, --db-host=host:port with the password on standard input" || fail "external: ${out} $(env_of shop | grep DB_)"
[[ "$(line shop DB_PASSWORD)" == "DB_PASSWORD=\"p'a\\\"s \\\$x\\\\#%\"" ]] && pass "…a password with quotes, \$, \\ and # is written so that Laravel reads it back" || fail "password: $(line shop DB_PASSWORD)"
[[ "$(J .shop.db_at)" == external && "$(cat "${TMP}/cfg/probe.in")" == "mariadb|db.example.com|3307|prod|shopper|${P}||" ]] && ! grep -qF "$P" "${TMP}/cfg/probe.args" && ! grep -rqF "$P" "${TMP}/cfg/calls" <<< "$out" && ! grep -qF "$P" <<< "$out" \
    && pass "…tried with that login, which is on no command line, in no log and not printed" || fail "probe: $(cat "${TMP}/cfg/probe.in")"
! grep -q '^CREATE' "${TMP}/cfg/calls" && [[ "$out" == *"not on this server: its backups are made where it is"* ]] && pass "…nothing is made here, and the summary says whose the backups are" || fail "external summary: ${out}"
: > "${TMP}/cfg/useradd.log"
out=$(PROBE="ERR\\tSQLSTATE[HY000] [1045] Access denied for user 'x'@'203.0.113.7' (using password: YES)" create two '--db-host=db.example.com --db-password=secretpw'); rc=$?
[[ $rc -ne 0 && "$out" == *"Access denied"* && "$out" == *"203.0.113.7 has to be allowed"* && "$out" == *"--db-no-check"* && "$out" != *secretpw* && ! -s "${TMP}/cfg/useradd.log" && "$(J '.two // "none"')" == none ]] \
    && pass "a login that does not open: said with the server's address to allow, and nothing is created" || fail "denied: rc=${rc} ${out}"
out=$(PROBE='ERR\trefused' create two '--db-host=db.example.com --db-password=secretpw --db-no-check')
[[ "$out" == *"APP CREATED: two"* && "$(line two DB_DATABASE)" == "DB_DATABASE=two" ]] && pass "--db-no-check: created all the same; name and user are the app's" || fail "no-check: ${out}"
out=$(create blog '--wordpress --db-host=db.example.com --db-name=wp --db-user=wpu --db-password=wp#pw')
[[ "$(line blog DB_NAME)" == *wp* && "$(line blog DB_USER)" == *wpu* && "$(line blog DB_HOST)" == *"db.example.com"* && "$(line blog DB_PASSWORD)" == "DB_PASSWORD='wp#pw'" && "$(J .blog.db_at)" == external ]] && pass "WordPress: DB_NAME, DB_USER, DB_PASSWORD and DB_HOST are the ones given" || fail "wordpress external: $(env_of blog | grep DB_) ${out}"
out=$(PROBE='OK\t17.2\t3' create api '--symfony --db-host=pg.example.com --engine=pgsql --db-name=main --db-user=u --db-password=a@b%c')
[[ "$(line api DATABASE_URL)" == *"postgresql://u:a%%40b%%25c@pg.example.com:5432/main?serverVersion=17&charset=utf8"* && "$out" == *"3 table(s) in it already"* ]] && pass "Symfony: DATABASE_URL encoded, with the server's version; a database that has tables is said" || fail "symfony external: $(line api DATABASE_URL) ${out}"
out=$(create rusty '--rust --db-host=pg.example.com --db-port=5432 --db-name=main --db-user=u --db-password=pw')
[[ "$(line rusty DATABASE_URL)" == *"postgres://u:pw@pg.example.com:5432/main"* ]] && pass "Laravel Rust: port 5432 is PostgreSQL" || fail "rust external: $(line rusty DATABASE_URL) ${out}"
bad() { local w="$1"; shift; : > "${TMP}/cfg/useradd.log"; out=$(create nope "$*"); rc=$?; [[ $rc -ne 0 && "$out" == *"$w"* && ! -s "${TMP}/cfg/useradd.log" ]] && pass "refused: $*" || fail "$*: rc=${rc} ${out}"; }
bad "exclude each other"        --sqlite --db-host=a.example.com
bad "not on SQLite"             --wordpress --sqlite
bad "makes a database on this server" --db-host=a.example.com --db=x --symfony
bad "are for the apps whose .env Cipi writes" --custom --db-host=a.example.com
bad "goes with --db-host="      --db-user=x
bad "not a URL"                 --db-host=mysql://a.example.com --db-password=x
bad "needs a password"          --db-host=a.example.com
bad "Invalid database user"     "--db-host=a.example.com --db-password=x --db-user=\"a'b\""
bad "MySQL or MariaDB only"     --wordpress --db-host=a.example.com --engine=pgsql --db-password=x

echo "--- at a terminal"
cat > "${TMP}/ptyrun.py" <<'PY'
import os, pty, select, subprocess, sys, time
# Each argument "text=>answer": once the text is on the screen, the answer is typed.
steps = [a.split('=>', 1) for a in sys.argv[2:]]
m, s = pty.openpty()
p = subprocess.Popen(['bash', '-c', sys.argv[1], 'G'], stdin=s, stdout=s, stderr=s, close_fds=True, start_new_session=True); os.close(s)
out = ''; seen = 0; end = time.time() + 60
while time.time() < end:
    r, _, _ = select.select([m], [], [], 0.2)
    if r:
        try: d = os.read(m, 4096)
        except OSError: break
        if not d: break
        out += d.decode('utf-8', 'replace')
    elif p.poll() is not None: break
    if steps and steps[0][0] in out[seen:]:
        seen = len(out); os.write(m, (steps.pop(0)[1] + '\n').encode())
if p.poll() is None: p.kill()
p.wait(); sys.stdout.write(out.replace('\r', '')); sys.exit(p.returncode)
PY
T() { local a="$1"; shift; PATH="${B}:${PATH}" python3 "${TMP}/ptyrun.py" "${RUNC}"$'\n'"app_create ${a} --php=8.4 --branch=main --repository=git@github.com:acme/x.git --valkey=shared --env=production --node-build=" "$@"; }
reset
out=$(T '--wordpress --user=blog --domain=blog.test' 'WordPress layout=>1' 'Database=>1' 'Host=>db.example.com' 'Port=>' 'Database=>wp' 'User=>wpu' 'Password=>typed-pw')
[[ "$out" == *"There is no database server on this machine"* && "$out" == *"APP CREATED: blog"* && "$(line blog DB_HOST)" == *"db.example.com"* && "$(line blog DB_USER)" == *wpu* && "$(line blog DB_PASSWORD)" == *typed-pw* && "$(J .blog.db_at)" == external ]] \
    && pass "WordPress: the address and the login of its database are asked" || fail "tty wordpress: $(env_of blog | grep DB_) ${out}"
[[ "$out" != *typed-pw* ]] && pass "…and the password is not shown" || fail "tty: password shown"

echo "--- a server with a database server: as it was"
reset "$WITHDB"
out=$(create shop '')
[[ "$(line shop DB_HOST)" == "DB_HOST=127.0.0.1" && "$(J '.shop.db_at // "none"')" == none ]] && grep -q '^CREATE mariadb shop$' "${TMP}/cfg/calls" && pass "no flag: the app's own database here" || fail "local: ${out}"
out=$(create lite --sqlite)
[[ "$(line lite DB_CONNECTION)" == "DB_CONNECTION=sqlite" && "$(J .lite.db_at)" == sqlite ]] && ! grep -q '^CREATE mariadb lite$' "${TMP}/cfg/calls" && pass "--sqlite works there too, and no database is made" || fail "sqlite here: ${out}"

echo "--- what reads an app's database"
reset
create lite '' >/dev/null; create far '--db-host=db.example.com --db-name=prod --db-user=u --db-password=hush1234' >/dev/null
DBF="${H}/lite/shared/storage/database.sqlite"
sqlite3 "$DBF" "PRAGMA journal_mode=WAL; CREATE TABLE t(a); INSERT INTO t VALUES (1),(2); PRAGMA user_version=7;" >/dev/null
out=$(G 'app_show lite'); [[ "$out" == *"SQLite (~/shared/storage/database.sqlite)"* && "$out" != *"DB engine"* ]] && pass "cipi app show: SQLite and where" || fail "show lite: ${out}"
out=$(G 'app_show far'); [[ "$out" == *"MySQL/MariaDB — prod on db.example.com:3306"* && "$out" != *hush1234* ]] && pass "…and one elsewhere, without its password" || fail "show far: ${out}"
out=$(G 'source "$CIPI_LIB/app-status.sh"; _as_databases lite laravel; _as_databases far laravel')
jq -es '.[0][0].engine == "sqlite" and .[0][0].name == "shared/storage/database.sqlite" and .[0][0].bytes > 0 and .[1][0].at == "external" and .[1][0].host == "db.example.com" and .[1][0].bytes == null' <<< "$out" >/dev/null && pass "cipi app status --json: both" || fail "status: ${out}"
out=$(G 'app_reset_db_password far'); rc=$?; [[ $rc -ne 0 && "$out" == *"not on this server"* ]] && ! grep -q PASSWORD <<< "$(cat "${TMP}/cfg/calls")" && pass "reset-db-password: refused, where it is" || fail "reset: ${out}"
out=$(G '_db_list'); rc=$?; [[ $rc -eq 0 && "$out" == *"No database server on this machine"* && "$out" == *"cipi db install"* ]] && pass "cipi db list: an explanation, not an error" || fail "list: rc=${rc} ${out}"
out=$(G '_db_list --json'); rc=$?; [[ $rc -eq 0 ]] && jq -e '.databases == [] and .local == false' <<< "$out" >/dev/null && pass "…--json: an empty list, local:false" || fail "list json: rc=${rc} ${out}"
out=$(G 'source "$CIPI_LIB/deploy.sh"; ARG_snapshot=true; _deploy_predeploy_snapshot lite; echo "rc=$? ${CIPI_PREDEPLOY_SNAPSHOT:-}"')
snap=$(sed -n 's/^rc=0 //p' <<< "$out"); [[ -f "$snap" && "$snap" == *"/sqlite_lite_predeploy_"*.sqlite.gz ]] && gzip -dc "$snap" > "${TMP}/s.db" && [[ "$(sqlite3 "${TMP}/s.db" 'SELECT count(*) FROM t; PRAGMA user_version')" == $'2\n7' ]] \
    && pass "the pre-deploy snapshot of a SQLite app: a whole copy, taken from a WAL database" || fail "snapshot: ${out}"
out=$(G 'source "$CIPI_LIB/deploy.sh"; ARG_snapshot=true; _deploy_predeploy_snapshot far; echo rc=$?; ARG_snapshot_required=true; _deploy_predeploy_snapshot far || echo stopped')
[[ "$out" == *"skipped — the database is not on this server"* && "$out" == *"rc=0"* && "$out" == *stopped* ]] && pass "…of one elsewhere: skipped and said; required, the deploy stops" || fail "snapshot far: ${out}"
sqlite3 "$DBF" "DELETE FROM t" ; out=$(G '_db_restore lite '"$snap"' --force'); [[ "$(sqlite3 "$DBF" 'SELECT count(*) FROM t')" == 2 && "$(stat -c %a "$DBF")" == 640 && ! -e "${DBF}.cipi-new" ]] && pass "cipi db restore <app> <snapshot>: back, as a failed deploy says to do" || fail "restore: ${out}"
echo nonsense | gzip > "${TMP}/bad.sqlite.gz"; : | gzip > "${TMP}/empty.sqlite.gz"; head -c 60 "$snap" > "${TMP}/cut.sqlite.gz"
for b in bad empty cut; do out=$(G '_db_restore lite '"${TMP}/${b}.sqlite.gz"' --force'); rc=$?; [[ $rc -ne 0 && "$(sqlite3 "$DBF" 'SELECT count(*) FROM t')" == 2 ]] && pass "…a file that is ${b}: refused, the database is as it was" || fail "restore ${b}: rc=${rc} ${out}"; done
out=$(G '_db_backup lite'); [[ "$out" == *"Saved: "*"/sqlite_lite_"*.sqlite.gz* ]] && pass "cipi db backup <app>" || fail "backup: ${out}"
out=$(G 'source "$CIPI_LIB/backup.sh"; _bk_profile_list_field() { [[ "$2" == databases ]] && echo "*"; return 0; }; _bk_select_databases all'); [[ "$out" == $'sqlite\tlite' ]] && pass "a backup profile takes the SQLite apps with the databases" || fail "profile: ${out}"
out=$(G 'app_db_env_check() { :; }; app_env lite --set=DB_CONNECTION=mysql --set=DB_HOST=db.example.com --set=DB_DATABASE=prod')
[[ "$(J .lite.db_at)" == external ]] && pass "cipi app env, pointed elsewhere later: the entry follows" || fail "env mark: ${out}"
G 'app_env lite --set=DB_CONNECTION=sqlite --set=DB_DATABASE='"$DBF" >/dev/null; [[ "$(J .lite.db_at)" == sqlite ]] && pass "…and back" || fail "env mark back"
create copy2 '' >/dev/null
out=$(G 'source "$CIPI_LIB/app-db.sh"; app_db_sqlite_dump lite '"${TMP}"'/c.sqlite.gz && app_db_sqlite_restore copy2 '"${TMP}"'/c.sqlite.gz && echo ok'); [[ "$out" == ok && "$(sqlite3 "${H}/copy2/shared/storage/database.sqlite" 'SELECT count(*) FROM t')" == 2 ]] && pass "the copy a clone and a preview make: the source's data, in a file of its own" || fail "copy: ${out}"
printf '{"far":%s}' "$(J .far)" > "${TMP}/cfg/apps.json"
grep -q 'db_at' <<< "$(sed -n '/^_update_apps_public/,/^}/p' "${ROOT}/lib/common.sh")" && pass "the panel reads db_at" || fail "projection"

echo "--- a clone, a preview"
reset
create lite '' >/dev/null; create far '--db-host=db.example.com --db-name=prod --db-user=u --db-password=hush1234' >/dev/null
sqlite3 "${H}/lite/shared/storage/database.sqlite" "CREATE TABLE t(a); INSERT INTO t VALUES (1),(2)"
out=$(G 'source "$CIPI_LIB/deploy.sh"; app_clone lite --domain=stage.test --with-db --yes --no-deploy')
[[ "$(line stagetest DB_DATABASE)" == "DB_DATABASE=${H}/stagetest/shared/storage/database.sqlite" && "$(sqlite3 "${H}/stagetest/shared/storage/database.sqlite" 'SELECT count(*) FROM t' 2>&1)" == 2 && "$(J .stagetest.db_at)" == sqlite ]] && pass "cipi app clone --with-db of a SQLite app: its data, in the clone's own file" || fail "clone: ${out}"
out=$(G 'source "$CIPI_LIB/deploy.sh"; app_clone far --domain=stage2.test --with-db --yes --no-deploy')
[[ "$(J .stage2test.db_at)" == sqlite && "$out" == *"The data of 'far' was not copied"* && "$out" != *hush1234* ]] && ! env_of stage2test | grep -q 'db.example.com' && pass "…of one whose database is elsewhere: never the same database, and said" || fail "clone far: ${out}"
out=$(G 'source "$CIPI_LIB/preview.sh"; for m in empty none; do _preview_create_args lite pv1 pv1.test main $m; echo "$m ${PREVIEW_ARGS[*]}"; done; _preview_create_args far pv2 pv2.test main empty; echo "far ${PREVIEW_ARGS[*]}"; echo "db:$(_preview_db lite | tr "\t" " "):$(_preview_db far):"')
grep -q '^empty .*--sqlite' <<< "$out" && ! grep -q '^none .*--sqlite' <<< "$out" && ! grep -q '^far .*\(--sqlite\|--db-host\)' <<< "$out" && grep -qx 'db:sqlite lite::' <<< "$out" && pass "a preview of a SQLite app is on SQLite; of one elsewhere, never on its database" || fail "preview: ${out}"

echo "--- cipi sync, from a server like this one to another"
reset
create lite '' >/dev/null; create far '--db-host=db.example.com --db-name=prod --db-user=u --db-password=hush1234' >/dev/null; create api --symfony >/dev/null
sqlite3 "${H}/lite/shared/storage/database.sqlite" "CREATE TABLE t(a); INSERT INTO t VALUES (1),(2),(3)"
sqlite3 "${H}/api/shared/data/database.sqlite" "CREATE TABLE t(a); INSERT INTO t VALUES (9)"
SY="${TMP}/sync"; mkdir -p "${SY}/config"; cp "${TMP}/cfg/apps.json" "${SY}/config/apps.json"
for a in lite far api; do mkdir -p "${SY}/apps/$a"; env_of "$a" > "${SY}/apps/$a/env"; done
S='source "$CIPI_LIB/sync.sh"; source "$CIPI_LIB/deploy.sh"; _sync_git_credentials() { :; }; _sync_yml_auto_sudoers() { :; }; yml_auto_sudoers_sync() { :; }; '
out=$(G "$S"'for a in lite far api; do _sync_export_elsewhere $a '"${SY}"'/apps/$a true; done')
[[ -f "${SY}/apps/lite/db.sqlite.gz" && -f "${SY}/apps/api/db.sqlite.gz" && ! -e "${SY}/apps/far/db.sqlite.gz" && "$out" == *"not on this server (MySQL/MariaDB — prod on db.example.com:3306)"* && "$out" != *hush1234* ]] \
    && pass "export --with-db: SQLite's data goes; of one elsewhere, its address with the .env" || fail "export: ${out}"
reset
for a in lite far; do out=$(G "$S"'_sync_create_app '"$a ${SY}/apps/$a ${SY} 8.4 $a.test main git@github.com:acme/$a.git '' false"); done
[[ "$(line far DB_HOST)" == "DB_HOST=db.example.com" && "$(line far DB_PASSWORD)" == "DB_PASSWORD=hush1234" && "$(J .far.db_at)" == external ]] && pass "import on a server without a database server: the app elsewhere keeps its address" || fail "import far: $(env_of far | grep DB_) ${out}"
[[ "$(sqlite3 "${H}/lite/shared/storage/database.sqlite" 'SELECT count(*) FROM t' 2>&1)" == 3 && "$(J .lite.db_at)" == sqlite ]] && ! grep -q '^CREATE' "${TMP}/cfg/calls" && pass "…and the one on SQLite has its data" || fail "import lite: $(G "$S"'_sync_create_app lite2 '"${SY}/apps/lite ${SY} 8.4 l.test main x '' false")"
sqlite3 "${H}/lite/shared/storage/database.sqlite" "DELETE FROM t"; out=$(G "$S"'_sync_update_app lite '"${SY}/apps/lite ${SY} 8.4 lite.test main git@github.com:acme/lite.git '' false")
[[ "$(sqlite3 "${H}/lite/shared/storage/database.sqlite" 'SELECT count(*) FROM t' 2>&1)" == 3 && "$(J .lite.db_at)" == sqlite && "$(line lite DB_CONNECTION)" == "DB_CONNECTION=sqlite" ]] && pass "sync again (--update): the data follows, the entry stays right" || fail "update lite: ${out}"
create api --symfony >/dev/null
out=$(G "$S"'_sync_typed_overlay api '"${SY}/apps/api ${SY}"' symfony true')
[[ "$(sqlite3 "${H}/api/shared/data/database.sqlite" 'SELECT a FROM t' 2>&1)" == 9 && "$(J .api.db_at)" == sqlite && "$(line api DATABASE_URL)" == *"sqlite:///${H}/api/shared/data/database.sqlite"* ]] && pass "a Symfony app on SQLite: the same" || fail "typed: $(line api DATABASE_URL) ${out}"

echo '{"onrds":{"user":"onrds","engine":"mariadb","db_at":"external","aws":{"database":{"attached":true,"engine":"mariadb","name":"onrds"}}}}' > "${TMP}/cfg/apps.json"
out=$(G 'source "$CIPI_LIB/sync.sh"; _sync_export_elsewhere onrds '"${SY}"' true'); [[ "$out" == *"on Amazon RDS, which only this server reaches"*"cipi db backup onrds"* && "$out" != *"goes with the .env"* ]] && pass "an app on RDS: said that its data does not travel, and how to take it" || fail "sync rds: ${out}"

echo "--- migration 6.3.0"
old_env() { mkdir -p "${H}/$1/shared"; printf 'APP_KEY=base64:x\nDB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=%s\nDB_USERNAME=%s\nDB_PASSWORD=neverused\nCACHE_STORE=redis\n' "$1" "$1" > "${H}/$1/shared/.env"; }
olds() {
    reset "${1:-$NODB}"
    echo '{"fresh":{"user":"fresh","engine":"mariadb"},"live":{"user":"live","engine":"mariadb"},"moved":{"user":"moved","engine":"mariadb"},"lite":{"user":"lite","engine":"mariadb"},"press":{"user":"press","custom":true,"framework":"wordpress"},"static":{"user":"static","custom":true}}' > "${TMP}/cfg/apps.json"
    old_env fresh; old_env live; mkdir -p "${H}/live/releases/1"; ln -s releases/1 "${H}/live/current"
    old_env moved; sed -i 's/^DB_HOST=.*/DB_HOST=db.example.com/' "${H}/moved/shared/.env"
    old_env lite; sed -i "s/^DB_CONNECTION=.*/DB_CONNECTION=sqlite/;s#^DB_DATABASE=.*#DB_DATABASE=${H}/lite/x.sqlite#" "${H}/lite/shared/.env"
    mkdir -p "${H}/press/shared" "${H}/static/shared"; printf 'DB_NAME=wp\nDB_USER=wp\nDB_HOST=sql.example.com\n' > "${H}/press/shared/.env"; echo 'DB_HOST=x' > "${H}/static/shared/.env"
}
cat > "${TMP}/tail.sh" <<'EOS'
ensure_apps_json_api_access() { :; }
log_action() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
EOS
cat "${TMP}/tail.sh" >> "${LIB}/app-db.sh"
SUD="${F}/etc/sudoers.d/cipi-sudo"; PRO="${TMP}/cipi-env.sh"
printf '%s\n' 'Defaults:cipi env_keep += "SSH_USER_AUTH SSH_CLIENT SSH_CONNECTION"' 'cipi ALL=(root) NOPASSWD: /usr/local/bin/cipi *' > "$SUD"; chmod 440 "$SUD"
printf 'export EDITOR=nano\nexport VISUAL=nano\n' > "$PRO"
mig() { PATH="${B}:${PATH}" CIPI_SUDOERS_FILE="$SUD" CIPI_PROFILE_FILE="$PRO" bash "${LIB}/migrations/6.3.0.sh" 2>&1 < /dev/null; }
state() { cat "${TMP}/cfg/apps.json" "$SUD" "$PRO"; for a in fresh live moved lite press static; do env_of "$a"; done; }
olds; out=$(mig); rc=$?
[[ $rc -eq 0 && "$(line fresh DB_CONNECTION)" == "DB_CONNECTION=sqlite" && "$(line fresh DB_DATABASE)" == "DB_DATABASE=${H}/fresh/shared/storage/database.sqlite" && -f "${H}/fresh/shared/storage/database.sqlite" && "$(J .fresh.db_at)" == sqlite && "$(line fresh CACHE_STORE)" == "CACHE_STORE=redis" ]] && ! env_of fresh | grep -q neverused \
    && pass "an app never deployed, with a database that was never there: SQLite, the rest of its .env as it was" || fail "migration fresh: rc=${rc} ${out}"
[[ "$(line live DB_HOST)" == "DB_HOST=127.0.0.1" && "$(J '.live.db_at // "none"')" == none && "$out" == *"WARNING: live is live"*"sudo cipi app env live"* ]] && pass "one that is live: not touched, named with the command" || fail "migration live: ${out}"
[[ "$(J .moved.db_at)" == external && "$(line moved DB_HOST)" == "DB_HOST=db.example.com" && "$(J .lite.db_at)" == sqlite && "$(J .press.db_at)" == external && "$(J '.static.db_at // "none"')" == none ]] && pass "ones already pointed elsewhere or on SQLite: noted, their .env not touched" || fail "migration others: $(cat "${TMP}/cfg/apps.json")"
grep -qx 'Defaults:cipi env_keep += "SSH_USER_AUTH SSH_CLIENT SSH_CONNECTION EDITOR"' "$SUD" && [[ "$(stat -c %a "$SUD")" == 440 && "$(wc -l < "$SUD")" == 2 ]] && [[ "$(ls "${F}/etc/sudoers.d" | grep -c '^cipi-sudo')" == 1 ]] && pass "sudo keeps EDITOR, the file's mode is 440 and nothing is left beside it" || fail "sudoers: $(cat "$SUD")"
grep -qF 'EDITOR:-nano' "$PRO" && [[ "$(EDITOR=vim bash -c ". '$PRO'; echo \$EDITOR")" == vim && "$(env -u EDITOR bash -c ". '$PRO'; echo \$EDITOR")" == nano ]] && pass "the login profile leaves an EDITOR that is set" || fail "profile: $(cat "$PRO")"
a=$(state); out=$(mig); [[ "$(state)" == "$a" ]] && pass "run again: nothing changes" || fail "second run: ${out}"
olds; for a in fresh live moved; do sed -i 's/^CACHE_STORE=.*/CACHE_STORE=database/' "${H}/${a}/shared/.env"; printf 'REDIS_HOST=127.0.0.1\nREDIS_PASSWORD=vkpw\nREDIS_PORT=6379\n' >> "${H}/${a}/shared/.env"; done; mig >/dev/null; a=$(state); mig >/dev/null
[[ "$(line fresh CACHE_STORE)" == "CACHE_STORE=redis" && "$(line fresh CACHE_PREFIX)" == "CACHE_PREFIX=fresh-cache-" && "$(line live CACHE_STORE)" == "CACHE_STORE=database" && "$(line moved CACHE_STORE)" == "CACHE_STORE=database" && "$(state)" == "$a" ]] \
    && pass "the cache of the one never deployed goes to Redis, as a new app's; the others keep theirs" || fail "migration cache: $(env_of fresh; env_of live; env_of moved)"
olds; out=$(BUSY=3306 mig); [[ "$(line fresh DB_HOST)" == "DB_HOST=127.0.0.1" && "$out" == *"fresh: something that is not Cipi's listens on port 3306"* ]] && pass "a database server of the owner's on that port: no .env is changed" || fail "busy: ${out}"
olds "$WITHDB"; a=$(state); out=$(mig); [[ "$(state)" == "$a" && "$out" == *"has a database server: nothing to do"* ]] && pass "a server with a database server: nothing changes" || fail "with db: ${out}"
echo 'export EDITOR=joe' > "$PRO"; printf 'cipi ALL=(root) NOPASSWD: /usr/local/bin/cipi *\n' > "$SUD"; stub visudo 'exit 1'; a=$(cat "$SUD"); out=$(mig)
[[ "$(cat "$PRO")" == 'export EDITOR=joe' && "$(cat "$SUD")" == "$a" && "$out" == *"could not be changed"* && "$(ls "${F}/etc/sudoers.d" | grep -c '^cipi-sudo')" == 1 ]] && pass "a profile that is yours is left alone; a sudoers file visudo refuses is never put in place" || fail "careful: ${out}"

[[ ! -e "${TMP}/cfg/network.log" ]] && pass "nothing here asked the network" || fail "network: $(sort -u "${TMP}/cfg/network.log")"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
