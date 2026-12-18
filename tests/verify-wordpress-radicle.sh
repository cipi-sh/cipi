#!/bin/bash
# WordPress apps on Radicle (roots.io): served from public/, WordPress in
# public/wp, the content in public/content, configured by the .env; Acorn's
# logs and sessions in shared/storage, its caches each release's own, built by
# acorn optimize before the release goes live. Classic and Bedrock as before.
# Run from repo root: bash tests/verify-wordpress-radicle.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi: WordPress on Radicle ==="

for f in common.sh app.sh frameworks.sh object-cache.sh scan.sh sync.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "${LIB}/$1"; }

# ── stubs ────────────────────────────────────────────────────
B="${TMP}/bin"; mkdir -p "$B"
# nginx: its version from a file; -t fails when a file says so (NGINX_REFUSE in
# it), or when the guard is loaded and NGINX_REFUSE_GUARD exists.
cat > "${B}/nginx" <<'STUB'
#!/bin/bash
case "$1" in
    -v) echo "nginx version: nginx/$(cat "$FAKE/version" 2>/dev/null || echo 1.29.3)" >&2 ;;
    -t)
        for f in "$FAKE"/en/* "$FAKE"/cd/*.conf; do
            [ -f "$f" ] || continue
            grep -q NGINX_REFUSE "$f" && { echo "nginx: [emerg] refused in $f" >&2; exit 1; }
            case "$f" in *cipi-wildcard-guard) [ -e "$FAKE/refuse-guard" ] && { echo "nginx: [emerg] guard" >&2; exit 1; } ;; esac
        done
        echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2 ;;
esac
exit 0
STUB
printf '#!/bin/bash\necho "$*" >> "$FAKE/systemctl.log"\nexit 0\n' > "${B}/systemctl"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
printf '#!/bin/bash\n[[ "$1" == -u ]] && shift 2\n[[ "${1:-}" == - ]] && cat > "$FAKE/crontab.$$" && mv "$FAKE/crontab.$$" "$FAKE/crontab"\nexit 0\n' > "${B}/crontab"
chmod +x "${B}/"*

F="${TMP}/ng"; mkdir -p "$F/en" "$F/av" "$F/cd" "${TMP}/cfg" "${TMP}/log"
export FAKE="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_ENABLED="$F/en" CIPI_NGINX_AVAILABLE="$F/av" CIPI_NGINX_CONFD="$F/cd"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\n')
L() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }
GUARD="$F/av/~cipi-wildcard-guard"; GLINK="$F/en/~cipi-wildcard-guard"

echo "--- lib/frameworks.sh: the three layouts"
FW=$(printf '%s\nsource "$CIPI_LIB/frameworks.sh"\n' "$RUNC")
FWL() { PATH="${B}:${PATH}" bash -c "${FW}"$'\n'"$1" L "${@:2}" 2>&1; }
[[ "$(FWL 'fw_wp_layout ""; fw_wp_layout web; fw_wp_layout public' | paste -sd' ' -)" == "classic bedrock radicle" ]] \
    && pass "the layout, told by the docroot: classic, bedrock (web), radicle (public)" || fail "layout"
[[ "$(FWL 'fw_wp_core_dir ""; echo "|"; fw_wp_core_dir web; fw_wp_core_dir public' | paste -sd' ' -)" == " | web/wp public/wp" ]] \
    && pass "WordPress itself: the root, web/wp, public/wp" || fail "core dir: $(FWL 'fw_wp_core_dir ""; echo "|"; fw_wp_core_dir web; fw_wp_core_dir public' | paste -sd' ' -)"
[[ "$(FWL 'fw_wp_content_dir ""; fw_wp_content_dir web; fw_wp_content_dir public' | paste -sd' ' -)" == "wp-content web/app public/content" ]] \
    && pass "the content: wp-content, web/app, public/content" || fail "content dir"
FWL 'fw_wp_reads_dotenv public && fw_wp_reads_dotenv web && ! fw_wp_reads_dotenv "" && [[ $(fw_wp_layout web) == bedrock && $(fw_wp_layout public) == radicle && $(fw_wp_layout "") == classic ]] && echo yes' | grep -qx yes \
    && pass "Bedrock and Radicle read .env; Radicle is not Bedrock" || fail "reads dotenv"
e=$(FWL 'fw_wordpress_env shop shop.test production public shop S3cret 3306')
grep -qx 'WP_SITEURL=https://shop.test/wp' <<< "$e" && grep -qx 'WP_HOME=https://shop.test' <<< "$e" && grep -qx 'DISABLE_WP_CRON=true' <<< "$e" && grep -q '(Radicle reads it as .env)' <<< "$e" \
    && pass "Radicle .env: WordPress in /wp, the home at the root, cron off on page views" || fail "radicle env: ${e}"
grep -q '(Bedrock reads it as .env)' <<< "$(FWL 'fw_wordpress_env shop shop.test production web shop S3cret 3306')" && ! grep -q 'reads it as .env' <<< "$(FWL 'fw_wordpress_env shop shop.test production "" shop S3cret 3306')" \
    && pass "…Bedrock's and classic's heads as before" || fail "env heads"
[[ "$(FWL 'fw_shared_dirs wordpress public' | paste -sd' ' -)" == "public/content/uploads storage/logs storage/framework/sessions" ]] \
    && pass "Radicle shares the uploads, Acorn's logs and sessions" || fail "radicle shared: $(FWL 'fw_shared_dirs wordpress public' | paste -sd' ' -)"
! FWL 'fw_shared_dirs wordpress public' | grep -q 'storage/framework/cache\|storage/framework/views\|^storage$' \
    && pass "…never Acorn's caches: they name the release's own paths" || fail "radicle cache shared"
[[ "$(FWL 'fw_shared_dirs wordpress ""')" == "wp-content/uploads" && "$(FWL 'fw_shared_dirs wordpress web')" == "web/app/uploads" ]] \
    && pass "classic and Bedrock: the uploads only, as before" || fail "shared dirs regressions"
[[ "$(FWL 'fw_wp_cli_config shop public' | grep '^path:')" == "path: /home/shop/current/public/wp" && "$(FWL 'fw_wp_cli_config shop web' | grep '^path:')" == "path: /home/shop/current/web/wp" && "$(FWL 'fw_wp_cli_config shop ""' | grep '^path:')" == "path: /home/shop/current" ]] \
    && pass "WP-CLI: public/wp, web/wp, the release" || fail "wp-cli config"
FWL 'fw_crontab_write shop wordpress 8.4 public' >/dev/null
grep -qF 'test -f /home/shop/current/public/wp/wp-cron.php && cd /home/shop/current && /usr/bin/php8.4 /home/shop/current/public/wp/wp-cron.php' "$F/crontab" \
    && pass "Radicle's wp-cron in public/wp, every minute" || fail "radicle cron: $(cat "$F/crontab")"
FWL 'fw_crontab_write shop wordpress 8.4 web' >/dev/null; grep -qF '/home/shop/current/web/wp/wp-cron.php' "$F/crontab" && pass "…Bedrock's in web/wp" || fail "bedrock cron"
FWL 'fw_crontab_write shop wordpress 8.4 ""' >/dev/null; grep -qF 'test -f /home/shop/current/wp-cron.php &&' "$F/crontab" && pass "…classic's at the root" || fail "classic cron"

echo "--- the Deployer recipe"
AH="${TMP}/ah"; mkdir -p "$AH"
hlp=$(for f in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir; do fn common.sh "$f"; done | sed "s#/home/#${AH}/#g")
recipe() {   # <app> <app json> — prints deploy.php
    local app="$1" json="$2"
    rm -rf "${AH:?}/${app}"; mkdir -p "${AH}/${app}"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook; do eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template \"\$(app_framework ${app})\" ${app} git@github.com:a/b.git main 8.4 && echo REACHED" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
rad=$(recipe shop '{"php":"8.4","branch":"main","custom":true,"framework":"wordpress","docroot":"public"}')
! grep -q '__CIPI_' <<< "$rad" && grep -qF "set('shared_files', ['.env']);" <<< "$rad" && grep -qF "set('shared_dirs', ['public/content/uploads','storage/logs','storage/framework/sessions']);" <<< "$rad" \
    && grep -qF "set('cipi_docroot', 'public');" <<< "$rad" && grep -qF "set('cipi_wp_core', 'public/wp');" <<< "$rad" \
    && pass "Radicle: .env, the uploads, Acorn's logs and sessions shared; WordPress in public/wp" || fail "radicle recipe: $(cat "${TMP}/recipe.err") ${rad:0:400}"
ln_of() { grep -n "^    '$1',\$" <<< "$rad" | head -n 1 | cut -d: -f1; }
[[ -n "$(ln_of wordpress:acorn)" && "$(ln_of wordpress:vendors)" -lt "$(ln_of cipi:node_build)" && "$(ln_of cipi:node_build)" -lt "$(ln_of wordpress:acorn)" && "$(ln_of wordpress:acorn)" -lt "$(ln_of wordpress:verify)" && "$(ln_of wordpress:verify)" -lt "$(ln_of deploy:publish)" ]] \
    && pass "…Acorn's caches built after Composer and the assets, before the check and before current moves" || fail "radicle order"
grep -qF "vendor/bin/acorn optimize" <<< "$rad" && grep -qF "storage/framework/cache/config.php" <<< "$rad" && grep -qF "get('cipi_docroot') !== 'public' ||" <<< "$rad" && grep -q "warning('Acorn cached nothing" <<< "$rad" && ! grep -q "throw .*Acorn" <<< "$rad" \
    && pass "…acorn optimize without WP-CLI, on Radicle only (Bedrock runs Acorn as wp acorn); its exit code is not trusted: the cached configuration is, and its absence is a warning" || fail "acorn task"
grep -qF "public/wp/wp-settings.php not found — Radicle installs WordPress with Composer" <<< "$rad" && pass "…a Radicle without WordPress in public/wp: said so" || fail "radicle verify message"
bed=$(recipe shop '{"php":"8.4","branch":"main","custom":true,"framework":"wordpress","docroot":"web"}')
grep -qF "set('shared_files', ['.env']);" <<< "$bed" && grep -qF "set('shared_dirs', ['web/app/uploads']);" <<< "$bed" && grep -qF "set('cipi_wp_core', 'web/wp');" <<< "$bed" \
    && pass "Bedrock as before: .env and web/app/uploads; WordPress in web/wp" || fail "bedrock recipe"
wp=$(recipe shop '{"php":"8.4","branch":"main","custom":true,"framework":"wordpress","docroot":""}')
grep -qF "set('shared_files', ['wp-config.php']);" <<< "$wp" && grep -qF "set('shared_dirs', ['wp-content/uploads']);" <<< "$wp" && grep -qF "set('cipi_wp_core', '');" <<< "$wp" \
    && pass "classic as before: wp-config.php and wp-content/uploads" || fail "classic recipe"
sf=$(recipe api '{"php":"8.4","branch":"main","custom":true,"framework":"symfony","docroot":"public"}')
! grep -q '__CIPI_\|wordpress:acorn' <<< "$sf" && grep -qF "set('shared_dirs', ['var/log','var/sessions']);" <<< "$sf" && pass "Symfony (docroot public too) untouched" || fail "sf recipe"
if command -v php >/dev/null 2>&1; then
    for r in rad bed wp sf; do printf '%s\n' "${!r}" > "${TMP}/${r}.php"; php -n -l "${TMP}/${r}.php" >/dev/null 2>&1 || fail "${r} recipe: php -l"; done
    pass "the recipes: php -l"
fi

echo "--- the vhost"
vhost() {   # <app> <apps.json> — prints the vhost
    rm -rf "${TMP}/sites"; mkdir -p "${TMP}/sites"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '$2'; }"$'\n'"source \"\$CIPI_LIB/app.sh\"
        app_log_dir_ensure() { :; }; app_log_links_default() { :; }
        cache_render() { CACHE_HEADER_LINE=''; CACHE_FPM_BLOCK=''; CACHE_PROXY_BLOCK=''; return 0; }
        nginx_custom_render() { :; }
        eval \"\$(declare -f _create_nginx_vhost_http | sed 's|/etc/nginx/sites-available/|${TMP}/sites/|g')\"
        _create_nginx_vhost_http $1 \"\$(app_get $1 domain)\" 8.4" >/dev/null 2>"${TMP}/vhost.err"
    cat "${TMP}/sites/$1" 2>/dev/null
}
r=$(vhost shop '{"shop":{"domain":"shop.test","aliases":[],"custom":true,"framework":"wordpress","docroot":"public","php":"8.4"}}')
grep -q '^    root /home/shop/current/public;$' <<< "$r" && pass "Radicle: served from public/" || fail "radicle vhost: $(cat "${TMP}/vhost.err") ${r:0:300}"
deny=$(grep 'uploads/' <<< "$r" | head -1 | sed -E 's/^ *location ~\* (\^[^ ]+) \{.*/\1/')
ok=true
for u in /content/uploads/2026/12/x.php /wp-content/uploads/x.phtml /app/uploads/x.phar; do
    perl -e 'exit(($ARGV[1] =~ /$ARGV[0]/i) ? 0 : 1)' "$deny" "$u" || { ok=false; fail "PHP not denied in ${u} (${deny})"; }
