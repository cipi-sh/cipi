#!/bin/bash
# 5.23.1: a Laravel Rust app and the driver of its database.
#  The report: the first deploy of Laravel's skeleton (laravel/rust) on a
#  server whose databases are MariaDB compiled for ten minutes and ended at
#  "database connection `postgres` uses an unsupported or disabled driver" —
#  the driver is a Cargo feature of laravel-rust, the skeleton enables
#  database-postgres alone, and DATABASE_URL was mariadb://.
#  - rust:driver (lib/deployer/rust.php): the features cargo resolves for the
#    build (cargo metadata), not what Cargo.toml seems to say; a lock that is
#    committed is not touched, one that is not is not left behind; where cargo
#    cannot say, a warning. What it does with a driver that is missing changed
#    in 5.23.3 — it stopped the deploy before the build; it now adds the
#    driver to the build, and stops where cargo cannot (verify-5.23.3.sh) —
#    and the checks here say what happens today. Run for real through a Deployer of
#    twenty lines, with this machine's cargo, on a crate that depends on a
#    local "laravel-rust" with the framework's feature names (skipped without
#    cargo or php);
#  - deployer_rust_driver_ensure_hook and migration 5.23.1: the same lines
#    appended to a deploy.php written before, once; a file edited by hand
#    left as it is;
#  - the engine of a new Laravel Rust app with no --engine: PostgreSQL where
#    it is installed; what the create summary says on MariaDB;
#  - a deploy the Git host refused ("Permission denied (publickey)"): the key
#    to add, said under "Deploy failed".
# sudo and id are stubs. Run from repo root: bash tests/verify-5.23.1.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.23.1 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.23.1 "$v" | sort -V | head -1)" == 5.23.1 ]] && pass "version.md >= 5.23.1" || fail "version.md"
grep -q '^## \[5.23.1\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.23.1" || fail "CHANGELOG"
for f in common.sh app.sh rust.sh deploy.sh migrations/5.23.1.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "${LIB}/$1"; }

