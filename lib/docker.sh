#!/bin/bash
#############################################
# Cipi — auxiliary services in Docker, beside the apps
#
#   cipi docker [status] [--json]
#   cipi docker install
#   cipi docker presets [--json]
#   cipi docker add <name> --preset=<preset> [--tag=<tag>] | --image=<image:tag> --port=<port>[,<port>…]
#                   [--volume=<path in the container>] [--env=KEY=VALUE]… [--memory=512m] [--cpus=1] [--app=<app>] [--command='…']
#   cipi docker add <name> --git=<repository> [--branch=<branch>] [--path=<compose file or folder in it>]
#                   | --compose=<compose file or folder on this server> | --compose=- (the file on standard input)
#                   [--env=KEY=VALUE]… [--memory=512m] [--cpus=1] [--app=<app>]          a Compose project
#   cipi docker stage <name> [--json]        a compose file on standard input, checked and kept for add --compose=staged
#   cipi docker key <name> [--json]          the deploy key a project's Git repository is read with
#   cipi docker login <registry> --username=<user>   (the password or token on standard input) | logout <registry>
#   cipi docker list [--json]
#   cipi docker show <name> [--json]
#   cipi docker start|stop|restart <name>
#   cipi docker logs <name> [--lines=100]
#   cipi docker pull <name>                  the images again (a project: its repository again, checked again)
#   cipi docker remove <name> [--purge] [--yes]
#
# What an app needs beside itself and Cipi does not run natively: a mail
# catcher for staging, a PDF engine, a message broker, a document database,
# anything that ships as an image — or a whole Compose project of your own.
# A service is one container with a compose file of its own
# (/opt/cipi/docker/<name>) and one folder for its data
# (/var/lib/cipi/docker/<name>/data). A project is the containers of a
# compose file, from a Git repository or a file: its folder is
# /var/lib/cipi/docker/<name>/project, and the compose file Cipi runs is the
# project's, read by Compose and checked first (see _dk_project_check).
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
#   - a project's compose file is read by Compose as the user nobody (a file
#     of the server it names — an env_file, a secret — is read with nobody's
#     rights, never root's), then checked: what a service may set is a list
#     (no privileged, no capabilities added, no device, no host network, pid
#     or ipc, nothing mounted from outside its own folder, no network or
#     volume of another project, no build that reaches past its folder or the
#     host's SSH agent), and to every container Cipi adds the same limits and
#     the 127.0.0.1 ports as to a service. What is refused is said, line by
#     line; nothing runs until the whole file is taken.
#   - private images: cipi docker login keeps the registry's credentials in
#     root's Docker configuration; the password comes on standard input.
# The apps themselves stay as they are: PHP-FPM, Node, binaries, under nginx.
#############################################

