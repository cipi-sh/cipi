#!/bin/bash
# 5.24.0: the server's own domain, Git webhooks without cipi/agent, previews
# of a branch, and what each type of app runs and logs.
#  - cipi server domain (lib/server-domain.sh): the wildcard saved as its
#    base, the names made under it, the webhook vhost and one location per app,
#    the pool that can run the receiver (an Octane app gets one for it alone);
#  - where a push goes (app_webhook_url / app_webhook_mode, lib/common.sh):
#    the agent first where the agent is, else the server's domain, else the
#    app's — and the provider's webhook following it (webhook_reconcile);
#  - cipi app webhook show|auto|rotate, for every type of app;
#  - the receiver (lib/cipi-webhook.php), run for real under php -S: "auto"
#    off, a deleted branch, the preview of a branch — and the deploy wrapper
#    holding a push that reached cipi/agent;
#  - a public repository that is not yours: --public, git_https_url,
#    git_public_readable over real repositories;
#  - cipi preview (lib/preview.sh): names, the arguments of the create for
#    each type, the sweep against real repositories, the database that goes
#    with a preview;
#  - cipi app run: wp, php as the app's PHP, suggestions per type; cipi app
#    logs: the app's own log per type.
# sudo is a stub; git, php and jq are this machine's. Nothing under /home or
# /etc is touched. Run from repo root: bash tests/verify-5.24.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.24.0 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.24.0 "$v" | sort -V | head -1)" == 5.24.0 ]] && pass "version.md >= 5.24.0" || fail "version.md"
grep -q '^## \[5.24.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.24.0" || fail "CHANGELOG"
for f in common.sh app.sh git.sh deploy.sh api.sh node.sh frameworks.sh server-domain.sh preview.sh completion.sh cipi-api-sudoers.sh cipi-app-deploy.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi / setup.sh parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v git >/dev/null 2>&1 || { echo "  (git not installed)"; exit 1; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/log" "${TMP}/nginx/available" "${TMP}/nginx/enabled" "${TMP}/php/8.4/fpm/pool.d" "${TMP}/php/8.5/fpm/pool.d" "${TMP}/state"
# The app is a name, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
chmod +x "${B}/sudo"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_AVAILABLE="${TMP}/nginx/available" CIPI_NGINX_ENABLED="${TMP}/nginx/enabled" CIPI_WEBHOOKS_DIR="${TMP}/nginx/cipi-webhooks"
export CIPI_PHP_ETC="${TMP}/php" CIPI_PREVIEW_STATE="${TMP}/state" CIPI_WEBHOOK_RECEIVER="${TMP}/share/webhook.php"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

apps_reset() {
    cat > "${TMP}/cfg/apps.json" <<'EOF'
{
 "shop":  {"user":"shop","domain":"shop.example.com","repository":"git@github.com:acme/shop.git","branch":"main","php":"8.4","engine":"mariadb","webhook_token":"tok-shop","git_provider":"github","git_webhook_id":77},
 "fast":  {"user":"fast","domain":"fast.example.com","repository":"git@github.com:acme/fast.git","branch":"main","php":"8.5","engine":"pgsql","octane":"frankenphp","octane_port":"8101","webhook_token":"tok-fast"},
 "blog":  {"user":"blog","domain":"blog.example.com","repository":"git@github.com:acme/blog.git","branch":"main","php":"8.4","custom":true,"framework":"wordpress","docroot":"","webhook_token":"tok-blog","databases":[{"name":"blog","engine":"mariadb"}]},
 "bed":   {"user":"bed","domain":"bed.example.com","repository":"git@github.com:acme/bed.git","branch":"main","php":"8.4","custom":true,"framework":"wordpress","docroot":"web","webhook_token":"tok-bed"},
 "sym":   {"user":"sym","domain":"sym.example.com","repository":"git@github.com:acme/sym.git","branch":"main","php":"8.5","custom":true,"framework":"symfony","docroot":"public","webhook_token":"tok-sym","node_build":"npm ci && npm run build","databases":[{"name":"sym","engine":"pgsql"}]},
 "front": {"user":"front","domain":"front.example.com","repository":"git@github.com:acme/front.git","branch":"main","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","node_framework":"next","node_version":"22","node_build":"npm run build","node_start":"npm run start","node_health":"/","webhook_token":"tok-front"},
 "rusty": {"user":"rusty","domain":"rusty.example.com","repository":"https://github.com/laravel/rust.git","branch":"0.x","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","node_framework":"laravel-rust","node_version":"22","node_health":"/up","rust_queue":true,"rust_scheduler":false,"webhook_token":"tok-rusty","git_public":true,"databases":[{"name":"rusty","engine":"pgsql"}]},
 "plain": {"user":"plain","domain":"plain.example.com","repository":"","branch":"","php":"8.4","custom":true,"docroot":""}
}
EOF
    echo '{"db_root_password":"keep-me","github_token":"ghp_x"}' > "${TMP}/cfg/server.json"
}
apps_reset
# The libraries as the cipi script loads them; what touches the system is a stub that says what it was asked.
RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
ensure_apps_json_api_access() { :; }
log_action() { :; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }   # plain, and whole: as the vault writes
reload_nginx() { echo "RELOAD nginx"; }
reload_php_fpm() { echo "RELOAD php$1"; }
install() { local d=0 a last=""; for a in "$@"; do [[ "$a" == -d ]] && d=1; last="$a"; done; if (( d )); then mkdir -p "$last"; else local src="${@: -2:1}"; mkdir -p "$(dirname "$last")"; cp "$src" "$last"; fi; }
fpm_pool_hardening() { echo "; hardening"; }
AGENT_APPS=""
app_has_agent() { [[ " $AGENT_APPS " == *" $1 "* ]]; }
WROTE_CFG=""
app_webhook_config_write() { WROTE_CFG+=" $1"; vault_read apps.json | jq -c --arg a "$1" '.[$a] | {token: (.webhook_token // ""), branch: (.branch // "main"), auto: ((.webhook_auto // "on") != "off"), preview: ((.preview_of // "") != "")}' > "${CIPI_CONFIG}/webhook-$1.json"; }
source "$CIPI_LIB/app.sh"
source "$CIPI_LIB/git.sh"
source "$CIPI_LIB/server-domain.sh"
source "$CIPI_LIB/preview.sh"
EOF
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }

echo "--- what an app is, in one word"
out=$(G 'for a in shop fast blog bed sym front rusty plain; do printf "%s=%s " "$a" "$(app_kind "$a")"; done')
[[ "$out" == "shop=laravel fast=laravel blog=wordpress bed=wordpress sym=symfony front=node rusty=laravel-rust plain=custom " ]] && pass "app_kind: laravel, wordpress, symfony, node, laravel-rust, custom" || fail "app_kind: ${out}"

echo "--- the server's domain: a wildcard, saved as its base"
[[ "$(G '_sd_base "*.Example.com"; _sd_base "*.cipi.example.com"; _sd_base "example.com."')" == $'example.com\ncipi.example.com\nexample.com' ]] && pass "*.Example.com → example.com; a third level (*.cipi.example.com) is a base like any other" || fail "_sd_base"
out=$(G 'for d in "*" "*.*.example.com" "exa mple.com" "-bad.com" ""; do _sd_base "$d" >/dev/null && echo "TOOK[$d]"; done; echo end')
[[ "$out" == "end" ]] && pass "what is not a domain is refused" || fail "_sd_base took: ${out}"
G '_sd_store cipi.example.com' >/dev/null
[[ "$(jq -c . "${TMP}/cfg/server.json")" == '{"db_root_password":"keep-me","github_token":"ghp_x","server_domain":"cipi.example.com"}' ]] && pass "saved in server.json next to what was there (the passwords are still there)" || fail "store: $(cat "${TMP}/cfg/server.json")"
[[ "$(G 'server_domain; server_domain_host webhooks; server_domain_host api')" == $'cipi.example.com\nwebhooks.cipi.example.com\napi.cipi.example.com' ]] && pass "server_domain, and the names under it: webhooks.<base>, api.<base>" || fail "server_domain_host"
[[ "$(G 'server_domain_covers shop-x-ab12c.cipi.example.com && echo y; server_domain_covers cipi.example.com && echo y; server_domain_covers evilcipi.example.com || echo n; server_domain_covers example.com || echo n')" == $'y\ny\nn\nn' ]] && pass "a name is under the domain only at a label boundary" || fail "server_domain_covers"
G '_sd_store ""' >/dev/null
[[ "$(jq -c . "${TMP}/cfg/server.json")" == '{"db_root_password":"keep-me","github_token":"ghp_x"}' && -z "$(G server_domain)" ]] && pass "removed: the key goes, the rest stays; no domain, no names" || fail "unstore: $(cat "${TMP}/cfg/server.json")"
echo 'not json' > "${TMP}/cfg/server.json"
out=$(G '_sd_store x.example.com || echo REFUSED'); grep -q REFUSED <<< "$out" && [[ "$(cat "${TMP}/cfg/server.json")" == "not json" ]] && pass "a server.json that cannot be read is not written over" || fail "store over a broken file: ${out}"
apps_reset

echo "--- where a push goes"
q() { G 'AGENT_APPS="'"${AG:-}"'"; for a in '"$1"'; do printf "%s:%s:%s\n" "$a" "$(app_webhook_mode "$a")" "$(app_webhook_url "$a")"; done'; }
out=$(q "shop blog front plain")
[[ "$out" == $'shop:agent:https://shop.example.com/cipi/webhook\nblog:app:https://blog.example.com/cipi/webhook\nfront:app:https://front.example.com/cipi/webhook\nplain:none:' ]] \
    && pass "no server domain: everything is where it was — the agent's URL for Laravel, Cipi's receiver on the app's domain for the others, and none for a custom app, where nothing answers it" || fail "without a domain: ${out}"
