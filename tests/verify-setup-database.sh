#!/bin/bash
# setup.sh and the database server: MariaDB (the default), or none.
#  - Asked at the start, before the plan; DATABASE=mariadb|none answers it.
#    Enter, no terminal and nothing in the environment: MariaDB. A value that
#    is neither stops the installer before it does anything.
#  - None: the plan and the summary say so and promise no MariaDB password;
#    only the client is installed; server.json says "not installed" — the state
#    `cipi db uninstall mariadb --remove` leaves.
#  - From there: `cipi db engines`, the monitor's list and `cipi disk db` know
#    there is none; `cipi db install mariadb` puts one there; the first engine
#    installed is the default, and a default that is installed stays.
# apt, dpkg, systemctl and the clients are stubs that keep state; setup.sh's
# functions run on a copy that writes under the temp dir: no root, no network.
# Run from repo root: bash tests/verify-setup-database.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"; S="${ROOT}/setup.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
unset DATABASE
echo "=== setup.sh: MariaDB, or no database server ==="

for f in setup.sh cipi lib/db.sh lib/disk.sh; do bash -n "${ROOT}/${f}" && pass "${f} parses" || fail "${f} parse"; done
command -v jq >/dev/null 2>&1 || { pass "(no jq: the rest is not run)"; echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit; }
fn() { sed -n "/^$1()/,/^}/p" "$S"; }

D="${TMP}/d"
reset() {   # a machine with nothing on it, and what setup_ssh has written
    rm -rf "$D"; mkdir -p "${D}/bin" "${D}/etc/cipi" "${D}/etc/apt/sources.list.d" "${D}/etc/mysql/mariadb.conf.d" "${D}/log" "${D}/lib"
    cp -r "${LIB}/." "${D}/lib/"
    printf 'mariadb_setup_apt_repo() { return 0; }\ncipi_sanitize_broken_apt_sources() { :; }\n' > "${D}/lib/php-apt.sh"
    echo '{"app_ssh_default":"disabled","ssh_hardening":"high","root_password":"RootPass1"}' > "${D}/etc/cipi/server.json"
    echo '{}' > "${D}/etc/cipi/apps.json"; echo '{}' > "${D}/etc/cipi/databases.json"
    : > "${D}/pkgs"; : > "${D}/calls"
    cat > "${D}/bin/apt-get" <<STUB
#!/bin/bash
echo "apt-get \$*" >> "${D}/calls"
args=(); for a in "\$@"; do [[ "\$a" == -* || "\$a" == DPkg::* ]] || args+=("\$a"); done
[[ "\${args[0]:-}" == install ]] && for p in "\${args[@]:1}"; do grep -qx "\$p" "${D}/pkgs" || echo "\$p" >> "${D}/pkgs"; done
exit 0
STUB
    cat > "${D}/bin/systemctl" <<STUB
#!/bin/bash
echo "systemctl \$*" >> "${D}/calls"
if [[ "\$1" == cat ]]; then
    case "\$2" in
        mariadb.service)    grep -qx mariadb-server "${D}/pkgs" ;;
        postgresql.service) grep -qx postgresql "${D}/pkgs" ;;
        *) exit 1 ;;
    esac
    exit \$?
fi
exit 0
STUB
    printf '#!/bin/bash\n[[ -t 0 ]] || cat >/dev/null\nexit 0\n' > "${D}/bin/mysql"; cp "${D}/bin/mysql" "${D}/bin/mariadb"
    printf '#!/bin/bash\nexit 0\n' > "${D}/bin/psql"
    printf '#!/bin/bash\n[[ "$*" == *"SHOW config_file"* ]] && echo "%s/pg/postgresql.conf"; exit 0\n' "$D" > "${D}/bin/sudo"
    printf '#!/bin/bash\necho "Mem: 4096 1000 3000"\n' > "${D}/bin/free"
    mkdir -p "${D}/pg"; chmod +x "${D}/bin/"*
}
# The installer's functions, with set -e and pipefail as the installer runs.
# The screen is never cleared, the terminal is a file ($D/tty) or not there.
FNS=$(for f in _cipi_apt_notice_if_locked _cipi_apt_update _cipi_apt_install step_msg _cipi_source_apt_helpers collect_database confirm_plan \
        _ssh_key_describe install_database _mariadb_apt_source install_database_client install_mariadb final_summary _setup_optional_wizard; do fn "$f"; done; sed -n "/^CIPI_OS=/p; /^cipi_os_id()/p; /^cipi_os_name()/p" "$S")
