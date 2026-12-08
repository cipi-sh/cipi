#!/bin/bash
#############################################
# Cipi — Blue/green switch for Node SSR apps (root)
#
# Called by the app's Deployer recipe (sudo) right before `current` moves, by
# the recipe after a rollback, and by `cipi node restart`:
#
#   1. start the release on the idle slot (blue ⇄ green, each its own
#      Supervisor program and localhost port);
#   2. wait until it answers on the health path — any status below 500;
#   3. point the nginx upstream at it (nginx -t, then reload);
#   4. give in-flight requests a moment, then stop the old slot.
#
# An app that cannot run twice at once — one holding a session, a lock or a
# connection only one process may have (a client of an outside service that
# allows one session, a socket to a device, an SQLite file opened in
# exclusive mode) — switches
# "recreate" instead (cipi app edit <app> --switch=recreate, `switch` in the
# state file): the release that is serving is stopped first — with the
# programs beside it, which hold the same — then the new one is started and
# has to answer on the health path. Until it does, nginx answers 502: that is
# the price of never having two of them. If it never answers, it is stopped
# and the previous release is started again on its slot.
#
# If the new process never answers, it is stopped and the old slot keeps
# serving: the deploy fails with nothing published. Nothing here trusts the
# caller beyond the release path, which must be a release of this app. The
# rest (ports, start command, Node version, health path) comes from
# /var/lib/cipi/node/<app>.json, which only root writes.
#
# A Laravel Rust or a Laravel Go app (framework "laravel-rust" or "laravel-go"
# in the state file: a binary that serves HTTP itself) is switched the same
# way, and may have programs beside its two slots, each one turned on in the
# state file:
#   <app>-queue    the same binary with queue:work
#   <app>-ssr      Inertia's server-side rendering (node bootstrap/ssr/app.js)
#   <app>-reverb   the binary's Reverb server, on its own localhost port
# They run in the release that is serving and are restarted on the new one
# once nginx has moved: a worker runs the code it was compiled with, and the
# SSR bundle is the one of the pages being served.
#
# Usage: cipi-node-switch <app> <release-dir|current>
#        cipi-node-switch <app> --stop | --status        (root only)
#############################################
set -uo pipefail
umask 022
export LC_ALL=C

APP="${1:-}"; TARGET="${2:-}"
[[ "$APP" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { echo "cipi-node-switch: invalid app name" >&2; exit 2; }
[[ "$(id -u)" -eq 0 ]] || { echo "cipi-node-switch: must run as root" >&2; exit 2; }
if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    [[ "$SUDO_USER" == "$APP" ]] || { echo "cipi-node-switch: ${SUDO_USER} cannot manage ${APP}" >&2; exit 2; }
    [[ "$TARGET" == --* ]] && { echo "cipi-node-switch: ${TARGET} is root only" >&2; exit 2; }
fi

STATE="/var/lib/cipi/node/${APP}.json"
[[ -f "$STATE" ]] || { echo "cipi-node-switch: ${APP} is not a Node app (no ${STATE})" >&2; exit 2; }
HOME_DIR="/home/${APP}"
# The two slots log to root's /var/log/cipi-apps/<app>, not to ~/logs: the
# app user owns that directory, supervisord opens a program's log as root
# each time it starts it, and a symlink there in place of node-blue.log was
# followed — written to as root, and read back to the app by the tail below
# (5.9.0). ~/logs/node-<slot>.log is a symlink to the log, made as the app.
LOG_DIR="/var/log/cipi-apps/${APP}"
SUP_CONF="/etc/supervisor/conf.d/${APP}-node.conf"
UPSTREAM="/etc/nginx/conf.d/cipi-node-${APP}.conf"
SLOTS=(blue green)

st() { jq -r "$1" "$STATE"; }
say() { printf '[cipi-node] %s\n' "$*"; }

MODE=$(st '.mode // "ssr"')
if [[ "$MODE" != "ssr" ]]; then
    [[ "$TARGET" == "--status" ]] && { echo "${APP}: ${MODE} app — no Node process"; exit 0; }
    exit 0
fi

VERSION=$(st '.version'); START=$(st '.start'); HEALTH=$(st '.health // "/"')
STRATEGY=$(st '.switch // "bluegreen"')
[[ "$STRATEGY" == "recreate" ]] || STRATEGY="bluegreen"
TIMEOUT=$(st '.health_timeout // 60'); DOMAIN=$(st '.domain // ""')
PORTS=( "$(st '.ports[0]')" "$(st '.ports[1]')" )
[[ "$VERSION" =~ ^[0-9]{2}$ ]] || { echo "cipi-node-switch: bad Node version in state" >&2; exit 1; }
[[ "${PORTS[0]}" =~ ^[0-9]+$ && "${PORTS[1]}" =~ ^[0-9]+$ ]] || { echo "cipi-node-switch: bad ports in state" >&2; exit 1; }
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] || TIMEOUT=60
NODE_BIN="/opt/cipi/node/${VERSION}/bin"
FRAMEWORK=$(st '.framework // ""')
EXTRA_ENV=""
# A binary of Laravel's (Laravel Rust, Laravel Go): started under its own
# framework's name, with programs beside its slots.
BINARY=false
case "$FRAMEWORK" in laravel-rust|laravel-go) BINARY=true ;; esac
# The programs beside the slots: every one there can be, and the ones this
# app has on.
ALL_SIDES=(queue ssr reverb); SIDES=()
REVERB_PORT=$(st '.reverb_port // ""')
# The port of the app's own Inertia SSR server (Laravel Go: lib/go.sh), and
# the preload that makes the Node process listen on it. Without one — Laravel
# Rust — the server listens where its bundle says, Inertia's 13714.
SSR_PORT=$(st '.ssr_port // ""')
[[ "$SSR_PORT" =~ ^[0-9]{4,5}$ ]] || SSR_PORT=""
SSR_PRELOAD="/usr/local/share/cipi/ssr-port.cjs"
if [[ "$BINARY" == true ]]; then
    EXTRA_ENV=",CIPI_NODE_FRAMEWORK=\"${FRAMEWORK}\""
    [[ "$(st '.queue // false')" == "true" ]] && SIDES+=(queue)
    [[ "$(st '.ssr // false')" == "true" ]] && SIDES+=(ssr)
    [[ "$(st '.reverb // false')" == "true" && "$REVERB_PORT" =~ ^[0-9]{4,5}$ ]] && SIDES+=(reverb)
