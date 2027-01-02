#!/bin/bash
# Where MariaDB's packages come from: MariaDB.org 11.4, or the Ubuntu archive.
#  - dlm.mariadb.com answers a redirect to the file, not the file: the check
#    follows it. An answer that is not 200 at the end is "not published";
#  - a server on the Ubuntu archive's MariaDB stays on it: `cipi db upgrade`,
#    which cipi autoupdate runs every night, adds MariaDB.org's repository only
#    where the server came from there. So does a `cipi db switch` that goes back.
# curl, gpg, lsb_release and dpkg-query are stubs; the sources are in a temp dir:
# no root, no network. Run from repo root: bash tests/verify-mariadb-source.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Where MariaDB comes from ==="

B="${TMP}/bin"; APT="${TMP}/apt"; LIST="${APT}/mariadb.list"; mkdir -p "$B" "$APT" "${TMP}/lib"
for f in php-apt.sh stack-upgrade.sh db.sh; do bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"; done
sed "s#/etc/apt/sources.list.d#${APT}#g; s#/usr/share/keyrings#${APT}#g" "${ROOT}/lib/php-apt.sh" > "${TMP}/lib/php-apt.sh"
cp "${ROOT}/lib/distro.sh" "${TMP}/lib/"; printf 'ID=ubuntu\n' > "${TMP}/os-release"; export CIPI_OS_RELEASE="${TMP}/os-release"
# curl as it is: HEAD says the first answer, and the next ones only with -L.
cat > "${B}/curl" <<'S'
#!/bin/bash
follow=false head=false out="" fmt="" url="${!#}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --location) follow=true ;; --head) head=true ;;
        --max-time) shift ;; -o) out="$2"; shift ;; -w) fmt="$2"; shift ;;
        --*) ;;
        -*) [[ "$1" != *L* ]] || follow=true; [[ "$1" != *I* ]] || head=true ;;
    esac; shift
done
$head || { echo key; exit 0; }
[[ "$url" == *"/dists/noble/"* ]] && codes="${ANSWERS:-302 200}" || codes=404
$follow || codes="${codes%% *}"
for c in $codes; do [[ -n "$out" ]] || printf 'HTTP/2 %s \r\n\r\n' "$c"; done
[[ -z "$fmt" ]] || printf '%s' "$c"
[[ "$c" -lt 400 ]] || exit 22
S
printf '#!/bin/bash\ncat > "${!#}"\n' > "${B}/gpg"
printf '#!/bin/bash\necho "${CODENAME:-noble}"\n' > "${B}/lsb_release"
# shellcheck disable=SC2016
printf '#!/bin/bash\n[[ -n "${MARIADB_PKG:-}" ]] || exit 1\nprintf "%%s" "$MARIADB_PKG"\n' > "${B}/dpkg-query"
chmod +x "$B"/*
R() { PATH="${B}:${PATH}" CIPI_LIB="${TMP}/lib" bash -c "source '${TMP}/lib/php-apt.sh'; $1" 2>&1; }

echo "--- is it published for this Ubuntu"
R mariadb_setup_apt_repo; [[ $? -eq 0 ]] && grep -q '^deb .*mariadb-server/11.4/repo/ubuntu noble main$' "$LIST" && pass "a redirect to the file (what dlm.mariadb.com answers): MariaDB.org 11.4" || fail "redirect: $(cat "$LIST" 2>&1)"
[[ "$(R mariadb_apt_source_label)" == "MariaDB.org 11.4" ]] && pass "…and it is what the label says" || fail "label: $(R mariadb_apt_source_label)"
R cipi_sanitize_broken_apt_sources; [[ -f "$LIST" ]] && pass "…and the repository of a server that has it stays" || fail "the repository was removed"
rm -f "$LIST"; ANSWERS=200 R mariadb_setup_apt_repo; [[ -f "$LIST" ]] && pass "the file itself, as it was before: the same" || fail "200"
for a in 404 "302 404" "302 503"; do
    echo old > "$LIST"; ANSWERS="$a" R mariadb_setup_apt_repo; [[ $? -ne 0 && ! -f "$LIST" ]] && pass "${a}: the Ubuntu archive" || fail "${a}: $(cat "$LIST" 2>&1)"
done
CODENAME=resolute R mariadb_setup_apt_repo; [[ $? -ne 0 && ! -f "$LIST" ]] && pass "Ubuntu 26.04: the Ubuntu archive" || fail "resolute"

echo "--- a server that has a MariaDB already"
fns="$(sed -n '/^db_mariadb_from_org()/,/^}/p' "${ROOT}/lib/db.sh"; sed -n '/^_stack_upgrade_ensure_repo()/,/^}/p' "${ROOT}/lib/stack-upgrade.sh")"
E() { R "db_mysql_flavor() { echo \"\${FLAVOR:-mariadb}\"; }; ${fns}"$'\n'"_stack_upgrade_ensure_repo mariadb"; }
rm -f "$LIST"
MARIADB_PKG="1:10.11.14-0ubuntu0.24.04.1" E; [[ ! -f "$LIST" ]] && pass "the Ubuntu archive's 10.11: no repository, so no 11.4 in the night" || fail "10.11 would become 11.4: $(cat "$LIST")"
MARIADB_PKG="1:11.4.14+maria~ubu2404" E; [[ -f "$LIST" ]] && pass "MariaDB.org's 11.4 without its repository: put back" || fail "11.4 left without updates"
rm -f "$LIST"; FLAVOR=mysql MARIADB_PKG="1:11.4.14+maria~ubu2404" E; [[ ! -f "$LIST" ]] && pass "MySQL: no repository of MariaDB" || fail "mysql"


# cipi db switch to MySQL that fails: what was there is installed again.
back="$(sed -n '/^_db_switch_rollback()/,/^}/p' "${ROOT}/lib/db.sh")"
W() { R "warn() { :; }; error() { :; }; step() { :; }; info() { :; }; systemctl() { :; }; log_action() { :; }; _db_apt() { :; }; _db_switch_record() { :; }
    _db_server_pkgs() { :; }; _db_server_install_pkgs() { echo mariadb-server; }; _db_server_cnf() { echo '${TMP}/none.cnf'; }; _db_server_unit() { echo mariadb; }
    _db_server_client() { echo mariadb; }; _db_server_label() { echo MariaDB; }; db_mysql_as_root() { :; }; DB_MYSQL_DATA='${TMP}/data'
    ${back}"$'\n'"maria_org=$1; _db_switch_rollback mariadb mysql 20270102 secret 'a test'"; }
rm -f "$LIST"; W false >/dev/null; [[ ! -f "$LIST" ]] && pass "cipi db switch goes back to the archive's MariaDB: from the archive" || fail "back to 11.4: $(cat "$LIST")"
W true >/dev/null; [[ -f "$LIST" ]] && pass "…and to MariaDB.org's: from its repository" || fail "back without the repository: $(W true)"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
