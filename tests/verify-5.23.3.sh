#!/bin/bash
# 5.23.3: a Laravel Rust app builds with the driver of its database, and a
# deploy that fails is not reported as a bug of Cipi's.
#  The report: an app made for Laravel's skeleton (laravel/rust) on a server
#  whose databases are MariaDB. Its deploy stopped at rust:driver — "The
#  database of this app is MariaDB … and MariaDB needs database-mysql" — and
#  the way on was a commit to a repository that is not the user's to change;
#  then "[ERROR] Stopped unexpectedly at deploy.sh:502 in _deploy_run() (exit
#  255): deploy_log_tee "$lf" … Please report it" above "Deploy failed".
#  - rust:driver and rust:build (lib/deployer/rust.php): a driver the build
#    lacks is added to it — cargo build --features <dependency>/<driver> — once
#    cargo says the feature is there; the repository and its Cargo.lock are
#    not changed; the deploy stops, as before, only where cargo cannot add it.
#    Run for real through a Deployer of twenty lines, with this machine's
#    cargo, on a crate that depends on a local "laravel-rust" whose drivers
#    are compiled in or out by its features: the binary says which it has
#    (skipped without cargo or php);
#  - deployer_rust_driver_ensure_hook and migration 5.23.3: the recipes 5.23.0
#    and 5.23.1 wrote (tests/fixtures) get the two tasks, once, and deploy as
#    today's; a file edited by hand is left as it is;
#  - what the create summary, the .env and the help say now;
#  - the ERR trap of cipi: silent where errexit is off, as it is around
#    Deployer — through the real script, on a stand-in command.
# sudo and id are stubs. Run from repo root: bash tests/verify-5.23.3.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
FIX="${ROOT}/tests/fixtures"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap '[[ -n "${KEEP_TMP:-}" ]] || rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.23.3 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.23.3 "$v" | sort -V | head -1)" == 5.23.3 ]] && pass "version.md >= 5.23.3" || fail "version.md"
grep -q '^## \[5.23.3\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.23.3" || fail "CHANGELOG"
entry=$(sed -n '/^## \[5.23.3\]/,/^## \[5.23.2\]/p' "${ROOT}/CHANGELOG.md")
grep -q 'cipi/gui 4.14.3' <<< "$entry" && grep -q 'cargo build --release --features laravel-rust/database-mysql' <<< "$entry" && pass "the entry names the command the build runs, and the panel's version" || fail "changelog entry"
for f in common.sh app.sh rust.sh deploy.sh migrations/5.23.3.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
[[ -f "${FIX}/rust-recipe-5.23.0.php" && -f "${FIX}/rust-recipe-5.23.1.php" ]] && pass "the recipes of 5.23.0 and 5.23.1, as they were released, are in tests/fixtures" || { fail "fixtures"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "${LIB}/$1"; }

B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/log"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
chmod +x "${B}/sudo"
export CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\n')
AH="${TMP}/ah"; mkdir -p "$AH"
hlp=$(for f in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir; do fn common.sh "$f"; done | sed "s#/home/#${AH}/#g")
# The recipes of a release: this lib, with the rust.php of that release.
for old in 5.23.0 5.23.1; do
    mkdir -p "${TMP}/lib-${old}"; cp -r "${LIB}/." "${TMP}/lib-${old}/"; cp "${FIX}/rust-recipe-${old}.php" "${TMP}/lib-${old}/deployer/rust.php"
