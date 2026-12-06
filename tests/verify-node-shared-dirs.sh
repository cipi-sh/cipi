#!/bin/bash
# Shared directories of a Node app (--shared-dirs, cipi.yml node.shared_dirs):
# what the app writes to while it runs is kept in ~/shared and linked into
# every release, as WordPress's uploads and Laravel's storage/ are.
#  - the list: what is taken, what is refused, what overlaps;
#  - create options, cipi app edit, cipi.yml (validator, node-sync, generate),
#    node.json, previews;
#  - the recipe, with a real Deployer: files survive a deploy, a directory
#    shared for the first time starts with the live release's files, and
#    without the setting nothing changes. Needs php, git and Deployer —
#    /usr/local/bin/dep or CIPI_TEST_DEP=/path/to/deployer.phar; skipped without.
# Run from repo root: bash tests/verify-node-shared-dirs.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Node apps: shared directories ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in node.sh app.sh yml.sh preview.sh common.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

mkdir -p "${TMP}/bin" "${TMP}/state" "${TMP}/cfg" "${TMP}/log" "${TMP}/home/shop/releases/7" "${TMP}/home/shop/.deployer"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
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
node_is_installed() { [[ "\$1" == 22 ]]; }; node_default_major() { echo 22; }
for fn in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir \
          _yml_node_sync_cmd _sync_node_build_script _node_recipe_config_write; do
    eval "\$(declare -f \$fn | sed -e 's|/home/|${TMP}/home/|g')"
done
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }

echo "--- the list"
ok()  { local o; o=$(H "_node_shared_dirs_clean '$1' '${3:-}'") && [[ "$o" == "$2" ]] && pass "'$1' → '$2'" || fail "'$1' → '${o}'"; }
bad() { H "_node_shared_dirs_clean '$1' '${2:-}'" >/dev/null && fail "accepted: '$1' (output '${2:-}')" || pass "refused: '$1'${2:+ with output $2}"; }
ok media media; ok " media , public/uploads/ " media,public/uploads; ok none ""; ok "" ""
ok media,media2 media,media2; ok .next/cache .next/cache; ok media media dist
for d in / . .. ../x a/../b /etc ./media a/./b .env .env.local .git/x node_modules a/node_modules .ssh .next 'a b' 'a;b' 'a$(id)' '*' 'l*' media,media media,media/x a/b,a; do bad "$d"; done
bad dist dist; bad dist/uploads dist; bad build build/client
bad a,b,c,d,e,f,g,h,i,j,k

echo "--- cipi app create"
[[ "$(H 'ARG_framework=next; ARG_shared_dirs="media, data"; _node_resolve_create_opts && echo "$NODE_OPT_SHARED"')" == "media,data" ]] && pass "create takes the list" || fail "create"
[[ -z "$(H 'ARG_framework=next; _node_resolve_create_opts && echo "$NODE_OPT_SHARED"')" ]] && pass "…and shares nothing unless told" || fail "create default"
H 'ARG_framework=next; ARG_shared_dirs=true; _node_resolve_create_opts' >/dev/null && fail "--shared-dirs without a value" || pass "--shared-dirs needs a value"
H 'ARG_framework=vite; ARG_shared_dirs=dist; _node_resolve_create_opts' >/dev/null && fail "the output was shared" || pass "the build output is not shared"
# A Laravel Rust or Laravel Go app takes them as an app with PHP's recipes
# does, beside storage/ (shared_dirs, verify-5.26.0.sh): not the Node recipe's.
for fw in laravel-rust laravel-go; do
    out=$(H "ARG_framework=${fw}; ARG_shared_dirs=media; _node_resolve_create_opts && echo \"[\$NODE_OPT_SHARED]\""); rc=$?
    [[ $rc -eq 0 && "$out" == *"[]"* ]] && pass "${fw}: not a Node app's shared directory" || fail "${fw}: rc=${rc} ${out}"
done

