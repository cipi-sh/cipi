#!/bin/bash
# cipi sync and a custom app (#680), and the sudo rules of an imported app (#679).
#  - export: the databases linked to it, each with its user and how it signs in;
#    their data with --with-db, ~/htdocs and ~/shared with --with-storage; what
#    is left out is said, and said again next to EXPORT COMPLETE;
#  - import on an empty server: the same databases, users and passwords, the
#    files, no database it never had, no Laravel scheduler, its own crontab;
#    a database or a user that is here already is not touched; without files and
#    without a repository the Coming soon page, and IMPORT COMPLETE says it;
#  - an archive of 6.3.1; sync again (--update);
#  - /etc/sudoers.d/cipi-<app>: the rules cipi app create writes, all of them,
#    and migration 6.4.0 for the apps imported before.
# The two commands run for real on a copy of lib/ whose /home, /etc and /var are
# a temporary folder; the database servers are folders, one file a database.
# Run from repo root: bash tests/verify-sync-custom.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== cipi sync: custom apps, sudo rules ==="
for c in jq openssl tar; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
for f in sync.sh db.sh app.sh migrations/6.4.0.sh; do bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"; done

# ── a server in a folder ─────────────────────────────────────
B="${TMP}/bin"; F="${TMP}/root"; LIB="${TMP}/lib"; H="${F}/home"; C="${TMP}/cfg"; D="${TMP}/db"
mkdir -p "$B" "$C" "${TMP}/log"
cp -R "${ROOT}/lib" "$LIB"
grep -rlE '/(home|etc|var)/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/(home|etc|var)/#\1${F}/\2/#g"
# Databases: <engine>/<name> is its data, <engine>.users a line "user<TAB>plugin<TAB>hash".
cat >> "${LIB}/db.sh" <<EOS
db_database_exists() { [[ -f "${D}/\$1/\$2" ]]; }
db_create_database() { [[ ! -f "${D}/\$1/\$2" ]] || return 1; echo empty > "${D}/\$1/\$2"; db_user_auth_set "\$1" "\$3" native "new\$(printf '%s' "\$4" | sha1sum | cut -c1-12)"; }
db_dump_database() { [[ -f "${D}/\$1/\$2" ]] && gzip -c "${D}/\$1/\$2" > "\$3"; }
db_restore_database() { [[ -f "${D}/\$1/\$2" ]] && gzip -dc "\$3" > "${D}/\$1/\$2"; }
db_user_auth_get() { grep -q "^\$2	native	" "${D}/\$1.users" && grep "^\$2	" "${D}/\$1.users" | cut -f2- | tr -d '\n'; }
db_user_auth_set() { local t; t=\$(grep -v "^\$2	" "${D}/\$1.users" || true); printf '%s\n%s\t%s\t%s\n' "\$t" "\$2" "\$3" "\$4" | sed '/^\$/d' > "${D}/\$1.users"; }
_db_mariadb_exec() { grep -c "^\$(sed -n "s/.*User='\\([^']*\\)'.*/\\1/p" <<< "\$*")	" "${D}/mariadb.users" || true; }
_db_pgsql_exec() { grep -c "^\$(sed -n "s/.*rolname='\\([^']*\\)'.*/\\1/p" <<< "\$*")	" "${D}/pgsql.users" || true; }
db_list_databases() { ls "${D}/\$1"; }
EOS
# The import reads app.sh again: what it must not do for real is said there.
printf '%s\n' '_create_fpm_pool() { echo "pool $*" >> "$CIPI_CONFIG/calls"; }' '_create_nginx_vhost() { :; }' '_create_deployer_config_for_app() { :; }' >> "${LIB}/app.sh"
stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
stub sudo 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done; exec "$@"'
stub useradd 'mkdir -p "$FAKE_ROOT/home/${!#}"'
stub id 'exit 1'; stub curl 'exit 7'; stub chpasswd 'cat >/dev/null'
stub crontab 'u=root; while [[ "${1:-}" == -u ]]; do u="$2"; shift 2; done; f="$FAKE_ROOT/cron.$u"; case "${1:-}" in -l) cat "$f" 2>/dev/null || exit 1 ;; -) cat > "$f.n"; mv "$f.n" "$f" ;; -r) rm -f "$f" ;; esac; exit 0'
stub systemctl 'case "$*" in *mariadb*) echo "mariadb enabled" ;; *postgresql*) echo "postgresql enabled" ;; esac; exit 0'
for c in usermod userdel chown chgrp supervisorctl nginx setfacl certbot pkill visudo ssh-keyscan; do stub "$c" 'exit 0'; done
stub ss 'exit 0'; stub psql 'exit 0'; stub hostname 'echo server.test'
stub ssh-keygen 'while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done; echo private > "$f"; echo "ssh-ed25519 AAAAC3Nzatest app@cipi" > "$f.pub"'
export FAKE_ROOT="$F" CIPI_LIB="$LIB" CIPI_CONFIG="$C" CIPI_LOG="${TMP}/log" CIPI_PHP_ETC="${F}/etc/php"
export CIPI_NGINX_AVAILABLE="${F}/etc/nginx/sites-available" CIPI_NGINX_ENABLED="${F}/etc/nginx/sites-enabled"
RUNC=$(cat <<'EOS'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""; CIPI_VERSION=6.4.0
source "$CIPI_LIB/common.sh"; source "$CIPI_LIB/db.sh"; source "$CIPI_LIB/app.sh"; source "$CIPI_LIB/git.sh"; source "$CIPI_LIB/deploy.sh"; source "$CIPI_LIB/sync.sh"
ensure_apps_json_api_access() { :; }; log_action() { :; }; cipi_notify() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
reload_nginx() { :; }; reload_php_fpm() { :; }; reload_supervisor() { :; }; server_ip() { echo 203.0.113.7; }; php_is_installed() { return 0; }
ensure_app_logs_permissions() { :; }; app_ssh_apply_default() { :; }; git_seed_app_known_hosts() { touch "$1"; }
_sync_yml_auto_sudoers() { :; }; _sync_git_credentials() { :; }
EOS
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
empty_server() {
    rm -rf "${F:?}" "${D:?}"; mkdir -p "$D"/{mariadb,pgsql} "$F"/home "$F"/etc/{sudoers.d,supervisor/conf.d,nginx/{sites-available,sites-enabled},php/8.4/fpm/pool.d,cron.d} "$F"/var/{log,lib}/cipi
    : > "$D/mariadb.users"; : > "$D/pgsql.users"; : > "$C/calls"
    echo '{}' > "$C/apps.json"; echo '{}' > "$C/databases.json"
    echo '{"db_default_engine":"mariadb","db_engines":{"mariadb":{"installed":true,"port":3306},"pgsql":{"installed":true,"port":5432}}}' > "$C/server.json"
}
J() { jq -r "$1" "$C/apps.json"; }
user_of() { grep "^$2	" "$D/$1.users" | cut -f3; }

# ── the source ───────────────────────────────────────────────
source_server() {
    empty_server
    cat > "$C/apps.json" <<'JSON'
{"site":{"domain":"site.test","aliases":[],"custom":"true","docroot":"","php":"8.4","user":"site","repository":"","branch":"","databases":[{"engine":"mariadb","name":"shopdb"},{"engine":"pgsql","name":"stats"}]},
 "plain":{"domain":"plain.test","aliases":[],"custom":"true","docroot":"public","php":"8.4","user":"plain","repository":"","branch":""},
 "gitted":{"domain":"gitted.test","aliases":[],"custom":"true","docroot":"","php":"8.4","user":"gitted","repository":"git@github.com:acme/gitted.git","branch":"main","webhook_token":"tok"},
 "lara":{"domain":"lara.test","aliases":[],"php":"8.4","user":"lara","repository":"git@github.com:acme/lara.git","branch":"main","engine":"mariadb"}}
JSON
    echo '{"mariadb":{"shopdb":{"user":"shopuser"}}}' > "$C/databases.json"
    printf 'the orders' > "$D/mariadb/shopdb"; printf 'the visits' > "$D/pgsql/stats"; printf 'gitted data' > "$D/mariadb/gitted"; printf 'laravel' > "$D/mariadb/lara"; printf 'nobody asked' > "$D/mariadb/loose"
    printf 'shopuser\tnative\t*HASHSHOP\ngitted\tnative\t*HASHGIT\nlara\tnative\t*HASHLARA\n' > "$D/mariadb.users"; printf 'stats\tmd5\tno\n' > "$D/pgsql.users"
    local a; for a in site plain gitted lara; do mkdir -p "$H/$a"/{htdocs,shared,logs,.ssh,.deployer}; echo "key of $a" > "$H/$a/.ssh/id_ed25519"; done
    rm -rf "$H/lara/htdocs"; mkdir -p "$H/lara/shared/storage"; echo 'APP_NAME=Lara' > "$H/lara/shared/.env"
    echo '<?php // db shopdb, user shopuser, S3cret' > "$H/site/htdocs/wp-config.php"; mkdir -p "$H/site/htdocs/wp-content/uploads"; echo photo > "$H/site/htdocs/wp-content/uploads/a.jpg"; chmod 640 "$H/site/htdocs/wp-config.php"; ln -s wp-content/uploads "$H/site/htdocs/media"
    echo notes > "$H/site/shared/notes"; echo '<?php' > "$H/plain/htdocs/index.php"
    printf '17 3 * * * /usr/bin/php8.4 %s/site/htdocs/cron.php\n' "$H" > "$F/cron.site"
}
AR="${TMP}/out.tar.gz"
export_() { rm -f "$AR.enc"; G '_sync_export "$@"' --output="$AR" --passphrase=test-passphrase-1 "$@"; }
import_() { G '_sync_import "$@"' "$AR.enc" --passphrase=test-passphrase-1 --yes "$@"; }
inside() { rm -rf "${TMP:?}/in"; mkdir -p "$TMP/in"; openssl enc -d -aes-256-cbc -pbkdf2 -pass pass:test-passphrase-1 -in "$AR.enc" 2>/dev/null | tar -xzf - -C "$TMP/in"; IN=$(echo "$TMP"/in/cipi-sync-*); }

echo "--- export"
source_server; o=$(export_ --with-db --with-storage); inside
[[ -f "$AR.enc" && "$o" == *"EXPORT COMPLETE"* ]] && pass "the archive is made" || fail "export: $o"
[[ "$(cat "$IN/apps/site/databases.tsv")" == $'mariadb\tshopdb\tshopuser\tnative\t*HASHSHOP\npgsql\tstats\tstats\t\t' ]] && pass "the databases linked to a custom app: engine, name, user, and the hash of its password where it can travel" || fail "tsv: $(cat -A "$IN/apps/site/databases.tsv")"
[[ "$(gzip -dc "$IN/apps/site/databases/1.sql.gz")|$(gzip -dc "$IN/apps/site/databases/2.sql.gz")" == "the orders|the visits" && ! -e "$IN/apps/site/db.sql.gz" ]] && pass "their data, with --with-db" || fail "dumps: $(ls -R "$IN/apps/site")"
[[ "$(cut -f2 "$IN/apps/gitted/databases.tsv")" == gitted ]] && ! grep -rq loose "$IN"/apps/*/databases.tsv && pass "one named after the app and linked to nobody: it is the app's; another that is loose: not taken" || fail "gitted: $(cat "$IN/apps/gitted/databases.tsv")"
t=$(tar -tzf "$IN/apps/site/files.tar.gz"); [[ "$t" == *htdocs/wp-config.php* && "$t" == *htdocs/wp-content/uploads/a.jpg* && "$t" == *shared/notes* ]] && pass "its files, with --with-storage: ~/htdocs and ~/shared" || fail "files: $t"
[[ "$o" != *"NOT IN IT"* ]] && pass "nothing left out: nothing said" || fail "said: $(sed -n '/NOT IN IT/,$p' <<< "$o")"
[[ ! -e "$IN/apps/lara/databases.tsv" && "$(gzip -dc "$IN/apps/lara/db.sql.gz")" == laravel ]] && pass "a Laravel app: as before" || fail "lara"
l=$(G '_sync_list "$@"' "$AR.enc" --passphrase=test-passphrase-1); grep -E '^ *site ' <<< "$l" | grep -qi 'yes.*yes\|✓.*✓' && pass "cipi sync list: it has a database and files" || fail "list: $l"
cp "$AR.enc" "$TMP/full.enc"

o=$(export_); inside
[[ "$o" == *"NOT IN IT"*"plain: its files. It has no repository"*"(--with-storage)"*"site: the data of its database shopdb, stats (--with-db)"*"site: its files. It has no repository"* && "$o" != *"gitted: its files"* && ! -e "$IN/apps/site/files.tar.gz" ]] \
    && pass "without the two options: what is missing is said after EXPORT COMPLETE, and that there is no other copy" || fail "bare: $(sed -n '/COMPLETE/,$p' <<< "$o")"
cp "$AR.enc" "$TMP/bare.enc"

echo "--- import on an empty server"
empty_server; cp "$TMP/full.enc" "$AR.enc"; o=$(import_)
[[ "$o" == *"IMPORT COMPLETE"*"Created: 4"* || "$o" == *"IMPORT COMPLETE"*4* ]] && [[ "$o" != *"NOT IN IT"* ]] && pass "the four apps, nothing missing" || fail "import: $o"
[[ "$(cat "$D/mariadb/shopdb")|$(cat "$D/pgsql/stats")|$(cat "$D/mariadb/gitted")" == "the orders|the visits|gitted data" ]] && pass "its databases, under their names, with their data" || fail "db: $(ls -R "$D")"
[[ "$(user_of mariadb shopuser)" == '*HASHSHOP' && "$(user_of mariadb gitted)" == '*HASHGIT' ]] && pass "its users have the passwords they had: the site's own configuration opens them" || fail "users: $(cat "$D/mariadb.users")"
[[ "$(user_of pgsql stats)" == new* && "$o" == *"stats: user stats, password "*"a new one: set it in the files of 'site'"* ]] && pass "a password that cannot travel: a new one, printed" || fail "stats: $(cat "$D/pgsql.users") $(grep stats <<< "$o")"
[[ "$(J '[.site.databases[] | .engine + ":" + .name] | join(" ")')" == "mariadb:shopdb pgsql:stats" && "$(jq -r '.mariadb.shopdb.user // .mariadb.shopdb' "$C/databases.json")" == shopuser ]] && pass "linked to it here, as there" || fail "links: $(J .site) $(cat "$C/databases.json")"
[[ ! -e "$D/mariadb/site" && ! -e "$D/mariadb/plain" && "$(J '.plain.databases // "none"')" == none && "$(J '.plain.engine // "none"')" == none ]] && pass "no database made for an app that had none" || fail "extra db: $(ls "$D/mariadb")"
[[ "$(cat "$H/site/htdocs/wp-config.php")" == *S3cret* && "$(cat "$H/site/htdocs/media/a.jpg")" == photo && "$(stat -c %a "$H/site/htdocs/wp-config.php")" == 640 && "$(cat "$H/site/shared/notes")" == notes ]] && pass "its files: modes and links as they were" || fail "files: $(ls -la "$H/site/htdocs")"
[[ "$(cat "$F/cron.site")" == *"/htdocs/cron.php"* && "$(cat "$F/cron.site")" != *schedule* ]] && pass "its crontab is its own: no artisan schedule:run every minute" || fail "cron: $(cat "$F/cron.site")"
[[ ! -s "$F/cron.plain" ]] && grep -q 'deploy-trigger' "$F/cron.gitted" && ! grep -q 'schedule:run' "$F/cron.gitted" && pass "one without a crontab has none; one with a webhook has the deploy trigger" || fail "crons: $(cat "$F/cron.plain" "$F/cron.gitted" 2>&1)"
grep -q 'schedule:run' "$F/cron.lara" && [[ "$(cat "$D/mariadb/lara")" == laravel && "$o" == *"DB password"* ]] && pass "a Laravel app: its scheduler and its database, as before" || fail "lara: $(cat "$F/cron.lara")"
grep -q 'pool gitted 8.4 generic' "$C/calls" && ! grep -q 'pool site 8.4 generic' "$C/calls" && pass "the PHP pool of cipi app create" || fail "pools: $(cat "$C/calls")"
[[ "$o" != *"No .env in archive"* && ! -s "$F/etc/supervisor/conf.d/site.conf" || "$(tr -d '\n' < "$F/etc/supervisor/conf.d/site.conf")" == "" ]] && pass "no worker, and no word about an .env it never had" || fail "env/worker: $(cat "$F/etc/supervisor/conf.d/site.conf")"

echo "--- import of an archive without them"
empty_server; cp "$TMP/bare.enc" "$AR.enc"; o=$(import_)
[[ "$o" == *"NOT IN IT"*"site: the data of its database shopdb"*"site: its files. It has no repository"*"Keep the old server"* && "$(cat "$D/mariadb/shopdb")" == empty ]] && pass "said after IMPORT COMPLETE: what is missing, and to keep the old server" || fail "bare import: $(sed -n '/COMPLETE/,$p' <<< "$o")"
ls "$H/site/htdocs/"*soon* "$H/plain/htdocs/public/"*soon* >/dev/null 2>&1 && pass "its domain shows the Coming soon page, in the document root, not a 404" || fail "soon: $(ls -aR "$H/site/htdocs" "$H/plain/htdocs" 2>&1)"
[[ ! -e "$H/gitted/htdocs" ]] && pass "one with a repository: htdocs is left to its first deploy" || fail "gitted htdocs"

echo "--- what is here already"
empty_server; echo mine > "$D/mariadb/shopdb"; printf 'gitted\tnative\t*MINE\n' > "$D/mariadb.users"; cp "$TMP/full.enc" "$AR.enc"; o=$(import_)
[[ "$(cat "$D/mariadb/shopdb")" == mine && "$o" == *"site: its database shopdb. This server has another with that name"* ]] && pass "a database of the same name: not touched, and said" || fail "same name: $(cat "$D/mariadb/shopdb")"
[[ "$(user_of mariadb gitted)" == '*MINE' && ! -e "$D/mariadb/gitted" && "$o" == *"gitted: its database gitted. This server has another user gitted"* ]] && pass "a user of the same name: its password is not changed, and said" || fail "same user: $(cat "$D/mariadb.users")"
[[ "$(J '[.site.databases[]?.name] | join(" ")')" == stats ]] && pass "only what was made is linked" || fail "links: $(J .site.databases)"
empty_server; jq '.db_engines.pgsql.installed = false' "$C/server.json" > "$C/s" && mv "$C/s" "$C/server.json"; stub systemctl 'case "$*" in *postgresql*) exit 1 ;; *mariadb*) echo "mariadb enabled" ;; esac; exit 0'
cp "$TMP/full.enc" "$AR.enc"; o=$(import_); [[ "$o" == *"cipi db install pgsql"*"site: its database stats. PostgreSQL is not on this server"* && "$(cat "$D/mariadb/shopdb")" == "the orders" && "$(cat "$H/site/htdocs/wp-config.php")" == *S3cret* ]] && pass "a database server that is not here: said, and the rest of the app comes" || fail "no pgsql: $o"
stub systemctl 'case "$*" in *mariadb*) echo "mariadb enabled" ;; *postgresql*) echo "postgresql enabled" ;; esac; exit 0'

echo "--- an archive of 6.3.1"
source_server; cp "$TMP/full.enc" "$AR.enc"; inside; rm -rf "$IN"/apps/*/databases.tsv "$IN"/apps/*/databases "$IN"/apps/*/files.tar.gz
( cd "$TMP/in" && tar -czf - cipi-sync-* ) | openssl enc -aes-256-cbc -salt -pbkdf2 -pass pass:test-passphrase-1 -out "$AR.enc"
empty_server; o=$(import_)
[[ "$o" == *"NOT IN IT"*"site: its database shopdb. The archive was made by a Cipi before 6.4.0"*"site: its files"* && "$(J '.site.databases // "none"')" == none ]] && pass "what it left out is said, and no link is kept to a database that is not here" || fail "old: $(sed -n '/COMPLETE/,$p' <<< "$o") $(J .site)"

echo "--- sync again (--update)"
empty_server; cp "$TMP/full.enc" "$AR.enc"; import_ >/dev/null
cp "$TMP/full.enc" "$AR.enc"; echo changed > "$D/mariadb/shopdb"; echo changed > "$H/site/htdocs/wp-content/uploads/a.jpg"; echo kept > "$H/site/htdocs/only-here"
o=$(import_ --update)
[[ "$(cat "$D/mariadb/shopdb")" == "the orders" && "$(cat "$H/site/htdocs/wp-content/uploads/a.jpg")" == photo && "$(cat "$H/site/htdocs/only-here")" == kept && "$(J '[.site.databases[].name] | join(" ")')" == "shopdb stats" && "$(user_of mariadb shopuser)" == '*HASHSHOP' ]] \
    && pass "its data and its files follow; what is only here stays" || fail "update: $(cat "$D/mariadb/shopdb") $o"
cp "$TMP/bare.enc" "$AR.enc"; echo newer > "$D/mariadb/shopdb"; G 'db_user_auth_set mariadb shopuser native "*HERE"'; o=$(import_ --update)
[[ "$(cat "$D/mariadb/shopdb")" == newer && "$(user_of mariadb shopuser)" == '*HERE' && -f "$H/site/htdocs/only-here" && "$(J '[.site.databases[].name] | join(" ")')" == "shopdb stats" ]] && pass "an archive without data: nothing of what is here is changed, passwords included" || fail "update bare: $(cat "$D/mariadb/shopdb") $(user_of mariadb shopuser) $o"

echo "--- the sudo rules (#679)"
rules() { sed -n 's/^\${[a-z_]*} \(ALL=(root) NOPASSWD: .*\)/\1/p' <<< "$1" | sed -E 's/\$\{(app|app_user)\}/APP/g' | LC_ALL=C sort; }
a=$(rules "$(awk '/# 12. Sudoers/ { f = 1 } f && /^SUDO$/ { exit } f' "${ROOT}/lib/app.sh")"); s=$(rules "$(awk '/# 16. Sudoers/ { f = 1 } f && /^SUDO$/ { exit } f' "${ROOT}/lib/sync.sh")")
[[ -n "$a" && "$(wc -l <<< "$a")" -ge 8 && "$a" == "$s" ]] && pass "cipi sync import writes the $(wc -l <<< "$a") rules of cipi app create" || fail "rules: $(diff <(echo "$a") <(echo "$s"))"
empty_server; cp "$TMP/full.enc" "$AR.enc"; import_ >/dev/null; U="$F/etc/sudoers.d"
grep -qxF 'site ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear site *' "$U/cipi-site" && grep -qxF 'lara ALL=(root) NOPASSWD: /usr/local/bin/cipi-app-notify lara *' "$U/cipi-lara" && pass "an imported app may purge a page of its cache, and its deploys notify" || fail "sudoers: $(cat "$U/cipi-site")"

echo "--- migration 6.4.0"
cp "$U/cipi-site" "$TMP/whole"; grep -v 'cache-clear site \*$\|app-notify\|postdeploy' "$TMP/whole" > "$U/cipi-site"; printf 'lara ALL=(root) NOPASSWD: /bin/true' > "$U/cipi-lara"; ln -sf "$TMP/elsewhere" "$U/cipi-plain"; echo 'plain ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker restart plain' > "$TMP/elsewhere"
M=$(sed -n '/^_sudo_rules() {/,/^}/p' "${LIB}/migrations/6.4.0.sh")
mig() { G "export CIPI_SUDOERS_DIR='$U'; $M
source() { :; }; _sudo_rules"; }
o=$(mig); [[ "$(sort "$U/cipi-site")" == "$(sort "$TMP/whole")" && "$o" == *"site: the sudo rules the import had left out are there"* && "$(stat -c %a "$U/cipi-site")" == 440 ]] && pass "an app imported before: the missing rules are added, mode 440" || fail "migration: $o $(diff "$U/cipi-site" "$TMP/whole")"
[[ "$(cat "$U/cipi-lara")" == 'lara ALL=(root) NOPASSWD: /bin/true' && -L "$U/cipi-plain" && "$(wc -l < "$TMP/elsewhere")" -eq 1 ]] && pass "a file that is not Cipi's, a link: left alone" || fail "others: $(cat "$U/cipi-lara") $(cat "$TMP/elsewhere")"
before=$(sha1sum "$U/cipi-site"); o=$(mig); [[ "$(sha1sum "$U/cipi-site")" == "$before" && "$o" == *"whole"* ]] && pass "again: nothing to do" || fail "twice: $o"
grep -v 'app-notify' "$TMP/whole" > "$U/cipi-site"; cp "$U/cipi-site" "$TMP/b4"; stub visudo 'exit 1'; o=$(mig); stub visudo 'exit 0'
cmp -s "$U/cipi-site" "$TMP/b4" && [[ "$o" == *WARNING* ]] && pass "visudo refuses: left as it was" || fail "visudo: $o"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
