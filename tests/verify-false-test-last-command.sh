#!/bin/bash
# #630, #631 — a command that did its work, or had not started it, and then:
#
#   $ sudo cipi monitor set disk --warn=85 --crit=95
#   ✓ disk: warn = 85
#   ✓ disk: crit = 95
#   [ERROR] Stopped unexpectedly at monitor.sh:875 in monitor_command() (exit 1): (( w >= c ))
#
#   $ sudo cipi php entry test index.php          (a custom app served from htdocs itself)
#   [ERROR] Stopped unexpectedly at php.sh:153 in _php_entry() (exit 1): root="/home/${app}/htdocs$(…)"
#
# `[[ test ]] && command` is false when the test is, and that is the status of
# whatever it is the last command of. Three places make it the end of cipi,
# which runs under `set -e`:
#   - a function: `(( w >= c )) && warn …` closed _mon_set, so thresholds
#     in the right order (the test false) made _mon_set return 1 to
#     monitor_command, which had only called it;
#   - a $(…) assigned on a line of its own: an assignment takes the status of
#     its last command substitution, and in _php_entry that one ended in
#     `[[ -n "$d" && "$d" != "/" ]] && echo "/${d#/}"` — false for a custom
#     app with no docroot, which is the docroot `cipi app create` proposes;
#   - a sourced file: `source` returns its last command's status.
# Nothing is wrong with the same list anywhere else: before another command,
# in a loop that something follows, in a function only ever asked `if`.
#
# The others found while reading for the two, all in 5.32.0:
#   - _ini_installed_versions: a server-wide `cipi ini list`, `get`, `set`,
#     `unset` and `reset` stopped on every server without PHP 8.6, the last
#     version its loop tests;
#   - `cipi service status php`, `restart php`: an exit 1 and no output, same server;
#   - `cipi node upgrade` without --restart: stopped after the upgrade;
#   - `cipi app edit <app> --branch=…`, and a deploy that finds the repository's
#     default branch: stopped after the change for a Laravel app with no
#     ~/.cipi/webhook.json (its webhook is cipi/agent's);
#   - `cipi zt tcp add <not a service>`: stopped before "Unknown service";
#   - git_setup_repo: `cipi app create` of a custom app stopped half-way when
#     the forge refused the deploy key;
#   - cipi.yml `aws: storage:` with nothing public, `aws: cache:` without
#     sessions: the plan stopped (`cipi yml plan`, `apply`, a deploy);
#   - _get_session_fingerprint (a key ssh-keygen cannot read),
#     _crowdsec_nginx_files (in a pipeline, under pipefail), _yml_plan_node,
#     and the last line of common.sh and aws.sh.
#
# The commands of the two reports run here for real, on a copy of cipi and
# lib/ whose /etc, /home, /opt and /var/log are a folder; the others are
# called the way cipi calls them. Then every script is read (`bash
# --pretty-print`, which runs nothing) for what the three places have in
# common: no function that is called on a line of its own, no $(…) assigned on
# one, and no file may end in `[[ … ]] && command` or `(( … )) && command`.
# Run from repo root: bash tests/verify-false-test-last-command.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== a false test as the last command (#630, #631) ==="
for c in jq openssl python3; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
bash --pretty-print /dev/null >/dev/null 2>&1 || { echo "  (this bash has no --pretty-print: 5.0 or later)"; exit 1; }
for f in monitor.sh php.sh ini.sh service.sh node.sh zt.sh app.sh git.sh ssh.sh yml.sh crowdsec.sh aws.sh aws-data.sh common.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done

# ── the sandbox ──────────────────────────────────────────────
# cipi and lib/ as they are, their system paths under $SB. /home/ first: the
# other replacements write $SB, which may itself be under a /home/.
SB="${TMP}/sb"
L="${SB}/opt/cipi/lib"; CFG="${SB}/etc/cipi"
mkdir -p "$L" "$CFG" "${SB}/var/log/cipi" "${SB}/home" "${SB}/bin" "${SB}/etc/nginx" \
    "${SB}/etc/php/8.4/fpm/conf.d" "${SB}/etc/php/8.4/cli/conf.d" "${SB}/etc/php/8.5/fpm/conf.d" "${SB}/etc/php/8.5/cli/conf.d"