echo "--- cipi.yml"
APP='{"shop":{"domain":"shop.test","php":"8.4","custom":true,"runtime":"node","node_mode":"ssr","node_version":"22","node_build":"npm run build","node_start":"npm run start","node_health":"/","node_ports":[3100,3101],"node_framework":"next","branch":"main","yml_auto":"true"}}'
Y="${TMP}/home/shop/releases/7/cipi.yml"
yml() { printf 'version: 1\nnode:\n%b\n' "$1" > "$Y"; }
val() { H "_yml_parse '$Y' shop"; }
yml '  shared_dirs: [media, public/uploads/]'
[[ "$(val | jq -r '.data.node.shared_dirs')" == "media,public/uploads" ]] && pass "validator: a list" || fail "validator: $(val)"
yml '  shared_dirs:\n    - media'
[[ "$(val | jq -r '.data.node.shared_dirs')" == "media" ]] && pass "validator: a block list" || fail "validator: $(val)"
for d in '../x' '.env' 'node_modules' '/etc' 'a b' '.next' 'a,b'; do
    yml "  shared_dirs:\n    - \"${d}\""
    [[ "$(val | jq -r '.ok')" == false ]] && pass "validator refuses ${d}" || fail "validator accepts ${d}"
done
yml '  shared_dirs: media'; [[ "$(val | jq -r '.ok')" == false ]] && pass "validator: a string is not a list" || fail "string accepted"

nsync() { H "_yml_node_sync_cmd shop '${TMP}/home/shop/releases/7'"; }
echo "$APP" > "${TMP}/apps.json"; yml '  shared_dirs: [media]'
grep -v "'node:shared'," "${LIB}/deployer/node.php" > "${TMP}/home/shop/.deployer/deploy.php"
out=$(nsync); rc=$?
[[ $rc -eq 1 && "$out" == *"cipi app edit shop --shared-dirs=media"* && "$(jq -r '.shop.node_shared_dirs // "-"' "${TMP}/apps.json")" == - ]] \
    && pass "a recipe from before stops the deploy and names the command; nothing changed" || fail "old recipe: rc=${rc} ${out}"
cp "${TMP}/apps.json" "${TMP}/a1"; jq '.shop.node_shared_dirs = "media"' "${TMP}/a1" > "${TMP}/apps.json"
sed "/^ *'node:shared',/d" "${LIB}/deployer/node.php" > "${TMP}/home/shop/.deployer/deploy.php"
nsync >/dev/null; [[ $? -eq 1 ]] && pass "…also when the setting is kept already, and when only the step is missing" || fail "recipe without the step deploys"
cp "${TMP}/a1" "${TMP}/apps.json"
cp "${LIB}/deployer/node.php" "${TMP}/home/shop/.deployer/deploy.php"
out=$(nsync); rc=$?
[[ $rc -eq 0 && "$out" == *"node shared_dirs: - → media"* && "$(jq -r '.shop.node_shared_dirs' "${TMP}/apps.json")" == media ]] && pass "node-sync: kept in apps.json" || fail "node-sync: rc=${rc} ${out}"
[[ "$(jq -r .shared_dirs "${TMP}/home/shop/.deployer/node.json")" == media ]] && pass "node-sync: in node.json, for this deploy" || fail "node.json"
yml '  health_path: /up'; nsync >/dev/null
[[ "$(jq -r '.shop.node_shared_dirs' "${TMP}/apps.json")" == media ]] && pass "a file that does not name it leaves it as it is" || fail "key absent: lost"
yml '  shared_dirs: []'; out=$(nsync)
[[ "$(jq -r '.shop.node_shared_dirs // "-"' "${TMP}/apps.json")" == - && "$(jq -r .shared_dirs "${TMP}/home/shop/.deployer/node.json")" == "" ]] && pass "an empty list shares nothing" || fail "empty list: ${out}"
yml '  mode: static\n  output: out\n  shared_dirs: [out]'; nsync >/dev/null; [[ $? -eq 1 ]] && pass "node-sync refuses the build output" || fail "output shared"

