#!/bin/bash
# A deploy that put its release live and was reported as failed — again at
# the next one, and at the one after:
#
#   task deploy:cleanup
#   [localhost]  error  in cleanup.php on line 18:
#   [localhost] run  rm -rf /home/shop/releases/74
#   [localhost] err rm: cannot remove '/home/shop/releases/74/storage/logs/laravel-2026-12-11.log': Permission denied
#   [localhost] exit code 1 (General error)
#   task deploy:failed
#
# What was on that server: Horizon set up by hand before Cipi ran it — the
# example of its documentation in /etc/supervisor/conf.d/horizon.conf, without
# a `user=` line, so as root. Then:
#   - `cipi deploy` saw laravel/horizon, the queues on Redis and no worker in
#     its own file of the app, and started Cipi's Horizon next to that one;
#   - no deploy restarted the other: it kept the release it was started on,
#     and wrote there as root — compiled views in shared/storage, and, once
#     that release was removed, its folder again with the next log line;
#   - the app's user cannot delete root's files: Deployer's cleanup of old
#     releases, the step after the switch, failed at every deploy; `rm -rf` by
#     hand, and the folder was back before the next one.
# Nothing of that is Cipi's doing, but Cipi said the wrong thing about it:
# "Deploy failed … Nothing was published — the previous release is still
# serving" of a release that was serving, without the steps that follow a
# deploy (cipi.yml, the post-deploy steps, the healthcheck), and a push
# stopped deploying that commit. And nothing named the program.
#
#  - _deploy_cleanup_only (lib/deploy.sh) and the same test in
#    cipi-app-deploy: a run whose release is live and whose one failure is
#    deploy:cleanup is a deploy that went through, with a warning;
#  - _deploy_cleanup_note: whose the files are, and the Supervisor program
#    that is not Cipi's (supervisor_stray_programs, lib/common.sh), with the
#    commands that remove it;
#  - a failure after the switch that is not the cleanup stays a failure, and
#    says the release is live;
#  - deploy_horizon_state: "stray:<program>" instead of "enable" when such a
#    program already runs Horizon — Cipi's is not started next to it;
#  - `cipi pending` lists the ones that run as root or as another user,
#    `cipi worker list <app>` every one of them;
#  - cipi started from a folder that is gone (the shell was in a release that
#    was then removed) no longer prints "job-working-directory: error
#    retrieving current directory: getcwd: …" before every pipeline.
#
# `cipi deploy`, `cipi pending` and `cipi worker list` run here for real, on a
# copy of cipi and lib/ whose system paths are a folder, and so does
# cipi-app-deploy (the deploy of a push). sudo is a stand-in that only drops
# its options, and Deployer one that prints the tasks of a deploy, makes a
# release current and ends as each case asks.
# Run from repo root: bash tests/verify-deploy-cleanup-refused.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'cd /; rm -rf "${TMP:?}"' EXIT
echo "=== a release live, a cleanup refused ==="
for c in jq openssl; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
for f in common.sh deploy.sh cipi-app-deploy.sh pending.sh worker.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

# ── the sandbox ──────────────────────────────────────────────
# The app is a user of this machine, so that "whose the files are" is asked
# of real files: `nobody` when the test runs as root (what root writes is not
# nobody's), whoever runs it otherwise (nothing here can then be somebody
# else's, and those checks say so).
if [[ "$(id -u)" -eq 0 ]] && id nobody >/dev/null 2>&1; then APP="nobody"; FOREIGN=true
elif [[ "$(id -un)" =~ ^[a-z][a-z0-9]{2,31}$ ]]; then APP="$(id -un)"; FOREIGN=false
else echo "  (needs root, or a user whose name could be an app's: '$(id -un)' is not)"; exit 1; fi
SB="${TMP}/sb"
L="${SB}/opt/cipi/lib"; CFG="${SB}/etc/cipi"; SUP="${SB}/etc/supervisor/conf.d"; H="${SB}/home/${APP}"
LOG="${SB}/var/log/cipi-apps/${APP}/deploy.log"
mkdir -p "$L" "$CFG" "$SUP" "${SB}/var/log/cipi" "${SB}/var/lib/cipi" "${SB}/bin" "${LOG%/*}" \
    "${H}/releases/83" "${H}/shared" "${H}/.deployer" "${H}/.dep" "${H}/logs"
