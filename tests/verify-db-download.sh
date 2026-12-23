#!/bin/bash
# A database's dump downloaded from the panel (#642), the server's part.
#  cipi db read-dump <file> [--size]: a dump of `cipi db backup` on standard
#   output, for the API, which runs as www-data and cannot read the folder. A
#   file's name and never a path, no link followed, each read in the ledger.
#  dbs-download: the ability a token has only when it names it. Full access
#   does not cover it, the checklist starts with it off, and a token made
#   without a terminal does not get it.
# db.sh, api.sh and common.sh are real; a folder stands for /var/log/cipi.
# Run from repo root: bash tests/verify-db-download.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== A dump downloaded from the panel ==="
for f in db.sh api.sh cipi-api-sudoers.sh completion.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

L="$TMP/log"; mkdir -p "$L/backups" "$TMP/cfg" "$TMP/api"
cat > "$TMP/h.sh" <<EOT
export CIPI_LIB="${LIB}" CIPI_CONFIG="$TMP/cfg" CIPI_LOG="$L" CIPI_API_ROOT="$TMP/api"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
log_action() { echo "\$*" >> "$TMP/actions"; }
source "${LIB}/db.sh"
source "${LIB}/api.sh"
# As the cipi binary runs every command.
set -euo pipefail
EOT
db() { bash -c "source '$TMP/h.sh'; db_command \"\$@\"" _ "$@"; }
D=mariadb_shop_20261222_101112.sql.gz
{ echo 'CREATE TABLE t (id int);'; head -c 300000 /dev/urandom | base64; } | gzip > "$L/backups/$D"
cp "$L/backups/$D" "$L/backups/pgsql_a_b2_20261222_235959.sql.gz"

echo "--- cipi db read-dump"
: > "$TMP/actions"
db read-dump "$D" > "$TMP/got" 2>"$TMP/err"; rc=$?
[[ $rc -eq 0 && ! -s "$TMP/err" ]] && cmp -s "$TMP/got" "$L/backups/$D" && pass "the file, byte for byte, and nothing else on standard output" || fail "read rc=${rc}: $(head -c 200 "$TMP/err")"
[[ "$(cat "$TMP/actions")" == "DB DUMP READ: $D" ]] && pass "in the ledger: which dump was read" || fail "ledger: $(cat "$TMP/actions")"
: > "$TMP/actions"; [[ "$(db read-dump "$D" --size)" == "$(stat -c %s "$L/backups/$D")" && ! -s "$TMP/actions" ]] && pass "--size: the bytes, and no read recorded" || fail "size: $(db read-dump "$D" --size 2>&1)"
db read-dump pgsql_a_b2_20261222_235959.sql.gz | gunzip -t && pass "a PostgreSQL dump, a name with digits and _" || fail "pgsql"
refused() { local out rc=0; out=$(db read-dump "$@" 2>&1) || rc=$?; [[ $rc -ne 0 && "$out" == *"[ERROR]"* && "$out" != *"CREATE TABLE"* && "$out" != *root:* ]]; }
echo secret > "$TMP/secret"; ln -s "$TMP/secret" "$L/backups/mariadb_link_20261222_101112.sql.gz"; mkdir "$L/backups/mariadb_dir_20261222_101112.sql.gz"
bad=0
for n in '' --size /etc/passwd ../../etc/passwd "backups/$D" "$L/backups/$D" "../backups/$D" "$D/../$D" "./$D" 'mariadb_shop_20261222_101112.sql' 'mariadb_shop_20261222_101112.sql.gz.bak' \
         'sqlite_shop_20261222_101112.sql.gz' 'mariadb__20261222_101112.sql.gz' 'mariadb_Shop_20261222_101112.sql.gz' 'mariadb_shop_2026_101112.sql.gz' 'mariadb_*_20261222_101112.sql.gz' \
         'mariadb_shop_20261222_101112.sql.gz /etc/passwd' $'mariadb_shop_20261222_101112.sql.gz\n/etc/passwd' 'mariadb_link_20261222_101112.sql.gz' 'mariadb_dir_20261222_101112.sql.gz' 'mariadb_gone_20261222_101112.sql.gz'; do
    refused "$n" || { bad=1; fail "not refused: ${n}"; }
done
(( bad == 0 )) && pass "refused: a path, .., another folder, another form of name, a pattern, two names, a link, a folder, one that is not there"
if command -v script >/dev/null 2>&1; then
    out=$(script -qec "bash -c \"source '$TMP/h.sh'; db_command read-dump $D\"" /dev/null 2>&1 < /dev/null) || true
    [[ "$out" == *"A compressed file: send it somewhere"* ]] && pass "on a terminal: said, not printed" || fail "tty: $(head -c 200 <<< "$out")"