done
[[ "$ok" == true ]] && perl -e 'exit(($ARGV[1] =~ /$ARGV[0]/i) ? 1 : 0)' "$deny" /content/themes/radicle/x.php && pass "no PHP from the uploads: Radicle's content/uploads, wp-content and app as before; the themes untouched" || fail "deny too wide"
vc=$(vhost shop '{"shop":{"domain":"shop.test","aliases":[],"custom":true,"framework":"wordpress","docroot":"","php":"8.4"}}')
vb=$(vhost shop '{"shop":{"domain":"shop.test","aliases":[],"custom":true,"framework":"wordpress","docroot":"web","php":"8.4"}}')
grep -qF '    location ~* ^/(?:wp-content|app)/uploads/.*\.(?:php[0-9]?|phtml|phar)$ { deny all; }' <<< "$vc" && grep -qF '    location ~* ^/(?:wp-content|app)/uploads/.*\.(?:php[0-9]?|phtml|phar)$ { deny all; }' <<< "$vb" && grep -qF '^/(?:wp-content|app|content)/uploads/' <<< "$r" \
    && pass "…/content is named in a Radicle vhost only: a classic and a Bedrock app keep the vhost they have, line for line" || fail "the vhost of a classic or a Bedrock app changed: $(grep 'uploads/' <<< "$vc") / $(grep 'uploads/' <<< "$vb")"

