#!/bin/bash
# Local checks for `cipi ban` — list, check, lift (5.31.0):
#  - lift every ban of an address, or the one of a source with --from=<jail>
#    (recidive: the repeat offenders) or --from=crowdsec;
#  - what is still banned after one source is lifted;
#  - check: where an address is banned and until when (fail2ban --with-time);
#  - list --json, list --from, and the firewall status that carries the times;
#  - unban is lift; the panel may run lift and check; nothing else changed.
# fail2ban-client, cscli and systemctl are stubs that keep state.
# Run from repo root: bash tests/verify-ban.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0
FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
B="${TMP}/bin"; S="${TMP}/state"; mkdir -p "$B" "$S"
export BAN_STATE="$S"

echo "=== cipi ban: list, check, lift ==="
for f in ban.sh firewall.sh cipi-api-sudoers.sh completion.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} does not parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi does not parse"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S warning "${LIB}/ban.sh" >/dev/null && pass "ban.sh: shellcheck, warnings and errors" || fail "shellcheck ban.sh: $(shellcheck -S warning "${LIB}/ban.sh" | head -5)"
fi

# ── stubs ────────────────────────────────────────────────────
# A jail is a file: one "ip bantime start" per line. NO_WITH_TIME makes
# `banip --with-time` say nothing (a fail2ban that cannot); FAIL_UNBAN=<jail>
# makes unbanip fail there.
cat > "${B}/fail2ban-client" <<'STUB'
#!/bin/bash
S="$BAN_STATE"
echo "$*" >> "$S/f2b.log"
jails() { ls "$S"/jail.* 2>/dev/null | sed 's|.*/jail\.||' | sort | paste -sd, | sed 's/,/, /g'; }
case "$1" in
    status)
        if [[ -z "${2:-}" ]]; then printf 'Status\n|- Number of jail:\t2\n`- Jail list:\t%s\n' "$(jails)"; exit 0; fi
        [[ -f "$S/jail.$2" ]] || { echo "Sorry but the jail '$2' does not exist"; exit 255; }
        n=$(grep -c . "$S/jail.$2")
        printf 'Status for the jail: %s\n|- Filter\n|  |- Currently failed:\t0\n|  |- Total failed:\t9\n|  `- File list:\t/var/log/auth.log\n`- Actions\n   |- Currently banned:\t%s\n   |- Total banned:\t%s\n   `- Banned IP list:\t%s\n' \
            "$2" "$n" "$n" "$(awk '{print $1}' "$S/jail.$2" | paste -sd' ')"
        ;;
    get)
        [[ "$3" == banip && "${4:-}" == --with-time ]] || exit 0
        [[ -n "${NO_WITH_TIME:-}" ]] && exit 0
        while read -r ip bt start; do
            [[ -z "$ip" ]] && continue
            if [[ "$bt" == -1 ]]; then end="9999-12-31 23:59:59"; else end=$(date -d "@$((start + bt))" '+%Y-%m-%d %H:%M:%S'); fi
            printf '%s \t%s + %s = %s\n' "$ip" "$(date -d "@${start}" '+%Y-%m-%d %H:%M:%S')" "$bt" "$end"
        done < "$S/jail.$2"
        ;;
    set)
        [[ "$3" == unbanip ]] || exit 0
        [[ "${FAIL_UNBAN:-}" == "$2" ]] && { echo "ERROR"; exit 255; }
        grep -v "^$4 " "$S/jail.$2" > "$S/tmp" || true; mv "$S/tmp" "$S/jail.$2"; echo 1
        ;;
