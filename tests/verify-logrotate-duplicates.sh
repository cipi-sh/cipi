#!/bin/bash
# Cipi 5.33.0 — logrotate.service no longer fails every night (#640).
#  Cipi's rule for the security logs (cipi-security-logs) names
#  /var/log/auth.log and /var/log/ufw.log; Ubuntu's rules for rsyslog and ufw
#  name them too. logrotate refuses the second ("duplicate log entry") and
#  ends every run with exit 1.
#  - logrotate_cipi_check reads the whole configuration for a duplicate, not
#    Cipi's rules alone (which cannot show it);
#  - logrotate_distro_dedupe takes the name out of the other rule (rsyslog's
#    keeps its other logs), sets aside a rule left with none (ufw.disabled),
#    leaves globs, other packages' duplicates and Cipi's own rules alone, and
#    does nothing the second time;
#  - setup.sh, `cipi app fix-permissions` and migration 5.33.0 run it.
# logrotate is the real one (its -d dry run changes nothing); systemctl a stub.
# Run from repo root: bash tests/verify-logrotate-duplicates.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== logrotate: a log named by Cipi's rule and by Ubuntu's ==="
command -v logrotate >/dev/null 2>&1 || { echo "  (logrotate not installed: apt-get install logrotate)"; exit 1; }
bash -n "${LIB}/common.sh" && pass "common.sh parses" || fail "common.sh parse"
bash -n "${LIB}/migrations/5.33.0.sh" && pass "migration 5.33.0 parses" || fail "migration 5.33.0 parse"

D="${TMP}/logrotate.d"; LOG="${TMP}/log"; CONF="${TMP}/logrotate.conf"
mkdir -p "${TMP}/bin"
cat > "${TMP}/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "${TMP}/calls.log"
[[ "\$*" == "is-failed --quiet logrotate.service" ]] && exit 0
exit 0
EOF
chmod +x "${TMP}/bin/systemctl"

# Cipi's rule as setup.sh writes it, Ubuntu 24.04's rsyslog and ufw rules —
# with /var/log moved into the test's folder.
security=$(awk '/cat > \/etc\/logrotate.d\/cipi-security-logs <<.EOF.$/{on=1; next} on && /^EOF$/{on=0} on' "${ROOT}/setup.sh")
grep -q '^/var/log/auth.log {' <<< "$security" && grep -q '^/var/log/ufw.log {' <<< "$security" \
    && pass "setup.sh's cipi-security-logs read: auth.log, ufw.log" || fail "cipi-security-logs not found in setup.sh"
setup() {
    rm -rf "$D" "$LOG" "${TMP}/calls.log"; mkdir -p "$D" "$LOG"
    touch "$LOG"/{auth.log,syslog,mail.log,kern.log,user.log,cron.log,ufw.log,fail2ban.log}
    printf '%s\n' "$security" | sed -e "s|/var/log/|${LOG}/|g" -e "s/ syslog adm\$/ root adm/" > "$D/cipi-security-logs"
    cat > "$D/rsyslog" <<EOF
${LOG}/syslog
${LOG}/mail.log
${LOG}/kern.log
${LOG}/auth.log
${LOG}/user.log
${LOG}/cron.log
{
	rotate 4
	weekly
	missingok
	notifempty
	compress
	delaycompress
	sharedscripts
	postrotate
		/usr/lib/rsyslog/rsyslog-rotate
	endscript
}
EOF
    cat > "$D/ufw" <<EOF
${LOG}/ufw.log
{
	rotate 4
	weekly
	missingok
	notifempty
	compress
	delaycompress
	sharedscripts
	postrotate
		invoke-rc.d rsyslog rotate >/dev/null 2>&1 || true
	endscript
}
EOF
    printf 'weekly\nsu root adm\nrotate 4\ncreate\ninclude %s\n' "$D" > "$CONF"
}
lr() {   # <function> — common.sh's, with this test's logrotate.d
    PATH="${TMP}/bin:${PATH}" CIPI_LOGROTATE_D="$D" CIPI_LOGROTATE_CONF="$CONF" \
        bash -c 'source "$1/common.sh" >/dev/null 2>&1; "$2"' _ "$LIB" "$1" 2>&1
}

echo "--- before: what #640 reports"
setup
out=$(logrotate -d "$CONF" 2>&1); rc=$?
[[ $rc -ne 0 ]] && grep -q "rsyslog:1 duplicate log entry for ${LOG}/auth.log" <<< "$out" && grep -q "ufw:1 duplicate log entry for ${LOG}/ufw.log" <<< "$out" \
    && pass "logrotate: duplicate auth.log (rsyslog) and ufw.log (ufw), exit ${rc}" || fail "not reproduced: rc=${rc} $(grep error <<< "$out")"
