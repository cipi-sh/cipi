#!/bin/bash
# Local checks for two issues solved in 5.32.0:
#  #628 — CrowdSec, cloudflared, Tailscale and NetBird come from their
#         vendors' apt repositories and were never updated: `cipi autoupdate`
#         patches them while each is in use, checks that the way in works
#         again, and puts back the version it had when it does not;
#         `cipi pending` names an update waiting or one that failed.
#  #627 — CrowdSec without the rescue listener: `enable --no-rescue`,
#         `rescue off|on`, refused without another way back unless
#         --console-access, the choice kept by later runs.
# dpkg-query, apt-get, apt-cache, systemctl, journalctl, cscli, ufw and the
# firewall tools are stubs that keep state in files.
# Run from repo root: bash tests/verify-5.32.0-issues.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0
FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
B="${TMP}/bin"; S="${TMP}/state"; CFG="${TMP}/cipi"
mkdir -p "$B" "$S" "$CFG"
export STUB_STATE="$S"

echo "=== 5.32.0: issues #628 (vendor tools on the nightly update) and #627 (CrowdSec without the rescue) ==="
for f in autoupdate.sh pending.sh crowdsec.sh firewall.sh notifications.sh cipi-api-sudoers.sh completion.sh migrations/5.32.0.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} does not parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi or setup.sh does not parse"
if command -v shellcheck >/dev/null 2>&1; then
    out=$(shellcheck -S warning -e SC2120 "${LIB}/autoupdate.sh" "${LIB}/migrations/5.32.0.sh" 2>&1) \
        && pass "autoupdate.sh, the migration: shellcheck, warnings and errors" || fail "shellcheck: $(head -12 <<< "$out")"
    # crowdsec.sh carries two warnings from before (unused i, bin): none more.
    if git -C "$ROOT" cat-file -e origin/master:lib/crowdsec.sh 2>/dev/null; then
        a=$(git -C "$ROOT" show origin/master:lib/crowdsec.sh | shellcheck -S warning -s bash -e SC2120 - 2>&1 | grep -c '\^-- SC\|\^-*\^ SC' || true)
        b=$(shellcheck -S warning -e SC2120 "${LIB}/crowdsec.sh" 2>&1 | grep -c '\^-- SC\|\^-*\^ SC' || true)
        [[ "$b" -le "$a" ]] && pass "crowdsec.sh: no shellcheck warning added (${b})" || fail "crowdsec.sh: ${b} warnings, ${a} before: $(shellcheck -S warning -e SC2120 "${LIB}/crowdsec.sh" | head -12)"
    fi
fi

# ── stubs ────────────────────────────────────────────────────
# A package is $S/pkg.<name> ("<version>"), what apt offers $S/cand.<name>.
cat > "${B}/dpkg-query" <<'STUB'
#!/bin/bash
p="${@: -1}"; f="$STUB_STATE/pkg.$p"
[[ -f "$f" ]] || exit 1
printf 'installed %s' "$(cat "$f")"
STUB
cat > "${B}/apt-cache" <<'STUB'
#!/bin/bash
[[ "$1" == policy ]] || exit 0
shift
for p in "$@"; do
    i="(none)"; [[ -f "$STUB_STATE/pkg.$p" ]] && i=$(cat "$STUB_STATE/pkg.$p")
    c="$i"; [[ -f "$STUB_STATE/cand.$p" ]] && c=$(cat "$STUB_STATE/cand.$p")
    printf '%s:\n  Installed: %s\n  Candidate: %s\n  Version table:\n' "$p" "$i" "$c"
done
STUB
# install: --only-upgrade moves a package to its candidate, pkg=ver to ver.
# A unit named in $S/restarts.<pkg> is restarted by the package itself.
cat > "${B}/apt-get" <<'STUB'
#!/bin/bash
echo "apt-get $*" >> "$STUB_STATE/calls"
only=false; inst=false
for a in "$@"; do [[ "$a" == install ]] && inst=true; [[ "$a" == --only-upgrade ]] && only=true; done
[[ "$inst" == true ]] || exit 0
[[ -f "$STUB_STATE/apt.fail" ]] && exit 100
skip=false
for a in "$@"; do
    if [[ "$skip" == true ]]; then skip=false; continue; fi
    case "$a" in
        -o) skip=true; continue ;;
        -*|install) continue ;;
        *=*) p="${a%%=*}"; v="${a#*=}"; echo "$v" > "$STUB_STATE/pkg.$p" ;;
        *) p="$a"; [[ "$only" == true && -f "$STUB_STATE/cand.$p" ]] && cp "$STUB_STATE/cand.$p" "$STUB_STATE/pkg.$p" ;;
    esac
    if [[ -f "$STUB_STATE/restarts.$p" ]]; then
        u=$(cat "$STUB_STATE/restarts.$p"); n=$(cat "$STUB_STATE/start.$u" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_STATE/start.$u"
        echo "package restarted $u" >> "$STUB_STATE/calls"
    fi
done
exit 0
STUB
cat > "${B}/systemctl" <<'STUB'
#!/bin/bash
S="$STUB_STATE"
case "$1" in
    show) u="${@: -1}"; cat "$S/start.$u" 2>/dev/null || echo 0 ;;
    restart) echo "systemctl restart $2" >> "$S/calls"; n=$(cat "$S/start.$2" 2>/dev/null || echo 0); echo $((n + 1)) > "$S/start.$2" ;;
    is-active) u="${@: -1}"; [[ -f "$S/active.$u" ]] ;;
    cat) u="${2%.service}"; [[ -f "$S/unit.$u" ]] ;;
    *) echo "systemctl $*" >> "$S/calls" ;;