done
recipe_t() {   # <app> <app json> [lib] — prints the deploy.php Cipi writes for a Laravel Rust app
    local app="$1" json="$2" lib="${3:-$LIB}"
    rm -rf "${AH:?}/${app}"; mkdir -p "${AH}/${app}"
    CIPI_LIB="$lib" PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook _node_recipe_config_write; do declare -f \$f >/dev/null || source \"\$CIPI_LIB/node.sh\"; eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template rust ${app} git@github.com:a/b.git main 8.4" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
RJ='"php":"8.4","branch":"main","custom":true,"runtime":"node","node_mode":"ssr","node_version":"24","node_framework":"laravel-rust","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101]'
block_of() { sed -n '/^\/\/ cipi:rust-driver /,/^\/\/ cipi:rust-driver end$/p'; }
build_of() { sed -n "/^task('rust:build',/,/^});\$/p"; }
HOOK="after('rust:config', 'rust:driver');"

echo "--- the recipe"
rr=$(recipe_t blog "{${RJ}}")
blk=$(block_of <<< "$rr")
[[ -n "$rr" ]] && ! grep -q '__CIPI_' <<< "$rr" && [[ "$(grep -c "^task('rust:driver'," <<< "$rr")" == 1 && "$(grep -c "^task('rust:build'," <<< "$rr")" == 1 ]] \
    && pass "the recipe defines rust:driver and rust:build once, no placeholder left" || fail "recipe: $(cat "${TMP}/recipe.err") ${rr:0:200}"
grep -q "^task('rust:driver'," <<< "$blk" && grep -q "^task('rust:build'," <<< "$blk" && grep -qxF "$HOOK" <<< "$blk" && grep -qxF "set('cipi_rust_build_args', '');" <<< "$blk" \
    && pass "…both between the two cipi:rust-driver comments, with the hook and what one says to the other (cipi_rust_build_args)" || fail "the block"
grep -qF "    cipi_build_run(\$cd . 'nice -n 10 cargo build --release' . \$locked . get('cipi_rust_build_args', ''));" <<< "$blk" \
    && pass "cargo build is given what rust:driver found missing" || fail "the build line"
tb=$(sed -n '/^\/\/ cipi:build-timeout /,/^\/\/ cipi:build-timeout end$/p' <<< "$rr")
grep -q "^task('rust:assets'," <<< "$tb" && ! grep -q 'rust:build' <<< "$tb" && grep -q 'function cipi_build_run' <<< "$tb" && pass "the frontend build and cipi_build_run stay in the cipi:build-timeout block" || fail "build-timeout block"
[[ "$(build_of <<< "$rr" | sed "s/ \. get('cipi_rust_build_args', ''));\$/);/")" == "$(recipe_t blog "{${RJ}}" "${TMP}/lib-5.23.1" | build_of)" ]] \
    && pass "rust:build is the task of 5.23.1 but for that one line" || fail "rust:build changed elsewhere"
[[ "$(recipe_t blog "{${RJ}}" "${TMP}/lib-5.23.0" | build_of)" == "$(recipe_t blog "{${RJ}}" "${TMP}/lib-5.23.1" | build_of)" ]] && pass "…which was the task of 5.23.0" || fail "5.23.0 and 5.23.1 differ in rust:build"
if command -v php >/dev/null 2>&1; then
    printf '%s\n' "$rr" > "${TMP}/rr.php"; php -n -l "${TMP}/rr.php" >/dev/null 2>&1 && pass "php -l" || fail "php -l"
fi

HAVE_RUN=""
if command -v cargo >/dev/null 2>&1 && command -v php >/dev/null 2>&1 && cargo --version >/dev/null 2>&1; then
    HAVE_RUN=1
    echo "--- a deploy, run: the driver the build lacks is added to it"
    RX="${TMP}/rx"; mkdir -p "$RX/shim/recipe" "$RX/tc" "$RX/fw/src" "$RX/fwold/src" "$RX/mid/src"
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
// As Deployer: a task defined again keeps its name and its hooks, and runs the last definition.
function task($n, $b = null) { Shim::$tasks[$n] = $b; return new Chain; }
function desc($d) {}
function after($a, $b) { Shim::$after[$a][] = $b; }
function before($a, $b) {}
function writeln($m) { echo strip_tags($m), "\n"; }
function warning($m) { echo "WARNING: $m\n"; }
function run($c) { file_put_contents(getenv('SHIM_CMD'), parse($c) . "\n", FILE_APPEND); exec('bash -c ' . escapeshellarg(parse($c)) . ' 2>>' . escapeshellarg(getenv('SHIM_ERR')), $out, $rc); if ($rc !== 0) throw new \RuntimeException("command failed ($rc): " . parse($c)); return trim(implode("\n", $out)); }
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
        : > "$RX/cmd"
        SHIM_ERR="$RX/err" SHIM_CMD="$RX/cmd" php -n -d include_path="$RX/shim" "$RX/run.php" "$@" 2>&1
    }
    # The framework, as far as this goes: the feature names of laravel-rust
    # 0.1, and a driver compiled in or out by each — drivers() says which.
    fw_crate() {   # <dir> <features, one per line>
        printf '[package]\nname = "laravel-rust"\nversion = "0.1.0"\nedition = "2021"\n\n[lib]\nname = "laravel"\n\n[features]\ndefault = ["inertia"]\ninertia = []\ndatabase = []\n%s\nredis = []\nsqs = []\n' "$2" > "$1/Cargo.toml"
        cat > "$1/src/lib.rs" <<'RSEOF'
pub fn drivers() -> Vec<&'static str> {
    #[allow(unused_mut)]
    let mut v: Vec<&'static str> = Vec::new();
    #[cfg(feature = "database-postgres")]
    v.push("postgres");
    #[cfg(feature = "database-mysql")]
    v.push("mysql");
    #[cfg(feature = "database-sqlite")]
    v.push("sqlite");
    v
}
RSEOF
    }
    fw_crate "$RX/fw" $'database-sqlite = ["database"]\ndatabase-postgres = ["database"]\ndatabase-mysql = ["database"]'
    fw_crate "$RX/fwold" 'database-postgres = ["database"]'
    printf '[package]\nname = "mid"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\nlaravel-rust = { path = "%s", features = ["database-postgres"] }\n' "$RX/fw" > "$RX/mid/Cargo.toml"
    printf 'pub fn drivers() -> Vec<&'"'"'static str> { laravel::drivers() }\n' > "$RX/mid/src/lib.rs"
    H="${AH}/blog"; mkdir -p "$H/shared/storage" "$H/releases"
    printf '%s\n' "$rr" | sed "s#/opt/cipi/rust/bin#${RX}/tc#g" > "$RX/deploy.php"
    app_crate() {   # <release> <the laravel-rust line of [dependencies]> [more Cargo.toml] [the crate drivers() comes from]
        local d="$H/releases/$1"; mkdir -p "$d/src"
        printf '[package]\nname = "laravel-rust-skeleton"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\n%s\n%s\n' "$2" "${3:-}" > "$d/Cargo.toml"
        printf 'fn main() { println!("{}", %s::drivers().join(",")); }\n' "${4:-laravel}" > "$d/src/main.rs"
    }
    env_url() { if [[ -n "$1" ]]; then printf 'APP_NAME=blog\nDATABASE_URL=%s\n' "$1"; else printf 'APP_NAME=blog\n# DATABASE_URL=\n'; fi > "$H/shared/.env"; }
    SKEL="laravel-rust = { path = \"${RX}/fw\", features = [\"database-postgres\", \"redis\", \"sqs\"] }"
    MARIA='mariadb://blog:P4ss@127.0.0.1:3306/blog'
    built() { "$H/releases/$1/bin/app" 2>/dev/null; }
    # The same commit, checked out again: a release has what the repository
    # has — not the Cargo.lock and the binary a build left in the last one.
    again() { rm -f "$H/releases/$1/Cargo.lock" "$H/releases/$1/bin/app"; }

    # The report: the skeleton's Cargo.toml and the database of a MariaDB server.
    app_crate 1 "$SKEL"; env_url "$MARIA"; cp "$H/releases/1/Cargo.toml" "$RX/skel.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config rust:build); rc=$?
    [[ $rc -eq 0 && "$o" == *"TASK-OK rust:config"*"TASK-OK rust:driver"*"TASK-OK rust:build"* && "$o" != *"TASK-FAIL"* ]] \
        && pass "Laravel's skeleton on a MariaDB database: the deploy goes through rust:driver and builds" || fail "the report: rc=${rc} ${o} $(tail -n 5 "$RX/err" 2>/dev/null)"
    [[ "$o" == *"Database driver database-mysql — added to this build by Cipi (cargo build --features laravel-rust/database-mysql): the database of this app is MariaDB, and Cargo.toml builds laravel-rust with database-postgres"* ]] \
        && pass "…it says which driver it added, how, and why" || fail "what is said: ${o}"
    grep -q "nice -n 10 cargo build --release --features laravel-rust/database-mysql\$" "$RX/cmd" && pass "…cargo build --release --features laravel-rust/database-mysql is what ran" || fail "the build command: $(grep 'cargo build' "$RX/cmd")"
    [[ "$(built 1)" == "postgres,mysql" ]] && pass "…and the binary of the release has the driver: the one Cargo.toml names, and MariaDB's" || fail "bin/app says: $(built 1)"
    cmp -s "$H/releases/1/Cargo.toml" "$RX/skel.toml" && pass "Cargo.toml of the release is the repository's: nothing was written into it" || fail "Cargo.toml was changed"
    ! grep -q 'P4ss' <<< "$o" && ! grep -q 'P4ss' "$RX/cmd" && pass "the URL is in no line of the deploy, nor in a command: its password is not in a log" || fail "the password is printed"
    [[ "$(grep -c 'TASK-OK rust:driver' <<< "$o")" == 1 ]] && pass "rust:driver ran once" || fail "rust:driver ran $(grep -c 'TASK-OK rust:driver' <<< "$o") times"

    # A repository without Cargo.lock is left without one by rust:driver.
    app_crate 2 "$SKEL"
    o=$(dep "$RX/deploy.php" "$H/releases/2" rust:driver)
    [[ "$o" == *"added to this build by Cipi"*"TASK-OK rust:driver"* && ! -e "$H/releases/2/Cargo.lock" ]] && pass "a repository without Cargo.lock is left without one: rust:build still tells the two apart" || fail "Cargo.lock left: ${o}"
    [[ "$(grep -c 'cargo metadata' "$RX/cmd")" == 2 ]] && grep -q 'cargo metadata --format-version 1 --features laravel-rust/database-mysql ' "$RX/cmd" \
        && pass "cargo is asked twice: what the build has, and whether it has the driver once it is added" || fail "metadata calls: $(grep -c 'cargo metadata' "$RX/cmd")"

    # The driver is there: nothing is added.
    env_url 'postgres://blog:P4ss@127.0.0.1:5432/blog'; again 1
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"Database driver database-postgres"$'\n'*"TASK-OK rust:build"* && "$o" != *"added"* ]] && grep -q "nice -n 10 cargo build --release\$" "$RX/cmd" && [[ "$(built 1)" == "postgres" ]] \
        && pass "the same Cargo.toml on a PostgreSQL database: cargo build --release as it is, and the binary Cargo.toml describes" || fail "postgres: ${o} / $(grep 'cargo build' "$RX/cmd") / $(built 1)"
    [[ "$(grep -c 'cargo metadata --format-version 1 ' "$RX/cmd")" == 1 ]] && pass "…cargo is asked once" || fail "postgres: metadata calls"
    app_crate 3 "laravel-rust = { path = \"${RX}/fw\", features = [\"database-mysql\", \"redis\"] }"; env_url "$MARIA"
    o=$(dep "$RX/deploy.php" "$H/releases/3" rust:config rust:build)
    [[ "$o" == *"Database driver database-mysql"$'\n'*"TASK-OK rust:build"* && "$o" != *"added"* && "$(built 3)" == "mysql" ]] && pass "database-mysql in Cargo.toml on MariaDB: nothing to add" || fail "mysql in Cargo.toml: ${o}"

    # Every driver, either way round.
    env_url 'postgres://blog:x@127.0.0.1:5432/blog'; again 3
    o=$(dep "$RX/deploy.php" "$H/releases/3" rust:config rust:build)
    [[ "$o" == *"Database driver database-postgres — added to this build by Cipi (cargo build --features laravel-rust/database-postgres)"*"Cargo.toml builds laravel-rust with database-mysql"* && "$(built 3)" == "postgres,mysql" ]] \
        && pass "the other way round (a MySQL-only Cargo.toml, a PostgreSQL database): database-postgres is added" || fail "mysql build on postgres: ${o} / $(built 3)"
    env_url 'mysql://blog:x@127.0.0.1:3306/blog'
    o=$(dep "$RX/deploy.php" "$H/releases/2" rust:driver)
    [[ "$o" == *"database-mysql — added"*"the database of this app is MySQL"* ]] && pass "mysql:// is the same driver, and is called MySQL" || fail "mysql://: ${o}"
    env_url 'sqlite://storage/app/database.sqlite?mode=rwc'; again 1
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"Database driver database-sqlite — added to this build by Cipi (cargo build --features laravel-rust/database-sqlite)"* && "$(built 1)" == "postgres,sqlite" ]] && pass "sqlite:// gets database-sqlite" || fail "sqlite: ${o} / $(built 1)"
    app_crate 4 "laravel-rust = { path = \"${RX}/fw\" }" $'[features]\nmaria = ["laravel-rust/database-mysql"]'; env_url "$MARIA"
    o=$(dep "$RX/deploy.php" "$H/releases/4" rust:config rust:build)
    [[ "$o" == *"database-mysql — added"*"Cargo.toml builds laravel-rust with no database driver"* && "$(built 4)" == "mysql" ]] && pass "a Cargo.toml with no driver at all (a feature of the app's own that is not a default): added" || fail "no driver: ${o} / $(built 4)"
    app_crate 5 "laravel-rust = { path = \"${RX}/fw\" }" $'[features]\ndefault = ["maria"]\nmaria = ["laravel-rust/database-mysql"]'
    o=$(dep "$RX/deploy.php" "$H/releases/5" rust:driver)
    [[ "$o" == *"Database driver database-mysql"$'\n'"TASK-OK rust:driver" && "$o" != *"added"* ]] && pass "…and one that is a default has it: cargo is asked, not Cargo.toml read" || fail "default feature: ${o}"

    # The dependency under another name: the feature is the dependency's, by the name Cargo.toml gives it.
    app_crate 6 "framework = { package = \"laravel-rust\", path = \"${RX}/fw\", features = [\"database-postgres\"] }" "" framework
    o=$(dep "$RX/deploy.php" "$H/releases/6" rust:config rust:build)
    [[ "$o" == *"(cargo build --features framework/database-mysql)"* && "$(built 6)" == "postgres,mysql" ]] && pass "laravel-rust under another name in Cargo.toml (package = …): --features <that name>/database-mysql" || fail "renamed: ${o} / $(built 6)"

    # A lock that is committed: read and built --locked, and left as it is.
    app_crate 7 "$SKEL"; (cd "$H/releases/7" && PATH="$RX/tc:$PATH" CARGO_HOME="$H/.cargo" cargo generate-lockfile >/dev/null 2>&1)
    if [[ -f "$H/releases/7/Cargo.lock" ]]; then
        sum=$(md5sum < "$H/releases/7/Cargo.lock")
        o=$(dep "$RX/deploy.php" "$H/releases/7" rust:config rust:build)
        [[ "$o" == *"database-mysql — added"*"TASK-OK rust:build"* && "$(built 7)" == "postgres,mysql" ]] && grep -q "cargo build --release --locked --features laravel-rust/database-mysql\$" "$RX/cmd" \
            && pass "a committed Cargo.lock: cargo build --release --locked --features …, and the binary has the driver" || fail "committed lock: ${o} / $(grep 'cargo build' "$RX/cmd")"
        grep -q 'cargo metadata --format-version 1 --locked --features laravel-rust/database-mysql ' "$RX/cmd" && [[ "$(md5sum < "$H/releases/7/Cargo.lock")" == "$sum" ]] \
            && pass "…cargo is asked --locked too, and the lock is the repository's afterwards" || fail "committed lock: changed, or asked without --locked"
    else
        fail "cargo generate-lockfile left no Cargo.lock"
    fi

    echo "--- where cargo cannot add it: the deploy stops before the build, as it did"
    # A workspace without a root package: --features has no package to belong to.
    mkdir -p "$H/releases/8/app/src"; printf 'fn main() {}\n' > "$H/releases/8/app/src/main.rs"
    printf '[workspace]\nmembers = ["app"]\nresolver = "2"\n\n[workspace.dependencies]\nlaravel-rust = { path = "%s", features = ["database-postgres"] }\n' "$RX/fw" > "$H/releases/8/Cargo.toml"
    printf '[package]\nname = "site"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\nlaravel-rust = { workspace = true }\n' > "$H/releases/8/app/Cargo.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/8" rust:config rust:build); rc=$?
    [[ $rc -ne 0 && "$o" == *"TASK-OK rust:config"*"TASK-FAIL rust:driver: The database of this app is MariaDB (DATABASE_URL in ~/shared/.env)"* && "$o" != *"rust:build"* ]] \
        && pass "a workspace without a root package: stopped at rust:driver, right after rust:config" || fail "workspace: rc=${rc} ${o}"
    [[ "$o" == *"laravel-rust is built with database-postgres, and MariaDB needs database-mysql. Cipi adds a missing driver to the build where it can, and here it could not: laravel-rust is not a dependency of the package cargo builds in this repository. Stopped before the build"* ]] \
        && pass "…it says what the binary would have, what the database needs, and why it was not added" || fail "what is said: ${o}"
    [[ "$o" == *'add "database-mysql" to the features of laravel-rust in Cargo.toml'*"use PostgreSQL"*"cipi db install pgsql"*"--engine=pgsql --app=blog"*"DATABASE_URL=postgres://<name>:<password>@127.0.0.1:5432/<name>"*"take the line out of its .env"* ]] \
        && pass "…and the three ways out: the feature, PostgreSQL, or no DATABASE_URL" || fail "ways out: ${o}"
    ! grep -q 'cargo build' "$RX/cmd" && [[ ! -e "$H/releases/8/bin/app" ]] && pass "nothing was built" || fail "something was built"
    ! grep -q -- '--features' "$RX/cmd" && pass "…and cargo was not asked a second time: there is no name to ask with" || fail "workspace: asked with --features"
    sed -i 's/"database-postgres"/"database-mysql"/' "$H/releases/8/Cargo.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/8" rust:driver)
    [[ "$o" == "Database driver database-mysql"$'\n'"TASK-OK rust:driver" ]] && pass "the same workspace with database-mysql in it goes on" || fail "workspace with the feature: ${o}"
    # A crate in between: laravel-rust is not this package's dependency.
    app_crate 9 "mid = { path = \"${RX}/mid\" }" "" mid
    o=$(dep "$RX/deploy.php" "$H/releases/9" rust:driver)
    [[ "$o" == *"TASK-FAIL rust:driver"*"here it could not: laravel-rust is not a dependency of the package cargo builds in this repository"* && "$o" != *"cargo said"* ]] && pass "laravel-rust behind a crate of the app's own: stopped, same reason (cargo was not asked: nothing of its to quote)" || fail "indirect: ${o}"
    # An optional dependency: the feature would switch the dependency on, too.
    app_crate 10 "laravel-rust = { path = \"${RX}/fw\", features = [\"database-postgres\"], optional = true }" $'[features]\ndefault = ["laravel-rust"]'
    printf 'fn main() {}\n' > "$H/releases/10/src/main.rs"
    o=$(dep "$RX/deploy.php" "$H/releases/10" rust:driver)
    [[ "$o" == *"TASK-FAIL rust:driver"*"here it could not"* ]] && pass "laravel-rust as an optional dependency: not Cipi's to switch on — stopped" || fail "optional: ${o}"
    # A laravel-rust that has no such feature: cargo refuses, and that is said.
    app_crate 11 "laravel-rust = { path = \"${RX}/fwold\", features = [\"database-postgres\"] }"
    o=$(dep "$RX/deploy.php" "$H/releases/11" rust:driver)
    [[ "$o" == *"TASK-FAIL rust:driver"*"here it could not: cargo did not take --features laravel-rust/database-mysql. Stopped before the build"* ]] && [[ ! -e "$H/releases/11/Cargo.lock" ]] \
        && pass "a laravel-rust without the feature: cargo does not take it, the deploy stops and says so (no Cargo.lock left)" || fail "no such feature: ${o}"
    [[ "$o" == *"take the line out of its .env (cipi app env blog)."$'\n'"cargo said:"$'\n'"  error: failed to select a version for \`laravel-rust\`."*"with feature \`database-mysql\` but \`laravel-rust\` does not have that feature."* ]] && ! grep -q 'Locking' <<< "$o" \
        && pass "…with cargo's own words under the ways out: which feature, of which package — not its progress lines" || fail "cargo said: ${o}"
    [[ "$(grep -c '^  ' <<< "$(sed -n '/^cargo said:$/,$p' <<< "$o")")" -le 8 ]] && pass "…eight lines of them at most" || fail "cargo said: too long"
    env_url 'postgres://blog:x@127.0.0.1:5432/blog'
    app_crate 12 "laravel-rust = { path = \"${RX}/fw\", features = [\"database-mysql\"], optional = true }" $'[features]\ndefault = ["laravel-rust"]'
    printf 'fn main() {}\n' > "$H/releases/12/src/main.rs"
    o=$(dep "$RX/deploy.php" "$H/releases/12" rust:driver)
    [[ "$o" == *"TASK-FAIL rust:driver: The database of this app is PostgreSQL"*"needs database-postgres."* && "$o" != *"use PostgreSQL, which"* ]] && pass "a stop on a PostgreSQL database does not suggest PostgreSQL" || fail "postgres stop: ${o}"

    echo "--- where cargo cannot say, and where there is nothing to ask"
    env_url "$MARIA"
    app_crate 13 ""; printf 'fn main() {}\n' > "$H/releases/13/src/main.rs"
    o=$(dep "$RX/deploy.php" "$H/releases/13" rust:driver)
    [[ "$o" == *'WARNING: DATABASE_URL in ~/shared/.env is a MariaDB database, which needs the "database-mysql" feature of laravel-rust'*"TASK-OK rust:driver"* ]] \
        && pass "no laravel-rust among the packages: a warning from what Cargo.toml names, and the deploy goes on" || fail "fallback: ${o}"
    app_crate 14 "laravel-rust = { path = \"${RX}/nowhere\", features = [\"database-postgres\"] }"
    o=$(dep "$RX/deploy.php" "$H/releases/14" rust:driver)
    [[ "$o" == *"WARNING: DATABASE_URL"*"TASK-OK rust:driver"* ]] && pass "cargo metadata fails (the build will say why): a warning, not a second error" || fail "metadata fails: ${o}"
    env_url ''; again 1
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"TASK-OK rust:driver"*"TASK-OK rust:build"* && "$o" != *"Database driver"* ]] && ! grep -q 'cargo metadata --format-version 1 ' "$RX/cmd" && grep -q "cargo build --release\$" "$RX/cmd" \
        && pass "an app without DATABASE_URL (--no-db): cargo is not asked, and the build is the repository's" || fail "no database: ${o}"
    env_url 'redis://127.0.0.1:6379'
    [[ "$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)" == "TASK-OK rust:driver" ]] && pass "a scheme that is not a database driver's: left to the app" || fail "unknown scheme"