echo "--- app create, logs, sync, scan, object cache"
c=$(fn app.sh app_create)
grep -q '"radicle|Radicle (roots.io)' <<< "$c" && grep -q '\[\[ "$wp_layout" == "radicle" \]\] && ARG_docroot="public"' <<< "$c" && pass "the wizard offers Radicle (docroot public)" || fail "wizard"
grep -q '! fw_wp_reads_dotenv "$docroot"; then' <<< "$c" && grep -q -- '--docroot=public' <<< "$c" && pass "--docroot=public is accepted for WordPress; anything else still refused, said with the three forms" || fail "docroot check"
grep -q 'if ! fw_wp_reads_dotenv "$docroot"; then' <<< "$c" && pass "no wp-config.php of Cipi's for Radicle" || fail "no wp-config"
lg=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"source \"\$CIPI_LIB/app.sh\"; app_kind() { echo wordpress; }; app_get() { [[ \$2 == docroot ]] && echo public; }; _app_log_own_patterns shop" 2>&1)
grep -qx '/home/shop/current/public/content/debug.log' <<< "$lg" && grep -qx '/home/shop/shared/storage/logs/\*.log' <<< "$lg" && pass "logs: Radicle's debug.log and Acorn's log" || fail "logs: ${lg}"
lg=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"source \"\$CIPI_LIB/app.sh\"; app_kind() { echo wordpress; }; app_get() { [[ \$2 == docroot ]] && echo web; }; _app_log_own_patterns shop" 2>&1)
grep -qx '/home/shop/current/web/app/debug.log' <<< "$lg" && ! grep -q storage <<< "$lg" && pass "…Bedrock's as before" || fail "bedrock logs: ${lg}"
sd=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"source \"\$CIPI_LIB/sync.sh\"; _sync_typed_shared_dirs wordpress public; _sync_typed_shared_dirs wordpress web; _sync_typed_shared_dirs wordpress ''" 2>&1 | paste -sd' ' -)
[[ "$sd" == "public/content/uploads web/app/uploads wp-content/uploads" ]] && pass "cipi sync takes Radicle's uploads" || fail "sync: ${sd}"
grep -q '"\$kind" == "wordpress" && -d "\${home}/shared/storage"' "${CIPI_LIB}/sync.sh" \
    && pass "cipi sync import puts back Acorn's storage of a Radicle app" || fail "sync import: Radicle's storage not restored"