rewrite() {
    sed -e "s|/home/|${SB}/home/|g" -e "s|/opt/cipi/|${SB}/opt/cipi/|g" -e "s|/etc/cipi|${SB}/etc/cipi|g" \
        -e "s|/var/log/cipi|${SB}/var/log/cipi|g" -e "s|/etc/php/|${SB}/etc/php/|g" -e "s|/etc/nginx/|${SB}/etc/nginx/|g" "$1"
}
for f in "${LIB}"/*.sh; do rewrite "$f" > "${L}/${f##*/}"; done
# Root is asked for by name only: nothing here leaves the folder.
rewrite "${ROOT}/cipi" | sed -e 's/^    if \[\[ \$EUID -ne 0 \]\]; then$/    if false; then/' > "${SB}/cipi"
cp "${ROOT}/version.md" "${CFG}/version"
grep -q "^readonly CIPI_LIB=\"${L}\"$" "${SB}/cipi" && ! grep -q '"/etc/cipi"' "${SB}/cipi" \
    || { echo "  (the sandbox could not be made: cipi's paths are not the ones this test rewrites)"; exit 1; }
# What a real server has and this folder has not: systemd knows PHP-FPM 8.4
# and 8.5 (no 8.6), and nginx is written to and reloaded by two stand-ins that
# say what they were given.
cat > "${SB}/bin/systemctl" <<'STUB'
#!/bin/bash
case "${1:-} ${2:-}" in
    "cat php8.4-fpm.service"|"cat php8.5-fpm.service") exit 0 ;;
    "is-active --quiet") [[ "${3:-}" == php8.4-fpm ]] ;;
    "show "*) echo "" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "${SB}/bin/systemctl"
cat >> "${L}/php.sh" <<STUB
_create_nginx_vhost() { echo "\$1 \$2 \$3 entry=\$(app_get "\$1" php_entry)" >> "${SB}/vhost.log"; }
reload_nginx() { echo reload >> "${SB}/vhost.log"; }
STUB
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
# The real command, as the reports ran it. Its output and status in OUT and RC.
cipi() {
    RC=0
    OUT=$(env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash "${SB}/cipi" "$@" 2>&1 </dev/null | strip) || RC=$?
}
# A function of lib/, called as cipi calls it: on a line of its own, with
# `set -euo pipefail` on. "status=…" is printed only if the shell got that far.
call() {
    RC=0
    OUT=$(env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash -c '
        set -euo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        readonly CIPI_LIB="$1" CIPI_CONFIG="$2" CIPI_LOG="$3"
        source "${CIPI_LIB}/common.sh"
        eval "$4"
        echo "status=0"' _ "$L" "$CFG" "${SB}/var/log/cipi" "$1" 2>&1 </dev/null | strip) || RC=$?
}
stopped() { grep -q 'Stopped unexpectedly' <<< "$OUT"; }
apps() { printf '%s\n' "$1" > "${CFG}/apps.json"; }
apps '{}'

# ── #630: cipi monitor set disk ──────────────────────────────
echo "--- #630: cipi monitor set disk --warn=85 --crit=95"
cipi monitor set disk --warn=85 --crit=95
[[ $RC -eq 0 ]] && pass "exit 0" || fail "exit ${RC}: $(tail -2 <<< "$OUT" | tr '\n' ' ')"
! stopped && pass "no 'Stopped unexpectedly'" || fail "$(grep 'Stopped unexpectedly' <<< "$OUT")"
grep -q 'disk: warn = 85' <<< "$OUT" && grep -q 'disk: crit = 95' <<< "$OUT" && ! grep -q 'WARN' <<< "$OUT" \
    && pass "both values confirmed, and no warning: 85 is below 95" || fail "said: ${OUT}"
cipi monitor list
grep -q 'thresholds:.*warn=85.*crit=95' <<< "$OUT" && pass "cipi monitor list: warn=85 crit=95" || fail "list: $(grep -i 'disk' -A1 <<< "$OUT" | tr '\n' ' ')"
cipi monitor set disk --warn=95 --crit=90
[[ $RC -eq 0 ]] && grep -q 'WARN.*warn (95%) is not below crit (90%)' <<< "$OUT" \
    && pass "warn above crit: saved, exit 0, and the warning is still given" || fail "warn above crit: rc=${RC} ${OUT}"
cipi monitor set disk --warn=90 --crit=90
[[ $RC -eq 0 ]] && grep -q 'WARN.*warn (90%) is not below crit (90%)' <<< "$OUT" && pass "warn equal to crit: the warning" || fail "warn = crit: rc=${RC} ${OUT}"
cipi monitor set disk --warn=70
[[ $RC -eq 0 ]] && ! grep -q 'WARN' <<< "$OUT" && ! stopped && pass "one value alone (--warn=70, crit 90): exit 0" || fail "--warn alone: rc=${RC} ${OUT}"
cipi monitor set load --factor=3
[[ $RC -eq 0 ]] && grep -q 'load: factor = 3' <<< "$OUT" && pass "another check (load) is as it was" || fail "set load: rc=${RC} ${OUT}"
cipi monitor set disk
[[ $RC -eq 1 ]] && grep -q 'Nothing to set' <<< "$OUT" && pass "nothing given: still refused, with its own message" || fail "no value: rc=${RC} ${OUT}"

# ── #631: cipi php entry <app> <file> ────────────────────────
echo "--- #631: cipi php entry test index.php"
mkdir -p "${SB}/home/test/htdocs" "${SB}/home/slash/htdocs" "${SB}/home/sub/htdocs/public" "${SB}/home/shop/current/public"
touch "${SB}/home/test/htdocs/index.php" "${SB}/home/slash/htdocs/index.php" "${SB}/home/sub/htdocs/public/index.php" \
    "${SB}/home/sub/htdocs/tool.php" "${SB}/home/shop/current/public/index.php"
apps '{"test":{"custom":true,"php":"8.4","domain":"test.example","docroot":""},
       "slash":{"custom":true,"php":"8.4","domain":"slash.example","docroot":"/"},
       "nokey":{"custom":true,"php":"8.4","domain":"nokey.example"},
       "sub":{"custom":true,"php":"8.4","domain":"sub.example","docroot":"public"},
       "shop":{"php":"8.4","domain":"shop.example"}}'
