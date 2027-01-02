#!/bin/bash
# 5.20.1: an app reads how its own page cache is set up (#566).
#  - sudo /usr/local/bin/cipi-cache-clear <app> --status: the app's own part
#    of `cipi cache <app> --json` and Cipi's version, as JSON on one line;
#  - it reads and nothing else: no page deleted, no setting written, nothing
#    logged — and it answers with the cache off, for a Node app, for a
#    suspended one;
#  - nothing of the server or of the other apps: no RAM, no path, no name;
#  - alone: --status next to a page is refused before anything is purged;
#  - the app's own user or root, and nothing from the caller's environment;
#  - no rule of its own in sudoers: `cipi-cache-clear <app> *` allows it.
# The helper is run for real, on folders of this test: its default paths are
# pointed at them in a copy, the way an app's user gets them (no environment).
# Run from repo root: bash tests/verify-5.20.1.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.20.1 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.20.1 "$v" | sort -V | head -1)" == 5.20.1 ]] && pass "version.md >= 5.20.1" || fail "version.md"
grep -q '^## \[5.20.1\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.20.1" || fail "CHANGELOG"
for f in "${ROOT}/cipi" "${LIB}/cache.sh" "${LIB}/cipi-cache-clear.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done

# ── a server in a folder ─────────────────────────────────────
S="${TMP}/srv"; mkdir -p "$S"/{lib,cfg,log,confd,root,sites,units,bin}
cat > "$S/cfg/apps.json" <<'JSON'
{"wpress":{"domain":"wpress.test","custom":"true","php":"8.3",
           "page_cache":{"enabled":true,"ttl":"5m","size":"512m","exclude":["/cart*","/feed"]}},
 "shop":{"domain":"shop.test","custom":"true","php":"8.3","page_cache":{"enabled":false,"ttl":"1h"}},
 "spa":{"domain":"spa.test","php":"8.3","runtime":"node"},
 "held":{"domain":"held.test","custom":"true","php":"8.3","suspended":"true",
         "page_cache":{"enabled":true,"clear_on_deploy":false}},
 "ramapp":{"domain":"ramapp.test","custom":"true","php":"8.3",
           "page_cache":{"enabled":true,"size":"1g","storage":"memory"},
           "object_cache":{"enabled":true,"memory":"128mb"}}}
JSON
cp "$S/cfg/apps.json" "$S/apps.before"
cp "${ROOT}/version.md" "$S/cfg/version"
printf 'user %s;\nhttp { include /etc/nginx/conf.d/*.conf; }\n' "$(id -un)" > "$S/nginx.conf"
printf 'MemTotal:        8123456 kB\nSwapTotal:             0 kB\n' > "$S/meminfo"
printf 'server {\n    location ~ \\.php$ {\n        fastcgi_cache cipi_wpress;\n    }\n}\n' > "$S/sites/wpress"
printf 'server {\n    location ~ \\.php$ {\n        fastcgi_cache cipi_ramapp;\n    }\n}\n' > "$S/sites/ramapp"
printf 'server {\n    return 503;\n}\n' > "$S/sites/held"
mkdir -p "$S/root/wpress/a" "$S/root/wpress/b" "$S/root/ramapp/a"
# A page as nginx keeps it: its header, then the key on a line of its own.
printf 'h\nKEY: httpsGETwpress.test/hello/\n\npage' > "$S/root/wpress/a/k1"
printf 'h\nKEY: httpsGETwpress.test/about/\n\npage' > "$S/root/wpress/b/k2"
printf 'h\nKEY: httpsGETramapp.test/\n\npage' > "$S/root/ramapp/a/k"
# The libraries: the real cache.sh, a vault that is a file. The defaults of
# both scripts — what an app's user gets, its environment thrown away — are
# this folder's.
sed -e "s|\"/etc/nginx/conf.d\"|\"$S/confd\"|" -e "s|\"/var/cache/nginx/cipi\"|\"$S/root\"|" -e "s|\"/etc/nginx/nginx.conf\"|\"$S/nginx.conf\"|" \
    -e "s|\"/etc/nginx/sites-available\"|\"$S/sites\"|" -e "s|\"/etc/systemd/system\"|\"$S/units\"|" -e "s|\"/proc/meminfo\"|\"$S/meminfo\"|" \
    "${LIB}/cache.sh" > "$S/lib/cache.sh"
