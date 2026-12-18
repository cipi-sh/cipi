#!/bin/bash
#############################################
# Cipi — auxiliary services in Docker, beside the apps
#
#   cipi docker [status] [--json]
#   cipi docker install
#   cipi docker presets [--json]
#   cipi docker add <name> --preset=<preset> [--tag=<tag>] | --image=<image:tag> --port=<port>[,<port>…]
#                   [--volume=<path in the container>] [--env=KEY=VALUE]… [--memory=512m] [--cpus=1] [--app=<app>] [--command='…']
#   cipi docker list [--json]
#   cipi docker show <name> [--json]
#   cipi docker start|stop|restart <name>
#   cipi docker logs <name> [--lines=100]
#   cipi docker pull <name>
#   cipi docker remove <name> [--purge] [--yes]
#
# What an app needs beside itself and Cipi does not run natively: a mail
# catcher for staging, a PDF engine, a message broker, a document database,
# anything that ships as an image. Each service is one container with a
# compose file of its own (/opt/cipi/docker/<name>) and one folder for its
# data (/var/lib/cipi/docker/<name>/data).
#
# How it stays out of the way of the server:
#   - its ports are published on 127.0.0.1 only. Docker writes its own
#     firewall rules and a port published on every address is reachable from
#     outside whatever ufw says: Cipi never writes one. The app reaches the
#     service on 127.0.0.1:<port>; nobody else does.
#   - a memory limit, a CPU limit and a limit of processes on every service;
#     no-new-privileges; never privileged, never the host's network, never
#     Docker's socket, no folder of the host but its own data.
#   - its environment (passwords the presets make) is in a file root alone
#     reads; `show` names the variables, never their values, unless --secrets.
#   - Docker's own logs are capped (10 MB, three files).
# The apps themselves stay as they are: PHP-FPM, Node, binaries, under nginx.
#############################################

[[ -z "${DOCKER_ETC:-}" ]]    && readonly DOCKER_ETC="/opt/cipi/docker"
[[ -z "${DOCKER_DATA:-}" ]]   && readonly DOCKER_DATA="/var/lib/cipi/docker"
[[ -z "${DOCKER_DAEMON_JSON:-}" ]] && readonly DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
[[ -z "${DOCKER_PORT_FROM:-}" ]] && readonly DOCKER_PORT_FROM=20100
[[ -z "${DOCKER_PORT_TO:-}" ]]   && readonly DOCKER_PORT_TO=20999

_dk_state() { vault_read docker.json 2>/dev/null | jq -c 'if type == "object" then . else {} end' 2>/dev/null || echo '{}'; }
_dk_save() { vault_write docker.json; }
_dk_name_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9-]{1,30}[a-z0-9]$ ]]; }
_dk_has() { [[ "$(_dk_state | jq -r --arg n "$1" '.services[$n] != null')" == true ]]; }
_dk_need() { _dk_name_ok "${1:-}" && _dk_has "$1" || { error "No service '${1:-}' — cipi docker list"; exit 1; }; }
_dk_is_json() { [[ " $* " == *" --json "* ]]; }
docker_installed() { command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }
_dk_need_docker() { docker_installed || { error "Docker is not installed on this server: cipi docker install"; exit 1; }; }
_dk_compose() { local n="$1"; shift; docker compose --project-directory "${DOCKER_ETC}/${n}" -f "${DOCKER_ETC}/${n}/compose.yml" "$@"; }