else
    pass "(cargo or php not installed: the deploy is not run)"
fi

echo "--- a deploy.php written before"
BT="${TMP}/bt"; mkdir -p "$BT/cfg" "$BT/log"
APPS="old0 old1 fresh edited twice nohook closed drv2 noconf web shop"
for a in $APPS; do mkdir -p "$BT/home/$a/.deployer"; done
{
    printf '{'; for a in old0 old1 fresh edited twice nohook closed drv2 noconf; do printf '"%s":{%s},' "$a" "$RJ"; done
    printf '"web":{"php":"8.5","custom":true,"runtime":"node","node_framework":"next","node_build":"npm run build"},"shop":{"php":"8.5"}}\n'
} > "$BT/cfg/apps.json"
R() { printf '%s\n' "$BT/home/$1/.deployer/deploy.php"; }
recipe_t old0 "{${RJ}}" "${TMP}/lib-5.23.0" > "$(R old0)"
for a in old1 edited twice nohook closed drv2 noconf; do recipe_t "$a" "{${RJ}}" "${TMP}/lib-5.23.1" > "$(R "$a")"; done
recipe_t fresh "{${RJ}}" > "$(R fresh)"
sed -i "s|    run('mkdir -p {{cipi_rust_target}}');|    run('mkdir -p {{cipi_rust_target}}');\n    run('echo mine');|" "$(R edited)"
printf "task('rust:build', function () {\n    writeln('mine');\n});\n" >> "$(R twice)"
sed -i "/^after('rust:config', 'rust:driver');\$/d" "$(R nohook)"
echo '?>' >> "$(R closed)"
printf "task('rust:driver', function () {\n    writeln('mine');\n});\n" >> "$(R drv2)"
sed -i "s/^task('rust:config',/task('rust:setup',/" "$(R noconf)"
cp "${LIB}/deployer/node.php" "$(R web)"; cp "${LIB}/deployer/laravel.php" "$(R shop)"
! grep -q 'rust:driver' "$(R old0)" && grep -q "^task('rust:build'," "$(R old0)" && grep -q 'rust:driver' "$(R old1)" && ! grep -q 'cipi_rust_build_args' "$(R old0)" "$(R old1)" && ! grep -q '__CIPI_' "$(R old0)" "$(R old1)" \
    && pass "the recipes of before: 5.23.0's has no rust:driver, 5.23.1's stops the deploy; neither gives cargo a feature" || fail "the recipes 'before'"
