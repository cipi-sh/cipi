#!/bin/bash
# cipi app edit <app> --php=X.Y goes to the end on an app with no crontab or
# no shared/.env.
#  The report: on a custom app with WordPress installed on it,
#    → PHP 8.5 → 8.6...
#    sed: can't read /home/<app>/shared/.env: No such file or directory
#    [ERROR] Stopped unexpectedly at common.sh:… in app_as() (exit 2)
#  A custom app has no shared/.env, and the sed of CIPI_PHP_VERSION ran on it
#  unconditionally. Before that, an app with no crontab stopped on
#  `crontab -l | sed | crontab -`, which fails under pipefail. Either way the
#  FPM pool had already moved and apps.json still named the old PHP.
# Run from repo root: bash tests/verify-app-edit-php-missing-files.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== app edit --php: no crontab, no shared/.env ==="

bash -n "${LIB}/app.sh" && pass "app.sh parses" || fail "app.sh parse"
# From the crontab to apps.json: the part of app_edit that touches the app's
# own files. /home becomes a temporary directory.
block=$(sed -n '/^app_edit() {/,/^}/p' "${LIB}/app.sh" \
    | sed -n '/^ *reload_supervisor$/,/app_set "\$app" php "\$np"/p' | sed '1d')
[[ -n "$block" ]] && grep -q 'app_set "\$app" php' <<< "$block" \
    && pass "the PHP change is in app_edit" || { fail "the PHP change was not found in app_edit"; exit 1; }
export BLOCK="$block"

run() {   # <has crontab: 1|""> <has shared/.env: 1|"">
    local h; h=$(mktemp -d)
    mkdir -p "$h/web/.deployer" "$h/web/shared"
    printf "alias php='/usr/bin/php8.5'\n" > "$h/web/.bashrc"
    printf "set('bin/php', '/usr/bin/php8.5');\nset('bin/composer', '/usr/bin/php8.5 /usr/local/bin/composer');\n" > "$h/web/.deployer/deploy.php"
    [[ -n "$2" ]] && printf 'APP_ENV=production\nCIPI_PHP_VERSION=8.5\n' > "$h/web/shared/.env"
    [[ -n "$1" ]] && printf '* * * * * /usr/bin/php8.5 /home/web/artisan schedule:run\n' > "$h/cron"
    H="$h" HAS_CRON="$1" bash -c 'set -euo pipefail
crontab() {   # -u <app> -l | -u <app> -
    if [[ "$3" == "-l" ]]; then [[ -n "$HAS_CRON" ]] || { echo "no crontab for $2" >&2; return 1; }; cat "$H/cron"
    else cat > "$H/cron"; fi
}
_app_own_check() { :; }
app_as() { shift; "$@"; }
app_read() { cat -- "$2" 2>/dev/null; }
app_sed() { local f="$2"; shift 2; sed -i "$@" "$f"; }
app_set() { echo "SET $2=$3"; }
success() { echo "OK $*"; }
edit() {
    local app=web cur_php=8.5 np=8.6
    eval "${BLOCK//\/home\//$H/}"
    echo "NEXT"
}
edit' 2>&1 < /dev/null || true
    [[ -f "$h/cron" ]] && { echo "CRON:"; cat "$h/cron"; }
    [[ -f "$h/web/shared/.env" ]] && { echo "ENV:"; cat "$h/web/shared/.env"; }
    echo "RC:"; grep -h 'php8' "$h/web/.bashrc" "$h/web/.deployer/deploy.php"
    rm -rf "$h"
}

for c in "1|1" "1|" "|1" "|"; do
    IFS='|' read -r cron env <<< "$c"
    label="crontab=$([[ -n "$cron" ]] && echo yes || echo no) shared/.env=$([[ -n "$env" ]] && echo yes || echo no)"
    out=$(run "$cron" "$env")
    grep -q '^SET php=8.6$' <<< "$out" && grep -q '^NEXT$' <<< "$out" \
        && pass "${label}: goes to the end, apps.json on 8.6" || fail "${label}: stopped — ${out//$'\n'/ | }"
    ! grep -q 'php8\.5' <<< "$(sed -n '/^RC:/,$p' <<< "$out")" \
        && pass "${label}: .bashrc and deploy.php on 8.6" || fail "${label}: .bashrc/deploy.php — ${out//$'\n'/ | }"
    if [[ -n "$cron" ]]; then
        grep -q '/usr/bin/php8.6 /home/web/artisan' <<< "$out" && ! grep -q 'php8\.5 /home/web' <<< "$out" \
            && pass "${label}: crontab on 8.6" || fail "${label}: crontab — ${out//$'\n'/ | }"
    else
        ! grep -q '^CRON:' <<< "$out" && pass "${label}: no crontab made" || fail "${label}: a crontab was made"
    fi
    if [[ -n "$env" ]]; then
        grep -q '^CIPI_PHP_VERSION=8.6$' <<< "$out" && pass "${label}: CIPI_PHP_VERSION=8.6" || fail "${label}: .env — ${out//$'\n'/ | }"
    else
        ! grep -q '^ENV:' <<< "$out" && pass "${label}: no shared/.env made" || fail "${label}: a shared/.env was made"
    fi
