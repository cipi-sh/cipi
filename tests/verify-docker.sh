#!/bin/bash
# Cipi 6.0.0 — auxiliary services in Docker (cipi docker): presets, any
# image, Compose projects of one's own (from Git or a file), private
# registries — published on 127.0.0.1 only, with limits.
# Docker is a stand-in that writes down what it is asked and keeps each
# container's state in a file; docker.sh and common.sh are real, and so are
# the compose files — when a real `docker compose` is here, it reads them too
# (docker compose config), without a daemon: a project's compose file is read
# by it as nobody, as on a server. Git and ssh-keygen are stand-ins too.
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
# docker without its compose plugin cannot read a compose file: the stand-in
# then answers for it, as on a machine with no docker at all (it failed 21
# checks where it should have skipped the one that needs the real thing).
if [[ -n "$REAL_DOCKER" ]] && ! "$REAL_DOCKER" compose version >/dev/null 2>&1; then REAL_DOCKER=""; fi

S="${TMP}/s"; mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/etc" "$S/data" "$S/state" "$S/dockercfg"
# nobody runs the stand-in for docker (and, through it, the real docker compose config): it may pass through.
chmod 711 "$TMP" "$S"; chmod 755 "$S/bin"
echo '{"shop":{"domain":"shop.test"}}' > "$S/cfg/apps.json"
printf '%s\n' '#!/bin/bash' \
    "[[ \"\$1\" == compose && \" \$* \" == *' config '* && -n '${REAL_DOCKER}' ]] && exec '${REAL_DOCKER}' \"\$@\"" \
    "st='$S/state'; echo \"docker \$*\" >> '$S/calls.log'" \
    'case "$1 ${2:-}" in' \
    '  "ps -a") n="${4#label=com.docker.compose.project=cipi-}"; [[ -f "$st/$n.services" ]] && while read -r v; do echo "$v|$(cat "$st/$n")"; done < "$st/$n.services"; exit 0 ;;' \
    '  "image rm") exit 0 ;;' \
    '  "login "*) u=""; a=("$@"); for ((i = 0; i < ${#a[@]}; i++)); do [[ "${a[i]}" == --username ]] && u="${a[i+1]}"; done; pw=$(cat); [[ "$pw" == bad ]] && { echo "Error response from daemon: unauthorized" >&2; exit 1; }' \
    '    mkdir -p "$DOCKER_CONFIG"; jq -n --arg r "$2" --arg u "$u" "{auths: {(\$r): {auth: (\$u + \":x\" | @base64)}}}" > "$DOCKER_CONFIG/config.json"; exit 0 ;;' \
    '  "logout "*) [[ -f "$DOCKER_CONFIG/config.json" ]] && jq --arg r "$2" "del(.auths[\$r])" "$DOCKER_CONFIG/config.json" > "$DOCKER_CONFIG/c.w" && mv "$DOCKER_CONFIG/c.w" "$DOCKER_CONFIG/config.json"; exit 0 ;;' \
    '  "--version ") echo "Docker version 27.5.1, build stub"; exit 0 ;;' \
    '  "compose version") [[ -f "$st/no-docker" ]] && exit 1; echo "Docker Compose version v2.33"; exit 0 ;;' \
    '  "inspect -f") n="${4#cipi-}"; [[ -f "$st/$n" ]] && cat "$st/$n" || exit 1; exit 0 ;;' \
    '  "rm -f") rm -f "$st/${3#cipi-}"; exit 0 ;;' \
    'esac' \
    'if [[ "$1" == compose ]]; then' \
    '  dir=""; args=("$@"); for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == --project-directory ]] && dir="${args[i+1]}"; done; n=$(basename "$dir")' \
    '  case " $* " in' \
    '    *" up "*) [[ -f "$st/up-fails" ]] && { echo "Error response from daemon: pull access denied" >&2; exit 1; }; echo running > "$st/$n"' \
    '              grep -v "^#" "$dir/compose.yml" | jq -r ".services | keys[]" > "$st/$n.services" 2>/dev/null || rm -f "${st:?}/${n:?}.services" ;;' \
    '    *" down "*) rm -f "${st:?}/${n:?}" "${st:?}/${n:?}.services" ;;' \
    '    *" build "*) [[ -f "$st/build-fails" ]] && { echo "failed to solve: process did not complete" >&2; exit 1; }; exit 0 ;;' \
    '    *" stop "*) echo exited > "$st/$n" ;;' \
    '    *" restart "*) echo running > "$st/$n" ;;' \
    '    *" logs "*) echo "app-1  | ready to accept connections" ;;' \
    '    *" pull "*) [[ -f "$st/pull-fails" ]] && exit 1 ;;' \
    '  esac; exit 0' \
    'fi' 'exit 0' > "$S/bin/docker"; chmod +x "$S/bin/docker"