B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/log"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
chmod +x "${B}/sudo"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\n')
AH="${TMP}/ah"; mkdir -p "$AH"
hlp=$(for f in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir; do fn common.sh "$f"; done | sed "s#/home/#${AH}/#g")
recipe_t() {   # <app> <app json> [lib] — prints the deploy.php Cipi writes for a Laravel Rust app
    local app="$1" json="$2"
    rm -rf "${AH:?}/${app}"; mkdir -p "${AH}/${app}"
    CIPI_LIB="${3:-$LIB}" PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook _node_recipe_config_write; do declare -f \$f >/dev/null || source \"\$CIPI_LIB/node.sh\"; eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template rust ${app} git@github.com:a/b.git main 8.4" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
RJ='"php":"8.4","branch":"main","custom":true,"runtime":"node","node_mode":"ssr","node_version":"24","node_framework":"laravel-rust","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101]'
# The recipe of 5.23.0, as it was released: this lib with that rust.php.
L0="${TMP}/lib-5.23.0"; mkdir -p "$L0"; cp -r "${LIB}/." "$L0/"; cp "${ROOT}/tests/fixtures/rust-recipe-5.23.0.php" "$L0/deployer/rust.php"

echo "--- the recipe"
rr=$(recipe_t blog "{${RJ}}")
[[ -n "$rr" ]] && ! grep -q '__CIPI_' <<< "$rr" && [[ "$(grep -c "^task('rust:driver'," <<< "$rr")" == 1 ]] \
    && [[ "$(grep -c '^// cipi:rust-driver ' <<< "$rr")" == 2 && "$(grep -c '^// cipi:rust-driver end$' <<< "$rr")" == 1 ]] \
    && pass "the recipe has rust:driver, between its two comments, no placeholder left" || fail "recipe: $(cat "${TMP}/recipe.err") ${rr:0:200}"
block_of() { sed -n '/^\/\/ cipi:rust-driver /,/^\/\/ cipi:rust-driver end$/p'; }
grep -qx "after('rust:config', 'rust:driver');" <<< "$(block_of <<< "$rr")" && pass "…run after rust:config — the toolchain is chosen — and so before the frontend and cargo build" || fail "after rust:config"
cfg=$(sed -n "/^task('rust:config'/,/^});/p" <<< "$rr")
! grep -q 'DATABASE_URL' <<< "$cfg" && grep -q 'rust-toolchain.toml' <<< "$cfg" && pass "rust:config no longer warns about the driver: one place says it" || fail "rust:config still reads DATABASE_URL"
grep -q "cipi db create --name=<name> --engine=pgsql --app=blog" <<< "$rr" && grep -q "cipi app env blog" <<< "$rr" && pass "the message names the app in its commands" || fail "commands of the message"
if command -v php >/dev/null 2>&1; then
    printf '%s\n' "$rr" > "${TMP}/rr.php"; php -n -l "${TMP}/rr.php" >/dev/null 2>&1 && pass "php -l" || fail "php -l"
fi

if command -v cargo >/dev/null 2>&1 && command -v php >/dev/null 2>&1 && cargo --version >/dev/null 2>&1; then
    echo "--- rust:driver, run: what cargo resolves for the build"
    RX="${TMP}/rx"; mkdir -p "$RX/shim/recipe" "$RX/tc" "$RX/fw/src"
    for t in cargo rustc; do
        real=$(rustup which "$t" 2>/dev/null || command -v "$t"); ln -s "$real" "$RX/tc/$t"
    done
    cat > "$RX/shim/recipe/common.php" <<'PHPEOF'
<?php
namespace Deployer;
class Shim { public static array $cfg = []; public static array $tasks = []; public static array $after = []; }
class Chain { function set($k, $v) { Shim::$cfg[$k] = $v; return $this; } }
function set($k, $v) { Shim::$cfg[$k] = $v; }
function parse($s) { return preg_replace_callback('/\{\{\s*([\w\/.:-]+)\s*\}\}/', fn($m) => (string) get($m[1], ''), $s); }
function get($k, $d = null) { if (!array_key_exists($k, Shim::$cfg)) return $d; $v = Shim::$cfg[$k]; if ($v instanceof \Closure) $v = $v(); return is_string($v) ? parse($v) : $v; }
function host($h) { return new Chain; }
function task($n, $b = null) { Shim::$tasks[$n] = $b; return new Chain; }
function desc($d) {}
function after($a, $b) { Shim::$after[$a][] = $b; }
function before($a, $b) {}
function writeln($m) { echo strip_tags($m), "\n"; }
function warning($m) { echo "WARNING: $m\n"; }
function run($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' 2>>' . escapeshellarg(getenv('SHIM_ERR')), $out, $rc); if ($rc !== 0) throw new \RuntimeException("command failed ($rc): " . parse($c)); return trim(implode("\n", $out)); }
function test($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' >/dev/null 2>&1', $o, $rc); return $rc === 0; }
PHPEOF
    # A task, then the tasks hooked after it — as Deployer runs a flow.
    cat > "$RX/run.php" <<'PHPEOF'
