#!/bin/bash
#############################################
# Cipi 5.25.0 — the server's address and the SSH hardening level
#
#  - the address: more than one service asked for the public one, an answer
#    taken only when it is an address, the server's own (the default route's)
#    where there is none — a VPC, a LAN — and the one the operator declares
#    (cipi server ip, SERVER_IP= to the installer); every place that asked
#    checkip.amazonaws.com on its own now asks the one helper;
#  - the installer: the hardening question (high by default, low only when
#    chosen), a key that is optional with low, the SSH step run for real on a
#    copy of an sshd_config with every command of root's a stub — and, for
#    high, compared with what the previous version's installer does to the
#    same file;
#  - cipi ssh hardening: the level and what sshd applies, the way up from low
#    to high, no way down.
# Nothing under /etc, /home or /usr is touched. Run from repo root:
#   bash tests/verify-5.25.0-server.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.25.0 regression checks: server address, SSH hardening ==="

for f in common.sh ssh.sh server-domain.sh credentials.sh compliance.sh sync.sh api.sh metrics.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi / setup.sh parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "$1"; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/log"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" T="$TMP"

# curl: what each service answers is a file named after its host — its text,
# or "exit N" for a curl that fails. Every URL asked is written down.
cat > "$B/curl" <<'STUB'
#!/bin/bash
url=""; for a in "$@"; do case "$a" in http*) url="$a" ;; esac; done
echo "$url" >> "$T/curl.log"
host=${url#https://}; host=${host%%/*}
f="$T/net/$host"
[[ -f "$f" ]] || exit 7
read -r first < "$f" || true
[[ "$first" == exit\ * ]] && exit "${first#exit }"
cat "$f"
STUB
# ip: the routing table and the addresses, from files.
cat > "$B/ip" <<'STUB'
#!/bin/bash
case "$*" in
    "-4 route get 1.1.1.1")           [[ -f "$T/net/route" ]] && cat "$T/net/route" || exit 2 ;;
    "-4 -o addr show scope global")   [[ -f "$T/net/addr" ]] && cat "$T/net/addr" || exit 0 ;;
esac
STUB
printf '#!/bin/bash\n[[ "${1:-}" == -I ]] && { cat "$T/net/hostname-I" 2>/dev/null; exit 0; }\necho testhost\n' > "$B/hostname"
chmod +x "$B/"*
net() { rm -rf "${TMP}/net"; mkdir -p "${TMP}/net"; : > "${TMP}/curl.log"; }
asked() { paste -sd' ' "${TMP}/curl.log" | sed 's#https://##g'; }

RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\nvault_read() { cat "$CIPI_CONFIG/$1" 2>/dev/null || echo "{}"; }\nvault_write() { local t; t=$(mktemp "$CIPI_CONFIG/.w.XXXXXX"); cat > "$t" && mv -f "$t" "$CIPI_CONFIG/$1"; }\nlog_action() { echo "$*" >> "$T/actions"; }\n')
L() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }

# ══ the address ══════════════════════════════════════════════
echo "--- the server's address (lib/common.sh)"
ok=1
for good in 1.2.3.4 10.0.0.5 255.255.255.255 0.0.0.0 192.168.001.010; do L "ip4_valid $good" >/dev/null || { ok=0; fail "ip4_valid refuses ${good}"; }; done
for bad in '' 256.1.1.1 1.2.3 1.2.3.4.5 a.b.c.d '1.2.3.4 ' '1.2.3.4;id' '<html>' 1.2.3.-4 12345.1.1.1; do L 'ip4_valid "$1"' "$bad" >/dev/null && { ok=0; fail "ip4_valid takes '${bad}'"; }; done
[[ $ok -eq 1 ]] && pass "ip4_valid: four parts, each 0–255, and nothing else on the line" || true

net; echo 203.0.113.9 > "${TMP}/net/checkip.amazonaws.com"
[[ "$(L server_public_ip)" == "203.0.113.9" && "$(asked)" == "checkip.amazonaws.com" ]] && pass "the public address: the first service that answers — one request" || fail "public: $(L server_public_ip) / $(asked)"
net; echo "exit 28" > "${TMP}/net/checkip.amazonaws.com"; echo 203.0.113.10 > "${TMP}/net/api.ipify.org"
[[ "$(L server_public_ip)" == "203.0.113.10" && "$(asked)" == "checkip.amazonaws.com api.ipify.org" ]] && pass "…a service that does not answer (filtered, timed out): the next one is asked" || fail "public fallback: $(L server_public_ip) / $(asked)"
net; echo '<html><body>Sign in to the network</body></html>' > "${TMP}/net/checkip.amazonaws.com"; echo 999.1.1.1 > "${TMP}/net/api.ipify.org"; printf '203.0.113.11\n' > "${TMP}/net/ipv4.icanhazip.com"
[[ "$(L server_public_ip)" == "203.0.113.11" ]] && pass "…an answer that is not an address — a proxy's login page, 999.1.1.1 — is not taken" || fail "public garbage: $(L server_public_ip)"
net
[[ -z "$(L server_public_ip)" && "$(wc -l < "${TMP}/curl.log")" == 3 ]] && pass "…no way out at all: nothing, after the three were asked" || fail "public none: <$(L server_public_ip)> $(asked)"
grep -q 'curl -4 -fsS --connect-timeout 2 --max-time 4 "$url"' "${LIB}/common.sh" && pass "…each asked over IPv4, for seconds and not minutes, an HTTP error not taken for an answer" || fail "curl flags"

net; echo '1.1.1.1 via 10.20.0.1 dev eth0 src 10.20.0.7 uid 0' > "${TMP}/net/route"; echo '172.17.0.1 10.20.0.7' > "${TMP}/net/hostname-I"
[[ "$(L server_internal_ip)" == "10.20.0.7" ]] && pass "the server's own address: the one its default route leaves from — not the first of the list (a Docker bridge)" || fail "internal route: $(L server_internal_ip)"
net; printf '2: eth1    inet 10.30.0.4/24 brd 10.30.0.255 scope global eth1\\       valid_lft forever\n3: eth2    inet 10.40.0.4/24 scope global eth2\n' > "${TMP}/net/addr"
[[ "$(L server_internal_ip)" == "10.30.0.4" ]] && pass "…no default route (a network with none): its first global address" || fail "internal addr: $(L server_internal_ip)"
net; echo 'fe80::1 10.50.0.9 10.60.0.9' > "${TMP}/net/hostname-I"
[[ "$(L server_internal_ip)" == "10.50.0.9" ]] && pass "…neither: the first IPv4 of hostname -I" || fail "internal hostname: $(L server_internal_ip)"
net; [[ -z "$(L server_internal_ip)" ]] && L server_internal_ip >/dev/null && pass "…a machine with no address: nothing, and no error" || fail "internal none"

