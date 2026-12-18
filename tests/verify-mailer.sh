#!/bin/bash
# Cipi 6.0.0 — Cipi Mailer (cipi mailer): an SMTP service to send mail through.
# Against the real programs when they are installed here: the test starts a
# Postfix and an OpenDKIM of its own in a temporary folder (loopback only),
# signs in over TLS with swaks, and receives what is delivered in Postfix's
# own smtp-sink. mailer.sh, cipi-mailer.py and common.sh are real; DNS is a
# stand-in (a dig that answers from files), and so is the recipients' server.
# Run from repo root, as root: bash tests/verify-mailer.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
S="${TMP}/s"; LOGD="/var/log/cipi-mailer-test-$$"
SINKPID=""
cleanup() {
    [[ -f "$S/pf/main.cf" ]] && postfix -c "$S/pf" stop >/dev/null 2>&1
    pkill -f "opendkim -x $S/dkim/opendkim.conf" 2>/dev/null   # the one this test started: its own path
    [[ "$SINKPID" =~ ^[0-9]+$ ]] && kill "$SINKPID" 2>/dev/null
    rm -rf "${TMP:?}" "${LOGD:?}"
}
trap cleanup EXIT
echo "=== Cipi Mailer: cipi mailer ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in mailer.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "${LIB}/cipi-mailer.py" && pass "cipi-mailer.py parses" || fail "cipi-mailer.py"

echo "--- the command, the panel, the help"
grep -q 'mailer)     _maybe_cmd_help mailer' "${ROOT}/cipi" && grep -q '_help_cmd "cipi mailer domain add <domain>"' "${ROOT}/cipi" && grep -q '        mailer)' "${LIB}/completion.sh" && grep -q '^mailer_config|Services|' "${LIB}/notifications.sh" \
    && grep -qE 'for pyf in .*cipi-mailer\.py' "${LIB}/self-update.sh" && grep -qE 'for f in .*cipi-mailer\.py' "${ROOT}/setup.sh" && pass "cipi mailer is a command; help, completion, a trigger, its helper installed" || fail "registration"
grep -q '/usr/local/bin/cipi mailer domain \*, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi mailer relay \*, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -qE 'cipi mailer \*,|cipi mailer uninstall' "${LIB}/cipi-api-sudoers.sh" \
    && ! grep -E '\* [^,\\]' "${LIB}/cipi-api-sudoers.sh" | grep -q mailer && pass "the panel runs it — not uninstall, which is the server's shell" || fail "sudoers"

echo "--- the limits Postfix asks about (cipi-mailer.py policy)"
mkdir -p "$TMP/pol"; echo '{"users": {"news@example.test": 2}, "domains": {"example.test": 3}}' > "$TMP/pol/limits.json"
ask() { printf 'request=smtpd_access_policy\nprotocol_state=RCPT\nsasl_username=%s\nrecipient=x@dest.test\n\n' "$1" | python3 -I "${LIB}/cipi-mailer.py" policy "$TMP/pol/limits.json" "$TMP/pol/l.sqlite"; }
a1=$(ask news@example.test); a2=$(ask news@example.test); a3=$(ask news@example.test); b1=$(ask smtp@example.test); b2=$(ask smtp@example.test); c1=$(ask smtp@other.test); n1=$(ask "")
[[ "$a1$a2" == "action=DUNNOaction=DUNNO" && "$a3" == *"DEFER 4.7.1 Daily limit of 2 messages reached for news@example.test"* && "$b1" == "action=DUNNO" && "$b2" == *"Daily limit of 3 messages reached for example.test"* && "$c1" == "action=DUNNO" && "$n1" == "action=DUNNO" ]] \
    && pass "a user's limit, then its domain's — deferred until tomorrow, said; a domain without one, and a request without a user, go on" || fail "policy: $a3 / $b2"
[[ "$(python3 -I "${LIB}/cipi-mailer.py" usage "$TMP/pol/limits.json" "$TMP/pol/l.sqlite" | jq -c '[.users["news@example.test"], .domains["example.test"], .domains["other.test"]]')" == "[2,3,1]" ]] && pass "today's counts" || fail "usage"
echo '{broken' > "$TMP/pol/limits.json"; [[ "$(ask news@example.test)" == "action=DUNNO" ]] && pass "limits that cannot be read stop nothing" || fail "broken limits"

