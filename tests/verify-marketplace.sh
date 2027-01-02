#!/bin/bash
# cipi marketplace: ready-made applications, installed and configured.
#  - the catalogue: every entry whole, with a way in for its administrator, and
#    only what it says it needs from the server;
#  - an installation: refused before anything is made when it cannot end well,
#    what it adds to the server never without a yes, the password never on a
#    command line of Cipi's own;
#  - the files of a release: checked, put in place in one move, updated;
#  - WordPress's address after its first certificate.
# cipi app create runs for real on a copy of lib/ whose /home, /etc and /var are a
# temporary folder; the commands that touch the system are stubs. No root, no
# network. Run from repo root: bash tests/verify-marketplace.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Marketplace ==="
for c in jq php; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; F="${TMP}/root"; LIB="${TMP}/lib"; H="${F}/home"
mkdir -p "$B" "${TMP}/cfg" "${TMP}/log" "$F"/home "$F"/etc/{sudoers.d,supervisor/conf.d,nginx/{sites-available,sites-enabled},cron.d} "$F"/var/{log,lib}/cipi
for v in 8.3 8.4 8.5 8.6; do mkdir -p "$F/etc/php/$v/fpm/pool.d"; done
cp -R "${ROOT}/lib" "$LIB"
# The system's folders are the temporary one, in the code that runs.
grep -rlE '/(home|etc|var)/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/(home|etc|var)/#\1${F}/\2/#g"
printf '%s\n' '_git_provider_ready() { return 1; }' '_git_ls_remote() { return 0; }' 'git_public_readable() { GIT_PUBLIC_URL="$1"; }' >> "${LIB}/git.sh"
cat >> "${LIB}/db.sh" <<'EOS'
db_create_database() { echo "CREATE $1 $2" >> "${CIPI_CONFIG}/calls"; }
db_database_exists() { return 1; }
db_list_databases() { return 0; }
EOS
printf '%s\n' '_node_install_major() { :; }' 'node_is_installed() { return 0; }' '_node_allocate_ports() { echo "4100 4101"; }' >> "${LIB}/node.sh"
# What the applications do on their own: recorded, not run.
cat >> "${LIB}/marketplace.sh" <<'EOS'
_mp_admin() { echo "ADMIN $1 $2 $MP_EMAIL $MP_LOGIN ${#MP_PASS}" >> "${CIPI_CONFIG}/calls"; printf '%s' "$MP_PASS" > "${CIPI_CONFIG}/pass"; [[ -z "${ADMIN_FAILS:-}" ]]; }
_mp_answers() { return 0; }
_mp_curl() {
    local out="" url="${!#}"; while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || out="$2"; shift; done
    echo "GET $url" >> "${CIPI_CONFIG}/calls"
    if [[ -n "$out" ]]; then cat "${CIPI_CONFIG}/web/${url##*/}" > "$out"; else cat "${CIPI_CONFIG}/web/${url##*/}"; fi
}
_mp_tag() { cat "${CIPI_CONFIG}/web/tag"; }
_mp_run() { shift 2; echo "RUN $*" >> "${CIPI_CONFIG}/calls"; }
_mp_need_ready() { [[ " ${HAVE:-} " == *" $1 "* ]]; }
_mp_need_install() { echo "NEED $1" >> "${CIPI_CONFIG}/calls"; [[ -z "${NEED_FAILS:-}" ]]; }
EOS

stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
stub sudo 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done; exec "$@"'
stub useradd 'mkdir -p "$FAKE_ROOT/home/${!#}"; echo "$*" >> "$CIPI_CONFIG/useradd.log"'
stub userdel 'rm -rf "$FAKE_ROOT/home/${!#}"; echo "USERDEL ${!#}" >> "$CIPI_CONFIG/calls"'
stub id 'exit 1'
stub curl 'echo "curl $*" >> "$CIPI_CONFIG/network.log"; exit 7'
stub crontab 'case "${!#}" in -l) exit 1 ;; -) cat >/dev/null ;; esac; exit 0'
# A server without a database server has no unit of one.
stub systemctl 'case "$*" in *mariadb*|*mysql*|*postgresql*) grep -q "\"installed\":true" "$CIPI_CONFIG/server.json" || exit 1; echo "${!#} enabled" ;; esac; exit 0'
stub wp 'case "$*" in *"option get home"*) cat "$CIPI_CONFIG/home" ;; *) echo "WP $*" >> "$CIPI_CONFIG/calls" ;; esac'
stub chpasswd 'cat >/dev/null'
stub supervisorctl 'echo "SUPERVISOR $*" >> "$CIPI_CONFIG/calls"'
for c in usermod chown chgrp nginx setfacl certbot pkill visudo ss; do stub "$c" 'exit 0'; done
stub hostname 'echo server.test'
stub ssh-keygen 'while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done; echo private > "$f"; echo "ssh-ed25519 AAAAC3Nzatest app@cipi" > "$f.pub"'
stub cipi 'echo "CIPI $*" >> "$CIPI_CONFIG/calls"; [[ "$1" != "${CIPI_FAILS:-none}" ]]'
export FAKE_ROOT="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" CIPI_BIN="${B}/cipi"
export CIPI_NGINX_AVAILABLE="${F}/etc/nginx/sites-available" CIPI_NGINX_ENABLED="${F}/etc/nginx/sites-enabled"
export CIPI_SUPERVISOR_CONF_DIR="${F}/etc/supervisor/conf.d" CIPI_PHP_ETC="${F}/etc/php" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

