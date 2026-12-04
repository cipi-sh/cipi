#!/bin/bash
#############################################
# Cipi 5.25.0 — basic auth in front of the panel (issue #597)
#
#  cipi gui basicauth enable|status|disable, on a vhost the way certbot leaves
#  it (the HTTPS server block and a redirect block): the directives go into
#  the block that has the panel's root, between two markers, once however many
#  users are added; the ACME path stays open; nginx refusing it puts the vhost,
#  the flag and the credentials back as they were; the vhost written again
#  (cipi gui move) keeps it; disable leaves the vhost as it was before.
# nginx is a stub. Nothing under /etc or /home is touched. Run from repo root:
#   bash tests/verify-5.25.0-gui-basicauth.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.25.0 regression checks: basic auth in front of the panel ==="

for f in gui.sh app.sh completion.sh notifications.sh common.sh; do
    bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
command -v jq >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1 || { echo "  (jq and openssl are needed)"; exit 1; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
export T="$TMP"
LIB="${TMP}/lib"; cp -r "${ROOT}/lib" "$LIB"
SITES="${TMP}/sites"; mkdir -p "$SITES" "${TMP}/enabled" "${TMP}/cfg" "${TMP}/log" "${TMP}/bin" "${TMP}/ba"
sed -i "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g" "$LIB/gui.sh" "$LIB/common.sh"
B="${TMP}/bin"
printf '#!/bin/bash\necho "nginx $*" >> "$T/calls"\n[[ -f "$T/nginx-refuses" ]] && { echo "nginx: [emerg] unknown directive" >&2; exit 1; }\nexit 0\n' > "$B/nginx"
printf '#!/bin/bash\necho "systemctl $*" >> "$T/calls"\nexit 0\n' > "$B/systemctl"
chmod +x "$B/"*
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" CIPI_GUI_ROOT="${TMP}/gui" CIPI_GUI_CONFIG="${TMP}/cfg/gui.json" BASICAUTH_DIR="${TMP}/ba"
mkdir -p "$CIPI_GUI_ROOT/public"
echo '{"domain":"panel.example.com"}' > "$CIPI_GUI_CONFIG"
VH="${SITES}/cipi-gui"
export CIPI_GUI_VHOST="$VH"

RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
log_action() { echo "$*" >> "$T/actions"; }
cipi_notify() { echo "NOTIFY $1 | ${3:-}" >> "$T/notified"; }
vault_read() { cat "$CIPI_CONFIG/$1" 2>/dev/null || echo "{}"; }
vault_write() { local t; t=$(mktemp "$CIPI_CONFIG/.w.XXXXXX"); cat > "$t" && mv -f "$t" "$CIPI_CONFIG/$1"; }
reload_nginx() { nginx -t >/dev/null 2>&1 && systemctl reload nginx; }
source "$CIPI_LIB/gui.sh"
EOF
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1; }

# A panel vhost the way certbot leaves one: HTTPS in the block with the root, a redirect after it.
cat > "$VH" <<EOF
server {
    server_name panel.example.com;
    root ${CIPI_GUI_ROOT}/public;
    index index.php;
    client_max_body_size 64M;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \\.php\$ {
        try_files \$uri =404;
        fastcgi_pass unix:/run/php/cipi-gui.sock;
    }

    listen [::]:443 ssl ipv6only=on; # managed by Certbot
    listen 443 ssl; # managed by Certbot
    ssl_certificate /etc/letsencrypt/live/panel.example.com/fullchain.pem; # managed by Certbot
}
server {
    if (\$host = panel.example.com) {
        return 301 https://\$host\$request_uri;
    } # managed by Certbot
    listen 80;
    server_name panel.example.com;
    return 404; # managed by Certbot
}
EOF
cp "$VH" "${TMP}/vhost.orig"
mark() { grep -c "# cipi-gui-basicauth begin" "$VH"; }

echo "--- not on"
o=$(G '_gui_basicauth_on && echo ON || echo OFF'); [[ "$o" == OFF ]] && pass "no file, no flag: off" || fail "off: ${o}"
o=$(G 'gui_basicauth_status'); [[ "$o" == *"off"* ]] && pass "status: off" || fail "status off: ${o}"
echo '{"domain":"panel.example.com","basic_auth":true}' > "$CIPI_GUI_CONFIG"
o=$(G '_gui_basicauth_on && echo ON || echo OFF'); [[ "$o" == OFF ]] && pass "a flag without credentials is not on — nobody could be let in" || fail "flag only: ${o}"
echo '{"domain":"panel.example.com"}' > "$CIPI_GUI_CONFIG"