<?php
namespace Deployer;
require $argv[1];
set('release_path', $argv[2]);
$todo = array_slice($argv, 3);
while ($todo) {
    $t = array_shift($todo);
    try { (Shim::$tasks[$t])(); echo "TASK-OK $t\n"; }
    catch (\Throwable $e) { echo "TASK-FAIL $t: " . $e->getMessage() . "\n"; exit(1); }
    $todo = array_merge(Shim::$after[$t] ?? [], $todo);
}
PHPEOF
    dep() {   # <recipe file> <release> <task…>
        SHIM_ERR="$RX/err" php -n -d include_path="$RX/shim" "$RX/run.php" "$@" 2>&1
    }
    # The framework, as far as cargo's features go: the names of laravel-rust 0.1.
    printf '[package]\nname = "laravel-rust"\nversion = "0.1.0"\nedition = "2021"\n\n[lib]\nname = "laravel"\n\n[features]\ndefault = ["inertia"]\ninertia = []\ndatabase = []\ndatabase-sqlite = ["database"]\ndatabase-postgres = ["database"]\ndatabase-mysql = ["database"]\nredis = []\nsqs = []\n' > "$RX/fw/Cargo.toml"
    : > "$RX/fw/src/lib.rs"
    H="${AH}/blog"; mkdir -p "$H/shared/storage" "$H/releases"
    printf '%s\n' "$rr" | sed "s#/opt/cipi/rust/bin#${RX}/tc#g" > "$RX/deploy.php"
    app_crate() {   # <release> <the laravel-rust line of [dependencies], or empty> [more Cargo.toml]
        local d="$H/releases/$1"; mkdir -p "$d/src"
        printf '[package]\nname = "laravel-rust-skeleton"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\n%s\n%s\n' "$2" "${3:-}" > "$d/Cargo.toml"
        printf 'fn main() {}\n' > "$d/src/main.rs"
    }
    env_url() { if [[ -n "$1" ]]; then printf 'APP_NAME=blog\nDATABASE_URL=%s\n' "$1"; else printf 'APP_NAME=blog\n# DATABASE_URL=\n'; fi > "$H/shared/.env"; }
    SKEL="laravel-rust = { path = \"${RX}/fw\", features = [\"database-postgres\", \"redis\", \"sqs\"] }"

    # The report, as it was: the skeleton's Cargo.toml and the database of a MariaDB server.
    app_crate 1 "$SKEL"; env_url 'mariadb://blog:P4ss@127.0.0.1:3306/blog'
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config); rc=$?
    [[ $rc -eq 0 && "$o" == *"TASK-OK rust:config"*"Database driver database-mysql — added to this build by Cipi (cargo build --features laravel-rust/database-mysql)"*"TASK-OK rust:driver"* ]] \
        && pass "Laravel's skeleton on a MariaDB database: found at rust:driver, right after rust:config — and (5.23.3) added to the build" || fail "the report: rc=${rc} ${o} $(tail -n 3 "$RX/err" 2>/dev/null)"
    [[ "$o" == *"the database of this app is MariaDB, and Cargo.toml builds laravel-rust with database-postgres"* ]] \
        && pass "…it says what the database is and what Cargo.toml builds" || fail "what is built: ${o}"
    # Where it cannot be added, the deploy stops as 5.23.1 stopped it: a workspace without a root package.
    mkdir -p "$H/releases/20/app/src"; printf 'fn main() {}\n' > "$H/releases/20/app/src/main.rs"
    printf '[workspace]\nmembers = ["app"]\nresolver = "2"\n\n[workspace.dependencies]\nlaravel-rust = { path = "%s", features = ["database-postgres"] }\n' "$RX/fw" > "$H/releases/20/Cargo.toml"
    printf '[package]\nname = "site"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\nlaravel-rust = { workspace = true }\n' > "$H/releases/20/app/Cargo.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/20" rust:config); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-OK rust:config"*"TASK-FAIL rust:driver: The database of this app is MariaDB (DATABASE_URL in ~/shared/.env)"*"laravel-rust is built with database-postgres, and MariaDB needs database-mysql."*"Stopped before the build"* ]] \
        && pass "where cargo cannot add it, the deploy stops at rust:driver, with what the binary would have and what the database needs" || fail "the stop: rc=${rc} ${o}"
    [[ "$o" == *'add "database-mysql" to the features of laravel-rust in Cargo.toml'*"use PostgreSQL"*"cipi db install pgsql"*"--engine=pgsql --app=blog"*"DATABASE_URL=postgres://<name>:<password>@127.0.0.1:5432/<name>"*"take the line out of its .env"* ]] \
        && pass "…and the three ways out: the feature, PostgreSQL, or no DATABASE_URL" || fail "ways out: ${o}"
    ! grep -q 'P4ss' <<< "$o" && pass "…without the URL: its password is not in a deploy log" || fail "the password is printed"
    [[ ! -e "$H/releases/1/Cargo.lock" ]] && pass "a repository without Cargo.lock is left without one: rust:build still tells the two apart" || fail "Cargo.lock left in the release"
    [[ ! -e "$H/releases/1/bin/app" && ! -d "$H/.cache/cipi-rust/target/release" ]] && pass "nothing was built" || fail "something was built"

    env_url 'postgres://blog:P4ss@127.0.0.1:5432/blog'
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)
    [[ "$o" == *"Database driver database-postgres"*"TASK-OK rust:driver"* ]] && pass "the same Cargo.toml on a PostgreSQL database: goes on, and says which driver" || fail "postgres: ${o}"
    env_url 'postgresql://blog:P4ss@127.0.0.1/blog'
    [[ "$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)" == *"TASK-OK rust:driver"* ]] && pass "…postgresql:// is the same driver" || fail "postgresql://"

    app_crate 2 "laravel-rust = { path = \"${RX}/fw\", features = [\"database-mysql\", \"redis\"] }"
    for u in 'mariadb://blog:x@127.0.0.1:3306/blog' 'mysql://blog:x@127.0.0.1:3306/blog'; do
        env_url "$u"; o=$(dep "$RX/deploy.php" "$H/releases/2" rust:driver)
        [[ "$o" == *"Database driver database-mysql"*"TASK-OK rust:driver"* ]] || fail "${u%%:*} with database-mysql: ${o}"
    done
    pass "database-mysql in Cargo.toml: MariaDB and MySQL go on"
    env_url 'postgres://blog:x@127.0.0.1:5432/blog'
    o=$(dep "$RX/deploy.php" "$H/releases/2" rust:driver)
    [[ "$o" == *"Database driver database-postgres — added to this build by Cipi"*"Cargo.toml builds laravel-rust with database-mysql"*"TASK-OK rust:driver"* ]] \
        && pass "the other way round (a MySQL-only build, a PostgreSQL database) is found too" || fail "mysql build on postgres: ${o}"

    # What Cargo.toml seems to say is not what is asked: a comment that names
    # the feature does not enable it, a feature of the app's own does.
    app_crate 3 "$SKEL"$'\n''# features = ["database-mysql"]'; env_url 'mariadb://blog:x@127.0.0.1:3306/blog'
    [[ "$(dep "$RX/deploy.php" "$H/releases/3" rust:driver)" == *"database-mysql — added to this build by Cipi"* ]] && pass "a comment that names database-mysql enables nothing: still found missing (cargo is asked, not grep)" || fail "comment"
    app_crate 4 "laravel-rust = { path = \"${RX}/fw\" }" $'[features]\ndefault = ["maria"]\nmaria = ["laravel-rust/database-mysql"]'
    o=$(dep "$RX/deploy.php" "$H/releases/4" rust:driver)
    [[ "$o" == *"Database driver database-mysql"*"TASK-OK rust:driver"* ]] && pass "a default feature of the app's own that turns the driver on: goes on" || fail "own feature: ${o}"
    app_crate 5 "laravel-rust = { path = \"${RX}/fw\" }" $'[features]\nmaria = ["laravel-rust/database-mysql"]'
    o=$(dep "$RX/deploy.php" "$H/releases/5" rust:driver)
    [[ "$o" == *"database-mysql — added to this build by Cipi"*"Cargo.toml builds laravel-rust with no database driver"* ]] && pass "…one that is not a default is not in the build cargo build --release makes: found missing" || fail "non-default feature: ${o}"
    mkdir -p "$H/releases/6/app/src"; printf 'fn main() {}\n' > "$H/releases/6/app/src/main.rs"
    printf '[workspace]\nmembers = ["app"]\nresolver = "2"\n\n[workspace.dependencies]\nlaravel-rust = { path = "%s", features = ["database-mysql"] }\n' "$RX/fw" > "$H/releases/6/Cargo.toml"
    printf '[package]\nname = "site"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\nlaravel-rust = { workspace = true }\n' > "$H/releases/6/app/Cargo.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/6" rust:driver)
    [[ "$o" == *"Database driver database-mysql"*"TASK-OK rust:driver"* ]] && pass "a workspace dependency: read as cargo reads it" || fail "workspace: ${o}"

    # A lock that is committed.
    app_crate 7 "$SKEL"; (cd "$H/releases/7" && PATH="$RX/tc:$PATH" CARGO_HOME="$H/.cargo" cargo generate-lockfile >/dev/null 2>&1)
    if [[ -f "$H/releases/7/Cargo.lock" ]]; then
        sum=$(md5sum < "$H/releases/7/Cargo.lock"); env_url 'postgres://blog:x@127.0.0.1:5432/blog'
        o=$(dep "$RX/deploy.php" "$H/releases/7" rust:driver)
        [[ "$o" == *"TASK-OK rust:driver"* && "$(md5sum < "$H/releases/7/Cargo.lock")" == "$sum" ]] && pass "a committed Cargo.lock is read (--locked) and left as it is" || fail "committed lock: ${o}"
        env_url 'mariadb://blog:x@127.0.0.1:3306/blog'
        [[ "$(dep "$RX/deploy.php" "$H/releases/7" rust:driver)" == *"database-mysql — added to this build by Cipi"* && "$(md5sum < "$H/releases/7/Cargo.lock")" == "$sum" ]] && pass "…and is still the repository's when a driver is missing" || fail "committed lock, driver missing"
    else
        fail "cargo generate-lockfile left no Cargo.lock"
    fi

    # Where cargo cannot say: not a stop.
    env_url 'mariadb://blog:x@127.0.0.1:3306/blog'
    app_crate 8 ""
    o=$(dep "$RX/deploy.php" "$H/releases/8" rust:driver)
    [[ "$o" == *'WARNING: DATABASE_URL in ~/shared/.env is a MariaDB database, which needs the "database-mysql" feature of laravel-rust'*"TASK-OK rust:driver"* ]] \
        && pass "no laravel-rust among the packages (cargo cannot say): a warning from what Cargo.toml names, and the deploy goes on" || fail "fallback: ${o}"
    app_crate 9 "laravel-rust = { path = \"${RX}/nowhere\", features = [\"database-postgres\"] }"
    o=$(dep "$RX/deploy.php" "$H/releases/9" rust:driver)
    [[ "$o" == *"WARNING: DATABASE_URL"*"TASK-OK rust:driver"* ]] && pass "cargo metadata fails (the build will say why): a warning, not a second error" || fail "metadata fails: ${o}"
    env_url ''
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)
    [[ "$o" == "TASK-OK rust:driver" ]] && pass "an app without DATABASE_URL (--no-db): nothing asked, nothing said" || fail "no database: ${o}"
    env_url 'sqlite://storage/app/database.sqlite?mode=rwc'
    [[ "$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)" == *"Database driver database-sqlite — added"*"the database of this app is SQLite"* ]] && pass "sqlite:// asks for database-sqlite" || fail "sqlite"
    env_url 'redis://127.0.0.1:6379'
    [[ "$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)" == "TASK-OK rust:driver" ]] && pass "a scheme that is not a database driver's: left to the app" || fail "unknown scheme"