I() {   # <code>
    { echo 'RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""; APT_OPTS=""'
      echo 'clear() { :; }; sleep() { :; }; fuser() { return 1; }; hostname() { echo srv1; }'
      echo "CIPI_LIB='${D}/lib'; PHP_DEFAULT=8.6; PHP_INSTALLED=8.6; PHP_DEFAULT_SKIPPED=; BUILD=9.9.9; MARIADB_SOURCE="
      echo 'SSH_HARDENING="${SSH_HARDENING:-high}"; SSH_PUBKEYS=(); SERVER_IP=1.2.3.4; SERVER_IP_KIND=given'
      echo 'DATABASE="${DATABASE:-}"; detect_server_ip() { :; }; _server_ip_note() { :; }; _setup_git_token() { :; }; _setup_server_domain() { :; }'
      echo "$FNS" | sed -e "s#/etc/cipi#${D}/etc/cipi#g; s#/etc/mysql#${D}/etc/mysql#g; s#/etc/apt/#${D}/etc/apt/#g; s#< /dev/tty#<\&3#g"
      if [[ -f "${D}/tty" ]]; then echo "_has_tty() { return 0; }; exec 3< '${D}/tty'"; else echo '_has_tty() { return 1; }'; fi
      echo "$1"; } > "${TMP}/i.sh"
    PATH="${D}/bin:${PATH}" bash -c 'set -e; set -o pipefail; source "$0"' "${TMP}/i.sh" 2>&1 </dev/null
}
TTY() { printf '%b' "$1" > "${D}/tty"; I "$2"; local r=$?; rm -f "${D}/tty"; return $r; }
SJ() { jq -r "$1" "${D}/etc/cipi/server.json"; }
reset

echo "--- the question"
ASK='collect_database; echo "db=$DATABASE"'
[[ "$(I "$ASK")" == "db=mariadb" ]] && pass "no terminal, nothing in the environment: MariaDB, and nothing is printed" || fail "default: $(I "$ASK")"
ok=true; for v in none NONE 2; do [[ "$(DATABASE=$v I "$ASK")" == "db=none" ]] || { ok=false; fail "DATABASE=${v}"; }; done
$ok && pass "DATABASE=none (or NONE, or 2): none"
ok=true; for v in mariadb MariaDB 1; do [[ "$(DATABASE=$v I "$ASK")" == "db=mariadb" ]] || { ok=false; fail "DATABASE=${v}"; }; done
$ok && pass "DATABASE=mariadb (or 1): MariaDB"
ok=true
for v in no off mysql pgsql nome 0; do
    o=$(DATABASE=$v I "$ASK"); r=$?
    [[ $r -ne 0 && "$o" == *"DATABASE is mariadb or none, not '${v}'"* && "$o" != *"db="* ]] || { ok=false; fail "DATABASE=${v}: rc=${r} ${o}"; }
done
$ok && pass "anything else (no, off, mysql, a typo): the installer stops — not read as one or the other"
o=$(TTY '\n' "$ASK")
[[ "$o" == *"1) MariaDB (default)"*"2) None"*"https://mario.web.ap.it"*"cipi db install mariadb"*"db=mariadb" ]] \
    && pass "asked on a terminal: the two in words, where databases can live, how to add one later — and Enter is MariaDB" || fail "enter: ${o}"
[[ "$(TTY '2\n' "$ASK")" == *"db=none" && "$(TTY 'none\n' "$ASK")" == *"db=none" ]] && pass "…2 or none: none" || fail "tty none"
[[ "$(TTY '1\n' "$ASK")" == *"db=mariadb" && "$(TTY 'mariadb\n' "$ASK")" == *"db=mariadb" ]] && pass "…1 or mariadb: MariaDB" || fail "tty mariadb"
o=$(TTY 'n\n3\n2\n' "$ASK"); [[ "$(grep -c '1 (MariaDB) or 2 (none)\.' <<< "$o")" == 2 && "$o" == *"db=none" ]] && pass "…n, 3: asked again" || fail "garbage: ${o}"
o=$(DATABASE=none TTY '1\n' "$ASK"); [[ "$o" == "db=none" ]] && pass "the environment answers before the question: not asked" || fail "env before prompt: ${o}"
body=$(fn main | grep -oE '^    [a-z_]+' | tr -d ' ' | paste -sd' ' -)
[[ "$body" == *" collect_ssh_keys collect_database confirm_plan install_basics "* && "$body" == *" install_firewall install_database install_php "* ]] \
    && pass "main: asked before the plan and before anything is installed; installed where MariaDB always was" || fail "main: ${body}"