echo "--- cipi app edit"
# The command itself; nginx, the state of the slots and the notification are not on this machine.
# app_edit reads node.sh again: from a copy whose /home is the test's.
cp -r "$LIB" "${TMP}/lib"; sed "s|/home/|${TMP}/home/|g" "${LIB}/node.sh" > "${TMP}/lib/node.sh"
echo '_node_state_write() { :; }' >> "${TMP}/lib/node.sh"
E() { H "CIPI_LIB='${TMP}/lib'; _create_nginx_vhost() { :; }; _nginx_reapply_ssl() { :; }; _app_webhook_endpoint_again() { :; }
    for fn in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook; do eval \"\$(declare -f \$fn | sed 's|/home/|${TMP}/home/|g')\"; done
    set -euo pipefail; app_edit shop $1"; }
sd() { jq -r '.shop.node_shared_dirs // "-"' "${TMP}/apps.json"; }
echo "$APP" > "${TMP}/apps.json"; rm -f "${TMP}/home/shop/.deployer/"*
out=$(E '--shared-dirs=media,data/'); rc=$?
[[ $rc -eq 0 && "$(sd)" == "media,data" && "$(jq -r .shared_dirs "${TMP}/home/shop/.deployer/node.json")" == "media,data" ]] \
    && grep -q "'node:shared'," "${TMP}/home/shop/.deployer/deploy.php" && pass "kept, in node.json, and the recipe written again" || fail "edit: rc=${rc} $(sd) ${out}"
out=$(E '--shared-dirs=media,data,more'); [[ "$(sd)" == "media,data,more" && "$out" != *"no longer shared"* ]] && pass "one more: nothing is said to be gone" || fail "edit add: ${out}"
out=$(E '--shared-dirs=media,data'); [[ "$out" == *"more is no longer shared"* && "$out" != *"media is no longer"* ]] && pass "one less: that one is named" || fail "edit remove: ${out}"
out=$(E '--health-path=/up'); rc=$?; [[ $rc -eq 0 && "$(sd)" == "media,data" ]] && pass "another setting leaves it" || fail "edit other: rc=${rc} ${out}"
before=$(cat "${TMP}/apps.json")
E '--node=static --output=media' >/dev/null; [[ $? -eq 1 && "$(cat "${TMP}/apps.json")" == "$before" ]] && pass "an output that is a shared directory is refused, and nothing changed" || fail "edit output: $(jq -c .shop "${TMP}/apps.json")"
E '--shared-dirs' >/dev/null; [[ $? -eq 1 && "$(sd)" == "media,data" ]] && pass "--shared-dirs needs a value" || fail "edit no value"
for v in none ''; do
    echo "$before" > "${TMP}/apps.json"; out=$(E "--shared-dirs=${v}"); rc=$?
    [[ $rc -eq 0 && "$(sd)" == - && "$out" == *"media is no longer shared"* && "$out" == *"data is no longer shared"* ]] && pass "--shared-dirs=${v}: nothing shared, the files stay" || fail "edit '${v}': rc=${rc} ${out}"
done
echo "$before" | jq '.shop.node_framework = "laravel-go"' > "${TMP}/apps.json"
E '--shared-dirs=storage/x' >/dev/null; [[ $? -eq 1 ]] && pass "Laravel Go: inside storage/, which it shares already, refused" || fail "edit go storage"
out=$(E '--shared-dirs=uploads'); rc=$?
[[ $rc -eq 0 && "$(jq -r '.shop.shared_dirs' "${TMP}/apps.json")" == uploads && "$(jq -r '.shop.node_shared_dirs // "-"' "${TMP}/apps.json")" == "media,data" ]] \
    && pass "Laravel Go: kept as an app with PHP's recipes keeps them, not in node_shared_dirs" || fail "edit go: rc=${rc} ${out}"

echo "--- cipi yml generate"
echo "$before" > "${TMP}/apps.json"; H '_yml_generate shop' > "$Y"
[[ "$(val | jq -r '.data.node.shared_dirs')" == "media,data" ]] && pass "what it writes reads back the same" || fail "generate: $(val) $(sed -n '/^node:/,/^$/p' "$Y")"

echo "--- previews"
echo "$APP" | jq '.shop.node_shared_dirs = "media"' > "${TMP}/apps.json"
grep -q 'PREVIEW_ARGS+=(--shared-dirs="$v")' "${LIB}/preview.sh" && pass "a preview shares the same directories, in its own home" || fail "preview"

echo "--- the recipe"
grep -q "run('cd {{release_path}} && sudo -n /usr/local/bin/cipi yml node-sync" "${LIB}/deployer/node.php" && pass "what node-sync refuses is shown: the command does not start with sudo" || fail "node-sync behind Deployer's sudo prompt"
DEP=""; for c in /usr/local/bin/dep "${CIPI_TEST_DEP:-}"; do [[ -n "$c" && -f "$c" ]] && DEP="$c" && break; done
if [[ -z "$DEP" ]] || ! command -v php >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
    echo "  (skipped: needs php, git and Deployer — CIPI_TEST_DEP=/path/to/deployer.phar)"
else
    D="${TMP}/dep"; R="${TMP}/repo"; mkdir -p "${D}/.deployer" "${D}/shared" "$R"; echo 'A=1' > "${D}/shared/.env"
    g() { git -C "$R" -c user.name=t -c user.email=t@t.test "$@" >/dev/null 2>&1; }
    g init -b main; mkdir -p "$R/media"; echo seed > "$R/media/seed.txt"; echo '{}' > "$R/package.json"; g add -A; g commit -m 1
    printf '#!/bin/bash\n[[ -d "$1/media" ]] && ls "$1/media" > "$1/seen-by-build"\nexit 0\n' > "${D}/.deployer/node-build.sh"; chmod +x "${D}/.deployer/node-build.sh"
    # No SSH, no npm, no sudo, no server: everything else is the recipe as it is.
    sed -e "s|__CIPI_APP_USER__|shop|g; s|__CIPI_DEPLOY_PATH__|${D}|g; s|__CIPI_REPOSITORY__|${R}|g; s|__CIPI_BRANCH__|main|g" \
        -e "s|__CIPI_KEEP_RELEASES__|2|g; s|__CIPI_BUILD_TIMEOUT__|60|g; s|__CIPI_STEP_TIMEOUT__|60|g; s|__CIPI_PHP_VERSION__||g" \
        -e "s|__CIPI_NODE_VERSION__|22|g; s|__CIPI_NODE_MODE__|ssr|g; s|__CIPI_NODE_OUTPUT__||g" \
        -e "s|^host('localhost')|localhost()|; s|sudo -n|false|g" "${LIB}/deployer/node.php" > "${D}/.deployer/deploy.php"
    printf "%s\n" "task('node:install', function () {});" "task('node:switch', function () {});" >> "${D}/.deployer/deploy.php"
    cfg() { printf '{"mode":"ssr","version":"22","output":"","shared_dirs":"%s"}\n' "$1" > "${D}/.deployer/node.json"; }
    deploy() { php "$DEP" deploy -f "${D}/.deployer/deploy.php" --no-interaction > "${TMP}/dep.log" 2>&1 || { fail "deploy: $(tail -15 "${TMP}/dep.log")"; return 1; }; }
    cfg ""; deploy
    [[ -d "${D}/current/media" && ! -L "${D}/current/media" && ! -e "${D}/shared/media" ]] && pass "without the setting, a release has its own directory, as before" || fail "default changed"
    echo photo > "${D}/current/media/photo.jpg"
    cfg "media,data/files"; deploy
    [[ -L "${D}/current/media" && "$(cat "${D}/shared/media/photo.jpg" 2>/dev/null)" == photo ]] && pass "shared for the first time: the live release's uploads come along" || fail "uploads of the live release lost"
    [[ -L "${D}/current/data/files" && -d "${D}/shared/data/files" ]] && pass "a nested directory that is in no checkout is made and linked" || fail "nested"
    grep -qx photo.jpg "${D}/current/seen-by-build" 2>/dev/null && pass "linked before the build" || fail "not there during the build"
    [[ -L "${D}/current/.env" && "$(cat "${D}/shared/.env")" == "A=1" ]] && pass ".env is still shared, untouched" || fail ".env"
    echo new > "${D}/current/media/new.jpg"; echo changed > "$R/media/seed.txt"; g commit -am 2
    deploy; deploy; deploy
    [[ "$(cat "${D}/current/media/new.jpg" 2>/dev/null)" == new && "$(cat "${D}/current/media/photo.jpg" 2>/dev/null)" == photo ]] && pass "uploads survive deploys, and the releases pruned with them" || fail "uploads lost"
    [[ "$(find "${D}/releases" -mindepth 1 -maxdepth 1 | wc -l)" -eq 2 ]] && pass "(old releases were pruned)" || fail "nothing pruned"
    [[ "$(cat "${D}/shared/media/seed.txt")" == seed && -z "$(find "${D}/shared" -name '*.cipi-tmp')" ]] && pass "a later checkout does not overwrite the shared directory" || fail "shared overwritten"
    cfg ""; deploy
    [[ ! -L "${D}/current/media" && -f "${D}/shared/media/photo.jpg" ]] && pass "no longer shared: the files stay in ~/shared" || fail "unshare"
fi

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
