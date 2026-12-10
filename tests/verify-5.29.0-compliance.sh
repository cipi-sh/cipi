#!/bin/bash
# Cipi 5.29.0 — NIS2, CADA, GDPR: what a server can show.
#  The catalog maps every control to NIS2 Art. 21(2) and the Annex of
#  Implementing Regulation (EU) 2024/2690; new controls: sbom, admin_audit,
#  retention, log_integrity, residency, incident. report.md gets the NIS2
#  table and the CADA levels (a proposal). What writes is in
#  compliance-admin.sh: profile, retention, seal, timeline. The rotated logs
#  are sealed in a hash chain (cipi-log-seal); /var/log/cipi has a logrotate
#  rule of its own (cipi-admin-logs); rsyslog keeps a root copy of the panel
#  API's records (30-cipi-audit.conf). Migration 5.29.0 puts all that in place.
# Run from repo root: bash tests/verify-5.29.0-compliance.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi compliance: NIS2, CADA, retention, seal, timeline ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in compliance.sh compliance-admin.sh cipi-log-seal.sh log-audit.sh common.sh completion.sh self-update.sh migrations/5.29.0.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi/setup parse"

VL="${TMP}/log"; CL="${VL}/cipi"; LR="${TMP}/logrotate.d"; VA="${TMP}/vault"
mkdir -p "$CL" "$LR" "$VA" "${TMP}/ev" "${TMP}/rsyslog.d" "${TMP}/cron.d" "${VL}/cipi-apps/shop"
cat > "${TMP}/h.sh" <<EOH
export CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${CL}" CIPI_VAR_LOG="${VL}" CIPI_LOGROTATE_D="${LR}"
export CIPI_RSYSLOG_D="${TMP}/rsyslog.d" CIPI_CRON_D="${TMP}/cron.d" CMP_EV="${TMP}/ev" CIPI_VERSION=5.29.0
export CIPI_API_ROOT="${TMP}/api" CMP_RSYSLOG_AUDIT="${TMP}/rsyslog.d/30-cipi-audit.conf"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
source "${LIB}/compliance.sh"
source "${LIB}/compliance-admin.sh"
vault_read() { [[ -f "${VA}/\$1" ]] && cat "${VA}/\$1"; }
vault_write() { cat > "${VA}/.\$1.tmp" && mv -f "${VA}/.\$1.tmp" "${VA}/\$1"; }
log_action() { echo "\$*" >> "${TMP}/actions.log"; }
logrotate_cipi_check() { return 0; }
app_logrotate_rule() { echo "\$1" >> "${TMP}/home-rules.log"; }
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }
J() { bash -c "source '${TMP}/h.sh'; $1" 2>/dev/null; }

echo "--- catalog"
cat=$(J '_cmp_catalog')
for id in sbom admin_audit retention log_integrity residency incident; do
    grep -q "^${id}|" <<< "$cat" && grep -q "^_cmp_check_${id}() {" "${LIB}/compliance.sh" && pass "control ${id}, with its check" || fail "control ${id}"
done
bad=$(awk -F'|' 'NF != 6 || $5 !~ /^([a-j]|23)(, ([a-j]|23))*$/' <<< "$cat")
[[ -z "$bad" ]] && pass "every control mapped to NIS2 Art. 21(2) and IR 2024/2690" || fail "unmapped: ${bad}"
for l in b c d e h i j; do
    awk -F'|' -v l="$l" '{ n = split($5, a, ", "); for (i = 1; i <= n; i++) if (a[i] == l) f = 1 } END { exit !f }' <<< "$cat" \
        && pass "21(2)(${l}) has a control" || fail "21(2)(${l}) has none"
done
grep -qE 'vault_write|sed -i' "${LIB}/compliance.sh" && fail "compliance.sh writes (vault_write / sed -i)" || pass "compliance.sh stays read-only; what writes is in compliance-admin.sh"
out=$(J '_cmp_controls_cmd --json')
jq -e '.controls | map(select(.id == "sbom"))[0] | .nis2 == ["d","e"] and .ir2690 == ["5.1","6.1","12.4"]' <<< "$out" >/dev/null \
    && pass "controls --json: nis2 and ir2690" || fail "controls json"