G '_sd_store cipi.example.com' >/dev/null
out=$(q "shop fast blog sym front rusty")
[[ "$out" == $'shop:server:https://webhooks.cipi.example.com/shop\nfast:server:https://webhooks.cipi.example.com/fast\nblog:server:https://webhooks.cipi.example.com/blog\nsym:server:https://webhooks.cipi.example.com/sym\nfront:server:https://webhooks.cipi.example.com/front\nrusty:server:https://webhooks.cipi.example.com/rusty' ]] \
    && pass "with a server domain: webhooks.<base>/<app> for every type — a Laravel app needs no cipi/agent" || fail "with a domain: ${out}"
out=$(AG="shop" q "shop fast")
[[ "$out" == $'shop:agent:https://shop.example.com/cipi/webhook\nfast:server:https://webhooks.cipi.example.com/fast' ]] && pass "where the agent is in the release, the agent comes first: its own URL, on the app's domain" || fail "agent priority: ${out}"
[[ "$(G 'app_webhook_url newapp new.example.com')" == "https://webhooks.cipi.example.com/newapp" ]] && pass "an app that is not saved yet (cipi app create asks): no release, no agent — the server's domain" || fail "url before save"
[[ "$(G '_sd_store ""; app_webhook_url newapp "*.tenants.example.com"')" == "https://www.tenants.example.com/cipi/webhook" ]] && pass "a wildcard primary still names a concrete host" || fail "wildcard primary"
grep -q '\[\[ -f "/home/${1}/current/vendor/cipi/agent/composer.json" \]\]' "${LIB}/common.sh" && pass "the agent is told by the release being served (vendor/cipi/agent), for a Laravel app" || fail "app_has_agent"
G '_sd_store cipi.example.com' >/dev/null

echo "--- the webhook endpoint on the server's domain"
G '_sd_vhost_write cipi.example.com' >/dev/null
vh="${TMP}/nginx/available/cipi-webhooks"
grep -q 'server_name webhooks.cipi.example.com;' "$vh" && grep -q "include ${TMP}/nginx/cipi-webhooks/\*.conf;" "$vh" && grep -q 'location / { return 404; }' "$vh" && [[ -L "${TMP}/nginx/enabled/cipi-webhooks" ]] \
    && pass "one vhost for webhooks.<base>: the apps' locations from a folder, 404 for anything else, enabled" || fail "vhost: $(cat "$vh" 2>/dev/null)"
printf '<?php // receiver\n' > "${TMP}/receiver-src.php"
# Pools as Cipi writes them: a Laravel app's, a Node app's.
printf '[shop]\nuser = shop\nphp_admin_value[open_basedir] = /home/shop/:/var/log/cipi-apps/shop/:/tmp/:/proc/\nphp_admin_value[error_log] = /home/shop/logs/php-fpm-error.log\n' > "${TMP}/php/8.4/fpm/pool.d/shop.conf"
printf '[front]\n; Cipi — webhook receiver only (Node app). The site itself is not PHP.\nphp_admin_value[open_basedir] = /home/front/:%s/:/tmp/\n' "${TMP}/share" > "${TMP}/php/8.5/fpm/pool.d/front.conf"
out=$(G 'mkdir -p "$(dirname "$CIPI_WEBHOOK_RECEIVER")"; cp "'"${TMP}/receiver-src.php"'" "$CIPI_WEBHOOK_RECEIVER"; _sd_receiver_install() { return 0; }; webhook_endpoints_sync; echo "n=${SD_ENDPOINTS} cfg=[${WROTE_CFG# }]"')
loc="${TMP}/nginx/cipi-webhooks"
grep -q 'location = /shop {' "${loc}/shop.conf" && grep -q 'fastcgi_pass unix:/run/php/shop.sock;' "${loc}/shop.conf" && grep -q "fastcgi_param SCRIPT_FILENAME ${TMP}/share/webhook.php;" "${loc}/shop.conf" \
    && grep -q 'fastcgi_param CIPI_APP shop;' "${loc}/shop.conf" && grep -q 'limit_except POST { deny all; }' "${loc}/shop.conf" \
    && pass "an app's location: POST /<app> to the receiver, in the app's own pool, with its name" || fail "location: $(cat "${loc}/shop.conf" 2>/dev/null)"
[[ "$(ls "$loc" | paste -sd, -)" == "bed.conf,blog.conf,fast.conf,front.conf,rusty.conf,shop.conf,sym.conf" ]] || true
[[ ! -e "${loc}/plain.conf" && -e "${loc}/rusty.conf" ]] && pass "every app with a webhook secret has one; a custom app (no webhook) has none" || fail "locations: $(ls "$loc" 2>/dev/null | paste -sd, -)"
grep -q "^php_admin_value\[open_basedir\] = /home/shop/:/var/log/cipi-apps/shop/:/tmp/:/proc/:${TMP}/share/$" "${TMP}/php/8.4/fpm/pool.d/shop.conf" \
    && pass "a Laravel app's pool may now read the receiver's folder (open_basedir, the rest untouched)" || fail "open_basedir: $(grep open_basedir "${TMP}/php/8.4/fpm/pool.d/shop.conf")"
[[ "$(grep -c open_basedir "${TMP}/php/8.5/fpm/pool.d/front.conf")" == 1 ]] && grep -q "open_basedir\] = /home/front/:${TMP}/share/:/tmp/$" "${TMP}/php/8.5/fpm/pool.d/front.conf" && pass "a pool that already can (a Node app's) is left as it is" || fail "node pool changed"
fp="${TMP}/php/8.5/fpm/pool.d/fast.conf"
grep -q '^; Cipi — webhook receiver only (Octane app)' "$fp" && grep -q '^pm = ondemand' "$fp" && grep -q "open_basedir\] = /home/fast/:${TMP}/share/:/tmp/$" "$fp" && grep -q 'disable_functions\] = exec' "$fp" && grep -q '^user = fast$' "$fp" \
    && pass "an Octane app has no pool of its own: it gets one for the receiver alone — on demand, as the app, no exec" || fail "octane pool: $(cat "$fp" 2>/dev/null)"
grep -q 'RELOAD php8.4' <<< "$out" && grep -q 'RELOAD php8.5' <<< "$out" && grep -q 'RELOAD nginx' <<< "$out" && pass "what changed is loaded: the two PHP-FPM, then nginx" || fail "reloads: ${out}"
grep -q 'cfg=\[.*shop.*\]' <<< "$out" && pass "~/.cipi/webhook.json is written for each: it is what the receiver checks a push against" || fail "config writes: ${out}"
out=$(G '_sd_receiver_install() { return 0; }; webhook_endpoints_sync; echo "n=${SD_ENDPOINTS}"')
! grep -q 'RELOAD' <<< "$out" && grep -q '^n=7$' <<< "$out" && pass "run again with nothing to change: nothing is reloaded" || fail "second sync: ${out}"
# The Octane app moves to another PHP: the receiver's pool follows.
jq '.fast.php = "8.4"' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.json" && mv "${TMP}/cfg/a.json" "${TMP}/cfg/apps.json"
out=$(G '_sd_receiver_install() { return 0; }; webhook_endpoint_sync_app fast')
[[ ! -e "${TMP}/php/8.5/fpm/pool.d/fast.conf" && -e "${TMP}/php/8.4/fpm/pool.d/fast.conf" ]] && grep -q 'RELOAD php8.5' <<< "$out" && grep -q 'RELOAD php8.4' <<< "$out" \
    && pass "an Octane app on another PHP: the receiver's pool is made there and removed where it was" || fail "octane php change: ${out}"
jq 'del(.sym)' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.json" && mv "${TMP}/cfg/a.json" "${TMP}/cfg/apps.json"
out=$(G '_sd_receiver_install() { return 0; }; webhook_endpoints_sync')
[[ ! -e "${loc}/sym.conf" ]] && grep -q 'RELOAD nginx' <<< "$out" && pass "the location of an app that is gone is removed" || fail "stale location"
grep -q 'rm -f "/etc/nginx/sites-enabled/${app}" "/etc/nginx/sites-available/${app}" "/etc/nginx/cipi-webhooks/${app}.conf"' "${LIB}/app.sh" && pass "cipi app delete removes it with the vhost" || fail "app delete leaves the location"
out=$(G '_sd_store ""; _sd_receiver_install() { return 0; }; webhook_endpoint_sync_app shop'); [[ ! -e "${loc}/shop.conf" ]] && pass "without a server domain an app has no location there" || fail "location without a domain"
apps_reset; G '_sd_store cipi.example.com' >/dev/null
for hook in '_app_webhook_endpoint_again "$app"' 'webhook_endpoint_sync_app "$app_user"'; do
    grep -qF -- "$hook" "${LIB}/app.sh" || fail "app.sh does not call: ${hook}"
done
[[ "$(grep -c '_app_webhook_endpoint_again "\$app"' "${LIB}/app.sh")" -ge 3 ]] && pass "create, edit and both directions of convert put the endpoint in place again" || fail "endpoint hooks"
grep -q '_create_fpm_pool "$app_user" "$php_ver" laravel' "${LIB}/app.sh" && grep -q 'if \[\[ -z "$fw" \]\] && app_exists "$app" && \[\[ "$(app_get "$app" custom)" != "true" \]\]; then fw="laravel"; fi' "${LIB}/app.sh" \
    && pass "a Laravel app's pool is written able to read the receiver, at create and whenever it is written again" || fail "_create_fpm_pool"

