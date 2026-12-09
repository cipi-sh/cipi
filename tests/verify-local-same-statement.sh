#!/bin/bash
# #611 — every deploy.post step of a webhook deploy failed before it started:
#
#   post-deploy [1/1]: artisan inertia:stop-ssr
#   /opt/cipi/lib/yml.sh: line 3477: home: unbound variable
#   [ERROR]   artisan not found in
#
# `local app="$1" home="/home/${app}" wd="$home"`: bash expands every word of
# a `local` before it assigns any of them, so `$home` and `${app}` were the
# caller's. `cipi deploy` worked by chance — _deploy_run has a `local home` of
# its own — while the webhook runner (cipi-app-post-deploy), `cipi yml
# post-deploy` and the crontab lines of cipi.yml `crons:` had none: the steps
# never ran, and each cron line was written `cd  && …`, which ran from the
# app's home instead of the live release. _yml_post_deploy_is_custom and
# _node_upstream_ensure took `${app}` from their caller the same way.
#
# The webhook runner runs here for real, on a made-up app and a cipi.yml with
# the step of the report; the helpers are called with nothing of theirs in the
# caller's scope; migration 5.28.1 puts right the crontab lines already
# written; and no `local`/`declare`/`export` in Cipi's scripts may read a name
# it assigns itself.
# Run from repo root: bash tests/verify-local-same-statement.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== a local that reads its own names (#611) ==="
for c in jq python3; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
for f in yml.sh node.sh cipi-app-post-deploy.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done

# ── the sandbox ──────────────────────────────────────────────
# /home/ becomes $SB/home/, /usr/bin/php the stand-in below, /opt/cipi/lib
# the rewritten copy, /etc/nginx/conf.d/ $SB/nginx/.
SB="${TMP}/sb"
mkdir -p "$SB/bin" "$SB/lib" "$SB/nginx" "$SB/log"
# The runner must run as the app's user or as root. As root, it switches to
# the app's user with sudo: here a stand-in that only drops `-u <user>`.
if [[ "$(id -u)" -eq 0 ]]; then
    APP="demoapp"
    printf '#!/bin/bash\n[[ "${1:-}" == "-u" ]] && shift 2\nexec "$@"\n' > "$SB/bin/sudo"
    chmod +x "$SB/bin/sudo"
else
    APP="$(id -un)"
fi
H="${SB}/home/${APP}"
mkdir -p "${H}/current" "${H}/shared" "${H}/logs"
touch "${H}/current/artisan"
# The PHP the runner calls: says where it ran and with what.
cat > "$SB/bin/php8.4" <<PHP
#!/bin/bash
printf '%s|%s\n' "\$(pwd -P)" "\$*" >> "${SB}/php-calls"
exit 0
PHP
chmod +x "$SB/bin/php8.4"
cat > "${H}/current/cipi.yml" <<'YML'
version: 1
deploy:
  post:
    - artisan inertia:stop-ssr
YML

rewrite() {
    sed -e "s|/home/|${SB}/home/|g" -e "s|/usr/bin/php|${SB}/bin/php|g" \
        -e "s|/opt/cipi/lib|${SB}/lib|g" -e "s|/etc/nginx/conf.d/|${SB}/nginx/|g" "$1"
}
rewrite "${LIB}/yml.sh" > "$SB/lib/yml.sh"
rewrite "${LIB}/cipi-app-post-deploy.sh" > "$SB/runner.sh"

# ── the webhook runner, as cipi-app-deploy calls it ──────────
if [[ "$APP" =~ ^[a-z][a-z0-9]{2,31}$ ]]; then
    LOG="$SB/log/deploy.log"; : > "$LOG"; : > "$SB/php-calls"
    rc=0
    env -i PATH="$SB/bin:/usr/local/bin:/usr/bin:/bin" HOME="$H" CIPI_LIB="$SB/lib" \
        bash "$SB/runner.sh" "$APP" 8.4 "$LOG" > "$SB/runner.out" 2> "$SB/runner.err" || rc=$?
    [[ $rc -eq 0 ]] && pass "cipi-app-post-deploy exits 0" || fail "cipi-app-post-deploy exits ${rc}: $(tail -3 "$LOG" | tr '\n' ' ')"
    ! grep -q 'unbound variable' "$LOG" "$SB/runner.err" \
        && pass "no 'unbound variable'" || fail "unbound variable: $(grep -h 'unbound variable' "$LOG" "$SB/runner.err" | head -1)"
    grep -q 'post-deploy \[1/1\]: artisan inertia:stop-ssr' "$LOG" \
        && pass "the step of the report is run" || fail "the step is not in the log: $(tr '\n' ' ' < "$LOG")"
    grep -q 'post-deploy summary: 1 step(s) OK (exit=0)' "$LOG" \
        && pass "summary: 1 step(s) OK (exit=0)" || fail "summary: $(grep 'summary' "$LOG")"
    ! grep -q 'artisan not found' "$LOG" \
        && pass "no 'artisan not found in'" || fail "$(grep 'artisan not found' "$LOG")"
    [[ "$(cat "$SB/php-calls")" == "${H}/current|artisan inertia:stop-ssr" ]] \
        && pass "php8.4 artisan inertia:stop-ssr, run in ~/current" || fail "php ran: '$(cat "$SB/php-calls")'"