entry() { call 'echo "entry=$(app_get '"$1"' php_entry)"'; sed -n 's/^entry=//p' <<< "$OUT"; }   # in a $(…): OUT and RC stay the caller's
: > "${SB}/vhost.log"
cipi php entry test index.php
[[ $RC -eq 0 ]] && pass "exit 0" || fail "exit ${RC}: $(tail -2 <<< "$OUT" | tr '\n' ' ')"
! stopped && pass "no 'Stopped unexpectedly'" || fail "$(grep 'Stopped unexpectedly' <<< "$OUT" | cut -c1-160)"
[[ "$(entry test)" == "index.php" ]] && pass "the entry list is saved: index.php" || fail "apps.json php_entry: '$(entry test)'"
[[ "$(cat "${SB}/vhost.log")" == "test test.example 8.4 entry=index.php"$'\n'"reload" ]] \
    && pass "the vhost is written again with it, and nginx reloaded" || fail "vhost: $(tr '\n' ' ' < "${SB}/vhost.log")"
grep -q "'test': PHP runs from index.php" <<< "$OUT" && ! grep -q 'WARN' <<< "$OUT" \
    && pass "said, with no warning: index.php is in htdocs" || fail "said: ${OUT}"
cipi php entry test index.php,admin/tool.php
[[ $RC -eq 0 ]] && grep -q "WARN.*Not in ${SB}/home/test/htdocs now: admin/tool.php" <<< "$OUT" \
    && pass "a file that is not there: the warning names htdocs, and the list is set" || fail "missing file: rc=${RC} ${OUT}"
cipi php entry slash index.php
[[ $RC -eq 0 ]] && ! grep -q 'WARN' <<< "$OUT" && [[ "$(entry slash)" == "index.php" ]] && pass "docroot \"/\": htdocs itself" || fail "docroot /: rc=${RC} ${OUT}"
cipi php entry nokey index.php,x.php
[[ $RC -eq 0 ]] && ! stopped && [[ "$(entry nokey)" == "index.php,x.php" ]] && pass "an app with no docroot key at all, and no htdocs yet: set, nothing to look in" || fail "no docroot key: rc=${RC} ${OUT}"
cipi php entry sub index.php,tool.php
[[ $RC -eq 0 ]] && grep -q "WARN.*Not in ${SB}/home/sub/htdocs/public now: tool.php" <<< "$OUT" \
    && pass "docroot public: looked for in htdocs/public (tool.php is one level up)" || fail "docroot public: rc=${RC} ${OUT}"