# name|image|default tag|ports (container)|volume|what it is|env (KEY=VALUE, @secret@ is a password made here)|lines for the app's .env (@p1@ @p2@ the host ports, @KEY@ a value of its env)
_dk_presets() {
    printf '%s\n' \
        "mailpit|axllent/mailpit|latest|8025,1025|/data|Mail catcher: every mail the app sends lands in a web inbox instead of being delivered|MP_DATABASE=/data/mailpit.db MP_MAX_MESSAGES=5000 MP_SMTP_AUTH_ACCEPT_ANY=1 MP_SMTP_AUTH_ALLOW_INSECURE=1|MAIL_MAILER=smtp MAIL_HOST=127.0.0.1 MAIL_PORT=@p2@ MAIL_ENCRYPTION=null" \
        "gotenberg|gotenberg/gotenberg|8|3000||PDF engine: HTML, Markdown and office documents to PDF, over HTTP||GOTENBERG_URL=http://127.0.0.1:@p1@" \
        "rabbitmq|rabbitmq|management|5672,15672|/var/lib/rabbitmq|Message broker, with its management page|RABBITMQ_DEFAULT_USER=cipi RABBITMQ_DEFAULT_PASS=@secret@|RABBITMQ_HOST=127.0.0.1 RABBITMQ_PORT=@p1@ RABBITMQ_USER=cipi RABBITMQ_PASSWORD=@RABBITMQ_DEFAULT_PASS@" \
        "mongodb|mongo|latest|27017|/data/db|Document database|MONGO_INITDB_ROOT_USERNAME=cipi MONGO_INITDB_ROOT_PASSWORD=@secret@|MONGODB_URI=mongodb://cipi:@MONGO_INITDB_ROOT_PASSWORD@@127.0.0.1:@p1@"
}
_dk_preset() { _dk_presets | awk -F'|' -v n="${1:-}" '$1 == n'; }

_dk_image_ok() { [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9._/-]{0,198}[a-z0-9])?(:[A-Za-z0-9_][A-Za-z0-9._-]{0,127})?(@sha256:[a-f0-9]{64})?$ && "${1:-}" != *//* && "${1:-}" != *..* ]]; }

# A free port of this server, in Cipi's range for services, not one another service holds.
_dk_free_port() {   # <ports taken, one per line>
    local p taken="${1:-}"
    for (( p = DOCKER_PORT_FROM; p <= DOCKER_PORT_TO; p++ )); do
        grep -qx "$p" <<< "$taken" && continue
        if command -v ss >/dev/null 2>&1 && ss -Hltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}\$"; then continue; fi
        echo "$p"; return 0
    done
    return 1
}

_dk_compose_text() {   # <name> — from the state
    local n="$1" s; s=$(_dk_state | jq -c --arg n "$n" '.services[$n]')
    echo "# Managed by Cipi (cipi docker) — rewritten by its commands, do not edit."
    echo "name: cipi-${n}"
    echo "services:"
    echo "  app:"
    echo "    image: $(jq '.image' <<< "$s")"
    echo "    container_name: cipi-${n}"
    echo "    restart: unless-stopped"
    echo "    env_file: [\".env\"]"
    # 127.0.0.1, always: a port published on every address is past the firewall.
    echo "    ports:"
    jq -r '.ports[] | "      - \"127.0.0.1:\(.host):\(.container)\""' <<< "$s"
    if [[ -n "$(jq -r '.volume // ""' <<< "$s")" ]]; then
        echo "    volumes:"
        echo "      - \"${DOCKER_DATA}/${n}/data:$(jq -r '.volume' <<< "$s")\""
    fi
    [[ -n "$(jq -r '.command // ""' <<< "$s")" ]] && echo "    command: $(jq '.command' <<< "$s")"
    echo "    mem_limit: $(jq -r '.memory' <<< "$s")"
    echo "    cpus: $(jq -r '.cpus' <<< "$s")"
    echo "    pids_limit: 512"
    echo "    security_opt: [\"no-new-privileges:true\"]"
    echo "    logging: {driver: json-file, options: {max-size: \"10m\", max-file: \"3\"}}"
}