out=$(H '_cmp_controls_cmd --framework=nis2')
grep -q 'log_integrity' <<< "$out" && grep -q '(b)' <<< "$out" && grep -q '3.2.5' <<< "$out" && pass "controls --framework=nis2" || fail "fw nis2: ${out}"

echo "--- log-audit.sh (setup, migration)"
cat > "${LR}/cipi-app-logs" <<'EOF'
/var/log/cipi-apps/*/worker-*.log
/var/log/cipi-apps/*/deploy.log
/var/log/cipi/*.log
/var/log/cipi-queue.log {
    su root adm
    daily
    missingok
    rotate 365
    compress
    delaycompress
    notifempty
    copytruncate
}
EOF
out=$(bash -c "source '${LIB}/log-audit.sh'; CIPI_LOGROTATE_D='${LR}' CIPI_LOG=/var/log/cipi cipi_admin_logs_rule_write 365")
[[ "$out" == written ]] && ! grep -q '^/var/log/cipi/\*\.log' "${LR}/cipi-app-logs" && grep -q '^/var/log/cipi-queue.log {' "${LR}/cipi-app-logs" \
    && grep -q '^/var/log/cipi/\*\.log {' "${LR}/cipi-admin-logs" && grep -qx '    rotate 365' "${LR}/cipi-admin-logs" \
    && pass "/var/log/cipi out of cipi-app-logs, into cipi-admin-logs (rotate 365)" || fail "admin rule: ${out}; $(cat "${LR}/cipi-app-logs")"
out=$(bash -c "source '${LIB}/log-audit.sh'; CIPI_LOGROTATE_D='${LR}' CIPI_LOG=/var/log/cipi cipi_admin_logs_rule_write 365")
[[ "$out" == kept ]] && pass "again: kept, nothing changed" || fail "idempotent: ${out}"
cp "${LR}/cipi-app-logs" "${TMP}/al.bak"; printf '/var/log/cipi/*.log {\n    rotate 7\n}\n' > "${TMP}/edited"; cp "${TMP}/edited" "${LR}/cipi-app-logs"
out=$(bash -c "source '${LIB}/log-audit.sh'; CIPI_LOGROTATE_D='${LR}' CIPI_LOG=/var/log/cipi cipi_admin_logs_rule_write 365")
[[ "$out" == edited ]] && cmp -s "${TMP}/edited" "${LR}/cipi-app-logs" && pass "a cipi-app-logs edited by hand: left alone, said" || fail "edited: ${out}"
cp "${TMP}/al.bak" "${LR}/cipi-app-logs"
out=$(bash -c "source '${LIB}/log-audit.sh'; CIPI_RSYSLOG_D='${TMP}/rsyslog.d' CIPI_LOG='${CL}' cipi_audit_rsyslog_write")
f="${TMP}/rsyslog.d/30-cipi-audit.conf"
[[ "$out" == changed ]] && grep -q '\$programname == "cipi-api" or \$programname == "cipi-deploy" or \$programname == "cipi-cli" or \$programname == "cipi-log-seal"' "$f" \
    && grep -qF "file=\"${CL}/audit.log\"" "$f" && [[ -f "${CL}/audit.log" ]] \
    && pass "rsyslog: cipi-api, cipi-deploy, cipi-log-seal → audit.log (created before rsyslog writes it)" || fail "rsyslog: ${out}"
out=$(bash -c "source '${LIB}/log-audit.sh'; CIPI_RSYSLOG_D='${TMP}/rsyslog.d' CIPI_LOG='${CL}' cipi_audit_rsyslog_write")
[[ -z "$out" ]] && pass "again: nothing to restart" || fail "rsyslog again: ${out}"
bash -c "source '${LIB}/log-audit.sh'; CIPI_CRON_D='${TMP}/cron.d' cipi_log_seal_cron_write"
grep -q '^17 2 \* \* \* root /usr/local/bin/cipi-log-seal --quiet' "${TMP}/cron.d/cipi-log-seal" && pass "cron: the seal every night" || fail "cron"
grep -q '/var/log/cipi/\*\.log$' <(sed -n "/cat > \/etc\/logrotate.d\/cipi-app-logs/,/^EOF/p" "${ROOT}/setup.sh") \
    && fail "setup.sh still keeps /var/log/cipi in cipi-app-logs" || pass "setup.sh: /var/log/cipi no longer in cipi-app-logs"
grep -q 'cipi_admin_logs_rule_write' "${ROOT}/setup.sh" && grep -q 'cipi-log-seal.sh /usr/local/bin/cipi-log-seal' "${ROOT}/setup.sh" \
    && grep -q 'cipi-log-seal.sh" /usr/local/bin/cipi-log-seal' "${LIB}/self-update.sh" && pass "setup.sh and self-update install it" || fail "install wiring"

echo "--- retention"
cat > "${LR}/cipi-security-logs" <<'EOF'
/var/log/fail2ban.log {
    su root adm
    daily
    rotate 365
}
/var/log/auth.log {
    su root adm
    daily
    rotate 365
}
EOF
printf '/var/log/nginx/*.log {\n    daily\n    rotate 90\n}\n' > "${LR}/cipi-http-logs"
out=$(J '_cmp_retention_cmd --json')
jq -e '.security.effective == 365 and .admin.effective == 365 and .http.effective == 90 and .apps.effective == 365 and .http.configured == 90' <<< "$out" >/dev/null \
    && pass "show --json: what logrotate does, per class" || fail "show: ${out}"
rc=0; out=$(H '_cmp_retention_cmd set --security=90') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'at least 180 days' <<< "$out" && grep -qx '    rotate 365' "${LR}/cipi-security-logs" && pass "--security=90: refused (Garante, six months), nothing changed" || fail "min: ${out}"
rc=0; out=$(H '_cmp_retention_cmd set --admin=20 --force') || rc=$?
[[ $rc -ne 0 ]] && pass "--admin=20 --force: below 30, refused" || fail "force floor: ${out}"
: > "${TMP}/home-rules.log"; echo '{"shop":{},"blog":{}}' > "${VA}/apps.json"
out=$(H '_cmp_retention_cmd set --http=30 --admin=400')
grep -qx '    rotate 30' "${LR}/cipi-http-logs" && grep -qx '    rotate 400' "${LR}/cipi-admin-logs" && grep -qx '    rotate 365' "${LR}/cipi-security-logs" \
    && jq -e '.retention == {"http":30,"admin":400}' "${VA}/logs.json" >/dev/null && [[ "$(sort "${TMP}/home-rules.log" | paste -sd, -)" == "blog,shop" ]] \
    && pass "set --http=30 --admin=400: the rules, the vault, every app's own rule" || fail "set: ${out} $(cat "${VA}/logs.json")"
grep -q 'COMPLIANCE RETENTION: {"admin":400,"http":30}' "${TMP}/actions.log" && pass "logged" || fail "log"
out=$(J 'log_retention_days http; log_retention_days security; log_retention_days nope || echo bad')
[[ "$(paste -sd, <<< "$out")" == "30,365,bad" ]] && pass "log_retention_days: the policy, the default, a class that is not one" || fail "days: ${out}"
grep -q 'keep=$(log_retention_days apps' "${LIB}/common.sh" && grep -q 'rotate ${keep}' "${LIB}/common.sh" && pass "cipi-home-<app>: rotate from the policy" || fail "home rule"
out=$(J 'CMP_EV=${TMP}/ev _cmp_check_retention')
jq -e '.status == "pass"' <<< "$out" >/dev/null && pass "check retention: pass" || fail "check: ${out}"
sed -i 's/rotate 365/rotate 30/' "${LR}/cipi-security-logs"
out=$(J '_cmp_check_retention')
jq -e '.status == "fail" and (.detail | test("Garante"))' <<< "$out" >/dev/null && pass "auth.log kept 30 days: fail, with the reason" || fail "fail: ${out}"
sed -i 's/rotate 30/rotate 365/' "${LR}/cipi-security-logs"

echo "--- seal"
mk() { printf '%s\n' "$2" | gzip -c > "$1"; touch -d "${3:-1 day ago}" "$1"; }
mk "${VL}/auth.log.2.gz" "sshd accepted 1"; mk "${VL}/auth.log.3.gz" "sshd accepted 2" "2 days ago"
mk "${CL}/cipi.log.2.gz" "cipi action"; mk "${VL}/cipi-apps/shop/deploy.log.2.gz" "deploy ok"
mk "${VL}/auth.log.300.gz" "very old" "380 days ago"
mk "${TMP}/elsewhere.gz" "x"; ln -s "${TMP}/elsewhere.gz" "${VL}/ufw.log.2.gz"
SEAL() { CIPI_LOG="$CL" CIPI_VAR_LOG="$VL" bash "${LIB}/cipi-log-seal.sh" "$@" 2>&1; }
out=$(SEAL)
L="${CL}/log-seal.jsonl"
[[ "$(grep -c . "$L")" == 5 ]] && grep -q '5 file(s) sealed' <<< "$out" && ! grep -q 'ufw.log' "$L" \
    && pass "5 rotated logs sealed; a symlink is not" || fail "seal: ${out} $(cat "$L")"
jq -e 'select(.seq == 1) | .log | test("/auth.log$|/cipi.log$|/deploy.log$")' "$L" >/dev/null && pass "each record names its log (rotation number stripped)" || fail "log name"
out=$(J '_cmp_ledger_verify "'"$L"'"')
[[ "$out" == "ok 5" ]] && pass "hash chain intact" || fail "chain: ${out}"
out=$(SEAL); [[ "$(grep -c . "$L")" == 5 ]] && grep -q '0 file(s) sealed' <<< "$out" && pass "again: nothing new" || fail "again: ${out}"
# logrotate renames: .3 → .4, .2 → .3 — matched by content
mv "${VL}/auth.log.3.gz" "${VL}/auth.log.4.gz"; mv "${VL}/auth.log.2.gz" "${VL}/auth.log.3.gz"
out=$(J '_cmp_seal_verify_json')
jq -e '.chain == "ok 5" and .ok == 5 and (.missing | length) == 0' <<< "$out" >/dev/null && pass "verify after a rotation: every file found by its content" || fail "verify: ${out}"
rm -f "${VL}/auth.log.300.gz"
out=$(J '_cmp_seal_verify_json')
jq -e '.expired == 1 and (.missing | length) == 0' <<< "$out" >/dev/null && pass "a file gone after its retention: expired, not missing" || fail "expired: ${out}"
mk "${CL}/cipi.log.2.gz" "cipi action — edited"
out=$(J '_cmp_seal_verify_json')
jq -e '(.missing | length) == 1 and (.missing[0].log | test("cipi.log$"))' <<< "$out" >/dev/null && pass "a sealed log edited: missing (its hash is nowhere)" || fail "tamper: ${out}"
out=$(J '_cmp_check_log_integrity')
jq -e '.status == "fail" and (.summary | test("changed or removed"))' <<< "$out" >/dev/null && pass "check log_integrity: fail" || fail "check: ${out}"
rc=0; out=$(H '_cmp_seal_cmd verify') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'The seal is broken' <<< "$out" && pass "cipi compliance seal verify: exit 1" || fail "verify cmd: rc=${rc} ${out}"
sed -i '2s/"bytes":[0-9]*/"bytes":1/' "$L"
out=$(J '_cmp_ledger_verify "'"$L"'"')
[[ "$out" == broken\ 3* ]] && pass "a record of the ledger changed: the chain breaks at the next one" || fail "chain edit: ${out}"