net; echo '1.1.1.1 via 10.20.0.1 dev eth0 src 10.20.0.7' > "${TMP}/net/route"; echo '{}' > "${TMP}/cfg/server.json"
[[ "$(L server_ip)" == "10.20.0.7" ]] && pass "server_ip on a private network with no way out: the internal address" || fail "server_ip internal: $(L server_ip)"
echo 203.0.113.9 > "${TMP}/net/checkip.amazonaws.com"
[[ "$(L server_ip)" == "203.0.113.9" ]] && pass "…with a public address: that one" || fail "server_ip public: $(L server_ip)"
echo '{"server_ip":"198.51.100.20","root_password":"x"}' > "${TMP}/cfg/server.json"
[[ "$(L server_ip)" == "198.51.100.20" && "$(L server_declared_ip)" == "198.51.100.20" ]] && pass "…and the one the operator declared before either" || fail "server_ip declared: $(L server_ip)"
echo '{"server_ip":"not-an-ip; rm -rf /"}' > "${TMP}/cfg/server.json"
[[ -z "$(L server_declared_ip)" && "$(L server_ip)" == "203.0.113.9" ]] && pass "…a declared value that is not an address is not one" || fail "declared garbage: $(L server_declared_ip)"

echo "--- cipi server ip"
SD() { L 'show_status() { :; }; source "$CIPI_LIB/server-domain.sh"; '"$1" "${@:2}"; }
echo '{"root_password":"keep","db_root_password":"keep2"}' > "${TMP}/cfg/server.json"
o=$(SD 'server_command ip 198.51.100.20')
[[ "$o" == *"Server IP → 198.51.100.20 (declared)"* && "$(jq -c . "${TMP}/cfg/server.json")" == '{"root_password":"keep","db_root_password":"keep2","server_ip":"198.51.100.20"}' ]] \
    && pass "cipi server ip <address>: declared, the rest of server.json as it was" || fail "server ip set: ${o} $(cat "${TMP}/cfg/server.json")"
o=$(SD 'server_command ip')
[[ "$o" == *"Server IP      198.51.100.20"*"Declared       198.51.100.20"*"Public         203.0.113.9"*"Internal       10.20.0.7"* ]] && pass "cipi server ip: the address in use, and the three it comes from" || fail "server ip show: ${o}"
j=$(SD 'server_command ip --json')
jq -e '. == {"ip":"198.51.100.20","declared":"198.51.100.20","public":"203.0.113.9","internal":"10.20.0.7"}' <<< "$j" >/dev/null && pass "…--json" || fail "server ip json: ${j}"
for bad in 300.1.1.1 example.com '1.2.3.4 5.6.7.8' '$(id)'; do
    o=$(SD 'server_command ip "$1"' "$bad"); rc=$?
    [[ $rc -ne 0 && "$o" == *"Not an IPv4 address"* && "$(jq -r .server_ip "${TMP}/cfg/server.json")" == "198.51.100.20" ]] || fail "server ip took ${bad}: ${o}"
done
pass "…something that is not an IPv4 address: refused, the one on record kept"
o=$(SD 'server_command ip auto')
[[ "$o" == *"Server IP → found by Cipi (203.0.113.9)"* && "$(jq -c . "${TMP}/cfg/server.json")" == '{"root_password":"keep","db_root_password":"keep2"}' ]] && pass "cipi server ip auto: found by Cipi again" || fail "server ip auto: ${o}"
o=$(SD 'server_command ip')
[[ "$o" == *"Declared       — (found by Cipi)"*"The public address is not on an interface of this server"*"cipi server ip <address>"* ]] \
    && pass "…a public address that is not on an interface of the server (a cloud's, or a NAT): said, with the command for the case it is not this server's" || fail "server ip nat hint: ${o}"
o=$(SD 'server_command bogus'); [[ "$o" == *"cipi server ip [<address>|auto]"* ]] && pass "cipi server <unknown>: names it" || fail "server usage: ${o}"

echo "--- the DNS check of a panel domain knows the declared address"
DNS() { L 'dns_resolve_ips() { tr " " "\n" <<< "$RESOLVED" | grep . || true; }; server_local_ips() { echo 10.20.0.7; }; panel_dns_check "$@"' "$@"; }
echo '{"server_ip":"198.51.100.20"}' > "${TMP}/cfg/server.json"
o=$(RESOLVED=198.51.100.20 DNS api.example.com); rc=$?
[[ $rc -eq 0 && "$o" == *"DNS: api.example.com → 198.51.100.20"* ]] && pass "a name that points at the declared address (a load balancer in front): accepted" || fail "dns declared: rc=${rc} ${o}"
o=$(RESOLVED=10.20.0.7 DNS api.example.com); rc=$?
[[ $rc -eq 0 ]] && pass "…one that points at the server's own internal address: accepted, as before" || fail "dns internal: ${o}"
o=$(RESOLVED=203.0.113.9 DNS api.example.com); rc=$?
[[ $rc -eq 0 ]] && pass "…and at what the outside sees" || fail "dns public: ${o}"
o=$(RESOLVED=192.0.2.1 DNS api.example.com); rc=$?
[[ $rc -ne 0 && "$o" == *"points to 192.0.2.1, this server is 198.51.100.20"* ]] && pass "…at another server: refused, naming the declared address as the one to point at" || fail "dns elsewhere: rc=${rc} ${o}"

echo "--- nothing asks one service on its own any more"
n=$(grep -rl 'checkip.amazonaws.com' "${LIB}" "${ROOT}/cipi" "${ROOT}/setup.sh" | sed "s#${ROOT}/##" | sort | paste -sd' ' -)
[[ "$n" == "lib/common.sh setup.sh" ]] && pass "checkip.amazonaws.com is named in two places: the helper and the installer's copy of it" || fail "checkip in: ${n}"
! grep -rn 'curl[^|]*checkip[^|]*|| *\(hostname\|echo\)' "${LIB}" "${ROOT}/cipi" && pass "no \`curl … || hostname\`: an error page is no longer printed as the server's address" || fail "curl || hostname left"
[[ "$(grep -c 'server_ip=$(server_ip); \[\[ -n "$server_ip" \]\] || server_ip=$(hostname)' "${LIB}/ssh.sh")" == 3 ]] && grep -q 'server_ip=$(server_ip)' "${LIB}/app.sh" \
    && grep -q 'ip=$(server_ip); \[\[ -n "$ip" \]\] || ip="unknown"' "${LIB}/sync.sh" && grep -q 'trust_host=$(server_ip)' "${LIB}/sync.sh" && grep -q 'ip=$(server_public_ip) || true' "${LIB}/api.sh" \
    && grep -q 'ip=$(server_ip); ip_in=$(server_internal_ip)' "${ROOT}/cipi" \
    && pass "the SSH key notifications, the app summary, cipi sync, the API allowlist hint and cipi status ask the helper" || fail "call sites"
