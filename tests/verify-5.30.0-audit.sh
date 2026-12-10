#!/bin/bash
# Cipi 5.30.0 — who changed what, whatever the channel (cipi audit).
#  Every log_action is also a record of /var/log/cipi/actions.jsonl: the
#  origin (ssh, api, cron, systemd…), the user PAM logged in, the SSH key and
#  address of the session — read from a /proc tree built for the test — and
#  the command without its secrets. Hash-chained (cipi audit verify),
#  readable by the panel API (sudoers), in the compliance check admin_audit,
#  in the incident timeline, copied by rsyslog (cipi-cli).
# Run from repo root: bash tests/verify-5.30.0-audit.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi audit: the ledger of actions ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in actions-ledger.sh audit.sh common.sh compliance.sh compliance-admin.sh log-audit.sh completion.sh cipi-api-sudoers.sh migrations/5.30.0.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

CL="${TMP}/log"; HB="${TMP}/home"; P="${TMP}/proc"
mkdir -p "$CL" "$HB/shop" "$HB/blog" "$P"
cat > "${TMP}/h.sh" <<EOH
export CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${CL}" CIPI_AUDIT_HOME_BASE="${HB}"
export CIPI_AUDIT_PROC="${P}" CIPI_LOGGER=true
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }
J() { bash -c "source '${TMP}/h.sh'; $1" 2>/dev/null; }

# A process: <pid> <ppid> <comm> <real uid> <loginuid> [environ lines]
mkproc() {
    local pid="$1" ppid="$2" comm="$3" uid="$4" luid="$5"; shift 5
    mkdir -p "${P}/${pid}"
    printf '%s\n' "$comm" > "${P}/${pid}/comm"
    printf 'Name:\t%s\nPPid:\t%s\nUid:\t%s\t0\t0\t0\n' "$comm" "$ppid" "$uid" > "${P}/${pid}/status"
    printf '%s' "$luid" > "${P}/${pid}/loginuid"
    : > "${P}/${pid}/environ"
    local e; for e in "$@"; do printf '%s\0' "$e" >> "${P}/${pid}/environ"; done
}
NOLOGIN=4294967295

echo "--- the command, without its secrets"
cmdof() { J "cipi_audit_argv $1; _cipi_audit_command"; }
[[ "$(cmdof 'app delete shop')" == "cipi app delete shop" ]] && pass "app delete shop" || fail "delete: $(cmdof 'app delete shop')"
[[ "$(cmdof 'git github-token ghp_AbC123dEf456')" == "cipi git github-token …" ]] && pass "a token after github-token: hidden" || fail "token: $(cmdof 'git github-token ghp_AbC123dEf456')"
out=$(cmdof 'notification add smtp --host=smtp.example.com --user=mail --password=hunter2 --port=587')
[[ "$out" == "cipi notification add smtp --host=smtp.example.com --user=mail --password=… --port=587" ]] && pass "--password=… , --host and --port shown" || fail "flags: $out"
out=$(cmdof "app env shop set 'APP_KEY=base64:secret'")
[[ "$out" == "cipi app env shop set …" ]] && pass "KEY=VALUE: hidden" || fail "kv: $out"
out=$(cmdof "ini set memory_limit=512M --app=shop")
[[ "$out" == "cipi ini set … --app=shop" ]] && pass "ini set k=v --app=shop" || fail "ini: $out"
out=$(cmdof "firewall block 203.0.113.7")
[[ "$out" == "cipi firewall block 203.0.113.7" ]] && pass "an address" || fail "ip: $out"
out=$(cmdof "alias add shop www.shop.example")
[[ "$out" == "cipi alias add shop www.shop.example" ]] && pass "a domain" || fail "domain: $out"
out=$(cmdof "ssh add 'ssh-ed25519 AAAAC3Nza jane@laptop'")
[[ "$out" == "cipi ssh add …" ]] && pass "a key with spaces: hidden" || fail "ssh add: $out"
out=$(cmdof "php install 8.5")
[[ "$out" == "cipi php install 8.5" ]] && pass "a version" || fail "version: $out"
out=$(cmdof "backup destination add s3 --key=AKIAEXAMPLE --secret=abc --bucket=b")
[[ "$out" == "cipi backup destination add s3 --key=… --secret=… --bucket=…" ]] && pass "flags not on the list: values hidden" || fail "backup: $out"
out=$(J "cipi_audit_argv deploy shop; echo \$_CIPI_AUDIT_APP")
[[ "$out" == "shop" ]] && pass "the app: shop (its home exists)" || fail "app: $out"
out=$(J "cipi_audit_argv compliance timeline --app=blog --from=x; echo \$_CIPI_AUDIT_APP")
[[ "$out" == "blog" ]] && pass "the app from --app=" || fail "app flag: $out"
out=$(J "cipi_audit_argv app list; echo \"[\$_CIPI_AUDIT_APP]\"")
[[ "$out" == "[]" ]] && pass "no app named: none" || fail "noapp: $out"

