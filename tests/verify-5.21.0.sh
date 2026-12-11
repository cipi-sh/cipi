#!/bin/bash
# 5.21.0: OPcache sized to the server and checked per pool; a campaign link
# shares its cached copy only with plain values.
#  - /etc/php/<ver>/fpm/conf.d/90-cipi-opcache.ini: the sizes for the server's
#    RAM, read before 99-cipi.ini (a value set with cipi ini stays), written by
#    cipi php install, setup, the migration and cipi php opcache tune;
#  - opcache.validate_permission = 1 in that file: with one cache for every
#    pool of a PHP-FPM, a cached script was given to a pool whose user cannot
#    read the file — shown here with two workers of one master, then closed;
#  - cipi php opcache [<ver>] [--json]: what the cache of each PHP-FPM holds,
#    asked over FastCGI through the placeholder pool (the php command has a
#    cache of its own); ok, tight, full, unknown; what to run for more room;
#  - cipi monitor: the check "opcache" warns when a cache is full;
#  - the migration: each PHP-FPM tested, then restarted once; refused, the
#    file as it was; the page cache maps written again, nginx tested;
#  - the page cache: tracking parameters share a copy only when their values
#    say nothing to a browser;
#  - cipi-cache-clear checks names with the C alphabet whatever the caller's
#    language; a limit that is reduced says so.
# PHP-FPM, systemctl and nginx are stubs; PHP itself is the one of this
# machine (the checks that need it, or root, say so when they are skipped).
# Run from repo root: bash tests/verify-5.21.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0; SKIP=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
skip() { echo "  SKIP: $*"; SKIP=$((SKIP + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.21.0 regression checks ==="
mkstub() { cat > "$1"; chmod +x "$1"; }

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.21.0 "$v" | sort -V | head -1)" == 5.21.0 ]] && pass "version.md >= 5.21.0" || fail "version.md"
grep -q '^## \[5.21.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.21.0" || fail "CHANGELOG"
for f in "${ROOT}/cipi" "${ROOT}/setup.sh" "${LIB}/opcache.sh" "${LIB}/php.sh" "${LIB}/ini.sh" "${LIB}/monitor.sh" "${LIB}/cache.sh" "${LIB}/cipi-cache-clear.sh" "${LIB}/app.sh" "${LIB}/self-update.sh" "${LIB}/completion.sh" "${LIB}/migrations/5.21.0.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done
HAVE_PHP=false; command -v php >/dev/null 2>&1 && HAVE_PHP=true
if $HAVE_PHP; then php -l "${LIB}/cipi-opcache-probe.php" >/dev/null 2>&1 && pass "cipi-opcache-probe.php parses" || fail "probe parse"; else skip "php -l of the probe (no php here)"; fi

# ── a server in a folder ─────────────────────────────────────
S="${TMP}/srv"; mkdir -p "$S"/{etc/8.3/fpm/conf.d,etc/8.4/fpm/conf.d,etc/8.4/cli/conf.d,etc/notphp/fpm/conf.d,run,cfg,log,bin,confd}
meminfo() { printf 'MemTotal:       %s kB\nMemFree:          900000 kB\nSwapTotal:             0 kB\n' "$(( $1 * 1024 ))" > "$S/meminfo"; }
meminfo 7941
mkstub "$S/bin/systemctl" <<EOF
#!/bin/bash
echo "\$*" >> "$S/systemctl.log"
case "\$1" in
    is-active) [[ ! -f "$S/down-\${*: -1}" ]] ;;
    restart)   [[ ! -f "$S/norestart-\$2" ]] ;;
    *) exit 0 ;;
esac
EOF
for pv in 8.3 8.4; do
mkstub "$S/bin/php-fpm${pv}" <<EOF
#!/bin/bash
[[ "\${1:-}" == "-t" ]] || exit 0
echo "-t" >> "$S/fpm-test-${pv}.log"
[[ -f "$S/refuse-${pv}" ]] && { echo "ERROR: failed to load configuration" >&2; exit 78; }
exit 0
EOF
done
mkstub "$S/bin/nginx" <<EOF
#!/bin/bash
[[ "\${1:-}" == "-t" ]] || exit 0
echo "-t" >> "$S/nginx.log"
[[ -f "$S/nginx-refuse" ]] && { echo 'nginx: [emerg] pcre2_compile() failed' >&2; exit 1; }
exit 0
EOF
mkstub "$S/bin/hostname" <<'EOF'
#!/bin/bash
echo box
EOF
ENVS="export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH='$S/bin:$PATH' OPCACHE_PHP_ETC='$S/etc' OPCACHE_MEMINFO='$S/meminfo' OPCACHE_RUN_DIR='$S/run' OPCACHE_PROBE='${LIB}/cipi-opcache-probe.php' CACHE_CONF_DIR='$S/confd' CACHE_NGINX_CONF='$S/nginx.conf';"
# O <bash>: the library alone. C <bash>: with common.sh, as `cipi` loads it.
O() { bash -c "$ENVS source '${LIB}/opcache.sh'; $1" 2>&1; }
C() { bash -c "$ENVS RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=; source '${LIB}/common.sh' 2>/dev/null; vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }; log_action() { echo \"\$*\" >> '$S/actions.log'; }; cipi_notify() { echo \"NOTIFY [\$3] \$1\" >> '$S/notify.log'; }; source '${LIB}/opcache.sh'; $1" 2>&1; }
F84="$S/etc/8.4/fpm/conf.d/90-cipi-opcache.ini"

echo "--- the sizes, by RAM"
ok=1
while read -r ram want; do
    got=$(O "opcache_sizes_for $ram"); [[ "$got" == "$want" ]] || { ok=0; fail "RAM ${ram} MB: ${got} (wanted ${want})"; }
done <<'T'
0 128 16 32531
961 128 16 32531
1799 128 16 32531
1963 192 24 32531
3917 256 32 65407
7941 384 48 65407
15990 512 64 130987
64312 512 64 130987
abc 128 16 32531
T
(( ok )) && pass "1 GB: 128 MB (PHP's own, more strings and files) · 2 GB: 192 · 4 GB: 256 · 8 GB: 384 · 16 GB and more: 512 — as the kernel counts a 2, 4, 8, 16 GB server"
for n in 32531 65407 130987; do
    $HAVE_PHP && { php -r '$n = (int) $argv[1]; for ($i = 2; $i * $i <= $n; $i++) { if ($n % $i === 0) exit(1); } exit(0);' "$n" || fail "${n} is not a prime"; }