echo "--- enable"
o=$(G 'gui_basicauth_enable --user=ops --password=Sup3rS3cret'); rc=$?
F="${TMP}/ba/gui.htpasswd"
[[ $rc -eq 0 && -s "$F" && "$(cut -d: -f1 "$F")" == ops ]] && grep -q '^ops:\$apr1\$' "$F" && pass "a user in gui.htpasswd, the password hashed (apr1)" || fail "enable: rc=${rc} ${o}"
[[ "$(stat -c %a "$F")" == 640 ]] && pass "…readable by nginx's group, not by the world" || fail "file mode $(stat -c %a "$F")"
[[ "$(jq -r '.basic_auth' "$CIPI_GUI_CONFIG")" == true && "$(jq -r '.domain' "$CIPI_GUI_CONFIG")" == panel.example.com ]] && pass "the flag is in gui.json, the domain kept" || fail "flag: $(cat "$CIPI_GUI_CONFIG")"
[[ "$(mark)" == 1 ]] && pass "the vhost has the block once" || fail "marks: $(mark)"
blk=$(sed -n '/# cipi-gui-basicauth begin/,/# cipi-gui-basicauth end/p' "$VH")
[[ "$blk" == *'auth_basic "Restricted";'* && "$blk" == *"auth_basic_user_file ${F};"* ]] && pass "auth_basic and the file" || fail "block: ${blk}"
[[ "$blk" == *'location ^~ /.well-known/acme-challenge/'*'auth_basic off;'* ]] && pass "the ACME path is open: the certificate renews" || fail "acme: ${blk}"
first=$(grep -n "# cipi-gui-basicauth begin" "$VH" | cut -d: -f1); root=$(grep -n "root ${CIPI_GUI_ROOT}/public;" "$VH" | cut -d: -f1); redir=$(grep -n "return 404" "$VH" | cut -d: -f1)
[[ $first -eq $((root + 1)) && $first -lt $redir ]] && pass "it sits right after the panel's root, in the HTTPS block — not in the redirect" || fail "position: begin=${first} root=${root} redirect=${redir}"
grep -q "ssl_certificate /etc/letsencrypt" "$VH" && grep -q "managed by Certbot" "$VH" && pass "what certbot wrote is untouched" || fail "certbot lines lost"
[[ "$o" == *"Basic auth"*"on"* && "$o" != *"Sup3rS3cret"* ]] && pass "a password given is not printed back" || fail "output: ${o}"
grep -q "gui_basicauth" "$T/notified" && grep -q "GUI BASICAUTH ENABLED" "$T/actions" && pass "logged and notified" || fail "no log/notify"
o=$(G 'gui_basicauth_status'); [[ "$o" == *"on"*"ops"* ]] && pass "status: on, with who" || fail "status on: ${o}"

echo "--- a second user"
o=$(G 'gui_basicauth_enable --user=dev'); rc=$?
[[ $rc -eq 0 && "$(cut -d: -f1 "$F" | sort | paste -sd,)" == dev,ops && "$o" == *"Password"*"SAVE THIS PASSWORD"* ]] && pass "another user next to the first; one with no password gets one, shown once" || fail "second: rc=${rc} ${o}"
[[ "$(mark)" == 1 ]] && pass "the block is still there once" || fail "marks after second: $(mark)"
o=$(G 'gui_basicauth_enable --user="bad user" --password=x'); [[ $? -ne 0 && "$o" == *"Invalid username"* ]] && pass "a name with a space: refused" || fail "bad user: ${o}"