esac
STUB
cat > "${B}/cscli" <<'STUB'
#!/bin/bash
S="$BAN_STATE"
echo "$*" >> "$S/cscli.log"
dec() { [[ -f "$S/crowdsec" ]] && cat "$S/crowdsec" || echo '[]'; }
case "$*" in
    "decisions list -o json") dec ;;
    "decisions list --ip "*" -o json"|"decisions list --range "*" -o json")
        v="$4"; dec | jq -c --arg v "$v" '[.[] | {decisions: [.decisions[] | select(.value == $v)]} | select(.decisions | length > 0)]' ;;
    "decisions delete --ip "*|"decisions delete --range "*)
        dec | jq -c --arg v "$4" '[.[] | {decisions: [.decisions[] | select(.value != $v)]} | select(.decisions | length > 0)]' > "$S/cs.tmp"; mv "$S/cs.tmp" "$S/crowdsec" ;;
esac
STUB
cat > "${B}/systemctl" <<'STUB'
#!/bin/bash
case "$*" in
    *is-active*fail2ban*) [[ -n "${NO_F2B:-}" ]] && exit 3; exit 0 ;;
    *is-active*crowdsec*) [[ -n "${CS:-}" ]] && exit 0; exit 3 ;;
    *) exit 0 ;;
esac
STUB
chmod +x "${B}/"*

export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
mkdir -p "$CIPI_CONFIG" "$CIPI_LOG"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\nsource "$CIPI_LIB/firewall.sh"\nsource "$CIPI_LIB/ban.sh"\n')
ban() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nban_command "$@"' ban "$@" 2>&1; }
fwjson() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n_firewall_f2b_json' fw 2>&1; }
NOW=$(date +%s)
# 203.0.113.7: banned by sshd (a day, an hour ago) and by recidive (a week, an hour ago).
# 198.51.100.20: sshd only. 11.2.3.45: recidive only, for good.
seed() {
    printf '203.0.113.7 86400 %s\n198.51.100.20 86400 %s\n' "$((NOW - 3600))" "$((NOW - 600))" > "$S/jail.sshd"
    printf '203.0.113.7 604800 %s\n11.2.3.45 -1 %s\n' "$((NOW - 3600))" "$((NOW - 7200))" > "$S/jail.recidive"
    : > "$S/f2b.log"; : > "$S/cscli.log"; rm -f "$S/crowdsec"
}

echo "--- check"
seed
o=$(ban check 203.0.113.7)
[[ $? -eq 0 && "$o" == *"fail2ban:sshd (failed SSH logins)"* && "$o" == *"fail2ban:recidive (repeat offenders)"* ]] && pass "check: both jails, named for people" || fail "check: ${o}"
[[ "$o" =~ (22h\ 59m|22h\ 58m|23h)\ left && "$o" =~ 6d\ 2[23]h\ left\ \(until\ [0-9-]+\ [0-9:]+\) ]] && pass "…with what is left of each ban, and until when" || fail "check times: ${o}"
[[ "$o" == *"again and again within a day"* && "$o" == *"cipi ban lift 203.0.113.7 --from="* ]] && pass "…what recidive means, and how to lift" || fail "check hints: ${o}"
j=$(ban check 203.0.113.7 --json)
jq -e '.banned and (.bans | length == 2) and (.bans | map(.jail) | sort == ["recidive", "sshd"])
    and (.bans[] | select(.jail == "recidive") | .repeat_offenders and .bantime == 604800 and .left > 600000 and .permanent == false)' >/dev/null <<< "$j" \
    && pass "check --json: the jails, recidive marked, its bantime and what is left" || fail "check json: ${j}"