done
pass "the numbers of files are the primes PHP rounds up to"
[[ "$(O 'opcache_ram_mb')" == 7941 ]] && pass "the RAM is MemTotal" || fail "ram: $(O 'opcache_ram_mb')"
[[ "$(O 'opcache_versions' | paste -sd' ' -)" == "8.3 8.4" ]] && pass "the PHP versions: the folders of /etc/php that are one, with a PHP-FPM" || fail "versions: $(O 'opcache_versions' | paste -sd' ' -)"

echo "--- the file"
out=$(O 'opcache_defaults_write 8.4'); rc=$?
[[ $rc -eq 0 && "$out" == changed && -f "$F84" ]] && pass "written for PHP 8.4, and said: PHP-FPM has to restart" || fail "write: rc=${rc} ${out}"
[[ "$(grep -v '^;' "$F84")" == $'opcache.memory_consumption = 384\nopcache.interned_strings_buffer = 48\nopcache.max_accelerated_files = 65407\nopcache.validate_permission = 1' ]] \
    && pass "three sizes for 8 GB, and validate_permission = 1" || fail "file: $(cat "$F84")"
[[ "$(stat -c '%a' "$F84")" == 644 ]] && ! ls -A "$S/etc/8.4/fpm/conf.d" | grep -q '^\.cipi-opcache' && pass "0644, and nothing left behind next to it" || fail "mode / leftovers: $(ls -lA "$S/etc/8.4/fpm/conf.d")"
[[ "$(printf '%s\n' 10-opcache.ini 90-cipi-opcache.ini 99-cipi.ini 99-zz-cipi-jit.ini | sort | paste -sd' ' -)" == "10-opcache.ini 90-cipi-opcache.ini 99-cipi.ini 99-zz-cipi-jit.ini" ]] \
    && pass "read after PHP's own opcache.ini and before 99-cipi.ini, where cipi ini writes" || fail "order of the names"
out=$(O 'opcache_defaults_write 8.4'); [[ -z "$out" ]] && pass "again: the same file, nothing to restart" || fail "idempotent: ${out}"
meminfo 15990; out=$(O 'opcache_defaults_write 8.4'); grep -q '^opcache.memory_consumption = 512$' "$F84" && [[ "$out" == changed ]] && pass "the server was resized: the sizes of the new RAM" || fail "resize: ${out}"
meminfo 7941; O 'opcache_defaults_write 8.4' >/dev/null
echo secret > "$S/elsewhere"; rm -f "$F84"; ln -s "$S/elsewhere" "$F84"; O 'opcache_defaults_write 8.4' >/dev/null
[[ ! -L "$F84" && "$(cat "$S/elsewhere")" == secret ]] && grep -q 'memory_consumption = 384' "$F84" && pass "a symlink in its place is replaced, not written through" || fail "symlink: $(ls -l "$F84") / $(cat "$S/elsewhere")"
for bad in '../8.4' '8.4/../8.3' '8' 'notphp' '8.4; id' ''; do out=$(O "opcache_defaults_write '$bad'"); [[ $? -ne 0 && -z "$out" ]] || fail "wrote for the version '${bad}'"; done
[[ ! -e "$S/etc/notphp/fpm/conf.d/90-cipi-opcache.ini" ]] && pass "a version that is not one (a path, a word, a command): refused" || fail "wrote in notphp"
mv "$S/etc/8.3/fpm/conf.d" "$S/real83"; ln -s "$S/real83" "$S/etc/8.3/fpm/conf.d"
out=$(O 'opcache_defaults_write 8.3'); rc=$?; [[ $rc -ne 0 && -z "$(ls -A "$S/real83")" ]] && pass "a conf.d that is a symlink is not followed" || fail "symlinked conf.d: rc=${rc} $(ls -A "$S/real83")"
rm -f "$S/etc/8.3/fpm/conf.d"; mv "$S/real83" "$S/etc/8.3/fpm/conf.d"

echo "--- under cipi ini"
[[ "$(O 'opcache_setting 8.4 opcache.memory_consumption')" == "384 cipi" && "$(O 'opcache_setting 8.3 opcache.memory_consumption')" == "128 php" && "$(O 'opcache_setting 8.3 opcache.interned_strings_buffer')" == "8 php" && "$(O 'opcache_setting 8.3 opcache.max_accelerated_files')" == "10000 php" ]] \
    && pass "sized by Cipi where its file is, PHP's own (128, 8, 10000) where it is not" || fail "setting: $(O 'opcache_setting 8.4 opcache.memory_consumption') / $(O 'opcache_setting 8.3 opcache.memory_consumption')"
printf 'memory_limit = 256M\nopcache.memory_consumption = 1024\n opcache.max_accelerated_files=200000 \n' > "$S/etc/8.4/fpm/conf.d/99-cipi.ini"
[[ "$(O 'opcache_setting 8.4 opcache.memory_consumption')" == "1024 ini" && "$(O 'opcache_setting 8.4 opcache.max_accelerated_files')" == "200000 ini" && "$(O 'opcache_setting 8.4 opcache.interned_strings_buffer')" == "48 cipi" ]] \
    && pass "a value set with cipi ini (99-cipi.ini) is the one that counts; the others stay Cipi's" || fail "ini wins: $(O 'opcache_setting 8.4 opcache.memory_consumption')"
[[ -z "$(O 'opcache_default_read 8.4 memory_limit')" && "$(O 'opcache_default_read 8.4 opcache.interned_strings_buffer')" == 48 ]] && pass "opcache_default_read: the three sizes and nothing else" || fail "default_read"
# PHP itself, reading the folder as PHP-FPM does: the names in order, the last line wins.
OPINI=$(php --ini 2>/dev/null | tr ',' '\n' | grep -o '/[^ ]*opcache\.ini' | head -1 || true)
if $HAVE_PHP && [[ -n "$OPINI" && -f "$OPINI" ]]; then
    cp "$OPINI" "$S/etc/8.4/fpm/conf.d/10-opcache.ini"
    got=$(PHP_INI_SCAN_DIR="$S/etc/8.4/fpm/conf.d" php -r 'echo ini_get("opcache.memory_consumption"), " ", ini_get("opcache.interned_strings_buffer"), " ", ini_get("opcache.max_accelerated_files"), " ", ini_get("opcache.validate_permission");' 2>/dev/null)
    [[ "$got" == "1024 48 200000 1" ]] && pass "PHP reads it so: cipi ini's memory and files, Cipi's strings, validate_permission on" || fail "php reads: ${got}"
    rm -f "$S/etc/8.4/fpm/conf.d/99-cipi.ini"
    got=$(PHP_INI_SCAN_DIR="$S/etc/8.4/fpm/conf.d" php -r 'echo ini_get("opcache.memory_consumption"), " ", ini_get("opcache.interned_strings_buffer"), " ", ini_get("opcache.max_accelerated_files"), " ", ini_get("opcache.validate_permission");' 2>/dev/null)
    [[ "$got" == "384 48 65407 1" ]] && pass "…and without cipi ini: Cipi's sizes, in place of 128, 8 and 10000" || fail "php reads the defaults: ${got}"
    rm -f "$S/etc/8.4/fpm/conf.d/10-opcache.ini"