cipi php entry shop index.php,admin.php
[[ $RC -eq 0 ]] && grep -q "WARN.*Not in ${SB}/home/shop/current/public now: admin.php" <<< "$OUT" \
    && pass "a Laravel app: current/public, as before" || fail "laravel: rc=${RC} ${OUT}"
cipi php entry test off
[[ $RC -eq 0 ]] && [[ -z "$(entry test)" ]] && pass "off: every .php again" || fail "off: rc=${RC} '$(entry test)' ${OUT}"

# ── the same list, elsewhere ─────────────────────────────────
echo "--- cipi ini, server-wide, on a server with PHP 8.4 and 8.5 and no 8.6"
call 'source "${CIPI_LIB}/ini.sh"; _ini_installed_versions'
[[ "$OUT" == "8.4"$'\n'"8.5"$'\n'"status=0" ]] && pass "_ini_installed_versions: 8.4, 8.5, status 0" || fail "_ini_installed_versions: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
cipi ini list
[[ $RC -eq 0 ]] && ! stopped && grep -q 'PHP settings.*PHP 8.5' <<< "$OUT" && pass "cipi ini list: the settings of PHP 8.5" || fail "ini list: rc=${RC} $(tail -2 <<< "$OUT" | tr '\n' ' ')"
cipi ini get memory_limit
[[ $RC -eq 0 ]] && ! stopped && pass "cipi ini get memory_limit: exit 0" || fail "ini get: rc=${RC} $(tail -2 <<< "$OUT" | tr '\n' ' ')"
call 'source "${CIPI_LIB}/ini.sh"; systemctl() { :; }; _ini_reload'
[[ $RC -eq 0 ]] && grep -qx 'status=0' <<< "$OUT" && pass "_ini_reload (after set, unset, reset): status 0" || fail "_ini_reload: rc=${RC} ${OUT}"

echo "--- cipi service status php, same server"
cipi service status php
[[ $RC -eq 0 ]] && ! stopped && grep -q 'php8.4-fpm' <<< "$OUT" && grep -q 'php8.5-fpm' <<< "$OUT" && ! grep -q 'php8.6' <<< "$OUT" \
    && pass "exit 0: php8.4-fpm and php8.5-fpm, no 8.6" || fail "service status php: rc=${RC} ${OUT}"
call 'source "${CIPI_LIB}/service.sh"; _resolve_services php'
[[ "$OUT" == "php8.4-fpm php8.5-fpm status=0" ]] && pass "_resolve_services php: status 0" || fail "_resolve_services php: rc=${RC} ${OUT}"
call 'source "${CIPI_LIB}/service.sh"; _resolve_services nosuch >/dev/null 2>&1 || echo refused'
grep -qx 'refused' <<< "$OUT" && pass "a service that is not one is still refused" || fail "unknown service: ${OUT}"

echo "--- cipi node upgrade, without --restart"
mkdir -p "${SB}/node/v22.1.0/bin"; printf '#!/bin/bash\necho v22.1.0\n' > "${SB}/node/v22.1.0/bin/node"; chmod +x "${SB}/node/v22.1.0/bin/node"
ln -s "${SB}/node/v22.1.0" "${SB}/node/22"
NODE='readonly NODE_ROOT="'"${SB}"'/node"; source "${CIPI_LIB}/node.sh"
      _node_install_major() { echo "upgraded $1"; }; _node_apps_on() { :; }; _node_prune_major() { echo "pruned $1"; }'
call "${NODE}; node_command upgrade"
[[ "$OUT" == "upgraded 22"$'\n'"status=0" ]] && pass "upgrade: status 0, nothing pruned" || fail "node upgrade: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
call "${NODE}; node_command upgrade --restart"
[[ "$OUT" == "upgraded 22"$'\n'"pruned 22"$'\n'"status=0" ]] && pass "upgrade --restart: the old patch releases are still pruned" || fail "node upgrade --restart: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"

echo "--- cipi zt tcp add <a service that is not one>"
printf '{"enabled":true}\n' > "${CFG}/zt.json"
cipi zt tcp add foo --hostname=db.example.com
[[ $RC -eq 1 ]] && ! stopped && grep -q "Unknown service 'foo'" <<< "$OUT" && pass "\"Unknown service 'foo'\", exit 1" || fail "zt tcp add foo: rc=${RC} $(tail -2 <<< "$OUT" | tr '\n' ' ')"
call 'source "${CIPI_LIB}/zt.sh"; for s in mysql pgsql valkey 8080 0 70000 foo; do echo "${s}=$(_zt_tcp_port_of "$s")"; done; _zt_tcp_port_of foo'
[[ "$(tr '\n' ' ' <<< "$OUT")" == "mysql=3306 pgsql=5432 valkey=6379 8080=8080 0= 70000= foo= status=0 " ]] \
    && pass "_zt_tcp_port_of: the port, or nothing with status 0" || fail "_zt_tcp_port_of: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"

