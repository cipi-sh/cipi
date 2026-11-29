#!/bin/bash
# 5.20.0: the page cache and WordPress.
#  - a link with tracking parameters only is one cached copy for all of them
#    (#562): the key is the path and ?cipi-tracking, never $uri (/index.php in
#    the PHP location), never the page without parameters; a longer list of
#    parameters, in one place; purge takes the copy along with the page;
#  - a clear is immediate: the folder is moved aside in one rename and deleted
#    afterwards, as nginx's user, at the lowest priority; a tmpfs is emptied in
#    place; one sweep at a time;
#  - cipi cache <app> storage memory|disk (#561): a tmpfs of its own per app,
#    a mount unit, min_free on the zone, the RAM of every cache in memory at
#    most a quarter of the server's, the disk pages moved aside before the
#    mount, everything undone by disk, off and the removal of the app;
#  - cipi cache <app> object: WordPress on a Valkey of its own — the cache
#    profile (nothing saved, LRU), WP_REDIS_* in wp-config.php written as the
#    app's user (php -l, one rename, a hidden name), a constant of its own
#    refused, WP_REDIS_DISABLED while the drop-in is there, on and off give
#    the file back byte for byte, a Laravel app's own Valkey never touched,
#    cipi sync, no password in any answer;
#  - the migration writes the maps and the vhosts with the cache on again.
# nginx, systemctl and the mounts are stubs that keep a state; Valkey is a
# stub but for one check against a real redis-server when there is one.
# Run from repo root: bash tests/verify-5.20.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.20.0 regression checks ==="
mkstub() { cat > "$1"; chmod +x "$1"; }

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.20.0 "$v" | sort -V | head -1)" == 5.20.0 ]] && pass "version.md >= 5.20.0" || fail "version.md"
grep -q '^## \[5.20.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.20.0" || fail "CHANGELOG"
for f in "${ROOT}/cipi" "${LIB}/cache.sh" "${LIB}/object-cache.sh" "${LIB}/valkey.sh" "${LIB}/sync.sh" "${LIB}/cipi-cache-clear.sh" "${LIB}/completion.sh" "${LIB}/migrations/5.20.0.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done

# ── the harness ──────────────────────────────────────────────
CG="${TMP}/cache"; mkdir -p "$CG"/{sites,bin,cfg,log,confd,root,sudoers,units,mounted,home,vk}
cat > "$CG/apps.json.start" <<'JSON'
{"wpress":{"domain":"wpress.test","custom":"true","docroot":"","php":"8.3"},
 "bed":{"domain":"bed.test","custom":"true","docroot":"web","php":"8.3"},
 "shop":{"domain":"shop.test","php":"8.3","valkey_port":6450},
 "spa":{"domain":"spa.test","php":"8.3","runtime":"node"},
 "big":{"domain":"big.test","custom":"true","docroot":"","php":"8.3"}}
JSON
cp "$CG/apps.json.start" "$CG/apps.json"
printf 'user %s;\nhttp { include /etc/nginx/conf.d/*.conf; }\n' "$(id -un)" > "$CG/nginx.conf"
printf 'MemTotal:        2048000 kB\nMemFree:          900000 kB\nSwapTotal:             0 kB\n' > "$CG/meminfo"
mkstub "$CG/bin/nginx" <<'EOF'
#!/bin/bash
[[ "${1:-}" == "-t" ]] || exit 0
[[ -f "${CG_REFUSE:-/nonexistent}" ]] && { echo 'nginx: [emerg] unknown "cipi_cache_key_uri" variable' >&2; exit 1; }
echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2
EOF
# systemctl: a mount unit enabled --now is mounted (a file in mounted/), one
# disabled --now is not; reload of a mount is a remount (logged). no-mount:
# enabling mounts nothing (a failure systemd would log).
mkstub "$CG/bin/systemctl" <<EOF
#!/bin/bash
echo "\$*" >> "$CG/systemctl.log"
if [[ "\${1:-} \${2:-}" == "enable --now" && "\${3:-}" == *.mount && ! -f "$CG/no-mount" ]]; then touch "$CG/mounted/\$3"; fi
if [[ "\${1:-} \${2:-}" == "disable --now" && "\${3:-}" == *.mount ]]; then rm -f "$CG/mounted/\$3"; fi
exit 0
EOF
mkstub "$CG/bin/hostname" <<'EOF'
#!/bin/bash
echo box
EOF
cat > "$CG/h.sh" <<HARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$CG/cfg" CIPI_LOG="$CG/log" PATH="$CG/bin:\$PATH" CG_REFUSE="$CG/refuse"
export CACHE_CONF_DIR="$CG/confd" CACHE_ROOT="$CG/root" CACHE_NGINX_CONF="$CG/nginx.conf" CACHE_SITES_DIR="$CG/sites" CACHE_SUDOERS_DIR="$CG/sudoers"
export CACHE_UNIT_DIR="$CG/units" CACHE_MEMINFO="$CG/meminfo" CACHE_TRASH_SYNC="\${CACHE_TRASH_SYNC-1}"
export VALKEY_CONF_DIR="$CG/vk" VALKEY_DATA_DIR="$CG/vkdata"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$CG/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$CG/apps.json"; }
ensure_apps_json_api_access() { :; }; _ensure_nginx_octane_map() { :; }
app_log_dir_ensure() { :; }; app_log_links_default() { :; }
cipi_notify() { echo "NOTIFY [\$3] \$1" >> "$CG/notify.log"; }; log_action() { echo "\$*" >> "$CG/actions.log"; }; curl() { return 0; }
visudo() { return 0; }
source "${LIB}/routes.sh"
source "${LIB}/app.sh"
source "${LIB}/cache.sh"
source "${LIB}/object-cache.sh"
eval "\$(declare -f _create_nginx_vhost _create_nginx_vhost_http _nginx_vhost_tls | sed 's|/etc/nginx/sites-available/|$CG/sites/|g')"
_nginx_custom_dir() { echo "$CG/custom"; }
# A mount point is a unit systemctl mounted.
_cache_is_mount() { local n; n=\$(_cache_unit_name "\$(basename -- "\$1")" 2>/dev/null) || return 1; [[ -d "\$1" && -f "$CG/mounted/\$n" ]]; }
# The app's files as the app's user: here, this user.
app_as() { local app="\$1"; shift; ( cd / && "\$@" ); }
_ocache_home() { echo "$CG/home/\$1"; }
# Valkey: the configuration files are the real ones (_valkey_conf_text), the
# server answers from a stub.
valkey_available() { [[ ! -f "$CG/no-valkey" ]]; }
valkey_instance_create() {
    local app="\$1" port="\${2:-}" pass="\${3:-}" mm="\${4:-}" pol="\${5:-}" profile="\${6:-data}"
    [[ -f "$CG/vk-fail" ]] && return 1
    [[ -f "\$(_valkey_conf "\$app")" ]] && return 1
    [[ -n "\$port" ]] || port=\$(( 6401 + \$(ls "$CG/vk" | wc -l) ))
    [[ "\$pass" =~ ^[A-Za-z0-9]{16,128}\$ ]] || pass=\$(generate_password 40)
    _valkey_conf_text "\$app" "\$port" "\$pass" "\$mm" "\$pol" "\$profile" > "\$(_valkey_conf "\$app")"
    echo "create \$app \$port \$profile \$mm" >> "$CG/valkey.log"
    VALKEY_NEW_PORT="\$port"; VALKEY_NEW_PASS="\$pass"
}
valkey_instance_remove() { echo "remove \$1" >> "$CG/valkey.log"; rm -f "\$(_valkey_conf "\$1")"; }
valkey_instance_set_maxmemory() {
    local c; c=\$(_valkey_conf "\$1")
    _valkey_conf_text "\$1" "\$(valkey_instance_port "\$1")" "\$(valkey_instance_pass "\$1")" "\$2" "" "\$(valkey_instance_profile "\$1")" > "\$c.n" && mv "\$c.n" "\$c"
    echo "maxmemory \$1 \$2" >> "$CG/valkey.log"
}
_valkey_wait() { return 0; }
_valkey_cli() {
    local port="\$1" pass="\$2"; shift 2
    echo "cli \$port \$*" >> "$CG/valkey.log"
    case "\$*" in
        PING) echo PONG ;;
        FLUSHALL) echo OK ;;
        "INFO memory") printf 'used_memory:1048576\r\nused_memory_human:1.00M\r\n' ;;
        "INFO stats") printf 'keyspace_hits:90\r\nkeyspace_misses:10\r\nevicted_keys:0\r\n' ;;
        "INFO keyspace") printf 'db0:keys=7,expires=0,avg_ttl=0\r\n' ;;
        *) echo OK ;;
    esac
}
HARNESS
CH="source '$CG/h.sh';"
cache() { bash -c "$CH cache_command \"\$@\"" _ "$@" 2>&1; }
H() { bash -c "$CH $1" 2>&1; }

