#!/bin/bash
# Cipi 6.0.0 — the slow query log, and what it says of each app (cipi db slowlog).
# on [--seconds=1] [--no-index] | off | status | digest [<app>] [--range=] [--top=] | clear.
# The database server is a stand-in that writes down the SQL it is given;
# slowlog.sh and cipi-slowlog.py are real, and the digest reads logs written
# here in MariaDB's and in MySQL's own formats.
# Run from repo root: bash tests/verify-slowlog.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The slow query log: cipi db slowlog ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in slowlog.sh db.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
python3 -m py_compile "${LIB}/cipi-slowlog.py" 2>/dev/null && pass "cipi-slowlog.py compiles" || fail "cipi-slowlog.py"
rm -f "${LIB}/__pycache__/cipi-slowlog"*.pyc 2>/dev/null

S="${TMP}/s"; mkdir -p "$S/cfg" "$S/log" "$S/etc/mariadb.conf.d" "$S/var"
echo '{"shop":{"domain":"shop.test"},"blog":{"domain":"blog.test"}}' > "$S/cfg/apps.json"
echo '{"mariadb":{"shop_reports":{"app":"shop"},"lonely":{}}}' > "$S/cfg/databases.json"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' DB_MYSQL_ETC='$S/etc' SLOWLOG_FILE='$S/var/cipi-slow.log' SLOWLOG_LOGROTATE='$S/logrotate'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/db.sh'" "source '${LIB}/slowlog.sh'" \
    "db_mysql_flavor() { echo mariadb; }" "db_mysql_label() { echo MariaDB; }" "db_engine_is_installed() { [[ ! -f '$S/no-server' ]]; }" \
    "_db_mariadb_exec() { [[ -f '$S/sql-fails' ]] && return 1; echo \"\$*\" >> '$S/sql.log'; [[ \"\$*\" == *'@@GLOBAL.slow_query_log'* ]] && cat '$S/live' 2>/dev/null; return 0; }" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
sl() { bash -c "$H slowlog_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
slj() { bash -c "$H slowlog_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
CNF="$S/etc/mariadb.conf.d/60-cipi-slowlog.cnf"

echo "--- on, off, status"
jq -e '.enabled == false and .seconds == 1 and .size_bytes == 0 and .server == "mariadb"' <<< "$(slj --json)" >/dev/null && [[ "$(sl)" == *"off — cipi db slowlog on"* ]] && pass "status: off" || fail "status off: $(slj --json)"
for bad in "--seconds=0" "--seconds=0.01" "--seconds=601" "--seconds=fast" "--seconds=1;DROP"; do o=$(sl on "$bad"); [[ "$o" == *"--seconds is 0.05 to 600"* && ! -f "$CNF" ]] || fail "on ${bad} taken: $o"; done
pass "on with a time that is not one (or is SQL): refused, nothing written"
o=$(sl on --seconds=0.5 --no-index)
[[ "$o" == *"more than 0.5s"*"and the ones that use no index"* ]] && grep -qx 'slow_query_log = 1' "$CNF" && grep -qx 'long_query_time = 0.5' "$CNF" && grep -qx 'log_queries_not_using_indexes = 1' "$CNF" && grep -qx "slow_query_log_file = $S/var/cipi-slow.log" "$CNF" && grep -qx '\[mysqld\]' "$CNF" \
    && pass "on --seconds=0.5 --no-index: a file of Cipi's in the server's configuration, for the next restart" || fail "on: $o / $(cat "$CNF" 2>&1)"
grep -q "SET GLOBAL long_query_time = 0.5; SET GLOBAL log_queries_not_using_indexes = 1; SET GLOBAL slow_query_log = 1;" "$S/sql.log" && pass "…and told to the running server: no restart" || fail "sql: $(cat "$S/sql.log")"
grep -q 'copytruncate' "$S/logrotate" && grep -q 'rotate 4' "$S/logrotate" && pass "the log is rotated weekly, four kept" || fail "logrotate"
echo 1 > "$S/live"; jq -e '.enabled and .seconds == 0.5 and .not_using_indexes and .running == true' <<< "$(slj --json)" >/dev/null && [[ "$(sl)" == *"on — queries over 0.5s, and the ones that use no index"* ]] && pass "status: on, its limit, what the server itself says" || fail "status on: $(slj --json)"
sl on >/dev/null; grep -qx 'long_query_time = 0.5' "$CNF" && grep -qx 'log_queries_not_using_indexes = 0' "$CNF" && pass "on again without options: the limit is kept, --no-index is not" || fail "on again: $(cat "$CNF")"
touch "$S/sql-fails"; rm -f "$CNF"; o=$(sl on); [[ "$o" == *"refused it — nothing is changed"* && ! -f "$CNF" ]] && pass "the server does not answer: nothing is left half done" || fail "sql fails: $o"; rm -f "$S/sql-fails"
touch "$S/no-server"; o=$(sl on); [[ "$o" == *"neither is installed on this server"* ]] && pass "no MariaDB or MySQL here: said" || fail "no server: $o"; rm -f "$S/no-server"
sl on >/dev/null; o=$(sl off); [[ "$o" == *"is off. What it wrote stays"* && ! -f "$CNF" ]] && grep -q 'SET GLOBAL slow_query_log = 0;' "$S/sql.log" && [[ "$(sl off)" == *"off already"* ]] && pass "off: the file goes, the server is told; off again: off already" || fail "off: $o"

echo "--- the digest"
NOW=$(date +%s); L="$S/var/cipi-slow.log"
maria() {   # <seconds ago> <schema> <user> <time> <rows sent> <rows examined> <sql>
    printf '# User@Host: %s[%s] @ localhost []\n# Thread_id: 12  Schema: %s  QC_hit: No\n# Query_time: %s  Lock_time: 0.000050  Rows_sent: %s  Rows_examined: %s\n# Rows_affected: 0  Bytes_sent: 62\nSET timestamp=%s;\n%s\n' "$3" "$3" "$2" "$4" "$5" "$6" "$(( NOW - $1 ))" "$7"
}
{
    echo '/usr/sbin/mariadbd, Version: 11.4.2-MariaDB (mariadb.org binary distribution). started with:'; echo 'Tcp port: 3306  Unix socket: /run/mysqld/mysqld.sock'; echo 'Time		    Id Command	Argument'
    echo "# Time: $(date -d "@$(( NOW - 600 ))" '+%y%m%d %H:%M:%S')"
    for i in 1 2 3; do maria 600 shop shop "2.00000${i}" 1 150000 "SELECT * FROM orders WHERE customer_email = 'anna${i}@example.com' AND total > ${i}99.50 LIMIT 1;"; done
    maria 500 shop shop 5.500000 20 400 "select id,  name from products
   where category_id IN (1, 2, 3, 44) order by name;"
    maria 400 shop_reports shop 9.000000 1 2000000 "SELECT COUNT(*) FROM events WHERE created_at > '2026-01-01 00:00:00';"
    maria 300 blog blog 1.200000 10 10 "SELECT option_value FROM wp_options WHERE option_name = 'siteurl' /* a comment */;"
    maria 200 lonely root 3.000000 0 0 "INSERT INTO log (a, b) VALUES (1, 'x'), (2, 'y'), (3, 'z');"
    maria 90000 shop shop 50.000000 1 1 "SELECT SLEEP(50);"
} > "$L"
j=$(slj digest --json)
jq -e '.range == "24h" and .queries == 7 and .shapes == 5 and .seconds == 24.7 and (.databases | map(.database) == ["shop", "shop_reports", "lonely", "blog"]) and ([.databases[] | select(.database == "shop_reports")][0].app == "shop") and ([.databases[] | select(.database == "lonely")][0].app == null)' <<< "$j" >/dev/null \
    && pass "the last 24 hours: 7 slow queries of 5 shapes, by database — each with the app it belongs to (its own, or one linked to it)" || fail "digest: $(jq -c '{queries, shapes, seconds, databases}' <<< "$j")"
jq -e '.top[0] | .database == "shop_reports" and .seconds == 9 and .count == 1 and .rows_examined_max == 2000000 and (.hint | contains("an index is probably missing"))' <<< "$j" >/dev/null && pass "the most expensive first — two million rows read to return one: the missing index is said" || fail "top0: $(jq -c '.top[0]' <<< "$j")"
jq -e '[.top[] | select(.database == "shop" and .count == 3)][0] | .query == "SELECT * FROM orders WHERE customer_email = ? AND total > ? LIMIT ?" and .seconds == 6 and .avg_seconds == 2 and .rows_examined_avg == 150000 and .user == "shop" and (.last_at | test("^20"))' <<< "$j" >/dev/null \
    && pass "the same query with three customers' addresses is one, counted three times: its shape, its total, its average" || fail "grouped: $(jq -c '[.top[] | select(.database == "shop")]' <<< "$j")"
! grep -q 'anna\|example.com\|siteurl\|2026-01-01' <<< "$j" && pass "no value of any query is in the digest: not an address, not a date, not a name" || fail "values leaked"
jq -e '([.top[].query] | index("select id, name from products where category_id IN (?+) order by name") != null) and ([.top[].query] | index("INSERT INTO log (a, b) VALUES (?+), …") != null) and ([.top[].query] | index("SELECT option_value FROM wp_options WHERE option_name = ?") != null)' <<< "$j" >/dev/null \
    && pass "a list of values is one list, rows inserted together are one insert, comments and line breaks do not make a new query" || fail "shapes: $(jq -c '[.top[].query]' <<< "$j")"
j=$(slj digest shop --json); jq -e '.app == "shop" and .queries == 5 and (.databases | map(.database) | sort) == ["shop", "shop_reports"] and (.top | all(.app == "shop"))' <<< "$j" >/dev/null && pass "digest <app>: its own database and the ones linked to it, nobody else's" || fail "app: $(jq -c '{queries, databases}' <<< "$j")"
jq -e '.queries == 1 and .top[0].database == "blog"' <<< "$(slj digest --db=blog --json)" >/dev/null && pass "digest --db=<name>" || fail "db"
jq -e '.queries == 8 and .top[0].query == "SELECT SLEEP(?)" and .top[0].seconds == 50' <<< "$(slj digest --range=7d --json)" >/dev/null && jq -e '.queries == 4' <<< "$(slj digest --range=1h --top=2 --json | jq '{queries: (.top | length * 2)}')" >/dev/null \
    && pass "--range reaches further back; --top keeps the first" || fail "range/top: $(slj digest --range=7d --json | jq -c '{queries}')"
o=$(sl digest shop); [[ "$o" == *"Slow queries of shop — 24h"*"5 slow queries"*"9s"*"[shop_reports]"*"SELECT COUNT(*) FROM events WHERE created_at > ?"*"an index is probably missing"*"never"* || "$o" == *"Slow queries of shop — 24h"*"5 slow queries"*"SELECT COUNT(*) FROM events WHERE created_at > ?"*"an index is probably missing"* ]] && pass "the same in words" || fail "text: $o"
for bad in "--range=2h" "--top=0" "--top=500" "--db=a;b"; do o=$(sl digest "$bad"); [[ "$o" == *"[ERROR]"* ]] || fail "digest ${bad} taken: $o"; done
o=$(sl digest nope); [[ "$o" == *"App 'nope' not found"* ]] && pass "a range, a number, a database or an app that is none: refused" || fail "bad digest: $o"
# MySQL's format: ISO times, the database named by `use`.
{
    echo "# Time: $(date -u -d "@$(( NOW - 100 ))" '+%Y-%m-%dT%H:%M:%S.000000Z')"; echo '# User@Host: shop[shop] @ localhost []  Id:    12'
    echo '# Query_time: 4.000000  Lock_time: 0.000010 Rows_sent: 1  Rows_examined: 9'; echo 'use shop;'; echo "SET timestamp=$(( NOW - 100 ));"; echo "UPDATE carts SET total = 12.5 WHERE id = 77;"
    echo "# Time: $(date -u -d "@$(( NOW - 50 ))" '+%Y-%m-%dT%H:%M:%S.000000Z')"; echo '# User@Host: shop[shop] @ localhost []  Id:    13'
    echo '# Query_time: 6.000000  Lock_time: 0.000010 Rows_sent: 1  Rows_examined: 9'; echo "SET timestamp=$(( NOW - 50 ));"; echo "UPDATE carts SET total = 99 WHERE id = 78;"
} > "$L"
j=$(slj digest --json); jq -e '.queries == 2 and .shapes == 1 and .top[0].database == "shop" and .top[0].query == "UPDATE carts SET total = ? WHERE id = ?" and .top[0].seconds == 10 and .top[0].app == "shop"' <<< "$j" >/dev/null \
    && pass "MySQL's log: its own dates, the database named by use — read the same" || fail "mysql: $(jq -c . <<< "$j")"
cp "$L" "$L.1"; : > "$L"; jq -e '.queries == 2' <<< "$(slj digest --json)" >/dev/null && pass "a log that was rotated meanwhile is read too" || fail "rotated"
rm -f "$L.1"; o=$(sl clear); [[ "$o" == *"emptied"* && ! -s "$L" ]] && [[ "$(sl digest)" == *"None."* ]] && pass "clear; a digest of nothing says none" || fail "clear: $o"
rm -f "$L"; jq -e '.queries == 0 and .top == []' <<< "$(slj digest --json)" >/dev/null && [[ "$(sl digest)" == *"Nothing written yet: the slow query log is off"* ]] && pass "no log yet: said, with how to turn it on" || fail "no log"

echo "--- the command, the panel, the help"
grep -q 'slowlog|slow) source "${CIPI_LIB}/slowlog.sh"; slowlog_command' "${LIB}/db.sh" && pass "cipi db slowlog is a command" || fail "dispatch"
grep -q '/usr/local/bin/cipi db slowlog \*, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
grep -q '_help_cmd "cipi db slowlog on"' "${ROOT}/cipi" && grep -q 'slowlog) sub=' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q 'cipi-slowlog.py' "${LIB}/self-update.sh" && grep -q 'cipi-slowlog.py' "${ROOT}/setup.sh" && pass "cipi-slowlog.py is installed with the other helpers" || fail "helper"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