echo "--- profile, residency, incident"
rc=0; out=$(H '_cmp_profile_cmd set --country=Italy') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'two-letter ISO 3166' <<< "$out" && pass "--country=Italy: refused" || fail "country: ${out}"
rc=0; out=$(H '_cmp_profile_cmd set --nis2=maybe') || rc=$?
[[ $rc -ne 0 ]] && pass "--nis2=maybe: refused" || fail "nis2: ${out}"
out=$(H '_cmp_profile_cmd set --organisation="Acme S.r.l." --provider="Hetzner Online GmbH" --country=de --backup-country=de,fi --nis2=important --contact=security@acme.test')
jq -e '.country == "DE" and .backup_countries == ["DE","FI"] and .nis2 == "important" and .organisation == "Acme S.r.l."' "${VA}/compliance.json" >/dev/null \
    && pass "set: upper-cased, a list of backup countries" || fail "set: ${out} $(cat "${VA}/compliance.json")"
grep -q 'COMPLIANCE PROFILE:' "${TMP}/actions.log" && ! grep -q 'security@acme.test' "${TMP}/actions.log" && pass "logged, without the contact" || fail "profile log"
out=$(J '_cmp_profile_cmd --json'); jq -e '.zone == "eu"' <<< "$out" >/dev/null && pass "show --json: zone eu" || fail "zone: ${out}"
echo '{"profiles":{"daily":{"destinations":["s3"]}}}' > "${VA}/backup.json"
out=$(J '_cmp_check_residency'); jq -e '.status == "pass"' <<< "$out" >/dev/null && pass "residency DE, backups DE+FI: pass" || fail "res: ${out}"
H '_cmp_profile_cmd set --backup-country=US' >/dev/null
out=$(J '_cmp_check_residency'); jq -e '.status == "warn" and (.detail | test("US: outside"))' <<< "$out" >/dev/null && pass "backups in the US: warn" || fail "us: ${out}"
H '_cmp_profile_cmd unset backup-country' >/dev/null
out=$(J '_cmp_check_residency'); jq -e '.status == "warn" and (.detail | test("not declared"))' <<< "$out" >/dev/null && pass "backups off the server, place undeclared: warn" || fail "undeclared: ${out}"
out=$(J '_cmp_check_incident'); jq -e '.status == "warn" and (.detail | test("CSIRT Italia")) and (.detail | test("24 hours"))' <<< "$out" >/dev/null \
    && pass "incident: important, no authority → warn, Art. 23 timings said" || fail "incident: ${out}"