grep -qxF "    run('echo mine');" "$(R edited)" && pass "(the edited one has a command of its own in rust:build)" || fail "edited fixture"
for a in $APPS; do cp "$(R "$a")" "$BT/$a.before"; done
same() { cmp -s "$(R "$1")" "$BT/$1.before"; }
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
appended() { tail -n +"$(( $(wc -l < "$BT/$1.before") + 1 ))" "$(R "$1")"; }
today() { recipe_t "$1" "{${RJ}}" | block_of; }

out=$(RDH old0)
[[ "$out" == "rc=0" && "$(tail -n 1 "$(R old0)")" == "// cipi:rust-driver end" ]] && [[ "$(head -n "$(wc -l < "$BT/old0.before")" "$(R old0)")" == "$(cat "$BT/old0.before")" ]] \
    && pass "the recipe of 5.23.0 gets the block, last: nothing that was there is rewritten" || fail "old0: ${out}"
[[ "$(appended old0 | sed '1{/^$/d}')" == "$(today old0)" ]] && [[ "$(grep -cxF "$HOOK" "$(R old0)")" == 1 ]] \
    && pass "…word for word the block of the recipe Cipi writes for that app today, hook included" || fail "old0: what was appended"
out=$(RDH old1)
[[ "$out" == "rc=0" && "$(tail -n 1 "$(R old1)")" == "// cipi:rust-driver end" ]] && [[ "$(head -n "$(wc -l < "$BT/old1.before")" "$(R old1)")" == "$(cat "$BT/old1.before")" ]] \
    && pass "the recipe of 5.23.1 — which has the check that stops — gets it too, appended" || fail "old1: ${out}"