printf '%s\n' '#!/bin/bash' 'exit 0' > "$S/bin/ss"; chmod +x "$S/bin/ss"
# Git: a clone or a fetch is a copy of $S/repo (what the repository holds now); an address with "private" in it is refused.
printf '%s\n' '#!/bin/bash' "echo \"git \$* | \${GIT_SSH_COMMAND:-}\" >> '$S/git.log'" \
    'a=("$@"); dir=""; url=""; for ((i = 0; i < ${#a[@]}; i++)); do case "${a[i]}" in -C) dir="${a[i+1]}" ;; --) url="${a[i+1]}"; dir="${a[i+2]}" ;; esac; done' \
    "case \" \$* \" in *' clone '*) [[ \"\$url\" == *private* ]] && { echo 'git@github.com: Permission denied (publickey).' >&2; echo 'fatal: Could not read from remote repository.' >&2; exit 128; }" \
    "  mkdir -p \"\$dir/.git\" && cp -a '$S/repo/.' \"\$dir/\" ;; *' fetch '*) [[ -f '$S/state/fetch-fails' ]] && { echo 'fatal: unable to access' >&2; exit 128; } ;; *' reset '*) cp -a '$S/repo/.' \"\$dir/\" ;; esac; exit 0" > "$S/bin/git"; chmod +x "$S/bin/git"
printf '%s\n' '#!/bin/bash' 'f=""; a=("$@"); for ((i = 0; i < ${#a[@]}; i++)); do [[ "${a[i]}" == -f ]] && f="${a[i+1]}"; done' \
    'echo "-----BEGIN OPENSSH PRIVATE KEY-----" > "$f"; chmod 600 "$f"; echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStub cipi-docker" > "$f.pub"' > "$S/bin/ssh-keygen"; chmod +x "$S/bin/ssh-keygen"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" DOCKER_ETC='$S/etc' DOCKER_DATA='$S/data' DOCKER_DAEMON_JSON='$S/daemon.json' CIPI_DOCKER_CONFIG='$S/dockercfg'" \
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
o=$(SUDO_USER=www-data bash -c "$H docker_command add fromweb --image=ghcr.io/acme/worker:1.4 --port=9000 --volume=/data --memory=256m" 2>&1 < /dev/null) || true
[[ "$o" == *"'fromweb' is running: 127.0.0.1:"*"(its 9000)"* ]] && grep -q '127.0.0.1:[0-9]*:9000' "$S/etc/fromweb/compose.yml" && grep -q 'no-new-privileges' "$S/etc/fromweb/compose.yml" \
    && pass "from the panel an image of one's own, its port and its volume too — in the compose file Cipi writes: 127.0.0.1, its limits, its own folder" || fail "panel image: $o"
ok=1; for bad in '--compose=/etc' "--compose=$S" '--compose=-' '--git=https://github.com/acme/stack.git --compose=staged'; do
    # shellcheck disable=SC2086
    o=$(SUDO_USER=www-data bash -c "$H docker_command add fromweb2 $bad" 2>&1 < /dev/null) || true; [[ "$o" == *"[ERROR]"* && ! -d "$S/etc/fromweb2" && ! -d "$S/data/fromweb2" ]] || { ok=0; echo "    taken: $bad: $o"; }
done
[[ "$ok" == 1 ]] && pass "…but not a file or a folder of the server: from the panel a compose file is sent (stage), or the project comes from Git" || fail "panel compose"

# A project is read by the real `docker compose config`, which the stand-in cannot be:
# without it the project checks are skipped, not failed (the lines below are not
# indented, to keep their history).
if [[ -z "$REAL_DOCKER" ]]; then
    echo "--- Compose projects: skipped, no docker compose here to read a compose file"
else

echo "--- a Compose project, sent as a file (the panel's way): stage, then add"
cat > "$S/stack.yml" <<'YML'
x-common: &common
  restart: always
services:
  web:
    <<: *common
    image: nginx:1.27
    container_name: shop-web
    ports: ["8080:80", "8443:443"]
    volumes: ["./html:/usr/share/nginx/html:ro"]
    environment: [PASSTHRU, "LITERAL=a$$b"]
  db:
    image: postgres:16
    environment:
      POSTGRES_PASSWORD: ${DB_PASS:?set DB_PASS}
    volumes: ["dbdata:/var/lib/postgresql/data"]
    deploy: {resources: {limits: {memory: 1g}}}
  cache:
    image: redis:7
    ports: ["6379"]
    profiles: [never]