echo "--- admin_audit"
out=$(J '_cmp_check_admin_audit'); jq -e '.summary | test("CLI only")' <<< "$out" >/dev/null && pass "no panel API: CLI actions only" || fail "noapi: ${out}"
if php -m 2>/dev/null | grep -i pdo_sqlite >/dev/null; then
    mkdir -p "${TMP}/api/database"; touch "${TMP}/api/artisan"
    printf 'DB_CONNECTION=sqlite\nDB_DATABASE=%s\n' "${TMP}/api/database/db.sqlite" > "${TMP}/api/.env"
    php -r '$p = new PDO("sqlite:" . $argv[1]); $p->exec("CREATE TABLE cipi_audit_log (id INTEGER PRIMARY KEY, seq INTEGER, created_at TEXT, method TEXT, path TEXT, status INTEGER, token_name TEXT, ip TEXT, record TEXT, hash TEXT, prev_hash TEXT)");
        foreach ([1, 2, 3] as $s) $p->exec("INSERT INTO cipi_audit_log (seq, created_at, method, path, status, token_name, ip) VALUES ($s, datetime(\"now\", \"-1 hour\"), \"POST\", \"/api/apps\", 202, \"gui\", \"10.0.0.1\")");' "${TMP}/api/database/db.sqlite"
    now=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    : > "${CL}/audit.log"
    for s in 1 2 3; do echo "2026-12-09T10:00:0${s}+01:00 web1 cipi-api[42]: {\"v\":1,\"seq\":${s},\"ts\":\"${now}\",\"method\":\"POST\",\"path\":\"/api/apps\",\"status\":202,\"token\":{\"name\":\"gui\"},\"ip\":\"10.0.0.1\"}" >> "${CL}/audit.log"; done
    echo "2026-12-09T10:00:09+01:00 web1 cipi-deploy: {\"seq\":1,\"ts\":\"${now}\",\"app\":\"shop\"}" >> "${CL}/audit.log"
    echo '[2026-12-09 10:00:00] SOMETHING' > "${CL}/cipi.log"
    : > "${CL}/actions.jsonl"   # 5.30.0: the ledger of actions, empty and intact
    out=$(J '_cmp_check_admin_audit'); jq -e '.status == "pass" and (.detail | test("3 in its database, 3 in root"))' <<< "$out" >/dev/null && pass "3 records in the panel and in root's copy: pass" || fail "match: ${out}"
    php -r '$p = new PDO("sqlite:" . $argv[1]); $p->exec("DELETE FROM cipi_audit_log WHERE seq = 2");' "${TMP}/api/database/db.sqlite"
    out=$(J '_cmp_check_admin_audit'); jq -e '.status == "fail" and (.detail | test("1 record\\(s\\) in root"))' <<< "$out" >/dev/null && pass "one deleted from the panel's database: fail" || fail "gone: ${out}"
    echo '{"x":1}' > /dev/null