else
    echo "  (the runner wants the app's user or root, and '$(id -un)' is not an app name: run as root for its checks)"
fi

# ── the helpers, with nothing of theirs in the caller's scope ─
# Each check in a shell of its own, with set -u as in cipi and the runner, and
# no `app`, `home` or `wd` around it — or, where said, the wrong ones.
helper() {
    env -i PATH="$SB/bin:/usr/local/bin:/usr/bin:/bin" SB="$SB" APP="$APP" \
        bash -c 'set -uo pipefail
                 RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
                 warn() { :; }; error() { :; }; step() { :; }; info() { :; }; success() { :; }
                 source "$SB/lib/yml.sh"
                 '"$1" 2>&1
}

out=$(helper '_yml_post_deploy_workdir "$APP"')
[[ "$out" == "${H}/current" ]] && pass "workdir: ~/current" || fail "workdir: '${out}'"

out=$(helper 'f() { local app=other home=/nowhere; _yml_post_deploy_workdir "$APP"; }; f')
[[ "$out" == "${H}/current" ]] \
    && pass "workdir: the caller's app and home are not read" || fail "workdir with a caller's app=other home=/nowhere: '${out}'"

mv "${H}/current" "${H}/current.off"; mkdir -p "${H}/htdocs"
out=$(helper '_yml_post_deploy_workdir "$APP"')
[[ "$out" == "${H}/htdocs" ]] && pass "workdir: ~/htdocs for a custom app" || fail "workdir (custom): '${out}'"
out=$(helper '_yml_post_deploy_is_custom "$APP" && echo custom || echo laravel')
[[ "$out" == "custom" ]] && pass "is_custom: a custom app is" || fail "is_custom (custom): '${out}'"
rmdir "${H}/htdocs"
out=$(helper '_yml_post_deploy_workdir "$APP"')
[[ "$out" == "${H}" ]] && pass "workdir: the home with neither" || fail "workdir (neither): '${out}'"
mv "${H}/current.off" "${H}/current"
out=$(helper '_yml_post_deploy_is_custom "$APP" && echo custom || echo laravel')
[[ "$out" == "laravel" ]] && pass "is_custom: a Laravel app is not" || fail "is_custom (laravel): '${out}'"