# ══ 1. one copy for the links of a campaign (#562) ═══════════
echo "--- tracking links"
out=$(cache wpress on); rc=$?
[[ $rc -eq 0 ]] && pass "cache wpress on" || fail "on: ${out}"
M="$CG/confd/cipi-cache-maps.conf"; V="$CG/sites/wpress"
for m in 'map $args $cipi_cache_tracking_only' 'map $request_uri $cipi_cache_path' 'map $cipi_cache_tracking_only $cipi_cache_key_uri'; do
    grep -qF "$m {" "$M" || fail "maps: no ${m}"
done
pass "three new maps: tracking only, the path, the key"
grep -qxF '        fastcgi_cache_key "$scheme$request_method$host$cipi_cache_key_uri";' "$V" && pass "the vhost keys a page by \$cipi_cache_key_uri" || fail "key: $(grep cache_key "$V")"
! grep -q 'cache_key.*\$uri"' "$V" && pass "…never by \$uri (in the PHP location it is /index.php already)" || fail "\$uri in the key"
grep -qF '"~^(?<cipi_cache_p>[^?]*)" $cipi_cache_p;' "$M" && grep -qF '1 "$cipi_cache_path?cipi-tracking";' "$M" && grep -qF 'default $request_uri;' "$M" \
    && pass "the path from \$request_uri, the mark ?cipi-tracking, the URI as it was otherwise" || fail "key maps: $(sed -n '/cipi_cache_path {/,$p' "$M")"
