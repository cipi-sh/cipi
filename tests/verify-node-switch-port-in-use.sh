#!/bin/bash
# cipi-node-switch: before it starts a release on the idle slot, it looks for
# something already listening on that slot's port. A process on 0.0.0.0:<port>
# (SvelteKit's adapter-node, Python's http.server…) was not seen: the new
# release could not bind 127.0.0.1:<port>, the old process answered the health
# check in its place, and nginx was pointed at it.
# The switch itself runs only as root (skipped otherwise); with ss, python3
# and curl, real listeners are checked too.
# Run from repo root: bash tests/verify-node-switch-port-in-use.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi-node-switch: the idle port already in use ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${LIB}/cipi-node-switch.sh" && pass "cipi-node-switch.sh parses" || fail "parse"

echo "--- port_taken, on what ss prints"
mkdir -p "${TMP}/bin"
cat > "${TMP}/bin/ss" <<EOF
#!/bin/bash
cat "${TMP}/ss.out"
EOF
chmod +x "${TMP}/bin/ss"
fn=$(sed -n '/^port_taken() {$/,/^}$/p' "${LIB}/cipi-node-switch.sh")
[[ -n "$fn" ]] && pass "port_taken is defined" || fail "port_taken not found"
grep -q '^if port_taken "${PORTS\[$NEXT\]}"; then$' "${LIB}/cipi-node-switch.sh" && pass "the switch asks port_taken for the idle slot's port" || fail "not called"
taken() { PATH="${TMP}/bin:${PATH}" bash -c "set -uo pipefail; ${fn}
port_taken $1"; }
ss_out() { { echo 'State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess'; printf '%s\n' "$@"; } > "${TMP}/ss.out"; }
check() {   # <yes|no> <what> <ss line>…
    local want="$1" what="$2"; shift 2
    ss_out "$@"
    if taken 3101; then got=yes; else got=no; fi
    [[ "$got" == "$want" ]] && pass "${what}: $([[ $want == yes ]] && echo in use || echo free)" || fail "${what}: got ${got}, want ${want}"
}
check yes "127.0.0.1:3101"           'LISTEN 0      511        127.0.0.1:3101      0.0.0.0:*'
check yes "0.0.0.0:3101 (every IPv4 address)" 'LISTEN 0      511          0.0.0.0:3101      0.0.0.0:*'
check yes "*:3101 (both families)"   'LISTEN 0      511                *:3101            *:*'
check yes ":::3101 (an older ss)"    'LISTEN     0      128         :::3101                    :::*'
check no  "[::]:3101 (IPv6 only)"    'LISTEN 0      511             [::]:3101         [::]:*'
check no  "[::1]:3101"               'LISTEN 0      511            [::1]:3101         [::]:*'
check no  "another address"          'LISTEN 0      511       10.0.0.5:3101      0.0.0.0:*'
check no  "another port (31010)"     'LISTEN 0      511          0.0.0.0:31010     0.0.0.0:*'
check no  "another port (13101)"     'LISTEN 0      511        127.0.0.1:13101     0.0.0.0:*'
check no  "nothing listening"
check yes "among other listeners"    'LISTEN 0      4096   127.0.0.53%lo:53        0.0.0.0:*' 'LISTEN 0      511          0.0.0.0:80        0.0.0.0:*' 'LISTEN 0      511          0.0.0.0:3101      0.0.0.0:*' 'LISTEN 0      4096            [::]:22           [::]:*'
printf '#!/bin/bash\nexit 1\n' > "${TMP}/bin/ss"
taken 3101 && fail "ss failing: taken" || pass "ss failing: free, as before"

echo "--- real listeners"
if [[ "$(uname -s)" == Linux ]] && command -v ss >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    rtaken() { bash -c "set -uo pipefail; ${fn}
port_taken $1"; }
    port=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
    python3 -c "import socket,time;s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind(('0.0.0.0',${port}));s.listen();time.sleep(20)" &
    pid=$!
    for _ in $(seq 1 50); do grep -q ":${port} " <<< "$(ss -ltn)" && break; sleep 0.1; done
    rtaken "$port" && pass "a process on 0.0.0.0:${port}: in use" || fail "0.0.0.0:${port} not seen"
    python3 -c "import socket;s=socket.socket();s.bind(('127.0.0.1',${port}))" 2>/dev/null \
        && fail "127.0.0.1:${port} could be bound beside 0.0.0.0" || pass "…and 127.0.0.1:${port} cannot be bound beside it"
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
    for _ in $(seq 1 50); do grep -q ":${port} " <<< "$(ss -ltn)" || break; sleep 0.1; done
    rtaken "$port" && fail "${port} still taken after the process went" || pass "once it is gone: free"
else
    echo "  (not Linux, or no ss/python3: skipped)"
fi

echo "--- the switch, with something on the idle port"
if [[ "$(id -u)" -eq 0 ]]; then
    R="${TMP}/sw"; SB="$R/bin"; mkdir -p "$SB" "$R/state" "$R/sup" "$R/ngx" "$R/lock" "$R/log" "$R/node/24/bin" "$R/home/blog/releases/1" "$R/home/blog/releases/2" "$R/home/blog/logs"
    : > "$R/node/24/bin/node"; chmod +x "$R/node/24/bin/node"
    sed -e "s#/var/lib/cipi/node/#${R}/state/#g" -e "s#/home/#${R}/home/#g" -e "s#/var/log/cipi-apps#${R}/log#g" -e "s#/etc/supervisor/conf.d/#${R}/sup/#g" \
        -e "s#/etc/nginx/conf.d/#${R}/ngx/#g" -e "s#/run/lock/#${R}/lock/#g" -e "s#/opt/cipi/node/#${R}/node/#g" "${LIB}/cipi-node-switch.sh" > "$R/switch"
    cat > "$SB/supervisorctl" <<STUB
#!/bin/bash
echo "supervisorctl \$*" >> "$R/calls"
case "\$1" in status) shift; for p in "\$@"; do echo "\$p RUNNING pid 1, uptime 0:00:10"; done ;; esac
exit 0
STUB
    printf '#!/bin/bash\necho "nginx $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/nginx"
    printf '#!/bin/bash\necho "systemctl $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/systemctl"
    printf '#!/bin/bash\necho "curl" >> "%s/calls"; echo 200\n' "$R" > "$SB/curl"
    printf '#!/bin/bash\ncat "%s/ss.out" 2>/dev/null\n' "$R" > "$SB/ss"
    printf '#!/bin/bash\nexit 0\n' > "$SB/flock"; cp "$SB/flock" "$SB/sleep"
    chmod +x "$SB/"*
    sw() { env -u SUDO_USER PATH="${SB}:${PATH}" bash "$R/switch" "$@" 2>&1; }
    printf '{"app":"blog","mode":"ssr","version":"24","start":"bin/app","health":"/up","health_timeout":1,"drain":0,"ports":[3100,3101],"domain":"x.test","active":-1,"releases":["",""]}\n' > "$R/state/blog.json"
    sw blog "$R/home/blog/releases/1" >/dev/null
    [[ "$(jq -r .active "$R/state/blog.json")" == 0 ]] && pass "first release on blue (3100)" || fail "setup: active=$(jq -r .active "$R/state/blog.json")"
    rm -f "$R/calls"
    printf 'State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess\nLISTEN 0      511          0.0.0.0:3101      0.0.0.0:*\n' > "$R/ss.out"
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    [[ $rc -ne 0 && "$o" == *"port 3101 is already in use"* ]] && pass "0.0.0.0:3101 taken: the deploy stops before starting green" || fail "rc=${rc} ${o}"
    [[ "$(jq -r .active "$R/state/blog.json")" == 0 ]] && ! grep -q 'systemctl reload nginx' "$R/calls" 2>/dev/null \
        && pass "…blue keeps serving, nginx is not touched" || fail "moved: active=$(jq -r .active "$R/state/blog.json") $(tr '\n' ';' < "$R/calls")"
    rm -f "$R/calls" "$R/ss.out"
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    [[ $rc -eq 0 && "$(jq -r .active "$R/state/blog.json")" == 1 ]] && pass "once the port is free: green takes over" || fail "free: rc=${rc} ${o}"
else
    echo "  (not root: the switch itself is not run)"
fi

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