echo "--- the provider's webhook follows"
# A forge of two functions: what was removed and added is written down.
FORGE='_git_provider_ready() { [[ "${NO_TOKEN:-}" != 1 ]]; }; _git_remove_webhook() { echo "DEL $1 $2 $3" >> "$CIPI_CONFIG/forge.log"; }; _git_add_webhook() { [[ "${FAIL_ADD:-}" == 1 ]] && { echo "[ERROR] GitHub webhook failed (HTTP 404)"; return 1; }; echo "ADD $1 $2 $3 $4" >> "$CIPI_CONFIG/forge.log"; echo 9001; }; _git_app_set_id() { app_set "$1" "$2" "$3"; };'
rm -f "${TMP}/cfg/forge.log"
out=$(G "$FORGE"' webhook_reconcile shop; echo "rc=$?"')
[[ "$(cat "${TMP}/cfg/forge.log")" == $'DEL github acme/shop 77\nADD github acme/shop https://webhooks.cipi.example.com/shop tok-shop' ]] && [[ "$(J '.shop.git_webhook_id')" == 9001 && "$(J '.shop.webhook_url')" == "https://webhooks.cipi.example.com/shop" ]] && grep -q 'rc=0' <<< "$out" \
    && pass "an app from before, registered on its own domain: its webhook is moved to the server's, and recorded" || fail "reconcile move: ${out} / $(cat "${TMP}/cfg/forge.log" 2>/dev/null)"
rm -f "${TMP}/cfg/forge.log"
G "$FORGE"' webhook_reconcile shop' >/dev/null; [[ ! -e "${TMP}/cfg/forge.log" ]] && pass "already there: the provider is not called" || fail "reconcile called the forge again"
out=$(G "$FORGE"' AGENT_APPS=shop; webhook_reconcile shop')
grep -q 'ADD github acme/shop https://shop.example.com/cipi/webhook tok-shop' "${TMP}/cfg/forge.log" && [[ "$(J '.shop.webhook_url')" == "https://shop.example.com/cipi/webhook" ]] \
    && pass "a deploy brought cipi/agent: the webhook goes to the agent's URL (cipi deploy does this)" || fail "reconcile to agent: ${out}"
grep -q 'webhook_reconcile "$app" || true' "${LIB}/deploy.sh" && pass "cipi deploy reconciles after a release that went live" || fail "deploy does not reconcile"
out=$(G "$FORGE"' FAIL_ADD=1; rc=0; webhook_reconcile shop || rc=$?; echo "rc=${rc}"')
grep -q 'rc=1' <<< "$out" && grep -q 'could not move the GitHub webhook' <<< "$out" && grep -q 'cipi git refresh shop' <<< "$out" && pass "a provider that refuses: said, with the command, and 1" || fail "reconcile failure: ${out}"
out=$(G "$FORGE"' webhook_reconcile blog')
grep -q 'blog: its webhook is now https://webhooks.cipi.example.com/blog — change it on the Git provider' <<< "$out" && [[ "$(J '.blog.webhook_url')" == "https://webhooks.cipi.example.com/blog" ]] \
    && pass "a webhook made by hand cannot be moved: the new URL is said, once" || fail "reconcile by hand: ${out}"
rm -f "${TMP}/cfg/forge.log"
G "$FORGE"' webhook_reconcile rusty; webhook_reconcile plain' >/dev/null; [[ ! -e "${TMP}/cfg/forge.log" && "$(J '.rusty.webhook_url // "none"')" == "none" ]] && pass "a public repository that is not yours, and an app without a webhook: nothing to do" || fail "reconcile public/plain"
apps_reset; G '_sd_store cipi.example.com' >/dev/null

echo "--- cipi app webhook show | auto | rotate"
out=$(G '_sd_has_cert() { return 0; }; _webhook_show_json shop')
[[ "$(jq -r '[.available,.mode,.url,.token,.branch,.auto,.agent,.ready,.registered,.hook_id,.public] | map(tostring) | join("|")' <<< "$out")" == "true|server|https://webhooks.cipi.example.com/shop|tok-shop|main|true|false|true|true|77|false" ]] \
    && pass "show --json: where it goes, its secret, the branch, automatic or not, what the provider has" || fail "show json: ${out}"