sk=$(awk '/map \$args \$cipi_cache_skip_args/ { f = 1 } f && /~\*/ { print; exit }' "$M" | sed -E 's/^ *"~\*(.*)" 0;$/\1/')
tr=$(awk '/map \$args \$cipi_cache_tracking_only/ { f = 1 } f && /~\*/ { print; exit }' "$M" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
[[ -n "$sk" && "$sk" == "$tr" ]] && pass "the two maps read the same list (one place: CACHE_TRACKING_PARAMS)" || fail "lists differ: ${sk} / ${tr}"
for p in fbclid gclid msclkid srsltid ttclid twclid li_fat_id dclid yclid epik _kx 'mtm_[a-z0-9_]+' 'pk_[a-z0-9_]+' _hsenc _hsmi 'hsa_[a-z0-9_]+' cn-reloaded usqp fb_action_ids fb_source igshid 'utm_[a-z0-9_]+'; do
    grep -qF "|${p}|" <<< "|${tr#^((}" || grep -qF "(${p}|" <<< "$tr" || grep -qF "|${p})" <<< "$tr" || fail "not in the list: ${p}"
done
pass "the list: utm_*, fbclid, gclid, msclkid, srsltid, ttclid, Matomo, HubSpot, Klaviyo, Cookie Notice, AMP…"
! grep -qE '(\||\()(ref|aff|ao_noptimize|age-verified|s|p)(\||\))' <<< "$tr" && pass "…not what a page reads to change itself (ref, aff, ao_noptimize, age-verified, s, p)" || fail "a functional parameter in the list"
# The regular expressions as PCRE reads them (nginx's are PCRE too).
re_match() { perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$1" "$2"; }
okm=1
for a in 'fbclid=AAA' 'fbclid=BBB&utm_source=x' 'utm_source=nl&utm_medium=email&utm_campaign=bf' 'FBCLID=x' 'gclid=1&gbraid=2' 'srsltid=AfmB' 'pk_campaign=x&mtm_kwd=y' 'hsa_acc=1&_hsenc=2'; do
    re_match "$tr" "$a" || { okm=0; fail "not tracking only: ${a}"; }
done
for a in 'x=1' 'fbclid=A&x=1' 'ref=abc' 's=shoes' 'p=12' 'fbclid' 'utm_source=x&page=2' 'ao_noptimize=1'; do
    re_match "$tr" "$a" && { okm=0; fail "taken as tracking only: ${a}"; }
done
(( okm )) && pass "tracking only: fbclid=…, several of them, any case; not x=1, a mix, ref, s, p, a name without =" || true
cpath() { perl -e 'my $u = $ARGV[0]; $u =~ /^(?<p>[^?]*)/; print $+{p}' "$1"; }
key() { if [[ "$1" == *\?* ]] && re_match "$tr" "${1#*\?}"; then printf '%s?cipi-tracking' "$(cpath "$1")"; else printf '%s' "$1"; fi; }
[[ "$(key '/?fbclid=AAA')" == "/?cipi-tracking" && "$(key '/?fbclid=BBB')" == "/?cipi-tracking" && "$(key '/')" == "/" \
   && "$(key '/blog/post/?gclid=1&utm_source=g')" == "/blog/post/?cipi-tracking" && "$(key '/shop/?x=1')" == "/shop/?x=1" ]] \
    && pass "the keys: /?fbclid=AAA and /?fbclid=BBB are one copy, apart from /; /shop/?x=1 is its URI (and not cached: skip_args)" || fail "keys: $(key '/?fbclid=AAA') $(key '/')"
[[ "$(H '_cache_tracking_alternation' | head -c 29)" == "(utm_[a-z0-9_]+|fbclid|gclid|" ]] && pass "_cache_tracking_alternation: CACHE_TRACKING_PARAMS as one alternation" || fail "alternation"
[[ "$(H 'CACHE_TRACKING_PARAMS+=("bad;name" "x)y"); _cache_tracking_alternation' | grep -c 'bad\|x)y')" == 0 ]] && pass "…a name nginx would read as its own is left out" || fail "alternation filter"
# purge: the copy of the links goes with the page
mkdir -p "$CG/root/wpress/a/b"
printf '\nKEY: httpsGETwpress.test/hello/?cipi-tracking\nbody\n' > "$CG/root/wpress/a/b/k1"
printf '\nKEY: httpsGETwpress.test/hello/\nbody\n' > "$CG/root/wpress/a/b/k2"
printf '\nKEY: httpsGETwpress.test/other/?cipi-tracking\nbody\n' > "$CG/root/wpress/a/b/k3"
n=$(H 'cache_purge wpress /hello/')
[[ "$n" == 2 && ! -f "$CG/root/wpress/a/b/k1" && ! -f "$CG/root/wpress/a/b/k2" && -f "$CG/root/wpress/a/b/k3" ]] && pass "purge /hello/: the page and the copy of its links, not another page's" || fail "purge: n=${n} $(ls "$CG/root/wpress/a/b")"

# ══ 2. an immediate clear ════════════════════════════════════
echo "--- clear"
rm -rf "$CG/root/wpress"; mkdir -p "$CG/root/wpress/1/aa" "$CG/root/wpress/2/bb"
for i in 1 2 3 4 5; do echo p > "$CG/root/wpress/1/aa/p$i"; done; echo p > "$CG/root/wpress/2/bb/q"
ln -s /etc/hostname "$CG/root/wpress/2/bb/link"; ino0=$(stat -c %i "$CG/root/wpress")
out=$(cache wpress clear)
grep -q "emptied — 6 page(s)" <<< "$out" && [[ -d "$CG/root/wpress" && -z "$(ls -A "$CG/root/wpress")" && "$(stat -c %i "$CG/root/wpress")" != "$ino0" ]] && pass "clear: 6 pages counted, the folder there and empty — a new one, the old moved aside in one rename" || fail "clear: ${out} $(find "$CG/root/wpress")"
[[ -z "$(ls -A "$CG/root" | grep '^\.\(trash\|counting\)-')" && -f /etc/hostname ]] && pass "…what was moved aside is deleted (here at once), a symlink in it is not followed" || fail "trash left: $(ls -A "$CG/root")"
# asynchronous: the folder is empty before the deletions end
mkdir -p "$CG/root/wpress/1/aa"; for i in $(seq 1 50); do echo p > "$CG/root/wpress/1/aa/p$i"; done
out=$(CACHE_TRASH_SYNC= bash -c "$CH CACHE_TRASH_SYNC=; cache_clear wpress" 2>&1)
[[ "$out" == 50 && -z "$(ls -A "$CG/root/wpress")" ]] && pass "clear without waiting: 50 pages, the folder empty at once" || fail "async clear: ${out}"
for i in $(seq 1 50); do [[ -z "$(ls -A "$CG/root" | grep '^\.trash-')" ]] && break; sleep 0.2; done
[[ -z "$(ls -A "$CG/root" | grep '^\.\(trash\|counting\)-')" ]] && pass "…and the sweep in the background deletes what was moved aside" || fail "background sweep: $(ls -A "$CG/root")"
grep -q 'systemd-run --quiet --collect --no-block' "${LIB}/cache.sh" && grep -q 'IOSchedulingClass=idle' "${LIB}/cache.sh" && grep -q 'Nice=19' "${LIB}/cache.sh" \
    && pass "the sweep is a transient unit of its own (not a child of the PHP-FPM worker that asked), idle I/O, nice 19" || fail "systemd-run"
grep -q '</dev/null >/dev/null 2>&1 &' "${LIB}/cache.sh" && pass "…without systemd: setsid, its output not the caller's (a plugin's pipe is not held open)" || fail "setsid fallback"
mkdir -p "$CG/root/.trash-old-1" "$CG/root/.counting-wpress-1"; echo x > "$CG/root/.trash-old-1/f"; echo x > "$CG/root/.counting-wpress-1/f"
touch -d '2 hours ago' "$CG/root/.counting-wpress-1"
H 'cache_trash_sweep' >/dev/null
[[ ! -e "$CG/root/.trash-old-1" && ! -e "$CG/root/.counting-wpress-1" ]] && pass "a sweep takes what a reboot left, and a count stopped an hour ago" || fail "leftovers: $(ls -A "$CG/root")"
mkdir -p "$CG/root/.counting-wpress-2"; H 'cache_trash_sweep' >/dev/null
[[ -d "$CG/root/.counting-wpress-2" ]] && pass "…not a count going on now" || fail "a fresh count swept"
rm -rf "$CG/root/.counting-wpress-2"
mkdir -p "$CG/root/.trash-lock-1"; echo x > "$CG/root/.trash-lock-1/f"
( flock 9; sleep 1.5 ) 9> "$CG/root/.trash.lock" &
sleep 0.3; H 'cache_trash_sweep' >/dev/null; wait
[[ -f "$CG/root/.trash-lock-1/f" ]] && pass "one sweep at a time: a second finds the lock taken and leaves" || fail "lock"
H 'cache_trash_sweep' >/dev/null; [[ ! -e "$CG/root/.trash-lock-1" ]] || fail "sweep after the lock"
mkdir -p "$CG/root/wpress/x"; echo p > "$CG/root/wpress/x/p1"; ino=$(stat -c %i "$CG/root/wpress")
H "_cache_is_mount() { [[ \"\$1\" == '$CG/root/wpress' ]]; }; cache_clear wpress" >/dev/null
[[ -z "$(find "$CG/root/wpress" -type f)" && "$(stat -c %i "$CG/root/wpress")" == "$ino" ]] \
    && pass "a mount point is emptied in place: a tmpfs is never moved" || fail "tmpfs clear: $(ls -A "$CG/root")"
grep -q 'CACHE_UNIT_DIR CACHE_MEMINFO CACHE_TRASH_SYNC' "${LIB}/cipi-cache-clear.sh" && pass "cipi-cache-clear: the new variables of the environment are not trusted either" || fail "cipi-cache-clear unset"

# ══ 3. storage memory (#561) ═════════════════════════════════
echo "--- storage memory"
UN=$(H '_cache_unit_name wpress'); UF="$CG/units/${UN}"
[[ "$UN" == *.mount && "$(H '_cache_unit_name blog' | tr -d '\n')" == "$(systemd-escape --path --suffix=mount "$CG/root/blog" 2>/dev/null || echo "${UN/wpress/blog}")" ]] \
    && pass "the unit is named after the folder (var-cache-nginx-cipi-<app>.mount on a server)" || fail "unit name: ${UN}"
CACHE_ROOT=/var/cache/nginx/cipi bash -c "source '${LIB}/common.sh' 2>/dev/null; source '${LIB}/cache.sh'; _cache_unit_name blog" | grep -qx 'var-cache-nginx-cipi-blog.mount' && pass "…var-cache-nginx-cipi-blog.mount" || fail "default unit name"
mkdir -p "$CG/root/wpress/1"; echo old > "$CG/root/wpress/1/p"
out=$(cache wpress storage memory); rc=$?
[[ $rc -eq 0 ]] && grep -q "is in memory — a tmpfs of 320 MB" <<< "$out" && pass "storage memory: a tmpfs of 320 MB (256m and a quarter)" || fail "storage memory: rc=${rc} ${out}"
grep -q 'This server has 2000 MB of RAM' <<< "$out" && grep -q 'No swap on this server' <<< "$out" && pass "…a small server and no swap: said" || fail "warnings: ${out}"
grep -qx 'What=tmpfs' "$UF" && grep -qx "Where=$CG/root/wpress" "$UF" && grep -qx "Options=size=320m,mode=0700,uid=$(id -u),gid=$(id -g),noexec,nosuid,nodev" "$UF" \
   && grep -qx 'LazyUnmount=yes' "$UF" && grep -qx 'Before=nginx.service' "$UF" && grep -qx 'WantedBy=local-fs.target' "$UF" \
    && pass "the mount unit: tmpfs on the same folder, 320m, 0700 and nginx's user, noexec nosuid nodev, before nginx, lazy unmount" || fail "unit: $(cat "$UF" 2>/dev/null)"
grep -qx "enable --now ${UN}" "$CG/systemctl.log" && [[ -f "$CG/mounted/${UN}" ]] && pass "enabled and mounted (again at boot)" || fail "not mounted: $(cat "$CG/systemctl.log")"
grep -q "max_size=256m min_free=64m inactive=" "$CG/confd/cipi-cache-wpress.conf" && pass "the zone: min_free=64m — the manager makes room before the tmpfs is full" || fail "zone: $(cat "$CG/confd/cipi-cache-wpress.conf")"
[[ ! -e "$CG/root/wpress/1/p" ]] && pass "what was cached on disk was moved aside before the mount (not left hidden under it)" || fail "old disk pages"
j=$(cache wpress --json)
jq -e '.storage == "memory" and .in_memory == true and .memory.tmpfs_mb == 320 and .memory.ram_mb == 2000 and .memory.limit_mb == 500 and .memory.share_percent == 25' <<< "$j" >/dev/null \
    && pass "status --json: storage, in_memory, the tmpfs, the RAM, the limit (a quarter)" || fail "status json: $(jq -c '{storage, in_memory, memory}' <<< "$j")"
grep -q 'in memory' <<< "$(cache wpress)" && grep -q 'memory' <<< "$(cache list)" && pass "status and list say: in memory" || fail "text: $(cache wpress)"
out=$(cache wpress storage memory); grep -q 'kept in memory already' <<< "$out" && pass "storage memory twice: already" || fail "twice: ${out}"
: > "$CG/systemctl.log"
out=$(cache wpress size 448m); rc=$?
[[ $rc -ne 0 ]] && grep -q 'would take 560 MB of its 2000 MB of RAM — more than the 25% (500 MB)' <<< "$out" && [[ "$(jq -r .wpress.page_cache.size "$CG/apps.json")" == 256m ]] \
    && pass "more than a quarter of the RAM: refused, with the numbers; nothing changed" || fail "budget: rc=${rc} ${out}"
out=$(cache wpress size 128m); rc=$?
[[ $rc -eq 0 ]] && grep -qx "Options=size=160m,mode=0700,uid=$(id -u),gid=$(id -g),noexec,nosuid,nodev" "$UF" && grep -qx "reload ${UN}" "$CG/systemctl.log" && grep -q 'min_free=32m' "$CG/confd/cipi-cache-wpress.conf" \
    && pass "a new size: the unit written again and remounted (the pages stay), min_free 32m" || fail "resize: rc=${rc} ${out} $(cat "$CG/systemctl.log")"
# another app's memory counts
jq '.big.object_cache = {enabled: true, memory: "384mb"}' "$CG/apps.json" > "$CG/a.tmp" && mv "$CG/a.tmp" "$CG/apps.json"
out=$(cache wpress size 256m); rc=$?
[[ $rc -ne 0 ]] && grep -q '384 MB taken by the others' <<< "$out" && pass "…and the caches of the other apps count (a WordPress object cache of 384mb)" || fail "others: rc=${rc} ${out}"
jq 'del(.big.object_cache)' "$CG/apps.json" > "$CG/a.tmp" && mv "$CG/a.tmp" "$CG/apps.json"
out=$(cache wpress storage disk); rc=$?
[[ $rc -eq 0 && ! -e "$UF" && ! -f "$CG/mounted/${UN}" ]] && grep -qx "disable --now ${UN}" "$CG/systemctl.log" && ! grep -q min_free "$CG/confd/cipi-cache-wpress.conf" \
    && pass "storage disk: unmounted, the unit gone, the zone without min_free" || fail "disk: rc=${rc} ${out}"
touch "$CG/no-mount"
out=$(cache wpress storage memory); rc=$?
[[ $rc -ne 0 ]] && grep -q "Could not mount the memory" <<< "$out" && [[ "$(jq -r .wpress.page_cache.storage "$CG/apps.json")" == disk && ! -e "$UF" ]] \
    && pass "a mount that fails: said, the setting back to disk, no unit left" || fail "mount failure: rc=${rc} ${out} $(jq -c .wpress.page_cache "$CG/apps.json")"
rm -f "$CG/no-mount"
cache wpress off >/dev/null
out=$(cache wpress on --storage=memory); rc=$?
[[ $rc -eq 0 ]] && grep -q 'in memory' <<< "$out" && [[ -f "$CG/mounted/${UN}" ]] && pass "on --storage=memory" || fail "on --storage: rc=${rc} ${out}"
out=$(cache wpress on --storage=ram-disk); [[ $? -ne 0 ]] && grep -q "Invalid --storage" <<< "$out" && pass "…--storage is memory or disk" || fail "bad storage: ${out}"
out=$(cache wpress off); rc=$?
[[ $rc -eq 0 && ! -e "$UF" && ! -f "$CG/mounted/${UN}" && ! -d "$CG/root/wpress" ]] && pass "off: unmounted, the unit and the folder gone" || fail "off: rc=${rc} ${out}"
[[ "$(jq -r .wpress.page_cache.storage "$CG/apps.json")" == memory ]] && pass "…memory is kept for the next on" || fail "storage kept"
out=$(cache spa storage memory); [[ $? -ne 0 ]] && grep -q 'Node app' <<< "$out" && pass "a Node app: refused" || fail "node storage: ${out}"
cache bed on --storage=memory >/dev/null; UB="$CG/units/$(H '_cache_unit_name bed')"
H 'cache_remove_app bed' >/dev/null
[[ ! -e "$UB" && ! -f "$CG/mounted/${UB##*/}" ]] && pass "an app that is deleted takes its tmpfs and its unit with it" || fail "remove app"
grep -q 'cipi cache <app> storage memory|disk' "${ROOT}/cipi" && grep -q 'storage) sub="memory disk"' "${LIB}/completion.sh" && pass "help and completion: storage" || fail "help storage"
cp "$CG/apps.json.start" "$CG/apps.json"; rm -f "$CG"/confd/cipi-cache-*.conf "$CG"/units/* "$CG"/mounted/*

# ══ 4. the WordPress object cache ════════════════════════════
echo "--- object cache"
WP="$CG/home/wpress/htdocs"; mkdir -p "$WP/wp-content"
cat > "$WP/wp-config.php" <<'PHP'
<?php
define( 'DB_NAME', 'wpress' );
define( 'DB_USER', 'wpress' );
define( 'DB_PASSWORD', 'secret' );
// define( 'WP_REDIS_HOST', 'old.example' );
$table_prefix = 'wp_';
define( 'WP_DEBUG', false );

/* That's all, stop editing! Happy publishing. */

if ( ! defined( 'ABSPATH' ) ) {
	define( 'ABSPATH', __DIR__ . '/' );
}
require_once ABSPATH . 'wp-settings.php';
PHP
chmod 640 "$WP/wp-config.php"; cp "$WP/wp-config.php" "$CG/wp-config.orig"
[[ "$(H 'ocache_wp_config wpress')" == "$WP/wp-config.php" ]] && pass "WordPress found: the wp-config.php that loads wp-settings.php" || fail "wp-config: $(H 'ocache_wp_config wpress')"
j=$(cache wpress object --json)
jq -e '.supported and .wordpress and (.enabled | not) and .config.state == "none" and .dropin == "none" and (.ready | not)' <<< "$j" >/dev/null && pass "object --json: off, WordPress, no lines, no drop-in" || fail "status off: ${j}"
out=$(cache wpress object on); rc=$?
[[ $rc -eq 0 ]] && grep -q "Object cache on for 'wpress' — a Valkey of its own, 64mb at most" <<< "$out" && pass "object on: a Valkey of its own, 64mb" || fail "on: rc=${rc} ${out}"
grep -q 'One step in WordPress' <<< "$out" && grep -q 'Redis Object Cache' <<< "$out" && grep -q 'Enable Object Cache' <<< "$out" && pass "…and the one step left in WordPress" || fail "next step: ${out}"
C="$CG/vk/wpress.conf"
grep -qx 'save ""' "$C" && grep -qx 'maxmemory 64mb' "$C" && grep -qx 'maxmemory-policy allkeys-lru' "$C" && ! grep -q '^save 3600' "$C" && grep -qx 'bind 127.0.0.1' "$C" && grep -qx 'protected-mode yes' "$C" \
    && pass "the cache profile: nothing saved, 64mb, least recently used out, 127.0.0.1, protected" || fail "conf: $(cat "$C")"
port=$(awk '$1 == "port" { print $2 }' "$C"); pw=$(awk '$1 == "requirepass" { print $2 }' "$C")
W="$WP/wp-config.php"
grep -qF "define( 'WP_REDIS_PORT', ${port} );" "$W" && grep -qF "define( 'WP_REDIS_PASSWORD', '${pw}' );" "$W" && grep -qF "define( 'WP_REDIS_HOST', '127.0.0.1' );" "$W" \
    && pass "wp-config.php: WP_REDIS_HOST, PORT and PASSWORD of its own instance" || fail "wp-config: $(cat "$W")"
awk '/BEGIN Cipi object cache/ { b = NR } /That.s all, stop editing/ { s = NR } END { exit !(b && s && b < s) }' "$W" && pass "…above \"That's all, stop editing!\", where WordPress asks for custom values" || fail "placement"
php -l "$W" >/dev/null 2>&1 && pass "…and php -l reads it" || fail "php -l"
[[ "$(stat -c %a "$W")" == 640 ]] && pass "…the mode of the file kept (640)" || fail "mode: $(stat -c %a "$W")"
[[ -z "$(ls -A "$WP" | grep '^\.cipi-wp-config')" ]] && pass "…no hidden copy left" || fail "temp left: $(ls -A "$WP")"
jq -e '.wpress.object_cache == {enabled: true, memory: "64mb"} and (.wpress.valkey_port | tostring) == "'"$port"'"' "$CG/apps.json" >/dev/null && pass "apps.json: object_cache and the instance's port" || fail "apps.json: $(jq -c .wpress "$CG/apps.json")"
j=$(cache wpress object --json)
jq -e '.enabled and .instance == "running" and .config.state == "on" and .keys == 7 and .hits == 90 and .misses == 10 and .hit_ratio == 90 and .used_memory == "1.00M" and .port == '"$port"'' <<< "$j" >/dev/null \
    && pass "object --json: running, keys, hits, misses, 90% of the reads found" || fail "status on: ${j}"
! grep -q "$pw" <<< "$j" && ! grep -qi 'password' <<< "$j" && ! grep -q "$pw" <<< "$(cache wpress object)" && pass "no password in the status, the JSON or the text" || fail "password in the status"
! grep -q "$pw" "$CG/actions.log" "$CG/notify.log" "$CG/valkey.log" 2>/dev/null && pass "…nor in the log, the notifications or a command line" || fail "password logged"
out=$(cache wpress object on); grep -q 'on already (64mb)' <<< "$out" && pass "on twice: already" || fail "twice: ${out}"
cp "$W" "$CG/w.before"
out=$(cache wpress object on --memory=128M); rc=$?
[[ $rc -eq 0 ]] && grep -qx 'maxmemory 128mb' "$C" && grep -q 'maxmemory wpress 128mb' "$CG/valkey.log" && cmp -s "$W" "$CG/w.before" && [[ "$(jq -r .wpress.object_cache.memory "$CG/apps.json")" == 128mb ]] \
    && pass "on --memory=128M: the limit changes in place (128mb), the instance and wp-config.php stay" || fail "memory via on: rc=${rc} ${out}"
out=$(cache wpress object memory 256mb); [[ $? -eq 0 ]] && grep -qx 'maxmemory 256mb' "$C" && pass "object memory 256mb" || fail "memory: ${out}"
out=$(cache wpress object memory 600mb); rc=$?
[[ $rc -ne 0 ]] && grep -q 'more than the 25% (500 MB)' <<< "$out" && grep -qx 'maxmemory 256mb' "$C" && pass "…more than the share of the RAM: refused, nothing changed" || fail "object budget: rc=${rc} ${out}"
out=$(cache wpress object memory 8mb); [[ $? -ne 0 ]] && grep -q 'Invalid size' <<< "$out" && pass "…16mb at least" || fail "small: ${out}"
out=$(cache wpress object flush); [[ $? -eq 0 ]] && grep -q 'emptied — 7 key(s)' <<< "$out" && grep -q "cli ${port} FLUSHALL" "$CG/valkey.log" && pass "flush: FLUSHALL on its own instance, the keys counted" || fail "flush: ${out}"
# off: the file as it was, byte for byte
out=$(cache wpress object off); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$W" "$CG/wp-config.orig" && [[ ! -f "$C" ]] && [[ "$(jq -c '.wpress | [has("object_cache"), has("valkey_port")]' "$CG/apps.json")" == '[false,false]' ]] \
    && pass "off: wp-config.php byte for byte as it was, the instance and the settings gone" || fail "off: rc=${rc} ${out} $(diff "$W" "$CG/wp-config.orig")"
out=$(cache wpress object off); grep -q 'off already' <<< "$out" && pass "off twice: already" || fail "off twice: ${out}"
# off with the drop-in there: WP_REDIS_DISABLED
cache wpress object on >/dev/null
printf '<?php\n/**\n * Plugin Name: Redis Object Cache Drop-In\n */\n' > "$WP/wp-content/object-cache.php"
j=$(cache wpress object --json); jq -e '.dropin == "redis-cache" and .ready' <<< "$j" >/dev/null && pass "the Redis Object Cache drop-in installed: ready" || fail "ready: ${j}"
out=$(cache wpress object off); rc=$?
[[ $rc -eq 0 ]] && grep -qF "define( 'WP_REDIS_DISABLED', true );" "$W" && ! grep -q 'WP_REDIS_PORT' "$W" && php -l "$W" >/dev/null 2>&1 && grep -q 'Disable Object Cache' <<< "$out" \
    && pass "off with the drop-in there: WP_REDIS_DISABLED — it does not knock at the shared Valkey" || fail "off dropin: rc=${rc} ${out}"
[[ "$(cache wpress object --json | jq -r .config.state)" == disabled ]] && pass "…config.state: disabled" || fail "state disabled"
rm -f "$WP/wp-content/object-cache.php"
out=$(cache wpress object off); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$W" "$CG/wp-config.orig" && grep -q 'the drop-in is gone' <<< "$out" && pass "…the drop-in removed, off again takes the line away: the file as it was" || fail "off after dropin: ${out}"
# refusals
cp "$CG/wp-config.orig" "$W"
sed -i "s|^\$table_prefix|define( 'WP_REDIS_HOST', 'redis.internal' );\n\$table_prefix|" "$W"
out=$(cache wpress object on); rc=$?
[[ $rc -ne 0 ]] && grep -q 'defines WP_REDIS_HOST itself' <<< "$out" && [[ ! -f "$C" ]] && ! grep -q 'BEGIN Cipi' "$W" \
    && pass "a WP_REDIS_HOST of its own: refused with its name, no instance, the file untouched" || fail "conflict: rc=${rc} ${out}"
grep -q "// define( 'WP_REDIS_HOST', 'old.example' );" "$CG/wp-config.orig" && pass "…a commented one is not a conflict (it was in the file all along)" || fail "comment fixture"
cp "$CG/wp-config.orig" "$W"; echo 'if ( $x ) {' >> "$W"; cp "$W" "$CG/w.broken"
out=$(cache wpress object on); rc=$?
[[ $rc -ne 0 ]] && grep -q 'php -l refused' <<< "$out" && cmp -s "$W" "$CG/w.broken" && [[ ! -f "$C" ]] && [[ -z "$(ls -A "$WP" | grep '^\.cipi')" ]] \
    && pass "php -l refuses the new text: nothing replaced, the instance removed, no copy left" || fail "lint: rc=${rc} ${out}"
cp "$CG/wp-config.orig" "$CG/real-config.php"; rm -f "$W"; ln -s "$CG/real-config.php" "$W"
out=$(cache wpress object on); rc=$?
[[ $rc -ne 0 ]] && grep -q 'not a plain file' <<< "$out" && cmp -s "$CG/real-config.php" "$CG/wp-config.orig" && [[ ! -f "$C" ]] && pass "wp-config.php a symlink: refused, what it names untouched" || fail "symlink: rc=${rc} ${out}"
rm -f "$W"; printf '<?php\ndefine( "DB_NAME", "x" );\ndefine( "ABSPATH", __DIR__ . "/" );\n// wp-settings.php is loaded by index.php\n' > "$W"
out=$(cache wpress object on); rc=$?
[[ $rc -ne 0 ]] && grep -q "Cipi does not know where to write" <<< "$out" && [[ ! -f "$C" ]] && pass "no place to write (no stop-editing line, no require of wp-settings.php): refused, no instance" || fail "no anchor: rc=${rc} ${out}"
cp "$CG/wp-config.orig" "$W"; chmod 640 "$W"
touch "$CG/vk-fail"; out=$(cache wpress object on); rc=$?; rm -f "$CG/vk-fail"
[[ $rc -ne 0 ]] && grep -q 'Could not start a Valkey' <<< "$out" && cmp -s "$W" "$CG/wp-config.orig" && pass "no instance can start: refused, the file untouched" || fail "vk fail: ${out}"
# Bedrock: the docroot is web/, no stop-editing line, the require of wp-settings.php
BW="$CG/home/bed/htdocs/web"; mkdir -p "$BW"
printf '%s\n' '<?php' "require_once dirname(__DIR__) . '/vendor/autoload.php';" "require_once dirname(__DIR__) . '/config/application.php';" "require_once ABSPATH . 'wp-settings.php';" > "$BW/wp-config.php"
out=$(cache bed object on); rc=$?
[[ $rc -eq 0 ]] && awk '/BEGIN Cipi object cache/ { b = NR } /wp-settings\.php/ { s = NR } END { exit !(b && s && b < s) }' "$BW/wp-config.php" && php -l "$BW/wp-config.php" >/dev/null 2>&1 \
    && pass "Bedrock (web/): the lines right above the require of wp-settings.php" || fail "bedrock: rc=${rc} ${out} $(cat "$BW/wp-config.php")"
cache bed object off >/dev/null
# not WordPress, Laravel, Node
out=$(cache big object on); [[ $? -ne 0 ]] && grep -q 'No WordPress' <<< "$out" && pass "a custom app without WordPress: refused" || fail "no wp: ${out}"
_valkey_shop() { bash -c "$CH _valkey_conf_text shop 6450 Abcdefghijklmnop1234 '' ''" > "$CG/vk/shop.conf"; }; _valkey_shop
out=$(cache shop object on); [[ $? -ne 0 ]] && grep -q 'Laravel app' <<< "$out" && grep -q 'valkey isolate' <<< "$out" && pass "a Laravel app: refused, its Valkey is cipi valkey's" || fail "laravel: ${out}"
out=$(cache shop object off); grep -q 'off already' <<< "$out" && [[ -f "$CG/vk/shop.conf" && "$(jq -r .shop.valkey_port "$CG/apps.json")" == 6450 ]] \
    && pass "object off on a Laravel app with its own Valkey: nothing removed, its port kept" || fail "laravel off: ${out} $(jq -c .shop "$CG/apps.json")"
out=$(cache spa object on); [[ $? -ne 0 ]] && grep -q 'Node app' <<< "$out" && pass "a Node app: refused" || fail "node: ${out}"
grep -q 'ARG_force' "${LIB}/object-cache.sh" && fail "a --force in the object cache (the panel must not skip a check)" || pass "no --force anywhere in the object cache: the panel and the CLI hold the same line"
grep -q '_app_file_op "$app" "$f"' "${LIB}/object-cache.sh" && grep -q 'app_read "$app" "$cfg"' "${LIB}/object-cache.sh" && ! grep -qE '(^|[^_])(cat|tee|cp) [^|]*> *"\$cfg"' "${LIB}/object-cache.sh" \
    && pass "wp-config.php is read and written as the app's user (app_read, _app_file_op), never by root" || fail "as the app's user"
grep -q 'mktemp "$(dirname -- "$f")/.cipi-wp-config.XXXXXX"' "${LIB}/object-cache.sh" && pass "…next to it under a hidden name that does not end in .php (nginx serves no dotfile, runs no .php that is not one)" || fail "temp name"
# As a real app user, where the test runs as root: the write goes through sudo -u <app>.
if [[ "$(id -u)" -eq 0 ]] && command -v useradd >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
    RU="cipit$$"; RU="${RU:0:12}"; RH="${TMP}/rh"; mkdir -p "$RH/htdocs"; chmod 711 "$TMP"
    if useradd -M -d "$RH" -s /usr/sbin/nologin "$RU" >/dev/null 2>&1; then
        cp "$CG/wp-config.orig" "$RH/htdocs/wp-config.php"; chown -R "$RU:$RU" "$RH"; chmod 750 "$RH"; chmod 640 "$RH/htdocs/wp-config.php"
        printf '%s\n' '<?php' "/* That's all, stop editing! Happy publishing. */" > "$TMP/new.php"
        RW=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; RED=; NC=; app_get() { [[ \"\$2\" == php ]] && echo 8.3; }; source '${LIB}/object-cache.sh' 2>/dev/null; _ocache_config_write '$RU' '$RH/htdocs/wp-config.php' < '$TMP/new.php'; echo rc=\$?" 2>&1)
        [[ "$RW" == *rc=0* && "$(stat -c %U "$RH/htdocs/wp-config.php")" == "$RU" && "$(stat -c %a "$RH/htdocs/wp-config.php")" == 640 ]] && cmp -s "$RH/htdocs/wp-config.php" "$TMP/new.php" \
            && pass "as a real app user (sudo -u): written, still the app's file, its mode kept" || fail "real user write: ${RW} $(stat -c '%U %a' "$RH/htdocs/wp-config.php")"
        rm -f "$RH/htdocs/wp-config.php"; ln -s /etc/hostname "$RH/htdocs/wp-config.php"; chown -h "$RU:$RU" "$RH/htdocs/wp-config.php"; hn=$(md5sum < /etc/hostname)
        RW=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; RED=; NC=; app_get() { [[ \"\$2\" == php ]] && echo 8.3; }; source '${LIB}/object-cache.sh' 2>/dev/null; _ocache_config_write '$RU' '$RH/htdocs/wp-config.php' < '$TMP/new.php'; echo rc=\$?" 2>&1)
        [[ "$RW" == *rc=2* && "$(md5sum < /etc/hostname)" == "$hn" && -L "$RH/htdocs/wp-config.php" ]] && pass "…a wp-config.php that is a link to a file of root's: refused, the file it names untouched" || fail "real user symlink: ${RW}"
        userdel "$RU" >/dev/null 2>&1 || true
    else
        pass "(useradd refused here: the real-user check is skipped)"
    fi
else
    pass "(not root: the real-user check is skipped)"
fi
# the real valkey.sh: the profiles
d=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; VALKEY_CONF_DIR='$CG/vk2' VALKEY_DATA_DIR='$CG/vk2d'; source '${LIB}/valkey.sh'; _valkey_conf_text shop 6400 Abcdefghijklmnop1234")
c=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; VALKEY_CONF_DIR='$CG/vk2' VALKEY_DATA_DIR='$CG/vk2d'; source '${LIB}/valkey.sh'; _valkey_conf_text blog 6401 Abcdefghijklmnop1234 64mb '' cache")
grep -qx 'save 3600 1' <<< "$d" && ! grep -q 'save ""\|maxmemory' <<< "$d" && pass "valkey.sh: a Laravel app's instance is as it was (saved to disk, no limit unless asked)" || fail "data profile: ${d}"
grep -qx 'save ""' <<< "$c" && grep -qx 'maxmemory 64mb' <<< "$c" && grep -qx 'maxmemory-policy allkeys-lru' <<< "$c" && ! grep -q '^save 3' <<< "$c" && pass "…the cache profile: nothing saved, a limit, LRU" || fail "cache profile: ${c}"
mkdir -p "$CG/vk2"; printf '%s\n' "$c" > "$CG/vk2/blog.conf"; printf '%s\n' "$d" > "$CG/vk2/shop.conf"
[[ "$(bash -c "source '${LIB}/common.sh' 2>/dev/null; VALKEY_CONF_DIR='$CG/vk2'; source '${LIB}/valkey.sh'; valkey_instance_profile blog; valkey_instance_profile shop" | paste -sd' ')" == "cache data" ]] \
    && pass "valkey_instance_profile tells an object cache from a Laravel app's instance" || fail "profile detection"
# a real server for what it answers (redis-server is protocol-compatible)
RS=$(command -v valkey-server || command -v redis-server || true)
if [[ -n "$RS" ]]; then
    RP=6599; "$RS" --port "$RP" --bind 127.0.0.1 --requirepass Abcdefghijklmnop1234 --save '' --appendonly no --daemonize yes --dir "$TMP" --logfile "$TMP/rs.log" >/dev/null 2>&1; sleep 0.5
    rr=$(bash -c "source '${LIB}/common.sh' 2>/dev/null; VALKEY_CONF_DIR='$CG/vk2'; source '${LIB}/valkey.sh'; source '${LIB}/cache.sh'; source '${LIB}/object-cache.sh'
        _valkey_cli $RP Abcdefghijklmnop1234 SET a 1 >/dev/null; _valkey_cli $RP Abcdefghijklmnop1234 GET a >/dev/null; _valkey_cli $RP Abcdefghijklmnop1234 GET nope >/dev/null
        _ocache_stats $RP Abcdefghijklmnop1234" 2>&1)
    IFS='|' read -r rb rh rk rhit rmiss rev <<< "$rr"
    [[ "$rb" =~ ^[0-9]+$ && -n "$rh" && "$rk" == 1 && "$rhit" -ge 1 && "$rmiss" -ge 1 && "$rev" == 0 ]] && pass "_ocache_stats against a real server: bytes, keys, hits, misses, evicted" || fail "real stats: ${rr}"
    REDISCLI_AUTH=Abcdefghijklmnop1234 "$(command -v valkey-cli || command -v redis-cli)" -p "$RP" shutdown nosave >/dev/null 2>&1 || true
else
    pass "(no redis-server here: the real-server check is skipped)"
fi
# cipi sync: an app that arrived with its object cache on
cp "$CG/wp-config.orig" "$W"
cache wpress object on >/dev/null; port=$(awk '$1 == "port" { print $2 }' "$C"); pw=$(awk '$1 == "requirepass" { print $2 }' "$C")
rm -f "$C"
H 'ocache_sync_adopt wpress' >/dev/null
[[ -f "$C" && "$(awk '$1 == "port" { print $2 }' "$C")" == "$port" && "$(awk '$1 == "requirepass" { print $2 }' "$C")" == "$pw" ]] && grep -q "create wpress ${port} cache" "$CG/valkey.log" \
    && pass "cipi sync: an instance here with the port and the password wp-config.php names — the file stays as it is" || fail "sync adopt: $(tail -3 "$CG/valkey.log")"
rm -f "$C"; touch "$CG/vk-fail"; H 'ocache_sync_adopt wpress' >/dev/null; rm -f "$CG/vk-fail"
grep -qF "define( 'WP_REDIS_DISABLED', true );" "$W" && [[ "$(jq -r '.wpress | has("object_cache")' "$CG/apps.json")" == false ]] && php -l "$W" >/dev/null 2>&1 \
    && pass "…no instance can start here: WP_REDIS_DISABLED, the cache off — WordPress is not pointed at a server that is not there" || fail "sync fail: $(grep -A3 BEGIN "$W")"
grep -q 'ocache_sync_adopt "$app"' "${LIB}/sync.sh" && pass "sync.sh adopts the object cache of a custom app" || fail "sync hook"
printf '%s\n' "$(bash -c "$CH _valkey_conf_text wpress 6470 Abcdefghijklmnop1234 64mb '' cache")" > "$C"
mkdir -p "$CG/home/wpress/shared"
H 'valkey_sync_keep wpress' >/dev/null
[[ ! -e "$CG/home/wpress/shared/.env" && "$(jq -r .wpress.valkey_port "$CG/apps.json")" == 6470 ]] && pass "valkey_sync_keep: a WordPress object cache gets its port in apps.json, never a .env" || fail "sync keep: $(ls -A "$CG/home/wpress/shared")"
grep -q '/usr/local/bin/cipi cache \*' "${LIB}/cipi-api-sudoers.sh" && pass "the panel's sudoers: cipi cache * (storage and object included)" || fail "sudoers"
grep -q 'cipi cache <app> object on' "${ROOT}/cipi" && grep -q 'object)  sub="on off memory flush status --json"' "${LIB}/completion.sh" && pass "help and completion: object" || fail "help object"

# ══ 5. the migration ═════════════════════════════════════════
echo "--- migration 5.20.0"
cp "$CG/apps.json.start" "$CG/apps.json"; rm -f "$CG"/confd/* "$CG"/units/* "$CG"/mounted/*
cache wpress on >/dev/null; cache bed on >/dev/null
# what 5.19 wrote: the old key, the old maps
sed -i 's/\$cipi_cache_key_uri/$request_uri/' "$CG/sites/wpress" "$CG/sites/bed"
sed -i '/^# What a page is kept under/,$d' "$M"
cp "$CG/sites/wpress" "$CG/old.wpress"
MIG() { bash -c "export CIPI_LIB='${LIB}' CIPI_CONFIG='$CG/cfg' CIPI_LOG='$CG/log'; source '$CG/h.sh'; source() { case \"\$1\" in */common.sh|*/cache.sh|*/app.sh) return 0 ;; *) builtin source \"\$@\" ;; esac; }; export -f vault_read 2>/dev/null; . '${LIB}/migrations/5.20.0.sh'" 2>&1; }
mkdir -p "$CG/cfg"; cp "$CG/apps.json" "$CG/cfg/apps.json"
out=$(MIG); rc=$?
[[ $rc -eq 0 ]] && grep -q 'one copy for the links of a campaign — wpress bed\|one copy for the links of a campaign — bed wpress' <<< "$out" && grep -q 'cipi_cache_key_uri' "$CG/sites/wpress" && grep -q 'map $cipi_cache_tracking_only $cipi_cache_key_uri' "$M" \
    && pass "migration: the maps and the vhost of every app with the cache on, written again" || fail "migration: rc=${rc} ${out}"
grep -q 'Migration 5.20.0 complete' <<< "$out" && pass "…complete" || fail "migration end"
sed -i 's/\$cipi_cache_key_uri/$request_uri/' "$CG/sites/wpress"; sed -i '/^# What a page is kept under/,$d' "$M"; cp "$CG/sites/wpress" "$CG/old.wpress"; cp "$M" "$CG/old.maps"
touch "$CG/refuse"; out=$(MIG); rc=$?; rm -f "$CG/refuse"
[[ $rc -eq 0 ]] && grep -q 'everything was put back' <<< "$out" && cmp -s "$CG/sites/wpress" "$CG/old.wpress" && cmp -s "$M" "$CG/old.maps" \
    && pass "nginx refuses: the maps and the vhosts as they were, and said" || fail "migration refused: rc=${rc} ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