sh=$(bash -c "error() { echo \"ERR \$*\"; }; $(fn common.sh shared_default_dirs); $(fn common.sh _shared_code_dirs); $(fn common.sh shared_dirs_clean)"$'\n''shared_default_dirs wordpress public | paste -sd, -; shared_default_dirs wordpress web; shared_default_dirs wordpress ""
shared_dirs_clean wordpress public/content/languages public; echo " $?"; shared_dirs_clean wordpress public/content public; echo " $?"
shared_dirs_clean wordpress storage/logs/x public; echo " $?"; shared_dirs_clean wordpress public/uploads ""; echo " $?"' 2>&1)
[[ "$(sed -n 1,3p <<< "$sh" | paste -sd' ' -)" == "public/content/uploads,storage/logs,storage/framework/sessions web/app/uploads wp-content/uploads" ]] \
    && pass "--shared-dirs: Radicle already shares its uploads and Acorn's logs and sessions; Bedrock and classic as before" || fail "shared defaults: ${sh}"
grep -qx 'public/content/languages 0' <<< "$sh" && grep -q "ERR Shared directory 'public/content' is code" <<< "$sh" && grep -q "ERR Shared directory 'storage/logs/x' overlaps storage/logs" <<< "$sh" && grep -qx 'public/uploads 0' <<< "$sh" \
    && pass "…a folder inside public/content is taken, public/content itself is code, storage/logs is shared already; a classic app may still share public/uploads" || fail "shared_dirs_clean: ${sh}"
grep -qF '"${home}/shared/public/content/uploads"' <<< "$(fn scan.sh _scan_upload_paths)" && pass "the malware scan reads Radicle's uploads" || fail "scan"
grep -qF '"${root}/content/object-cache.php"' <<< "$(fn object-cache.sh _ocache_dropin)" && pass "the object cache finds Radicle's drop-in" || fail "dropin"
# cipi cache <app> object: Cipi's lines go in a wp-config.php of its own. A
# Radicle app has none, as a Bedrock one: said, with where its configuration is.
OCJ='{"shop":{"custom":true,"framework":"wordpress","docroot":""},"bed":{"custom":true,"framework":"wordpress","docroot":"web"},"rad":{"custom":true,"framework":"wordpress","docroot":"public"},"api":{"custom":true,"framework":"symfony","docroot":"public"},"site":{"custom":true,"docroot":"public"}}'
OC() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '${OCJ}'; }"$'\n''source "$CIPI_LIB/object-cache.sh"'$'\n'"$1" 2>&1; }
[[ "$(OC 'for a in shop bed rad api site; do ocache_supported $a && printf "%s " $a; done; echo')" == "shop site " ]] \
    && pass "the object cache: classic WordPress and custom apps (docroot public too); not Radicle, as not Bedrock" || fail "ocache_supported: $(OC 'for a in shop bed rad api site; do ocache_supported $a && printf "%s " $a; done; echo')"
