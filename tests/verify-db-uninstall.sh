#!/bin/bash
# Cipi 5.34.0 — `cipi db uninstall <engine>` asks what is meant:
#   --switch  MariaDB ⇄ MySQL (cipi db switch, under its rule)
#   --remove  no database server on this machine: the apps read theirs
#             elsewhere (RDS). The default engine too, and with apps on it.
#  - --plan [--json]: what it would find, nothing changed.
#  - --remove: never implicit without a terminal (--yes); refused with an app
#    whose .env reads this server (--force); a last dump of every database,
#    one that fails changes nothing; the data directory moved aside; the
#    client packages kept; apt simulated first; the default engine moves to
#    the one that is left, or to none.
#  - afterwards: `cipi db engines --json` says local:false, the service list
#    (the monitor's) has no mariadb, a Laravel app is created without a
#    database, `cipi db install` brings one back.
# apt, dpkg, systemctl and the database clients are stubs that keep state.
# Run from repo root: bash tests/verify-db-uninstall.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi db uninstall ==="

for f in db.sh app.sh service.sh completion.sh cipi-api-sudoers.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
grep -q '/usr/local/bin/cipi db uninstall \*, \\' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel may run it (sudoers)" || fail "sudoers: no db uninstall"
grep -q -- '--switch --remove --yes --force --no-dump --plan --json' "${LIB}/completion.sh" \
    && pass "completion: its flags" || fail "completion"
grep -q '"cipi db uninstall <engine>' "${ROOT}/cipi" && pass "cipi help db" || fail "help"
command -v jq >/dev/null 2>&1 || { pass "(no jq: the rest is not run)"; echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit; }

D="${TMP}/d"
reset() {   # a server with MariaDB, the default, and no PostgreSQL
    rm -rf "$D"; mkdir -p "${D}/bin" "${D}/cfg" "${D}/log" "${D}/etc/mariadb.conf.d" "${D}/data/mysql" "${D}/sources" "${D}/lib" "${D}/dumps" "${D}/env"
    cp -r "${LIB}/." "${D}/lib/"
    printf 'mariadb_setup_apt_repo() { :; }\n' > "${D}/lib/php-apt.sh"
    printf 'mariadb-server\nmariadb-server-core\nmariadb-client\nmariadb-client-core\nmariadb-common\nmysql-common\ngalera-4\nlibmariadb3\n' > "${D}/pkgs"
    echo "seed" > "${D}/data/mysql/ibdata1"; echo "[mysqld]" > "${D}/etc/mariadb.conf.d/99-cipi.cnf"
    echo '{"db_root_password":"S3cret","db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":true,"port":3306}}}' > "${D}/cfg/server.json"
    echo '{}' > "${D}/cfg/apps.json"; echo '{"mariadb":{},"pgsql":{}}' > "${D}/cfg/databases.json"
    echo "S3cret" > "${D}/root.pass"; : > "${D}/calls"
    cat > "${D}/bin/apt-get" <<STUB
#!/bin/bash
echo "apt-get \$*" >> "${D}/calls"
args=(); for a in "\$@"; do [[ "\$a" == -* || "\$a" == DPkg::* ]] || args+=("\$a"); done
case "\${args[0]:-}" in
    purge)
        if [[ " \$* " == *" -s "* ]]; then for p in "\${args[@]:1}"; do echo "Purg \$p"; done; [[ -n "\${STUB_SIM_EXTRA:-}" ]] && echo "Remv \${STUB_SIM_EXTRA}"; exit 0; fi
        [[ -n "\${STUB_FAIL_PURGE:-}" ]] && exit 100
        for p in "\${args[@]:1}"; do sed -i "/^\${p}\\\$/d" "${D}/pkgs"; done ;;
    install)
        for p in "\${args[@]:1}"; do grep -qx "\$p" "${D}/pkgs" || echo "\$p" >> "${D}/pkgs"; done
        [[ -d "${D}/data/mysql" ]] || { mkdir -p "${D}/data/mysql"; : > "${D}/root.pass"; } ;;