echo "--- app_branch_set: a Laravel app whose webhook is cipi/agent's (no ~/.cipi/webhook.json)"
BR='source "${CIPI_LIB}/app.sh"
    app_set() { echo "set $2=$3"; }; app_unset() { :; }; app_sed() { :; }; app_framework() { :; }
    app_env_set_deploy_branch() { echo "env $2"; }; app_webhook_config_write() { echo "webhook.json written"; }'
apps '{"shop":{"php":"8.4","domain":"shop.example","branch":"main"}}'
call "${BR}; app_branch_set shop develop"
[[ "$OUT" == "set branch=develop"$'\n'"env develop"$'\n'"status=0" ]] && pass "status 0: cipi app edit --branch goes on to the rest" || fail "app_branch_set: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
mkdir -p "${SB}/home/shop/.cipi"; echo '{}' > "${SB}/home/shop/.cipi/webhook.json"
call "${BR}; app_branch_set shop develop"
grep -qx 'webhook.json written' <<< "$OUT" && grep -qx 'status=0' <<< "$OUT" && pass "with a webhook.json: it is written again" || fail "app_branch_set with webhook.json: $(tr '\n' ' ' <<< "$OUT")"

echo "--- git_setup_repo: no webhook asked for, and the forge refuses the deploy key"
GS='source "${CIPI_LIB}/git.sh"
    _git_add_deploy_key() { echo "HTTP 404 Not Found"; return 1; }'
printf '{"github_token":"ghp_test"}\n' > "${CFG}/server.json"
call "${GS}; git_setup_repo blog git@github.com:acme/blog.git blog.example '' 'ssh-ed25519 AAAA' skip_webhook; echo \"key=[\${GIT_DEPLOY_KEY_ID}]\""
if grep -q 'Could not add the deploy key' <<< "$OUT"; then
    grep -qx 'key=\[\]' <<< "$OUT" && grep -qx 'status=0' <<< "$OUT" \
        && pass "the warning, status 0: cipi app create goes on" || fail "git_setup_repo: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
    call "${GS}; _git_add_deploy_key() { echo 42; }; git_setup_repo blog git@github.com:acme/blog.git blog.example '' 'ssh-ed25519 AAAA' skip_webhook"
    grep -q 'deploy key configured (webhook skipped)' <<< "$OUT" && pass "the key accepted: said, as before" || fail "git_setup_repo, key accepted: $(tr '\n' ' ' <<< "$OUT")"
else
    fail "git_setup_repo did not get to the deploy key (the test's forge token is not where it reads it): $(tr '\n' ' ' <<< "$OUT")"
fi

echo "--- cipi.yml aws: the line of the plan, as lib/ has it"
# The assignment itself, taken from the file and run with what makes its last
# test false: nothing public, no sessions.
plan_line() {   # <file> <text the line holds> <variables>
    local line; line=$(grep -F -- "$2" "${LIB}/$1" | head -1)
    [[ -n "$line" ]] || { echo "no such line in $1"; return 1; }
    bash -c 'set -euo pipefail; _YML_ACTIONS=(); '"$3"'
'"$line"'
echo "${_YML_ACTIONS[0]}"' 2>&1
}
out=$(plan_line aws.sh '_YML_ACTIONS+=("aws-storage|on:' 'cur_bk=""; want_pub=""') \
    && [[ "$out" == "aws-storage|on:|AWS S3: attach a bucket" ]] && pass "storage, nothing public: 'attach a bucket'" || fail "aws storage line: '${out}'"
out=$(plan_line aws.sh '_YML_ACTIONS+=("aws-storage|on:' 'cur_bk="cipi-shop"; want_pub="img,css"') \
    && [[ "$out" == "aws-storage|on:img,css|AWS S3: update cipi-shop, public: img,css" ]] && pass "storage with public folders: named, as before" || fail "aws storage line, public: '${out}'"