NODB='{"db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":false,"port":3306},"pgsql":{"installed":false,"port":5432}}}'
WITHDB='{"db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":true,"port":3306},"pgsql":{"installed":false,"port":5432}}}'
reset() {
    echo '{}' > "${TMP}/cfg/apps.json"; echo '{}' > "${TMP}/cfg/databases.json"; echo "${1:-$WITHDB}" > "${TMP}/cfg/server.json"
    : > "${TMP}/cfg/useradd.log"; : > "${TMP}/cfg/calls"; rm -f "${TMP}/cfg/pass"
    rm -rf "${H:?}"; mkdir -p "$H"
}
RUNC=$(cat <<'EOS'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"; source "$CIPI_LIB/db.sh"; source "$CIPI_LIB/app.sh"; source "$CIPI_LIB/git.sh"
source "$CIPI_LIB/marketplace.sh"
ensure_apps_json_api_access() { :; }
log_action() { echo "LOG $*" >> "${CIPI_CONFIG}/calls"; }
cipi_notify() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
reload_nginx() { :; }; reload_php_fpm() { :; }; reload_supervisor() { :; }
install() { local d=0 a last=""; for a in "$@"; do [[ "$a" == -d ]] && d=1; last="$a"; done; if (( d )); then mkdir -p "$last"; else mkdir -p "$(dirname "$last")"; cp "${@: -2:1}" "$last"; fi; }
fpm_pool_hardening() { echo "; hardening"; }
server_ip() { echo 203.0.113.7; }
php_is_installed() { [[ " ${PHPS:-8.6} " == *" $1 "* ]]; }
php_app_default() { echo "${PHP_DEFAULT:-8.6}"; }
php_ext_pending() { [[ "$1" != "${PHP_PENDING:-}" ]] || echo redis; }
_create_nginx_vhost() { :; }; _create_deployer_config_from_template() { :; }; ensure_app_logs_permissions() { :; }
_sync_node_build_script() { :; }
app_ssh_apply_default() { :; }; git_seed_app_known_hosts() { touch "$1"; }
_db_enter_password_for() { :; }
EOS
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
GI() { printf '%s\n' "$1" | PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$2" G 2>&1; }
mp() { G "marketplace_command $*"; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
calls() { cat "${TMP}/cfg/calls"; }
nothing() { [[ ! -s "${TMP}/cfg/useradd.log" && "$(cat "${TMP}/cfg/apps.json")" == '{}' ]] && ! grep -qE '^(NEED|CREATE|CIPI)' "${TMP}/cfg/calls"; }

bash -n "${ROOT}/lib/marketplace.sh" && bash -n "${ROOT}/lib/marketplace-files.sh" && pass "both files parse" || fail "parse"

echo "--- the catalogue"
reset
CAT=$(G _mp_catalog); IDS=$(cut -d'|' -f1 <<< "$CAT")
[[ "$(wc -l <<< "$IDS")" -eq 26 && "$(cut -d'|' -f2 <<< "$CAT")" == "$(cut -d'|' -f2 <<< "$CAT" | LC_ALL=C sort -f)" && -z "$(sort <<< "$IDS" | uniq -d)" ]] && pass "26 entries, in alphabetical order" || fail "ids: $(paste -sd' ' <<< "$IDS")"
bad=$(awk -F'|' 'NF != 16 { print $1 ": " NF " fields" } $3 !~ /^(app|files)$/ || $6 !~ /^(any|mysql|none)$/ || $7 !~ /^(email|user|password|key|none)$/ { print $1 ": kind, database or sign-in" } $13 !~ /^https:\/\// || $14 !~ /^https:\/\// || $15 == "" || $16 == "" { print $1 ": source, site, licence or tagline" } $4 !~ /^8\.[3-6]$/ || $5 !~ /^(|8\.[4-6])$/ || ($5 != "" && $4 > $5) { print $1 ": PHP" } $12 !~ /^\// { print $1 ": page" }' <<< "$CAT")
[[ -z "$bad" ]] && pass "every entry whole; each runs on a PHP that Cipi installs" || fail "catalogue: ${bad}"
bad=$(G 'while IFS="|" read -r id _; do [[ "$(_mp_about "$id" | wc -w)" -ge 15 && -n "$(_mp_updates "$id")" ]] || printf " %s:text" "$id"; done < <(_mp_catalog)')
while IFS='|' read -r id _ kind _ _ _ login user _; do
    [[ "$user" =~ ^[a-z][a-z0-9]{2,31}$ ]] || bad+=" ${id}:user"
    [[ "$login" == none ]] || grep -qE "^        ([a-z|]*\\|)?${id}(\\|[a-z|]*)?\\)" <<< "$(sed -n '/^_mp_admin()/,/^}/p' "${ROOT}/lib/marketplace.sh")" || bad+=" ${id}:admin"
    [[ "$kind" != files ]] || grep -q "^_mp_files_${id}()" "${ROOT}/lib/marketplace-files.sh" || bad+=" ${id}:files"
done <<< "$CAT"
[[ -z "$bad" ]] && pass "each says what it is for and how it is updated, and has its own steps" || fail "steps:${bad}"
known=$(bash -c 'source "$1/common.sh" 2>/dev/null; source "$1/package.sh"; package_command list --json' _ "${ROOT}/lib" 2>/dev/null | jq -r '.packages[].id'); bad=""
for n in $(cut -d'|' -f9 <<< "$CAT"); do case "$n" in pkg:*) grep -qxF "${n#pkg:}" <<< "$known" || bad+=" $n" ;; node) ;; *) bad+=" $n" ;; esac; done
[[ -n "$known" && -z "$bad" ]] && pass "what they need from the server is in the closed catalogue of cipi package, or Node.js" || fail "needs:${bad}"
out=$(mp list --json)
[[ "$(jq -r '.apps | length' <<< "$out")" == 26 && "$(jq -r '.apps[] | select(.id == "hackly") | [.php.version, .login, (.needs | length), ([.needs[] | select(.installed)] | length), .license] | join(" ")' <<< "$out")" == "8.6 email 10 0 MIT" ]] \
    && pass "list --json: each entry with what it would install" || fail "json: ${out:0:600}"
