#!/bin/bash
# Cipi 6.0.0 — log forwarding (cipi logs forward): the server's and the apps'
# logs copied to a syslog server as they are written.
# logforward.sh and common.sh are real. With rsyslog installed, the
# configuration Cipi writes is checked by rsyslogd itself, and then a real
# rsyslogd follows the files and sends to a TCP listener of the test: what
# arrives is read back. systemctl is a stand-in.
# Run from repo root: bash tests/verify-logforward.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
RS_PID=""; LS_PID=""
cleanup() { [[ -n "$RS_PID" ]] && kill "$RS_PID" 2>/dev/null; [[ -n "$LS_PID" ]] && kill "$LS_PID" 2>/dev/null; sleep 0.2; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Log forwarding: cipi logs forward ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in logforward.sh app.sh completion.sh cipi-api-sudoers.sh notifications.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

S="${TMP}/s"; mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/rs" "$S/logs/shop" "$S/logs/blog" "$S/home/shop/shared/storage/logs" "$S/spool" "$S/t"
echo '{"shop":{"domain":"shop.test"},"blog":{"domain":"blog.test","custom":true,"framework":"wordpress"}}' > "$S/cfg/apps.json"
printf '%s\n' '#!/bin/bash' "echo \"\$*\" >> '$S/systemctl.log'" 'exit 0' > "$S/bin/systemctl"; chmod +x "$S/bin/systemctl"
HAVE_RS=$(command -v rsyslogd 2>/dev/null || true)
[[ -n "$HAVE_RS" ]] || { printf '%s\n' '#!/bin/bash' 'exit 0' > "$S/bin/rsyslogd"; chmod +x "$S/bin/rsyslogd"; }
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export LOGFWD_CONF='$S/rs/60-cipi-forward.conf' LOGFWD_STATE='$S/cfg/logforward.json' LOGFWD_LOG_ROOT='$S/logs' LOGFWD_HOME_ROOT='$S/home' LOGFWD_TEST_FILE='$S/t/forward-test.log' LOGFWD_SPOOL='$S/spool' LOGFWD_CHECK_FILE='$S/rs/check.conf' LOGFWD_SKIP_TLS_CHECK=1" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { echo \"\${3:-}|\$1\" >> '$S/notify.log'; }" \
    "source '${LIB}/logforward.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
lg() { bash -c "$H logs_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
lgj() { bash -c "$H logs_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
C="$S/rs/60-cipi-forward.conf"
# What the server's own rsyslog.conf gives every drop-in: a working directory. Then Cipi's file.
printf '%s\n' "global(workDirectory=\"$S/spool\")" "include(file=\"$C\" mode=\"optional\")" > "$S/rs/check.conf"

echo "--- off, the settings"
jq -e '.enabled == false and .host == null and .following == []' <<< "$(lgj forward --json)" >/dev/null && [[ "$(lg forward)" == *"Off: the logs stay on this server"* ]] && pass "status: off" || fail "status: $(lgj forward --json)"
o=$(lg forward test); [[ "$o" == *"Logs are not forwarded"* ]] && pass "test while off: said" || fail "test off: $o"
for bad in 'syslog' 'syslog bad_host!' 'syslog "a b"' 'syslog logs.example.test --port=0' 'syslog logs.example.test --port=70000' 'syslog logs.example.test --protocol=sctp' 'syslog logs.example.test --tls --protocol=udp' 'syslog logs.example.test --apps=nope' 'syslog logs.example.test --system=maybe'; do
    o=$(bash -c "$H logs_command forward $bad" 2>&1 < /dev/null); [[ "$o" == *"[ERROR]"* && ! -f "$C" ]] || fail "taken: forward ${bad}: $o"
done
o=$(lg forward syslog 'x")action(type="omfile"'); [[ "$o" == *"is not a host name or an address"* && ! -f "$C" ]] || fail "configuration taken as a host: $o"
pass "no host, a host that is not one (or is configuration), a port out of range, another protocol, TLS over UDP, an app that is not there: refused, nothing written"

echo "--- syslog <host>"
o=$(lg forward syslog 127.0.0.1 --port="$PORT")
[[ "$o" == *"Logs are forwarded to 127.0.0.1:${PORT} (tcp): 2 app(s), and the server's own syslog"*"Not encrypted"*"cipi logs forward test"* ]] && jq -e --argjson p "$PORT" '.enabled and .host == "127.0.0.1" and .port == $p and .protocol == "tcp" and .tls == false and .apps == "all" and .system == true' "$S/cfg/logforward.json" >/dev/null \
    && pass "syslog <host> --port=: every app and the server's syslog, over TCP — and it says the logs are not encrypted" || fail "syslog: $o"
grep -q "action(type=\"omfwd\" target=\"127.0.0.1\" port=\"${PORT}\" protocol=\"tcp\" template=\"CipiForward\"" "$C" && grep -q 'queue.type="LinkedList" queue.filename="cipi_forward"' "$C" && grep -q 'action.resumeRetryCount="-1"' "$C" \
    && pass "one action, with a queue on disk for when the log server is away" || fail "action: $(cat "$C")"
grep -q "File=\"$S/logs/shop/\*.log\" Tag=\"cipi-shop\"" "$C" && grep -q "File=\"$S/logs/blog/\*.log\" Tag=\"cipi-blog\"" "$C" && grep -q "File=\"$S/home/shop/shared/storage/logs/\*.log\" Tag=\"cipi-shop\"" "$C" && ! grep -q "home/blog" "$C" \
    && pass "each app's logs under its own name (cipi-<app>); a Laravel app's storage/logs too" || fail "inputs: $(grep input "$C")"
grep -qx 'call cipi_forward' "$C" && pass "and the server's own syslog" || fail "system"
grep -q 'restart rsyslog' "$S/systemctl.log" && grep -q '^log_forward|Cipi log forwarding on' "$S/notify.log" && grep -q "LOG FORWARDING: syslog 127.0.0.1:${PORT}/tcp" "$S/actions.log" && pass "rsyslog is restarted; turning it on is logged and notified (the logs leave the server)" || fail "side effects"
j=$(lgj forward --json); jq -e '.enabled and .following == ["blog", "shop"] and .configured and (.since | test("^20"))' <<< "$j" >/dev/null && [[ "$(lg forward)" == *"To"*"127.0.0.1:${PORT} (tcp, not encrypted)"*"blog shop"*"all: new apps are followed too"* ]] && pass "status: where, which apps" || fail "status on: $j"
if [[ -n "$HAVE_RS" ]]; then
    "$HAVE_RS" -N1 -f "$S/rs/check.conf" >/dev/null 2>"$S/rs/check.log" && pass "rsyslogd itself accepts the configuration (rsyslogd -N1)" || fail "rsyslogd -N1: $(cat "$S/rs/check.log")"
    lg forward syslog logs.example.test --tls --apps=shop --system=off >/dev/null
    grep -q 'StreamDriver="gtls" StreamDriverMode="1" StreamDriverAuthMode="x509/name" StreamDriverPermittedPeers="logs.example.test"' "$C" && grep -q 'port="6514"' "$C" && grep -q 'global(DefaultNetstreamDriverCAFile=' "$C" && ! grep -q 'cipi-blog' "$C" && ! grep -qx 'call cipi_forward' "$C" \
        && "$HAVE_RS" -N1 -f "$S/rs/check.conf" >/dev/null 2>"$S/rs/check.log" && pass "--tls --apps=shop --system=off: port 6514, the server's certificate and name checked, one app, no syslog — accepted by rsyslogd too" || fail "tls: $(cat "$S/rs/check.log") $(cat "$C")"
    lg forward syslog 198.51.100.7 --protocol=udp >/dev/null; grep -q 'protocol="udp"' "$C" && ! grep -q 'queue.type' "$C" && "$HAVE_RS" -N1 -f "$S/rs/check.conf" >/dev/null 2>&1 && pass "--protocol=udp: no queue (UDP does not know what was lost)" || fail "udp"
    # A configuration rsyslog refuses: the one of before stays.
    cp "$C" "$S/rs/before"; cp "$S/cfg/logforward.json" "$S/cfg/before.json"
    o=$(bash -c "$H _lf_render() { echo 'this is not rsyslog configuration {'; }; logs_command forward syslog 203.0.113.5" 2>&1 < /dev/null)
    [[ "$o" == *"rsyslog refuses that configuration — nothing is changed"* ]] && cmp -s "$C" "$S/rs/before" && cmp -s "$S/cfg/logforward.json" "$S/cfg/before.json" && pass "what rsyslog refuses is not left in place: the configuration and the settings of before stay" || fail "refused: $o"

    echo "--- a real rsyslogd, and a listener that keeps what arrives"
    printf '%s\n' 'import socket, sys' 's = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(5)' \
        'while True:' '    c, _ = s.accept()' '    with c, open(sys.argv[2], "ab") as f:' '        while True:' '            d = c.recv(65536)' '            if not d: break' '            f.write(d); f.flush()' > "$S/listen.py"
    python3 "$S/listen.py" "$PORT" "$S/received.log" & LS_PID=$!
    lg forward syslog 127.0.0.1 --port="$PORT" --system=off >/dev/null
    : > "$S/logs/shop/nginx-access.log"; : > "$S/home/shop/shared/storage/logs/laravel.log"; : > "$S/logs/blog/worker.log"
    { echo "global(workDirectory=\"$S/spool\")"; cat "$C"; } > "$S/rs/run.conf"
    "$HAVE_RS" -n -f "$S/rs/run.conf" -i "$S/rs/rsyslog.pid" >/dev/null 2>"$S/rs/run.log" & RS_PID=$!
    sleep 2
    echo '198.51.100.7 - - [18/Dec/2026:10:00:00 +0000] "GET /checkout HTTP/2.0" 200 512 "-" "Mozilla/5.0"' >> "$S/logs/shop/nginx-access.log"
    echo '[2026-12-18 10:00:01] production.ERROR: Payment failed {"order":42}' >> "$S/home/shop/shared/storage/logs/laravel.log"
    echo 'worker: processed job 7' >> "$S/logs/blog/worker.log"
    o=$(lg forward test); id=$(grep -o 'cipi-test-[0-9]*' <<< "$o" | head -1)
    for _ in $(seq 40); do [[ -s "$S/received.log" ]] && grep -q "$id" "$S/received.log" 2>/dev/null && grep -q 'processed job 7' "$S/received.log" && grep -q 'Payment failed' "$S/received.log" && break; sleep 0.5; done
    if kill -0 "$RS_PID" 2>/dev/null; then
        grep -qE '^<[0-9]+>1 [0-9T:.+-]+ \S+ cipi-shop .*\[cipi@32473 file="[^"]*/logs/shop/nginx-access.log"\] 198\.51\.100\.7 - - .*GET /checkout' "$S/received.log" \
            && pass "a line nginx writes for an app arrives as RFC 5424: program cipi-shop, the file it came from, the line as it was" || fail "received access: $(head -c 600 "$S/received.log")"
        grep -qE ' cipi-shop .*file="[^"]*/storage/logs/laravel.log"\] \[2026-12-18 10:00:01\] production.ERROR: Payment failed' "$S/received.log" && pass "a line of Laravel's own log too" || fail "received laravel"
        grep -qE ' cipi-blog .*processed job 7' "$S/received.log" && pass "each app under its own name" || fail "received blog"
        [[ -n "$id" ]] && grep -qE " cipi-test .*Cipi log forwarding test ${id}" "$S/received.log" && [[ "$o" == *"look for \"${id}\""* ]] && pass "cipi logs forward test: its line arrives, and the command says what to look for" || fail "received test ($id): $o"
    else
        echo "  (rsyslogd could not run here: $(head -c 300 "$S/rs/run.log") — the configuration is checked, the sending is not)"
    fi
    kill "$RS_PID" 2>/dev/null; RS_PID=""
else
    echo "  (rsyslog not installed: the configuration is not checked by it, and nothing is sent)"
fi

echo "--- apps come and go, off"
lg forward syslog 127.0.0.1 --port="$PORT" >/dev/null
jq '.newapp = {"domain": "new.test"}' "$S/cfg/apps.json" > "$S/cfg/a.n" && mv "$S/cfg/a.n" "$S/cfg/apps.json"; bash -c "$H logforward_refresh" >/dev/null 2>&1
grep -q 'Tag="cipi-newapp"' "$C" && grep -q 'logforward_refresh' "${LIB}/app.sh" && pass "an app that is created is followed (all), one that is deleted no longer (lib/app.sh)" || fail "refresh"
: > "$S/notify.log"; o=$(lg forward off); [[ "$o" == *"no longer forwarded"* && ! -f "$C" ]] && jq -e '.enabled == false' "$S/cfg/logforward.json" >/dev/null && grep -q '^log_forward|Cipi log forwarding off' "$S/notify.log" && [[ "$(lg forward off)" == *"not forwarded"* ]] \
    && pass "off: the configuration goes, logged and notified; off again says so" || fail "off: $o"
bash -c "$H logforward_refresh" >/dev/null 2>&1; [[ ! -f "$C" ]] && pass "while off, apps that come and go write nothing" || fail "refresh while off"

echo "--- the command, the panel, the help"
grep -q 'logs)       _maybe_cmd_help logs' "${ROOT}/cipi" && pass "cipi logs is a command" || fail "dispatcher"
grep -q '/usr/local/bin/cipi logs forward status --json, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi logs forward test, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -q 'cipi logs forward \*\|cipi logs forward syslog\|cipi logs forward off\|cipi logs \*' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel reads the status and sends the test line — it cannot point the logs elsewhere, nor turn them off" || fail "sudoers"
grep -q '_help_cmd "cipi logs forward syslog <host>"' "${ROOT}/cipi" && grep -q '        logs)' "${LIB}/completion.sh" && grep -q '^log_forward|Security|' "${LIB}/notifications.sh" && pass "help, completion, and log_forward is a notification trigger" || fail "help"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