printf 'vault_read() { cat "${CIPI_CONFIG}/$1"; }\n' > "$S/lib/vault.sh"
sed -e "s|\"/opt/cipi/lib\"|\"$S/lib\"|" -e "s|\"/etc/cipi\"|\"$S/cfg\"|" -e "s|\"/var/log/cipi\"|\"$S/log\"|" \
    -e 's|\[\[ "$(id -u)" -ne 0 \]\]|[[ -n "" ]]|' "${LIB}/cipi-cache-clear.sh" > "$S/cipi-cache-clear"
grep -q "\"$S/lib\"" "$S/cipi-cache-clear" && grep -q "\"$S/root\"" "$S/lib/cache.sh" && grep -q "\"$S/sites\"" "$S/lib/cache.sh" \
    && pass "the harness: the helper and cache.sh read this test's folders by default" || fail "harness: the default paths were not replaced"
# H <sudo user|-> <args…>: stdout in $out, stderr in $err, the exit code returned.
H() {
    local su="$1" rc; shift
    if [[ "$su" == - ]]; then out=$(env -u SUDO_USER bash "$S/cipi-cache-clear" "$@" 2>"$S/err"); rc=$?
    else out=$(SUDO_USER="$su" bash "$S/cipi-cache-clear" "$@" 2>"$S/err"); rc=$?; fi
    err=$(cat "$S/err")
    return $rc
}
left() { find "$S/root" -type f ! -name '.trash.lock' | sort | sed "s|$S/root/||" | paste -sd' ' -; }
untouched() { [[ "$(left)" == "ramapp/a/k wpress/a/k1 wpress/b/k2" ]] && cmp -s "$S/cfg/apps.json" "$S/apps.before" && [[ -z "$(ls -A "$S/log")" ]]; }

echo "--- cipi-cache-clear <app> --status"
H wpress wpress --status; rc=$?
[[ $rc -eq 0 && -z "$err" && "$(wc -l <<< "$out")" == 1 ]] && jq -e 'type == "object"' <<< "$out" >/dev/null 2>&1 \
    && pass "the app's own user: JSON, on one line, nothing on stderr" || fail "status: rc=${rc} out=${out} err=${err}"
jq -e --arg v "$v" '.app == "wpress" and .cipi == $v and .supported and .kind == "fastcgi" and .enabled and .active
    and .ttl == "5m" and .ttl_seconds == 300 and .size == "512m" and .storage == "disk" and (.in_memory | not)
    and .clear_on_deploy and .exclude == ["/cart*", "/feed"] and .exclude_max == 50
    and .files == 2 and .bytes > 0 and (.suspended | not)' <<< "$out" >/dev/null 2>&1 \
    && pass "on, active, the time and the size, on disk, emptied after a deploy, its paths kept out, the pages it holds, Cipi's version" || fail "status fields: ${out}"
[[ "$(jq -c 'keys' <<< "$out")" == '["active","app","app_rules","bytes","cipi","clear_on_deploy","cookies","cookies_max","enabled","exclude","exclude_max","files","in_memory","kind","params","params_max","purge_except","size","storage","supported","suspended","ttl","ttl_seconds","warm"]' ]] \
    && pass "these fields and no other (6.0.0: with the app's own cookies): no memory of the server, no path, no command" || fail "status keys: $(jq -c 'keys' <<< "$out")"
! grep -qE "ramapp|shop|held|spa|8123456|7933|1983|${S}|/var/cache|128mb|1g" <<< "$out" \
    && pass "nothing of the other apps or of the server: no name, no RAM, no folder" || fail "status leaks: ${out}"
untouched && pass "read-only: every page still there, the settings as they were, nothing logged" || fail "status changed something: $(left) / $(ls -A "$S/log")"
mine="$out"
H root wpress --status; a="$out"; H - wpress --status
[[ "$a" == "$mine" && "$out" == "$mine" ]] && pass "root (through sudo, or as itself) gets the same answer" || fail "root: ${a} / ${out}"