out=$(mp); [[ "$out" == *"BookStack"*"WordPress"* && "$out" == *"Webmail for the mail server you already have"* ]] && pass "the list" || fail "list: ${out}"
out=$(HAVE="php:8.6" mp show hackly)
[[ "$out" == *"✓ PHP 8.6  already here"* && "$out" == *"+ OWASP ZAP (with a Java runtime)"* && "$out" == *"+ Semgrep (Python)"* && "$out" == *"to be installed"* && "$out" == *"cipi marketplace install hackly"* ]] && pass "show: what is there, and what would be installed" || fail "show: ${out}"
[[ "$(mp show bookstack --json | jq -r '[.id, .database, .default_user] | join(" ")')" == "bookstack mysql bookstack" ]] && pass "show --json: one entry" || fail "show json"
for id in prestashop ../etc/passwd '"a b"' ''; do out=$(mp "show ${id}"); [[ $? -ne 0 && "$out" == *"Not in the marketplace"* ]] || fail "show '${id}': ${out}"; done; pass "an id that is not in it: refused"

echo "--- the PHP of an entry"
[[ "$(PHPS="8.4 8.6" PHP_DEFAULT=8.4 G '_mp_php_pick indiestats')" == 8.4 ]] && pass "the server's own, when the entry runs on it" || fail "pick default"
[[ "$(PHPS="8.3 8.5" PHP_DEFAULT=8.3 G '_mp_php_pick indiestats')" == 8.5 ]] && pass "…else the highest one installed that it runs on" || fail "pick installed"
[[ "$(PHPS="8.3" PHP_DEFAULT=8.3 G '_mp_php_pick indiestats')" == 8.6 ]] && pass "…else 8.6, to be installed" || fail "pick missing"
[[ "$(PHPS="8.6" PHP_DEFAULT=8.6 G 'for i in grocy snipeit osticket kimai; do _mp_php_pick $i; done' | paste -sd' ')" == "8.5 8.5 8.4 8.6" ]] && pass "…and one that is not on 8.6 yet has the newest it takes" || fail "pick newest"
[[ "$(PHPS="8.5 8.6" PHP_PENDING=8.6 G '_mp_php_pick boogle')" == 8.5 ]] && pass "one still without its extensions is passed over" || fail "pick pending"

