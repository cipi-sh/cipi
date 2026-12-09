#!/bin/bash
# Cipi 5.28.1 — the SQLite guard reads DB_CONNECTION and DB_DATABASE for
# Laravel's recipes alone.
#  - A Laravel Rust app with its database where Cipi keeps it (DATABASE_URL in
#    shared/storage) and a DB_CONNECTION=sqlite left in ~/shared/.env was
#    stopped on "DB_DATABASE in ~/shared/.env … database/database.sqlite,
#    inside the release": the Laravel branch of cipi:data_guard ran for every
#    type. Laravel Rust and Laravel Go read DATABASE_URL, Symfony and WordPress
#    neither; Laravel and Octane are checked as before.
#  - deployer_shared_ensure_hook writes the hook of an earlier Cipi again — the
#    block between its first and last line — and leaves the rest of the recipe
#    as it is; migration 5.28.1 does it for every app with releases.
# The recipe tests need php, git and Deployer (/usr/local/bin/dep or
# CIPI_TEST_DEP=/path/to/deployer.phar): skipped without.
# Run from repo root: bash tests/verify-sqlite-guard-type.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
OLD="${ROOT}/tests/fixtures/shared-hook-5.26.0.php"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== SQLite guard: the type of the recipe ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${LIB}/common.sh" && pass "common.sh parses" || fail "common.sh parse"
bash -n "${LIB}/migrations/5.28.1.sh" && pass "migration 5.28.1 parses" || fail "migration 5.28.1 parse"
[[ -f "$OLD" ]] && grep -q 'cipi:shared-dirs —' "$OLD" && pass "fixture: the hook as 5.26.0 to 5.28.0 appended it" || fail "fixture missing"

# The sudo of a server, for a sandbox where everything is root's: -u <app> dropped.
mkdir -p "${TMP}/bin"
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${TMP}/bin/sudo"
chmod +x "${TMP}/bin/sudo"

echo "--- the guard, with a real Deployer"
DEP=""; for c in /usr/local/bin/dep "${CIPI_TEST_DEP:-}"; do [[ -n "$c" && -f "$c" ]] && DEP="$c" && break; done
if [[ -z "$DEP" ]] || ! command -v php >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
    echo "  (skipped: needs php, git and Deployer — CIPI_TEST_DEP=/path/to/deployer.phar)"