out=$(plan_line aws-data.sh '_YML_ACTIONS+=("aws-cache|on:' 'app=shop; ded=false; class=cache.t4g.micro; sess=false; relogin=""') \
    && [[ "$out" == "aws-cache|on:false,cache.t4g.micro,false|AWS ElastiCache: cache of 'shop' on the server's shared instance" ]] \
    && pass "cache without sessions" || fail "aws cache line: '${out}'"
grep -q 'relogin=" — everyone signs in again once"' "${LIB}/aws-data.sh" && grep -qF 'instance")${relogin}")' "${LIB}/aws-data.sh" \
    && pass "cache with sessions: the note is still added" || fail "aws-data.sh: the 'signs in again' note"

echo "--- three more that return what their last test said"
printf 'publickey ssh-ed25519 not-a-key\n' > "${SB}/auth"
call 'source "${CIPI_LIB}/ssh.sh"; SSH_USER_AUTH="'"${SB}"'/auth"; fp=$(_get_session_fingerprint); echo "fp=[${fp}]"'
[[ "$OUT" == "fp=[]"$'\n'"status=0" ]] && pass "_get_session_fingerprint: a key ssh-keygen cannot read is no fingerprint, status 0" || fail "_get_session_fingerprint: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
touch "${SB}/etc/nginx/nginx.conf"
call 'source "${CIPI_LIB}/crowdsec.sh"; _crowdsec_nginx_files'
[[ "$OUT" == "${SB}/etc/nginx/nginx.conf"$'\n'"status=0" ]] && pass "_crowdsec_nginx_files: status 0 with nothing in sites-available" || fail "_crowdsec_nginx_files: rc=${RC} $(tr '\n' ' ' <<< "$OUT")"
for f in smtp.sh aws-data.sh; do mv "${L}/${f}" "${L}/${f}.off"; done
call 'source "${CIPI_LIB}/aws.sh"'
[[ $RC -eq 0 ]] && grep -qx 'status=0' <<< "$OUT" && pass "common.sh and aws.sh: sourced without the optional file their last line looks for" || fail "source without smtp.sh / aws-data.sh: rc=${RC} ${OUT}"
for f in smtp.sh aws-data.sh; do mv "${L}/${f}.off" "${L}/${f}"; done

# ── no script ends that way ──────────────────────────────────
echo "--- every script, read"
SCAN="${TMP}/scan.py"
cat > "$SCAN" <<'PY'
import re, subprocess, sys

# Read from what bash prints for a script (bash --pretty-print): one command
# per line, four spaces per level, `name () ` and `{ ` around a function,
# `fi`, `done`, `esac`, `;;` and `}` on lines of their own. Nothing is run.
HDR     = re.compile(r'^( *)([^\s()]+) \(\) $')
HEREDOC = re.compile(r'<<-?\s*\\?(["\']?)([A-Za-z_][A-Za-z0-9_]*)\1')
TESTEND = re.compile(r'(\]\]|\)\)) && ')
NOTCMD  = re.compile(r'^(\[\[ |\(\( |\[ |test |! |\( )')
REDIR   = re.compile(r'\s*(?:\d*>&\d+|&>>?\s*\S+|\d*(?:<<<|<|>>|>)\s*(?:"[^"]*"|\'[^\']*\'|<\(.*\)|\S+))')
ASSIGN  = r'[A-Za-z_]\w*(?:\[[^\]]*\])?\+?='
LISTED  = r'^(?:.* (?:&&|\|\|) )?'
KEYWORD = re.compile(r'^(if|while|until|for|case|select|local|declare|typeset|readonly|export|return|!) ')

def indent(line): return len(line) - len(line.lstrip(' '))
def unquoted(s): return re.sub(r'"(?:[^"\\]|\\.)*"|\'[^\']*\'', 'Q', s)
def whole(s):
    """quotes and parentheses closed"""
    if s.count("'") % 2 or len(re.findall(r'(?<!\\)"', s)) % 2: return False
    u = unquoted(s)
    return u.count('(') == u.count(')')
def one_command(s):
    return whole(s) and not re.search(r'&&|\|\||[|;&]', REDIR.sub(' ', unquoted(s)))
def one_pipeline(s):
    return whole(s) and not re.search(r'&&|\|\||[;&]', REDIR.sub(' ', unquoted(s)))