fi
side_on() { local s; for s in ${SIDES[@]+"${SIDES[@]}"}; do [[ "$s" == "$1" ]] && return 0; done; return 1; }
# What each one runs, and how long it gets to finish what it is doing: a job
# in flight a minute — two and a half for a Laravel Go worker, whose stop is to
# outlast twice the time a job may take (60 seconds unless the job says more) —
# a render or a socket ten seconds.
side_start() {
    case "$1" in
        queue)  printf '%s queue:work' "$START" ;;
        ssr)    if [[ -n "$SSR_PORT" ]]; then printf 'node --require %s bootstrap/ssr/app.js' "$SSR_PRELOAD"
                else printf 'node bootstrap/ssr/app.js'; fi ;;
        reverb) printf '%s reverb:start --host=127.0.0.1 --port=%s' "$START" "$REVERB_PORT" ;;
    esac
}
side_wait() {
    if [[ "$1" != queue ]]; then echo 10
    elif [[ "$FRAMEWORK" == "laravel-go" ]]; then echo 150
    else echo 60; fi
}
side_label() {
    case "$1" in
        queue) echo "queue:work" ;; ssr) echo "ssr :${SSR_PORT:-13714}" ;; reverb) echo "port ${REVERB_PORT}" ;;
    esac
}
side_state() { supervisorctl status "${APP}-${1}" 2>/dev/null | awk '{print $2}' | grep . || echo -; }
# What a program beside the slots gets in its environment besides the rest.
side_env() {
    [[ "$1" == ssr && -n "$SSR_PORT" ]] && printf ',CIPI_SSR_PORT="%s"' "$SSR_PORT"
    return 0
}

exec 9>"/run/lock/cipi-node-${APP}.lock"
flock -w 900 9 || { echo "cipi-node-switch: another switch is still running" >&2; exit 1; }

prog() { printf '%s-node-%s' "$APP" "${SLOTS[$1]}"; }
prog_state() { supervisorctl status "$(prog "$1")" 2>/dev/null | awk '{print $2}'; }
# A listener that keeps the new release off 127.0.0.1:<port> and answers its
# health check instead: on 127.0.0.1, on every IPv4 address (0.0.0.0 — the
# default of SvelteKit's adapter-node, of Python's http.server), or on every
# address of both families (*, ::: in an older ss). [::] alone is IPv6 only:
# it takes nothing from 127.0.0.1. ss is read whole before grep, so grep -q
# cannot make it fail with SIGPIPE under pipefail.
port_taken() {
    local listening
    listening=$(ss -ltn 2>/dev/null) || return 1
    grep -qE "(^|[[:space:]])(127\.0\.0\.1|0\.0\.0\.0|\*|::):${1}([[:space:]]|$)" <<< "$listening"
}