else
    R="${TMP}/repo"; mkdir -p "$R/database"
    g() { git -C "$R" -c user.name=t -c user.email=t@t.test "$@" >/dev/null 2>&1; }
    g init -b main; echo x > "$R/database/.gitkeep"; g add -A; g commit -m 1
    # A recipe of the type — the setting only its template has — with Cipi's hook appended, as on a server.
    recipe() {   # <dir> <recipe/…> [line of the type]
        local d="$1" req="$2" own="${3:-}"
        mkdir -p "$d/.deployer" "$d/shared/storage"
        { printf "<?php\nnamespace Deployer;\nrequire 'recipe/%s.php';\n" "$req"
          printf "set('application', 'sportnextwa');\nset('repository', '%s');\nset('branch', 'main');\nset('deploy_path', '%s');\nset('keep_releases', 2);\n" "$R" "$d"
          printf "set('shared_files', ['.env']);\nset('shared_dirs', ['storage']);\nset('writable_dirs', []);\n"
          [[ -n "$own" ]] && printf '%s\n' "$own"
          printf "localhost();\ntask('deploy', ['deploy:prepare', 'deploy:publish']);\nafter('deploy:failed', 'deploy:unlock');\n"
          cat "${LIB}/deployer/shared.php"; } > "$d/.deployer/deploy.php"
        printf '{"dirs":[]}\n' > "$d/.deployer/shared.json"
    }
    env_() { local d="$1"; shift; printf '%s\n' "$@" > "$d/shared/.env"; }
    deploy() { php "$DEP" deploy -f "$1/.deployer/deploy.php" --no-interaction > "${TMP}/dep.log" 2>&1; }
    last() { tail -6 "${TMP}/dep.log" | tr '\n' ' '; }

    # Laravel Rust — the report: the database in shared/storage, a DB_CONNECTION=sqlite in .env.
    D="${TMP}/rust"; recipe "$D" common "set('cipi_rust_bin', 'app');"
    php -l "$D/.deployer/deploy.php" >/dev/null 2>&1 && pass "the recipe with the hook is valid PHP" || fail "php -l: $(php -l "$D/.deployer/deploy.php" 2>&1)"
    env_ "$D" 'APP_KEY=x' "DATABASE_URL=sqlite://${D}/shared/storage/db.sqlite?mode=rwc" "DATABASE_DIR=${D}/shared/storage" 'DB_CONNECTION=sqlite'
    deploy "$D" && pass "Laravel Rust: DATABASE_URL in shared/storage, DB_CONNECTION=sqlite in .env — goes on" || fail "rust, the report: $(last)"
    env_ "$D" 'APP_KEY=x' 'DB_CONNECTION=sqlite'
    deploy "$D" && pass "Laravel Rust: DB_CONNECTION=sqlite alone is not its database — goes on" || fail "rust, DB_CONNECTION alone: $(last)"
    env_ "$D" 'DATABASE_URL=sqlite://storage/db.sqlite?mode=rwc' 'DB_CONNECTION=sqlite'
    deploy "$D" && pass "Laravel Rust: sqlite://storage/… (the form Cipi suggests) — goes on" || fail "rust storage: $(last)"
    env_ "$D" 'DB_CONNECTION=sqlite' 'DATABASE_URL=sqlite://database/db.sqlite?mode=rwc'
    if deploy "$D"; then fail "Laravel Rust: DATABASE_URL inside the release not stopped"; else
        grep -q '(DATABASE_URL in ~/shared/.env) is database/db.sqlite, inside the release' "${TMP}/dep.log" && ! grep -q 'DB_DATABASE in' "${TMP}/dep.log" \
            && pass "Laravel Rust: DATABASE_URL inside the release still stopped, on DATABASE_URL" || fail "rust stopped for: $(last)"
    fi

    # Laravel Go.
    D="${TMP}/go"; recipe "$D" common "set('cipi_go_main', '.');"
    env_ "$D" 'DB_CONNECTION=sqlite' 'DATABASE_URL=sqlite:storage/app.db'
    deploy "$D" && pass "Laravel Go: DATABASE_URL in storage/, DB_CONNECTION=sqlite in .env — goes on" || fail "go: $(last)"
    env_ "$D" 'DB_CONNECTION=sqlite' 'DATABASE_URL=sqlite:database/app.db'
    if deploy "$D"; then fail "Laravel Go: DATABASE_URL inside the release not stopped"; else
        grep -q '(DATABASE_URL in ~/shared/.env) is database/app.db' "${TMP}/dep.log" && pass "Laravel Go: DATABASE_URL inside the release still stopped" || fail "go stopped for: $(last)"
    fi

    # Symfony and WordPress: DB_CONNECTION is not theirs either.
    D="${TMP}/symfony"; recipe "$D" common "set('cipi_docroot', 'public');"
    env_ "$D" 'DB_CONNECTION=sqlite'
    deploy "$D" && pass "Symfony: DB_CONNECTION=sqlite in ~/shared/.env — goes on" || fail "symfony: $(last)"
    D="${TMP}/wordpress"; recipe "$D" common "set('cipi_docroot', 'web');"
    env_ "$D" 'DB_CONNECTION=sqlite'
    deploy "$D" && pass "WordPress: DB_CONNECTION=sqlite in ~/shared/.env — goes on" || fail "wordpress: $(last)"

    # Laravel (and Octane: the same recipe/laravel.php) — as before.
    D="${TMP}/laravel"; recipe "$D" laravel
    env_ "$D" 'DB_CONNECTION=sqlite'
    if deploy "$D"; then fail "Laravel: database/database.sqlite not stopped"; else
        grep -q '(DB_DATABASE in ~/shared/.env) is database/database.sqlite, inside the release' "${TMP}/dep.log" \
            && pass "Laravel: DB_CONNECTION=sqlite with no DB_DATABASE still stopped" || fail "laravel stopped for: $(last)"
    fi
    env_ "$D" 'DB_CONNECTION=sqlite' "DB_DATABASE=${D}/shared/storage/database.sqlite"
    deploy "$D" && pass "Laravel: DB_DATABASE in shared/storage goes on" || fail "laravel storage: $(last)"
    env_ "$D" 'DB_CONNECTION=mysql' 'DATABASE_URL=sqlite://database/db.sqlite'
    deploy "$D" && fail "Laravel: DATABASE_URL inside the release not stopped" || pass "Laravel: a SQLite DATABASE_URL inside the release still stopped"
