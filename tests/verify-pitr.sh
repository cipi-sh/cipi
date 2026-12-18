#!/bin/bash
# Cipi 6.0.0 — point-in-time recovery of a MariaDB database (cipi db pitr).
# Against a real MariaDB when one is installed here: the test starts a server
# of its own in a temporary folder (its own socket, no network), and
# pitr.sh, db.sh and common.sh are real — the binary log, the bases, the
# replay and its user are the server's. Without mariadbd only what needs no
# server is checked.
# Run from repo root, as root: bash tests/verify-pitr.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
S="${TMP}/s"
stop_server() { local p; p=$(cat "$S/run/mysqld.pid" 2>/dev/null || true); [[ "$p" =~ ^[0-9]+$ ]] && kill "$p" 2>/dev/null && for _ in $(seq 1 40); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done; return 0; }
trap 'stop_server; rm -rf "${TMP:?}"' EXIT
echo "=== Point-in-time recovery: cipi db pitr ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in pitr.sh db.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

echo "--- the command, the panel, the help"
grep -q 'pitr)      source "${CIPI_LIB}/pitr.sh"; pitr_command' "${LIB}/db.sh" && grep -q '_help_cmd "cipi db pitr recover <name>"' "${ROOT}/cipi" && grep -q 'pitr) sub="status on off base points recover' "${LIB}/completion.sh" \
    && grep -q '^pitr_recover|Database|' "${LIB}/notifications.sh" && grep -q 'wp_update_fail pitr_fail' "${LIB}/notifications.sh" && pass "cipi db pitr is a command; help, completion, notification triggers (a base that fails is urgent)" || fail "registration"
grep -q '/usr/local/bin/cipi db pitr recover \*, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi db pitr off --restart, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -qE 'cipi db pitr \*,|cipi db pitr off \*,|pitr.*purge' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel reads, turns on and off, takes bases and recovers; deleting the bases (off --purge) is root's, at the shell" || fail "sudoers"
printf '%s\n' '# at 100' '#261218 18:34:16 server id 1  end_log_pos 256 CRC32 0x1 	Start: binlog v 4, server v 10.11' 'BINLOG '"'" 'abc' "'/*!*/;" '# at 256' '#261218  9:04:06 server id 1  end_log_pos 300 CRC32 0x2 	GTID 0-1-2 ddl' '/*!100001 SET @@session.gtid_seq_no=2*//*!*/;' '# at 300' \
    '#261218  9:04:06 server id 1  end_log_pos 420 CRC32 0x3 	Query	thread_id=5' 'SET TIMESTAMP=1/*!*/;' 'ALTER TABLE shop.orders' '  ADD COLUMN x INT' '/*!*/;' '# at 420' '#261218  9:04:09 server id 1  end_log_pos 500 CRC32 0x4 	Query' 'DROP TABLE later' '/*!*/;' > "$TMP/stream"
o=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; db_mysql_flavor() { echo mariadb; }; _db_mysql_etc() { echo /x; }; source '${LIB}/pitr.sh'; _pitr_locate 12 < '$TMP/stream'")
[[ "$o" == $'0\t300\t420\t2026-12-18 09:04:06\tALTER TABLE shop.orders   ADD COLUMN x INT' ]] && pass "a statement that fails is found in the replay: which file, where it ends, when it ran, its words" || fail "locate: $(printf '%q' "$o")"

if ! command -v mariadbd >/dev/null 2>&1 || ! id mysql >/dev/null 2>&1 || [[ "$(id -u)" != 0 ]]; then
    echo "  (no mariadbd here, or not root: the recovery against a real server is not run)"
    echo ""; echo "Result: ${PASS} passed, ${FAIL} failed"; [[ "$FAIL" -eq 0 ]]; exit $?
fi

