#!/bin/bash
# 5.25.0: Laravel Go apps — cipi app create --go — the second of the Laravel
# apps that compile to one binary and serve HTTP themselves.
#  - the kind of such an app (binary_kind_of, app_binary_kind, app_kind);
#  - lib/go.sh: the toolchain over a mirror for curl (go.dev's list, an archive
#    checked against its sha256, the update that keeps the Go a running build
#    started with), the .env, the DATABASE_URL and its driver, the crontab,
#    the shell;
#  - the Node family's options, the state file, the launcher and the blue/green
#    switch for a "laravel-go" app, with its queue worker, SSR and Reverb;
#  - lib/deployer/go.php: the recipe as cipi writes it, and its tasks run for
#    real — a Deployer of twenty lines around bash, the go of this machine in
#    place of /opt/cipi/go/bin, a program that answers HTTP the way Laravel Go
#    does and a stand-in for go.laravel.com's database packages, so that
#    go:driver asks the real go command what the binary is built from;
#  - cipi app edit, show, list, deploy-config, logs, run, artisan, worker and
#    Reverb on a Laravel Go app; Inertia SSR held by one app of the two kinds;
#  - cipi sync, cipi preview and cipi.yml; the command, its help, completion
#    and the panel's sudoers.
# sudo is a stub; jq, tar, php and go are this machine's. Nothing under /home,
# /etc or /opt is touched. Run from repo root: bash tests/verify-5.25.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.25.0 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.25.0 "$v" | sort -V | head -1)" == 5.25.0 ]] && pass "version.md >= 5.25.0" || fail "version.md"
grep -q '^## \[5.25.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.25.0" || fail "CHANGELOG"
for f in common.sh app.sh node.sh go.sh rust.sh sync.sh preview.sh yml.sh worker.sh completion.sh cipi-api-sudoers.sh cipi-node-run.sh cipi-node-switch.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi / setup.sh parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "${LIB}/$1"; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT

# ── stubs ────────────────────────────────────────────────────
B="${TMP}/bin"; mkdir -p "$B"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
printf '#!/bin/bash\n[[ "$1" == -u ]] && shift 2\n[[ "${1:-}" == - ]] && cat > "$FAKE/crontab.$$" && mv "$FAKE/crontab.$$" "$FAKE/crontab"\nexit 0\n' > "${B}/crontab"
printf '#!/bin/bash\nshift\nfor p in "$@"; do echo "$p RUNNING pid 1, uptime 0:00:10"; done\nexit 0\n' > "${B}/supervisorctl"
printf '#!/bin/bash\nexit 0\n' > "${B}/systemctl"
chmod +x "${B}/"*

F="${TMP}/fake"; mkdir -p "$F" "${TMP}/cfg" "${TMP}/log" "${TMP}/nstate"
export FAKE="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\n')
L() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }

# The libraries of a Laravel Go app (and of a Laravel Rust one, for what the
# two must not share), over apps.json as a plain file.
GS=$(printf '%s\nsource "$CIPI_LIB/db.sh"\nsource "$CIPI_LIB/node.sh"\nsource "$CIPI_LIB/go.sh"\nsource "$CIPI_LIB/rust.sh"\ndb_engine_port() { case "$1" in mariadb) echo 3306 ;; pgsql) echo 5432 ;; esac; }\ndb_mysql_flavor() { cat "$FAKE/flavor" 2>/dev/null || echo mariadb; }\nvault_read() { cat "$FAKE/apps.json" 2>/dev/null || echo "{}"; }\n' "$RUNC")
GSL() { PATH="${GB:-$B}:${B}:${PATH}" CIPI_GO_ROOT="${GOR:-${TMP}/go}" NODE_STATE_DIR="${TMP}/nstate" bash -c "${GS}"$'\n'"$1" L "${@:2}" 2>&1; }

# ══ the kind ═════════════════════════════════════════════════
echo "--- the Laravel apps that compile to one binary"
[[ "$(L 'for f in laravel-rust laravel-go next "" nuxt; do printf "%s=%s " "$f" "$(binary_kind_of "$f")"; done')" == "laravel-rust=rust laravel-go=go next= = nuxt= " ]] \
    && pass "binary_kind_of: rust for laravel-rust, go for laravel-go, nothing for a Node framework" || fail "binary_kind_of: $(L 'binary_kind_of laravel-go')"
[[ "$(L 'binary_label rust; binary_label go; binary_label node')" == $'Laravel Rust\nLaravel Go' ]] && pass "binary_label: Laravel Rust, Laravel Go" || fail "binary_label"
echo '{"gopher":{"custom":true,"runtime":"node","node_framework":"laravel-go"},"rusty":{"custom":true,"runtime":"node","node_framework":"laravel-rust"},"front":{"custom":true,"runtime":"node","node_framework":"next"},"shop":{}}' > "$F/apps.json"
[[ "$(GSL 'for a in gopher rusty front shop; do printf "%s=%s/%s " "$a" "$(app_kind "$a")" "$(app_binary_kind "$a")"; done')" == "gopher=laravel-go/go rusty=laravel-rust/rust front=node/ shop=laravel/ " ]] \
    && pass "app_kind says laravel-go; app_binary_kind says go — and nothing for a Node or a Laravel app" || fail "kinds: $(GSL 'app_kind gopher; app_binary_kind gopher')"

# ══ lib/go.sh ════════════════════════════════════════════════
echo "--- Laravel Go: lib/go.sh"
GSL '_go_version_ge 1.27.0 1.27 && _go_version_ge 1.27.4 1.27 && _go_version_ge 1.28.1 1.27 && _go_version_ge 2.0.0 1.27 && ! _go_version_ge 1.26.11 1.27 && ! _go_version_ge 1.27rc1 1.27 && ! _go_version_ge "" 1.27' >/dev/null \
    && pass "version check: 1.27.0, 1.27.4, 1.28.1 and 2.0.0 are enough for 1.27; 1.26.11 and a release candidate are not" || fail "_go_version_ge"
rm -f "$F/flavor"
[[ "$(GSL 'go_database_url mariadb shop shop P4ss')" == "mariadb://shop:P4ss@127.0.0.1:3306/shop" && "$(GSL 'go_database_url pgsql shop shop P4ss')" == "postgres://shop:P4ss@127.0.0.1:5432/shop" ]] \
    && pass "DATABASE_URL: mariadb:// and postgres://, from the engine Cipi made the database on" || fail "database url: $(GSL 'go_database_url mariadb shop shop P4ss')"
echo mysql > "$F/flavor"
[[ "$(GSL 'go_database_url mariadb shop shop P4ss')" == "mysql://shop:P4ss@127.0.0.1:3306/shop" ]] && pass "…mysql:// where cipi db switch mysql ran (Laravel Go tells the two apart by the scheme)" || fail "mysql flavor"
rm -f "$F/flavor"
! GSL 'go_database_url oracle a b c' >/dev/null && pass "…an engine Cipi does not have: no URL" || fail "unknown engine"
[[ "$(GSL 'go_database_driver mariadb://a; go_database_driver mysql://a; go_database_driver postgres://a; go_database_driver postgresql://a; go_database_driver sqlite:storage/app/db.sqlite' | paste -sd' ' -)" == "mysql mysql postgres postgres sqlite" ]] \
    && ! GSL 'go_database_driver mongodb://a' >/dev/null && pass "the driver a URL needs: the package go.laravel.com/db/<mysql|postgres|sqlite>" || fail "go_database_driver"
e=$(GSL 'go_env blog blog.test staging base64:S0meKey= mariadb://blog:P@127.0.0.1:3306/blog')
grep -qx 'APP_KEY=base64:S0meKey=' <<< "$e" && grep -qx 'APP_ENV=production' <<< "$e" && grep -qx 'APP_DEBUG=false' <<< "$e" && grep -qx 'APP_URL=https://blog.test' <<< "$e" && grep -qx 'CIPI_ENV=staging' <<< "$e" \
    && grep -qx 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog' <<< "$e" && grep -qx 'SESSION_DRIVER=database' <<< "$e" && grep -qx 'CACHE_STORE=database' <<< "$e" && grep -qx 'QUEUE_CONNECTION=database' <<< "$e" \
    && grep -qx 'LOG_CHANNEL=stderr' <<< "$e" && grep -qx 'INERTIA_SSR=false' <<< "$e" \
    && pass ".env: key, production, debug off, APP_URL, DATABASE_URL, sessions, cache and queue in the database, logs to stderr" || fail "go env: ${e}"
grep -q 'mysql.Driver (go.laravel.com/db/mysql)' <<< "$e" && ! grep -q '^SERVER_HOST=\|^SERVER_PORT=\|^DB_CONNECTION=' <<< "$e" \
    && pass "…names the driver Options.Drivers has to list; no SERVER_HOST/SERVER_PORT (the slot's)" || fail "go env extras: ${e}"
# Every line Laravel Go would read is KEY=value or a comment: an invalid one stops the app at startup.
! grep -vE '^(#.*|[A-Z_]+=.*|)$' <<< "$e" | grep -q . && pass "…every line a comment or KEY=value" || fail "go env shape: $(grep -vE '^(#.*|[A-Z_]+=.*|)$' <<< "$e")"
e=$(GSL 'go_env blog blog.test production base64:K')
grep -qx 'SESSION_DRIVER=cookie' <<< "$e" && grep -qx 'CACHE_STORE=memory' <<< "$e" && grep -qx 'QUEUE_CONNECTION=sync' <<< "$e" && grep -qx '# DATABASE_URL=' <<< "$e" && ! grep -q '^DATABASE_URL=' <<< "$e" \
    && pass "--no-db: cookie sessions, memory cache, sync queue — nothing that needs a table" || fail "go env no db: ${e}"
e=$(GSL 'go_env blog blog.test production base64:K "" true 13807')
grep -qx 'INERTIA_SSR=true' <<< "$e" && grep -qx 'INERTIA_SSR_URL=http://127.0.0.1:13807' <<< "$e" && ! grep -vE '^(#.*|[A-Z_]+=.*|)$' <<< "$e" | grep -q . \
    && pass "--ssr: INERTIA_SSR=true in the first .env, and INERTIA_SSR_URL — where the app's own SSR server is" || fail "ssr env: ${e}"
! grep -q 'INERTIA_SSR_URL' <<< "$(GSL 'go_env blog blog.test production base64:K "" false 13807')" && ! grep -q 'INERTIA_SSR_URL' <<< "$(GSL 'go_env blog blog.test production base64:K "" true')" \
    && pass "…no address without SSR, or without a port" || fail "ssr url without ssr"
[[ "$(GSL 'go_bool on; go_bool OFF; go_bool yes; go_bool 0' | paste -sd' ' -)" == "true false true false" ]] && ! GSL 'go_bool maybe' >/dev/null && pass "on|off values" || fail "go_bool"
echo '{"blog":{"go_scheduler":true,"node_framework":"laravel-go"}}' > "$F/apps.json"
GSL 'go_crontab_write blog 8.4' >/dev/null
grep -q '^\* \* \* \* \* cd /home/blog/current && ./bin/app schedule:run >> /dev/null 2>&1; s=\$?; echo .* > /home/blog/logs/.schedule-last$' "$F/crontab" && grep -q 'test -f /home/blog/.deploy-trigger .* /usr/local/bin/cipi-app-deploy blog 8.4 webhook' "$F/crontab" \
    && pass "crontab: schedule:run of the release being served, started from it, and the deploy trigger" || fail "go crontab: $(cat "$F/crontab")"
echo '{"blog":{"go_scheduler":false,"node_framework":"laravel-go"}}' > "$F/apps.json"
GSL 'go_crontab_write blog 8.4' >/dev/null
! grep -q 'schedule:run' "$F/crontab" && grep -q 'cipi-app-deploy' "$F/crontab" && pass "…scheduler off: the deploy trigger alone" || fail "go crontab off"
# A Laravel Rust app's rust_scheduler is not a Laravel Go app's.
echo '{"blog":{"rust_scheduler":true,"node_framework":"laravel-go"}}' > "$F/apps.json"
GSL 'go_crontab_write blog 8.4' >/dev/null; ! grep -q 'schedule:run' "$F/crontab" && pass "…it reads go_scheduler, not a Laravel Rust app's setting" || fail "go crontab key"
b=$(GSL 'go_bashrc blog 24 8.4')
grep -qF "export PATH=\"${TMP}/go/bin:/opt/cipi/node/24/bin:/usr/local/bin:\$PATH\"" <<< "$b" && grep -qF 'laravel() { ( cd "/home/blog/current" && ./bin/app "$@" ); }' <<< "$b" \
    && grep -qF 'export GOMODCACHE="/home/blog/.cache/cipi-go/mod" GOCACHE="/home/blog/.cache/cipi-go/build"' <<< "$b" && grep -q "alias deploy='/usr/bin/php8.4 /usr/local/bin/dep deploy" <<< "$b" \
    && pass ".bashrc: go and the app's Node on PATH, the caches a deploy builds with, laravel <command> from the live release" || fail "go bashrc: ${b}"
printf '%s\n' "$b" > "${TMP}/bashrc"; bash -n "${TMP}/bashrc" && pass "…and it is a shell file that parses" || fail "bashrc parse"

# ══ the toolchain ════════════════════════════════════════════
echo "--- the toolchain (go.dev over a mirror)"
GARCH=$(GSL '_go_arch')
if [[ "$GARCH" == amd64 || "$GARCH" == arm64 ]]; then
GM="$F/gomirror"; mkdir -p "$GM" "$F/gobin"
mk_sdk() {   # <1.27.4> — the archive go.dev serves: go/bin/go, which here says its version and nothing else
    local v="$1" d; d=$(mktemp -d "${TMP}/sdk.XXXXXX")
    mkdir -p "$d/go/bin"
    printf '#!/bin/bash\n[[ "${1:-}" == version ]] && echo "go version go%s linux/%s"\nexit 0\n' "$v" "$GARCH" > "$d/go/bin/go"; chmod +x "$d/go/bin/go"
    printf 'go%s\n' "$v" > "$d/go/VERSION"
    tar -czf "${GM}/go${v}.linux-${GARCH}.tar.gz" -C "$d" go
}
mk_list() {   # <version…> — go.dev/dl/?mode=json, in the order given
    local v f out="[]"
    for v in "$@"; do
        f="go${v}.linux-${GARCH}.tar.gz"
        out=$(jq -c --arg v "go${v}" --arg f "$f" --arg a "$GARCH" --arg s "$(sha256sum "${GM}/${f}" | awk '{print $1}')" \
            '. + [{version: $v, stable: true, files: [
                {filename: ($v + ".src.tar.gz"), os: "", arch: "", version: $v, sha256: "00", size: 1, kind: "source"},
                {filename: ($v + ".darwin-arm64.tar.gz"), os: "darwin", arch: "arm64", version: $v, sha256: "11", size: 1, kind: "archive"},
                {filename: ($v + ".linux-" + $a + ".msi"), os: "linux", arch: $a, version: $v, sha256: "22", size: 1, kind: "installer"},
                {filename: $f, os: "linux", arch: $a, version: $v, sha256: $s, size: 1, kind: "archive"}]}]' <<< "$out")
    done
    printf '%s\n' "$out" > "${GM}/list.json"
}
# curl: https://go.dev/dl/… from the mirror, nothing else.
cat > "$F/gobin/curl" <<'STUB'
#!/bin/bash
out=""; url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        --max-time|--proto|--proto-redir) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "$url" >> "$FAKE/curl.log"
case "$url" in
    "https://go.dev/dl/?mode=json") src="$FAKE/gomirror/list.json" ;;
    https://go.dev/dl/*)            src="$FAKE/gomirror/${url#https://go.dev/dl/}" ;;
    *) exit 22 ;;
esac
[[ -f "$src" ]] || exit 22
if [[ -n "$out" ]]; then cp "$src" "$out"; else cat "$src"; fi
STUB
chmod +x "$F/gobin/curl"
GB="$F/gobin"

