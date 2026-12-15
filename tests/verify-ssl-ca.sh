#!/bin/bash
# Cipi 5.33.0 — certificate authorities of a private network.
#  - cipi ssl trust add|list|remove: a CA of the company's own in the system's
#    store; a server's certificate, an expired one, a bundle of several are
#    refused; the same CA twice is one; from the panel, standard input only;
#  - cipi ssl acme set|show|remove: the ACME server new certificates are
#    asked of; its directory must answer; certbot_ca_args gives --server, and
#    the EAB only while certbot has no account there;
#  - every certbot request of Cipi takes those arguments;
#  - certbot_output_filter: python-cloudflare 2.20's warning left out, the
#    rest as it was (Alberto's output);
#  - help, completion, the panel's sudoers, the notification events.
# openssl and jq are real; update-ca-certificates, curl and cipi_notify are stubs.
# Run from repo root: bash tests/verify-ssl-ca.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Certificate authorities of a private network ==="
for f in ssl-ca.sh ssl.sh common.sh api.sh gui.sh server-domain.sh; do bash -n "${LIB}/${f}" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "the files parse" || fail "cipi parse"

# A CA, an intermediate it signed, a server certificate, an expired CA.
P="${TMP}/pki"; mkdir -p "$P"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$P/ca.key" -out "$P/ca.pem" -days 3650 -subj "/O=Acme Corp/CN=Acme Root CA 2026" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$P/srv.key" -out "$P/srv.csr" -subj "/CN=app.internal" >/dev/null 2>&1
openssl x509 -req -in "$P/srv.csr" -CA "$P/ca.pem" -CAkey "$P/ca.key" -CAcreateserial -out "$P/srv.pem" -days 90 >/dev/null 2>&1
# An expired CA: openssl ca takes a start and an end date (req -x509 cannot, before OpenSSL 3.4).
mkdir -p "$P/old"; : > "$P/old/index.txt"; echo 01 > "$P/old/serial"
printf '[ca]\ndefault_ca = d\n[d]\ndatabase = %s/old/index.txt\nserial = %s/old/serial\nnew_certs_dir = %s/old\ndefault_md = sha256\npolicy = p\n[p]\ncommonName = supplied\n[v3]\nbasicConstraints = critical,CA:TRUE\n' "$P" "$P" "$P" > "$P/old/cnf"
openssl req -new -newkey rsa:2048 -nodes -keyout "$P/old.key" -out "$P/old.csr" -subj "/CN=Old CA" >/dev/null 2>&1
openssl ca -batch -config "$P/old/cnf" -selfsign -keyfile "$P/old.key" -in "$P/old.csr" -out "$P/old.pem" \
    -startdate 20200101000000Z -enddate 20210101000000Z -extensions v3 -notext >/dev/null 2>&1
openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -out "$P/ca3.pem" -days 365 -subj "/CN=Third CA" -addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
[[ -s "$P/ca.pem" && -s "$P/srv.pem" && -s "$P/old.pem" ]] && pass "test PKI: a root, a server certificate it signed, an expired CA" || fail "pki"
cat "$P/ca.pem" "$P/srv.pem" > "$P/bundle.pem"