else
    skip "PHP reading the folder (no php with OPcache here)"; rm -f "$S/etc/8.4/fpm/conf.d/99-cipi.ini"
fi
out=$(C "source '${LIB}/ini.sh' 2>/dev/null; _ini_global_file() { echo '$S/etc/'\"\$1/\$2\"'/conf.d/99-cipi.ini'; }; _ini_effective opcache.memory_consumption '' 8.4; echo \"\$_INI_VALUE|\$_INI_SOURCE\"" | tail -1)
[[ "$out" == "384|cipi (the server's RAM)" ]] && pass "cipi ini shows it: 384, set by Cipi for the server's RAM — not what the php command would say" || fail "cipi ini: ${out}"
printf 'opcache.memory_consumption = 640\n' > "$S/etc/8.4/fpm/conf.d/99-cipi.ini"
out=$(C "source '${LIB}/ini.sh' 2>/dev/null; _ini_global_file() { echo '$S/etc/'\"\$1/\$2\"'/conf.d/99-cipi.ini'; }; _ini_effective opcache.memory_consumption '' 8.4; echo \"\$_INI_VALUE|\$_INI_SOURCE\"" | tail -1)
[[ "$out" == "640|global" ]] && pass "…and a value of cipi ini's own first" || fail "cipi ini global: ${out}"
rm -f "$S/etc/8.4/fpm/conf.d/99-cipi.ini"

echo "--- one cache, many pools: a script is given to who may read it"
if $HAVE_PHP && [[ "$(id -u)" -eq 0 ]] && php -m 2>/dev/null | grep -qx pcntl && php -m 2>/dev/null | grep -qx posix && php -m 2>/dev/null | grep -qi 'Zend OPcache' && id nobody >/dev/null 2>&1; then
    W="${TMP}/pools"; mkdir -p "$W/b" "$W/a"; chmod 711 "$TMP" "$W"; chmod 750 "$W/b"; chmod 755 "$W/a"
    echo '<?php return "wp-config of b";' > "$W/b/secret.php"; chmod 640 "$W/b/secret.php"; touch -d '1 minute ago' "$W/b/secret.php"
    cat > "$W/two-pools.php" <<EOF
<?php
// One master and two workers that share its OPcache, as two PHP-FPM pools do.
\$f = '$W/b/secret.php';
\$worker = function (callable \$run) { \$pid = pcntl_fork(); if (\$pid === 0) { \$run(); exit(0); } pcntl_waitpid(\$pid, \$st); };
// pool b, the owner: its site is served, the script is cached
\$worker(function () use (\$f) { include \$f; });
// pool a: another user, open_basedir on its own home
\$worker(function () use (\$f) {
    ini_set('open_basedir', '$W/a');
    posix_setgid((int) posix_getpwnam('nobody')['gid']); posix_setuid((int) posix_getpwnam('nobody')['uid']);
    echo 'disk=', var_export(@file_get_contents(\$f), true), ' cached=', var_export(opcache_is_script_cached(\$f), true), ' include=', var_export(@include \$f, true), "\n";
});
EOF
    base="-d opcache.enable=1 -d opcache.enable_cli=1 -d opcache.file_update_protection=0"
    # shellcheck disable=SC2086
    out=$(php $base -d opcache.validate_permission=0 "$W/two-pools.php" 2>&1)
    [[ "$out" == "disk=false cached=true include='wp-config of b'" ]] \
        && pass "as PHP ships: a pool that cannot read another app's file — not on disk, not past open_basedir — is given it from the cache" || fail "the reason for the line did not show: ${out}"
    # with the line Cipi writes, taken from its file
    vp=$(sed -n 's/^opcache\.validate_permission *= *//p' "$F84")
    # shellcheck disable=SC2086
    out=$(php $base -d "opcache.validate_permission=${vp}" "$W/two-pools.php" 2>&1)
    [[ "$vp" == 1 && "$out" == "disk=false cached=true include=false" ]] \
        && pass "with Cipi's file (opcache.validate_permission = 1): the script is in the cache, and not given to that pool" || fail "validate_permission: vp=${vp} ${out}"
else
    skip "two pools on one cache (needs root, php with pcntl, posix and OPcache)"
fi

echo "--- what a PHP-FPM's cache holds: asked over FastCGI"
PROBE="${LIB}/cipi-opcache-probe.php"
if $HAVE_PHP; then
    # A PHP-FPM that is this script: it reads one FastCGI request, writes what
    # it was asked to a file, and answers as told (ok: the probe's own answer).
    cat > "$S/fpm-stub.php" <<'EOF'