[[ "$(appended old1 | sed '1{/^$/d}')" == "$(today old1 | grep -vxF "$HOOK")" ]] && [[ "$(grep -cxF "$HOOK" "$(R old1)")" == 1 ]] \
    && pass "…the same block without its hook: rust:driver is hooked after rust:config already, and runs once" || fail "old1: what was appended"
[[ "$(grep -c "^task('rust:driver'," "$(R old1)")" == 2 && "$(grep -c "^task('rust:build'," "$(R old1)")" == 2 ]] && pass "…both tasks are defined again: Deployer runs the last definition" || fail "old1: definitions"
for a in old0 old1; do cp "$(R "$a")" "$BT/$a.after"; done
out="$(RDH old0) $(RDH old1)"; [[ "$out" == "rc=0 rc=0" ]] && cmp -s "$(R old0)" "$BT/old0.after" && cmp -s "$(R old1)" "$BT/old1.after" && pass "a second run adds nothing" || fail "twice: ${out}"
out=$(RDH fresh); [[ "$out" == "rc=0" ]] && same fresh && pass "a recipe written today has it: nothing to add" || fail "fresh: ${out}"
out=$(RDH edited); [[ "$out" == "rc=2" ]] && same edited && pass "a rust:build with a command somebody added is not Cipi's to define again: left as it is (2)" || fail "edited: ${out}"
out=$(RDH twice); [[ "$out" == "rc=2" ]] && same twice && pass "rust:build defined twice: left as it is (2)" || fail "twice: ${out}"
out=$(RDH drv2); [[ "$out" == "rc=2" ]] && same drv2 && pass "rust:driver defined twice: left as it is (2)" || fail "drv2: ${out}"
out=$(RDH nohook); [[ "$out" == "rc=2" ]] && same nohook && pass "rust:driver with its hook taken out (the check was switched off by hand): left as it is (2)" || fail "nohook: ${out}"
out=$(RDH noconf); [[ "$out" == "rc=2" ]] && same noconf && pass "no rust:config: left as it is (2)" || fail "noconf: ${out}"
out=$(RDH closed); [[ "$out" == "rc=1" ]] && same closed && pass "one closed with ?> is not appended to (1)" || fail "closed: ${out}"
out=$(RDH web); [[ "$out" == "rc=0" ]] && same web && out=$(RDH shop) && [[ "$out" == "rc=0" ]] && same shop && pass "a Node app and a Laravel app are not Laravel Rust apps: untouched" || fail "other types: ${out}"
if [[ -n "$HAVE_RUN" ]]; then
    for a in old0 old1; do
        sed "s#/opt/cipi/rust/bin#${RX}/tc#g; s#${BT}/home/#${AH}/#g" "$BT/$a.before" > "$RX/$a-before.php"
        sed "s#/opt/cipi/rust/bin#${RX}/tc#g; s#${BT}/home/#${AH}/#g" "$(R "$a")" > "$RX/$a.php"
        php -n -l "$RX/$a.php" >/dev/null 2>&1 || fail "php -l: the recipe of ${a} with the block appended"
        H="${AH}/$a"; mkdir -p "$H/shared/storage" "$H/releases"
        app_crate 1 "$SKEL"; printf 'APP_NAME=%s\nDATABASE_URL=%s\n' "$a" "$MARIA" > "$H/shared/.env"
    done
    H="${AH}/old1"; o=$(dep "$RX/old1-before.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"TASK-FAIL rust:driver: The database of this app is MariaDB"* ]] && pass "the recipe of 5.23.1, as it was: the skeleton on MariaDB stops at rust:driver — the report" || fail "old1 before: ${o}"
    again 1; o=$(dep "$RX/old1.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"database-mysql — added to this build by Cipi"*"TASK-OK rust:build"* && "$(built 1)" == "postgres,mysql" && "$(grep -c 'TASK-OK rust:driver' <<< "$o")" == 1 ]] \
        && grep -q "cargo build --release --features laravel-rust/database-mysql\$" "$RX/cmd" && pass "…and with the block: the same deploy builds, with the driver, rust:driver run once" || fail "old1 after: ${o} / $(built 1)"
    H="${AH}/old0"; o=$(dep "$RX/old0-before.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"TASK-OK rust:build"* && "$o" != *"rust:driver"* && "$(built 1)" == "postgres" ]] && pass "the recipe of 5.23.0, as it was: built without the driver — the app fails at its first query" || fail "old0 before: ${o} / $(built 1)"
    again 1; o=$(dep "$RX/old0.php" "$H/releases/1" rust:config rust:build)
    [[ "$o" == *"database-mysql — added to this build by Cipi"*"TASK-OK rust:build"* && "$(built 1)" == "postgres,mysql" && "$(grep -c 'TASK-OK rust:driver' <<< "$o")" == 1 ]] \
        && pass "…and with the block: asked before the build, built with the driver" || fail "old0 after: ${o} / $(built 1)"
    H="${AH}/blog"
fi
grep -q 'deployer_rust_driver_ensure_hook "$u"' "${LIB}/migrations/5.23.3.sh" && pass "the migration calls it" || fail "migration call"

echo "--- migration 5.23.3"
MG="${TMP}/mig"; mkdir -p "$MG/cfg" "$MG/lib/migrations" "$MG/bin" "$MG/log"
for a in old0 old1 edited fresh web shop; do mkdir -p "$MG/home/$a/.deployer"; done
{
    printf '{'; for a in old0 old1 edited fresh; do printf '"%s":{%s,"node_build":"npm run build"},' "$a" "$RJ"; done
    printf '"web":{"php":"8.5","custom":true,"runtime":"node","node_framework":"next","node_build":"npm run build"},"shop":{"php":"8.5"}}\n'
} > "$MG/cfg/apps.json"
for a in old0 old1 edited fresh web shop; do cp "$BT/$a.before" "$MG/home/$a/.deployer/deploy.php"; done
for f in "${LIB}"/*.sh; do sed -e "s#/home/#${MG}/home/#g" "$f" > "$MG/lib/$(basename "$f")"; done
cp -r "${LIB}/deployer" "$MG/lib/"
for m in 5.23.1 5.23.3; do sed -e "s#/home/#${MG}/home/#g" "${LIB}/migrations/${m}.sh" > "$MG/lib/migrations/${m}.sh"; done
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
mig() { PATH="$MG/bin:$PATH" CIPI_LIB="$MG/lib" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" bash "$MG/lib/migrations/${1:-5.23.3}.sh" 2>&1; }
msame() { cmp -s "$MG/home/$1/.deployer/deploy.php" "$BT/$1.before"; }
out=$(mig); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.23.3 complete' <<< "$out" && pass "the migration runs" || fail "migration: rc=${rc} ${out}"
grep -q 'cipi_rust_build_args' "$MG/home/old0/.deployer/deploy.php" && grep -q 'cipi_rust_build_args' "$MG/home/old1/.deployer/deploy.php" && grep -q '2 Laravel Rust app(s) build with the driver of their database, in Cargo.toml or not' <<< "$out" \
    && pass "the recipes of 5.23.0 and 5.23.1 have the two tasks, and the migration says how many" || fail "migration, old0/old1: ${out}"
grep -q 'edited: deploy.php was edited by hand' <<< "$out" && grep -q 'cipi app edit edited --build="npm run build"' <<< "$out" && msame edited \
    && pass "one edited by hand is named, with the command that writes it again, and not touched" || fail "migration, edited: ${out}"
msame fresh && msame web && msame shop && ! grep -q 'fresh:\|web:\|shop:' <<< "$out" && pass "a recipe that has it, and apps of other types: not touched, not named" || fail "migration, others: ${out}"
for a in old0 old1; do cp "$MG/home/$a/.deployer/deploy.php" "$MG/$a.after"; done
out=$(mig); grep -q 'deploy.php: nothing to change' <<< "$out" && cmp -s "$MG/home/old1/.deployer/deploy.php" "$MG/old1.after" && pass "a second run changes nothing" || fail "migration twice: ${out}"
# A server that comes from 5.23.0: migration 5.23.1 runs first, with today's lib.
cp "$BT/old0.before" "$MG/home/old0/.deployer/deploy.php"
out=$(mig 5.23.1); cmp -s "$MG/home/old0/.deployer/deploy.php" "$MG/old0.after" && grep -q 'Migration 5.23.1 complete' <<< "$out" \
    && pass "from 5.23.0: migration 5.23.1 brings the recipe to today's in one step (never rust:driver with a rust:build that ignores it)" || fail "5.23.1 on a 5.23.0 recipe: ${out}"
out=$(mig); grep -q 'deploy.php: nothing to change' <<< "$out" && cmp -s "$MG/home/old0/.deployer/deploy.php" "$MG/old0.after" && pass "…and 5.23.3, after it, has nothing to do" || fail "5.23.3 after 5.23.1: ${out}"
printf '{"shop":{"php":"8.5"}}\n' > "$MG/cfg/apps.json"
out=$(mig); grep -q 'no Laravel Rust apps' <<< "$out" && pass "a server without Laravel Rust apps: said, and nothing else" || fail "migration, none: ${out}"

echo "--- what is said when the app is made"
RSL() { CIPI_LIB="$LIB" bash -c 'set -uo pipefail; RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
    source "$CIPI_LIB/common.sh" 2>/dev/null; source "$CIPI_LIB/rust.sh" 2>/dev/null; db_engine_port() { return 1; }; db_mysql_flavor() { echo mariadb; }; '"$1" 2>&1; }
e=$(RSL 'rust_env blog blog.test production base64:K mariadb://blog:P@127.0.0.1:3306/blog')
grep -q '^# database-mysql feature of laravel-rust. A deploy adds it to the build$' <<< "$e" && grep -q '^# when Cargo.toml does not name it.$' <<< "$e" && grep -q '^DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog$' <<< "$e" \
    && pass ".env of a new app on MariaDB: the feature its binary needs, and that a deploy adds it" || fail ".env comment: $(grep -B3 '^DATABASE_URL' <<< "$e")"
! grep -q 'must be a feature' <<< "$e" && pass "…no longer \"must be a feature of laravel-rust in Cargo.toml\"" || fail ".env still says must"
A="${LIB}/app.sh"
grep -q "Laravel's skeleton names the PostgreSQL driver only: the deploy adds this one to the build" "$A" && grep -q '(cargo build --features laravel-rust/${rust_feat}). Named in Cargo.toml, it is in your own builds too.' "$A" \
    && pass "the create summary on MariaDB: the deploy adds the driver, and Cargo.toml is where it is in one's own builds" || fail "create summary"
! grep -q 'add it before the first deploy, which stops without it' "$A" && ! grep -q 'Or PostgreSQL, which needs no change' "$A" && pass "…no longer a warning about a first deploy that stops" || fail "create summary: old warning"
grep -q "on another engine the deploy adds its driver to the build" "${ROOT}/cipi" && pass "cipi rust help says it too" || fail "help"

echo "--- a deploy that fails is not a bug of Cipi's"
C="${TMP}/c"; mkdir -p "${C}/cfg" "${C}/log"; cp -r "${LIB}" "${C}/lib"; echo 5.23.3 > "${C}/cfg/version"
sed -e "s#/opt/cipi/lib#${C}/lib#; s#\"/etc/cipi\"#\"${C}/cfg\"#; s#\"/var/log/cipi\"#\"${C}/log\"#" "${ROOT}/cipi" > "${C}/cipi"
# db is the command of the real script that runs these: the pipeline of
# _deploy_run, word for word but for Deployer.
cat > "${C}/lib/db.sh" <<'EOF'
tee_fn() { local lf="$1" line; while IFS= read -r line; do printf '%s\n' "$line"; done; }
run_like_deploy() {
    local lf=/dev/null rc=0 had_e=0
    [[ $- == *e* ]] && had_e=1
    set +e
    X=1 bash -c "echo 'task rust:driver'; exit ${1}" \
        | tee_fn "$lf"
    rc=${PIPESTATUS[0]}
    [[ $had_e -eq 1 ]] && set -e
    if [[ $rc -eq 0 ]]; then echo "published"; return 0; fi
    error "Deploy failed (exit $rc)"
    warn "Log: /var/log/cipi-apps/blog/deploy.log"
    return "$rc"
}
db_command() {
    case "${1:-}" in
        deploy-fail)  run_like_deploy 255 ;;
        deploy-ok)    run_like_deploy 0 ;;
        quiet-fail)   set +e; false; local r=$?; set -e; echo "went on (${r})"; return 3 ;;
        after)        set +e; false; set -e; echo "went on"; false; echo "not reached" ;;
        unchecked)    step "Checking..."; false; echo "not reached" ;;
    esac
}
EOF
o=$(bash "${C}/cipi" db deploy-fail 2>&1); r=$?
[[ $r -eq 255 && "$o" == *"task rust:driver"*"Deploy failed (exit 255)"*"Log: /var/log/cipi-apps/blog/deploy.log"* ]] && pass "a deploy that fails: its output, \"Deploy failed\", the log — and Deployer's exit status" || fail "deploy-fail: exit ${r}: ${o}"
[[ "$o" != *"Stopped unexpectedly"* && "$o" != *"Please report it"* ]] && pass "…and no \"Stopped unexpectedly … Please report it\" above it: nothing stopped" || fail "the false report is still there: ${o}"
o=$(bash "${C}/cipi" db deploy-ok 2>&1); r=$?
[[ $r -eq 0 && "$o" == *"published"* && "$o" != *"unexpectedly"* ]] && pass "a deploy that works says nothing of the kind either" || fail "deploy-ok: exit ${r}: ${o}"
o=$(bash "${C}/cipi" db quiet-fail 2>&1); r=$?
[[ "$o" == *"went on (1)"* && "$o" == *"Stopped unexpectedly"*"(exit 3)"* && $r -eq 3 ]] && pass "what fails with errexit off does not use up the report: a status nobody checks afterwards is still reported" || fail "quiet-fail: exit ${r}: ${o}"
o=$(bash "${C}/cipi" db after 2>&1); r=$?
[[ $r -ne 0 && "$o" == *"went on"*"Stopped unexpectedly at db.sh:"*"in db_command() (exit 1): false"* && "$o" != *"not reached"* ]] && pass "…and an unchecked failure after set -e is back is reported, with its line" || fail "after: exit ${r}: ${o}"
o=$(bash "${C}/cipi" db unchecked 2>&1); r=$?
[[ $r -ne 0 && "$o" == *"Stopped unexpectedly at db.sh:"*"in db_command() (exit 1)"*"Nothing after it ran. Please report it"* && "$o" != *"not reached"* ]] && pass "a stop nobody checked is reported as before" || fail "unchecked: exit ${r}: ${o}"
grep -q '    \[\[ \$- == \*e\* \]\] || return 0' "${ROOT}/cipi" && pass "the trap asks whether errexit is on" || fail "trap condition"
dr=$(sed -n '/^_deploy_run() {/,/^}/p' "${LIB}/deploy.sh")
grep -q '^    set +e$' <<< "$dr" && grep -q '        | deploy_log_tee "$lf"$' <<< "$dr" && grep -q '^    rc=${PIPESTATUS\[0\]}$' <<< "$dr" && pass "(_deploy_run runs Deployer that way: set +e, the pipeline, its status read after)" || fail "_deploy_run changed shape"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