esac
exit 0
STUB
    cat > "${D}/bin/dpkg-query" <<STUB
#!/bin/bash
while read -r p; do [[ -n "\$p" ]] && echo "installed \$p"; done < "${D}/pkgs"
STUB
    printf '#!/bin/bash\necho "apt-mark $*" >> "%s/calls"\n' "$D" > "${D}/bin/apt-mark"
    printf '#!/bin/bash\necho "mysql-server:"; echo "  Candidate: 8.4.11-0ubuntu0.26.04.1"\n' > "${D}/bin/apt-cache"
    cat > "${D}/bin/systemctl" <<STUB
#!/bin/bash
echo "systemctl \$*" >> "${D}/calls"
if [[ "\$1" == cat ]]; then
    case "\$2" in
        mariadb.service)    grep -qx mariadb-server "${D}/pkgs" ;;
        mysql.service)      grep -qx mysql-server "${D}/pkgs" ;;
        postgresql.service) grep -qx postgresql "${D}/pkgs" ;;
        *) exit 1 ;;
    esac
    exit \$?
fi
exit 0
STUB
    cat > "${D}/bin/dbclient" <<STUB
#!/bin/bash
me=\$(basename "\$0")
grep -qx mariadb-server "${D}/pkgs" || grep -qx mysql-server "${D}/pkgs" || exit 1
[[ -n "\${STUB_DOWN:-}" ]] && exit 1
pw=""; for a in "\$@"; do
    [[ "\$a" == --defaults-extra-file=* ]] && pw=\$(sed -n 's/^password="\(.*\)"\$/\1/p' "\${a#--defaults-extra-file=}")
done
if [[ -z "\$pw" ]]; then
    sql=\$(cat); p=\$(sed -n "s/.*ALTER USER 'root'@'localhost' .*BY '\\([^']*\\)'.*/\\1/p" <<< "\$sql"); [[ -n "\$p" ]] && echo "\$p" > "${D}/root.pass"; exit 0
fi
[[ "\$pw" == "\$(cat "${D}/root.pass" 2>/dev/null)" ]] || exit 1
if [[ "\$me" == mysqldump ]]; then
    db="\${@: -1}"; echo "mysqldump \$db" >> "${D}/calls"
    [[ "\$db" == "\${STUB_FAIL_DUMP:-none}" ]] && exit 2
    echo "-- dump of \$db"; exit 0
fi
for a in "\$@"; do
    case "\$a" in
        *"SELECT VERSION()"*) echo "11.4.4-MariaDB"; exit 0 ;;
        *"schema_name FROM information_schema.schemata"*) [[ -n "\${STUB_DBS:-}" ]] && tr ' ' '\n' <<< "\$STUB_DBS"; exit 0 ;;
    esac
done
exit 0
STUB
    for c in mariadb mysql mysqldump; do ln -sf dbclient "${D}/bin/${c}"; done
    printf '#!/bin/bash\n[[ -n "${STUB_DUMP_RUNNING:-}" ]]\n' > "${D}/bin/pgrep"; printf '#!/bin/bash\necho "Mem: 4096 1000 3000"\n' > "${D}/bin/free"
    chmod +x "${D}/bin/"*
    cat > "${D}/run.sh" <<RUN
