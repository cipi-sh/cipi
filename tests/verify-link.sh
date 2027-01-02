#!/bin/bash
# cipi link: a server or an app into Cipi for desktop.
#  - the link is opened here by the description of the format in lib/link.sh,
#    not by its code: what Cipi for desktop does. The fixture has one for good;
#  - what is inside, for a server and for each way an app names its database;
#  - what must not be: a password or the code in the link, a password Cipi does
#    not keep without a word about it, a link in the output of a job.
# No root, no network. Run from repo root: bash tests/verify-link.sh
# shellcheck disable=SC2016,SC2015
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi link ==="
command -v php >/dev/null 2>&1 || { echo "php is needed"; exit 1; }
bash -n "${ROOT}/lib/link.sh" && pass "link.sh parses" || fail "parse"

# link, code → the JSON; fails on anything that is not exactly the format.
open_link() {
    LINK="$1" CODE="$2" php -r '
        $p = "cipi://link/1/"; $link = preg_replace("/\s+/", "", getenv("LINK"));
        if (!str_starts_with($link, $p)) { exit(2); }
        $raw = base64_decode(strtr(substr($link, strlen($p)), "-_", "+/"), true);
        $code = strtr(preg_replace("/[\s-]/", "", strtoupper(getenv("CODE"))), ["O" => "0", "I" => "1", "L" => "1"]);
        $okm = ""; $prk = hash_hmac("sha256", $code, substr($raw, 0, 16), true);   // RFC 5869, by hand
        $okm = hash_hmac("sha256", "cipi link 1" . chr(1), $prk, true);
        $json = openssl_decrypt(substr($raw, 28, -16), "aes-256-gcm", $okm, OPENSSL_RAW_DATA, substr($raw, 16, 12), substr($raw, -16), $p);
        if ($json === false) { exit(3); }
        echo $json;'
}

cat > "${TMP}/stubs.sh" <<'S'
set -euo pipefail
CIPI_LIB="$LIB"; CIPI_CONFIG="$T/cfg"; RED="" GREEN="" YELLOW="" CYAN="" BOLD="" DIM="" NC=""
error() { echo "ERROR $*"; }; warn() { echo "WARN $*"; }; log_action() { echo "$*" >> "$T/log"; }; cipi_notify() { echo "$1 [$3]" >> "$T/notify"; }
vault_read() { [[ -f "$CIPI_CONFIG/$1" ]] && cat "$CIPI_CONFIG/$1" || echo '{}'; }
server_ip() { echo 203.0.113.7; }; hostname() { echo web1; }; sshd() { printf 'port 2222\nport 22\n'; }
db_mysql_flavor() { echo "${FLAVOR:-mariadb}"; }; db_mysql_label() { echo MariaDB; }; db_mysql_client() { echo mysql-stub; }
app_get() { vault_read apps.json | jq -r --arg a "$1" --arg k "$2" '.[$a][$k] // empty'; }
app_exists() { vault_read apps.json | jq -e --arg a "$1" '.[$a]' >/dev/null; }
app_read() { cat "$T/env/$1" 2>/dev/null; }
shared_kind_of_app() { local k; k=$(app_get "$1" kind); echo "${k:-laravel}"; }
panel_domain() { [[ -n "${API:-}" ]] && echo "$API"; }
generate_password() { echo newSSHpass; }; chpasswd() { cat > "$T/chpasswd"; }; id() { echo "${GROUPS_OF:-cipi-apps}"; }
S
sed -n '/^parse_args()/,/^}/p' "${ROOT}/lib/common.sh" >> "${TMP}/stubs.sh"
echo 'source "$LIB/link.sh"' >> "${TMP}/stubs.sh"
mkdir -p "${TMP}/cfg" "${TMP}/env" "${TMP}/bin"
# root at 127.0.0.1: let in with its password (from the environment, never the
# command line), unless SOCKET_ONLY.
printf '#!/bin/bash\n[[ -z "${SOCKET_ONLY:-}" && -n "$MYSQL_PWD" && "$*" == *--protocol=TCP* && "$*" != *"$MYSQL_PWD"* ]]\n' > "${TMP}/bin/mysql-stub"; chmod +x "${TMP}/bin/mysql-stub"; export PATH="${TMP}/bin:${PATH}"
L() { T="$TMP" LIB="${ROOT}/lib" bash -c 'source "$T/stubs.sh"; "$@"' _ "$@" 2>&1; }
# The contents of what `cipi link … --json` makes.
inside() { local o; o=$(L link_command "$@" --json) || { echo "$o"; return 1; }; open_link "$(jq -r .link <<< "$o")" "$(jq -r .code <<< "$o")"; }
says() { local o; o=$("${@:2}"); [[ "$o" == *"$1"* ]]; }   # <text> <command…>: whatever it exits with
is() { jq -e "$2" <<< "$1" >/dev/null 2>&1 && pass "$3" || fail "$3: ${1}"; }