# /home/ first: the other replacements write $SB, which may be under a /home/.
rewrite() {
    sed -e "s|/home/|${SB}/home/|g" -e "s|/opt/cipi/|${SB}/opt/cipi/|g" -e "s|/etc/cipi|${SB}/etc/cipi|g" \
        -e "s|/var/log/cipi|${SB}/var/log/cipi|g" -e "s|/var/lib/cipi|${SB}/var/lib/cipi|g" \
        -e "s|/usr/bin/php|${SB}/bin/php|g" -e "s|/usr/local/bin/|${SB}/bin/|g" -e "s|/etc/supervisor/|${SB}/etc/supervisor/|g" "$1"
}
for f in "${LIB}"/*.sh; do rewrite "$f" > "${L}/${f##*/}"; done
rewrite "${ROOT}/cipi" | sed -e 's/^    if \[\[ \$EUID -ne 0 \]\]; then$/    if false; then/' > "${SB}/cipi"
cp "${ROOT}/version.md" "${CFG}/version"
grep -q "^readonly CIPI_LIB=\"${L}\"$" "${SB}/cipi" && ! grep -q '"/etc/cipi"' "${SB}/cipi" \
    && grep -q "${SB}/bin/php\${php_ver} ${SB}/bin/dep deploy" "${L}/deploy.sh" \
    || { echo "  (the sandbox could not be made: cipi's paths are not the ones this test rewrites)"; exit 1; }
# What cipi mails, kept: the subject, then the body.
printf 'cipi_notify() { printf "%%s\\n%%b\\n" "$1" "$2" >> "%s"; }\n' "${SB}/mail" >> "${L}/deploy.sh"
cat > "${SB}/bin/sudo" <<'STUB'
#!/bin/bash
while [[ $# -gt 0 ]]; do
    case "$1" in
        -u|-g|-h|-C|-D|-R|-T) shift 2 ;;
        --) shift; break ;;
        -*) shift ;;
        *=*) export "$1"; shift ;;
        *) break ;;
    esac