<?php
[$me, $sock, $mode, $log] = $argv;
@unlink($sock);
$srv = stream_socket_server('unix://' . $sock) or exit(1);
$c = stream_socket_accept($srv, 20) or exit(1);
$read = function (int $n) use ($c) { $d = ''; while (strlen($d) < $n) { $x = fread($c, $n - strlen($d)); if ($x === false || $x === '') { exit(2); } $d .= $x; } return $d; };
$params = ''; $types = []; $role = null; $keep = null;
while (true) {
    $h = unpack('Cv/Ct/nid/nlen/Cpad/Cres', $read(8));
    $body = $h['len'] ? $read($h['len']) : ''; if ($h['pad']) { $read($h['pad']); }
    $types[] = $h['t'] . ':' . $h['len'];
    if ($h['t'] === 1) { $b = unpack('nrole/Cflags', $body); $role = $b['role']; $keep = $b['flags'] & 1; }
    if ($h['t'] === 4) { $params .= $body; }
    if ($h['t'] === 5 && $h['len'] === 0) { break; }
}
$p = []; $i = 0; $len = function () use (&$params, &$i) { $b = ord($params[$i]); if ($b < 128) { $i++; return $b; } $n = unpack('N', substr($params, $i, 4))[1] & 0x7fffffff; $i += 4; return $n; };
while ($i < strlen($params)) { $nl = $len(); $vl = $len(); $p[substr($params, $i, $nl)] = substr($params, $i + $nl, $vl); $i += $nl + $vl; }
file_put_contents($log, json_encode(['version' => $h['v'], 'id' => $h['id'], 'role' => $role, 'keep' => $keep, 'records' => $types, 'params' => $p]));
$rec = fn (int $t, string $s, int $pad = 0) => pack('CCnnCC', 1, $t, 1, strlen($s), $pad, 0) . $s . str_repeat("\0", $pad);
$end = $rec(3, pack('NCx3', 0, 0));
if ($mode === 'ok') {
    $json = (string) shell_exec('CIPI_OPCACHE_PROBE=answer ' . escapeshellarg(PHP_BINARY) . ' -d opcache.enable_cli=1 ' . escapeshellarg($p['SCRIPT_FILENAME'] ?? '/nonexistent') . ' 2>/dev/null');
    $out = "Content-type: application/json\r\nCache-Control: no-store\r\n\r\n" . $json;
    // in two records, with padding, as PHP-FPM may send it
    $cut = intdiv(strlen($out), 2);
    fwrite($c, $rec(6, substr($out, 0, $cut), 3) . $rec(6, substr($out, $cut), 5) . $rec(6, '') . $end);
} elseif ($mode === '404') {
    fwrite($c, $rec(7, "Primary script unknown\n") . $rec(6, "Status: 404 Not Found\r\nContent-type: text/html\r\n\r\nFile not found.\n") . $end);
} elseif ($mode === 'html') {
    fwrite($c, $rec(6, "Content-type: text/html\r\n\r\n<html>hello</html>") . $end);
} elseif ($mode === 'full') {
    fwrite($c, $rec(6, "Content-type: application/json\r\n\r\n" . file_get_contents($argv[4] . '.answer')) . $end);
}
fclose($c);
EOF
    fpm() { rm -f "$S/run/php8.4-fpm.sock" "$S/asked.json"; php "$S/fpm-stub.php" "$S/run/php8.4-fpm.sock" "$1" "$S/asked.json" & local i; for i in $(seq 1 100); do [[ -S "$S/run/php8.4-fpm.sock" ]] && break; sleep 0.05; done; }
    fpm ok; out=$(php "$PROBE" "$S/run/php8.4-fpm.sock" 2>&1); rc=$?; wait
    [[ $rc -eq 0 ]] && jq -e '.enabled == true and .sapi == "cli" and (.memory.total > 0) and (.memory.used > 0) and (.max_keys > 0) and (.settings.memory_mb > 0)
        and (.restarts | has("memory") and has("keys") and has("manual")) and (.strings.total >= 0) and (has("scripts")) and (.full | type) == "boolean"' <<< "$out" >/dev/null 2>&1 \
        && pass "the probe asks PHP-FPM and prints its cache: memory, strings, scripts, keys, restarts, the sizes it runs with" || fail "probe: rc=${rc} ${out}"
    ! grep -q 'secret\|scripts":{\|full_path' <<< "$out" && [[ "$(jq -r '.scripts | type' <<< "$out")" == number ]] && pass "…numbers, never the list of the scripts" || fail "probe lists scripts: ${out}"
    jq -e --arg f "$PROBE" '.version == 1 and .role == 1 and .keep == 0 and .params.SCRIPT_FILENAME == $f and .params.REQUEST_METHOD == "GET" and .params.QUERY_STRING == ""
        and (.records | index("4:0") != null) and (.records | last) == "5:0"' "$S/asked.json" >/dev/null 2>&1 \
        && pass "a FastCGI request as a web server makes it: a responder, the script's name, GET, no body, the connection not kept" || fail "request: $(cat "$S/asked.json" 2>/dev/null)"
    fpm 404; out=$(php "$PROBE" "$S/run/php8.4-fpm.sock" 2>&1); rc=$?; wait
    [[ $rc -eq 1 ]] && grep -q 'PHP-FPM answered 404: Primary script unknown' <<< "$out" && pass "PHP-FPM cannot find the script: said, exit 1" || fail "404: rc=${rc} ${out}"
    fpm html; out=$(php "$PROBE" "$S/run/php8.4-fpm.sock" 2>/dev/null); rc=$?; wait
    [[ $rc -eq 1 && -z "$out" ]] && pass "an answer that is not a state: nothing printed, exit 1" || fail "html: rc=${rc} ${out}"
    rm -f "$S/run/php8.4-fpm.sock"; out=$(php "$PROBE" "$S/run/php8.4-fpm.sock" 2>&1); rc=$?
    [[ $rc -eq 1 ]] && grep -q 'cannot reach' <<< "$out" && pass "no PHP-FPM behind the socket: exit 1" || fail "no socket: rc=${rc} ${out}"
    out=$(php "$PROBE" 'relative.sock' 2>&1); [[ $? -eq 2 ]] && out=$(php "$PROBE" 2>&1); [[ $? -eq 2 ]] && pass "a socket that is not a path, or none: usage, exit 2" || fail "usage"
    out=$(CIPI_OPCACHE_PROBE=answer php -d opcache.enable_cli=0 "$PROBE" 2>/dev/null); jq -e '.enabled == false and .memory.total == 0' <<< "$out" >/dev/null 2>&1 && pass "OPcache off: said, with nothing made up" || fail "off: ${out}"
    # through the library: the placeholder pool's socket of that PHP
    fpm ok; out=$(O 'opcache_probe 8.4'); rc=$?; wait
    [[ $rc -eq 0 ]] && jq -e '.enabled and (.keys | type) == "number"' <<< "$out" >/dev/null 2>&1 && pass "opcache_probe 8.4: /run/php/php8.4-fpm.sock, the placeholder pool every PHP of Cipi has" || fail "opcache_probe: rc=${rc} ${out}"
    out=$(O 'opcache_probe 8.3'); [[ $? -ne 0 && -z "$out" ]] && pass "…no socket for that PHP: nothing, and no error on the screen" || fail "probe 8.3: ${out}"
    fpm html; out=$(O 'opcache_probe 8.4'); rc=$?; wait; [[ $rc -ne 0 && -z "$out" ]] && pass "…an answer of another shape is not passed on" || fail "probe html: ${out}"
else
    skip "the FastCGI probe (no php here)"
fi