j=$(ban check 11.2.3.45 --json); jq -e '.bans[0].permanent == true and .bans[0].left == null and .bans[0].until == null' >/dev/null <<< "$j" && pass "check: a ban for good" || fail "permanent: ${j}"
o=$(ban check 11.2.3.45); [[ "$o" == *"for good"* && "$o" != *"for good left"* ]] && pass "…said as for good" || fail "for good: ${o}"
o=$(ban check 192.0.2.1); [[ $? -eq 0 && "$o" == *"192.0.2.1 is not banned"* ]] && pass "check: an address nobody banned" || fail "not banned: ${o}"
j=$(ban check 192.0.2.1 --json); jq -e '.banned == false and .bans == [] and .fail2ban and (.crowdsec | not)' >/dev/null <<< "$j" && pass "…--json: banned false" || fail "not banned json: ${j}"
o=$(ban check 1.2.3.4); jq -e '.banned == false' >/dev/null <<< "$(ban check 1.2.3.4 --json)" && pass "check 1.2.3.4 does not take 11.2.3.45 for it" || fail "substring: ${o}"
o=$(NO_WITH_TIME=1 ban check 203.0.113.7 --json); jq -e '.banned and (.bans | length == 2) and (.bans | all(.left == null))' >/dev/null <<< "$o" \
    && pass "check without --with-time: the jails all the same, no times" || fail "no with-time: ${o}"
for bad in '--json' '1.2.3.4;id' 'abc' '-x' '999.1.1.1x'; do
    o=$(ban check "$bad"); [[ $? -ne 0 ]] || { fail "check '${bad}' accepted: ${o}"; continue; }
done && pass "check refuses an option alone, shell characters, a word"
o=$(NO_F2B=1 ban check 203.0.113.7); [[ $? -ne 0 && "$o" == *"Neither fail2ban nor CrowdSec"* ]] && pass "check: nothing running is said" || fail "none running: ${o}"

echo "--- lift from one source"
seed
o=$(ban lift 203.0.113.7 --from=recidive)
[[ $? -eq 0 && "$o" == *"in fail2ban:recidive (repeat offenders)"* ]] && grep -q '^set recidive unbanip 203.0.113.7$' "$S/f2b.log" && ! grep -q '^set sshd unbanip' "$S/f2b.log" \
    && pass "lift --from=recidive: that jail only (fail2ban-client set recidive unbanip)" || fail "from recidive: ${o}"
[[ "$o" == *"Still banned:"* && "$o" == *"fail2ban:sshd"* && "$o" == *"Every ban at once: cipi ban lift 203.0.113.7"* ]] && pass "…and says where it is still banned" || fail "still banned: ${o}"
grep -q '^203.0.113.7 ' "$S/jail.sshd" && ! grep -q '^203.0.113.7 ' "$S/jail.recidive" && pass "…sshd keeps its ban" || fail "state after from"
grep -q 'ban lift 203.0.113.7 from=recidive' "${CIPI_LOG}/cipi.log" 2>/dev/null && pass "…logged with its source" || fail "log: $(tail -2 "${CIPI_LOG}/cipi.log" 2>/dev/null)"
o=$(ban lift 203.0.113.7 --from=recidive); [[ $? -eq 0 && "$o" == *"203.0.113.7 is not banned in recidive"* && "$o" == *"Still banned:"* ]] && pass "…again: not banned there, still banned elsewhere" || fail "again: ${o}"
o=$(ban lift 203.0.113.7 --from=nosuch); [[ $? -ne 0 && "$o" == *"No jail 'nosuch'"* && "$o" == *"recidive, sshd"* ]] && pass "lift --from=<unknown jail>: refused, with the jails" || fail "unknown jail: ${o}"
for bad in 'rec;id' '../x' '' 'a b'; do
    o=$(ban lift 203.0.113.7 "--from=${bad}"); [[ $? -ne 0 || "$bad" == "" ]] || { fail "--from='${bad}' accepted: ${o}"; continue; }