fi

echo "--- deployer_shared_ensure_hook: the hook of an earlier Cipi written again"
mkdir -p "${TMP}/home/shop/.deployer" "${TMP}/cfg" "${TMP}/log"
cat > "${TMP}/h.sh" <<EOH
export PATH="${TMP}/bin:\$PATH" CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "${TMP}/apps.json"; }
for fn in app_as app_sh _app_reown _app_own_check _app_file_op app_read app_write app_append deployer_shared_ensure_hook; do
    eval "\$(declare -f \$fn | sed -e 's|/home/|${TMP}/home/|g')"
done
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }
DF="${TMP}/home/shop/.deployer/deploy.php"
HEAD=$'<?php\nnamespace Deployer;\nrequire \'recipe/common.php\';\nset(\'cipi_rust_bin\', \'app\');\ntask(\'deploy\', [\'deploy:prepare\', \'deploy:publish\']);'
TAIL=$'// a line of the app\'s own, after the hook\nset(\'keep_releases\', 3);'
printf '{"shop":{"node_framework":"laravel-rust"}}\n' > "${TMP}/apps.json"
{ printf '%s\n' "$HEAD"; cat "$OLD"; printf '%s\n' "$TAIL"; } > "$DF"
WANT="${TMP}/want.php"; { printf '%s\n' "$HEAD"; cat "${LIB}/deployer/shared.php"; printf '%s\n' "$TAIL"; } > "$WANT"
out=$(H 'deployer_shared_ensure_hook shop; echo "rc=$?"')
[[ "$out" == "rc=0" ]] && pass "rc 0" || fail "ensure_hook: ${out}"
cmp -s "$DF" "$WANT" && pass "the block is today's, what is before and after it as it was" || fail "recipe: $(diff "$WANT" "$DF" | head -20)"
[[ "$(grep -c 'cipi:shared-dirs —' "$DF")" == 1 && "$(grep -c '^// cipi:shared-dirs end$' "$DF")" == 1 ]] && pass "one hook, not two" || fail "hooks: $(grep -c 'cipi:shared-dirs' "$DF")"
grep -q "has('cipi_rust_bin')" "$DF" && pass "the new guard is in the recipe" || fail "new guard missing"
php -l "$DF" >/dev/null 2>&1 && pass "the recipe is valid PHP" || fail "php -l: $(php -l "$DF" 2>&1)"
ino=$(stat -c %i "$DF")
out=$(H 'deployer_shared_ensure_hook shop; echo "rc=$?"')
[[ "$out" == "rc=0" ]] && cmp -s "$DF" "$WANT" && [[ "$(stat -c %i "$DF")" == "$ino" ]] && pass "again: nothing changes" || fail "again: ${out}"
# By hand: the last line of the hook gone — what to write again is not known, nothing is.
{ printf '%s\n' "$HEAD"; grep -vx '// cipi:shared-dirs end' "$OLD"; } > "$DF"; cp "$DF" "${TMP}/hand.php"
out=$(H 'deployer_shared_ensure_hook shop; echo "rc=$?"')
[[ "$out" == "rc=1" ]] && cmp -s "$DF" "${TMP}/hand.php" && pass "no last line (edited by hand): rc 1, the recipe as it was" || fail "hand: ${out}"
# No hook: appended, as before.
printf '%s\n' "$HEAD" > "$DF"
out=$(H 'deployer_shared_ensure_hook shop; echo "rc=$?"')
{ printf '%s\n' "$HEAD"; cat "${LIB}/deployer/shared.php"; } > "$WANT"
[[ "$out" == "rc=0" ]] && cmp -s "$DF" "$WANT" && pass "no hook: appended, as before" || fail "append: ${out} $(diff "$WANT" "$DF" | head -5)"
printf '{"shop":{"runtime":"node"}}\n' > "${TMP}/apps.json"
out=$(H 'deployer_shared_ensure_hook shop; echo "rc=$?"'); [[ "$out" == "rc=2" ]] && pass "a Node app: rc 2, not one of these" || fail "node: ${out}"