if ! command -v postfix >/dev/null 2>&1 || ! command -v opendkim >/dev/null 2>&1 || ! command -v saslpasswd2 >/dev/null 2>&1 || ! command -v swaks >/dev/null 2>&1 || ! command -v smtp-sink >/dev/null 2>&1 || [[ "$(id -u)" != 0 ]]; then
    echo "  (postfix, opendkim, sasl2-bin or swaks not here, or not root: the service itself is not run)"
    echo ""; echo "Result: ${PASS} passed, ${FAIL} failed"; [[ "$FAIL" -eq 0 ]]; exit $?
fi

chmod 755 "$TMP"; mkdir -p "$S/cfg" "$S/log" "$S/pf" "$S/dkim" "$S/data" "$S/queue" "$S/pfdata" "$S/sink" "$S/bin" "$S/dns" "$S/lib" "$LOGD"; chmod 755 "$S" "$S/pf" "$S/dkim" "$S/data" "$S/lib"
chown postfix "$S/pfdata" "$S/sink"; chown opendkim "$S/dkim"; chown nobody "$S/data"
echo '{}' > "$S/cfg/mailer.json"
# A dig that answers from files: $S/dns/<TYPE>_<name>.
printf '%s\n' '#!/bin/bash' 'a=("$@"); n=${#a[@]}; t="${a[n-2]}"; q="${a[n-1]}"; [[ "$t" == -x ]] && t=PTR' "f='$S/dns/'\"\${t}_\${q}\"; [[ -f \"\$f\" ]] && cat \"\$f\"; exit 0" > "$S/bin/dig"; chmod +x "$S/bin/dig"
(smtp-sink -u postfix -d "$S/sink/%Y%m%d-%H%M%S." 127.0.0.1:2626 20 >/dev/null 2>&1 &); sleep 0.5; SINKPID=$(pgrep -f "smtp-sink -u postfix -d $S/sink" | head -n 1)
EXTRA="queue_directory = $S/queue\ndata_directory = $S/pfdata\ncommand_directory = /usr/sbin\ndaemon_directory = /usr/lib/postfix/sbin\nmail_owner = postfix\nsetgid_group = postdrop\nrelayhost = [127.0.0.1]:2626"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" MAILER_PF='$S/pf' MAILER_DKIM='$S/dkim' MAILER_DKIM_CONF='$S/dkim/opendkim.conf' MAILER_SASLDB='$S/sasldb2' MAILER_DATA='$S/data'" \
    "export MAILER_LOG='$LOGD/mail.log' MAILER_BIND=127.0.0.1 MAILER_INTERFACES=127.0.0.1 MAILER_POLICY_USER=nobody MAILER_POLICY_PY='$S/lib/cipi-mailer.py' MAILER_PROBE=127.0.0.1 MAILER_PROBE_PORT=2626 MAILER_IP=203.0.113.10" \
    "export MAILER_STANDALONE=1 MAILER_NO_PACKAGES=1 MAILER_NO_FIREWALL=1 MAILER_NO_LE=1 MAILER_F2B='$S/f2b/none.conf' MAILER_DKIM_SOCKET='inet:8893@127.0.0.1' MAILER_MILTER='inet:127.0.0.1:8893' MAILER_DKIM_EXTRA='RequireSafeKeys false' MAILER_TEST_WAIT=2" \
    "export MAILER_PF_EXTRA='${EXTRA}' MAILER_BLOCKLISTS='zen.spamhaus.org bl.spamcop.net'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { echo \"\${3:-}|\$1\" >> '$S/notify.log'; }" \
    "source '${LIB}/mailer.sh'" '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
