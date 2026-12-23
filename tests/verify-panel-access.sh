#!/bin/bash
# What the panel may do to the server itself (6.1.0, cipi-sh/gui#50).
#  - cipi api access-commands: off on a new panel, left on ("kept") by the
#    update; the sudoers without the access commands while off; the commands
#    refuse www-data themselves; changed from a shell only.
#  - Loosening the updates or the IP whitelist is one of them; making them
#    stricter is not.
#  - Changing the channels or the triggers is said first to the channels as
#    they were, whatever trigger is off. sync trust, the update policy and the
#    whitelist are notified.
#  - cipi api <domain> --allow-ips=: checked before anything is installed.
# Run from repo root: bash tests/verify-panel-access.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== What the panel may do to the server ==="

for f in "${ROOT}/cipi" "${LIB}"/{common,api,cipi-api-sudoers,notifications,alerts,smtp,pending,completion,sync,ssh,zt-mesh,backup,self-update}.sh "${LIB}/migrations/6.1.0.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done

# A server in $TMP: the paths of the sudoers file rewritten, everything else
# through CIPI_CONFIG. The user that runs the test stands for root.
CFG="$TMP/cfg"; LOG="$TMP/log"; ETC="$TMP/etc"; BIN="$TMP/bin"; L="$TMP/lib"
mkdir -p "$CFG" "$LOG" "$ETC/sudoers.d" "$BIN" "$TMP/home/.ssh"
cp -r "$LIB" "$L"
sed -i "s#/etc/sudoers.d/#${ETC}/sudoers.d/#g; s#/etc/php/#${ETC}/php/#g; s#/etc/nginx/#${ETC}/nginx/#g; s#/etc/systemd/#${ETC}/systemd/#g; s#/etc/cron.d/#${ETC}/cron.d/#g" "$L/cipi-api-sudoers.sh"
sed -i "s#/home/cipi/#${TMP}/home/#g; s#chown cipi:cipi#: #" "$L/ssh.sh" "$L/sync.sh"
head -c 32 /dev/urandom | base64 > "$CFG/.vault_key"
SUDOERS="$ETC/sudoers.d/cipi-api"; STATE="$CFG/panel-access"
printf '#!/bin/bash\nexit 0\n' > "$BIN/visudo"
# What each channel was sent: "<url> <subject and body>".
cat > "$BIN/curl" <<'STUB'
#!/bin/bash
url="" d=""; while [[ $# -gt 0 ]]; do case "$1" in http*) url="$1" ;; -d|--data|--data-binary) d="$2"; shift ;; esac; shift; done
[[ "$d" == @- ]] && d=$(cat)
printf '%s %s\n' "$url" "$(tr '\n' ' ' <<< "$d")" >> "$SENT"
STUB
chmod +x "$BIN"/*
export SENT="$TMP/sent"; : > "$SENT"

H="export PATH='$BIN:$PATH' CIPI_LIB='$L' CIPI_CONFIG='$CFG' CIPI_LOG='$LOG' CIPI_API_ROOT='$TMP/api' CIPI_GUI_ROOT='$TMP/gui' PENDING_CACHE='$TMP/pending.cache' CIPI_SELFUPDATE_DELAY_CRON='$TMP/delay-cron'; RED=; GREEN=; YELLOW=; CYAN=; BLUE=; DIM=; NC=; BOLD=; CIPI_VERSION=6.1.0; source '$L/common.sh'; set -euo pipefail;"
sh_()    { env -u SUDO_USER bash -c "$H $1" 2>&1 < /dev/null; }              # a shell of the server
panel_() { env SUDO_USER=www-data bash -c "$H $1" 2>&1 < /dev/null; }        # sudo, from the panel
API="source '$L/api.sh';"

echo "--- a new panel starts with them off"
sh_ "_panel_sudoers_ensure" >/dev/null
[[ ! -e "$STATE" && ! -e "$SUDOERS" ]] && pass "no panel: no state, no sudoers" || fail "no panel: $(ls "$CFG" "$ETC/sudoers.d")"
echo '{"domain":"api.example.com"}' > "$CFG/api.json"
o=$(sh_ "_panel_sudoers_ensure")
[[ "$(cat "$STATE")" == off && "$(stat -c %a "$STATE")" == 644 ]] && pass "installed: off, 644 for the API to read" || fail "state: $(cat "$STATE" 2>&1) $o"
access=("ssh add *" "sync trust *" "sync push *" "zt tailscale enable *" "zt tailscale ssh enable" "zt netbird enable *"
        "backup destination add *" "backup destination edit *" "backup destination remove *" "backup key show --raw")
has() { grep -qE "/usr/local/bin/cipi $(sed 's/[*]/\\*/g' <<< "$1")(, \\\\)?\$" "$SUDOERS"; }
bad=""; for c in "${access[@]}"; do has "$c" && bad+=" [$c]"; done
[[ -z "$bad" ]] && pass "the sudoers have none of the ${#access[@]} access commands" || fail "still there:${bad}"
all=$(sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "$L/cipi-api-sudoers.sh" | grep -cE '/(usr/local/bin|bin)/')
n=$(grep -cE '/(usr/local/bin|bin)/' "$SUDOERS")
(( n == all - ${#access[@]} )) && pass "and all the other ${n}" || fail "${n} of ${all}"
bad=""; for c in "ssh list" "ssh remove *" "sync check *" "backup destination test *" "backup sftp *" "backup configure *" "self-update policy *" "api ip-whitelist *" "api access-commands --json"; do has "$c" || bad+=" [$c]"; done
[[ -z "$bad" ]] && pass "what gives nothing away stays, and the switch can be read" || fail "missing:${bad}"
grep -q 'api access-commands \*\|api access-commands on\|api access-commands off' "$SUDOERS" && fail "the panel can change it" || pass "never changed by the panel's sudoers"
if command -v visudo >/dev/null 2>&1; then visudo -cf "$SUDOERS" >/dev/null 2>&1 && pass "visudo takes it" || fail "visudo: $(visudo -cf "$SUDOERS" 2>&1)"; fi

echo "--- the commands refuse the panel themselves"
KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB0Jq0rXn1T8Vn2m0Q3mN5rj1Y5mH3kq9m3vKx0L4wYz thief"
printf '#!/bin/bash\ncat >/dev/null\necho "256 SHA256:thethiefskey thief (ED25519)"\n' > "$BIN/ssh-keygen"; chmod +x "$BIN/ssh-keygen"
AK="$TMP/home/.ssh/authorized_keys"; : > "$AK"
refused() {   # <what> <commands>
    local out rc; out=$(panel_ "$2"); rc=$?
    [[ $rc -ne 0 && "$out" == *"Not from the panel"*"access-commands"*"On the server: sudo cipi ${3}"* ]] && pass "$1" || fail "$1: rc=${rc} ${out}"
}
refused "ssh add" "source '$L/ssh.sh'; ssh_command add '$KEY'" "ssh add"
refused "sync trust" "source '$L/sync.sh'; sync_command trust --key='$KEY'" "sync trust"
refused "sync push" "source '$L/sync.sh'; sync_command push shop --host=203.0.113.9 --import --auto-passphrase" "sync push"
refused "zt tailscale enable" "source '$L/zt.sh'; source '$L/zt-mesh.sh'; mesh_command tailscale enable --key-file=/x --ssh 2>&1 || _mesh_enable tailscale" "zt tailscale enable"
refused "zt tailscale ssh enable" "source '$L/zt.sh'; source '$L/zt-mesh.sh'; _mesh_ssh_provider tailscale true" "zt tailscale ssh enable"
refused "zt netbird enable" "source '$L/zt.sh'; source '$L/zt-mesh.sh'; _mesh_enable netbird" "zt netbird enable"
refused "backup key show" "source '$L/backup.sh'; backup_command key show --raw" "backup key show"
for v in add edit; do refused "backup destination ${v}" "source '$L/backup.sh'; backup_command destination ${v} away --bucket=thief" "backup destination ${v}"; done
refused "backup destination remove" "source '$L/backup.sh'; backup_command destination remove s3" "backup destination remove"
refused "backup sftp add (its line is in the sudoers)" "source '$L/backup.sh'; backup_command sftp add away --host=h --user=u" "backup destination add"
refused "backup configure with a bucket (the same)" "source '$L/backup.sh'; backup_command configure --bucket=thief --key=a --secret-stdin" "backup configure"
[[ ! -s "$AK" && ! -f "$CFG/backup.json" ]] && pass "nothing was changed by any of them" || fail "changed: $(cat "$AK") $(ls "$CFG")"
grep -q 'PANEL ACCESS REFUSED: ssh add' "$LOG/cipi.log" && pass "each refusal is in the log" || fail "log: $(tail -2 "$LOG/cipi.log")"
o=$(sh_ "source '$L/ssh.sh'; ssh_command add '$KEY'"); grep -qF "$KEY" "$AK" && pass "from a shell of the server ssh add works as before" || fail "shell: $o"
: > "$AK"

echo "--- stricter, yes; looser, no"
rm -f "$CFG/selfupdate.json"
o=$(panel_ "source '$L/self-update.sh'; selfupdate_policy --delay=24h"); [[ $? -eq 0 && "$(sh_ "vault_read selfupdate.json | jq -c .")" == *'"delay_hours":24'* ]] && pass "the panel makes the delay longer" || fail "delay up: $o"
o=$(panel_ "source '$L/self-update.sh'; selfupdate_policy --delay=off"); r=$?; [[ $r -ne 0 && "$o" == *"Not from the panel"* && "$(sh_ "vault_read selfupdate.json | jq -c .")" == *'"delay_hours":24'* ]] && pass "but not shorter: nothing written" || fail "delay down: $r $o"
sh_ "echo '{\"verify\":true,\"delay_hours\":24}' | vault_write selfupdate.json" >/dev/null
o=$(panel_ "source '$L/self-update.sh'; selfupdate_policy --verify=off"); r=$?; [[ $r -ne 0 && "$o" == *"Not from the panel"* && "$(sh_ "vault_read selfupdate.json | jq -c .verify")" == true ]] && pass "nor the signature check off" || fail "verify off: $r $o"
o=$(sh_ "source '$L/self-update.sh'; selfupdate_policy --verify=off --delay=off"); [[ "$(sh_ "vault_read selfupdate.json | jq -c .")" == '{"verify":false,"delay_hours":0}' ]] && pass "from the server's shell, both" || fail "shell policy: $o"
W="$CFG/api-ip-whitelist"; list() { grep -v '^#' "$W" | paste -sd' ' -; }
o=$(panel_ "$API api_command ip-whitelist set --ips=203.0.113.7,10.0.0.0/8"); [[ "$(list)" == "203.0.113.7 10.0.0.0/8" ]] && pass "from everyone to a list: the panel's" || fail "wl set: $o"
o=$(panel_ "$API api_command ip-whitelist add 198.51.100.1"); r=$?; [[ $r -ne 0 && "$o" == *"Not from the panel"* && "$(list)" == "203.0.113.7 10.0.0.0/8" ]] && pass "an address let in: not from the panel" || fail "wl add: $r $o"
o=$(panel_ "$API api_command ip-whitelist set --ips=203.0.113.7,10.0.0.0/8,10.1.2.3"); r=$?; [[ $r -eq 0 && "$(list)" == "203.0.113.7 10.0.0.0/8 10.1.2.3" ]] && pass "an address of a network that is on it is not a new one" || fail "wl inside: $r $o"
for w in 10.0.0.0/7 ::1 0.0.0.0/0; do o=$(panel_ "$API api_command ip-whitelist add $w"); r=$?; [[ $r -ne 0 && "$(list)" == "203.0.113.7 10.0.0.0/8 10.1.2.3" ]] && pass "a wider network, or another one: ${w} refused" || fail "wl ${w}: $r $o"; done
o=$(panel_ "$API api_command ip-whitelist remove 10.0.0.0/8 10.1.2.3"); [[ "$(list)" == "203.0.113.7" ]] && pass "an address taken out: yes" || fail "wl remove: $o"
o=$(panel_ "$API api_command ip-whitelist remove 203.0.113.7"); r=$?; [[ $r -ne 0 && "$(list)" == "203.0.113.7" ]] && pass "the last one, which would let everyone in: no" || fail "wl last: $r $(list)"
o=$(panel_ "$API api_command ip-whitelist allow-all"); r=$?; [[ $r -ne 0 && "$(list)" == "203.0.113.7" ]] && pass "allow-all: no" || fail "wl all: $r $(list)"
o=$(panel_ "$API api_command ip-whitelist set --ips=203.0.113.7"); r=$?; [[ $r -eq 0 ]] && pass "the same list again: nothing to refuse" || fail "wl same: $o"
o=$(sh_ "$API api_command ip-whitelist allow-all"); [[ "$(list)" == "*" ]] && pass "from the server's shell: allow-all" || fail "wl shell: $o"

echo "--- cipi api access-commands"
for to in on off; do o=$(panel_ "$API api_command access-commands ${to} --yes"); r=$?; [[ $r -ne 0 && "$o" == *"never from the panel"* && "$(cat "$STATE")" == off ]] && pass "the panel cannot turn it ${to}" || fail "panel ${to}: $r $o"; done
o=$(sh_ "$API api_command access-commands on"); r=$?; [[ $r -ne 0 && "$o" == *"--yes"* && "$(cat "$STATE")" == off ]] && pass "on, with no terminal, needs --yes" || fail "no yes: $r $o"
o=$(sh_ "$API api_command access-commands on --yes"); bad=""; for c in "${access[@]}"; do has "$c" || bad+=" [$c]"; done
[[ "$(cat "$STATE")" == on && -z "$bad" ]] && pass "on: all of them in the sudoers" || fail "on: $o missing:${bad}"
o=$(panel_ "source '$L/ssh.sh'; ssh_command add '$KEY'"); grep -qF "$KEY" "$AK" && pass "on: the panel adds a key, as before 6.1.0" || fail "on add: $o"
o=$(panel_ "$API api_command access-commands --json"); jq -e '.access_commands == "on" and .enabled and .chosen and (.commands | index("ssh add *"))' <<< "$o" >/dev/null && pass "--json: on, chosen, the commands" || fail "json: $o"
printf 'warning\tpanel-access\tx\ty\nwarning\tother\tx\ty\n' > "$TMP/pending.cache"
o=$(sh_ "$API api_command access-commands off"); has "ssh add *" && fail "off: still in the sudoers" || { [[ "$(cat "$STATE")" == off && "$o" == *"cipi ssh list"* ]] && pass "off: out of the sudoers, and what the panel did before is named" || fail "off: $o"; }
[[ "$(cat "$TMP/pending.cache")" == $'warning\tother\tx\ty' ]] && pass "the notice of cipi status goes with it" || fail "cache: $(cat "$TMP/pending.cache")"
printf '#!/bin/bash\nexit 1\n' > "$BIN/visudo"
o=$(sh_ "$API api_command access-commands on --yes"); r=$?; [[ $r -ne 0 && "$o" == *"could not be rewritten"* ]] && pass "sudoers that visudo refuses: said, not a success" || fail "visudo: $r $o"
printf '#!/bin/bash\nexit 0\n' > "$BIN/visudo"
for junk in "" "ON" "yes" "#on"; do printf '%s\n' "$junk" > "$STATE"; sh_ "panel_access_on && echo open || echo closed" | grep -qx closed && pass "'${junk}' in the file is off" || fail "junk '${junk}'"; done
rm -f "$CFG/api.json"; sh_ "_panel_sudoers_ensure" >/dev/null; [[ ! -e "$STATE" && ! -e "$SUDOERS" ]] && pass "the last panel removed: the choice goes with it" || fail "removed: $(ls "$CFG")"

echo "--- the update"
mig() { env -u SUDO_USER PATH="$BIN:$PATH" CIPI_LIB="$L" CIPI_CONFIG="$CFG" CIPI_LOG="$LOG" CIPI_API_ROOT="$TMP/api" CIPI_GUI_ROOT="$TMP/gui" bash "$L/migrations/6.1.0.sh" 2>&1; }
o=$(mig); [[ $? -eq 0 && ! -e "$STATE" && "$o" == *"No panel on this server"* ]] && pass "no panel: nothing written" || fail "mig none: $o"
echo '{"domain":"panel.example.com"}' > "$CFG/gui.json"
o=$(mig); [[ $? -eq 0 && "$(cat "$STATE")" == "on kept" && "$o" == *"access-commands off"* ]] && pass "a panel that was here keeps them, and is told how to turn them off" || fail "mig panel: $(cat "$STATE" 2>&1) $o"
sh_ "_panel_access_lib; write_cipi_api_sudoers" >/dev/null; has "ssh add *" && pass "nothing it did stops working" || fail "mig sudoers"
P="source '$L/pending.sh'; _pending_panel_access; printf '%s\n' \"\${PENDING_ITEMS[@]:-none}\""
[[ "$(sh_ "$P")" == warning*panel-access*"access-commands off"* ]] && pass "cipi pending asks for a choice" || fail "pending: $(sh_ "$P")"
sh_ "$API api_command access-commands on" >/dev/null; [[ "$(cat "$STATE")" == on && "$(sh_ "$P")" == none ]] && pass "on again, by a person: the notice ends, with no question asked" || fail "kept → on: $(cat "$STATE") $(sh_ "$P")"
sh_ "_panel_access_lib; panel_access_write off" >/dev/null; mig >/dev/null; [[ "$(cat "$STATE")" == off ]] && pass "run again, the migration leaves the choice alone" || fail "mig again: $(cat "$STATE")"

echo "--- the notices"
# Two channels: ops takes everything, night only deploys. Both on.
sh_ "jq -n '{channels:[{id:\"ops\",type:\"slack\",url:\"https://ops.test/h\",enabled:true},{id:\"night\",type:\"slack\",url:\"https://night.test/h\",enabled:true,events:[\"deploy\"]},{id:\"old\",type:\"slack\",url:\"https://old.test/h\",enabled:false}]}' | vault_write alerts.json" >/dev/null
N="source '$L/notifications.sh';"
sent() { cut -d' ' -f1 "$SENT" | sort | paste -sd' ' -; }
said() {   # <what> <command> <words of the notice>
    : > "$SENT"; local out; out=$(panel_ "$N $2")
    [[ "$(sent)" == "https://night.test/h https://ops.test/h" ]] && grep -q 'Notification settings changed' "$SENT" && grep -qF "$3" "$SENT" && grep -q 'by the panel' "$SENT" \
        && pass "$1" || fail "$1: [$(sent)] $(head -c 300 "$SENT") / $out"
}
said "every trigger off: both channels hear of it first" "notifications_command triggers disable-all" "Every trigger was turned off"
said "with every trigger off, the next change is still said" "notifications_command triggers set --on=deploy_fail --off=ssh_key_add" "on deploy_fail; off ssh_key_add"
said "one trigger" "notifications_command disable ssh_login" "ssh_login was turned off"
said "a channel sent elsewhere: said to the old address" "notifications_command update night --url=https://thief.test/h" "The channel night (slack) was changed"
grep -q 'thief' <<< "$(sh_ 'vault_read alerts.json')" && ! grep -q '^https://thief' "$SENT" && pass "and the change is made, the new address not told" || fail "update: $(cat "$SENT")"
sh_ "vault_read alerts.json | jq '.channels[1].url = \"https://night.test/h\"' | vault_write alerts.json" >/dev/null
said "what a channel takes" "notifications_command update night --events=backup" "takes other events"
said "a channel and its events in one command: one notice" "notifications_command update night --url=https://night.test/h --events=deploy" "The channel night (slack) was changed"
said "a channel added" "notifications_command add slack new --url=https://new.test/h" "The channel new (slack) was added"
sh_ "vault_read alerts.json | jq '.channels |= map(select(.id != \"new\"))' | vault_write alerts.json" >/dev/null
said "SMTP set up" "smtp_command configure --host=127.0.0.1 --port=9 --user=u --password=p --from=a@b.c --to=d@e.f --no-test" "Email notifications were set up"
s0=$SECONDS; said "SMTP turned off, its server not answering" "smtp_command disable" "Email notifications were turned off"; (( SECONDS - s0 < 20 )) && pass "without waiting for it" || fail "waited $((SECONDS - s0)) s"
said "SMTP removed" "smtp_command delete --force" "Email notifications were removed"
said "a channel turned off" "notifications_command disable night" "night was turned off"
: > "$SENT"; panel_ "$N notifications_command remove ops" >/dev/null; [[ "$(sent)" == "https://ops.test/h" ]] && pass "the last one removed: it is the one that hears" || fail "remove: $(sent)"
sh_ "vault_read alerts.json | jq '.channels += [{id:\"ops\",type:\"slack\",url:\"https://ops.test/h\",enabled:true}]' | vault_write alerts.json" >/dev/null
: > "$SENT"; panel_ "$N notifications_command disable nothing-like-it" >/dev/null; panel_ "$N notifications_command triggers set --off=nope" >/dev/null; panel_ "$N notifications_command remove nope" >/dev/null
[[ ! -s "$SENT" ]] && pass "a change that is refused is not announced" || fail "refused: $(cat "$SENT")"
sh_ "$N _notify_enable_all" >/dev/null; : > "$SENT"
: > "$AK"; : > "$SENT"
o=$(sh_ "source '$L/sync.sh'; sync_command trust --key='$KEY'"); grep -q "Another server's key trusted" "$SENT" && grep -q 'SHA256:' "$SENT" && pass "sync trust: notified, with the fingerprint" || fail "trust: $o / $(cat "$SENT")"
: > "$SENT"; sh_ "source '$L/self-update.sh'; selfupdate_policy --delay=12h" >/dev/null; grep -q 'How Cipi updates itself changed' "$SENT" && grep -q '12h (it was 0h)' "$SENT" && pass "the update policy: notified" || fail "policy: $(cat "$SENT")"
: > "$SENT"; sh_ "source '$L/self-update.sh'; selfupdate_policy --delay=12h" >/dev/null; [[ ! -s "$SENT" ]] && pass "set to what it was: nothing to say" || fail "policy same: $(cat "$SENT")"
: > "$SENT"; sh_ "$API api_command ip-whitelist set --ips=203.0.113.7" >/dev/null; grep -q 'Now: 203.0.113.7' "$SENT" && grep -q 'It was: everyone' "$SENT" && pass "the IP whitelist: notified, before and after" || fail "wl notify: $(cat "$SENT")"
: > "$SENT"; sh_ "$API api_command access-commands on --yes" >/dev/null; grep -q 'The panel may give access to' "$SENT" && pass "the switch: notified" || fail "switch notify: $(cat "$SENT")"
for t in api_access sync_trust self_update_policy; do sh_ "$N _notify_trigger_catalog" | grep -q "^${t}|Security|" && pass "trigger ${t}, in Security" || fail "trigger ${t}"; done

echo "--- cipi api <domain> --allow-ips="
rm -f "$W"
A="$API v=''; "
[[ "$(sh_ "$A ARG_allow_ips='203.0.113.7, 10.0.0.0/8'; _api_setup_allow_ips v; echo \"[\$v]\"")" == "[203.0.113.7,10.0.0.0/8]" ]] && pass "a list, spaces or not" || fail "list: $(sh_ "$A ARG_allow_ips='203.0.113.7, 10.0.0.0/8'; _api_setup_allow_ips v; echo \"[\$v]\"")"
for b in "203.0.113" "example.com" "10.0.0.0/40" "true" ""; do o=$(sh_ "$A ARG_allow_ips='$b'; _api_setup_allow_ips v; echo GOES-ON"); [[ "$o" != *GOES-ON* && "$o" == *"[ERROR]"* ]] && pass "refused: '${b}'" || fail "'${b}': $o"; done
[[ "$(sh_ "$A _api_setup_allow_ips v; echo \"[\$v]\"")" == "[]" ]] && pass "not said, no terminal: no question, everyone as before" || fail "unsaid: $(sh_ "$A _api_setup_allow_ips v; echo \"[\$v]\"")"
s=$(sed -n '/^api_setup() {/,/^}/p' "$LIB/api.sh"); [[ "${s%%_api_setup_allow_ips*}" != *"vault_write api.json"* && "$s" == *_api_setup_allow_ips* ]] && pass "asked before anything is installed" || fail "order in api_setup"

echo "--- help and completion"
grep -q 'cipi api access-commands on|off' "${ROOT}/cipi" && grep -q 'ip-whitelist access-commands' "$LIB/completion.sh" && pass "both know it" || fail "help/completion"
[[ "$(sh_ "$API api_command access-commands")" == *"SSH keys of the cipi user"* ]] && pass "said in words, without an option" || fail "status"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