docker_service_json() {   # <name> [secrets: true|false]
    local n="$1" secrets="${2:-false}" s status="" envj='{}' f="${DOCKER_ETC}/${1}/.env"
    s=$(_dk_state | jq -c --arg n "$n" '.services[$n]')
    docker_installed && status=$(docker inspect -f '{{.State.Status}}' "cipi-${n}" 2>/dev/null || true)
    [[ -f "$f" ]] && envj=$(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$f" 2>/dev/null | jq -Rnc '[inputs | capture("^(?<k>[^=]+)=(?<v>.*)$")] | map({(.k): .v}) | add // {}')
    jq -n --arg n "$n" --argjson s "$s" --arg st "${status:-not created}" --argjson e "$envj" --argjson sec "$([[ "$secrets" == true ]] && echo true || echo false)" '
        ($s.hints // []) as $h
        | {name: $n, status: $st, image: $s.image, preset: ($s.preset // null), app: ($s.app // null),
           ports: [$s.ports[] | {container, host, address: "127.0.0.1:\(.host)"}], volume: ($s.volume // null), memory: $s.memory, cpus: $s.cpus, command: ($s.command // null),
           env: (if $sec then $e else ($e | map_values("•••")) end), created_at: $s.created_at,
           app_env: [$h[] | . as $line | reduce ($e | to_entries[]) as $kv ($line; gsub("@" + $kv.key + "@"; if $sec then $kv.value else "•••" end))]}'
}

_dk_add() {
    local name="" a; local -a envs=()
    for a in "$@"; do case "$a" in --env=*) envs+=("${a#--env=}") ;; --*) ;; *) [[ -z "$name" ]] && name="$a" ;; esac; done
    unset ARG_preset ARG_tag ARG_image ARG_port ARG_volume ARG_memory ARG_cpus ARG_app ARG_command 2>/dev/null || true; parse_args "$@"
    _dk_need_docker
    # The panel adds presets. An image of one's own, the ports it publishes, what it mounts and what it runs are root's, at the shell.
    if [[ "${SUDO_USER:-}" == "www-data" ]] && { [[ -z "${ARG_preset:-}" || -n "${ARG_image:-}${ARG_port:-}${ARG_volume:-}${ARG_command:-}" ]]; }; then
        error "From the panel a service is one of the presets (--preset=, with --tag, --memory, --cpus, --app, --env): an image of your own, its ports, its volume and its command are for the server's shell"; exit 1
    fi
    _dk_name_ok "$name" || { error "A service's name is lower-case letters, digits and -, 3 to 32 characters: cipi docker add mail --preset=mailpit"; exit 1; }
    _dk_has "$name" && { error "There is a service '${name}' already — cipi docker show ${name}"; exit 1; }
    local image ports volume="" penv="" hints="" preset="${ARG_preset:-}" p
    if [[ -n "$preset" ]]; then
        p=$(_dk_preset "$preset"); [[ -n "$p" ]] || { error "No preset '${preset}' — cipi docker presets"; exit 1; }
        IFS='|' read -r _ image tag ports volume _ penv hints <<< "$p"
        image="${image}:${ARG_tag:-$tag}"
        [[ -z "${ARG_image:-}" && -z "${ARG_port:-}" ]] || { error "A preset brings its image and its ports: --image and --port are for a service without one"; exit 1; }
    else
        image="${ARG_image:-}"; ports="${ARG_port:-}"; volume="${ARG_volume:-}"
        [[ -n "$image" && -n "$ports" ]] || { error "A service is a preset (--preset=mailpit) or an image and its port (--image=vendor/name:tag --port=8080)"; exit 1; }
        [[ "$image" == *:* || "$image" == *@sha256:* ]] || image="${image}:latest"
    fi
    _dk_image_ok "$image" || { error "'${image}' is not the name of an image (vendor/name:tag)"; exit 1; }
    [[ "$ports" =~ ^[0-9]{1,5}(,[0-9]{1,5}){0,7}$ ]] || { error "--port is the port the service listens on in its container (several with commas): --port=8080"; exit 1; }
    [[ -n "${ARG_volume:-}" ]] && volume="$ARG_volume"
    [[ -z "$volume" || ( "$volume" =~ ^/[A-Za-z0-9._/-]{1,200}$ && "$volume" != *..* ) ]] || { error "--volume is the folder of the container whose content is kept: --volume=/data"; exit 1; }
    local mem="${ARG_memory:-512m}" cpus="${ARG_cpus:-1}" app="${ARG_app:-}" cmd="${ARG_command:-}"
    [[ "$mem" =~ ^[1-9][0-9]{0,4}[mg]$ ]] || { error "--memory is megabytes or gigabytes: 256m, 1g"; exit 1; }
    [[ "$cpus" =~ ^[0-9]{1,2}(\.[0-9]{1,2})?$ ]] && awk -v c="$cpus" 'BEGIN { exit !(c >= 0.1 && c <= 64) }' || { error "--cpus is how many CPUs it may use: 0.5, 1, 2"; exit 1; }
    [[ -z "$app" ]] || { [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$app"; } || { error "App '${app}' not found"; exit 1; }
    [[ "$cmd" != *$'\n'* ]] || { error "--command is one line"; exit 1; }
    # The environment: the preset's, then what was given. A value is one line; a name is a variable's.
    local envfile kv k v secret
    envfile=$(mktemp) || exit 1
    for kv in $penv; do
        k="${kv%%=*}"; v="${kv#*=}"
        if [[ "$v" == "@secret@" ]]; then secret=$(generate_password 32 2>/dev/null || openssl rand -hex 16); v="$secret"; fi
        printf '%s=%s\n' "$k" "$v" >> "$envfile"
    done
    for kv in "${envs[@]}"; do
        k="${kv%%=*}"; v="${kv#*=}"
        [[ "$kv" == *=* && "$k" =~ ^[A-Za-z_][A-Za-z0-9_]{0,63}$ && "$v" != *$'\n'* ]] || { rm -f "$envfile"; error "--env is KEY=VALUE on one line: --env=TZ=Europe/Rome"; exit 1; }
        sed -i "/^${k}=/d" "$envfile"; printf '%s=%s\n' "$k" "$v" >> "$envfile"
    done
    # A port of this server for each of the container's.
    local taken pj='[]' cp hp
    taken=$(_dk_state | jq -r '.services // {} | .[] | .ports[] | .host')
    for cp in ${ports//,/ }; do
        (( 10#$cp >= 1 && 10#$cp <= 65535 )) || { rm -f "$envfile"; error "--port: ${cp} is not a port"; exit 1; }
        hp=$(_dk_free_port "$taken") || { rm -f "$envfile"; error "No free port left for services (${DOCKER_PORT_FROM}–${DOCKER_PORT_TO})"; exit 1; }
        taken+=$'\n'"$hp"; pj=$(jq -c --argjson c "$((10#$cp))" --argjson h "$hp" '. + [{container: $c, host: $h}]' <<< "$pj")
    done
    local hj; hj=$(for kv in $hints; do echo "$kv"; done | jq -Rnc --argjson p "$pj" '[inputs | select(length > 0) | gsub("@p1@"; ($p[0].host | tostring)) | gsub("@p2@"; (($p[1].host // $p[0].host) | tostring))]')
    local before; before=$(_dk_state)
    jq -c --arg n "$name" --arg i "$image" --argjson p "$pj" --arg v "$volume" --arg m "$mem" --arg c "$cpus" --arg app "$app" --arg pr "$preset" --arg cmd "$cmd" --argjson h "$hj" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.services[$n] = ({image: $i, ports: $p, memory: $m, cpus: ($c | tonumber), hints: $h, created_at: $t}
            + (if $v != "" then {volume: $v} else {} end) + (if $app != "" then {app: $app} else {} end) + (if $pr != "" then {preset: $pr} else {} end) + (if $cmd != "" then {command: $cmd} else {} end))' <<< "$before" | _dk_save
    install -d -m 700 "$DOCKER_ETC" "${DOCKER_ETC}/${name}" || { rm -f "$envfile"; printf '%s\n' "$before" | _dk_save; error "Could not make ${DOCKER_ETC}/${name}"; exit 1; }
    install -m 600 "$envfile" "${DOCKER_ETC}/${name}/.env"; rm -f "$envfile"
    _dk_compose_text "$name" > "${DOCKER_ETC}/${name}/compose.yml"; chmod 600 "${DOCKER_ETC}/${name}/compose.yml"
    [[ -n "$volume" ]] && install -d -m 755 "$DOCKER_DATA" "${DOCKER_DATA}/${name}" "${DOCKER_DATA}/${name}/data"
    step "Starting '${name}' (${image})..."
    local out
    if ! out=$(_dk_compose "$name" up -d --pull missing 2>&1); then
        _dk_compose "$name" down >/dev/null 2>&1 || true
        rm -rf "${DOCKER_ETC:?}/${name}"; [[ -n "$volume" ]] && rmdir "${DOCKER_DATA}/${name}/data" "${DOCKER_DATA}/${name}" 2>/dev/null
        printf '%s\n' "$before" | _dk_save
        error "'${name}' could not be started — nothing is left of it: $(tail -n 3 <<< "$out" | tr '\n' ' ')"; exit 1
    fi
    log_action "DOCKER: service ${name} added (${image}, 127.0.0.1:$(jq -r 'map(.host | tostring) | join(",")' <<< "$pj")${app:+, for ${app}})"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi service added: ${name} on $(hostname)" "A Docker service was added.\n\nName: ${name}\nImage: ${image}\nPorts: $(jq -r 'map("127.0.0.1:\(.host) → \(.container)") | join(", ")' <<< "$pj")${app:+\nFor: ${app}}" docker_service || true
    success "'${name}' is running: $(jq -r 'map("127.0.0.1:\(.host) (its \(.container))") | join(", ")' <<< "$pj") — reachable from this server only"
    [[ "$image" == *:latest ]] && echo -e "  ${DIM}Its image is ${image}: a tag that moves. A version of its own (--tag=, --image=name:1.2.3) changes only when you say so.${NC}"
    if [[ "$(jq 'length' <<< "$hj")" != 0 ]]; then
        echo -e "  For the app's .env$( [[ -n "$app" ]] && echo " (cipi app env ${app})" || true):"
        docker_service_json "$name" true | jq -r '.app_env[] | "    " + .'
    fi
    return 0
}

_dk_list() {
    local rows='[]' n
    while IFS= read -r n; do [[ -n "$n" ]] && rows=$(jq -c --argjson s "$(docker_service_json "$n")" '. + [$s]' <<< "$rows"); done < <(_dk_state | jq -r '.services // {} | keys[]')
    if _dk_is_json "$@"; then
        jq -n --argjson r "$rows" --argjson i "$(docker_installed && echo true || echo false)" --arg v "$(docker --version 2>/dev/null | head -1 || true)" '{installed: $i, version: (if $v == "" then null else $v end), services: $r}'; return 0
    fi
    if ! docker_installed; then echo -e "\n  Docker is not installed: ${CYAN}cipi docker install${NC}\n"; return 0; fi
    echo ""
    [[ "$(jq 'length' <<< "$rows")" == 0 ]] && { echo -e "  No service yet: cipi docker presets, cipi docker add <name> --preset=…\n"; return 0; }
    printf "  %-14s %-12s %-34s %-24s %s\n" "SERVICE" "STATE" "IMAGE" "ON THIS SERVER" "FOR"
    jq -r '.[] | [.name, .status, .image, ([.ports[].address] | join(" ")), (.app // "-")] | @tsv' <<< "$rows" | while IFS=$'\t' read -r n s i p a; do printf "  %-14s %-12s %-34s %-24s %s\n" "$n" "$s" "${i:0:34}" "$p" "$a"; done
    echo ""
}

_dk_show() {
    local name="${1:-}"; shift || true
    _dk_need "$name"
    unset ARG_secrets 2>/dev/null || true; parse_args "$@"
    local j; j=$(docker_service_json "$name" "${ARG_secrets:-false}")
    if _dk_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}${name}${NC} — $(jq -r '.status' <<< "$j")"
    printf "  %-9s %s\n" "Image" "$(jq -r '.image' <<< "$j")" "Ports" "$(jq -r '[.ports[] | "\(.address) → \(.container)"] | join(", ")' <<< "$j") (this server only)" \
        "Limits" "$(jq -r '"\(.memory) of memory, \(.cpus) CPU"' <<< "$j")" "Data" "$(jq -r 'if .volume then "'"${DOCKER_DATA}/${name}/data"' (its \(.volume))" else "none kept: it holds nothing between restarts" end' <<< "$j")" \
        "Env" "$(jq -r 'if (.env | length) == 0 then "none" else (.env | to_entries | map("\(.key)=\(.value)") | join("  ")) end' <<< "$j")"
    [[ "$(jq -r '.app // ""' <<< "$j")" != "" ]] && printf "  %-9s %s\n" "For" "$(jq -r '.app' <<< "$j")"
    if [[ "$(jq '.app_env | length' <<< "$j")" != 0 ]]; then echo "  For the app's .env:"; jq -r '.app_env[] | "    " + .' <<< "$j"; [[ "${ARG_secrets:-}" == true ]] || echo -e "  ${DIM}With their values: cipi docker show ${name} --secrets${NC}"; fi
    echo ""
}

_dk_install() {
    if docker_installed; then info "Docker is installed already ($(docker --version 2>/dev/null | head -1))"; else
        step "Installing Docker from Ubuntu's own packages (docker.io, docker-compose-v2)..."
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q docker.io docker-compose-v2 >/dev/null 2>&1 || { error "Docker could not be installed (apt-get install docker.io docker-compose-v2)"; exit 1; }
    fi
    # Published ports on 127.0.0.1 unless a compose file says otherwise (Cipi's never do); logs capped; containers outlive a restart of the daemon.
    install -d -m 755 "$(dirname "$DOCKER_DAEMON_JSON")"
    local cur='{}'; [[ -s "$DOCKER_DAEMON_JSON" ]] && cur=$(jq -c . "$DOCKER_DAEMON_JSON" 2>/dev/null || echo '{}')
    jq '. + {"ip": "127.0.0.1", "log-driver": "json-file", "log-opts": ((."log-opts" // {}) + {"max-size": "10m", "max-file": "3"}), "live-restore": true, "no-new-privileges": true}' <<< "$cur" > "${DOCKER_DAEMON_JSON}.cipi" \
        && mv -f "${DOCKER_DAEMON_JSON}.cipi" "$DOCKER_DAEMON_JSON"
    systemctl enable --now docker >/dev/null 2>&1 || true
    systemctl restart docker >/dev/null 2>&1 || warn "Docker could not be restarted: systemctl status docker"
    install -d -m 700 "$DOCKER_ETC"; install -d -m 755 "$DOCKER_DATA"
    log_action "DOCKER: installed"
    success "Docker is ready: services publish on 127.0.0.1 only — cipi docker presets"
}

_dk_remove() {
    local name="${1:-}"; shift || true
    _dk_need "$name"
    unset ARG_purge ARG_yes 2>/dev/null || true; parse_args "$@"
    local has_data=false; [[ -d "${DOCKER_DATA}/${name}/data" ]] && has_data=true
    if [[ "${ARG_purge:-}" == true && "$has_data" == true && "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "--purge deletes the data of '${name}' (${DOCKER_DATA}/${name}): --yes to go ahead"; exit 1; }
        confirm "Remove '${name}' and delete its data?" || { info "Left as it is"; return 0; }
    fi
    docker_installed && { _dk_compose "$name" down >/dev/null 2>&1 || docker rm -f "cipi-${name}" >/dev/null 2>&1 || true; }
    rm -rf "${DOCKER_ETC:?}/${name}"
    [[ "${ARG_purge:-}" == true ]] && rm -rf "${DOCKER_DATA:?}/${name}"
    _dk_state | jq -c --arg n "$name" 'del(.services[$n])' | _dk_save
    log_action "DOCKER: service ${name} removed$([[ "${ARG_purge:-}" == true ]] && echo ", its data deleted" || true)"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi service removed: ${name} on $(hostname)" "The Docker service ${name} was removed$([[ "${ARG_purge:-}" == true ]] && echo ", and its data deleted" || echo "; its data, if any, is kept in ${DOCKER_DATA}/${name}")." docker_service || true
    success "'${name}' is removed$( [[ "${ARG_purge:-}" == true ]] && echo ", and its data deleted" || { [[ "$has_data" == true ]] && echo " — its data stays in ${DOCKER_DATA}/${name} (remove --purge deletes it; add ${name} again finds it)"; } || true)"
}

# An app that is deleted: its services stay (they may serve another app), without its name.
docker_unlink_app() {   # <app>
    [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]] || return 0
    local s; s=$(_dk_state); [[ "$(jq --arg a "$1" '[.services // {} | .[] | select(.app == $a)] | length' <<< "$s")" == 0 ]] && return 0
    jq -c --arg a "$1" '.services |= with_entries(if .value.app == $a then .value |= del(.app) else . end)' <<< "$s" | _dk_save
}

docker_command() {
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status|list|ls) _dk_list "$@" ;;
        install) _dk_install ;;
        presets)
            if _dk_is_json "$@"; then _dk_presets | jq -Rnc '[inputs | split("|") | {name: .[0], image: (.[1] + ":" + .[2]), ports: (.[3] | split(",") | map(tonumber)), volume: (if .[4] == "" then null else .[4] end), description: .[5]}]'; return 0; fi
            echo ""; _dk_presets | while IFS='|' read -r n i t p v d _; do printf "  %-11s %-28s %s\n" "$n" "${i}:${t}" "$d"; done
            echo -e "\n  ${DIM}cipi docker add <name> --preset=<preset> [--tag=…] — or any image: --image=vendor/name:tag --port=8080 [--volume=/data]${NC}\n" ;;
        add) _dk_add "$@" ;;
        show) _dk_show "$@" ;;
        start|stop|restart)
            _dk_need "${1:-}"; _dk_need_docker
            if [[ "$sub" == start ]]; then _dk_compose "$1" up -d >/dev/null 2>&1; else _dk_compose "$1" "$sub" >/dev/null 2>&1; fi || { error "'${1}' could not be ${sub}ed: cipi docker logs ${1}"; exit 1; }
            log_action "DOCKER: service ${1} ${sub}"; success "'${1}': ${sub} — $(docker inspect -f '{{.State.Status}}' "cipi-${1}" 2>/dev/null || echo "?")" ;;
        logs)
            _dk_need "${1:-}"; _dk_need_docker
            local name="$1"; shift; unset ARG_lines 2>/dev/null || true; parse_args "$@"
            [[ "${ARG_lines:-100}" =~ ^[0-9]{1,4}$ ]] || { error "--lines is a number"; exit 1; }
            _dk_compose "$name" logs --no-color --tail "${ARG_lines:-100}" 2>&1 ;;
        pull)
            _dk_need "${1:-}"; _dk_need_docker
            step "Pulling the image of '${1}' and starting it again..."
            _dk_compose "$1" pull >/dev/null 2>&1 && _dk_compose "$1" up -d >/dev/null 2>&1 || { error "The image of '${1}' could not be pulled — it runs as before"; exit 1; }
            log_action "DOCKER: service ${1} pulled"; success "'${1}' runs its image as it is published now" ;;
        remove|rm|delete) _dk_remove "$@" ;;
        *) error "Use: cipi docker [status] | install | presets | add <name> … | list | show <name> | start|stop|restart <name> | logs <name> | pull <name> | remove <name> [--purge]"; exit 1 ;;
    esac
}