done
[[ $# -gt 0 ]] || exit 0
exec "$@"
STUB
# Deployer: the tasks, a release made current, and the end $SB/scenario asks for.
cat > "${SB}/bin/php8.4" <<STUB
#!/bin/bash
H="${H}"; S=\$(cat "${SB}/scenario" 2>/dev/null || echo ok)
n=\$(( \$(cat "\$H/.dep/latest_release") + 1 ))
for t in deploy:info deploy:setup deploy:lock deploy:release deploy:update_code deploy:shared deploy:writable deploy:vendors cipi:node_build; do echo "task \$t"; done
mkdir -p "\$H/releases/\$n"; echo \$n > "\$H/.dep/latest_release"
printf '%040d\n' "\$n" > "\$H/releases/\$n/REVISION"
if [[ "\$S" == build ]]; then
    echo "[localhost]  error  in laravel.php on line 70:"; echo "[localhost] exit code 1 (General error)"
    echo "task deploy:failed"; echo "task deploy:unlock"; exit 1
fi
echo "task artisan:migrate"; echo "task deploy:symlink"; ln -sfn "releases/\$n" "\$H/current"
echo "task workers:restart"
if [[ "\$S" == restart ]]; then
    echo "[localhost]  error  in laravel.php on line 90:"; echo "[localhost] exit code 1 (General error)"
    echo "task deploy:failed"; echo "task cipi:audit:failed"; echo "task deploy:unlock"; exit 1
fi
echo "task cipi:audit:published"; echo "task deploy:unlock"; echo "task deploy:cleanup"
if [[ "\$S" == cleanup* ]]; then
    echo "[localhost]  error  in cleanup.php on line 18:"
    for r in \${S#cleanup}; do
        echo "[localhost] run  rm -rf \$H/releases/\$r"
        echo "[localhost] err rm: cannot remove '\$H/releases/\$r/storage/logs/laravel-2026-12-11.log': Permission denied"
    done
    echo "[localhost] exit code 1 (General error)"
    echo "task deploy:failed"; echo "task cipi:audit:failed"; echo "task deploy:unlock"; exit 1
fi
echo "task deploy:success"; echo "[localhost] info successfully deployed!"
STUB
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s"\n' "${SB}/notify" > "${SB}/bin/cipi-app-notify"
chmod +x "${SB}/bin/sudo" "${SB}/bin/php8.4" "${SB}/bin/cipi-app-notify"
ln -s releases/83 "${H}/current"; echo 83 > "${H}/.dep/latest_release"
echo '<?php // the recipe' > "${H}/.deployer/deploy.php"
printf '{"%s":{"php":"8.4","domain":"shop.test","branch":"main","repository":"git@github.com:acme/shop.git"}}\n' "$APP" > "${CFG}/apps.json"
: > "$LOG"
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
# The real command. Its output and status in OUT and RC.
cipi() {
    RC=0
    OUT=$(cd / && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash "${SB}/cipi" "$@" 2>&1 </dev/null | strip) || RC=$?
}
# A function of lib/, under cipi's `set -euo pipefail`.
call() {
    RC=0
    OUT=$(cd / && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash -c '
        set -euo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        readonly CIPI_LIB="$1" CIPI_CONFIG="$2" CIPI_LOG="$3"
        source "${CIPI_LIB}/common.sh"
        eval "$4"' _ "$L" "$CFG" "${SB}/var/log/cipi" "$1" 2>&1 </dev/null | strip) || RC=$?
}
scenario() { printf '%s\n' "$1" > "${SB}/scenario"; : > "${SB}/mail"; : > "${SB}/notify"; }
release() { basename "$(readlink "${H}/current")"; }
# The hand-made Horizon of the report, as Horizon's documentation has it but
# for the path — and for `user=`, which is what was left out.
stray_horizon() {
    cat > "${SUP}/horizon.conf" <<EOF
[program:horizon]
process_name=%(program_name)s
command=php ${H}/current/artisan horizon
autostart=true
autorestart=true
redirect_stderr=true
stdout_logfile=${H}/current/storage/logs/horizon.log
stopwaitsecs=3600
EOF
}
# A release that was removed and came back with a log in it.
leftover() { mkdir -p "${H}/releases/$1/storage/logs"; touch "${H}/releases/$1/storage/logs/laravel-2026-12-11.log"; }

# ── the programs of an app that are not Cipi's ───────────────
echo "--- supervisor_stray_programs"
call "supervisor_stray_programs ${APP}"
[[ $RC -eq 0 && -z "$OUT" ]] && pass "no file in conf.d: nothing, status 0" || fail "empty conf.d: rc=${RC} '${OUT}'"
stray_horizon
# Cipi's own files of the app, another app's, and a file with two programs.
cat > "${SUP}/${APP}.conf" <<EOF
[program:${APP}-horizon]
command=${SB}/bin/php8.4 ${H}/current/artisan horizon
user=${APP}
EOF
printf '[program:%s-ssr-0]\ncommand=node %s/current/ssr.js\nuser=%s\n' "$APP" "$H" "$APP" > "${SUP}/${APP}-node.conf"
printf '[program:blog-worker-default]\ncommand=php %s/home/blog/current/artisan queue:work\nuser=blog\n' "$SB" > "${SUP}/blog.conf"
cat > "${SUP}/extra.conf" <<EOF
; two programs and a group
[program:pulse]
directory = ${H}/current
command   = php artisan pulse:check
user      = ${APP}

[program:metrics]
command=/opt/exporter --port 9100

[group:tools]
programs=pulse,metrics
EOF
call "supervisor_stray_programs ${APP}"
want="pulse"$'\t'"${SUP}/extra.conf"$'\t'"${APP}"$'\t'"php artisan pulse:check"$'\n'"horizon"$'\t'"${SUP}/horizon.conf"$'\t'"root"$'\t'"php ${H}/current/artisan horizon"
[[ "$OUT" == "$want" ]] && pass "the two that are not Cipi's: 'horizon' (no user= line: root) and 'pulse' (its directory, the app's user)" \
    || fail "stray programs: $(tr '\n\t' '; ' <<< "$OUT")"
! grep -q "${APP}-horizon\|ssr-0\|blog-worker\|metrics" <<< "$OUT" \
    && pass "not Cipi's own of the app (<app>.conf, <app>-node.conf), not another app's, not a program that names no app" || fail "listed too much: ${OUT}"
call "supervisor_stray_programs blog; supervisor_stray_programs 'x; id'; supervisor_stray_programs ''"
[[ $RC -eq 0 && -z "$OUT" ]] && pass "another app has none; a name that is not an app's is not looked for" || fail "other names: rc=${RC} '${OUT}'"
call "supervisor_stray_remove_cmd horizon '${SUP}/horizon.conf'; supervisor_stray_remove_cmd pulse '${SUP}/extra.conf'"
[[ "$OUT" == "rm ${SUP}/horizon.conf && supervisorctl reread && supervisorctl update"$'\n'"take the [program:pulse] block out of ${SUP}/extra.conf, then: supervisorctl reread && supervisorctl update" ]] \
    && pass "to be rid of one: the file when the program is alone in it, its block otherwise" || fail "remove commands: ${OUT}"

# ── cipi deploy ──────────────────────────────────────────────
echo "--- cipi deploy ${APP}: a deploy that goes through"
scenario ok; cipi deploy "$APP"
[[ $RC -eq 0 ]] && grep -q "Deploy completed  (release 84" <<< "$OUT" && ! grep -q 'WARN' <<< "$OUT" \
    && pass "exit 0, 'Deploy completed (release 84…)', no warning (the stand-ins make a deploy)" || fail "ok: rc=${RC} $(tail -4 <<< "$OUT" | tr '\n' ' ')"

echo "--- cipi deploy ${APP}: live, and Deployer cannot remove release 74"
leftover 74
scenario "cleanup 74"; cipi deploy "$APP"
[[ $RC -eq 0 ]] && pass "exit 0" || fail "exit ${RC}: $(grep -E 'ERROR|WARN' <<< "$OUT" | head -3 | tr '\n' ' ')"
grep -q "Deploy completed  (release 85" <<< "$OUT" && ! grep -q 'Deploy failed' <<< "$OUT" \
    && pass "'Deploy completed (release 85…)', not 'Deploy failed'" || fail "said: $(grep -E 'Deploy (completed|failed)' <<< "$OUT")"
[[ "$(release)" == "85" ]] && pass "(release 85 is the one serving)" || fail "current is $(release)"
grep -q "WARN.*The release is live, but Deployer could not remove the old release 74: files in it are .*, not ${APP}'s" <<< "$OUT" \
    && pass "the warning: live, release 74 not removed, files that are not the app's" || fail "no such warning: $(grep WARN <<< "$OUT")"
if [[ "$FOREIGN" == true ]]; then
    grep -q "files in it are root's, not ${APP}'s" <<< "$OUT" && pass "whose they are: root's" || fail "owner: $(grep 'files in it' <<< "$OUT")"
else
    echo "  (not root: nothing here can be another user's — 'whose the files are' is not checked)"
fi
grep -q "Supervisor runs 'horizon' as root from ${SUP}/horizon.conf, which is not one of Cipi's" <<< "$OUT" \
    && grep -q "php ${H}/current/artisan horizon" <<< "$OUT" \
    && pass "the program is named: 'horizon', as root, its file, its command" || fail "the program is not named: ${OUT}"
grep -qF "rm ${SUP}/horizon.conf && supervisorctl reread && supervisorctl update" <<< "$OUT" \
    && grep -qF "rm -rf ${H}/releases/74 && cipi app fix-permissions ${APP}" <<< "$OUT" \
    && pass "and the two commands: remove it, then the leftover and the permissions" || fail "commands: $(grep -E '^ +rm ' <<< "$OUT")"
! grep -q "'pulse'" <<< "$OUT" && pass "a program run as the app's own user is not blamed for it" || fail "pulse was named: $(grep pulse <<< "$OUT")"
grep -q 'Post-deploy' <<< "$OUT" && pass "what follows a deploy ran (the post-deploy steps)" || fail "the post-deploy steps did not run: $(tail -3 <<< "$OUT")"
grep -q 'old releases not removed (74): the release is live and the deploy goes on (Deployer exit 1)' "$LOG" \
    && [[ "$(grep '===== deploy ' "$LOG" | tail -1)" == *"===== deploy OK  app=${APP} release=85 "*"exit=0 ====="* ]] \
    && pass "the deploy log: the line that says it, and 'deploy OK … release=85 … exit=0'" || fail "log: $(tail -3 "$LOG" | tr '\n' ' ')"
grep -q "^Cipi deploy succeeded: ${APP} release 85" "${SB}/mail" && grep -q "^Old releases: NOT removed (74)" "${SB}/mail" && ! grep -q 'FAILED' "${SB}/mail" \
    && pass "the mail: 'deploy succeeded', with 'Old releases: NOT removed (74)'" || fail "mail: $(head -3 "${SB}/mail" | tr '\n' ' ')"
grep -q '^Previous release: 84$' "${SB}/mail" && grep -q "^Deploy log: ${LOG}\$" "${SB}/mail" \
    && pass "(and 'Previous release' on a line of its own: it was glued to the end of the line before it)" || fail "mail lines: $(grep -n 'Previous release' "${SB}/mail")"

leftover 65
scenario "cleanup 65 74"; cipi deploy "$APP"
[[ $RC -eq 0 ]] && grep -q "could not remove the old release 65, 74:" <<< "$OUT" && grep -qF "rm -rf ${H}/releases/65 ${H}/releases/74 && cipi app fix-permissions" <<< "$OUT" \
    && pass "two releases left behind: both named, both in the command" || fail "two releases: rc=${RC} $(grep -E 'WARN|rm -rf' <<< "$OUT")"

rm -f "${SUP}/horizon.conf"
scenario "cleanup 74"; cipi deploy "$APP"
[[ $RC -eq 0 ]] && grep -q "No Supervisor program outside Cipi's names this app" <<< "$OUT" && grep -qF "ps -eo user:20,pid,lstart,args | grep '[/]home/${APP}/'" <<< "$OUT" \
    && pass "no such program: said, with how to look for what does write there" || fail "no stray program: rc=${RC} ${OUT}"
stray_horizon

echo "--- cipi deploy ${APP}: a failure after the switch that is not the cleanup"
scenario restart; cipi deploy "$APP"
[[ $RC -eq 1 ]] && grep -q 'Deploy failed (exit 1)' <<< "$OUT" && pass "still a failed deploy, exit 1" || fail "restart: rc=${RC} $(grep -E 'Deploy' <<< "$OUT")"
grep -q "WARN.*Release $(release) is live all the same: Deployer stopped after the switch" <<< "$OUT" \
    && pass "and it says the release is live" || fail "restart: $(grep WARN <<< "$OUT")"
grep -q "Deployer stopped after it had switched to release $(release): that release is live" "${SB}/mail" && grep -q "^Release live: $(release)" "${SB}/mail" \
    && ! grep -q 'Nothing was published' "${SB}/mail" && pass "the mail too, instead of 'Nothing was published — the previous release is still serving'" || fail "mail: $(sed -n 2,3p "${SB}/mail")"

echo "--- cipi deploy ${APP}: a failure before the switch"
before=$(release)
scenario build; cipi deploy "$APP"
[[ $RC -eq 1 ]] && grep -q 'Deploy failed (exit 1)' <<< "$OUT" && ! grep -q 'is live all the same\|could not remove' <<< "$OUT" && [[ "$(release)" == "$before" ]] \
    && pass "a failed deploy, as before: exit 1, release ${before} still serving, nothing said of a switch" || fail "build: rc=${RC} $(grep -E 'WARN|ERROR' <<< "$OUT" | tr '\n' ' ')"
grep -q 'Nothing was published — the previous release is still serving' "${SB}/mail" && grep -q "^Release still live: ${before}" "${SB}/mail" \
    && pass "the mail: 'Nothing was published', which is true of it" || fail "mail: $(sed -n 2,3p "${SB}/mail")"

echo "--- _deploy_cleanup_only: which runs it takes"
only() { call "source \"\${CIPI_LIB}/deploy.sh\"; r=\$(_deploy_cleanup_only ${APP} '${TMP}/case.log' $1 $2) && echo \"yes:\${r}\" || echo no"; }
banner() { printf '[2026-12-11 14:00:00] ===== deploy start  app=%s trigger=cli branch=main from-release=83 =====\n' "$APP"; }
ts() { sed 's/^/[2026-12-11 14:00:01] /'; }
cleanup_run() { { banner; printf 'task deploy:symlink\ntask deploy:unlock\ntask deploy:cleanup\n[localhost] err rm: cannot remove '"'%s/releases/74/a.log'"': Permission denied\ntask deploy:failed\n' "$H" | ts; }; }
cleanup_run > "${TMP}/case.log"
only 83 84; [[ "$OUT" == "yes:74" ]] && pass "symlink, then a failure in deploy:cleanup: yes, and the release it names" || fail "cleanup run: ${OUT}"
only 84 84; [[ "$OUT" == "no" ]] && pass "…but not when the release serving did not change" || fail "same release: ${OUT}"
only 83 ""; [[ "$OUT" == "no" ]] && pass "…nor with no release serving" || fail "no release: ${OUT}"
{ banner; printf 'task deploy:vendors\ntask deploy:failed\n' | ts; } > "${TMP}/case.log"
only 83 84; [[ "$OUT" == "no" ]] && pass "a failure in another step: no" || fail "vendors: ${OUT}"
{ cleanup_run; printf '[2026-12-11 14:00:02] ===== deploy FAILED  app=%s release=84 duration=1s exit=1 =====\n\n' "$APP"; banner; printf 'task deploy:symlink\ntask workers:restart\ntask deploy:failed\n' | ts; } > "${TMP}/case.log"
only 84 85; [[ "$OUT" == "no" ]] && pass "the run before failed on its cleanup, this one on something else: no (each run is read on its own)" || fail "two runs: ${OUT}"
{ banner; printf 'task deploy:symlink\ntask deploy:cleanup\n[localhost] The command "rm -rf x" exceeded the timeout of 300 seconds.\ntask deploy:failed\n' | ts; } > "${TMP}/case.log"
only 83 84; [[ "$OUT" == "yes:" ]] && pass "a cleanup that failed without an 'rm: cannot remove': yes, with no release to name" || fail "cleanup timeout: ${OUT}"
{ banner; printf 'task deploy:symlink\ntask deploy:cleanup\ntask deploy:success\n' | ts; } > "${TMP}/case.log"
only 83 84; [[ "$OUT" == "no" ]] && pass "a run that did not fail: no" || fail "ok run: ${OUT}"

# ── the deploy of a push ─────────────────────────────────────
echo "--- cipi-app-deploy (a push): live, and Deployer cannot remove release 74"
push() {
    RC=0
    OUT=$(cd / && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="$H" bash "${L}/cipi-app-deploy.sh" "$APP" 8.4 webhook 2>&1 </dev/null) || RC=$?
}
scenario "cleanup 74"; rm -f "${H}/.dep/cipi-paused-commit"; push
[[ $RC -eq 0 ]] && pass "exit 0" || fail "exit ${RC}: ${OUT} $(tail -2 "$LOG" | tr '\n' ' ')"
[[ "$(grep '===== deploy ' "$LOG" | tail -1)" == *"===== deploy OK  app=${APP} release=$(release) "*"exit=0 ====="* ]] \
    && grep -q "old releases not removed (74): files in them are not ${APP}'s — the release is live and the deploy goes on (Deployer exit 1). Who writes them: sudo cipi pending" "$LOG" \
    && pass "the deploy log: 'deploy OK', and the line that says what was left and where to ask" || fail "log: $(tail -4 "$LOG" | tr '\n' ' ')"
[[ ! -e "${H}/.dep/cipi-paused-commit" ]] && pass "the automatic deploys of that commit are not paused" || fail "paused: $(cat "${H}/.dep/cipi-paused-commit")"
grep -q "^${APP} deploy-ok 0 " "${SB}/notify" && grep -q '^Old releases: NOT removed (74)' "${SB}/notify" && ! grep -q "^${APP} deploy 1 " "${SB}/notify" \
    && pass "the notification: deploy-ok, with 'Old releases: NOT removed (74)'" || fail "notify: $(head -2 "${SB}/notify" | tr '\n' ' ')"
grep -q 'post-deploy healthcheck' "$LOG" && pass "what follows a deploy ran (the healthcheck)" || fail "no healthcheck after it: $(tail -3 "$LOG" | tr '\n' ' ')"
scenario restart; push
[[ $RC -eq 1 ]] && [[ "$(grep '===== deploy ' "$LOG" | tail -1)" == *"===== deploy FAILED "* ]] && grep -q "^${APP} deploy 1 " "${SB}/notify" && [[ -f "${H}/.dep/cipi-paused-commit" ]] \
    && pass "a failure after the switch that is not the cleanup: FAILED, notified and paused, as before" || fail "restart: rc=${RC} $(grep '===== deploy ' "$LOG" | tail -1)"
scenario ok; push
[[ $RC -eq 0 ]] && ! grep -q 'Old releases' "${SB}/notify" && pass "a push that deploys: nothing said of old releases" || fail "ok push: rc=${RC} $(cat "${SB}/notify")"

# ── Horizon, and where the programs are shown ────────────────
echo "--- deploy_horizon_state: Horizon already run by a program that is not Cipi's"
mkdir -p "${H}/current/vendor/laravel/horizon"; : > "${H}/current/vendor/laravel/horizon/composer.json"
printf 'QUEUE_CONNECTION=redis\n' > "${H}/shared/.env"
rm -f "${SUP}/${APP}.conf"
HZ="source \"\${CIPI_LIB}/deploy.sh\"; app_read() { cat \"\$2\"; }"
call "${HZ}; deploy_horizon_state ${APP}"
[[ "$OUT" == "stray:horizon" ]] && pass "'stray:horizon', not 'enable': Cipi's Horizon is not started next to it" || fail "state with a stray Horizon: '${OUT}'"
call "${HZ}; _horizon_enable() { echo ENABLED; }; app_set() { :; }; _deploy_horizon_detect ${APP}"
! grep -q 'ENABLED' <<< "$OUT" && grep -q "WARN.*Horizon of '${APP}' is run by 'horizon', a Supervisor program that is not Cipi's (${SUP}/horizon.conf, as root)" <<< "$OUT" \
    && grep -qF "cipi worker horizon enable ${APP}" <<< "$OUT" && grep -qF "rm ${SUP}/horizon.conf" <<< "$OUT" \
    && pass "the deploy says so, with the two commands that hand Horizon to Cipi" || fail "detect: ${OUT}"
rm -f "${SUP}/horizon.conf"
call "${HZ}; deploy_horizon_state ${APP}"
[[ "$OUT" == "enable" ]] && pass "without it: 'enable', as before (pulse is not Horizon)" || fail "state without it: '${OUT}'"
stray_horizon

echo "--- cipi pending, cipi worker list"
cipi pending
grep -q "Supervisor runs 'horizon' for the app '${APP}' as root, from ${SUP}/horizon.conf, which is not one of Cipi's" <<< "$OUT" \
    && grep -qF "rm ${SUP}/horizon.conf && supervisorctl reread && supervisorctl update   (then: cipi app fix-permissions ${APP})" <<< "$OUT" \
    && pass "cipi pending: the program run as root, and what to run" || fail "pending: $(grep -i -A1 supervisor <<< "$OUT")"
! grep -q "'pulse'" <<< "$OUT" && pass "…not the one run as the app's own user" || fail "pending names pulse: $(grep pulse <<< "$OUT")"
cipi pending --json
jq -e --arg id "stray-program-${APP}-horizon" 'any(.. | objects; .id? == $id)' <<< "$OUT" >/dev/null 2>&1 \
    && pass "cipi pending --json: id stray-program-${APP}-horizon" || fail "pending --json: $(head -c 300 <<< "$OUT")"
cipi worker list "$APP"
[[ $RC -eq 0 ]] && grep -q "Not Cipi's: Supervisor also runs 'horizon' for this app, as root, from ${SUP}/horizon.conf" <<< "$OUT" \
    && grep -q "Not Cipi's: Supervisor also runs 'pulse' for this app, as ${APP}" <<< "$OUT" \
    && pass "cipi worker list: both, each with whom it runs as" || fail "worker list: rc=${RC} ${OUT}"
rm -f "${SUP}/horizon.conf" "${SUP}/extra.conf"
cipi worker list "$APP"
[[ $RC -eq 0 ]] && ! grep -q "Not Cipi's" <<< "$OUT" && pass "with none: nothing added" || fail "worker list, none: rc=${RC} ${OUT}"
cipi pending
! grep -q "Supervisor runs" <<< "$OUT" && pass "…and nothing in cipi pending" || fail "pending, none: $(grep Supervisor <<< "$OUT")"

# ── started from a folder that is gone ───────────────────────
echo "--- cipi from a folder that was removed under the shell"
mkdir -p "${TMP}/gone"
gone=$(cd "${TMP}/gone" && rmdir "${TMP}/gone" \
    && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash "${SB}/cipi" worker list "$APP" 2>&1 </dev/null) || true
n=$(grep -c 'job-working-directory' <<< "$gone" || true)
[[ "$n" -eq 0 ]] && grep -q 'No workers\|Workers for' <<< "$gone" \
    && pass "no 'job-working-directory: error retrieving current directory' (bash's own one line at its start apart), and the command runs" \
    || fail "${n} 'job-working-directory' line(s): $(grep -m2 'job-working' <<< "$gone") — $(tail -1 <<< "$gone")"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