o=$(OC '( _ocache_need_wordpress rad ) || echo "rc=$?"; ( _ocache_need_wordpress bed ) || echo "rc=$?"')
grep -q "'rad' is a Radicle app: its configuration is in Git (bedrock/application.php)" <<< "$o" && grep -q "'bed' is a Bedrock app: its configuration is in Git (config/application.php)" <<< "$o" && [[ "$(grep -c '^rc=1$' <<< "$o")" == 2 ]] && ! grep -q 'No WordPress in' <<< "$o" \
    && pass "…cipi cache <app> object on a Radicle app says where its configuration is; Bedrock's message as before" || fail "ocache message: ${o}"
# 5.35.0 (#645): it no longer asks for values Cipi has no way to give.
! grep -q 'Read WP_REDIS_HOST' <<< "$o" && [[ "$(grep -c 'Cipi has no object cache for' <<< "$o")" == 2 ]] \
    && pass "…and it says Cipi has none for them yet, not to read values from a .env nobody wrote" || fail "ocache hint: ${o}"

echo "--- the help, and the link to the installer"
grep -q -- '--docroot=web (Bedrock) | public (Radicle)' "${ROOT}/cipi" && pass "cipi help app: --docroot=public (Radicle)" || fail "help"
grep -qF 'https://${url_host}$(fw_wp_reads_dotenv "$docroot" && echo /wp)/wp-admin/install.php' "${LIB}/app.sh" \
    && pass "after the first deploy: /wp/wp-admin/install.php for Bedrock and Radicle (WordPress is in /wp), /wp-admin/install.php for classic" || fail "install link"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