fi

echo "--- the panel's sudoers"
sud=$(sed -n '/SUDOEOF/,/^SUDOEOF/p' "${LIB}/cipi-api-sudoers.sh")
grep -qE '/usr/local/bin/cipi db read-dump \*,' <<< "$sud" && ! grep -qE 'cipi db \*|log/cipi/backups' <<< "$sud" && pass "cipi db read-dump *, and no other way into the folder" || fail "sudoers"

echo "--- dbs-download, by name alone"
printf '%s\n' 'apps-view|Read apps' 'dbs-manage|Backup, restore' 'dbs-download|Download a dump' 'mcp-access|MCP server' > "$TMP/api/token-abilities.txt"
api() { bash -c "source '$TMP/h.sh'; panel_env_read() { cat \"\$1\"; }; \"\$@\"" _ "$@"; }
[[ "$(api _api_token_abilities_default 2>/dev/null)" == "apps-view,dbs-manage,mcp-access" ]] && pass "a token made without a terminal: every ability but that one" || fail "default: $(api _api_token_abilities_default 2>&1)"
# The checklist reads the terminal when there is one: here it reads its input.
sed -n '/^_api_token_select_abilities() {/,/^}/p' "${LIB}/api.sh" | sed 's#\[\[ -r /dev/tty \]\]#false#' > "$TMP/select.sh"
pick() { printf "$1" | bash -c "source '$TMP/h.sh'; panel_env_read() { cat \"\$1\"; }; source '$TMP/select.sh'; _api_token_select_abilities" 2>"$TMP/ui"; }
[[ "$(pick '\n')" == "apps-view,dbs-manage,mcp-access" ]] && pass "the checklist, confirmed as it is: off" || fail "enter: $(pick '\n')"
[[ "$(pick '3\n\n')" == "apps-view,dbs-manage,dbs-download,mcp-access" ]] && pass "ticked: on" || fail "ticked: $(pick '3\n\n')"
[[ "$(pick 'f\n')" == "*" ]] && grep -q 'not dbs-download: it is given by name (tick it, then f)' "$TMP/ui" && pass "f: full access without it, and it says so" || fail "f: $(cat "$TMP/ui")"
[[ "$(pick '3\nf\n')" == "*,dbs-download" ]] && pass "ticked, then f: both" || fail "3 f: $(pick '3\nf\n')"

mkdir -p "$TMP/cfg"; echo '{}' > "$TMP/cfg/api.json"; : > "$TMP/api/artisan"
tok() { bash -c "source '$TMP/h.sh'; panel_env_read() { cat \"\$1\"; }; ensure_cipi_api_permissions() { :; }; sudo() { printf '%s\n' \"\$*\" > '$TMP/sudo'; }; cd /; api_token_create \"\$@\"" _ "$@" > "$TMP/tok" 2>&1 < /dev/null; grep -o -- '--abilities=[^ ]*' "$TMP/sudo" 2>/dev/null; rm -f "$TMP/sudo"; }
[[ "$(tok --name=panel --full-access)" == '--abilities=*' ]] && pass "--full-access: *, and nothing next to it" || fail "full: $(cat "$TMP/tok")"
[[ "$(tok --name=panel --full-access --abilities=dbs-download)" == '--abilities=*,dbs-download' ]] && pass "--full-access --abilities=dbs-download: both" || fail "full+: $(cat "$TMP/tok")"
[[ "$(tok --name=panel --full-access --abilities=apps-view,dbs-download)" == '--abilities=*,dbs-download' ]] && pass "… what * covers is not repeated" || fail "full++: $(cat "$TMP/tok")"
[[ "$(tok --name=ci --abilities=dbs-manage,dbs-download)" == '--abilities=dbs-manage,dbs-download' ]] && pass "--abilities=dbs-manage,dbs-download: as written" || fail "list: $(cat "$TMP/tok")"
[[ "$(tok --name=ci)" == '--abilities=apps-view,dbs-manage,mcp-access' ]] && pass "--name alone, no terminal: not given" || fail "name: $(cat "$TMP/tok")"

echo "--- the rest"
grep -q 'cipi db read-dump <file>' "${ROOT}/cipi" && grep -q 'restore read-dump password' "${LIB}/completion.sh" && grep -q 'Full access does not cover dbs-download' "${ROOT}/cipi" && pass "help and completion" || fail "help"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