echo "--- cipi php opcache"
# The cache as the probe would report it: <used MB> <free MB> <wasted MB> <keys> <max keys> <full> <restart pending> <oom restarts> <hash restarts>
answer() { jq -nc --argjson u "$1" --argjson f "$2" --argjson w "$3" --argjson k "$4" --argjson mk "$5" --argjson full "$6" --argjson rp "$7" --argjson oom "$8" --argjson hr "$9" \
    '{enabled: true, php: "8.4.15", sapi: "fpm-fcgi", full: $full, restart_pending: $rp, memory: {total: (($u + $f + $w) * 1048576), used: ($u * 1048576), free: ($f * 1048576), wasted: ($w * 1048576)},
      strings: {total: 50331648, used: 20971520, free: 29360128}, scripts: 8412, keys: $k, max_keys: $mk, hits: 998000, misses: 2000,
      restarts: {memory: $oom, keys: $hr, manual: 0}, started: 1795000000, last_restart: 0,
      settings: {memory_mb: 384, strings_mb: 48, files: 65407, validate_permission: true, validate_timestamps: true}}' > "$S/answer.json"; }
ST() { C "opcache_probe() { [[ \"\$1\" == 8.4 && -f '$S/answer.json' ]] && cat '$S/answer.json'; }; $1"; }
answer 180 200 4 9950 65407 false false 0 0
j=$(ST 'opcache_status_json 8.4')
jq -e '.php == "8.4" and .state == "ok" and .answers and .enabled and .ram_mb == 7941 and .sized == {memory_mb: 384, memory_mb_by: "cipi", strings_mb: 48, strings_mb_by: "cipi", files: 65407, files_by: "cipi"}
    and .for_this_ram == {memory_mb: 384, strings_mb: 48, files: 65407} and .file and .validate_permission and .memory_percent == 47.9 and .keys_percent == 15.2
    and .cache.scripts == 8412 and .cache.hit_percent == 99.8 and .cache.restarts == {memory: 0, keys: 0, manual: 0} and .cache.running_php == "8.4.15"' <<< "$j" >/dev/null 2>&1 \
    && pass "--json for a PHP: what it is sized to and by whom, what the cache holds, how full, room left" || fail "status json: ${j}"
[[ -z "$(ST "opcache_advice '$j'")" ]] && pass "room left: nothing to run" || fail "advice when ok"
answer 350 20 14 9950 65407 false false 0 0; j=$(ST 'opcache_status_json 8.4')
[[ "$(jq -r '.state' <<< "$j")" == tight && "$(ST "opcache_advice '$j'")" == "cipi ini set opcache.memory_consumption=576 --php=8.4" ]] && pass "over 90% of the memory: nearly full, and half as much again is what to set" || fail "tight memory: $(jq -c '[.state, .memory_percent]' <<< "$j") / $(ST "opcache_advice '$j'")"
answer 100 280 4 60000 65407 false false 0 0; j=$(ST 'opcache_status_json 8.4')
[[ "$(jq -r '.state' <<< "$j")" == tight && "$(ST "opcache_advice '$j'")" == "cipi ini set opcache.max_accelerated_files=130987 --php=8.4" ]] && pass "over 90% of the keys: nearly full, and the next prime of files" || fail "tight keys: $(ST "opcache_advice '$j'")"
answer 380 2 2 65407 65407 true false 3 1; j=$(ST 'opcache_status_json 8.4')
[[ "$(jq -r '.state' <<< "$j")" == full && "$(ST "opcache_advice '$j'" | paste -sd'|' -)" == "cipi ini set opcache.memory_consumption=576 --php=8.4|cipi ini set opcache.max_accelerated_files=130987 --php=8.4" ]] \
    && pass "PHP says the cache is full: full, with both what to set" || fail "full: $(jq -c '[.state]' <<< "$j") / $(ST "opcache_advice '$j'")"
answer 380 2 2 9950 65407 true true 3 0; [[ "$(ST 'opcache_status_json 8.4' | jq -r '.state')" == tight ]] && pass "full with a restart about to happen: PHP is making room itself" || fail "restart pending"
j=$(ST 'opcache_status_json 8.3')
jq -e '.state == "unknown" and (.answers | not) and .cache == null and .sized.memory_mb == 128 and .sized.memory_mb_by == "php" and (.file | not) and .validate_permission == null' <<< "$j" >/dev/null 2>&1 \
    && pass "a PHP-FPM that does not answer: unknown, with what it is sized to (PHP's own, no file of Cipi yet)" || fail "unknown: ${j}"
answer 180 200 4 9950 65407 false false 0 0
out=$(ST '_opcache_status_cmd'); rc=$?
[[ $rc -eq 0 ]] && grep -q 'OPcache — PHP 8.3' <<< "$out" && grep -q 'OPcache — PHP 8.4' <<< "$out" && grep -q '180.0 MB of 384.0 MB used' <<< "$out" && grep -q '8412 cached — 9950 keys of 65407' <<< "$out" \
    && grep -q 'Room left' <<< "$out" && grep -q 'PHP-FPM 8.3 did not answer' <<< "$out" && grep -q '384 MB (by Cipi, for the RAM)' <<< "$out" && grep -q 'cipi php opcache tune' <<< "$out" \
    && pass "cipi php opcache: every PHP, its sizes and who set them, what it holds, the verdict" || fail "status text: rc=${rc} ${out}"
answer 380 2 2 65407 65407 true false 3 1; out=$(ST '_opcache_status_cmd 8.4')
grep -q 'Full — what does not fit is compiled at every request, for every app on PHP 8.4' <<< "$out" && grep -q 'More room: cipi ini set opcache.memory_consumption=576 --php=8.4' <<< "$out" && ! grep -q 'PHP 8.3' <<< "$out" \
    && pass "…one PHP, full: said in words, with the command" || fail "full text: ${out}"
jq '.settings.validate_permission = false' "$S/answer.json" > "$S/a2" && mv "$S/a2" "$S/answer.json"; out=$(ST '_opcache_status_cmd 8.4')
grep -q 'Shared without a check' <<< "$out" && pass "a PHP-FPM that runs without the check (not restarted yet): said, with cipi php opcache tune" || fail "validate_permission off: ${out}"
answer 180 200 4 9950 65407 false false 0 0
j=$(ST '_opcache_status_cmd --json'); jq -e '.ram_mb == 7941 and (.php | length) == 2 and .php[0].php == "8.3" and .php[1].state == "ok"' <<< "$j" >/dev/null 2>&1 && pass "--json: the RAM and every PHP" || fail "cmd json: ${j}"
out=$(ST '_opcache_status_cmd 9.9'); [[ $? -ne 0 ]] && grep -q 'PHP 9.9 is not installed' <<< "$out" && out=$(ST '_opcache_status_cmd --wat') && false || grep -q "Unknown option" <<< "$(ST '_opcache_status_cmd --wat')" \
    && pass "a PHP that is not installed, an option that is not one: refused" || fail "bad args"