done && pass "lift --from refuses what is not a jail name"
o=$(ban lift 203.0.113.0/24 --from=sshd); [[ $? -ne 0 && "$o" == *"not ranges"* ]] && pass "lift a range from a jail: refused (fail2ban bans addresses)" || fail "range jail: ${o}"
o=$(ban lift 203.0.113.7 --from=crowdsec); [[ $? -ne 0 && "$o" == *"CrowdSec is not running"* ]] && pass "--from=crowdsec without CrowdSec: refused" || fail "cs off: ${o}"
o=$(NO_F2B=1 CS=1 ban lift 203.0.113.7 --from=sshd); [[ $? -ne 0 && "$o" == *"fail2ban is not running"* ]] && pass "--from=<jail> without fail2ban: refused" || fail "f2b off: ${o}"
seed; : > "$S/f2b.log"
o=$(FAIL_UNBAN=recidive ban lift 203.0.113.7 --from=recidive); [[ $? -ne 0 && "$o" == *"did not lift the ban of 203.0.113.7 in recidive"* && "$o" != *"Ban lifted"* ]] \
    && pass "fail2ban refusing the unban: an error, not a success" || fail "unban failed: ${o}"

echo "--- lift everything (and unban, its name before)"
seed
o=$(ban lift 203.0.113.7); [[ $? -eq 0 ]] && grep -q '^set sshd unbanip 203.0.113.7$' "$S/f2b.log" && grep -q '^set recidive unbanip 203.0.113.7$' "$S/f2b.log" && [[ "$o" == *"Ban lifted: 203.0.113.7"* && "$o" != *"Still banned"* ]] \
    && pass "lift: every jail that holds it" || fail "lift all: ${o}"
seed
o=$(ban unban 11.2.3.45); [[ $? -eq 0 ]] && grep -q '^set recidive unbanip 11.2.3.45$' "$S/f2b.log" && ! grep -q 'sshd unbanip' "$S/f2b.log" && pass "unban is lift (only where it is banned)" || fail "unban: ${o}"
o=$(ban lift 192.0.2.1); [[ $? -eq 0 && "$o" == *"192.0.2.1 is not currently banned"* ]] && pass "lift an address nobody banned: said, exit 0" || fail "nobody: ${o}"
o=$(ban lift --from=sshd 198.51.100.20); [[ $? -eq 0 ]] && grep -q '^set sshd unbanip 198.51.100.20$' "$S/f2b.log" && pass "the option before the address works too" || fail "order: ${o}"
for bad in '--help' '1.2.3.4;id' 'abc' ''; do
    o=$(ban lift "$bad"); [[ $? -ne 0 ]] || { fail "lift '${bad}' accepted: ${o}"; continue; }
done && pass "lift refuses an option, shell characters, a word, nothing"

echo "--- CrowdSec"
seed
echo '[{"decisions":[{"value":"203.0.113.7","scenario":"crowdsecurity/ssh-bf","origin":"crowdsec","duration":"3h59m"}]},{"decisions":[{"value":"192.0.2.0/24","scenario":"manual","origin":"cscli","duration":"20h"}]}]' > "$S/crowdsec"
j=$(CS=1 ban check 203.0.113.7 --json); jq -e '(.bans | length == 3) and (.bans | map(.source) | sort == ["crowdsec", "fail2ban", "fail2ban"]) and (.bans[] | select(.source == "crowdsec") | .reason == "crowdsecurity/ssh-bf" and .duration == "3h59m")' >/dev/null <<< "$j" \
    && pass "check: CrowdSec's decision next to fail2ban's jails" || fail "cs check: ${j}"
o=$(CS=1 ban lift 203.0.113.7 --from=crowdsec); grep -q '^decisions delete --ip 203.0.113.7$' "$S/cscli.log" && ! grep -q unbanip "$S/f2b.log" && [[ "$o" == *"Still banned:"* ]] \
    && pass "lift --from=crowdsec: the decision only, fail2ban's bans kept" || fail "cs from: ${o}"
