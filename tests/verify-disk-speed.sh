#!/bin/bash
# Cipi 6.0.1 — `cipi disk` and `cipi disk db` measure side by side.
# The panel's Disk section reads both: 6.0.0 measured the home of every app,
# then every database's directory, one after the other, and asked MariaDB and
# PostgreSQL in turn — on a server with many apps the section seemed to hang.
# Here every measure takes a second (a du that waits), so does every engine.
# disk.sh is real, with the homes of the apps under the test directory.
# Run from repo root: bash tests/verify-disk-speed.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi disk, measured side by side ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }

D="$TMP"
mkdir -p "${D}/bin" "${D}/etc" "${D}/lib"
echo '{"a1":{},"a2":{},"a3":{},"a4":{},"a5":{},"a6":{"engine":"pgsql"}}' > "${D}/etc/apps.json"
cat > "${D}/bin/df" <<'EOF'
#!/bin/bash
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/vda1 104857600 41943040 62914560 40% /"
EOF
# Every measure takes a second; an app's home is 1 GiB times its number, a database 1 MiB.
cat > "${D}/bin/du" <<'EOF'
#!/bin/bash
sleep 1
case "${@: -1}" in
    */home/a[0-9]) n="${@: -1}"; echo "$(( ${n: -1} * 1048576 )) x" ;;
    /var/lib/mysql/*) echo "1024 x" ;;
    *) echo "2048 x" ;;
esac
EOF
cat > "${D}/lib/db.sh" <<EOF
_db_mariadb_exec() { sleep 1; printf 'datadir|/var/lib/mysql/\ndb|a1|10\ndb|a2|10\ndb|a3|10\ndb|a4|10\ndb|a5|10\n'; }
_db_pgsql_exec() { sleep 1; printf 'db|a6|2048\n'; }
EOF
for c in mariadb psql; do printf '#!/bin/bash\nexit 0\n' > "${D}/bin/$c"; done
chmod +x "${D}/bin/"*
sed "s#\"/home/#\"${D}/home/#g" "${LIB}/disk.sh" > "${D}/disk.sh"
! grep -n '"/home/' "${D}/disk.sh" && pass "the test copy reads only the test directory" || fail "the copy still points at /home"
mkdir -p "${TMP}/tmpdir"
# mktemp -d in disk.sh makes its folders here: looking at the whole of /tmp
# counted the folders of other tests running at the same time.
dk() {
    TMPDIR="${TMP}/tmpdir" PATH="${D}/bin:${PATH}" CIPI_CONFIG="${D}/etc" CIPI_LIB="${D}/lib" bash -c '
        set -euo pipefail
        BOLD=""; CYAN=""; DIM=""; NC=""; YELLOW=""; GREEN=""; RED=""
        error() { echo "ERROR: $*" >&2; }
        vault_read() { cat "${CIPI_CONFIG}/$1"; }
        source "$0"
        disk_command "$@"' "${D}/disk.sh" "$@" 2>/dev/null
}
seconds() { awk -v a="$1" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }'; }

echo "--- cipi disk --json: six apps, five MariaDB databases"
t=$(date +%s.%N); j=$(dk --json); e=$(seconds "$t")
jq -e '[.apps[] | {app, files_kb, database_kb}] == [
        {app:"a6",files_kb:6291456,database_kb:2048}, {app:"a5",files_kb:5242880,database_kb:1024}, {app:"a4",files_kb:4194304,database_kb:1024},
        {app:"a3",files_kb:3145728,database_kb:1024}, {app:"a2",files_kb:2097152,database_kb:1024}, {app:"a1",files_kb:1048576,database_kb:1024}]' <<< "$j" >/dev/null \
    && pass "every app with its own files and its database — the larger of what MariaDB says and its directory — largest first" || fail "apps: $(jq -c '.apps' <<< "$j")"
# One after the other: 6 homes + 5 directories + 2 engines = 13 s. Side by side, two at a time at least: about 7.
awk -v e="$e" 'BEGIN { exit !(e < 9) }' && pass "${e} s, where one measure after the other takes 13" || fail "took ${e} s"

echo "--- cipi disk db --json"
t=$(date +%s.%N); j=$(dk db --json); e=$(seconds "$t")
jq -e '(.mariadb.databases | length) == 5 and .mariadb.on_disk_mb == 2 and (.pgsql.databases[0].name == "a6")' <<< "$j" >/dev/null \
    && pass "MariaDB's five databases and its data directory, PostgreSQL's one" || fail "db: $(jq -c '{m: .mariadb, p: .pgsql}' <<< "$j")"
# One after the other: MariaDB 1 + 6 directories, PostgreSQL 1 + 1 = 9 s.
awk -v e="$e" 'BEGIN { exit !(e < 6.5) }' && pass "${e} s, where one after the other takes 9" || fail "took ${e} s"

echo "--- nothing left behind"
left=$(find "${TMP}/tmpdir" -mindepth 1 -maxdepth 1 -type d | wc -l)
[[ "$left" -eq 0 ]] && pass "the answers' folders are gone" || fail "${left} temporary folder(s) left"

echo ""; echo "Result: ${PASS} passed, ${FAIL} failed"; [[ "$FAIL" -eq 0 ]]