out=$(C "source '${LIB}/php.sh' 2>/dev/null; opcache_probe() { cat '$S/answer.json'; }; php_command opcache 8.4 --json" | tail -n +1); jq -e '.php[0].php == "8.4"' <<< "$out" >/dev/null 2>&1 \
    && pass "cipi php opcache → lib/opcache.sh" || fail "dispatch: ${out}"

echo "--- cipi php opcache tune"
: > "$S/systemctl.log"; rm -f "$S"/fpm-test-*.log "$S/actions.log"
out=$(C '_opcache_tune_cmd'); rc=$?
[[ $rc -eq 0 ]] && grep -q 'PHP 8.3: OPcache sized for this server — PHP-FPM restarted' <<< "$out" && grep -q 'PHP 8.4: sized for this RAM already' <<< "$out" \
    && [[ "$(grep -c '^restart ' "$S/systemctl.log")" == 1 ]] && grep -qx 'restart php8.3-fpm' "$S/systemctl.log" && [[ -f "$S/fpm-test-8.3.log" && ! -f "$S/fpm-test-8.4.log" ]] \
    && grep -q 'OPCACHE TUNED: php 8.3 memory=384 strings=48 files=65407' "$S/actions.log" \
    && pass "every PHP: the one without the file is written, tested, restarted and logged; the one that has it is left alone" || fail "tune: rc=${rc} ${out} / $(cat "$S/systemctl.log")"
meminfo 15990; : > "$S/systemctl.log"; touch "$S/refuse-8.4"; cp "$F84" "$S/before84"
out=$(C '_opcache_tune_cmd 8.4'); rm -f "$S/refuse-8.4"
grep -q 'PHP-FPM refused the configuration' <<< "$out" && cmp -s "$F84" "$S/before84" && ! grep -q '^restart' "$S/systemctl.log" \
    && pass "PHP-FPM refuses the configuration: not restarted, the file as it was" || fail "tune refused: ${out} / $(cat "$S/systemctl.log")"
rm -f "$S/etc/8.3/fpm/conf.d/90-cipi-opcache.ini"; touch "$S/refuse-8.3"; out=$(C '_opcache_tune_cmd 8.3'); rm -f "$S/refuse-8.3"
[[ ! -e "$S/etc/8.3/fpm/conf.d/90-cipi-opcache.ini" ]] && pass "…and where there was none, none is left" || fail "tune refused, new file left"
printf 'opcache.memory_consumption = 1024\n' > "$S/etc/8.4/fpm/conf.d/99-cipi.ini"; : > "$S/systemctl.log"
out=$(C '_opcache_tune_cmd 8.4')
grep -q '^opcache.memory_consumption = 512$' "$F84" && grep -qx 'restart php8.4-fpm' "$S/systemctl.log" && grep -q 'opcache.memory_consumption is set with cipi ini on PHP 8.4 and stays' <<< "$out" \
    && pass "after a resize: the new sizes, one restart — and what cipi ini set is said to stay" || fail "tune resize: ${out}"
rm -f "$S/etc/8.4/fpm/conf.d/99-cipi.ini"; meminfo 7941
out=$(C '_opcache_tune_cmd 9.9'); [[ $? -ne 0 ]] && pass "a PHP that is not installed: refused" || fail "tune 9.9"

echo "--- the monitor"
meminfo 7941; O 'opcache_defaults_write 8.3; opcache_defaults_write 8.4' >/dev/null
MON() { C "source '${LIB}/monitor.sh' 2>/dev/null; opcache_probe() { [[ -f '$S/answer-'\"\$1\"'.json' ]] && cat '$S/answer-'\"\$1\"'.json'; }; _mon_check_opcache"; }
grep -q '^opcache|PHP OPcache$' <<< "$(C "source '${LIB}/monitor.sh'; _mon_catalog")" && grep -q '^monitor_opcache|Monitor|' "${LIB}/notifications.sh" && jq -e '.checks.opcache.enabled == true' <<< "$(C "source '${LIB}/monitor.sh'; _mon_default_config")" >/dev/null \
    && pass "a check of its own, on by default, with its notification (monitor_opcache)" || fail "catalog / trigger / default"
answer 180 200 4 9950 65407 false false 0 0; cp "$S/answer.json" "$S/answer-8.4.json"; cp "$S/answer.json" "$S/answer-8.3.json"
j=$(MON); jq -e '.status == "ok" and (.summary | test("room on 2 PHP version"))' <<< "$j" >/dev/null 2>&1 && pass "room everywhere: ok" || fail "monitor ok: ${j}"
answer 380 2 2 65407 65407 true false 3 1; cp "$S/answer.json" "$S/answer-8.4.json"
j=$(MON); jq -e '.status == "warn" and .summary == "OPcache full on PHP 8.4" and (.detail | test("PHP 8.4: OPcache is full — 380 MB of 384 MB, 65407 keys of 65407")) and (.detail | test("More room: cipi ini set opcache.memory_consumption=576 --php=8.4")) and (.detail | test("cipi php opcache"))' <<< "$j" >/dev/null 2>&1 \
    && pass "a cache that is full: a warning that names the PHP, the numbers and what to run" || fail "monitor full: ${j}"
answer 350 20 14 9950 65407 false false 0 0; cp "$S/answer.json" "$S/answer-8.4.json"
j=$(MON); jq -e '.status == "ok" and (.summary | test("nearly full on PHP 8.4"))' <<< "$j" >/dev/null 2>&1 && pass "nearly full: ok, and said in the summary" || fail "monitor tight: ${j}"
rm -f "$S"/answer-8.*.json; j=$(MON); jq -e '.status == "ok" and (.summary | test("no PHP-FPM answered"))' <<< "$j" >/dev/null 2>&1 && pass "no PHP-FPM answers: not this check's alarm (services says so)" || fail "monitor unknown: ${j}"
answer 380 2 2 65407 65407 true false 3 1; cp "$S/answer.json" "$S/answer-8.4.json"; touch "$S/down-php8.4-fpm"
j=$(MON); rm -f "$S/down-php8.4-fpm"; jq -e '.status == "ok"' <<< "$j" >/dev/null 2>&1 && pass "a PHP-FPM that is stopped is not asked" || fail "monitor stopped: ${j}"

echo "--- installed with PHP, by setup and by the update"
awk '/^_php_install\(\)/ { f = 1 } f && /opcache_defaults_write "\$v"/ { a = NR } f && /systemctl restart "php\$\{v\}-fpm"/ { b = NR; exit } END { exit !(a && b && a < b) }' "${LIB}/php.sh" \
    && pass "cipi php install: the file is written before the PHP-FPM of the new PHP starts" || fail "php install order"