echo "--- refused before anything is made"
reset; export HAVE="php:8.6 node pkg:wp-cli"
refused() { local t="$1" want="$2" o rc; shift 2; o=$(mp "$@"); rc=$?; if [[ $rc -ne 0 && "$o" == *"$want"* ]] && nothing; then pass "$t"; else fail "$t: rc=${rc} ${o} / $(calls)"; fi; }
refused "no domain, and nobody to ask" "--domain= is needed" install indiestats
refused "a domain that is not one" "Invalid domain" install indiestats --domain=not_a_domain
refused "an email that is not one" "Invalid email" install indiestats --domain=a.test --admin-email=nope
refused "a username with a quote in it" "for the administrator" install wordpress --domain=a.test "--admin-user=\"a'b\""
refused "a password that is too short" "12 to 72 characters" install indiestats --domain=a.test --admin-password=short
refused "a PHP it does not run on" "IndieStats runs on PHP 8.4 or later, not on 8.3" install indiestats --domain=a.test --php=8.3
refused "WordPress on SQLite" "not on SQLite" install wordpress --domain=a.test --sqlite
refused "BookStack on PostgreSQL" "MySQL or MariaDB only" install bookstack --domain=a.test --engine=pgsql
refused "Roundcube without the mail servers it reads" "--imap-host= is needed" install roundcube --domain=a.test
refused "a mail server that is not one" "Invalid" install roundcube --domain=a.test "--imap-host=\"a'b\"" --smtp-host=mail.test
refused "osTicket on a PHP it does not run on yet" "osTicket runs on PHP 8.3 to 8.4, not on 8.6" install osticket --domain=a.test --php=8.6
out=$(GI 'one-password-here' 'marketplace_command install indiestats --domain=a.test --admin-password-stdin --admin-password=another-one-here'); [[ "$out" == *"exclude each other"* ]] && nothing && pass "two passwords" || fail "two passwords: ${out}"
HAVE="php:8.6" refused "what it needs is not there, and no --yes" "--yes to go on" install hackly --domain=a.test
reset "$NODB"
refused "WordPress on a server without a database, none given" "No MySQL or MariaDB on this machine, and WordPress needs one." install wordpress --domain=a.test
reset; echo '{"stats":{"domain":"a.test","php":"8.6"}}' > "${TMP}/cfg/apps.json"
out=$(mp install indiestats --domain=a.test); [[ $? -ne 0 && "$out" == *"already used by app 'stats'"* ]] && pass "a domain another app has" || fail "domain: ${out}"
out=$(mp install indiestats --domain=b.test --user=stats); [[ $? -ne 0 && "$out" == *"another name with --user="* ]] && pass "a name another app has, with the way out" || fail "name: ${out}"
reset; out=$(HAVE="php:8.6" NEED_FAILS=1 mp install hackly --domain=a.test --yes)
[[ $? -ne 0 && "$out" == *"could not be installed — Hackly was not started"* && ! -s "${TMP}/cfg/useradd.log" ]] && pass "a package that cannot be installed: no app is left behind" || fail "need fails: ${out}"