for sv in 1.26.11 1.27.4 1.27.5 1.27.9 1.27.10 1.28.0; do mk_sdk "$sv"; done
mk_list 1.27.4 1.26.11
SUM=$(sha256sum "${GM}/go1.27.4.linux-${GARCH}.tar.gz" | awk '{print $1}')
[[ "$(GSL '_go_latest')" == "go1.27.4 go1.27.4.linux-${GARCH}.tar.gz ${SUM}" ]] \
    && pass "the latest stable from go.dev's list: its version, the linux archive of this CPU (not the source, the installer or another system's) and its sha256" || fail "_go_latest: $(GSL '_go_latest')"
mk_list 1.26.11 1.27.9 1.27.10
[[ "$(GSL '_go_latest' | cut -d' ' -f1)" == "go1.27.10" ]] && pass "…the highest version, whatever the order of the list — and 1.27.10 is after 1.27.9" || fail "latest by version: $(GSL '_go_latest')"
jq -c '. + [{version: "go1.29rc1", stable: false, files: [{filename: "go1.29rc1.linux-'"$GARCH"'.tar.gz", os: "linux", arch: "'"$GARCH"'", sha256: "33", kind: "archive"}]}]' "${GM}/list.json" > "${GM}/list.n" && mv "${GM}/list.n" "${GM}/list.json"
[[ "$(GSL '_go_latest' | cut -d' ' -f1)" == "go1.27.10" ]] && pass "…a release candidate is not a stable release" || fail "unstable taken: $(GSL '_go_latest')"
echo 'not json' > "${GM}/list.json"; ! GSL '_go_latest' >/dev/null && pass "…a list that cannot be read: nothing" || fail "broken list"
echo '[{"version":"go1.27.4","stable":true,"files":[{"filename":"../../etc/passwd","os":"linux","arch":"'"$GARCH"'","sha256":"'"$SUM"'","kind":"archive"}]}]' > "${GM}/list.json"
! GSL '_go_latest' >/dev/null && pass "…an archive that is not named after its version: nothing" || fail "odd file name taken: $(GSL '_go_latest')"

mk_list 1.27.4 1.26.11; : > "$F/curl.log"
o=$(GSL 'go_install'); rc=$?
[[ $rc -eq 0 && "$(GSL 'go_version')" == "1.27.4" && -L "${TMP}/go/bin" && -x "${TMP}/go/bin/go" && "$(readlink "${TMP}/go/bin")" == "${TMP}/go/go1.27.4/bin" ]] \
    && pass "cipi go install: the latest stable from go.dev, into /opt/cipi/go/<version>; bin/ → that one" || fail "go install: rc=${rc} ${o}"
[[ "$(paste -sd' ' "$F/curl.log")" == "https://go.dev/dl/?mode=json https://go.dev/dl/go1.27.4.linux-${GARCH}.tar.gz" ]] && pass "…two requests: the list, then the archive it names" || fail "curl calls: $(paste -sd' ' "$F/curl.log")"
[[ ! -e "${TMP}/go/go1.27.4.partial" && -z "$(find "${TMP}/go" -perm /022 ! -type l 2>/dev/null | head -n 1)" ]] && pass "…nothing left half-unpacked, nothing in it writable by an app" || fail "go tree: $(find "${TMP}/go" -perm /022 ! -type l | head -3)"
[[ "$(GSL 'go_install')" == *"Go 1.27.4 is already installed"* ]] && pass "run again: already installed" || fail "go install twice"
rm -rf "${TMP}/go"
jq -c '.[0].files |= map(if .kind == "archive" and .os == "linux" then .sha256 = ("0" * 64) else . end)' "${GM}/list.json" > "${GM}/list.n" && mv "${GM}/list.n" "${GM}/list.json"
o=$(GSL 'go_install'); rc=$?
[[ $rc -ne 0 && "$o" == *"Checksum mismatch"* && ! -e "${TMP}/go/bin" && -z "$(ls -A "${TMP}/go" 2>/dev/null)" ]] && pass "an archive that does not match its sha256 is not unpacked" || fail "go checksum: rc=${rc} ${o} $(ls -A "${TMP}/go" 2>/dev/null)"
rm -f "${GM}/list.json"; o=$(GSL 'go_install'); rc=$?
[[ $rc -ne 0 && "$o" == *"Could not read the list of Go releases"* ]] && pass "go.dev not answering: said, nothing installed" || fail "no list: rc=${rc} ${o}"
mk_list 1.26.11; o=$(GSL 'go_install')
[[ "$o" == *"needs Go 1.27 or later — this is 1.26.11"* ]] && pass "an older stable than Laravel Go asks for: installed, and said" || fail "old go: ${o}"
mk_list 1.27.4 1.26.11; o=$(GSL '_go_update_cmd')
[[ "$o" == *"1.26.11 → 1.27.4"*"rebuilt by its next deploy"* && "$(GSL 'go_version')" == "1.27.4" && -d "${TMP}/go/go1.26.11" ]] \
    && pass "cipi go update: the latest stable; the Go that was in use stays on disk (a build that is running finishes with it)" || fail "go update: ${o}"
mk_list 1.27.5 1.26.11; o=$(GSL '_go_update_cmd')
[[ "$o" == *"1.27.4 → 1.27.5"* && "$(readlink "${TMP}/go/bin")" == "${TMP}/go/go1.27.5/bin" && -d "${TMP}/go/go1.27.4" && ! -e "${TMP}/go/go1.26.11" ]] \
    && pass "…the next update: the one before the last is removed, the last one kept" || fail "go update 2: ${o} $(ls "${TMP}/go")"
[[ "$(GSL '_go_update_cmd')" == *"Go 1.27.5 is the latest stable"* ]] && pass "…nothing newer: said, nothing downloaded again" || fail "go update noop"
echo '{"blog":{"node_framework":"laravel-go","go_queue":true,"go_ssr":true,"go_ssr_port":13801,"reverb":"true","reverb_port":"9004"},"api":{"node_framework":"laravel-go","go_main":"./cmd/api","go_ssr_port":13802},"rusty":{"node_framework":"laravel-rust","rust_queue":true},"web":{"node_framework":"next"}}' > "$F/apps.json"
o=$(GSL '_go_remove_cmd'); rc=$?
[[ $rc -ne 0 && "$o" == *"blog,api"* && "$o" != *"web"* && "$o" != *"rusty"* && -d "${TMP}/go" ]] && pass "cipi go remove: refused while an app builds with it (a Laravel Rust app does not)" || fail "go remove with apps: ${o}"
o=$(GSL '_go_status_cmd'); [[ "$o" == *"1.27.5"*"App"*"blog"*"not deployed yet"*"App"*"api"*"not deployed yet"* && "$o" != *rusty* ]] && pass "cipi go status: the version, and each app (one with no release yet says so)" || fail "go status: ${o}"
j=$(GSL '_go_status_cmd --json')
jq -e --arg root "${TMP}/go" '.installed == true and .version == "1.27.5" and .channel == "stable" and .root == $root and .min_version == "1.27" and .meets_minimum == true
       and (.apps | length) == 2 and (.apps | map(select(.app == "blog"))[0] == {"app":"blog","queue":true,"scheduler":false,"ssr":true,"ssr_port":13801,"reverb":true,"main":".","built_with":null})
       and (.apps | map(select(.app == "api"))[0] == {"app":"api","queue":false,"scheduler":false,"ssr":false,"ssr_port":null,"reverb":false,"main":"./cmd/api","built_with":null})' <<< "$j" >/dev/null \
    && pass "cipi go status --json: the server's Go, each Laravel Go app with its options — its SSR port while SSR is on, its main package, the Go it runs on" || fail "go status json: ${j}"
# cipi go clean: the app's caches, as the app.
CH="${TMP}/gh"; mkdir -p "$CH/blog/.cache/cipi-go/mod/cache/download" "$CH/blog/.cache/cipi-go/build" "$CH/blog/shared"
echo x > "$CH/blog/.cache/cipi-go/mod/cache/download/x.zip"; chmod -R a-w "$CH/blog/.cache/cipi-go/mod"; echo keep > "$CH/blog/shared/.env"
gclean() { GSL 'app_exists() { [[ -n "$(vault_read | jq -r --arg a "$1" ".[\$a] // empty")" ]]; }; eval "$(declare -f _go_clean_cmd | sed "s|/home/|'"${CH}"'/|g")"; _go_clean_cmd "$@"' "$@"; }
o=$(gclean blog); rc=$?
[[ $rc -eq 0 && "$o" == *"Build cache of 'blog' removed"* && ! -e "$CH/blog/.cache/cipi-go" && -f "$CH/blog/shared/.env" ]] && pass "cipi go clean <app>: the module cache (read-only as go writes it) and the build cache go; nothing else of the app does" || fail "go clean: rc=${rc} ${o}"
o=$(gclean rusty); [[ "$o" == *"'rusty' is not a Laravel Go app"* ]] && pass "…refused for an app that is not Laravel Go" || fail "go clean rust: ${o}"
o=$(gclean nobody); [[ "$o" == *"App 'nobody' not found"* ]] && pass "…and for an app that is not there" || fail "go clean missing: ${o}"
echo '{"web":{"node_framework":"next"},"rusty":{"node_framework":"laravel-rust"}}' > "$F/apps.json"
mkdir -p "${TMP}/notours/bin"; echo keep > "${TMP}/notours/bin/go"
o=$(GOR="${TMP}/notours" GSL '_go_remove_cmd'); rc=$?
[[ $rc -ne 0 && "$o" == *"is not a Go that Cipi installed"* && -f "${TMP}/notours/bin/go" ]] && pass "cipi go remove: a directory whose bin is not Cipi's link is not removed" || fail "go remove guard: rc=${rc} ${o}"
GSL '_go_remove_cmd' >/dev/null; [[ ! -e "${TMP}/go" ]] && pass "cipi go remove: removed when no app builds with it" || fail "go remove"
[[ "$(GSL '_go_status_cmd')" == *"Go is not installed"*"cipi app create --go"* ]] && jq -e '.installed == false and .version == null and .meets_minimum == false' <<< "$(GSL '_go_status_cmd --json')" >/dev/null \
    && pass "…and status says it is not there, and what brings it" || fail "status without go"
GB=""
else
    pass "(CPU $(uname -m): no Go archive for it — the toolchain not installed here)"
fi
grep -q "curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2" "${LIB}/go.sh" && pass "the archive is asked for over https only, the redirect to its download host included" || fail "curl flags"

# ══ the Node family ══════════════════════════════════════════
echo "--- the Node family's options"
[[ "$(GSL '_node_preset laravel-go')" == "ssr|npm run build|bin/app|" ]] && pass "preset: a server, npm run build for the frontend, bin/app" || fail "preset"
GSL '_node_start_ok bin/app laravel-go && ! _node_start_ok "bin/app --x" laravel-go && ! _node_start_ok "sh -c x" laravel-go && ! _node_start_ok bin/app "" && ! _node_start_ok bin/app next && _node_start_ok bin/app laravel-rust' >/dev/null \
    && pass "start: bin/app and nothing else for Laravel Go; a Node app still needs a Node runner" || fail "_node_start_ok"
