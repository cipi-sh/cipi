#!/bin/bash
# Cipi 6.0.0 — WordPress (cipi wp): status, updates with a snapshot and a way
# back, a one-time link into wp-admin.
# WP-CLI is a stand-in (tests/fixtures/wp-cli-stub.sh) for which a WordPress
# is a folder with version files, so that an update, a broken update and a
# rollback really change files and a "database". wp.sh, frameworks.sh and
# common.sh are real; the snapshots are real tar and gzip files.
# Run from repo root: bash tests/verify-wp.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
SRV=""
cleanup() { [[ -n "$SRV" ]] && kill "$SRV" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== WordPress: cipi wp ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in wp.sh app.sh completion.sh notifications.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
T=$(mktemp); bash -c "source '${LIB}/wp.sh' 2>/dev/null; _wp_login_plugin" > "$T" 2>/dev/null; if command -v php >/dev/null 2>&1; then php -l "$T" >/dev/null 2>&1 && pass "the login helper is valid PHP (php -l)" || fail "login plugin: $(php -l "$T" 2>&1 | head -2)"; fi; rm -f "$T"

S="${TMP}/s"; mkdir -p "$S/bin" "$S/stub" "$S/cfg" "$S/log" "$S/data" "$S/home"
install -m 755 "${ROOT}/tests/fixtures/wp-cli-stub.sh" "$S/bin/wp"
mkwp() {   # <core dir>
    mkdir -p "$1/wp-admin" "$1/wp-includes" "$1/wp-content/plugins/akismet" "$1/wp-content/plugins/woocommerce" "$1/wp-content/plugins/hello" "$1/wp-content/themes/storefront" "$1/wp-content/uploads/2026"
    echo '<?php // load' > "$1/wp-load.php"; echo '<?php // index' > "$1/index.php"; echo "<?php define('DB_PASSWORD', 'secret');" > "$1/wp-config.php"
    echo 6.4.2 > "$1/wp-includes/version.txt"; echo 5.3 > "$1/wp-content/plugins/akismet/version.txt"; echo 8.4.0 > "$1/wp-content/plugins/woocommerce/version.txt"
    echo 1.7.2 > "$1/wp-content/plugins/hello/version.txt"; echo inactive > "$1/wp-content/plugins/hello/status"; echo 4.5.3 > "$1/wp-content/themes/storefront/version.txt"
    echo 'a photo' > "$1/wp-content/uploads/2026/photo.jpg"
}
mkwp "$S/home/site/htdocs"; mkwp "$S/home/gitwp/current"; mkdir -p "$S/home/lara/current/public"
echo '{"site":{"custom":"true","domain":"site.test"},"gitwp":{"custom":"true","framework":"wordpress","domain":"gitwp.test","repository":"git@example.test:x/y.git"},"lara":{"domain":"lara.test"}}' > "$S/cfg/apps.json"
echo '{"core":"6.4.3","plugins":{"akismet":"5.3.1","woocommerce":"8.5.0"},"themes":{"storefront":"4.6.0"}}' > "$S/stub/available.json"
printf -- '-- the database\nINSERT INTO wp_posts VALUES (1);\n' > "$S/stub/db.sql"
read -r PH <<< "$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
echo 200 > "$S/stub/http-status"
printf '%s\n' 'import sys, http.server' 'class H(http.server.BaseHTTPRequestHandler):' '    def log_message(self, *a): pass' '    def do_GET(self):' \
    '        self.send_response(int(open(sys.argv[2]).read().strip())); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"ok")' \
    'http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' > "$S/srv.py"
python3 "$S/srv.py" "$PH" "$S/stub/http-status" >/dev/null 2>&1 & SRV=$!
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" WP_DIR='$S/data' WP_HOME_ROOT='$S/home' WP_HTTP_PORT='$PH' WP_KEEP=3" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "app_tls_files() { return 1; }" "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { printf '%s|%s|%s\n' \"\${3:-}\" \"\$1\" \"\${2//\$'\\n'/ }\" >> '$S/notify.log'; }" \
    "source '${LIB}/wp.sh'" \
    "# The app's files as the app's user: here, this user." "app_as() { shift; ( cd / && \"\$@\" ); }" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
wpc() { bash -c "$H wp_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
wpj() { bash -c "$H wp_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
C="$S/home/site/htdocs"; ver() { cat "$C/$1/version.txt"; }

echo "--- which apps, status"
j=$(wpj list --json); jq -e '.wp_cli and (.apps | map(.app) == ["gitwp", "site"]) and ([.apps[] | select(.app == "site")][0] | .version == "6.4.2" and .managed == "files" and .updates == 4 and .can_update) and ([.apps[] | select(.app == "gitwp")][0] | .managed == "git" and .can_update == false)' <<< "$j" >/dev/null \
    && pass "list: the apps that run WordPress, their version, how many updates wait, whose code comes from Git" || fail "list: $j"
j=$(wpj site --json); jq -e '.version == "6.4.2" and .core_update == {"version": "6.4.3", "type": "minor"} and (.plugins | length) == 3 and ([.plugins[] | select(.update == "available") | .name] == ["akismet", "woocommerce"]) and ([.plugins[] | select(.name == "hello")][0].status == "inactive") and (.themes[0].update_version == "4.6.0") and .site_url == "https://site.test" and .snapshots == 0' <<< "$j" >/dev/null \
    && pass "status --json: WordPress, each plugin and theme with its version and the one waiting" || fail "status: $j"
o=$(wpc site); [[ "$o" == *"WordPress — site"*"6.4.2  → 6.4.3 is out (minor)"*"3 installed, 2 active, 2 with an update"*"the site's own files"*"plugin  akismet  5.3 → 5.3.1"*"theme   storefront  4.5.3 → 4.6.0"* ]] && pass "status in words" || fail "status text: $o"
o=$(wpc lara); o2=$(wpc nope); [[ "$o" == *"'lara' does not run WordPress"* && "$o2" == *"App 'nope' not found"* ]] && pass "an app that is not WordPress, an app that is not there: said" || fail "not wp: $o"
grep -q "^wp --path=$C --no-color core check-update --skip-plugins --skip-themes --format=json" "$S/stub/calls.log" && pass "WP-CLI is asked on the app's own WordPress, without loading its plugins' code" || fail "calls: $(head -3 "$S/stub/calls.log")"

echo "--- update, with a snapshot"
o=$(wpc gitwp update); [[ "$o" == *"The code of 'gitwp' comes from Git"*"cipi wp gitwp update --db"* && "$(cat "$S/home/gitwp/current/wp-includes/version.txt")" == 6.4.2 ]] && pass "an app whose code comes from Git: not updated here — its next deploy would undo it" || fail "git: $o"
o=$(wpc gitwp update --db); [[ "$o" == *"The database of 'gitwp' is at the version of its code"* ]] && pass "…but update --db, after a deploy, works" || fail "update db: $o"
o=$(wpc site update plugins --only=akismet)
[[ "$o" == *"'site' is updated, still loads, and its home page answers"*"plugin     akismet  5.3 → 5.3.1"*"To go back: cipi wp site rollback "* && "$(ver wp-content/plugins/akismet)" == 5.3.1 && "$(ver wp-content/plugins/woocommerce)" == 8.4.0 && "$(ver wp-includes)" == 6.4.2 ]] \
    && pass "update plugins --only=akismet: that plugin and nothing else" || fail "only: $o"
j=$(wpj site snapshots --json); id1=$(jq -r '.snapshots[0].id' <<< "$j")
jq -e '(.snapshots | length) == 1 and .snapshots[0].what == "plugins" and .snapshots[0].paths == ["wp-content/plugins"] and .snapshots[0].version == "6.4.2" and .snapshots[0].db_bytes > 20 and .snapshots[0].files_bytes > 100' <<< "$j" >/dev/null \
    && [[ "$(stat -c %a "$S/data/site/$id1")" == 700 ]] && tar -tzf "$S/data/site/$id1/files.tar.gz" | grep -q '^wp-content/plugins/akismet/version.txt$' && ! tar -tzf "$S/data/site/$id1/files.tar.gz" | grep -q 'uploads\|wp-config' \
    && gzip -dc "$S/data/site/$id1/db.sql.gz" | grep -q 'INSERT INTO wp_posts' \
    && pass "before it: a snapshot of the database and of the plugins' folder — not the uploads, not wp-config.php — readable by root alone" || fail "snapshot: $j"
grep -q '^wp_update|WordPress updated: site' "$S/notify.log" && grep -q 'WORDPRESS: site updated — akismet 5.3 → 5.3.1 (snapshot' "$S/actions.log" && pass "logged and notified, with what changed" || fail "notify: $(cat "$S/notify.log")"
j=$(wpj site update --json); jq -e '.ok and .updated.core == {"from": "6.4.2", "to": "6.4.3"} and (.updated.plugins == [{"name": "woocommerce", "from": "8.4.0", "to": "8.5.0"}]) and (.updated.themes[0].to == "4.6.0") and (.snapshot | test("^[0-9]{8}-")) and .rolled_back == false' <<< "$j" >/dev/null && [[ "$(ver wp-includes)" == 6.4.3 ]] \
    && pass "update (all): WordPress, the plugins and the themes that had one — --json says each from and to" || fail "all: $j"
jq -e '.snapshots[0].what == "all" and (.snapshots[0].paths | index("wp-admin") != null and index("wp-includes") != null and index("index.php") != null and index("wp-content/themes") != null and index("wp-config.php") == null)' <<< "$(wpj site snapshots --json)" >/dev/null && pass "its snapshot holds WordPress' own folders and files too, never wp-config.php" || fail "snapshot all"
[[ "$(wpc site update)" == *"Nothing to update in 'site'"* ]] && pass "update again: nothing to update" || fail "nothing"

echo "--- an update that breaks the site"
echo '{"core":"6.4.3","plugins":{"akismet":"5.3.1","woocommerce":"9.0.0"},"themes":{"storefront":"4.6.0"}}' > "$S/stub/available.json"; touch "$S/stub/break"
cp "$S/stub/db.sql" "$S/db.before"; : > "$S/notify.log"
rc=0; o=$(wpc site update) || rc=$?
[[ $rc -ne 0 && "$o" == *"The update of 'site' did not hold: WordPress no longer loads with its plugins and theme"*"is put back: the site is as it was"* ]] && [[ "$(ver wp-content/plugins/woocommerce)" == 8.5.0 && ! -e "$C/wp-content/plugins/woocommerce/FATAL" && ! -e "$C/wp-content/plugins/woocommerce/new-in-9.0.0.php" ]] \
    && pass "a plugin whose update is fatal: found by loading WordPress, and the snapshot is put back — the old version, without the files the update added" || fail "break rc=$rc: $o / $(ls "$C/wp-content/plugins/woocommerce")"
cmp -s "$S/stub/db.sql" "$S/db.before" && pass "the database too: what the update wrote there is gone" || fail "db not restored: $(diff "$S/db.before" "$S/stub/db.sql")"
[[ "$(cat "$C/wp-content/uploads/2026/photo.jpg")" == "a photo" && -f "$C/wp-config.php" ]] && grep -q '^wp_update_fail|WordPress update failed: site' "$S/notify.log" && pass "the uploads and wp-config.php were never touched; the failure is notified" || fail "collateral"
rm -f "$S/stub/break"; echo 503 > "$S/stub/http-status"; rc=0; o=$(wpc site update) || rc=$?
[[ $rc -ne 0 && "$o" == *"its home page answers 503"*"is put back"* && "$(ver wp-content/plugins/woocommerce)" == 8.5.0 ]] && pass "WordPress loads but its home page answers 503: undone too" || fail "503 rc=$rc: $o"
echo 200 > "$S/stub/http-status"; touch "$S/stub/cli-fails"; rc=0; j=$(wpj site update --json) || rc=$?; rm -f "$S/stub/cli-fails"
[[ $rc -ne 0 ]] && jq -e '.ok == false and .rolled_back and (.reason | startswith("WP-CLI stopped"))' <<< "$j" >/dev/null && [[ "$(ver wp-content/plugins/woocommerce)" == 8.5.0 ]] && pass "WP-CLI itself fails half way: undone, and --json says why" || fail "cli fails rc=$rc: $j"
touch "$S/stub/db-fails"; rc=0; o=$(wpc site update) || rc=$?; rm -f "$S/stub/db-fails"
[[ $rc -ne 0 && "$o" == *"The snapshot could not be made — nothing is updated"* && "$(ver wp-content/plugins/woocommerce)" == 8.5.0 ]] && pass "no snapshot can be made: nothing is updated" || fail "no snapshot rc=$rc: $o"
[[ "$(find "$S/data/site" -mindepth 1 -maxdepth 1 -type d | wc -l)" -le 3 ]] && pass "only the last snapshots are kept (three here)" || fail "keep: $(ls "$S/data/site")"

echo "--- rollback"
wpc site update >/dev/null; [[ "$(ver wp-content/plugins/woocommerce)" == 9.0.0 ]] || fail "setup update"
echo "-- an order placed after the update" >> "$S/stub/db.sql"
o=$(wpc site rollback); [[ "$o" == *"what was written since (orders, comments, posts) is lost. --yes to go ahead"* && "$(ver wp-content/plugins/woocommerce)" == 9.0.0 ]] && pass "rollback with nobody to ask: it says what is lost, and waits for --yes" || fail "rollback no yes: $o"
o=$(wpc site rollback --yes); [[ "$o" == *"'site' is back to its snapshot of 20"*"what was there is snapshot "* && "$(ver wp-content/plugins/woocommerce)" == 8.5.0 ]] && ! grep -q 'an order placed after' "$S/stub/db.sql" \
    && pass "rollback --yes: the last snapshot's files and database" || fail "rollback: $o"
last=$(wpj site snapshots --json | jq -r '.snapshots[0].id'); o=$(wpc site rollback "$last" --yes); [[ "$(ver wp-content/plugins/woocommerce)" == 9.0.0 ]] && grep -q 'an order placed after' "$S/stub/db.sql" \
    && pass "what was there before going back was kept as a snapshot: the rollback can itself be undone" || fail "undo rollback: $o"
o=$(wpc site rollback 20200101-000000 --yes); o2=$(wpc site rollback ../../etc --yes); [[ "$o" == *"No snapshot 20200101-000000"* && "$o2" == *"No snapshot"* ]] && pass "a snapshot that is not there, or a name that is a path: refused" || fail "bad rollback: $o / $o2"

echo "--- a door into wp-admin"
: > "$S/notify.log"; o=$(wpc site login); url=$(grep -o 'https://[^ ]*' <<< "$o" | head -1); tok="${url##*cipi-login=}"
[[ "$url" == "https://site.test/?cipi-login="* && "$tok" =~ ^[a-f0-9]{64}$ && "$o" == *"Signs in as anna, once, within a minute"* ]] && pass "login: a link on the site's own address, as its first administrator" || fail "login: $o"
h=$(printf '%s' "$tok" | sha256sum | cut -d' ' -f1); grep -qx "cipi_login_${h} anna 60" "$S/stub/transients" && ! grep -rq "$tok" "$S/stub/transients" "$S/actions.log" "$S/notify.log" 2>/dev/null \
    && pass "WordPress is given the hash of the link's value, for 60 seconds — the value itself is in no log, no notification, no database" || fail "transient: $(cat "$S/stub/transients")"
M="$C/wp-content/mu-plugins/cipi-login.php"; [[ -f "$M" ]] && grep -q "preg_match('/^\[a-f0-9\]{64}\$/'" "$M" && grep -q 'delete_transient($key);' "$M" && grep -q "hash('sha256'" "$M" && grep -q 'wp_safe_redirect(admin_url());' "$M" \
    && pass "the helper in mu-plugins: it trades the value for a session once (the transient is deleted before anything else), and does nothing without it" || fail "mu-plugin"
grep -q '^wp_login_link|WordPress login link: site' "$S/notify.log" && grep -q 'one-time login link made for anna' "$S/actions.log" && pass "a login link is logged and notified" || fail "login notify"
j=$(wpj site login --user=boss --json); jq -e '.user == "boss" and .expires_in == 60 and .once and (.url | test("cipi-login=[a-f0-9]{64}$"))' <<< "$j" >/dev/null && [[ "$(jq -r .url <<< "$j")" != "$url" ]] && pass "login --user=<login> --json: another administrator, another value each time" || fail "login user: $j"
o=$(wpc site login --user=writer); o2=$(wpc site login --user='x;rm'); [[ "$o" == *"'writer' is not an administrator"* && "$o2" == *"--user is a login name"* ]] && pass "a user who is not an administrator, a name that is not one: refused" || fail "login refused: $o / $o2"
o=$(wpc gitwp login); [[ "$o" == *"https://site.test/?cipi-login="* && -f "$S/home/gitwp/current/wp-content/mu-plugins/cipi-login.php" ]] && pass "login works for an app whose code comes from Git too" || fail "git login: $o"

echo "--- the command, the panel, the help"
bash -c "$H wp_remove_app site"; [[ ! -d "$S/data/site" ]] && grep -q 'wp_remove_app "\$app"' "${LIB}/app.sh" && pass "an app that is deleted takes its snapshots with it" || fail "remove"
mv "$S/bin/wp" "$S/bin/wp.off"; o=$(wpc site update); [[ "$o" == *"WP-CLI is not installed: cipi package install wp-cli"* ]] && pass "without WP-CLI: said, with how to install it" || fail "no cli: $o"
grep -q 'wp|wordpress) _maybe_cmd_help wp' "${ROOT}/cipi" && grep -q '/usr/local/bin/cipi wp \*, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '_help_cmd "cipi wp <app> login"' "${ROOT}/cipi" && grep -q '        wp)' "${LIB}/completion.sh" && pass "cipi wp is a command, the panel may run it, help and completion" || fail "registration"
grep -q '^wp_update|WordPress|' "${LIB}/notifications.sh" && grep -q '^wp_update_fail|WordPress|' "${LIB}/notifications.sh" && grep -q '^wp_login_link|WordPress|' "${LIB}/notifications.sh" && grep -q 'local urgent=' "${LIB}/notifications.sh" && grep -q 'security_upgrade_fail wp_update_fail "' "${LIB}/notifications.sh" && pass "wp_update, wp_update_fail (urgent) and wp_login_link are notification triggers" || fail "triggers"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
