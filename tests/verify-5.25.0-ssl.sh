#!/bin/bash
#############################################
# Cipi 5.25.0 — a certificate of the operator's own
#
#  - what is read (files, or one PEM text on standard input), and what is
#    checked before anything is written: with certificates made here by
#    openssl — a CA, an intermediate, leaves that are valid, expired, not yet
#    valid, for another name, without names — and keys that match, do not,
#    or have a passphrase;
#  - cipi ssl custom <app>: the vhost Cipi writes turned to HTTPS with it (the
#    real nginx_vhost_apply_tls), before any other certificate of the app;
#    one nginx refuses taken out again; --remove; Let's Encrypt kept away
#    from it until --replace-custom;
#  - the two panels: cipi api ssl / cipi gui ssl with --cert= --key=, back to
#    Let's Encrypt, a move to another domain;
#  - what the panel may do (standard input only), and that a private key is
#    never left in a temporary directory, nor printed.
# nginx, certbot and systemctl are stubs; openssl and jq are this machine's.
# Nothing under /etc or /home is touched. Run from repo root:
#   bash tests/verify-5.25.0-ssl.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.25.0 regression checks: certificates of your own ==="

for f in custom-cert.sh ssl.sh api.sh gui.sh common.sh app.sh monitor.sh compliance.sh zt.sh sync.sh; do
    bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"