grep -q 'install -m 644 cipi-install/lib/cipi-opcache-probe.php /usr/local/share/cipi/opcache-probe.php' "${ROOT}/setup.sh" && grep -q 'opcache_defaults_write "\$PHP_INSTALLED"' "${ROOT}/setup.sh" \
    && grep -q 'install -o root -g root -m 644 "${tmp}/lib/cipi-opcache-probe.php" /usr/local/share/cipi/opcache-probe.php' "${LIB}/self-update.sh" \
    && pass "setup writes the file for the PHP it installed; setup and self-update install the probe — root's, 0644" || fail "setup / self-update"
grep -q 'cipi php opcache \[<ver>\]' "${ROOT}/cipi" && grep -q 'cipi php opcache tune' "${ROOT}/cipi" && grep -q 'sub="list install switch upgrade opcache"' "${LIB}/completion.sh" && pass "help and completion: php opcache, tune" || fail "help / completion"

echo "--- the migration"
MIG() { bash -c "$ENVS . '${LIB}/migrations/5.21.0.sh'" 2>&1; }
rm -f "$S"/etc/8.*/fpm/conf.d/90-cipi-opcache.ini "$S/systemctl.log" "$S"/fpm-test-*.log "$S/nginx.log"
printf 'opcache.interned_strings_buffer = 96\n' > "$S/etc/8.3/fpm/conf.d/99-cipi.ini"
out=$(MIG); rc=$?
[[ $rc -eq 0 ]] && grep -q 'OPcache: 384 MB, 48 MB of strings, 65407 files for 7941 MB of RAM — PHP 8.3 8.4' <<< "$out" && grep -q 'given only to a pool whose user may read the file' <<< "$out" \
    && grep -q 'validate_permission = 1' "$F84" && grep -q 'validate_permission = 1' "$S/etc/8.3/fpm/conf.d/90-cipi-opcache.ini" \
    && [[ "$(grep -c '^restart ' "$S/systemctl.log")" == 2 && -f "$S/fpm-test-8.3.log" && -f "$S/fpm-test-8.4.log" ]] \
    && pass "every PHP gets the file; each PHP-FPM is tested, then restarted once" || fail "migration: rc=${rc} ${out} / $(cat "$S/systemctl.log" 2>/dev/null)"
grep -q 'set with cipi ini, and left as it is: opcache.interned_strings_buffer on PHP 8.3' <<< "$out" && [[ "$(cat "$S/etc/8.3/fpm/conf.d/99-cipi.ini")" == "opcache.interned_strings_buffer = 96" ]] \
    && pass "what cipi ini set is not touched, and is said" || fail "migration kept: ${out}"
grep -q 'no maps on this server' <<< "$out" && grep -q 'Migration 5.21.0 complete' <<< "$out" && [[ ! -f "$S/nginx.log" ]] && pass "no page cache on the server: nginx is not touched" || fail "migration maps none: ${out}"
: > "$S/systemctl.log"; out=$(MIG)
grep -q 'OPcache: nothing to write' <<< "$out" && ! grep -q '^restart' "$S/systemctl.log" && pass "run again: nothing to write, nothing restarted" || fail "migration twice: ${out}"
rm -f "$S"/etc/8.*/fpm/conf.d/90-cipi-opcache.ini; touch "$S/refuse-8.3" "$S/down-php8.4-fpm"; : > "$S/systemctl.log"
out=$(MIG); rm -f "$S/refuse-8.3" "$S/down-php8.4-fpm"
grep -q 'WARNING: php 8.3: PHP-FPM refused its configuration' <<< "$out" && [[ ! -e "$S/etc/8.3/fpm/conf.d/90-cipi-opcache.ini" && -f "$F84" ]] && ! grep -q '^restart' "$S/systemctl.log" \
    && pass "a PHP-FPM that refuses: its file removed, not restarted; one that is stopped: the file written, not started" || fail "migration refused: ${out} / $(cat "$S/systemctl.log")"
# the maps of the page cache, as 5.20.0 wrote them
bash -c "$ENVS source '${LIB}/cache.sh'; _cache_maps_text" | sed -E 's/=\(\?:\[a-z0-9\._~\*,:@!\/\+\|-\]\|%\(\?:[^)]*\)\)\*\(\?:=\{1,2\}\|\(\?:%3d\)\{1,2\}\)\?/=[^\&]*/' > "$S/confd/cipi-cache-maps.conf"
grep -q '=\[^&\]\*(&|\$))+\$" 0;' "$S/confd/cipi-cache-maps.conf" && cp "$S/confd/cipi-cache-maps.conf" "$S/maps.old" || fail "the old maps could not be made for the test"
out=$(MIG)
grep -q 'shares its copy only with plain values' <<< "$out" && ! cmp -s "$S/confd/cipi-cache-maps.conf" "$S/maps.old" && grep -q '%(?:2\[01a-f\]' "$S/confd/cipi-cache-maps.conf" && grep -qx -- '-t' "$S/nginx.log" && grep -qx 'reload nginx' "$S/systemctl.log" \
    && pass "the maps of the page cache written again, nginx tested, then reloaded" || fail "migration maps: ${out}"
out=$(MIG); grep -q 'the maps are current' <<< "$out" && pass "…again: current" || fail "maps twice: ${out}"
cp "$S/maps.old" "$S/confd/cipi-cache-maps.conf"; touch "$S/nginx-refuse"; : > "$S/systemctl.log"; out=$(MIG); rm -f "$S/nginx-refuse"
grep -q 'nginx -t refused the new page cache maps' <<< "$out" && cmp -s "$S/confd/cipi-cache-maps.conf" "$S/maps.old" && ! grep -q 'reload nginx' "$S/systemctl.log" && pass "nginx refuses them: the maps as they were, no reload" || fail "maps refused: ${out}"