# Both [program] sections from the state file plus the overrides given:
# $1/$2 = release dir for blue/green, $3/$4 = autostart for blue/green,
# $5 = the release the programs beside the slots run in (Laravel Rust, Laravel Go).
write_conf() {
    local tmp i dir auto s
    tmp=$(mktemp)
    for i in 0 1; do
        if [[ $i -eq 0 ]]; then dir="$1"; auto="$3"; else dir="$2"; auto="$4"; fi
        [[ -n "$dir" ]] || continue
        cat >> "$tmp" <<EOF
[program:$(prog "$i")]
command=/usr/local/bin/cipi-node-run ${APP}
directory=${dir}
user=${APP}
environment=HOME="${HOME_DIR}",PORT="${PORTS[$i]}",NODE_ENV="production",PATH="${NODE_BIN}:/usr/local/bin:/usr/bin:/bin",CIPI_NODE_START="${START}"${EXTRA_ENV}
autostart=${auto}
autorestart=true
startsecs=2
startretries=3
stopsignal=TERM
stopwaitsecs=30
stopasgroup=true
killasgroup=true
redirect_stderr=true
stdout_logfile=${LOG_DIR}/node-${SLOTS[$i]}.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=3

EOF
    done
    if [[ -n "${5:-}" ]]; then
        for s in ${SIDES[@]+"${SIDES[@]}"}; do
            cat >> "$tmp" <<EOF
[program:${APP}-${s}]
command=/usr/local/bin/cipi-node-run ${APP}
directory=${5}
user=${APP}
environment=HOME="${HOME_DIR}",NODE_ENV="production",PATH="${NODE_BIN}:/usr/local/bin:/usr/bin:/bin",CIPI_NODE_START="$(side_start "$s")",CIPI_NODE_FRAMEWORK="${FRAMEWORK}",CIPI_NODE_ROLE="worker"$(side_env "$s")
autostart=true
autorestart=true
startsecs=2
startretries=3
stopsignal=TERM
stopwaitsecs=$(side_wait "$s")
stopasgroup=true
killasgroup=true
redirect_stderr=true
stdout_logfile=${LOG_DIR}/${s}.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=3

EOF
        done
    fi
    mv -f "$tmp" "$SUP_CONF"
    chmod 644 "$SUP_CONF"
}

write_upstream() {
    local tmp; tmp=$(mktemp)
    printf 'upstream cipi_node_%s {\n    server 127.0.0.1:%s;\n    keepalive 16;\n}\n' "$APP" "$1" > "$tmp"
    mv -f "$tmp" "$UPSTREAM"
    chmod 644 "$UPSTREAM"
}

ACTIVE=$(st '.active // -1')
REL=( "$(st '.releases[0] // ""')" "$(st '.releases[1] // ""')" )
AUTO=( false false )
[[ "$ACTIVE" == 0 || "$ACTIVE" == 1 ]] && AUTO[$ACTIVE]=true
# Where the programs beside the slots are now: the release that is serving.
WORKER_DIR=""
[[ "$ACTIVE" == 0 || "$ACTIVE" == 1 ]] && WORKER_DIR="${REL[$ACTIVE]}"

case "$TARGET" in
    --status)
        [[ "$STRATEGY" == "recreate" ]] && echo "switch: recreate — the serving release stops before the new one starts"
        for i in 0 1; do
            printf '%-6s port %-5s %-9s %s%s\n' "${SLOTS[$i]}" "${PORTS[$i]}" "$(prog_state "$i" || echo -)" \
                "${REL[$i]:--}" "$([[ "$ACTIVE" == "$i" ]] && echo '  ← serving')"
        done
        for s in ${SIDES[@]+"${SIDES[@]}"}; do
            printf '%-6s %-10s %-9s %s\n' "$s" "$(side_label "$s")" "$(side_state "$s")" "${WORKER_DIR:--}"
        done
        exit 0 ;;
    --stop)
        for i in 0 1; do supervisorctl stop "$(prog "$i")" >/dev/null 2>&1 || true; done
        if [[ "$BINARY" == true ]]; then
            for s in "${ALL_SIDES[@]}"; do supervisorctl stop "${APP}-${s}" >/dev/null 2>&1 || true; done
        fi
        exit 0 ;;
    current)
        TARGET=$(readlink -f "${HOME_DIR}/current" 2>/dev/null || true) ;;
esac

TARGET=$(realpath -e "$TARGET" 2>/dev/null || true)
[[ "$TARGET" =~ ^/home/${APP}/releases/[0-9]+$ && -d "$TARGET" ]] \
    || { echo "cipi-node-switch: not a release of ${APP}: ${2:-}" >&2; exit 2; }