# `cipi yml post-deploy <app>` and `cipi deploy` call the runner with root's
# shell: set -e on, the app named only in the arguments.
: > "$SB/php-calls"
out=$(helper 'set -e; cipi_notify() { :; }
              s=$(_yml_post_deploy_run "$APP" 8.4 "$SB/log/cli.log" true self); echo "rc=$? $s"')
[[ "$out" == "rc=0 1 step(s) OK" ]] && pass "post-deploy run under set -e: 1 step(s) OK" || fail "post-deploy run under set -e: '${out}'"
[[ "$(cat "$SB/php-calls")" == "${H}/current|artisan inertia:stop-ssr" ]] \
    && pass "… from ~/current" || fail "… php ran: '$(cat "$SB/php-calls")'"

# cipi.yml `crons:` — the crontab line goes to the live release.
out=$(helper 'app_get() { echo 8.4; }
              _YML_DATA=$(jq -nc "{crons: [{cron: \"* * * * *\", run: \"artisan\", argv: [\"schedule:run\"]}]}")
              _yml_crons_lines "$APP"')
[[ "$out" == "* * * * * cd ${H}/current && env PATH=/usr/local/bin:/usr/bin:/bin CI=true ${SB}/bin/php8.4 artisan schedule:run >> ${H}/logs/cron.log 2>&1 # cipi-yml" ]] \
    && pass "crons: cd ~/current && … artisan schedule:run" || fail "crons line: '${out}'"

# lib/node.sh — the upstream of a Node SSR app, for the app it is given.
rewrite "${LIB}/node.sh" | sed -n '/^_node_upstream_ensure() {/,/^}/p' > "$SB/node-upstream.sh"
printf '{"%s":{"node_ports":[3101]}}\n' "$APP" > "$SB/apps.json"
out=$(env -i PATH="/usr/local/bin:/usr/bin:/bin" SB="$SB" APP="$APP" bash -c 'set -uo pipefail
          vault_read() { cat "$SB/apps.json"; }
          source "$SB/node-upstream.sh"
          f() { local app=other; _node_upstream_ensure "$APP"; }; f && ls "$SB/nginx"' 2>&1)
[[ "$out" == "cipi-node-${APP}.conf" ]] \
    && pass "node upstream: cipi-node-${APP}.conf, not the caller's app" || fail "node upstream wrote: '${out}'"
grep -q 'server 127.0.0.1:3101;' "$SB/nginx/cipi-node-${APP}.conf" 2>/dev/null \
    && pass "node upstream: 127.0.0.1:3101" || fail "node upstream: $(cat "$SB/nginx/cipi-node-${APP}.conf" 2>/dev/null)"

# ── migration 5.28.1: the cipi.yml crontab lines get their folder ──
# Run for real, as self-update runs it, on a copy of lib/ whose /home/ is the
# sandbox's; crontab and id are stand-ins that know three apps.
MIG="${TMP}/mig"
mkdir -p "$MIG/bin" "$MIG/cfg" "$MIG/log" "$MIG/cron" "$MIG/home/shop/current" "$MIG/home/blog/htdocs" "$MIG/home/idle"
cp -r "$LIB" "$MIG/lib"
sed -i -e "s|/home/|${MIG}/home/|g" "$MIG/lib/yml.sh"
printf '{"shop":{},"blog":{},"idle":{},"ghost":{}}\n' > "$MIG/cfg/apps.json"
cat > "$MIG/bin/crontab" <<CRON
#!/bin/bash
[[ "\$1" == "-u" ]] || exit 2
f="${MIG}/cron/\$2"
case "\$3" in
    -l) [[ -f "\$f" ]] && cat "\$f" || { echo "no crontab for \$2" >&2; exit 1; } ;;
    -)  cat > "\$f" ;;
esac
CRON
cat > "$MIG/bin/id" <<'ID'
#!/bin/bash
case "${1:-}" in shop|blog|idle) exit 0 ;; ghost) exit 1 ;; esac
exec /usr/bin/id "$@"
ID
chmod +x "$MIG/bin/crontab" "$MIG/bin/id"
E='env PATH=/usr/local/bin:/usr/bin:/bin CI=true'
{
    echo '# m h dom mon dow command'
    echo "* * * * * cd  && ${E} /usr/bin/php8.4 artisan schedule:run >> /home/shop/logs/cron.log 2>&1 # cipi-yml"
    echo "0 3 * * * cd  && ${E} npm run nightly >> /home/shop/logs/cron.log 2>&1 # cipi-yml"
    echo '#* * * * * cd  && echo commented # cipi-yml'
    echo '* * * * * cd  && echo not-cipi-yml'
    echo '* * * * * cd /home/shop/current && /usr/bin/php8.4 artisan schedule:run >> /dev/null 2>&1'
} > "$MIG/cron/shop"
echo "*/5 * * * * cd  && ${E} php tick.php >> /home/blog/logs/cron.log 2>&1 # cipi-yml" > "$MIG/cron/blog"
echo "@daily cd  && ${E} composer x >> /home/idle/logs/cron.log 2>&1 # cipi-yml" > "$MIG/cron/idle"
cp "$MIG/cron/shop" "$MIG/shop.before"
migrate() {
    env -i PATH="$MIG/bin:/usr/local/bin:/usr/bin:/bin" HOME="$MIG" \
        CIPI_LIB="$MIG/lib" CIPI_CONFIG="$MIG/cfg" CIPI_LOG="$MIG/log" \
        bash -c 'set -euo pipefail; bash "${CIPI_LIB}/migrations/5.28.1.sh"' 2>&1
}
bash -n "${LIB}/migrations/5.28.1.sh" && pass "migration 5.28.1 parses" || fail "migration 5.28.1 parse"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && pass "migration 5.28.1 exits 0" || fail "migration exits ${rc}: ${out}"
grep -q 'the cipi.yml lines of 3 app(s)' <<< "$out" && pass "… and says 3 apps" || fail "migration said: ${out}"
expect_shop=$(sed -e "2,3s| cd  \&\& | cd ${MIG}/home/shop/current \&\& |" "$MIG/shop.before")
[[ "$(cat "$MIG/cron/shop")" == "$expect_shop" ]] \
    && pass "shop: its two cipi.yml lines cd to ~/current, the other four are as they were" \
    || fail "shop's crontab: $(diff "$MIG/shop.before" "$MIG/cron/shop" | tr '\n' ' ')"
[[ "$(cat "$MIG/cron/blog")" == "*/5 * * * * cd ${MIG}/home/blog/htdocs && ${E} php tick.php >> /home/blog/logs/cron.log 2>&1 # cipi-yml" ]] \
    && pass "blog (custom): cd ~/htdocs" || fail "blog's crontab: $(cat "$MIG/cron/blog")"