echo "--- the vhost written again keeps it"
o=$(G '_gui_create_nginx_vhost panel.example.com; true')
[[ "$(grep -c "# cipi-gui-basicauth begin" "$VH")" == 1 && "$(grep -c 'auth_basic "Restricted"' "$VH")" == 1 ]] && pass "cipi gui move: the new vhost has it" || fail "recreate: $(grep -c basicauth "$VH") ${o}"
cp "${TMP}/vhost.orig" "$VH"

echo "--- nginx refuses"
rm -rf "${TMP}/ba"/* ; echo '{"domain":"panel.example.com"}' > "$CIPI_GUI_CONFIG"
touch "$T/nginx-refuses"
o=$(G 'gui_basicauth_enable --user=ops --password=Sup3rS3cret'); rc=$?
[[ $rc -ne 0 && "$o" == *"Nginx rejected the new vhost"* ]] && pass "refused: said, and a failure" || fail "refuse: rc=${rc} ${o}"
cmp -s "$VH" "${TMP}/vhost.orig" && pass "the vhost is as it was" || fail "vhost changed"
[[ ! -e "$F" && "$(jq -r '.basic_auth // false' "$CIPI_GUI_CONFIG")" == false ]] && pass "no credentials left, no flag: the panel is not locked" || fail "leftovers: $(ls "${TMP}/ba") $(cat "$CIPI_GUI_CONFIG")"
rm -f "$T/nginx-refuses"

echo "--- disable"
G 'gui_basicauth_enable --user=ops --password=Sup3rS3cret' >/dev/null
o=$(G 'gui_basicauth_disable'); rc=$?
[[ $rc -eq 0 && ! -e "$F" && "$(jq -r '.basic_auth' "$CIPI_GUI_CONFIG")" == false ]] && pass "the file gone, the flag off" || fail "disable: rc=${rc} ${o}"
cmp -s "$VH" "${TMP}/vhost.orig" && pass "the vhost is exactly what it was before" || { fail "vhost differs"; diff "$VH" "${TMP}/vhost.orig" | head -8; }
o=$(G 'gui_basicauth_disable'); [[ "$o" == *"not on"* ]] && pass "again: nothing to do, said" || fail "disable twice: ${o}"
touch "$T/nginx-refuses"
G 'gui_basicauth_enable --user=x --password=y' >/dev/null 2>&1; rm -f "$T/nginx-refuses"
G 'gui_basicauth_enable --user=ops --password=Sup3rS3cret' >/dev/null
touch "$T/nginx-refuses"; o=$(G 'gui_basicauth_disable'); rc=$?; rm -f "$T/nginx-refuses"
[[ $rc -ne 0 && "$(mark)" == 1 && -s "$F" ]] && pass "nginx refusing the vhost without it: nothing changed, still on" || fail "disable refused: rc=${rc} marks=$(mark)"

echo "--- the vhost of a fresh install, and a vhost with none to put it in"
cp "${TMP}/vhost.orig" "$VH"; rm -f "$F"; echo '{"domain":"panel.example.com"}' > "$CIPI_GUI_CONFIG"
o=$(G '_gui_create_nginx_vhost panel.example.com; true'); [[ "$(grep -c auth_basic "$VH")" == 0 ]] && pass "off: the vhost Cipi writes has no auth_basic, as before" || fail "fresh vhost: $(grep -c auth_basic "$VH")"
echo 'server { server_name x; }' > "$VH"
o=$(G 'gui_basicauth_enable --user=ops --password=Sup3rS3cret'); rc=$?
[[ $rc -ne 0 && "$o" == *"No place for it"* ]] && [[ ! -e "$F" ]] && pass "a vhost without the panel's root: said, nothing left behind" || fail "no root: rc=${rc} ${o}"

echo "--- wiring"
grep -q 'basicauth) gui_basicauth_command "\$@" ;;' "${ROOT}/lib/gui.sh" && pass "cipi gui basicauth is dispatched" || fail "dispatch"
grep -q 'sso basicauth remove' "${ROOT}/lib/completion.sh" && grep -q 'basicauth) sub="enable status disable"' "${ROOT}/lib/completion.sh" && pass "completion" || fail "completion"
grep -q '^gui_basicauth|' "${ROOT}/lib/notifications.sh" && pass "the notification event exists" || fail "event"
grep -q 'cipi gui basicauth enable' "${ROOT}/cipi" && pass "help" || fail "help"
grep -q '"\$(_gui_basicauth_file)"' "${ROOT}/lib/gui.sh" && pass "cipi gui remove takes the credentials with it" || fail "remove"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
exit $((FAIL > 0))
