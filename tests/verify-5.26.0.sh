#!/bin/bash
# Cipi 5.26.0
#  - the post-deploy check of an app with no healthcheck answers 2 without
#    going through the ERR trap ("Stopped unexpectedly at health.sh");
#  - Octane behind an upstream with PHP-FPM as its backup, and no
#    octane:reload after the restart that already loaded the new release;
#  - --shared-dirs for every type with releases (Laravel, Octane, Symfony,
#    WordPress, Laravel Rust, Laravel Go): the list, app edit, cipi.yml,
#    previews, sync, and the recipe with a real Deployer — what is shared,
#    seeded from the live release, and the SQLite guard;
#  - the rest of the release, section by section below.
# Needs jq; the recipe tests need php, git and Deployer (/usr/local/bin/dep or
# CIPI_TEST_DEP=/path/to/deployer.phar), nginx -t needs nginx: skipped without.
# Run from repo root: bash tests/verify-5.26.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.26.0 ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in common.sh app.sh health.sh node.sh yml.sh preview.sh sync.sh cipi-node-switch.sh gui.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

mkdir -p "${TMP}/bin" "${TMP}/state" "${TMP}/cfg" "${TMP}/log" "${TMP}/home/shop/.deployer" "${TMP}/home/shop/shared"
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${TMP}/bin/sudo"
chmod +x "${TMP}/bin/sudo"
cat > "${TMP}/h.sh" <<EOH
export PATH="${TMP}/bin:\$PATH" CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" NODE_STATE_DIR="${TMP}/state"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "${TMP}/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "${TMP}/apps.json"; }
ensure_apps_json_api_access() { :; }; _update_apps_public() { :; }
cipi_notify() { :; }; log_action() { :; }
source "${LIB}/node.sh"; source "${LIB}/app.sh" 2>/dev/null; source "${LIB}/yml.sh"
for fn in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir \
          shared_dirs_recipe_write deployer_shared_ensure_hook; do
    eval "\$(declare -f \$fn | sed -e 's|/home/|${TMP}/home/|g')"
done
eval "\$(declare -f nginx_octane_upstream_write | sed -e 's|/etc/nginx/conf.d|${TMP}/nginx|g')"
nginx_octane_upstream_file() { printf '%s/nginx/cipi-octane-app-%s.conf' "${TMP}" "\$1"; }
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }

echo "--- post-deploy check of an app with no healthcheck"
# The ERR trap and errexit of cipi itself, around the real function.
cat > "${TMP}/pd.sh" <<EOS
set -euo pipefail
source "${TMP}/h.sh"
_cipi_unexpected_stop() { local rc=\$?; (( BASH_SUBSHELL == 0 )) || return 0; [[ \$- == *e* ]] || return 0; echo "[ERROR] Stopped unexpectedly (exit \${rc})"; }
set -E; trap _cipi_unexpected_stop ERR
source "${LIB}/health.sh"
app_exists() { return 0; }
deploy_post_release_verify() { local rc=2; return \$rc; }
_health_postdeploy_cmd shop --auto
EOS
out=$(bash "${TMP}/pd.sh" 2>&1); rc=$?
[[ $rc -eq 2 && "$out" != *"Stopped unexpectedly"* ]] && pass "--auto: exit 2 (not configured), no false error" || fail "--auto: rc=${rc} ${out}"
sed -i 's/local rc=2; return \$rc;/return 0;/' "${TMP}/pd.sh"
out=$(bash "${TMP}/pd.sh" 2>&1); rc=$?
[[ $rc -eq 0 && -z "$out" ]] && pass "--auto: a healthy release still exits 0" || fail "--auto ok: rc=${rc} ${out}"
sed -i 's/deploy_post_release_verify() { return 0; }/deploy_post_release_verify() { return 1; }/' "${TMP}/pd.sh"
out=$(bash "${TMP}/pd.sh" 2>&1); rc=$?
[[ $rc -eq 1 && "$out" != *"Stopped unexpectedly"* ]] && pass "--auto: an unhealthy release exits 1, reported by the deploy" || fail "--auto bad: rc=${rc} ${out}"

echo "--- Octane: PHP-FPM behind the server"
mkdir -p "${TMP}/nginx"
H 'nginx_octane_upstream_write shop 8123' >/dev/null && U="${TMP}/nginx/cipi-octane-app-shop.conf"
if [[ -f "${U:-/nonexistent}" ]]; then
    grep -q 'upstream cipi_octane_shop {' "$U" && grep -q 'server 127.0.0.1:8123 max_fails=0;' "$U" \
        && grep -q 'server unix:/run/cipi-octane-shop.sock backup;' "$U" && pass "upstream: Octane first, never marked down; PHP-FPM as backup" || fail "upstream: $(cat "$U")"
    grep -q 'listen unix:/run/cipi-octane-shop.sock;' "$U" && grep -q 'root /home/shop/current/public;' "$U" \
        && grep -q 'fastcgi_pass unix:/run/php/shop.sock;' "$U" && pass "backup: the live release through the app's pool" || fail "backup server"
    grep -q 'location = /index.php {' "$U" && grep -q 'location ~ \\.php\$ { return 404; }' "$U" && pass "backup runs the front controller alone" || fail "backup php"
    grep -q 'fastcgi_param REMOTE_ADDR 127.0.0.1;' "$U" && pass "backup sees what Octane sees: nginx at 127.0.0.1, the Forwarded headers" || fail "remote addr"
    m1=$(stat -c %Y "$U"); sleep 1; H 'nginx_octane_upstream_write shop 8123' >/dev/null
    [[ "$(stat -c %Y "$U")" == "$m1" ]] && pass "unchanged: not written again" || fail "rewritten for nothing"
    H 'nginx_octane_upstream_write shop 8124' >/dev/null; grep -q '127.0.0.1:8124 max_fails=0' "$U" && pass "a new port is written" || fail "port change"
else
    fail "nginx_octane_upstream_write wrote nothing"
fi
H 'nginx_octane_upstream_write "../x" 8123' >/dev/null && fail "a bad app name was written" || pass "a bad app name is refused"
grep -q 'nginx_octane_upstream_name' "${LIB}/app.sh" && grep -q 'proxy_pass http://${octane_target}\\$suffix;' "${LIB}/app.sh" \
    && grep -q 'proxy_next_upstream error;' "${LIB}/app.sh" && pass "the vhost proxies to the upstream, never replaying a request Octane got" || fail "vhost"
grep -q 'nginx_octane_upstream_remove "$app";' "${LIB}/app.sh" && pass "deleting the app removes it" || fail "delete"
! grep -q "^after('deploy:symlink', 'octane:reload');" "${LIB}/deployer/laravel-octane.php" && grep -q "^task('octane:reload'" "${LIB}/deployer/laravel-octane.php" \
    && pass "no octane:reload after the restart (the task stays, by hand)" || fail "octane:reload hook"
if command -v nginx >/dev/null 2>&1; then
    mkdir -p "${TMP}/ngx/logs" "${TMP}/ngx/run"
    sed -e "s|/run/cipi-octane-shop.sock|${TMP}/ngx/run/o.sock|g; s|/var/log/cipi-apps/shop|${TMP}/ngx/logs|g; s|include fastcgi_params;|include /etc/nginx/fastcgi_params;|" "$U" > "${TMP}/ngx/octane.conf"
    cat > "${TMP}/ngx/nginx.conf" <<EON