else
    echo "  (pdo_sqlite not available: the panel cross-check is not run)"
fi

echo "--- timeline"
export TZ=Europe/Rome
cat > "${VL}/auth.log" <<'EOF'
2026-12-09T10:15:00.123456+01:00 web1 sshd[100]: Accepted publickey for cipi from 203.0.113.7 port 50000 ssh2: ED25519 SHA256:abc
2026-12-09T10:16:00.000000+01:00 web1 sudo:     cipi : TTY=pts/0 ; PWD=/home/cipi ; USER=root ; COMMAND=/usr/local/bin/cipi app delete shop
2026-12-09T10:17:00.000000+01:00 web1 sshd[101]: Failed password for invalid user admin from 198.51.100.9 port 4000 ssh2
2026-12-09T10:18:00.000000+01:00 web1 CRON[5]: pam_unix(cron:session): session opened for user root
2026-12-09T12:00:00.000000+01:00 web1 sshd[102]: Accepted publickey for cipi from 203.0.113.7 port 50001 ssh2
EOF
echo "Dec  9 09:59:00 web1 sshd[99]: Invalid user test from 192.0.2.1 port 22" > "${VL}/auth.log.1"
touch -d '2026-12-09 10:30' "${VL}/auth.log.1"; touch -d '2026-12-09 12:00' "${VL}/auth.log"
printf '[2026-12-09 10:16:05] APP DELETE: shop\n[2026-12-08 08:00:00] OLD\n' > "${CL}/cipi.log"
printf '[2026-12-09 10:20:00] [203.0.113.7] [key:laptop] deploy app=shop\n' > "${CL}/events.log"
printf '2026-12-09 10:17:30,111 fail2ban.actions        [900]: NOTICE  [sshd] Ban 198.51.100.9\n' > "${VL}/fail2ban.log"
: > "${CL}/audit.log"
echo '2026-12-09T09:19:00.000000+00:00 web1 cipi-api[42]: {"seq":9,"ts":"2026-12-09T09:19:00Z","method":"POST","path":"/api/apps/shop/deploy","status":202,"token":{"name":"gui"},"actor":"andrea@acme.test","ip":"10.0.0.2","app":"shop","job_id":"j1"}' >> "${CL}/audit.log"
echo '{"seq":1,"ts":"2026-12-09T09:21:00Z","app":"shop","event":"published","release":"20261209092100","commit":"abcdef1234567890","origin":"panel","operator":"","ip":""}' > "${CL}/deploys.jsonl"
out=$(J '_cmp_timeline_cmd --from="2026-12-09 09:00" --to="2026-12-09 11:00" --aware="2026-12-09 10:30" --json')
ev=$(jq -c '[.events[] | .ts + " " + .category]' <<< "$out")
[[ "$ev" == '["2026-12-09T08:59:00Z login-failed","2026-12-09T09:15:00Z login","2026-12-09T09:16:00Z sudo","2026-12-09T09:16:05Z cipi","2026-12-09T09:17:00Z login-failed","2026-12-09T09:17:30Z ban","2026-12-09T09:19:00Z api","2026-12-09T09:20:00Z cipi","2026-12-09T09:21:00Z deploy"]' ]] \
    && pass "one chronology in UTC: auth.log (ISO and traditional), sudo, cipi.log, events.log, fail2ban, the panel API, deploys" || fail "timeline: ${ev}"