echo "--- who and from where: /proc"
AUTH="${TMP}/sshauth"
if command -v ssh-keygen >/dev/null 2>&1; then
    ssh-keygen -q -t ed25519 -N '' -C 'jane@laptop' -f "${TMP}/jane" >/dev/null 2>&1
    ssh-keygen -q -t ed25519 -N '' -C 'bob@desk' -f "${TMP}/bob" >/dev/null 2>&1
    cat "${TMP}/bob.pub" "${TMP}/jane.pub" > "${TMP}/authorized_keys"
    printf 'publickey %s\n' "$(cut -d' ' -f1-2 "${TMP}/jane.pub")" > "$AUTH"
fi
# sudo cipi over SSH: cipi < sudo < bash (jane's session) < sshd-session < sshd
mkproc 500 400 bash 0 65534
mkproc 400 300 sudo 65534 65534
mkproc 300 200 bash 65534 65534 "SSH_CONNECTION=203.0.113.9 51234 10.0.0.5 22" "SSH_USER_AUTH=${AUTH}" "HOME=/x"
mkproc 200 100 sshd-session 65534 65534
mkproc 100 1 sshd 0 "$NOLOGIN"
ctx=$(J "CIPI_AUDIT_PID=500 CIPI_AUDIT_AUTHORIZED_KEYS='${TMP}/authorized_keys' _cipi_audit_context")
IFS=$'\t' read -r o op ip key fp <<<"$ctx"
[[ "$o" == ssh && "$op" == nobody && "$ip" == 203.0.113.9 ]] && pass "ssh: the login user, the address of the session" || fail "ssh ctx: ${ctx}"
if command -v ssh-keygen >/dev/null 2>&1; then
    [[ "$key" == "jane@laptop" && "$fp" == SHA256:* ]] && pass "the SSH key: its comment and fingerprint (two keys in authorized_keys)" || fail "key: ${key} ${fp}"
else
    echo "  (ssh-keygen not installed: the key is not checked)"
fi
# the panel's API: cipi < sudo < php (www-data, queue:work) < systemd
mkproc 600 610 bash 0 "$NOLOGIN"
mkproc 610 620 sudo 33 "$NOLOGIN"
mkproc 620 1 php 33 "$NOLOGIN" "SSH_CONNECTION=198.51.100.1 1 2 22"
ctx=$(J "CIPI_AUDIT_PID=600 _cipi_audit_context")
IFS=$'\t' read -r o op ip key fp <<<"$ctx"
[[ "$o" == api && -z "$op" && -z "$ip" ]] && pass "www-data above: origin api, no login user, no SSH address" || fail "api ctx: ${ctx}"
# cron: cipi < sh < cron < cron
mkproc 700 710 bash 0 0
mkproc 710 720 sh 0 0
mkproc 720 730 cron 0 0
mkproc 730 1 cron 0 "$NOLOGIN"
ctx=$(J "CIPI_AUDIT_PID=700 _cipi_audit_context")
[[ "$(cut -f1 <<<"$ctx")" == cron && "$(cut -f2 <<<"$ctx")" == root ]] && pass "cron, as root" || fail "cron ctx: ${ctx}"
# a systemd timer: cipi < script < (pid 1)
mkproc 800 810 bash 0 "$NOLOGIN"
mkproc 810 1 cipi-monitor 0 "$NOLOGIN"
ctx=$(J "CIPI_AUDIT_PID=800 _cipi_audit_context")
[[ "$(cut -f1 <<<"$ctx")" == systemd ]] && pass "a unit of systemd" || fail "systemd ctx: ${ctx}"