[[ "$(cat "$MIG/cron/idle")" == "@daily cd ${MIG}/home/idle && ${E} composer x >> /home/idle/logs/cron.log 2>&1 # cipi-yml" ]] \
    && pass "idle (neither): cd to the home, as apply writes it" || fail "idle's crontab: $(cat "$MIG/cron/idle")"
[[ ! -e "$MIG/cron/ghost" ]] && pass "an app without its user: no crontab written" || fail "ghost got a crontab"
cp "$MIG/cron/shop" "$MIG/shop.after"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && cmp -s "$MIG/cron/shop" "$MIG/shop.after" && ! grep -q 'crontab:' <<< "$out" \
    && pass "run again: nothing to do, nothing written" || fail "second run: rc=${rc} ${out}"

# ── no local, declare or export reads a name it assigns itself ─
SCAN="${TMP}/scan.py"
cat > "$SCAN" <<'PY'
import re, sys
DECL = re.compile(r'^\s*(?:[^#]*?(?:;|&&|\|\||\bthen|\bdo|\{)\s*)?(local|declare|typeset|readonly|export)\b((?:\s+-[a-zA-Z]+)*)\s+(.*)$')
ASSIGN = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)(?:\[[^]]*\])?\+?=(.*)$', re.S)

def words(s):
    out, cur, i, depth, q = [], '', 0, 0, None
    while i < len(s):
        c = s[i]
        if q:
            cur += c
            if c == '\\' and q == '"' and i + 1 < len(s):
                cur += s[i + 1]; i += 2; continue
            if c == q: q = None
        elif c in '"\'':
            q = c; cur += c
        elif c == '\\' and i + 1 < len(s):
            cur += c + s[i + 1]; i += 2; continue
        elif c in '({':
            depth += 1; cur += c
        elif c in ')}':
            depth -= 1; cur += c
            if depth < 0: break
        elif depth == 0 and c in ';&|':
            break
        elif depth == 0 and c == '#' and cur == '':
            break
        elif depth == 0 and c.isspace():
            if cur: out.append(cur); cur = ''
        else:
            cur += c
        i += 1
    if cur: out.append(cur)
    return out

def reads(value, name):
    v = re.sub(r"'[^']*'", "", value)
    if re.search(r'\$(?:\{[#!]?%s\b|%s\b)' % (re.escape(name), re.escape(name)), v):
        return True
    return any(re.search(r'(?<![A-Za-z0-9_$])%s\b' % re.escape(name), a)
               for a in re.findall(r'\$\(\((.*?)\)\)', v))

hits = 0
for path in sys.argv[1:]:
    lines = open(path, encoding='utf-8', errors='replace').read().split('\n')
    i = 0
    while i < len(lines):
        line, start = lines[i], i
        while line.endswith('\\') and i + 1 < len(lines):
            i += 1; line = line[:-1] + ' ' + lines[i]
        m = DECL.match(line)
        if m:
            seen = []
            for w in words(m.group(3)):
                a = ASSIGN.match(w)
                if not a: continue
                bad = [s for s in seen if reads(a.group(2), s)]
                if bad:
                    hits += 1
                    print("%s:%d: %s= reads %s, assigned by the same %s" % (path, start + 1, a.group(1), ','.join(bad), m.group(1)))
                seen.append(a.group(1))
        i += 1
sys.exit(1 if hits else 0)
PY
# The guard itself: it must see the forms bash gets wrong, and only those.
cat > "${TMP}/probe.sh" <<'SH'
f1() { local app="$1" home="/home/${app}" wd="$home"; }
f2() { local -r a=1 b=${a%/}; }
f3() { true && declare n=1 m=$(( n + 1 )); }
export A=1 B="$A"
f4() { local a=1 \
        b="$a"; }
f5() { local a=1; local b="$a"; }
f6() { local a=1 b='$a'; }
SH
probe=$(python3 -I "$SCAN" "${TMP}/probe.sh" | sed 's/.*probe.sh:\([0-9]*\):.*/\1/' | sort -u | paste -sd, -)
[[ "$probe" == "1,2,3,4,5" ]] && pass "the guard finds the five forms and not the two right ones" || fail "the guard found lines: ${probe}"

mapfile -t scripts < <(cd "$ROOT" && { find lib scripts -type f -name '*.sh' 2>/dev/null; printf '%s\n' cipi setup.sh; \
    grep -rlE '^#!.*\b(ba)?sh\b' lib scripts 2>/dev/null; } | sort -u)
found=$(cd "$ROOT" && python3 -I "$SCAN" "${scripts[@]}")
[[ -z "$found" ]] && pass "no local/declare/export reads its own names (${#scripts[@]} scripts)" \
    || { fail "a local/declare/export reads its own names:"; printf '        %s\n' "$found" >&2; }

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