[[ -z "${DOCKER_ETC:-}" ]]    && readonly DOCKER_ETC="/opt/cipi/docker"
[[ -z "${DOCKER_DATA:-}" ]]   && readonly DOCKER_DATA="/var/lib/cipi/docker"
[[ -z "${DOCKER_DAEMON_JSON:-}" ]] && readonly DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
[[ -z "${DOCKER_PORT_FROM:-}" ]] && readonly DOCKER_PORT_FROM=20100
[[ -z "${DOCKER_PORT_TO:-}" ]]   && readonly DOCKER_PORT_TO=20999
[[ -z "${DOCKER_KEYS:-}" ]]      && readonly DOCKER_KEYS="${DOCKER_ETC}/.keys"
[[ -z "${DOCKER_STAGED:-}" ]]    && readonly DOCKER_STAGED="${DOCKER_ETC}/.staged"
# Root's Docker configuration, where `docker login` keeps a registry's credentials: the same from the shell
# and through sudo, whatever HOME the caller had.
export DOCKER_CONFIG="${CIPI_DOCKER_CONFIG:-${DOCKER_CONFIG:-/root/.docker}}"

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
    local n="$1" secrets="${2:-false}" s status envj='{}' f="${DOCKER_ETC}/${1}/.env" states='[]'
    s=$(_dk_state | jq -c --arg n "$n" '.services[$n]')
    status=$(_dk_status "$n")
    [[ "$(jq -r '.kind // ""' <<< "$s")" == project ]] && states=$(_dk_project_states "$n")
    [[ -f "$f" ]] && envj=$(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$f" 2>/dev/null | jq -Rnc '[inputs | capture("^(?<k>[^=]+)=(?<v>.*)$")] | map({(.k): .v}) | add // {}')
    jq -n --arg n "$n" --argjson s "$s" --arg st "${status:-not created}" --argjson e "$envj" --argjson sec "$([[ "$secrets" == true ]] && echo true || echo false)" \
        --argjson states "$states" --arg folder "$(_dk_project_dir "$n")" '
        ($s.hints // []) as $h
        | (if $s.kind == "project" then "project" elif $s.preset then "preset" else "image" end) as $kind
        | {name: $n, kind: $kind, status: $st, image: ($s.image // null), preset: ($s.preset // null), app: ($s.app // null),
           ports: [$s.ports[] | {container, host, address: "127.0.0.1:\(.host)"} + (if .service then {service, protocol: (.protocol // "tcp")} else {} end)],
           volume: ($s.volume // null), memory: $s.memory, cpus: $s.cpus, command: ($s.command // null),
           env: (if $sec then $e else ($e | map_values("•••")) end), created_at: $s.created_at,
           app_env: [$h[] | . as $line | reduce ($e | to_entries[]) as $kv ($line; gsub("@" + $kv.key + "@"; if $sec then $kv.value else "•••" end))]}
        + (if $kind == "project" then {source: $s.source, folder: $folder, updated_at: ($s.updated_at // null),
              containers: [$s.containers[] | .service as $c | . + {status: ($states | map(select(.service == $c)) | .[0].status // "not created")}]} else {} end)'
}

_dk_add() {
    local name="" a; local -a envs=()
    for a in "$@"; do case "$a" in --env=*) envs+=("${a#--env=}") ;; --*) ;; *) [[ -z "$name" ]] && name="$a" ;; esac; done
    unset ARG_preset ARG_tag ARG_image ARG_port ARG_volume ARG_memory ARG_cpus ARG_app ARG_command ARG_git ARG_branch ARG_path ARG_compose 2>/dev/null || true; parse_args "$@"
    _dk_need_docker
    # A preset, an image of one's own, a Compose project: from the panel too. The compose file Cipi writes for an image
    # keeps it to its own folder, 127.0.0.1 and its limits whatever the image is; a project's file is checked line by line.
    if [[ -n "${ARG_git:-}${ARG_compose:-}" ]]; then
        [[ -z "${ARG_preset:-}${ARG_image:-}${ARG_port:-}${ARG_volume:-}${ARG_command:-}${ARG_tag:-}" ]] || { error "A project brings its images, ports and volumes in its compose file: --git or --compose, without --preset, --image, --port, --volume, --command or --tag"; exit 1; }
        _dk_project_add "$name" "${envs[@]+"${envs[@]}"}"; return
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

# ── Compose projects ─────────────────────────────────────────
# A project's folder (its Git checkout, or the files it came with) and what Cipi
# makes of its compose file: read by Compose as nobody, checked, its ports on
# 127.0.0.1, its limits — then written to /opt/cipi/docker/<name>/compose.yml.

_dk_project_dir() { echo "${DOCKER_DATA}/${1}/project"; }
_dk_kind() { _dk_state | jq -r --arg n "$1" '.services[$n] | if . == null then "" elif .kind == "project" then "project" elif .preset then "preset" else "image" end'; }
_dk_git_ok() {
    [[ "${1:-}" != *..* && "${1:-}" != *' '* ]] || return 1
    [[ "$1" =~ ^https://[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?/[A-Za-z0-9._~/-]{1,300}$ \
        || "$1" =~ ^git@[A-Za-z0-9.-]{1,253}:[A-Za-z0-9._~/-]{1,300}$ \
        || "$1" =~ ^ssh://git@[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?/[A-Za-z0-9._~/-]{1,300}$ ]]
}
_dk_git_ssh() { [[ "${1:-}" == git@* || "${1:-}" == ssh://* ]]; }
_dk_ref_ok() { [[ "${1:-}" =~ ^[A-Za-z0-9._/-]{1,100}$ && "$1" != -* && "$1" != *..* && "$1" != */ && "$1" != /* ]]; }
_dk_relpath_ok() { [[ "${1:-}" =~ ^[A-Za-z0-9._/-]{1,200}$ && "$1" != /* && "$1" != -* && "$1" != *..* ]]; }
_dk_registry_ok() { [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?(:[0-9]{1,5})?$ ]]; }

# The compose file of a folder: the one named, or compose.yml, compose.yaml, docker-compose.yml, docker-compose.yaml in it.
# A regular file of the folder, never a link out of it. Printed relative to the folder.
_dk_find_compose() {   # <folder> [<file or folder in it>]
    local dir="$1" p="${2:-}" f c="" real
    if [[ -n "$p" && -f "${dir}/${p}" && ! -L "${dir}/${p}" ]]; then c="$p"
    else
        for f in compose.yml compose.yaml docker-compose.yml docker-compose.yaml; do
            [[ -f "${dir}/${p:+${p}/}${f}" && ! -L "${dir}/${p:+${p}/}${f}" ]] && { c="${p:+${p}/}${f}"; break; }
        done
    fi
    [[ -n "$c" ]] || return 1
    real=$(realpath -e "${dir}/${c}" 2>/dev/null) && [[ "$real" == "$(realpath -e "$dir")"/* ]] || return 1
    echo "$c"
}

# The deploy key a project's repository is read with: made once, kept until the project is purged.
_dk_key_make() {   # <name>
    install -d -m 700 "$DOCKER_ETC" "$DOCKER_KEYS" || return 1
    [[ -f "${DOCKER_KEYS}/${1}" ]] && return 0
    ssh-keygen -q -t ed25519 -N '' -C "cipi-docker-${1}@$(hostname -s 2>/dev/null || hostname)" -f "${DOCKER_KEYS}/${1}" >/dev/null 2>&1
}
_dk_git() {   # <name> <git arguments…> — with the project's deploy key for an SSH address, never a prompt, never a hook
    local n="$1"; shift
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false SSH_ASKPASS=/bin/false \
        GIT_SSH_COMMAND="ssh -i ${DOCKER_KEYS}/${n} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=${DOCKER_KEYS}/known_hosts" \
        git -c protocol.file.allow=never -c protocol.ext.allow=never -c core.hooksPath=/dev/null "$@"
}
_dk_git_fetch() {   # <name> <repository> <branch> <folder> — a checkout of the branch; files Git does not track stay
    local n="$1" url="$2" br="$3" dir="$4"
    if [[ -d "${dir}/.git" ]]; then
        _dk_git "$n" -C "$dir" remote set-url origin "$url" 2>&1 \
            && _dk_git "$n" -C "$dir" fetch -q --depth 1 origin "${br:-HEAD}" 2>&1 \
            && _dk_git "$n" -C "$dir" reset -q --hard FETCH_HEAD 2>&1
    else
        _dk_git "$n" clone -q --depth 1 --no-recurse-submodules ${br:+--branch "$br"} -- "$url" "$dir" 2>&1
    fi
}

# The files Compose reads, copied for it to a folder only nobody's group can read: not .git, not a file over 1 MB,
# not the folders the project's containers already mount (their data).
_dk_project_copy() {   # <project folder> <to> <compose file, relative> [<the compose file it runs, JSON>]
    local dir="$1" to="$2" rel="$3" prev="${4:-}" root p r
    root=$(realpath -e "$dir") || return 1
    local -a prune=(-path ./.git)
    if [[ -n "$prev" ]]; then
        while IFS= read -r p; do
            [[ "$p" == "$root"/* && -d "$p" && ! -L "$p" ]] || continue
            r="./${p#"$root"/}"
            [[ "./${rel}" == "$r"/* ]] && continue
            prune+=(-o -path "$(printf '%s' "$r" | sed 's/[][*?\\]/\\&/g')")
        done < <(jq -r '.services // {} | .[] | (.volumes // [])[] | select(.type == "bind") | .source' <<< "$prev" 2>/dev/null)
    fi
    (cd "$dir" && find . \( "${prune[@]}" \) -prune -o \( -type f -size -1025k -o -type l \) -print0 | tar --null -T - -cf -) | tar -xf - -C "$to"
}

# Read by Compose as nobody: a file of the server the compose file names (an env_file, an include) is read with
# nobody's rights, never root's.
_dk_project_config() {   # <name> <project folder> <compose file, relative> [<env file>] [<the compose file it runs>] → Compose's reading, JSON, the project's paths
    local n="$1" dir="$2" rel="$3" envf="${4:-}" prev="${5:-}" tmp grp out rc cdir real
    real=$(realpath -m "$dir")
    grp=$(id -gn nobody 2>/dev/null) || { echo "there is no user nobody to read the file with" >&2; return 1; }
    tmp=$(mktemp -d /tmp/cipi-docker-check.XXXXXX) || return 1
    mkdir -p "${tmp:?}/p" "${tmp:?}/home"
    if ! _dk_project_copy "$dir" "${tmp}/p" "$rel" "$prev"; then rm -rf "${tmp:?}"; echo "the project could not be copied to be read" >&2; return 1; fi
    cdir="${tmp}/p/$(dirname "$rel")"
    local -a ef=()
    [[ -f "${cdir}/.env" ]] && ef+=(--env-file "${cdir}/.env")
    if [[ -n "$envf" && -s "$envf" ]]; then cp "$envf" "${tmp}/given.env"; ef+=(--env-file "${tmp}/given.env"); fi
    chown -R "root:${grp}" "$tmp" && chmod -R g+rX,o-rwx "$tmp" && chown "nobody:${grp}" "${tmp}/home" && chmod 700 "${tmp}/home"
    out=$(cd / && runuser -u nobody -- env -i PATH="$PATH" HOME="${tmp}/home" DOCKER_CONFIG="${tmp}/home" \
        docker compose -p "cipi-${n}" --project-directory "$cdir" "${ef[@]+"${ef[@]}"}" -f "${tmp}/p/${rel}" config --format json 2>&1); rc=$?
    if (( rc != 0 )); then
        awk -v t="${tmp}/p" -v r="$real" '{ while ((i = index($0, t)) > 0) $0 = substr($0, 1, i - 1) r substr($0, i + length(t)); print }' <<< "$out" | grep -v '^\s*$' | tail -n 4 >&2
        rm -rf "${tmp:?}"; return 1
    fi
    rm -rf "${tmp:?}"
    jq -c --arg t "${tmp}/p" --arg r "$real" 'walk(if type == "string" and (. == $t or startswith($t + "/")) then $r + .[($t | length):] else . end)' <<< "$out"
}

# What a project's file may hold. The keys of a service are a list: a key that is not on it is refused, so a key
# Compose adds one day is refused until it is looked at. Out: {errors: [...], compose: {...}} — the compose file Cipi
# runs, its ports still to be placed.
read -r -d '' _DK_POLICY <<'JQ' || true
def inside($p): . == $p or startswith($p + "/");
def keys_not($ok): keys[] | select(startswith("x-") | not) | select(. as $k | $ok | index($k) | not);
def path_in($ctx): if startswith("/") then . else $ctx + "/" + . end;
["annotations", "attach", "build", "cap_drop", "command", "configs", "container_name", "cpu_count", "cpu_percent", "cpu_period", "cpu_quota",
 "cpu_shares", "cpus", "cpuset", "depends_on", "deploy", "develop", "dns", "dns_opt", "dns_search", "domainname", "entrypoint", "environment",
 "expose", "extra_hosts", "group_add", "healthcheck", "hostname", "image", "init", "ipc", "labels", "links", "logging", "mac_address",
 "mem_limit", "mem_reservation", "mem_swappiness", "memswap_limit", "networks", "network_mode", "oom_score_adj", "pids_limit", "platform",
 "ports", "post_start", "pre_stop", "privileged", "profiles", "pull_policy", "read_only", "restart", "scale", "secrets", "security_opt",
 "shm_size", "stdin_open", "stop_grace_period", "stop_signal", "tmpfs", "tty", "ulimits", "user", "volumes", "volumes_from", "working_dir"] as $service_keys
| ["context", "dockerfile", "dockerfile_inline", "args", "target", "labels", "no_cache", "pull", "shm_size", "extra_hosts", "platforms"] as $build_keys
| . as $c
| ($c.services // {}) as $svcs
| [
    ($c | keys_not(["name", "services", "networks", "volumes", "secrets", "configs"]) | "the file's \(.): not taken"),
    ($svcs | to_entries[] | .key as $s | .value as $v | (
        ($v | keys_not($service_keys) | "\($s): \(.) — not taken"),
        (if $v.privileged == true then "\($s): privileged — never" else empty end),
        ((($v.post_start // []) + ($v.pre_stop // []))[] | select(.privileged == true) | "\($s): a privileged hook — never"),
        (($v.security_opt // [])[] | select(test("^no-new-privileges(:true)?$") | not) | "\($s): security_opt \(.) — only no-new-privileges"),
        (if $v.network_mode == null or $v.network_mode == "none" or ($v.network_mode | startswith("service:")) then empty
            else "\($s): network_mode \($v.network_mode) — the project's own networks only" end),
        (if ($v.ipc // "") | test("^(host|container:)") then "\($s): ipc \($v.ipc) — not the server's, not another container's" else empty end),
        (if ($v.oom_score_adj // 0) < 0 then "\($s): oom_score_adj below 0 — not taken" else empty end),
        (($v.volumes_from // [])[] | select(startswith("container:")) | "\($s): volumes_from \(.) — a container of another project"),
        (($v.volumes // [])[] | if .type == "bind" then (if (.source // "") | inside($P) then empty
                else "\($s): \(.source) — a folder of the server: a project mounts its own folders (./data) or its volumes" end)
            elif .type == "volume" or .type == "tmpfs" then empty
            else "\($s): a volume of type \(.type) — not taken" end),
        (($v.ports // [])[] | if (.target | type) != "number" or ((.published // "") | tostring | contains("-")) then "\($s): a range of ports — one port each" else empty end),
        (if ($v.deploy.resources.reservations.devices // null) != null then "\($s): devices — never" else empty end),
        (if $v.build == null then empty else
            (($v.build | keys_not($build_keys)) | "\($s): build.\(.) — not taken"),
            (($v.build.context // $P) as $ctx | (
                (if $ctx | inside($P) then empty else "\($s): build.context \($ctx) — outside the project's folder" end),
                (if $v.build.dockerfile == null or ($v.build.dockerfile | path_in($ctx) | inside($P)) then empty
                    else "\($s): build.dockerfile \($v.build.dockerfile) — outside the project's folder" end)))
        end)
    )),
    (($c.networks // {}) | to_entries[] | .key as $k | .value as $n | (
        ($n // {} | keys_not(["name", "driver", "ipam", "internal", "attachable", "enable_ipv6", "labels"]) | "network \($k): \(.) — not taken"),
        (if ($n.driver // "bridge") != "bridge" then "network \($k): driver \($n.driver) — bridge only" else empty end),
        (if ($n.name // "") | startswith("cipi-" + $name + "_") then empty else "network \($k): \($n.name) — a network of another project" end)
    )),
    (($c.volumes // {}) | to_entries[] | .key as $k | .value as $v | (
        ($v // {} | keys_not(["name", "driver", "labels"]) | "volume \($k): \(.) — not taken"),
        (if ($v.driver // "local") != "local" then "volume \($k): driver \($v.driver) — local only" else empty end),
        (if ($v.name // "") | startswith("cipi-" + $name + "_") then empty else "volume \($k): \($v.name) — a volume of another project" end)
    )),
    ((($c.secrets // {}) | to_entries[] | {kind: "secret", key, value}), (($c.configs // {}) | to_entries[] | {kind: "config", key, value})
        | .kind as $t | .key as $k | .value as $v | (
        ($v // {} | keys_not(["name", "file", "content"]) | "\($t) \($k): \(.) — not taken"),
        (if $v.file == null or ($v.file | inside($P)) then empty else "\($t) \($k): \($v.file) — a file of the server" end)
    ))
  ] as $errors
| {errors: $errors, compose: ($c
    | with_entries(select(.key | startswith("x-") | not))
    | .name = ("cipi-" + $name)
    | .services |= with_entries(.key as $s | .value |= (
        del(.container_name, .develop, .profiles)
        | (if .environment != null then .environment |= with_entries(select(.value != null)) else . end)
        | (if .build.args != null then .build.args |= with_entries(select(.value != null)) else . end)
        | .restart = (.restart // "unless-stopped")
        | (if .mem_limit == null and (.deploy.resources.limits.memory // null) == null then .mem_limit = $mem else . end)
        | (if .cpus == null and (.deploy.resources.limits.cpus // null) == null then .cpus = ($cpus | tonumber) else . end)
        | (if (.deploy.resources.limits.pids // null) == null then .pids_limit = ((.pids_limit // 512) | if . < 1 or . > 4096 then 512 else . end) else . end)
        | .security_opt = ["no-new-privileges:true"]
        | .logging = {driver: "json-file", options: {"max-size": "10m", "max-file": "3"}}
        | .labels = ((.labels // {}) + {"sh.cipi.service": $name})
        | (if .build != null then .image = ("cipi-" + $name + "-" + $s + ":local") else . end)
      )))}
JQ

# A link in the project that points out of it: Docker follows it when it mounts, Compose when it reads a secret,
# the builder when it reads the Dockerfile.
_dk_project_links_out() {   # <project folder> <Compose's reading> — the paths that leave the folder, one a line
    local dir="$1" root p real
    root=$(realpath -m "$dir") || return 0
    while IFS= read -r p; do
        [[ -z "$p" ]] && continue
        real=$(realpath -m "$p" 2>/dev/null) || { echo "$p"; continue; }
        [[ "$real" == "$root" || "$real" == "$root"/* ]] || echo "$p"
    done < <(jq -r '(.services // {} | .[] | (.volumes // [])[] | select(.type == "bind") | .source),
        (.services // {} | .[] | .build // empty | .context, (if .dockerfile == null then empty elif (.dockerfile | startswith("/")) then .dockerfile else .context + "/" + .dockerfile end)),
        ((.secrets // {}), (.configs // {}) | .[] | .file // empty)' <<< "$2")
}

# The ports: each port a container publishes gets one of Cipi's, on 127.0.0.1 — the one it had, on an update.
_dk_project_ports() {   # <name> <compose JSON> [<ports it held: [{service, container, protocol, host}]>] → {compose, ports}
    local n="$1" c="$2" held="${3:-[]}" taken rows='[]' s t pr h
    taken=$(_dk_state | jq -r --arg n "$n" '.services // {} | to_entries[] | select(.key != $n) | .value.ports[] | .host')
    while IFS=$'\t' read -r s t pr; do
        [[ -z "$s" ]] && continue
        [[ "$(jq --arg s "$s" --argjson t "$t" --arg p "$pr" 'any(.[]; .service == $s and .container == $t and .protocol == $p)' <<< "$rows")" == true ]] && continue
        h=$(jq -r --arg s "$s" --argjson t "$t" --arg p "$pr" 'map(select(.service == $s and .container == $t and (.protocol // "tcp") == $p)) | .[0].host // empty' <<< "$held")
        if [[ -z "$h" ]] || grep -qx "$h" <<< "$taken"; then
            h=$(_dk_free_port "$taken") || { echo "no free port left for services (${DOCKER_PORT_FROM}–${DOCKER_PORT_TO})" >&2; return 1; }
        fi
        taken+=$'\n'"$h"
        rows=$(jq -c --arg s "$s" --argjson t "$t" --arg p "$pr" --argjson h "$h" '. + [{service: $s, container: $t, protocol: $p, host: $h}]' <<< "$rows")
    done < <(jq -r '.services // {} | to_entries[] | .key as $s | (.value.ports // [])[] | [$s, (.target | tostring), (.protocol // "tcp")] | @tsv' <<< "$c")
    jq -c --argjson r "$rows" '{ports: $r, compose: (.services |= with_entries(.key as $s | .value |= (if .ports == null then . else
        .ports = ([.ports[] | . as $p | ($r | map(select(.service == $s and .container == $p.target and .protocol == ($p.protocol // "tcp"))) | .[0]) as $m
            | {mode: "ingress", host_ip: "127.0.0.1", target: $p.target, published: ($m.host | tostring), protocol: ($p.protocol // "tcp")}] | unique_by(.target, .protocol)) end)))}' <<< "$c"
}

# The whole check: Compose's reading, the list, the links, the ports. Out: {compose, ports, containers}; why not, on
# standard error, one reason a line.
_dk_project_check() {   # <name> <project folder> <compose file, relative> [<ports it held>] [<env file>] [<the compose file it runs>]
    local n="$1" dir="$2" rel="$3" held="${4:-[]}" envf="${5:-}" prev="${6:-}" cfg checked errs out
    cfg=$(_dk_project_config "$n" "$dir" "$rel" "$envf" "$prev") || return 1
    checked=$(jq -c --arg name "$n" --arg P "$(realpath -m "$dir")" --arg mem "${ARG_memory:-512m}" --arg cpus "${ARG_cpus:-1}" "$_DK_POLICY" <<< "$cfg") \
        || { echo "the file could not be checked" >&2; return 1; }
    errs=$(jq -r '.errors[]' <<< "$checked")
    out=$(_dk_project_links_out "$dir" "$cfg"); [[ -n "$out" ]] && errs+=$'\n'"$(sed 's/^/a link out of the project: /' <<< "$out")"
    [[ "$(jq '.compose.services // {} | length' <<< "$checked")" != 0 ]] || errs+=$'\n'"no service in the file"
    errs=$(grep -v '^\s*$' <<< "$errs" || true)
    if [[ -n "$errs" ]]; then sed 's/^/  - /' <<< "$errs" >&2; return 1; fi
    out=$(_dk_project_ports "$n" "$(jq -c '.compose' <<< "$checked")" "$held") || return 1
    jq -c '. + {containers: [.compose.services | to_entries[] | {service: .key, image: (if .value.build != null then null else .value.image end), build: (.value.build != null)}]}' <<< "$out"
}

_dk_project_write() {   # <name> <compose JSON> — the file Cipi runs
    install -d -m 700 "$DOCKER_ETC" "${DOCKER_ETC}/${1}" || return 1
    { echo "# Managed by Cipi (cipi docker) from the project's own compose file, checked — rewritten by cipi docker pull, do not edit."
      jq . <<< "$2"; } > "${DOCKER_ETC}/${1}/compose.yml.new" && chmod 600 "${DOCKER_ETC}/${1}/compose.yml.new" && mv -f "${DOCKER_ETC}/${1}/compose.yml.new" "${DOCKER_ETC}/${1}/compose.yml"
}
_dk_project_running() { grep -v '^#' "${DOCKER_ETC}/${1}/compose.yml" 2>/dev/null | jq -c . 2>/dev/null || true; }

# The values given with --env: the project's compose file reads them as ${NAME}. Kept in /opt/cipi/docker/<name>/.env;
# a value given again replaces its key.
_dk_env_write() {   # <file> <KEY=VALUE…>
    local f="$1" kv k v; shift
    [[ $# -gt 0 ]] || return 0
    touch "$f" && chmod 600 "$f" || return 1
    for kv in "$@"; do
        k="${kv%%=*}"; v="${kv#*=}"
        [[ "$kv" == *=* && "$k" =~ ^[A-Za-z_][A-Za-z0-9_]{0,63}$ && "$v" != *$'\n'* ]] || { error "--env is KEY=VALUE on one line: --env=TZ=Europe/Rome"; return 1; }
        { grep -v "^${k}=" "$f" 2>/dev/null; printf '%s=%s\n' "$k" "$v"; } > "${f}.w" && mv -f "${f}.w" "$f" && chmod 600 "$f"
    done
}

_dk_project_add() {   # <name> [KEY=VALUE…]
    local name="$1"; shift
    _dk_name_ok "$name" || { error "A project's name is lower-case letters, digits and -, 3 to 32 characters: cipi docker add analytics --git=https://github.com/…"; exit 1; }
    _dk_has "$name" && { error "There is a service '${name}' already — cipi docker show ${name}"; exit 1; }
    local mem="${ARG_memory:-512m}" cpus="${ARG_cpus:-1}" app="${ARG_app:-}" url="${ARG_git:-}" br="${ARG_branch:-}" path="${ARG_path:-}" from="${ARG_compose:-}"
    [[ "$mem" =~ ^[1-9][0-9]{0,4}[mg]$ ]] || { error "--memory is megabytes or gigabytes for each container that sets none: 256m, 1g"; exit 1; }
    [[ "$cpus" =~ ^[0-9]{1,2}(\.[0-9]{1,2})?$ ]] && awk -v c="$cpus" 'BEGIN { exit !(c >= 0.1 && c <= 64) }' || { error "--cpus is how many CPUs each container that sets none may use: 0.5, 1, 2"; exit 1; }
    [[ -z "$app" ]] || { [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$app"; } || { error "App '${app}' not found"; exit 1; }
    if [[ -n "$url" ]]; then
        [[ -z "$from" ]] || { error "A project comes from --git or from --compose, not both"; exit 1; }
        _dk_git_ok "$url" || { error "--git is the repository's address: https://github.com/org/repo.git, or git@github.com:org/repo.git (read with its deploy key: cipi docker key ${name})"; exit 1; }
        [[ -z "$br" ]] || _dk_ref_ok "$br" || { error "--branch is a branch or a tag of the repository"; exit 1; }
        [[ -z "$path" ]] || _dk_relpath_ok "$path" || { error "--path is the compose file, or its folder, in the repository: deploy/compose.yml"; exit 1; }
    else
        [[ -z "$br$path" ]] || { error "--branch and --path are for a project from Git (--git=)"; exit 1; }
        # A file or a folder of the server is chosen at the server's shell; the panel sends its file first (cipi docker stage).
        if [[ "${SUDO_USER:-}" == "www-data" && "$from" != staged ]]; then error "From the panel a compose file is sent first (cipi docker stage), then added with --compose=staged — or the project comes from Git"; exit 1; fi
    fi
    local base="${DOCKER_DATA}/${name}" dir had_base=false had_dir=false
    dir=$(_dk_project_dir "$name")
    [[ -d "$base" ]] && had_base=true; [[ -d "$dir" ]] && had_dir=true
    if [[ "$had_dir" == true && -n "$url" && ! -d "${dir}/.git" ]]; then error "${dir} is the folder of an earlier '${name}' that did not come from Git: another name, or cipi docker remove ${name} --purge"; exit 1; fi
    _dk_undo() {
        rm -rf "${DOCKER_ETC:?}/${name:?}"
        if [[ "$had_base" != true ]]; then rm -rf "${DOCKER_DATA:?}/${name:?}"; elif [[ "$had_dir" != true ]]; then rm -rf "${DOCKER_DATA:?}/${name:?}/project"; fi
    }
    install -d -m 755 "$DOCKER_DATA"; install -d -m 700 "$base"
    install -d -m 700 "$DOCKER_ETC" "${DOCKER_ETC}/${name}"
    local rel out src
    if [[ -n "$url" ]]; then
        if _dk_git_ssh "$url"; then _dk_key_make "$name" || { _dk_undo; error "The deploy key could not be made"; exit 1; }; fi
        step "Reading ${url}${br:+ (${br})}..."
        if ! out=$(_dk_git_fetch "$name" "$url" "$br" "$dir"); then
            _dk_undo
            error "The repository could not be read: $(grep -v '^\s*$' <<< "$out" | tail -n 2 | tr '\n' ' ')"
            if _dk_git_ssh "$url"; then
                echo -e "  Its deploy key — on GitHub: the repository → Settings → Deploy keys → Add (read access is enough):\n"
                echo "  $(cat "${DOCKER_KEYS}/${name}.pub")"
                echo -e "\n  ${DIM}Then the same command again.${NC}"
            fi
            exit 1
        fi
        rel=$(_dk_find_compose "$dir" "$path") || { _dk_undo; error "No compose file in the repository${path:+ at ${path}} (compose.yml, compose.yaml, docker-compose.yml): --path=<its folder or the file>"; exit 1; }
    else
        install -d -m 700 "$dir"
        case "$from" in
            staged)
                [[ -f "${DOCKER_STAGED}/${name}.yml" ]] || { _dk_undo; error "No compose file was sent for '${name}': cipi docker stage ${name} < compose.yml"; exit 1; }
                install -m 600 "${DOCKER_STAGED}/${name}.yml" "${dir}/compose.yml"; rel=compose.yml ;;
            -)
                head -c 262145 > "${dir}/compose.yml"; chmod 600 "${dir}/compose.yml"
                (( $(wc -c < "${dir}/compose.yml") <= 262144 )) || { _dk_undo; error "A compose file is 256 KB at most"; exit 1; }
                [[ -s "${dir}/compose.yml" ]] || { _dk_undo; error "Nothing came on standard input: cipi docker add ${name} --compose=- < compose.yml"; exit 1; }
                rel=compose.yml ;;
            *)
                src=$(realpath -e "$from" 2>/dev/null) || { _dk_undo; error "--compose: ${from} is not here"; exit 1; }
                if [[ -d "$src" ]]; then rel=$(_dk_find_compose "$src") || { _dk_undo; error "No compose file in ${src} (compose.yml, compose.yaml, docker-compose.yml)"; exit 1; }
                else rel=$(basename "$src"); src=$(dirname "$src"); fi
                case "$src" in /|/root|/home|/etc|/var|/usr|/opt|/tmp|/srv|/boot|/var/lib|/var/www) _dk_undo; error "--compose: ${src} is copied whole as the project's folder — the folder of the project, not ${src}"; exit 1 ;; esac
                step "Copying ${src} (the project's folder)..."
                cp -a "${src}/." "${dir}/" || { _dk_undo; error "${src} could not be copied"; exit 1; } ;;
        esac
    fi
    _dk_env_write "${DOCKER_ETC}/${name}/.env" "$@" || { _dk_undo; exit 1; }
    step "Checking ${rel}..."
    local plan
    if ! plan=$(_dk_project_check "$name" "$dir" "$rel" '[]' "${DOCKER_ETC}/${name}/.env"); then _dk_undo; error "'${name}' is not added — what its compose file asks is above"; exit 1; fi
    local before srcj; before=$(_dk_state)
    _dk_project_write "$name" "$(jq -c '.compose' <<< "$plan")" || { _dk_undo; error "Could not write ${DOCKER_ETC}/${name}/compose.yml"; exit 1; }
    if [[ -n "$url" ]]; then srcj=$(jq -nc --arg u "$url" --arg b "$br" --arg f "$rel" '{type: "git", url: $u, file: $f} + (if $b != "" then {branch: $b} else {} end)')
    else srcj=$(jq -nc --arg f "$rel" --arg from "$(if [[ "$from" == staged || "$from" == - ]]; then echo ""; else echo "${src}"; fi)" '{type: "compose", file: $f} + (if $from != "" then {from: $from} else {} end)'); fi
    jq -c --arg n "$name" --argjson src "$srcj" --argjson p "$plan" --arg m "$mem" --arg c "$cpus" --arg app "$app" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.services[$n] = ({kind: "project", source: $src, containers: $p.containers, ports: $p.ports, memory: $m, cpus: ($c | tonumber), hints: [], created_at: $t}
            + (if $app != "" then {app: $app} else {} end))' <<< "$before" | _dk_save
    step "Starting '${name}': $(jq -r '[.containers[] | .service + " (" + (if .build then "built here" else .image end) + ")"] | join(", ")' <<< "$plan")..."
    if ! out=$(_dk_compose "$name" up -d --pull missing --build --remove-orphans 2>&1); then
        _dk_compose "$name" down --remove-orphans >/dev/null 2>&1 || true
        printf '%s\n' "$before" | _dk_save; _dk_undo
        error "'${name}' could not be started — nothing is left of it$([[ "$had_dir" == true ]] && echo " but its folder" || true): $(grep -v '^\s*$' <<< "$out" | tail -n 3 | tr '\n' ' ')"; exit 1
    fi
    [[ "$from" == staged ]] && rm -f "${DOCKER_STAGED:?}/${name:?}.yml"
    local list ports
    list=$(jq -r '[.containers[].service] | join(", ")' <<< "$plan")
    ports=$(jq -r '.ports | map("\(.service) 127.0.0.1:\(.host) → \(.container)\(if .protocol == "udp" then "/udp" else "" end)") | join(", ")' <<< "$plan")
    log_action "DOCKER: project ${name} added (${url:-a compose file}: ${list})"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi project added: ${name} on $(hostname)" "A Docker Compose project was added.\n\nName: ${name}\nFrom: ${url:-a compose file}\nContainers: ${list}\nPorts: ${ports:-none}${app:+\nFor: ${app}}" docker_service || true
    success "'${name}' is running: ${list}${ports:+ — ${ports}, reachable from this server only}"
    return 0
}

# A compose file sent before it is added (the panel): checked now, kept for `add --compose=staged`.
_dk_stage() {   # <name> [--env=KEY=VALUE]… [--json] — the file on standard input
    local name="" a; local -a envs=()
    for a in "$@"; do case "$a" in --env=*) envs+=("${a#--env=}") ;; --*) ;; *) [[ -z "$name" ]] && name="$a" ;; esac; done
    _dk_name_ok "$name" || { error "A project's name is lower-case letters, digits and -, 3 to 32 characters"; exit 1; }
    _dk_has "$name" && { error "There is a service '${name}' already — cipi docker show ${name}"; exit 1; }
    _dk_need_docker
    local tmp; tmp=$(mktemp -d /tmp/cipi-docker-stage.XXXXXX) || exit 1; chmod 700 "$tmp"; mkdir "${tmp}/p"
    head -c 262145 > "${tmp}/p/compose.yml"
    (( $(wc -c < "${tmp}/p/compose.yml") <= 262144 )) || { rm -rf "${tmp:?}"; error "A compose file is 256 KB at most"; exit 1; }
    [[ -s "${tmp}/p/compose.yml" ]] || { rm -rf "${tmp:?}"; error "Nothing came on standard input: cipi docker stage ${name} < compose.yml"; exit 1; }
    _dk_env_write "${tmp}/given.env" "${envs[@]+"${envs[@]}"}" || { rm -rf "${tmp:?}"; exit 1; }
    local plan errs
    if ! plan=$(_dk_project_check "$name" "${tmp}/p" compose.yml '[]' "${tmp}/given.env" 2>"${tmp}/errors"); then
        errs=$(sed "s#${tmp}/p#.#g" "${tmp}/errors"); rm -rf "${tmp:?}"
        if _dk_is_json "$@"; then jq -nc --arg e "$errs" '{ok: false, errors: [$e | split("\n")[] | sub("^  - "; "") | select(length > 0)]}'; return 0; fi
        error "The compose file is not taken:"; echo "$errs"; exit 1
    fi
    install -d -m 700 "$DOCKER_ETC" "$DOCKER_STAGED"; install -m 600 "${tmp}/p/compose.yml" "${DOCKER_STAGED}/${name}.yml"; rm -rf "${tmp:?}"
    if _dk_is_json "$@"; then
        jq -c '{ok: true, containers: [.ports as $p | .containers[] | . as $c | . + {ports: [$p[] | select(.service == $c.service) | {container, protocol}]}]}' <<< "$plan"; return 0
    fi
    success "The compose file is taken: $(jq -r '[.containers[] | .service + " (" + (if .build then "built here" else .image end) + ")"] | join(", ")' <<< "$plan")"
    echo -e "  ${DIM}cipi docker add ${name} --compose=staged [--memory=…] [--cpus=…] [--app=…] [--env=…]${NC}"
}

_dk_key() {   # <name> [--json]
    local name="${1:-}"; shift || true
    _dk_name_ok "$name" || { error "A project's name is lower-case letters, digits and -, 3 to 32 characters"; exit 1; }
    _dk_key_make "$name" || { error "The deploy key could not be made"; exit 1; }
    if _dk_is_json "$@"; then jq -nc --arg n "$name" --arg k "$(cat "${DOCKER_KEYS}/${name}.pub")" '{name: $n, public_key: $k}'; return 0; fi
    echo -e "\n  The deploy key of '${name}' — on GitHub: the repository → Settings → Deploy keys → Add (read access is enough):\n"
    echo "  $(cat "${DOCKER_KEYS}/${name}.pub")"
    echo -e "\n  ${DIM}cipi docker add ${name} --git=git@github.com:org/repo.git — read with this key${NC}\n"
}

# A project again: its repository read again (from Git), its file checked again, its images pulled, what it builds
# built — then it runs on them. Refused or failed, it runs as before.
_dk_project_update() {   # <name>
    local n="$1" s dir rel url br held plan out prev
    s=$(_dk_state | jq -c --arg n "$n" '.services[$n]'); dir=$(_dk_project_dir "$n")
    rel=$(jq -r '.source.file' <<< "$s"); url=$(jq -r '.source.url // ""' <<< "$s"); br=$(jq -r '.source.branch // ""' <<< "$s"); held=$(jq -c '.ports' <<< "$s")
    ARG_memory=$(jq -r '.memory' <<< "$s"); ARG_cpus=$(jq -r '.cpus' <<< "$s")
    [[ -d "$dir" ]] || { error "The folder of '${n}' is gone (${dir}): cipi docker remove ${n}, then add it again"; exit 1; }
    if [[ -n "$url" ]]; then
        step "Reading ${url}${br:+ (${br})} again..."
        out=$(_dk_git_fetch "$n" "$url" "$br" "$dir") || { error "The repository could not be read — '${n}' runs as before: $(grep -v '^\s*$' <<< "$out" | tail -n 1)"; exit 1; }
        [[ -f "${dir}/${rel}" && ! -L "${dir}/${rel}" ]] || { error "${rel} is not in the repository any more — '${n}' runs as before"; exit 1; }
    fi
    step "Checking ${rel}..."
    prev=$(_dk_project_running "$n")
    plan=$(_dk_project_check "$n" "$dir" "$rel" "$held" "${DOCKER_ETC}/${n}/.env" "$prev") || { error "The compose file is not taken now — '${n}' runs as before"; exit 1; }
    cp -a "${DOCKER_ETC}/${n}/compose.yml" "${DOCKER_ETC}/${n}/compose.yml.old"
    _dk_project_write "$n" "$(jq -c '.compose' <<< "$plan")"
    step "Pulling and building..."
    if ! out=$({ _dk_compose "$n" pull --ignore-buildable --quiet && _dk_compose "$n" build --pull && _dk_compose "$n" up -d --remove-orphans; } 2>&1); then
        mv -f "${DOCKER_ETC}/${n}/compose.yml.old" "${DOCKER_ETC}/${n}/compose.yml"; _dk_compose "$n" up -d --remove-orphans >/dev/null 2>&1 || true
        error "'${n}' could not be updated — it runs as before: $(grep -v '^\s*$' <<< "$out" | tail -n 2 | tr '\n' ' ')"; exit 1
    fi
    rm -f "${DOCKER_ETC:?}/${n:?}/compose.yml.old"
    _dk_state | jq -c --arg n "$n" --argjson p "$plan" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.services[$n] += {containers: $p.containers, ports: $p.ports, updated_at: $t}' | _dk_save
    log_action "DOCKER: project ${n} updated"
    success "'${n}' runs $([[ -n "$url" ]] && echo "the repository as it is now, " || true)its images as they are now$(jq -r 'if (.ports | length) == 0 then "" else " — " + (.ports | map("\(.service) on 127.0.0.1:\(.host)") | join(", ")) end' <<< "$plan")"
}

# The containers of a project and how each is: running, exited, restarting…
_dk_project_states() {   # <name> → [{service, status}]
    docker_installed || { echo '[]'; return 0; }
    docker ps -a --filter "label=com.docker.compose.project=cipi-${1}" --format '{{.Label "com.docker.compose.service"}}|{{.State}}' 2>/dev/null \
        | jq -Rnc '[inputs | select(length > 0) | split("|") | {service: .[0], status: .[1]}]' 2>/dev/null || echo '[]'
}

# How a service is, in a word: a project is running when all its containers are, partial when some are.
_dk_status() {   # <name>
    if [[ "$(_dk_kind "$1")" == project ]]; then
        jq -r --argjson st "$(_dk_project_states "$1")" '(.containers | length) as $n | ([.containers[] | .service as $s | ($st | map(select(.service == $s)) | .[0].status // "not created")]) as $all
            | if $n == 0 then "not created" elif ($all | all(. == "running")) then "running" elif ($all | any(. == "running")) then "partial"
              elif ($all | all(. == "not created")) then "not created" else ($all | map(select(. != "not created")) | .[0]) end' \
            <<< "$(_dk_state | jq -c --arg n "$1" '.services[$n]')"
    else
        docker_installed && docker inspect -f '{{.State.Status}}' "cipi-${1}" 2>/dev/null || echo "not created"
    fi
}

# Private images: a registry's credentials in root's Docker configuration. The password, or a token, on standard input.
_dk_login() {   # <registry> --username=<user>
    local reg="${1:-}"; shift || true
    unset ARG_username 2>/dev/null || true; parse_args "$@"
    _dk_need_docker
    _dk_registry_ok "$reg" || { error "The registry is its host: ghcr.io, registry.gitlab.com, docker.io, 123456789012.dkr.ecr.eu-central-1.amazonaws.com"; exit 1; }
    [[ "${ARG_username:-}" =~ ^[A-Za-z0-9_][^[:space:]:]{0,199}$ ]] || { error "--username is the account (or the token's name) on ${reg}"; exit 1; }
    local pw out
    if [[ -t 0 ]]; then read -r -s -p "Password or token for ${ARG_username} on ${reg}: " pw; echo; else IFS= read -r pw || true; fi
    [[ -n "$pw" && ${#pw} -le 4096 ]] || { error "The password or token comes on standard input: printf '%s' \"\$TOKEN\" | cipi docker login ${reg} --username=${ARG_username}"; exit 1; }
    install -d -m 700 "$DOCKER_CONFIG"
    out=$(printf '%s' "$pw" | docker login "$reg" --username "$ARG_username" --password-stdin 2>&1) || { error "Docker could not sign in to ${reg}: $(grep -v '^\s*$' <<< "$out" | tail -n 1)"; exit 1; }
    chmod 600 "${DOCKER_CONFIG}/config.json" 2>/dev/null || true
    log_action "DOCKER: signed in to the registry ${reg} as ${ARG_username}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi: Docker signed in to ${reg} on $(hostname)" "Docker on $(hostname) signed in to the registry ${reg} as ${ARG_username}: its private images can be added." docker_service || true
    success "Signed in to ${reg} as ${ARG_username}: its private images can be added (--image=${reg}/…, or in a project's compose file)"
}
_dk_logout() {   # <registry>
    local reg="${1:-}"
    _dk_need_docker
    _dk_registry_ok "$reg" || { error "The registry is its host: ghcr.io"; exit 1; }
    docker logout "$reg" >/dev/null 2>&1 || true
    log_action "DOCKER: signed out of the registry ${reg}"
    success "Signed out of ${reg}: its credentials are gone from this server"
}
_dk_registries() { jq -c '[(.auths // {} | keys[]), (.credHelpers // {} | keys[])] | unique' "${DOCKER_CONFIG}/config.json" 2>/dev/null || echo '[]'; }

_dk_list() {
    local rows='[]' n
    while IFS= read -r n; do [[ -n "$n" ]] && rows=$(jq -c --argjson s "$(docker_service_json "$n")" '. + [$s]' <<< "$rows"); done < <(_dk_state | jq -r '.services // {} | keys[]')
    if _dk_is_json "$@"; then
        jq -n --argjson r "$rows" --argjson i "$(docker_installed && echo true || echo false)" --arg v "$(docker --version 2>/dev/null | head -1 || true)" --argjson g "$(_dk_registries)" \
            '{installed: $i, version: (if $v == "" then null else $v end), services: $r, registries: $g}'; return 0
    fi
    if ! docker_installed; then echo -e "\n  Docker is not installed: ${CYAN}cipi docker install${NC}\n"; return 0; fi
    echo ""
    [[ "$(jq 'length' <<< "$rows")" == 0 ]] && { echo -e "  No service yet: cipi docker presets, cipi docker add <name> --preset=… | --image=… | --git=…\n"; return 0; }
    printf "  %-14s %-12s %-34s %-24s %s\n" "SERVICE" "STATE" "IMAGE" "ON THIS SERVER" "FOR"
    jq -r '.[] | [.name, .status, (if .kind == "project" then "project: " + ([.containers[].service] | join(", ")) else .image end), ([.ports[].address] | join(" ")), (.app // "-")] | @tsv' <<< "$rows" | while IFS=$'\t' read -r n s i p a; do printf "  %-14s %-12s %-34s %-24s %s\n" "$n" "$s" "${i:0:34}" "$p" "$a"; done
    local g; g=$(_dk_registries | jq -r 'join(", ")'); [[ -n "$g" ]] && echo -e "  ${DIM}Signed in to: ${g}${NC}"
    echo ""
}

_dk_show() {
    local name="${1:-}"; shift || true
    _dk_need "$name"
    unset ARG_secrets 2>/dev/null || true; parse_args "$@"
    local j; j=$(docker_service_json "$name" "${ARG_secrets:-false}")
    if _dk_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}${name}${NC} — $(jq -r '.status' <<< "$j")"
    if [[ "$(jq -r '.kind' <<< "$j")" == project ]]; then
        printf "  %-11s %s\n" "From" "$(jq -r '.source | if .type == "git" then "\(.url)\(if .branch then " (" + .branch + ")" else "" end), \(.file)" else "a compose file\(if .from then " (" + .from + ")" else "" end), \(.file)" end' <<< "$j")" \
            "Folder" "$(jq -r '.folder' <<< "$j")"
        jq -r '.containers[] | "  " + ([.service, .status, (if .build then "built here" else .image end)] | "\(.[0])\t\(.[1])\t\(.[2])")' <<< "$j" | while IFS=$'\t' read -r c st im; do printf "  %-11s %-12s %s\n" "$c" "$st" "$im"; done
        printf "  %-11s %s\n" "Ports" "$(jq -r 'if (.ports | length) == 0 then "none published" else ([.ports[] | "\(.service) \(.address) → \(.container)\(if .protocol == "udp" then "/udp" else "" end)"] | join(", ")) + " (this server only)" end' <<< "$j")" \
            "Limits" "$(jq -r '"\(.memory) of memory and \(.cpus) CPU for each container that sets none"' <<< "$j")" \
            "Env" "$(jq -r 'if (.env | length) == 0 then "none given" else (.env | to_entries | map("\(.key)=\(.value)") | join("  ")) end' <<< "$j")"
        [[ "$(jq -r '.app // ""' <<< "$j")" != "" ]] && printf "  %-11s %s\n" "For" "$(jq -r '.app' <<< "$j")"
        echo -e "  ${DIM}cipi docker pull ${name} — $(jq -r 'if .source.type == "git" then "the repository again, " else "" end' <<< "$j")its images again, checked again${NC}\n"
        return 0
    fi
    printf "  %-9s %s\n" "Image" "$(jq -r '.image' <<< "$j")" "Ports" "$(jq -r '[.ports[] | "\(.address) → \(.container)"] | join(", ")' <<< "$j") (this server only)" \
        "Limits" "$(jq -r '"\(.memory) of memory, \(.cpus) CPU"' <<< "$j")" "Data" "$(jq -r 'if .volume then "'"${DOCKER_DATA}/${name}/data"' (its \(.volume))" else "none kept: it holds nothing between restarts" end' <<< "$j")" \
        "Env" "$(jq -r 'if (.env | length) == 0 then "none" else (.env | to_entries | map("\(.key)=\(.value)") | join("  ")) end' <<< "$j")"
    [[ "$(jq -r '.app // ""' <<< "$j")" != "" ]] && printf "  %-9s %s\n" "For" "$(jq -r '.app' <<< "$j")"
    if [[ "$(jq '.app_env | length' <<< "$j")" != 0 ]]; then echo "  For the app's .env:"; jq -r '.app_env[] | "    " + .' <<< "$j"; [[ "${ARG_secrets:-}" == true ]] || echo -e "  ${DIM}With their values: cipi docker show ${name} --secrets${NC}"; fi
    echo ""
}

_dk_install() {
    if docker_installed; then info "Docker is installed already ($(docker --version 2>/dev/null | head -1))"; else
        # Debian's docker-compose is the same Compose v2, and its docker.io only
        # recommends the docker command.
        local pkgs=(docker.io docker-compose-v2); [[ "$(cipi_os_id)" == debian ]] && pkgs=(docker.io docker-cli docker-compose)
        step "Installing Docker from $(cipi_os_name)'s own packages ($(IFS=,; sed 's/,/, /g' <<< "${pkgs[*]}"))..."
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${pkgs[@]}" >/dev/null 2>&1 || { error "Docker could not be installed (apt-get install ${pkgs[*]})"; exit 1; }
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
    local has_data=false kind; kind=$(_dk_kind "$name")
    [[ -d "${DOCKER_DATA}/${name}/data" || ( "$kind" == project && -d "${DOCKER_DATA}/${name}" ) ]] && has_data=true
    [[ "$kind" == project && "${ARG_purge:-}" == true ]] && has_data=true
    if [[ "${ARG_purge:-}" == true && "$has_data" == true && "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "--purge deletes the data of '${name}' (${DOCKER_DATA}/${name}$([[ "$kind" == project ]] && echo ", its volumes, its deploy key" || true)): --yes to go ahead"; exit 1; }
        confirm "Remove '${name}' and delete its data?" || { info "Left as it is"; return 0; }
    fi
    if [[ "$kind" == project ]]; then
        # A project's named volumes go with --purge only; the images it built here go with it.
        if docker_installed; then
            if [[ "${ARG_purge:-}" == true ]]; then _dk_compose "$name" down -v --remove-orphans >/dev/null 2>&1 || true
            else _dk_compose "$name" down --remove-orphans >/dev/null 2>&1 || true; fi
            _dk_state | jq -r --arg n "$name" '.services[$n].containers[] | select(.build) | "cipi-\($n)-\(.service):local"' | while IFS= read -r im; do docker image rm "$im" >/dev/null 2>&1 || true; done
        fi
        [[ "${ARG_purge:-}" == true ]] && rm -f "${DOCKER_KEYS:?}/${name:?}" "${DOCKER_KEYS:?}/${name:?}.pub"
        rm -f "${DOCKER_STAGED:?}/${name:?}.yml"
    else
        docker_installed && { _dk_compose "$name" down >/dev/null 2>&1 || docker rm -f "cipi-${name}" >/dev/null 2>&1 || true; }
    fi
    rm -rf "${DOCKER_ETC:?}/${name:?}"
    [[ "${ARG_purge:-}" == true ]] && rm -rf "${DOCKER_DATA:?}/${name:?}"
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
            echo -e "\n  ${DIM}cipi docker add <name> --preset=<preset> [--tag=…] — or any image: --image=vendor/name:tag --port=8080 [--volume=/data]${NC}"
            echo -e "  ${DIM}— or a Compose project of your own: --git=<repository> [--branch=…] [--path=…], --compose=<file or folder>${NC}\n" ;;
        add) _dk_add "$@" ;;
        stage) _dk_stage "$@" ;;
        key) _dk_key "$@" ;;
        login) _dk_login "$@" ;;
        logout) _dk_logout "$@" ;;
        registries) if _dk_is_json "$@"; then _dk_registries; else _dk_registries | jq -r '.[] | "  " + .'; fi ;;
        show) _dk_show "$@" ;;
        start|stop|restart)
            _dk_need "${1:-}"; _dk_need_docker
            if [[ "$sub" == start ]]; then _dk_compose "$1" up -d >/dev/null 2>&1; else _dk_compose "$1" "$sub" >/dev/null 2>&1; fi || { error "'${1}' could not be ${sub}ed: cipi docker logs ${1}"; exit 1; }
            log_action "DOCKER: service ${1} ${sub}"; success "'${1}': ${sub} — $(_dk_status "$1")" ;;
        logs)
            _dk_need "${1:-}"; _dk_need_docker
            local name="$1"; shift; unset ARG_lines ARG_service 2>/dev/null || true; parse_args "$@"
            [[ "${ARG_lines:-100}" =~ ^[0-9]{1,4}$ ]] || { error "--lines is a number"; exit 1; }
            [[ -z "${ARG_service:-}" ]] || _dk_state | jq -e --arg n "$name" --arg s "$ARG_service" 'any(.services[$n].containers[]?; .service == $s)' >/dev/null \
                || { error "--service is one of the containers of a project: cipi docker show ${name}"; exit 1; }
            _dk_compose "$name" logs --no-color --tail "${ARG_lines:-100}" ${ARG_service:+"$ARG_service"} 2>&1 ;;
        pull)
            _dk_need "${1:-}"; _dk_need_docker
            [[ "$(_dk_kind "$1")" == project ]] && { _dk_project_update "$1"; return; }
            step "Pulling the image of '${1}' and starting it again..."
            _dk_compose "$1" pull >/dev/null 2>&1 && _dk_compose "$1" up -d >/dev/null 2>&1 || { error "The image of '${1}' could not be pulled — it runs as before"; exit 1; }
            log_action "DOCKER: service ${1} pulled"; success "'${1}' runs its image as it is published now" ;;
        remove|rm|delete) _dk_remove "$@" ;;
        *) error "Use: cipi docker [status] | install | presets | add <name> … | stage <name> | key <name> | list | show <name> | start|stop|restart <name> | logs <name> | pull <name> | remove <name> [--purge] | login <registry> --username=… | logout <registry> | registries"; exit 1 ;;
    esac
}