chmod 755 "$TMP"; mkdir -p "$S/cfg" "$S/log" "$S/etc/mariadb.conf.d" "$S/data" "$S/run" "$S/pitr"; chmod 755 "$S" "$S/etc" "$S/etc/mariadb.conf.d"; chown mysql:mysql "$S/data" "$S/run"
printf '%s\n' '[mysqld]' "datadir=$S/data" "socket=$S/run/mysqld.sock" "pid-file=$S/run/mysqld.pid" 'skip-networking' "log_error=$S/run/error.log" 'innodb_buffer_pool_size=32M' 'event_scheduler=OFF' "!includedir $S/etc/mariadb.conf.d/" > "$S/my.cnf"
printf '%s\n' '#!/bin/bash' "(setsid mariadbd --defaults-file='$S/my.cnf' --user=mysql >/dev/null 2>&1 &)" "for _ in \$(seq 1 80); do [[ -S '$S/run/mysqld.sock' ]] && mariadb-admin -S '$S/run/mysqld.sock' -uroot -pr00t-pw ping >/dev/null 2>&1 && exit 0; sleep 0.25; done; exit 1" > "$S/start.sh"
printf '%s\n' '#!/bin/bash' "p=\$(cat '$S/run/mysqld.pid' 2>/dev/null); [[ \"\$p\" =~ ^[0-9]+\$ ]] && kill \"\$p\" && for _ in \$(seq 1 80); do kill -0 \"\$p\" 2>/dev/null || break; sleep 0.25; done" "exec '$S/start.sh'" > "$S/restart.sh"; chmod +x "$S/start.sh" "$S/restart.sh"
mariadb-install-db --no-defaults --datadir="$S/data" --user=mysql --auth-root-authentication-method=normal >/dev/null 2>&1 || { fail "mariadb-install-db"; echo "Result: ${PASS} passed, ${FAIL} failed"; exit 1; }
(setsid mariadbd --defaults-file="$S/my.cnf" --user=mysql >/dev/null 2>&1 &); for _ in $(seq 1 80); do [[ -S "$S/run/mysqld.sock" ]] && mariadb -S "$S/run/mysqld.sock" -uroot -e "SELECT 1" >/dev/null 2>&1 && break; sleep 0.25; done
mariadb -S "$S/run/mysqld.sock" -uroot -e "ALTER USER 'root'@'localhost' IDENTIFIED BY 'r00t-pw'; FLUSH PRIVILEGES;" || { fail "the test's MariaDB did not start: $(tail -3 "$S/run/error.log" 2>/dev/null)"; echo "Result: ${PASS} passed, ${FAIL} failed"; exit 1; }
q() { mariadb -S "$S/run/mysqld.sock" -uroot -pr00t-pw -N -B "$@"; }

# The clients of the harness reach the test's server: the system's own configuration names the system's socket.
mkdir -p "$S/bin"; for c in mariadb mariadb-dump; do printf '%s\n' '#!/bin/bash' "exec '$(command -v "$c")' \"\$@\" --socket='$S/run/mysqld.sock'" > "$S/bin/$c"; chmod +x "$S/bin/$c"; done
echo '{"db_root_password":"r00t-pw"}' > "$S/cfg/server.json"; echo '{"shop":{"domain":"shop.test"}}' > "$S/cfg/apps.json"; echo '{"mariadb":{"shop":{"user":"shop"},"other":{"user":"other"}}}' > "$S/cfg/databases.json"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' DB_MYSQL_ETC='$S/etc' PITR_DIR='$S/pitr' PITR_CRON='$S/cron' PITR_RESTART_CMD='$S/restart.sh' PATH=\"$S/bin:\$PATH\"" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" "ensure_apps_json_api_access() { :; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { echo \"\${3:-}|\$1\" >> '$S/notify.log'; }" \
    "source '${LIB}/db.sh'" "source '${LIB}/pitr.sh'" \
    "db_mysql_flavor() { echo mariadb; }" "db_mysql_label() { echo MariaDB; }" "db_engine_is_installed() { return 0; }" "db_ensure_engine_state() { :; }" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