done
command -v jq >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1 || { echo "  (jq and openssl are needed)"; exit 1; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
export T="$TMP"

# The libraries, with nginx's directory under the test's own.
LIB="${TMP}/lib"; cp -r "${ROOT}/lib" "$LIB"
SITES="${TMP}/sites"; mkdir -p "$SITES" "${TMP}/enabled" "${TMP}/cfg" "${TMP}/log" "${TMP}/le" "${TMP}/custom" "${TMP}/origin" "${TMP}/work" "${TMP}/bin"
sed -i "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g" "$LIB/ssl.sh" "$LIB/app.sh" "$LIB/custom-cert.sh" "$LIB/api.sh" "$LIB/gui.sh" "$LIB/common.sh"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export CIPI_LE_LIVE="${TMP}/le" CIPI_CUSTOM_CERT_DIR="${TMP}/custom" CIPI_ORIGIN_CERT_DIR="${TMP}/origin" CIPI_NGINX_SSL_SNIPPET="${TMP}/cipi-ssl.conf" CUSTOM_CERT_TMP="${TMP}/work"
export CIPI_API_ROOT="${TMP}/api" CIPI_GUI_ROOT="${TMP}/gui" CIPI_API_CONFIG="${TMP}/cfg/api.json" CIPI_GUI_CONFIG="${TMP}/cfg/gui.json"

B="${TMP}/bin"
# nginx -t fails while $T/nginx-refuses is there; certbot succeeds unless
# $T/certbot-fails is, and (as certbot does) leaves a lineage for --cert-name.
printf '#!/bin/bash\necho "nginx $*" >> "$T/calls"\n[[ -f "$T/nginx-refuses" ]] && { echo "nginx: [emerg] SSL_CTX_use_PrivateKey failed" >&2; exit 1; }\nexit 0\n' > "$B/nginx"
printf '#!/bin/bash\necho "systemctl $*" >> "$T/calls"\nexit 0\n' > "$B/systemctl"
cat > "$B/certbot" <<'STUB'
#!/bin/bash
echo "certbot $*" >> "$T/calls"
[[ -f "$T/certbot-fails" ]] && { echo "Challenge failed" >&2; exit 1; }
name=""; while [[ $# -gt 0 ]]; do [[ "$1" == --cert-name ]] && name="$2"; shift; done
if [[ -n "$name" && -f "$T/pki/le.pem" ]]; then mkdir -p "$T/le/$name"; cp "$T/pki/le.pem" "$T/le/$name/fullchain.pem"; cp "$T/pki/le.pem" "$T/le/$name/cert.pem"; cp "$T/pki/le.key" "$T/le/$name/privkey.pem"; fi
exit 0
STUB
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "$B/sudo"
chmod +x "$B/"*

# ══ certificates to try it with ══════════════════════════════
P="${TMP}/pki"; mkdir -p "$P/ca/newcerts" "$P/int/newcerts"
ossl() { openssl "$@" >/dev/null 2>&1; }
newkey() { ossl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -out "$1"; }
cacnf() {   # <dir>
    : > "$1/index.txt"; echo 1000 > "$1/serial"
    cat > "$1/ca.cnf" <<EOF
[ca]
default_ca = c
[c]
dir = $1
database = $1/index.txt
new_certs_dir = $1/newcerts
serial = $1/serial
default_md = sha256
policy = p
unique_subject = no
copy_extensions = copy
[p]
commonName = supplied
[v3_ca]
basicConstraints = critical,CA:true
keyUsage = critical,keyCertSign,cRLSign
EOF
}
cacnf "$P/ca"; cacnf "$P/int"
newkey "$P/ca/ca.key"; ossl req -x509 -new -key "$P/ca/ca.key" -subj "/CN=Test Root CA" -days 3650 -out "$P/ca/ca.pem" -addext "basicConstraints=critical,CA:true"
newkey "$P/int/ca.key"; ossl req -new -key "$P/int/ca.key" -subj "/CN=Test Intermediate CA" -out "$P/int/ca.csr"
ossl ca -batch -config "$P/ca/ca.cnf" -cert "$P/ca/ca.pem" -keyfile "$P/ca/ca.key" -extensions v3_ca -days 3000 -in "$P/int/ca.csr" -out "$P/int/ca.pem" -notext
# <name> <subjectAltName, or ""> [start] [end] — a leaf signed by the intermediate: $P/<name>.pem and .key
leaf() {
    local n="$1" san="$2" start="${3:-}" end="${4:-}"
    newkey "$P/$n.key"
    if [[ -n "$san" ]]; then ossl req -new -key "$P/$n.key" -subj "/CN=$n" -addext "subjectAltName=$san" -out "$P/$n.csr"
    else ossl req -new -key "$P/$n.key" -subj "/CN=$n" -out "$P/$n.csr"; fi
    if [[ -n "$start" ]]; then ossl ca -batch -config "$P/int/ca.cnf" -cert "$P/int/ca.pem" -keyfile "$P/int/ca.key" -startdate "$start" -enddate "$end" -in "$P/$n.csr" -out "$P/$n.pem" -notext
    else ossl ca -batch -config "$P/int/ca.cnf" -cert "$P/int/ca.pem" -keyfile "$P/int/ca.key" -days 400 -in "$P/$n.csr" -out "$P/$n.pem" -notext; fi
}
day() { date -u -d "$1" '+%Y%m%d%H%M%SZ'; }
leaf shop   "DNS:shop.example.com,DNS:www.shop.example.com"
leaf shop2  "DNS:shop.example.com,DNS:www.shop.example.com,DNS:shop.example.net"
leaf wild   "DNS:*.example.com,DNS:example.com"
leaf other  "DNS:other.example.org"
leaf nosan  ""
leaf old    "DNS:shop.example.com" "$(day '-400 days')" "$(day '-30 days')"
leaf future "DNS:shop.example.com" "$(day '+30 days')" "$(day '+400 days')"
leaf soon   "DNS:shop.example.com" "$(day '-300 days')" "$(day '+9 days')"
leaf le     "DNS:shop.example.com,DNS:www.shop.example.com"
leaf panel  "DNS:api.example.com,DNS:gui.example.com"
newkey "$P/self.key"; ossl req -x509 -new -key "$P/self.key" -subj "/CN=shop.example.com" -addext "subjectAltName=DNS:shop.example.com" -days 365 -out "$P/self.pem"
cat "$P/shop.pem" "$P/int/ca.pem" > "$P/shop-full.pem"
cat "$P/int/ca.pem" "$P/shop.pem" > "$P/shop-wrong-order.pem"
ossl pkey -in "$P/shop.key" -aes256 -passout pass:secret -out "$P/shop-enc.key"
ossl ec -in "$P/shop.key" -aes256 -passout pass:secret -out "$P/shop-enc-legacy.key"
ossl genrsa -traditional -out "$P/rsa.key" 2048 || ossl genrsa -out "$P/rsa.key" 2048
[[ -s "$P/shop.pem" && -s "$P/old.pem" && -s "$P/future.pem" && -s "$P/int/ca.pem" && -s "$P/shop-enc.key" ]] && pass "(test certificates made: a root, an intermediate, eleven leaves)" || { fail "openssl could not make the test certificates"; echo "=== ${PASS} passed, ${FAIL} failed ==="; exit 1; }

RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
ensure_apps_json_api_access() { :; }
log_action() { echo "$*" >> "$T/actions"; }
cipi_notify() { echo "NOTIFY $1 | $2 | ${3:-}" >> "$T/notified"; }
vault_read() { cat "$CIPI_CONFIG/$1" 2>/dev/null || echo "{}"; }
vault_write() { local t; t=$(mktemp "$CIPI_CONFIG/.w.XXXXXX"); cat > "$t" && mv -f "$t" "$CIPI_CONFIG/$1"; }
nginx_wildcard_guard_sync() { :; }
nginx_http3_enabled() { return 1; }
source "$CIPI_LIB/custom-cert.sh"
EOF
)
C() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" C "${@:2}" 2>&1; }

# ══ what is read ═════════════════════════════════════════════
echo "--- what is read: files, or one text on standard input"
W="${TMP}/w"; rd() { rm -rf "$W"; mkdir -p "$W"; C 'parse_args "${@:2}"; custom_cert_read_input "$1"' "$W" "$@"; }
o=$(rd --cert="$P/shop.pem" --key="$P/shop.key"); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$W/cert.pem" "$P/shop.pem" && cmp -s "$W/key.pem" "$P/shop.key" && [[ "$(stat -c %a "$W/key.pem")" == 600 ]] && pass "--cert and --key: the certificate and the key, the key readable by its owner alone" || fail "read files: rc=${rc} ${o}"
o=$(rd --cert="$P/shop.pem" --key="$P/shop.key" --chain="$P/int/ca.pem"); cmp -s "$W/cert.pem" "$P/shop-full.pem" && pass "--chain: the intermediates after the certificate, in one file — what nginx serves" || fail "read chain: ${o}"
{ echo "Bag Attributes"; echo "    friendlyName: shop"; echo "subject=CN = shop"; sed 's/$/\r/' "$P/shop.pem"; echo; echo "Key Attributes: <No Attributes>"; cat "$P/shop.key"; } > "$P/noisy.pem"
o=$(rd --cert="$P/noisy.pem" --key="$P/noisy.pem"); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$W/cert.pem" "$P/shop.pem" && cmp -s "$W/key.pem" "$P/shop.key" && pass "an export with text around the blocks and Windows line ends, one file for both: the blocks alone are kept, as they are" || fail "noisy: rc=${rc} ${o}"
o=$(cat "$P/shop.key" "$P/shop.pem" "$P/int/ca.pem" | rd --pem-stdin); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$W/cert.pem" "$P/shop-full.pem" && cmp -s "$W/key.pem" "$P/shop.key" && pass "--pem-stdin: one text with the key and the certificates in any order — certificates keep theirs" || fail "stdin: rc=${rc} ${o}"
o=$(rd --pem-stdin < /dev/null); rc=$?; [[ $rc -ne 0 && "$o" == *"--pem-stdin: nothing on standard input"* ]] && pass "…nothing on standard input: said" || fail "stdin empty: ${o}"
o=$(head -c 400000 /dev/zero | tr '\0' 'A' | rd --pem-stdin); rc=$?; [[ $rc -ne 0 && "$o" == *"more than 256 KB on standard input"* ]] && pass "…more than a certificate can be: refused, not read to the end" || fail "stdin big: ${o:0:200}"
o=$(cat "$P/shop.pem" | rd --pem-stdin --cert="$P/shop.pem"); rc=$?; [[ $rc -ne 0 && "$o" == *"not with --cert, --key or --chain"* ]] && pass "…--pem-stdin and --cert together: one or the other" || fail "stdin+cert: ${o}"
o=$(cat "$P/shop.pem" | rd --pem-stdin); rc=$?; [[ $rc -ne 0 && "$o" == *"No private key found"* ]] && pass "a certificate and no key: said" || fail "no key: ${o}"
o=$(rd --cert="$P/shop.key" --key="$P/shop.key"); rc=$?; [[ $rc -ne 0 && "$o" == *"No certificate found"*".der, .p12 or .pfx is converted with openssl first"* ]] && pass "a file with no certificate in it: said, with what to do with a .p12" || fail "no cert: ${o}"
o=$(rd --cert="$P/shop.pem"); rc=$?; [[ $rc -ne 0 && "$o" == *"--cert=<file> --key=<file> [--chain=<file>], or --pem-stdin"* ]] && pass "--cert without --key: the usage" || fail "cert only: ${o}"
o=$(rd --cert="$P/nowhere.pem" --key="$P/shop.key"); rc=$?; [[ $rc -ne 0 && "$o" == *"Not a readable file: ${P}/nowhere.pem"* ]] && pass "a file that is not there: named" || fail "missing file: ${o}"
head -c 300000 /dev/zero > "$P/big.pem"; o=$(rd --cert="$P/big.pem" --key="$P/shop.key"); rc=$?; [[ $rc -ne 0 && "$o" == *"is more than 256 KB"* ]] && pass "a file too large to be a certificate: refused" || fail "big file: ${o}"
o=$(SUDO_USER=www-data rd --cert=/etc/shadow --key=/etc/shadow); rc=$?
[[ $rc -ne 0 && "$o" == *"From the panel a certificate comes on standard input (--pem-stdin), never as a path of the server"* && ! -s "$W/cert.pem" ]] && pass "from the panel (sudo as www-data) a path is refused before it is opened: root does not read a file of the server for whoever asks" || fail "panel path: rc=${rc} ${o}"
o=$(cat "$P/shop.key" "$P/shop.pem" | SUDO_USER=www-data rd --pem-stdin); rc=$?; [[ $rc -eq 0 ]] && cmp -s "$W/cert.pem" "$P/shop.pem" && pass "…and standard input is taken" || fail "panel stdin: ${o}"

# ══ what is checked ══════════════════════════════════════════
echo "--- what is checked before anything is written"
ck() { C 'custom_cert_check "$@"; rc=$?; for n in ${CUSTOM_CERT_NOTES[@]+"${CUSTOM_CERT_NOTES[@]}"}; do echo "NOTE: $n"; done; exit $rc' "$@"; }
o=$(ck "$P/shop-full.pem" "$P/shop.key" shop.example.com www.shop.example.com); rc=$?
[[ $rc -eq 0 && -z "$o" ]] && pass "a certificate with its intermediate, its key, valid today and for the app's names: nothing to say" || fail "good: rc=${rc} ${o}"
o=$(ck "$P/shop.pem" "$P/other.key" shop.example.com); rc=$?
[[ $rc -ne 0 && "$o" == *"The certificate and the private key do not belong together"* ]] && pass "a key that is another certificate's: refused" || fail "mismatch: ${o}"
o=$(ck "$P/shop-wrong-order.pem" "$P/shop.key" shop.example.com); rc=$?
[[ $rc -ne 0 && "$o" == *"do not belong together"*"your own, before the CA's intermediates"* ]] && pass "the intermediate before the certificate: refused, with the order the file has to be in" || fail "wrong order: ${o}"
o=$(ck "$P/shop.pem" "$P/shop-enc.key" shop.example.com); rc=$?
[[ $rc -ne 0 && "$o" == *"protected by a passphrase: nginx starts without anyone to type it"*"openssl pkey -in key.pem -out key-plain.pem"* ]] && pass "a key with a passphrase: refused, with the command that takes it off" || fail "encrypted: ${o}"
if grep -q 'Proc-Type: 4,ENCRYPTED' "$P/shop-enc-legacy.key" 2>/dev/null; then
    o=$(ck "$P/shop.pem" "$P/shop-enc-legacy.key" shop.example.com); rc=$?
    [[ $rc -ne 0 && "$o" == *"protected by a passphrase"* ]] && pass "…in the older format too (Proc-Type: 4,ENCRYPTED)" || fail "encrypted legacy: ${o}"
else pass "(this openssl writes no legacy encrypted key: not tried)"; fi
o=$(ck "$P/old.pem" "$P/old.key" shop.example.com); rc=$?; [[ $rc -ne 0 && "$o" == *"The certificate expired on "* ]] && pass "an expired certificate: refused, with the day" || fail "expired: ${o}"
o=$(ck "$P/future.pem" "$P/future.key" shop.example.com); rc=$?; [[ $rc -ne 0 && "$o" == *"The certificate is not valid yet: it starts on "* ]] && pass "one that is not valid yet: refused" || fail "future: ${o}"
o=$(ck "$P/other.pem" "$P/other.key" shop.example.com); rc=$?
[[ $rc -ne 0 && "$o" == *"The certificate is not valid for shop.example.com"*"It is valid for: other.example.org"* ]] && pass "one for another name: refused, with the names it is for" || fail "other name: ${o}"
o=$(ck "$P/nosan.pem" "$P/nosan.key" shop.example.com); rc=$?; [[ $rc -ne 0 && "$o" == *"names no host (no subjectAltName)"* ]] && pass "one with no subjectAltName: refused — no client accepts it" || fail "no san: ${o}"
o=$(ck "$P/wild.pem" "$P/wild.key" shop.example.com); rc=$?; [[ $rc -eq 0 ]] && pass "a wildcard certificate covers a name one label under it" || fail "wildcard: ${o}"
o=$(ck "$P/wild.pem" "$P/wild.key" a.b.example.com); rc=$?; [[ $rc -ne 0 ]] && pass "…and not one two labels under" || fail "wildcard deep: ${o}"
o=$(ck "$P/wild.pem" "$P/wild.key" '*.example.com'); rc=$?; [[ $rc -eq 0 ]] && pass "…and a wildcard primary domain" || fail "wildcard primary: ${o}"
o=$(ck "$P/shop-full.pem" "$P/shop.key" shop.example.com www.shop.example.com shop.example.net api.shop.example.com); rc=$?
[[ $rc -eq 0 && "$o" == "NOTE: Not covered by this certificate: shop.example.net api.shop.example.com — a browser shows them as not secure" ]] && pass "aliases the certificate does not cover: installed, and told which" || fail "aliases: rc=${rc} ${o}"
o=$(ck "$P/shop.pem" "$P/shop.key" shop.example.com); rc=$?
[[ $rc -eq 0 && "$o" == *"NOTE: The file holds one certificate and it is not self-signed: without the CA's intermediates after it (--chain=<file>)"* ]] && pass "a certificate of a CA without its intermediates: installed, with the warning that some clients will not trust it" || fail "no chain: ${o}"
o=$(ck "$P/self.pem" "$P/self.key" shop.example.com); rc=$?; [[ $rc -eq 0 && -z "$o" ]] && pass "a self-signed certificate has no chain to miss: nothing said" || fail "self-signed: ${o}"
o=$(ck "$P/soon.pem" "$P/soon.key" shop.example.com); rc=$?
[[ $rc -eq 0 && "$o" == *"NOTE: It expires in "*" day(s), on "*"nothing renews a certificate of your own"* ]] && pass "one that expires within a month: installed, and said" || fail "soon: ${o}"
cat "$P/shop.key" "$P/other.key" > "$P/two.key"; o=$(ck "$P/shop.pem" "$P/two.key" shop.example.com); rc=$?; [[ $rc -ne 0 && "$o" == *"One private key is expected, and the file holds 2"* ]] && pass "two keys in the file: refused" || fail "two keys: ${o}"
echo "not a key" > "$P/junk.key"; printf -- '-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n' > "$P/bad.key"
o=$(ck "$P/shop.pem" "$P/bad.key" shop.example.com); rc=$?; [[ $rc -ne 0 && "$o" == *"The private key cannot be read"* ]] && pass "a damaged key: refused" || fail "bad key: ${o}"
if grep -q 'BEGIN RSA PRIVATE KEY' "$P/rsa.key"; then
    ossl req -x509 -new -key "$P/rsa.key" -subj "/CN=shop.example.com" -addext "subjectAltName=DNS:shop.example.com" -days 90 -out "$P/rsa.pem"
    o=$(ck "$P/rsa.pem" "$P/rsa.key" shop.example.com); rc=$?; [[ $rc -eq 0 ]] && pass "an RSA key in the older format (BEGIN RSA PRIVATE KEY) is a key" || fail "rsa traditional: ${o}"
else pass "(this openssl writes no traditional RSA key: not tried)"; fi

# ══ where it is kept ═════════════════════════════════════════
echo "--- where it is kept"
o=$(C 'custom_cert_store shop "$1" "$2" && custom_cert_commit shop' "$P/shop-full.pem" "$P/shop.key")
[[ "$(stat -c %a "${TMP}/custom/shop")" == 700 && "$(stat -c %a "${TMP}/custom/shop/key.pem")" == 600 && "$(stat -c %a "${TMP}/custom/shop/cert.pem")" == 644 ]] && cmp -s "${TMP}/custom/shop/cert.pem" "$P/shop-full.pem" \
    && pass "<dir>/<app>/cert.pem and key.pem: the directory and the key for root alone" || fail "store: ${o} $(ls -la "${TMP}/custom/shop")"
j=$(C 'custom_cert_info shop')
jq -e '.installed == true and .names == ["shop.example.com","www.shop.example.com"] and .self_signed == false and .chain_length == 2 and (.days_left | . > 390 and . <= 400) and (.issuer | test("Test Intermediate CA")) and (.fingerprint_sha256 | test("^[0-9A-F:]{95}$"))' <<< "$j" >/dev/null \
    && pass "what is installed, as JSON: names, issuer, the day it ends and the days left, the chain, the fingerprint" || fail "info: ${j}"
! grep -q 'PRIVATE KEY\|BEGIN CERT' <<< "$j" && pass "…and nothing of the key or of the certificate's body" || fail "info leaks"
C 'custom_cert_store shop "$1" "$2"; custom_cert_rollback shop && echo back' "$P/shop2.pem" "$P/shop2.key" | grep -qx back && cmp -s "${TMP}/custom/shop/cert.pem" "$P/shop-full.pem" && cmp -s "${TMP}/custom/shop/key.pem" "$P/shop.key" && ! ls "${TMP}/custom/shop" | grep -q prev \
    && pass "a new one that is taken back: the one before is in place again" || fail "rollback"
C 'custom_cert_remove shop' >/dev/null; [[ ! -e "${TMP}/custom/shop" ]] && pass "removed: the directory goes" || fail "remove"
C 'custom_cert_store fresh "$1" "$2"; custom_cert_rollback fresh || echo none' "$P/shop.pem" "$P/shop.key" | grep -qx none && [[ ! -e "${TMP}/custom/fresh" ]] && pass "a first one that is taken back: nothing is left" || fail "rollback first"
for bad in '' '../etc' 'a/b' '.'; do C 'custom_cert_remove "$1"' "$bad" >/dev/null && fail "custom_cert_remove took '${bad}'"; done; [[ -d "${TMP}/custom" ]] && pass "custom_cert_remove refuses a name that is not a directory of its own" || fail "remove guard"
[[ "$(C 'custom_cert_info nobody')" == '{"installed":false}' ]] && pass "nothing installed: {installed: false}" || fail "info none"

# ══ cipi ssl custom <app> ════════════════════════════════════
echo "--- cipi ssl custom <app>"
RUNA="${RUNC}"$'\n'"$(cat <<'EOF'
source "$CIPI_LIB/app.sh"
source "$CIPI_LIB/ssl.sh"
app_exists() { [[ -n "$(vault_read apps.json | jq -r --arg a "$1" '.[$a] // empty')" ]]; }
app_sed() { :; }
_reverb_sync_env() { echo "REVERB-SYNC $1" >> "$T/actions"; }
# The plain vhost as Cipi writes it — every server block opens with the two
# listen lines — then the real step that turns it to HTTPS.
_create_nginx_vhost() {
    local app="$1" names
    names=$(vault_read apps.json | jq -r --arg a "$app" '[.[$a].domain] + (.[$a].aliases // []) | join(" ")')
    printf 'server {\n    listen 80;\n    listen [::]:80;\n    server_name %s;\n    root /home/%s/current/public;\n    location / { try_files $uri /index.php; }\n}\n' "$names" "$app" > "$T/sites/$app"
    _nginx_vhost_tls "$app"
}
EOF
)"
A() { PATH="${B}:${PATH}" bash -c "${RUNA}"$'\n'"$1" A "${@:2}" 2>&1; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
reset() {
    rm -rf "${TMP}/custom" "${TMP}/le" "${TMP}/sites" "${TMP}/origin"; mkdir -p "${TMP}/custom" "${TMP}/le" "${TMP}/sites" "${TMP}/origin"
    rm -f "${TMP}/calls" "${TMP}/actions" "${TMP}/notified" "${TMP}/nginx-refuses" "${TMP}/certbot-fails"
    echo '{"shop":{"user":"shop","domain":"shop.example.com","aliases":["www.shop.example.com"],"php":"8.4"},"blog":{"user":"blog","domain":"blog.example.com","php":"8.4"}}' > "${TMP}/cfg/apps.json"
    A '_create_nginx_vhost shop; _create_nginx_vhost blog' >/dev/null
}
le_for() { mkdir -p "${TMP}/le/$1"; cp "$P/le.pem" "${TMP}/le/$1/fullchain.pem"; cp "$P/le.pem" "${TMP}/le/$1/cert.pem"; cp "$P/le.key" "${TMP}/le/$1/privkey.pem"; }
leftovers() { find "${TMP}/work" -mindepth 1 2>/dev/null | wc -l; }
reset
grep -q '^    listen 80;$' "$SITES/shop" && ! grep -q 'ssl_certificate' "$SITES/shop" && pass "(an app on HTTP, no certificate)" || fail "fixture vhost: $(cat "$SITES/shop")"

o=$(A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key"); rc=$?
[[ $rc -eq 0 && "$o" == *"Certificate of your own installed for shop.example.com"*"Names          shop.example.com www.shop.example.com"*"Issuer"*"Test Intermediate CA"*"Expires"*"Nothing renews it"* ]] \
    && pass "cipi ssl custom <app> --cert= --key=: installed, with its names, its issuer and the day it ends — and that nothing renews it" || fail "install: rc=${rc} ${o}"
grep -qx "    ssl_certificate ${TMP}/custom/shop/cert.pem;" "$SITES/shop" && grep -qx "    ssl_certificate_key ${TMP}/custom/shop/key.pem;" "$SITES/shop" && grep -qx '    listen 443 ssl;' "$SITES/shop" \
    && grep -q 'return 301 https://$host$request_uri;' "$SITES/shop" && grep -q 'acme-challenge' "$SITES/shop" && pass "…the vhost is the one Cipi writes for any certificate: :443 with it, :80 redirecting every name" || fail "vhost: $(cat "$SITES/shop")"
[[ "$(J '.shop | "\(.ssl_custom) \(.force_https)"')" == "true true" && "$(J '.blog | has("ssl_custom")')" == "false" ]] && pass "…the app is flagged for it (and no other app)" || fail "flags: $(J '.shop')"
grep -q '^nginx -t$' "${TMP}/calls" && grep -q '^systemctl reload nginx$' "${TMP}/calls" && ! grep -q certbot "${TMP}/calls" && pass "…nginx is asked, then reloaded; Let's Encrypt is not involved" || fail "calls: $(cat "${TMP}/calls")"
grep -q 'SSL INSTALLED: shop custom names=shop.example.com www.shop.example.com expires=' "${TMP}/actions" && grep -q 'NOTIFY Cipi SSL installed: shop.example.com (shop).*Certificate: your own (not Let.s Encrypt).*| ssl_install' "${TMP}/notified" \
    && pass "…logged, and notified as every installed certificate is" || fail "log/notify: $(cat "${TMP}/actions" "${TMP}/notified")"
! grep -q 'PRIVATE KEY' <<< "$o" && ! grep -rq 'PRIVATE KEY' "${TMP}/actions" "${TMP}/notified" && [[ "$(leftovers)" == 0 ]] && pass "…the key is in none of what was printed, logged or notified, and nothing is left in the work directory" || fail "leak: leftovers=$(leftovers)"
[[ "$(A 'app_tls_files shop')" == "${TMP}/custom/shop/cert.pem"$'\t'"${TMP}/custom/shop/key.pem" ]] && A 'app_has_tls shop' && ! A 'app_has_tls blog' && pass "app_tls_files: the app is served with it" || fail "tls files: $(A 'app_tls_files shop')"
o=$(A 'ssl_command custom shop'); [[ "$o" == *"Certificate of your own — shop"*"Names          shop.example.com www.shop.example.com"* ]] && pass "cipi ssl custom <app>: what is installed" || fail "show: ${o}"
j=$(A 'ssl_command custom shop --json'); jq -e '.app == "shop" and .active == true and .installed == true and .chain_length == 2' <<< "$j" >/dev/null && pass "…--json" || fail "show json: ${j}"
j=$(A 'ssl_command custom blog --json'); jq -e '. == {"app":"blog","active":false,"installed":false}' <<< "$j" >/dev/null && pass "…an app without one" || fail "show none: ${j}"
o=$(A '_ssl_status_apps; _ssl_status_custom')
[[ "$o" == *"blog"*"HTTP only"*"shop"*"Your own certificate, until "*"(cipi ssl custom shop)"*"✓"*"Certificates of your own"*"not renewed automatically"*"shop.example.com www.shop.example.com"* ]] && pass "cipi ssl status: the app served with its own certificate, and the list of those nothing renews" || fail "status: ${o}"

# Before any other certificate.
le_for shop.example.com; A '_create_nginx_vhost shop' >/dev/null
grep -q "ssl_certificate ${TMP}/custom/shop/cert.pem;" "$SITES/shop" && pass "an app that also has a Let's Encrypt certificate is served with its own: it comes first" || fail "priority: $(grep ssl_certificate "$SITES/shop")"
o=$(A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop2.pem" "$P/shop2.key")
[[ "$o" == *"The Let's Encrypt certificate of shop.example.com is still on the server and keeps renewing: it is what --remove goes back to."* ]] && cmp -s "${TMP}/custom/shop/cert.pem" "$P/shop2.pem" && ! ls "${TMP}/custom/shop" | grep -q prev \
    && pass "a new one over the old: replaced; the Let's Encrypt lineage is left alone, and said to be what --remove goes back to" || fail "replace: ${o}"

# nginx refuses it.
touch "${TMP}/nginx-refuses"
o=$(A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key"); rc=$?
rm -f "${TMP}/nginx-refuses"
[[ $rc -ne 0 && "$o" == *"nginx refused the certificate — the previous one of your own is back"* ]] && cmp -s "${TMP}/custom/shop/cert.pem" "$P/shop2.pem" && cmp -s "${TMP}/custom/shop/key.pem" "$P/shop2.key" && [[ "$(J '.shop.ssl_custom')" == "true" && "$(leftovers)" == 0 ]] \
    && pass "a certificate nginx refuses: taken out, the previous one of your own back in its place — files and vhost" || fail "refused over custom: rc=${rc} ${o}"
reset; touch "${TMP}/nginx-refuses"
o=$(A 'ssl_command custom blog --cert="$1" --key="$2"' "$P/self.pem" "$P/self.key"); rc=$?
rm -f "${TMP}/nginx-refuses"; A '_create_nginx_vhost blog' >/dev/null
[[ $rc -ne 0 && "$o" == *"The certificate is not valid for blog.example.com"* && ! -e "${TMP}/custom/blog" && "$(J '.blog | has("ssl_custom")')" == "false" ]] && pass "a certificate for another app's domain: refused by the check, nothing written" || fail "wrong app: rc=${rc} ${o}"
touch "${TMP}/nginx-refuses"
o=$(A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key"); rc=$?
rm -f "${TMP}/nginx-refuses"
[[ $rc -ne 0 && "$o" == *"nginx refused the certificate — it was not installed"* && ! -e "${TMP}/custom/shop" && "$(J '.shop | has("ssl_custom")')" == "false" && "$(leftovers)" == 0 ]] && ! grep -q ssl_certificate "$SITES/shop" \
    && pass "…refused on an app that had none: no flag, no files, the vhost on HTTP as it was" || fail "refused first: rc=${rc} ${o} $(ls "${TMP}/custom")"

# The checks stop it before anything changes.
reset; before=$(cat "$SITES/shop")
for case in "old.pem old.key" "shop.pem other.key" "other.pem other.key" "shop.pem shop-enc.key"; do
    read -r c k <<< "$case"
    o=$(A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/$c" "$P/$k"); rc=$?
    [[ $rc -ne 0 && ! -e "${TMP}/custom/shop" && "$(cat "$SITES/shop")" == "$before" && "$(J '.shop | has("ssl_custom")')" == "false" && "$(leftovers)" == 0 ]] || fail "check did not stop ${c}/${k}: rc=${rc} ${o}"
done
! [[ -f "${TMP}/calls" ]] && pass "an expired certificate, a key that is not its own, another name, a passphrase: stopped by the check — nginx not asked, nothing written, nothing left behind" || fail "nginx was asked: $(cat "${TMP}/calls")"

# force_https off stays off; a tunnel app keeps :80.
jq '.shop.force_https = "false"' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.n" && mv "${TMP}/cfg/a.n" "${TMP}/cfg/apps.json"
A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null
[[ "$(J '.shop.force_https')" == "false" ]] && grep -qx '    listen 80;' "$SITES/shop" && grep -qx '    listen 443 ssl;' "$SITES/shop" && ! grep -q 'return 301' "$SITES/shop" \
    && pass "an app that turned the redirect off keeps answering on :80 beside :443" || fail "force_https off: $(cat "$SITES/shop")"

# --remove.
reset; A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null
o=$(A 'ssl_command custom shop --remove')
[[ "$o" == *"Certificate of your own removed from 'shop'"*"has no certificate now: it answers on http:// only"*"cipi ssl install shop"* && ! -e "${TMP}/custom/shop" && "$(J '.shop | has("ssl_custom")')" == "false" ]] && ! grep -q ssl_certificate "$SITES/shop" \
    && pass "--remove on an app with no other certificate: files and flag gone, the vhost on HTTP — said, with what to do next" || fail "remove: ${o}"
grep -q 'SSL CUSTOM REMOVED: shop' "${TMP}/actions" && pass "…logged" || fail "remove log"
reset; le_for shop.example.com; A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null
o=$(A 'ssl_command custom shop --remove')
[[ "$o" == *"is served with its Let's Encrypt certificate again"* ]] && grep -q "ssl_certificate ${TMP}/le/shop.example.com/fullchain.pem;" "$SITES/shop" && pass "--remove on an app that has a Let's Encrypt certificate: served with that one again, with no moment on HTTP" || fail "remove to LE: ${o}"
o=$(A 'ssl_command custom blog --remove'); [[ "$o" == *"'blog' has no certificate of its own"* ]] && pass "--remove with none: said" || fail "remove none: ${o}"

# Let's Encrypt and a certificate of your own.
reset; A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null; rm -f "${TMP}/calls"
o=$(A 'ssl_command install shop'); rc=$?
[[ $rc -ne 0 && "$o" == *"App 'shop' is served with a certificate of your own (cipi ssl custom shop): Let's Encrypt would replace it."*"cipi ssl install shop --replace-custom"* ]] && ! grep -q certbot "${TMP}/calls" 2>/dev/null && [[ -s "${TMP}/custom/shop/key.pem" ]] \
    && pass "cipi ssl install on an app with its own certificate: refused before Let's Encrypt is asked — it is not replaced by accident" || fail "LE over custom: rc=${rc} ${o}"
o=$(A 'ssl_command install shop --dns=cloudflare'); rc=$?; [[ $rc -ne 0 && "$o" == *"--replace-custom"* ]] && pass "…over DNS-01 the same" || fail "DNS-01 over custom: ${o}"
touch "${TMP}/certbot-fails"; o=$(A 'ssl_command install shop --replace-custom'); rc=$?; rm -f "${TMP}/certbot-fails"
[[ $rc -ne 0 ]] && grep -q "ssl_certificate ${TMP}/custom/shop/cert.pem;" "$SITES/shop" && [[ "$(J '.shop.ssl_custom')" == "true" && -s "${TMP}/custom/shop/key.pem" ]] \
    && pass "--replace-custom while Let's Encrypt fails: the app is still served with its own — it was not taken away first" || fail "replace fails: rc=${rc} ${o}"
o=$(A 'ssl_command install shop --replace-custom'); rc=$?
[[ $rc -eq 0 && "$o" == *"The certificate of your own of 'shop' is replaced by Let's Encrypt's, and removed from this server"*"SSL installed for shop.example.com"* && ! -e "${TMP}/custom/shop" && "$(J '.shop | has("ssl_custom")')" == "false" ]] \
    && grep -q "ssl_certificate ${TMP}/le/shop.example.com/fullchain.pem;" "$SITES/shop" && pass "--replace-custom: Let's Encrypt issues, the vhost moves to it, and the certificate of your own — key included — goes" || fail "replace: rc=${rc} ${o}"
o=$(A 'ssl_command install blog'); rc=$?; [[ $rc -eq 0 && "$o" == *"SSL installed for blog.example.com"* ]] && pass "an app without one gets Let's Encrypt as it always did" || fail "plain LE: rc=${rc} ${o}"
# An entry that came from another server: the flag, no files.
reset; jq '.shop.ssl_custom = "true"' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.n" && mv "${TMP}/cfg/a.n" "${TMP}/cfg/apps.json"
! A 'app_custom_cert_active shop' && ! A 'app_has_tls shop' && o=$(A 'ssl_command install shop') && [[ "$o" == *"SSL installed for shop.example.com"* ]] \
    && pass "an app that arrived with cipi sync flagged for a certificate that stayed on the source is not served with one, and Let's Encrypt is not refused" || fail "stale flag: ${o:-}"
grep -q "had a certificate of your own on the source" "${ROOT}/lib/sync.sh" && pass "…and the import says to install it again" || fail "sync note"

# The app's other flows.
c=$(cat "${ROOT}/lib/app.sh")
grep -q 'rm -rf "${CIPI_CUSTOM_CERT_DIR:?}/${app}"' <<< "$c" && pass "cipi app delete takes the certificate and its key away with the app" || fail "delete"
[[ "$(grep -c 'app_has_tls "\$app"' <<< "$c")" -ge 3 ]] && ! grep -q 'if \[\[ -d "/etc/letsencrypt/live/$(domain_cert_name "$domain")" \]\]; then' <<< "$c" \
    && pass "Reverb goes to wss:// for any certificate the app is served with, not Let's Encrypt's alone" || fail "reverb scheme"
reset; le_for blog.example.com; mkdir -p "${TMP}/custom/shop"; echo x > "${TMP}/custom/shop/cert.pem"
A 'app_tls_on_disk shop shop.example.com' && A 'app_tls_on_disk blog blog.example.com' && ! A 'app_tls_on_disk nobody nobody.example.com' && grep -q 'if app_tls_on_disk "$app" "$dom"; then' <<< "$c" \
    && pass "cipi app list marks an app with its own certificate as secured" || fail "list ssl"
reset; A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null
o=$(A '_alias_cert_hint shop shop.example.net'); [[ "$o" == *"the one of your own on 'shop' is not valid for 'shop.example.net'"*"cipi ssl custom shop --cert=… --key=…"* ]] && pass "an alias the certificate does not cover: the hint names cipi ssl custom, not Let's Encrypt" || fail "alias hint: ${o}"
o=$(A '_alias_cert_hint shop www.shop.example.com'); [[ "$o" == *"already covered by the certificate"* ]] && pass "…one it covers: nothing to do" || fail "alias covered: ${o}"
grep -q 'App .${app}. is served with a certificate of your own (cipi ssl custom ${app})' "${ROOT}/lib/zt.sh" && pass "cipi zt origin-cert is refused over it: an Origin CA certificate beside it would never be served" || fail "zt origin-cert"
grep -q 'The certificate of your own on .${app}. is not valid for ${new_domain}' <<< "$c" && pass "a new primary domain: the certificate stays the operator's to replace — said when it is not valid for the name" || fail "domain change"

# From the panel.
reset; o=$(SUDO_USER=www-data A 'ssl_command custom shop --cert=/etc/passwd --key=/etc/shadow'); rc=$?
[[ $rc -ne 0 && "$o" == *"From the panel a certificate comes on standard input"* && ! -e "${TMP}/custom/shop" && "$(leftovers)" == 0 ]] && pass "the panel cannot name a file of the server" || fail "panel path: ${o}"
o=$(cat "$P/shop.key" "$P/shop-full.pem" | SUDO_USER=www-data A 'ssl_command custom shop --pem-stdin'); rc=$?
[[ $rc -eq 0 && "$o" == *"Certificate of your own installed"* ]] && cmp -s "${TMP}/custom/shop/cert.pem" "$P/shop-full.pem" && pass "…and installs one from standard input" || fail "panel stdin: rc=${rc} ${o}"
grep -q '/usr/local/bin/cipi ssl custom \*, \\' "${ROOT}/lib/cipi-api-sudoers.sh" && ! grep -q 'cipi api ssl\|cipi gui ssl' <<< "$(grep '^ *\/usr\/local\/bin\/cipi' "${ROOT}/lib/cipi-api-sudoers.sh")" && pass "sudoers: the panel may run cipi ssl custom; the panels' own certificates stay the server's" || fail "sudoers"
o=$(A 'ssl_command custom'); [[ "$o" == *"Usage: cipi ssl custom <app>"* ]] && o=$(A 'ssl_command custom nobody --remove') || [[ "$o" == *"App 'nobody' not found"* ]] && pass "no app, or one that is not there: said" || fail "usage: ${o}"

# ══ the monitor ══════════════════════════════════════════════
echo "--- nothing renews it: the monitor is the warning"
M() { A 'source "$CIPI_LIB/monitor.sh" 2>/dev/null; _mon_cfg_val() { echo "${3}"; }; _mon_result() { echo "RESULT $1 | $2 | ${3:-}"; }; '"$(sed -n '/^_mon_check_ssl() {/,/^}/p' "${ROOT}/lib/monitor.sh" | sed "s#/etc/letsencrypt/live#${TMP}/le#g")"$'\n_mon_check_ssl'; }
reset; o=$(M); [[ "$o" == "RESULT ok | no certificates installed | " ]] && pass "no certificate at all: ok" || fail "monitor none: ${o}"
A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/shop-full.pem" "$P/shop.key" >/dev/null
o=$(M); [[ "$o" == "RESULT ok | nearest expiry in "*" days (limit 14) | " ]] && pass "a certificate of your own that is far from its end: counted, ok" || fail "monitor ok: ${o}"
A 'ssl_command custom shop --cert="$1" --key="$2"' "$P/soon.pem" "$P/soon.key" >/dev/null
o=$(M); [[ "$o" == "RESULT warn | certificate expiry within 14 days | shop (your own certificate: not renewed automatically — cipi help ssl): expires in "*" day(s)" ]] && pass "…nine days from its end: a warning that names the app and says nothing will renew it" || fail "monitor warn: ${o}"
mkdir -p "${TMP}/custom/cipi-api"; cp "$P/old.pem" "${TMP}/custom/cipi-api/cert.pem"; cp "$P/old.key" "${TMP}/custom/cipi-api/key.pem"
o=$(M); [[ "$o" == "RESULT crit | "*"cipi-api (your own certificate"*"EXPIRED "* ]] && pass "…a panel's, expired: critical" || fail "monitor crit: ${o}"
grep -q '"${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}"/\*/cert.pem' "${ROOT}/lib/compliance.sh" && pass "cipi compliance lists them with Let's Encrypt's" || fail "compliance"

# ══ the panels ═══════════════════════════════════════════════
echo "--- the panels: cipi api ssl, cipi gui ssl"
RUNP="${RUNC}"$'\n'"$(cat <<'EOF'
source "$CIPI_LIB/api.sh"
source "$CIPI_LIB/gui.sh"
dns_resolve_ips() { echo 192.0.2.99; }   # the name points somewhere else
server_public_ip() { echo 203.0.113.9; }; server_local_ips() { echo 10.0.0.5; }
EOF
)"
PN() { PATH="${B}:${PATH}" bash -c "${RUNP}"$'\n'"$1" PN "${@:2}" 2>&1; }
preset() {
    rm -rf "${TMP}/custom" "${TMP}/le" "${TMP}/sites"; mkdir -p "${TMP}/custom" "${TMP}/le" "${TMP}/sites" "${TMP}/api" "${TMP}/gui"
    rm -f "${TMP}/calls" "${TMP}/actions" "${TMP}/notified" "${TMP}/nginx-refuses" "${TMP}/certbot-fails"
    echo '{"domain":"api.example.com"}' > "${TMP}/cfg/api.json"; echo '{"domain":"gui.example.com"}' > "${TMP}/cfg/gui.json"; echo '{}' > "${TMP}/cfg/apps.json"
    PN '_api_create_nginx_vhost api.example.com; _gui_create_nginx_vhost gui.example.com' >/dev/null
}
preset
for pn in api gui; do
    V="$SITES/cipi-${pn}"; dom="${pn}.example.com"; rm -f "${TMP}/calls"
    o=$(PN "${pn}_ssl --cert=\"\$1\" --key=\"\$2\" --chain=\"\$3\"" "$P/panel.pem" "$P/panel.key" "$P/int/ca.pem"); rc=$?
    [[ $rc -eq 0 && "$o" == *"DNS check skipped: a certificate of your own needs no validation of ${dom}"*"Certificate of your own installed for ${dom}"*"cipi ${pn} ssl --cert=… --key=…"* ]] \
        && grep -qx "    ssl_certificate ${TMP}/custom/cipi-${pn}/cert.pem;" "$V" && grep -qx '    listen 443 ssl;' "$V" && grep -q 'return 301 https://$host$request_uri;' "$V" && grep -q "server_name ${dom};" "$V" \
        && [[ "$(grep -c 'BEGIN CERTIFICATE' "${TMP}/custom/cipi-${pn}/cert.pem")" == 2 && "$(stat -c %a "${TMP}/custom/cipi-${pn}/key.pem")" == 600 ]] && ! grep -q certbot "${TMP}/calls" \
        && pass "cipi ${pn} ssl --cert= --key= --chain=: the panel's vhost on HTTPS with it — no Let's Encrypt, and no DNS check (the name here points elsewhere: a private network)" || fail "${pn} install: rc=${rc} ${o}"
    grep -q 'fastcgi_pass unix:/run/php/cipi-'"${pn}"'.sock;' "$V" && pass "…the rest of the vhost is the panel's own" || fail "${pn} vhost body"
    o=$(PN "${pn}_ssl --skip-dns-check"); rc=$?
    [[ $rc -ne 0 && "$o" == *"is served with a certificate of your own: Let's Encrypt would replace it."*"cipi ${pn} ssl --replace-custom"* ]] && ! grep -q certbot "${TMP}/calls" && pass "cipi ${pn} ssl (Let's Encrypt) while it is served with its own: refused" || fail "${pn} LE over custom: rc=${rc} ${o}"
    touch "${TMP}/certbot-fails"; before=$(cat "$V")
    o=$(PN "${pn}_ssl --skip-dns-check --replace-custom"); rc=$?; rm -f "${TMP}/certbot-fails"
    [[ $rc -ne 0 && "$o" == *"is served with the certificate of your own again"* && "$(cat "$V")" == "$before" && -s "${TMP}/custom/cipi-${pn}/key.pem" ]] && pass "…--replace-custom while Let's Encrypt fails: the vhost with its own certificate is put back" || fail "${pn} replace fails: rc=${rc} ${o}"
    o=$(PN "${pn}_ssl --skip-dns-check --replace-custom"); rc=$?
    [[ $rc -eq 0 && "$o" == *"is replaced by Let's Encrypt's, and removed from this server"* && ! -e "${TMP}/custom/cipi-${pn}" ]] && grep -q "^certbot --nginx -d ${dom} --cert-name ${dom}" "${TMP}/calls" && ! grep -q 'cipi-custom\|/custom/' "$V" \
        && pass "…--replace-custom: the vhost is written plain again, certbot is given it, and the certificate of your own goes" || fail "${pn} replace: rc=${rc} ${o} $(cat "$V")"
done
# A certificate nginx refuses, one for another name.
preset; before=$(cat "$SITES/cipi-api"); touch "${TMP}/nginx-refuses"
o=$(PN 'api_ssl --cert="$1" --key="$2"' "$P/panel.pem" "$P/panel.key"); rc=$?; rm -f "${TMP}/nginx-refuses"
[[ $rc -ne 0 && "$o" == *"nginx refused the certificate — the API is served as it was"* && "$(cat "$SITES/cipi-api")" == "$before" && ! -e "${TMP}/custom/cipi-api" && "$(leftovers)" == 0 ]] && pass "a certificate nginx refuses: the API's vhost is the one it had, nothing is kept" || fail "api refused: rc=${rc} ${o}"
o=$(PN 'api_ssl --cert="$1" --key="$2"' "$P/shop.pem" "$P/shop.key"); rc=$?
[[ $rc -ne 0 && "$o" == *"The certificate is not valid for api.example.com"* && "$(cat "$SITES/cipi-api")" == "$before" ]] && pass "one that is not for the API's domain: refused" || fail "api wrong name: ${o}"
o=$(cat "$P/panel.key" "$P/panel.pem" | PN 'api_ssl --pem-stdin'); rc=$?; [[ $rc -eq 0 ]] && grep -q "ssl_certificate ${TMP}/custom/cipi-api/cert.pem;" "$SITES/cipi-api" && pass "--pem-stdin works for a panel too" || fail "api stdin: ${o}"
# A move to another domain.
o=$(PN '_api_create_nginx_vhost new.example.org; _api_ssl_issue new.example.org'); rc=$?
[[ $rc -eq 0 && "$o" == *"The certificate of your own was not for new.example.org: removed"* && ! -e "${TMP}/custom/cipi-api" ]] && grep -q '^certbot --nginx -d new.example.org' "${TMP}/calls" \
    && pass "cipi api move to a name the certificate is not for: it goes with the old name, and Let's Encrypt is asked for the new one" || fail "move other: rc=${rc} ${o}"
preset; PN 'api_ssl --cert="$1" --key="$2"' "$P/wild.pem" "$P/wild.key" >/dev/null 2>&1 || true
echo '{"domain":"panel.example.com"}' > "${TMP}/cfg/api.json"; PN 'api_ssl --cert="$1" --key="$2"' "$P/wild.pem" "$P/wild.key" >/dev/null; rm -f "${TMP}/calls"
o=$(PN '_api_create_nginx_vhost other.example.com; _api_ssl_issue other.example.com'); rc=$?
[[ $rc -eq 0 && "$o" == *"The certificate of your own is valid for other.example.com too: the API is served with it"* ]] && grep -q "ssl_certificate ${TMP}/custom/cipi-api/cert.pem;" "$SITES/cipi-api" && grep -q 'server_name other.example.com;' "$SITES/cipi-api" && ! grep -q certbot "${TMP}/calls" \
    && pass "…to a name a wildcard certificate of your own still covers: it is put back on the new vhost, and Let's Encrypt is not asked" || fail "move wildcard: rc=${rc} ${o}"
o=$(PN '_api_create_nginx_vhost x.example.com; ARG_cert="$1"; ARG_key="$2"; _api_ssl_issue x.example.com' "$P/wild.pem" "$P/wild.key"); rc=$?
[[ $rc -eq 0 ]] && grep -q 'server_name x.example.com;' "$SITES/cipi-api" && grep -q 'listen 443 ssl;' "$SITES/cipi-api" && pass "cipi api <domain> --cert= --key= (and move): the same step installs it at setup" || fail "setup with cert: ${o}"
grep -q 'rm -rf "${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}/cipi-api"' "${ROOT}/lib/api.sh" && grep -q 'rm -rf "${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}/cipi-gui"' "${ROOT}/lib/gui.sh" && pass "cipi api remove and cipi gui remove take theirs away" || fail "panel remove"
o=$(PN 'ARG_cert=x; panel_dns_check api.example.com'); [[ "$o" == *"DNS check skipped: a certificate of your own"* ]] && o=$(PN 'panel_dns_check api.example.com'; echo "rc=$?") && [[ "$o" == *"points to 192.0.2.99"*"rc=1" ]] \
    && pass "the DNS check is skipped only when a certificate is given: Let's Encrypt still needs the name to point here" || fail "dns check: ${o}"

# ══ the command line ═════════════════════════════════════════
echo "--- help, completion"
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
CC="${TMP}/c"; mkdir -p "${CC}/cfg" "${CC}/log"; echo 5.25.0 > "${CC}/cfg/version"
sed -e "s#/opt/cipi/lib#${ROOT}/lib#; s#\"/etc/cipi\"#\"${CC}/cfg\"#; s#\"/var/log/cipi\"#\"${CC}/log\"#" "${ROOT}/cipi" > "${CC}/cipi"
o=$(PATH="${B}:${PATH}" bash "${CC}/cipi" help ssl 2>&1 | plain)
[[ "$o" == *"--replace-custom"*"cipi ssl custom <app>"*"--cert=<file> --key=<file> [--chain=<file>] | --pem-stdin | --remove | [--json]"*"Nothing renews it: cipi monitor warns before it expires."*"cipi api ssl --cert= --key=, cipi gui ssl --cert= --key=."* ]] \
    && pass "cipi help ssl: the command, what the files have to be, that nothing renews it, the panels" || fail "help ssl: ${o:0:400}"
[[ "$(PATH="${B}:${PATH}" bash "${CC}/cipi" help api 2>&1 | plain)" == *"cipi api ssl --cert= --key="* && "$(PATH="${B}:${PATH}" bash "${CC}/cipi" help gui 2>&1 | plain)" == *"cipi gui ssl --cert= --key="* ]] && pass "cipi help api and cipi help gui have theirs" || fail "help panels"
cp=$(cat "${ROOT}/lib/completion.sh")
grep -qE 'sub="install custom dns force renew status( [a-z ]+)?"' <<< "$cp" && grep -q 'custom)  sub="--cert= --key= --chain= --pem-stdin --remove --json"' <<< "$cp" && grep -q -- '--http --replace-custom"' <<< "$cp" \
    && [[ "$(grep -c 'ssl)  *sub="--skip-dns-check --cert= --key= --chain= --pem-stdin --replace-custom"' <<< "$cp")" == 2 ]] && pass "completion: cipi ssl custom and its flags, --replace-custom, the panels' flags" || fail "completion"
grep -q '^        custom)  _ssl_custom "$@" ;;$' "${ROOT}/lib/ssl.sh" && grep -q 'CIPI_CUSTOM_CERT_DIR="/etc/ssl/cipi-custom"' "${ROOT}/lib/common.sh" && grep -q 'CUSTOM_CERT_TMP="/run/cipi"' "${ROOT}/lib/custom-cert.sh" \
    && pass "kept in /etc/ssl/cipi-custom; the files of a command in /run/cipi — memory, root's alone" || fail "paths"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