volumes:
  dbdata: {}
YML
st() { bash -c "$H docker_command stage \"\$@\"" _ "$@" 2>&1 < "$S/stack.yml"; }
o=$(st shop --json); jq -e '.ok == false and (.errors | any(test("DB_PASS")))' <<< "$o" >/dev/null && pass "stage: a variable the file needs and nobody gave — refused, said" || fail "stage needs var: $o"
o=$(st shop --env=DB_PASS=s3cretpass --json)
jq -e '.ok and (.containers | map(.service) == ["db", "web"]) and (.containers[1].ports == [{container: 80, protocol: "tcp"}, {container: 443, protocol: "tcp"}]) and (.containers[0].image == "postgres:16")' <<< "$o" >/dev/null \
    && [[ -f "$S/etc/.staged/shop.yml" && "$(stat -c %a "$S/etc/.staged/shop.yml")" == 600 ]] && ! jq -e '.services | has("shop")' "$S/cfg/docker.json" >/dev/null \
    && pass "stage --env= --json: the file is read and checked, its containers and ports said, kept for add — nothing runs yet" || fail "stage: $o"
o=$(dk add shop --compose=staged --env=DB_PASS=s3cretpass --memory=256m --app=shop)
Y="$S/etc/shop/compose.yml"; C=$(grep -v '^#' "$Y")
[[ "$o" == *"'shop' is running: db, web — web 127.0.0.1:"*"→ 80, web 127.0.0.1:"*"→ 443, reachable from this server only"* ]] && [[ ! -f "$S/etc/.staged/shop.yml" && -f "$S/data/shop/project/compose.yml" ]] \
    && pass "add --compose=staged: the file it was sent, checked again, started — its ports said" || fail "add staged: $o"
jq -e '[.services[].ports // [] | .[] | .host_ip] | unique == ["127.0.0.1"]' <<< "$C" >/dev/null && jq -e '[.services.web.ports[].published | tonumber] | all(. >= 20100 and . <= 20999)' <<< "$C" >/dev/null \
    && ! grep -qE '"(8080|8443)"' <<< "$C" && pass "the ports it asked for (8080, 8443) are Cipi's on 127.0.0.1 instead" || fail "ports: $C"
jq -e '.name == "cipi-shop" and (.services | keys == ["db", "web"]) and (.services.web | .mem_limit == "256m" and .cpus == 1 and .pids_limit == 512 and .security_opt == ["no-new-privileges:true"] and .restart == "always" and (has("container_name") | not) and .labels["sh.cipi.service"] == "shop" and .logging.options["max-size"] == "10m")
        and (.services.db | (has("mem_limit") | not) and .deploy.resources.limits.memory != null and .restart == "unless-stopped") and (has("x-common") | not)' <<< "$C" >/dev/null \
    && pass "each container: its limits (or the project's own), no-new-privileges, capped logs, Cipi's name for it; a profile not asked for stays out" || fail "transform: $C"
jq -e '.services.web.volumes[0].source == "'"$S"'/data/shop/project/html" and .services.web.environment == {"LITERAL": "a$$b"} and .services.db.environment.POSTGRES_PASSWORD == "s3cretpass"' <<< "$C" >/dev/null \
    && [[ "$(stat -c %a "$Y")" == 600 && "$(stat -c %a "$S/etc/shop/.env")" == 600 ]] && ! grep -q s3cretpass "$S/cfg/docker.json" "$S/actions.log" "$S/notify.log" \
    && pass "its own folder, a \$ kept as it was written, the variable given — in files root alone reads, not in Cipi's records or logs" || fail "paths/env: $C"
grep -q "compose --project-directory $S/etc/shop -f $Y up -d --pull missing --build --remove-orphans" "$S/calls.log" && grep -q '^docker_service|Cipi project added: shop' "$S/notify.log" && pass "started with docker compose up; notified" || fail "up: $(tail -3 "$S/calls.log")"
j=$(dkj show shop --json); jq -e '.kind == "project" and .status == "running" and .source == {type: "compose", file: "compose.yml"} and (.containers | map(.status) == ["running", "running"]) and (.ports | length == 2) and .ports[0].service == "web" and .env.DB_PASS == "•••" and .app == "shop"' <<< "$j" >/dev/null \
    && [[ "$(dk show shop)" == *"shop — running"*"db"*"postgres:16"*"web 127.0.0.1:"*"→ 80"* ]] && [[ "$(dk list)" == *"shop"*"running"*"project: db, web"* ]] && pass "show and list: a project, its containers and how each is" || fail "show project: $j"
