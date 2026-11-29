#!/bin/bash
# 5.22.1: `cipi nginx http2|http3 on|off` from the panel ended with
#   /opt/cipi/lib/nginx.sh: line 995: /etc/nginx/conf.d/cipi-http2.conf.tmp: Read-only file system
#   Could not write /etc/nginx/conf.d/cipi-http2.conf
# The panel runs `sudo cipi …` from php-fpm; where that unit has /etc
# read-only (ProtectSystem= / ReadOnlyPaths=: a private mount namespace), or
# where the kernel remounted / read-only, every other command of Cipi tries a
# remount first (vault_write, basicauth, smtp, php switch, api ip-whitelist).
# These four did not.
#  - a real read-only bind mount in a mount namespace of its own (unshare -m:
#    what systemd's ProtectSystem makes), over the fake /etc/nginx: on and off
#    of both go through, the remount done by Cipi;
#  - a remount that cannot happen: one error that says which directory, the
#    mount, the remount's own words and the cause (a namespace with its unit,
#    or the disk), nothing changed, and no bash line number;
#  - the same on a server where nothing is read-only: as in 5.22.0.
# nginx, systemctl, ss and ufw are stubs, as in tests/verify-5.22.0.sh.
# Run from repo root, as root for the mount checks: bash tests/verify-5.22.1.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.22.1 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.22.1 "$v" | sort -V | head -1)" == 5.22.1 ]] && pass "version.md >= 5.22.1" || fail "version.md"
grep -q '^## \[5.22.1\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.22.1" || fail "CHANGELOG"
bash -n "${LIB}/nginx.sh" && pass "nginx.sh parses" || fail "nginx.sh parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }

# ── the code ─────────────────────────────────────────────────
fn() { sed -n "/^$1() {/,/^}/p" "${LIB}/nginx.sh"; }
for f in _nginx_http2_on _nginx_http2_off _nginx_http3_on _nginx_http3_off; do
    fn "$f" | grep -q '_nginx_proto_writable ' || fail "${f} does not check where it writes"
done && pass "http2 / http3, on and off: each checks where it writes before it writes"
fn _nginx_http3_on | grep -q '_nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP3_CONF")" "$CIPI_NGINX_SITES"' \
    && fn _nginx_http3_off | grep -q '_nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP3_CONF")" "$CIPI_NGINX_SITES"' \
    && pass "…HTTP/3 both conf.d and the vhosts' directory" || fail "http3: which directories"
[[ "$(fn _nginx_http2_on | grep -n '_nginx_proto_writable' | cut -d: -f1)" -lt "$(fn _nginx_http2_on | grep -n '_nginx_http2_write ||' | cut -d: -f1)" ]] \
    && pass "…and before the first file is written" || fail "http2 on: order"
fn _nginx_proto_writable | grep -q '_cipi_remount_rw "$d"' && pass "the remount is the one vault_write uses (_cipi_remount_rw)" || fail "remount helper"