else
    pass "(cargo or php not installed: rust:driver not run)"
fi

echo "--- a deploy.php written before"
BT="${TMP}/bt"; mkdir -p "$BT/cfg" "$BT/log"
for a in blog hand twice closed fresh web shop; do mkdir -p "$BT/home/$a/.deployer"; done
printf '%s\n' "{\"blog\":{${RJ}},\"hand\":{${RJ}},\"twice\":{${RJ}},\"closed\":{${RJ}},\"fresh\":{${RJ}},
  \"web\":{\"php\":\"8.5\",\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"next\",\"node_build\":\"npm run build\"},\"shop\":{\"php\":\"8.5\"}}" > "$BT/cfg/apps.json"
before_of() {   # <app> — the recipe 5.23.0 wrote for it
    recipe_t "$1" "{${RJ}}" "$L0"
}
before_of blog > "$BT/home/blog/.deployer/deploy.php"
before_of hand | sed "s/^task('rust:config',/task('rust:setup',/" > "$BT/home/hand/.deployer/deploy.php"
{ before_of twice; printf "task('rust:config', function () {\n    writeln('mine');\n});\n"; } > "$BT/home/twice/.deployer/deploy.php"
{ before_of closed; echo '?>'; } > "$BT/home/closed/.deployer/deploy.php"
recipe_t fresh "{${RJ}}" > "$BT/home/fresh/.deployer/deploy.php"
cp "${LIB}/deployer/node.php" "$BT/home/web/.deployer/deploy.php"; cp "${LIB}/deployer/laravel.php" "$BT/home/shop/.deployer/deploy.php"
! grep -q 'rust:driver' "$BT/home/blog/.deployer/deploy.php" && grep -q "^task('rust:config'," "$BT/home/blog/.deployer/deploy.php" && pass "a recipe from before: rust:config, and no rust:driver" || fail "the recipe 'before'"
for a in blog hand twice closed fresh web shop; do md5sum < "$BT/home/$a/.deployer/deploy.php" > "$BT/$a.sum"; done
same() { [[ "$(md5sum < "$BT/home/$1/.deployer/deploy.php")" == "$(cat "$BT/$1.sum")" ]]; }
RDH() {
    CIPI_LIB="$LIB" CIPI_CONFIG="$BT/cfg" CIPI_LOG="$BT/log" D1="$BT" bash -c 'set -uo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        source "$CIPI_LIB/common.sh" 2>/dev/null
        vault_read() { cat "$D1/cfg/apps.json"; }
        app_read() { cat -- "${2/#\/home\//$D1/home/}" 2>/dev/null; }
        app_append() { cat >> "${2/#\/home\//$D1/home/}"; }
        eval "$(declare -f deployer_rust_driver_ensure_hook | sed "s|\[\[ -f \"\$df\" \]\]|[[ -f \"\${df/#\\\\/home\\\\//\$D1/home/}\" ]]|")"
        deployer_rust_driver_ensure_hook "$1"; echo "rc=$?"' _ "$1"
}
out=$(RDH blog)
[[ "$out" == "rc=0" ]] && [[ "$(grep -c "^task('rust:driver'," "$BT/home/blog/.deployer/deploy.php")" == 1 && "$(tail -n 1 "$BT/home/blog/.deployer/deploy.php")" == "// cipi:rust-driver end" ]] \
    && pass "a Laravel Rust recipe from before gets the block, last" || fail "blog: ${out}"
[[ "$(block_of < "$BT/home/blog/.deployer/deploy.php")" == "$(block_of <<< "$rr")" ]] && ! grep -q '__CIPI_' "$BT/home/blog/.deployer/deploy.php" \
    && pass "…word for word the block of the recipe Cipi writes for that app today (its name in the commands)" || fail "blog: what was appended"
before_of blog > "$BT/blog.before"
[[ "$(head -n "$(wc -l < "$BT/blog.before")" "$BT/home/blog/.deployer/deploy.php")" == "$(cat "$BT/blog.before")" ]] && pass "…appended: nothing that was there is rewritten" || fail "blog: rewritten"
out=$(RDH blog); [[ "$out" == "rc=0" && "$(grep -c "^task('rust:driver'," "$BT/home/blog/.deployer/deploy.php")" == 1 ]] && pass "a second run adds nothing" || fail "blog twice: ${out}"
out=$(RDH hand); [[ "$out" == "rc=2" ]] && same hand && pass "a deploy.php without rust:config (edited by hand) is left as it is (2)" || fail "hand: ${out}"
out=$(RDH twice); [[ "$out" == "rc=2" ]] && same twice && pass "one that defines rust:config again is left as it is (2)" || fail "twice: ${out}"
out=$(RDH closed); [[ "$out" == "rc=1" ]] && same closed && pass "one closed with ?> is not appended to (1)" || fail "closed: ${out}"
out=$(RDH fresh); [[ "$out" == "rc=0" ]] && same fresh && pass "a recipe written today has the block: nothing to add" || fail "fresh: ${out}"
out=$(RDH web); [[ "$out" == "rc=0" ]] && same web && out=$(RDH shop) && [[ "$out" == "rc=0" ]] && same shop && pass "a Node app and a Laravel app are not Laravel Rust apps: untouched" || fail "other types: ${out}"
if [[ -n "${RX:-}" && -f "$RX/run.php" ]]; then
    sed "s#/opt/cipi/rust/bin#${RX}/tc#g; s#${BT}/home/#${AH}/#g" "$BT/home/blog/.deployer/deploy.php" > "$RX/deploy-before.php"
    php -n -l "$RX/deploy-before.php" >/dev/null 2>&1 || fail "php -l: the recipe with the block appended"
    H="${AH}/blog"; mkdir -p "$H/shared" "$H/releases/1/src"
    printf '[package]\nname = "laravel-rust-skeleton"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\n%s\n' "$SKEL" > "$H/releases/1/Cargo.toml"; printf 'fn main() {}\n' > "$H/releases/1/src/main.rs"
    printf 'DATABASE_URL=mariadb://blog:x@127.0.0.1:3306/blog\n' > "$H/shared/.env"
    o=$(dep "$RX/deploy-before.php" "$H/releases/1" rust:config)
    [[ "$o" == *"TASK-OK rust:config"*"database-mysql — added to this build by Cipi"*"TASK-OK rust:driver"* ]] && pass "…and a deploy with it finds the driver missing as one with today's recipe does" || fail "appended recipe, run: ${o}"
fi
grep -q 'deployer_rust_driver_ensure_hook "$u"' "${LIB}/migrations/5.23.1.sh" && pass "the migration calls it" || fail "migration call"

echo "--- migration 5.23.1"
MG="${TMP}/mig"; mkdir -p "$MG/cfg" "$MG/lib/migrations" "$MG/bin" "$MG/log"
for a in blog hand web shop; do mkdir -p "$MG/home/$a/.deployer"; done
printf '%s\n' "{\"blog\":{${RJ},\"node_build\":\"npm run build\"},\"hand\":{${RJ},\"node_build\":\"npm run build\"},
  \"web\":{\"php\":\"8.5\",\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"next\",\"node_build\":\"npm run build\"},\"shop\":{\"php\":\"8.5\"}}" > "$MG/cfg/apps.json"
before_of blog | sed "s#${AH}/#${MG}/home/#g" > "$MG/home/blog/.deployer/deploy.php"
cp "$BT/home/hand/.deployer/deploy.php" "$MG/home/hand/.deployer/deploy.php"
cp "${LIB}/deployer/node.php" "$MG/home/web/.deployer/deploy.php"; cp "${LIB}/deployer/laravel.php" "$MG/home/shop/.deployer/deploy.php"
for f in "${LIB}"/*.sh; do sed -e "s#/home/#${MG}/home/#g" "$f" > "$MG/lib/$(basename "$f")"; done
cp -r "${LIB}/deployer" "$MG/lib/"
sed -e "s#/home/#${MG}/home/#g" "${LIB}/migrations/5.23.1.sh" > "$MG/lib/migrations/5.23.1.sh"
cat > "$MG/bin/sudo" <<'EOF'
#!/bin/bash
while [ $# -gt 0 ] && [ "$1" != "--" ] && [ "${1#-}" != "$1" ]; do [ "$1" = "-u" ] && shift; shift; done
[ "$1" = "--" ] && shift
exec "$@"
EOF
cat > "$MG/bin/id" <<'EOF'
#!/bin/bash
case "$1" in -u) echo 0 ;; -un|-gn|-nG) echo root ;; *) exit 0 ;; esac
EOF
cat > "$MG/bin/install" <<'EOF'
#!/bin/bash
a=(); skip=
for x in "$@"; do case "$x" in -o|-g) skip=1 ;; *) if [ -n "$skip" ]; then skip=; else a+=("$x"); fi ;; esac; done
exec /usr/bin/install "${a[@]}"
EOF
chmod +x "$MG/bin/sudo" "$MG/bin/id" "$MG/bin/install"
head -c 32 /dev/urandom | base64 > "$MG/cfg/.vault_key"
for a in web shop hand; do md5sum < "$MG/home/$a/.deployer/deploy.php" > "$MG/$a.sum"; done
mig() { PATH="$MG/bin:$PATH" CIPI_LIB="$MG/lib" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" bash "$MG/lib/migrations/5.23.1.sh" 2>&1; }
out=$(mig); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.23.1 complete' <<< "$out" && pass "the migration runs" || fail "migration: rc=${rc} ${out}"
[[ "$(grep -c "^task('rust:driver'," "$MG/home/blog/.deployer/deploy.php")" == 1 ]] && grep -q '1 Laravel Rust app(s) check the database driver before the build' <<< "$out" \
    && pass "the Laravel Rust app's deploy.php has the check, and the migration says how many" || fail "migration, blog: ${out}"
grep -q 'hand: deploy.php was edited by hand' <<< "$out" && grep -q 'cipi app edit hand --build="npm run build"' <<< "$out" && [[ "$(md5sum < "$MG/home/hand/.deployer/deploy.php")" == "$(cat "$MG/hand.sum")" ]] \
    && pass "one edited by hand is named, with the command that writes it again, and not touched" || fail "migration, hand: ${out}"
[[ "$(md5sum < "$MG/home/web/.deployer/deploy.php")" == "$(cat "$MG/web.sum")" && "$(md5sum < "$MG/home/shop/.deployer/deploy.php")" == "$(cat "$MG/shop.sum")" ]] && ! grep -q 'web:\|shop:' <<< "$out" \
    && pass "apps of other types: not read, not named" || fail "migration, other types: ${out}"
out=$(mig); grep -q 'deploy.php: nothing to change' <<< "$out" && [[ "$(grep -c "^task('rust:driver'," "$MG/home/blog/.deployer/deploy.php")" == 1 ]] && pass "a second run changes nothing" || fail "migration twice: ${out}"
printf '{"shop":{"php":"8.5"}}\n' > "$MG/cfg/apps.json"
out=$(mig); grep -q 'no Laravel Rust apps' <<< "$out" && pass "a server without Laravel Rust apps: said, and nothing else" || fail "migration, none: ${out}"

echo "--- the engine of a new Laravel Rust app"
ENG() {   # <pgsql installed: yes|no> <server default> <is_rust> [--engine value] → the engine chosen
    CIPI_LIB="$LIB" bash -c 'set -uo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        source "$CIPI_LIB/common.sh" 2>/dev/null; source "$CIPI_LIB/db.sh" 2>/dev/null
        eval "$(sed -n "/^_app_create_db_check() {/,/^}/p" "$CIPI_LIB/app.sh")"
        eval "$(sed -n "/^rust_default_engine() {/,/^}/p" "$CIPI_LIB/rust.sh")"
        db_ensure_engine_state() { :; }
        db_engine_is_installed() { [[ "$1" == mariadb ]] || [[ "$1" == pgsql && "$PG" == yes ]]; }
        db_get_default_engine() { echo "$DEF"; }
        db_database_exists() { return 1; }
        vault_read() { echo "{}"; }
        error() { echo "ERROR: $*" >&2; }
        is_rust="$RUST"; [[ -n "$ENGINE" ]] && ARG_engine="$ENGINE"
        _app_create_db_check node blog blog </dev/null && echo "$APP_CREATE_DB_ENGINE"' 2>&1
}
[[ "$(PG=yes DEF=mariadb RUST=true ENGINE= ENG)" == "pgsql" ]] && pass "no --engine, PostgreSQL installed: a Laravel Rust app's database is PostgreSQL — what Laravel's skeleton is built for" || fail "rust default: $(PG=yes DEF=mariadb RUST=true ENGINE= ENG)"
[[ "$(PG=no DEF=mariadb RUST=true ENGINE= ENG)" == "mariadb" ]] && pass "…PostgreSQL not installed: the server's default, as before" || fail "rust, no pgsql"
[[ "$(PG=yes DEF=mariadb RUST=true ENGINE=mariadb ENG)" == "mariadb" ]] && pass "--engine=mariadb is what it says" || fail "rust, --engine=mariadb"
[[ "$(PG=yes DEF=mariadb RUST=false ENGINE= ENG)" == "mariadb" ]] && pass "an app of another type keeps the server's default" || fail "other type default"
[[ "$(PG=no DEF=mariadb RUST=true ENGINE=pgsql ENG)" == *"PostgreSQL is not installed. Run: cipi db install pgsql"* ]] && pass "--engine=pgsql without PostgreSQL: refused, with the command that installs it" || fail "rust, pgsql missing: $(PG=no DEF=mariadb RUST=true ENGINE=pgsql ENG)"
grep -qF 'the database is $([[ "$APPDB_AT" == sqlite ]] && echo SQLite || db_engine_label "${db_new_engine:-$APPDB_ENGINE}"): the binary needs the ${NC}${CYAN}${rust_feat}${NC}${DIM} feature of laravel-rust' "${LIB}/app.sh" && grep -q "Laravel's skeleton names the PostgreSQL driver only" "${LIB}/app.sh" \
    && pass "the create summary on MariaDB: the feature the binary needs, and that the skeleton does not name it (what happens then: verify-5.23.3.sh)" || fail "create summary"

echo "--- a deploy the Git host refused"
DAN() {   # <app> <log>
    CIPI_LIB="$LIB" bash -c 'set -uo pipefail
        source "$CIPI_LIB/common.sh" 2>/dev/null
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        eval "$(sed -n "/^_deploy_access_note() {/,/^}/p" "$CIPI_LIB/deploy.sh")"
        _deploy_access_note "$1" "$2"; echo "rc=$?"' _ "$1" "$2" 2>&1
}
{
    printf '%s\n' '[2026-12-02 01:11:32] ===== deploy start  app=blog trigger=panel branch=main from-release=none =====' '[2026-12-02 01:11:34] task deploy:update_code' \
        "[2026-12-02 01:11:35] [localhost] Cloning into bare repository '/home/blog/.dep/repo'..." '[2026-12-02 01:11:35] [localhost] git@github.com: Permission denied (publickey).' \
        '[2026-12-02 01:11:35] [localhost] fatal: Could not read from remote repository.' '[2026-12-02 01:11:35] task deploy:failed'
} > "$BT/key.log"
out=$(DAN blog "$BT/key.log")
grep -q "The Git host refused this app's deploy key" <<< "$out" && grep -q 'cipi app deploy-key blog' <<< "$out" && grep -q 'cipi app edit blog --repository=https://' <<< "$out" \
    && pass "\"Permission denied (publickey)\": the key to add, and the https:// address of a public repository" || fail "access note: ${out}"
printf '%s\n' '[2026-12-02 01:17:05] ===== deploy start  app=blog trigger=panel branch=0.x from-release=none =====' '[2026-12-02 01:27:57] task rust:migrate' \
    '[2026-12-02 01:27:57] [localhost] err database connection `postgres` uses an unsupported or disabled driver' >> "$BT/key.log"
out=$(DAN blog "$BT/key.log"); [[ "$out" == "rc=0" ]] && pass "a later run that failed for another reason gets no such line" || fail "access note, later run: ${out}"
out=$(DAN blog "$BT/none.log"); [[ "$out" == "rc=0" ]] && pass "no log, no line" || fail "access note, no log"
grep -q '_deploy_access_note "$app" "$lf"' "${LIB}/deploy.sh" && pass "cipi deploy says it under \"Deploy failed\"" || fail "deploy.sh does not call the note"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