# Stubs: update-ca-certificates writes the bundle from the folder, as Debian's does.
mkdir -p "${TMP}/bin" "${TMP}/cfg" "${TMP}/log" "${TMP}/le"
cat > "${TMP}/bin/update-ca-certificates" <<EOF
#!/bin/bash
echo "update-ca-certificates \$*" >> "${TMP}/calls.log"
[[ -f "${TMP}/uca-fail" ]] && exit 1
cat "${TMP}/public.pem" "${TMP}/trust"/*.crt > "${TMP}/bundle.crt" 2>/dev/null
exit 0
EOF
cat > "${TMP}/bin/curl" <<EOF
#!/bin/bash
echo "curl \$*" >> "${TMP}/calls.log"
case "\${*: -1}" in
  https://ca.internal:9000/acme/acme/directory) echo '{"newNonce":"x","newAccount":"y","newOrder":"z"}' ;;
  https://notacme.internal/directory) echo '<html>hello</html>' ;;
  *) echo "curl: (60) SSL certificate problem: unable to get local issuer certificate" >&2; exit 60 ;;
esac
EOF
chmod +x "${TMP}/bin/"*
openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -out "${TMP}/public.pem" -days 30 -subj "/CN=Some Public Root" >/dev/null 2>&1
run() {   # cipi ssl … as the CLI runs it: common.sh + ssl.sh, with this test's folders
    env PATH="${TMP}/bin:${PATH}" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" \
        CIPI_TRUST_DIR="${TMP}/trust" CIPI_TRUST_BUNDLE="${TMP}/bundle.crt" CIPI_LETSENCRYPT_DIR="${TMP}/le" \
        bash -c 'source "$CIPI_LIB/common.sh" >/dev/null 2>&1
                 cipi_notify() { printf "%s|%s\n" "$1" "$3" >> "'"${TMP}"'/notify.log"; }
                 source "$CIPI_LIB/ssl.sh"; ssl_command "$@"' _ "$@" 2>&1
}

echo "--- cipi ssl trust"
out=$(run trust); [[ $? -eq 0 ]] && grep -q 'none — add a CA of your own' <<< "$out" && pass "trust (list): none yet" || fail "empty list: ${out}"
out=$(run trust add "$P/ca.pem"); rc=$?
[[ $rc -eq 0 && -f "${TMP}/trust/acme-root-ca-2026.crt" ]] && grep -q 'Trusted: acme-root-ca-2026' <<< "$out" \
    && pass "add <file>: named from its CN (acme-root-ca-2026), written, store rebuilt" || fail "add: rc=${rc} ${out}"
openssl verify -CAfile "${TMP}/bundle.crt" "$P/srv.pem" >/dev/null 2>&1 && pass "…a certificate it signed verifies against the system's store" || fail "srv does not verify"
grep -q 'SSL TRUST ADDED: acme-root-ca-2026' "${TMP}/log/cipi.log" && grep -q '|ssl_trust$' "${TMP}/notify.log" && pass "…logged and notified (ssl_trust)" || fail "log/notify"
out=$(run trust add "$P/ca.pem" --name=again); [[ $? -eq 0 ]] && grep -q "Already trusted, as 'acme-root-ca-2026'" <<< "$out" && [[ ! -f "${TMP}/trust/again.crt" ]] \
    && pass "the same CA again: one, nothing changed" || fail "again: ${out}"
out=$(run trust add "$P/srv.pem"); [[ $? -ne 0 ]] && grep -q "a server's certificate, not a CA's" <<< "$out" && pass "a server's certificate: refused" || fail "srv: ${out}"
out=$(run trust add "$P/old.pem"); [[ $? -ne 0 ]] && grep -q 'expired' <<< "$out" && pass "an expired CA: refused" || fail "old: ${out}"
out=$(run trust add "$P/bundle.pem"); [[ $? -ne 0 ]] && grep -q '2 certificates: one CA per name' <<< "$out" && pass "two certificates in one file: refused, said why" || fail "bundle: ${out}"
out=$(run trust add "$P/ca.key"); [[ $? -ne 0 ]] && grep -q 'No certificate found' <<< "$out" && pass "a key: no certificate found" || fail "key: ${out}"
out=$(run trust add "$P/ca3.pem" --name='Bad Name'); [[ $? -ne 0 ]] && grep -q "Invalid name 'Bad Name'" <<< "$out" && pass "a name that is not one: refused" || fail "bad name: ${out}"
out=$(SUDO_USER=www-data run trust add "$P/ca.pem"); [[ $? -ne 0 ]] && grep -q 'standard input (--pem-stdin)' <<< "$out" && pass "from the panel: a path of the server refused" || fail "panel path: ${out}"
openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -out "$P/ca2.pem" -days 365 -subj "/CN=Lab CA" -addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
out=$(SUDO_USER=www-data run trust add --pem-stdin --name=lab --json < "$P/ca2.pem"); rc=$?
[[ $rc -eq 0 ]] && [[ "$(jq -r '.name + "/" + (.added|tostring) + "/" + (.ca|tostring)' <<< "$out")" == "lab/true/true" ]] \
    && pass "--pem-stdin --name=lab --json: added, JSON" || fail "stdin: rc=${rc} ${out}"
out=$(run trust list --json)
[[ "$(jq -r '[.authorities[].name] | join(",")' <<< "$out")" == "acme-root-ca-2026,lab" ]] && [[ "$(jq -r '.authorities[0].sha256 | length' <<< "$out")" -gt 60 ]] \
    && pass "list --json: both, with subject, expiry, SHA-256" || fail "list json: ${out}"
touch "${TMP}/uca-fail"
out=$(run trust add "$P/ca3.pem"); rc=$?; rm -f "${TMP}/uca-fail"
[[ $rc -ne 0 && ! -f "${TMP}/trust/third-ca.crt" ]] && grep -q 'nothing was added' <<< "$out" && pass "update-ca-certificates fails: the file taken back out" || fail "uca fail: rc=${rc} ${out}"
out=$(run trust remove lab); [[ $? -eq 0 && ! -f "${TMP}/trust/lab.crt" ]] && grep -q 'No longer trusted: lab' <<< "$out" && pass "remove lab" || fail "remove: ${out}"
out=$(run trust remove nothere); [[ $? -ne 0 ]] && grep -q "No trusted CA named 'nothere'" <<< "$out" && pass "remove an unknown name: refused" || fail "remove unknown: ${out}"

echo "--- cipi ssl acme"
out=$(run acme); [[ $? -eq 0 ]] && grep -q "Let's Encrypt" <<< "$out" && pass "acme (show): Let's Encrypt" || fail "show: ${out}"
out=$(run acme --json); [[ "$(jq -r '.ca + "/" + (.server|tostring)' <<< "$out")" == "letsencrypt/null" ]] && pass "acme --json: letsencrypt, no server" || fail "show json: ${out}"
out=$(run acme set --server=http://ca.internal/directory); [[ $? -ne 0 ]] && grep -q 'https:// URL of the ACME directory' <<< "$out" && pass "an http:// server: refused" || fail "http: ${out}"
out=$(run acme set --server=https://untrusted.internal/acme/directory); [[ $? -ne 0 ]] && grep -q 'not trusted here: sudo cipi ssl trust add' <<< "$out" \
    && pass "a server whose certificate is not trusted: refused, with the command that fixes it" || fail "untrusted: ${out}"
out=$(run acme set --server=https://notacme.internal/directory); [[ $? -ne 0 ]] && grep -q 'not with an ACME directory' <<< "$out" && pass "a URL that is not an ACME directory: refused" || fail "notacme: ${out}"
out=$(run acme set --server=https://ca.internal:9000/acme/acme/directory --eab-kid=abc); [[ $? -ne 0 ]] && grep -q 'takes both' <<< "$out" && pass "EAB: both or neither" || fail "eab half: ${out}"
[[ ! -f "${TMP}/cfg/ssl-acme.json" ]] && pass "…nothing saved by the refused ones" || fail "saved anyway"
out=$(run acme set --server=https://ca.internal:9000/acme/acme/directory --eab-kid=kid-1 --eab-hmac=c2VjcmV0LWhtYWMta2V5LTEyMzQ1Njc4); rc=$?
[[ $rc -eq 0 ]] && grep -q 'asked of https://ca.internal:9000/acme/acme/directory from now on' <<< "$out" && pass "set: saved" || fail "set: rc=${rc} ${out}"
grep -q '|ssl_acme$' "${TMP}/notify.log" && grep -q 'SSL ACME SET: https://ca.internal:9000' "${TMP}/log/cipi.log" && pass "…logged and notified (ssl_acme)" || fail "acme log/notify"
args() { env CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" CIPI_LETSENCRYPT_DIR="${TMP}/le" \
    bash -c 'source "$CIPI_LIB/common.sh" >/dev/null 2>&1; certbot_ca_args | paste -sd" " -; certbot_ca_label' 2>&1; }
out=$(args)
[[ "$(head -1 <<< "$out")" == "--server https://ca.internal:9000/acme/acme/directory --eab-kid kid-1 --eab-hmac-key c2VjcmV0LWhtYWMta2V5LTEyMzQ1Njc4" ]] \
    && [[ "$(tail -1 <<< "$out")" == "the ACME CA at ca.internal:9000" ]] && pass "certbot_ca_args: --server and the EAB; the label names the host" || fail "args: ${out}"
mkdir -p "${TMP}/le/accounts/ca.internal:9000/acme/acme/directory/0123abcd"; echo '{}' > "${TMP}/le/accounts/ca.internal:9000/acme/acme/directory/0123abcd/regr.json"
[[ "$(args | head -1)" == "--server https://ca.internal:9000/acme/acme/directory" ]] && pass "…an account there already: --server alone, the HMAC key off the command line" || fail "args with account: $(args)"
out=$(run acme --json)
[[ "$(jq -r '.ca + "/" + (.eab|tostring) + "/" + .eab_kid + "/" + (.reachable|tostring)' <<< "$out")" == "custom/true/kid-1/true" ]] && ! grep -q 'c2VjcmV0' <<< "$out" \
    && pass "show --json: custom, EAB key id, reachable — never the HMAC key" || fail "show json: ${out}"
mkdir -p "${TMP}/le/renewal"; printf 'server = https://ca.internal:9000/acme/acme/directory\n' > "${TMP}/le/renewal/shop.internal.conf"
printf 'server = https://acme-v02.api.letsencrypt.org/directory\n' > "${TMP}/le/renewal/www.example.com.conf"
[[ "$(run acme --json | jq -r '.certificates | join(",")')" == "shop.internal" ]] && pass "show: the certificates that renew from it" || fail "certs from"
out=$(run acme remove); [[ $? -eq 0 && ! -f "${TMP}/cfg/ssl-acme.json" ]] && grep -q 'Still renewing from https://ca.internal:9000/acme/acme/directory: shop.internal' <<< "$out" \
    && pass "remove: back to Let's Encrypt, and says which certificates still renew from it" || fail "remove: ${out}"
[[ -z "$(args | head -1)" ]] && pass "…certbot_ca_args: nothing (Let's Encrypt)" || fail "args after remove: $(args)"
rm -rf "${TMP}/trust"
out=$(run acme set --server=https://untrusted.internal/acme/directory --ca="$P/ca.pem"); rc=$?
[[ -f "${TMP}/trust/acme-root-ca-2026.crt" ]] && pass "set --ca=<root.pem>: the root trusted first" || fail "--ca: ${out}"

echo "--- every certbot request of Cipi"
for f in ssl.sh api.sh gui.sh server-domain.sh; do
    n=$(grep -c 'certbot \(certonly\|--nginx\)' "${LIB}/${f}" || true)
    m=$(grep 'certbot \(certonly\|--nginx\)\|certbot certonly' "${LIB}/${f}" | grep -c '"${ca\[@\]}"' || true)
    [[ "$n" -gt 0 ]] || continue
    m2=$(grep -A6 'certbot \(certonly\|--nginx\)' "${LIB}/${f}" | grep -c '"${ca\[@\]}"' || true)
    [[ "$m2" -ge "$n" ]] || fail "${f}: ${n} certbot request(s), ${m2} with the CA's arguments"
    grep -q 'mapfile -t ca < <(certbot_ca_args)' "${LIB}/${f}" || fail "${f}: no certbot_ca_args"
done
pass "ssl.sh (HTTP-01, DNS-01), api.sh, gui.sh, server-domain.sh: the CA's arguments on every request"
grep -q 'Requesting a certificate from $(certbot_ca_label)' "${LIB}/ssl.sh" && pass "…and the messages say which CA" || fail "label in ssl.sh"

echo "--- python-cloudflare 2.20's warning"
cat > "${TMP}/certbot.out" <<'EOF'
Saving debug log to /var/log/letsencrypt/letsencrypt.log
Requesting a certificate for shop.example.com
/usr/lib/python3/dist-packages/certbot_dns_cloudflare/_internal/dns_cloudflare.py:108: PendingDeprecationWarning:
       !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!   WARNING  !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
       !! You're seeing this warning because you've upgraded the Python package 'cloudflare' to version  !!
       !! 2.20.* via an automated upgrade without version pinning. Version 2.20.0 exists to catch any    !!
       !! of these upgrades before Cloudflare releases a new major release under the release number 3.x. !!
       !!                                                                                                !!
       !! Should you determine that you need to revert this upgrade and pin to v2.19.* it is recommended !!
       !! you do the following: pip install --upgrade cloudflare==2.19.* or equivilant.                  !!
       !!                                                                                                !!
       !! Or you can upgrade to v3.x. NOTE: Release 3.x will not be code-compatible or call-compatible   !!
       !! with previous releases. To see more about upgrading to next major version, please see:         !!
       !! https://github.com/cloudflare/python-cloudflare/discussions/191                                !!
       !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  self.cf = CloudFlare.CloudFlare(token=api_token)
Waiting 30 seconds for DNS changes to propagate
/usr/lib/python3/dist-packages/certbot_dns_cloudflare/_internal/dns_cloudflare.py:108: PendingDeprecationWarning:
       !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!   WARNING  !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
       !! You're seeing this warning because you've upgraded the Python package 'cloudflare' to version  !!
       !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  self.cf = CloudFlare.CloudFlare(token=api_token)

Successfully received certificate.
Certificate is saved at: /etc/letsencrypt/live/shop.example.com/fullchain.pem
/usr/lib/python3/dist-packages/foo.py:3: PendingDeprecationWarning: something else
  foo()
EOF
out=$(bash -c 'source "$1/common.sh" >/dev/null 2>&1; certbot_output_filter < "$2"' _ "$LIB" "${TMP}/certbot.out")
! grep -q '!!\|PendingDeprecationWarning:$\|self.cf = CloudFlare' <<< "$out" && pass "the warning: header, block and source line, both times, left out" || fail "filter left: $(grep -n '!!\|self.cf' <<< "$out")"
for l in 'Saving debug log' 'Requesting a certificate for shop.example.com' 'Waiting 30 seconds for DNS changes to propagate' 'Successfully received certificate.' 'Certificate is saved at:' 'foo.py:3: PendingDeprecationWarning: something else' '  foo()'; do
    grep -qF -- "$l" <<< "$out" || fail "filter dropped: ${l}"
done
pass "…every other line kept, another package's warning too"
[[ "$(printf 'a\nb\n' | bash -c 'source "$1/common.sh" >/dev/null 2>&1; certbot_output_filter' _ "$LIB")" == $'a\nb' ]] && pass "without the warning: the same output" || fail "plain"
rc=$(bash -c 'set -o pipefail; source "$1/common.sh" >/dev/null 2>&1; { echo x; exit 3; } | certbot_output_filter >/dev/null; echo $?' _ "$LIB")
[[ "$rc" == 3 ]] && pass "certbot's exit code passes the filter (pipefail, as cipi runs)" || fail "rc through filter: ${rc}"
grep -q 'certbot renew --quiet 2>&1 | certbot_output_filter' "${LIB}/ssl.sh" && grep -q -- '--expand 2>&1 | certbot_output_filter' "${LIB}/ssl.sh" \
    && pass "DNS-01 issuance and cipi ssl renew go through it" || fail "filter not used"

echo "--- help, completion, the panel"
grep -q '_help_cmd "cipi ssl trust add <file>"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi ssl acme set"' "${ROOT}/cipi" && pass "cipi help ssl: trust and acme" || fail "help ssl"
grep -q '_help_cmd "cipi api <domain> --cert= --key="' "${ROOT}/cipi" && grep -q '_help_cmd "cipi gui <domain> --cert= --key="' "${ROOT}/cipi" \
    && pass "cipi help api / gui: a certificate of your own at setup" || fail "help panels"
grep -q 'Usage: cipi api <domain> .*--cert=<file> --key=<file>' "${LIB}/api.sh" && grep -q 'Usage: cipi gui <domain> .*--cert=<file> --key=<file>' "${LIB}/gui.sh" \
    && pass "…and their usage lines" || fail "usage"
grep -q 'sub="install custom dns force renew status trust acme"' "${LIB}/completion.sh" && pass "completion: trust, acme" || fail "completion"
grep -q '/usr/local/bin/cipi ssl trust \*' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi ssl acme \*' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel's sudoers: ssl trust, ssl acme" || fail "sudoers"
grep -q '^ssl_trust|Security|' "${LIB}/notifications.sh" && grep -q '^ssl_acme|SSL|' "${LIB}/notifications.sh" && pass "notification events: ssl_trust (Security), ssl_acme (SSL)" || fail "events"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