esac
STUB
# cloudflared holds its connections only on the version in $S/good.cloudflared.
cat > "${B}/journalctl" <<'STUB'
#!/bin/bash
v=$(cat "$STUB_STATE/pkg.cloudflared" 2>/dev/null)
[[ -f "$STUB_STATE/good.cloudflared" && "$v" == "$(cat "$STUB_STATE/good.cloudflared")" ]] \
    && echo "INF Registered tunnel connection connIndex=0 location=fra01 protocol=quic"
exit 0
STUB
cat > "${B}/cscli" <<'STUB'
#!/bin/bash
echo "cscli $*" >> "$STUB_STATE/calls"
[[ "$1 $2" == "lapi status" && -f "$STUB_STATE/cscli.fail" ]] && exit 1
[[ "$1 $2" == "decisions list" ]] && { echo '[]'; exit 0; }
exit 0
STUB
printf '#!/bin/bash\nexit 0\n' > "${B}/sleep"   # the waits for a tool to come back, made instant
for t in ufw iptables ip6tables nft openssl; do printf '#!/bin/bash\necho "%s $*" >> "$STUB_STATE/calls"\nexit 0\n' "$t" > "${B}/${t}"; done
chmod +x "${B}"/*

reset_state() { rm -rf "$S"; mkdir -p "$S"; rm -rf "$CFG"; mkdir -p "$CFG"; }

PRELUDE='
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
info(){ echo "INFO $*"; }; warn(){ echo "WARN $*"; }; success(){ echo "OK $*"; }; error(){ echo "ERR $*"; }; step(){ echo "STEP $*"; }
log_action(){ echo "log $*" >> "$STUB_STATE/calls"; }; log_event(){ :; }
cipi_notify(){ printf "notify %s | %s | %s\n" "$3" "$1" "$2" >> "$STUB_STATE/calls"; }
notify_now(){ echo now; }
vault_read(){ [[ -f "${CIPI_CONFIG}/$1" ]] && cat "${CIPI_CONFIG}/$1" || echo "{}"; }
vault_write(){ cat > "${CIPI_CONFIG}/$1"; }
systemd_unit_exists(){ systemctl cat "${1%.service}.service" &>/dev/null; }
_cipi_run_timed(){ shift; "$@"; }
_get_client_ip(){ echo "${SESSION_IP:-local}"; }
_get_session_key_name(){ echo "alice@laptop"; }
confirm(){ return 0; }
'
. /dev/null
# Mesh: connected on the version in $S/good.<provider>.
MESHSTUB='_mesh_live(){ local v; v=$(cat "$STUB_STATE/pkg.$1" 2>/dev/null); if [[ -f "$STUB_STATE/good.$1" && "$v" == "$(cat "$STUB_STATE/good.$1")" ]]; then echo "{\"running\":true,\"connected\":true}"; else echo "{\"running\":true,\"connected\":false}"; fi; }'

au() {   # <code> — autoupdate.sh and pending.sh, as cipi loads them
    PATH="$B:$PATH" CIPI_CONFIG="$CFG" CIPI_LIB="$LIB" AUTOUPDATE_STATE="$S/autoupdate.state" AUTOUPDATE_CRON="$S/cron" AUTOUPDATE_LOCK="$S/lock" \
    AUTOUPDATE_VENDOR_WAIT=3 AUTOUPDATE_VENDOR_POLL=1 MESH_TS_LIST="$S/tailscale.list" MESH_NB_LIST="$S/netbird.list" \
    bash -c "set -euo pipefail; ${PRELUDE}
source '${LIB}/autoupdate.sh'; source '${LIB}/pending.sh'; ${MESHSTUB}; $1" 2>&1
}
calls() { cat "$S/calls" 2>/dev/null; }
has() { grep -qF -- "$1" "$S/calls" 2>/dev/null; }

# ═════════ #628 ═════════════════════════════════════════════
echo ""
echo "--- #628: the components"
reset_state
out=$(au 'echo "$AUTOUPDATE_COMPONENTS"')
[[ "$out" == "composer node frankenphp crowdsec cloudflared tailscale netbird nginx valkey pgsql mariadb" ]] \
    && pass "the four come after the runtimes and before the stack (the databases still last)" || fail "components: ${out}"
out=$(au 'for n in crowdsec cscli cloudflared tunnel tailscale netbird; do _autoupdate_normalize $n; done | paste -sd" " -; _autoupdate_normalize wireguard || echo refused')
[[ "$out" == $'crowdsec crowdsec cloudflared cloudflared tailscale netbird\nrefused' ]] && pass "names and aliases (cscli, tunnel)" || fail "names: ${out}"
out=$(au 'for c in crowdsec cloudflared tailscale netbird; do autoupdate_enabled $c && printf 1 || printf 0; done')
[[ "$out" == "1111" ]] && pass "on unless switched off, as the other components" || fail "default switches: ${out}"

echo ""
echo "--- #628: only while the feature is on"
reset_state
out=$(au 'for c in crowdsec cloudflared tailscale netbird; do autoupdate_installed $c && printf 1 || printf 0; done')
[[ "$out" == "0000" ]] && pass "nothing in use: nothing to patch" || fail "in use with nothing on: ${out}"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "1.94.2" > "$S/pkg.tailscale"; echo "0.60.1" > "$S/pkg.netbird"
out=$(au 'for c in cloudflared tailscale netbird; do autoupdate_installed $c && printf 1 || printf 0; done')
[[ "$out" == "000" ]] && pass "a cloudflared, Tailscale or NetBird installed for something else is not Cipi's to patch" || fail "packages alone count: ${out}"
echo '{"enabled":true}' > "$CFG/zt.json"; echo '{"enabled":true,"provider":"tailscale"}' > "$CFG/zt-mesh.json"
out=$(au 'for c in cloudflared tailscale netbird; do autoupdate_installed $c && printf 1 || printf 0; done')
[[ "$out" == "110" ]] && pass "Zero Trust on: cloudflared; the server's mesh (Tailscale): only that client" || fail "in use: ${out}"
touch "$S/unit.crowdsec"; cp "$B/cscli" "$B/cscli.real" 2>/dev/null
out=$(au 'autoupdate_installed crowdsec && echo yes || echo no')
[[ "$out" == yes ]] && pass "CrowdSec: in use when cscli and its unit are there" || fail "crowdsec in use: ${out}"

echo ""
echo "--- #628: cloudflared"
reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; touch "$S/cloudflared.list.flag"
mkdir -p "$S/etc"; : > "$S/etc/cloudflared.list"
out=$(au '_autoupdate_vendor_list(){ echo "'"$S"'/etc/cloudflared.list"; }; _autoupdate_vendor cloudflared')
grep -q "INFO cloudflared is up to date (cloudflared 2026.11.0)" <<< "$out" && ! has "--only-upgrade" \
    && pass "nothing newer: nothing installed, nothing restarted" || fail "up to date: ${out} / $(calls)"
grep -q "Dir::Etc::sourcelist=$S/etc/cloudflared.list" <<< "$(calls)" && grep -q 'Dir::Etc::sourceparts=-' <<< "$(calls)" \
    && pass "only cloudflared's repository is read" || fail "apt update: $(calls)"

reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"; echo "2026.12.0" > "$S/good.cloudflared"; echo 5 > "$S/start.cloudflared"
out=$(au '_autoupdate_vendor cloudflared'); rc=$?
[[ "$rc" -eq 0 ]] && grep -q "OK cloudflared upgraded: cloudflared 2026.11.0→2026.12.0" <<< "$out" \
    && pass "upgraded, and its connections are registered again" || fail "upgrade: rc=${rc} ${out}"
has "apt-get -o DPkg::Lock::Timeout=300 install -y -qq -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold --only-upgrade cloudflared" \
    && pass "only its own package, --only-upgrade, Cipi's configuration kept" || fail "install line: $(calls)"
has "systemctl restart cloudflared" && pass "the package leaves Cipi's unit on the old binary: Cipi restarts it" || fail "not restarted: $(calls)"
has "notify security_upgrade | Cipi cloudflared upgraded" && pass "notified (security_upgrade)" || fail "notify: $(calls)"

reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"; echo "2026.12.0" > "$S/good.cloudflared"
echo cloudflared > "$S/restarts.cloudflared"
out=$(au '_autoupdate_vendor cloudflared')
! has "systemctl restart cloudflared" && has "package restarted cloudflared" \
    && pass "a unit the package restarted itself is not restarted twice" || fail "double restart: $(calls)"

reset_state
echo '{"enabled":true,"lock_ssh":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"; echo "2026.11.0" > "$S/good.cloudflared"
out=$(au '_autoupdate_vendor cloudflared'); rc=$?
[[ "$rc" -ne 0 ]] && has "install -y -qq --allow-downgrades -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold cloudflared=2026.11.0" \
    && [[ "$(cat "$S/pkg.cloudflared")" == "2026.11.0" ]] \
    && pass "no connection after the upgrade: the version it had is put back" || fail "rollback: rc=${rc} ${out} / $(calls)"
grep -q "ERR cloudflared: the upgrade did not work — put back on cloudflared=2026.11.0, and it works again" <<< "$out" \
    && has "notify security_upgrade_fail | Cipi cloudflared upgrade failed" \
    && pass "…it works again, said, and notified as a failure (urgent)" || fail "rollback report: ${out} / $(calls)"
au '_notify_trigger_urgent(){ :; }' >/dev/null
grep -q '^security_upgrade|Security|' "${LIB}/notifications.sh" && grep -q '^security_upgrade_fail|Security|' "${LIB}/notifications.sh" \
    && grep -q 'security_upgrade_fail "' "${LIB}/notifications.sh" \
    && pass "the two notification triggers, the failure among the urgent ones" || fail "notification catalog"

reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"
out=$(au '_autoupdate_vendor cloudflared'); rc=$?
[[ "$rc" -ne 0 ]] && grep -q "it could not be put back\|does not answer yet\|check it now" <<< "$out$(calls)" \
    && pass "neither version connects: said as such, with what to look at" || fail "both bad: ${out}"
reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; touch "$S/unit.cloudflared" "$S/active.cloudflared"
echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"; touch "$S/apt.fail"; echo "2026.11.0" > "$S/good.cloudflared"
out=$(au '_autoupdate_vendor cloudflared'); rc=$?
[[ "$rc" -ne 0 ]] && grep -q "ERR apt could not upgrade cloudflared" <<< "$out" && ! has "notify security_upgrade |" \
    && pass "apt refuses: nothing reported as upgraded, the tool checked again" || fail "apt failure: ${out}"

echo ""
echo "--- #628: Tailscale, NetBird, CrowdSec"
reset_state
echo '{"enabled":true,"provider":"tailscale","lock_ssh":true}' > "$CFG/zt-mesh.json"; touch "$S/unit.tailscaled" "$S/active.tailscaled"
echo "1.94.2" > "$S/pkg.tailscale"; echo "1.96.0" > "$S/cand.tailscale"; echo "1.96.0" > "$S/good.tailscale"; echo tailscaled > "$S/restarts.tailscale"
out=$(au '_autoupdate_vendor tailscale'); rc=$?
[[ "$rc" -eq 0 ]] && grep -q "OK Tailscale upgraded: tailscale 1.94.2→1.96.0" <<< "$out" && ! has "systemctl restart tailscaled" \
    && pass "Tailscale: upgraded, on its network again; its package restarted tailscaled" || fail "tailscale: rc=${rc} ${out} / $(calls)"
reset_state
echo '{"enabled":true,"provider":"netbird"}' > "$CFG/zt-mesh.json"; touch "$S/unit.netbird" "$S/active.netbird"
echo "0.60.1" > "$S/pkg.netbird"; echo "0.61.0" > "$S/cand.netbird"; echo "0.60.1" > "$S/good.netbird"
out=$(au '_autoupdate_vendor netbird'); rc=$?
[[ "$rc" -ne 0 ]] && [[ "$(cat "$S/pkg.netbird")" == "0.60.1" ]] && has "systemctl restart netbird" \
    && pass "NetBird off its network after the upgrade: put back, and restarted" || fail "netbird: rc=${rc} ${out} / $(calls)"
reset_state
touch "$S/unit.crowdsec" "$S/active.crowdsec" "$S/unit.crowdsec-firewall-bouncer" "$S/active.crowdsec-firewall-bouncer"
echo "1.7.2" > "$S/pkg.crowdsec"; echo "1.7.4" > "$S/cand.crowdsec"
echo "0.0.33" > "$S/pkg.crowdsec-firewall-bouncer-nftables"; echo "0.0.34" > "$S/cand.crowdsec-firewall-bouncer-nftables"
out=$(au '_autoupdate_vendor crowdsec'); rc=$?
[[ "$rc" -eq 0 ]] && has "--only-upgrade crowdsec crowdsec-firewall-bouncer-nftables" && has "systemctl restart crowdsec" \
    && has "systemctl restart crowdsec-firewall-bouncer" && has "cscli lapi status" \
    && pass "CrowdSec: the engine and the bouncer installed, both restarted (the bouncer punches the rescue hole again), the engine answers" \
    || fail "crowdsec: rc=${rc} ${out} / $(calls)"
reset_state
touch "$S/unit.crowdsec" "$S/active.crowdsec" "$S/cscli.fail"
echo "1.7.2" > "$S/pkg.crowdsec"; echo "1.7.4" > "$S/cand.crowdsec"
out=$(au '_autoupdate_vendor crowdsec'); rc=$?
[[ "$rc" -ne 0 ]] && has "crowdsec=1.7.2" && pass "CrowdSec's engine does not answer: put back" || fail "crowdsec rollback: ${out}"

echo ""
echo "--- #628: cipi autoupdate and cipi pending"
reset_state
echo '{"enabled":true}' > "$CFG/zt.json"; echo "2026.11.0" > "$S/pkg.cloudflared"; echo "2026.12.0" > "$S/cand.cloudflared"
echo '{"cloudflared":false}' > "$CFG/autoupdate.json"
out=$(au 'PENDING_ITEMS=(); _pending_vendor; printf "%s\n" "${PENDING_ITEMS[@]}"')
grep -q $'^warning\tvendor-cloudflared\tcloudflared: 1 package update(s) waiting (cloudflared 2026.11.0→2026.12.0) — its automatic update is off\tcipi autoupdate run cloudflared' <<< "$out" \
    && pass "pending: an update waiting where the automatic update is off" || fail "pending off: ${out}"
echo '{}' > "$CFG/autoupdate.json"; echo "cloudflared failed $(date +%s) " > "$S/autoupdate.state"
out=$(au 'PENDING_ITEMS=(); _pending_vendor; printf "%s\n" "${PENDING_ITEMS[@]}"')
grep -q $'^warning\tautoupdate-cloudflared\tThe automatic update of cloudflared failed on' <<< "$out" && grep -q "without the newer fixes" <<< "$out" \
    && pass "pending: an automatic update that failed (the tool runs the version it had)" || fail "pending failed: ${out}"
: > "$S/autoupdate.state"
out=$(au 'PENDING_ITEMS=(); _pending_vendor; echo "n=${#PENDING_ITEMS[@]}"')
[[ "$out" == "n=0" ]] && pass "pending: nothing to say while the nightly update takes care of it" || fail "pending quiet: ${out}"
grep -q '_pending_vendor$' "${LIB}/pending.sh" && pass "pending_collect asks for it" || fail "_pending_vendor not collected"
out=$(au '_stack_upgrade_present(){ return 1; }; db_mysql_label(){ echo MariaDB; }; NODE_ROOT=/nonexistent; _autoupdate_status')
grep -q "cloudflared  on" <<< "$out" && grep -q "CrowdSec     not in use" <<< "$out" && grep -q "Tailscale    not in use" <<< "$out" \
    && pass "cipi autoupdate shows them: on while in use, 'not in use' otherwise" || fail "status: ${out}"
diff <(sed -n '/cat > \/etc\/cron.d\/cipi-autoupdate/,/^EOF/p' "${ROOT}/setup.sh" | sed '1d;$d') <(sed -n '/cat > "\$AUTOUPDATE_CRON"/,/^EOF/p' "${LIB}/autoupdate.sh" | sed '1d;$d') >/dev/null \
    && pass "setup.sh and the lib write the same nightly job" || fail "cron files differ"
grep -q 'Origins-Pattern' "${ROOT}/setup.sh" && fail "unattended-upgrades now follows vendor origins (it would restart them unchecked)" \
    || pass "unattended-upgrades still does not touch them: a tunnel or mesh client is restarted only with its check"
grep -q 'crowdsec cloudflared tailscale netbird' "${LIB}/completion.sh" && grep -q 'crowdsec cloudflared tailscale netbird' "${ROOT}/cipi" \
    && pass "completion and help name them" || fail "completion/help"

echo ""
echo "--- #628: the migration"
reset_state
echo '{"composer":false,"node":false,"frankenphp":false,"nginx":false,"valkey":false,"pgsql":false,"mariadb":false}' > "$CFG/autoupdate.json"
# The real vault: its key, openssl (not the stub), the files encrypted as on a server.
openssl rand -hex 32 > "$CFG/.vault_key"
mig() { CIPI_CONFIG="$CFG" CIPI_LIB="$LIB" AUTOUPDATE_CRON="$S/cron" AUTOUPDATE_STATE="$S/autoupdate.state" bash "${LIB}/migrations/5.32.0.sh" 2>&1; }
vread() { if jq empty "$CFG/$1" 2>/dev/null; then cat "$CFG/$1"; else openssl enc -d -aes-256-cbc -pbkdf2 -pass "file:$CFG/.vault_key" -in "$CFG/$1" 2>/dev/null; fi; }
out=$(mig); rc=$?
[[ "$rc" -eq 0 ]] && [[ "$(vread autoupdate.json | jq -c '[.crowdsec, .cloudflared, .tailscale, .netbird, .mariadb]')" == '[false,false,false,false,false]' ]] \
    && pass "every component off: the four start off too" || fail "migration all off: rc=${rc} ${out} / $(vread autoupdate.json)"
echo '{"mariadb":false}' > "$CFG/autoupdate.json"
out=$(mig); rc=$?
[[ "$rc" -eq 0 ]] && [[ "$(vread autoupdate.json | jq -c '[.crowdsec, .cloudflared]')" == '[null,null]' ]] && grep -q "patched every night while in use" <<< "$out" \
    && pass "some components on: the four are on (nobody decided about them)" || fail "migration mixed: ${out}"

# ═════════ #627 ═════════════════════════════════════════════
echo ""
echo "--- #627: the ways back after a ban"
cs() {   # <code> — crowdsec.sh as cipi loads it
    PATH="$B:$PATH" CIPI_CONFIG="$CFG" CIPI_LIB="$LIB" SESSION_IP="${SESSION_IP:-}" \
    bash -c "set -uo pipefail; ${PRELUDE}
parse_args(){ for a in \"\$@\"; do case \"\$a\" in --*=*) k=\"\${a%%=*}\"; k=\"\${k#--}\"; printf -v \"ARG_\${k//-/_}\" '%s' \"\${a#*=}\";; --*) k=\"\${a#--}\"; printf -v \"ARG_\${k//-/_}\" '%s' true;; esac; done; }; source '${LIB}/crowdsec.sh'; $1" 2>&1
}
reset_state
out=$(cs '_crowdsec_recovery_paths | wc -l'); [[ "$out" == "0" ]] && pass "nothing set up: no way back" || fail "paths: ${out}"
echo '{"enabled":true,"provider":"tailscale"}' > "$CFG/zt-mesh.json"
out=$(cs '_crowdsec_recovery_paths | cut -f1'); [[ -z "$out" ]] && pass "a mesh whose client is stopped is not one" || fail "stopped mesh: ${out}"
touch "$S/active.tailscaled"
out=$(cs '_crowdsec_recovery_paths'); grep -q $'^mesh\tTailscale: SSH from any device' <<< "$out" && pass "Tailscale running: a way back" || fail "mesh: ${out}"
echo '{"enabled":true,"ssh":{"hostname":"ssh.example.com"}}' > "$CFG/zt.json"; touch "$S/active.cloudflared"
out=$(cs '_crowdsec_recovery_paths'); grep -q $'^cloudflare-ssh\tSSH through the Cloudflare Tunnel (ssh.example.com)' <<< "$out" && pass "SSH through the Cloudflare Tunnel: a way back" || fail "cf ssh: ${out}"

reset_state
printf '203.0.113.9\n198.51.100.0/24\n' > "$CFG/crowdsec-allow.list"
out=$(SESSION_IP=203.0.113.9 cs '_crowdsec_recovery_paths | cut -f2')
[[ "$out" == "198.51.100.0/24: an address CrowdSec never bans (cipi crowdsec allow)" ]] \
    && pass "an install from before: the address of this session does not count, another allowlisted one does" || fail "legacy allowlist: ${out}"
reset_state
out=$(SESSION_IP=203.0.113.9 cs '_crowdsec_allow_this_ssh >/dev/null; cat "$CROWDSEC_ALLOW_AUTO"; echo ---; _crowdsec_recovery_paths | wc -l')
[[ "$out" == $'203.0.113.9\n---\n0' ]] && pass "the session enable allowlists on its own is recorded, and is not a way back" || fail "auto: ${out}"
out=$(SESSION_IP=203.0.113.9 cs '_crowdsec_allow_mark 203.0.113.9; _crowdsec_recovery_paths | cut -f1')
[[ "$out" == "allowlist" ]] && pass "allowlisted by someone (cipi crowdsec allow): it is one" || fail "explicit: ${out}"
printf '127.0.0.1\n::1\n' >> "$CFG/crowdsec-allow.list"
out=$(SESSION_IP=203.0.113.9 cs '_crowdsec_recovery_paths | cut -f2 | cut -d: -f1 | paste -sd" " -')
[[ "$out" == "203.0.113.9" ]] && pass "localhost on the allowlist (a panel on the same server) is no way back" || fail "loopback counted: ${out}"
out=$(cs 'touch "$CROWDSEC_ALLOW_AUTO"; _crowdsec_allow_this_ssh >/dev/null; wc -l < "$CROWDSEC_ALLOW_AUTO"')
[[ "$out" == "0" ]] && pass "an address already allowlisted by someone stays theirs when enable runs from it" || fail "re-auto: ${out}"

echo ""
echo "--- #627: the check, off, on"
reset_state
out=$(cs '_crowdsec_rescue_off_check false; echo "rc=$?"')
grep -q "ERR No way back after a ban without the rescue" <<< "$out" && grep -q -- "--console-access" <<< "$out" && grep -q "rc=1" <<< "$out" \
    && pass "no way back: refused, with what would be one" || fail "check refuses: ${out}"
out=$(cs '_crowdsec_rescue_off_check true; echo "rc=$?"')
grep -q "WARN No other way back found: after a ban, the provider's console" <<< "$out" && grep -q "rc=0" <<< "$out" \
    && pass "--console-access: the operator's word" || fail "check console: ${out}"

reset_state
for f in port token crt key; do echo x > "$CFG/crowdsec-rescue.$f"; done
echo 47123 > "$CFG/crowdsec-rescue.port"
touch "$S/unit.crowdsec-firewall-bouncer" "$S/active.crowdsec-firewall-bouncer" "$S/active.cipi-crowdsec-rescue"
out=$(cs '_crowdsec_rescue_turn_off true "x"')
ls "$CFG"/crowdsec-rescue.{port,token,crt,key} >/dev/null 2>&1 && fail "rescue files left: $(ls "$CFG")" || pass "off: no port, no token, no certificate"
has "systemctl disable --now cipi-crowdsec-rescue" && has "ufw delete allow 47123/tcp" && has "iptables -D INPUT -p tcp --dport 47123" \
    && pass "…the listener stopped, its UFW rule and INPUT hole removed" || fail "stop: $(calls)"
has "systemctl restart crowdsec-firewall-bouncer" && pass "…the bouncer restarted: its table rebuilt without the hole" || fail "bouncer not restarted: $(calls)"
[[ "$(jq -c '{console_access, by}' "$CFG/crowdsec-rescue.off")" == '{"console_access":true,"by":"alice@laptop"}' ]] && [[ "$(stat -c %a "$CFG/crowdsec-rescue.off")" == 600 ]] \
    && pass "…the choice kept (root only): when, the console named, by whom" || fail "marker: $(cat "$CFG/crowdsec-rescue.off")"
has "notify crowdsec_rescue | Cipi CrowdSec rescue turned off" && grep -q "no longer works" <<< "$(calls)" \
    && pass "…mailed: the rescue URL in earlier mails is dead" || fail "off mail: $(calls)"
since=$(jq -r .off_since "$CFG/crowdsec-rescue.off"); : > "$S/calls"; rm -f "$S/active.cipi-crowdsec-rescue"; sleep 1
cs '_crowdsec_rescue_turn_off false "x"' >/dev/null
[[ "$(jq -r '.off_since + " " + (.console_access|tostring)' "$CFG/crowdsec-rescue.off")" == "${since} true" ]] && ! has "notify" && ! has "restart crowdsec-firewall-bouncer" \
    && pass "a later run keeps the choice as it was, and mails nothing" || fail "kept: $(cat "$CFG/crowdsec-rescue.off") / $(calls)"
out=$(cs '_crowdsec_installed(){ return 0; }; _crowdsec_rescue_cli token; echo "rc=$?"')
grep -q "ERR The rescue is off on this server — cipi crowdsec rescue on" <<< "$out" && pass "rescue token: refused while off" || fail "token when off: ${out}"
out=$(cs '_crowdsec_installed(){ return 0; }; _crowdsec_rescue_cli rotate; echo "rc=$?"')
grep -q "ERR The rescue is off" <<< "$out" && ! has "openssl rand" && pass "rescue rotate: refused while off, no token made" || fail "rotate when off: ${out}"
out=$(cs '_crowdsec_installed(){ return 0; }; _crowdsec_rescue_start(){ echo started; }; _crowdsec_rescue_mail(){ echo mailed; }; _crowdsec_rescue_print(){ :; }; _crowdsec_rescue_cli on')
[[ ! -f "$CFG/crowdsec-rescue.off" ]] && grep -q started <<< "$out" && grep -q mailed <<< "$out" \
    && pass "rescue on: the choice forgotten, the listener started, the new curl mailed" || fail "on: ${out}"
reset_state
out=$(cs '_crowdsec_installed(){ return 0; }; _crowdsec_rescue_cli off; echo "rc=$?"')
grep -q "ERR No way back" <<< "$out" && [[ ! -f "$CFG/crowdsec-rescue.off" ]] && pass "rescue off with no way back: refused, nothing changed" || fail "off refused: ${out}"
out=$(cs '_crowdsec_installed(){ return 0; }; _crowdsec_rescue_cli off --console-access; echo "rc=$?"')
grep -q "OK Rescue off" <<< "$out" && [[ -f "$CFG/crowdsec-rescue.off" ]] && pass "rescue off --console-access" || fail "off console: ${out}"

echo ""
echo "--- #627: enable"
EN='_crowdsec_check_ram(){ :; }; _crowdsec_check_real_ip(){ :; }; _crowdsec_installed(){ return 0; }; _crowdsec_running(){ return 0; }
    _crowdsec_register_bouncer(){ :; }; _crowdsec_apply_allowlists(){ :; }; _crowdsec_write_cron(){ :; }; _crowdsec_fw_mode(){ echo nftables; }
    _crowdsec_rescue_start(){ echo "rescue-start" >> "$STUB_STATE/calls"; }; _crowdsec_rescue_print(){ :; }; _crowdsec_rescue_mail(){ echo "rescue-mail" >> "$STUB_STATE/calls"; }
    _crowdsec_rescue_curl(){ echo "curl -k https://x/y"; }'
reset_state
out=$(SESSION_IP=203.0.113.9 cs "${EN}; _crowdsec_enable --no-rescue; echo rc=\$?")
grep -q "ERR No way back" <<< "$out" && ! has rescue-start && [[ ! -f "$CFG/crowdsec-rescue.off" ]] && ! grep -q "rc=0" <<< "$out" \
    && pass "enable --no-rescue from an SSH session with no other way back: refused before anything is installed" || fail "enable refused: ${out}"
reset_state
out=$(SESSION_IP=203.0.113.9 cs "${EN}; _crowdsec_enable --no-rescue --allow=198.51.100.7")
! has rescue-start && [[ -f "$CFG/crowdsec-rescue.off" ]] && grep -q "INFO Rescue: off" <<< "$out" \
    && has "notify crowdsec_enable" && grep -q "Rescue: off, as asked — no port, no token" <<< "$(calls)" && ! grep -q "curl -k" <<< "$(calls)" \
    && pass "enable --no-rescue --allow=<the panel's address>: no listener, the enable mail carries no token" || fail "enable no-rescue: ${out} / $(calls)"
: > "$S/calls"
out=$(SESSION_IP=203.0.113.9 cs "${EN}; _crowdsec_enable")
! has rescue-start && [[ -f "$CFG/crowdsec-rescue.off" ]] && pass "a later enable without a flag leaves it off (the choice is kept)" || fail "remembered: ${out}"
out=$(SESSION_IP=203.0.113.9 cs "${EN}; _crowdsec_enable --rescue")
has rescue-start && [[ ! -f "$CFG/crowdsec-rescue.off" ]] && pass "enable --rescue turns it on again" || fail "enable --rescue: ${out}"
out=$(cs "${EN}; _crowdsec_enable --rescue --no-rescue; echo rc=\$?")
grep -q "ERR --rescue or --no-rescue, not both" <<< "$out" && pass "both flags: refused" || fail "both: ${out}"
reset_state
out=$(SESSION_IP=203.0.113.9 cs "${EN}; _crowdsec_enable")
has rescue-start && has rescue-mail && pass "the default is unchanged: the rescue listener, and its mail" || fail "default: ${out} / $(calls)"

echo ""
echo "--- #627: status, the panel"
reset_state
echo '{"off_since":"2026-12-11T09:00:00Z","console_access":true,"by":"x"}' > "$CFG/crowdsec-rescue.off"
touch "$S/unit.crowdsec" "$S/active.crowdsec"
out=$(cs '_crowdsec_status')
grep -q "Rescue           off (by the operator, since 2026-12-11) — no port, no token" <<< "$out" && grep -q "the provider's console (said with --console-access)" <<< "$out" \
    && pass "status: off, since when, and the way back" || fail "status off: ${out}"
echo '{"off_since":"2026-12-11T09:00:00Z","console_access":false,"by":"x"}' > "$CFG/crowdsec-rescue.off"
out=$(cs '_crowdsec_status'); grep -q "WARN No way back after a ban was found" <<< "$out" && pass "status warns when there is none" || fail "status warn: ${out}"
out=$(PATH="$B:$PATH" CIPI_CONFIG="$CFG" CIPI_LIB="$LIB" bash -c "${PRELUDE}
source '${LIB}/crowdsec.sh'; $(sed -n '/^_firewall_cs_json() {/,/^}/p' "${LIB}/firewall.sh"); _firewall_cs_json" 2>&1)
jq -e '.rescue == "off" and .rescue_port == null and .rescue_off == true and .rescue_console_access == false and .recovery == []' <<< "$out" >/dev/null \
    && pass "firewall status --json: rescue off, no port, the ways back (none)" || fail "firewall json: ${out}"
echo '{"enabled":true,"provider":"netbird"}' > "$CFG/zt-mesh.json"; touch "$S/active.netbird"; rm -f "$CFG/crowdsec-rescue.off"
out=$(PATH="$B:$PATH" CIPI_CONFIG="$CFG" CIPI_LIB="$LIB" bash -c "${PRELUDE}
source '${LIB}/crowdsec.sh'; $(sed -n '/^_firewall_cs_json() {/,/^}/p' "${LIB}/firewall.sh"); _firewall_cs_json" 2>&1)
jq -e '.rescue_off == false and .recovery[0].kind == "mesh" and (.recovery[0].detail | startswith("NetBird"))' <<< "$out" >/dev/null \
    && pass "…and a way back, before the rescue is ever turned off (the panel offers it)" || fail "firewall json paths: ${out}"
grep -q '/usr/local/bin/cipi crowdsec rescue off --console-access, \\' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi crowdsec rescue on, \\' "${LIB}/cipi-api-sudoers.sh" \
    && ! grep -q 'cipi crowdsec rescue \*\|crowdsec rescue token\|crowdsec rescue rotate' <<< "$(grep 'usr/local/bin/cipi crowdsec' "${LIB}/cipi-api-sudoers.sh")" \
    && pass "the panel may turn it on and off, never read or rotate the token" || fail "sudoers"
if command -v visudo >/dev/null 2>&1; then
    sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "${LIB}/cipi-api-sudoers.sh" | sed '1d;$d' > "${TMP}/sudoers"
    visudo -cf "${TMP}/sudoers" >/dev/null 2>&1 && pass "sudoers: visudo accepts it" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -3)"
fi
grep -q 'systemctl is-active --quiet cipi-crowdsec-rescue' "${LIB}/self-update.sh" && pass "self-update restarts the listener only where it runs: off stays off" || fail "self-update restarts it"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