echo "--- a campaign link shares its copy with plain values only"
M=$(bash -c "$ENVS source '${LIB}/cache.sh'; _cache_maps_text")
sk=$(awk '/map \$args \$cipi_cache_skip_args/ { f = 1 } f && /~\*/ { print; exit }' <<< "$M" | sed -E 's/^ *"~\*(.*)" 0;$/\1/')
tr=$(awk '/map \$args \$cipi_cache_tracking_only/ { f = 1 } f && /~\*/ { print; exit }' <<< "$M" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
[[ -n "$sk" && "$sk" == "$tr" ]] && ! grep -q '@VALUE@\|@TRACKING@\|\[^&\]' <<< "$M" && pass "the two maps read the same names and the same values (one place: lib/cache.sh)" || fail "maps differ, or a placeholder is left"
re_match() { perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$1" "$2"; }
okm=1
for a in 'fbclid=IwAR0abc_DEF-123' 'gclid=EAIaIQobChMI_x-Y9_BwE' 'utm_source=google&utm_medium=cpc&utm_campaign=spring%20sale' 'utm_campaign=saldi+estate%7Cit' 'utm_term=scarpe%20da%20corsa' \
         'igshid=MzRlODBiNWFlZA==' 'igsh=MWQ1ZGUxMzBkMA%3D%3D' '_gl=1*1abcd*_ga*MTIz.NDU2' 'utm_content=caff%C3%A8' 'FBCLID=X' 'UTM_SOURCE=A%2FB' 'utm_source=newsletter&utm_campaign=2026-11_black.friday' \
         'msclkid=abc123&utm_id=42' 'fbclid=' 'utm_source=a%2Db%5Fc%7Ed%2Ee' 'hsa_acc=1&_hsenc=p2ANqtz-_x' 'utm_source=a@b!c,d:e/f|g'; do
    re_match "$tr" "$a" || { okm=0; fail "a plain link does not share the copy: ${a}"; }
done
(( okm )) && pass "shared: ids, words, spaces (+, %20), | , : @ / as they are or as %XX, accented letters, the = that ends an encoded id, any case"
okm=1
for a in 'utm_source=%3Cscript%3Ealert(1)%3C/script%3E' 'utm_source=<script>' 'utm_campaign=%22onmouseover%3D%22x' "utm_source='x" 'utm_source=a%27b' 'utm_source=x%26y' 'utm_source=a;b' 'utm_source=a%3Bb' \
         'utm_source=(direct)' 'utm_source=a%28b' 'utm_source=a%29b' 'utm_source=a=b' 'utm_source=x+onfocus=location=name' 'utm_source=a%3Db' 'utm_source=a%5Cb' 'utm_source=a\b' 'utm_source=a%00b' \
         'utm_source=a%0Ab' 'utm_source=a%0Db' 'utm_source=a%09b' 'utm_source=a%25b' 'utm_source=%' 'utm_source=a%2' 'utm_source=a%zz' 'utm_source=a{b}' 'utm_source=a%7Bb' 'utm_source=a$b' 'utm_source=a`b' \
         'utm_source=a%60b' 'utm_source=a===' 'utm_source=a=%3D' 'utm_source=a%3E' 'utm_source=a>b' 'utm_source=a"b' 'utm_source=a b' 'utm_source=a#b' 'utm_source=a%23b' 'fbclid=A&x=1' 'x=1' 'fbclid'; do
    re_match "$tr" "$a" && { okm=0; fail "shares the copy: ${a}"; }
done
(( okm )) && pass "not shared — a query string like any other, answered by PHP: < > \" ' & ( ) ; = \\ { } \$ \` # %, a control character, in the clear or as %XX; a mix; a name without ="
# What nginx reads: the pattern in double quotes, with nothing that ends the string or starts a variable.
line=$(grep -m1 'cipi_cache_skip_args' -A4 <<< "$M" | grep '~\*')
[[ "$(grep -o '"' <<< "$line" | wc -l)" == 2 ]] && ! grep -q '\\' <<< "$line" && ! grep -qE '\$[a-z{]' <<< "$line" && pass "in the maps: one quoted string, no backslash, no \$ that nginx would read as a variable" || fail "map line: ${line}"

echo "--- cipi-cache-clear; limits"
awk '/^export LC_ALL=C$/ { l = NR } /^APP=/ { a = NR } END { exit !(l && a && l < a) }' "${LIB}/cipi-cache-clear.sh" && grep -q '^unset LANGUAGE$' "${LIB}/cipi-cache-clear.sh" \
    && pass "cipi-cache-clear: the C alphabet before anything is checked, whatever language the caller has" || fail "LC_ALL"
L=$(sed -n '/^app_limits()/,/^}/p' "${LIB}/app.sh")
LIM() { bash -c "RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=; warn() { echo \"[WARN] \$*\"; }; error() { echo \"[ERROR] \$*\" >&2; }; parse_args() { local a; for a in \"\$@\"; do a=\"\${a#--}\"; printf -v \"ARG_\${a%%=*}\" '%s' \"\${a#*=}\"; done; }; ARG_fpm_max_children=; ARG_octane_workers=; ARG_worker_procs=
    app_exists() { :; }; vault_read() { echo '{\"shop\":{\"php\":\"8.4\"}}'; }; app_get() { [[ \"\$2\" == php ]] && echo 8.4; }; app_set_json() { echo \"SET \$2 \$3\"; }; _create_fpm_pool() { :; }; reload_php_fpm() { :; }
    fpm_children_cap() { echo 50; }; server_ram_mb() { echo 2048; }; FPM_CHILD_MB=64; APP_REQUEST_TIMEOUT=300; app_set() { :; }; app_unset() { :; }; _app_fpm_total_note() { :; }; _app_request_timeout_note() { :; }
    _create_supervisor_worker() { :; }; _supervisor_remove_program() { :; }; reload_supervisor() { :; }; supervisorctl() { :; }; log_action() { :; }; success() { :; }; info() { :; }; cipi_notify() { :; }; _app_disk_limit_set() { :; }
    $L
    app_limits shop $1" 2>&1; }
# 5.32.1 (#634): what a pool may have follows the server's RAM — 50 on a server with 2 GB, which this one says it is.
out=$(LIM '--fpm_max_children=80'); grep -q -- '--fpm-max-children=80 is over what a pool may have on this server: 50 is set' <<< "$out" && grep -q 'SET limits {"fpm_max_children":50}' <<< "$out" && pass "--fpm-max-children over the limit: 50 is set, and said" || fail "clamp: ${out}"
out=$(LIM '--fpm_max_children=20'); ! grep -q 'WARN' <<< "$out" && grep -q 'SET limits {"fpm_max_children":20}' <<< "$out" && pass "…within it: set, nothing to say" || fail "no clamp: ${out}"
out=$(LIM '--octane_workers=64'); grep -q 'is over what an app may have: 16 is set' <<< "$out" && out=$(LIM '--worker_procs=99') && grep -q 'is over what an app may have: 20 is set' <<< "$out" && pass "the same for --octane-workers and --worker-procs" || fail "other clamps: ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed$( (( SKIP > 0 )) && echo ", ${SKIP} skipped" ) ==="
[[ $FAIL -eq 0 ]]