[[ -x "${NODE_BIN}/node" ]] || { echo "cipi-node-switch: Node ${VERSION} is not installed (cipi node install ${VERSION})" >&2; exit 1; }

# The log directory: root's, read by the app through its group. cipi makes it
# too (app_log_dir_ensure); this script runs on its own, so it makes sure.
if [[ ! -d "$LOG_DIR" || -L "$LOG_DIR" ]]; then
    [[ -L "$LOG_DIR" ]] && rm -f "$LOG_DIR"
    [[ -d /var/log/cipi-apps ]] || install -d -m 755 -o root -g root /var/log/cipi-apps 2>/dev/null || true
    install -d -m 750 -o root -g "$(id -gn "$APP" 2>/dev/null || echo root)" "$LOG_DIR" 2>/dev/null \
        || { echo "cipi-node-switch: cannot create ${LOG_DIR}" >&2; exit 1; }
fi
# ~/logs/node-<slot>.log → the log. Made by the app user itself: root creates
# and renames nothing in that directory. A file from before the move is kept
# as <name>.old.
(cd / && sudo -u "$APP" /bin/bash -c '
    dir="$1"; logs="$2"; shift 2
    [[ -d "$logs" ]] || mkdir -p "$logs" || exit 0
    for n in node-blue.log node-green.log "$@"; do
        l="${logs}/${n}"
        [[ -L "$l" && "$(readlink "$l")" == "${dir}/${n}" ]] && continue
        if [[ -L "$l" ]]; then rm -f "$l"
        elif [[ -e "$l" ]]; then mv -f "$l" "${l}.old" || continue
        fi
        ln -s "${dir}/${n}" "$l"
    done' _ "$LOG_DIR" "${HOME_DIR}/logs" ${SIDES[@]+"${SIDES[@]/%/.log}"}) >/dev/null 2>&1 || true

NEXT=0
[[ "$ACTIVE" == 0 ]] && NEXT=1
say "starting release $(basename "$TARGET") on ${SLOTS[$NEXT]} (127.0.0.1:${PORTS[$NEXT]})"

# Something left on the idle port (a crashed switch, a manual start) would
# answer the health check instead of the new release.
supervisorctl stop "$(prog "$NEXT")" >/dev/null 2>&1 || true
if port_taken "${PORTS[$NEXT]}"; then
    echo "cipi-node-switch: port ${PORTS[$NEXT]} is already in use by another process" >&2
    exit 1
fi

# recreate: the release that is serving stops first, with what runs beside
# it; nothing of the app runs while the new one starts.
STOPPED_FIRST=false
if [[ "$STRATEGY" == "recreate" && ( "$ACTIVE" == 0 || "$ACTIVE" == 1 ) ]]; then
    say "recreate: stopping ${SLOTS[$ACTIVE]} (release $(basename "${REL[$ACTIVE]:-?}")) before the new one starts"
    supervisorctl stop "$(prog "$ACTIVE")" >/dev/null 2>&1 || true
    if [[ "$BINARY" == true ]]; then
        for s in "${ALL_SIDES[@]}"; do supervisorctl stop "${APP}-${s}" >/dev/null 2>&1 || true; done
    fi
    STOPPED_FIRST=true
fi

new_rel=( "${REL[0]}" "${REL[1]}" ); new_rel[$NEXT]="$TARGET"
new_auto=( "${AUTO[0]}" "${AUTO[1]}" ); new_auto[$NEXT]=true
write_conf "${new_rel[0]}" "${new_rel[1]}" "${new_auto[0]}" "${new_auto[1]}" "$WORKER_DIR"
supervisorctl reread >/dev/null 2>&1 || true
supervisorctl update "$(prog "$NEXT")" >/dev/null 2>&1 || true
case "$(prog_state "$NEXT")" in
    RUNNING|STARTING) ;;
    *) supervisorctl start "$(prog "$NEXT")" >/dev/null 2>&1 || true ;;
esac

fail_new() {
    echo "cipi-node-switch: $1 — the previous release keeps serving" >&2
    echo "---- last lines of ${LOG_DIR}/node-${SLOTS[$NEXT]}.log ----" >&2
    tail -n 30 "${LOG_DIR}/node-${SLOTS[$NEXT]}.log" >&2 2>/dev/null || true
    supervisorctl stop "$(prog "$NEXT")" >/dev/null 2>&1 || true
    write_conf "${REL[0]}" "${REL[1]}" "${AUTO[0]}" "${AUTO[1]}" "$WORKER_DIR"
    supervisorctl reread >/dev/null 2>&1 || true
    supervisorctl update "$(prog "$NEXT")" >/dev/null 2>&1 || true
    if [[ "$STOPPED_FIRST" == true ]]; then
        # recreate: the previous release was stopped for this one — it starts again.
        supervisorctl start "$(prog "$ACTIVE")" >/dev/null 2>&1 || true
        if [[ "$BINARY" == true ]]; then
            for s in ${SIDES[@]+"${SIDES[@]}"}; do supervisorctl start "${APP}-${s}" >/dev/null 2>&1 || true; done
        fi
        echo "cipi-node-switch: ${SLOTS[$ACTIVE]} (the previous release) started again" >&2
    fi
    exit 1
}