set -euo pipefail
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
export CIPI_LIB="${D}/lib" CIPI_CONFIG="${D}/cfg" CIPI_LOG="${D}/log"
export DB_MYSQL_ETC="${D}/etc" DB_MYSQL_DATA="${D}/data/mysql" APT_SOURCES_DIR="${D}/sources" DB_UNINSTALL_DUMPS="${D}/dumps"
export PATH="${D}/bin:\${PATH}"
source "${D}/lib/vault.sh" 2>/dev/null; source "${D}/lib/common.sh"; source "${D}/lib/db.sh"
vault_read() { cat "\${CIPI_CONFIG}/\$1"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "\${CIPI_CONFIG}/\$1"; }
cipi_notify() { echo "notify \$3" >> "${D}/calls"; }
log_action() { echo "\$*" >> "${D}/actions.log"; }
app_read() { cat "${D}/env/\$1" 2>/dev/null; }
"\$@"
RUN
}
sw() { bash "${D}/run.sh" "$@" </dev/null 2>&1; }
swo() { bash "${D}/run.sh" "$@" </dev/null 2>/dev/null; }
installed() { jq -r '.db_engines.mariadb.installed' "${D}/cfg/server.json"; }
cat > "${TMP}/ptyrun.py" <<'PY'
import os, pty, select, subprocess, sys
answers = sys.argv[1].encode(); m, s = pty.openpty()
p = subprocess.Popen(sys.argv[2:], stdin=s, stdout=s, stderr=s, close_fds=True); os.close(s)
out = b''; sent = False; idle = 0
while True:
    r, _, _ = select.select([m], [], [], 0.3)
    if r:
        try: d = os.read(m, 4096)
        except OSError: break
        if not d: break
        out += d; idle = 0
    elif p.poll() is not None: break
    else:
        idle += 1
        # A question nobody answers: the terminal goes away.
        if sent and idle > 10: p.terminate(); break
    if not sent and (b'Choice' in out or b'[y/N]' in out):
        os.write(m, answers); sent = True
p.wait(); sys.stdout.write(out.decode('utf-8', 'replace').replace('\r', '')); sys.exit(p.returncode)
PY
tty() { python3 "${TMP}/ptyrun.py" "$1" bash "${D}/run.sh" "${@:2}"; }

echo "--- the plan"
reset
o=$(swo _db_uninstall_engine mariadb --plan --json); r=$?
[[ $r -eq 0 ]] && jq -e '.engine == "mariadb" and .server == "mariadb" and .default and .answers and .databases == [] and .apps == []
    and .switch.to == "mysql" and .switch.possible and (.remove.needs_force | not) and .remove.default_after == null and .remove.engines_after == []' <<< "$o" >/dev/null \
    && pass "an empty MariaDB, the default: --switch possible, --remove leaves no engine" || fail "plan empty: ${o}"
jq '.shop = {"engine":"mariadb","domain":"shop.test"} | .rds = {"engine":"mariadb","aws":{"database":{"attached":true,"name":"rds"}}}
    | .ext = {"engine":"mariadb"} | .lite = {"engine":"mariadb"} | .node = {"engine":""} | .wp = {"custom":true,"databases":[{"engine":"mariadb","name":"wpdb"}]}
    | .pg = {"engine":"pgsql"}' "${D}/cfg/apps.json" > "${D}/a" && mv "${D}/a" "${D}/cfg/apps.json"
printf 'DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\n' > "${D}/env/shop"
printf 'DB_HOST="prod.cluster-abc.eu-south-1.rds.amazonaws.com"\nDB_PORT=3306\n' > "${D}/env/ext"
printf 'DB_CONNECTION=sqlite\nDB_HOST=127.0.0.1\n' > "${D}/env/lite"
printf 'DB_HOST=localhost:3306\n' > "${D}/env/wp"
o=$(STUB_DBS="shop wpdb" swo _db_uninstall_engine mariadb --plan --json)
jq -e '.databases == ["shop","wpdb"] and (.apps_local | sort) == ["shop","wp"] and (.apps_elsewhere | sort) == ["ext","lite","rds"]
    and ([.apps[] | select(.app == "ext")][0].database == "prod.cluster-abc.eu-south-1.rds.amazonaws.com")
    and ([.apps[] | select(.app == "rds")][0].database == "rds")
    and (.switch.possible | not) and .remove.needs_force and ([.apps[].app] | index("node") | not) and ([.apps[].app] | index("pg") | not)' <<< "$o" >/dev/null \
    && pass "apps: .env on this server = local (a linked database too); RDS, another DB_HOST, sqlite = elsewhere; other engines not listed" || fail "plan apps: ${o}"