def read(path):
    """-> the lines that are commands, each (indent, text without its `;`, function it is in), or None"""
    r = subprocess.run(['bash', '--pretty-print', path], capture_output=True)
    if r.returncode != 0: return None
    lines = r.stdout.decode('utf-8', 'replace').split('\n')
    body, i = set(), 0
    while i < len(lines):                       # here-documents are text
        m = HEREDOC.search(lines[i].replace('<<<', '   '))
        if m:
            end = next((j for j in range(i + 1, len(lines)) if lines[j].strip('\t') == m.group(2)), None)
            if end is not None: body.update(range(i + 1, end + 1)); i = end
        i += 1
    kept = [l for i, l in enumerate(lines) if i not in body and l.strip()]
    out, stack = [], []
    for k, l in enumerate(kept):
        m = HDR.match(l)
        if m and k + 1 < len(kept) and kept[k + 1] == m.group(1) + '{ ':
            stack.append((m.group(2), len(m.group(1))))
            out.append((indent(l), None, stack[-1])); continue
        s = l.strip()
        out.append((indent(l), s[:-1] if s.endswith(';') and not s.endswith(';;') else s, stack[-1] if stack else None))
        if stack and indent(l) == stack[-1][1] and s.startswith('}'): stack.pop()
    return out

def after_test(stmt):
    """`… [[ test ]] && command` -> the command: a false test is the status of the line"""
    for m in reversed(list(TESTEND.finditer(stmt))):
        rhs = stmt[m.end():]
        if rhs != '{' and (not one_command(rhs) or NOTCMD.match(rhs)): continue
        at = stmt.rfind('[[ ' if m.group(1) == ']]' else '(( ', 0, m.start())
        if at >= 0 and (at == 0 or stmt[:at].endswith(('&& ', '|| '))): return rhs
        return None
    return None

def closes(stmt, word):
    return (stmt == word or stmt.startswith(word + ' ')) and REDIR.sub(' ', unquoted(stmt[len(word):])).strip() == ''

def tails(code):
    """-> [(function or '<file>', statement)]: where a function, or the file, ends in `test && command`"""
    out = []
    for k, (level, stmt, fn) in enumerate(code):
        if stmt is None: continue
        rhs = after_test(stmt)
        if rhs is None: continue
        j = k + 1
        if rhs == '{':                          # … && { … }: goes on to the brace that closes it
            while j < len(code) and not (code[j][0] == level and (code[j][1] or '').startswith('}')): j += 1
            if j >= len(code) or not closes(code[j][1], '}'): continue
            j += 1
        while True:
            if j >= len(code):
                if fn is None: out.append(('<file>', stmt))
                break
            ni, ns, _ = code[j]
            if ns is None or ni >= level: break
            if fn and ni == fn[1] and closes(ns, '}'):
                out.append((fn[0], stmt)); break
            if ns == 'else':                    # the other branch, then its fi
                j += 1
                while j < len(code) and code[j][0] > ni: j += 1
                if j >= len(code) or code[j][0] != ni or not closes(code[j][1] or '', 'fi'): break
            elif ns == ';;':                    # the other patterns, then esac
                j += 1
                while j < len(code) and code[j][0] >= ni: j += 1
                if j >= len(code) or not closes(code[j][1] or '', 'esac'): break
                ni = code[j][0]
            elif not any(closes(ns, w) for w in ('fi', 'done', 'esac', '}')): break
            level = ni; j += 1
    return out

def assignments(code):
    """-> [(function, statement)]: an assignment on its own whose last $(…) ends in `test && command`"""
    end = re.compile(r'(?:\[\[ .+? \]\]|\(\( .+? \)\)) && (?!\[\[ |\(\( |! )[^|&;()]*\)["\')]*$')
    return [(fn[0] if fn else '<file>', s) for _, s, fn in code
            if s and re.match(LISTED + ASSIGN, s) and not KEYWORD.match(s) and end.search(s)]

def callers(name, code):
    """-> the functions that run `name` on a line of its own, or assign its output on one"""
    n = re.escape(name)
    run = re.compile(r'(?:^| (?:&&|\|\|) )' + n + r'(?: |$)')
    put = re.compile(LISTED + ASSIGN + r'"?\$\(' + n + r'(?: [^;&()]*)?\)"?$')
    out = []
    for _, s, fn in code:
        if not s or name not in s or KEYWORD.match(s): continue
        m = run.search(s)
        if put.match(s) or (m and one_pipeline(s[m.end():])):
            out.append(fn[0] if fn else 'the script itself')
    return out