pid ${TMP}/ngx/nginx.pid; error_log ${TMP}/ngx/logs/e.log;
events {}
http {
    map \$http_upgrade \$connection_upgrade { default upgrade; '' close; }
    include ${TMP}/ngx/octane.conf;
    server { listen 127.0.0.1:18089;
        location / { set \$suffix ""; proxy_pass http://cipi_octane_shop\$suffix; proxy_next_upstream error; } }
}
EON
    nginx -t -p "${TMP}/ngx" -c "${TMP}/ngx/nginx.conf" >/dev/null 2>&1 && pass "nginx -t accepts the upstream and the backup server" || fail "nginx -t: $(nginx -t -p "${TMP}/ngx" -c "${TMP}/ngx/nginx.conf" 2>&1 | tail -3)"
    # What a request meets: Octane down → the backup answers; Octane up → Octane.
    # The backup's PHP-FPM is stood in for by a fixed answer: nginx's part is under test.
    sed -i 's|location = /index.php {|location = /index.php { return 200 "backup\\n";|; s|location / {|location / { return 200 "backup\\n";|' "${TMP}/ngx/octane.conf"
    sed -i 's|^pid |user root; pid |' "${TMP}/ngx/nginx.conf"
    [[ $(id -u) -eq 0 ]] || sed -i 's|^user root; ||' "${TMP}/ngx/nginx.conf"
    sed -i 's|8124|18123|' "${TMP}/ngx/octane.conf"
    if nginx -p "${TMP}/ngx" -c "${TMP}/ngx/nginx.conf" 2>"${TMP}/ngx/start.err"; then
        sleep 0.5
        [[ "$(curl -s --max-time 5 http://127.0.0.1:18089/)" == backup ]] && pass "Octane down: the backup answers, no 502" || fail "octane down: $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18089/)"
        printf 'import http.server\nclass H(http.server.BaseHTTPRequestHandler):\n    def do_GET(s):\n        s.send_response(200); s.end_headers(); s.wfile.write(b"octane\\n")\n    def log_message(s,*a): pass\nhttp.server.HTTPServer(("127.0.0.1",18123),H).serve_forever()\n' > "${TMP}/octane.py"
        python3 "${TMP}/octane.py" & OCT=$!; sleep 0.7
        [[ "$(curl -s --max-time 5 http://127.0.0.1:18089/)" == octane && "$(curl -s --max-time 5 http://127.0.0.1:18089/)" == octane ]] && pass "Octane up again: every request goes to Octane at once (max_fails=0)" || fail "octane up"
        kill "$OCT" 2>/dev/null; wait "$OCT" 2>/dev/null
        nginx -p "${TMP}/ngx" -c "${TMP}/ngx/nginx.conf" -s stop 2>/dev/null
    else
        echo "  (nginx could not be started here: request test skipped — $(tail -1 "${TMP}/ngx/start.err"))"
    fi
else
    echo "  (nginx not installed: nginx -t skipped)"
fi

echo "--- shared directories: the list"
ok()  { local o; o=$(H "shared_dirs_clean $1 '$2' '${4:-}'") && [[ "$o" == "$3" ]] && pass "$1 '$2' → '$3'" || fail "$1 '$2' → '${o}'"; }
bad() { H "shared_dirs_clean $1 '$2' '${3:-}'" >/dev/null && fail "$1: accepted '$2'" || pass "$1: refused '$2'"; }
ok laravel "public/uploads" public/uploads
ok laravel " public/uploads/ , ./media " public/uploads,media
ok laravel none ""; ok laravel "" ""
ok symfony "public/uploads,var/data" public/uploads,var/data
ok wordpress "wp-content/languages" wp-content/languages
ok rust "uploads" uploads; ok go "storage-extra" storage-extra
for d in storage storage/app public bootstrap/cache vendor app/x/../y .env .git/x node_modules a//b /etc '*' 'a b' public/build; do bad laravel "$d"; done
for d in var/log var/log/x var/sessions var var/cache public; do bad symfony "$d"; done
bad wordpress wp-content/uploads; bad wordpress wp-content/uploads/2026; bad wordpress web/app/uploads web; bad wordpress wp-content
bad rust storage/app; bad go bin; bad laravel a,a/b; bad laravel a,b,c,d,e,f,g,h,i,j,k; bad custom uploads; bad node media

echo "--- shared directories: create, edit, show"
LAR='{"shop":{"domain":"shop.test","php":"8.4","branch":"main","repository":"git@github.com:a/b.git"}}'
echo "$LAR" > "${TMP}/apps.json"
printf "<?php\nnamespace Deployer;\nrequire 'recipe/laravel.php';\nadd('shared_dirs', ['storage']);\n" > "${TMP}/home/shop/.deployer/deploy.php"
E() { H "parse_args() { :; }; _app_webhook_endpoint_again() { :; }; app_edit_args() { :; }; for a in $*; do k=\${a%%=*}; k=\${k#--}; k=\${k//-/_}; v=\${a#*=}; [[ \"\$a\" == *=* ]] || v=true; printf -v \"ARG_\$k\" '%s' \"\$v\"; done; app_edit shop"; }
sd() { jq -r '.shop.shared_dirs // "-"' "${TMP}/apps.json"; }
out=$(E '--shared-dirs=public/uploads,media'); rc=$?
[[ $rc -eq 0 && "$(sd)" == "public/uploads,media" ]] && pass "edit: kept in apps.json" || fail "edit: rc=${rc} $(sd) ${out}"
[[ "$(jq -c .dirs "${TMP}/home/shop/.deployer/shared.json" 2>/dev/null)" == '["public/uploads","media"]' ]] && pass "edit: ~/.deployer/shared.json written for the recipe" || fail "shared.json: $(cat "${TMP}/home/shop/.deployer/shared.json" 2>&1)"
grep -q 'cipi:shared-dirs' "${TMP}/home/shop/.deployer/deploy.php" && [[ "$(grep -c 'cipi:shared-dirs —' "${TMP}/home/shop/.deployer/deploy.php")" == 1 ]] \
    && pass "edit: the hook appended to the recipe, once" || fail "hook: $(grep -c 'cipi:shared-dirs' "${TMP}/home/shop/.deployer/deploy.php")"
[[ "$out" == *"storage, public/uploads, media"* ]] && pass "edit: says everything that is shared, the type's first" || fail "edit message: ${out}"
out=$(E '--shared-dirs=media'); [[ "$out" == *"public/uploads is no longer shared"* && "$(grep -c 'cipi:shared-dirs —' "${TMP}/home/shop/.deployer/deploy.php")" == 1 ]] \
    && pass "edit: one less is named, the hook not added twice" || fail "edit less: ${out}"
E '--shared-dirs=storage/app' >/dev/null; [[ $? -eq 1 && "$(sd)" == media ]] && pass "edit: inside storage/ refused, nothing changed" || fail "edit storage"
E '--shared-dirs' >/dev/null; [[ $? -eq 1 ]] && pass "edit: --shared-dirs needs a value" || fail "edit no value"
out=$(E '--shared-dirs=none'); [[ "$(sd)" == - && "$(jq -c .dirs "${TMP}/home/shop/.deployer/shared.json")" == '[]' ]] && pass "edit: none — only what the type shares" || fail "edit none: ${out}"
echo "$LAR" | jq '.shop.custom = true' > "${TMP}/apps.json"
E '--shared-dirs=uploads' >/dev/null; [[ $? -eq 1 ]] && pass "edit: a custom app has no releases, refused" || fail "edit custom"
grep -q '"Shared dirs" "$(app_get "$app" shared_dirs)"' "${LIB}/app.sh" && pass "app show prints them" || fail "app show"
grep -q 'node_shared_dirs, shared_dirs' "${LIB}/common.sh" && pass "apps-public.json carries them (API, panel)" || fail "public json"
grep -q 'shared_new=$(shared_dirs_clean "$shared_kind" "${ARG_shared_dirs}" "$docroot")' "${LIB}/app.sh" \
    && grep -q '\[\[ -n "$shared_new" \]\] && app_set "$app_user" shared_dirs "$shared_new"' "${LIB}/app.sh" && pass "create: checked before anything is made, kept before the recipe" || fail "create"
grep -q 'PREVIEW_ARGS+=(--shared-dirs="$v")' "${LIB}/preview.sh" && [[ "$(grep -c 'PREVIEW_ARGS+=(--shared-dirs="$v")' "${LIB}/preview.sh")" == 2 ]] && pass "previews: the same list, every type" || fail "preview"
grep -q '_sync_export_extra_shared "$app" "$ad"' "${LIB}/sync.sh" && [[ "$(grep -c '_sync_import_extra_shared "$app" "$ad"' "${LIB}/sync.sh")" -ge 2 ]] \
    && grep -q 'shared-extra.tar.gz" -C "${home}/shared/"' "${LIB}/sync.sh" && grep -q '"--shared-dirs=${v}"' "${LIB}/sync.sh" \
    && pass "sync: the list goes with the app, the files with --with-storage" || fail "sync"

echo "--- shared directories: cipi.yml"
echo "$LAR" > "${TMP}/apps.json"
mkdir -p "${TMP}/home/shop/current"; Y="${TMP}/home/shop/current/cipi.yml"
printf 'version: 1\ndeploy:\n  shared_dirs: [public/uploads/, var/data]\n' > "$Y"
[[ "$(H "_yml_parse '$Y' shop" | jq -r '.data.deploy.shared_dirs')" == "public/uploads,var/data" ]] && pass "validator: a list" || fail "validator: $(H "_yml_parse '$Y' shop")"
printf 'version: 1\ndeploy:\n  shared_dirs: ["../x"]\n' > "$Y"
out=$(H "_yml_parse '$Y' shop"); [[ "$out" == *'"ok": false'* ]] && pass "validator: ../x refused" || fail "validator ../x: $(H "_yml_parse '$Y' shop" | head -c 300)"
printf 'version: 1\ndeploy:\n  shared_dirs: [public/uploads]\n' > "$Y"
grep -q 'shared-dirs||shared directories:' "${LIB}/yml.sh" && grep -q '        shared-dirs)' "${LIB}/yml.sh" && pass "plan and apply know the action" || fail "plan/apply"
grep -q '# shared_dirs: \[public/uploads\]' <<< "$(H '_yml_generate shop')" && pass "generate: a hint when there are none" || fail "generate none"
echo "$LAR" | jq '.shop.shared_dirs = "public/uploads,media"' > "${TMP}/apps.json"
H '_yml_generate shop' > "$Y"
[[ "$(H "_yml_parse '$Y' shop" | jq -r '.data.deploy.shared_dirs')" == "public/uploads,media" ]] && pass "generate: what it writes reads back the same" || fail "generate: $(sed -n '/^deploy:/,/^$/p' "$Y")"

echo "--- shared directories and the SQLite guard: the recipe"
DEP=""; for c in /usr/local/bin/dep "${CIPI_TEST_DEP:-}"; do [[ -n "$c" && -f "$c" ]] && DEP="$c" && break; done
if [[ -z "$DEP" ]] || ! command -v php >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
    echo "  (skipped: needs php, git and Deployer — CIPI_TEST_DEP=/path/to/deployer.phar)"
else
    D="${TMP}/dep"; R="${TMP}/repo"; mkdir -p "${D}/.deployer" "${D}/shared" "$R"
    g() { git -C "$R" -c user.name=t -c user.email=t@t.test "$@" >/dev/null 2>&1; }
    g init -b main; mkdir -p "$R/public/uploads" "$R/database"; echo seed > "$R/public/uploads/seed.txt"; echo x > "$R/database/.gitkeep"; g add -A; g commit -m 1
    # The type's own (storage), Cipi's hook appended as on a server; the rest of a deploy is not needed here.
    { printf "<?php\nnamespace Deployer;\nrequire 'recipe/common.php';\nset('application', 'shop');\nset('repository', '%s');\nset('branch', 'main');\nset('deploy_path', '%s');\nset('keep_releases', 2);\nset('shared_files', ['.env']);\nset('shared_dirs', ['storage']);\nset('writable_dirs', []);\nlocalhost();\n" "$R" "$D"
      printf "task('deploy', ['deploy:prepare', 'deploy:publish']);\nafter('deploy:failed', 'deploy:unlock');\n"
      cat "${LIB}/deployer/shared.php"; } > "${D}/.deployer/deploy.php"
    php -l "${D}/.deployer/deploy.php" >/dev/null 2>&1 && pass "the recipe with the hook is valid PHP" || fail "php -l: $(php -l "${D}/.deployer/deploy.php" 2>&1)"
    env_() { printf '%s\n' "$@" > "${D}/shared/.env"; }
    cfg() { printf '{"dirs":[%s]}\n' "$1" > "${D}/.deployer/shared.json"; }
    deploy() { php "$DEP" deploy -f "${D}/.deployer/deploy.php" --no-interaction > "${TMP}/dep.log" 2>&1; }
    env_ 'APP_KEY=x'; cfg ''; deploy && [[ -d "${D}/current/public/uploads" && ! -L "${D}/current/public/uploads" && -L "${D}/current/storage" ]] \
        && pass "without the setting, as before: storage/ shared, the rest the release's" || fail "default: $(tail -8 "${TMP}/dep.log")"
    echo photo > "${D}/current/public/uploads/photo.jpg"
    cfg '"public/uploads","var/data"'; deploy
    [[ -L "${D}/current/public/uploads" && "$(cat "${D}/shared/public/uploads/photo.jpg" 2>/dev/null)" == photo ]] && pass "shared for the first time: the live release's uploads come along" || fail "seed: $(tail -8 "${TMP}/dep.log")"
    [[ -L "${D}/current/var/data" && -d "${D}/shared/var/data" && -L "${D}/current/storage" && -L "${D}/current/.env" ]] && pass "a directory in no checkout is made and linked; the type's stay" || fail "nested"
    echo new > "${D}/current/public/uploads/new.jpg"; deploy; deploy
    [[ "$(cat "${D}/current/public/uploads/new.jpg" 2>/dev/null)" == new && "$(cat "${D}/current/public/uploads/photo.jpg" 2>/dev/null)" == photo ]] && pass "uploads survive deploys" || fail "lost"
    cfg '"../etc"'; deploy && fail "a bad directory in shared.json was taken" || pass "a bad directory in shared.json stops the deploy"
    cfg '"public/uploads"'
    # The guard: SQLite in the release stops the deploy, in storage/ or a shared directory it does not.
    for url in 'sqlite://database/db.sqlite?mode=rwc' 'sqlite:database/db.sqlite' "sqlite:///${D}/current/database/db.sqlite" 'sqlite:///%kernel.project_dir%/var/app.db'; do
        n=$(ls "${D}/releases" | wc -l); env_ "DATABASE_URL=${url}"
        if deploy; then fail "SQLite in the release not stopped: ${url}"; else
            grep -q "inside the release" "${TMP}/dep.log" && pass "stopped: ${url}" || fail "stopped for another reason: ${url} $(tail -5 "${TMP}/dep.log")"; fi
        [[ "$(readlink "${D}/current")" == "$(readlink "${D}/current")" ]]
    done
    for url in 'sqlite://storage/app/database.sqlite?mode=rwc' 'sqlite:storage/database.sqlite' "sqlite:///${D}/shared/storage/x.db" 'sqlite::memory:' 'sqlite:///var/lib/x/y.db' 'postgres://u:p@127.0.0.1/db' 'sqlite://public/uploads/db.sqlite'; do
        env_ "DATABASE_URL=${url}"; deploy && pass "goes on: ${url}" || fail "stopped: ${url} $(tail -5 "${TMP}/dep.log")"
    done
    env_ 'DB_CONNECTION=sqlite'; deploy && fail "Laravel's default database/database.sqlite not stopped" || pass "Laravel: DB_CONNECTION=sqlite with no DB_DATABASE (database/database.sqlite) stopped"
    env_ 'DB_CONNECTION=sqlite' "DB_DATABASE=${D}/shared/storage/database.sqlite"; deploy && pass "Laravel: DB_DATABASE in shared/storage goes on" || fail "laravel storage: $(tail -5 "${TMP}/dep.log")"
    env_ 'DB_CONNECTION="sqlite"' "DB_DATABASE='${D}/current/database/database.sqlite'"; deploy && fail "quoted DB_DATABASE in current/ not stopped" || pass "Laravel: a quoted path inside current/ stopped"
    echo data > "$R/database/ref.sqlite"; g add -A; g commit -m ref
    env_ 'DATABASE_URL=sqlite://database/ref.sqlite'; deploy && grep -q "comes with the repository" "${TMP}/dep.log" \
        && pass "a SQLite file the repository carries is its own: goes on, and says so" || fail "tracked: $(tail -5 "${TMP}/dep.log")"
    env_ 'DATABASE_URL=sqlite://database/db.sqlite'; echo live > "${D}/current/database/db.sqlite" 2>/dev/null
    deploy; grep -q "The live release has the file now" "${TMP}/dep.log" && pass "the message says the live release has it, and to copy it first" || fail "live hint: $(tail -6 "${TMP}/dep.log")"
    [[ -z "$(ls "${D}/.dep" 2>/dev/null | grep -i lock)" ]] && pass "a stopped deploy leaves no lock" || fail "lock left"
fi

echo "--- switch: recreate (an app that cannot run twice)"
grep -q 'switch: (if .node_switch == "recreate" then "recreate" else "bluegreen" end),' "${LIB}/node.sh" && pass "the state file carries the switch, blue/green unless told" || fail "state"
for v in recreate stop-start bluegreen blue-green default; do
    o=$(H "_app_switch_normalize $v"); [[ "$o" == recreate || "$o" == bluegreen ]] && pass "--switch=${v} → ${o}" || fail "normalize ${v}: ${o}"
done
H '_app_switch_normalize sideways' >/dev/null && fail "--switch=sideways taken" || pass "--switch=sideways refused"
NODEAPP='{"shop":{"domain":"shop.test","php":"8.4","custom":true,"runtime":"node","node_mode":"ssr","node_version":"22","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101],"node_framework":"laravel-rust","branch":"main"}}'
echo "$NODEAPP" > "${TMP}/apps.json"
out=$(E '--switch=recreate'); rc=$?
[[ $rc -eq 0 && "$(jq -r .shop.node_switch "${TMP}/apps.json")" == recreate && "$(jq -r .switch "${TMP}/state/shop.json" 2>/dev/null)" == recreate ]] \
    && pass "edit: kept in apps.json and in the state file the switch reads" || fail "edit switch: rc=${rc} ${out}"
out=$(E '--switch=bluegreen'); [[ "$(jq -r '.shop.node_switch // "-"' "${TMP}/apps.json")" == - && "$(jq -r .switch "${TMP}/state/shop.json")" == bluegreen ]] && pass "edit: back to blue/green" || fail "edit bluegreen: ${out}"
echo "$NODEAPP" | jq '.shop.node_mode = "spa"' > "${TMP}/apps.json"
E '--switch=recreate' >/dev/null; [[ $? -eq 1 ]] && pass "edit: a static or SPA app has no server to switch, refused" || fail "edit spa"
echo "$LAR" > "${TMP}/apps.json"; E '--switch=recreate' >/dev/null; [[ $? -eq 1 ]] && pass "edit: refused for a PHP-FPM app" || fail "edit laravel"
if [[ "$(id -u)" -eq 0 ]]; then
    R="${TMP}/sw"; SB="$R/bin"; mkdir -p "$SB" "$R/state" "$R/sup" "$R/ngx" "$R/lock" "$R/log" "$R/node/24/bin" "$R/home/blog/releases/1" "$R/home/blog/releases/2" "$R/home/blog/logs"
    : > "$R/node/24/bin/node"; chmod +x "$R/node/24/bin/node"
    sed -e "s#/var/lib/cipi/node/#${R}/state/#g" -e "s#/home/#${R}/home/#g" -e "s#/var/log/cipi-apps#${R}/log#g" -e "s#/etc/supervisor/conf.d/#${R}/sup/#g" \
        -e "s#/etc/nginx/conf.d/#${R}/ngx/#g" -e "s#/run/lock/#${R}/lock/#g" -e "s#/opt/cipi/node/#${R}/node/#g" "${LIB}/cipi-node-switch.sh" > "$R/switch"
    cat > "$SB/supervisorctl" <<STUB
#!/bin/bash
echo "supervisorctl \$*" >> "$R/calls"
case "\$1" in status) shift; for p in "\$@"; do echo "\$p RUNNING pid 1, uptime 0:00:10"; done ;; esac
exit 0
STUB
    printf '#!/bin/bash\necho "nginx $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/nginx"
    printf '#!/bin/bash\necho "systemctl $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/systemctl"
    printf '#!/bin/bash\necho "curl" >> "%s/calls"; cat "%s/http" 2>/dev/null || echo 200\n' "$R" "$R" > "$SB/curl"
    printf '#!/bin/bash\nexit 0\n' > "$SB/ss"; cp "$SB/ss" "$SB/flock"; cp "$SB/ss" "$SB/sleep"
    chmod +x "$SB/"*
    sw() { env -u SUDO_USER PATH="${SB}:${PATH}" bash "$R/switch" "$@" 2>&1; }
    printf '{"app":"blog","mode":"ssr","version":"24","start":"bin/app","health":"/up","health_timeout":1,"drain":0,"ports":[3100,3101],"domain":"x.test","active":-1,"releases":["",""],"framework":"laravel-rust","queue":true,"switch":"recreate"}\n' > "$R/state/blog.json"
    sw blog "$R/home/blog/releases/1" >/dev/null; rm -f "$R/calls"
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    first_stop=$(grep -n '^supervisorctl stop blog-node-blue$' "$R/calls" | head -n 1 | cut -d: -f1)
    q_stop=$(grep -n '^supervisorctl stop blog-queue$' "$R/calls" | head -n 1 | cut -d: -f1)
    start_new=$(grep -n 'supervisorctl \(update\|start\) blog-node-green' "$R/calls" | head -n 1 | cut -d: -f1)
    [[ $rc -eq 0 && -n "$first_stop" && -n "$q_stop" && -n "$start_new" && "$first_stop" -lt "$start_new" && "$q_stop" -lt "$start_new" && "$(jq -r .active "$R/state/blog.json")" == 1 ]] \
        && pass "recreate: the serving slot and its worker stop before the new release starts" || fail "recreate order: rc=${rc} ${o} $(tr '\n' ';' < "$R/calls")"
    [[ "$o" == *"recreate: stopping blue"* ]] && pass "…and the deploy log says so" || fail "recreate message: ${o}"
    rm -f "$R/calls"; echo 502 > "$R/http"
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    [[ $rc -ne 0 && "$o" == *"(the previous release) started again"* && "$(jq -r .active "$R/state/blog.json")" == 1 ]] \
        && grep -q '^supervisorctl start blog-node-green$' "$R/calls" && grep -q '^supervisorctl start blog-queue$' "$R/calls" \
        && pass "recreate, the new release never answers: the previous one and its worker start again" || fail "recreate fail: rc=${rc} ${o} $(tr '\n' ';' < "$R/calls")"
    rm -f "$R/http" "$R/calls"
    jq '.switch = "bluegreen"' "$R/state/blog.json" > "$R/s.n" && mv "$R/s.n" "$R/state/blog.json"
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    stop_old=$(grep -n '^supervisorctl stop blog-node-green$' "$R/calls" | tail -n 1 | cut -d: -f1)
    reload=$(grep -n 'systemctl reload nginx' "$R/calls" | head -n 1 | cut -d: -f1)
    [[ $rc -eq 0 && -n "$stop_old" && -n "$reload" && "$reload" -lt "$stop_old" && "$o" != *recreate* ]] && pass "blue/green as before: the old slot stops after nginx moved" || fail "bluegreen: rc=${rc} $(tr '\n' ';' < "$R/calls")"
    o=$(sw blog --status); [[ "$o" != *"switch: recreate"* ]] && pass "--status: nothing said for blue/green" || fail "status bg"
    jq '.switch = "recreate"' "$R/state/blog.json" > "$R/s.n" && mv "$R/s.n" "$R/state/blog.json"
    o=$(sw blog --status); [[ "$o" == *"switch: recreate"* ]] && pass "--status says recreate" || fail "status: ${o}"
else
    echo "  (not root: the switch itself is not run)"
fi

echo "--- clone of a custom app"
C="${TMP}/clone/htdocs"; mkdir -p "$C/wp" "$C/config" "$C/wp-content/uploads"
cat > "$C/wp/wp-config.php" <<'EOF'
<?php
define( 'DB_NAME', 'blog' );
define( 'DB_USER', 'blog' );
define( 'DB_PASSWORD', 'S3cret' );
$table_prefix = 'blog_';
define( 'WP_HOME', 'https://blog.test' );
EOF
printf 'APP_NAME=blog\nDB_DATABASE=blog\nDB_USERNAME=blog # the user\nDB_PASSWORD=S3cret\n' > "$C/.env"
printf "<?php\nreturn [\n  'dsn' => 'mysql:host=127.0.0.1;dbname=blog;charset=utf8', 'url' => 'mysql://blog:S3cret@127.0.0.1/blog?x=1',\n  'title' => 'blog',\n];\n" > "$C/config/db.php"
printf "<?php\n// the blog\n\$name = 'blog';\n" > "$C/config/site.php"
printf "define( 'DB_NAME', 'blog' );\n" > "$C/wp-content/uploads/not-config.php"
out=$(H "_app_clone_db_refs '$C' blog demo blog demo")
grep -q "define( 'DB_NAME', 'demo' );" "$C/wp/wp-config.php" && grep -q "define( 'DB_USER', 'demo' );" "$C/wp/wp-config.php" \
    && grep -q "\$table_prefix = 'blog_';" "$C/wp/wp-config.php" && grep -q "WP_HOME', 'https://blog.test'" "$C/wp/wp-config.php" \
    && pass "wp-config.php: DB_NAME and DB_USER to the clone's; the table prefix and the address untouched" || fail "wp-config: $(cat "$C/wp/wp-config.php")"
grep -qx 'DB_DATABASE=demo' "$C/.env" && grep -qx 'DB_USERNAME=demo # the user' "$C/.env" && grep -qx 'APP_NAME=blog' "$C/.env" && grep -qx 'DB_PASSWORD=S3cret' "$C/.env" \
    && pass ".env: the database and its user, not APP_NAME; the password stays (the clone's user has it)" || fail ".env: $(cat "$C/.env")"
grep -q "dbname=demo;charset" "$C/config/db.php" && grep -q "mysql://demo:S3cret@127.0.0.1/demo?x=1" "$C/config/db.php" && grep -q "'title' => 'blog'" "$C/config/db.php" \
    && pass "a DSN and a URL: dbname=, the user and the path; the next line, about something else, untouched" || fail "dsn: $(cat "$C/config/db.php")"
grep -q "\$name = 'blog';" "$C/config/site.php" && pass "a file about something else: untouched" || fail "site.php changed"
grep -q "'blog'" "$C/wp-content/uploads/not-config.php" && pass "uploads are not configuration: untouched" || fail "uploads changed"
[[ "$out" == *"changed wp/wp-config.php"* && "$out" == *"changed .env"* && "$out" == *"changed config/db.php"* ]] && pass "the files changed are named" || fail "report: ${out}"
[[ -z "$(find "$C" -name '*.cipi-clone')" ]] && pass "no backup copies left behind" || fail "leftovers"
printf "<?php\n\$cfg['database'] = getenv('X') ?: 'blog';\n" > "$C/config/left.php"
out=$(H "_app_clone_db_refs '$C' blog demo blog demo"); [[ "$out" == *"changed config/left.php"* || "$out" == *"left config/left.php"* ]] && pass "what is still found naming it is reported" || fail "left: ${out}"
grep -q 'src_custom=true' "${LIB}/app.sh" && grep -q '_app_clone_custom "$src" "$name" "$domain" "$env_label" "$with_db"' "${LIB}/app.sh" \
    && ! grep -q 'Cloning custom apps is not supported' "${LIB}/app.sh" && pass "cipi app clone takes a custom app" || fail "clone dispatch"
grep -q 'app_as "$src" tar -C "/home/${src}/htdocs" -cf - .' "${LIB}/app.sh" && grep -q 'app_as "$name" tar -C "/home/${name}/htdocs" -xpf - --no-same-owner' "${LIB}/app.sh" \
    && pass "htdocs is read as the source's user and written as the clone's: root walks neither" || fail "copy as users"
grep -q 'db_user_auth_copy "$eng" "$olduser" "$new"' "${LIB}/app.sh" && grep -q 'IDENTIFIED VIA ${plugin} USING' "${LIB}/db.sh" && grep -q "SCRAM-SHA-256" "${LIB}/db.sh" \
    && pass "the clone's database user signs in with the source's password (its hash: MariaDB, PostgreSQL SCRAM)" || fail "auth copy"
grep -q 'error "A Node app is cloned as a preview of a branch' "${LIB}/app.sh" && pass "a Node app is pointed to previews" || fail "node clone"
grep -q 'app is cloned as a preview of a branch, with a copy of its database: cipi preview create' "${LIB}/app.sh" \
    && pass "a WordPress or Symfony app (releases, not htdocs) is pointed to a preview with --db=copy" || fail "framework clone"
# The whole flow, with the server's parts stood in for.
mkdir -p "${TMP}/home/blog/htdocs/wp" "${TMP}/home/demo/htdocs"; cp "${TMP}/clone/htdocs/wp/wp-config.php" "${TMP}/home/blog/htdocs/wp/"
sed -i "s/'demo'/'blog'/g" "${TMP}/home/blog/htdocs/wp/wp-config.php"
echo '{"blog":{"domain":"blog.test","php":"8.4","custom":true,"docroot":"wp","php_entry":"index.php","databases":[{"name":"blog","engine":"mariadb"}]}}' > "${TMP}/apps.json"
out=$(H "source '${LIB}/db.sh'; app_create() { echo \"CREATE \$*\"; v=\$(cat '${TMP}/apps.json'); echo \"\$v\" | jq '.demo = {domain:\"demo.test\",custom:true}' > '${TMP}/apps.json'; }
    db_database_exists() { return 1; }; db_create_database() { echo \"DBCREATE \$*\"; }; _db_meta_set() { :; }; _db_meta_user() { echo blog; }
    db_user_auth_copy() { echo \"AUTHCOPY \$*\"; }; db_dump_database() { echo DUMP; }; db_restore_database() { echo RESTORE; }; db_engine_label() { echo MariaDB; }
    generate_password() { echo PW; }; app_php_entry() { echo index.php; }
    eval \"\$(declare -f _app_clone_custom | sed -e 's|/home/|${TMP}/home/|g' -e 's|/var/log/cipi/backups|${TMP}/log|g')\"
    _app_clone_custom blog demo demo.test staging true")
[[ "$out" == *"CREATE --custom --user=demo --domain=demo.test --php=8.4 --env=staging --docroot=wp --no-db --php-entry=index.php --repository="* ]] \
    && pass "created as a custom app: same PHP, docroot and PHP files; SFTP only like its source, nothing asked" || fail "create args: ${out}"
[[ "$out" == *"DBCREATE mariadb demo demo PW"* && "$out" == *"AUTHCOPY mariadb blog demo"* && "$out" == *DUMP*RESTORE* ]] && pass "its own database, the data copied, the source's password" || fail "db: ${out}"
[[ "$(jq -c '.demo.databases' "${TMP}/apps.json")" == '[{"name":"demo","engine":"mariadb"}]' && "$(jq -r .demo.cloned_from "${TMP}/apps.json")" == blog ]] \
    && pass "linked to the clone, cloned_from kept" || fail "links: $(jq -c .demo "${TMP}/apps.json")"
grep -q "define( 'DB_NAME', 'demo' );" "${TMP}/home/demo/htdocs/wp/wp-config.php" 2>/dev/null && pass "the copy points at the clone's database" || fail "copied config: $(cat "${TMP}/home/demo/htdocs/wp/wp-config.php" 2>&1)"
grep -q "define( 'DB_NAME', 'blog' );" "${TMP}/home/blog/htdocs/wp/wp-config.php" && pass "the source's files are not touched" || fail "source changed"
[[ "$out" == *"wp search-replace '//blog.test' '//demo.test'"* || "$out" == *"WordPress: //blog.test → //demo.test"* ]] && pass "WordPress: its address in the database, done or said" || fail "wp: ${out}"

echo "--- scheduler heartbeat"
hb=$(H 'schedule_heartbeat /home/blog')
[[ "$hb" == '; s=$?; echo "$(date +\%s) $s" 2>/dev/null > /home/blog/logs/.schedule-last' ]] && pass "what follows schedule:run: its end time and status, % escaped for cron" || fail "heartbeat: ${hb}"
mkdir -p "${TMP}/hb/logs"; line=$(H "schedule_heartbeat '${TMP}/hb'" | sed 's/\\%/%/g')
sh -c "false${line}"; read -r t x < "${TMP}/hb/logs/.schedule-last"
[[ "$t" =~ ^[0-9]{10}$ && "$x" == 1 ]] && pass "as cron runs it (sh, % unescaped): the time and the exit status of schedule:run" || fail "sh run: $(cat "${TMP}/hb/logs/.schedule-last")"
sh -c "true${line/${TMP}\/hb/${TMP}/nope}" 2>"${TMP}/hb.err"; [[ ! -s "${TMP}/hb.err" ]] && pass "no logs directory: nothing on stderr (no cron mail)" || fail "stderr: $(cat "${TMP}/hb.err")"
[[ "$(grep -c 'schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")' "${LIB}/app.sh")" == 2 ]] && grep -q 'schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")' "${LIB}/sync.sh" \
    && grep -q 'schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")' "${LIB}/rust.sh" && grep -q 'schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")' "${LIB}/go.sh" \
    && pass "every crontab that runs schedule:run writes it: create, schedule on, sync, Laravel Rust, Laravel Go" || fail "cron writers"

echo "--- cipi app status"
mkdir -p "${TMP}/home/shop/logs" "${TMP}/home/shop/shared" "${TMP}/sup"
cat > "${TMP}/bin/crontab" <<'EOF'
#!/bin/bash
[[ -f "$CRONTAB_FILE" ]] && cat "$CRONTAB_FILE"
EOF
cat > "${TMP}/bin/supervisorctl" <<'EOF'
#!/bin/bash
[[ "$1" == status ]] && cat "$SUP_STATUS"
EOF
chmod +x "${TMP}/bin/crontab" "${TMP}/bin/supervisorctl"
printf '[program:shop-worker-default]\ncommand=x\n[program:shop-horizon]\ncommand=y\n' > "${TMP}/sup/shop.conf"
printf 'shop-worker-default:shop-worker-default_00   RUNNING   pid 1, uptime 1:00:00\nshop-horizon   FATAL     Exited too quickly\n' > "${TMP}/sup.status"
printf '* * * * * /usr/bin/php8.4 /home/shop/current/artisan schedule:run >> /dev/null 2>&1; s=$?; echo x\n' > "${TMP}/cron"
echo "$(( $(date +%s) - 30 )) 0" > "${TMP}/home/shop/logs/.schedule-last"
printf 'APP_KEY=base64:x\nAPP_ENV=production\nAPP_DEBUG=true\nAPP_URL=http://old.test\nQUEUE_CONNECTION=database\nCACHE_STORE=redis\nMAIL_MAILER=log\n' > "${TMP}/home/shop/shared/.env"
echo '{"shop":{"domain":"shop.test","php":"8.4","branch":"main","horizon":"true","env":"production"}}' > "${TMP}/apps.json"
ST() { CRONTAB_FILE="${TMP}/cron" SUP_STATUS="${TMP}/sup.status" H "source '${LIB}/app-status.sh'
    eval \"\$(declare -f _as_processes | sed -e 's|/etc/supervisor/conf.d/|${TMP}/sup/|g')\"
    schedule_heartbeat_file() { echo '${TMP}/home/shop/logs/.schedule-last'; }
    eval \"\$(declare -f app_status_json _as_checks | sed -e 's|/home/|${TMP}/home/|g')\"
    _as_databases() { echo '[{\"name\":\"shop\",\"engine\":\"mariadb\",\"bytes\":1048576,\"tables\":12}]'; }
    _valkey_app_target() { echo none; }; app_tls_files() { return 0; }
    $1"; }
j=$(ST 'app_status_json shop'); 
jq -e . >/dev/null 2>&1 <<< "$j" && pass "--json is JSON" || fail "json: ${j}"
[[ "$(jq -r .scheduler.state <<< "$j")" == ok && "$(jq -r .scheduler.last_exit <<< "$j")" == 0 && "$(jq -r .scheduler.age_seconds <<< "$j")" -ge 29 ]] && pass "scheduler: on, ran 30 s ago, exit 0" || fail "scheduler: $(jq -c .scheduler <<< "$j")"
[[ "$(jq -c '[.processes[] | [.name, .role, .state]]' <<< "$j")" == '[["shop-horizon","horizon","FATAL"],["shop-worker-default","worker","RUNNING"]]' ]] && pass "processes: every program of the app, its role and state" || fail "processes: $(jq -c .processes <<< "$j")"
c() { jq -r --arg l "$1" '.checks[] | select(.level == $l) | .message' <<< "$j"; }
grep -q "APP_DEBUG is on in production" <<< "$(c crit)" && pass "crit: APP_DEBUG in production" || fail "debug: $(c crit)"
grep -q "Horizon is on and not running" <<< "$(c crit)" && pass "crit: Horizon on, not running" || fail "horizon"
grep -q "shop-horizon is FATAL" <<< "$(c crit)" && pass "crit: a FATAL program" || fail "fatal"
grep -q "CACHE_STORE=redis and no Valkey" <<< "$(c crit)" && pass "crit: a driver on Valkey, with no Valkey" || fail "redis none"
grep -q "APP_URL is http://old.test, and the app answers on shop.test" <<< "$(c warn)" && grep -q "APP_URL is http:// and the app has a certificate" <<< "$(c warn)" && pass "warn: APP_URL elsewhere, and http:// with a certificate" || fail "app url: $(c warn)"
grep -q "MAIL_MAILER=log" <<< "$(c warn)" && grep -q "Horizon is on and QUEUE_CONNECTION=database" <<< "$(c warn)" && pass "warn: mail not sent; Horizon on a database queue" || fail "warns: $(c warn)"
! grep -q "no worker or Horizon runs" <<< "$(c warn)" && pass "a worker runs: the queue is not reported as abandoned" || fail "queue false positive"
[[ "$(jq -r .summary.crit <<< "$j")" -ge 4 && "$(jq -c .databases <<< "$j")" == '[{"name":"shop","engine":"mariadb","bytes":1048576,"tables":12}]' ]] && pass "summary and databases" || fail "summary: $(jq -c .summary <<< "$j")"
echo "$(( $(date +%s) - 900 )) 0" > "${TMP}/home/shop/logs/.schedule-last"
j=$(ST 'app_status_json shop'); [[ "$(jq -r .scheduler.state <<< "$j")" == late ]] && grep -q "15 minutes ago" <<< "$(c warn)" && pass "scheduler late: 15 minutes, said" || fail "late: $(jq -c .scheduler <<< "$j")"
echo "$(( $(date +%s) - 20 )) 1" > "${TMP}/home/shop/logs/.schedule-last"
j=$(ST 'app_status_json shop'); [[ "$(jq -r .scheduler.state <<< "$j")" == failing ]] && pass "scheduler failing: the last exit was 1" || fail "failing"
: > "${TMP}/cron"; j=$(ST 'app_status_json shop'); [[ "$(jq -r .scheduler.state <<< "$j")" == off ]] && pass "no schedule:run in the crontab: off" || fail "off"
printf 'APP_KEY=\nAPP_ENV=production\nAPP_DEBUG=false\nAPP_URL=https://shop.test\nQUEUE_CONNECTION=sync\nCACHE_STORE=file\n' > "${TMP}/home/shop/shared/.env"
printf 'shop-worker-default:shop-worker-default_00   RUNNING   pid 1, uptime 1:00:00\nshop-horizon   RUNNING   pid 2, uptime 1:00:00\n' > "${TMP}/sup.status"
j=$(ST 'app_status_json shop'); grep -q "APP_KEY is empty" <<< "$(c crit)" && ! grep -q "APP_DEBUG" <<< "$(c crit)" && grep -q "QUEUE_CONNECTION=sync" <<< "$(jq -r '.checks[] | select(.level=="info") | .message' <<< "$j")" \
    && pass "APP_KEY empty is crit; APP_DEBUG off is fine; sync with workers is said" || fail "second: $(jq -c .checks <<< "$j")"
out=$(ST 'app_status_cmd shop'); [[ "$out" == *"Status — shop"* && "$out" == *"APP_KEY is empty"* && "$out" == *"shop-worker-default"* ]] && pass "the table, for a person" || fail "human: ${out}"
grep -q 'cipi app status \*' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
SQ() { H "source '${LIB}/app-status.sh'; $1"; }
o=$(SQ "_as_sqlite_check shop laravel \$'DB_CONNECTION=sqlite\nAPP_KEY=x'")
[[ "$o" == *'"level":"crit"'* && "$o" == *"database/database.sqlite, inside the release"* && "$o" == *"DB_DATABASE=/home/shop/shared/storage/database.sqlite"* && "$o" == *"--shared-dirs=database"* ]] \
    && pass "SQLite: Laravel's default file is inside the release — crit, with where to keep it" || fail "sqlite default: ${o}"
o=$(SQ "_as_sqlite_check shop laravel \$'DB_CONNECTION=sqlite\nDB_DATABASE=/home/shop/shared/storage/app.sqlite'"); o2=$(SQ "_as_sqlite_check shop laravel \$'DB_CONNECTION=sqlite\nDB_DATABASE=:memory:'"); o3=$(SQ "_as_sqlite_check shop laravel 'DB_CONNECTION=mysql'")
[[ -z "$o$o2$o3" ]] && pass "SQLite in shared/storage, in memory, or not SQLite: nothing said" || fail "sqlite ok: ${o}${o2}${o3}"
o=$(SQ "_as_sqlite_check shop laravel \$'DB_CONNECTION=sqlite\nDB_DATABASE=/home/shop/current/database/x.sqlite'"); o2=$(SQ "_as_sqlite_check shop laravel \$'DB_CONNECTION=sqlite\nDB_DATABASE=/home/shop/releases/12/database/x.sqlite'")
[[ "$o" == *"database/x.sqlite, inside the release"* && "$o2" == *"database/x.sqlite, inside the release"* ]] && pass "an absolute path into current/ or a release is the release too" || fail "sqlite abs: ${o} ${o2}"
o=$(SQ "_as_sqlite_check shop rust 'DATABASE_URL=sqlite://storage/app.db?mode=rwc'"); o2=$(SQ "_as_sqlite_check shop go 'DATABASE_URL=sqlite:storage/app.db'"); o3=$(SQ "_as_sqlite_check shop rust 'DATABASE_URL=sqlite::memory:'")
[[ -z "$o$o2$o3" ]] && pass "Laravel Rust and Go on storage/ (shared): nothing said" || fail "sqlite rust ok: ${o}${o2}${o3}"
o=$(SQ "_as_sqlite_check shop rust 'DATABASE_URL=sqlite://data/app.db?mode=rwc'"); o2=$(SQ "_as_sqlite_check shop go 'DATABASE_URL=sqlite:app.db'")
[[ "$o" == *"data/app.db, inside the release"* && "$o" == *"DATABASE_URL=sqlite://storage/app.db?mode=rwc"* && "$o" == *"--shared-dirs=data"* && "$o2" == *"DATABASE_URL=sqlite:storage/app.db"* && "$o2" != *"--shared-dirs"* ]] \
    && pass "Laravel Rust and Go elsewhere: crit, with their own DATABASE_URL" || fail "sqlite rust: ${o} | ${o2}"
o=$(SQ "_as_sqlite_check shop symfony 'DATABASE_URL=\"sqlite:///%kernel.project_dir%/var/data.db\"'")
[[ "$o" == *"var/data.db, inside the release"* && "$o" == *"--shared-dirs=var/data"* ]] && pass "Symfony's default var/data.db: crit, with --shared-dirs=var/data" || fail "sqlite symfony: ${o}"
echo '{"shop":{"domain":"shop.test","shared_dirs":"var/data"}}' > "${TMP}/apps.json"
o=$(SQ "_as_sqlite_check shop symfony 'DATABASE_URL=\"sqlite:///%kernel.project_dir%/var/data/app.db\"'"); o2=$(SQ "_as_sqlite_check shop symfony 'DATABASE_URL=\"sqlite:///%kernel.project_dir%/var/log/x.db\"'")
[[ -z "$o$o2" ]] && pass "…and nothing once var/data is shared, nor in what Symfony shares already" || fail "sqlite symfony ok: ${o}${o2}"
grep -q '_as_sqlite_check "$app" "$kind" "$text"' "${LIB}/app-status.sh" && pass "every app status runs it" || fail "sqlite wired"

echo "--- commit titles on the deploy history"
mkdir -p "${TMP}/cr"; GR="${TMP}/cr/work"; git init -q -b main "$GR" && git -C "$GR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "Add the checkout page" && git -C "$GR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "Fix totals"
c1=$(git -C "$GR" rev-parse HEAD~1); c2=$(git -C "$GR" rev-parse HEAD)
mkdir -p "${TMP}/home/shop/.dep"; git clone -q --mirror "$GR" "${TMP}/home/shop/.dep/repo"
printf '{"app":"shop","event":"published","release":"7","commit":"%s"}\n{"app":"shop","event":"failed","release":"7","commit":"%s"}\n{"app":"shop","event":"published","release":"8","commit":"%s"}\n{"app":"other","event":"published","release":"8","commit":"%s"}\n' "$c1" "$c2" "$c2" "$c1" > "${TMP}/log/deploys.jsonl"
runs='[{"result":"ok","release":"8"},{"result":"failed","release":"9"},{"result":"ok","release":"7"},{"result":"ok","release":"99"}]'
o=$(H "source '${LIB}/deploy.sh'; _deploy_app_home() { echo '${TMP}/home/shop'; }; _deploy_runs_with_commits shop '${runs}'")
[[ "$(jq -c '[.[] | [.commit[0:7] // null, .subject // null]]' <<< "$o")" == "[[\"${c2:0:7}\",\"Fix totals\"],[null,null],[\"${c1:0:7}\",\"Add the checkout page\"],[null,null]]" ]] \
    && pass "each release that went live: its commit (the ledger) and title (the clone); a failed run and an unknown release, neither" || fail "runs: ${o}"
grep -q '_deploy_runs_with_commits "$app" "$(_deploy_history_json <<< "$rows")"' "${LIB}/deploy.sh" && grep -q 'one=$(_deploy_runs_with_commits "$app"' "${LIB}/deploy.sh" \
    && pass "--history --json and --last --json carry them" || fail "wiring"

echo "--- moving the panel: cipi gui export | import"
if command -v sqlite3 >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1; then
    mkp() {   # <dir> <key> — a panel tree: artisan, .env, a SQLite database
        mkdir -p "$1/database" "$1/storage/app"; : > "$1/artisan"
        printf 'APP_NAME=Cipi\nAPP_KEY=%s\nAPP_URL=https://%s\nDB_CONNECTION=sqlite\nCIPI_GUI_SSO_ISSUER="https://login.example"\nOTHER=keep\n' "$2" "$3" > "$1/.env"
    }
    G1="${TMP}/gui1"; G2="${TMP}/gui2"; mkp "$G1" "base64:OLDKEY" old.test; mkp "$G2" "base64:NEWKEY" new.test
    sqlite3 "$G1/database/database.sqlite" "CREATE TABLE servers (id INTEGER PRIMARY KEY, name TEXT, token TEXT); INSERT INTO servers VALUES (1,'mozart','enc:abc'),(2,'beethoven','enc:def'); CREATE TABLE users (id INTEGER, email TEXT); INSERT INTO users VALUES (1,'a@b.c');"
    sqlite3 "$G2/database/database.sqlite" "CREATE TABLE users (id INTEGER, email TEXT); INSERT INTO users VALUES (1,'fresh@install');"
    GH() { local r="$1"; shift; H "CIPI_GUI_ROOT='$r'; source '${LIB}/gui.sh' 2>/dev/null; _gui_is_installed() { return 0; }; _gui_pkg_version() { echo 4.18.1; }; panel_sh() { bash -c \"\$1\" _ \"\${@:2}\"; }
              reload_php_fpm() { :; }; ensure_cipi_gui_permissions() { :; }; _gui_apply_sqlite_pragmas() { :; }; server_public_ip() { echo 203.0.113.9; }; $1"; }
    A="${TMP}/panel.tar.gz.enc"
    out=$(GH "$G1" "gui_export --output='$A' --passphrase='correct horse'")
    [[ -f "$A" && "$(stat -c %a "$A")" == 600 && "$out" == *"Panel exported"* ]] && pass "export: one file, 600, encrypted" || fail "export: ${out}"
    ! grep -qa 'mozart\|OLDKEY' "$A" && pass "nothing of it readable without the passphrase" || fail "plaintext in the archive"
    out=$(GH "$G2" "gui_import '$A' --passphrase='wrong pass' --yes"); rc=$?
    [[ $rc -ne 0 && "$out" == *"wrong passphrase"* && "$(sqlite3 "$G2/database/database.sqlite" 'select email from users')" == fresh@install ]] && pass "import: a wrong passphrase changes nothing" || fail "wrong pass: rc=${rc} ${out}"
    out=$(GH "$G2" "panel_sh() { if [[ \"\$1\" == *migrate* ]]; then echo MIGRATE >> '${TMP}/mig'; return 0; fi; bash -c \"\$1\" _ \"\${@:2}\"; }; gui_import '$A' --passphrase='correct horse' --yes"); rc=$?
    [[ $rc -eq 0 && "$(sqlite3 "$G2/database/database.sqlite" 'select group_concat(name) from servers')" == mozart,beethoven && "$(sqlite3 "$G2/database/database.sqlite" 'select email from users')" == a@b.c ]] \
        && pass "import: the old panel's servers and users" || fail "import: rc=${rc} ${out}"
    grep -qxE 'APP_KEY="?base64:OLDKEY"?' "$G2/.env" && grep -q 'APP_URL=https://new.test' "$G2/.env" && grep -q '^CIPI_GUI_SSO_ISSUER=.*login.example' "$G2/.env" && grep -qx 'OTHER=keep' "$G2/.env" \
        && pass "the key that decrypts its tokens and the sign-on settings come along; this panel's address stays" || fail ".env: $(cat "$G2/.env")"
    bk=$(ls -d "$G2"/storage/app/cipi-import-backup-* 2>/dev/null | head -1)
    [[ -n "$bk" && "$(sqlite3 "$bk/database.sqlite" 'select email from users')" == fresh@install ]] && grep -q NEWKEY "$bk/env" && pass "this panel's own data kept aside" || fail "backup: ${bk}"
    [[ -s "${TMP}/mig" ]] && pass "migrated to this server's cipi/gui" || fail "no migrate"
    printf 'EVIL=1\n' > "${TMP}/evil.env"; mkdir -p "${TMP}/ev/panel"; cp "${TMP}/evil.env" "${TMP}/ev/panel/env"; echo '{"format":1}' > "${TMP}/ev/panel/meta.json"; echo 'select 1;' > "${TMP}/ev/panel/database.sql"
    echo 'APP_KEY=x' >> "${TMP}/ev/panel/env"
    tar -C "${TMP}/ev" -czf - panel | CIPI_GUI_PASSPHRASE='correct horse' openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass env:CIPI_GUI_PASSPHRASE -out "${TMP}/evil.enc"
    out=$(GH "$G2" "gui_import '${TMP}/evil.enc' --passphrase='correct horse' --yes"); rc=$?
    [[ $rc -ne 0 && "$out" == *"Unexpected keys"* ]] && ! grep -q EVIL "$G2/.env" && pass "an archive with other keys for the .env is refused" || fail "evil: ${out}"
    out=$(GH "$G1" "gui_export --output='${TMP}/x.enc' --passphrase=short"); [[ "$out" == *"at least 8"* ]] && pass "a short passphrase is refused" || fail "short: ${out}"
else
    echo "  (sqlite3 or openssl missing: skipped)"
fi

echo "--- migration 5.26.0"
bash -n "${LIB}/migrations/5.26.0.sh" && pass "parses" || fail "parse"
v=$(tr -d '[:space:]' < "${ROOT}/version.md"); [[ "$(printf '%s\n%s\n' 5.26.0 "$v" | sort -V | head -1)" == 5.26.0 ]] && pass "version.md >= 5.26.0" || fail "version"
# The crontab rewrite, as the migration does it, on a crontab of each kind.
cron_in=$'# Laravel Scheduler\n* * * * * /usr/bin/php8.4 /home/shop/current/artisan schedule:run >> /dev/null 2>&1\n#* * * * * /usr/bin/php8.4 /home/shop/current/artisan schedule:run >> /dev/null 2>&1\n* * * * * cd /home/shop/current && ./bin/app schedule:run >> /dev/null 2>&1\n* * * * * /usr/bin/php8.4 /home/shop/current/artisan schedule:run >> /dev/null 2>&1; s=$?; echo x\n* * * * * test -f /home/shop/.deploy-trigger && x'
loop=$(sed -n '/^    new=\$(while IFS= read -r line; do$/,/^    done <<< "\$cur")$/p' "${LIB}/migrations/5.26.0.sh")
out=$(H "cur=\$'${cron_in//\'/\\\'}'; hb=\$(schedule_heartbeat /home/shop); ${loop}
printf '%s\n' \"\$new\"")
[[ "$(grep -c '\.schedule-last' <<< "$out")" == 2 ]] && grep -q '^#\* \* \* \* \* .*2>&1$' <<< "$out" && grep -q 'test -f /home/shop/.deploy-trigger && x$' <<< "$out" \
    && pass "crontab: the two lines Cipi wrote get the heartbeat; a commented line, one already done and the rest are left" || fail "cron rewrite: ${out}"
grep -qF "octane:reload');\\\$/d" "${LIB}/migrations/5.26.0.sh" && grep -q 'nginx_octane_upstream_remove "$a"' "${LIB}/migrations/5.26.0.sh" \
    && pass "Octane: the reload out of deploy.php; a vhost nginx refuses is put back with its upstream removed" || fail "octane migration"
grep -q 'deployer_shared_ensure_hook "$a"' "${LIB}/migrations/5.26.0.sh" && grep -q 'write_cipi_api_sudoers' "${LIB}/migrations/5.26.0.sh" && pass "hooks and the panel's sudoers" || fail "rest"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