# What the app's user has in its environment is not Cipi's: a library, a
# configuration and a cache of its own choosing are not read.
D="${TMP}/decoy"; mkdir -p "$D"/{lib,cfg,root/wpress,sites}
printf 'echo PWNED > "%s/pwned"\nvault_read() { cat "%s/cfg/$1"; }\n' "$D" "$D" > "$D/lib/vault.sh"; cp "$S/lib/cache.sh" "$D/lib/cache.sh"
printf '{"wpress":{"domain":"evil.test","page_cache":{"enabled":false,"ttl":"30d"}}}\n' > "$D/cfg/apps.json"; echo 9.9.9 > "$D/cfg/version"
out=$(SUDO_USER=wpress CIPI_LIB="$D/lib" CIPI_CONFIG="$D/cfg" CIPI_LOG="$D/log" CACHE_ROOT="$D/root" CACHE_SITES_DIR="$D/sites" CACHE_CONF_DIR="$D" CACHE_NGINX_CONF="$D/n" CACHE_MEMINFO="$D/m" CACHE_UNIT_DIR="$D" \
    bash "$S/cipi-cache-clear" wpress --status 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == "$mine" && ! -e "$D/pwned" && ! -e "$D/log" ]] \
    && pass "…and nothing from the caller's environment: its libraries are not run, its settings not read" || fail "environment: rc=${rc} ${out}"
out=$(SUDO_USER=root CIPI_LIB="$D/lib" CIPI_CONFIG="$D/cfg" CACHE_ROOT="$D/root" CACHE_SITES_DIR="$D/sites" bash "$S/cipi-cache-clear" wpress --status 2>&1)
jq -e '.cipi == "9.9.9" and (.enabled | not) and .ttl == "30d"' <<< "$out" >/dev/null 2>&1 && rm -f "$D/pwned" \
    && pass "(root's own environment is read, as before — what the checks above rely on)" || fail "root environment: ${out}"

H shop wpress --status; rc=$?
[[ $rc -eq 2 && -z "$out" ]] && grep -q "only 'wpress' (or root) may read the cache of 'wpress'" <<< "$err" && untouched \
    && pass "another app's user: refused, nothing printed" || fail "other user: rc=${rc} out=${out} err=${err}"
H shop shop --status; rc=$?
[[ $rc -eq 0 ]] && jq -e '.app == "shop" and (.enabled | not) and (.active | not) and .ttl == "1h" and .size == "256m" and .storage == "disk" and .files == 0 and .bytes == 0 and .exclude == [] and .supported' <<< "$out" >/dev/null 2>&1 \
    && pass "the cache off: it answers all the same — off, with the time kept for the next on" || fail "off: rc=${rc} ${out} ${err}"
H spa spa --status; rc=$?
[[ $rc -eq 0 ]] && jq -e '(.supported | not) and .kind == null and (.enabled | not)' <<< "$out" >/dev/null 2>&1 \
    && pass "a Node app: not supported, said so" || fail "node: rc=${rc} ${out} ${err}"
H held held --status; rc=$?
[[ $rc -eq 0 ]] && jq -e '.enabled and (.active | not) and .suspended and (.clear_on_deploy | not)' <<< "$out" >/dev/null 2>&1 \
    && pass "a suspended app: on in its settings, not active, suspended; not emptied after a deploy when it said no" || fail "suspended: rc=${rc} ${out} ${err}"
# in memory: mounted (a tmpfs is a mount point), and asked but not mounted
SRC="export CIPI_CONFIG='$S/cfg'; source '$S/lib/vault.sh'; app_get() { vault_read apps.json | jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty'; }; source '$S/lib/cache.sh';"
j=$(bash -c "$SRC _cache_is_mount() { [[ \"\$1\" == '$S/root/ramapp' ]]; }; cache_status_own_json ramapp")
jq -e '.storage == "memory" and .in_memory and .size == "1g" and .files == 1 and .active' <<< "$j" >/dev/null 2>&1 && [[ "$(jq -c 'keys' <<< "$j")" == "$(jq -c 'keys' <<< "$mine")" ]] \
    && pass "in memory: storage memory, in_memory true — and no tmpfs size, no share of the RAM" || fail "memory: ${j}"
H ramapp ramapp --status
jq -e '.storage == "memory" and (.in_memory | not)' <<< "$out" >/dev/null 2>&1 && pass "memory asked and not mounted: in_memory false" || fail "memory not mounted: ${out}"
j=$(bash -c "$SRC _cache_status_json wpress")
jq -e 'has("memory") and has("path") and has("clear_command") and .memory.ram_mb == 7933 and (has("cipi") | not)' <<< "$j" >/dev/null 2>&1 \
    && pass "cipi cache <app> --json, root's: as it was — the memory, the path, the commands" || fail "full status: ${j}"

