#!/bin/bash
# Cipi 5.28.1 — no daily drop of the RAM cache (#615).
#  Root's crontab ran every morning at 05:50 `echo 3 > /proc/sys/vm/drop_caches`
#  and, when what was in swap fitted in RAM, `swapoff -a && swapon -a`. The
#  kernel gives cached memory back as soon as something needs it: the drop only
#  made nginx, PHP-FPM, MariaDB and Valkey read their files from disk again.
#  - setup.sh writes neither; the swap file and vm.swappiness are as before.
#  - Migration 5.28.1 takes out of root's crontab the line Cipi wrote (5.9.0's,
#    or the one before it) and its comment, every other line as it was; a
#    drop_caches line of someone's own stays, and is said. Also on a server
#    with no apps.
# Run from repo root: bash tests/verify-no-drop-caches.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
FX="${ROOT}/tests/fixtures"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== No daily drop of the RAM cache ==="
bash -n "${ROOT}/setup.sh" && pass "setup.sh parses" || fail "setup.sh parse"
bash -n "${LIB}/migrations/5.28.1.sh" && pass "migration 5.28.1 parses" || fail "migration 5.28.1 parse"

echo "--- setup.sh"
cron=$(awk '/cat <<.CRONEOF.$/{on=1; next} /^CRONEOF$/{on=0} on' "${ROOT}/setup.sh")
[[ -n "$cron" ]] && grep -q 'cipi self-update' <<< "$cron" && pass "root's crontab block read" || fail "root's crontab block not found"
! grep -qE 'drop_caches|swapoff|swapon' <<< "$cron" && pass "root's crontab: no drop_caches, no swapoff/swapon" || fail "still there: $(grep -E 'drop_caches|swapoff' <<< "$cron")"
! grep -qF 'Clear RAM cache' <<< "$cron" && pass "… and not its comment" || fail "the comment is still there"
[[ "$(wc -l <<< "$cron")" == "$(( $(wc -l < "${FX}/root-crontab-5.28.0.txt") - 4 ))" ]] \
    && pass "the other lines of 5.28.0's as they were" || fail "lines: $(diff <(printf '%s\n' "$cron") "${FX}/root-crontab-5.28.0.txt")"
grep -q '^    swapon /var/swap.1$' "${ROOT}/setup.sh" && grep -q "^    echo 'vm.swappiness=10' >> /etc/sysctl.conf$" "${ROOT}/setup.sh" \
    && pass "the swap file and vm.swappiness=10: as before" || fail "swap setup changed"

echo "--- migration 5.28.1 on root's crontab"
# Run for real, as self-update runs it; crontab is a stand-in on files: root's
# in $MIG/root.cron, none for the apps.
MIG="${TMP}/mig"
mkdir -p "$MIG/bin" "$MIG/cfg" "$MIG/log"
cat > "$MIG/bin/crontab" <<EOF
#!/bin/bash
f="${MIG}/root.cron"
[[ "\${1:-}" == "-u" ]] && { [[ "\${3:-}" == "-l" ]] && { echo "no crontab for \$2" >&2; exit 1; }; cat > /dev/null; exit 0; }
case "\${1:-}" in
    -l) [[ -f "\$f" ]] || { echo "no crontab for root" >&2; exit 1; }; cat "\$f" ;;
    -) [[ -f "${MIG}/refuse" ]] && exit 1; cat > "\$f" ;;
esac
EOF
chmod +x "$MIG/bin/crontab"
migrate() {
    env -i PATH="$MIG/bin:/usr/local/bin:/usr/bin:/bin" HOME="$MIG" \
        CIPI_LIB="$LIB" CIPI_CONFIG="$MIG/cfg" CIPI_LOG="$MIG/log" \
        bash -c 'set -euo pipefail; bash "${CIPI_LIB}/migrations/5.28.1.sh"' 2>&1
}
without() {   # <crontab> → the same without the line Cipi wrote and its comment
    grep -vE '^50 5 \* \* \* echo 3 > /proc/sys/vm/drop_caches|^# Clear RAM cache|^# in the available RAM with room|^# real use, swapoff pushed' "$1"
}
SAY='cron: no daily drop of the RAM cache and flush of the swap at 05:50'

# 1. A server installed with 5.9.0 or later: the line with the memory check, three lines of comment.
cp "${FX}/root-crontab-5.28.0.txt" "$MIG/root.cron"; without "$MIG/root.cron" > "${TMP}/want"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && pass "installed with 5.9.0+: migration exits 0 (no apps.json)" || fail "rc=${rc}: ${out}"
grep -qF "$SAY" <<< "$out" && pass "… says so" || fail "said: ${out}"
cmp -s "$MIG/root.cron" "${TMP}/want" && pass "… the line and its comment gone, every other line as it was" || fail "crontab: $(diff "${TMP}/want" "$MIG/root.cron")"
[[ "$(wc -l < "$MIG/root.cron")" == 15 ]] && pass "… 19 lines, now 15" || fail "lines: $(wc -l < "$MIG/root.cron")"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 && "$out" != *"$SAY"* && "$out" != *NOTE* ]] && cmp -s "$MIG/root.cron" "${TMP}/want" && pass "run again: nothing to do, nothing said" || fail "again: ${out}"