jq -e '[.events[] | select(.category == "login")][0] | .actor == "cipi" and .ip == "203.0.113.7"' <<< "$out" >/dev/null && pass "a login: user and address" || fail "login fields"
jq -e '[.events[] | select(.category == "api")][0].actor == "gui / andrea@acme.test (claimed)"' <<< "$out" >/dev/null && pass "a panel record: token and the claimed panel user" || fail "api actor"
jq -e '.meta.deadlines | .aware == "2026-12-09T09:30:00Z" and .nis2_early_warning == "2026-12-10T09:30:00Z" and .nis2_notification == "2026-12-12T09:30:00Z" and .gdpr_art33 == "2026-12-12T09:30:00Z" and .nis2_final_report == "2027-01-09T09:30:00Z"' <<< "$out" >/dev/null \
    && pass "--aware: 24 h, 72 h, GDPR 72 h, one month" || fail "deadlines: $(jq -c .meta.deadlines <<< "$out")"
out=$(J 'for d in "2026-01-31 09:30:00" "2026-03-31 23:00:00" "2027-02-28 12:00:00" "2026-12-09 09:30:00"; do _cmp_plus_month "$(date -u -d "$d UTC" +%s)"; done')
[[ "$(paste -sd' ' <<< "$out")" == "2026-02-28T09:30:00Z 2026-04-30T23:00:00Z 2027-03-28T12:00:00Z 2027-01-09T09:30:00Z" ]] \
    && pass "one month: never past the end of the next month (31 Jan → 28 Feb)" || fail "plus month: ${out}"