dk logs shop --service=web --lines=20 >/dev/null; o=$(dk logs shop --service=nope); grep -q 'logs --no-color --tail 20 web' "$S/calls.log" && [[ "$o" == *"--service is one of the containers"* ]] && pass "logs --service=: one container of a project" || fail "logs service: $o"
o=$(dk stop shop); [[ "$o" == *"'shop': stop — exited"* ]] && jq -e '.containers | all(.status == "exited")' <<< "$(dkj show shop --json)" >/dev/null && [[ "$(dk start shop)" == *"start — running"* ]] && pass "stop and start: all its containers" || fail "project stop: $o"

echo "--- what a project's file may not do"
ok=1
refuse() {   # <what it says> <compose file>
    local o; o=$(printf '%s\n' "$2" | bash -c "$H docker_command stage bad --json" 2>&1)
    jq -e --arg w "$1" '.ok == false and (.errors | any(contains($w)))' <<< "$o" >/dev/null || { ok=0; echo "    taken, or not said ($1): $o"; }
}
refuse 'privileged — never' 'services: {a: {image: x, privileged: true}}'
refuse 'cap_add — not taken' 'services: {a: {image: x, cap_add: [SYS_ADMIN]}}'
refuse 'devices — not taken' 'services: {a: {image: x, devices: ["/dev/sda:/dev/sda"]}}'
refuse 'a folder of the server' 'services: {a: {image: x, volumes: ["/var/run/docker.sock:/var/run/docker.sock"]}}'
refuse 'a folder of the server' 'services: {a: {image: x, volumes: ["../../:/host"]}}'
refuse 'network_mode host' 'services: {a: {image: x, network_mode: host}}'
refuse 'pid — not taken' 'services: {a: {image: x, pid: host}}'
refuse 'ipc host' 'services: {a: {image: x, ipc: host}}'
refuse 'security_opt seccomp' 'services: {a: {image: x, security_opt: ["seccomp=unconfined"]}}'
refuse 'a privileged hook' 'services: {a: {image: x, post_start: [{command: id, privileged: true}]}}'
refuse 'volume vol: driver_opts' $'services: {a: {image: x, volumes: ["vol:/v"]}}\nvolumes: {vol: {driver_opts: {type: none, o: bind, device: /etc}}}'
refuse 'volume ext: other_data — a volume of another project' $'services: {a: {image: x, volumes: ["ext:/v"]}}\nvolumes: {ext: {external: true, name: other_data}}'
refuse 'network n: external' $'services: {a: {image: x, networks: [n]}}\nnetworks: {n: {external: true, name: cipi-mail_default}}'
refuse 'build.context' 'services: {a: {build: {context: ../..}}}'
refuse 'build.network' 'services: {a: {build: {context: ., network: host}}}'
refuse 'a file of the server' $'services: {a: {image: x, secrets: [s]}}\nsecrets: {s: {file: /etc/shadow}}'
refuse 'secret s: environment' $'services: {a: {image: x, secrets: [s]}}\nsecrets: {s: {environment: HOME}}'
refuse 'open /etc/shadow: permission denied' 'services: {a: {image: x, env_file: [/etc/shadow]}}'
refuse 'no service' 'services: {}'
[[ "$ok" == 1 ]] && pass "privileged, capabilities, devices, the Docker socket or a folder of the server, the host's network, pid or ipc, a privileged hook, a volume or a network of another project, a build or a secret that reaches out, a file of root's: each refused, and said" || fail "policy"
o=$(printf '%s\n' 'services: {a: {image: x, env_file: [/etc/shadow]}}' | bash -c "$H docker_command stage bad" 2>&1) ; [[ "$o" == *"permission denied"* && "$o" != *'root:'* ]] && [[ ! -f "$S/etc/.staged/bad.yml" ]] && pass "a file of the server named in it is read as nobody: root's files are not read at all" || fail "nobody read: $o"

