#!/bin/bash
# The Git webhook of a custom PHP app, and the server's domain Cipi recommends for it.
#  - a custom app (cipi app create --custom) was given /cipi/webhook on its own
#    domain, cipi/agent's route: nothing answers there. It has a webhook on the
#    server's domain, and no address at all without one;
#  - made while the server has a domain, it gets the endpoint, the secret, the
#    pool that can run the receiver, the deploy trigger and the provider's webhook;
#  - from before, it gets them with cipi app webhook auto <app> on, and its
#    crontab keeps what is in it;
#  - the server's domain goes: the provider's webhook goes with it, and is back
#    with the next one;
#  - the recommendation, said in one place, wherever a webhook is.
# cipi app create runs for real on a copy of lib/ whose /home, /etc and /var are a
# temporary folder; the commands that touch the system are stubs. No root, no
# network. Run from repo root: bash tests/verify-webhook-custom.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== The webhook of a custom PHP app ==="
for c in jq git; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; F="${TMP}/root"; LIB="${TMP}/lib"
mkdir -p "$B" "${TMP}/cfg" "${TMP}/log" "$F"/home "$F"/etc/{sudoers.d,supervisor/conf.d,nginx/{sites-available,sites-enabled},php/8.4/fpm/pool.d,php/8.5/fpm/pool.d,cron.d} "$F"/var/{log,lib}/cipi "$F"/usr/local/share/cipi
cp -R "${ROOT}/lib" "$LIB"
# The system's folders are the temporary one, in the code that runs. The text of
# a crontab line is compared with that folder taken off again.
grep -rlE '/(home|etc|var)/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/(home|etc|var)/#\1${F}/\2/#g"

# A forge of functions, in the copy too: cipi app create reads git.sh again, and
# what is asked of the forge is written down. No curl either: nothing here calls out.
cat >> "${LIB}/git.sh" <<'EOF'
FORGE_LOG="$CIPI_CONFIG/forge.log"
_git_provider_ready() { [[ "${NO_TOKEN:-}" != 1 && "$1" == github ]]; }
_git_add_deploy_key() { echo "KEY $1 $2 $3" >> "$FORGE_LOG"; echo 41; }
_git_remove_deploy_key() { :; }
_git_remove_deploy_keys_by_title() { :; }
_git_find_webhook_ids() { [[ -n "${HOOKS:-}" ]] && echo "$HOOKS"; return 0; }
_git_remove_webhook() { echo "DEL $1 $2 $3" >> "$FORGE_LOG"; }
_git_add_webhook() { [[ "${FAIL_ADD:-}" == 1 ]] && { echo "[ERROR] GitHub webhook failed (HTTP 404)"; return 1; }; echo "ADD $1 $2 $3 $4" >> "$FORGE_LOG"; echo 9001; }
_git_ls_remote() { return 0; }
git_public_readable() { return 1; }
EOF
echo '_sd_has_cert() { return 0; }' >> "${LIB}/server-domain.sh"

stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
stub sudo 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done; exec "$@"'
# One file per user; an empty one is no crontab.
stub crontab 'u=root; [[ "$1" == -u ]] && { u=$2; shift 2; }; f="${CRON_DIR:?}/$u"
case "${1:-}" in -l) [[ -s "$f" ]] && cat "$f" || { echo "no crontab for $u" >&2; exit 1; } ;; -r) : > "$f" ;; -) t=$(cat); printf "%s\n" "$t" > "$f" ;; esac'
stub useradd 'mkdir -p "$FAKE_ROOT/home/${!#}"'
stub id 'exit 1'
stub curl 'echo "curl $*" >> "$CIPI_CONFIG/network.log"; exit 7'
for c in usermod chown chpasswd chgrp supervisorctl systemctl nginx setfacl certbot; do stub "$c" 'exit 0'; done
stub hostname 'echo server.test'
stub ssh-keygen 'while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done; echo private > "$f"; echo "ssh-ed25519 AAAAC3Nzatest app@cipi" > "$f.pub"'
export FAKE_ROOT="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_AVAILABLE="${F}/etc/nginx/sites-available" CIPI_NGINX_ENABLED="${F}/etc/nginx/sites-enabled"
export CIPI_PHP_ETC="${F}/etc/php" CIPI_WEBHOOK_RECEIVER="${F}/usr/local/share/cipi/webhook.php"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# Each part starts with crontabs, endpoints and a forge of its own: new folders, nothing removed.
RUN=0
forge_new() { : > "${TMP}/cfg/forge.log"; }
apps_reset() {
    RUN=$((RUN + 1))
    export CRON_DIR="${TMP}/run${RUN}/cron" CIPI_WEBHOOKS_DIR="${TMP}/run${RUN}/webhooks"
    mkdir -p "$CRON_DIR" "$CIPI_WEBHOOKS_DIR"; forge_new
    cat > "${TMP}/cfg/apps.json" <<'EOF'
{
 "shop":  {"user":"shop","domain":"shop.example.com","repository":"git@github.com:acme/shop.git","branch":"main","php":"8.4","engine":"mariadb","webhook_token":"tok-shop","git_provider":"github","git_webhook_id":77},
 "front": {"user":"front","domain":"front.example.com","repository":"git@github.com:acme/front.git","branch":"main","php":"8.5","custom":true,"runtime":"node","node_mode":"ssr","webhook_token":"tok-front"},
 "old":   {"user":"old","domain":"old.example.com","repository":"git@github.com:acme/old.git","branch":"main","php":"8.4","custom":true,"docroot":"www","git_provider":"github","git_deploy_key_id":5},
 "sftp":  {"user":"sftp","domain":"sftp.example.com","repository":"","branch":"","php":"8.4","custom":true,"docroot":""},
 "pub":   {"user":"pub","domain":"pub.example.com","repository":"https://github.com/other/pub.git","branch":"main","php":"8.4","custom":true,"docroot":"","git_public":true}
}
EOF
    echo '{"github_token":"ghp_x"}' > "${TMP}/cfg/server.json"
    printf '[old]\nuser = old\nphp_admin_value[open_basedir] = /home/old/:/tmp/\n' > "${F}/etc/php/8.4/fpm/pool.d/old.conf"
    mkdir -p "${F}"/home/{shop,front,old,sftp,pub}
}
RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
source "$CIPI_LIB/app.sh"
source "$CIPI_LIB/git.sh"
source "$CIPI_LIB/server-domain.sh"
ensure_apps_json_api_access() { :; }
log_action() { :; }
cipi_notify() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
reload_nginx() { echo "RELOAD nginx"; }
reload_php_fpm() { echo "RELOAD php$1"; }
reload_supervisor() { :; }
install() { local d=0 a last=""; for a in "$@"; do [[ "$a" == -d ]] && d=1; last="$a"; done; if (( d )); then mkdir -p "$last"; else mkdir -p "$(dirname "$last")"; cp "${@: -2:1}" "$last"; fi; }
fpm_pool_hardening() { echo "; hardening"; }
server_ip() { echo 203.0.113.7; }
php_is_installed() { return 0; }
EOF
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
forge() { cat "${TMP}/cfg/forge.log"; }
domain_on() { jq '.server_domain = "hooks.example"' "${TMP}/cfg/server.json" > "${TMP}/cfg/s" && mv "${TMP}/cfg/s" "${TMP}/cfg/server.json"; }
apps_reset

echo "--- no address where nothing answers"
q() { G 'for a in '"$1"'; do printf "%s:%s:%s\n" "$a" "$(app_webhook_mode "$a")" "$(app_webhook_url "$a")"; done'; }
out=$(q "old sftp shop front")
[[ "$out" == $'old:none:\nsftp:none:\nshop:agent:https://shop.example.com/cipi/webhook\nfront:app:https://front.example.com/cipi/webhook' ]] \
    && pass "no server domain: a custom app has no webhook URL (it was /cipi/webhook, cipi/agent's); a Laravel and a Node app keep theirs" || fail "url without a domain: ${out}"