o=$(GSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-go; _node_resolve_create_opts && echo "$NODE_OPT_MODE|$NODE_OPT_START|$NODE_OPT_HEALTH|$NODE_OPT_BUILD|$NODE_OPT_VERSION|$NODE_OPT_FRAMEWORK"')
[[ "$o" == "ssr|bin/app|/up|npm run build|24|laravel-go" ]] && pass "create options: a server on /up, bin/app, npm run build, the server's Node" || fail "create opts: ${o}"
o=$(GSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-go; ARG_start="node x"; _node_resolve_create_opts'); rc=$?
[[ $rc -ne 0 && "$o" == *"--start and --output are not for Laravel Go apps"* ]] && pass "…--start refused" || fail "create --start: ${o}"
o=$(GSL 'node_default_major() { echo 24; }; ARG_node=spa; ARG_framework=laravel-go; _node_resolve_create_opts'); rc=$?
[[ $rc -ne 0 && "$o" == *"A Laravel Go app is a server: --node=spa does not apply"* ]] && pass "…--node=spa refused: it is a server" || fail "create --node=spa: ${o}"
[[ "$(GSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-go; ARG_health_path=/healthz; ARG_build="npm run build:ssr"; _node_resolve_create_opts && echo "$NODE_OPT_HEALTH|$NODE_OPT_BUILD"')" == "/healthz|npm run build:ssr" ]] \
    && pass "…--health-path and --build are the operator's" || fail "create health/build"
o=$(GSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-rust; ARG_start="node x"; _node_resolve_create_opts'); [[ "$o" == *"--start and --output are not for Laravel Rust apps"* ]] && pass "a Laravel Rust app is refused under its own name, as before" || fail "rust label: ${o}"
echo '{"blog":{"domain":"blog.test","node_mode":"ssr","node_version":"24","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101],"node_framework":"laravel-go","go_queue":true,"go_ssr":true,"go_ssr_port":13805,"reverb":"true","reverb_port":"9004","rust_queue":false},"rusty":{"domain":"rusty.test","node_mode":"ssr","node_version":"24","node_start":"bin/app","node_health":"/up","node_ports":[3102,3103],"node_framework":"laravel-rust","rust_queue":true,"go_queue":false},"web":{"domain":"web.test","node_mode":"ssr","node_version":"24","node_start":"node build","node_health":"/","node_ports":[3104,3105],"node_framework":"sveltekit","go_queue":true}}' > "$F/apps.json"
GSL '_node_state_write blog; _node_state_write rusty; _node_state_write web' >/dev/null
jq -e '.framework == "laravel-go" and .queue == true and .ssr == true and .ssr_port == "13805" and .reverb == true and .reverb_port == "9004" and .start == "bin/app" and .health == "/up" and .ports == [3100,3101] and .domain == "blog.test"' "${TMP}/nstate/blog.json" >/dev/null \
    && pass "state file: framework, queue, ssr and its port, Reverb and its port for the Laravel Go app" || fail "state: $(cat "${TMP}/nstate/blog.json")"
jq -e 'has("ssr_port") | not' "${TMP}/nstate/rusty.json" >/dev/null && pass "…a Laravel Rust app's has no SSR port: its server stays on Inertia's" || fail "rust ssr_port: $(cat "${TMP}/nstate/rusty.json")"
jq -e '.framework == "laravel-rust" and .queue == true and .ssr == false' "${TMP}/nstate/rusty.json" >/dev/null && jq -e '(has("framework") | not) and (has("queue") | not)' "${TMP}/nstate/web.json" >/dev/null \
    && pass "…a Laravel Rust app's from its own settings, a Node app's as it was (a go_queue on it means nothing)" || fail "state others: $(cat "${TMP}/nstate/rusty.json" "${TMP}/nstate/web.json")"
o=$(GSL '_node_desired_from_yml blog "{\"start\":\"node x\"}"'); rc=$?
[[ $rc -ne 0 && "$o" == *"node.start is not for a Laravel Go app"* ]] && pass "cipi.yml node.start on a Laravel Go app: refused" || fail "yml start: ${o}"
o=$(GSL '_node_desired_from_yml blog "{\"version\":22,\"health_path\":\"/healthz\"}"')
jq -e '.node_start == "bin/app" and .node_version == "22" and .node_health == "/healthz" and .node_framework == "laravel-go" and .node_mode == "ssr"' <<< "$o" >/dev/null \
    && pass "…version, build and health_path are taken; it stays what it is" || fail "yml desired: ${o}"
o=$(GSL '_node_desired_from_yml web "{\"framework\":\"laravel-go\"}"'); rc=$?
[[ $rc -ne 0 && "$o" == *"cipi app create --go"* ]] && pass "a Node app does not become a Laravel Go one from cipi.yml" || fail "yml framework: ${o}"
y=$(sed -n '/# ── Node settings (Node apps only)/,/# ── deploy branch/p' "${LIB}/yml.sh")
grep -q 'if \[\[ -n "$(app_binary_kind "$app")" \]\]; then' <<< "$y" && pass "cipi yml export writes version, build and health_path only, for the two kinds: the file applies again" || fail "yml export"

echo "--- the launcher (cipi-node-run)"
NR="${TMP}/nr"; mkdir -p "$NR/bin" "$NR/h/blog/releases/1/bin"
sed "s#\"/home/\${APP}/releases/\"#\"${NR}/h/\${APP}/releases/\"#" "${LIB}/cipi-node-run.sh" > "$NR/run"
printf '#!/bin/bash\n[[ "$1" == -un ]] && { echo blog; exit 0; }\nexec /usr/bin/id "$@"\n' > "$NR/bin/id"; chmod +x "$NR/bin/id"
printf '#!/bin/bash\necho "args=$*"\necho "host=${SERVER_HOST:-} port=${SERVER_PORT:-} name=${APP_NAME:-unset} base=${APP_BASE_PATH:-unset} nodehost=${HOST:-unset}"\n' > "$NR/h/blog/releases/1/bin/app"; chmod +x "$NR/h/blog/releases/1/bin/app"
printf 'APP_NAME="${X} app"\nSERVER_PORT=9999\nSERVER_HOST=0.0.0.0\n' > "$NR/h/blog/releases/1/.env"
nrun() { (cd "$NR/h/blog/releases/1" && env -u HOST -u SERVER_HOST -u SERVER_PORT -u APP_NAME PATH="$NR/bin:${PATH}" "$@" bash "$NR/run" blog 2>&1); }
o=$(nrun PORT=3111 CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-go APP_BASE_PATH=/elsewhere)
[[ "$o" == *"args="$'\n'*"host=127.0.0.1 port=3111 name=unset base=unset nodehost=unset"* ]] \
    && pass "Laravel Go: the slot as SERVER_HOST/SERVER_PORT (over what .env says), .env left to the binary, APP_BASE_PATH not inherited" || fail "run go: ${o}"
o=$(nrun CIPI_NODE_START="bin/app queue:work" CIPI_NODE_FRAMEWORK=laravel-go CIPI_NODE_ROLE=worker)
[[ "$o" == *"args=queue:work"*"host=127.0.0.1 port= "* ]] && pass "the queue worker: the same binary with queue:work, no port" || fail "run worker: ${o}"
o=$(nrun CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-go); rc=$?
[[ $rc -ne 0 && "$o" == *"PORT and CIPI_NODE_START are required"* ]] && pass "…a server without a port is still refused" || fail "run no port: ${o}"
o=$(nrun PORT=3111 CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-rust)
[[ "$o" == *"host=127.0.0.1 port=3111 name=unset"* ]] && pass "a Laravel Rust app is started as before" || fail "run rust: ${o}"
o=$(nrun PORT=3111 CIPI_NODE_START="bin/app")
[[ "$o" == *'port=9999 name=${X} app'*"nodehost=127.0.0.1"* ]] && pass "a Node app is started as before: .env loaded as data, HOST and PORT the slot's" || fail "run node: ${o}"

echo "--- blue/green with a queue worker (cipi-node-switch)"
if [[ "$(id -u)" -eq 0 ]]; then
    R="${TMP}/sw"; SB="$R/bin"; mkdir -p "$SB" "$R/state" "$R/sup" "$R/ngx" "$R/lock" "$R/log" "$R/node/24/bin" "$R/home/blog/releases/1" "$R/home/blog/releases/2" "$R/home/rusty/releases/1" "$R/home/blog/logs" "$R/home/rusty/logs"
    : > "$R/node/24/bin/node"; chmod +x "$R/node/24/bin/node"
    sed -e "s#/var/lib/cipi/node/#${R}/state/#g" -e "s#/home/#${R}/home/#g" -e "s#/var/log/cipi-apps#${R}/log#g" -e "s#/etc/supervisor/conf.d/#${R}/sup/#g" \
        -e "s#/etc/nginx/conf.d/#${R}/ngx/#g" -e "s#/run/lock/#${R}/lock/#g" -e "s#/opt/cipi/node/#${R}/node/#g" "${LIB}/cipi-node-switch.sh" > "$R/switch"
    cat > "$SB/supervisorctl" <<STUB
#!/bin/bash
echo "supervisorctl \$*" >> "$R/calls"
case "\$1" in
    status) shift; for p in "\$@"; do echo "\$p RUNNING pid 1, uptime 0:00:10"; done ;;
    update) n=\$(ls "$R"/snap.* 2>/dev/null | wc -l); cp "$R/sup/"*-node.conf "$R/snap.\$n" 2>/dev/null ;;
esac
exit 0
STUB
    printf '#!/bin/bash\necho "nginx $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/nginx"
    printf '#!/bin/bash\necho "systemctl $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/systemctl"
    printf '#!/bin/bash\necho "curl $*" >> "%s/calls"\ncat "%s/http" 2>/dev/null || echo 200\n' "$R" "$R" > "$SB/curl"
    printf '#!/bin/bash\nexit 0\n' > "$SB/ss"; cp "$SB/ss" "$SB/flock"; cp "$SB/ss" "$SB/sleep"
    chmod +x "$SB/"*
    sw() { env -u SUDO_USER PATH="${SB}:${B}:${PATH}" bash "$R/switch" "$@" 2>&1; }
    state() { printf '{"app":"%s","mode":"ssr","version":"24","start":"%s","health":"/up","health_timeout":1,"drain":0,"ports":[3100,3101],"domain":"x.test","active":-1,"releases":["",""]%s}\n' "$1" "$2" "$3" > "$R/state/$1.json"; }
    conf() { cat "$R/sup/blog-node.conf"; }
    state blog bin/app ',"framework":"laravel-go","queue":true'
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    [[ $rc -eq 0 && "$(jq -r .active "$R/state/blog.json")" == 0 ]] && grep -q 'CIPI_NODE_START="bin/app",CIPI_NODE_FRAMEWORK="laravel-go"$' <<< "$(conf)" \
        && pass "first deploy: the release starts on blue, as a Laravel Go process" || fail "switch 1: rc=${rc} ${o} $(conf)"
    grep -q "curl .*-H Host: x.test .*http://127.0.0.1:3100/up" "$R/calls" && [[ "$o" == *"healthy on blue (HTTP 200 on /up)"*"nginx now proxies to blue"* ]] \
        && pass "…asked on /up, for the app's own host (Laravel Go answers for the host of APP_URL only), before nginx moves" || fail "health call: $(grep curl "$R/calls") ${o}"
    q=$(sed -n '/^\[program:blog-queue\]/,/^$/p' <<< "$(conf)")
    grep -qx "directory=${R}/home/blog/releases/1" <<< "$q" && grep -q 'CIPI_NODE_START="bin/app queue:work",CIPI_NODE_FRAMEWORK="laravel-go",CIPI_NODE_ROLE="worker"' <<< "$q" && grep -qx 'autostart=true' <<< "$q" \
        && grep -qx "stdout_logfile=${R}/log/blog/queue.log" <<< "$q" && grep -q '^supervisorctl update blog-queue$' "$R/calls" \
        && pass "…and the queue worker with it: the same binary, queue:work, in that release" || fail "queue program: ${q}"
    grep -qx 'stopwaitsecs=150' <<< "$q" && grep -qx 'stopsignal=TERM' <<< "$q" && pass "…given two and a half minutes to finish its job on SIGTERM (twice a job's 60 seconds, and more)" || fail "queue stop: ${q}"
    grep -qx 'stopwaitsecs=30' <<< "$(sed -n '/^\[program:blog-node-blue\]/,/^$/p' <<< "$(conf)")" && pass "…the server thirty seconds: Laravel Go lets requests in flight finish for twenty" || fail "slot stop"
    rm -f "$R/calls" "$R"/snap.*
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    q=$(sed -n '/^\[program:blog-queue\]/,/^$/p' <<< "$(conf)")
    [[ $rc -eq 0 && "$(jq -r .active "$R/state/blog.json")" == 1 ]] && grep -qx "directory=${R}/home/blog/releases/2" <<< "$q" \
        && pass "second deploy: green serves, the worker is on the new release" || fail "switch 2: rc=${rc} ${o}"
    grep -qx "directory=${R}/home/blog/releases/1" <<< "$(sed -n '/^\[program:blog-queue\]/,/^$/p' "$R/snap.0")" \
        && [[ "$(grep -n 'systemctl reload nginx' "$R/calls" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'supervisorctl update blog-queue' "$R/calls" | head -n 1 | cut -d: -f1)" ]] \
        && pass "…while the new release was being checked the worker stayed on the old one; it moves after nginx has" || fail "worker order: $(tr '\n' ';' < "$R/calls")"
    rm -f "$R/calls"; echo 502 > "$R/http"
    cp "$R/sup/blog-node.conf" "$R/before.conf"
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    [[ $rc -ne 0 && "$o" == *"the previous release keeps serving"* && "$(jq -r .active "$R/state/blog.json")" == 1 ]] && cmp -s "$R/before.conf" "$R/sup/blog-node.conf" && ! grep -q 'blog-queue' "$R/calls" \
        && pass "a release that never answers below 500: nothing moves, the worker is not touched" || fail "switch fail: rc=${rc} ${o}"
    rm -f "$R/http" "$R/calls"
    ln -sfn "$R/home/blog/releases/2" "$R/home/blog/current"
    o=$(sw blog current); rc=$?
    [[ $rc -eq 0 ]] && grep -q '^supervisorctl restart blog-queue$' "$R/calls" && pass "cipi node restart (the same release again): the worker is restarted by name" || fail "restart: rc=${rc} $(tr '\n' ';' < "$R/calls")"
    [[ "$(sw blog --status)" == *"queue  queue:work RUNNING"* ]] && pass "--status lists the worker" || fail "status: $(sw blog --status)"
    rm -f "$R/calls"; sw blog --stop >/dev/null; grep -q '^supervisorctl stop blog-queue$' "$R/calls" && pass "--stop stops it too" || fail "stop"
    # Inertia SSR and Reverb: two more programs beside the slots.
    state blog bin/app ',"framework":"laravel-go","queue":true,"ssr":true,"reverb":true,"reverb_port":"9004"'; rm -f "$R/calls" "$R"/snap.*
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    q=$(sed -n '/^\[program:blog-ssr\]/,/^$/p' <<< "$(conf)"); v=$(sed -n '/^\[program:blog-reverb\]/,/^$/p' <<< "$(conf)")
    [[ $rc -eq 0 ]] && grep -q 'CIPI_NODE_START="node bootstrap/ssr/app.js",CIPI_NODE_FRAMEWORK="laravel-go",CIPI_NODE_ROLE="worker"' <<< "$q" && grep -qx "directory=${R}/home/blog/releases/1" <<< "$q" \
        && grep -qx 'stopwaitsecs=10' <<< "$q" && grep -q "PATH=\"${R}/node/24/bin:" <<< "$q" \
        && pass "Inertia SSR on: node bootstrap/ssr/app.js of the release that serves, on the app's Node" || fail "ssr program: rc=${rc} ${o} ${q}"
    grep -q 'CIPI_NODE_START="bin/app reverb:start --host=127.0.0.1 --port=9004",CIPI_NODE_FRAMEWORK="laravel-go",CIPI_NODE_ROLE="worker"' <<< "$v" && grep -qx "stdout_logfile=${R}/log/blog/reverb.log" <<< "$v" \
        && [[ "$o" == *"queue worker, ssr, reverb on release 1"* ]] && pass "Reverb on: the binary's reverb:start on the port Cipi gave it, bound to localhost" || fail "reverb program: ${v} ${o}"
    [[ "$(sw blog --status)" == *"ssr    ssr :13714"* ]] && pass "…a state file with no SSR port (a Laravel Rust app's, or one written before the port): Inertia's own, started plainly" || fail "status ssr default: $(sw blog --status)"
    state blog bin/app ',"framework":"laravel-go","queue":true,"ssr":true,"ssr_port":"13807","reverb":true,"reverb_port":"9004"'; rm -f "$R/calls"
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    q=$(sed -n '/^\[program:blog-ssr\]/,/^$/p' <<< "$(conf)"); w=$(sed -n '/^\[program:blog-queue\]/,/^$/p' <<< "$(conf)")
    [[ $rc -eq 0 ]] && grep -q 'CIPI_NODE_START="node --require /usr/local/share/cipi/ssr-port.cjs bootstrap/ssr/app.js",CIPI_NODE_FRAMEWORK="laravel-go",CIPI_NODE_ROLE="worker",CIPI_SSR_PORT="13807"$' <<< "$q" \
        && ! grep -q 'CIPI_SSR_PORT' <<< "$w" && ! grep -q 'CIPI_SSR_PORT' <<< "$(sed -n '/^\[program:blog-node-blue\]/,/^$/p' <<< "$(conf)")" \
        && pass "a Laravel Go app's SSR server: started with the preload and the app's port — its own program alone gets it" || fail "ssr port program: rc=${rc} ${q}"
    [[ "$(sw blog --status)" == *"ssr    ssr :13807"* ]] && pass "--status says the port it is on" || fail "status ssr port: $(sw blog --status)"
    for bad in '"abc"' '"80"' '"138070"' '"13807; id"'; do
        state blog bin/app ",\"framework\":\"laravel-go\",\"ssr\":true,\"ssr_port\":${bad}"; sw blog "$R/home/blog/releases/1" >/dev/null 2>&1
        grep -q 'CIPI_SSR_PORT\|--require' "$R/sup/blog-node.conf" && fail "switch took ssr_port ${bad}"
    done
    pass "…a port in the state file that is not one is not written into a program"
    state blog bin/app ',"framework":"laravel-go","queue":true,"ssr":true,"reverb":true,"reverb_port":"9004"'; sw blog "$R/home/blog/releases/1" >/dev/null 2>&1
    jq '.ssr = false | .reverb_port = "" | .queue = false' "$R/state/blog.json" > "$R/state/blog.json.n" && mv "$R/state/blog.json.n" "$R/state/blog.json"; rm -f "$R/calls"
    ln -sfn "$R/home/blog/releases/1" "$R/home/blog/current"; o=$(sw blog current); rc=$?
    [[ $rc -eq 0 ]] && ! grep -q 'blog-ssr\|blog-reverb\|blog-queue' "$R/sup/blog-node.conf" && grep -q '^supervisorctl update blog-ssr$' "$R/calls" && grep -q '^supervisorctl update blog-queue$' "$R/calls" \
        && pass "all three turned off: out of the file, and Supervisor told to drop them" || fail "sides off: rc=${rc} $(cat "$R/sup/blog-node.conf")"
    # A Laravel Rust app beside it: its own name, and the minute its worker had.
    state rusty bin/app ',"framework":"laravel-rust","queue":true'; rm -f "$R/calls"
    o=$(sw rusty "$R/home/rusty/releases/1"); rc=$?
    q=$(sed -n '/^\[program:rusty-queue\]/,/^$/p' "$R/sup/rusty-node.conf")
    [[ $rc -eq 0 ]] && grep -q 'CIPI_NODE_FRAMEWORK="laravel-rust",CIPI_NODE_ROLE="worker"' <<< "$q" && grep -qx 'stopwaitsecs=60' <<< "$q" && pass "a Laravel Rust app's programs are as they were" || fail "rust conf: rc=${rc} ${q}"
else
    pass "(not root: cipi-node-switch not run)"
fi

# ══ the recipe ═══════════════════════════════════════════════
echo "--- the recipe"
AH="${TMP}/ah"; mkdir -p "$AH"
hlp=$(for f in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir; do fn common.sh "$f"; done | sed "s#/home/#${AH}/#g")
recipe_t() {   # <type> <app> <app json> — prints deploy.php
    local type="$1" app="$2" json="$3"
    rm -rf "${AH:?}/${app}/.deployer"; mkdir -p "${AH}/${app}"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook _node_recipe_config_write; do declare -f \$f >/dev/null || source \"\$CIPI_LIB/node.sh\"; eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template ${type} ${app} git@github.com:a/b.git main 8.4 && echo REACHED" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
GJ='"php":"8.4","branch":"main","custom":true,"runtime":"node","node_mode":"ssr","node_version":"24","node_framework":"laravel-go","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101]'
gr=$(recipe_t go blog "{${GJ},\"go_scheduler\":true}")
grep -q "require 'recipe/common.php';" <<< "$gr" && ! grep -q '__CIPI_' <<< "$gr" && grep -qF "set('shared_files', ['.env']);" <<< "$gr" && grep -qF "set('shared_dirs', ['storage']);" <<< "$gr" \
    && grep -qF "set('cipi_build_timeout', 1800);" <<< "$gr" && grep -qF "set('cipi_node_version', '24');" <<< "$gr" && grep -qF "set('repository', 'git@github.com:a/b.git');" <<< "$gr" \
    && pass "Laravel Go recipe: .env and storage shared, the half hour every build has, no placeholder left" || fail "go recipe: $(cat "${TMP}/recipe.err") ${gr:0:300}"
ln_of() { grep -n "^    $1\$" <<< "$gr" | head -n 1 | cut -d: -f1; }
[[ "$(ln_of "'go:config',")" -lt "$(ln_of "'go:assets',")" && "$(ln_of "'go:assets',")" -lt "$(ln_of "'go:build',")" && "$(ln_of "'go:build',")" -lt "$(ln_of "'go:migrate',")" && "$(ln_of "'go:migrate',")" -lt "$(ln_of "'go:switch',")" && "$(ln_of "'go:switch',")" -lt "$(ln_of "'deploy:publish',")" ]] \
    && pass "…frontend, go build, migrations, the blue/green switch — all before current moves" || fail "go order"
grep -qx "after('go:config', 'go:driver');" <<< "$gr" && grep -qx "after('deploy:symlink', 'go:scheduler');" <<< "$gr" && grep -qx "after('rollback', 'go:switch-current');" <<< "$gr" && grep -qx "after('deploy:failed', 'deploy:unlock');" <<< "$gr" \
    && grep -q 'cipi:deploy-audit' <<< "$gr" && grep -q 'cipi:release-name' <<< "$gr" \
    && pass "…the driver checked before anything is built, schedule:interrupt after the switch, a rollback switches back, lock released on failure, audit and release numbering" || fail "go hooks"
grep -qF "nice -n 10 go build' . get('cipi_go_build_args', '') . ' -o bin/app ' . \$main" <<< "$gr" && grep -qF "set('cipi_go_main', '.');" <<< "$gr" && grep -qF "GOMODCACHE={{cipi_go_cache}}/mod GOCACHE={{cipi_go_cache}}/build GOTOOLCHAIN=auto" <<< "$gr" && grep -qF "set('cipi_go_cache', '{{deploy_path}}/.cache/cipi-go');" <<< "$gr" \
    && pass "…a build at low priority, its two caches outside the releases and outside shared/ (what a backup takes), the toolchain go.mod asks for followed" || fail "go build line"
grep -q 'sudo -n /usr/local/bin/cipi-node-switch blog {{release_path}}' <<< "$gr" && grep -q './bin/app migrate --force' <<< "$gr" && grep -q './bin/app schedule:interrupt' <<< "$gr" && pass "…the switch, migrate --force and schedule:interrupt are the binary's" || fail "go commands"
! grep -q 'cargo\|rust' <<< "$gr" && pass "…nothing of a Laravel Rust app's in it" || fail "rust in the go recipe: $(grep -n 'cargo\|rust' <<< "$gr" | head -3)"
gn=$(recipe_t go blog "{${GJ},\"deploy_migrate\":\"false\",\"go_ssr\":true,\"deploy_build_timeout\":900,\"keep_releases\":\"3\"}")
grep -q '    // migrations disabled (cipi app deploy-config blog --migrate)' <<< "$gn" && ! grep -q "^    'go:migrate',$" <<< "$gn" && grep -q '^// scheduler off' <<< "$gn" && ! grep -q "^after('deploy:symlink', 'go:scheduler');" <<< "$gn" \
    && grep -qF "set('cipi_go_ssr', true);" <<< "$gn" && grep -qF "set('cipi_go_ssr', false);" <<< "$gr" && grep -qF "set('cipi_build_timeout', 900);" <<< "$gn" && grep -qF "set('keep_releases', 3);" <<< "$gn" \
    && pass "--no-migrate, scheduler off, --ssr and the deploy-config clocks: in the recipe" || fail "go recipe options: $(grep -n 'cipi_go_ssr\|migrat\|scheduler\|keep_releases' <<< "$gn" | head)"
gm=$(recipe_t go blog "{${GJ},\"go_main\":\"./cmd/server\"}")
grep -qF "set('cipi_go_main', './cmd/server');" <<< "$gm" && pass "cipi app edit --go-main=./cmd/server: the package the recipe builds, and asks the go command about" || fail "recipe go-main: $(grep -n cipi_go_main <<< "$gm" | head -3)"
for bad in '../../etc' './a/../b' '/abs' './x");system("id' './a|b' './a b'; do
    grep -qF "set('cipi_go_main', '.');" <<< "$(recipe_t go blog "{${GJ},\"go_main\":$(jq -n --arg v "$bad" '$v')}")" || fail "recipe took go_main ${bad}"
done
pass "…a main package in apps.json that is not a directory of the repository is not written into the recipe: the root is built"
if command -v php >/dev/null 2>&1; then
    for r in gr gn; do printf '%s\n' "${!r}" > "${TMP}/${r}.php"; php -n -l "${TMP}/${r}.php" >/dev/null 2>&1 || fail "${r} recipe: php -l"; done
    pass "both recipes: php -l"
fi
[[ "$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"blog\": {${GJ}}, \"rusty\": {\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"laravel-rust\"}, \"web\": {\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"next\"}}'; }"$'\nsource "$CIPI_LIB/app.sh"\n_create_deployer_config_from_template() { echo "$1"; }; _sync_node_build_script() { :; }\n_create_deployer_config_for_app blog; _create_deployer_config_for_app rusty; _create_deployer_config_for_app web' 2>&1 | paste -sd' ' -)" == "go rust node" ]] \
    && pass "an edit writes the go recipe again for it, the rust one for a Laravel Rust app, the node one for a Node app" || fail "recipe type"

# The recipe's own tasks, run for real: a Deployer that is twenty lines (set,
# get, task, run, test) around bash, the go of this machine in place of
# /opt/cipi/go/bin, a program with no dependencies that answers HTTP the way
# Laravel Go does (SERVER_HOST, SERVER_PORT; a command when it has arguments)
# and, for go:driver, a module that stands in for go.laravel.com — the same
# import paths, replaced by a folder of the repository — so that the go command
# itself says which database drivers the binary is built from.
if command -v go >/dev/null 2>&1 && command -v php >/dev/null 2>&1 && go version >/dev/null 2>&1; then
    echo "--- the recipe, run: go:config, go:driver, go build, bin/app, migrate, the launcher"
    GX="${TMP}/gx"; mkdir -p "$GX/shim/recipe" "$GX/tc"
    ln -s "$(command -v go)" "$GX/tc/go"
    cat > "$GX/shim/recipe/common.php" <<'PHPEOF'
<?php
namespace Deployer;
class Shim { public static array $cfg = []; public static array $tasks = []; }
class Chain { function set($k, $v) { Shim::$cfg[$k] = $v; return $this; } }
function set($k, $v) { Shim::$cfg[$k] = $v; }
function parse($s) { return preg_replace_callback('/\{\{\s*([\w\/.:-]+)\s*\}\}/', fn($m) => (string) get($m[1], ''), $s); }
function get($k, $d = null) { if (!array_key_exists($k, Shim::$cfg)) return $d; $v = Shim::$cfg[$k]; if ($v instanceof \Closure) $v = $v(); return is_string($v) ? parse($v) : $v; }
function host($h) { return new Chain; }
function task($n, $b = null) { Shim::$tasks[$n] = $b; return new Chain; }
function desc($d) {}
function after($a, $b) {}
function before($a, $b) {}
function writeln($m) { echo strip_tags($m), "\n"; }
function warning($m) { echo "WARNING: $m\n"; }
function run($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' 2>>' . escapeshellarg(getenv('SHIM_ERR')), $out, $rc); if ($rc !== 0) throw new \RuntimeException("command failed ($rc): " . parse($c)); return trim(implode("\n", $out)); }
function test($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' >/dev/null 2>&1', $o, $rc); return $rc === 0; }
PHPEOF
    cat > "$GX/run.php" <<'PHPEOF'
<?php
namespace Deployer;
require $argv[1];
set('release_path', $argv[2]);
foreach (array_slice($argv, 3) as $t) {
    try { (Shim::$tasks[$t])(); echo "TASK-OK $t\n"; }
    catch (\Throwable $e) { echo "TASK-FAIL $t: " . $e->getMessage() . "\n"; exit(1); }
}
PHPEOF
    dep() {   # <recipe file> <release> <task…>
        SHIM_ERR="$GX/err" php -n -d include_path="$GX/shim" "$GX/run.php" "$@" 2>&1
    }
    # <dir> <body text> [drivers imported: "postgres", "postgres mysql", "none" (the database package alone), "" (no Laravel)]
    prog() {
        local d="$1" body="$2" drivers="${3:-}" drv imports="" uses=""
        mkdir -p "$d/body"
        printf 'package body\n\nconst Text = "%s"\n' "$body" > "$d/body/body.go"
        if [[ -n "$drivers" ]]; then
            printf 'module app\n\ngo 1.21\n\nrequire go.laravel.com v0.0.0\n\nreplace go.laravel.com => ./laravel\n' > "$d/go.mod"
            mkdir -p "$d/laravel/db"
            printf 'module go.laravel.com\n\ngo 1.21\n' > "$d/laravel/go.mod"
            printf 'package db\n\ntype Driver struct{ Name string }\n' > "$d/laravel/db/db.go"
            for drv in postgres mysql sqlite; do
                mkdir -p "$d/laravel/db/$drv"
                printf 'package %s\n\nimport "go.laravel.com/db"\n\nvar Driver = db.Driver{Name: "%s"}\n' "$drv" "$drv" > "$d/laravel/db/$drv/$drv.go"
            done
            imports=$'\t"go.laravel.com/db"\n'; uses=$'var drivers = []db.Driver{'
            if [[ "$drivers" != none ]]; then
                for drv in $drivers; do imports+=$'\t"go.laravel.com/db/'"$drv"$'"\n'; uses+="${drv}.Driver, "; done
            fi
            uses+=$'}\n'
        else
            printf 'module app\n\ngo 1.21\n' > "$d/go.mod"
        fi
        {
            printf 'package main\n\nimport (\n\t"fmt"\n\t"net"\n\t"os"\n\t"strings"\n\n\t"app/body"\n%s)\n\n%s\n' "$imports" "$uses"
            cat <<'GOEOF'
func main() {
	if len(os.Args) > 1 {
		// A command: said in storage/, which is next to the binary's release.
		if err := os.WriteFile("storage/ran", []byte(strings.Join(os.Args[1:], " ")), 0o644); err != nil {
			panic(err)
		}
		return
	}
	host, port := os.Getenv("SERVER_HOST"), os.Getenv("SERVER_PORT")
	if host == "" {
		host = "127.0.0.1"
	}
	if port == "" {
		port = "8000"
	}
	listener, err := net.Listen("tcp", net.JoinHostPort(host, port))
	if err != nil {
		panic(err)
	}
	for {
		conn, err := listener.Accept()
		if err != nil {
			continue
		}
		buf := make([]byte, 1024)
		_, _ = conn.Read(buf)
		fmt.Fprintf(conn, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", len(body.Text), body.Text)
		conn.Close()
	}
}
GOEOF
        } > "$d/main.go"
        [[ -n "$drivers" ]] && printf '\nvar _ = drivers\n' >> "$d/main.go"
        return 0
    }
    gr=$(recipe_t go blog "{${GJ},\"go_scheduler\":true}")
    H="${AH}/blog"; mkdir -p "$H/shared/storage" "$H/releases"
    printf '%s\n' "$gr" | sed "s#/opt/cipi/go/bin#${GX}/tc#g" > "$GX/deploy.php"
    envf() { printf 'APP_NAME=blog\n%s\n' "${1:-}" > "$H/shared/.env"; }
    rel() { prog "$H/releases/$1" "$2" "${3:-}"; ln -sfn "$H/shared/.env" "$H/releases/$1/.env"; ln -sfn "$H/shared/storage" "$H/releases/$1/storage"; }
    # 1 — Laravel's skeleton: the database package and postgres.Driver.
    rel 1 "release one" "postgres"; envf 'DATABASE_URL=postgres://blog:P@127.0.0.1:5432/blog'
    o=$(dep "$GX/deploy.php" "$H/releases/1" go:config go:driver go:assets)
    [[ "$o" == *"go version go"*"TASK-OK go:config"*"Database driver postgres"*"TASK-OK go:driver"*"No package.json"*"TASK-OK go:assets"* ]] \
        && pass "go:config says the Go the release is built with; go:driver finds postgres.Driver in the build for a postgres:// URL; no package.json, no frontend build" || fail "go:driver postgres: ${o} $(tail -n 5 "$GX/err" 2>/dev/null)"
    envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
    o=$(dep "$GX/deploy.php" "$H/releases/1" go:driver); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:driver: The database of this app is MariaDB"*"it is built with postgres, and MariaDB needs mysql"*'import "go.laravel.com/db/mysql" and list mysql.Driver in Drivers'*"go mod tidy"*"cipi db install pgsql"*"cipi app env blog"* ]] \
        && pass "a mariadb:// URL with Laravel's skeleton (postgres.Driver alone): the deploy stops before the build, with the line to add, the PostgreSQL way out and the .env one" || fail "go:driver stop: rc=${rc} ${o}"
    [[ ! -e "$H/releases/1/bin/app" ]] && pass "…nothing was built" || fail "built anyway"
    envf 'DATABASE_URL="mysql://blog:P@127.0.0.1:3306/blog"'
    o=$(dep "$GX/deploy.php" "$H/releases/1" go:driver)
    [[ "$o" == *"The database of this app is MySQL"*"MySQL needs mysql"* ]] && pass "…a quoted mysql:// URL is read the same" || fail "go:driver mysql quoted: ${o}"
    rel 2 "release two" "postgres mysql"; envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
    o=$(dep "$GX/deploy.php" "$H/releases/2" go:driver)
    [[ "$o" == *"Database driver mysql"*"TASK-OK go:driver"* ]] && pass "…with mysql.Driver listed in the repository: found, and the deploy goes on" || fail "go:driver mysql: ${o}"
    envf 'DATABASE_URL=sqlite:storage/app/database.sqlite'
    o=$(dep "$GX/deploy.php" "$H/releases/2" go:driver); rc=$?
    [[ $rc -ne 0 && "$o" == *"The database of this app is SQLite"*"it is built with postgres, mysql, and SQLite needs sqlite"* ]] && pass "…a sqlite: URL asks for sqlite.Driver the same way" || fail "go:driver sqlite: ${o}"
    rel 3 "x" "none"; envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
    o=$(dep "$GX/deploy.php" "$H/releases/3" go:driver)
    [[ "$o" == *"WARNING: DATABASE_URL in ~/shared/.env is a MariaDB database, and the binary of this repository is built with none of Laravel's database drivers"*"TASK-OK go:driver"* ]] \
        && pass "an app with none of Laravel's drivers (it may have its own): a warning, and the build goes on" || fail "go:driver none: ${o}"
    rel 4 "x" ""
    o=$(dep "$GX/deploy.php" "$H/releases/4" go:driver)
    [[ "$o" == "TASK-OK go:driver" ]] && pass "an app that is not built on Laravel's database package: nothing said" || fail "go:driver no laravel: ${o}"
    envf ''; o=$(dep "$GX/deploy.php" "$H/releases/1" go:driver)
    [[ "$o" == "TASK-OK go:driver" ]] && pass "no DATABASE_URL (--no-db): nothing to check" || fail "go:driver no url: ${o}"
    envf 'DATABASE_URL=mongodb://x'; [[ "$(dep "$GX/deploy.php" "$H/releases/1" go:driver)" == "TASK-OK go:driver" ]] && pass "a URL of an engine Laravel has no driver for is the app's own business" || fail "go:driver other scheme"
    envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
    [[ "$(dep "$GX/deploy.php" "$H/releases/1" go:driver)" == *"Cipi could not add it to this build (there is no bootstrap/app.go in the repository)"* ]] \
        && pass "…and says why it did not add the driver itself: no bootstrap/app.go in this repository" || fail "go:driver why"
    # The driver added to the build. A repository laid out as Laravel's
    # skeleton — bootstrap/app.go with the Drivers list — whose modules come
    # from a proxy that is a folder: go.laravel.com v0.2.0, with its three
    # drivers, the mysql one built from another module (as the real one is
    # built from github.com/go-sql-driver/mysql), which the app's go.mod and
    # go.sum do not have. What the go command does with it is the go command's.
    GP="$GX/proxy"; mkdir -p "$GP" "$GX/psrc"
    gomod() {   # <module> <version> <source dir> [proxy dir]
        local m="$1" v="$2" d="$3" out="${4:-$GP}/$1/@v" stage
        mkdir -p "$out"; echo "$v" >> "$out/list"
        printf '{"Version":"%s","Time":"2026-01-01T00:00:00Z"}\n' "$v" > "$out/$v.info"
        cp "$d/go.mod" "$out/$v.mod"
        stage=$(mktemp -d "${TMP}/stage.XXXXXX"); mkdir -p "$stage/$m@$v"; cp -r "$d/." "$stage/$m@$v/"
        (cd "$stage" && zip -qr "$out/$v.zip" "$m@$v")
    }
    if command -v zip >/dev/null 2>&1; then
        d="$GX/psrc/mysqldrv"; mkdir -p "$d"
        printf 'module example.org/mysqldrv\n\ngo 1.21\n' > "$d/go.mod"; printf 'package mysqldrv\n\nconst Name = "mysqldrv"\n' > "$d/drv.go"
        gomod example.org/mysqldrv v1.0.0 "$d"
        d="$GX/psrc/laravel"; mkdir -p "$d/db/postgres" "$d/db/mysql" "$d/db/sqlite"
        printf 'module go.laravel.com\n\ngo 1.21\n\nrequire example.org/mysqldrv v1.0.0\n' > "$d/go.mod"
        printf 'package laravel\n\nimport "go.laravel.com/db"\n\ntype Options struct {\n\tDrivers []db.Driver\n\tHealth  string\n}\n' > "$d/laravel.go"
        printf 'package db\n\ntype Driver struct{ Name string }\n' > "$d/db/db.go"
        printf 'package postgres\n\nimport "go.laravel.com/db"\n\nvar Driver = db.Driver{Name: "postgres"}\n' > "$d/db/postgres/postgres.go"
        printf 'package mysql\n\nimport (\n\t"example.org/mysqldrv"\n\t"go.laravel.com/db"\n)\n\nvar Driver = db.Driver{Name: "mysql+" + mysqldrv.Name}\n' > "$d/db/mysql/mysql.go"
        printf 'package sqlite\n\nimport "go.laravel.com/db"\n\nvar Driver = db.Driver{Name: "sqlite"}\n' > "$d/db/sqlite/sqlite.go"
        gomod go.laravel.com v0.2.0 "$d"
        # A second proxy with Laravel's module alone: the mysql driver cannot be built from it.
        gomod go.laravel.com v0.2.0 "$d" "$GX/proxy-short"
        PX() { GOPROXY="file://${1}" GOSUMDB=off GOFLAGS= GONOSUMDB= GOPRIVATE= "${@:2}"; }
        # <release> <the Drivers line(s)> [imports of the drivers] [main package dir]
        skel() {
            local d="$H/releases/$1" list="$2" imp="${3:-postgres}" main="${4:-.}" drv
            mkdir -p "$d/bootstrap" "$d/$main"
            printf 'module app\n\ngo 1.21\n' > "$d/go.mod"
            {
                printf 'package bootstrap\n\nimport (\n\tlaravel "go.laravel.com"\n\t"go.laravel.com/db"\n'
                for drv in $imp; do printf '\t"go.laravel.com/db/%s"\n' "$drv"; done
                printf ')\n\nfunc Options() laravel.Options {\n\treturn laravel.Options{\n\t\tHealth: "/up",\n\n%s\n\t}\n}\n' "$list"
            } > "$d/bootstrap/app.go"
            printf 'package main\n\nimport (\n\t"fmt"\n\t"os"\n\n\t"app/bootstrap"\n)\n\nfunc main() {\n\tif len(os.Args) > 1 && os.Args[1] == "drivers" {\n\t\tfor _, d := range bootstrap.Options().Drivers {\n\t\t\tfmt.Println(d.Name)\n\t\t}\n\t}\n}\n' > "$d/$main/main.go"
            # go.mod and go.sum as `go mod tidy` leaves them in the repository.
            (cd "$d" && PX "$GP" env GOMODCACHE="$GX/tidycache" GOCACHE="$GX/tidybuild" GOTOOLCHAIN=local go mod tidy >/dev/null 2>&1) || return 1
            cp "$d/bootstrap/app.go" "$d/../app.go.$1"
            ln -sfn "$H/shared/.env" "$d/.env"; ln -sfn "$H/shared/storage" "$d/storage"
        }
        skel 20 $'\t\tDrivers:    []db.Driver{postgres.Driver},'; envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
        ! grep -q mysqldrv "$H/releases/20/go.mod" "$H/releases/20/go.sum" && pass "Laravel's skeleton as a repository has it: postgres.Driver, and nothing of the mysql driver's module in go.mod or go.sum" || fail "skeleton fixture: $(cat "$H/releases/20/go.mod")"
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/20" go:config go:driver); rc=$?
        [[ $rc -eq 0 && "$o" == *"Database driver mysql — added to this build by Cipi (cipimysql.Driver in the Drivers list of this release's bootstrap/app.go): the repository lists postgres, and the database of this app is MariaDB."*'import "go.laravel.com/db/mysql" and list mysql.Driver in Drivers'*"TASK-OK go:driver"* ]] \
            && pass "a mariadb:// URL with Laravel's skeleton: the mysql driver is added to this build, and the deploy log says so — and how to make it the repository's" || fail "go:driver add: rc=${rc} ${o} $(tail -n 5 "$GX/err" 2>/dev/null)"
        grep -qxF 'import cipimysql "go.laravel.com/db/mysql" // added by Cipi to this release: the database of this server' "$H/releases/20/bootstrap/app.go" \
            && grep -qF $'\t\tDrivers:    []db.Driver{cipimysql.Driver, postgres.Driver},' "$H/releases/20/bootstrap/app.go" \
            && [[ "$(diff "$H/releases/app.go.20" "$H/releases/20/bootstrap/app.go" | grep -c '^[<>]')" == 4 ]] \
            && pass "…in the release's bootstrap/app.go: one import under Cipi's name, the driver first in the list, nothing else touched" || fail "patched file: $(diff "$H/releases/app.go.20" "$H/releases/20/bootstrap/app.go")"
        grep -q 'example.org/mysqldrv v1.0.0 // indirect' "$H/releases/20/go.mod" && grep -q '^example.org/mysqldrv v1.0.0 h1:' "$H/releases/20/go.sum" \
            && pass "…go.mod and go.sum of the release have the module that driver is built from (go list -mod=mod: the go command's own bookkeeping)" || fail "go.mod after: $(cat "$H/releases/20/go.mod")"
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/20" go:driver go:build); rc=$?
        [[ $rc -eq 0 && "$o" == *"Database driver mysql"*"TASK-OK go:build"* && "$(cd "$H/releases/20" && ./bin/app drivers | paste -sd' ' -)" == "mysql+mysqldrv postgres" ]] \
            && pass "…go:build: the binary has both drivers — the one for this server's database, and the repository's" || fail "build with added driver: rc=${rc} ${o} $(tail -n 5 "$GX/err")"
        # In one run, as a deploy does it: the build gets -mod=mod from the step that added the driver.
        skel 21 $'\t\tDrivers: []db.Driver{\n\t\t\tpostgres.Driver,\n\t\t},'
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/21" go:config go:driver go:assets go:build); rc=$?
        [[ $rc -eq 0 && "$o" == *"added to this build by Cipi"*"TASK-OK go:build"* && "$(cd "$H/releases/21" && ./bin/app drivers | paste -sd' ' -)" == "mysql+mysqldrv postgres" ]] \
            && pass "a Drivers list written over several lines: added the same way, and the deploy builds in the one run" || fail "multi-line list: rc=${rc} ${o} $(tail -n 5 "$GX/err")"
        skel 22 $'\t\tDrivers:    []db.Driver{postgres.Driver},'; envf 'DATABASE_URL=sqlite:storage/app/database.sqlite'
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/22" go:driver go:build); rc=$?
        [[ $rc -eq 0 && "$o" == *"Database driver sqlite — added to this build by Cipi (cipisqlite.Driver"*"the database of this app is SQLite"* && "$(cd "$H/releases/22" && ./bin/app drivers | paste -sd' ' -)" == "sqlite postgres" ]] \
            && pass "a sqlite: URL: sqlite.Driver added the same way" || fail "sqlite add: rc=${rc} ${o}"
        skel 23 $'\t\tDrivers:    []db.Driver{mysql.Driver},' mysql; envf 'DATABASE_URL=postgres://blog:P@127.0.0.1:5432/blog'
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/23" go:driver go:build); rc=$?
        [[ $rc -eq 0 && "$o" == *"Database driver postgres — added to this build by Cipi"*"the repository lists mysql, and the database of this app is PostgreSQL"* && "$(cd "$H/releases/23" && ./bin/app drivers | paste -sd' ' -)" == "postgres mysql+mysqldrv" ]] \
            && pass "…and the other way round: a repository written for MySQL on a PostgreSQL database" || fail "postgres add: rc=${rc} ${o}"
        # Where it cannot: the file as the repository has it, and the deploy stopped.
        envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
        skel 24 $'\t\tDrivers:    drivers(),'; printf '\nfunc drivers() []db.Driver { return []db.Driver{postgres.Driver} }\n' >> "$H/releases/24/bootstrap/app.go"; cp "$H/releases/24/bootstrap/app.go" "$H/releases/app.go.24"
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/24" go:driver); rc=$?
        [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:driver: The database of this app is MariaDB"*'Cipi could not add it to this build (bootstrap/app.go has no "Drivers: []db.Driver{…}" list)'*'import "go.laravel.com/db/mysql" and list mysql.Driver in Drivers'* ]] \
            && cmp -s "$H/releases/app.go.24" "$H/releases/24/bootstrap/app.go" && pass "a Drivers list that is not written out in bootstrap/app.go (a function's result): not guessed at — the deploy stops, saying why and what to write, the file untouched" || fail "no literal list: rc=${rc} ${o}"
        skel 25 $'\t\tDrivers:    []db.Driver{postgres.Driver},'; printf '\nvar other = laravel.Options{\n\tDrivers: []db.Driver{postgres.Driver},\n}\n' >> "$H/releases/25/bootstrap/app.go"; cp "$H/releases/25/bootstrap/app.go" "$H/releases/app.go.25"
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/25" go:driver); rc=$?
        [[ $rc -ne 0 && "$o" == *"Cipi could not add it to this build (bootstrap/app.go has more than one Drivers list)"* ]] && cmp -s "$H/releases/app.go.25" "$H/releases/25/bootstrap/app.go" \
            && pass "…two Drivers lists in the file: which one is not Cipi's to choose" || fail "two lists: rc=${rc} ${o}"
        skel 26 $'\t\tDrivers:    []db.Driver{postgres.Driver},'
        sed "s#{{deploy_path}}/.cache/cipi-go#${GX}/cache-short#" "$GX/deploy.php" > "$GX/deploy-short.php"
        o=$(PX "$GX/proxy-short" dep "$GX/deploy-short.php" "$H/releases/26" go:driver); rc=$?
        [[ $rc -ne 0 && "$o" == *"Cipi could not add it to this build (the go command did not build with it"*"mysqldrv"* ]] && cmp -s "$H/releases/app.go.26" "$H/releases/26/bootstrap/app.go" \
            && pass "the go command does not take it (the module the driver is built from cannot be had): bootstrap/app.go is put back as the repository has it, the deploy stops with go's own words" || fail "go refuses: rc=${rc} ${o}"
        ! ls "$H/releases/26/bootstrap/" | grep -qv '^app\.go$' && pass "…and nothing of Cipi's is left beside it" || fail "left: $(ls "$H/releases/26/bootstrap/")"
        # The main package somewhere else than the root.
        printf '%s\n' "$gm" | sed "s#/opt/cipi/go/bin#${GX}/tc#g" > "$GX/deploy-main.php"
        skel 27 $'\t\tDrivers:    []db.Driver{postgres.Driver},' postgres cmd/server; envf 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog'
        o=$(PX "$GP" dep "$GX/deploy-main.php" "$H/releases/27" go:config go:driver go:build); rc=$?
        [[ $rc -eq 0 && "$o" == *"added to this build by Cipi"*"bin/app ← go build ./cmd/server"*"TASK-OK go:build"* && "$(cd "$H/releases/27" && ./bin/app drivers | paste -sd' ' -)" == "mysql+mysqldrv postgres" ]] \
            && pass "--go-main=./cmd/server: that package is the one asked about and built — bin/app, started from the release as ever" || fail "go-main build: rc=${rc} ${o} $(tail -n 5 "$GX/err")"
        o=$(PX "$GP" dep "$GX/deploy.php" "$H/releases/27" go:build 2>&1); rc=$?
        [[ $rc -ne 0 ]] && pass "…the same repository without --go-main does not build: there is no program in its root" || fail "root build of a cmd/ repository: ${o}"
        skel 28 $'\t\tDrivers:    []db.Driver{postgres.Driver},'; envf ''
        o=$(PX "$GP" dep "$GX/deploy-main.php" "$H/releases/28" go:build); rc=$?
        [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:build: The main package of this app is ./cmd/server and the repository has no such directory"*"cipi app edit blog --go-main=<directory>"* ]] \
            && pass "--go-main names a directory the repository does not have: said, with the command" || fail "go-main missing: ${o}"
        mkdir -p "$H/releases/28/cmd/server"; printf 'package server\n\nfunc X() int { return 1 }\n' > "$H/releases/28/cmd/server/x.go"
        o=$(PX "$GP" dep "$GX/deploy-main.php" "$H/releases/28" go:build); rc=$?
        [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:build: The build left no program in bin/app: ./cmd/server is not a main package"* ]] && pass "…or one that is a library: said" || fail "go-main library: ${o}"
        envf 'DATABASE_URL=postgres://blog:P@127.0.0.1:5432/blog'
    else
        pass "(no zip here: the driver added to the build not run)"
    fi
    # The build.
    envf 'DATABASE_URL=postgres://blog:P@127.0.0.1:5432/blog'
    o=$(dep "$GX/deploy.php" "$H/releases/1" go:build go:migrate)
    [[ "$o" == *"bin/app ← go build"*"TASK-OK go:build"*"TASK-OK go:migrate"* && -x "$H/releases/1/bin/app" && ! -e "$H/releases/1/app" && -d "$H/.cache/cipi-go/build" ]] \
        && pass "go:build: go build -o bin/app . — the binary in the release, the build cache in ~/.cache/cipi-go" || fail "go:build: ${o} $(tail -n 5 "$GX/err" 2>/dev/null)"
    [[ "$(cat "$H/shared/storage/ran" 2>/dev/null)" == "migrate --force" ]] && pass "go:migrate: bin/app migrate --force, from the release (storage/ and .env are next to it)" || fail "go:migrate: $(cat "$H/shared/storage/ran" 2>/dev/null)"
    o=$(dep "$GX/deploy.php" "$H/releases/2" go:build)
    [[ "$o" == *"TASK-OK go:build"* ]] && ! cmp -s "$H/releases/1/bin/app" "$H/releases/2/bin/app" && pass "the next release: its own binary — a rollback has the old one" || fail "second build: ${o}"
    mkdir -p "$GX/goroot/bin"; ln -sfn "$(command -v go)" "$GX/goroot/bin/go"; ln -sfn "$H/releases/1" "$H/current"
    WANT=$(GOTOOLCHAIN=local go env GOVERSION | sed 's/^go//')
    bw() { GOR="$GX/goroot" GSL 'eval "$(declare -f go_app_built_with | sed "s|/home/|'"${AH}"'/|g")"; '"$1"; }
    [[ -n "$WANT" && "$(bw 'go_app_built_with blog')" == "$WANT" ]] && pass "the Go an app is running on: read from the binary being served (go version <file>), as the app user" || fail "built with: $(bw 'go_app_built_with blog') want ${WANT}"
    [[ -z "$(bw 'go_app_built_with nobody')" ]] && pass "…an app with no release yet: nothing" || fail "built with, no release"
    echo '{"blog":{"node_framework":"laravel-go","go_queue":true}}' > "$F/apps.json"
    j=$(bw '_go_status_cmd --json'); o=$(bw '_go_status_cmd')
    [[ "$(jq -r '.apps[0].built_with' <<< "$j")" == "$WANT" && "$o" == *"blog"*"running on Go ${WANT}"* ]] && pass "…cipi go status says it for each app, and --json has it as built_with" || fail "status built_with: ${j} ${o}"
    mkdir -p "$H/releases/5"; printf 'module app\n\ngo 1.21\n' > "$H/releases/5/go.mod"; printf 'package thing\n\nfunc X() int { return 1 }\n' > "$H/releases/5/x.go"
    o=$(dep "$GX/deploy.php" "$H/releases/5" go:build); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:build: The build left no program in bin/app: the main package (main.go) has to be in the repository root"* ]] \
        && pass "a repository whose root is a library, not a program: the deploy stops (go writes an archive there, which cannot be started)" || fail "library root: rc=${rc} ${o}"
    rel 6 "x" ""; mkdir -p "$H/releases/6/bin/app"
    o=$(dep "$GX/deploy.php" "$H/releases/6" go:build); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:build: bin/app is a directory of the repository"* ]] && pass "a repository with a bin/app folder: said, instead of a binary written inside it" || fail "bin/app dir: ${o}"
    rel 7 "x" ""; printf 'package main\n\nfunc broken( {\n' > "$H/releases/7/broken.go"
    o=$(dep "$GX/deploy.php" "$H/releases/7" go:build); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:build: command failed"* && ! -e "$H/releases/7/bin/app" ]] && pass "code that does not compile: the deploy fails at the build, no binary" || fail "broken build: ${o}"
    mkdir -p "$H/releases/8"
    o=$(dep "$GX/deploy.php" "$H/releases/8" go:config); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:config: go.mod not found in the repository root"* ]] && pass "a repository without go.mod: said at once" || fail "no go.mod: ${o}"
    sed "s#${GX}/tc#${GX}/nowhere#g" "$GX/deploy.php" > "$GX/deploy-nogo.php"
    o=$(dep "$GX/deploy-nogo.php" "$H/releases/1" go:config); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-FAIL go:config: Go is not installed on this server — as root: cipi go install"* ]] && pass "a server without Go: said, with the command" || fail "no go: ${o}"
    # Started the way Supervisor starts it: the launcher, in the release, with the slot's port.
    mkdir -p "$NR/h/blog/releases/2/bin" "$NR/h/blog/releases/2/storage"; cp "$H/releases/2/bin/app" "$NR/h/blog/releases/2/bin/app"
    printf 'APP_NAME="${X} app"\nSERVER_PORT=1\n' > "$NR/h/blog/releases/2/.env"
    PORT_T=$(( 3900 + RANDOM % 90 ))
    (cd "$NR/h/blog/releases/2" && env -u SERVER_HOST -u SERVER_PORT PATH="$NR/bin:${PATH}" PORT="$PORT_T" CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-go bash "$NR/run" blog >/dev/null 2>&1) &
    SRV=$!
    got=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        got=$( (exec 3<>"/dev/tcp/127.0.0.1/${PORT_T}" && printf 'GET /up HTTP/1.1\r\nHost: blog.test\r\n\r\n' >&3 && cat <&3) 2>/dev/null | tail -n 1) || true
        [[ -n "$got" ]] && break
        sleep 0.25
    done
    kill "$SRV" 2>/dev/null; pkill -P "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null
    [[ "$got" == "release two" ]] && pass "the binary the recipe built, started by the launcher, answers on the slot's port (.env said another)" || fail "launch: '${got}' on ${PORT_T}"
    # The worker, the same way: the binary with a command, no port.
    (cd "$NR/h/blog/releases/2" && env -u SERVER_HOST -u SERVER_PORT PATH="$NR/bin:${PATH}" CIPI_NODE_START="bin/app queue:work" CIPI_NODE_FRAMEWORK=laravel-go CIPI_NODE_ROLE=worker bash "$NR/run" blog >/dev/null 2>&1)
    [[ "$(cat "$NR/h/blog/releases/2/storage/ran" 2>/dev/null)" == "queue:work" ]] && pass "…and with queue:work it is the worker" || fail "worker launch: $(cat "$NR/h/blog/releases/2/storage/ran" 2>/dev/null)"
else
    pass "(go or php not installed: the recipe's tasks not run)"
fi

# ══ cipi app … ═══════════════════════════════════════════════
echo "--- cipi app create --go"
A="${LIB}/app.sh"   # read whole: the function's text stops at the first heredoc that closes a brace in column one
c=$(cat "$A")
grep -q '\[\[ "${ARG_go:-}" == "true" || "${ARG_framework:-}" == "laravel-go" \]\] && is_go=true' <<< "$c" && grep -q 'ARG_node="ssr"; ARG_framework="laravel-go"' <<< "$c" && grep -q '"go|Laravel Go (beta)' <<< "$c" \
    && grep -q -- '--go cannot be combined with --custom, --octane, --wordpress or --symfony' <<< "$c" && grep -q -- '--go cannot be combined with --rust' <<< "$c" \
    && pass "cipi app create --go (or --framework=laravel-go): the Node SSR family with the laravel-go framework; in the wizard; not with another type" || fail "app create --go"
grep -q 'go_install || exit 1' "$A" && grep -q 'go_env "$app_user" "$url_host" "$env_label" "$app_key" "$go_db_url" "$go_ssr" "$go_ssr_port"' "$A" && grep -q 'shared/storage/{app/{public,private},framework/sessions,logs}' "$A" \
    && grep -q '_create_deployer_config_from_template "go"' "$A" && grep -q 'go_crontab_write "$app_user" "$php_ver"' "$A" && grep -q 'go_bashrc "$app_user" "$NODE_OPT_VERSION" "$php_ver"' "$A" \
    && grep -q 'app_set_json "$app_user" go_queue "$go_queue"' "$A" && grep -q 'app_set_json "$app_user" go_scheduler "$go_scheduler"' "$A" && grep -q 'app_set_json "$app_user" go_ssr_port "$go_ssr_port"' "$A" && grep -q '\[\[ -n "$go_main" \]\] && app_set "$app_user" go_main "$go_main"' "$A" \
    && pass "…toolchain first, then .env (written as the app user), the storage/ of Laravel's skeleton, the go recipe, the crontab, the shell, the worker, the scheduler, the SSR port and the main package in the entry" || fail "app create go steps"
grep -q 'go_ssr_port=$(go_ssr_allocate_port) || { error "No free port for Inertia SSR' "$A" && grep -q 'NODE_OPT_BUILD="$GO_SSR_BUILD"' "$A" && ! grep -q 'go_ssr_holder' "$A" \
    && pass "cipi app create --go --ssr: a port of the app's own (no other app is asked to give SSR up), and the build that writes the bundle" || fail "create ssr"
grep -q 'go_main_valid "${ARG_go_main}" || { error "--go-main is a directory of the repository, as go build takes it: ./cmd/server"; exit 1; }' "$A" \
    && grep -q 'error "--go-main is for Laravel Go apps (--go)"; exit 1' "$A" && pass "cipi app create --go --go-main=./cmd/server: checked, and refused on another type" || fail "create go-main"
[[ "$(grep -c 'deploy_timeout_set "$app_user" build 3600' "$A")" == 1 && "$(grep -c 'cipi-rust-toolchain ${app_user} \*' "$A")" == 1 ]] \
    && grep -q 'app_set "$app_user" deploy_migrate "false"' <<< "$(sed -n '/^        if \[\[ "$is_go" == true \]\]; then$/,/^        fi$/p' "$A")" \
    && pass "…no hour-long build clock and no toolchain helper in sudoers: those are a Laravel Rust app's; migrations off without a database, as for it" || fail "go create extras"
grep -q 'elif \[\[ "$app_type" == "wordpress" || "$app_type" == "symfony" || "$is_rust" == true || "$is_go" == true \]\]; then' <<< "$c" && grep -q 'Git repository is required for Laravel Go apps' <<< "$c" \
    && grep -q '\[\[ "$is_rust" == true || "$is_go" == true \]\] && app_key=$(generate_app_key)' <<< "$c" \
    && pass "…a database named after the app by default, a repository required, an APP_KEY of the kind Laravel reads" || fail "go create defaults"
grep -q 'm.Proxies = \[\]string{\\"127.0.0.1\\"} in bootstrap/app.go' "$A" && grep -q "Laravel's skeleton lists postgres.Driver only: a deploy adds \${go_drv}.Driver to the build" "$A" \
    && pass "the create summary: the proxy to trust, and on MariaDB the driver a deploy adds to the build" || fail "create summary"
grep -q -- '--no-queue, --no-scheduler and --ssr are for Laravel Rust and Laravel Go apps (--rust, --go)' "$A" && pass "--no-queue, --no-scheduler and --ssr on another type: refused, naming the two" || fail "flags refused"
# The engine of the database made with it.
ENG() {   # <pgsql installed: yes|no> <server default> <is_go> [--engine value] → the engine chosen
    CIPI_LIB="$LIB" bash -c 'set -uo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        source "$CIPI_LIB/common.sh" 2>/dev/null; source "$CIPI_LIB/db.sh" 2>/dev/null
        eval "$(sed -n "/^_app_create_db_check() {/,/^}/p" "$CIPI_LIB/app.sh")"
        eval "$(sed -n "/^go_default_engine() {/,/^}/p" "$CIPI_LIB/go.sh")"
        db_ensure_engine_state() { :; }
        db_engine_is_installed() { [[ "$1" == mariadb ]] || [[ "$1" == pgsql && "$PG" == yes ]]; }
        db_get_default_engine() { echo "$DEF"; }
        db_database_exists() { return 1; }
        vault_read() { echo "{}"; }
        error() { echo "ERROR: $*" >&2; }
        is_go="$GO"; [[ -n "$ENGINE" ]] && ARG_engine="$ENGINE"
        _app_create_db_check node blog blog </dev/null && echo "$APP_CREATE_DB_ENGINE"' 2>&1
}
[[ "$(PG=yes DEF=mariadb GO=true ENGINE= ENG)" == "pgsql" ]] && pass "no --engine, PostgreSQL installed: a Laravel Go app's database is PostgreSQL — the driver Laravel's skeleton lists" || fail "go default: $(PG=yes DEF=mariadb GO=true ENGINE= ENG)"
[[ "$(PG=no DEF=mariadb GO=true ENGINE= ENG)" == "mariadb" ]] && pass "…PostgreSQL not installed: the server's default" || fail "go, no pgsql"
[[ "$(PG=yes DEF=mariadb GO=true ENGINE=mariadb ENG)" == "mariadb" ]] && pass "--engine=mariadb is what it says" || fail "go, --engine=mariadb"
[[ "$(PG=yes DEF=mariadb GO=false ENGINE= ENG)" == "mariadb" ]] && pass "an app of another type keeps the server's default" || fail "other type default"

echo "--- cipi app edit, show, list, deploy-config, logs, run on a Laravel Go app"
apps_reset() {
    cat > "${TMP}/cfg/apps.json" <<'EOF'
{
 "gopher": {"user":"gopher","domain":"gopher.example.com","repository":"https://github.com/laravel/go.git","branch":"0.x","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","node_framework":"laravel-go","node_version":"24","node_build":"npm run build","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101],"go_queue":true,"go_scheduler":false,"webhook_token":"tok","git_public":true,"databases":[{"name":"gopher","engine":"pgsql"}],"created_at":"2026-12-04T10:00:00Z"},
 "rusty":  {"user":"rusty","domain":"rusty.example.com","repository":"https://github.com/laravel/rust.git","branch":"0.x","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","node_framework":"laravel-rust","node_version":"22","node_build":"npm run build:ssr","node_start":"bin/app","node_health":"/up","node_ports":[3102,3103],"rust_queue":true,"rust_scheduler":false,"rust_ssr":true,"webhook_token":"tok-rusty","created_at":"2026-12-04T10:00:00Z"},
 "front":  {"user":"front","domain":"front.example.com","repository":"git@github.com:acme/front.git","branch":"main","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","node_framework":"next","node_version":"22","node_build":"npm run build","node_start":"npm run start","node_health":"/","node_ports":[3104,3105],"created_at":"2026-12-04T10:00:00Z"},
 "shop":   {"user":"shop","domain":"shop.example.com","repository":"git@github.com:acme/shop.git","branch":"main","php":"8.4","engine":"mariadb","created_at":"2026-12-04T10:00:00Z"}
}
EOF
}
apps_reset
RUNA=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
ensure_apps_json_api_access() { :; }
log_action() { :; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }   # plain, and whole: as the vault writes
source "$CIPI_LIB/app.sh"
_sync_node_build_script() { echo "BUILD-SCRIPT $1"; }
_create_deployer_config_for_app() { echo "RECIPE $1"; }
_app_webhook_endpoint_again() { :; }
EOF
)
G() { NODE_STATE_DIR="${TMP}/nstate" PATH="${B}:${PATH}" bash -c "${RUNA}"$'\n'"$1" G "${@:2}" 2>&1; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
o=$(G 'app_edit gopher --scheduler=on --queue=off')
[[ "$o" == *"Queue worker → off"*"Scheduler → on (schedule:run every minute)"*"RECIPE gopher"*"cipi node restart gopher"* && "$(J '.gopher | "\(.go_queue) \(.go_scheduler)"')" == "false true" && "$(J '.gopher | has("rust_queue") or has("rust_scheduler")')" == "false" ]] \
    && pass "cipi app edit --queue=off --scheduler=on: go_queue and go_scheduler in the entry, the recipe written again" || fail "edit queue/scheduler: ${o} $(J '.gopher')"
grep -q '# Laravel Go scheduler' "$F/crontab" && grep -q '^\* \* \* \* \* cd /home/gopher/current && ./bin/app schedule:run >> /dev/null 2>&1; s=\$?; echo .* > /home/gopher/logs/.schedule-last$' "$F/crontab" && pass "…the crontab has schedule:run" || fail "edit crontab: $(cat "$F/crontab")"
jq -e '.framework == "laravel-go" and .queue == false' "${TMP}/nstate/gopher.json" >/dev/null && pass "…the state file the switch reads follows" || fail "edit state: $(cat "${TMP}/nstate/gopher.json")"
mkdir -p "${TMP}/eh/gopher/shared"; printf 'APP_NAME=gopher\nINERTIA_SSR=false\n' > "${TMP}/eh/gopher/shared/.env"
GE_() { G 'eval "$(declare -f app_edit | sed "s|/home/|'"${TMP}"'/eh/|g")"; '"$1"; }
o=$(GE_ 'app_edit gopher --ssr=on'); rc=$?
[[ $rc -eq 0 && "$o" == *"Inertia SSR → on (node bootstrap/ssr/app.js, INERTIA_SSR=true, INERTIA_SSR_URL=http://127.0.0.1:13800)"* && "$(J '.gopher | "\(.go_ssr) \(.go_ssr_port) \(.node_build)"')" == "true 13800 npm run build:ssr" \
    && "$(J '.rusty | "\(.rust_ssr) \(.node_build)"')" == "true npm run build:ssr" ]] \
    && pass "cipi app edit --ssr=on while a Laravel Rust app has Inertia SSR: on, with a port of its own — the Laravel Rust app keeps Inertia's, and its SSR" || fail "ssr beside rust: rc=${rc} ${o} $(J '.gopher')"
grep -qx 'INERTIA_SSR=true' "${TMP}/eh/gopher/shared/.env" && grep -qx 'INERTIA_SSR_URL=http://127.0.0.1:13800' "${TMP}/eh/gopher/shared/.env" && grep -qx 'APP_NAME=gopher' "${TMP}/eh/gopher/shared/.env" \
    && pass "…the app's .env says where its SSR server is (INERTIA_SSR_URL), and nothing else of it changed" || fail "ssr env file: $(cat "${TMP}/eh/gopher/shared/.env")"
jq -e '.ssr == true and .ssr_port == "13800"' "${TMP}/nstate/gopher.json" >/dev/null && pass "…the state file the switch reads has the port" || fail "ssr state: $(cat "${TMP}/nstate/gopher.json")"
jq '.gopher2 = (.gopher | .user = "gopher2" | del(.go_ssr, .go_ssr_port) | .node_ports = [3110,3111] | .node_build = "npm run build")' "${TMP}/cfg/apps.json" > "${TMP}/cfg/apps.n" && mv "${TMP}/cfg/apps.n" "${TMP}/cfg/apps.json"
o=$(GE_ 'app_edit gopher2 --ssr=on'); rc=$?
[[ $rc -eq 0 && "$(J '.gopher2 | "\(.go_ssr) \(.go_ssr_port)"')" == "true 13801" && "$(J '.gopher.go_ssr_port')" == "13800" ]] \
    && pass "a second Laravel Go app with SSR on: the next port — any number of them, none in another's way" || fail "second go ssr: rc=${rc} ${o} $(J '.gopher2')"
o=$(GE_ 'app_edit gopher --ssr=off'); [[ "$(J '.gopher | "\(.go_ssr) \(.node_build) \(.go_ssr_port)"')" == "false npm run build 13800" ]] && grep -qx 'INERTIA_SSR=false' "${TMP}/eh/gopher/shared/.env" \
    && pass "--ssr=off: off, the plain build again; the port stays the app's for the next time" || fail "ssr off: ${o} $(J '.gopher')"
o=$(GE_ 'app_edit gopher --ssr=on'); [[ "$(J '.gopher.go_ssr_port')" == "13800" ]] && pass "…on again: the same port" || fail "ssr on again: $(J '.gopher.go_ssr_port')"
jq '.rusty2 = (.rusty | .user = "rusty2" | del(.rust_ssr) | .node_ports = [3120,3121])' "${TMP}/cfg/apps.json" > "${TMP}/cfg/apps.n" && mv "${TMP}/cfg/apps.n" "${TMP}/cfg/apps.json"
o=$(GE_ 'app_edit rusty2 --ssr=on'); rc=$?
[[ $rc -ne 0 && "$o" == *"Inertia SSR is on for 'rusty'"*"127.0.0.1:13714"*"cipi app edit rusty --ssr=off"* ]] && pass "a second Laravel Rust app is still refused, as before: that framework has no setting for another address" || fail "second rust ssr: rc=${rc} ${o}"
GE_ 'app_edit rusty --ssr=off' >/dev/null; o=$(GE_ 'app_edit rusty2 --ssr=on'); rc=$?
[[ $rc -eq 0 && "$(J '.rusty2.rust_ssr')" == "true" && "$(J '.rusty2 | has("go_ssr_port")')" == "false" ]] && pass "…and takes it once the first gives it up — with two Laravel Go apps rendering on the server: they are not in its way" || fail "rust ssr beside go: rc=${rc} ${o}"
apps_reset
# --go-main
o=$(G 'app_edit gopher --go-main=./cmd/server')
[[ "$o" == *"Main package → ./cmd/server"*"RECIPE gopher"*"Takes effect on the next deploy"* && "$(J '.gopher.go_main')" == "./cmd/server" ]] && pass "cipi app edit --go-main=./cmd/server: in the entry, the recipe written again" || fail "go-main: ${o}"
for bad in '../x' './a/../b' '/etc' 'cmd/server' './cmd/server/' './a b' './a;b' './a//b' './$x'; do
    o=$(G 'app_edit gopher "--go-main=$1"' "$bad"); rc=$?
    [[ $rc -ne 0 && "$o" == *"--go-main is a directory of the repository"* && "$(J '.gopher.go_main')" == "./cmd/server" ]] || fail "go-main accepted: ${bad} → ${o}"
done
pass "…a path that leaves the repository, is absolute, or has anything a shell would read: refused"
o=$(G 'app_edit gopher --go-main=.'); [[ "$o" == *"Main package → . (the repository root)"* && "$(J '.gopher | has("go_main")')" == "false" ]] && pass "--go-main=. : the repository root again" || fail "go-main root: ${o}"
o=$(G 'app_edit rusty --go-main=./cmd/x'); rc=$?
[[ $rc -ne 0 && "$o" == *"--go-main is for Laravel Go apps: 'rusty' is a Laravel Rust app"* ]] && pass "--go-main on a Laravel Rust app: refused (its binary is a target of Cargo.toml)" || fail "go-main on rust: ${o}"
o=$(G 'app_edit gopher --rust-bin=server'); rc=$?
[[ $rc -ne 0 && "$o" == *"--rust-bin is for Laravel Rust apps: 'gopher' is a Laravel Go app"*"--go-main"* && "$(J '.gopher.rust_bin // "unset"')" == "unset" ]] && pass "--rust-bin on a Laravel Go app: refused (its binary is a main package of the repository: --go-main)" || fail "rust-bin on go: ${o}"
o=$(G 'app_edit front --queue=on'); rc=$?
[[ $rc -ne 0 && "$o" == *"--queue, --scheduler and --ssr are for Laravel Rust and Laravel Go apps"* ]] && pass "--queue on a Node app: refused" || fail "queue on node: ${o}"
o=$(G 'app_edit gopher --start="node x"'); rc=$?
[[ $rc -ne 0 && "$o" == *"'gopher' is a Laravel Go app: --node, --start and --output do not apply"*"--queue, --scheduler, --ssr and --go-main"* ]] && pass "--start on a Laravel Go app: refused, with what it takes" || fail "start on go: ${o}"
o=$(G 'app_edit rusty --rust-bin=server'); [[ "$o" == *"Binary → server"* && "$(J '.rusty.rust_bin')" == "server" ]] && pass "a Laravel Rust app still takes --rust-bin" || fail "rust-bin on rust: ${o}"
apps_reset
o=$(G 'app_show gopher')
[[ "$o" == *"Type           Laravel Go (compiled on deploy, blue/green; experimental)"*"Queue worker   on (queue:work)"*"Scheduler      off"*"Inertia SSR    off"*"Reverb         off"* ]] && pass "cipi app show: the type, the worker, the scheduler, SSR and Reverb" || fail "show: ${o:0:400}"
o=$(G 'app_list')
grep -qE '^ +[^ ]+ +gopher +gopher\.example\.com +8\.5 +go +2026-12-04' <<< "$o" && grep -qE ' rusty .* rust ' <<< "$o" && grep -qE ' front .* node-ssr ' <<< "$o" && grep -qE ' shop .* fpm ' <<< "$o" \
    && pass "cipi app list: runtime go (rust, node-ssr and fpm for the others)" || fail "list: ${o}"
j=$(G 'app_deploy_config gopher --json')
jq -e '. == {"app":"gopher","runtime":"node","framework":"laravel-go","keep_releases":5,"migrate":true,"predeploy_snapshot":false,"build_timeout":1800,"step_timeout":300}' <<< "$j" >/dev/null \
    && jq -e '.framework == "laravel-rust"' <<< "$(G 'app_deploy_config rusty --json')" >/dev/null && pass "cipi app deploy-config --json: framework laravel-go, migrate, the clocks (a Laravel Rust app says laravel-rust, as before)" || fail "deploy-config json: ${j}"
o=$(G 'app_deploy_config gopher')
[[ "$o" == *"Deploy config — gopher (Laravel Go app)"*"bin/app migrate --force, before the switch"*"frontend build and go build, each"* && "$(G 'app_deploy_config rusty')" == *"(Laravel Rust app)"*"frontend build and cargo build, each"* ]] \
    && pass "…the text says go build for it, cargo build for a Laravel Rust app" || fail "deploy-config text: ${o}"
o=$(G 'app_deploy_config gopher --optimize'); rc=$?
[[ $rc -ne 0 && "$o" == *"'gopher' is a Laravel Go app: its recipe has no artisan hooks"* ]] && pass "…an artisan hook on it: refused under its own name" || fail "deploy-config refused: ${o}"
o=$(G 'app_deploy_config gopher --no-migrate --keep-releases=3 --build-timeout=900')
[[ "$o" == *"RECIPE gopher"* && "$(J '.gopher | "\(.deploy_migrate) \(.keep_releases)"')" == "false 3" ]] && jq -e '.migrate == false and .keep_releases == 3 and .build_timeout == 900' <<< "$(G 'app_deploy_config gopher --json')" >/dev/null \
    && pass "…--no-migrate, --keep-releases and --build-timeout are taken" || fail "deploy-config set: ${o}"
apps_reset
[[ "$(G 'app_log_types gopher | paste -sd" " -')" == "go nginx worker deploy" && "$(G '_app_log_own_type gopher')" == "go" ]] \
    && [[ "$(G '_app_log_own_patterns gopher | paste -sd" " -')" == "/home/gopher/logs/node-*.log /home/gopher/shared/storage/logs/*.log" ]] \
    && pass "cipi app logs: its own type is go — the process's output and storage/logs — with nginx, worker and deploy (no php: its pool is the webhook's)" || fail "log types: $(G 'app_log_types gopher | paste -sd" " -')"
[[ "$(G '_app_log_patterns gopher go && printf "%s\n" "${APP_LOG_PATTERNS[@]}" | paste -sd" " -')" == "/home/gopher/logs/node-*.log /home/gopher/shared/storage/logs/*.log" ]] && pass "…--type=go on it" || fail "--type=go"
o=$(G '_app_log_patterns rusty go || echo "REFUSED ${APP_LOG_ERROR}"'); [[ "$o" == *REFUSED* ]] && pass "…--type=go on a Laravel Rust app: refused" || fail "--type=go on rust: ${o}"
[[ "$(G '_app_run_suggested "$(app_kind gopher)" | paste -sd"|" -')" == "npm ci|npm run build|ls -al bin|du -sh ." ]] && jq -e '.type == "laravel-go"' <<< "$(G '_app_run_commands_for_json gopher')" >/dev/null \
    && pass "cipi app run --commands: what is worth running in a release of it" || fail "run suggestions"
o=$(G 'app_artisan gopher migrate:status'); [[ "$o" == *"'gopher' has no release yet: cipi deploy gopher"* ]] && pass "cipi app artisan before the first deploy: said" || fail "artisan no release: ${o}"
grep -q '(cd "/home/${app}/current" && sudo -u "$app" "/home/${app}/current/bin/app" "$@")' <<< "$(fn app.sh app_artisan)" && grep -q 'if \[\[ -n "$(app_binary_kind "$app")" \]\]; then' <<< "$(fn app.sh app_artisan)" \
    && pass "…after it: the binary's command, from the live release, as the app — for the two kinds" || fail "artisan"
o=$(G 'source "$CIPI_LIB/worker.sh"; _worker_add gopher'); [[ "$o" == *"'gopher' is a Laravel Go app: its worker is the app's own binary — cipi app edit gopher --queue=on"* ]] && pass "cipi worker add on it: refused, with where its worker is" || fail "worker add: ${o}"
r=$(fn app.sh _app_reverb_enable); d=$(fn app.sh _app_reverb_disable)
grep -q 'Reverb is only for Laravel, Laravel Rust and Laravel Go apps' <<< "$r" && grep -q 'bin_kind=$(app_binary_kind "$app")' <<< "$r" && grep -q '_node_state_write "$app"' <<< "$r" && grep -q 'local development' <<< "$r" \
    && grep -q 'The server starts beside the app with the next deploy — or now: cipi node restart ${app}' <<< "$r" && grep -q '_node_state_write "$app"' <<< "$d" && grep -q '_node_switch "$app" current' <<< "$d" \
    && pass "cipi app reverb on a Laravel Go app: the binary's own server beside the slots (reverb:start is in every binary: nothing to add to the build); disable restarts the app without it" || fail "reverb go"
grep -q 'if \[\[ -n "$(app_binary_kind "$app")" \]\] && declare -f _nginx_reverb_location_block' "${LIB}/node.sh" && pass "…its vhost sends /app and /apps to the Reverb port, as a Laravel Rust app's does" || fail "reverb vhost"
grep -q 'if \[\[ -n "$(app_binary_kind "$app")" && -e "/home/${app}/current" \]\]; then' <<< "$(fn app.sh app_edit)" && pass "a new domain restarts it on the idle slot: it answers for the host of APP_URL only" || fail "domain restart"

echo "--- Inertia SSR: a port for each Laravel Go app; Inertia's own for the one Laravel Rust app"
echo '{"blog":{"node_framework":"laravel-go","go_ssr":true,"go_ssr_port":13800},"rusty":{"node_framework":"laravel-rust"},"api":{"node_framework":"laravel-go","go_ssr_port":13802},"old":{"node_framework":"laravel-go","go_ssr":true}}' > "$F/apps.json"
[[ "$(GSL 'go_ssr_allocate_port')" == "13801" ]] && pass "the port of a new SSR server: the first one free in 13800–13899 (an app's port stays its own while SSR is off)" || fail "allocate: $(GSL 'go_ssr_allocate_port')"
[[ "$(GSL 'go_ssr_url 13801')" == "http://127.0.0.1:13801" ]] && pass "…its address, as INERTIA_SSR_URL takes it" || fail "ssr url"
[[ -z "$(GSL 'rust_ssr_holder')" && -z "$(GSL 'rust_ssr_holder rusty')" ]] && pass "Laravel Go apps with SSR on do not hold the port a Laravel Rust app needs" || fail "rust holder sees go: $(GSL 'rust_ssr_holder')"
echo '{"blog":{"node_framework":"laravel-go","go_ssr":true,"go_ssr_port":13800},"rusty":{"node_framework":"laravel-rust","rust_ssr":true},"crab":{"node_framework":"laravel-rust"}}' > "$F/apps.json"
[[ "$(GSL 'rust_ssr_holder crab')" == "rusty" && -z "$(GSL 'rust_ssr_holder rusty')" ]] && pass "…a Laravel Rust app with SSR on still does, for another Laravel Rust app" || fail "rust holder: $(GSL 'rust_ssr_holder crab')"
! grep -q 'go_ssr' "${LIB}/rust.sh" && cmp -s "${LIB}/rust.sh" <(git -C "$ROOT" show f3027fe:lib/rust.sh 2>/dev/null) 2>/dev/null \
    && pass "lib/rust.sh is the file the previous version shipped: nothing of a Laravel Rust app changed" \
    || { ! grep -q 'go_ssr' "${LIB}/rust.sh" && pass "lib/rust.sh knows nothing of Laravel Go's SSR (not a git checkout: not compared with the previous version)" || fail "rust.sh changed"; }
! grep -q 'go_ssr_holder\|go_ssr_taken_msg' "${LIB}"/*.sh "${ROOT}/cipi" && pass "the one-app-of-the-two-kinds rule is gone from the code" || fail "holder left: $(grep -ln 'go_ssr_holder' "${LIB}"/*.sh)"
# The preload: Node, a server that listens the way Inertia's does.
if command -v node >/dev/null 2>&1; then
    PL="${LIB}/cipi-ssr-port.cjs"; ST="${TMP}/ssrt"; mkdir -p "$ST"
    cat > "$ST/obj.mjs" <<'JS'
import { createServer } from 'node:http';
const server = createServer((req, res) => res.end('ok'));
server.listen({ port: 13714, host: '0.0.0.0' }, () => { const a = server.address(); console.log(a.address + ':' + a.port); server.close(); });
JS
    cat > "$ST/num.cjs" <<'JS'
const server = require('http').createServer((req, res) => res.end('ok'));
server.listen(13714, () => { const a = server.address(); console.log(a.address + ':' + a.port); server.close(); });
JS
    cat > "$ST/numhost.cjs" <<'JS'
const server = require('http').createServer((req, res) => res.end('ok'));
server.listen('13714', '0.0.0.0', 511, () => { const a = server.address(); console.log(a.address + ':' + a.port); server.close(); });
JS
    cat > "$ST/sock.cjs" <<'JS'
const server = require('net').createServer();
server.listen({ path: process.argv[2] }, () => { console.log(server.address()); server.close(); });
JS
    SP=$(( 13800 + RANDOM % 90 ))
    [[ "$(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/obj.mjs" 2>&1)" == "127.0.0.1:${SP}" ]] \
        && pass "the preload: a server that listens as Inertia's does — { port: 13714, host: '0.0.0.0' } — is on 127.0.0.1 and the app's port" || fail "preload obj: $(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/obj.mjs" 2>&1)"
    [[ "$(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/num.cjs" 2>&1)" == "127.0.0.1:${SP}" && "$(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/numhost.cjs" 2>&1)" == "127.0.0.1:${SP}" ]] \
        && pass "…listen(port) and listen(port, host, backlog) the same" || fail "preload num: $(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/num.cjs" 2>&1) $(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/numhost.cjs" 2>&1)"
    [[ "$(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/sock.cjs" "$ST/s.sock" 2>&1)" == "$ST/s.sock" ]] && pass "…a Unix socket is left where it is" || fail "preload sock: $(CIPI_SSR_PORT=$SP node --require "$PL" "$ST/sock.cjs" "$ST/s.sock" 2>&1)"
    o=$(sed 's/13714/0/' "$ST/obj.mjs" > "$ST/free.mjs"; for v in "" abc 80 70000 13800.5; do CIPI_SSR_PORT="$v" node --require "$PL" "$ST/free.mjs" 2>&1 | cut -d: -f1; done | paste -sd' ' -)
    [[ "$o" == "0.0.0.0 0.0.0.0 0.0.0.0 0.0.0.0 0.0.0.0" ]] && pass "…without a port, or with something that is not one (abc, 80, 70000): nothing is changed" || fail "preload no-op: ${o}"
else
    pass "(no node here: the preload not run)"
fi
grep -q 'install -m 644 cipi-install/lib/cipi-ssr-port.cjs /usr/local/share/cipi/ssr-port.cjs' "${ROOT}/setup.sh" && grep -q 'install -o root -g root -m 644 "${tmp}/lib/cipi-ssr-port.cjs" /usr/local/share/cipi/ssr-port.cjs' "${LIB}/self-update.sh" \
    && grep -q '^SSR_PRELOAD="/usr/local/share/cipi/ssr-port.cjs"$' "${LIB}/cipi-node-switch.sh" && pass "the preload is installed by the installer and by an update, root's, where the switch looks for it" || fail "preload install"

# ══ sync, previews ═══════════════════════════════════════════
echo "--- cipi sync and cipi preview"
SY() { PATH="${B}:${PATH}" bash -c "${RUNA}"$'\n''source "$CIPI_LIB/sync.sh"'$'\n'"$1" S "${@:2}" 2>&1; }
GE='{"user":"gopher","domain":"g.test","php":"8.5","custom":true,"runtime":"node","node_framework":"laravel-go","node_version":"24","node_build":"npm run build:ssr","node_health":"/healthz","go_queue":true,"go_scheduler":false,"go_ssr":true,"env":"staging","databases":[{"name":"gopher","engine":"pgsql"}]}'
[[ "$(SY '_sync_typed_kind "$1"' "$GE")" == "go" && "$(SY '_sync_typed_kind "$1"' '{"node_framework":"laravel-rust"}')" == "rust" && -z "$(SY '_sync_typed_kind "$1"' '{"runtime":"node","node_framework":"next"}')" ]] \
    && pass "cipi sync: a Laravel Go app is one of the typed apps (a plain Node app is still left out)" || fail "sync kind: $(SY '_sync_typed_kind "$1"' "$GE")"
o=$(SY '_sync_typed_create_args "$1" go g.test https://github.com/a/b.git main 8.5' "$GE")
ok=1; for want in --user=gopher --domain=g.test --repository=https://github.com/a/b.git --branch=main --php=8.5 --env=staging --db=gopher --engine=pgsql --go --no-scheduler --ssr --node-version=24 '--build=npm run build:ssr' --health-path=/healthz; do grep -qxF -- "$want" <<< "$o" || { ok=0; fail "sync create lacks ${want}"; }; done
[[ $ok -eq 1 ]] && ! grep -qxF -- '--no-queue' <<< "$o" && ! grep -q -- '--rust\|--docroot' <<< "$o" && pass "…imported with the same create: --go, its database and engine, worker and scheduler as they were, Node, build, health path" || fail "sync create args: ${o}"
grep -qxF -- '--no-db' <<< "$(SY '_sync_typed_create_args "$1" go g.test r main 8.5' '{"user":"gopher","node_framework":"laravel-go","go_queue":true,"go_scheduler":true}')" && pass "…an app without a database: --no-db" || fail "sync no db"
[[ "$(SY '_sync_typed_env_keys go')" == "DATABASE_URL" ]] && pass "…the .env keeps this server's DATABASE_URL" || fail "sync env keys"
grep -q 'go_crontab_write "$app" "$php_ver" ;;' "${LIB}/sync.sh" && grep -q 'source "${CIPI_LIB}/node.sh"; source "${CIPI_LIB}/go.sh"' "${LIB}/sync.sh" && grep -q 'if go_port=$(go_ssr_port_ensure "$app"); then' "${LIB}/sync.sh" && grep -q '_env_set_or_add "${home}/shared/.env" INERTIA_SSR_URL "$(go_ssr_url "$go_port")"' "${LIB}/sync.sh" \
    && grep -q '"node_ports", "go_ssr_port", "valkey_port"' "${LIB}/sync.sh" && grep -q 'if ($cur | has("go_ssr_port")) then . else del(.go_ssr_port) end' "${LIB}/sync.sh" \
    && grep -q '( "$kind" == "rust" || "$kind" == "go" )' "${LIB}/sync.sh" && pass "…its state file, webhook, crontab and storage put back; Inertia SSR arrives on, on a port of this server (the source's is not carried), with its address in .env" || fail "sync overlay"
o=$(SY '_sync_typed_create_args "$1" go g.test r main 8.5' '{"user":"gopher","node_framework":"laravel-go","go_queue":true,"go_scheduler":true,"go_main":"./cmd/server"}')
grep -qxF -- '--go-main=./cmd/server' <<< "$o" && ! grep -qxF -- '--ssr' <<< "$o" && pass "…its main package comes with it; no --ssr for an app that had it off" || fail "sync go-main: ${o}"
! grep -q -- '--go-main' <<< "$(SY '_sync_typed_create_args "$1" go g.test r main 8.5' '{"user":"gopher","node_framework":"laravel-go","go_main":"../../etc"}')" && pass "…a main package that is not a directory of the repository is not passed on" || fail "sync bad go-main"
RUNP="${RUNA}"$'\nsource "$CIPI_LIB/git.sh"\nsource "$CIPI_LIB/server-domain.sh"\nsource "$CIPI_LIB/preview.sh"\n'
P() { PATH="${B}:${PATH}" bash -c "${RUNP}"$'\n'"$1" P "${@:2}" 2>&1; }
echo '{"server_domain":"cipi.example.com"}' > "${TMP}/cfg/server.json"
pa() { P '_preview_create_args "$1" pv123 "$1-x-ab12c.cipi.example.com" feature/x "${2:-empty}" && printf "%s\n" "${PREVIEW_ARGS[@]}"' "$@"; }
o=$(pa gopher); ok=1
for want in --go --user=pv123 --domain=gopher-x-ab12c.cipi.example.com --repository=https://github.com/laravel/go.git --branch=feature/x --public --health-path=/up --node-version=24 '--build=npm run build' --no-scheduler --engine=pgsql; do grep -qxF -- "$want" <<< "$o" || { ok=0; fail "go preview lacks ${want}"; }; done
[[ $ok -eq 1 ]] && ! grep -qxF -- '--no-queue' <<< "$o" && ! grep -qxF -- '--rust' <<< "$o" && pass "cipi preview: a Laravel Go app's preview is a Laravel Go app — queue and scheduler as the app has them, its engine, its Node" || fail "go preview args: ${o}"
! grep -qxF -- '--ssr' <<< "$o" && ! grep -q -- '--go-main' <<< "$o" && pass "…no --ssr and no --go-main for an app that has neither" || fail "preview extras: ${o}"
jq '.gopher.go_ssr = true | .gopher.go_ssr_port = 13800 | .gopher.go_main = "./cmd/server"' "${TMP}/cfg/apps.json" > "${TMP}/cfg/apps.n" && mv "${TMP}/cfg/apps.n" "${TMP}/cfg/apps.json"
o=$(pa gopher); grep -qxF -- '--ssr' <<< "$o" && grep -qxF -- '--go-main=./cmd/server' <<< "$o" && pass "…an app that renders on the server, from ./cmd/server: so does its preview, on a port of its own" || fail "preview ssr/main: ${o}"
apps_reset
grep -qxF -- '--no-db' <<< "$(pa gopher none)" && pass "…--db=none: no database is made" || fail "preview db none"
grep -qxF -- '--rust' <<< "$(pa rusty)" && ! grep -qxF -- '--go' <<< "$(pa rusty)" && pass "…a Laravel Rust app's is still a Laravel Rust app" || fail "rust preview: $(pa rusty)"

# ══ the command ══════════════════════════════════════════════
echo "--- the command, its help, completion, the panel"
C="${TMP}/c"; mkdir -p "${C}/cfg" "${C}/log"; cp -r "${LIB}" "${C}/lib"; echo 5.25.0 > "${C}/cfg/version"; cp "${TMP}/cfg/apps.json" "${C}/cfg/apps.json"
sed -e "s#/opt/cipi/lib#${C}/lib#; s#\"/etc/cipi\"#\"${C}/cfg\"#; s#\"/var/log/cipi\"#\"${C}/log\"#" "${ROOT}/cipi" > "${C}/cipi"
if [[ "$(id -u)" -eq 0 ]]; then
    j=$(CIPI_GO_ROOT="${TMP}/nogo" PATH="${B}:${PATH}" bash "${C}/cipi" go status --json 2>&1)
    jq -e '.installed == false and .min_version == "1.27" and (.apps | map(.app)) == ["gopher"] and .apps[0].queue == true' <<< "$j" >/dev/null && pass "cipi go status --json, through the cipi script itself: not installed, the Laravel Go app listed" || fail "cipi go status: ${j}"
    o=$(CIPI_GO_ROOT="${TMP}/nogo" PATH="${B}:${PATH}" bash "${C}/cipi" go bogus 2>&1); [[ "$o" == *"Unknown: bogus"*"status install update remove clean"* ]] && pass "cipi go <unknown>: the subcommands it has" || fail "cipi go bogus: ${o}"
    o=$(CIPI_GO_ROOT="${TMP}/nogo" PATH="${B}:${PATH}" bash "${C}/cipi" go clean 2>&1); [[ "$o" == *"Usage: cipi go clean <app>"* ]] && pass "cipi go clean without an app: its usage" || fail "cipi go clean: ${o}"
else
    pass "(not root: the cipi script not run)"
fi
plain() { sed 's/\x1b\[[0-9;]*m//g'; }   # the help is coloured: read without the colours
o=$(PATH="${B}:${PATH}" bash "${C}/cipi" help go 2>&1 | plain)
[[ "$o" == *"cipi app create --go"*"cipi go status"*"cipi go install"*"cipi go update"*"cipi go remove"*"cipi go clean <app>"*"cipi app reverb enable <app>"*"cipi app artisan <app> <cmd>"* && "$o" == *"m.Proxies"*"experimental"* ]] \
    && pass "cipi help go: create and its flags, the toolchain commands, Reverb, artisan, the deploy in words, the proxy to trust" || fail "help go: ${o:0:400}"
[[ "$(PATH="${B}:${PATH}" bash "${C}/cipi" help golang 2>&1 | plain)" == "$o" && "$(PATH="${B}:${PATH}" bash "${C}/cipi" help laravel-go 2>&1 | plain)" == "$o" ]] && pass "…also as cipi help golang and cipi help laravel-go" || fail "help aliases"
o=$(PATH="${B}:${PATH}" bash "${C}/cipi" help app 2>&1 | plain); [[ "$o" == *"cipi app create --go"*"See: cipi help go"* && "$o" == *"laravel, symfony, wordpress, node, rust, go"* ]] && pass "cipi help app names it, and the go log type" || fail "help app"
o=$(PATH="${B}:${PATH}" bash "${C}/cipi" help 2>&1 | plain)
grep -qE '^ +go status +The server' <<< "$o" && grep -qE '^ +go clean ' <<< "$o" && grep -qE '^ +app create --go +Laravel Go \(beta\)' <<< "$o" && pass "cipi help — the list of commands — has them" || fail "help index: $(grep -n ' go ' <<< "$o" | head -3)"
grep -q 'go)         _maybe_cmd_help go "$@";         require_root; source "${CIPI_LIB}/go.sh";          go_command "$@" ;;' "${ROOT}/cipi" && pass "cipi go is a command, root's" || fail "dispatch"
cp=$(cat "${LIB}/completion.sh")
grep -q 'use node rust go alias' <<< "$cp" && grep -q -- '--go --go-main= --rust --no-queue --no-scheduler --ssr' <<< "$cp" && grep -q 'sub="status install update remove clean"' <<< "$(grep -A3 '^        go)$' <<< "$cp")" \
    && pass "completion: the command, its subcommands, --go on app create" || fail "completion"
su=$(cat "${LIB}/cipi-api-sudoers.sh")
grep -q '/usr/local/bin/cipi go status --json, \\' <<< "$su" && grep -q '/usr/local/bin/cipi go install, \\' <<< "$su" && grep -q '/usr/local/bin/cipi go update, \\' <<< "$su" && grep -q '/usr/local/bin/cipi go clean \*, \\' <<< "$su" \
    && ! grep -q 'cipi go remove' <<< "$su" && pass "the panel may read the status, install, update and clean — not remove, as for Rust" || fail "sudoers"
grep -q 'cipi rust remove' <<< "$su" && fail "sudoers: rust remove is there, go's is not" || true
grep -q -- '--go --user=fast --domain=fast.example.com' "${ROOT}/README.md" && grep -q '\*\*Laravel Go\*\* <sub>beta</sub>' "${ROOT}/README.md" && pass "README: the command and the type" || fail "README"

# ══ what is not there ════════════════════════════════════════
[[ -f "${LIB}/deployer/go.php" && -f "${LIB}/go.sh" ]] && grep -q 'cp "${tmp}"/lib/\*.sh /opt/cipi/lib/' "${LIB}/self-update.sh" && grep -q 'cp -r "${tmp}/lib/deployer" /opt/cipi/lib/' "${LIB}/self-update.sh" \
    && grep -q 'cipi-node-switch.sh" /usr/local/bin/cipi-node-switch' "${LIB}/self-update.sh" && grep -q 'cipi-node-run.sh" /usr/local/bin/cipi-node-run' "${LIB}/self-update.sh" \
    && pass "an update brings it: lib/go.sh and the recipe with the libraries, the switch and the launcher to /usr/local/bin" || fail "self-update"
[[ ! -e "${LIB}/cipi-go-toolchain.sh" ]] && ! grep -q 'cipi-go-toolchain' "${LIB}/app.sh" "${ROOT}/setup.sh" "${LIB}/self-update.sh" \
    && pass "no helper of root's for a toolchain a go.mod asks for: the go command gets it itself, as the app, in the app's cache" || fail "toolchain helper"
[[ ! -e "${LIB}/migrations/5.25.0.sh" ]] && pass "no migration: a server without Laravel Go apps is exactly as it was" || fail "a migration 5.25.0 exists"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