same=$(grep -o 'https://checkip.amazonaws.com https://api.ipify.org https://ipv4.icanhazip.com' "${LIB}/common.sh" "${ROOT}/setup.sh" | wc -l)
[[ "$same" == 2 ]] && pass "the installer and the library ask the same services in the same order" || fail "service lists differ"
CR() { L 'source "$CIPI_LIB/credentials.sh"; '"$1"; }
net; echo '{}' > "${TMP}/cfg/server.json"; echo '1.1.1.1 via 10.20.0.1 dev eth0 src 10.20.0.7' > "${TMP}/net/route"
[[ "$(CR _cred_server_ip)" == "10.20.0.7" && "$(CRED_SERVER_IP=1.2.3.4 CR _cred_server_ip)" == "1.2.3.4" ]] && pass "cipi credentials on a private network: ssh cipi@<the internal address> (the installer's own answer when it has one)" || fail "cred ip: $(CR _cred_server_ip)"

# ══ the installer ════════════════════════════════════════════
echo "--- the installer: the address"
S="${ROOT}/setup.sh"
SETUP_FNS=$(for f in _ip4_valid _detect_public_ip _detect_internal_ip detect_server_ip _server_ip_note _has_tty _ask_yn _ssh_key_clean _ssh_key_valid _ssh_key_describe _ssh_key_add collect_ssh_hardening collect_ssh_keys; do fn "$S" "$f"; done)
I() {   # the installer's functions, set -e and pipefail as the installer runs
    PATH="${B}:${PATH}" bash -c 'set -e; set -o pipefail; RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
SSH_PUBKEYS=(); SSH_HARDENING="${SSH_HARDENING:-}"; SERVER_IP_GIVEN="${SERVER_IP:-}"; SERVER_IP=""; SERVER_IP_INTERNAL=""; SERVER_IP_KIND=""
'"${SETUP_FNS}"$'\n'"$1" I "${@:2}" 2>&1
}
net; echo '1.1.1.1 via 10.20.0.1 dev eth0 src 10.20.0.7' > "${TMP}/net/route"
o=$(I 'detect_server_ip; echo "$SERVER_IP|$SERVER_IP_KIND|$SERVER_IP_INTERNAL|$(_server_ip_note)"')
[[ "$o" == "10.20.0.7|internal|10.20.0.7|internal — no public address found: a server on a private network is reached from that network" ]] \
    && pass "a server in a VPC with no way out to ask: the install goes on with its internal address, and the plan says what it is" || fail "installer internal: ${o}"
echo "exit 6" > "${TMP}/net/checkip.amazonaws.com"; echo "exit 28" > "${TMP}/net/api.ipify.org"; echo 'blocked by policy' > "${TMP}/net/ipv4.icanhazip.com"
o=$(I 'detect_server_ip; echo "$SERVER_IP|$SERVER_IP_KIND"'); rc=$?
[[ $rc -eq 0 && "$o" == "10.20.0.7|internal" ]] && pass "…every service failing its own way (no DNS, a timeout, a filter's page): the same — and set -e does not end the installer" || fail "installer failing services: rc=${rc} ${o}"
net; echo '1.1.1.1 via 10.20.0.1 dev eth0 src 10.20.0.7' > "${TMP}/net/route"; echo 203.0.113.9 > "${TMP}/net/checkip.amazonaws.com"
o=$(I 'detect_server_ip; echo "$SERVER_IP|$SERVER_IP_KIND|$(_server_ip_note)"')
[[ "$o" == "203.0.113.9|public|public — internal 10.20.0.7" ]] && pass "a cloud server (a private interface, a public address in front): the public one, with the internal one beside it" || fail "installer public: ${o}"
net; echo '1.1.1.1 via 203.0.113.1 dev eth0 src 203.0.113.9' > "${TMP}/net/route"; echo 203.0.113.9 > "${TMP}/net/checkip.amazonaws.com"
o=$(I 'detect_server_ip; echo "$SERVER_IP|$SERVER_IP_KIND|$(_server_ip_note)|"')
[[ "$o" == "203.0.113.9|public||" ]] && pass "a server with its public address on its own interface: the address, nothing to add" || fail "installer plain: ${o}"
: > "${TMP}/curl.log"
o=$(SERVER_IP=198.51.100.20 I 'detect_server_ip; echo "$SERVER_IP|$SERVER_IP_KIND|$(_server_ip_note)"')
[[ "$o" == "198.51.100.20|given|as given (SERVER_IP) — internal 203.0.113.9" && ! -s "${TMP}/curl.log" ]] && pass "SERVER_IP=<address> in the environment: taken as said, and nothing is asked" || fail "installer given: ${o} / $(asked)"
o=$(SERVER_IP=nonsense I 'detect_server_ip; echo reached'); rc=$?
[[ $rc -ne 0 && "$o" == *"SERVER_IP is not an IPv4 address: nonsense"* && "$o" != *reached* ]] && pass "…one that is not an address stops the installer before it does anything" || fail "installer bad given: rc=${rc} ${o}"
net; o=$(I 'detect_server_ip; echo "<$SERVER_IP|$SERVER_IP_KIND>"'); [[ "$o" == "<|>" ]] && pass "a machine with no address found at all: unknown, and the installer goes on" || fail "installer none: ${o}"
body=$(fn "$S" confirm_plan)
grep -q '^    detect_server_ip$' <<< "$body" && grep -q 'ip_note=$(_server_ip_note)' <<< "$body" && ! grep -q 'checkip' <<< "$body" && pass "confirm_plan shows it; final_summary reuses it" || fail "confirm_plan ip"
grep -q '\[\[ -n "$SERVER_IP" \]\] || detect_server_ip' <<< "$(fn "$S" final_summary)" && grep -q 'cipi server ip <address>' <<< "$(fn "$S" final_summary)" && pass "…and on a private network the summary names the command that declares another one" || fail "final_summary ip"