echo "--- a Compose project from Git: build, deploy key, update"
mkdir -p "$S/repo/deploy" "$S/repo/app"
printf '%s\n' 'FROM php:8.4-cli' 'COPY . /app' > "$S/repo/app/Dockerfile"; echo 'TZ=UTC' > "$S/repo/deploy/app.env"
printf '%s\n' 'services:' '  app:' '    build: {context: ../app}' '    env_file: [app.env]' '    ports: ["9000"]' '    volumes: ["./storage:/app/storage"]' > "$S/repo/deploy/compose.yml"
ok=1; for bad in '--git=http://github.com/a/b.git' '--git=file:///etc' '--git=https://user:token@github.com/a/b.git' "--git=https://github.com/a/b.git --branch=--upload-pack=x" '--git=https://github.com/a/b.git --path=../x' '--git=https://github.com/a/b.git --compose=-' '--compose=/'; do
    # shellcheck disable=SC2086
    o=$(dk add stack $bad); [[ "$o" == *"[ERROR]"* && ! -d "$S/data/stack" ]] || { ok=0; echo "    taken: $bad: $o"; }
done
[[ "$ok" == 1 ]] && pass "an address that is not https or SSH, a password in it, a branch or a path that is an option or leaves the repository, the server's root: refused" || fail "git args"
o=$(dk add stack --git=https://github.com/acme/stack.git --branch=main --path=deploy)
C=$(grep -v '^#' "$S/etc/stack/compose.yml")
[[ "$o" == *"Reading https://github.com/acme/stack.git (main)"*"Checking deploy/compose.yml"*"'stack' is running: app — app 127.0.0.1:"*"→ 9000"* ]] && grep -q -- '--branch main -- https://github.com/acme/stack.git' "$S/git.log" \
    && jq -e '.services.app | .image == "cipi-stack-app:local" and .build.context == "'"$S"'/data/stack/project/app" and .environment.TZ == "UTC" and (has("env_file") | not)' <<< "$C" >/dev/null \
    && grep -q 'up -d --pull missing --build' "$S/calls.log" && pass "add --git= --branch= --path=: cloned, its compose file found in the folder, built here under Cipi's name, its env_file read in" || fail "git add: $o / $C"
H1=$(jq -r '.services.app.ports[0].published' <<< "$C")
jq -e '.services.stack.source == {type: "git", url: "https://github.com/acme/stack.git", file: "deploy/compose.yml", branch: "main"} and (.services.stack.containers == [{service: "app", image: null, build: true}])' "$S/cfg/docker.json" >/dev/null && pass "what it came from is kept, to read it again" || fail "git state"
printf '%s\n' '    environment: {MODE: two}' >> "$S/repo/deploy/compose.yml"
o=$(dk pull stack); C=$(grep -v '^#' "$S/etc/stack/compose.yml")
[[ "$o" == *"Reading https://github.com/acme/stack.git (main) again"*"runs the repository as it is now"* ]] && jq -e --arg h "$H1" '.services.app.environment.MODE == "two" and .services.app.ports[0].published == $h' <<< "$C" >/dev/null \
    && grep -q 'fetch -q --depth 1 origin main' "$S/git.log" && grep -q 'pull --ignore-buildable --quiet' "$S/calls.log" && grep -q 'compose.yml build --pull' "$S/calls.log" \
    && pass "pull: the repository again, checked again, pulled and built — on the same ports as before" || fail "pull project: $o"
cp "$S/etc/stack/compose.yml" "$S/stack.before"; printf '%s\n' '    privileged: true' >> "$S/repo/deploy/compose.yml"
o=$(dk pull stack); [[ "$o" == *"app: privileged — never"*"not taken now — 'stack' runs as before"* ]] && cmp -s "$S/etc/stack/compose.yml" "$S/stack.before" && pass "…and a repository that now asks for what is refused: said, and it runs as before" || fail "pull refused: $o"
sed -i '$d' "$S/repo/deploy/compose.yml"; touch "$S/state/build-fails"; o=$(dk pull stack); rm -f "${S:?}/state/build-fails"
[[ "$o" == *"could not be updated — it runs as before"*"failed to solve"* ]] && cmp -s "$S/etc/stack/compose.yml" "$S/stack.before" && pass "a build that fails: the compose file it ran is back, and runs" || fail "build fails: $o"
o=$(dk add priv --git=git@github.com:acme/private.git)
[[ "$o" == *"could not be read"*"Permission denied"*"Deploy keys"*"ssh-ed25519 AAAA"* && ! -d "$S/data/priv" ]] && jq -e '.services | has("priv") | not' "$S/cfg/docker.json" >/dev/null && [[ -f "$S/etc/.keys/priv" && "$(stat -c %a "$S/etc/.keys")" == 700 ]] \
    && grep -q 'ssh -i '"$S"'/etc/.keys/priv -o IdentitiesOnly=yes -o BatchMode=yes' "$S/git.log" && pass "an SSH address it cannot read: its deploy key, said where to put it — kept for the next try, nothing else left" || fail "ssh: $o"
j=$(dkj key priv --json); jq -e '.name == "priv" and (.public_key | startswith("ssh-ed25519 "))' <<< "$j" >/dev/null && [[ "$(dk key priv)" == *"Deploy keys"* ]] && pass "key: the same deploy key, before the project is added" || fail "key: $j"

echo "--- a project from a folder of the server (the shell's way)"
mkdir -p "$S/mine/conf"; ln -s /etc "$S/mine/conf/etc"
printf '%s\n' 'services:' '  w:' '    image: caddy:2' '    volumes: ["./conf/etc:/srv"]' > "$S/mine/compose.yml"
o=$(dk add mine --compose="$S/mine"); [[ "$o" == *"a link out of the project: $S/data/mine/project/conf/etc"* && ! -d "$S/data/mine" ]] && pass "a link in it that leaves its folder: refused" || fail "link: $o"
rm -f "${S:?}/mine/conf/etc"; mkdir "$S/mine/conf/site"; sed -i 's#conf/etc#conf/site#' "$S/mine/compose.yml"
o=$(dk add mine --compose="$S/mine/compose.yml"); [[ "$o" == *"'mine' is running: w"* && -d "$S/data/mine/project/conf/site" ]] && jq -e '.services.mine.source.from == "'"$S"'/mine"' "$S/cfg/docker.json" >/dev/null && pass "add --compose=<file>: its folder is the project's, copied" || fail "folder: $o"

echo "--- remove a project"
o=$(dk remove stack); [[ "$o" == *"'stack' is removed — its data stays in $S/data/stack"* && -d "$S/data/stack/project" && ! -d "$S/etc/stack" ]] && grep -q 'compose.yml down --remove-orphans' "$S/calls.log" && grep -q 'docker image rm cipi-stack-app:local' "$S/calls.log" \
    && pass "remove: its containers and what it built go, its folder and volumes stay" || fail "remove project: $o"
dk add stack --git=https://github.com/acme/stack.git --branch=main --path=deploy >/dev/null; dk key stack >/dev/null
o=$(dk remove stack --purge --yes); [[ "$o" == *"removed, and its data deleted"* && ! -d "$S/data/stack" && ! -f "$S/etc/.keys/stack" ]] && grep -q 'down -v --remove-orphans' "$S/calls.log" && pass "remove --purge: its volumes, its folder and its deploy key too" || fail "purge project: $o"

fi  # the Compose projects

echo "--- private registries"
o=$(printf 'tok3n-value' | bash -c "$H docker_command login ghcr.io --username=andrea" 2>&1)
[[ "$o" == *"Signed in to ghcr.io as andrea"* ]] && jq -e '.registries == ["ghcr.io"]' <<< "$(dkj list --json)" >/dev/null && [[ "$(dk registries)" == *ghcr.io* ]] && grep -q 'docker login ghcr.io --username andrea --password-stdin' "$S/calls.log" \
    && ! grep -rq 'tok3n-value' "$S/calls.log" "$S/actions.log" "$S/notify.log" "$S/cfg" && pass "login: the token on standard input to docker login --password-stdin — never on a command line, in a log or in Cipi's records" || fail "login: $o"
ok=1; for bad in 'login GHCR.io --username=a' 'login ghcr.io' 'login ghcr.io/x --username=a'; do
    # shellcheck disable=SC2086
    o=$(printf 'x' | bash -c "$H docker_command $bad" 2>&1); [[ "$o" == *"[ERROR]"* ]] || { ok=0; echo "    taken: $bad"; }
done
o=$(bash -c "$H docker_command login ghcr.io --username=a" 2>&1 < /dev/null); o2=$(printf 'bad' | bash -c "$H docker_command login ghcr.io --username=a" 2>&1)
[[ "$ok" == 1 && "$o" == *"comes on standard input"* && "$o2" == *"could not sign in to ghcr.io: Error response from daemon: unauthorized"* ]] && pass "a registry that is not a host, no user, no token, a token refused: said" || fail "login bad: $o / $o2"
o=$(dk logout ghcr.io); [[ "$o" == *"Signed out of ghcr.io"* ]] && jq -e '.registries == []' <<< "$(dkj list --json)" >/dev/null && pass "logout: its credentials gone" || fail "logout: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