echo "--- the format"
F="${ROOT}/tests/fixtures/desktop-link.json"
got=$(open_link "$(jq -r .link "$F")" "$(jq -r .code "$F")"); [[ "$(jq -S . <<< "$got")" == "$(jq -S .contents "$F")" ]] && pass "the link of the fixture opens, and is what the fixture says" || fail "fixture: ${got}"
j='{"v":1,"p":"è \" \\ € \u001f"}'; s=$(L _link_seal <<< "$j"); link=$(head -1 <<< "$s"); code=$(tail -1 <<< "$s")
[[ "$(open_link "$link" "$code")" == "$j" ]] && pass "what goes in comes out, byte by byte" || fail "round trip: $(open_link "$link" "$code")"
[[ "$link" =~ ^cipi://link/1/[A-Za-z0-9_-]+$ ]] && pass "the link is one word, safe in a URL" || fail "link: ${link}"
[[ "$code" =~ ^([0-9A-HJKMNP-TV-Z]{5}-){4}[0-9A-HJKMNP-TV-Z]{5}$ ]] && pass "the code: 25 characters, none that reads as another" || fail "code: ${code}"
[[ "$(open_link "$(fold -w 40 <<< "$link")" "$(tr -d - <<< "${code,,}" | tr 01 ol)")" == "$j" ]] && pass "broken over lines, the code in small letters, o for 0 and l for 1: it opens" || fail "typed by hand"
open_link "$link" "$(tr '2-9' '3-92' <<< "${code%?}")2" >/dev/null 2>&1 && fail "another code opened it" || pass "another code opens nothing"
c="${link: -20:1}"; [[ "$c" == A ]] && n=B || n=A; open_link "${link:0:${#link}-20}${n}${link: -19}" "$code" >/dev/null 2>&1 && fail "a changed link opened" || pass "a link somebody changed opens nothing"
[[ "$(L _link_seal <<< "$j")" != "$s" ]] && pass "two links of the same thing have nothing in common" || fail "the same link twice"
[[ -z "$(L _link_seal <<< 'not json' || true)" ]] && pass "what is not JSON is not sealed" || fail "sealed garbage"

echo "--- a server"
cat > "${TMP}/cfg/server.json" <<'J'
{"root_password":"R00t","db_root_password":"My$ql\"p","db_engines":{"pgsql":{"root_password":"Pg"}},"valkey_password":"Vk"}
J
echo '{"master_key":"Mk","port":7700}' > "${TMP}/cfg/search.json"; echo BACKUPKEY > "${TMP}/cfg/.backup_key"
o=$(inside server)
is "$o" '.v == 1 and .kind == "server" and .server == {name: "web1", host: "203.0.113.7"}' "what it is, and of which server"
is "$o" '.ssh == [{id: "cipi", name: "web1", host: "203.0.113.7", port: 2222, user: "cipi", auth: "key"}]' "SSH as cipi with a key, on the port it answers"
is "$o" '[.databases[] | [.engine, .port, .user, .password, .via]] == [["mariadb",3306,"root","My$ql\"p","cipi"],["postgres",5432,"postgres","Pg","cipi"],["redis",6379,"default","Vk","cipi"]]' "MariaDB, PostgreSQL and Valkey, through that connection"
is "$o" '[.logins[] | .password] == ["R00t","Mk"]' "root and Meilisearch"
[[ "$o" != *BACKUPKEY* ]] && pass "not the backup key" || fail "backup key"
is "$(SOCKET_ONLY=1 inside server)" '([.databases[].engine] == ["postgres","redis"]) and (.logins | any(.user == "root" and .password == "My$ql\"p")) and (.left_out | length) == 1' "root of MariaDB refused at 127.0.0.1: a login, not a connection that never opens"
is "$(FLAVOR=mysql inside server)" '.databases[0].engine == "mysql"' "after cipi db switch mysql: MySQL"
is "$o" 'has("api") | not' "no API token that was not asked for"

echo "--- its API token"
cat > "${TMP}/cipi" <<S
#!/bin/bash
echo "\$*" > "${TMP}/api-args"; printf '\nToken created successfully.\nAbilities: *\n\nToken: 7|aBcDeF\n\n'
S
chmod +x "${TMP}/cipi"; export CIPI_BIN="${TMP}/cipi"
is "$(API=panel.example.com inside server --api --expires=2030-01-31)" '.api.url == "https://panel.example.com" and .api.token == "7|aBcDeF" and .api.expires == "2030-01-31"' "--api: the address and a token"
grep -q -- '^api token create --name=desktop-[0-9-]* --full-access --expires=2030-01-31$' "${TMP}/api-args" && pass "…which the server itself ends on that day" || fail "args: $(cat "${TMP}/api-args")"
o=$(API=panel.example.com L link_command server --api); grep -q 'cipi api token revoke desktop-' <<< "$o" && pass "…and how to take it back" || fail "revoke: ${o}"
says 'no API yet: cipi api <domain>' L link_command server --api && pass "a server without the API says so" || fail "no api"
says "API token's" L link_command server --expires=2030-01-31 && pass "--expires without --api is refused: a link does not expire" || fail "expires alone"

echo "--- an app"
cat > "${TMP}/cfg/apps.json" <<'J'
{"shop":{"domain":"shop.example.com","env":"production"},
 "blog":{"kind":"wordpress","databases":[{"name":"blog","engine":"mariadb"}]},
 "sym":{"kind":"symfony"}, "lite":{}, "away":{"db_at":"external"}, "own":{"valkey_port":6381},
 "files":{"kind":"custom","databases":[{"name":"files","engine":"mariadb"}]}, "empty":{}}
J
E() { cat > "${TMP}/env/$1"; }
printf 'DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=shop\nDB_USERNAME=shop\nDB_PASSWORD="p#a ss"\n' | E shop
printf "DB_NAME='blog'\nDB_USER='blog'\nDB_PASSWORD='w\$p'\nDB_HOST='localhost'\n" | E blog
printf 'DATABASE_URL="postgresql://sym:p%%40ss%%2Fw@127.0.0.1:5432/symdb?serverVersion=16&charset=utf8"\n' | E sym
printf 'DB_CONNECTION=sqlite\nDB_DATABASE=/home/lite/shared/storage/database.sqlite\n' | E lite
printf 'DB_CONNECTION=pgsql\nDB_HOST=db.example.net\nDB_PORT=6432\nDB_DATABASE=a\nDB_USERNAME=u\nDB_PASSWORD=x\n' | E away
printf 'DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_DATABASE=own\nDB_USERNAME=own\nDB_PASSWORD=x\nREDIS_PASSWORD=rr\n' | E own
printf 'DB_CONNECTION=mysql\nDB_DATABASE="e\033[2Jvil"\nDB_USERNAME=u\nDB_PASSWORD=\n' | E empty
o=$(inside app shop)
is "$o" '.kind == "app" and .name == "shop" and .domain == "shop.example.com" and .environment == "production"' "which app, and that it is production"
is "$o" '.ssh[0] | .id == "app" and .user == "shop" and .auth == "key" and (has("password") | not)' "SSH as its user, with a key"
is "$o" '.databases == [{name: "shop on web1", engine: "mariadb", host: "127.0.0.1", port: 3306, user: "shop", password: "p#a ss", database: "shop", via: "app"}]' "Laravel: the database of its .env, through that connection"
is "$(inside app blog)" '.databases[0].password == "w$p" and .databases[0].host == "127.0.0.1" and .left_out == []' "WordPress: DB_NAME, DB_USER, and its database once"
is "$(inside app sym)" '.databases[0] | .engine == "postgres" and .user == "sym" and .password == "p@ss/w" and .database == "symdb"' "Symfony: DATABASE_URL, decoded"
is "$(inside app away)" '.databases[0] | .host == "db.example.net" and .port == 6432 and .engine == "postgres"' "a database elsewhere, where it is"
is "$(inside app own)" '[.databases[] | .port] == [3306, 6381] and .databases[1].password == "rr"' "a Valkey of its own"
is "$(inside app lite)" '.databases == [] and .left_out[0].name == "SQLite"' "SQLite: said, not made up"
is "$(inside app files)" '.databases == [] and .left_out[0].name == "files"' "a password Cipi does not keep: said, not left unsaid"
is "$(L _link_app files "" files mariadb NewPw)" '.databases[0].password == "NewPw" and .left_out == []' "…and there when the app was just made"
says "ERROR App 'nope' not found" L link_command app nope && pass "an app that is not there" || fail "nope"

echo "--- its SSH password"
is "$(inside app shop --reset-ssh-password)" '.ssh[0].auth == "password" and .ssh[0].password == "newSSHpass"' "--reset-ssh-password: a new one, in the link"
[[ "$(cat "${TMP}/chpasswd")" == "shop:newSSHpass" ]] && grep -q 'SSH password reset: shop.*\[app_ssh_password_reset\]' "${TMP}/notify" && pass "…set on the server, and notified" || fail "chpasswd"
rm -f "${TMP}/chpasswd"; GROUPS_OF=cipi-nossh says "takes no password from outside" L link_command app shop --reset-ssh-password && [[ ! -e "${TMP}/chpasswd" ]] && pass "refused where the app takes keys only: nothing is changed" || fail "nossh"

echo "--- what is printed"
: > "${TMP}/log"; : > "${TMP}/notify"; o=$(L link_command app shop)
grep -q '^cipi://link/1/' <<< "$o" && grep -q 'Code  *[0-9A-Z]\{5\}-' <<< "$o" && [[ "$o" != *"p#a ss"* ]] && pass "the link and the code, no password in clear" || fail "card: ${o}"
c=$(sed -n 's/.*Code  *\([0-9A-Z-]*\).*/\1/p' <<< "$o"); [[ -n "$c" && "$(grep '^cipi://' <<< "$o")" != *"$c"* ]] && ! grep -rqF -- "$c" "${TMP}/log" "${TMP}/notify" && pass "the code is not in the link, the log or the notification" || fail "code: ${c}"
grep -q 'DESKTOP LINK MADE: app shop' "${TMP}/log" && grep -q '\[credentials_show\]' "${TMP}/notify" && pass "logged and notified" || fail "log"
says $'\033' L link_command app empty && fail "a .env wrote on the terminal" || pass "a .env cannot send control characters to the terminal"
[[ -z "$(L link_offer app shop)" ]] && pass "no terminal (the panel): nothing at the end of cipi app create" || fail "offer without a terminal"
if command -v script >/dev/null 2>&1; then
    o=$(T="$TMP" LIB="${ROOT}/lib" script -qec "bash -c 'source \"\$T/stubs.sh\"; link_offer server'" /dev/null); grep -q 'cipi://link/1/' <<< "$o" && pass "a terminal: the link" || fail "offer: ${o}"
fi

echo "--- where it is"
for w in "link_offer server:setup.sh" "link_offer app \"\$app_user\":lib/app.sh" "link_offer app \"\$app\":lib/marketplace.sh"; do grep -qF "${w%:*}" "${ROOT}/${w##*:}" && pass "at the end in ${w##*:}" || fail "$w"; done
grep -q "^ *'link\|^ *link \|cipi link" "${ROOT}/lib/cipi-api-sudoers.sh" && fail "the panel can run cipi link" || pass "the panel cannot run it"
sed "s#/opt/cipi/lib#${ROOT}/lib#g; s#/etc/cipi#${TMP}/cfg#g" "${ROOT}/cipi" > "${TMP}/cipi-help"; echo 1.0.0 > "${TMP}/cfg/version"
says 'Paste the link in Cipi for desktop' bash "${TMP}/cipi-help" help link && pass "cipi help link" || fail "help"
grep -q 'credentials link completion help' "${ROOT}/lib/completion.sh" && pass "completion" || fail "completion"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