echo "--- an application"
reset; out=$(mp install indiestats --domain=stats.test --admin-email=Me@Example.com); rc=$?
P=$(sed -n 's/^  Password: *//p' <<< "$out")
[[ $rc -eq 0 && "$out" == *"IndieStats IS INSTALLED: indiestats"* && "$out" == *"Address:    http://stats.test/login"* && "$out" == *"Username:   me@example.com"* && ${#P} -eq 20 && "$P" == "$(cat "${TMP}/cfg/pass")" ]] && pass "installed: address, username, and a password Cipi made" || fail "install: rc=${rc} ${out}"
[[ "$(J '.indiestats | [.repository, .branch, .marketplace, .marketplace_login, .git_public] | join(" ")')" == "https://github.com/andreapollastri/indiestats main indiestats me@example.com true" ]] && pass "…a public repository of its own maker, noted in the app's entry" || fail "entry: $(J .indiestats)"
[[ "$(calls | grep -E '^(CREATE|CIPI|ADMIN|SUPERVISOR stop)' | paste -sd';')" == "CREATE mariadb indiestats;SUPERVISOR stop indiestats-worker-default:*;CIPI deploy indiestats;ADMIN indiestats indiestats me@example.com admin 20" ]] && pass "…the database, the workers held until there is code, the deploy, then the administrator" || fail "order: $(calls)"
! grep -rqF "$P" "${TMP}/cfg/apps.json" "${TMP}/cfg/calls" "${TMP}/log" && pass "…the password is in no file of Cipi's and in no command" || fail "password kept"
reset; out=$(GI 'Correct Horse Battery' 'marketplace_command install checkin --domain=id.test --admin-password-stdin')
[[ "$(cat "${TMP}/cfg/pass")" == "Correct Horse Battery" && "$(J '.checkin.marketplace_login')" == "admin@id.test" && "$(J '.checkin.node_build')" == "npm ci && npm run build" ]] && pass "a password given on standard input is the one set; the email is admin@ the domain" || fail "stdin: ${out}"
reset "$NODB"; out=$(mp install boogle --domain=errors.test); [[ "$(J .boogle.db_at)" == sqlite && "$out" == *"Database:   SQLite"* ]] && pass "on a server without a database: SQLite, and the plan says it" || fail "sqlite: ${out}"
reset; out=$(CIPI_FAILS=deploy mp install indiestats --domain=stats.test); rc=$?
[[ $rc -ne 0 && "$out" == *"the first deploy did not finish"* && "$out" == *"cipi marketplace password indiestats"* && "$out" == *"cipi app delete indiestats — then"* && "$out" != *"IS INSTALLED"* && "$(J .indiestats.marketplace)" == indiestats ]] && ! grep -q '^ADMIN' "${TMP}/cfg/calls" && pass "a first deploy that fails: said, with how to go on and how to start over" || fail "deploy fails: rc=${rc} ${out}"
reset; out=$(ADMIN_FAILS=1 mp install indiestats --domain=stats.test); [[ $? -ne 0 && "$out" == *"the administrator could not be made"* && "$out" != *"Password: "* ]] && pass "an administrator that could not be made: said, and no password is shown for it" || fail "admin fails: ${out}"
reset; out=$(CIPI_FAILS=ssl mp install indiestats --domain=stats.test --ssl); [[ $? -eq 0 && "$out" == *"No certificate yet"* && "$out" == *"IS INSTALLED"* ]] && grep -q '^CIPI ssl install indiestats' "${TMP}/cfg/calls" && pass "a certificate that does not come does not undo the installation" || fail "ssl: ${out}"
reset; out=$(HAVE="php:8.6" mp install hackly --domain=scan.test --yes)
[[ "$(grep -c '^NEED pkg:sec-' "${TMP}/cfg/calls")" == 9 && "$(grep -nE '^(NEED pkg:sec-checkov|CREATE)' "${TMP}/cfg/calls" | cut -d' ' -f1 | cut -d: -f2 | paste -sd' ')" == "NEED CREATE" ]] && pass "--yes: what it needs is installed, before the app is made" || fail "needs: ${out} $(calls)"

echo "--- files of a release"
mkdir -p "${TMP}/cfg/web" "${TMP}/rel/pma/setup" "${TMP}/rel/pma/examples"; echo '<?php' > "${TMP}/rel/pma/index.php"; touch "${TMP}/rel/pma/RELEASE-DATE-9.9.1"
tar -czf "${TMP}/cfg/web/phpMyAdmin-9.9.1-all-languages.tar.gz" -C "${TMP}/rel" pma; echo '{"version":"9.9.1"}' > "${TMP}/cfg/web/version.json"
echo "0000000000000000000000000000000000000000000000000000000000000000  x" > "${TMP}/cfg/web/phpMyAdmin-9.9.1-all-languages.tar.gz.sha256"
reset; refused "phpMyAdmin whose checksum is not the published one" "Checksum mismatch" install phpmyadmin --domain=pma.test
(cd "${TMP}/cfg/web" && sha256sum phpMyAdmin-9.9.1-all-languages.tar.gz > phpMyAdmin-9.9.1-all-languages.tar.gz.sha256)
reset; echo '{"pma":{"domain":"pma.test","php":"8.6","custom":true,"marketplace":"phpmyadmin","marketplace_login":"admin"}}' > "${TMP}/cfg/apps.json"
mkdir -p "$H/pma/htdocs"; echo old > "$H/pma/htdocs/index.php"; touch "$H/pma/htdocs/RELEASE-DATE-9.9.0"; echo mine > "$H/pma/htdocs/config.inc.php"
out=$(mp update pma); [[ $? -eq 0 && "$out" == *"9.9.0 → 9.9.1"* && "$(cat "$H/pma/htdocs/config.inc.php")" == mine && -f "$H/pma/htdocs/RELEASE-DATE-9.9.1" && ! -e "$H/pma/htdocs/setup" && ! -e "$H/pma/htdocs.old" ]] && pass "update: the new release in place, its settings kept, its setup pages left out" || fail "update: ${out}"
out=$(mp update pma); [[ "$out" == *"9.9.1 is the current version"* ]] && pass "…again: nothing to do" || fail "again: ${out}"
echo '{"version":"9.9.2"}' > "${TMP}/cfg/web/version.json"; mkdir -p "${TMP}/rel/empty"; tar -czf "${TMP}/cfg/web/phpMyAdmin-9.9.2-all-languages.tar.gz" -C "${TMP}/rel" empty; (cd "${TMP}/cfg/web" && sha256sum phpMyAdmin-9.9.2-all-languages.tar.gz > phpMyAdmin-9.9.2-all-languages.tar.gz.sha256)
out=$(mp update pma); [[ $? -ne 0 && "$out" == *"Not updated: pma is at 9.9.1"* && -f "$H/pma/htdocs/RELEASE-DATE-9.9.1" ]] && pass "a release that is not whole: the site stays as it was" || fail "broken update: ${out}"

mkdir -p "${TMP}/rel/kb-1.2.9/plugins"; echo new > "${TMP}/rel/kb-1.2.9/index.php"; echo "Version 1.2.9 (2026-12-01)" > "${TMP}/rel/kb-1.2.9/ChangeLog"; echo v1.2.9 > "${TMP}/cfg/web/tag"; tar -czf "${TMP}/cfg/web/v1.2.9.tar.gz" -C "${TMP}/rel" kb-1.2.9
echo '{"pma":{"domain":"pma.test","php":"8.6","custom":true,"marketplace":"phpmyadmin","marketplace_login":"admin"},"kb":{"domain":"kb.test","php":"8.6","custom":true,"marketplace":"kanboard","marketplace_login":"admin"}}' > "${TMP}/cfg/apps.json"
mkdir -p "$H/kb/htdocs/plugins/Mine" "$H/kb/shared"; echo old > "$H/kb/htdocs/index.php"; echo "Version 1.2.8 (2026-11-01)" > "$H/kb/htdocs/ChangeLog"; echo mine > "$H/kb/htdocs/config.php"; echo x > "$H/kb/htdocs/plugins/Mine/Plugin.php"; : > "${TMP}/cfg/calls"
out=$(mp update kb); [[ $? -eq 0 && "$out" == *"1.2.8 → 1.2.9"* && "$(cat "$H/kb/htdocs/index.php" "$H/kb/htdocs/config.php" "$H/kb/htdocs/plugins/Mine/Plugin.php" | paste -sd' ')" == "new mine x" ]] && grep -q '^RUN .* cli db:migrate' "${TMP}/cfg/calls" && pass "Kanboard, from its tag: settings and added plugins kept, tables migrated" || fail "kanboard: ${out} $(calls)"

echo "--- password, update"
out=$(mp password pma); P=$(sed -n 's/^  Password: *\([^ ]*\).*/\1/p' <<< "$out"); [[ ${#P} -eq 20 && "$P" == "$(cat "${TMP}/cfg/pass")" && "$out" == *"Username:   admin"* ]] && pass "password: a new one, shown once" || fail "password: ${out}"
GI 'another good password' 'marketplace_command password pma --admin-password-stdin' >/dev/null; [[ "$(cat "${TMP}/cfg/pass")" == 'another good password' ]] && pass "…or the one on standard input" || fail "password stdin"
echo '{"shop":{"domain":"shop.test","php":"8.6"},"st":{"domain":"st.test","marketplace":"indiestats","marketplace_login":"a@b.test"}}' > "${TMP}/cfg/apps.json"
out=$(mp password shop); [[ $? -ne 0 && "$out" == *"was not installed from the marketplace"* ]] && pass "…an app that is not from the marketplace: refused" || fail "password shop: ${out}"
out=$(mp update st); [[ $? -eq 0 && "$out" == *"cipi deploy st"* ]] && pass "update of the others: says how" || fail "update st: ${out}"

echo '{"go":{"domain":"go.test","php":"8.6","marketplace":"shlink"},"paste":{"domain":"p.test","php":"8.6","marketplace":"privatebin"}}' > "${TMP}/cfg/apps.json"
out=$(mp password go); [[ $? -eq 0 && "$out" == *"API key:    $(cat "${TMP}/cfg/pass")"* && "$out" != *"Username"* ]] && pass "Shlink: an API key, and no username" || fail "key: ${out}"
rm -f "${TMP}/cfg/pass"; out=$(mp password paste); [[ $? -ne 0 && "$out" == *"has no administrator"* && ! -e "${TMP}/cfg/pass" ]] && pass "PrivateBin has nobody to give one to" || fail "none: ${out}"
[[ "$(mp show roundcube --json | jq -r '[.login, (.asks | join(","))] | join(" ")')" == "none imap_host,smtp_host" && "$(mp show jirafeau --json | jq -r .login)" == password ]] && pass "show --json: how one signs in, and what else is asked" || fail "asks: $(mp show roundcube --json)"

echo "--- what nginx refuses"
echo '{"kb":{"domain":"kb.test","php":"8.6","custom":true},"wiki":{"domain":"w.test","php":"8.6","custom":true}}' > "${TMP}/cfg/apps.json"
G '_mp_vhost kanboard kb; _mp_vhost mediawiki wiki' >/dev/null
[[ "$(J .kb.php_entry)" == "index.php,jsonrpc.php" && "$(J .kb.nginx_custom | base64 -d)" == *"|data|"*"return 404"* && "$(J .wiki.path_info)" == true && "$(J '.kb.path_info // "no"')" == no ]] && pass "only the PHP files that are a way in run, the data folder answers 404" || fail "vhost: $(J .)"
rules=$(sed -n '/^_mp_vhost()/,/^}$/p' "${ROOT}/lib/marketplace-files.sh"); bad=""; for id in $(cut -d'|' -f1,3 <<< "$CAT" | sed -n 's/|files$//p'); do case "$id" in wordpress|phpmyadmin|snappymail) continue ;; esac; grep -qE "^        ([a-z|]+\\|)?${id}(\\|[a-z|]+)?\\)" <<< "$rules" || bad+=" $id"; done
[[ -z "$bad" ]] && pass "each release of files has its own rules" || fail "no rules:${bad}"

# What its pages ask for, by the style of its settings: a .php that is not in the list is a 404.
echo '{"send":{"domain":"s.test","php":"8.6","custom":true}}' > "${TMP}/cfg/apps.json"; G '_mp_vhost jirafeau send' >/dev/null
bad=""; for f in index.php lib/functions.js.php $(grep -oE "'(dark_)?style' => '[a-z-]+'" "${ROOT}/lib/marketplace-files.sh" | sed "s/.*=> '\(.*\)'/media\/\1\/style.css.php/") media/courgette/style.css.php media/dark-courgette/style.css.php; do [[ ",$(J .send.php_entry)," == *",${f},"* ]] || bad+=" ${f}"; done
[[ -z "$bad" ]] && pass "Jirafeau: its style sheets, which are PHP, are served" || fail "Jirafeau, 404:${bad}"

echo "--- Jirafeau installed before 6.3.1"
JOLD="index.php,admin.php,f.php,script.php,tos.php,lib/functions.js.php"
# The vhost is the business of cipi php entry, which the migration calls.
cat > "${TMP}/mig.sh" <<'EOS'
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
ensure_apps_json_api_access() { :; }; log_action() { :; }
reload_nginx() { echo RELOAD >> "${CIPI_CONFIG}/calls"; [[ -z "${NGINX_FAILS:-}" ]]; }
_create_nginx_vhost() { echo "VHOST $1 $(app_get "$1" php_entry)" >> "${CIPI_CONFIG}/calls"; }
EOS
mkdir -p "${TMP}/mlib/migrations"; cp "$LIB"/*.sh "${TMP}/mlib/"; cp "$LIB"/migrations/6.3.1.sh "${TMP}/mlib/migrations/" 2>/dev/null; cat "${TMP}/mig.sh" >> "${TMP}/mlib/common.sh"; printf '_create_nginx_vhost() { echo "VHOST $1 $(app_get "$1" php_entry)" >> "${CIPI_CONFIG}/calls"; }\n' >> "${TMP}/mlib/app.sh"
mig() { PATH="${B}:${PATH}" CIPI_LIB="${TMP}/mlib" bash "${TMP}/mlib/migrations/6.3.1.sh" 2>&1 < /dev/null; }
old() { jq -n --arg e "$JOLD" '{send:{domain:"s.test",php:"8.6",custom:true,marketplace:"jirafeau",php_entry:$e},mine:{domain:"m.test",php:"8.6",custom:true,marketplace:"jirafeau",php_entry:"index.php,f.php"},shop:{domain:"shop.test",php:"8.6",custom:true,php_entry:$e}}' > "${TMP}/cfg/apps.json"; : > "${TMP}/cfg/calls"; }
old; out=$(mig); r=$?
[[ $r -eq 0 && "$(J .send.php_entry)" == "${JOLD},media/courgette/style.css.php,media/dark-courgette/style.css.php" ]] && grep -q '^VHOST send .*style.css.php' "${TMP}/cfg/calls" && pass "the update adds them, and writes the vhost again" || fail "migration: rc=${r} ${out} $(J .)"
[[ "$(J .mine.php_entry)" == "index.php,f.php" && "$(J .shop.php_entry)" == "$JOLD" && "$(grep -c '^VHOST' "${TMP}/cfg/calls")" == 1 ]] && pass "…not to a list somebody changed, nor to another app" || fail "others: $(J .)"
: > "${TMP}/cfg/calls"; before=$(J .); out=$(mig); [[ $? -eq 0 && "$(J .)" == "$before" && ! -s "${TMP}/cfg/calls" ]] && pass "…once" || fail "twice: ${out} $(calls)"
old; out=$(NGINX_FAILS=1 mig); [[ $? -eq 0 && "$(J .send.php_entry)" == "$JOLD" && "$out" == *"WARNING: send"* ]] && pass "nginx refuses it: as it was, and the update goes on" || fail "nginx: ${out} $(J .send.php_entry)"
rm -f "${TMP}/cfg/apps.json"; out=$(mig); [[ $? -eq 0 && "$out" == *"Migration 6.3.1 complete"* ]] && pass "a server with no apps: nothing to do" || fail "no apps: ${out}"

echo "--- the first certificate"
echo '{"blog":{"domain":"blog.test","custom":true,"marketplace":"wordpress"}}' > "${TMP}/cfg/apps.json"
: > "${TMP}/cfg/calls"; echo http://blog.test > "${TMP}/cfg/home"; G 'marketplace_https blog' >/dev/null; grep -q 'search-replace http://blog.test https://blog.test .*--skip-columns=guid' "${TMP}/cfg/calls" && pass "its address becomes https:// in its database" || fail "https: $(calls)"
: > "${TMP}/cfg/calls"; echo https://blog.test > "${TMP}/cfg/home"; G 'marketplace_https blog' >/dev/null; ! grep -q '^WP' "${TMP}/cfg/calls" && pass "…once" || fail "https twice"
echo '{"time":{"domain":"t.test","php":"8.6","marketplace":"kimai"},"go":{"domain":"go.test","php":"8.6","marketplace":"shlink"},"send":{"domain":"s.test","php":"8.6","marketplace":"jirafeau"}}' > "${TMP}/cfg/apps.json"
mkdir -p "$H/time/htdocs" "$H/go/htdocs/config/params" "$H/send/htdocs/lib"; printf '%s\n' 'DEFAULT_URI=http://t.test' 'MAILER_URL=http://t.test.example' > "$H/time/htdocs/.env"; echo "  'IS_HTTPS_ENABLED' => false," > "$H/go/htdocs/config/params/generated_config.php"; printf '%s\n' "  'web_root' => 'http://s.test/'," "  'help' => 'http://s.test.example/'," > "$H/send/htdocs/lib/config.local.php"
G 'marketplace_https time; marketplace_https go; marketplace_https send' >/dev/null
[[ "$(cat "$H/time/htdocs/.env" "$H/go/htdocs/config/params/generated_config.php" "$H/send/htdocs/lib/config.local.php" | tr -d ' \n')" == "DEFAULT_URI=https://t.testMAILER_URL=http://t.test.example'IS_HTTPS_ENABLED'=>true,'web_root'=>'https://s.test/','help'=>'http://s.test.example/'," ]] && pass "Kimai, Shlink, Jirafeau: their own address, and no other line of their settings" || fail "https files: $(cat "$H/time/htdocs/.env" "$H/go/htdocs/config/params/generated_config.php" "$H/send/htdocs/lib/config.local.php")"
grep -q 'marketplace_https "$app"' "${ROOT}/lib/ssl.sh" && pass "cipi ssl install calls it" || fail "ssl.sh"

echo "--- the command"
grep -qE '^ {8}marketplace\) .*require_root; source "\$\{CIPI_LIB\}/marketplace.sh"; marketplace_command "\$@" ;;$' "${ROOT}/cipi" && pass "dispatched" || fail "dispatch"
sed "s|^readonly CIPI_LIB=.*|readonly CIPI_LIB=\"${ROOT}/lib\"|; s|^readonly CIPI_CONFIG=.*|readonly CIPI_CONFIG=\"${TMP}/cfg\"|" "${ROOT}/cipi" > "${TMP}/cipi"
out=$(bash "${TMP}/cipi" help marketplace 2>&1 | sed 's/\x1b\[[0-9;]*m//g'); [[ "$out" == *"cipi marketplace install <id>"* ]] && pass "help" || fail "help: ${out:0:300}"
for c in 'list --json' 'show \*' 'install \*' 'password \*' 'update \*'; do grep -qE "^ +/usr/local/bin/cipi marketplace ${c}, \\\\$" "${ROOT}/lib/cipi-api-sudoers.sh" || fail "sudoers ${c}"; done; pass "the panel's sudoers"
bad=$(comm -3 <(sort <<< "$IDS") <(sed -n '/^        marketplace)/,/^            esac/p' "${ROOT}/lib/completion.sh" | sed -n 's/.*show|install) *sub="\([^"]*\)".*/\1/p' | tr ' ' '\n' | sort)); [[ -z "$bad" ]] && pass "completion has the same entries" || fail "completion: ${bad}"
grep -q '"marketplace|Marketplace' "${ROOT}/lib/app.sh" && pass "in the wizard of cipi app create" || fail "wizard"
[[ ! -s "${TMP}/cfg/network.log" ]] && pass "nothing here went to the network" || fail "network: $(cat "${TMP}/cfg/network.log")"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ "$FAIL" -eq 0 ]]