echo "--- the installer: the SSH hardening question"
NOTTY='_has_tty() { return 1; }'
[[ "$(I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "high" ]] && pass "no terminal, nothing in the environment: high" || fail "default no tty: $(I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")"
[[ "$(SSH_HARDENING=low I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "low" && "$(SSH_HARDENING=LOW I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "low" && "$(SSH_HARDENING=2 I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "low" ]] \
    && pass "SSH_HARDENING=low (or LOW, or 2): low" || fail "env low"
[[ "$(SSH_HARDENING=high I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "high" && "$(SSH_HARDENING=1 I "${NOTTY}; collect_ssh_hardening; echo \"\$SSH_HARDENING\"")" == "high" ]] && pass "SSH_HARDENING=high (or 1): high" || fail "env high"
for bad in medium off none lowest '' ; do
    [[ -n "$bad" ]] || continue
    o=$(SSH_HARDENING="$bad" I "${NOTTY}; collect_ssh_hardening; echo reached"); rc=$?
    [[ $rc -ne 0 && "$o" == *"SSH_HARDENING is high or low, not '${bad}'"* && "$o" != *reached* ]] || fail "SSH_HARDENING=${bad} accepted: ${o}"
done
pass "…anything else (medium, off, none): the installer stops — a typo is not read as low, nor as high"
# With a terminal: the answers come from a file in place of /dev/tty.
TTY() { local ans="$1"; shift; printf '%b' "$ans" > "${TMP}/tty"; I '_has_tty() { return 0; }; eval "$(declare -f collect_ssh_hardening collect_ssh_keys _ask_yn | sed "s#< /dev/tty#<\&3#g")"; exec 3< "$T/tty"; '"$1"; }
o=$(TTY '\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')
[[ "$o" == *"1) High"*"(default)"*"2) Low"*"It can be raised later (cipi ssh hardening high); it is never lowered."*"level=high" ]] && pass "asked on a terminal: the two levels in words, and Enter is high" || fail "prompt enter: ${o}"
[[ "$(TTY '2\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')" == *"level=low" && "$(TTY 'low\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')" == *"level=low" ]] && pass "…2 or low: low" || fail "prompt low"
[[ "$(TTY '1\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')" == *"level=high" && "$(TTY 'high\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')" == *"level=high" ]] && pass "…1 or high: high" || fail "prompt high"
o=$(TTY 'y\nl\n3\n\n' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"')
[[ "$o" == *"1 (high) or 2 (low)."*"level=high" && "$(grep -c '1 (high) or 2 (low)\.' <<< "$o")" == 3 ]] && pass "…y, l, 3: asked again each time — none of them is low" || fail "prompt garbage: ${o}"
o=$(SSH_HARDENING=low TTY '' 'collect_ssh_hardening; echo "level=$SSH_HARDENING"'); [[ "$o" == "level=low" ]] && pass "the environment answers before the question: not asked" || fail "env before prompt: ${o}"
body=$(fn "$S" main); a=$(grep -n 'collect_ssh_hardening' <<< "$body" | cut -d: -f1); b=$(grep -n 'collect_ssh_keys' <<< "$body" | cut -d: -f1); c=$(grep -n 'confirm_plan' <<< "$body" | cut -d: -f1)
(( a > 0 && b > a && c > b )) && pass "main: the level, the keys, the plan — all before anything is installed" || fail "main order: ${a} ${b} ${c}"

echo "--- the installer: the key"
K1="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA alice@laptop"
o=$(SSH_HARDENING=high I "${NOTTY}; collect_ssh_keys; echo reached"); rc=$?
[[ $rc -ne 0 && "$o" == *"No terminal to ask for the key"* && "$o" != *reached* ]] && pass "high, no terminal, no SSH_PUBKEY: the installer stops, as it always has — a server with no way in is not made" || fail "high no key: rc=${rc} ${o}"
o=$(SSH_HARDENING=low I "${NOTTY}; collect_ssh_keys; echo \"n=\${#SSH_PUBKEYS[@]}\""); rc=$?
[[ $rc -eq 0 && "$o" == *"the cipi user gets no key (later: cipi ssh add)"*"n=0" ]] && pass "low, no terminal, no SSH_PUBKEY: goes on without one — the server keeps the logins it has" || fail "low no key: rc=${rc} ${o}"
o=$(SSH_HARDENING=low SSH_PUBKEY="$K1" I "${NOTTY}; collect_ssh_keys; echo \"n=\${#SSH_PUBKEYS[@]}\""); [[ "$o" == *"n=1" ]] && pass "low with SSH_PUBKEY: the key is taken" || fail "low env key: ${o}"
o=$(SSH_HARDENING=high TTY '\n\n'"$K1"'\nn\n' 'collect_ssh_keys; echo "n=${#SSH_PUBKEYS[@]}"')
[[ "$o" == *"An SSH public key is required."*"n=1" && "$(grep -c 'An SSH public key is required' <<< "$o")" == 2 ]] && pass "high on a terminal: Enter is not an answer — asked until a key is pasted" || fail "high tty key: ${o}"
o=$(SSH_HARDENING=low TTY '\n' 'collect_ssh_keys; echo "n=${#SSH_PUBKEYS[@]}"')
[[ "$o" == *"A key for it is optional"*"(Enter = none)"*"No key: the cipi user gets none"*"n=0" ]] && pass "low on a terminal: said to be optional, Enter skips it" || fail "low tty skip: ${o}"
o=$(SSH_HARDENING=low TTY "$K1"'\nn\n' 'collect_ssh_keys; echo "n=${#SSH_PUBKEYS[@]}"'); [[ "$o" == *"n=1" ]] && pass "…and a key pasted is taken" || fail "low tty key: ${o}"

# ══ the SSH step, run ════════════════════════════════════════
echo "--- the installer: the SSH step, on a copy of an sshd_config"
# Ubuntu's file in short, with what a provider or an operator may have added.
sshd_fixture() {
    cat > "$1" <<'EOF'
Include /etc/ssh/sshd_config.d/*.conf
#Port 22
#LoginGraceTime 2m
PermitRootLogin yes
#MaxAuthTries 6
#PubkeyAuthentication yes
PasswordAuthentication yes
#PermitEmptyPasswords no
KbdInteractiveAuthentication no
UsePAM yes
X11Forwarding yes
PrintMotd no
AcceptEnv LANG LC_*
Subsystem	sftp	/usr/lib/openssh/sftp-server
EOF
    [[ -n "${2:-}" ]] && printf '%s\n' "$2" >> "$1"
    return 0
}
# Every command of root's is a stub that writes down what it was asked.
SB="${TMP}/sbin"; mkdir -p "$SB"
for c in useradd usermod groupadd chown systemctl; do printf '#!/bin/bash\necho "%s $*" >> "$R/calls"\nexit 0\n' "$c" > "$SB/$c"; done
printf '#!/bin/bash\nwhile IFS= read -r l; do echo "chpasswd ${l%%%%:*}" >> "$R/calls"; done\nexit 0\n' > "$SB/chpasswd"
printf '#!/bin/bash\nf=""; while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done\n[[ -n "$f" ]] && { echo priv > "$f"; echo pub > "$f.pub"; }\nexit 0\n' > "$SB/ssh-keygen"
printf '#!/bin/bash\necho "sshd $*" >> "$R/calls"\n[[ -f "$R/sshd-refuses" ]] && exit 1\nexit 0\n' > "$SB/sshd"
printf '#!/bin/bash\necho 1700000000\n' > "$SB/date"
chmod +x "$SB/"*
# <setup.sh text> <level> <sshd_config extra> <keys…> — runs its setup_ssh under $R
ssh_step() {
    local src="$1" level="$2" extra="$3"; shift 3
    R="${TMP}/r.$RANDOM$RANDOM"; mkdir -p "$R/etc/cipi" "$R/etc/ssh" "$R/etc/sudoers.d" "$R/home/cipi" "$R/usr/local/bin"; rmdir "$R/etc/cipi"
    sshd_fixture "$R/etc/ssh/sshd_config" "$extra"
    local body; body=$(sed -n '/^setup_ssh() {/,/^}/p' <<< "$src" \
        | sed -e "s#/etc/cipi#${R}/etc/cipi#g; s#/etc/ssh/sshd_config#${R}/etc/ssh/sshd_config#g; s#/etc/sudoers.d#${R}/etc/sudoers.d#g; s#/home/cipi#${R}/home/cipi#g; s#/usr/local/bin/cipi-ssh-keys <<#${R}/usr/local/bin/cipi-ssh-keys <<#; s#root:root /usr/local/bin/cipi-ssh-keys#root:root ${R}/usr/local/bin/cipi-ssh-keys#; s#chmod 755 /usr/local/bin/cipi-ssh-keys#chmod 755 ${R}/usr/local/bin/cipi-ssh-keys#; s#! /usr/sbin/sshd -t#! sshd -t#")
    R="$R" PATH="${SB}:${B}:${PATH}" bash -c 'set -e; set -o pipefail; RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
step_msg() { echo "STEP $*"; }
SSH_HARDENING="$1"; SERVER_IP_GIVEN="${GIVEN:-}"; shift; SSH_PUBKEYS=("$@")
SSH_PORT=22   # setup.sh sets it before any step (SSH_PORT= in the environment, 22 by default)
'"${body}"$'\nsetup_ssh' S "$level" "$@" > "$R/out" 2>&1
    echo "rc=$?" >> "$R/out"
}
glob() { sed '/^# >>> cipi ssh apps/,$d' "$R/etc/ssh/sshd_config"; }   # the part before Cipi's section for app users
NEW=$(cat "$S")

ssh_step "$NEW" high "AllowUsers root admin" "$K1"; RH="$R"
grep -q 'rc=0' "$RH/out" && grep -qx 'PermitRootLogin no' "$RH/etc/ssh/sshd_config" && grep -qx 'PasswordAuthentication no' "$RH/etc/ssh/sshd_config" && grep -qx 'AllowGroups cipi-ssh cipi-apps' "$RH/etc/ssh/sshd_config" \
    && grep -qx 'MaxAuthTries 3' "$RH/etc/ssh/sshd_config" && grep -qx 'LoginGraceTime 20' "$RH/etc/ssh/sshd_config" && grep -qx 'X11Forwarding no' "$RH/etc/ssh/sshd_config" && ! grep -q '^AllowUsers' "$RH/etc/ssh/sshd_config" \
    && pass "high: no root login, no passwords, cipi-ssh and cipi-apps only, three tries, twenty seconds, no X11 — AllowUsers replaced" || fail "high sshd: $(cat "$RH/out") $(glob)"
grep -qx 'chpasswd root' "$RH/calls" && [[ "$(jq -r '.root_password | length' "$RH/etc/cipi/server.json")" == 40 && "$(jq -r '.ssh_hardening' "$RH/etc/cipi/server.json")" == "high" && "$(jq -r '.app_ssh_default' "$RH/etc/cipi/server.json")" == "disabled" ]] \
    && pass "…root gets a password of Cipi's, kept in server.json with the level" || fail "high root: $(cat "$RH/calls") $(cat "$RH/etc/cipi/server.json")"
[[ "$(cat "$RH/home/cipi/.ssh/authorized_keys")" == "$K1" ]] && grep -q 'SSH hardened (key-only for cipi' "$RH/out" && pass "…the key opens the cipi user" || fail "high key"
# The same step of the installer this version replaces, on the same file.
if OLD=$(git -C "$ROOT" show f3027fe:setup.sh 2>/dev/null) && [[ -n "$OLD" ]]; then
    ssh_step "$OLD" high "AllowUsers root admin" "$K1"; RO="$R"
    cmp -s "$RO/etc/ssh/sshd_config" "$RH/etc/ssh/sshd_config" && pass "high leaves the very sshd_config the previous version's installer leaves, byte for byte" || fail "high differs from the previous installer: $(diff "$RO/etc/ssh/sshd_config" "$RH/etc/ssh/sshd_config" | head -8)"
    # Since 9322134 (cipi ssh port, 2026-12-18) systemd reads its units again
    # before the restart, for the socket's port: the one command added.
    diff <(sed "s#${RO}#R#g" "$RO/calls") <(sed "s#${RH}#R#g; /^systemctl daemon-reload$/d" "$RH/calls") >/dev/null && pass "…with the same commands in the same order (users, groups, passwords, sshd -t, the restart)" || fail "high calls differ: $(diff <(sed "s#${RO}#R#g" "$RO/calls") <(sed "s#${RH}#R#g; /^systemctl daemon-reload$/d" "$RH/calls") | head -6)"
    # Since 6.3.0 (cipi app env opens $EDITOR) sudo keeps EDITOR for cipi: the
    # one word added to the file.
    cmp -s "$RO/etc/sudoers.d/cipi-sudo" <(sed 's/^\(Defaults:cipi env_keep += "[A-Z_ ]*\) EDITOR"$/\1"/' "$RH/etc/sudoers.d/cipi-sudo") && cmp -s "$RO/home/cipi/.ssh/authorized_keys" "$RH/home/cipi/.ssh/authorized_keys" && cmp -s <(sed "s#${RO}##g" "$RO/usr/local/bin/cipi-ssh-keys") <(sed "s#${RH}##g" "$RH/usr/local/bin/cipi-ssh-keys") \
        && [[ "$(jq -c 'del(.root_password, .ssh_hardening)' "$RH/etc/cipi/server.json")" == "$(jq -c 'del(.root_password)' "$RO/etc/cipi/server.json")" ]] \
        && pass "…the same sudoers file but for EDITOR, the same keys and key helper; server.json the same but for the level now written in it" || fail "high files differ"
    ssh_step "$OLD" "" "" "$K1"; RO="$R"; ssh_step "$NEW" "" "" "$K1"
    cmp -s "$RO/etc/ssh/sshd_config" "$R/etc/ssh/sshd_config" && [[ "$(jq -r .ssh_hardening "$R/etc/cipi/server.json")" == "high" ]] && pass "…and a level that was never set is high: the same file again" || fail "unset level differs"
else
    pass "(not a git checkout with the previous version: high not compared with it)"
fi

ssh_step "$NEW" low "" "$K1"; RL="$R"
grep -q 'rc=0' "$RL/out" && grep -qx 'PermitRootLogin yes' "$RL/etc/ssh/sshd_config" && grep -qx 'PasswordAuthentication yes' "$RL/etc/ssh/sshd_config" && ! grep -q '^AllowGroups' "$RL/etc/ssh/sshd_config" \
    && grep -qx '#MaxAuthTries 6' "$RL/etc/ssh/sshd_config" && grep -qx '#LoginGraceTime 2m' "$RL/etc/ssh/sshd_config" \
    && pass "low: root's login, passwords and who may log in are as the server had them; the tries and the time to type a password too" || fail "low sshd: $(cat "$RL/out") $(glob)"
grep -qx 'PubkeyAuthentication yes' "$RL/etc/ssh/sshd_config" && grep -qx 'PermitEmptyPasswords no' "$RL/etc/ssh/sshd_config" && grep -qx 'X11Forwarding no' "$RL/etc/ssh/sshd_config" && grep -qx 'ExposeAuthInfo yes' "$RL/etc/ssh/sshd_config" \
    && pass "…what takes no login away is still set: keys accepted, no empty passwords, no X11, the key of a session known to cipi" || fail "low safe settings: $(glob)"
[[ "$(diff <(sshd_fixture /dev/stdout) <(glob | sed '${/^$/d}') | grep '^[<>]' | paste -sd'|' -)" == "< #PubkeyAuthentication yes|> PubkeyAuthentication yes|< #PermitEmptyPasswords no|> PermitEmptyPasswords no|< X11Forwarding yes|> X11Forwarding no|> ExposeAuthInfo yes" ]] \
    && pass "…and nothing else of the file changed: three lines replaced, one added" || fail "low diff: $(diff <(sshd_fixture /dev/stdout) <(glob))"
! grep -q 'chpasswd root' "$RL/calls" && grep -qx 'chpasswd cipi' "$RL/calls" && [[ "$(jq -c . "$RL/etc/cipi/server.json")" == '{"app_ssh_default":"disabled","ssh_hardening":"low"}' ]] \
    && pass "…root's password is not touched, and none is kept: server.json has the level and nothing of root's" || fail "low root: $(cat "$RL/calls") $(cat "$RL/etc/cipi/server.json")"
grep -q '^# >>> cipi ssh apps' "$RL/etc/ssh/sshd_config" && grep -q '^Match Group cipi-nossh Address \*,!127.0.0.1,!::1$' "$RL/etc/ssh/sshd_config" && cmp -s <(sed -n '/^# >>> cipi ssh apps/,$p' "$RL/etc/ssh/sshd_config") <(sed -n '/^# >>> cipi ssh apps/,$p' "$RH/etc/ssh/sshd_config") \
    && pass "…Cipi's rules for app users are the same as with high: an app with SSH access disabled takes the server's keys only" || fail "low match section"
grep -qx 'useradd -m -s /bin/bash cipi' "$RL/calls" && grep -qx 'usermod -aG cipi-ssh cipi' "$RL/calls" && cmp -s "$RL/etc/sudoers.d/cipi-sudo" "$RH/etc/sudoers.d/cipi-sudo" && [[ "$(cat "$RL/home/cipi/.ssh/authorized_keys")" == "$K1" ]] \
    && pass "…the cipi user, its groups, its sudo rule and its key are there as with high" || fail "low cipi user: $(cat "$RL/calls")"
grep -q 'SSH: hardening low — root and the logins this server had are unchanged; cipi user added (1 key(s))' "$RL/out" && grep -q 'Raise it when you can: cipi ssh hardening high' "$RL/out" && pass "…and the installer says so, with the way up" || fail "low message: $(cat "$RL/out")"
ssh_step "$NEW" low ""
grep -q 'rc=0' "$R/out" && [[ -f "$R/home/cipi/.ssh/authorized_keys" && ! -s "$R/home/cipi/.ssh/authorized_keys" ]] && grep -q 'cipi user added (0 key(s))' "$R/out" && pass "low without a key: the cipi user has an empty authorized_keys — not a blank line, not a failure" || fail "low no key: $(cat "$R/out") <$(cat "$R/home/cipi/.ssh/authorized_keys" 2>&1)>"
ssh_step "$NEW" low $'AllowUsers root admin\nAllowGroups wheel ops'; RA="$R"
grep -qx 'AllowUsers root admin' "$RA/etc/ssh/sshd_config" && grep -q 'limits SSH to some users (AllowUsers)' "$RA/out" && grep -q 'Deploys (ssh localhost as the app' "$RA/out" \
    && pass "low on a server with AllowUsers: the line is the operator's and stays — and the installer says what it means for deploys" || fail "low AllowUsers: $(cat "$RA/out")"
grep -qx 'AllowGroups wheel ops cipi-ssh cipi-apps' "$RA/etc/ssh/sshd_config" && grep -q 'cipi-ssh and cipi-apps were added to the list' "$RA/out" && pass "…with AllowGroups: the list keeps its groups, Cipi's two are added (deploys run over ssh localhost as the app's user)" || fail "low AllowGroups: $(grep AllowGroups "$RA/etc/ssh/sshd_config")"
ssh_step "$NEW" low 'AllowGroups cipi-ssh ops cipi-apps'
grep -qx 'AllowGroups cipi-ssh ops cipi-apps' "$R/etc/ssh/sshd_config" && pass "…groups already in the list are not added twice" || fail "low AllowGroups twice: $(grep AllowGroups "$R/etc/ssh/sshd_config")"
GIVEN=198.51.100.20 ssh_step "$NEW" high "" "$K1"
[[ "$(jq -r .server_ip "$R/etc/cipi/server.json")" == "198.51.100.20" ]] && ! jq -e 'has("server_ip")' "$RH/etc/cipi/server.json" >/dev/null && pass "SERVER_IP given to the installer is kept in server.json (cipi server ip); nothing is, when none was given" || fail "given ip stored: $(cat "$R/etc/cipi/server.json")"

echo "--- the plan and the summary say the level"
body=$(fn "$S" confirm_plan)
grep -q 'Hardening:      ${YELLOW}low${NC} — SSH is left as this server has it' <<< "$body" && grep -q 'Root:           ${YELLOW}unchanged${NC}' <<< "$body" && grep -q 'Hardening:      ${GREEN}high${NC}' <<< "$body" \
    && grep -q 'Root:           ${RED}no SSH login${NC}' <<< "$body" && grep -q 'MariaDB root password · Valkey password ${DIM}(root keeps the password it has)' <<< "$body" \
    && pass "confirm_plan: the level, what happens to root and to passwords, and no root password promised with low" || fail "plan level"
body=$(fn "$S" final_summary)
grep -q 'SSH hardening:  ${YELLOW}low${NC}' <<< "$body" && grep -q 'the cipi user has no key yet: cipi ssh add' <<< "$body" && pass "final_summary: low is said again, with how to log in when there is no key" || fail "summary level"
CARD() { L 'source "$CIPI_LIB/credentials.sh"; _cred_ssh_key_count() { echo "${KEYS:-1}"; }; _cred_os() { echo Ubuntu; }; CRED_SERVER_IP=1.2.3.4; credentials_card' 2>&1; }
echo '{"root_password":"RootPass1","ssh_hardening":"high"}' > "${TMP}/cfg/server.json"; o=$(CARD)
[[ "$o" == *"ssh cipi@1.2.3.4"*"ssh cipi@1.2.3.4, then: su root"*"root has no SSH login"* && "$o" != *Hardening* ]] && pass "cipi credentials on a high server: as it was" || fail "card high: ${o}"
echo '{"root_password":"RootPass1"}' > "${TMP}/cfg/server.json"; [[ "$(CARD)" == "$o" ]] && pass "…a server installed before the question reads the same" || fail "card legacy"
echo '{"ssh_hardening":"low"}' > "${TMP}/cfg/server.json"; o=$(KEYS=0 CARD)
[[ "$o" == *"none yet"*"the cipi user has no key: cipi ssh add"*"Hardening"*"low"*"raise: cipi ssh hardening high"* && "$o" != *"su root"* ]] && pass "…on a low server with no key: no login to promise, the level, the way up — and no root password it does not have" || fail "card low: ${o}"

# ══ cipi ssh hardening ═══════════════════════════════════════
echo "--- cipi ssh hardening"
# sshd: -t fails where the file says so; -T answers as sshd does — the first
# value read wins, the drop-in directory before the rest of the file.
H="${TMP}/h"; mkdir -p "$H/bin" "$H/home/cipi/.ssh" "$H/dropin"
cat > "$H/bin/sshd" <<'STUB'
#!/bin/bash
mode=""; f="$HCFG"
while [[ $# -gt 0 ]]; do case "$1" in -t|-T) mode="$1" ;; -f) f="$2"; shift ;; esac; shift; done
grep -q '^BROKEN' "$f" && exit 255
[[ "$mode" == -t ]] && exit 0
{ cat "$HDROP"/*.conf 2>/dev/null; sed '/^[[:space:]]*[Mm]atch[[:space:]]/,$d' "$f"; } | awk '
    /^[[:space:]]*(#|$)/ { next }
    { k = tolower($1); if (k == "include" || (k in seen)) next; seen[k] = 1; $1 = k; print }
    END { if (!("permitrootlogin" in seen)) print "permitrootlogin prohibit-password"; if (!("passwordauthentication" in seen)) print "passwordauthentication yes" }'
STUB
printf '#!/bin/bash\necho "systemctl $*" >> "$T/h/calls"\nexit 0\n' > "$H/bin/systemctl"
chmod +x "$H/bin/"*
HR() {
    HCFG="$H/sshd_config" HDROP="$H/dropin" SSH_APPS_SSHD_CONFIG="$H/sshd_config" SSH_HARDENING_CONFIG="$H/sshd_config" PATH="${H}/bin:${B}:${PATH}" \
        bash -c "${RUNC}"$'\nsource "$CIPI_LIB/ssh.sh"\nAUTHORIZED_KEYS="$T/h/home/cipi/.ssh/authorized_keys"\n'"$1" H "${@:2}" 2>&1
}
low_server() {   # a server as the installer leaves it with low
    cp "$RL/etc/ssh/sshd_config" "$H/sshd_config"; rm -f "$H"/sshd_config.* "$H/dropin"/*.conf "$H/calls"
    echo '{"ssh_hardening":"low","db_root_password":"keep"}' > "${TMP}/cfg/server.json"
    echo "$K1" > "$H/home/cipi/.ssh/authorized_keys"
}
low_server
o=$(HR 'ssh_command hardening')
[[ "$o" == *"Level            low"*"raise: cipi ssh hardening high"*"Root login       yes"*"Passwords        yes"*"Who may log in   anyone with an account"*"Keys             1 on the cipi user"* ]] \
    && pass "cipi ssh hardening on a low server: the level, and what sshd applies — root login, passwords, who may log in" || fail "status low: ${o}"
j=$(HR 'ssh_command hardening --json')
jq -e '. == {"level":"low","enforced":false,"permit_root_login":"yes","password_authentication":"yes","allow_groups":[],"keys":1}' <<< "$j" >/dev/null && pass "…--json" || fail "status json: ${j}"
o=$(HR 'ssh_command hardening low'); rc=$?
[[ $rc -ne 0 && "$o" == *"The hardening of a server is raised, not lowered"* ]] && cmp -s "$RL/etc/ssh/sshd_config" "$H/sshd_config" && pass "cipi ssh hardening low: there is no such command — refused, nothing touched" || fail "lower: rc=${rc} ${o}"
: > "$H/home/cipi/.ssh/authorized_keys"
o=$(HR 'ssh_command hardening high --yes'); rc=$?
[[ $rc -ne 0 && "$o" == *"The cipi user has no SSH key: with root login and passwords off, nobody could log in"*"cipi ssh add"* ]] && cmp -s "$RL/etc/ssh/sshd_config" "$H/sshd_config" && [[ "$(jq -r .ssh_hardening "${TMP}/cfg/server.json")" == "low" ]] \
    && pass "cipi ssh hardening high with no key on the cipi user: refused — it would lock everybody out" || fail "raise no key: rc=${rc} ${o}"
low_server
o=$(HR 'ssh_command hardening high' <<< "n"); rc=$?
[[ $rc -eq 0 && "$o" == *"SSH hardening → high"*"Keep this session open, and try a new one"*"Nothing changed"* ]] && cmp -s "$RL/etc/ssh/sshd_config" "$H/sshd_config" && ! ls "$H"/sshd_config.* >/dev/null 2>&1 \
    && pass "…with a key: what will change is said, then asked — n changes nothing and leaves no file behind" || fail "raise declined: rc=${rc} ${o} $(ls "$H")"
o=$(HR 'ssh_command hardening high --yes'); rc=$?
# The settings of the global part, whatever their order (the installer writes them in the order of a bash hash).
settings() { sed '/^# >>> cipi ssh apps/,$d' "$1" | grep -vE '^[[:space:]]*(#|$)' | sort; }
[[ $rc -eq 0 && "$o" == *"SSH hardening: high — root login and passwords are off"* && "$(settings "$H/sshd_config")" == "$(settings "$RH/etc/ssh/sshd_config")" ]] \
    && cmp -s <(sed -n '/^# >>> cipi ssh apps/,$p' "$H/sshd_config") <(sed -n '/^# >>> cipi ssh apps/,$p' "$RH/etc/ssh/sshd_config") \
    && pass "cipi ssh hardening high --yes on a low server: its sshd_config has the settings the installer leaves with high — every one, and no other — and the same section for app users" || fail "raise: rc=${rc} ${o} $(diff <(settings "$H/sshd_config") <(settings "$RH/etc/ssh/sshd_config") | head -8)"
[[ "$(jq -c . "${TMP}/cfg/server.json")" == '{"ssh_hardening":"high","db_root_password":"keep"}' ]] && grep -qx 'systemctl reload ssh' "$H/calls" && ! grep -q restart "$H/calls" && cmp -s "$H/sshd_config.bak.1700000000" "$RL/etc/ssh/sshd_config" 2>/dev/null \
    || { [[ "$(jq -r .ssh_hardening "${TMP}/cfg/server.json")" == "high" ]] && grep -qx 'systemctl reload ssh' "$H/calls" && ! grep -q restart "$H/calls" && [[ "$(ls "$H"/sshd_config.bak.* | wc -l)" == 1 ]] && cmp -s "$(ls "$H"/sshd_config.bak.*)" "$RL/etc/ssh/sshd_config"; } \
    && pass "…the level on record follows, the file it replaced is kept beside it, and sshd is reloaded — not restarted: open sessions stay" || fail "raise bookkeeping: $(cat "${TMP}/cfg/server.json") $(cat "$H/calls") $(ls "$H")"
[[ "$o" == *"Root keeps the password it had, which Cipi does not know"*"cipi reset root-password"* ]] && pass "…root's password is still the operator's: said, with the command that makes one Cipi keeps" || fail "raise root hint: ${o}"
grep -q 'SSH HARDENING: high' "${TMP}/actions" && pass "…and it is in Cipi's log" || fail "raise log"
o=$(HR 'ssh_command hardening high --yes'); [[ "$o" == *"SSH hardening is high already"* ]] && [[ "$(ls "$H"/sshd_config.bak.* | wc -l)" == 1 ]] && pass "…again: already high, nothing rewritten" || fail "raise twice: ${o}"
j=$(HR 'ssh_command hardening --json'); jq -e '.level == "high" and .enforced == true and .permit_root_login == "no" and .password_authentication == "no" and .allow_groups == ["cipi-ssh","cipi-apps"]' <<< "$j" >/dev/null && pass "…and the status says high, enforced" || fail "status after: ${j}"
# The rules for app users are a Match section: what is inside is not global.
low_server; o=$(HR 'ssh_command hardening high --yes')
[[ "$(sed -n '/^# >>> cipi ssh apps/,$p' "$H/sshd_config")" == "$(sed -n '/^# >>> cipi ssh apps/,$p' "$RL/etc/ssh/sshd_config")" ]] && grep -q '^    PasswordAuthentication yes$' "$H/sshd_config" \
    && pass "the Match section for app users is copied as it is: PasswordAuthentication yes inside it stays theirs" || fail "match section rewritten"
# A file of the operator's with none of the settings and a Match of its own.
printf 'Port 22\nAllowUsers root admin\nUsePAM yes\n\nMatch User backup\n    PasswordAuthentication yes\n    AllowGroups nothing\n' > "$H/sshd_config"; cp "$H/sshd_config" "$H/orig"; rm -f "$H"/sshd_config.bak.*
echo '{"ssh_hardening":"low"}' > "${TMP}/cfg/server.json"
o=$(HR 'ssh_command hardening high --yes'); rc=$?
a=$(grep -n '^AllowGroups cipi-ssh cipi-apps$' "$H/sshd_config" | cut -d: -f1); b=$(grep -n '^Match User backup$' "$H/sshd_config" | cut -d: -f1)
[[ $rc -eq 0 && -n "$a" && "$a" -lt "$b" ]] && ! grep -q '^AllowUsers' "$H/sshd_config" && [[ "$(sed -n '/^Match User backup$/,$p' "$H/sshd_config")" == "$(sed -n '/^Match User backup$/,$p' "$H/orig")" ]] \
    && pass "settings the file does not have are written before its first Match — after it they would belong to that Match — and the Match is left alone" || fail "insert before match: rc=${rc} ${o} $(cat "$H/sshd_config")"
# A drop-in that says otherwise is read first.
low_server; echo 'PasswordAuthentication yes' > "$H/dropin/50-cloud-init.conf"
o=$(HR 'ssh_command hardening high --yes'); rc=$?
[[ $rc -ne 0 && "$o" == *"sshd would not apply it: a setting read before"*"nothing changed"* ]] && cmp -s "$RL/etc/ssh/sshd_config" "$H/sshd_config" && [[ "$(jq -r .ssh_hardening "${TMP}/cfg/server.json")" == "low" ]] && ! ls "$H"/sshd_config.?* >/dev/null 2>&1 \
    && pass "a file read before sshd_config that keeps passwords on: the level is not raised on paper only — refused, nothing changed, told where to look" || fail "drop-in: rc=${rc} ${o} $(ls "$H")"
low_server; echo 'BROKEN' >> "$H/sshd_config"; cp "$H/sshd_config" "$H/orig"
o=$(HR 'ssh_command hardening high --yes'); rc=$?
[[ $rc -ne 0 && "$o" == *"sshd rejected the new configuration — nothing changed"* ]] && cmp -s "$H/orig" "$H/sshd_config" && pass "a configuration sshd rejects is not put in place" || fail "sshd -t: rc=${rc} ${o}"
low_server; o=$(HR 'ssh_command hardening high --yes' ); echo 'PermitRootLogin yes' > "$H/dropin/99-later.conf"
o=$(HR 'ssh_command hardening'); [[ "$o" == *"Level            high"*"The level on record is high and sshd applies less"*"cipi ssh hardening high"* ]] && pass "a high server whose sshd was loosened by hand afterwards: the status says so" || fail "drift: ${o}"
rm -f "$H/dropin"/*.conf
echo '{}' > "${TMP}/cfg/server.json"; [[ "$(HR '_ssh_hardening_level')" == "high" ]] && echo '{"ssh_hardening":"whatever"}' > "${TMP}/cfg/server.json" && [[ "$(HR '_ssh_hardening_level')" == "high" ]] \
    && pass "a server with no level on record (installed before the question), or a value that is not one: high" || fail "level default"
o=$(HR 'ssh_command bogus'); [[ "$o" == *"list add remove rename apps hardening"* ]] && pass "cipi ssh <unknown> names it" || fail "ssh usage: ${o}"
grep -q 'hardening) sub="high --json"' "${LIB}/completion.sh" && grep -q 'sub="list add remove rename apps hardening port"' "${LIB}/completion.sh" && grep -q 'sub="domain ip"' "${LIB}/completion.sh" && pass "completion: cipi ssh hardening, cipi server ip" || fail "completion"
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
C="${TMP}/c"; mkdir -p "${C}/cfg" "${C}/log"; cp -r "${LIB}" "${C}/lib"; echo 5.25.0 > "${C}/cfg/version"
sed -e "s#/opt/cipi/lib#${C}/lib#; s#\"/etc/cipi\"#\"${C}/cfg\"#; s#\"/var/log/cipi\"#\"${C}/log\"#" "${ROOT}/cipi" > "${C}/cipi"
o=$(PATH="${B}:${PATH}" bash "${C}/cipi" help ssh 2>&1 | plain)
[[ "$o" == *"cipi ssh hardening [--json]"*"cipi ssh hardening high"*"It is raised, never lowered."* ]] && pass "cipi help ssh has it" || fail "help ssh: ${o:0:300}"
o=$(PATH="${B}:${PATH}" bash "${C}/cipi" help server 2>&1 | plain)
[[ "$o" == *"cipi server ip [--json]"*"cipi server ip <address>|auto"* ]] && pass "cipi help server has cipi server ip" || fail "help server: ${o:0:300}"
grep -q "This server was installed with SSH hardening 'low'" "${LIB}/compliance.sh" && pass "cipi compliance names a low server for what it is, beside the checks it fails" || fail "compliance note"
! grep -q 'ssh hardening' "${LIB}/cipi-api-sudoers.sh" && ! grep -q 'server ip' "${LIB}/cipi-api-sudoers.sh" && pass "neither is given to the panel: both are root's, on the server" || fail "sudoers has them"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