ml() { bash -c "$H mailer_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
mlj() { bash -c "$H mailer_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
signed() { [[ -n "${1:-}" ]] && grep -a -A3 '^DKIM-Signature:' "$1" | tr -d ' \t\n' | grep -q "a=rsa-sha256;c=relaxed/relaxed;d=example.test;s=${2};"; }   # <message> <selector>
send() {   # <port> <user> <password> <from> [swaks options…] → the server's last answer
    local port="$1" u="$2" p="$3" f="$4"; shift 4
    swaks --server 127.0.0.1 --port "$port" --to someone@dest.test --from "$f" --header "Subject: test" --body hello ${u:+--auth LOGIN --auth-user "$u" --auth-password "$p"} "$@" 2>&1 | grep -E '^<[~* -]+ [245][0-9]{2}|^\*\*\* ' | grep -v ' 221 ' | tail -n 1
}

echo "--- before it is installed"
jq -e '.installed == false and .enabled == false' <<< "$(mlj --json)" >/dev/null && [[ "$(ml)" == *"Cipi Mailer is not installed"*"cipi mailer check"* ]] && pass "status: not installed, and what to run first" || fail "status: $(mlj --json)"
j=$(mlj check --json); jq -e '(.server | map(select(.id == "port25"))[0].status == "ok") and (.server | map(select(.id == "hostname"))[0].status == "skip") and .ip == "203.0.113.10"' <<< "$j" >/dev/null && pass "check, first: port 25 out answers" || fail "check: $j"
o=$(bash -c "$H MAILER_PROBE_PORT=2699; mailer_command check" 2>&1); [[ "$o" == *"✗ Port 25 out"*"most likely blocking it"*"Ask the provider to open outbound port 25"*"or send through a relay"*"The port clients sign in on does not change this"* ]] \
    && pass "…and where it does not: said, with the two ways out — and that another port for clients changes nothing" || fail "port25 blocked: $o"
for bad in '--hostname=localhost' '--hostname=mail.example.test --port=25' '--hostname=mail.example.test --port=22' '--hostname=mail.example.test --port=587 --implicit=587' '--port=587'; do
    # shellcheck disable=SC2086
    o=$(ml install $bad); [[ "$o" == *"[ERROR]"* && ! -f "$S/pf/main.cf" ]] || fail "taken: install ${bad}: $o"
done; pass "install without a name, on port 25 or 22, or with one port twice: refused"
o=$(ml domain add example.test); [[ "$o" == *"Cipi Mailer is not installed"* ]] && pass "a domain before the service: said" || fail "domain early: $o"

echo "--- install, a domain, sending"
o=$(ml install --hostname=mail.example.test --port=2525 --implicit=4465)
[[ "$o" == *"Cipi Mailer is ready: mail.example.test, port 2525 and 4465"* ]] && postfix -c "$S/pf" status >/dev/null 2>&1 && grep -q '^127.0.0.1:2525 inet n - n - - smtpd' "$S/pf/master.cf" && grep -q 'smtpd_tls_wrappermode=yes' "$S/pf/master.cf" \
    && ! grep -qE '^(smtp|25|[0-9.]*:25) +inet' "$S/pf/master.cf" && grep -qx 'authorized_submit_users = root' "$S/pf/main.cf" && grep -qx 'mydestination =' "$S/pf/main.cf" && pass "install: Postfix running on the two ports asked — nothing on 25, no mailbox, and only root may hand it mail without signing in" || fail "install: $o"
o=$(ml domain add example.test --limit=6); PW=$(sed -n 's/.*Password: \([A-Za-z0-9]*\).*/\1/p' <<< "$o" | head -n 1)
[[ "$o" == *"'example.test' can send through this server"*"example.test.  TXT  v=spf1 ip4:203.0.113.10 ~all"*"cipi._domainkey.example.test.  TXT  v=DKIM1; k=rsa; p=MII"*"_dmarc.example.test.  TXT  v=DMARC1; p=none"*"User: smtp@example.test"*"MAIL_PORT=2525"* && ${#PW} == 32 ]] \
    && [[ "$(stat -c %a "$S/dkim/keys/example.test/cipi.private")" == 600 ]] && grep -qx '@example.test smtp@example.test' "$S/pf/cipi-sender-login" && pass "domain add: a DKIM key, the user smtp@<domain> with a password shown once, the three DNS records to publish, the lines for a Laravel .env" || fail "domain add: $o"
! grep -rq "$PW" "$S/cfg" "$S/actions.log" "$S/notify.log" 2>/dev/null && pass "the password is in no record, log or notification of Cipi's" || fail "password kept"
r=$(send 2525 smtp@example.test "$PW" hello@example.test --tls); sleep 1.5; M=$(ls "$S/sink"/* 2>/dev/null | head -n 1)
[[ "$r" == *"250 2.0.0 Ok: queued"* && -n "$M" ]] && signed "$M" cipi && grep -aq '^From: hello@example.test' "$M" \
    && pass "a message sent with the user, its password and STARTTLS on the port chosen: taken, signed for the domain (DKIM, d=example.test), delivered" || fail "send: $r / $(ls "$S/sink" | wc -l) / $(tail -3 "$LOGD/mail.log" 2>/dev/null)"
! grep -aqi 'smtp@example.test\|Authenticated sender' "$M" && pass "the message does not carry the name of the user that signed in" || fail "auth header"
r=$(send 4465 smtp@example.test "$PW" hello@example.test --tlsc); [[ "$r" == *"250 2.0.0 Ok: queued"* ]] && pass "…and on the other port, with TLS from the first byte" || fail "implicit TLS: $r"
r=$(send 2525 smtp@example.test "$PW" boss@other.test --tls); [[ "$r" == *"553 5.7.1 <boss@other.test>: Sender address rejected: not owned by user smtp@example.test"* ]] && pass "an address of another domain as sender: refused" || fail "wrong sender: $r"
r=$(send 2525 smtp@example.test "wrong-password" hello@example.test --tls); [[ "$r" == *"No authentication type succeeded"* || "$r" == *"535"* ]] && pass "a wrong password: refused" || fail "wrong password: $r"
r=$(send 2525 "" "" hello@example.test --tls); [[ "$r" == *"554 5.7.1"*"Access denied"* ]] && pass "without signing in: refused — it relays for nobody" || fail "no auth: $r"
r=$(send 2525 smtp@example.test "$PW" hello@example.test); [[ "$r" == *"Host did not advertise authentication"* ]] && pass "without TLS a password is not even asked for" || fail "no tls: $r"
r=$(swaks --server 127.0.0.1 --port 25 --to x@dest.test --from hello@example.test 2>&1 | grep -c 'Connection refused\|Error connecting' || true); [[ "$r" -ge 1 ]] && pass "port 25 answers nobody" || fail "port 25 open"

echo "--- users, limits"
o=$(ml user add news@example.test --limit=1); PN=$(sed -n 's/.*Password: \([A-Za-z0-9]*\).*/\1/p' <<< "$o" | head -n 1)
[[ "$o" == *"'news@example.test' can sign in"* ]] && grep -qx '@example.test news@example.test,smtp@example.test' "$S/pf/cipi-sender-login" && pass "user add: another user of the domain, a limit of its own" || fail "user add: $o"
r1=$(send 2525 news@example.test "$PN" news@example.test --tls); r2=$(send 2525 news@example.test "$PN" news@example.test --tls)
[[ "$r1" == *"250 2.0.0 Ok"* && "$r2" == *"45"[01]" 4.7.1"*"Daily limit of 1 messages reached for news@example.test"* ]] && pass "its second message of the day is deferred, with why — by Postfix itself, asking Cipi's limits" || fail "user limit: $r1 / $r2"
for _ in 1 2 3; do send 2525 smtp@example.test "$PW" hello@example.test --tls >/dev/null; done; r=$(send 2525 smtp@example.test "$PW" hello@example.test --tls)
[[ "$r" == *"Daily limit of 6 messages reached for example.test"* ]] && jq -e '.domains[0] | .domain == "example.test" and .limit == 6 and .sent_today == 6 and (.users | length == 2)' <<< "$(mlj domain list --json)" >/dev/null && pass "and the domain's limit holds for all its users together; domain list says today's count" || fail "domain limit: $r / $(mlj domain list --json)"
o=$(ml domain limit example.test none); r=$(send 2525 smtp@example.test "$PW" hello@example.test --tls); [[ "$r" == *"250 2.0.0 Ok"* ]] && pass "domain limit none: it sends again, without a restart" || fail "limit none: $r"
j=$(mlj user password smtp@example.test --json); PW2=$(jq -r '.password' <<< "$j"); r1=$(send 2525 smtp@example.test "$PW" hello@example.test --tls); r2=$(send 2525 smtp@example.test "$PW2" hello@example.test --tls)
jq -e '.user == "smtp@example.test" and .host == "mail.example.test" and .port == 2525 and .implicit == 4465' <<< "$j" >/dev/null && [[ "$r1" != *"250 2.0.0"* && "$r2" == *"250 2.0.0 Ok"* ]] && pass "user password: a new one, and the old one no longer opens" || fail "password: $r1 / $r2"
o=$(ml user add x@nodomain.test); o2=$(ml user remove news@example.test); r=$(send 2525 news@example.test "$PN" news@example.test --tls)
[[ "$o" == *"'nodomain.test' is not a domain of this service"* && "$o2" == *"can no longer sign in"* && "$r" != *"250 2.0.0"* ]] \
    && pass "a user of a domain that is not here: refused; a user removed no longer signs in" || fail "user remove: $o / $r"

echo "--- DNS and the server, checked"
j=$(mlj check --json); jq -e '.ready == false and (.domains["example.test"] | map({(.id): .status}) | add == {spf: "fail", dkim: "fail", dmarc: "warn", mx: "warn"}) and (.server | map({(.id): .status}) | add | .hostname == "fail" and .ptr == "fail" and .tls == "warn" and .blocklist == "ok")' <<< "$j" >/dev/null \
    && pass "check, with nothing in DNS: SPF and DKIM missing, no DMARC, no reverse DNS, a certificate signed by itself — each with what to publish" || fail "check empty: $(jq -c '{d: .domains, s: [.server[] | {id, status}]}' <<< "$j")"
PUB=$(jq -r '.domains["example.test"][] | select(.id == "dkim") | .record.value' <<< "$j")
echo '"v=spf1 ip4:203.0.113.10 ~all"' > "$S/dns/TXT_example.test"; echo "\"${PUB:0:200}\" \"${PUB:200}\"" > "$S/dns/TXT_cipi._domainkey.example.test"; echo '"v=DMARC1; p=quarantine"' > "$S/dns/TXT__dmarc.example.test"; echo '10 mx.example.test.' > "$S/dns/MX_example.test"
echo '203.0.113.10' > "$S/dns/A_mail.example.test"; echo 'mail.example.test.' > "$S/dns/PTR_203.0.113.10"; echo '127.255.255.254' > "$S/dns/A_10.113.0.203.zen.spamhaus.org"
j=$(mlj check --json); jq -e '(.domains["example.test"] | all(.status == "ok")) and (.server | map({(.id): .status}) | add | .hostname == "ok" and .ptr == "ok" and .blocklist == "ok" and .port25 == "ok") and ([.server[] | select(.id == "blocklist")][0].detail | test("zen.spamhaus.org would not answer"))' <<< "$j" >/dev/null \
    && pass "with the records published — the DKIM key split in two strings, as DNS does: all there; reverse DNS comes back to the same name; a list that refuses the resolver is not read as a listing" || fail "check full: $(jq -c '{d: [.domains[][] | {id, status}], s: [.server[] | {id, status, detail}]}' <<< "$j")"
echo '127.0.0.2' > "$S/dns/A_10.113.0.203.bl.spamcop.net"; echo 'other.host.test.' > "$S/dns/PTR_203.0.113.10"; echo '"v=spf1 include:_spf.google.com ~all"' > "$S/dns/TXT_example.test"; echo '"v=DKIM1; k=rsa; p=MIIBsomeoneelseskey"' > "$S/dns/TXT_cipi._domainkey.example.test"
o=$(ml check); [[ "$o" == *"! Reverse DNS"*"is other.host.test, not mail.example.test"*"✗ Blocklists"*"listed on bl.spamcop.net"*"! SPF"*"this server (203.0.113.10) is not named in it: add ip4:203.0.113.10 to it — one SPF record, not two"*"✗ DKIM"*"holds another key"* ]] \
    && pass "an address on a blocklist, a reverse DNS of another name, an SPF that does not name this server, a DKIM record with another key: each said" || fail "check bad: $o"
jq -e '.domain == "example.test" and .selector == "cipi" and .ready == false and (.records | length == 4) and (.users == ["smtp@example.test"])' <<< "$(mlj domain show example.test --json)" >/dev/null && pass "domain show --json: its records, each with its state" || fail "domain show"

echo "--- the log, the queue, a test message"
j=$(mlj log --json); jq -e '.totals.sent >= 8 and .domains["example.test"].sent >= 8 and (.deliveries[0] | .status == "sent" and .to == "someone@dest.test" and .domain == "example.test" and (.user | test("@example.test$")) and .dsn == "2.0.0" and .at > 0) and ([.deliveries[] | keys[]] | index("subject") == null)' <<< "$j" >/dev/null \
    && pass "log --json: who sent to whom and how it ended, totals by domain — no subject, no body" || fail "log: $(jq -c '{t: .totals, d: .deliveries[0]}' <<< "$j")"
jq -e '.count == 0 and .messages == []' <<< "$(mlj queue --json)" >/dev/null && [[ "$(ml queue)" == *"The queue is empty"* ]] && pass "queue: empty" || fail "queue: $(mlj queue --json)"
rm -f "$S/sink"/*; o=$(ml test hello@example.test you@elsewhere.test); sleep 1; M=$(ls "$S/sink"/* 2>/dev/null | head -n 1)
[[ "$o" == *"Delivered to you@elsewhere.test's server"*"dkim=pass, spf=pass, dmarc=pass"* && -n "$M" ]] && signed "$M" cipi && pass "test <from> <to>: a message through the same signing and delivery, and how it ended" || fail "test: $o"
o=$(ml test hello@notmine.test you@elsewhere.test); [[ "$o" == *"cipi mailer test hello@<a domain of this service>"* ]] && pass "a test from a domain that is not here: refused" || fail "test bad: $o"
jq -e '.installed and .enabled and .running and .hostname == "mail.example.test" and .port == 2525 and .implicit == 4465 and .domains == 1 and .users == 1 and .relay == null and .sent_today >= 7' <<< "$(mlj --json)" >/dev/null && pass "status --json" || fail "status: $(mlj --json)"

echo "--- another port, a relay, a new key"
o=$(ml port 2587 --implicit=off); r1=$(send 2587 smtp@example.test "$PW2" hello@example.test --tls); r2=$(swaks --server 127.0.0.1 --port 2525 --to x@dest.test --from hello@example.test 2>&1 | grep -c 'Connection refused\|Error connecting' || true)
[[ "$o" == *"Clients sign in on port 2587 — the old one is closed"*"mail still leaves on their port 25"* && "$r1" == *"250 2.0.0 Ok"* && "$r2" -ge 1 ]] && ! grep -q wrappermode "$S/pf/master.cf" && pass "port <n>: clients sign in on the new one, the old ones are closed — and it says this is the way in, not the way out" || fail "port: $o / $r1"
o=$(ml port 25); [[ "$o" == *"not 22, 25, 80, 443"* ]] && pass "port 25 as the sign-in port: refused" || fail "port 25: $o"
o=$(printf 'relay-secret-1\n' | bash -c "$H mailer_command relay smtp.relay.test --port=2525 --user=apikey --password-stdin" 2>&1)
[[ "$o" == *"Mail leaves through smtp.relay.test:2525, signed here first"*"SPF has to name what smtp.relay.test says"* ]] && grep -qx 'relayhost = \[smtp.relay.test\]:2525' "$S/pf/main.cf" && grep -qx 'smtp_tls_security_level = encrypt' "$S/pf/main.cf" \
    && [[ "$(stat -c %a "$S/pf/cipi-relay-pass")" == 600 && "$(cat "$S/pf/cipi-relay-pass")" == "[smtp.relay.test]:2525 apikey:relay-secret-1" ]] && ! grep -rq 'relay-secret-1' "$S/cfg" "$S/actions.log" \
    && jq -e '.relay == {host: "smtp.relay.test", port: 2525, user: "apikey"}' <<< "$(mlj --json)" >/dev/null && pass "relay: mail leaves through another server, over TLS; its password read from standard input, kept in one file of root's, in no record" || fail "relay: $o"
j=$(mlj check --json); jq -e '([.server[] | select(.id == "port25")][0].status == "skip") and ([.domains["example.test"][] | select(.id == "spf")][0] | .status == "warn" and (.detail | test("smtp.relay.test")))' <<< "$j" >/dev/null && pass "check with a relay: port 25 is not needed, and SPF is the relay's to say" || fail "check relay"
o=$(ml relay smtp.relay.test --user=apikey); [[ "$o" == *"No password given"* ]] && o=$(ml relay off) && [[ "$o" == *"leaves from this server itself again"* ]] && ! grep -q '^relayhost = \[smtp.relay.test\]' "$S/pf/main.cf" && [[ ! -s "$S/pf/cipi-relay-pass" ]] && pass "relay without a password: refused; relay off: gone, the password with it" || fail "relay off: $o"
echo '"v=spf1 ip4:203.0.113.10 ~all"' > "$S/dns/TXT_example.test"; o=$(ml domain rotate example.test); SEL=$(jq -r '.domains["example.test"].selector' "$S/cfg/mailer.json")
rm -f "$S/sink"/*; r=$(send 2587 smtp@example.test "$PW2" hello@example.test --tls); sleep 1.5; M=$(ls "$S/sink"/* 2>/dev/null | head -n 1)
[[ "$o" == *"signed with a new key (${SEL})"*"the old one (cipi._domainkey) can go in a few days"*"${SEL}._domainkey.example.test.  TXT"* && "$SEL" != cipi && -n "$M" ]] && signed "$M" "$SEL" && pass "domain rotate: a new DKIM key under a new selector, signing at once; the old record can stay while mail on its way is checked" || fail "rotate: $o / $r / $(grep -a -A3 '^DKIM-Signature' "${M:-/dev/null}" | head -3 | tr -d '\n') / $(tail -n 3 "$LOGD/mail.log")"
j=$(mlj domain add panel.example.test --limit=50 --json); j2=$(mlj domain rotate panel.example.test --json)
jq -e '.domain == "panel.example.test" and .selector == "cipi" and .limit == 50 and ([.records[].id] | index("dkim") != null) and .user.user == "smtp@panel.example.test" and (.user.password | length >= 20) and (.user.port | type == "number")' <<< "$j" >/dev/null \
    && jq -e '.selector as $s | .previous_selector == "cipi" and ($s | test("^c[0-9]{8}")) and ([.records[] | select(.id == "dkim")][0].record.name | startswith($s + "._domainkey."))' <<< "$j2" >/dev/null \
    && ! grep -q "$(jq -r '.user.password' <<< "$j")" "$S/cfg/mailer.json" "$S/actions.log" 2>/dev/null && ml domain remove panel.example.test --yes >/dev/null \
    && pass "domain add --json and rotate --json: the records to publish and, once, the first user's credentials — what the panel shows and nothing keeps" || fail "domain json: $j / $j2"

echo "--- off, on, removed"
o=$(ml off); r=$(swaks --server 127.0.0.1 --port 2587 --to x@dest.test --from hello@example.test 2>&1 | grep -c 'Connection refused\|Error connecting' || true)
[[ "$o" == *"takes no mail: its ports are closed"* && "$r" -ge 1 ]] && jq -e '.enabled == false and .domains == 1' <<< "$(mlj --json)" >/dev/null && o=$(ml on) && r=$(send 2587 smtp@example.test "$PW2" hello@example.test --tls) && [[ "$r" == *"250 2.0.0 Ok"* ]] && pass "off closes its ports and keeps everything; on opens them" || fail "off/on: $o / $r"
o1=$(ml domain remove example.test); o=$(ml domain remove example.test --yes); r=$(send 2587 smtp@example.test "$PW2" hello@example.test --tls)
[[ "$o1" == *"--yes to go ahead"* && "$o" == *"'example.test' is removed"* && "$r" != *"250 2.0.0"* && ! -d "$S/dkim/keys/example.test" ]] \
    && pass "domain remove waits for --yes; then its users no longer sign in and its key is gone" || fail "domain remove: $o / $r"
o1=$(ml uninstall); o=$(ml uninstall --yes); [[ "$o1" == *"--yes to go ahead"* && "$o" == *"Cipi Mailer is removed"* ]] && ! postfix -c "$S/pf" status >/dev/null 2>&1 && [[ ! -f "$S/sasldb2" && ! -d "$S/data" ]] && jq -e '.installed == false' <<< "$(mlj --json)" >/dev/null \
    && pass "uninstall waits for --yes; then nothing is left running, no user, no key" || fail "uninstall: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
