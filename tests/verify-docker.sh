#!/bin/bash
# Cipi 6.0.0 — auxiliary services in Docker (cipi docker): presets and any
# image, published on 127.0.0.1 only, with limits.
# Docker is a stand-in that writes down what it is asked and keeps each
# container's state in a file; docker.sh and common.sh are real, and so are
# the compose files — when a real `docker compose` is here, it reads them too
# (docker compose config), without a daemon.
# Run from repo root: bash tests/verify-docker.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Docker services: cipi docker ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in docker.sh app.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
REAL_DOCKER=$(command -v docker 2>/dev/null || true)

S="${TMP}/s"; mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/etc" "$S/data" "$S/state"
echo '{"shop":{"domain":"shop.test"}}' > "$S/cfg/apps.json"
printf '%s\n' '#!/bin/bash' "st='$S/state'; echo \"docker \$*\" >> '$S/calls.log'" \
    'case "$1 ${2:-}" in' \
    '  "--version ") echo "Docker version 27.5.1, build stub"; exit 0 ;;' \
    '  "compose version") [[ -f "$st/no-docker" ]] && exit 1; echo "Docker Compose version v2.33"; exit 0 ;;' \
    '  "inspect -f") n="${4#cipi-}"; [[ -f "$st/$n" ]] && cat "$st/$n" || exit 1; exit 0 ;;' \
    '  "rm -f") rm -f "$st/${3#cipi-}"; exit 0 ;;' \
    'esac' \
    'if [[ "$1" == compose ]]; then' \
    '  dir=""; args=("$@"); for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == --project-directory ]] && dir="${args[i+1]}"; done; n=$(basename "$dir")' \
    '  case " $* " in' \
    '    *" up "*) [[ -f "$st/up-fails" ]] && { echo "Error response from daemon: pull access denied" >&2; exit 1; }; echo running > "$st/$n" ;;' \
    '    *" down "*) rm -f "$st/$n" ;;' \
    '    *" stop "*) echo exited > "$st/$n" ;;' \
    '    *" restart "*) echo running > "$st/$n" ;;' \
    '    *" logs "*) echo "app-1  | ready to accept connections" ;;' \
    '    *" pull "*) [[ -f "$st/pull-fails" ]] && exit 1 ;;' \
    '  esac; exit 0' \
    'fi' 'exit 0' > "$S/bin/docker"; chmod +x "$S/bin/docker"
printf '%s\n' '#!/bin/bash' 'exit 0' > "$S/bin/ss"; chmod +x "$S/bin/ss"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" DOCKER_ETC='$S/etc' DOCKER_DATA='$S/data' DOCKER_DAEMON_JSON='$S/daemon.json'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { echo \"\${3:-}|\$1\" >> '$S/notify.log'; }" \
    "source '${LIB}/docker.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