out=$(logrotate -d "$D"/cipi-* 2>&1)
! grep -q '^error:' <<< "$out" && pass "…which Cipi's rules read on their own cannot show (what the check ran until now)" || fail "cipi-* alone: $(grep error <<< "$out")"
out=$(lr logrotate_cipi_check); rc=$?
[[ $rc -eq 1 ]] && grep -q 'duplicate log entry for .*/auth.log' <<< "$out" && grep -q 'duplicate log entry for .*/ufw.log' <<< "$out" \
    && pass "logrotate_cipi_check: reports both duplicates, returns 1" || fail "check: rc=${rc} ${out}"

echo "--- logrotate_distro_dedupe"
ino=$(stat -c %i "$D/rsyslog" 2>/dev/null || stat -f %i "$D/rsyslog")
out=$(lr logrotate_distro_dedupe); rc=$?
[[ $rc -eq 0 ]] && grep -q "^rsyslog: ${LOG}/auth.log taken out — it is rotated by cipi-security-logs$" <<< "$out" \
    && grep -q "^ufw: set aside as ufw.disabled — its only log, ${LOG}/ufw.log, is rotated by cipi-security-logs$" <<< "$out" \
    && pass "says what it changed, and why" || fail "dedupe: rc=${rc} ${out}"
! grep -qx "${LOG}/auth.log" "$D/rsyslog" && grep -qx "# ${LOG}/auth.log: rotated by Cipi (cipi-security-logs)" "$D/rsyslog" \
    && pass "rsyslog: auth.log out, a comment where it was" || fail "rsyslog: $(cat "$D/rsyslog")"
for l in syslog mail.log kern.log user.log cron.log; do grep -qx "${LOG}/${l}" "$D/rsyslog" || fail "rsyslog lost ${l}"; done
grep -q '/usr/lib/rsyslog/rsyslog-rotate' "$D/rsyslog" && pass "…its other five logs and its postrotate as they were" || fail "rsyslog script"
[[ "$(stat -c %i "$D/rsyslog" 2>/dev/null || stat -f %i "$D/rsyslog")" == "$ino" ]] && pass "…the same file (inode), written over" || fail "rsyslog replaced"
[[ ! -e "$D/ufw" && -f "$D/ufw.disabled" ]] && grep -qx "${LOG}/ufw.log" "$D/ufw.disabled" && pass "ufw: set aside whole as ufw.disabled" || fail "ufw: $(ls "$D")"
out=$(logrotate -d "$CONF" 2>&1); rc=$?
[[ $rc -eq 0 ]] && ! grep -q '^error:' <<< "$out" && pass "logrotate: no error, exit 0" || fail "after: rc=${rc} $(grep error <<< "$out")"
grep -q "Ignoring ufw.disabled" <<< "$out" && pass "…and ufw.disabled is not read" || fail "ufw.disabled read"
grep -A2 "rotating pattern: ${LOG}/auth.log" <<< "$out" | grep -q '365 rotations' && grep -A2 "rotating pattern: ${LOG}/ufw.log" <<< "$out" | grep -q '365 rotations' \
    && pass "auth.log and ufw.log: Cipi's rule, 365 days" || fail "patterns: $(grep 'rotating pattern' <<< "$out")"
grep -q "considering log ${LOG}/syslog" <<< "$out" && pass "syslog: still rotated by rsyslog's rule" || fail "syslog not considered"
grep -qx 'systemctl is-failed --quiet logrotate.service' "${TMP}/calls.log" && grep -qx 'systemctl reset-failed logrotate.service' "${TMP}/calls.log" \
    && pass "a failed logrotate.service is reset" || fail "systemctl: $(cat "${TMP}/calls.log" 2>/dev/null)"
out=$(lr logrotate_cipi_check); rc=$?
[[ $rc -eq 0 && -z "$out" ]] && pass "logrotate_cipi_check: silent, 0" || fail "check after: rc=${rc} ${out}"

cp -Rp "$D" "${TMP}/after1"; : > "${TMP}/calls.log"
out=$(lr logrotate_distro_dedupe); rc=$?
[[ $rc -eq 0 && -z "$out" ]] && diff -r "${TMP}/after1" "$D" >/dev/null && ! grep -q reset-failed "${TMP}/calls.log" \
    && pass "run again: nothing to do, nothing said, nothing reset" || fail "second run: rc=${rc} ${out} $(diff -r "${TMP}/after1" "$D")"
rm -rf "${TMP}/after1"