o=$(CS=1 ban lift 192.0.2.0/24); grep -q '^decisions delete --range 192.0.2.0/24$' "$S/cscli.log" && pass "lift a range: CrowdSec, with --range" || fail "range: ${o}"
seed; echo '[{"decisions":[{"value":"203.0.113.7","scenario":"x","origin":"crowdsec","duration":"1h"}]}]' > "$S/crowdsec"
o=$(CS=1 ban lift 203.0.113.7); grep -q 'decisions delete --ip 203.0.113.7' "$S/cscli.log" && grep -q 'set recidive unbanip 203.0.113.7' "$S/f2b.log" && grep -q 'set sshd unbanip 203.0.113.7' "$S/f2b.log" \
    && pass "lift: fail2ban's jails and CrowdSec together" || fail "lift all cs: ${o}"

echo "--- list"
seed
o=$(ban list); [[ "$o" == *"fail2ban:recidive (repeat offenders · 2 banned)"* && "$o" == *"fail2ban:sshd (failed SSH logins · 2 banned)"* && "$o" =~ 203\.0\.113\.7\ +6d\ 2[23]h\ left && "$o" =~ 11\.2\.3\.45\ +for\ good && "$o" != *"for good left"* ]] && pass "list: by jail, with time left (for good when it never ends)" || fail "list: ${o}"
j=$(ban list --json); jq -e '.fail2ban.running and (.fail2ban.jails | map(.jail) | sort == ["recidive", "sshd"])
    and (.fail2ban.jails[] | select(.jail == "recidive") | .repeat_offenders and (.bans | length == 2))
    and .crowdsec.running == false and .crowdsec.decisions == []' >/dev/null <<< "$j" && pass "list --json" || fail "list json: ${j}"
j=$(ban list --json --from=recidive); jq -e '(.fail2ban.jails | length == 1) and .fail2ban.jails[0].jail == "recidive"' >/dev/null <<< "$j" && pass "list --from=recidive: that jail only" || fail "list from: ${j}"
o=$(ban list --from=nosuch); [[ $? -ne 0 && "$o" == *"No jail 'nosuch'"* ]] && pass "list --from=<unknown>: refused" || fail "list unknown: ${o}"
: > "$S/jail.sshd"; : > "$S/jail.recidive"
o=$(ban list); [[ "$o" == *"No banned IPs"* ]] && pass "list: nobody banned" || fail "empty list: ${o}"

echo "--- the firewall's status carries the times"
seed
j=$(fwjson)
jq -e '(.jails[] | select(.jail == "recidive") | .repeat_offenders and (.banned | sort == ["11.2.3.45", "203.0.113.7"]) and (.bans | map(select(.ip == "203.0.113.7"))[0].left > 600000))
    and (.jails[] | select(.jail == "sshd") | (.repeat_offenders | not) and .count == 2)' >/dev/null <<< "$j" \
    && pass "firewall status --json: banned as before, and bans with what is left" || fail "fw json: ${j}"
j=$(NO_WITH_TIME=1 fwjson); jq -e '.jails[] | select(.jail == "sshd") | (.bans | length == 2) and (.bans | all(.left == null))' >/dev/null <<< "$j" && pass "…without --with-time: the bans, no times" || fail "fw no time: ${j}"

echo "--- help, completion, the panel"
grep -q 'ban|fail2ban|unban|recidive)' "${ROOT}/cipi" && grep -q '_help_cmd "cipi ban lift <IP> --from=recidive"' "${ROOT}/cipi" && pass "help: cipi help ban (and recidive)" || fail "help"
grep -q 'sub="list check lift unban"' "${LIB}/completion.sh" && pass "completion" || fail "completion"
SUD="${LIB}/cipi-api-sudoers.sh"
for c in "ban unban *" "ban lift *" "ban check *"; do
    grep -qF "/usr/local/bin/cipi ${c}, " "$SUD" && pass "sudoers: cipi ${c}" || fail "sudoers misses cipi ${c}"
done
if command -v visudo >/dev/null 2>&1; then
    ( source "$SUD"; sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "$SUD" | sed '1d;$d' ) > "${TMP}/sudoers"
    visudo -cf "${TMP}/sudoers" >/dev/null 2>&1 && pass "the panel's whitelist passes visudo" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -2)"
fi

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