dk() { bash -c "$H docker_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
dkj() { bash -c "$H docker_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }

echo "--- presets, and what is refused"
j=$(dkj presets --json); jq -e '(map(.name) == ["mailpit", "gotenberg", "rabbitmq", "mongodb"]) and (.[0] | .image == "axllent/mailpit:latest" and .ports == [8025, 1025] and .volume == "/data") and (.[1] | .image == "gotenberg/gotenberg:8" and .volume == null)' <<< "$j" >/dev/null && [[ "$(dk presets)" == *"mailpit"*"Mail catcher"*"gotenberg/gotenberg:8"* ]] \
    && pass "presets: a mail catcher, a PDF engine, a message broker, a document database" || fail "presets: $j"
jq -e '.installed and .services == []' <<< "$(dkj --json)" >/dev/null && [[ "$(dk)" == *"No service yet"* ]] && pass "status: Docker is here, no service yet" || fail "status: $(dkj --json)"
for bad in 'add' 'add Mail --preset=mailpit' 'add ab --preset=mailpit' 'add mail --preset=nope' 'add mail' 'add mail --image=vendor/name:1' 'add mail --image=ven..dor/x:1 --port=80' 'add mail --image=x:1 --port=http' \
           'add mail --preset=mailpit --image=evil/x:1 --port=80' 'add mail --preset=mailpit --memory=lots' 'add mail --preset=mailpit --cpus=0' 'add mail --preset=mailpit --app=nope' 'add mail --image=x:1 --port=80 --volume=../etc' 'add mail --preset=mailpit --env=NOEQUALS' 'add mail --preset=mailpit --env=9BAD=x'; do
    # shellcheck disable=SC2086
    o=$(dk $bad); [[ "$o" == *"[ERROR]"* && ! -d "$S/etc/mail" ]] || fail "taken: docker ${bad}: $o"
done
jq -e '(.services // {}) == {}' "$S/cfg/docker.json" 2>/dev/null >/dev/null || [[ ! -f "$S/cfg/docker.json" ]] && pass "a name, a preset, an image, a port, a limit, a folder, a variable or an app that is none: refused, nothing made — and a preset does not take another image" || fail "bad add left state"

echo "--- add, from a preset"
o=$(dk add mail --preset=mailpit --app=shop --env=TZ=Europe/Rome)
[[ "$o" == *"'mail' is running: 127.0.0.1:20100 (its 8025), 127.0.0.1:20101 (its 1025) — reachable from this server only"*"a tag that moves"*"For the app's .env (cipi app env shop):"*"MAIL_HOST=127.0.0.1"*"MAIL_PORT=20101"* ]] \
    && pass "add --preset=mailpit: started, a port of this server for each of its own, and the lines for the app's .env" || fail "add: $o"
Y="$S/etc/mail/compose.yml"
grep -qx '    image: "axllent/mailpit:latest"' "$Y" && grep -qx '      - "127.0.0.1:20100:8025"' "$Y" && grep -qx '      - "127.0.0.1:20101:1025"' "$Y" && ! grep -E '^\s+- "[0-9]+:[0-9]+"' "$Y" && ! grep -q '0\.0\.0\.0' "$Y" \
    && pass "its compose file publishes on 127.0.0.1, and on nothing else" || fail "ports: $(cat "$Y")"
grep -qx '    mem_limit: 512m' "$Y" && grep -qx '    cpus: 1' "$Y" && grep -qx '    pids_limit: 512' "$Y" && grep -q 'no-new-privileges:true' "$Y" && grep -qx '    restart: unless-stopped' "$Y" && grep -q 'max-size: "10m"' "$Y" \
    && ! grep -qiE 'privileged: *true|network_mode|docker\.sock|cap_add' "$Y" && pass "limits of memory, CPU and processes, no-new-privileges, logs capped — never privileged, the host's network or Docker's socket" || fail "limits: $(cat "$Y")"
grep -qx "      - \"$S/data/mail/data:/data\"" "$Y" && [[ -d "$S/data/mail/data" ]] && [[ "$(grep -c -- '- "/' "$Y")" == 1 ]] && pass "one folder of the host: its own data" || fail "volume"
[[ "$(stat -c %a "$S/etc/mail/.env")" == 600 && "$(stat -c %a "$S/etc/mail")" == 700 ]] && grep -qx 'MP_DATABASE=/data/mailpit.db' "$S/etc/mail/.env" && grep -qx 'TZ=Europe/Rome' "$S/etc/mail/.env" && pass "its environment — the preset's and what was given — in a file root alone reads" || fail "env file"
grep -q "docker compose --project-directory $S/etc/mail -f $S/etc/mail/compose.yml up -d --pull missing" "$S/calls.log" && grep -q '^docker_service|Cipi service added: mail' "$S/notify.log" && grep -q 'DOCKER: service mail added (axllent/mailpit:latest, 127.0.0.1:20100,20101, for shop)' "$S/actions.log" && pass "started with docker compose; logged and notified" || fail "side effects"
if [[ -n "$REAL_DOCKER" ]] && "$REAL_DOCKER" compose version >/dev/null 2>&1; then
    "$REAL_DOCKER" compose --project-directory "$S/etc/mail" -f "$Y" config >"$S/config.out" 2>&1 && grep -q 'host_ip: 127.0.0.1' "$S/config.out" && pass "a real docker compose reads the file (docker compose config): host_ip 127.0.0.1" || fail "compose config: $(head -5 "$S/config.out")"
else
    echo "  (no docker compose here: the compose file is not read by it)"
fi
o=$(dk add broker --preset=rabbitmq --tag=4-management --memory=1g --cpus=0.5)
P=$(grep '^RABBITMQ_DEFAULT_PASS=' "$S/etc/broker/.env" | cut -d= -f2)
[[ "$o" == *"127.0.0.1:20102 (its 5672), 127.0.0.1:20103 (its 15672)"*"RABBITMQ_PASSWORD=${P}"* && ${#P} -ge 24 && "$o" != *"a tag that moves"* ]] && grep -qx '    image: "rabbitmq:4-management"' "$S/etc/broker/compose.yml" && grep -qx '    mem_limit: 1g' "$S/etc/broker/compose.yml" && grep -qx '    cpus: 0.5' "$S/etc/broker/compose.yml" \
    && pass "another one: the next free ports, --tag, its limits — and a password made here, shown once for the app's .env" || fail "rabbitmq: $o"
! grep -q "$P" "$S/actions.log" "$S/notify.log" "$S/cfg/docker.json" && pass "that password is in its environment file and nowhere else: not in the log, the notification or Cipi's records" || fail "secret leaked"

echo "--- any image, show, list"
o=$(dk add pdf --image=gotenberg/gotenberg:8 --port=3000 --command='gotenberg --api-timeout=60s'); grep -qx '    command: "gotenberg --api-timeout=60s"' "$S/etc/pdf/compose.yml" && ! grep -q 'volumes:' "$S/etc/pdf/compose.yml" && [[ "$o" == *"127.0.0.1:20104 (its 3000)"* ]] \
    && pass "add --image= --port= --command=: any image, the same rules; without --volume nothing of the host" || fail "image: $o"
o=$(dk add pdf --preset=gotenberg); [[ "$o" == *"There is a service 'pdf' already"* ]] && pass "a name that is taken: refused" || fail "dup: $o"
j=$(dkj show broker --json); jq -e '.name == "broker" and .status == "running" and .image == "rabbitmq:4-management" and .preset == "rabbitmq" and (.ports | map(.address) == ["127.0.0.1:20102", "127.0.0.1:20103"]) and .env.RABBITMQ_DEFAULT_PASS == "•••" and .env.RABBITMQ_DEFAULT_USER == "•••" and ([.app_env[] | select(startswith("RABBITMQ_PASSWORD="))][0] == "RABBITMQ_PASSWORD=•••") and .memory == "1g"' <<< "$j" >/dev/null \
    && ! grep -q "$P" <<< "$j" && pass "show --json: state, image, ports, limits — the names of its variables, never their values" || fail "show: $j"
j=$(dkj show broker --secrets --json); jq -e --arg p "$P" '.env.RABBITMQ_DEFAULT_PASS == $p and ([.app_env[] | select(. == "RABBITMQ_PASSWORD=" + $p)] | length == 1)' <<< "$j" >/dev/null && [[ "$(dk show mail)" == *"mail — running"*"127.0.0.1:20100 → 8025"*"512m of memory, 1 CPU"*"With their values: cipi docker show mail --secrets"* ]] \
    && pass "show --secrets gives the values; show in words says how to see them" || fail "secrets: $j"
j=$(dkj list --json); jq -e '.installed and (.version | startswith("Docker version")) and (.services | map(.name) == ["broker", "mail", "pdf"]) and ([.services[] | select(.name == "mail")][0].app == "shop")' <<< "$j" >/dev/null && [[ "$(dk list)" == *"SERVICE"*"mail"*"running"*"axllent/mailpit:latest"*"127.0.0.1:20100 127.0.0.1:20101"*"shop"* ]] && pass "list: every service, its state, where it answers, whose it is" || fail "list: $j"

echo "--- stop, start, logs, pull, a start that fails"
o=$(dk stop mail); [[ "$o" == *"'mail': stop — exited"* ]] && jq -e '.status == "exited"' <<< "$(dkj show mail --json)" >/dev/null && o=$(dk start mail) && [[ "$o" == *"start — running"* ]] && [[ "$(dk restart mail)" == *"restart — running"* ]] && pass "stop, start, restart" || fail "lifecycle: $o"
[[ "$(dk logs mail --lines=5)" == *"ready to accept connections"* ]] && grep -q 'logs --no-color --tail 5' "$S/calls.log" && pass "logs --lines=" || fail "logs"
[[ "$(dk pull mail)" == *"runs its image as it is published now"* ]] && touch "$S/state/pull-fails" && o=$(dk pull mail) && false || { rm -f "$S/state/pull-fails"; true; }
touch "$S/state/pull-fails"; o=$(dk pull mail); rm -f "$S/state/pull-fails"; [[ "$o" == *"could not be pulled — it runs as before"* ]] && pass "pull: the image again; one that cannot be pulled leaves the service as it was" || fail "pull: $o"
cp "$S/cfg/docker.json" "$S/before.json"; touch "$S/state/up-fails"; o=$(dk add docdb --preset=mongodb); rm -f "$S/state/up-fails"
[[ "$o" == *"'docdb' could not be started — nothing is left of it"*"pull access denied"* && ! -d "$S/etc/docdb" && ! -d "$S/data/docdb" ]] && cmp -s "$S/cfg/docker.json" "$S/before.json" && pass "a service that cannot start: no compose file, no folder, no record left" || fail "up fails: $o"
o=$(dk show nope); [[ "$o" == *"No service 'nope'"* ]] && o=$(dk stop '../x') ; [[ "$o" == *"No service"* ]] && pass "a service that is not there, a name that is a path: refused" || fail "nope: $o"

echo "--- remove, install, an app that goes"
o=$(dk remove mail); [[ "$o" == *"'mail' is removed — its data stays in $S/data/mail"* && ! -d "$S/etc/mail" && -d "$S/data/mail/data" ]] && jq -e '.services | has("mail") | not' "$S/cfg/docker.json" >/dev/null && grep -q 'compose.yml down' "$S/calls.log" && pass "remove: its container and compose file go, its data stays" || fail "remove: $o"
dk add mail --preset=mailpit >/dev/null; o=$(dk remove mail --purge); [[ "$o" == *"--purge deletes the data of 'mail'"*"--yes to go ahead"* && -d "$S/etc/mail" ]] && o=$(dk remove mail --purge --yes) && [[ "$o" == *"removed, and its data deleted"* && ! -d "$S/data/mail" ]] && pass "remove --purge waits for --yes, then deletes the data too" || fail "purge: $o"
jq '.services.broker.app = "shop"' "$S/cfg/docker.json" > "$S/d.n" && mv "$S/d.n" "$S/cfg/docker.json"; bash -c "$H docker_unlink_app shop"
jq -e '.services.broker | has("app") | not' "$S/cfg/docker.json" >/dev/null && [[ -f "$S/state/broker" ]] && grep -q 'docker_unlink_app "\$app"' "${LIB}/app.sh" && pass "an app that is deleted: its services stay and run, without its name" || fail "unlink"
echo '{"log-opts":{"labels":"x"},"data-root":"/mnt/docker"}' > "$S/daemon.json"; o=$(dk install)
jq -e '.ip == "127.0.0.1" and ."live-restore" == true and ."no-new-privileges" == true and ."log-opts"."max-size" == "10m" and ."log-opts".labels == "x" and ."data-root" == "/mnt/docker"' "$S/daemon.json" >/dev/null && [[ "$o" == *"installed already"*"services publish on 127.0.0.1 only"* ]] \
    && pass "install: Docker's own settings get 127.0.0.1 as the address ports are published on, capped logs — what was set there already is kept" || fail "install: $o / $(cat "$S/daemon.json")"
touch "$S/state/no-docker"; o=$(dk add x1y --preset=mailpit); [[ "$o" == *"Docker is not installed on this server: cipi docker install"* ]] && jq -e '.installed == false' <<< "$(dkj --json)" >/dev/null && pass "without Docker: said, with how to install it" || fail "no docker: $o"; rm -f "$S/state/no-docker"

echo "--- the command, the panel, the help"
grep -q 'docker)     _maybe_cmd_help docker' "${ROOT}/cipi" && grep -q '_help_cmd "cipi docker add <name> --preset=<p>"' "${ROOT}/cipi" && grep -q '        docker)' "${LIB}/completion.sh" && grep -q '^docker_service|Services|' "${LIB}/notifications.sh" && pass "cipi docker is a command; help, completion, a notification trigger" || fail "registration"
grep -q '/usr/local/bin/cipi docker add \*, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -qE 'cipi docker \*,' "${LIB}/cipi-api-sudoers.sh" && ! grep -E '\* [^,\\]' "${LIB}/cipi-api-sudoers.sh" | grep -q 'docker' \
    && pass "the panel may add a service (in the sudoers '*' is the last argument, as sudo-rs wants)" || fail "sudoers"
ok=1; for bad in '--image=evil/x:1 --port=80' '--preset=mailpit --image=evil/x:1 --port=80' '--preset=mailpit --volume=/' "--preset=mailpit --command=sh" '--preset=mailpit --port=1'; do
    # shellcheck disable=SC2086
    o=$(SUDO_USER=www-data bash -c "$H docker_command add fromweb $bad" 2>&1 < /dev/null) || true; [[ "$o" == *"From the panel a service is one of the presets"* && ! -d "$S/etc/fromweb" ]] || { ok=0; echo "    taken: $bad: $o"; }
done
o=$(SUDO_USER=www-data bash -c "$H docker_command add fromweb --preset=gotenberg --memory=256m" 2>&1 < /dev/null) || true
[[ "$ok" == 1 && "$o" == *"'fromweb' is running"* ]] && pass "…and from the panel it is a preset: an image of one's own, a port, a volume or a command are refused by the command itself" || fail "panel add: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