deadline=$((SECONDS + TIMEOUT)) code="000"
while (( SECONDS < deadline )); do
    case "$(prog_state "$NEXT")" in
        FATAL|EXITED|BACKOFF) fail_new "the process did not stay up ($(prog_state "$NEXT"))" ;;
    esac
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
        ${DOMAIN:+-H "Host: ${DOMAIN}"} -H 'X-Forwarded-Proto: https' \
        "http://127.0.0.1:${PORTS[$NEXT]}${HEALTH}" 2>/dev/null || true)
    [[ "$code" =~ ^[1-4][0-9][0-9]$ ]] && break
    sleep 1
done
[[ "$code" =~ ^[1-4][0-9][0-9]$ ]] || fail_new "no answer below 500 on ${HEALTH} within ${TIMEOUT}s (last: ${code})"
say "healthy on ${SLOTS[$NEXT]} (HTTP ${code} on ${HEALTH})"

PREV_UPSTREAM=""
[[ -f "$UPSTREAM" ]] && PREV_UPSTREAM=$(cat "$UPSTREAM")
write_upstream "${PORTS[$NEXT]}"
if ! nginx -t >/dev/null 2>&1 || ! systemctl reload nginx >/dev/null 2>&1; then
    if [[ -n "$PREV_UPSTREAM" ]]; then printf '%s\n' "$PREV_UPSTREAM" > "$UPSTREAM"; else rm -f "$UPSTREAM"; fi
    systemctl reload nginx >/dev/null 2>&1 || true
    fail_new "nginx refused the switch"
fi
say "nginx now proxies to ${SLOTS[$NEXT]}"

tmp=$(mktemp)
jq --argjson a "$NEXT" --arg r0 "${new_rel[0]}" --arg r1 "${new_rel[1]}" --arg t "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    '.active = $a | .releases = [$r0, $r1] | .switched_at = $t' "$STATE" > "$tmp" && mv -f "$tmp" "$STATE"
chmod 600 "$STATE"

if [[ "$ACTIVE" == 0 || "$ACTIVE" == 1 ]]; then
    # Nothing to drain from a slot that was stopped before this one started.
    [[ "$STOPPED_FIRST" == true ]] || sleep "$(st '.drain // 5')"
    supervisorctl stop "$(prog "$ACTIVE")" >/dev/null 2>&1 || true
    final_auto=( false false ); final_auto[$NEXT]=true
    write_conf "${new_rel[0]}" "${new_rel[1]}" "${final_auto[0]}" "${final_auto[1]}" "$TARGET"
    supervisorctl reread >/dev/null 2>&1 || true
    supervisorctl update "$(prog "$ACTIVE")" >/dev/null 2>&1 || true
    say "stopped ${SLOTS[$ACTIVE]}"
fi

# Laravel Rust, Laravel Go: the programs beside the slots follow the release
# that went live. A change of directory is a change of a program, which
# `update` restarts; the same release again (cipi node restart) is restarted by
# name. One that was turned off — no longer in the file — is removed by `update`.
if [[ "$BINARY" == true ]]; then
    if (( ${#SIDES[@]} )) && [[ "$ACTIVE" != 0 && "$ACTIVE" != 1 ]]; then
        write_conf "${new_rel[0]}" "${new_rel[1]}" "${new_auto[0]}" "${new_auto[1]}" "$TARGET"
    fi
    supervisorctl reread >/dev/null 2>&1 || true
    for s in "${ALL_SIDES[@]}"; do
        supervisorctl update "${APP}-${s}" >/dev/null 2>&1 || true
        if side_on "$s" && [[ "$WORKER_DIR" == "$TARGET" ]]; then
            supervisorctl restart "${APP}-${s}" >/dev/null 2>&1 || true
        fi
    done
    if (( ${#SIDES[@]} )); then
        say "$(IFS=,; echo "${SIDES[*]}" | sed 's/,/, /g; s/^queue/queue worker/') on release $(basename "$TARGET")"
    fi
fi
exit 0