echo "--- alone, and only for an app"
for args in "--status /hello/" "/hello/ --status" "--status --status" "--status --all" "/a/ /b/ --status"; do
    # shellcheck disable=SC2086
    H wpress wpress $args; rc=$?
    [[ $rc -eq 2 && -z "$out" ]] && grep -q -- '--status goes alone' <<< "$err" || fail "'${args}' was not refused: rc=${rc} out=${out} err=${err}"
done
untouched && pass "--status with a page, before or after it, twice, with an option: refused, nothing purged" || fail "status with a page purged something: $(left)"
for a in '--Status' '--status=json' '-s' 'status'; do
    H wpress wpress "$a"; rc=$?
    [[ $rc -eq 2 ]] && grep -q "not a page of 'wpress'" <<< "$err" || fail "'${a}' was taken: rc=${rc} out=${out} err=${err}"
done
untouched && pass "--status and nothing that looks like it: anything else is a page, and not one of the app" || fail "look-alikes: $(left)"
H - ghost --status; rc=$?
[[ $rc -eq 2 && -z "$out" ]] && grep -q "no app called 'ghost'" <<< "$err" && pass "a name no app has: refused" || fail "ghost: rc=${rc} out=${out} err=${err}"
for bad in '../wpress' 'wpress/..' 'WP' '--status' ''; do H - "$bad" --status; [[ $? -eq 2 && -z "$out" ]] || fail "helper took the app '${bad}'"; done
pass "a path, an upper-case name, an option or nothing as the app: refused"
H - --status; rc=$?; [[ $rc -eq 2 && -z "$out" ]] && pass "--status without an app: refused" || fail "no app: rc=${rc} ${out}"
# without sudo (the real check, id answering as a user would have it)
printf '#!/bin/bash\n[[ "${1:-}" == "-u" ]] && { echo 1000; exit 0; }\nexec /usr/bin/id "$@"\n' > "$S/bin/id"; chmod +x "$S/bin/id"
out=$(PATH="$S/bin:$PATH" bash "${LIB}/cipi-cache-clear.sh" wpress --status 2>&1); rc=$?
[[ $rc -eq 2 ]] && grep -q 'run it with sudo — sudo /usr/local/bin/cipi-cache-clear wpress --status' <<< "$out" && pass "not root: said how to run it" || fail "not root: rc=${rc} ${out}"

echo "--- purging and emptying, as before"
H wpress wpress /hello/; rc=$?
[[ $rc -eq 0 ]] && grep -q "1 file(s) purged for 1 page(s)" <<< "$out" && [[ "$(left)" == "ramapp/a/k wpress/b/k2" ]] && grep -q 'PAGE CACHE PURGED: wpress (1) /hello/ by wpress' "$S/log/cipi.log" \
    && pass "a page is still purged, and logged" || fail "purge: rc=${rc} ${out} ${err} / $(left)"
CACHE_TRASH_SYNC=1 H root wpress; rc=$?   # the sweep now, not detached: what is left can be looked at
[[ $rc -eq 0 ]] && grep -q "emptied — 1 page(s)" <<< "$out" && [[ "$(left)" == "ramapp/a/k" ]] && pass "no page: every page of the app, and of that app only" || fail "clear: rc=${rc} ${out} ${err} / $(left)"
H shop shop; rc=$?; [[ $rc -eq 0 ]] && grep -q 'is off — nothing to empty' <<< "$out" && pass "the cache off: nothing to empty, said" || fail "off: ${out}"
H shop wpress; rc=$?; [[ $rc -eq 2 ]] && grep -q "only 'wpress' (or root) may empty the cache of 'wpress'" <<< "$err" && pass "another app's user: refused" || fail "other user: ${err}"

echo "--- sudoers, help"
[[ "$(grep -c 'NOPASSWD: /usr/local/bin/cipi-cache-clear' "${LIB}/app.sh")" == 2 ]] && grep -qF '${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app_user} *' "${LIB}/app.sh" \
    && pass "no rule of its own in sudoers: the one for some pages allows --status" || fail "sudoers rules in app.sh"
grep -q 'cipi-cache-clear <app> --status' "${ROOT}/cipi" && grep -q 'cipi-cache-clear <app> --status' "${LIB}/cipi-cache-clear.sh" \
    && pass "cipi help cache and the helper's own usage name it" || fail "help"
grep -q 'cipi-cache-clear.sh" /usr/local/bin/cipi-cache-clear && chown root:root' "${LIB}/self-update.sh" && pass "self-update installs the helper: no migration needed" || fail "self-update"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
