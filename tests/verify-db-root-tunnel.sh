#!/bin/bash
# Root of MariaDB/MySQL at 127.0.0.1, where an SSH tunnel ends (cipi credentials, cipi link).
#  - a server made by setup.sh, `cipi db install` or `cipi db switch` has it;
#  - migration 6.4.0 makes it where it is missing, once, and leaves alone one
#    that is there; cipi reset db-password changes both, and makes it where it
#    is not there.
# The client is a stub that writes down the SQL: no root, no network, no server.
# Run from repo root: bash tests/verify-db-root-tunnel.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== root of the database through a tunnel ==="
M="${ROOT}/lib/migrations/6.4.0.sh"
bash -n "$M" && bash -n "${ROOT}/lib/db.sh" && pass "the migration and db.sh parse" || fail "parse"

fn=$(sed -n '/^db_mysql_root_tcp_sql()/,/^}/p' "${ROOT}/lib/db.sh")
want=$'CREATE USER IF NOT EXISTS \'root\'@\'127.0.0.1\' IDENTIFIED BY \'pw\';\nGRANT ALL PRIVILEGES ON *.* TO \'root\'@\'127.0.0.1\' WITH GRANT OPTION;'
[[ "$(bash -c "$fn"$'\ndb_mysql_root_tcp_sql pw')" == "$want" ]] && pass "what makes it, and only where there is none" || fail "sql"
sed -n '/^_db_server_install()/,/^}/p' "${ROOT}/lib/db.sh" | grep -qF '$(db_mysql_root_tcp_sql "$pass")' && pass "cipi db install and switch" || fail "_db_server_install"
[[ "$(sed -n '/^install_mariadb()/,/^}/p' "${ROOT}/setup.sh" | grep "'root'@'127.0.0.1'" | sed 's/\${DB_ROOT_PASS}/pw/')" == "$want" ]] && pass "setup.sh: the same two lines" || fail "setup.sh"

mkdir -p "${TMP}/lib"
cat > "${TMP}/lib/common.sh" <<'S'
db_mysql_client() { echo cli; }; db_mysql_label() { echo MariaDB; }
db_mysql_as_root() { [[ "$1" == "pw" ]] || return 1; if [[ "$*" == *"SELECT COUNT"* ]]; then printf '%s' "$THERE"; else cat >> "$T/sql"; [[ -z "${REFUSED:-}" ]]; fi; }
S
printf '%s\ndb_engine_is_installed() { [[ -z "${NONE:-}" ]]; }\ndb_get_root_password() { echo pw; }\n' "$fn" > "${TMP}/lib/db.sh"
Mg() { rm -f "${TMP}/sql"; T="$TMP" CIPI_LIB="${TMP}/lib" CIPI_CONFIG="$TMP" CIPI_LOG="$TMP" bash "$M" 2>&1; }
echo "--- the migration"
o=$(THERE=0 Mg); r=$?; [[ $r -eq 0 && "$(cat "${TMP}/sql" 2>/dev/null)" == "$want" && "$o" == *"let in at 127.0.0.1 too"* ]] && pass "missing: made, with the password root has" || fail "missing: ${o}"
[[ "$o" != *pw* ]] && pass "…which is not printed" || fail "password printed"
o=$(THERE=1 Mg); r=$?; [[ $r -eq 0 && ! -e "${TMP}/sql" && "$o" == *"there already"* ]] && pass "there already (a second run, or somebody's): not touched" || fail "there: ${o}"
o=$(THERE="" Mg); r=$?; [[ $r -eq 0 && ! -e "${TMP}/sql" && "$o" == *WARNING*"did not answer"* ]] && pass "a server that does not answer: said, and the update goes on" || fail "down: ${o}"
o=$(THERE=0 REFUSED=1 Mg); r=$?; [[ $r -eq 0 && "$o" == *WARNING*"could not be made"* ]] && pass "refused: said, and the update goes on" || fail "refused: ${o}"
o=$(NONE=1 THERE=0 Mg); r=$?; [[ $r -eq 0 && ! -e "${TMP}/sql" ]] && pass "no MariaDB or MySQL here: nothing to do" || fail "none: ${o}"

echo "--- cipi reset db-password"
l=$(grep "ALTER USER 'root'@'localhost'" "${ROOT}/lib/reset.sh")
[[ "$l" == *"ALTER USER IF EXISTS 'root'@'127.0.0.1' IDENTIFIED BY '\${new_pass}'; ALTER USER 'root'@'localhost' IDENTIFIED BY '\${new_pass}'"* ]] && pass "both, the socket's last: a failure half way leaves the old password working" || fail "reset: ${l}"
# The function itself, with a client that keeps what it is asked. <n> is how many root at 127.0.0.1 there are.
rst() {
    bash -c "set -euo pipefail; db_get_default_engine() { echo mariadb; }; db_require_engine() { echo mariadb; }; generate_password() { echo NEW; }
        db_get_root_password() { echo OLD; }; db_mysql_client() { echo mariadb; }; db_mysql_label() { echo MariaDB; }; error() { echo \"ERR \$*\"; }
        vault_read() { echo '{}'; }; vault_write() { cat > /dev/null; }; log_action() { :; }; success() { :; }; step() { :; }; warn() { :; }; info() { :; }; confirm() { :; }; cipi_notify() { :; }
        db_mysql_as_root() { if [[ \"\$*\" == *COUNT* ]]; then echo $1; else echo \"SQL \$*\" >&3; fi; }
        parse_args() { :; }; source() { :; }; db_ensure_engine_state() { :; }; db_engine_label() { :; }; notify_now() { :; }; CIPI_LIB=/x; ARG_yes=true; CYAN=; NC=; GREEN=; BOLD=; DIM=; YELLOW=; RED=
        $(sed -n '/^db_mysql_root_tcp_sql() {/,/^}/p' "${ROOT}/lib/db.sh"); $(sed -n '/^reset_db_root_password() {/,/^}/p' "${ROOT}/lib/reset.sh"); reset_db_root_password" 3>&1 < /dev/null 2>&1
}
o=$(rst 0); [[ "$o" == *"CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED BY 'NEW';"*"GRANT ALL"*"ALTER USER 'root'@'localhost' IDENTIFIED BY 'NEW'"* ]] && pass "root at 127.0.0.1 is not there: made, with the new password" || fail "reset 0: ${o}"
o=$(rst 1); [[ "$o" == *"ALTER USER IF EXISTS 'root'@'127.0.0.1' IDENTIFIED BY 'NEW'"* && "$o" != *GRANT* ]] && pass "it is there: its password changes, its grants do not" || fail "reset 1: ${o}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