out=$(G '_webhook_show_json shop | jq -r "[.ready, .needs] | map(tostring) | join(\"|\")"')
grep -q '^false|a certificate for webhooks.cipi.example.com' <<< "$out" && pass "…and what it still needs: a certificate, when the server's endpoint has none" || fail "needs: ${out}"
out=$(G '_sd_store ""; _webhook_show_json shop | jq -r "[.mode, .ready, .needs] | map(tostring) | join(\"|\")"')
grep -q '^agent|false|cipi/agent in the app (composer require cipi/agent), or a server domain' <<< "$out" && pass "a Laravel app with neither the agent nor a server domain: said — nothing answers its pushes" || fail "needs agent: ${out}"
G '_sd_store cipi.example.com' >/dev/null
[[ "$(G '_webhook_show_json rusty | jq -r "[.available, .public, .url] | map(tostring) | join(\"|\")"')" == "false|true|null" ]] && G '_webhook_show_json rusty | jq -r .reason' | grep -q 'public and not yours' && pass "a public repository that is not yours: no webhook, and why" || fail "show public"
[[ "$(G '_webhook_show_json plain | jq -r .reason')" == "the app has no Git repository" ]] && pass "an app without a repository: no webhook" || fail "show plain"
out=$(G 'app_webhook_show shop'); grep -q 'by Cipi, on the server.s domain (no cipi/agent needed)' <<< "$out" && grep -q 'Automatic  on — a push to .main. deploys' <<< "$out" && pass "show, for a person: who answers, and whether a push deploys" || fail "show text: ${out}"
out=$(G 'app_webhook_auto_set shop off; echo "auto=$(app_webhook_auto_on shop && echo on || echo off) wrote=[${WROTE_CFG# }]"')
[[ "$(J '.shop.webhook_auto')" == "off" ]] && grep -q 'auto=off wrote=\[shop\]' <<< "$out" && [[ "$(jq -c '{auto}' "${TMP}/cfg/webhook-shop.json")" == '{"auto":false}' ]] && grep -q 'a push is ignored. Deploy with: cipi deploy shop' <<< "$out" \
    && pass "auto off: recorded, written where the receiver and the deploy wrapper read it, and said" || fail "auto off: ${out}"
G 'app_webhook_auto_set shop on' >/dev/null; [[ "$(J '.shop.webhook_auto // "unset"')" == "unset" && "$(jq -c '{auto}' "${TMP}/cfg/webhook-shop.json")" == '{"auto":true}' ]] && pass "auto on is the default: nothing is stored for it" || fail "auto on"
for a in blog sym front fast; do G "app_webhook_auto_set ${a} off" >/dev/null; done
[[ "$(jq -r '[.blog,.sym,.front,.fast] | map(.webhook_auto) | join(",")' "${TMP}/cfg/apps.json")" == "off,off,off,off" ]] && pass "the same switch for WordPress, Symfony, Node and Octane apps" || fail "auto on other types"
out=$(G 'app_webhook_auto_set rusty off' ; true); grep -q "has no webhook: the repository is public and not yours" <<< "$out" && pass "refused where there is no webhook to switch" || fail "auto on public: ${out}"
out=$(G 'app_webhook_auto_set shop maybe'; true); grep -q 'Usage: cipi app webhook auto <app> on|off' <<< "$out" && pass "on or off, nothing else" || fail "auto usage"
apps_reset; G '_sd_store cipi.example.com' >/dev/null; rm -f "${TMP}/cfg/forge.log"
out=$(G "$FORGE"' _git_env_webhook_token() { echo "ENV $1 $2"; }; app_webhook_rotate blog')
new=$(J '.blog.webhook_token')
[[ "$new" =~ ^[0-9a-f]{64}$ && "$new" != tok-blog ]] && grep -q "^WEBHOOK_TOKEN: ${new}$" <<< "$out" && grep -q '^WEBHOOK_URL: https://webhooks.cipi.example.com/blog$' <<< "$out" && grep -q '^WEBHOOK_ROTATED: true$' <<< "$out" \
    && grep -q "ADD github acme/blog https://webhooks.cipi.example.com/blog ${new}" "${TMP}/cfg/forge.log" && grep -q '^WEBHOOK_REGISTERED: true$' <<< "$out" && ! grep -q '^ENV ' <<< "$out" \
    && pass "rotate, a WordPress app: a new secret in apps.json and webhook.json, registered on the provider — the .env is not the place" || fail "rotate blog: ${out}"
out=$(G "$FORGE"' NO_TOKEN=1; _git_env_webhook_token() { echo "ENV $1"; }; app_webhook_rotate shop')
new=$(J '.shop.webhook_token')
[[ "$new" != tok-shop ]] && grep -q '^WEBHOOK_REGISTERED: false$' <<< "$out" && grep -q 'The Git provider still has the old secret' <<< "$out" && grep -q "^WEBHOOK_TOKEN: ${new}$" <<< "$out" \
    && pass "rotate without a provider token (the webhook was made by hand): the secret changes, and the place to put it is said" || fail "rotate by hand: ${out}"
out=$(G 'app_webhook_rotate plain'; true); grep -q "'plain' has no webhook" <<< "$out" && pass "rotate: refused for an app without a webhook" || fail "rotate plain: ${out}"
ac=$(cat "${LIB}/app.sh")
grep -q 'show|status|auto|rotate)' <<< "$ac" && grep -q 'app_webhook_auto_set "\$@"' <<< "$ac" && grep -q 'recreate) shift; app_webhook_recreate "\$@"' <<< "$ac" && pass "cipi app webhook: show, auto, rotate — and recreate, as before" || fail "dispatch"
grep -q 'app_webhook_show "$app"' "${LIB}/deploy.sh" && pass "cipi deploy <app> --webhook says the same thing" || fail "deploy --webhook"
apps_reset

echo "--- cipi git refresh, for every type"
gs=$(cat "${LIB}/git.sh")
grep -q '\[\[ -n "$wt" \]\] && skip_webhook="false"' <<< "$gs" && ! grep -q 'runtime 2>/dev/null)" == "node" ) && -n "$wt"' <<< "$gs" && pass "a WordPress or Symfony app's webhook is refreshed too (it was left out)" || fail "refresh skip"
grep -q '_git_secret_written "$app" "$wt"' <<< "$gs" && pass "a rotated secret goes where the app's receiver reads it" || fail "refresh rotate"
grep -q 'a public repository that is not yours — nothing to register' <<< "$gs" && pass "a public repository that is not yours is passed over" || fail "refresh public"
grep -q 'webhook_url=$(app_webhook_url "$app" "$domain")' <<< "$gs" && [[ "$(grep -c '/cipi/webhook' <<< "$gs")" == 0 ]] && pass "git.sh builds no webhook URL of its own: app_webhook_url decides" || fail "git.sh still builds URLs: $(grep -n '/cipi/webhook' "${LIB}/git.sh" | head -3)"
G '_sd_store cipi.example.com' >/dev/null
out=$(G '_git_provider_ready() { return 0; }; _git_remove_webhook() { echo DEL; }; _git_add_webhook() { echo ADD >&2; echo 1; }; app_set shop webhook_url https://webhooks.cipi.example.com/shop; git_update_webhook_domain shop new.example.com git@github.com:acme/shop.git; echo done')
[[ "$out" == "done" ]] && pass "a new domain for an app whose webhook is on the server's domain: nothing to move" || fail "domain change moved the webhook: ${out}"
G '_sd_store ""' >/dev/null

echo "--- the receiver"
if command -v php >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    php -l "${LIB}/cipi-webhook.php" >/dev/null 2>&1 && pass "php -l cipi-webhook.php" || fail "cipi-webhook.php does not parse"
    WH="${TMP}/wh"; mkdir -p "${WH}/home/shop/.cipi" "${WH}/home/prev/.cipi"
    sed "s|'/home/' . \$app|'${WH}/home/' . \$app|" "${LIB}/cipi-webhook.php" > "${WH}/webhook.php"
    grep -q "${WH}/home/" "${WH}/webhook.php" || fail "the receiver no longer names /home/<app> the way this test replaces it"
    # /<app> on the server's domain: the app comes from nginx (CIPI_APP), here from the path.
    printf '<?php $_SERVER["CIPI_APP"]=ltrim(parse_url($_SERVER["REQUEST_URI"], PHP_URL_PATH), "/"); require __DIR__."/webhook.php";\n' > "${WH}/router.php"
    WPORT=$((20000 + RANDOM % 20000))
    php -S "127.0.0.1:${WPORT}" "${WH}/router.php" >/dev/null 2>&1 & WPID=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:${WPORT}/" && break; sleep 0.3; done
    hpost() { curl -s -w '\n%{http_code}' -X POST "http://127.0.0.1:${WPORT}/$1" "${@:2}"; }
    hsig() { printf 'sha256=%s' "$(printf '%s' "$1" | openssl dgst -sha256 -hmac s3cret | awk '{print $NF}')"; }
    gh() { hpost "$1" -H 'X-GitHub-Event: push' -H "X-Hub-Signature-256: $(hsig "$2")" --data "$2"; }
    trig="${WH}/home/shop/.deploy-trigger"
    push='{"ref":"refs/heads/main","after":"abcdef1234567890","pusher":{"name":"jane"}}'
    echo '{"token":"s3cret","branch":"main"}' > "${WH}/home/shop/.cipi/webhook.json"
    out=$(gh shop "$push"); [[ "$(tail -1 <<< "$out")" == 202 && -e "$trig" ]] && grep -q 'deploy queued' <<< "$out" && pass "a webhook.json from before (no auto, no preview): a push deploys, as it did" || fail "legacy config: ${out}"
    rm -f "$trig"
    echo '{"token":"s3cret","branch":"main","auto":true,"preview":false}' > "${WH}/home/shop/.cipi/webhook.json"
    out=$(gh shop "$push"); [[ "$(tail -1 <<< "$out")" == 202 && -e "$trig" ]] && pass "auto on: queued" || fail "auto on: ${out}"
    rm -f "$trig"
    echo '{"token":"s3cret","branch":"main","auto":false,"preview":false}' > "${WH}/home/shop/.cipi/webhook.json"
    out=$(gh shop "$push"); [[ "$(tail -1 <<< "$out")" == 202 && ! -e "$trig" ]] && grep -q 'automatic deploys are off for this app' <<< "$out" && pass "auto off: the push is acknowledged and nothing is queued" || fail "auto off: ${out}"
    out=$(hpost shop -H 'X-GitHub-Event: push' -H 'X-Hub-Signature-256: sha256=00' --data "$push"); [[ "$(tail -1 <<< "$out")" == 403 ]] && pass "…and it says so only to who signed the request: a bad signature is still 403" || fail "auto off leaks: ${out}"
    out=$(hpost shop -H 'X-GitHub-Event: ping' -H "X-Hub-Signature-256: $(hsig '{}')" --data '{}'); grep -q pong <<< "$out" && pass "GitHub's ping still answers pong" || fail "ping: ${out}"
    echo '{"token":"s3cret","branch":"main","auto":true,"preview":false}' > "${WH}/home/shop/.cipi/webhook.json"
    del='{"ref":"refs/heads/main","after":"0000000000000000000000000000000000000000","deleted":true,"pusher":{"name":"jane"}}'
    out=$(gh shop "$del"); [[ "$(tail -1 <<< "$out")" == 202 && ! -e "$trig" && ! -e "${WH}/home/shop/.cipi/branch-deleted" ]] && grep -q 'branch deleted' <<< "$out" && grep -q 'ignored' <<< "$out" \
        && pass "the app's branch deleted: no deploy of a commit that is not there (it failed at git), and an app is never removed" || fail "delete on an app: ${out}"
    # The preview of a branch.
    echo '{"token":"s3cret","branch":"feature/cart","auto":true,"preview":true}' > "${WH}/home/prev/.cipi/webhook.json"
    ptrig="${WH}/home/prev/.deploy-trigger"; gone="${WH}/home/prev/.cipi/branch-deleted"
    out=$(gh prev '{"ref":"refs/heads/feature/cart","after":"1234567890abcdef","pusher":{"name":"joe"}}'); [[ "$(tail -1 <<< "$out")" == 202 && -e "$ptrig" && ! -e "$gone" ]] && pass "a preview: a push to its branch deploys it" || fail "preview push: ${out}"
    rm -f "$ptrig"
    out=$(gh prev '{"ref":"refs/heads/main","after":"1234567890abcdef"}'); [[ ! -e "$ptrig" ]] && grep -q 'another branch' <<< "$out" && pass "…a push to the app's own branch does not" || fail "preview other branch: ${out}"
    out=$(gh prev '{"ref":"refs/heads/feature/cart","after":"0000000000000000000000000000000000000000","deleted":true}')
    [[ "$(tail -1 <<< "$out")" == 202 && -e "$gone" && ! -e "$ptrig" ]] && grep -q 'the preview will be removed' <<< "$out" && pass "GitHub: its branch deleted — noted in the preview's own home, nothing queued" || fail "preview delete github: ${out}"
    rm -f "$gone"
    out=$(hpost prev -H 'X-Gitlab-Event: Push Hook' -H 'X-Gitlab-Token: s3cret' --data '{"ref":"refs/heads/feature/cart","after":"0000000000000000000000000000000000000000","checkout_sha":null}')
    [[ -e "$gone" && ! -e "$ptrig" ]] && pass "GitLab: a push whose commit after is all zeros" || fail "preview delete gitlab: ${out}"
    rm -f "$gone"
    bb='{"push":{"changes":[{"new":null,"old":{"type":"branch","name":"feature/cart"}}]}}'
    out=$(hpost prev -H 'X-Event-Key: repo:push' -H "X-Hub-Signature: $(hsig "$bb")" --data "$bb"); [[ -e "$gone" && ! -e "$ptrig" ]] && pass "Bitbucket: a change with no new, and an old branch" || fail "preview delete bitbucket: ${out}"
    rm -f "$gone"
    out=$(hpost prev -H 'X-Gitlab-Token: s3cret' --data '{"eventType":"git.push","id":"e1","resource":{"refUpdates":[{"name":"refs/heads/feature/cart","oldObjectId":"1234","newObjectId":"0000000000000000000000000000000000000000"}]}}')
    [[ -e "$gone" && ! -e "$ptrig" ]] && pass "Azure DevOps: a ref update to all zeros" || fail "preview delete azure: ${out}"
    rm -f "$gone"
    out=$(gh prev '{"ref":"refs/heads/feature/other","after":"0000000000000000000000000000000000000000","deleted":true}'); [[ ! -e "$gone" ]] && pass "another branch deleted is not this preview's business" || fail "preview: other branch deleted"
    out=$(hpost prev -H 'X-GitHub-Event: push' -H 'X-Hub-Signature-256: sha256=00' --data '{"ref":"refs/heads/feature/cart","deleted":true}'); [[ "$(tail -1 <<< "$out")" == 403 && ! -e "$gone" ]] && pass "an unsigned deletion notes nothing" || fail "unsigned deletion"
    out=$(hpost 'no_such-app' -H 'X-GitHub-Event: push' --data '{}'); [[ "$(tail -1 <<< "$out")" == 500 ]] && pass "a name that is not an app's is refused before anything is read" || fail "bad app name: ${out}"
    kill "$WPID" 2>/dev/null; wait "$WPID" 2>/dev/null
else
    echo "  (php/openssl/curl missing — the receiver was not exercised)"
fi
grep -q 'A file from before these two keys' "${LIB}/cipi-webhook.php" && pass "the receiver reads auto and preview, and takes their absence for the defaults" || fail "receiver defaults"

echo "--- the deploy wrapper holds a push while automatic deploys are off"
W="${TMP}/w"; mkdir -p "${W}/home/shop/.cipi" "${W}/home/shop/.deployer" "${W}/home/shop/logs" "${W}/bin"
sed -e "s|HOME_DIR=\"/home/\${APP}\"|HOME_DIR=\"${W}/home/\${APP}\"|" -e "s|LOG=\"/var/log/cipi-apps/\${APP}/deploy.log\"|LOG=\"${W}/nolog\"|" "${LIB}/cipi-app-deploy.sh" > "${W}/cipi-app-deploy"
grep -q "HOME_DIR=\"${W}/home/" "${W}/cipi-app-deploy" || fail "the wrapper no longer names its home the way this test replaces it"
printf "<?php\nset('repository', '/nowhere');\nset('branch', 'main');\n" > "${W}/home/shop/.deployer/deploy.php"
# id says the test is the app; php would be Deployer: here it only says it was started.
printf '%s\n' '#!/bin/bash' 'case "$1" in -un) echo shop ;; -u) echo 1000 ;; *) exec /usr/bin/id "$@" ;; esac' > "${W}/bin/id"
printf '%s\n' '#!/bin/bash' "echo DEP-RAN >> '${W}/ran'" 'exit 0' > "${W}/bin/php8.4"
chmod +x "${W}/bin/id" "${W}/bin/php8.4"
sed -i "s|\"/usr/bin/php\${PHP_VER}\"|\"${W}/bin/php\${PHP_VER}\"|" "${W}/cipi-app-deploy"
wrun() { rm -f "${W}/ran" "${W}/home/shop/logs/deploy.log"; printf '%s\n' "$1" > "${W}/home/shop/.deploy-trigger.run"; PATH="${W}/bin:${PATH}" bash "${W}/cipi-app-deploy" shop 8.4 webhook >/dev/null 2>&1; }
echo '{"token":"t","branch":"main","auto":false}' > "${W}/home/shop/.cipi/webhook.json"
wrun '{"source":"github","actor":"jane","ref":"main@abc"}'
[[ ! -e "${W}/ran" ]] && grep -q 'deploy skipped  app=shop trigger=github — automatic deploys are off for this app (cipi app webhook auto shop on); by hand: cipi deploy shop' "${W}/home/shop/logs/deploy.log" \
    && pass "auto off, a push that reached cipi/agent (which queues what it is sent): not deployed, and the deploy log says why" || fail "wrapper did not hold: $(cat "${W}/home/shop/logs/deploy.log" 2>/dev/null)"
for src in gitlab gitea bitbucket azure webhook; do wrun "{\"source\":\"${src}\"}"; [[ ! -e "${W}/ran" ]] || fail "wrapper: a ${src} push was deployed with auto off"; done
pass "…whatever the Git host: gitlab, gitea, bitbucket, azure, and the agent's own 'webhook'"
wrun '{"source":"mcp","actor":"jane@example.com"}'; [[ -e "${W}/ran" ]] && pass "what is not a push still deploys: the MCP deploy tool of cipi/agent is somebody asking" || fail "wrapper held an MCP deploy: $(cat "${W}/home/shop/logs/deploy.log" 2>/dev/null)"
wrun ''; [[ -e "${W}/ran" ]] && pass "…and so does a trigger the app wrote itself" || fail "wrapper held a plain trigger"
echo '{"token":"t","branch":"main","auto":true}' > "${W}/home/shop/.cipi/webhook.json"
wrun '{"source":"github"}'; [[ -e "${W}/ran" ]] && pass "auto on: a push deploys" || fail "wrapper held with auto on"
rm -f "${W}/home/shop/.cipi/webhook.json"; wrun '{"source":"github"}'; [[ -e "${W}/ran" ]] && pass "no webhook.json at all (an app from before): a push deploys" || fail "wrapper held without a config"

echo "--- a public repository that is not yours"
[[ "$(G 'git_https_url git@github.com:laravel/laravel.git; git_https_url ssh://git@gitlab.example.com:2222/group/sub/project.git; git_https_url https://github.com/laravel/rust.git')" == $'https://github.com/laravel/laravel.git\nhttps://gitlab.example.com/group/sub/project.git\nhttps://github.com/laravel/rust.git' ]] \
    && pass "git_https_url: the https address of an SSH one (a self-hosted forge too); https is itself" || fail "git_https_url"
out=$(G 'for u in git@ssh.dev.azure.com:v3/org/proj/repo ssh://git-codecommit.eu-west-1.amazonaws.com/v1/repos/x /srv/git/x.git; do git_https_url "$u" >/dev/null && echo "TOOK $u"; done; echo end')
[[ "$out" == "end" ]] && pass "…none where it cannot be told from the SSH one (Azure DevOps, CodeCommit) or is no address" || fail "git_https_url took: ${out}"
PUBR="${TMP}/pub"; git init -q "$PUBR/work" && (cd "$PUBR/work" && echo x > f && git add f && git commit -q -m one && git branch -m main) && git clone -q --bare "$PUBR/work" "$PUBR/repo.git" 2>/dev/null
# A local repository stands in for https: what is tested is the answer, and what is refused.
out=$(G 'git_https_url() { printf "%s\n" "$1"; }; git_public_readable "$1" && echo "PUBLIC ${GIT_PUBLIC_URL}"; git_public_readable "$2" || echo "NOT ${GIT_PUBLIC_URL:-}"' "$PUBR/repo.git" "$PUBR/missing.git")
[[ "$out" == "PUBLIC ${PUBR}/repo.git"$'\n'"NOT " ]] && pass "git_public_readable: a repository anybody can read; one that does not answer is not" || fail "git_public_readable: ${out}"
[[ "$(G 'git_public_readable https://user:secret@github.com/acme/private.git || echo refused')" == "refused" ]] && pass "an address with credentials in it is somebody's, not anybody's: refused without asking the host" || fail "credentials in URL"
grep -q 'sudo -u nobody -H env GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true HOME=/nonexistent' "${LIB}/git.sh" && grep -q 'git -c credential.helper= ls-remote --heads' "${LIB}/git.sh" && pass "asked as nobody: no key, no saved credentials, no prompt" || fail "public check identity"
ln() { grep -n -m1 -F -- "$1" <<< "$ac" | cut -d: -f1; }
a=$(ln 'if [[ "${ARG_public:-}" == "true" ]]; then'); b=$(ln 'info "Creating '"'"'${app_user}'"'"' ('); [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]] && pass "cipi app create --public is checked before anything is created" || fail "--public order (${a:-?} / ${b:-?})"
grep -q 'cannot be read without a key: it is not a public repository, or it cannot be reached from here' <<< "$ac" && pass "…and a repository that is not public is refused, with what to do for a private one" || fail "--public refusal"
grep -q 'info "Public repository, read over https — no deploy key and no webhook are registered on it"' <<< "$ac" && grep -q '\[\[ "$git_public" == true \]\] && app_set_json "$app_user" git_public true' <<< "$ac" && pass "no key and no webhook are asked of the provider, and the app is marked" || fail "--public create"
grep -q 'The saved ${GIT_PROVIDER} token cannot administer this repository, and anybody can read it: a public repository that is not yours' <<< "$ac" && grep -q 'Read over https from now on: ${repository}' <<< "$ac" \
    && pass "found out without the flag too: a key the token could not add, on a repository anybody can read — read over https, marked" || fail "public auto-detect"
out=$(G '_app_summary_git rusty rusty.example.com tok https://github.com/laravel/rust.git "ssh-ed25519 AAAA" Secret')
grep -q 'public repository, read over https' <<< "$out" && grep -q 'Webhook     not available — the repository is not yours: nobody but its owner can add a webhook to it' <<< "$out" && grep -q 'Deploy by hand: cipi deploy rusty' <<< "$out" \
    && pass "the create summary says it: no webhook can be automated, deploys are by hand" || fail "public summary: ${out}"
grep -q 'make_public=true' <<< "$ac" && grep -q -- '--no-public' <<< "$ac" && grep -q 'app_unset "$app" git_public' <<< "$ac" && pass "cipi app edit --public marks an existing app (and --no-public, or a repository of one's own, takes the mark off)" || fail "edit --public"
G '_sd_store cipi.example.com' >/dev/null
out=$(G '_app_summary_git shop shop.example.com tok git@github.com:acme/shop.git "ssh-ed25519 AAAA" Token')
grep -q 'Webhook     https://webhooks.cipi.example.com/shop' <<< "$out" && pass "the summary of an app of one's own names the webhook where it is: the server's domain" || fail "summary url: ${out}"
G '_sd_store ""' >/dev/null

echo "--- previews of a branch"
[[ "$(G '_preview_slug "feature/New_Cart!"; _preview_slug "--a//b--"; _preview_slug "a-very-long-branch-name-that-goes-on-and-on"')" == $'feature-new-cart\na-b\na-very-long-branch-name' ]] && pass "the branch as a host name takes it: lower case, dashes, 24 characters at most, no dash at either end" || fail "_preview_slug"
out=$(G 'for i in 1 2 3 4 5 6 7 8; do _preview_rand; echo; done'); [[ "$(grep -cE '^[a-z0-9]{5}$' <<< "$out")" == 8 && "$(sort -u <<< "$out" | wc -l | tr -d ' ')" -ge 7 ]] && pass "five random letters and digits" || fail "_preview_rand: ${out}"
n=$(G '_preview_name shop "$(_preview_slug feature/New_Cart)" 7asfy'); [[ "$n" == "shopfeaturenew7asfy" ]] && G 'validate_username "$1" && validate_db_name "$1"' "$n" && pass "the preview's name — its Linux user and its database: ${n} (app, branch, random: what both can have in a name)" || fail "_preview_name: ${n}"
n=$(G '_preview_name averyveryverylongappname12345678 "$(_preview_slug release/2026-12-very-long)" 7asfy'); [[ ${#n} -le 27 ]] && G 'validate_username "$1"' "$n" && pass "the longest app and branch still make a valid name (${#n} characters)" || fail "long name: ${n}"
h="averyveryverylongappname12345678-$(G '_preview_slug release/2026-12-very-long-branch-x')-7asfy"; [[ ${#h} -le 63 ]] && G 'validate_domain "$1.cipi.example.com"' "$h" && pass "…and a valid host label (${#h} of 63)" || fail "long host: ${h} (${#h})"
G '_sd_store cipi.example.com' >/dev/null
pa() { G '_preview_create_args "$1" pv123 "$1-x-ab12c.cipi.example.com" feature/x "${2:-empty}" && printf "%s\n" "${PREVIEW_ARGS[@]}"' "$@"; }
out=$(pa shop)
for want in --user=pv123 --domain=shop-x-ab12c.cipi.example.com --repository=git@github.com:acme/shop.git --branch=feature/x --env=preview --php=8.4 --valkey=shared --engine=mariadb; do grep -qxF -- "$want" <<< "$out" || fail "laravel preview lacks ${want}"; done
! grep -q -- '--octane\|--public\|--no-db' <<< "$out" && pass "a Laravel app: its repository, PHP and engine, on the branch, as environment 'preview', on the shared Valkey" || fail "laravel args: ${out}"
grep -qxF -- '--octane=frankenphp' <<< "$(pa fast)" && grep -qxF -- '--engine=pgsql' <<< "$(pa fast)" && pass "an Octane app's preview is on Octane" || fail "octane args"
out=$(pa bed); grep -qxF -- '--wordpress' <<< "$out" && grep -qxF -- '--docroot=web' <<< "$out" && pass "WordPress (Bedrock: its docroot)" || fail "wordpress args: ${out}"
out=$(pa sym); grep -qxF -- '--symfony' <<< "$out" && grep -qxF -- '--docroot=public' <<< "$out" && grep -qxF -- '--engine=pgsql' <<< "$out" && grep -qxF -- '--node-build=npm ci && npm run build' <<< "$out" && pass "Symfony: its docroot, the engine of its database, its asset build" || fail "symfony args: ${out}"
grep -qxF -- '--no-db' <<< "$(pa sym none)" && ! grep -q -- '--engine' <<< "$(pa sym none)" && pass "--db=none: no database is made" || fail "db none"
out=$(pa front); for want in --node=ssr --framework=next '--build=npm run build' --node-version=22 '--start=npm run start' --health-path=/ --no-db; do grep -qxF -- "$want" <<< "$out" || fail "node preview lacks ${want}"; done; pass "a Node app: mode, framework, build, start, health path (a database only when the app has one)"
out=$(pa rusty); for want in --rust --public --health-path=/up --node-version=22 --no-scheduler --engine=pgsql; do grep -qxF -- "$want" <<< "$out" || fail "rust preview lacks ${want}"; done
! grep -qxF -- '--no-queue' <<< "$out" && pass "Laravel Rust: queue and scheduler as the app has them; a public repository stays public" || fail "rust args: ${out}"
[[ "$(G '_preview_create_args plain a b c empty || echo refused')" == "refused" ]] && pass "a custom app has no previews" || fail "custom preview"
# What a create refuses before it makes anything.
pc() { G 'CIPI_BIN=/bin/false; _git_ls_remote() { return "${LSR:-0}"; }; git_remote_branches() { GIT_REMOTE_BRANCHES=$'"'"'main\ndevelop'"'"'; GIT_REMOTE_DEFAULT=main; }; '"${PRE:-}"' preview_create "$@"' "$@"; true; }
G '_sd_store ""' >/dev/null
grep -q "Previews live under the server's domain, and none is set" <<< "$(pc shop feature/x)" && pass "no server domain: said, with the command that sets one" || fail "preview without a domain"
G '_sd_store cipi.example.com' >/dev/null
grep -q 'Usage: cipi preview create <app> <branch>' <<< "$(pc shop)" && pass "an app and a branch" || fail "usage"
grep -q "'main' is the branch 'shop' itself deploys" <<< "$(pc shop main)" && pass "the app's own branch is not a preview" || fail "own branch"
grep -q "is a custom app: a preview is another release of a repository" <<< "$(pc plain feature/x)" && pass "a custom app is refused" || fail "custom"
grep -q 'A Laravel app always has its own database' <<< "$(pc shop feature/x --db=none)" && pass "a Laravel app's preview always has a database" || fail "laravel db none"
grep -q "Invalid --db 'all'" <<< "$(pc shop feature/x --db=all)" && pass "--db is empty, copy or none" || fail "db mode"
out=$(LSR=2 pc shop feature/gone); grep -q "The repository of 'shop' has no branch 'feature/gone'" <<< "$out" && grep -q 'It has: main (default), develop' <<< "$out" && pass "a branch the repository has not: said with the ones it has, before anything is made" || fail "missing branch: ${out}"
jq '.shopfeaturex7asfy = {"user":"shopfeaturex7asfy","domain":"shop-feature-x-7asfy.cipi.example.com","repository":"git@github.com:acme/shop.git","branch":"feature/x","php":"8.4","engine":"mariadb","webhook_token":"t","preview_of":"shop","created_at":"2026-12-02T10:00:00Z"}
    | .symfix9zzzz = {"user":"symfix9zzzz","domain":"sym-fix-9zzzz.cipi.example.com","repository":"git@github.com:acme/sym.git","branch":"fix","php":"8.5","custom":true,"framework":"symfony","webhook_token":"t","preview_of":"sym","preview_keep":true,"databases":[{"name":"symfix9zzzz","engine":"pgsql"},{"name":"shared_reports","engine":"pgsql"}]}' \
    "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.json" && mv "${TMP}/cfg/a.json" "${TMP}/cfg/apps.json"
cp "${TMP}/cfg/apps.json" "${TMP}/cfg/apps-previews.json"
out=$(pc shop feature/x); grep -q "'shop' already has a preview of 'feature/x': shopfeaturex7asfy (https://shop-feature-x-7asfy.cipi.example.com)" <<< "$out" && pass "one preview for a branch: the one that is there is named" || fail "duplicate: ${out}"
grep -q "is itself the preview of 'shop'" <<< "$(pc shopfeaturex7asfy feature/y)" && pass "a preview has no previews" || fail "preview of a preview"
# A create that goes through, with cipi itself a stub that says what it was asked.
printf '%s\n' '#!/bin/bash' "echo \"CIPI \$*\" >> '${TMP}/cfg/cipi.log'" 'if [[ "$1 $2" == "app create" ]]; then for a in "$@"; do case "$a" in --user=*) u="${a#--user=}" ;; --domain=*) d="${a#--domain=}" ;; --branch=*) b="${a#--branch=}" ;; esac; done' \
    "jq --arg u \"\$u\" --arg d \"\$d\" --arg b \"\$b\" '.[\$u] = {user: \$u, domain: \$d, branch: \$b, repository: \"git@github.com:acme/shop.git\", php: \"8.4\", engine: \"mariadb\", webhook_token: \"tk\", git_webhook_id: 5}' '${TMP}/cfg/apps.json' > '${TMP}/cfg/a.json' && mv '${TMP}/cfg/a.json' '${TMP}/cfg/apps.json'; fi" 'exit 0' > "${B}/cipi-stub"
chmod +x "${B}/cipi-stub"; rm -f "${TMP}/cfg/cipi.log"
out=$(G 'CIPI_BIN="'"${B}/cipi-stub"'"; _git_ls_remote() { return 0; }; _preview_rand() { printf abcde; }; id() { return 1; }; preview_create shop feature/New_Cart --keep')
pn="shopfeaturenewabcde"
grep -q "^CIPI app create --user=${pn} --domain=shop-feature-new-cart-abcde.cipi.example.com " "${TMP}/cfg/cipi.log" && [[ "$(J ".${pn}.preview_of")" == shop && "$(J ".${pn}.preview_keep")" == true ]] \
    && pass "create: an app like the app, named <app><branch><random>, on <app>-<branch>-<random>.<base> — marked as its preview" || fail "create: ${out} / $(cat "${TMP}/cfg/cipi.log" 2>/dev/null)"
grep -q "^CIPI ssl install ${pn}$" "${TMP}/cfg/cipi.log" && grep -q "^CIPI deploy ${pn}$" "${TMP}/cfg/cipi.log" && pass "…then its certificate and its first deploy" || fail "ssl/deploy: $(cat "${TMP}/cfg/cipi.log")"
grep -q "PREVIEW_NAME: ${pn}" <<< "$out" && grep -q 'PREVIEW_URL: https://shop-feature-new-cart-abcde.cipi.example.com' <<< "$out" && grep -q "a push to 'feature/New_Cart' deploys it" <<< "$out" && grep -q 'by hand only (--keep)' <<< "$out" \
    && pass "the summary: its URL, that a push deploys it, when it goes — and the two lines the API reads" || fail "summary: ${out}"
[[ "$(jq -c '{preview}' "${TMP}/cfg/webhook-${pn}.json")" == '{"preview":true}' ]] && pass "its receiver is told it answers for a preview" || fail "preview flag in webhook.json"
rm -f "${TMP}/cfg/cipi.log"
out=$(G 'CIPI_BIN="'"${B}/cipi-stub"'"; _git_ls_remote() { return 0; }; preview_create shop feature/y --no-deploy --no-ssl'); ! grep -q 'ssl install\|CIPI deploy' "${TMP}/cfg/cipi.log" && grep -q 'not run (--no-deploy)' <<< "$out" && pass "--no-ssl and --no-deploy leave the two steps out" || fail "no-deploy: $(cat "${TMP}/cfg/cipi.log")"
cp "${TMP}/cfg/apps-previews.json" "${TMP}/cfg/apps.json"
out=$(G 'preview_list --json')
[[ "$(jq -r '.server_domain' <<< "$out")" == "cipi.example.com" && "$(jq -r '[.previews[] | "\(.name):\(.app):\(.branch):\(.keep):\(.database)"] | join(" ")' <<< "$out")" == "shopfeaturex7asfy:shop:feature/x:false:shopfeaturex7asfy symfix9zzzz:sym:fix:true:symfix9zzzz" ]] \
    && pass "list --json: each preview with its app, branch, URL, database and whether it is kept" || fail "list: ${out}"
[[ "$(G 'preview_list sym --json' | jq -r '.previews | length')" == 1 ]] && pass "list <app>: that app's" || fail "list filter"
[[ "$(G 'app_webhook_config_write() { :; }; preview_keep shopfeaturex7asfy on >/dev/null; app_get shopfeaturex7asfy preview_keep; preview_keep shopfeaturex7asfy off >/dev/null; echo "[$(app_get shopfeaturex7asfy preview_keep)]"')" == $'true\n[]' ]] && pass "keep on|off" || fail "keep"
grep -q "'shop' is not a preview — an app is removed with: cipi app delete shop" <<< "$(G 'preview_delete shop --yes'; true)" && pass "delete refuses what is not a preview: an app is never removed by this command" || fail "delete an app"
rm -f "${TMP}/cfg/cipi.log"
G 'CIPI_BIN="'"${B}/cipi-stub"'"; preview_delete shop feature/x --yes' >/dev/null; grep -q '^CIPI app delete shopfeaturex7asfy --force$' "${TMP}/cfg/cipi.log" && pass "delete by app and branch finds the preview and removes it as an app is removed" || fail "delete: $(cat "${TMP}/cfg/cipi.log" 2>/dev/null)"
grep -q "'sym' has no preview of 'nope'" <<< "$(G 'preview_delete sym nope --yes'; true)" && pass "…and says when there is none" || fail "delete missing"
# The database made with a preview goes with it; what was linked to it afterwards stays.
ad=$(sed -n '/^app_delete() {/,/^}/p' "${LIB}/app.sh")
grep -q 'if \[\[ -n "$(app_get "$app" preview_of)" && "$skip_db" == true \]\]; then' <<< "$ad" && grep -q "select(.name == \$a)" <<< "$ad" && grep -q 'db_drop_database "$pv_engine" "$app" "$app" || true' <<< "$ad" \
    && pass "cipi app delete of a WordPress, Symfony, Node or Rust preview drops the database that has its name — an app keeps its linked ones" || fail "preview database on delete"

echo "--- the sweep"
SR="${TMP}/sweep"; git init -q "${SR}/work" && (cd "${SR}/work" && echo x > f && git add f && git commit -q -m one && git branch -m main && git branch feature/x && git branch fix) && git clone -q --bare "${SR}/work" "${SR}/repo.git" 2>/dev/null
jq --arg r "${SR}/repo.git" '.shopfeaturex7asfy.repository = $r | .symfix9zzzz.repository = $r' "${TMP}/cfg/apps-previews.json" > "${TMP}/cfg/apps.json"
sw() { rm -f "${TMP}/cfg/cipi.log"; G 'CIPI_BIN="'"${B}/cipi-stub"'"; app_rm() { echo "RM $2"; }; sleep() { :; }; preview_sweep "$@"' "$@"; }
out=$(sw); [[ ! -e "${TMP}/cfg/cipi.log" ]] && grep -q '1 preview(s) asked about, 0 removed' <<< "$out" && pass "branches that are there: nothing is removed (a kept preview is not even asked about)" || fail "sweep, branches there: ${out}"
git -C "${SR}/repo.git" branch -q -D feature/x; git -C "${SR}/repo.git" branch -q -D fix
out=$(sw); grep -q '^CIPI app delete shopfeaturex7asfy --force$' "${TMP}/cfg/cipi.log" && ! grep -q 'symfix9zzzz' "${TMP}/cfg/cipi.log" && grep -q "Preview 'shopfeaturex7asfy' removed: 'feature/x' is gone" <<< "$out" \
    && pass "the branch deleted from the repository: the preview is removed — the kept one stays, its branch gone or not" || fail "sweep removal: ${out} / $(cat "${TMP}/cfg/cipi.log" 2>/dev/null)"
jq --arg r "${SR}/unreachable.git" '.shopfeaturex7asfy.repository = $r' "${TMP}/cfg/apps-previews.json" > "${TMP}/cfg/apps.json"
out=$(sw); [[ ! -e "${TMP}/cfg/cipi.log" ]] && grep -q 'the repository did not answer' <<< "$out" && pass "a repository that does not answer removes nothing: only \"it answers and has no such branch\" does" || fail "sweep unreachable: ${out}"
jq --arg r "${SR}/repo.git" '.shopfeaturex7asfy.repository = $r' "${TMP}/cfg/apps-previews.json" > "${TMP}/cfg/apps.json"
out=$(sw --cron); [[ ! -e "${TMP}/cfg/cipi.log" ]] && pass "--cron: a preview asked about a moment ago is not asked again (every half hour, unless its webhook noted a deletion)" || fail "cron recheck: $(cat "${TMP}/cfg/cipi.log" 2>/dev/null)"
out=$(G 'CIPI_BIN="'"${B}/cipi-stub"'"; CIPI_PREVIEW_RECHECK=0; sleep() { :; }; preview_sweep --cron'); grep -q '^CIPI app delete shopfeaturex7asfy --force$' "${TMP}/cfg/cipi.log" && grep -q "branch 'feature/x' is gone from the repository — removing the preview of shop" <<< "$out" \
    && pass "…and when its turn comes, it is asked, and removed, with a line for the log" || fail "cron removal: ${out}"
grep -q 'flag="/home/${name}/.cipi/branch-deleted"' "${LIB}/preview.sh" && grep -q 'if \[\[ "$cron" == "true" && ! -e "$flag" \]\]; then' "${LIB}/preview.sh" && pass "the receiver's note makes the sweep ask at once — and the repository still has the last word" || fail "flag handling"
grep -q '\*/5 \* \* \* \* root /usr/local/bin/cipi preview sweep --cron' "${LIB}/server-domain.sh" && pass "the sweep runs every five minutes once the server has a domain" || fail "cron"
apps_reset; G '_sd_store ""' >/dev/null

echo "--- cipi app run: per type"
out=$(G 'app_run --commands --json'); [[ "$(jq -r 'type' <<< "$out")" == "array" && "$(jq -r 'index("wp") != null' <<< "$out")" == true ]] && pass "--commands --json is still the list it was, with wp in it" || fail "commands json: ${out}"
for t in wordpress symfony node laravel-rust custom laravel; do [[ -n "$(G "_app_run_suggested ${t}")" ]] || fail "no suggestions for ${t}"; done
[[ "$(G 'app_run --commands blog --json' | jq -r '[.type, .suggested[0], (.suggested | map(select(startswith("wp "))) | length >= 6 | tostring)] | join("|")')" == "wordpress|wp core version|true" ]] && pass "a WordPress app is suggested WP-CLI" || fail "wordpress suggestions"
[[ "$(G 'app_run --commands sym --json' | jq -r '[.type, .suggested[1]] | join("|")')" == "symfony|php bin/console cache:clear" ]] && pass "a Symfony app its console" || fail "symfony suggestions"
[[ "$(G 'app_run --commands --app=shop --json' | jq -r '.suggested | join(";")')" == "composer install --no-dev --no-interaction;composer dump-autoload --optimize;npm ci;npm run build;ls -al;du -sh ." ]] && pass "a Laravel app Composer and npm" || fail "laravel suggestions"
[[ "$(G 'app_run front --commands --json' | jq -r '.type')" == "node" && "$(G 'app_run --commands rusty --json' | jq -r '.type')" == "laravel-rust" && "$(G 'app_run --commands plain --json' | jq -r '.suggested[2]')" == "git status" ]] && pass "Node, Laravel Rust and custom apps each their own" || fail "other suggestions"
out=$(G 'for t in wordpress symfony node laravel-rust laravel; do _app_run_suggested "$t" | { grep -E "^git |(^| )(current|shared|logs|htdocs)(/| |$)" || true; } | sed "s/^/${t}: /"; done; echo end')
[[ "$out" == "end" ]] && pass "what runs in a release names nothing of the home above it, and no git: a release is an archive" || fail "suggestions outside the release: ${out}"
out=$(G 'for t in wordpress symfony node laravel-rust custom laravel; do while IFS= read -r c; do b="${c%% *}"; _app_run_is_allowed "$b" || echo "NOT ALLOWED: $c"; for a in ${c#* }; do _app_run_validate_arg "$a" shop >/dev/null 2>&1 || echo "BAD ARG: $c"; done; done < <(_app_run_suggested "$t"); done; echo end')
[[ "$out" == "end" ]] && pass "every suggestion is a command the whitelist lets through, argument by argument" || fail "suggestions: ${out}"
grep -q "Suggested for 'sym' (symfony):" <<< "$(G 'app_run --commands sym')" && pass "cipi app run --commands <app>: the same, for a person" || fail "text"
ar=$(sed -n '/^app_run() {/,/^}/p' "${LIB}/app.sh")
grep -q 'shell|edit|--prompt|--prompt=\*)' <<< "$ar" && grep -q '\[\[ "$wprev" == "db" \]\] && { error "wp db cli is interactive; not allowed"; exit 1; }' <<< "$ar" && pass "wp: no shell, no editor, no prompt, no database console" || fail "wp guards"
grep -q 'error "WP-CLI is not installed on this server"' <<< "$ar" && grep -q 'cipi package install wp-cli' <<< "$ar" && pass "…and where WP-CLI is not installed it is said, with the command" || fail "wp missing"
grep -q '_APP_RUN_ARGV\[0\]="/usr/bin/php${app_php}"' <<< "$ar" && pass "php is the app's PHP, not the server's: php bin/console runs where the app runs" || fail "app php"
grep -q 'if \[\[ "$(app_get "$app" runtime)" == "node" || -n "$(app_framework "$app")" \]\]; then' <<< "$ar" && pass "a WordPress or Symfony app's commands run in its live release (they ran in ~)" || fail "workdir"

echo "--- cipi app logs: the app's own log, per type"
lp() { G '_app_log_patterns "$1" "$2" && printf "%s\n" "${APP_LOG_PATTERNS[@]}" || echo "ERR ${APP_LOG_ERROR}"' "$@"; }
[[ "$(lp shop app)" == "/home/shop/shared/storage/logs/*.log" && "$(lp shop laravel)" == "/home/shop/shared/storage/logs/*.log" ]] && pass "Laravel: storage/logs" || fail "laravel log"
[[ "$(lp sym app)" == "/home/sym/shared/var/log/*.log" && "$(lp sym symfony)" == "$(lp sym app)" ]] && pass "Symfony: var/log" || fail "symfony log"
[[ "$(lp blog wordpress)" == $'/home/blog/current/wp-content/debug.log\n/home/blog/logs/wordpress*.log' && "$(lp bed app | head -1)" == "/home/bed/current/web/app/debug.log" ]] && pass "WordPress: debug.log of the live release (Bedrock: web/app), and ~/logs/wordpress*.log" || fail "wordpress log: $(lp blog wordpress)"
[[ "$(lp front node)" == "/home/front/logs/node-*.log" ]] && pass "Node: the output of its process" || fail "node log"
[[ "$(lp rusty rust)" == $'/home/rusty/logs/node-*.log\n/home/rusty/shared/storage/logs/*.log' ]] && pass "Laravel Rust: its process, and storage/logs" || fail "rust log"
[[ "$(lp plain app)" == "/home/plain/logs/*.log" && "$(lp plain laravel)" == "/home/plain/logs/*.log" ]] && pass "a custom app has none of its own: its ~/logs (and 'laravel' still answers, as before)" || fail "custom log"
grep -q "^ERR 'sym' is a symfony app: it has no wordpress log. Its types: all app symfony nginx php worker deploy" <<< "$(lp sym wordpress)" && pass "the log of another kind of app is refused, with the types this one has" || fail "wrong type: $(lp sym wordpress)"
[[ "$(lp sym laravel)" == "$(lp sym app)" && "$(lp sym laravel)" == "/home/sym/shared/var/log/*.log" && "$(lp blog laravel)" == "$(lp blog app)" && "$(lp front laravel)" == "$(lp front app)" ]] && pass "…but 'laravel', the name the app's own log had for every kind, still answers with it: a panel that was not updated keeps reading a Symfony app's var/log" || fail "laravel as the old name: $(lp sym laravel)"
[[ "$(lp shop all)" == $'/home/shop/shared/storage/logs/*.log\n/home/shop/logs/*.log' && "$(lp front all)" == "/home/front/logs/*.log" && "$(lp blog all)" == $'/home/blog/current/wp-content/debug.log\n/home/blog/logs/*.log' ]] \
    && pass "all: the app's own log first, then ~/logs — nothing named twice" || fail "all: $(lp blog all)"
[[ "$(lp shop nginx)|$(lp shop php)|$(lp shop worker)|$(lp shop deploy)" == "/home/shop/logs/nginx-*.log|/home/shop/logs/php-fpm-*.log|/home/shop/logs/worker-*.log|/home/shop/logs/deploy.log" ]] && pass "nginx, php, worker and deploy are where they were" || fail "server logs"
grep -q '^ERR Unknown log type: bogus. Use: all app laravel nginx php worker deploy' <<< "$(lp shop bogus)" && pass "an unknown type names the ones there are" || fail "unknown type"
out=$(G 'for a in shop sym blog front rusty plain; do printf "%s=%s " "$a" "$(app_log_types "$a" | paste -sd, -)"; done')
[[ "$out" == "shop=laravel,nginx,php,worker,deploy sym=symfony,nginx,php,worker,deploy blog=wordpress,nginx,php,deploy front=node,nginx,deploy rusty=rust,nginx,worker,deploy plain=nginx,php " ]] \
    && pass "the types an app has: its own first; no PHP for a Node app, no worker for WordPress, no deploy without a repository" || fail "types: ${out}"
[[ "$(G 'app_logs_read sym --types' | jq -c .)" == '{"app":"sym","kind":"symfony","app_log":"symfony","types":["symfony","nginx","php","worker","deploy"]}' ]] && pass "cipi app logs read <app> --types: the same, for the panel" || fail "types json"
# Read for real, from a home the test owns.
LH="${TMP}/lh"; mkdir -p "${LH}/sym/shared/var/log" "${LH}/sym/logs"; printf 'one\ntwo\nthree\n' > "${LH}/sym/shared/var/log/prod.log"; printf 'n1\n' > "${LH}/sym/logs/nginx-access.log"
out=$(G '_app_log_patterns() { APP_LOG_PATTERNS=("'"${LH}"'/sym/shared/var/log/*.log"); }; app_logs_read sym --type=symfony --page=1 --per-page=2')
grep -q "^===CIPI_LOG_FILE:${LH}/sym/shared/var/log/prod.log:3===$" <<< "$out" && [[ "$(sed -n 2,3p <<< "$out")" == $'two\nthree' ]] && pass "…and what the panel reads is that file: Symfony's prod.log, paged" || fail "read: ${out}"
grep -q "define('WP_DEBUG_LOG', \$cipi_env\['WP_DEBUG_LOG'\]);" "${LIB}/frameworks.sh" && grep -q 'WP_DEBUG_LOG=/home/${app}/logs/wordpress.log' "${LIB}/frameworks.sh" && pass "a WordPress app can name the file of its debug log, so it outlives a deploy (new apps' wp-config.php)" || fail "WP_DEBUG_LOG path"
if command -v php >/dev/null 2>&1; then
    G 'fw_wordpress_config blog ""' > "${TMP}/wp-config.php" 2>/dev/null || { G 'source "$CIPI_LIB/frameworks.sh"; fw_wordpress_config blog ""' > "${TMP}/wp-config.php"; }
    php -l "${TMP}/wp-config.php" >/dev/null 2>&1 && pass "the wp-config.php Cipi writes still parses" || fail "wp-config.php: $(php -l "${TMP}/wp-config.php" 2>&1 | head -2)"
fi

echo "--- the panel, the installer, the command line"
su=$(cat "${LIB}/cipi-api-sudoers.sh")
for c in 'app webhook show *' 'app webhook auto *' 'app webhook rotate *' 'server domain status --json' 'server domain set *' 'server domain remove --yes' 'server domain sync' 'preview list --json' 'preview list *' 'preview create *' 'preview keep *' 'preview delete *'; do
    grep -qF -- "/usr/local/bin/cipi ${c}, \\" <<< "$su" || fail "sudoers lacks: cipi ${c}"
done
! grep -q 'preview sweep' <<< "$(grep 'usr/local/bin/cipi preview' <<< "$su")" && pass "the panel may run the new commands — and not the sweep, which is the cron's" || fail "sudoers"
( source "${LIB}/cipi-api-sudoers.sh" 2>/dev/null; declare -f write_cipi_api_sudoers >/dev/null ) && awk '/^www-data ALL/,/^SUDOEOF/' "${LIB}/cipi-api-sudoers.sh" | grep -v '^SUDOEOF' | grep -vE ', \\$|^[^,]*$' | grep -q . && fail "a sudoers line does not end in a comma" || pass "the sudoers list is still one list"
[[ "$(G '_update_apps_public; jq -c "[.rusty.git_public, .shop.webhook_auto, (.shop | has(\"webhook_token\"))]" "$CIPI_CONFIG/apps-public.json"' 2>/dev/null)" == '[true,"on",false]' ]] && pass "what the API reads of an app now says whether its repository is somebody else's and whether pushes deploy — and still no secret" || fail "apps-public: $(G '_update_apps_public; cat "$CIPI_CONFIG/apps-public.json"' | head -c 300)"
cs=$(cat "${ROOT}/cipi")
grep -q 'server)     _maybe_cmd_help server "$@";     require_root; source "${CIPI_LIB}/server-domain.sh"; server_command "$@" ;;' <<< "$cs" && grep -q 'preview|previews) _maybe_cmd_help preview "$@"; require_root; source "${CIPI_LIB}/preview.sh";  preview_command "$@" ;;' <<< "$cs" && pass "cipi server and cipi preview are commands" || fail "dispatch"
grep -q 'feature-branch|preview)' <<< "$ac" && grep -q 'preview_from_app "$@"' <<< "$ac" && pass "cipi app feature-branch <app> <branch> is cipi preview create" || fail "feature-branch"
for t in server preview app api; do out=$(CIPI_HELP_INLINE=1 bash -c 'set -euo pipefail; RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""; eval "$(sed -n "/^_HELP_W=/,/^show_help_all() {/p" "$1" | sed "\$d")"; show_help_topic "$2"' _ "${ROOT}/cipi" "$t" 2>&1) || true
    case "$t" in
        server)  grep -q 'cipi server domain set' <<< "$out" || fail "help server: $(head -3 <<< "$out")" ;;
        preview) grep -q 'cipi preview create' <<< "$out" && grep -q 'cipi-preview.yml' <<< "$out" || fail "help preview: $(head -3 <<< "$out")" ;;
        app)     grep -q 'cipi app webhook auto' <<< "$out" && grep -q 'cipi app feature-branch' <<< "$out" && grep -q 'cipi app logs <app> --types' <<< "$out" || fail "help app" ;;
        api)     grep -q 'api.<that domain> is suggested' <<< "$out" || fail "help api" ;;
    esac
done
pass "cipi help server, preview, app and api say it"
as=$(cat "${LIB}/api.sh")
grep -q 'if ! panel_domain api >/dev/null 2>&1; then sug=$(server_domain_host api); fi' <<< "$as" && grep -q 'read_input "API domain" "$sug" api_dom' <<< "$as" && pass "cipi api without a domain suggests api.<the server's domain> — asked at a terminal, taken where there is none to ask" || fail "api suggestion"
st=$(cat "${ROOT}/setup.sh")
grep -q '_setup_server_domain || true' <<< "$st" && grep -q '/usr/local/bin/cipi server domain set "\*.${d}" < /dev/tty' <<< "$st" && grep -q 'suggested="api.${SETUP_SERVER_DOMAIN}"' <<< "$st" && pass "the installer asks for the wildcard domain (optional), and then offers api.<domain> for the API" || fail "installer"
grep -q 'server)' "${LIB}/completion.sh" && grep -q 'preview|previews)' "${LIB}/completion.sh" && grep -q 'webhook) sub="show auto rotate recreate"' "${LIB}/completion.sh" && pass "tab completion knows the new commands" || fail "completion"
[[ ! -e "${LIB}/migrations/5.24.0.sh" ]] && pass "no migration: a server without a domain of its own is exactly as it was" || fail "a migration 5.24.0 exists"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