echo "--- migration 5.28.1: the recipes of every app with releases"
# Run for real, as self-update runs it, on a copy of lib/ whose /home/ is the
# sandbox's; sudo, id and crontab are stand-ins that know the apps below.
MIG="${TMP}/mig"
mkdir -p "$MIG/bin" "$MIG/cfg" "$MIG/log"
cp -r "$LIB" "$MIG/lib"
sed -i -e "s|/home/|${MIG}/home/|g" "$MIG/lib/common.sh" "$MIG/lib/yml.sh" "$MIG/lib/migrations/5.28.1.sh"
cp "${TMP}/bin/sudo" "$MIG/bin/sudo"
printf '%s\n' '#!/bin/bash' 'echo "no crontab for ${2:-}" >&2; exit 1' > "$MIG/bin/crontab"
printf '%s\n' '#!/bin/bash' 'case "${1:-}" in rusty|larav|gogo|nody|hand|fresh) exit 0 ;; ghost) exit 1 ;; esac' 'exec /usr/bin/id "$@"' > "$MIG/bin/id"
chmod +x "$MIG/bin/"*
printf '%s\n' '{"rusty":{"node_framework":"laravel-rust"},"larav":{},"gogo":{"node_framework":"laravel-go"},"nody":{"runtime":"node"},"hand":{},"fresh":{},"ghost":{}}' > "$MIG/cfg/apps.json"
for a in rusty larav gogo nody hand fresh; do mkdir -p "$MIG/home/${a}/.deployer"; done
{ printf '%s\n' "$HEAD"; cat "$OLD"; } > "$MIG/home/rusty/.deployer/deploy.php"
{ printf '%s\n' "$HEAD"; cat "$OLD"; } > "$MIG/home/larav/.deployer/deploy.php"
{ printf '%s\n' "$HEAD"; cat "$OLD"; } > "$MIG/home/gogo/.deployer/deploy.php"
printf '%s\n' "$HEAD" > "$MIG/home/nody/.deployer/deploy.php"
{ printf '%s\n' "$HEAD"; grep -vx '// cipi:shared-dirs end' "$OLD"; } > "$MIG/home/hand/.deployer/deploy.php"
{ printf '%s\n' "$HEAD"; cat "${LIB}/deployer/shared.php"; } > "$MIG/home/fresh/.deployer/deploy.php"
cp "$MIG/home/nody/.deployer/deploy.php" "${TMP}/nody.before"; cp "$MIG/home/hand/.deployer/deploy.php" "${TMP}/hand.before"
cp "$MIG/home/fresh/.deployer/deploy.php" "${TMP}/fresh.before"
migrate() {
    env -i PATH="$MIG/bin:/usr/local/bin:/usr/bin:/bin" HOME="$MIG" \
        CIPI_LIB="$MIG/lib" CIPI_CONFIG="$MIG/cfg" CIPI_LOG="$MIG/log" \
        bash -c 'set -euo pipefail; bash "${CIPI_LIB}/migrations/5.28.1.sh"' 2>&1
}
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && pass "migration 5.28.1 exits 0" || fail "migration exits ${rc}: ${out}"
grep -q 'the SQLite guard of 3 app(s)' <<< "$out" && pass "… and says 3 apps" || fail "migration said: ${out}"
ok=1; for a in rusty larav gogo; do
    { printf '%s\n' "$HEAD"; cat "${LIB}/deployer/shared.php"; } | cmp -s - "$MIG/home/${a}/.deployer/deploy.php" || ok=0
done
(( ok )) && pass "Laravel Rust, Laravel, Laravel Go: today's hook" || fail "a recipe was not updated"
cmp -s "${TMP}/nody.before" "$MIG/home/nody/.deployer/deploy.php" && pass "a Node app's recipe: not touched (no hook added by this migration)" || fail "nody changed"
cmp -s "${TMP}/hand.before" "$MIG/home/hand/.deployer/deploy.php" && grep -q 'hand: deploy.php not updated' <<< "$out" \
    && pass "a hook edited by hand: left as it is, and said" || fail "hand: ${out}"
cmp -s "${TMP}/fresh.before" "$MIG/home/fresh/.deployer/deploy.php" && pass "a recipe already up to date: not counted, not changed" || fail "fresh changed"
rc=0; out=$(migrate) || rc=$?
[[ $rc -eq 0 ]] && ! grep -qE 'the SQLite guard of [0-9]+ app' <<< "$out" && pass "run again: nothing to update (the hook edited by hand is said again)" || fail "again: rc=${rc} ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