pt() { bash -c "$H db_command pitr \"\$@\"" _ "$@" 2>&1 < /dev/null; }
ptj() { bash -c "$H db_command pitr \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
CNF="$S/etc/mariadb.conf.d/60-cipi-pitr.cnf"

q -e "DROP DATABASE IF EXISTS test; CREATE DATABASE shop CHARACTER SET utf8mb4; CREATE DATABASE other CHARACTER SET utf8mb4;
      CREATE TABLE shop.orders (id INT AUTO_INCREMENT PRIMARY KEY, note VARCHAR(100), body BLOB) ENGINE=InnoDB;
      INSERT INTO shop.orders (note, body) VALUES ('one', UNHEX('00FF10')), ('two', NULL);
      CREATE VIEW shop.notes AS SELECT note FROM shop.orders;
      CREATE EVENT shop.nightly ON SCHEDULE EVERY 1 DAY DO DELETE FROM shop.orders WHERE 1 = 0;
      CREATE TABLE other.gone (id INT PRIMARY KEY) ENGINE=InnoDB; INSERT INTO other.gone VALUES (1);"

echo "--- off, on"
jq -e '.enabled == false and .log_bin == false and .installed and .restart_needed == false and .cron == false' <<< "$(ptj --json)" >/dev/null && [[ "$(pt)" == *"Point-in-time recovery is off: cipi db pitr on"* ]] && pass "status: off, and the server writes no binary log" || fail "status off: $(ptj --json)"
o=$(pt on); [[ "$o" == *"MariaDB restarts once to start writing its binary log"*"--yes to go ahead"* && ! -f "$CNF" ]] && pass "on: MariaDB has to restart once — said, and not done without --yes" || fail "on no yes: $o"
for bad in "--days=0" "--days=36" "--days=week"; do o=$(pt on "$bad" --yes); [[ "$o" == *"--days is how far back"* && ! -f "$CNF" ]] || fail "taken: on ${bad}"; done; pass "on with days that are none: refused"
o=$(pt recover shop --ago=5m); [[ "$o" == *"No base of 'shop'"* ]] && pass "recover before there is a base: said" || fail "no base: $o"
o=$(pt on --days=3 --yes)
[[ "$o" == *"Point-in-time recovery is on: 3 days"*"shop: base "*"A base each night"* ]] && grep -qx 'log_bin = cipi-bin' "$CNF" && grep -qx 'binlog_format = ROW' "$CNF" && grep -qx 'expire_logs_days = 5' "$CNF" && [[ "$(q -e 'SELECT @@log_bin, @@binlog_format, @@expire_logs_days')" == $'1\tROW\t5'* ]] \
    && pass "on --days=3: Cipi's file in the server's configuration, MariaDB restarted and writing its binary log (kept two days longer than asked)" || fail "on: $o / $(cat "$CNF" 2>&1)"
grep -q '^17 1 \* \* \* root /usr/local/bin/cipi db pitr base --scheduled' "$S/cron" && jq -e '.enabled and .days == 3 and (.since | length > 10)' "$S/cfg/pitr.json" >/dev/null && grep -q '^pitr_config|' "$S/notify.log" && pass "a base each night, by cron; recorded and notified" || fail "cron/state"
B1=$(ls "$S/pitr/shop"/*.json | head -1); jq -e '.database == "shop" and (.file | startswith("cipi-bin.")) and .pos > 0 and .bytes > 100' "$B1" >/dev/null && [[ "$(stat -c %a "${B1%.json}.sql.gz")" == 600 && "$(stat -c %a "$S/pitr")" == 700 ]] \
    && ! zcat "${B1%.json}.sql.gz" | grep -qE '^(USE|CREATE DATABASE)' && zcat "${B1%.json}.sql.gz" | grep -q "0x00FF10" && pass "the first base at once: a dump that knows where in the binary log it was taken, root's alone, with no database name in it" || fail "base: $(cat "$B1")"
j=$(ptj --json); jq -e '.enabled and .log_bin and .binlog_format == "ROW" and .restart_needed == false and .binlogs.count >= 1 and (.databases | map(.name) == ["other", "shop"]) and ([.databases[] | select(.name == "shop")][0] | .app == "shop" and .bases == 1 and .exists and .from != null and .to != null)' <<< "$j" >/dev/null \
    && [[ "$(pt)" == *"is on: any minute of the last 3 days"*"shop"*"now"* ]] && pass "status: on, the binary log, and for each database from when it can be brought back" || fail "status on: $j"

echo "--- a mistake, and the minute before it"
q shop -e "INSERT INTO orders (note) VALUES ('three'); CREATE TABLE extra (id INT PRIMARY KEY, x TEXT); INSERT INTO extra VALUES (1, 'made after the base'); UPDATE orders SET note = 'TWO' WHERE id = 2;
           CREATE TRIGGER stamp BEFORE INSERT ON orders FOR EACH ROW SET NEW.note = CONCAT(NEW.note, '!'); INSERT INTO orders (note) VALUES ('four');"
sleep 1.2; T1=$(date '+%Y-%m-%d %H:%M:%S'); sleep 1.2
q shop -e "DELETE FROM orders; DROP TABLE extra;"
BEFORE=$(q -e "SHOW BINARY LOGS" | awk '{s += $2} END {print s}')
j=$(ptj recover shop --to="$T1" --json); NEW=$(jq -r '.recovered_as' <<< "$j"); PW=$(jq -r '.password' <<< "$j")
jq -e --arg t "$T1" '.database == "shop" and (.recovered_as | test("^shop_at_[0-9]{8}_[0-9]{6}$")) and .to == $t and .reached == $t and .complete and .problem == null and .tables == 3 and .events_disabled == 1 and .refused == [] and .app == "shop" and .binlogs >= 1 and (.password | length == 40)' <<< "$j" >/dev/null \
    && pass "recover --to=<the minute before>: a new database beside the one in use" || fail "recover: $j"
[[ "$(q -e "SELECT GROUP_CONCAT(note ORDER BY id) FROM \`${NEW}\`.orders; SELECT x FROM \`${NEW}\`.extra; SELECT HEX(body) FROM \`${NEW}\`.orders WHERE id = 1; SELECT COUNT(*) FROM \`${NEW}\`.notes")" == $'one,TWO,three,four!\nmade after the base\n00FF10\n4' ]] \
    && pass "it holds the base and every change after it up to that minute — rows, a table, a trigger made since, bytes as they were" || fail "content: $(q -e "SELECT id, note FROM \`${NEW}\`.orders" 2>&1)"
[[ "$(q -e "SELECT COUNT(*) FROM shop.orders; SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'shop' AND table_name = 'extra'")" == $'0\n0' ]] && pass "the database in use is as it was: nothing of it changed" || fail "live changed"
[[ "$(mariadb -S "$S/run/mysqld.sock" -u"$NEW" -p"$PW" -N -B -e "SELECT COUNT(*) FROM \`${NEW}\`.orders" 2>&1)" == 4 ]] && ! mariadb -S "$S/run/mysqld.sock" -u"$NEW" -p"$PW" -e "SELECT 1 FROM shop.orders" >/dev/null 2>&1 \
    && jq -e --arg n "$NEW" '.mariadb[$n].user == $n' "$S/cfg/databases.json" >/dev/null && jq -e --arg n "$NEW" '.shop.databases | any(.name == $n)' "$S/cfg/apps.json" >/dev/null && pass "it has a user of its own, who reads it and not the original; Cipi lists it, as the same app's" || fail "user/registry"
[[ "$(q -e "SELECT COUNT(*) FROM mysql.user WHERE user LIKE 'cipi\\\\_pitr\\\\_%'; SELECT status FROM information_schema.events WHERE event_schema = '${NEW}'")" == $'0\nDISABLED' ]] && [[ "$(q -e "SELECT status FROM information_schema.events WHERE event_schema = 'shop'")" == ENABLED ]] \
    && pass "the user of the replay is gone; the scheduled event is disabled in the copy (it would run in both), not in the original" || fail "tmp user/events: $(q -e "SELECT user FROM mysql.user")"
AFTER=$(q -e "SHOW BINARY LOGS" | awk '{s += $2} END {print s}'); (( AFTER - BEFORE < 3000 )) && pass "the copy is not written to the binary log again (it grew by $((AFTER - BEFORE)) bytes: the new database and its user)" || fail "binlog grew by $((AFTER - BEFORE))"
grep -q "^pitr_recover|Cipi database recovered: shop as ${NEW}" "$S/notify.log" && grep -q "PITR: shop recovered as ${NEW} to ${T1}" "$S/actions.log" && ! grep -q "$PW" "$S/notify.log" "$S/actions.log" && pass "logged and notified, without its password" || fail "log/notify"
o=$(pt recover shop --to="$T1"); [[ "$o" == *"There is a database '${NEW}' already: the recovery is always into a new one"* ]] && pass "the same moment twice: it never writes over a database that is there (--as= for another copy)" || fail "again: $o"

echo "--- a statement that names another database"
q shop -e "INSERT INTO orders (note) VALUES ('after the mistake'); DROP TABLE other.gone;"
q other -e "CREATE TABLE gone (id INT PRIMARY KEY); INSERT INTO gone VALUES (42);"
q shop -e "INSERT INTO orders (note) VALUES ('after the drop'); FLUSH BINARY LOGS; INSERT INTO orders (note) VALUES ('in the next file'); ALTER TABLE other.gone ADD COLUMN c INT; INSERT INTO orders (note) VALUES ('last');"
q other -e "ALTER TABLE gone DROP COLUMN c;"
sleep 1.2
j=$(ptj recover shop --ago=0m --as=shop_now --json)
jq -e '.complete == false and (.problem | test("names a database outright.*DROP TABLE `other`.`gone`")) and (.refused | length == 1) and (.refused[0].statement | startswith("DROP TABLE `other`.`gone`")) and (.reached | test("^20[0-9]{2}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$")) and .recovered_as == "shop_now"' <<< "$j" >/dev/null \
    && [[ "$(q -e "SELECT GROUP_CONCAT(note ORDER BY id) FROM shop_now.orders")" == 'after the mistake!' ]] && pass "the log of 'shop' holds DROP TABLE other.gone, run from its session: the replay is refused it and stops there — the copy is exact up to that moment, and says which" || fail "refused: $j"
[[ "$(q -e "SELECT id FROM other.gone; SELECT COUNT(*) FROM information_schema.columns WHERE table_schema = 'other' AND table_name = 'gone'")" == $'42\n1' ]] && pass "…and the other database is untouched: its table, made again since, is still there (root would have dropped it)" || fail "other touched: $(q -e "SELECT * FROM other.gone" 2>&1)"
o=$(pt recover shop --ago=0m --as=shop_skip --skip-refused)
[[ "$o" == *"'shop_skip' is 'shop' as it was at"*"Not replayed (they name a database outright):"*"DROP TABLE \`other\`.\`gone\`"*"ALTER TABLE other.gone ADD COLUMN c INT"*"Database: shop_skip  User: shop_skip  Password: "* ]] \
    && [[ "$(q -e "SELECT GROUP_CONCAT(note ORDER BY id) FROM shop_skip.orders")" == 'after the mistake!,after the drop!,in the next file!,last!' ]] && pass "--skip-refused goes past them, across the files of the log, and lists them: the copy is the database to the end" || fail "skip: $o / $(q -e "SELECT GROUP_CONCAT(note ORDER BY id) FROM shop_skip.orders" 2>&1)"
[[ "$(q -e "SELECT id FROM other.gone; SELECT COUNT(*) FROM information_schema.columns WHERE table_schema = 'other' AND table_name = 'gone'")" == $'42\n1' ]] && pass "…still without touching the other database" || fail "other touched by skip"

echo "--- what cannot be asked"
FUT=$(date -d '+1 hour' '+%Y-%m-%d %H:%M:%S'); OLD=$(date -d '-2 days' '+%Y-%m-%d %H:%M:%S')
ok=1
o=$(pt recover shop --to="$FUT"); [[ "$o" == *"--to is in the future"* ]] || ok=0
o=$(pt recover shop --to="$OLD"); [[ "$o" == *"can be brought back to any moment from "*"is before its first base"* ]] || ok=0
o=$(pt recover shop --to=yesterday); [[ "$o" == *"--to is a moment of this server's clock"* ]] || ok=0
o=$(pt recover shop --ago=soon); [[ "$o" == *"--ago is minutes, hours or days"* ]] || ok=0
o=$(pt recover 'sh;op' --ago=1m); [[ "$o" == *"Use: cipi db pitr recover"* ]] || ok=0
o=$(pt recover shop --ago=0m --as='Bad-Name'); [[ "$o" == *"--as is the name of the new database"* ]] || ok=0
o=$(pt recover shop --ago=0m --as=other); [[ "$o" == *"There is a database 'other' already"* ]] || ok=0
[[ "$ok" == 1 ]] && pass "a moment in the future, one before the first base, a date or a name that is none, a name that is taken: refused, nothing made" || fail "refusals: $o"
[[ "$(q -e "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name NOT IN ('information_schema','mysql','performance_schema','sys')")" == 5 ]] && pass "…five databases as before: the two, and the three copies" || fail "databases: $(q -e 'SHOW DATABASES' | tr '\n' ' ')"

echo "--- bases, a database that was dropped"
sleep 1.1; o=$(pt base shop); [[ "$o" == *"shop: base "* ]] && j=$(ptj points shop --json) && jq -e '.database == "shop" and .exists and (.bases | length == 2) and all(.bases[]; .usable) and .from == .bases[0].at and .to != null' <<< "$j" >/dev/null && [[ "$(pt points shop)" == *"can be brought back to any moment from "*" to now"*"cipi-bin."* ]] \
    && pass "base <database>: another base now; points: its bases and from when it can be brought back" || fail "base/points: $o"
NOW=$(date +%s); for age in 10 5; do id="2020010${age: -1}-000000"; echo x | gzip > "$S/pitr/shop/${id}.sql.gz"; jq -n --arg id "$id" --argjson at "$((NOW - age * 86400))" '{id: $id, database: "shop", at: $at, file: "cipi-bin.000000", pos: 4, bytes: 22}' > "$S/pitr/shop/${id}.json"; done
jq -e '.from != .bases[0].at and (.bases[0].usable == false)' <<< "$(ptj points shop --json)" >/dev/null && sleep 1.1 && pt base shop >/dev/null && [[ ! -f "$S/pitr/shop/20200100-000000.json" && -f "$S/pitr/shop/20200105-000000.json" && "$(ls "$S/pitr/shop"/*.json | wc -l)" == 4 ]] \
    && pass "a base whose binary log is gone is not counted; bases older than the days asked go, but the newest of them (what the oldest day recovers from)" || fail "prune: $(ls "$S/pitr/shop")"
sleep 1.2; T2=$(date '+%Y-%m-%d %H:%M:%S'); sleep 1.2; q -e "DROP DATABASE shop"
j=$(ptj --json); jq -e '[.databases[] | select(.name == "shop")][0] | .exists == false and .bases == 4 and .from != null' <<< "$j" >/dev/null && [[ "$(pt)" == *"shop (dropped)"* ]] && o=$(pt recover shop --to="$T2" --as=shop_back) \
    && [[ "$o" == *"'shop_back' is 'shop' as it was at ${T2}"* && "$(q -e "SELECT COUNT(*) FROM shop_back.orders; SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'shop_back'")" == $'4\n2' ]] \
    && pass "a database that was dropped keeps its bases, and comes back as it was the minute before" || fail "dropped: $o"

echo "--- off"
o=$(pt off --purge); [[ "$o" == *"--purge deletes every base"*"--yes to go ahead"* && -f "$CNF" ]] && pass "off --purge waits for --yes" || fail "purge no yes: $o"
o=$(pt off); [[ "$o" == *"Point-in-time recovery is off"*"writes its binary log until its next restart"* && ! -f "$CNF" && ! -f "$S/cron" && -d "$S/pitr/shop" ]] && jq -e '.enabled == false and .restart_needed and .log_bin' <<< "$(ptj --json)" >/dev/null \
    && pass "off: no more bases, Cipi's file removed; the bases made stay, and MariaDB writes its log until its next restart — said" || fail "off: $o / $(ptj --json)"
o=$(pt off --restart --purge --yes); [[ "$o" == *"MariaDB was restarted and no longer writes its binary log"* && "$(q -e 'SELECT @@log_bin')" == 0 && ! -d "$S/pitr/shop" ]] && jq -e '.enabled == false and .restart_needed == false and .log_bin == false and all(.databases[]; .bases == 0)' <<< "$(ptj --json)" >/dev/null \
    && [[ "$(ls "$S/data" | grep -c '^cipi-bin\.0')" == 0 ]] && pass "off --restart --purge --yes: MariaDB restarted without its binary log, its files and the bases gone" || fail "off restart: $o"
[[ "$(pt off)" == *"is off already"* ]] && [[ "$(pt base)" == *"Point-in-time recovery is off: cipi db pitr on"* ]] && pass "off twice, a base while off: said" || fail "off twice"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