echo "--- the plan"
o=$(DATABASE=none I confirm_plan)
[[ "$o" == *"None on this server"* && "$o" == *"root password · Valkey password"* && "$o" != *"MariaDB"* ]] && pass "none: said, and no MariaDB in the stack or among the passwords" || fail "plan none: ${o}"
o=$(DATABASE=none SSH_HARDENING=low I confirm_plan)
[[ "$o" == *"  Valkey password (root keeps the password it has)"* && "$o" != *"MariaDB"* ]] && pass "…with low SSH hardening: the Valkey password alone" || fail "plan none low: ${o}"
o=$(DATABASE=mariadb I confirm_plan)
[[ "$o" == *"Nginx · MariaDB 11.4 · PHP"* && "$o" == *"root password · MariaDB root password · Valkey password"* && "$o" != *"None on this server"* ]] && pass "MariaDB: the plan as it was" || fail "plan mariadb: ${o}"

echo "--- MariaDB, the default"
o=$(DATABASE=mariadb I install_database); r=$?
[[ $r -eq 0 ]] && grep -qx mariadb-server "${D}/pkgs" && grep -qx mariadb-client "${D}/pkgs" && [[ "$o" == *"✓ MariaDB (MariaDB.org 11.4, buffer_pool: 1G)"* ]] \
    && [[ -f "${D}/etc/mysql/mariadb.conf.d/99-cipi.cnf" && "$(SJ '.db_engines.mariadb.installed')" == true && "$(SJ '.db_default_engine')" == mariadb && "$(SJ '.db_root_password | length')" == 40 && "$(SJ .root_password)" == RootPass1 ]] \
    && pass "the server, its tuning, its root password: as before" || fail "mariadb: rc=${r} ${o} $(SJ .)"

echo "--- none"
reset
o=$(DATABASE=none I install_database); r=$?
[[ $r -eq 0 && "$(cat "${D}/pkgs")" == "mariadb-client" && "$o" == *"No database server on this machine — client only (MariaDB.org 11.4)"* ]] \
    && pass "only the client is installed" || fail "none: rc=${r} ${o} pkgs=$(paste -sd' ' "${D}/pkgs")"
! grep -q 'systemctl' "${D}/calls" && [[ -z "$(ls -A "${D}/etc/mysql/mariadb.conf.d")" ]] && pass "…no service started, no server configuration" || fail "none calls: $(cat "${D}/calls")"
[[ "$(jq -cS . "${D}/etc/cipi/server.json")" == '{"app_ssh_default":"disabled","db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":false,"port":3306}},"root_password":"RootPass1","ssh_hardening":"high"}' ]] \
    && [[ "$(stat -c %a "${D}/etc/cipi/server.json")" == 600 && "$(stat -c %a "${D}/etc/cipi")" == 700 ]] \
    && pass "server.json: MariaDB written down as not installed, no password for it, the rest kept, root only" || fail "server.json: $(SJ .)"
cp "${D}/etc/cipi/server.json" "${TMP}/none.json"
DATABASE=none I install_database >/dev/null; cmp -s "${TMP}/none.json" "${D}/etc/cipi/server.json" && pass "a second run changes nothing" || fail "second run: $(SJ .)"
echo '{"db_root_password":"S3cret","db_default_engine":"pgsql","db_engines":{"mariadb":{"installed":true,"port":3306,"server":"mysql"},"pgsql":{"installed":true}}}' > "${D}/etc/cipi/server.json"
DATABASE=none I install_database >/dev/null
[[ "$(jq -cS . "${D}/etc/cipi/server.json")" == '{"db_default_engine":"pgsql","db_engines":{"mariadb":{"installed":true,"port":3306,"server":"mysql"},"pgsql":{"installed":true}},"db_root_password":"S3cret"}' ]] \
    && pass "the installer run again on a server that has engines: their record and the password stay" || fail "record overwritten: $(SJ .)"
cp "${TMP}/none.json" "${D}/etc/cipi/server.json"

echo "--- the summary"
printf 'vault_read() { cat "%s/etc/cipi/$1"; }\n' "$D" > "${D}/lib/vault.sh"; cp "${LIB}/credentials.sh" "${D}/lib/credentials.sh"
o=$(DATABASE=none I "_confirm_credentials_saved() { :; }; final_summary")
[[ "$o" == *"INSTALLED SUCCESSFULLY"* && "$o" == *"RootPass1"* && "$o" == *"Database:       none on this server"*"cipi app env <app>"* && "$o" == *"cipi db install mariadb"* && "$o" != *"PostgreSQL next to MariaDB"* && "$o" != *":3306"* ]] \
    && pass "none: no MariaDB among the credentials, where an app's database is written, how to add one" || fail "summary none: ${o}"
o=$(DATABASE=mariadb I "_confirm_credentials_saved() { :; }; final_summary")
[[ "$o" == *"PostgreSQL next to MariaDB"* && "$o" != *"none on this server"* ]] && pass "MariaDB: the summary as it was" || fail "summary mariadb: ${o}"
cp "${LIB}/vault.sh" "${D}/lib/vault.sh"