echo "--- records"
L="${CL}/actions.jsonl"
H "CIPI_AUDIT_PID=500 CIPI_AUDIT_AUTHORIZED_KEYS='${TMP}/authorized_keys'; cipi_audit_argv app delete shop; log_action 'APP DELETED: shop'" >/dev/null
H "CIPI_AUDIT_PID=600; cipi_audit_argv deploy blog; log_action 'DEPLOY: blog'; log_action 'DEPLOY DONE: blog'" >/dev/null
H "CIPI_AUDIT_PID=700; log_action 'AUTOUPDATE: php8.5-fpm'" >/dev/null
n=$(grep -c . "$L" 2>/dev/null || echo 0)
[[ "$n" == 4 ]] && pass "4 actions, 4 records" || fail "records: ${n}"
[[ "$(stat -c %a "$L")" == 600 ]] && pass "actions.jsonl is 600" || fail "mode $(stat -c %a "$L")"
grep -q 'APP DELETED: shop' "${CL}/cipi.log" && pass "cipi.log still written" || fail "cipi.log"
r1=$(sed -n 1p "$L")
jq -e '.seq == 1 and .event == "cli.action" and .origin == "ssh" and .operator == "nobody" and .ip == "203.0.113.9"
       and .app == "shop" and .command == "cipi app delete shop" and .action == "APP DELETED: shop" and .prev == ""' <<<"$r1" >/dev/null \
    && pass "record 1: ssh, nobody, 203.0.113.9, app shop, the command" || fail "r1: $r1"
if command -v ssh-keygen >/dev/null 2>&1; then
    jq -e '.key == "jane@laptop"' <<<"$r1" >/dev/null && pass "record 1: jane@laptop's key" || fail "r1 key: $r1"
fi
r2=$(sed -n 2p "$L")
[[ "$(jq -r .prev <<<"$r2")" == "$(printf '%s' "$r1" | sha256sum | awk '{print $1}')" ]] && pass "record 2 carries the hash of record 1" || fail "chain r2"
jq -e '.origin == "api" and .app == "blog" and .command == "cipi deploy blog" and .seq == 2' <<<"$r2" >/dev/null && pass "record 2: api, blog" || fail "r2: $r2"
r4=$(sed -n 4p "$L")
jq -e '.origin == "cron" and .operator == "root" and .seq == 4' <<<"$r4" >/dev/null && pass "record 4: cron, root" || fail "r4: $r4"

echo "--- a record never stops the command"
cat > "${TMP}/stop.sh" <<EOS
set -euo pipefail
set -E
trap 'echo TRAP' ERR
source '${TMP}/h.sh'
CIPI_LOG='${TMP}/ro'; mkdir -p "\$CIPI_LOG/actions.jsonl"   # the ledger cannot be opened
log_action 'SOMETHING'
echo "went on"
EOS
out=$(bash "${TMP}/stop.sh" 2>&1)
[[ "$out" == "went on" ]] && pass "ledger not writable: no error, no trap, the command goes on" || fail "stop: $out"
cat > "${TMP}/nojq.sh" <<EOS
set -euo pipefail
source '${TMP}/h.sh'
jq() { return 127; }; command() { [[ "\$2" == jq ]] && return 1; builtin command "\$@"; }
log_action 'NOJQ'; echo ok
EOS
[[ "$(bash "${TMP}/nojq.sh" 2>&1)" == ok ]] && pass "without jq: skipped" || fail "nojq"

echo "--- verify"
out=$(J "cipi_ledger_verify '$L'")
[[ "$out" == "ok 4 1 4" ]] && pass "chain intact: ok 4 1 4" || fail "verify: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command verify --json")
jq -e '.chain == "ok" and .records == 4 and .first_seq == 1 and .last_seq == 4' <<<"$out" >/dev/null && pass "cipi audit verify --json: ok" || fail "verify json: $out"
cp "$L" "${TMP}/good.jsonl"
sed -i '2s/DEPLOY: blog/DEPLOY: shop/' "$L"
out=$(J "cipi_ledger_verify '$L'")
[[ "$out" == broken\ 3* ]] && pass "a record changed: broken at the next one" || fail "edit: $out"
rc=0; out=$(H "source '${LIB}/audit.sh'; audit_command verify") || rc=$?
[[ $rc -ne 0 ]] && grep -q 'broken at line 3' <<<"$out" && pass "cipi audit verify: exit 1, says where" || fail "verify rc=$rc: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command verify --json"); rc=$?
jq -e '.chain == "broken" and .broken_at == 3' <<<"$out" >/dev/null && pass "--json: broken at 3 (exit 0: the document says it)" || fail "verify json broken: $out"
cp "${TMP}/good.jsonl" "$L"; sed -i '2d' "$L"
[[ "$(J "cipi_ledger_verify '$L'")" == broken\ 2* ]] && pass "a record deleted: broken" || fail "delete"
cp "${TMP}/good.jsonl" "$L"
if command -v python3 >/dev/null 2>&1; then
    out=$(J "python3() { return 1; }; cipi_ledger_verify '$L'")
    [[ "$out" == "ok 4 1 4" ]] && pass "without python3, line by line: the same" || fail "bash verify: $out"