codes, hits = {}, 0
for f in sys.argv[1:]:
    c = read(f)
    if c is None: hits += 1; print('%s: bash --pretty-print could not read it' % f)
    else: codes[f] = c
for f, code in codes.items():
    for fn, stmt in tails(code):
        if fn == '<file>':
            hits += 1; print('%s: the file ends in  %s' % (f, stmt[:150])); continue
        who = sorted({'%s (%s)' % (w, g) for g, c in codes.items() for w in callers(fn, c)})
        if who:
            hits += 1
            print('%s: %s() ends in  %s\n    and is called on a line of its own in: %s' % (f, fn, stmt[:150], ', '.join(who[:6])))
    for fn, stmt in assignments(code):
        hits += 1; print('%s: in %s(), assigned on a line of its own, its last $(…) ending in a test:  %s' % (f, fn, stmt[:190]))
sys.exit(1 if hits else 0)
PY
# The reader itself: it must see the three places in the forms bash prints
# them, and leave alone the same list where its status is asked for or
# replaced.
cat > "${TMP}/probe.sh" <<'SH'
warn_tail()   { local w=1 c=2; if true; then (( w >= c )) && echo warn; fi; }
loop_tail()   { local v; for v in a b; do [[ -d "/x/${v}" ]] && echo "$v"; done; }
case_tail()   { case "$1" in a) echo 1 ;; *) [[ "$1" =~ ^[0-9]+$ ]] && echo "$1" ;; esac; }
else_tail()   { if [[ -n "$1" ]]; then [[ -f "$1" ]] && rm "$1"; else echo none; fi; }
group_tail()  { [[ -f "$1" ]] && { cat "$1" || true; }; }
read_tail()   { local l; while read -r l; do [[ -n "$l" ]] && echo "$l"; done <<< "$1"; }
call_tail()   { echo upgraded; [[ "${R:-}" == "true" ]] && prune "$1"; }
asked()       { [[ -x "$1" ]] && grep -q x "$1"; }
value()       { [[ "$1" =~ ^[0-9]+$ ]] && echo "$1"; }
replaced()    { [[ -n "$1" ]] && echo "$1" || true; }
not_last()    { [[ -n "$1" ]] && echo "$1"; echo done; }
either()      { [[ -z "$1" ]] || echo "$1"; }
main() {
    local x here
    warn_tail; loop_tail | tail -1; case_tail "$1"; else_tail "$1"; group_tail "$1"; read_tail "$1"
    [[ -n "$1" ]] && call_tail "$1"
    if asked "$1"; then echo yes; fi
    x=$(value "$1") || x=0
    replaced "$1"; not_last "$1"; either "$1"
    here="/srv$(d=$1; [[ -n "$d" && "$d" != "/" ]] && echo "/${d#/}")"
    local masked="$([[ -n "$1" ]] && echo y)"
    x="$([[ -n "$1" ]] && echo y || echo n)"
    echo "$([[ -n "$1" ]] && echo y)"
}
main "$@"
[[ -f /nonexistent ]] && source /nonexistent
SH
probe=$(python3 -I "$SCAN" "${TMP}/probe.sh" | sed -n -e 's/^[^ ]*: \([a-z_]*\)() ends in .*/\1/p' -e 's/^[^ ]*: in \([a-z_]*\)(), assigned .*/\1=/p' -e 's/^[^ ]*: the file ends in .*/file/p' | sort | paste -sd' ' -)
[[ "$probe" == "call_tail case_tail else_tail file group_tail loop_tail main= read_tail warn_tail" ]] \
    && pass "the reader finds the nine forms and none of the seven that are right" || fail "the reader found: ${probe}"

mapfile -t scripts < <(cd "$ROOT" && { find lib scripts -type f -name '*.sh' 2>/dev/null; printf '%s\n' cipi setup.sh; \
    grep -rlE '^#!.*\b(ba)?sh\b' lib scripts 2>/dev/null; } | sort -u)
found=$(cd "$ROOT" && python3 -I "$SCAN" "${scripts[@]}")
[[ -z "$found" ]] && pass "no function called on its own, no \$(…) assigned on its own and no file ends in 'test && command' (${#scripts[@]} scripts)" \
    || { fail "a false test would be the status of:"; printf '        %s\n' "$found" >&2
         echo "        (write it as an if, or as '[[ not ]] || command'; '[[ … ]] || return 1' first when the status is the answer)" >&2; }

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