done

# The same lines in `cipi sync import --update`, for an app whose PHP on the
# source is not the one it has here: a custom app (no crontab, no shared/.env)
# stopped the import there — after its FPM pool had moved, before apps.json
# was updated, and with the apps after it in the archive not imported.
echo "--- cipi sync import --update: the same PHP change"
bash -n "${LIB}/sync.sh" && pass "sync.sh parses" || fail "sync.sh parse"
sblock=$(sed -n '/^_sync_update_app() {/,/^}/p' "${LIB}/sync.sh" \
    | sed -n '/^ *# 5\. PHP version change$/,/success "PHP → \${php_ver}"/p' | sed -n '/^ *reload_supervisor$/,$p' | sed '1d')
[[ -n "$sblock" ]] && grep -q 'CIPI_PHP_VERSION' <<< "$sblock" \
    && pass "the PHP change is in _sync_update_app" || { fail "the PHP change was not found in _sync_update_app"; exit 1; }
export SBLOCK="$sblock"

run_sync() {   # <has crontab: 1|""> <has shared/.env: 1|"">
    local h; h=$(mktemp -d)
    mkdir -p "$h/web/.deployer" "$h/web/shared"
    printf "alias php='/usr/bin/php8.5'\n" > "$h/web/.bashrc"
    printf "set('bin/php', '/usr/bin/php8.5');\nset('bin/composer', '/usr/bin/php8.5 /usr/local/bin/composer');\n" > "$h/web/.deployer/deploy.php"
    [[ -n "$2" ]] && printf 'APP_ENV=production\nCIPI_PHP_VERSION=8.5\n' > "$h/web/shared/.env"
    [[ -n "$1" ]] && printf '* * * * * /usr/bin/php8.5 /home/web/artisan schedule:run\n' > "$h/cron"
    H="$h" HAS_CRON="$1" bash -c 'set -euo pipefail
crontab() {   # -u <app> -l | -u <app> -
    if [[ "$3" == "-l" ]]; then [[ -n "$HAS_CRON" ]] || { echo "no crontab for $2" >&2; return 1; }; cat "$H/cron"
    else cat > "$H/cron"; fi
}
app_read() { cat -- "$2" 2>/dev/null; }
app_sed() { local f="$2"; shift 2; sed -i "$@" "$f"; }
success() { echo "OK $*"; }
update() {
    local app=web cur_php=8.5 php_ver=8.6 home="$H/web"
    eval "$SBLOCK"
    echo "NEXT"
}
update' 2>&1 < /dev/null || true
    [[ -f "$h/cron" ]] && { echo "CRON:"; cat "$h/cron"; }
    [[ -f "$h/web/shared/.env" ]] && { echo "ENV:"; cat "$h/web/shared/.env"; }
    echo "RC:"; grep -h 'php8' "$h/web/.bashrc" "$h/web/.deployer/deploy.php"
    rm -rf "$h"
}

for c in "1|1" "1|" "|1" "|"; do
    IFS='|' read -r cron env <<< "$c"
    label="import, crontab=$([[ -n "$cron" ]] && echo yes || echo no) shared/.env=$([[ -n "$env" ]] && echo yes || echo no)"
    out=$(run_sync "$cron" "$env")
    grep -q '^OK PHP → 8.6$' <<< "$out" && grep -q '^NEXT$' <<< "$out" \
        && pass "${label}: goes to the end, the import goes on" || fail "${label}: stopped — ${out//$'\n'/ | }"
    ! grep -q 'php8\.5' <<< "$(sed -n '/^RC:/,$p' <<< "$out")" \
        && pass "${label}: .bashrc and deploy.php on 8.6" || fail "${label}: .bashrc/deploy.php — ${out//$'\n'/ | }"
    if [[ -n "$cron" ]]; then
        grep -q '/usr/bin/php8.6 /home/web/artisan' <<< "$out" && ! grep -q 'php8\.5 /home/web' <<< "$out" \
            && pass "${label}: crontab on 8.6" || fail "${label}: crontab — ${out//$'\n'/ | }"
    else
        ! grep -q '^CRON:' <<< "$out" && pass "${label}: no crontab made" || fail "${label}: a crontab was made"
    fi
    if [[ -n "$env" ]]; then
        grep -q '^CIPI_PHP_VERSION=8.6$' <<< "$out" && pass "${label}: CIPI_PHP_VERSION=8.6" || fail "${label}: .env — ${out//$'\n'/ | }"
    else
        ! grep -q '^ENV:' <<< "$out" && pass "${label}: no shared/.env made" || fail "${label}: a shared/.env was made"
    fi
done

echo ""
echo "  ${PASS} OK, ${FAIL} FAIL"
[[ $FAIL -eq 0 ]]
