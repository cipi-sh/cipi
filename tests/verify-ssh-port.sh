#!/bin/bash
# Cipi 6.0.0 — the port SSH answers on: cipi ssh port [<n>|confirm|revert], SSH_PORT= at install.
# Two steps: sshd answers the old port and the new one, the firewall opens the
# new one; confirmed from a session that came in through it, the old one is
# closed — sshd, firewall, fail2ban, the Cloudflare tunnel's SSH hostname.
# Not confirmed, it goes back by itself.
#
# sshd, systemctl, systemd-run, ufw, ss and fail2ban-client are stubs: sshd -T
# reads the Port lines of a folder of the test's the way sshd adds them up,
# ufw keeps its rules in a file, and a little server greets like SSH on the
# ports sshd "answers" (22 is 22022 there). sshport.sh and common.sh are real,
# and every command runs under set -euo pipefail, as the cipi binary runs it.
# Run from repo root: bash tests/verify-ssh-port.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
S="${TMP}/s"
cleanup() { [[ -f "$S/greeter.pid" ]] && kill "$(cat "$S/greeter.pid")" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== the port SSH answers on ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
for f in sshport.sh ssh.sh zt.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi/setup parse"

mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/ssh/sshd_config.d" "$S/f2b" "$S/cf"
printf '%s\n' "Include $S/ssh/sshd_config.d/*.conf" "PermitRootLogin no" > "$S/ssh/sshd_config"
# sshd: -t passes unless told not to; -T prints "port N" for every Port line, 22 when there is none.
printf '%s\n' '#!/bin/bash' "echo \"sshd \$*\" >> '$S/calls.log'" "[[ -f '$S/sshd-refuses' ]] && exit 255" \
    'if [[ "$1" == "-T" ]]; then' \
    "    p=\$(cat '$S/ssh/sshd_config.d'/*.conf '$S/ssh/sshd_config' 2>/dev/null | awk 'tolower(\$1) == \"port\" { print \$2 }')" \
    '    [[ -n "$p" ]] || p=22' '    for x in $p; do echo "port $x"; done' 'fi' 'exit 0' > "$S/bin/sshd"
# systemctl: a reload makes the greeter answer the ports sshd -T names (unless told not to).
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$S/calls.log'" 'case "$1 $2" in' \
    "    \"is-active --quiet\") [[ \"\$3\" == ssh.socket && -f '$S/socket-activated' ]] && exit 0; [[ \"\$3\" == fail2ban ]] && exit 0; exit 3 ;;" \
    "    \"reload ssh\"|\"restart ssh.socket\"|\"restart ssh\") [[ -f '$S/reload-fails' ]] && exit 1; [[ -f '$S/deaf' ]] || '$S/bin/sshd' -T | sed 's/^port 22\$/port 22022/' | awk '{ print \$2 }' > '$S/ports.new' && mv '$S/ports.new' '$S/ports' && '$S/bin/settled'; exit 0 ;;" \
    'esac' 'exit 0' > "$S/bin/systemctl"
printf '%s\n' '#!/bin/bash' "echo \"systemd-run \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/systemd-run"
printf '%s\n' '#!/bin/bash' "echo \"fail2ban-client \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/fail2ban-client"
printf '%s\n' '#!/bin/bash' "cat '$S/ss.out' 2>/dev/null" 'exit 0' > "$S/bin/ss"
# ufw: its rules are a file. status, allow, delete allow.
printf '%s\n' '#!/bin/bash' "R='$S/ufw.rules'; touch \"\$R\"; echo \"ufw \$*\" >> '$S/calls.log'" 'case "$1" in' \
    "    status) [[ -f '$S/ufw-inactive' ]] && { echo 'Status: inactive'; exit 0; }; echo 'Status: active'; echo; echo 'To                         Action      From'; echo '--                         ------      ----'; cat \"\$R\" ;;" \
    '    allow) grep -q "^$2 " "$R" || printf "%-26s %-11s %s\n" "$2" ALLOW Anywhere >> "$R" ;;' \
    '    delete) grep -v "^$3 " "$R" > "$R.new" || true; mv "$R.new" "$R" ;;' \
    'esac' 'exit 0' > "$S/bin/ufw"
chmod +x "$S/bin/sshd" "$S/bin/systemctl" "$S/bin/systemd-run" "$S/bin/fail2ban-client" "$S/bin/ss" "$S/bin/ufw"
# The greeter follows the file a moment later: a port just closed still answered,
# and a change made right after found an sshd that should have been deaf on it. A
# reload is over when the ports it answers ("open") are the ones asked for.
printf '%s\n' '#!/bin/bash' "for i in {1..200}; do [[ \"\$(sort -un '$S/ports')\" == \"\$(cat '$S/open' 2>/dev/null)\" ]] && exit 0; sleep 0.05; done" 'exit 0' > "$S/bin/settled"; chmod +x "$S/bin/settled"
# What greets like SSH on the ports in the file "ports" (it follows the file).
printf '%s\n' 'import socket, sys, time, threading' 'path = sys.argv[1]; open_ = {}' 'def serve(s):' '    while True:' '        try:' \
    '            c, _ = s.accept(); c.sendall(b"SSH-2.0-test\r\n"); c.close()' '        except OSError:' '            return' 'while True:' \
    '    try: want = {int(x) for x in open(path).read().split()}' '    except Exception: want = set()' '    for p in want - set(open_):' \
    '        s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)' \
    '        try: s.bind(("127.0.0.1", p)); s.listen(8); open_[p] = s; threading.Thread(target=serve, args=(s,), daemon=True).start()' '        except OSError: pass' \
    '    for p in set(open_) - want:' '        try: open_[p].shutdown(socket.SHUT_RDWR)' '        except OSError: pass' '        open_.pop(p).close()' '    open(path[:-5] + "open", "w").write("".join(f"{p}\n" for p in sorted(open_)))' '    time.sleep(0.1)' > "$S/greeter.py"
echo 22022 > "$S/ports"
python3 "$S/greeter.py" "$S/ports" & echo $! > "$S/greeter.pid"
"$S/bin/settled"
printf '%-26s %-11s %s\n' "22/tcp" ALLOW Anywhere "80/tcp" ALLOW Anywhere "443/tcp" ALLOW Anywhere > "$S/ufw.rules"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export SSHP_DROPIN='$S/ssh/sshd_config.d/00-cipi-port.conf' SSHP_MAIN='$S/ssh/sshd_config' SSHP_STATE='$S/cfg/ssh-port.json' SSHP_F2B='$S/f2b/cipi-ssh-port.conf' ZT_CF_CONF='$S/cf/config.yml'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "cipi_notify() { echo \"\$1\" >> '$S/notified'; }" \
    "source '${LIB}/sshport.sh'" \
    "# The test's sshd answers 22 on 22022: the same number everywhere else." \
    '_sshp_answers() { local p="$1" i; [[ "$p" == 22 ]] && p=22022; for i in 1 2 3 4 5 6 7 8; do [[ "$(timeout 3 bash -c '"'"'exec 3<>"/dev/tcp/127.0.0.1/$0" && head -c 4 <&3'"'"' "$p" 2>/dev/null || true)" == "SSH-" ]] && return 0; sleep 0.25; done; return 1; }' \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
sp() { bash -c "$H ssh_port_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
spj() { bash -c "$H ssh_port_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
spc() { SSH_CONNECTION="198.51.100.7 51000 203.0.113.5 $1" bash -c "$H ssh_port_command confirm" 2>&1 < /dev/null; }
dropin() { cat "$S/ssh/sshd_config.d/00-cipi-port.conf" 2>/dev/null; }
rules() { awk '{ print $1 }' "$S/ufw.rules" | paste -sd' ' -; }

echo "--- status"
j=$(spj --json); jq -e '.port == 22 and .ports == [22] and .default == true and .pending == null and .socket_activated == false and .firewall_open == true' <<< "$j" >/dev/null && pass "status --json: 22, the default, nothing waiting, open in the firewall" || fail "status: $j"
o=$(sp); [[ "$o" == *"Port"*"22 (the default)"* ]] && pass "status: a line" || fail "status text: $o"

echo "--- a change, in two steps"
for bad in 21 80 443 1023 65536 0; do o=$(sp "$bad"); [[ "$o" == *"22, or 1024 to 65535"* ]] || fail "port ${bad} taken: $o"; done
o=$(sp abc); [[ "$o" == *"Use: cipi ssh port"* ]] || fail "abc: $o"
pass "refused: below 1024 (but 22), above 65535, not a number"
echo '{"dbs":{"mode":"tcp","port":3307}}' > "$S/cfg/balancers.json"
o=$(sp 3307); [[ "$o" == *"Port 3307 is the balancer 'dbs''s"* ]] && pass "a balancer's port: refused" || fail "balancer port: $o"
echo 'LISTEN 0 128 0.0.0.0:8080 0.0.0.0:* users:(("node",pid=1,fd=3))' > "$S/ss.out"
o=$(sp 8080); [[ "$o" == *"Port 8080 is another program"* ]] && pass "a port something else holds: refused" || fail "taken: $o"
: > "$S/ss.out"
o=$(sp 22); [[ "$o" == *"already answers port 22"* ]] && pass "the port it already has: nothing to do" || fail "same: $o"
touch "$S/sshd-refuses"; o=$(sp 22422); rm -f "$S/sshd-refuses"; [[ "$o" == *"already invalid"* && ! -f "$S/ssh/sshd_config.d/00-cipi-port.conf" ]] && pass "sshd's configuration already broken: nothing touched" || fail "broken: $o"
: > "$S/calls.log"
o=$(sp 22422)
[[ "$o" == *"SSH answers port 22422 too — port 22 still works"* && "$o" == *"ssh -p 22422"* && "$o" == *"cipi ssh port confirm"* && "$o" == *"within 10 minutes"* ]] && pass "ssh port 22422: both answer, and what to do next is said" || fail "change: $o"
[[ "$(dropin | grep -c '^Port ')" == 2 ]] && grep -qx 'Port 22' <<< "$(dropin)" && grep -qx 'Port 22422' <<< "$(dropin)" && pass "sshd is given both ports, in a file of Cipi's" || fail "dropin: $(dropin)"
[[ "$(rules)" == "22/tcp 80/tcp 443/tcp 22422/tcp" ]] && pass "the firewall opens the new one, and keeps the old" || fail "ufw: $(rules)"
grep -qx 'port = 22,22422' "$S/f2b/cipi-ssh-port.conf" && pass "fail2ban watches both" || fail "f2b: $(cat "$S/f2b/cipi-ssh-port.conf" 2>&1)"
grep -q 'systemd-run --quiet --unit=cipi-ssh-port-revert --on-active=10m /usr/local/bin/cipi ssh port revert --auto' "$S/calls.log" && pass "a timer gives the change up by itself after 10 minutes" || fail "timer: $(grep systemd-run "$S/calls.log")"
j=$(spj --json); jq -e '.port == 22 and .ports == [22, 22422] and .pending.port == 22422 and .pending.previous == 22 and (.pending.until | test("^20"))' <<< "$j" >/dev/null && pass "status --json: still 22, the change waiting, until when" || fail "pending json: $j"
o=$(sp); [[ "$o" == *"to 22422, not confirmed yet"* ]] && pass "status says it waits" || fail "pending text: $o"
o=$(sp 22522); [[ "$o" == *"A change to port 22422 is waiting"* ]] && pass "another change while one waits: refused" || fail "double: $o"
o=$(spc 22); [[ "$o" == *"did not come in through port 22422 (it came through 22)"* && "$(dropin | grep -c '^Port ')" == 2 ]] && pass "confirm from a session on the old port: refused — that is not the proof" || fail "confirm old: $o"
o=$(sp confirm); [[ "$o" == *"did not come in through port 22422"* ]] && pass "confirm with no session at all (a console): refused without --force" || fail "confirm none: $o"
: > "$S/calls.log"
o=$(spc 22422)
[[ "$o" == *"SSH answers port 22422 — port 22 is closed"* ]] && [[ "$(dropin | grep '^Port ')" == "Port 22422" ]] && pass "confirm from a session on the new port: the new one alone" || fail "confirm: $o / $(dropin)"
[[ "$(rules)" == "80/tcp 443/tcp 22422/tcp" ]] && grep -qx 'port = 22422' "$S/f2b/cipi-ssh-port.conf" && grep -q 'systemctl stop cipi-ssh-port-revert.timer' "$S/calls.log" && pass "the old port leaves the firewall, fail2ban watches the new one, the timer is stopped" || fail "after confirm: $(rules)"
jq -e '.port == 22422 and .ports == [22422] and .default == false and .pending == null and (.changed_at | test("^20"))' <<< "$(spj --json)" >/dev/null && pass "status --json: 22422" || fail "after json: $(spj --json)"
grep -q 'SSH PORT: now 22422 (was 22)' "$S/actions.log" && grep -q 'SSH port changed' "$S/notified" && pass "logged, and a notification is sent" || fail "log/notify"

echo "--- given up, and what can go wrong"
sp 22522 >/dev/null; o=$(sp revert)
[[ "$o" == *"SSH answers port 22422 alone again"* && "$(dropin | grep '^Port ')" == "Port 22422" && "$(rules)" == "80/tcp 443/tcp 22422/tcp" ]] && grep -qx 'port = 22422' "$S/f2b/cipi-ssh-port.conf" && jq -e '.pending == null' <<< "$(spj --json)" >/dev/null \
    && pass "revert: the port of before alone, the new one out of the firewall" || fail "revert: $o"
o=$(sp revert); [[ "$o" == *"No change of the SSH port is waiting"* ]] && pass "revert with nothing waiting: said" || fail "revert none: $o"
sp 22522 >/dev/null; : > "$S/notified"; o=$(sp revert --auto)
[[ -z "$o" ]] && grep -q 'not confirmed' "$S/notified" && grep -q 'given up (not confirmed in time)' "$S/actions.log" && [[ "$(dropin | grep '^Port ')" == "Port 22422" ]] && pass "the timer's revert: silent, logged, notified" || fail "auto revert: $o"
touch "$S/deaf"; o=$(sp 22522); rm -f "$S/deaf"
[[ "$o" == *"SSH did not answer on port 22522 — nothing changed"* && "$(dropin | grep '^Port ')" == "Port 22422" && "$(rules)" == "80/tcp 443/tcp 22422/tcp" ]] && jq -e '.pending == null' <<< "$(spj --json)" >/dev/null \
    && pass "sshd does not answer the new port: everything as it was" || fail "deaf: $o / $(rules)"
touch "$S/reload-fails"; o=$(sp 22522); rm -f "$S/reload-fails"; [[ "$o" == *"nothing changed"* && "$(dropin | grep '^Port ')" == "Port 22422" ]] && pass "a reload that fails: as it was" || fail "reload fail: $o"
# A Port line in another file would keep the old port open after the confirmation.
printf '%s\n' "Port 22422" "X11Forwarding no" > "$S/ssh/sshd_config.d/50-cloud.conf"; rm -f "$S/ssh/sshd_config.d/00-cipi-port.conf"; echo '{}' > "$S/cfg/ssh-port.json"
sp 22622 >/dev/null; o=$(sp confirm --force)
[[ "$o" == *"SSH answers port 22622 — port 22422 is closed"* ]] && grep -qx '#cipi-ssh-port# Port 22422' "$S/ssh/sshd_config.d/50-cloud.conf" && grep -qx 'X11Forwarding no' "$S/ssh/sshd_config.d/50-cloud.conf" && jq -e '.ports == [22622]' <<< "$(spj --json)" >/dev/null \
    && pass "a Port line in another file is marked at the confirmation (confirm --force, from a console): sshd answers the new port alone" || fail "neutralize: $o / $(cat "$S/ssh/sshd_config.d/50-cloud.conf")"

echo "--- a lock, the socket, the tunnel, one step"
# SSH closed to the world by a lock: the new port is not opened either.
grep -v '^22622/tcp ' "$S/ufw.rules" > "$S/ufw.rules.new"; mv "$S/ufw.rules.new" "$S/ufw.rules"
o=$(sp 22722); [[ "$o" == *"port 22722 was not opened in it"* && "$(rules)" == "80/tcp 443/tcp" ]] && pass "with SSH closed in the firewall (a Zero Trust lock): the new port is not opened" || fail "locked: $o / $(rules)"
sp confirm --force >/dev/null; [[ "$(rules)" == "80/tcp 443/tcp" ]] && jq -e '.port == 22722 and .firewall_open == false' <<< "$(spj --json)" >/dev/null && pass "and stays closed after the confirmation" || fail "locked confirm: $(rules)"
printf '%-26s %-11s %s\n' "22722/tcp" ALLOW Anywhere >> "$S/ufw.rules"
touch "$S/socket-activated"; : > "$S/calls.log"; sp 22822 >/dev/null
grep -q 'systemctl daemon-reload' "$S/calls.log" && grep -q 'systemctl restart ssh.socket' "$S/calls.log" && ! grep -q 'systemctl reload ssh' "$S/calls.log" && jq -e '.socket_activated == true' <<< "$(spj --json)" >/dev/null \
    && pass "with systemd's socket (Ubuntu 24.04+): daemon-reload, then the socket restarted — not a reload of sshd" || fail "socket: $(grep systemctl "$S/calls.log" | head -5)"
rm -f "$S/socket-activated"
printf '%s\n' "ingress:" '  - hostname: "ssh.example.com"' "    service: ssh://127.0.0.1:22722" "  - service: http_status:404" > "$S/cf/config.yml"
sp confirm --force >/dev/null; grep -q 'service: ssh://127.0.0.1:22822' "$S/cf/config.yml" && pass "the Cloudflare tunnel's SSH hostname follows the port" || fail "tunnel: $(cat "$S/cf/config.yml")"
o=$(sp 22 --now); [[ "$o" == *"SSH answers port 22 — port 22822 is closed"* ]] && jq -e '.port == 22 and .default == true and .pending == null' <<< "$(spj --json)" >/dev/null && [[ "$(rules)" == *"22/tcp"* && "$(rules)" != *22822* ]] && [[ ! -f "$S/f2b/cipi-ssh-port.conf" ]] \
    && pass "--now: in one step, back to 22 — firewall, and fail2ban's own file is gone (22 is its default)" || fail "now: $o / $(rules) / $(spj --json)"
grep -q 'service: ssh://127.0.0.1:22$' "$S/cf/config.yml" && pass "and the tunnel follows" || fail "tunnel back"

echo "--- move: what the panel runs (the two-step change, and only that)"
for bad in '22622 --now' '22622 --minutes=5' '22622 23722' 'abc' ''; do
    # shellcheck disable=SC2086
    o=$(sp move $bad); [[ "$o" == *"Use: cipi ssh port move <port>"* ]] || fail "move ${bad}: taken: $o"
done; jq -e '.port == 22 and .pending == null' <<< "$(spj --json)" >/dev/null && pass "move with --now, --minutes, two ports, no port or not a number: refused, nothing changed" || fail "move refusals changed something"
o=$(sp move 99); [[ "$o" == *"A port for SSH is 22, or 1024 to 65535"* ]] && pass "move to a port under 1024: refused as any change is" || fail "move 99: $o"
o=$(sp move 22622); jq -e '.port == 22 and .ports == [22, 22622] and .pending.port == 22622' <<< "$(spj --json)" >/dev/null && pass "move 22622: the two-step change — both ports answer, waiting to be confirmed" || fail "move: $o / $(spj --json)"
sp revert >/dev/null; jq -e '.port == 22 and .ports == [22] and .pending == null' <<< "$(spj --json)" >/dev/null && pass "and revert gives it up" || fail "move revert: $(spj --json)"

echo "--- an active firewall that is slow to say all of its rules is still active"
# ufw | grep -q: grep left at the first line, ufw got SIGPIPE and pipefail made it "not active".
mkdir -p "$S/slow"; printf '%s\n' '#!/bin/bash' 'echo "Status: active"' 'sleep 0.2' 'echo "22/tcp ALLOW Anywhere"' 'echo "80/tcp ALLOW Anywhere"' > "$S/slow/ufw"; chmod +x "$S/slow/ufw"
PATH="$S/slow:$PATH" bash -c "set -euo pipefail; $(grep '^_sshp_ufw_active()' "${LIB}/sshport.sh"); _sshp_ufw_active" && pass "cipi ssh port opens the new port in it" || fail "slow ufw: not active"
! grep -hE 'ufw status[^|]*\| *grep -[a-zA-Z]*q' "${LIB}"/*.sh | grep -v '^ *#' && pass "nothing in lib/ asks ufw through a pipe to grep -q" || fail "ufw status | grep -q"

echo "--- everywhere else"
grep -q 'port)   source "${CIPI_LIB}/sshport.sh"; ssh_port_command' "${LIB}/ssh.sh" && pass "cipi ssh port is a command" || fail "dispatcher"
grep -q 'service: ssh://127.0.0.1:%s' "${LIB}/zt.sh" && grep -q '_zt_ssh_ports()' "${LIB}/zt.sh" && ! grep -q 'ufw allow 22/tcp\|ufw delete allow 22' "${LIB}/zt.sh" && pass "Zero Trust: the tunnel and the SSH lock use sshd's port, not 22" || fail "zt.sh"
for e in 'ssh port --json' 'ssh port move \*' 'ssh port confirm --force' 'ssh port revert'; do grep -q "/usr/local/bin/cipi ${e}, " "${LIB}/cipi-api-sudoers.sh" || fail "panel may not run: ${e}"; done
! grep -q 'cipi ssh port \*\|cipi ssh port [0-9\[]\|ssh port .*--now' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may start (move), confirm and give up a change — never in one step (--now), no wildcard but move's" || fail "sudoers too wide"
# sudo-rs (Ubuntu 25.10+) matches no wildcard in arguments but a bare '*' at the end: a [0-9] or a ? there is a line that never matches.
# The list first, then grep -q on it: grep -q at the end of a pipe stops reading
# at the first match, the writer before it gets SIGPIPE, and under pipefail the
# "!" could turn a wildcard it found into a pass.
whitelist=$(grep -E '^ +/usr/local/bin/cipi|NOPASSWD: /usr/local/bin/cipi' "${LIB}/cipi-api-sudoers.sh" | grep -E '/usr/local/bin/cipi' | sed -E 's/, \\$//; s/ \*$//')
! grep -qE '[][?*]' <<< "$whitelist" \
    && pass "the whole whitelist: no [ ], ? or * in an argument but a final bare * (sudo-rs)" || fail "sudoers: a wildcard sudo-rs never matches: $(grep -E '/usr/local/bin/cipi' "${LIB}/cipi-api-sudoers.sh" | sed -E 's/, \\$//; s/ \*$//' | grep -E '[][?*]' | head -3)"
grep -q '_help_cmd "cipi ssh port <n>"' "${ROOT}/cipi" && grep -q 'port) sub="move confirm revert' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q '^SSH_PORT="${SSH_PORT:-22}"' "${ROOT}/setup.sh" && grep -q 'ufw allow "${SSH_PORT:-22}/tcp"' "${ROOT}/setup.sh" && grep -q '00-cipi-port.conf' "${ROOT}/setup.sh" && grep -q 'cipi-ssh-port.conf' "${ROOT}/setup.sh" && grep -q 'echo " -p ${SSH_PORT}"' "${ROOT}/setup.sh" \
    && pass "the installer: SSH_PORT= (22 by default) — sshd, the firewall, fail2ban, and the login line it prints" || fail "setup.sh"
chunk=$(sed -n '/^SSH_PORT="\${SSH_PORT:-22}"/,/^fi$/p' "${ROOT}/setup.sh")
o=$(SSH_PORT=99 bash -c "$chunk" 2>&1; echo "rc=$?"); [[ "$o" == *"SSH_PORT is 22, or 1024 to 65535: 99"*"rc=1"* ]] && pass "SSH_PORT=99 at install: refused before anything is done" || fail "setup validation: $o"
o=$(SSH_PORT=2222 bash -c "$chunk"$'\n'"echo ok" 2>&1); [[ "$o" == ok ]] && pass "SSH_PORT=2222: taken" || fail "setup 2222: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