fi

echo "--- cipi audit (list)"
out=$(J "source '${LIB}/audit.sh'; audit_command --json --days=1")
jq -e '.meta.total == 4 and .meta.ledger == true and (.data | length) == 4 and .data[0].seq == 4 and .data[0].source == "server"' <<<"$out" >/dev/null \
    && pass "--json: 4, newest first, source server" || fail "list: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command list --json --app=blog")
jq -e '.meta.total == 2 and all(.data[]; .app == "blog")' <<<"$out" >/dev/null && pass "--app=blog: 2" || fail "app: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command list --json --not-origin=api")
jq -e '.meta.total == 2 and all(.data[]; .origin != "api")' <<<"$out" >/dev/null && pass "--not-origin=api: what the panel did not do" || fail "notorigin: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command list --json --origin=ssh,cron")
jq -e '.meta.total == 2' <<<"$out" >/dev/null && pass "--origin=ssh,cron: 2" || fail "origin: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command list --json --per-page=3 --page=2")
jq -e '.meta.total == 4 and (.data | length) == 1 and .data[0].seq == 1' <<<"$out" >/dev/null && pass "page 2 of 3 a page: the oldest" || fail "paging: $out"
out=$(J "source '${LIB}/audit.sh'; audit_command list --json --operator=root")
jq -e '.meta.total == 1' <<<"$out" >/dev/null && pass "--operator=root: 1" || fail "operator: $out"
rc=0; out=$(H "source '${LIB}/audit.sh'; audit_command list --origin=moon") || rc=$?
[[ $rc -ne 0 ]] && pass "--origin=moon: refused" || fail "bad origin"
rc=0; out=$(H "source '${LIB}/audit.sh'; audit_command list --days=0") || rc=$?
[[ $rc -ne 0 ]] && pass "--days=0: refused" || fail "days 0"
out=$(H "source '${LIB}/audit.sh'; audit_command")
grep -q 'APP DELETED: shop' <<<"$out" && grep -q '203.0.113.9' <<<"$out" && pass "the table: what, from where" || fail "table: $out"
out=$(J "CIPI_AUDIT_LEDGER='${TMP}/none.jsonl'; source '${LIB}/audit.sh'; audit_command --json")
jq -e '.meta.ledger == false and .meta.total == 0' <<<"$out" >/dev/null && pass "no ledger yet: ledger false" || fail "noledger: $out"

echo "--- where it shows"
grep -q 'audit)      _maybe_cmd_help compliance "\$@"; require_root; source "\${CIPI_LIB}/audit.sh";       audit_command "\$@" ;;' "${ROOT}/cipi" && pass "dispatch: cipi audit" || fail "dispatch"
grep -q 'declare -F cipi_audit_argv >/dev/null && cipi_audit_argv "\$cmd" "\$@"' "${ROOT}/cipi" && pass "main() gives the ledger the command" || fail "main argv"
grep -q '_help_cmd "cipi audit"' "${ROOT}/cipi" && pass "help: cipi audit" || fail "help"
grep -q '/usr/local/bin/cipi audit \*, \\' "${LIB}/cipi-api-sudoers.sh" && pass "the panel API may read it (sudoers)" || fail "sudoers"
gen=$(bash -c "source '${LIB}/completion.sh'; _completion_bash_script")
grep -q 'scan compliance audit backup' <<<"$gen" && grep -q -- '--not-origin=api' <<<"$gen" && pass "completion" || fail "completion"
grep -q '\$programname == "cipi-cli"' "${LIB}/log-audit.sh" && pass "rsyslog copies cipi-cli into audit.log" || fail "rsyslog"
RD="${TMP}/rsyslog.d"; mkdir -p "$RD"
out=$(CIPI_RSYSLOG_D="$RD" CIPI_LOG="${TMP}/rlog" bash -c "source '${LIB}/log-audit.sh'; PATH=/nonexistent:\$PATH; cipi_audit_rsyslog_write")
grep -q 'cipi-cli' "${RD}/30-cipi-audit.conf" && pass "the rule written has cipi-cli" || fail "rule: $out"
grep -q 'log_action "AUDIT LEDGER STARTED' "${LIB}/migrations/5.30.0.sh" && pass "the migration writes the first record" || fail "migration"
grep -q '\[\[ -f "\${CIPI_LIB}/actions-ledger.sh" \]\] && source' "${LIB}/common.sh" && pass "common.sh loads the ledger" || fail "common source"

