#!/bin/bash
# Cipi 6.0.1 — how long `cipi mailer check` may take.
# The panel's Mailer section reads it: in 6.0.0 the probe of port 25 had no
# limit on connecting (a provider that drops the port left it waiting about
# two minutes), and every DNS question waited for the one before.
# Here DNS answers in one second each (a dig that answers from files, after a
# pause) and the "mail server" accepts and says nothing, or is not there.
# mailer.sh and common.sh are real. Run from repo root: bash tests/verify-mailer-check.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
SILENT=""
cleanup() { [[ "$SILENT" =~ ^[0-9]+$ ]] && kill "$SILENT" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Cipi Mailer: cipi mailer check, in a few seconds ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v timeout >/dev/null 2>&1 || { echo "  (timeout not installed)"; exit 1; }

mkdir -p "$TMP/bin" "$TMP/cfg" "$TMP/dns"
# A dig that takes a second, then answers from files: $TMP/dns/<TYPE>_<name>.
printf '%s\n' '#!/bin/bash' 'sleep 1; a=("$@"); n=${#a[@]}; t="${a[n-2]}"; q="${a[n-1]}"; [[ "$t" == -x ]] && t=PTR' \
    "f='$TMP/dns/'\"\${t}_\${q}\"; [[ -f \"\$f\" ]] && cat \"\$f\"; exit 0" > "$TMP/bin/dig"
chmod +x "$TMP/bin/dig"
echo '{"hostname":"mail.example.test","enabled":true,"domains":{"example.test":{"selector":"cipi"}}}' > "$TMP/cfg/mailer.json"
echo '203.0.113.10' > "$TMP/dns/A_mail.example.test"; echo 'mail.example.test.' > "$TMP/dns/PTR_203.0.113.10"
echo '"v=spf1 ip4:203.0.113.10 ~all"' > "$TMP/dns/TXT_example.test"

# A port that accepts a connection and never says anything.
PORT=$((20000 + RANDOM % 20000))
python3 -I -c 'import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(5); held = []
while True:
    held.append(s.accept()); time.sleep(0.1)' "$PORT" &
SILENT=$!
sleep 0.5

mkdir -p "$TMP/tmpdir"
# mktemp -d in mailer.sh makes its folders here: looking at the whole of /tmp
# counted the folders of other tests running at the same time.
H="export TMPDIR='$TMP/tmpdir' CIPI_LIB='$LIB' CIPI_CONFIG='$TMP/cfg' PATH='$TMP/bin:'\"\$PATH\" MAILER_PROBE=127.0.0.1 MAILER_IP=203.0.113.10 MAILER_PROBE_SECS=3 MAILER_BLOCKLISTS='a.test b.test c.test';"
H+=" RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=; source '$LIB/common.sh' 2>/dev/null;"
H+=" vault_read() { cat '$TMP/cfg/'\"\$1\" 2>/dev/null || echo '{}'; };"
H+=" source '$LIB/mailer.sh'; _ml_cert() { echo /nonexistent x letsencrypt; };"
H+=" set -euo pipefail;"   # as the cipi binary runs every command
seconds() { awk -v a="$1" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }'; }

echo "--- a server whose port 25 answers nothing"
t=$(date +%s.%N); j=$(bash -c "$H MAILER_PROBE_PORT=$PORT; mailer_command check --json" 2>/dev/null < /dev/null); e=$(seconds "$t")
jq -e '(.server | map({(.id): .status}) | add) as $s | $s.port25 == "fail" and $s.hostname == "ok" and $s.ptr == "ok" and $s.blocklist == "ok"' <<< "$j" >/dev/null \
    && pass "port 25 fails; its name, reverse DNS and blocklists are read all the same" || fail "rows: $(jq -c '.server' <<< "$j")"
awk -v e="$e" 'BEGIN { exit !(e < 6) }' \
    && pass "${e} s: the probe (3 s at most) and the nine lookups of a second each, side by side — 6.0.0 took 17 s here" || fail "took ${e} s"
jq -e '.server[0].id == "port25" and (.server[0].detail | test("in 3 s"))' <<< "$j" >/dev/null \
    && pass "port 25 is still the first row, and says how long it was waited for" || fail "order: $(jq -c '[.server[] | .id]' <<< "$j")"
jq -e '.domains["example.test"] | (map(.id) == ["spf","dkim","dmarc","mx"]) and (.[0].status == "ok")' <<< "$j" >/dev/null \
    && pass "a domain's records, in their order, each read from its own answer" || fail "domain: $(jq -c '.domains' <<< "$j")"

echo "--- a server whose port 25 is closed"
t=$(date +%s.%N); j=$(bash -c "$H MAILER_PROBE_PORT=$((PORT + 1)); mailer_command check --json" 2>/dev/null < /dev/null); e=$(seconds "$t")
jq -e '.server[0].status == "fail"' <<< "$j" >/dev/null && awk -v e="$e" 'BEGIN { exit !(e < 6) }' \
    && pass "fails, in ${e} s" || fail "closed port: ${e} s, $(jq -c '.server[0]' <<< "$j")"

echo "--- through a relay"
echo '{"hostname":"mail.example.test","enabled":true,"relay":{"host":"smtp.relay.test"},"domains":{}}' > "$TMP/cfg/mailer.json"
j=$(bash -c "$H MAILER_PROBE_PORT=$PORT; mailer_command check --json" 2>/dev/null < /dev/null)
jq -e '.server[0] | .status == "skip" and (.detail | test("smtp.relay.test"))' <<< "$j" >/dev/null \
    && pass "port 25 is not probed: the relay is named" || fail "relay: $(jq -c '.server[0]' <<< "$j")"

echo "--- nothing left behind"
left=$(find "$TMP/tmpdir" -mindepth 1 -maxdepth 1 -type d | wc -l)
[[ "$left" -eq 0 ]] && pass "the answers' folders are gone" || fail "${left} temporary folder(s) left"

echo ""; echo "Result: ${PASS} passed, ${FAIL} failed"; [[ "$FAIL" -eq 0 ]]