# 2. Installed before 5.9.0, the line never rewritten: the one without the check, one line of comment.
cp "${FX}/root-crontab-5.8.0.txt" "$MIG/root.cron"; without "$MIG/root.cron" > "${TMP}/want"
out=$(migrate)
grep -qF "$SAY" <<< "$out" && cmp -s "$MIG/root.cron" "${TMP}/want" && ! grep -q 'drop_caches\|Clear RAM' "$MIG/root.cron" \
    && pass "installed before 5.9.0: the old line and its comment gone" || fail "5.8.0: ${out} $(diff "${TMP}/want" "$MIG/root.cron")"

# 3. Installed before 5.9.0, rewritten by migration 5.9.0: the new line under the old comment.
sed 's|^50 5 \* \* \* echo 3 > /proc/sys/vm/drop_caches && swapoff -a && swapon -a 2>/dev/null$|'"$(grep -F '/proc/meminfo' "${FX}/root-crontab-5.28.0.txt" | sed 's/[&|]/\\&/g')"'|' \
    "${FX}/root-crontab-5.8.0.txt" > "$MIG/root.cron"
grep -qF '/proc/meminfo && swapoff' "$MIG/root.cron" && grep -qx '# Clear RAM cache (daily 5:50 AM)' "$MIG/root.cron" || fail "fixture 3 not built"
without "$MIG/root.cron" > "${TMP}/want"
out=$(migrate)
grep -qF "$SAY" <<< "$out" && cmp -s "$MIG/root.cron" "${TMP}/want" && pass "rewritten by 5.9.0 (new line, old comment): both gone" || fail "5.9.0-rewritten: ${out}"

# 4. With apps: the same, and the rest of the migration as before.
cp "${FX}/root-crontab-5.28.0.txt" "$MIG/root.cron"; without "$MIG/root.cron" > "${TMP}/want"
printf '{"shop":{}}\n' > "$MIG/cfg/apps.json"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && grep -qF "$SAY" <<< "$out" && cmp -s "$MIG/root.cron" "${TMP}/want" && grep -q 'Migration 5.28.1 complete' <<< "$out" \
    && pass "a server with apps: the same" || fail "apps: rc=${rc} ${out}"
rm -f "$MIG/cfg/apps.json"

# 5. Someone's own drop_caches line: stays, and is said — beside Cipi's, and alone.
{ cat "${FX}/root-crontab-5.28.0.txt"; echo '0 2 * * * sync; echo 1 > /proc/sys/vm/drop_caches'; } > "$MIG/root.cron"
without "$MIG/root.cron" > "${TMP}/want"
out=$(migrate)
grep -qF "$SAY" <<< "$out" && cmp -s "$MIG/root.cron" "${TMP}/want" && grep -qx '0 2 \* \* \* sync; echo 1 > /proc/sys/vm/drop_caches' "$MIG/root.cron" \
    && pass "a drop_caches line of someone's own beside Cipi's: Cipi's gone, the other kept" || fail "own + Cipi's: ${out}"
grep -q "NOTE: root's crontab has a drop_caches line that is not the one Cipi wrote" <<< "$out" && pass "… and said" || fail "no NOTE: ${out}"
cp "$MIG/root.cron" "${TMP}/before"
out=$(migrate)
cmp -s "$MIG/root.cron" "${TMP}/before" && [[ "$out" != *"$SAY"* ]] && grep -q 'NOTE:' <<< "$out" && pass "that one alone: left as it is, said again" || fail "own alone: ${out}"

# 6. Cipi's line edited by hand (another hour): not Cipi's word for word, left.
sed 's|^50 5 \* \* \* echo 3|30 6 * * * echo 3|' "${FX}/root-crontab-5.28.0.txt" > "$MIG/root.cron"; cp "$MIG/root.cron" "${TMP}/before"
out=$(migrate)
cmp -s "$MIG/root.cron" "${TMP}/before" && grep -q 'NOTE:' <<< "$out" && pass "Cipi's line edited by hand: left as it is, and said" || fail "edited: ${out}"

# 7. crontab - refuses: nothing lost, and said.
cp "${FX}/root-crontab-5.28.0.txt" "$MIG/root.cron"; cp "$MIG/root.cron" "${TMP}/before"; touch "$MIG/refuse"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && cmp -s "$MIG/root.cron" "${TMP}/before" && grep -q "WARNING: could not rewrite root's crontab" <<< "$out" \
    && pass "crontab refuses the new one: the old one stays, a warning, exit 0" || fail "refuse: rc=${rc} ${out}"
rm -f "$MIG/refuse"

# 8. No crontab for root at all.
rm -f "$MIG/root.cron"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 && ! -f "$MIG/root.cron" && "$out" != *WARNING* ]] && pass "no crontab for root: nothing written, nothing said" || fail "none: rc=${rc} ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