out=$(J '_cmp_timeline_cmd --from="2026-12-09 09:00" --to="2026-12-09 11:00" --app=shop --json')
jq -e '[.events[] | select(.app != "" and .app != "shop")] | length == 0' <<< "$out" >/dev/null && pass "--app=shop: the app's records, and what is no app's" || fail "app filter"
out=$(J '_cmp_timeline_cmd --from="2026-12-09 09:00" --to="2026-12-09 11:00" --aware="2026-12-09 10:30"')
grep -q '^# Incident timeline' <<< "$out" && grep -q 'NIS2 early warning (Art. 23(4)(a)): by \*\*2026-12-10T09:30:00Z\*\*' <<< "$out" && grep -q '| 2026-12-09T09:15:00Z | auth.log | login | cipi | 203.0.113.7 |' <<< "$out" \
    && pass "markdown: deadlines and the table" || fail "md: ${out}"
out=$(H "_cmp_timeline_cmd --from='2026-12-09 09:00' --to='2026-12-09 11:00' --out=${TMP}/tl")
d=$(ls -d "${TMP}"/tl/timeline-* 2>/dev/null | head -1)
[[ -n "$d" && -f "${d}/timeline.json" && -f "${d}/timeline.md" ]] && (cd "$d" && sha256sum -c SHA256SUMS >/dev/null 2>&1) && [[ "$(stat -c %a "${d}/timeline.json")" == 600 ]] \
    && pass "--out: json, md, SHA256SUMS, root only" || fail "out: ${out}"