echo "--- the server it makes"
cat > "${TMP}/run.sh" <<RUN
set -euo pipefail
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
export CIPI_LIB="${D}/lib" CIPI_CONFIG="${D}/etc/cipi" CIPI_LOG="${D}/log" DB_MYSQL_ETC="${D}/etc/mysql" DB_MYSQL_DATA="${D}/data" PATH="${D}/bin:\${PATH}"
source "${D}/lib/vault.sh" 2>/dev/null; source "${D}/lib/common.sh"; source "${D}/lib/db.sh"
vault_read() { cat "\${CIPI_CONFIG}/\$1"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "\${CIPI_CONFIG}/\$1"; }
cipi_notify() { :; }
log_action() { echo "\$*" >> "${D}/actions.log"; }
"\$@"
RUN
C() { bash "${TMP}/run.sh" "$@" </dev/null 2>&1; }
SVC='source "$CIPI_LIB/service.sh"; _resolve_services all'
o=$(C _db_engines --json); jq -e '(.local | not) and .default == "mariadb" and ([.engines[] | select(.status == "installed")] == [])' <<< "$o" >/dev/null && pass "cipi db engines --json: local false, what the panel reads" || fail "engines: ${o}"
o=$(C eval "$SVC"); [[ " $o " == *" nginx "* && ! " $o " =~ \ (mariadb|mysql)\  ]] && pass "the monitor's services: no mariadb to call down" || fail "services: ${o}"
o=$(C eval 'source "$CIPI_LIB/disk.sh"; _disk_db_mariadb; echo "[end]"'); [[ "$o" == "[end]" ]] && pass "cipi disk db: nothing for MariaDB, and not that it \"did not answer\"" || fail "disk: ${o}"
o=$(C _db_create --name=shop); r=$?
[[ $r -ne 0 && "$o" == *"MariaDB is not installed. Run: cipi db install mariadb"* ]] && pass "cipi db create: refused, with the command that installs one" || fail "create: ${o}"

echo "--- a database server later"
o=$(C _db_install_engine mariadb); r=$?
[[ $r -eq 0 && "$o" == *"MariaDB installed on port 3306"* && "$o" != *"default engine is now"* && "$(SJ '.db_engines.mariadb.installed')" == true && "$(SJ '.db_default_engine')" == mariadb && "$(SJ '.db_root_password | length')" == 40 && "$(SJ .root_password)" == RootPass1 ]] \
    && grep -qx mariadb-server "${D}/pkgs" && [[ -f "${D}/etc/mysql/mariadb.conf.d/99-cipi.cnf" ]] && pass "cipi db install mariadb: the server, its tuning, its root password" || fail "install later: rc=${r} ${o} $(SJ .)"
o=$(C eval "$SVC"); [[ " $o " == *" mariadb "* ]] && pass "…and it is a service of the machine" || fail "services after: ${o}"
o=$(C _db_install_engine pgsql); r=$?
[[ $r -eq 0 && "$(SJ '.db_default_engine')" == mariadb && "$o" == *"Set as default: "*"cipi db default pgsql"* && "$o" != *"default engine is now"* ]] && pass "PostgreSQL next to it: MariaDB stays the default, as always" || fail "pgsql next to: rc=${r} ${o}"
reset; cp "${TMP}/none.json" "${D}/etc/cipi/server.json"
o=$(C _db_install_engine pgsql); r=$?
[[ $r -eq 0 && "$(SJ '.db_default_engine')" == pgsql && "$(SJ '.db_engines.mariadb.installed')" == false && "$o" == *"The default engine is now PostgreSQL (pgsql)"* && "$o" != *"Set as default"* ]] \
    && pass "PostgreSQL alone, on a server with none: it is the default" || fail "pgsql first: rc=${r} ${o} $(SJ .)"
[[ "$(C db_resolve_engine_arg)" == pgsql ]] && pass "…so cipi db create and cipi app create use it (they asked for MariaDB)" || fail "resolve: $(C db_resolve_engine_arg)"
o=$(C _db_install_engine mariadb); [[ "$(SJ '.db_default_engine')" == pgsql && "$o" != *"default engine is now"* ]] && pass "…MariaDB added after it: PostgreSQL stays the default" || fail "mariadb second: ${o}"

echo "--- said where it is looked for"
grep -q 'DATABASE=none' "${ROOT}/cipi" && pass "cipi help db" || fail "help"
grep -q 'setup.sh | DATABASE=none bash' "${ROOT}/README.md" && pass "the README" || fail "readme"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