echo "--- compliance and the timeline"
cat > "${TMP}/c.sh" <<EOH
source '${TMP}/h.sh'
export CIPI_VAR_LOG='${TMP}/var' CMP_EV='${TMP}/ev' CIPI_API_ROOT='${TMP}/noapi' CMP_RSYSLOG_AUDIT='${TMP}/rsyslog.d/30-cipi-audit.conf'
source '${LIB}/compliance.sh'
source '${LIB}/compliance-admin.sh'
vault_read() { return 1; }
EOH
mkdir -p "${TMP}/ev" "${TMP}/var"
out=$(bash -c "source '${TMP}/c.sh'; _cmp_check_admin_audit" 2>/dev/null)
jq -e '.status == "pass" and (.detail | test("ssh 1")) and (.detail | test("api 2")) and (.detail | test("chain intact"))' <<<"$out" >/dev/null \
    && pass "admin_audit: changes by origin, chain intact" || fail "admin_audit: $out"
[[ -s "${TMP}/ev/actions.jsonl" ]] && pass "the period's records in the evidence" || fail "evidence"
sed -i '1s/nobody/someone/' "$L"
out=$(bash -c "source '${TMP}/c.sh'; _cmp_check_admin_audit" 2>/dev/null)
jq -e '.status == "fail" and (.summary | test("altered")) and (.detail | test("BROKEN"))' <<<"$out" >/dev/null && pass "admin_audit: a record edited → fail" || fail "admin broken: $out"
cp "${TMP}/good.jsonl" "$L"
rm -f "$L"
out=$(bash -c "source '${TMP}/c.sh'; _cmp_check_admin_audit" 2>/dev/null)
jq -e '.status == "warn" and (.detail | test("No ledger"))' <<<"$out" >/dev/null && pass "admin_audit: no ledger → warn" || fail "noledger: $out"
cp "${TMP}/good.jsonl" "$L"

# The timeline: the ledger's records, and cipi.log only before the ledger began.
first=$(head -n1 "$L" | jq -r .ts)
before=$(date -d "$first - 1 hour" '+%Y-%m-%d %H:%M:%S'); after=$(date -d "$first" '+%Y-%m-%d %H:%M:%S')
printf '[%s] OLD ACTION: blog\n[%s] APP DELETED: shop\n' "$before" "$after" > "${CL}/cipi.log"
out=$(bash -c "source '${TMP}/c.sh'; _cmp_profile() { echo '{}'; }; _cmp_timeline_cmd --from='-1 day' --json" 2>/dev/null)
jq -e '[.events[] | select(.source == "actions.jsonl")] | length == 4' <<<"$out" >/dev/null && pass "timeline: the 4 records of the ledger" || fail "tl act: $(jq -c '[.events[].source]' <<<"$out" 2>/dev/null)"
jq -e '[.events[] | select(.source == "cipi.log")] | length == 1 and .[0].summary == "OLD ACTION: blog"' <<<"$out" >/dev/null && pass "timeline: cipi.log only before the ledger" || fail "tl cipi.log: $(jq -c '[.events[] | select(.source == "cipi.log")]' <<<"$out" 2>/dev/null)"
jq -e '[.events[] | select(.source == "actions.jsonl" and .ip == "203.0.113.9" and (.actor | test("nobody")))] | length == 1' <<<"$out" >/dev/null && pass "timeline: who and from where" || fail "tl who"

echo ""
echo "PASS=${PASS} FAIL=${FAIL}"
[[ $FAIL -eq 0 ]]