o=$(STUB_DBS="shop wpdb" sw _db_uninstall_engine mariadb --plan); r=$?
[[ $r -eq 0 ]] && grep -q 'Databases   2: shop wpdb' <<< "$o" && grep -q "Apps whose .env reads the database on this server:.* shop wp" <<< "$o" \
    && grep -q 'ext (prod.cluster-abc.eu-south-1.rds.amazonaws.com)' <<< "$o" && grep -q 'rds (RDS)' <<< "$o" && grep -q -- '--switch    not on this server' <<< "$o" \
    && [[ "$(installed)" == true ]] && ! grep -q 'purge' "${D}/calls" \
    && pass "--plan for a person: the same, and nothing changed" || fail "plan text: ${o}"

echo "--- what is refused"
o=$(sw _db_uninstall_engine); r=$?
[[ $r -ne 0 ]] && grep -q 'Usage: cipi db uninstall <mariadb|mysql|pgsql> \[--switch | --remove\]' <<< "$o" && pass "no engine: the usage" || fail "usage: ${o}"
o=$(sw _db_uninstall_engine mysql --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'Port 3306 runs MariaDB, not MySQL' <<< "$o" && pass "the other server's name: refused (it is not what runs)" || fail "wrong name: ${o}"
o=$(sw _db_uninstall_engine pgsql --remove --yes); r=$?
[[ $r -ne 0 ]] && grep -q 'PostgreSQL is not installed' <<< "$o" && pass "an engine that is not installed" || fail "not installed: ${o}"
o=$(sw _db_uninstall_engine mariadb --switch --remove); r=$?
[[ $r -ne 0 ]] && grep -q -- '--switch or --remove, not both' <<< "$o" && pass "--switch and --remove together" || fail "both: ${o}"
o=$(sw _db_uninstall_engine mariadb --switch=pgsql); r=$?
[[ $r -ne 0 ]] && grep -q -- '--switch replaces MariaDB with MySQL' <<< "$o" && pass "--switch=<something else>" || fail "switch=: ${o}"
o=$(STUB_DBS="shop wpdb" sw _db_uninstall_engine mariadb); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'Apps still read their database on this server: shop wp' <<< "$o" && grep -q -- '--remove --force' <<< "$o" \
    && pass "no terminal, apps whose .env reads this server: refused, --force named" || fail "local apps: ${o}"
o=$(STUB_DBS="shop wpdb" sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'Apps still read their database on this server' <<< "$o" && pass "…--yes is not --force" || fail "yes≠force: ${o}"
jq 'del(.shop) | del(.wp)' "${D}/cfg/apps.json" > "${D}/a" && mv "${D}/a" "${D}/cfg/apps.json"
o=$(STUB_DBS="shop" sw _db_uninstall_engine mariadb); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'never implicit: cipi db uninstall mariadb --remove --yes' <<< "$o" && pass "no terminal, no --yes: never implicit" || fail "implicit: ${o}"
o=$(STUB_DBS="shop" STUB_DUMP_RUNNING=1 sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'A database dump is running' <<< "$o" && pass "a dump running: refused" || fail "dump running: ${o}"
o=$(STUB_DOWN=1 sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'does not answer: its databases cannot be dumped first' <<< "$o" && grep -q -- '--no-dump' <<< "$o" \
    && pass "a server that does not answer: refused, --no-dump named" || fail "down: ${o}"
o=$(STUB_DBS="shop" STUB_SIM_EXTRA=monitoring-agent sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'would also remove: monitoring-agent' <<< "$o" && [[ -d "${D}/data/mysql" ]] \
    && pass "apt would take something else with it: refused before anything" || fail "sim extra: ${o}"
o=$(STUB_DBS="shop" STUB_SIM_EXTRA=mariadb-client sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'would also remove: mariadb-client' <<< "$o" \
    && pass "…the client among it: refused too (it is what stays)" || fail "sim client: ${o}"
o=$(STUB_DBS="shop tenant1" STUB_FAIL_DUMP=tenant1 sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true && -d "${D}/data/mysql" ]] && grep -q "The dump of 'tenant1' failed — nothing changed" <<< "$o" \
    && ! grep -q 'apt-get.* purge -y' "${D}/calls" && ! grep -q 'systemctl stop' "${D}/calls" \
    && pass "a dump that fails: nothing changed (not stopped, not purged)" || fail "dump fails: ${o} $(cat "${D}/calls")"

echo "--- --remove: the default engine, with apps that read theirs elsewhere (the RDS case)"
: > "${D}/calls"; rm -rf "${D}/dumps"; mkdir -p "${D}/dumps"
o=$(STUB_DBS="shop ext" swo _db_uninstall_engine mariadb --remove --yes --json); r=$?
dump=$(jq -r '.dumps // empty' <<< "$o"); kept=$(jq -r '.data_kept // empty' <<< "$o")
[[ $r -eq 0 ]] && jq -e '.action == "removed" and .engine == "mariadb" and .server == "mariadb" and (.installed | not) and .databases == ["shop","ext"]
    and .default == null and .engines == [] and .apps_local == [] and (.apps_elsewhere | sort) == ["ext","lite","rds"]' <<< "$o" >/dev/null \
    && pass "--json: removed, no engine left, the apps that read theirs elsewhere — the answer alone on standard output" || fail "remove json: rc=${r} ${o}"
[[ -n "$dump" && -s "${dump}/shop.sql.gz" && -s "${dump}/ext.sql.gz" ]] && zcat "${dump}/shop.sql.gz" | grep -q 'dump of shop' \
    && [[ "$(stat -c %a "$dump")" == 700 && "$(stat -c %a "${dump}/shop.sql.gz")" == 600 ]] \
    && pass "a last dump of every database, root only" || fail "dumps: $(ls -la "$dump" 2>&1)"
[[ -n "$kept" && -f "${kept}/ibdata1" && ! -e "${D}/data/mysql" ]] && [[ "$kept" == "${D}/data/mysql.mariadb-removed-"* ]] \
    && pass "the data directory moved aside, not deleted" || fail "data: ${kept}"
grep -qx mariadb-client "${D}/pkgs" && grep -qx mariadb-client-core "${D}/pkgs" && grep -qx mariadb-common "${D}/pkgs" && grep -qx mysql-common "${D}/pkgs" \
    && ! grep -qx mariadb-server "${D}/pkgs" && ! grep -qx mariadb-server-core "${D}/pkgs" && ! grep -qx galera-4 "${D}/pkgs" \
    && grep -q 'apt-mark manual .*mariadb-client' "${D}/calls" \
    && pass "the server's packages gone, the client's kept (and marked manual)" || fail "pkgs: $(paste -sd' ' "${D}/pkgs")"
[[ "$(grep -n 'mysqldump\|systemctl stop\|purge -y' "${D}/calls" | cut -d: -f2 | awk '{print $1 $2}' | uniq | paste -sd' ' -)" == "mysqldumpshop mysqldumpext systemctlstop apt-get-o" ]] \
    && pass "in that order: the dumps, then the stop, then apt" || fail "order: $(grep -n 'mysqldump\|systemctl stop\|purge -y' "${D}/calls")"
jq -e '(.db_engines.mariadb.installed | not) and (has("db_root_password") | not) and .db_default_engine == "mariadb"' "${D}/cfg/server.json" >/dev/null \
    && [[ "$(jq -c '.mariadb' "${D}/cfg/databases.json")" == "{}" ]] && [[ ! -f "${D}/etc/mariadb.conf.d/99-cipi.cnf" ]] \
    && pass "server.json: not installed, no root password; the registry emptied; Cipi's tuning set aside" || fail "state: $(cat "${D}/cfg/server.json") $(cat "${D}/cfg/databases.json") $(ls "${D}/etc/mariadb.conf.d")"
grep -q 'DB ENGINE UNINSTALLED: mariadb (mariadb) dumps=' "${D}/actions.log" && grep -q 'notify db_uninstall' "${D}/calls" && pass "logged, and notified (db_uninstall)" || fail "log"

echo "--- afterwards: a server with no database server"
o=$(swo _db_engines --json)
jq -e '(.local | not) and ([.engines[] | select(.status == "installed")] | length == 0)' <<< "$o" >/dev/null && pass "cipi db engines --json: local false" || fail "engines json: ${o}"
o=$(sw _db_engines); grep -q 'No database server on this machine' <<< "$o" && pass "cipi db engines: said so" || fail "engines: ${o}"
o=$(sw bash -c 'source "$CIPI_LIB/service.sh"; _resolve_services all' 2>&1 || true)
o=$(bash -c "set -euo pipefail; export CIPI_LIB='${D}/lib' CIPI_CONFIG='${D}/cfg' CIPI_LOG='${D}/log' PATH='${D}/bin:${PATH}'; source '${D}/lib/common.sh'; vault_read() { cat \"\${CIPI_CONFIG}/\$1\"; }; source '${D}/lib/service.sh'; _resolve_services all" 2>&1)
! grep -qw 'mariadb\|mysql' <<< "$o" && grep -qw nginx <<< "$o" && pass "the service list (the monitor's): no mariadb to call down" || fail "services: ${o}"
o=$(sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 ]] && grep -q 'MariaDB is not installed' <<< "$o" && pass "again: not installed" || fail "again: ${o}"
o=$(sw _db_install_engine mariadb); r=$?
[[ $r -eq 0 && "$(installed)" == true ]] && grep -qx mariadb-server "${D}/pkgs" && pass "cipi db install mariadb: one again" || fail "install again: rc=${r} ${o}"
o=$(bash -c "set -euo pipefail; export CIPI_LIB='${D}/lib' CIPI_CONFIG='${D}/cfg' CIPI_LOG='${D}/log' PATH='${D}/bin:${PATH}'; source '${D}/lib/common.sh'; vault_read() { cat \"\${CIPI_CONFIG}/\$1\"; }; source '${D}/lib/service.sh'; _resolve_services all" 2>&1)
grep -qw mariadb <<< "$o" && pass "…and it is a service of the machine again" || fail "services after install: ${o}"

echo "--- --remove with apps that still read this server"
reset
jq '.shop = {"engine":"mariadb"}' "${D}/cfg/apps.json" > "${D}/a" && mv "${D}/a" "${D}/cfg/apps.json"; printf 'DB_HOST=127.0.0.1\n' > "${D}/env/shop"
o=$(STUB_DBS="shop" sw _db_uninstall_engine mariadb --remove --force --no-dump); r=$?
[[ $r -eq 0 && "$(installed)" == false ]] && grep -q 'Without a database until their .env points elsewhere: shop' <<< "$o" && [[ -z "$(ls -A "${D}/dumps")" ]] \
    && ! grep -q mysqldump "${D}/calls" && pass "--force --no-dump: removed, the app named, no dump made" || fail "force: rc=${r} ${o}"
reset
o=$(STUB_FAIL_PURGE=1 sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true && -f "${D}/data/mysql/ibdata1" && -f "${D}/etc/mariadb.conf.d/99-cipi.cnf" ]] && grep -q 'apt could not remove MariaDB' <<< "$o" \
    && grep -q 'systemctl start mariadb' "${D}/calls" && pass "apt fails: the data and the tuning back in their place, the server started" || fail "purge fails: rc=${r} ${o}"

echo "--- the default moves to the engine that is left"
reset
jq '.db_engines.pgsql = {"installed": true, "root_password": "pg"}' "${D}/cfg/server.json" > "${D}/a" && mv "${D}/a" "${D}/cfg/server.json"
echo postgresql >> "${D}/pkgs"; printf '#!/bin/bash\nexit 0\n' > "${D}/bin/psql"; chmod +x "${D}/bin/psql"
o=$(swo _db_uninstall_engine mariadb --remove --yes --json); r=$?
[[ $r -eq 0 ]] && jq -e '.default == "pgsql" and .engines == ["pgsql"]' <<< "$o" >/dev/null && [[ "$(jq -r '.db_default_engine' "${D}/cfg/server.json")" == pgsql ]] \
    && pass "MariaDB removed where PostgreSQL is installed: PostgreSQL is the default" || fail "default moves: rc=${r} ${o}"

echo "--- --switch: cipi db switch, under its rule"
reset
o=$(STUB_DBS=shop sw _db_uninstall_engine mariadb --switch --yes); r=$?
[[ $r -ne 0 && "$(installed)" == true ]] && grep -q 'runs only on a server with no databases on port 3306' <<< "$o" && pass "with a database: refused, as cipi db switch" || fail "switch with dbs: ${o}"
o=$(swo _db_uninstall_engine mariadb --switch --yes --json); r=$?
[[ $r -eq 0 ]] && jq -e '.action == "switched" and .from == "mariadb" and .server == "mysql" and .installed' <<< "$o" >/dev/null \
    && [[ "$(jq -r '.db_engines.mariadb.server' "${D}/cfg/server.json")" == mysql ]] && grep -qx mysql-server "${D}/pkgs" \
    && pass "an empty server: MySQL in MariaDB's place; --json says switched" || fail "switch: rc=${r} ${o}"
o=$(sw _db_uninstall_engine mariadb --remove --yes); r=$?
[[ $r -ne 0 ]] && grep -q 'Port 3306 runs MySQL, not MariaDB — cipi db uninstall mysql' <<< "$o" && pass "now it is MySQL: 'mariadb' is the other one's name" || fail "name after switch: ${o}"
o=$(SUDO_USER=www-data swo _db_uninstall_engine mariadb --plan --json)
jq -e '.server == "mysql" and .engine == "mariadb"' <<< "$o" >/dev/null && pass "…the panel, which knows the engine by its id, is let through" || fail "panel id: ${o}"
o=$(swo _db_uninstall_engine mysql --plan --json)
jq -e '.server == "mysql" and .label == "MySQL" and .switch.to == "mariadb"' <<< "$o" >/dev/null && pass "cipi db uninstall mysql: the same, the other way" || fail "mysql plan: ${o}"

if command -v python3 >/dev/null 2>&1; then
    echo "--- on a terminal: asked which"
    reset
    o=$(tty $'3\n' _db_uninstall_engine mariadb); r=$?
    [[ $r -eq 0 && "$(installed)" == true ]] && grep -q 'Replace it with MySQL' <<< "$o" && grep -q 'Remove it: no database server on port 3306' <<< "$o" && grep -q 'Cancelled' <<< "$o" \
        && pass "the two choices and a way out; Enter or 3 = as it was" || fail "menu cancel: rc=${r} ${o}"
    o=$(tty $'2\n' _db_uninstall_engine mariadb); r=$?
    [[ "$(installed)" == true ]] && grep -q 'Remove MariaDB?' <<< "$o" && pass "remove: asked again before anything (no answer = unchanged)" || fail "menu remove: rc=${r} ${o}"
    o=$(tty $'y\n' _db_uninstall_engine mariadb --remove); r=$?
    [[ $r -eq 0 && "$(installed)" == false ]] && grep -q 'MariaDB removed — the command-line client stays' <<< "$o" && pass "--remove on a terminal: one question, yes = removed" || fail "tty remove: rc=${r} ${o}"
fi

echo "--- a Laravel app on a server with no database server"
grep -q 'db_local=false' "${LIB}/app.sh" && grep -q "is created without a database here" "${LIB}/app.sh" && ! grep -q 'error "No database engine installed"' "${LIB}/app.sh" \
    && pass "cipi app create: no longer refused — created without one, DB_* in .env to point elsewhere" || fail "app create"
grep -q "No database server on this machine: '\${name}' cannot be made here" "${LIB}/app.sh" && pass "--db on such a server: said, with --no-db" || fail "app --db"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