rc=0; out=$(H '_cmp_timeline_cmd --to=now') || rc=$?; [[ $rc -ne 0 ]] && grep -q -- '--from=<time>' <<< "$out" && pass "no --from: usage" || fail "nofrom"
rc=0; out=$(H '_cmp_timeline_cmd --from="2026-01-01" --to="2026-12-01"') || rc=$?; [[ $rc -ne 0 ]] && grep -q 'At most 90 days' <<< "$out" && pass "more than 90 days: refused" || fail "90d: ${out}"
unset TZ

echo "--- report.md: NIS2 and CADA"
cat > "${TMP}/report.json" <<'EOF'
{"meta":{"hostname":"web1","fqdn":"web1","machine_id":"m","os":"Ubuntu 24.04","kernel":"6.8","cipi_version":"5.29.0","generated_at":"2026-12-09T10:00:00Z","generated_by":"cipi","period_days":90,
  "profile":{"organisation":"Acme S.r.l.","provider":"Hetzner","country":"DE","nis2":"important"}},
 "summary":{"pass":2,"warn":1,"fail":0,"info":0,"na":0},
 "controls":[
  {"id":"backups","title":"Backups","iso27001":["A.8.13"],"soc2":["A1.2"],"nis2":["c"],"ir2690":["4.2"],"status":"pass","summary":"ok","detail":"","evidence":[]},
  {"id":"sbom","title":"Software inventory (SBOM)","iso27001":["A.5.9"],"soc2":["CC7.1"],"nis2":["d","e"],"ir2690":["5.1"],"status":"warn","summary":"x","detail":"","evidence":[]},
  {"id":"residency","title":"Data location","iso27001":["A.5.23"],"soc2":["C1.1"],"nis2":["d"],"ir2690":["5.1"],"status":"pass","summary":"DE","detail":"","evidence":[]}]}
EOF
md=$(J "_cmp_render_md '${TMP}/report.json'")
grep -qF '| Backups | A.8.13 | A1.2 | (c) | 4.2 | ✅ PASS | ok |' <<< "$md" && pass "summary: NIS2 and IR columns" || fail "summary row: $(grep Backups <<< "$md")"
grep -qF '| Organisation | Acme S.r.l. |' <<< "$md" && grep -qF '| NIS2 | important |' <<< "$md" && pass "header: the profile" || fail "header"
grep -qF '| 21(2)(d) | Supply chain security | sbom, residency | ⚠️ WARN |' <<< "$md" && grep -qF '| 21(2)(a) |' <<< "$md" && grep -q 'organisational — not on a server' <<< "$md" \
    && pass "## NIS2 — Article 21(2): each letter, its controls, the worst result" || fail "nis2 table: $(grep '21(2)' <<< "$md")"
grep -q '## CADA — Cloud and AI Development Act (proposal)' <<< "$md" && grep -q 'not law' <<< "$md" && grep -qF '| 1 | Processing and storage on EU infrastructure' <<< "$md" \
    && pass "## CADA: a proposal, the levels, what the server shows" || fail "cada"

echo "--- migration 5.29.0, help, completion"
grep -q 'cipi_audit_rsyslog_write' "${LIB}/migrations/5.29.0.sh" && grep -q 'cipi_admin_logs_rule_write' "${LIB}/migrations/5.29.0.sh" \
    && grep -q 'cipi_log_seal_cron_write' "${LIB}/migrations/5.29.0.sh" && pass "migration: the three, and the first seal" || fail "migration"
for c in profile retention seal timeline; do grep -q "_help_cmd \"cipi compliance ${c}" "${ROOT}/cipi" && pass "help: compliance ${c}" || fail "help ${c}"; done
grep -q 'profile retention seal timeline' "${LIB}/completion.sh" && pass "completion" || fail "completion"
grep -q 'compliance|audit|iso27001|soc2|nis2|cada|gdpr)' "${ROOT}/cipi" && pass "cipi help nis2 | cada | gdpr" || fail "help aliases"

echo ""
echo "PASS=${PASS} FAIL=${FAIL}"
[[ $FAIL -eq 0 ]]