echo "--- what is left alone"
# rsyslog's form with the brace on the last name's line
setup
sed -i.b -e "s|^${LOG}/cron.log$|${LOG}/cron.log {|" -e '/^{$/d' "$D/rsyslog"; rm -f "$D/rsyslog.b"
sed -i.b -e "/^${LOG//\//\\/}\/auth.log$/d" -e "s|^${LOG}/cron.log {|${LOG}/cron.log ${LOG}/auth.log {|" "$D/rsyslog"; rm -f "$D/rsyslog.b"
grep -qx "${LOG}/cron.log ${LOG}/auth.log {" "$D/rsyslog" || fail "fixture: $(cat "$D/rsyslog")"
out=$(lr logrotate_distro_dedupe)
grep -qx "${LOG}/cron.log {" "$D/rsyslog" && logrotate -d "$CONF" >/dev/null 2>&1 \
    && pass "\"a b {\" on one line: the name out, the brace kept" || fail "same line: ${out} $(cat "$D/rsyslog")"
# a glob that matches the log: not a line to take out
setup
sed -i.b "s|^${LOG}/auth.log$|${LOG}/auth*.log|" "$D/rsyslog"; rm -f "$D/rsyslog.b"
cp -p "$D/rsyslog" "${TMP}/rs"
out=$(lr logrotate_distro_dedupe)
cmp -s "${TMP}/rs" "$D/rsyslog" && ! grep -q '^rsyslog' <<< "$out" && pass "a glob in the other rule: left as it is" || fail "glob: ${out}"
lr logrotate_cipi_check >/dev/null; [[ $? -eq 1 ]] && pass "…and still reported by the check" || fail "glob not reported"
# two rules of other packages naming the same log: not Cipi's business
setup
printf '%s/other.log {\n\tweekly\n}\n' "$LOG" > "$D/aaa"; printf '%s/other.log {\n\tdaily\n}\n' "$LOG" > "$D/zzz"; touch "$LOG/other.log"
cp -p "$D/zzz" "${TMP}/zz"
out=$(lr logrotate_distro_dedupe)
cmp -s "${TMP}/zz" "$D/zzz" && [[ -f "$D/aaa" ]] && ! grep -q 'zzz' <<< "$out" && pass "a log two other rules name: left as it is" || fail "others: ${out}"
# ufw.disabled already there: ufw is left, and that is said
setup; echo keep > "$D/ufw.disabled"
out=$(lr logrotate_distro_dedupe)
[[ -f "$D/ufw" ]] && [[ "$(cat "$D/ufw.disabled")" == keep ]] && grep -q 'ufw.disabled is in the way' <<< "$out" \
    && pass "ufw.disabled already there: ufw left, said why" || fail "in the way: ${out}"
# no Cipi rules: nothing at all
setup; rm -f "$D"/cipi-*; cp -Rp "$D" "${TMP}/nocipi"
out=$(lr logrotate_distro_dedupe)
[[ -z "$out" ]] && diff -r "${TMP}/nocipi" "$D" >/dev/null && pass "a server without Cipi's rules: nothing touched" || fail "no cipi: ${out}"

echo "--- who runs it"
grep -q 'logrotate_distro_dedupe' "${ROOT}/setup.sh" && pass "setup.sh" || fail "setup.sh"
grep -q 'logrotate_distro_dedupe' "${LIB}/app.sh" && pass "cipi app fix-permissions (what cipi pending names)" || fail "fix-permissions"
setup
out=$(env -i PATH="${TMP}/bin:$(dirname "$BASH"):/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP" \
    CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/clog" CACHE_CONF_DIR="${TMP}/confd" \
    CIPI_LOGROTATE_D="$D" CIPI_LOGROTATE_CONF="$CONF" \
    "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "${LIB}/migrations/5.33.0.sh" 2>&1); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.33.0 complete' <<< "$out" && grep -q '  logrotate: rsyslog: .*auth.log taken out' <<< "$out" \
    && grep -q '  logrotate: ufw: set aside as ufw.disabled' <<< "$out" && pass "migration 5.33.0: both, exit 0" || fail "migration: rc=${rc} ${out}"
! grep -q 'WARNING: logrotate still reports' <<< "$out" && pass "…and logrotate has nothing left to report" || fail "still reports: ${out}"
grep -q 'MIGRATION 5.33.0: logrotate duplicates' "${TMP}/clog/cipi.log" && pass "…written in cipi.log" || fail "log: $(cat "${TMP}/clog/cipi.log" 2>/dev/null)"
out=$(env -i PATH="${TMP}/bin:$(dirname "$BASH"):/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP" \
    CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/clog" CACHE_CONF_DIR="${TMP}/confd" \
    CIPI_LOGROTATE_D="$D" CIPI_LOGROTATE_CONF="$CONF" \
    "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "${LIB}/migrations/5.33.0.sh" 2>&1); rc=$?
[[ $rc -eq 0 ]] && grep -q "no log named by Cipi's rules and by another" <<< "$out" && pass "migration run again: nothing to do, exit 0" || fail "again: rc=${rc} ${out}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