# ── stubs ────────────────────────────────────────────────────
B="${TMP}/bin"; U="${TMP}/ufw"; N="${TMP}/nginx"; CFG="${TMP}/cfg"
mkdir -p "$B" "$U" "${N}/conf.d" "${N}/sites-available" "${N}/snippets" "$CFG" "${TMP}/log"
cat > "${B}/nginx" <<'STUB'
#!/bin/bash
N="$FAKE_NGINX"
case "$1" in
    -v) echo "nginx version: nginx/$(cat "$N/../version")" >&2 ;;
    -V) echo "nginx version: nginx/$(cat "$N/../version")" >&2; echo "configure arguments: --with-http_ssl_module --with-http_v2_module --with-http_v3_module" >&2 ;;
    -t) echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2 ;;
    -T) for f in "$N"/conf.d/*.conf "$N"/sites-available/*; do [ -f "$f" ] || continue; echo "# configuration file $f:"; cat "$f"; done ;;
esac
exit 0
STUB
cat > "${B}/systemctl" <<'STUB'
#!/bin/bash
N="$FAKE_NGINX"; echo "$*" >> "$N/../systemctl.log"
case "$*" in
    "reload nginx") if [ -f "$N/conf.d/cipi-http3.conf" ]; then : > "$N/../listening"; else rm -f "$N/../listening"; fi; exit 0 ;;
    *is-active*) exit 3 ;;
    *) exit 0 ;;
esac
STUB
cat > "${B}/ss" <<'STUB'
#!/bin/bash
[ -f "$FAKE_NGINX/../listening" ] && echo 'UNCONN 0 0 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=10,fd=6))'
exit 0
STUB
# ufw: "Status: active" and nothing kept — the firewall's side is 5.22.0's test.
printf '#!/bin/bash\necho "$*" >> "%s"\n[[ "$1" == status ]] && echo "Status: active"\nexit 0\n' "${U}/calls.log" > "${B}/ufw"
printf '#!/bin/bash\nexit 0\n' > "${B}/fail2ban-client"
chmod +x "${B}/"*

H2="${N}/conf.d/cipi-http2.conf"; H3="${N}/conf.d/cipi-http3.conf"; S="${N}/sites-available"
# /proc as these checks need it: the namespace of "this process" and of init.
P="${TMP}/proc"; mkdir -p "${P}/self/ns" "${P}/1/ns"
ns() { ln -sfn "mnt:[$1]" "${P}/self/ns/mnt"; ln -sfn "mnt:[$2]" "${P}/1/ns/mnt"; }
printf '0::/system.slice/php8.3-fpm.service\n' > "${P}/self/cgroup"
ns 4026531832 4026531832
export FAKE_NGINX="$N" FIREWALL_UFW_DIR="$U" CIPI_LIB="$LIB" CIPI_CONFIG="$CFG" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_SSL_SNIPPET="${N}/snippets/cipi-ssl.conf" CIPI_NGINX_HTTP2_CONF="$H2" CIPI_NGINX_HTTP3_CONF="$H3" CIPI_NGINX_SITES="$S"
export _NGINX_QUIC_WAIT=1 _NGINX_PROC="$P"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\nsource "$CIPI_LIB/nginx.sh"\nsource "$CIPI_LIB/firewall.sh"\n')
L()  { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }
ng() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nnginx_command "$@"' ng "$@" 2>&1; }
L 'nginx_security_floor' > "${TMP}/version"
echo '{"shop":{"domain":"shop.test"}}' > "${CFG}/apps.json"
cat > "${S}/shop" <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name shop.test;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name shop.test;
    ssl_certificate /c/fullchain.pem;
    ssl_certificate_key /c/privkey.pem;
    include CIPI_SNIPPET;
    root /home/shop/current/public;
}
EOF
sed -i "s#CIPI_SNIPPET#${CIPI_NGINX_SSL_SNIPPET}#" "${S}/shop"
cp "${S}/shop" "${TMP}/shop.orig"
snapshot() { ( cd "$N" && find conf.d sites-available -type f | sort | xargs md5sum 2>/dev/null ); }
BEFORE=$(snapshot)

# ── nothing read-only: as before ─────────────────────────────
echo "--- a server where /etc/nginx is writable"
o=$(ng http2 on); [[ $? -eq 0 && "$o" == *"HTTP/2 is on"* && -f "$H2" ]] && pass "http2 on" || fail "http2 on: ${o}"
o=$(ng http3 on); [[ $? -eq 0 && "$o" == *"HTTP/3 is on"* && -f "$H3" ]] && grep -q '^    listen 443 quic;$' "${S}/shop" && pass "http3 on: the socket's file and the vhost" || fail "http3 on: ${o}"
o=$(ng http3 off); [[ $? -eq 0 && ! -e "$H3" ]] && cmp -s "${S}/shop" "${TMP}/shop.orig" && pass "http3 off: the vhost byte for byte" || fail "http3 off: ${o}"
o=$(ng http2 off); [[ $? -eq 0 && ! -e "$H2" ]] && pass "http2 off" || fail "http2 off: ${o}"
[[ "$(snapshot)" == "$BEFORE" ]] && pass "…/etc/nginx as it started" || fail "leftovers: $(snapshot)"

# ── read-only, the way systemd's ProtectSystem makes it ──────
# A bind mount of the fake /etc/nginx, read-only, in a mount namespace of its
# own: writes fail with EROFS, as the panel's did.
if [[ $EUID -ne 0 ]] || ! command -v unshare >/dev/null 2>&1 || ! unshare -m true 2>/dev/null; then
    pass "(not root, or no unshare -m here: the read-only mount checks are not run)"
else
    echo "--- /etc/nginx read-only in a mount namespace of its own"
    RO() {   # <command…> — in a namespace where $N is a read-only bind mount
        # shellcheck disable=SC2016
        unshare -m bash -c '
            mount --make-rprivate / 2>/dev/null || true
            mount --bind "$FAKE_NGINX" "$FAKE_NGINX" && mount -o remount,bind,ro "$FAKE_NGINX" || { echo "SETUP FAILED"; exit 99; }
            touch "$FAKE_NGINX/conf.d/.probe" 2>/dev/null && { echo "SETUP NOT READ-ONLY"; exit 99; }
            '"$(declare -f ng)"'
            '"$(printf 'B=%q; RUNC=%q\n' "$B" "$RUNC")"'
            ng "$@"' RO "$@"
    }
    o=$(RO http2 on); rc=$?
    [[ $rc -ne 99 ]] || fail "the read-only mount could not be set up: ${o}"
    [[ $rc -eq 0 && "$o" == *"HTTP/2 is on"* && "$o" != *"Read-only file system"* ]] && grep -qx 'http2 on;' "$H2" \
        && pass "http2 on over a read-only /etc/nginx: Cipi remounts it and writes the file (the panel's case)" || fail "http2 on, read-only (rc ${rc}): ${o}"
    o=$(RO http3 on); rc=$?
    [[ $rc -eq 0 && "$o" == *"HTTP/3 is on"* && -f "$H3" ]] && grep -q '^    listen 443 quic;$' "${S}/shop" \
        && pass "http3 on over a read-only /etc/nginx: the socket's file and the vhost written" || fail "http3 on, read-only (rc ${rc}): ${o}"
    o=$(RO http3 off); rc=$?
    [[ $rc -eq 0 && ! -e "$H3" ]] && cmp -s "${S}/shop" "${TMP}/shop.orig" && pass "http3 off over a read-only /etc/nginx: the file gone, the vhost byte for byte" || fail "http3 off, read-only (rc ${rc}): ${o}"
    o=$(RO http2 off); rc=$?
    [[ $rc -eq 0 && ! -e "$H2" ]] && pass "http2 off over a read-only /etc/nginx: the file gone" || fail "http2 off, read-only (rc ${rc}): ${o}"
    [[ "$(snapshot)" == "$BEFORE" ]] && pass "…/etc/nginx as it started" || fail "leftovers: $(snapshot)"

    # A remount that cannot happen (no CAP_SYS_ADMIN, a mount locked): mount refuses.
    echo "--- the remount refused"
    printf '#!/bin/bash\n[[ "$*" == *remount,rw* ]] && { echo "mount: %s: permission denied." >&2; exit 32; }\nexec /bin/mount "$@"\n' "$N" > "${B}/mount"
    chmod +x "${B}/mount"
    ns 4026532264 4026531832
    reload_before=$(grep -c '^reload nginx$' "${TMP}/systemctl.log" 2>/dev/null || true)
    o=$(RO http2 on); rc=$?
    [[ $rc -ne 0 && $rc -ne 99 && ! -e "$H2" ]] && pass "http2 on, remount refused: exit non-zero, no file" || fail "http2 on, remount refused (rc ${rc}): ${o}"
    [[ "$o" == *"Cannot write in ${N}/conf.d: it is read-only — nothing changed"* ]] && pass "…says which directory, and that nothing changed" || fail "message: ${o}"
    [[ "$o" == *"Remount read-write failed: mount: ${N}: permission denied."* ]] && pass "…the remount's own words" || fail "remount words: ${o}"
    [[ "$o" == *"Mount: "*"${N}"*"ro"* ]] && pass "…the mount, read-only" || fail "mount line: ${o}"
    [[ "$o" == *"mount namespace of its own (started by php8.3-fpm.service)"* && "$o" == *"systemctl show php8.3-fpm.service -p ProtectSystem -p ReadOnlyPaths"* ]] \
        && pass "…in a namespace of its own: the unit named, with the command that shows its sandbox" || fail "namespace hint: ${o}"
    [[ "$o" != *"line "[0-9]* && "$o" != *"Read-only file system"* && "$o" != *"Could not write"* ]] && pass "…and not bash's line number" || fail "raw error leaked: ${o}"
    [[ "$(grep -c '^reload nginx$' "${TMP}/systemctl.log" 2>/dev/null || true)" == "$reload_before" ]] && pass "…nginx not reloaded" || fail "reloaded"
    ns 4026531832 4026531832
    o=$(RO http3 on); rc=$?
    [[ $rc -ne 0 && $rc -ne 99 && ! -e "$H3" && "$o" == *"Cannot write in ${N}/conf.d"* && "$o" == *"after a disk error"* && "$o" == *"mount -o remount,rw /"* ]] \
        && cmp -s "${S}/shop" "${TMP}/shop.orig" && pass "http3 on, the same namespace as init: the disk is named, nothing written" || fail "http3 on, disk (rc ${rc}): ${o}"
    [[ "$(snapshot)" == "$BEFORE" ]] && pass "…/etc/nginx as it started" || fail "leftovers: $(snapshot)"

    # Only the vhosts' directory read-only: HTTP/3 stops before its first file.
    # shellcheck disable=SC2016
    o=$(unshare -m bash -c '
        mount --make-rprivate / 2>/dev/null || true
        mount --bind "$CIPI_NGINX_SITES" "$CIPI_NGINX_SITES" && mount -o remount,bind,ro "$CIPI_NGINX_SITES" || exit 99
        '"$(declare -f ng)"'
        '"$(printf 'B=%q; RUNC=%q\n' "$B" "$RUNC")"'
        ng http3 on' 2>&1); rc=$?
    [[ $rc -ne 0 && $rc -ne 99 && ! -e "$H3" && "$o" == *"Cannot write in ${S}: it is read-only"* ]] \
        && pass "http3 on, only the vhosts read-only: refused before conf.d is written" || fail "http3 on, sites ro (rc ${rc}): ${o}"
    rm -f "${B}/mount"
fi

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