G 'app_set old webhook_token tok-old' >/dev/null
[[ "$(q old)" == "old:none:" ]] && pass "the same for one that had a webhook when the server had a domain" || fail "url with a secret left: $(q old)"
domain_on
[[ "$(q "old front")" == $'old:server:https://webhooks.hooks.example/old\nfront:server:https://webhooks.hooks.example/front' ]] && pass "with a server domain it has one there, as any app" || fail "url with a domain: $(q "old front")"

echo "--- why there is none, and what to do"
apps_reset
out=$(G 'app_webhook_show old')
grep -q "Not available: a custom PHP app has its webhook on the server's domain, and this server has none (cipi server domain set \*.example.com)" <<< "$out" && grep -q 'Recommended' <<< "$out" && ! grep -q 'cipi/webhook' <<< "$out" \
    && pass "cipi app webhook show: no address, why, and the recommendation" || fail "show old: ${out}"
out=$(G 'app_webhook_show sftp'); grep -q 'the app has no Git repository' <<< "$out" && ! grep -q Recommended <<< "$out" && pass "an app over SFTP: nothing to recommend" || fail "show sftp: ${out}"
out=$(G 'app_webhook_show pub'); grep -q 'public and not yours' <<< "$out" && ! grep -q Recommended <<< "$out" && pass "nor for somebody else's public repository" || fail "show pub: ${out}"
out=$(G 'app_webhook_auto_set old on'); [[ "$(J '.old.webhook_token // "none"')" == none ]] && grep -q "'old' has no webhook: a custom PHP app has its webhook on the server's domain" <<< "$out" && pass "auto on without a server domain is refused, with the command that is missing" || fail "auto on, no domain: ${out}"
[[ "$(G '_webhook_show_json old | jq -r "[.available, .mode, .url, .can_enable] | map(tostring) | join(\"|\")"')" == "false|none|null|false" ]] && pass "--json: not available, no URL, nothing to turn on" || fail "json old"
domain_on
[[ "$(G '_webhook_show_json old | jq -r "[.available, .mode, .url, .can_enable, .reason] | map(tostring) | join(\"|\")"')" == "false|none|null|true|it is not turned on for this app (cipi app webhook auto old on)" ]] && pass "--json, with a server domain: it can be turned on" || fail "json old, domain: $(G '_webhook_show_json old')"
[[ "$(G 'for a in shop sftp pub; do _webhook_show_json "$a" | jq -r .can_enable; done' | paste -sd, -)" == "false,false,false" ]] && pass "…and only there" || fail "can_enable elsewhere"

echo "--- a custom app from before: turned on by hand"
printf '# mine\n0 3 * * * /usr/bin/php8.4 /home/old/htdocs/cron.php\n' > "${CRON_DIR}/old"
out=$(G '_sd_receiver_install() { return 0; }; webhook_endpoints_sync; echo "n=${SD_ENDPOINTS}"')
[[ ! -e "${CIPI_WEBHOOKS_DIR}/old.conf" && "$(J '.old.webhook_token // "none"')" == none && "$(wc -l < "${CRON_DIR}/old")" -eq 2 ]] && pass "a server domain alone does not turn it on: no endpoint, no secret, its crontab as it was" || fail "turned on by itself: ${out}"
[[ "$(G '_webhook_generic_without')" == "old" ]] && pass "cipi server domain set names it: old, and not the app over SFTP or the public one" || fail "named: $(G '_webhook_generic_without')"
out=$(G '_sd_receiver_install() { return 0; }; app_webhook_auto_set old on')
tok=$(J '.old.webhook_token')
[[ "$tok" =~ ^[0-9a-f]{64}$ && "$(J '.old.webhook_url')" == "https://webhooks.hooks.example/old" && "$(J '.old.git_webhook_id')" == 9001 ]] && [[ "$(forge)" == "ADD github acme/old https://webhooks.hooks.example/old ${tok}" ]] \
    && pass "auto on: a secret, and the webhook on the provider" || fail "auto on: ${out} / $(forge)"
grep -q 'location = /old {' "${CIPI_WEBHOOKS_DIR}/old.conf" && grep -q "open_basedir\] = .*:${F}/usr/local/share/cipi/$" "${F}/etc/php/8.4/fpm/pool.d/old.conf" && grep -q 'RELOAD nginx' <<< "$out" && grep -q 'RELOAD php8.4' <<< "$out" \
    && pass "the endpoint, a pool that can read the receiver, both loaded" || fail "endpoint: ${out}"
[[ "$(jq -c '{branch,auto}' "${F}/home/old/.cipi/webhook.json")" == '{"branch":"main","auto":true}' && "$(jq -r .token "${F}/home/old/.cipi/webhook.json")" == "$tok" ]] && pass "~/.cipi/webhook.json: what the receiver checks a push against" || fail "webhook.json"
cron=$(sed "s#${F}##g" "${CRON_DIR}/old")
grep -q '^0 3 \* \* \* /usr/bin/php8.4 /home/old/htdocs/cron.php$' <<< "$cron" && grep -q '^\* \* \* \* \* test -f /home/old/.deploy-trigger && .* /usr/local/bin/cipi-app-deploy old 8.4 webhook ' <<< "$cron" \
    && pass "the deploy trigger is added to its crontab, which keeps what was in it" || fail "crontab: ${cron}"
G '_sd_receiver_install() { return 0; }; webhook_endpoint_sync_app old; app_webhook_auto_set old on' >/dev/null
[[ "$(grep -c cipi-app-deploy "${CRON_DIR}/old")" == 1 && "$(J '.old.webhook_token')" == "$tok" && "$(forge | wc -l)" -eq 1 ]] && pass "again: one trigger, the same secret, the provider is not called" || fail "second run"
G 'app_webhook_auto_set old off' >/dev/null; [[ "$(jq -r .auto "${F}/home/old/.cipi/webhook.json")" == false ]] && pass "auto off holds it, as any app" || fail "auto off"
G 'app_webhook_auto_set old on' >/dev/null
out=$(G 'app_show old'); grep -q 'Webhook  https://webhooks.hooks.example/old' <<< "$out" && pass "cipi app show names it" || fail "app show: ${out}"
G '_create_fpm_pool old 8.4' >/dev/null
grep -q "open_basedir\] = .*:/usr/local/share/cipi/$" "${F}/etc/php/8.4/fpm/pool.d/old.conf" && pass "its pool written again (cipi ini set, app limits, app edit --php) still reads the receiver" || fail "pool rewritten: $(grep open_basedir "${F}/etc/php/8.4/fpm/pool.d/old.conf")"

echo "--- the server's domain goes, and comes back"
forge_new
out=$(G '_sd_store ""; webhook_reconcile old')
[[ "$(forge)" == "DEL github acme/old 9001" && "$(J '.old.git_webhook_id // "none"')" == none && "$(J '.old.webhook_url // "none"')" == none && "$(J '.old.webhook_token')" == "$tok" ]] && grep -q 'a push no longer deploys it: cipi deploy old' <<< "$out" \
    && pass "removed: its webhook is taken off the provider and it is said; the secret stays" || fail "domain removed: ${out} / $(forge)"
mkdir -p "${F}/home/old/.ssh"; echo "ssh-ed25519 AAAAold old@cipi" > "${F}/home/old/.ssh/id_ed25519.pub"
forge_new; out=$(G 'git_refresh_app old')
[[ "$(forge)" == "KEY github acme/old cipi:old" ]] && grep -q 'webhook skipped' <<< "$out" && pass "cipi git refresh without a server domain: the key alone, no webhook with no address" || fail "refresh: ${out} / $(forge)"
out=$(G 'git_recreate_webhook old || echo "rc=1"'); grep -q "has no webhook: a custom PHP app has its webhook on the server's domain" <<< "$out" && grep -q 'rc=1' <<< "$out" && pass "cipi app webhook recreate: refused, and why" || fail "recreate: ${out}"
domain_on; forge_new
G 'HOOKS=55; webhook_reconcile old' >/dev/null
[[ "$(forge)" == $'DEL github acme/old 55\nADD github acme/old https://webhooks.hooks.example/old '"$tok" && "$(J '.old.git_webhook_id')" == 9001 ]] && pass "set again: registered again; one left there with the same address does not start a deploy twice" || fail "domain back: $(forge)"
G 'app_unset old webhook_url; app_unset old git_webhook_id' >/dev/null
out=$(G 'FAIL_ADD=1; rc=0; webhook_reconcile old || rc=$?; echo "rc=${rc}"'); grep -q 'rc=1' <<< "$out" && grep -q 'could not add the webhook to GitHub' <<< "$out" && grep -q 'cipi git refresh old' <<< "$out" && pass "a provider that refuses: said, with the command" || fail "refused: ${out}"
forge_new; out=$(G 'NO_TOKEN=1; webhook_reconcile old')
[[ -z "$(forge)" ]] && grep -q 'old: its webhook is https://webhooks.hooks.example/old — add it to the repository, with its secret (cipi app webhook show old)' <<< "$out" && pass "without a provider token: the address to add by hand" || fail "by hand: ${out}"

echo "--- cipi app create --custom"
apps_reset
create() {   # <app> [code to run first] [the --repository flag]
    G '_create_nginx_vhost() { :; }; _create_deployer_config_from_template() { :; }; ensure_app_logs_permissions() { :; }; app_ssh_apply_default() { :; }; git_seed_app_known_hosts() { touch "$1"; }; '"${2:-}"' app_create --custom --user='"$1"' --domain='"$1"'.test --php=8.4 --branch=main --no-db '"${3:---repository=git@github.com:acme/$1.git}"
}
out=$(create newone)
grep -q 'APP CREATED: newone' <<< "$out" && pass "without a server domain: the app is made" || fail "create: ${out}"
grep -q 'Webhook     none — a push does not deploy a custom PHP app until the server has a domain' <<< "$out" && ! grep -q 'cipi/webhook' <<< "$out" && ! grep -q 'Secret' <<< "$out" && pass "…its summary has no webhook URL, and says so" || fail "summary: ${out}"
[[ "$(grep -c 'Recommended' <<< "$out")" == 1 ]] && grep -q 'cipi server domain set \*.example.com' <<< "$out" && pass "…and recommends the server's domain, once" || fail "no advice: ${out}"
[[ "$(forge)" == "KEY github acme/newone cipi:newone" && "$(J '.newone.webhook_token // "none"')" == none && ! -s "${CRON_DIR}/newone" ]] && ! grep -q 'a push will not deploy until it exists' <<< "$out" && pass "…the deploy key alone on the provider, no secret, no crontab" || fail "create without a domain: $(forge)"
domain_on; forge_new
out=$(create newtwo)
tok=$(J '.newtwo.webhook_token')
[[ "$tok" =~ ^[0-9a-f]{64}$ && "$(forge)" == $'KEY github acme/newtwo cipi:newtwo\nADD github acme/newtwo https://webhooks.hooks.example/newtwo '"$tok" ]] && pass "with one: a secret, the key and the webhook on the provider" || fail "create with a domain: ${out} / $(forge)"
grep -q 'Git         github auto-configured' <<< "$out" && grep -q 'Webhook     https://webhooks.hooks.example/newtwo' <<< "$out" && ! grep -q Recommended <<< "$out" && pass "…the summary names it, and recommends nothing" || fail "summary with a domain: ${out}"
grep -q 'cipi-app-deploy newtwo 8.4 webhook' "${CRON_DIR}/newtwo" && [[ "$(grep -c cipi-app-deploy "${CRON_DIR}/newtwo")" == 1 && -e "${CIPI_WEBHOOKS_DIR}/newtwo.conf" && "$(jq -r .token "${F}/home/newtwo/.cipi/webhook.json")" == "$tok" ]] \
    && grep -q "/usr/local/share/cipi/" "${F}/etc/php/8.4/fpm/pool.d/newtwo.conf" && pass "…with the deploy trigger, the endpoint, its configuration and its pool" || fail "create wiring: $(cat "${CRON_DIR}/newtwo" 2>&1)"
[[ "$(J '.newtwo.webhook_url')" == "https://webhooks.hooks.example/newtwo" && "$(J '.newtwo.git_webhook_id')" == 9001 ]] && pass "…and what the provider has is recorded" || fail "recorded: $(J '.newtwo')"
forge_new; out=$(create newthree 'NO_TOKEN=1;'); tok=$(J '.newthree.webhook_token')
grep -q 'Webhook     https://webhooks.hooks.example/newthree  (push events)' <<< "$out" && grep -q "Secret      ${tok}" <<< "$out" && pass "without a provider token: the URL and the secret to add by hand" || fail "by hand: ${out}"
out=$(create newfour '' --repository=)
grep -q 'APP CREATED: newfour' <<< "$out" && [[ "$(J '.newfour.webhook_token // "none"')" == none ]] && ! grep -q 'Webhook\|Recommended' <<< "$out" && pass "over SFTP: no webhook, nothing about one" || fail "sftp: ${out}"
forge_new
out=$(G 'app_sed() { :; }; git_cleanup_repo() { :; }; app_edit newfour --repository=git@github.com:acme/newfour.git --branch=main')
tok=$(J '.newfour.webhook_token // "none"')
[[ "$tok" =~ ^[0-9a-f]{64}$ && -e "${CIPI_WEBHOOKS_DIR}/newfour.conf" ]] && grep -q "ADD github acme/newfour https://webhooks.hooks.example/newfour ${tok}" <<< "$(forge)" && grep -q 'cipi-app-deploy newfour' "${CRON_DIR}/newfour" \
    && pass "its first repository later (cipi app edit --repository): the webhook it would have had" || fail "first repository: ${out} / $(forge)"

echo "--- the recommendation"
apps_reset
out=$(G 'server_domain_advice'); grep -q 'Recommended' <<< "$out" && grep -q 'https://webhooks.example.com/<app>' <<< "$out" && grep -q 'Best a domain that no app uses' <<< "$out" && pass "what it is, the command, and which domain" || fail "advice: ${out}"
[[ "$(awk '{ if (length($0) > 118) n++ } END { print n+0 }' <<< "$out")" == 0 ]] && pass "no line longer than 118 characters" || fail "long lines: ${out}"
out=$(G 'app_webhook_show shop'); grep -q Recommended <<< "$out" && pass "cipi app webhook show, a Laravel app on its own domain" || fail "advice in show"
out=$(G 'server_domain_status'); grep -q 'Not set' <<< "$out" && grep -q Recommended <<< "$out" && pass "cipi server domain, not set" || fail "advice in status: ${out}"
domain_on
[[ -z "$(G 'server_domain_advice')" ]] && ! grep -q Recommended <<< "$(G 'app_webhook_show shop')" && pass "silent once the server has its domain" || fail "advice with a domain"
grep -q 'recommended for the Git webhooks' "${ROOT}/cipi" && grep -q 'Recommended — a domain for the server itself' "${ROOT}/setup.sh" && pass "cipi status and the install say it too" || fail "status / setup"

[[ ! -e "${TMP}/cfg/network.log" ]] && pass "nothing here asked the network" || fail "network: $(sort -u "${TMP}/cfg/network.log")"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
