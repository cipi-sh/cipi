#!/bin/bash
#############################################
# Cipi — Marketplace: the entries that are files, not a repository to deploy
#
# Read by lib/marketplace.sh. An entry here is a custom app whose ~/htdocs is
# the project's own release: downloaded by root into a folder of its own,
# unpacked by the app's user beside what is there, set up, and put in its place
# in one move. What people add to it — settings, uploads, plugins — is kept
# across an update.
#
#   _mp_files_<id> <app> <php> new|update
#
# Nothing here answers the web before it has its administrator: an installer
# left open, or the account a project ships with (admin/admin), would be
# anybody's for as long as it takes to set it up.
#############################################

# ── The release ──────────────────────────────────────────────

_mp_curl() { curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --max-time "${MP_TIMEOUT:-300}" "$@"; }

# The highest version a repository has a tag for, as the tag is written
# (v1.2.60, 2.78.0). Read with git: GitHub's API counts the calls of an address.
_mp_tag() {   # <repository>
    GIT_TERMINAL_PROMPT=0 timeout 60 git ls-remote --tags --refs "$1" 2>/dev/null \
        | sed 's#.*refs/tags/##' | grep -E '^v?[0-9]+(\.[0-9]+){1,3}$' | awk '{ v = $0; sub(/^v/, "", v); print v, $0 }' \
        | sort -k1,1V | awk 'END { print $2 }' || true
}

# The current release, downloaded by root into a directory of its own before
# anything is made: MP_ARCHIVE, MP_VERSION, and MP_BRANCH when it is not a
# release. WordPress is WP-CLI's to download,
# Flarum Composer's.
_mp_fetch() {   # <id> <directory> <php>
    local json sum want tag="" major minor source name url="" file="app.tar.gz"
    MP_ARCHIVE="" MP_VERSION="" MP_BRANCH=""
    name=$(_mp_f "$1" name); source=$(_mp_f "$1" source)
    case "$1" in
        phpmyadmin)
            json=$(_mp_curl --max-time 60 "$MP_PMA_URL") || { error "Could not read ${MP_PMA_URL}"; return 1; }
            MP_VERSION=$(jq -r '.version // empty' <<< "$json" 2>/dev/null || true)
            url="${MP_PMA_FILES}/${MP_VERSION}/phpMyAdmin-${MP_VERSION}-all-languages.tar.gz" ;;
        snappymail)
            json=$(_mp_curl --max-time 60 "${MP_SNAPPY_URL}/v2/core.json") || { error "Could not read ${MP_SNAPPY_URL}/v2/core.json"; return 1; }
            MP_VERSION=$(jq -r '.version // empty' <<< "$json" 2>/dev/null || true)
            url="${MP_SNAPPY_URL}/latest.tar.gz" ;;
        matomo)
            MP_VERSION=$(_mp_curl --max-time 60 "$MP_MATOMO_URL" | tr -d '[:space:]') || { error "Could not read ${MP_MATOMO_URL}"; return 1; }
            url="${MP_MATOMO_FILES}/matomo-${MP_VERSION}.tar.gz" ;;
        freescout|grocy|jirafeau|kanboard|kimai|mediawiki|moodle|osticket|phpmyfaq|phpservermon|privatebin|roundcube|shlink|tinyfilemanager)
            tag=$(_mp_tag "$source"); MP_VERSION="${tag#v}"
            [[ -n "$tag" ]] || { error "Could not read the versions of ${name} from ${source}"; return 1; } ;;&
        freescout|kanboard|kimai|privatebin|tinyfilemanager) url="${source}/archive/refs/tags/${tag}.tar.gz" ;;
        roundcube) url="${source}/releases/download/${tag}/roundcubemail-${tag}-complete.tar.gz" ;;
        grocy)     url="${source}/releases/download/${tag}/grocy_${MP_VERSION}.zip"; file="app.zip" ;;
        osticket)  url="${source}/releases/download/${tag}/osTicket-${tag}.zip"; file="app.zip" ;;
        shlink)    url="${source}/releases/download/${tag}/shlink${MP_VERSION}_php${3}_dist.zip"; file="app.zip" ;;
        mediawiki) url="https://releases.wikimedia.org/mediawiki/${MP_VERSION%.*}/mediawiki-${MP_VERSION}.tar.gz" ;;
        moodle)    IFS=. read -r major minor _ <<< "$MP_VERSION"
                   url="https://download.moodle.org/download.php/direct/stable$(printf '%d%02d' "$major" "$minor")/moodle-${MP_VERSION}.tgz" ;;
        phpmyfaq)  url="https://download.phpmyfaq.de/phpMyFAQ-${MP_VERSION}.tar.gz" ;;
        phpservermon)
            url="${source}/archive/refs/tags/${tag}.tar.gz"
            # shellcheck disable=SC2034  # read by _mp_update
            if [[ "$(printf '%s\n' "$MP_VERSION" 3.6 | sort -V | head -1)" != "3.6" ]]; then url="${source}/archive/refs/heads/develop.tar.gz"; MP_VERSION="3.6.0"; MP_BRANCH="develop"; fi ;;
        jirafeau)  ;;
        *) return 0 ;;
    esac
    [[ "$MP_VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || { error "No version of ${name} where it is published"; return 1; }
    if [[ "$file" == *.zip ]] && ! command -v unzip >/dev/null 2>&1; then cipi_apt_install unzip || return 1; fi
    step "Downloading ${name} ${MP_VERSION}..."
    if [[ "$1" == "jirafeau" ]]; then
        # With git: GitLab counts the archives an address asks for.
        GIT_TERMINAL_PROMPT=0 timeout 120 git clone -q --depth 1 -b "$tag" -c advice.detachedHead=false "$source" "$2/src" 2>/dev/null \
            && git -C "$2/src" archive --format=tar.gz --prefix=app/ -o "$2/${file}" HEAD || { error "Could not download ${source}"; return 1; }
    else
        _mp_curl -o "$2/${file}" "$url" || { error "Could not download ${url}"; return 1; }
    fi
    if [[ "$1" == "phpmyadmin" || "$1" == "moodle" || "$1" == "phpmyfaq" ]]; then
        _mp_curl --max-time 60 -o "$2/app.sha256" "${url}.sha256" || { error "Could not download ${url}.sha256"; return 1; }
        want=$(grep -oE '[0-9a-f]{64}' "$2/app.sha256" | head -1 || true); sum=$(sha256sum "$2/${file}" | awk '{ print $1 }')
        [[ "$want" =~ ^[0-9a-f]{64}$ && "$want" == "$sum" ]] || { error "Checksum mismatch for ${url##*/} — not installed"; return 1; }
        success "${name} ${MP_VERSION}, checked against its SHA-256"
    else
        success "${name} ${MP_VERSION}"
    fi
    MP_ARCHIVE="$2/${file}"
}

# The folder of the release that nginx serves. "/": all of it.
_mp_docroot() {   # <id>
    case "$1" in
        flarum|freescout|grocy|kimai|moodle|shlink) echo "public" ;;
        roundcube) echo "public_html" ;;
        *) echo "/" ;;
    esac
}

# The archive unpacked beside ~/htdocs, as the app's user — what is in it is
# never written by root — then put in its place in one move.
# shellcheck disable=SC2016
_mp_unpack() {   # <app> <leading folders to drop, or in a zip the folder that is wanted>
    if [[ "$MP_ARCHIVE" == *.zip ]]; then
        app_sh "$1" 'set -e; umask 022; cd "$1"; rm -rf htdocs.new htdocs.old htdocs.zip; mkdir htdocs.new
            cat > htdocs.zip; unzip -q htdocs.zip -d htdocs.new; rm -f htdocs.zip
            if [[ -n "$2" ]]; then mv "htdocs.new/$2" htdocs.old; rm -rf htdocs.new; mv htdocs.old htdocs.new; fi' "/home/${1}" "${2:-}" < "$MP_ARCHIVE"
        return
    fi
    app_sh "$1" 'set -e; umask 022; cd "$1"; rm -rf htdocs.new htdocs.old; mkdir htdocs.new
        tar -xz -C htdocs.new --strip-components="$2" --no-same-owner --no-same-permissions --warning=no-unknown-keyword' "/home/${1}" "$2" < "$MP_ARCHIVE"
}
# shellcheck disable=SC2016
_mp_swap() {   # <app>
    app_sh "$1" 'set -e; cd "$1"; [[ -f "htdocs.new/$2/index.php" ]]; chmod --reference=htdocs htdocs.new
        mv htdocs htdocs.old; mv htdocs.new htdocs; rm -rf htdocs.old' "/home/${1}" "$(_mp_docroot "$MP_ID")" < /dev/null
}

# From the version in place into the one that takes its place: these files and
# folders as they are…
# shellcheck disable=SC2016
_mp_keep() {   # <app> <path>…
    local app="$1"; shift
    app_sh "$app" 'set -e; cd "$1"; shift
        for p in "$@"; do
            if [[ ! -e "htdocs/$p" ]]; then continue; fi
            rm -rf "htdocs.new/$p"; mkdir -p "$(dirname "htdocs.new/$p")"; cp -a "htdocs/$p" "htdocs.new/$p"
        done' "/home/${app}" "$@" < /dev/null
}
# …and what was added to these folders: a plugin, a skin, a language.
# shellcheck disable=SC2016
_mp_keep_added() {   # <app> <folder>…
    local app="$1"; shift
    app_sh "$app" 'set -e; cd "$1"; shift
        for p in "$@"; do
            for e in "htdocs/$p"/*; do
                if [[ -e "$e" && ! -e "htdocs.new/$p/${e##*/}" ]]; then mkdir -p "htdocs.new/$p"; cp -a "$e" "htdocs.new/$p/"; fi
            done
        done' "/home/${app}" "$@" < /dev/null
}

# A command of the application, as its user, in one of its folders. What it
# prints is shown when it fails.
# shellcheck disable=SC2016
_mp_run() {   # <app> <folder> <command> [args…]
    local app="$1" dir="$2"; shift 2
    _mp_quiet app_sh "$app" 'export HOME="$1"; cd "$2" || exit 1; shift 2; umask 022; exec "$@"' "/home/${app}" "$dir" "$@"
}
_mp_composer() {   # <app> <php> <folder> <arguments…>
    local app="$1" php="$2" dir="$3"; shift 3
    _mp_run "$app" "$dir" "/usr/bin/php${php}" -d memory_limit=-1 "$(command -v composer || echo /usr/local/bin/composer)" "$@" --no-interaction --no-progress
}

_mp_cron() {   # <app> <what it is> <line>
    { crontab -u "$1" -l 2>/dev/null || true; printf '# %s\n%s >/dev/null 2>&1\n' "$2" "$3"; } | crontab -u "$1" -
}

# What nginx is told about an entry beyond every custom app's vhost, before its
# files are there: the PHP files that are its way in — the rest of them answer
# 404 — and what its document root holds that is nobody's to read. Its own
# directives are the app's afterwards (cipi nginx edit, cipi php entry).
_mp_vhost() {   # <id> <app>
    local entry="" path_info=false text=""
    case "$1" in
        flarum|grocy|kimai) entry="index.php" ;;
        privatebin|tinyfilemanager)
            entry="index.php"
            text='location ~ ^/(?:bin|cfg|i18n/.*\.php|lib|tpl|vendor)(?:/|$) { return 404; }' ;;
        shlink)
            entry="index.php"
            text='if (!-e $request_filename) { rewrite ^/robots\.txt$ /index.php last; }' ;;
        jirafeau)
            # Its style sheets are PHP: the two of the settings Cipi writes.
            entry="index.php,admin.php,f.php,script.php,tos.php,lib/functions.js.php,media/courgette/style.css.php,media/dark-courgette/style.css.php"
            text='location ~ ^/lib/(?!functions\.js\.php$) { return 404; }' ;;
        mediawiki)
            entry="index.php,api.php,load.php,rest.php,img_auth.php,opensearch_desc.php,thumb.php,thumb_handler.php"; path_info=true
            text='location ~ ^/(?:cache|docs|includes|languages|maintenance|mw-config|sql|tests|vendor|images/(?:deleted|lockdir|temp))(?:/|$) { return 404; }' ;;
        moodle)
            path_info=true
            # An address that is no file is a route of Moodle; one that goes on
            # after a .php file is that file's.
            text='if (!-e $request_filename) { rewrite ^/(?!\.well-known/|.*\.php(?:/|$)) /r.php last; }' ;;
        phpmyfaq)
            entry="index.php,admin/index.php,admin/api/index.php,api/index.php,services/webauthn/index.php,services/azure/index.php,services/azure/callback.php,services/azure/logout.php,sitemap.xml.php,robots.txt.php,llms.txt.php"
            # Its own nginx.conf, without the installer.
            text='location ~ ^/(?:src|content/(?:core|upgrades)|content/user/attachments)(?:/|$) { return 404; }
if (!-e $request_filename) {
    rewrite ^/add-faq\.html$ /index.php?action=add last;
    rewrite ^/add-question\.html$ /index.php?action=ask last;
    rewrite ^/show-categories\.html$ /index.php?action=show last;
    rewrite ^/forgot-password/?$ /index.php?action=password last;
    rewrite ^/(search|open-questions|help|contact|glossary|overview|login|privacy|index)\.html$ /index.php?action=$1 last;
    rewrite ^/login$ /index.php?action=login last;
    rewrite ^/solution_id_([0-9]+)\.html$ /index.php?solution_id=$1 last;
    rewrite ^/bookmarks\.html$ /index.php?action=bookmarks last;
    rewrite "^/content/([0-9]+)/([0-9]+)/([a-z_-]+)/(.+)\.html?$" /index.php?action=faq&cat=$1&id=$2&artlang=$3 last;
    rewrite ^/category/([0-9]+)/([0-9]+)/(.+)\.html$ /index.php?action=show&cat=$1&seite=$2 last;
    rewrite ^/category/([0-9]+)/(.+)\.html$ /index.php?action=show&cat=$1 last;
    rewrite "^/news/([0-9]+)/([a-z_-]+)/(.+)\.html$" /index.php?action=news&newsid=$1&newslang=$2 last;
    rewrite "^/sitemap/([^/]+)/([a-z_-]+)\.html?$" /index.php?action=sitemap&letter=$1&lang=$2 last;
    rewrite ^/sitemap\.xml$ /sitemap.xml.php last;
    rewrite ^/sitemap(?:\.xml)?\.gz$ /sitemap.xml.php?gz=1 last;
    rewrite ^/robots\.txt$ /robots.txt.php last;
    rewrite ^/llms\.txt$ /llms.txt.php last;
    rewrite ^/tags/([0-9]+)/([0-9]+)/(.+)\.html?$ /index.php?action=search&tagging_id=$1&seite=$2 last;
    rewrite ^/tags/([0-9]+)/([^/]+)\.html?$ /index.php?action=search&tagging_id=$1 last;
    rewrite ^/services/webauthn/ /services/webauthn/index.php last;
    rewrite ^/user/(ucp|bookmarks|request-removal|logout|register)$ /index.php?action=$1 last;
    rewrite ^/admin/api/ /admin/api/index.php last;
    rewrite ^/admin/ /admin/index.php last;
    rewrite ^/api/ /api/index.php last;
}' ;;
        freescout) entry="index.php,tools.php" ;;
        roundcube) entry="index.php,static.php"; path_info=true ;;
        kanboard)
            entry="index.php,jsonrpc.php"
            text='location ~ ^/(?:app|cli|custom-hooks|data|docker|libs|tests|vendor)(?:/|$) { return 404; }' ;;
        matomo)
            entry="index.php,matomo.php,piwik.php,js/index.php"
            text='location ~ ^/(?:config|core|lang|tests|tmp)/ { return 404; }
location ~ ^/(?:libs|misc|node_modules|plugins|vendor)/(?!.*\.(?:css|js|mjs|html?|gif|ico|jpe?g|png|svg|webp|ttf|eot|woff2?|mp[34]|ogg|wav)$) { return 404; }' ;;
        osticket)
            path_info=true
            # What its .htaccess files do for Apache.
            text='location ~ ^/(?:include|setup)(?:/|$) { return 404; }
if (!-e $request_filename) {
    rewrite ^/api/(?!http\.php(?:/|$))(.*)$ /api/http.php/$1 last;
    rewrite ^/pages/(?!index\.php(?:/|$))(.*)$ /pages/index.php/$1 last;
    rewrite ^/scp/apps/(?!dispatcher\.php(?:/|$))(.*)$ /scp/apps/dispatcher.php/$1 last;
    rewrite ^/apps/(?!dispatcher\.php(?:/|$))(.*)$ /apps/dispatcher.php/$1 last;
}' ;;
        phpservermon)
            entry="index.php"
            text='location ~ ^/(?:(?:cron|logs|vendor)(?:/|$)|src/(?!templates/default/static/)) { return 404; }' ;;
        *) return 0 ;;
    esac
    [[ -z "$entry" ]] || app_set "$2" php_entry "$entry"
    [[ "$path_info" == false ]] || app_set "$2" path_info "true"
    [[ -z "$text" ]] || app_set "$2" nginx_custom "$(printf '# %s, written by Cipi (cipi marketplace).\n%s\n' "$(_mp_f "$1" name)" "$text" | base64 -w0)"
    _create_nginx_vhost "$2" "$(app_get "$2" domain)" "$(app_get "$2" php)"
    reload_nginx
}

# The database of a custom app made here: this server's, or the one elsewhere.
_mp_db_vars() {   # <app>
    if [[ "${APPDB_AT:-}" == "external" ]]; then
        MP_DB_HOST="$APPDB_HOST" MP_DB_PORT="$APPDB_PORT" MP_DB_NAME="$APPDB_NAME" MP_DB_USER="$APPDB_USER" MP_DB_PASS="$APPDB_PASS"
    else
        MP_DB_HOST="127.0.0.1" MP_DB_PORT=$(db_engine_port mariadb) MP_DB_NAME="$1" MP_DB_USER="$1" MP_DB_PASS="${APP_CREATE_DB_PASS:-}"
    fi
}

# ── WordPress ────────────────────────────────────────────────

_mp_wp() {   # <app> <WP-CLI arguments…>
    local app="$1"; shift
    app_as "$app" "$(command -v wp)" --path="/home/${app}/htdocs" --no-color "$@"
}

_mp_files_wordpress() {   # <app> <php>
    local app="$1" php="$2" home="/home/${1}" core="/home/${1}/htdocs" name value host
    app_rm "$app" "${core}/${APP_COMING_SOON_FILE:-coming-soon.html}"
    step "Downloading WordPress..."
    _mp_wp "$app" core download --quiet < /dev/null || return 1
    success "WordPress $(_mp_wp "$app" core version < /dev/null 2>/dev/null || true)"
    step "Database and settings..."
    host="$MP_DB_HOST"; [[ "$MP_DB_PORT" == "3306" ]] || host="${MP_DB_HOST}:${MP_DB_PORT}"
    printf '%s\n' "$MP_DB_PASS" | _mp_wp "$app" config create --dbname="$MP_DB_NAME" --dbuser="$MP_DB_USER" --dbhost="$host" --prompt=dbpass --force > /dev/null || return 1
    while read -r name value; do
        _mp_wp "$app" config set "$name" "$value" --raw --quiet < /dev/null || return 1
    done <<< $'DISABLE_WP_CRON true\nDISALLOW_FILE_EDIT true\nWP_POST_REVISIONS 20'
    app_as "$app" chmod 640 "${core}/wp-config.php" || return 1
    # The password it makes for itself is not shown: _mp_admin sets the real one.
    _mp_wp "$app" core install --url="http://${MP_HOST}" --title="$MP_HOST" --admin_user="$MP_LOGIN" --admin_email="$MP_EMAIL" --skip-email < /dev/null > /dev/null || return 1
    _mp_wp "$app" rewrite structure '/%postname%/' --quiet < /dev/null || return 1
    success "wp-config.php, tables, permalinks"
    step "WordPress cron..."
    {
        crontab -u "$app" -l 2>/dev/null || true
        echo "# WordPress cron"
        echo "* * * * * test -f ${core}/wp-cron.php && cd ${core} && /usr/bin/php${php} ${core}/wp-cron.php >/dev/null 2>&1"
    } | crontab -u "$app" - || return 1
    success "Every minute, from the app's crontab"
    app_mkdir "$app" "${home}/.wp-cli" || return 1
    printf 'path: %s\n' "$core" | app_write "$app" "${home}/.wp-cli/config.yml" || return 1
}

# The caches come once the site answers: neither is a reason to have no site.
_mp_cache_wordpress() {   # <app>
    local app="$1"
    step "Page cache..."
    if _mp_quiet "$CIPI_BIN" cache "$app" on && _mp_quiet _mp_wp "$app" plugin install "$MP_WP_CACHE" --activate; then
        success "Page cache on, with the Cipi Cache plugin that purges what a change touches"
    else
        warn "The page cache is not complete: cipi cache ${app} on, then the plugin from ${MP_WP_CACHE}"
    fi
    step "Object cache..."
    if _mp_quiet "$CIPI_BIN" cache "$app" object on && _mp_quiet _mp_wp "$app" plugin install redis-cache --activate \
        && _mp_quiet _mp_wp "$app" redis enable; then
        success "Object cache on, in a Valkey of its own, with the Redis Object Cache plugin"
    else
        warn "The object cache is not complete: cipi cache ${app} object on, then the plugin redis-cache"
    fi
}

# ── SnappyMail, phpMyAdmin ───────────────────────────────────

# shellcheck disable=SC2016
_mp_files_snappymail() {   # <app>
    local app="$1" home="/home/${1}"
    _mp_unpack "$app" 0 || return 1
    # Mail accounts, settings and keys stay out of what nginx serves, and an
    # update replaces the code alone.
    app_mkdir "$app" "${home}/shared/data" 700 || return 1
    app_write "$app" "${home}/htdocs.new/include.php" <<PHP || return 1
<?php
// Written by Cipi (cipi marketplace): the data is outside the document root.
define('APP_DATA_FOLDER_PATH', '${home}/shared/data/');
PHP
    app_sh "$app" 'rm -rf "$1/data"' "${home}/htdocs.new" < /dev/null || return 1
    _mp_swap "$app"
}

# shellcheck disable=SC2016
_mp_files_phpmyadmin() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    app_sh "$app" 'cd "$1" && rm -rf setup examples' "${home}/htdocs.new" < /dev/null || return 1
    app_mkdir "$app" "${home}/shared/tmp" 700 || return 1
    if [[ "$3" == "update" ]]; then
        app_sh "$app" 'cd "$1" && cp -p htdocs/config.inc.php htdocs.new/config.inc.php' "$home" < /dev/null || return 1
        _mp_swap "$app"; return
    fi
    # Its settings and what it remembers (bookmarks, relations, history) are in
    # its own database, opened with that database's user.
    _mp_php_run "$app" "${home}/htdocs.new" '
            umask(0027);
            $q = fn ($v) => var_export($v, true);
            $out = "<?php\n// Written by Cipi (cipi marketplace). An update keeps this file.\n"
                . "\$cfg[\"blowfish_secret\"] = hex2bin(" . $q(bin2hex(random_bytes(32))) . ");\n"
                . "\$i = 1;\n"
                . "\$cfg[\"Servers\"][\$i][\"auth_type\"] = \"cookie\";\n"
                . "\$cfg[\"Servers\"][\$i][\"host\"] = " . $q($host) . ";\n"
                . "\$cfg[\"Servers\"][\$i][\"port\"] = " . $q($port) . ";\n"
                . "\$cfg[\"Servers\"][\$i][\"compress\"] = false;\n"
                . "\$cfg[\"Servers\"][\$i][\"AllowNoPassword\"] = false;\n"
                . "\$cfg[\"Servers\"][\$i][\"AllowRoot\"] = false;\n"
                . "\$cfg[\"Servers\"][\$i][\"controluser\"] = " . $q($user) . ";\n"
                . "\$cfg[\"Servers\"][\$i][\"controlpass\"] = " . $q($pass) . ";\n"
                . "\$cfg[\"Servers\"][\$i][\"pmadb\"] = " . $q($name) . ";\n";
            $sql = file_get_contents("sql/create_tables.sql");
            if ($sql === false) { fwrite(STDERR, "sql/create_tables.sql is not in this release\n"); exit(1); }
            preg_match_all("/CREATE TABLE IF NOT EXISTS `(pma__([a-z_]+))`/", $sql, $m, PREG_SET_ORDER);
            $keys = ["bookmark" => "bookmarktable", "pdf_pages" => "pdf_pages", "table_info" => "table_info", "table_coords" => "table_coords", "column_info" => "column_info", "history" => "history", "relation" => "relation", "tracking" => "tracking", "userconfig" => "userconfig", "recent" => "recent", "favorite" => "favorite", "table_uiprefs" => "table_uiprefs", "users" => "users", "usergroups" => "usergroups", "navigationhiding" => "navigationhiding", "savedsearches" => "savedsearches", "central_columns" => "central_columns", "designer_settings" => "designer_settings", "export_templates" => "export_templates"];
            foreach ($m as [, $table, $short]) { if (isset($keys[$short])) { $out .= "\$cfg[\"Servers\"][\$i][" . $q($keys[$short]) . "] = " . $q($table) . ";\n"; } }
            $out .= "\$cfg[\"TempDir\"] = " . $q($home . "/shared/tmp") . ";\n\$cfg[\"SendErrorReports\"] = \"never\";\n";
            if (file_put_contents("config.inc.php", $out) === false) { exit(1); }
            $sql = preg_replace(["/^CREATE DATABASE.*?;/ms", "/^USE .*?;/m"], "", $sql);
            try {
                mysqli_report(MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT);
                $db = new mysqli($host, $user, $pass, $name, (int) $port);
                $db->multi_query($sql);
                while ($db->more_results()) { $db->next_result(); }
            } catch (Throwable $e) { fwrite(STDERR, $e->getMessage() . "\n"); exit(1); }' || return 1
    # The password in front of it is there before the files are.
    _mp_admin phpmyadmin "$app" || return 1
    _mp_swap "$app"
}

# ── Flarum ───────────────────────────────────────────────────
# Composer makes the project and brings its extensions, and is how it updates.

# shellcheck disable=SC2016
_mp_files_flarum() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    if [[ "$3" == "update" ]]; then
        _mp_composer "$app" "$php" "${home}/htdocs" update --no-dev --prefer-dist --with-all-dependencies || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" flarum migrate || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" flarum cache:clear; return
    fi
    step "Downloading Flarum and its extensions..."
    app_sh "$app" 'cd "$1" && rm -rf htdocs.new htdocs.old' "$home" < /dev/null || return 1
    _mp_composer "$app" "$php" "$home" create-project flarum/flarum htdocs.new --no-dev --prefer-dist --stability=stable || return 1
    success "Flarum"
    step "Database and settings..."
    # Its installer reads a file: one only the app can read, there while it runs.
    _mp_php_run "$app" "${home}/htdocs.new" '
        $v = (string) (new PDO("mysql:host=$host;port=$port;dbname=$name", $user, $pass))->getAttribute(PDO::ATTR_SERVER_VERSION);
        $file = "storage/tmp/cipi-install.json"; touch($file); chmod($file, 0600);
        file_put_contents($file, json_encode([
            "baseUrl" => $url,
            "databaseConfiguration" => ["driver" => stripos($v, "mariadb") !== false ? "mariadb" : "mysql", "host" => $host, "port" => (int) $port, "database" => $name, "username" => $user, "password" => $pass, "prefix" => ""],
            "adminUser" => ["username" => $login, "password" => $password, "email" => $email],
            "settings" => ["forum_title" => parse_url($url, PHP_URL_HOST), "mail_driver" => "log", "mail_from" => "noreply@" . parse_url($url, PHP_URL_HOST)],
        ]));
        exec(escapeshellarg(PHP_BINARY) . " flarum install --file=" . escapeshellarg($file) . " 2>&1", $out, $rc);
        unlink($file);
        if ($rc !== 0) { $fail(implode(PHP_EOL, $out)); }
        chmod("config.php", 0640);' || return 1
    success "config.php, tables, extensions"
    _mp_swap "$app" || return 1
    # What it compiled was compiled in the other folder.
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" flarum cache:clear || return 1
    _mp_cron "$app" "Flarum scheduler" "* * * * * cd ${home}/htdocs && /usr/bin/php${php} flarum schedule:run"
}

# ── FreeScout ────────────────────────────────────────────────
# Its release carries vendor/ with its own corrections in it: nothing to
# install, and nothing Composer should touch. It updates itself.

_mp_files_freescout() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    if [[ "$3" == "update" ]]; then
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" artisan freescout:update --force; return
    fi
    _mp_unpack "$app" 1 || return 1
    step "Database and settings..."
    _mp_php_run "$app" "${home}/htdocs.new" '
        $set = ["APP_URL" => $url, "APP_KEY" => "base64:" . base64_encode(random_bytes(32)), "DB_CONNECTION" => "mysql", "DB_HOST" => $host, "DB_PORT" => $port, "DB_DATABASE" => $name, "DB_USERNAME" => $user, "DB_PASSWORD" => $pass];
        $env = file_get_contents(".env.example");
        foreach ($set as $key => $value) {
            $line = $key . "=\"" . addcslashes($value, "\\\"") . "\"";
            $env = preg_replace_callback("/^" . $key . "=.*$/m", fn () => $line, $env, 1, $n);
            if (! $n) { $env .= PHP_EOL . $line . PHP_EOL; }
        }
        touch(".env"); chmod(".env", 0600);
        if (! file_put_contents(".env", $env)) { exit(1); }
        touch("storage/.installed");' || return 1
    _mp_swap "$app" || return 1
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" artisan migrate --force || return 1
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" artisan storage:link || return 1
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" artisan freescout:clear-cache || return 1
    success ".env, tables"
    # The scheduler fetches the mail and starts the worker that sends it.
    _mp_cron "$app" "FreeScout: mail and queue" "* * * * * /usr/bin/php${php} ${home}/htdocs/artisan schedule:run"
}

# ── Grocy ────────────────────────────────────────────────────
# Everything it knows is in data/, a SQLite file included.

# shellcheck disable=SC2016
_mp_files_grocy() {   # <app> <php> <new|update>
    local app="$1" home="/home/${1}"
    _mp_unpack "$app" "" || return 1
    app_mkdir "$app" "${home}/shared/data" 750 || return 1
    app_sh "$app" 'set -e; cd "$1"; cp -a htdocs.new/data/. shared/data/; rm -rf htdocs.new/data shared/data/viewcache/*
        ln -s "$1/shared/data" htdocs.new/data
        if [[ ! -f shared/data/config.php ]]; then cp htdocs.new/config-dist.php shared/data/config.php; fi' "$home" < /dev/null || return 1
    # Its tables, and admin/admin turned into the administrator, before it answers.
    if [[ "$3" == "new" ]]; then MP_NEW=new MP_DIR="${home}/htdocs.new" _mp_admin grocy "$app" || return 1; _mp_swap "$app"; return; fi
    _mp_swap "$app" || return 1
    _mp_php_run "$app" "${home}/htdocs" "$MP_GROCY_BOOT"
}

# ── Jirafeau ─────────────────────────────────────────────────
# Files and links are outside ~/htdocs. One password, for whoever sends files
# and for /admin.php: an upload form open to everybody is somebody else's disk.

_mp_files_jirafeau() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    app_as "$app" rm -rf -- "${home}/htdocs.new/docker" "${home}/htdocs.new/screenshots" "${home}/htdocs.new/install.php" < /dev/null || return 1
    if [[ "$3" == "update" ]]; then _mp_keep "$app" lib/config.local.php && _mp_swap "$app"; return; fi
    app_mkdir "$app" "${home}/shared/files" 750 || return 1
    MP_NEW=new MP_DIR="${home}/htdocs.new" _mp_admin jirafeau "$app" || return 1
    _mp_swap "$app" || return 1
    _mp_cron "$app" "Jirafeau: files that expired" "15 3 * * * cd ${home}/htdocs && /usr/bin/php${php} admin.php clean_expired && /usr/bin/php${php} admin.php clean_async"
}

# ── Kanboard ─────────────────────────────────────────────────

_mp_files_kanboard() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    app_mkdir "$app" "${home}/shared/data" 750 || return 1
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" config.php && _mp_keep_added "$app" plugins && _mp_swap "$app" || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" cli db:migrate; return
    fi
    step "Database and settings..."
    _mp_php_run "$app" "${home}/htdocs.new" '
        umask(0027);
        $set = ["DATA_DIR" => $home . "/shared/data", "DB_DRIVER" => "mysql", "DB_HOSTNAME" => $host, "DB_PORT" => $port, "DB_NAME" => $name, "DB_USERNAME" => $user, "DB_PASSWORD" => $pass, "ENABLE_URL_REWRITE" => true, "MAIL_FROM" => "noreply@" . parse_url($url, PHP_URL_HOST)];
        $out = "<?php" . PHP_EOL . "// Written by Cipi (cipi marketplace). An update keeps this file; every setting there is: config.default.php" . PHP_EOL;
        foreach ($set as $key => $value) { $out .= "define(" . var_export($key, true) . ", " . var_export($value, true) . ");" . PHP_EOL; }
        if (! file_put_contents("config.php", $out)) { exit(1); }' || return 1
    _mp_run "$app" "${home}/htdocs.new" "/usr/bin/php${php}" cli db:migrate || return 1
    success "config.php, tables"
    # It comes with admin/admin: gone before it answers.
    MP_NEW=new MP_DIR="${home}/htdocs.new" _mp_admin kanboard "$app" || return 1
    _mp_swap "$app" || return 1
    _mp_cron "$app" "Kanboard: reminders and reports" "0 8 * * * cd ${home}/htdocs && /usr/bin/php${php} cli cronjob"
}

# ── Kimai ────────────────────────────────────────────────────

_mp_files_kimai() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" .env config/packages/local.yaml var/data var/plugins var/packages var/invoices var/export var/templates || return 1
    else
        step "Settings..."
        _mp_php_run "$app" "${home}/htdocs.new" '
            $v = (string) (new PDO("mysql:host=$host;port=$port;dbname=$name", $user, $pass))->getAttribute(PDO::ATTR_SERVER_VERSION);
            preg_match("/(\d+\.\d+\.\d+)(-MariaDB)?/i", preg_replace("/^5\.5\.5-/", "", $v), $m);
            $version = ($m[1] ?? "8.0.0") . (isset($m[2]) ? "-MariaDB" : "");
            $h = parse_url($url, PHP_URL_HOST);
            touch(".env"); chmod(".env", 0600);
            if (! file_put_contents(".env", implode(PHP_EOL, [
                "# Written by Cipi (cipi marketplace). An update keeps this file.",
                "APP_ENV=prod",
                "APP_SECRET=" . bin2hex(random_bytes(32)),
                "DATABASE_URL=mysql://" . rawurlencode($user) . ":" . rawurlencode($pass) . "@$host:$port/$name?charset=utf8mb4&serverVersion=$version",
                "DEFAULT_URI=$url",
                "MAILER_FROM=noreply@$h",
                "MAILER_URL=null://null",
                "CORS_ALLOW_ORIGIN=^https?://" . str_replace(".", "[.]", $h) . "\$",
                "",
            ]))) { exit(1); }' || return 1
        success ".env"
    fi
    step "Libraries (Composer)..."
    _mp_composer "$app" "$php" "${home}/htdocs.new" install --no-dev --prefer-dist --optimize-autoloader || return 1
    success "Libraries"
    _mp_swap "$app" || return 1
    step "Database..."
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" bin/console kimai:install --no-interaction || return 1
    success "Tables"
}

# ── Matomo ───────────────────────────────────────────────────

# Matomo inside a script of ours. Before there is a config.ini.php it refuses
# to start, so a new one gets the first lines of it.
# shellcheck disable=SC2016
[[ -z "${MP_MATOMO_BOOT:-}" ]] && readonly MP_MATOMO_BOOT='
    if ($new && ! file_exists("config/config.ini.php")) {
        file_put_contents("config/config.ini.php", "; <?php exit; ?> DO NOT REMOVE THIS LINE" . PHP_EOL . "[General]" . PHP_EOL . "installation_in_progress = 1" . PHP_EOL);
    }
    $_SERVER["HTTP_HOST"] = $_SERVER["SERVER_NAME"] = parse_url($url, PHP_URL_HOST); $_SERVER["REQUEST_URI"] = "/";
    foreach (["PIWIK_INCLUDE_PATH", "PIWIK_USER_PATH", "PIWIK_DOCUMENT_ROOT"] as $const) { define($const, getcwd()); }
    foreach (["PIWIK_ENABLE_DISPATCH", "PIWIK_ENABLE_ERROR_HANDLER", "PIWIK_ENABLE_SESSION_START"] as $const) { define($const, false); }
    require "core/bootstrap.php";
    (new Piwik\Application\Environment("cli"))->init();
    $config = Piwik\Config::getInstance();
    $plugins = Piwik\Plugin\Manager::getInstance();'

# shellcheck disable=SC2016
_mp_files_matomo() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" config/config.ini.php misc/user && _mp_keep_added "$app" plugins misc && _mp_swap "$app" || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" console core:update --yes; return
    fi
    step "Database and settings..."
    # The steps of its web installer.
    MP_NEW=new _mp_php_run "$app" "${home}/htdocs.new" "${MP_MATOMO_BOOT}"'
        $h = parse_url($url, PHP_URL_HOST);
        $config->General["salt"] = Piwik\Common::generateUniqId();
        $config->General["trusted_hosts"] = [$h];
        $config->General["enable_browser_archiving_triggering"] = 0;
        $config->database = ["host" => $host, "port" => $port, "username" => $user, "password" => $pass, "dbname" => $name, "tables_prefix" => "matomo_", "adapter" => "PDO\\MYSQL", "type" => "InnoDB", "schema" => "Mysql"];
        Piwik\Db::createDatabaseObject();
        $config->database["charset"] = Piwik\DbHelper::getDefaultCharset();
        $config->database["collation"] = Piwik\DbHelper::getDefaultCollationForCharset($config->database["charset"]);
        $config->forceSave();
        Piwik\DbHelper::createTables(); Piwik\DbHelper::createAnonymousUser(); Piwik\DbHelper::recordInstallVersion();
        $plugins->loadActivatedPlugins(); $plugins->installLoadedPlugins();
        Piwik\Access::getInstance();
        Piwik\Access::doAsSuperUser(function () use ($login, $password, $email, $h, $url, $fail) {
            $updater = new Piwik\Updater();
            if ($parts = $updater->getComponentUpdates()) {
                $done = $updater->updateComponents($parts);
                if (! empty($done["errors"])) { $fail(implode(PHP_EOL, $done["errors"])); }
            }
            Piwik\Updater::recordComponentSuccessfullyUpdated("core", Piwik\Version::VERSION);
            Piwik\Plugins\UsersManager\API::getInstance()->addUser($login, $password, $email);
            (new Piwik\Plugins\UsersManager\UserUpdater())->setSuperUserAccessWithoutCurrentPassword($login, true);
            Piwik\Plugins\SitesManager\API::getInstance()->addSite($h, $url);
        });
        Piwik\SettingsPiwik::overwritePiwikUrl($url . "/");
        unset($config->General["installation_in_progress"]);
        $config->forceSave();
        chmod("config/config.ini.php", 0640);' || return 1
    app_sh "$app" 'rm -rf "$1"/htdocs.new/tmp/*' "$home" < /dev/null || return 1
    success "config.ini.php, tables, the first website"
    _mp_swap "$app" || return 1
    # The reports are made here every hour, not while somebody waits for a page.
    _mp_cron "$app" "Matomo: reports" "5 * * * * cd ${home}/htdocs && /usr/bin/php${php} console core:archive"
}

# ── MediaWiki ────────────────────────────────────────────────

# One of its maintenance scripts inside a script of ours: what it is given is
# not on a command line, where every account of the server could read it.
# shellcheck disable=SC2016
[[ -z "${MP_WIKI_RUN:-}" ]] && readonly MP_WIKI_RUN='
    $argv = $_SERVER["argv"] = array_merge(["maintenance/run.php"], $with); $argc = $_SERVER["argc"] = count($argv);
    require "maintenance/run.php";'

# shellcheck disable=SC2016
_mp_files_mediawiki() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" LocalSettings.php images && _mp_keep_added "$app" extensions skins && _mp_swap "$app" || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" maintenance/run.php update --quick; return
    fi
    step "Database and settings..."
    _mp_quiet _mp_php_run "$app" "${home}/htdocs.new" '
        $with = ["install", "--server", $url, "--scriptpath", "", "--lang", "en", "--dbtype", "mysql", "--dbserver", "$host:$port", "--dbname", $name, "--dbuser", $user, "--dbpass", $pass,
            "--extensions", "CategoryTree,Cite,CiteThisPage,CodeEditor,ImageMap,InputBox,MultimediaViewer,ParserFunctions,PdfHandler,SyntaxHighlight_GeSHi,TemplateData,VisualEditor,WikiEditor",
            "--pass", $password, parse_url($url, PHP_URL_HOST), $login];'"$MP_WIKI_RUN" || return 1
    _mp_php_run "$app" "${home}/htdocs.new" '
        $more = [
            "", "# Written by Cipi (cipi marketplace). An update keeps this file.",
            "\$wgArticlePath = \"/wiki/\$1\";",
            "\$wgEnableUploads = true;",
            "# Reading is for everybody; writing and new accounts are not, or a public wiki fills with spam.",
            "\$wgGroupPermissions[\"*\"][\"edit\"] = false;",
            "\$wgGroupPermissions[\"*\"][\"createaccount\"] = false;",
            "# Its jobs run from cron.",
            "\$wgJobRunRate = 0;", "",
        ];
        if (! file_put_contents("LocalSettings.php", implode(PHP_EOL, $more), FILE_APPEND)) { exit(1); }
        chmod("LocalSettings.php", 0640);' || return 1
    success "LocalSettings.php, tables"
    _mp_swap "$app" || return 1
    _mp_cron "$app" "MediaWiki jobs" "*/5 * * * * cd ${home}/htdocs && /usr/bin/php${php} maintenance/run.php runJobs --maxtime=240"
}

# ── Moodle ───────────────────────────────────────────────────

# shellcheck disable=SC2016
_mp_files_moodle() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}" dirs
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then
        # Where a plugin can be is written in Moodle itself.
        dirs=$(app_as "$app" cat "${home}/htdocs.new/lib/components.json" < /dev/null | jq -r '.plugintypes[]' 2>/dev/null | grep -E '^public/[a-z0-9_/]+$') || return 1
        # shellcheck disable=SC2086
        _mp_keep "$app" config.php && _mp_keep_added "$app" $dirs && _mp_swap "$app" || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" -d max_input_vars=5000 admin/cli/upgrade.php --non-interactive; return
    fi
    app_mkdir "$app" "${home}/shared/moodledata" 750 || return 1
    # Its forms have more fields than PHP takes as it comes.
    # shellcheck source=/dev/null
    ( source "${CIPI_LIB}/ini.sh"; _ini_set max_input_vars=5000 "--app=${app}" ) > /dev/null || return 1
    step "Database (a few minutes)..."
    _mp_quiet _mp_php_run "$app" "${home}/htdocs.new" '
        $v = (string) (new PDO("mysql:host=$host;port=$port;dbname=$name", $user, $pass))->getAttribute(PDO::ATTR_SERVER_VERSION);
        $h = parse_url($url, PHP_URL_HOST);
        $argv = $_SERVER["argv"] = ["install.php", "--non-interactive", "--agree-license", "--lang=en", "--chmod=0750", "--wwwroot=$url", "--dataroot=$home/shared/moodledata",
            "--dbtype=" . (stripos($v, "mariadb") !== false ? "mariadb" : "mysqli"), "--dbhost=$host", "--dbport=$port", "--dbname=$name", "--dbuser=$user", "--dbpass=$pass",
            "--fullname=$h", "--shortname=Moodle", "--adminuser=$login", "--adminpass=$password", "--adminemail=$email", "--supportemail=$email", "--noreplyemail=noreply@$h"];
        $argc = $_SERVER["argc"] = count($argv);
        require "admin/cli/install.php";' || return 1
    _mp_php_run "$app" "${home}/htdocs.new" '
        $c = file_get_contents("config.php");
        $c = str_replace("require_once(__DIR__", "\$CFG->routerconfigured = true;" . PHP_EOL . PHP_EOL . "require_once(__DIR__", $c, $n);
        if (! $n || ! file_put_contents("config.php", $c)) { $fail("config.php is not as expected"); }
        chmod("config.php", 0640);' || return 1
    success "config.php, tables"
    _mp_swap "$app" || return 1
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" -d max_input_vars=5000 admin/cli/purge_caches.php || return 1
    _mp_cron "$app" "Moodle cron" "* * * * * /usr/bin/php${php} -d max_input_vars=5000 ${home}/htdocs/admin/cli/cron.php"
}

# ── osTicket ─────────────────────────────────────────────────

_mp_files_osticket() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}" out
    _mp_unpack "$app" upload || return 1
    if [[ "$3" == "update" ]]; then
        app_as "$app" rm -rf -- "${home}/htdocs.new/setup" < /dev/null || return 1
        _mp_keep "$app" include/ost-config.php && _mp_keep_added "$app" include/plugins include/i18n && _mp_swap "$app" || return 1
        out=$(_mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" manage.php upgrade 2>&1) && return 0
        # Not every version changes the database.
        [[ "$out" == *"No upgrade is pending"* ]] && return 0
        printf '%s\n' "$out" >&2; return 1
    fi
    step "Database and settings..."
    # Its web installer, without the web.
    _mp_php_run "$app" "${home}/htdocs.new/setup" '
        $h = parse_url($url, PHP_URL_HOST);
        $_SERVER["HTTP_HOST"] = $_SERVER["SERVER_NAME"] = $h; $_SERVER["REMOTE_ADDR"] = "127.0.0.1"; $_SERVER["REQUEST_URI"] = "/setup/install.php";
        define("ROOT_PATH", "/");
        $file = "../include/ost-config.php";
        if (! copy("../include/ost-sampleconfig.php", $file)) { exit(1); }
        $support = "support@" . $h;
        // Before its own files are read: they use names like these too.
        $answers = [
            "name" => $h, "email" => $support === $email ? "helpdesk@" . $h : $support, "helpdesk_url" => $url . "/", "lang_id" => "en_US", "timezone" => "UTC",
            "fname" => $person, "lname" => "osTicket", "admin_email" => $email, "username" => "helpdesk", "passwd" => $password, "passwd2" => $password,
            "prefix" => "ost_", "dbhost" => $host . ":" . $port, "dbname" => $name, "dbuser" => $user, "dbpass" => $pass,
        ];
        require "setup.inc.php";
        require_once INC_DIR . "class.installer.php";
        $installer = new Installer($file = "../include/ost-config.php");
        if (! $installer->install($answers)) { $fail(implode(PHP_EOL, array_filter($installer->getErrors()))); }
        chmod($file, 0440);' || return 1
    app_as "$app" rm -rf -- "${home}/htdocs.new/setup" < /dev/null || return 1
    success "ost-config.php, tables"
    _mp_swap "$app" || return 1
    _mp_cron "$app" "osTicket: mail and overdue tickets" "*/5 * * * * /usr/bin/php${php} ${home}/htdocs/api/cron.php"
}

# ── PHP Server Monitor ───────────────────────────────────────
# Its last release is of 2020, for PHP 7. The branch it is developed on runs on
# PHP 8, and is what is installed until there is a release from it. The
# libraries it pins have known vulnerabilities: they are taken at the versions
# that close them.

# shellcheck disable=SC2016
[[ -z "${MP_PSM_BOOT:-}" ]] && readonly MP_PSM_BOOT='
    define("PSM_INSTALL", true); $_SERVER["HTTP_HOST"] = parse_url($url, PHP_URL_HOST); $_SERVER["REQUEST_URI"] = "/";
    require "src/bootstrap.php";
    if (! $db->status()) { $fail("PHP Server Monitor cannot open its database"); }
    $installer = new psm\Util\Install\Installer($db);'

# shellcheck disable=SC2016
_mp_files_phpservermon() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    app_sh "$app" 'cd "$1" && rm -rf install.php composer.phar dev docs ./*.sh Vagrantfile provision.yaml' "${home}/htdocs.new" < /dev/null || return 1
    step "Libraries (Composer)..."
    _mp_php_run "$app" "${home}/htdocs.new" '
        $c = json_decode((string) file_get_contents("composer.json"), true) ?: $fail("composer.json is not as expected");
        foreach ($c["require"] as $library => $version) {
            if (str_starts_with($version, "6.4")) { $c["require"][$library] = "6.4.*"; }
        }
        $c["require"]["phpmailer/phpmailer"] = "^7.1";
        // With git: GitLab counts the archives an address asks for.
        $c["config"]["preferred-install"] = ["viharm/*" => "source", "*" => "dist"];
        if (! file_put_contents("composer.json", json_encode($c, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES))) { exit(1); }' || return 1
    _mp_composer "$app" "$php" "${home}/htdocs.new" update --no-dev --optimize-autoloader || return 1
    success "Libraries"
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" config.php && _mp_swap "$app" || return 1
        _mp_quiet _mp_php_run "$app" "${home}/htdocs" "$MP_PSM_BOOT"'
            $from = $db->selectRow(PSM_DB_PREFIX . "config", ["key" => "version"], ["value"])["value"];
            if (version_compare($from, PSM_VERSION, "<")) { $installer->upgrade($from, PSM_VERSION); }'; return
    fi
    step "Database and settings..."
    _mp_quiet _mp_php_run "$app" "${home}/htdocs.new" '
        umask(0027);
        $set = ["PSM_DB_PREFIX" => "psm_", "PSM_DB_USER" => $user, "PSM_DB_PASS" => $pass, "PSM_DB_NAME" => $name, "PSM_DB_HOST" => $host, "PSM_DB_PORT" => $port, "PSM_BASE_URL" => $url,
            "PSM_WEBCRON_KEY" => "", "PSM_WEBCRON_ENABLE_IP_WHITELIST" => true, "PSM_PUBLIC" => false, "PSM_UPTIME_ARCHIVE" => "monthly"];
        $out = "<?php" . PHP_EOL . "// Written by Cipi (cipi marketplace). An update keeps this file; every setting there is: config.php.sample" . PHP_EOL;
        foreach ($set as $key => $value) { $out .= "define(" . var_export($key, true) . ", " . var_export($value, true) . ");" . PHP_EOL; }
        if (! file_put_contents("config.php", $out)) { exit(1); }
        '"$MP_PSM_BOOT"'
        $installer->install();
        // The two servers of others it watches as an example; and it asks nobody whether there is a new version: Cipi does.
        $db->query("DELETE FROM " . PSM_DB_PREFIX . "servers"); $db->query("DELETE FROM " . PSM_DB_PREFIX . "users_servers");
        foreach (["show_update" => "0", "email_from_email" => "noreply@" . parse_url($url, PHP_URL_HOST)] as $key => $value) { $db->save(PSM_DB_PREFIX . "config", ["value" => $value], ["key" => $key]); }
        $db->save(PSM_DB_PREFIX . "users", ["user_name" => $login, "name" => $person, "password" => "", "email" => $email, "level" => PSM_USER_ADMIN, "mobile" => "", "pushover_key" => "", "pushover_device" => "",
            "webhook_url" => "", "webhook_json" => "", "telegram_id" => "", "discord" => "", "jabber" => ""]);' || return 1
    success "config.php, tables"
    _mp_swap "$app" || return 1
    _mp_cron "$app" "PHP Server Monitor: checks" "*/5 * * * * cd ${home}/htdocs && /usr/bin/php${php} cron/status.cron.php"
}

# ── phpMyFAQ ─────────────────────────────────────────────────

# phpMyFAQ inside a script of ours.
# shellcheck disable=SC2016
[[ -z "${MP_FAQ_BOOT:-}" ]] && readonly MP_FAQ_BOOT='
    $_SERVER["HTTP_HOST"] = $_SERVER["SERVER_NAME"] = parse_url($url, PHP_URL_HOST); $_SERVER["REQUEST_URI"] = "/";
    define("PMF_ROOT_DIR", getcwd()); define("IS_VALID_PHPMYFAQ", true);
    require "src/Bootstrap.php";
    $faq = phpMyFAQ\Configuration::getConfigurationInstance();'

# shellcheck disable=SC2016
_mp_files_phpmyfaq() {   # <app> <php> <new|update>
    local app="$1" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "new" ]]; then
        step "Database and settings..."
        # The steps of its web installer. It reads the form it is sent, and
        # there is none here: the answers are handed to it in its place.
        _mp_quiet _mp_php_run "$app" "${home}/htdocs.new" '
            umask(0027);
            $h = parse_url($url, PHP_URL_HOST);
            $_SERVER["HTTP_HOST"] = $_SERVER["SERVER_NAME"] = $h; $_SERVER["REQUEST_URI"] = $_SERVER["SCRIPT_NAME"] = "/setup/index.php";
            $GLOBALS["cipi"] = ["sql_server" => $host, "sql_user" => $user, "sql_password" => $pass, "language" => "en", "realname" => $person, "email" => $email, "permLevel" => "basic"];
            eval("namespace phpMyFAQ; function filter_input(\$t, \$n, \$f = FILTER_DEFAULT, \$o = 0) { return isset(\$GLOBALS[\"cipi\"][\$n]) ? filter_var(\$GLOBALS[\"cipi\"][\$n], \$f, \$o) : null; }");
            define("PMF_ROOT_DIR", getcwd()); define("PMF_TRANSLATION_DIR", PMF_ROOT_DIR . "/translations");
            require "src/libs/autoload.php"; require "src/constants.php"; require "content/core/config/constants.php"; require "content/core/config/constants_elasticsearch.php";
            $loader = new Composer\Autoload\ClassLoader(); $loader->addPsr4("phpMyFAQ\\", PMF_SRC_DIR . "/phpMyFAQ"); $loader->register();
            phpMyFAQ\Strings::init("en");
            try {
                (new phpMyFAQ\Setup\Installer(new phpMyFAQ\System()))->startInstall(["dbType" => "pdo_mysql", "dbPort" => (int) $port, "dbDatabaseName" => $name,
                    "loginname" => $login, "password" => $password, "password_retyped" => $password, "mainUrl" => $url . "/"]);
            } catch (Throwable $e) { $fail($e->getMessage()); }' || return 1
        # It looks for the file of a session where PHP keeps them, and an app
        # here may not look there: its sessions are in a folder of its own.
        app_mkdir "$app" "${home}/shared/sessions" 700 || return 1
        _mp_php_run "$app" "${home}/htdocs.new" '
            $file = "content/core/config/constants.php"; $line = "const PMF_SESSION_SAVE_PATH = ";
            $c = str_replace($line . "\x27\x27;", $line . var_export($home . "/shared/sessions", true) . ";", (string) file_get_contents($file), $n);
            if (! $n || ! file_put_contents($file, $c)) { $fail($file . " is not as expected"); }' || return 1
        success "Settings, tables"
    else
        _mp_keep "$app" content || return 1
    fi
    app_as "$app" rm -rf -- "${home}/htdocs.new/setup" "${home}/htdocs.new/update" < /dev/null || return 1
    _mp_swap "$app" || return 1
    if [[ "$3" == "new" ]]; then _mp_cron "$app" "phpMyFAQ: old sessions" "40 3 * * * find ${home}/shared/sessions -type f -mmin +1440 -delete"; return; fi
    _mp_quiet _mp_php_run "$app" "${home}/htdocs" "$MP_FAQ_BOOT"'
        $update = new phpMyFAQ\Setup\Update(new phpMyFAQ\System(), $faq);
        $update->setVersion($faq->getVersion());
        try { if (! $update->applyUpdates()) { $fail("phpMyFAQ did not update its tables"); } } catch (Throwable $e) { $fail($e->getMessage()); }'
}

# ── PrivateBin ───────────────────────────────────────────────
# What people paste is encrypted in their browser: here there are only the
# encrypted texts, outside ~/htdocs, and nobody who administers them.

# shellcheck disable=SC2016
_mp_files_privatebin() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then _mp_keep "$app" cfg/conf.php && _mp_swap "$app"; return; fi
    app_mkdir "$app" "${home}/shared/data" 750 || return 1
    _mp_php_run "$app" "${home}/htdocs.new" '
        umask(0027);
        $conf = file_get_contents("cfg/conf.sample.php");
        $conf = str_replace("dir = PATH \"data\"", "dir = \"$home/shared/data\"", $conf, $n);
        if (! $n || ! file_put_contents("cfg/conf.php", $conf)) { $fail("cfg/conf.sample.php is not as expected"); }' || return 1
    _mp_swap "$app" || return 1
    _mp_cron "$app" "PrivateBin: texts that expired" "25 3 * * * cd ${home}/htdocs && /usr/bin/php${php} bin/administration --purge"
}

# ── Roundcube ────────────────────────────────────────────────

# "imap.example.com" or "imap.example.com:143" as Roundcube reads it: TLS from
# the first byte on the ports made for it, STARTTLS on the others. Never neither.
_mp_mail_url() {   # <host[:port]> <the port when there is none> <ports that open with STARTTLS>
    local host="${1%%:*}" port="$2" scheme="ssl"
    [[ "$1" != *:* ]] || port="${1##*:}"
    [[ " $3 " != *" ${port} "* ]] || scheme="tls"
    printf '%s://%s:%s' "$scheme" "$host" "$port"
}

_mp_files_roundcube() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    if [[ "$3" == "update" ]]; then
        _mp_keep "$app" config/config.inc.php && _mp_keep_added "$app" plugins skins && _mp_swap "$app" || return 1
        _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" bin/updatedb.sh --package=roundcube --dir=SQL; return
    fi
    step "Database and settings..."
    _mp_php_run "$app" "${home}/htdocs.new" '
        umask(0027);
        $set = [
            "db_dsnw" => "mysql://" . rawurlencode($user) . ":" . rawurlencode($pass) . "@$host:$port/$name",
            "imap_host" => $imap, "smtp_host" => $smtp, "smtp_user" => "%u", "smtp_pass" => "%p",
            "des_key" => substr(strtr(base64_encode(random_bytes(24)), "+/", "-_"), 0, 24),
            "plugins" => ["archive", "zipdownload"], "skin" => "elastic", "enable_installer" => false,
        ];
        $out = "<?php" . PHP_EOL . "// Written by Cipi (cipi marketplace). An update keeps this file; every setting there is: defaults.inc.php" . PHP_EOL . "\$config = [];" . PHP_EOL;
        foreach ($set as $key => $value) { $out .= "\$config[" . var_export($key, true) . "] = " . var_export($value, true) . ";" . PHP_EOL; }
        if (! file_put_contents("config/config.inc.php", $out)) { exit(1); }' || return 1
    _mp_run "$app" "${home}/htdocs.new" "/usr/bin/php${php}" bin/initdb.sh --dir=SQL || return 1
    success "config.inc.php, tables"
    _mp_swap "$app" || return 1
    _mp_cron "$app" "Roundcube: what is deleted for good" "20 3 * * * cd ${home}/htdocs && /usr/bin/php${php} bin/cleandb.sh"
}

# ── Shlink ───────────────────────────────────────────────────
# Its release is built for one version of PHP. It has no pages of its own: an
# API, and an API key to use it with.

# shellcheck disable=SC2016
_mp_files_shlink() {   # <app> <php> <new|update>
    local app="$1" php="$2" home="/home/${1}"
    _mp_unpack "$app" "shlink${MP_VERSION}_php${php}_dist" || return 1
    if [[ "$3" == "update" ]]; then _mp_keep "$app" config/params data/temp-geolite || return 1
    else
        step "Settings..."
        _mp_php_run "$app" "${home}/htdocs.new" '
            umask(0027);
            $v = (string) (new PDO("mysql:host=$host;port=$port;dbname=$name", $user, $pass))->getAttribute(PDO::ATTR_SERVER_VERSION);
            $set = ["DEFAULT_DOMAIN" => parse_url($url, PHP_URL_HOST), "IS_HTTPS_ENABLED" => false, "DB_DRIVER" => stripos($v, "mariadb") !== false ? "maria" : "mysql",
                "DB_HOST" => $host, "DB_PORT" => $port, "DB_NAME" => $name, "DB_USER" => $user, "DB_PASSWORD" => $pass, "TIMEZONE" => "UTC"];
            $out = "<?php" . PHP_EOL . "// Written by Cipi (cipi marketplace). An update keeps this file; every option: https://getshlink.org/documentation/" . PHP_EOL . "return " . var_export($set, true) . ";" . PHP_EOL;
            if (! file_put_contents("config/params/generated_config.php", $out)) { exit(1); }' || return 1
    fi
    _mp_swap "$app" || return 1
    step "Database..."
    _mp_run "$app" "${home}/htdocs" "/usr/bin/php${php}" vendor/bin/shlink-installer init --skip-download-geolite --clear-db-cache --no-interaction || return 1
    success "Tables"
}

# ── Tiny File Manager ────────────────────────────────────────
# One PHP file. What it manages is ~/shared/files, which nginx does not serve:
# a script uploaded there is a file, not a page.

_mp_files_tinyfilemanager() {   # <app> <php> <new|update>
    local app="$1" home="/home/${1}"
    _mp_unpack "$app" 1 || return 1
    # shellcheck disable=SC2016
    app_sh "$app" 'set -e; cd "$1"; mv tinyfilemanager.php index.php; rm -rf Dockerfile screenshot.gif' "${home}/htdocs.new" < /dev/null || return 1
    if [[ "$3" == "update" ]]; then _mp_keep "$app" config.php && _mp_swap "$app"; return; fi
    app_mkdir "$app" "${home}/shared/files" 750 || return 1
    MP_NEW=new MP_DIR="${home}/htdocs.new" _mp_admin tinyfilemanager "$app" || return 1
    _mp_swap "$app"
}

# ── Which version is there ───────────────────────────────────

# shellcheck disable=SC2016
_mp_files_version() {   # <id> <app>
    local file expr='s/.*[^0-9.]\([0-9]\{1,\}\.[0-9.]*[0-9]\).*/\1/p' line
    case "$1" in
        phpmyadmin) app_sh "$2" 'ls "$1" 2>/dev/null | sed -n "s/^RELEASE-DATE-//p" | head -1' "/home/${2}/htdocs" < /dev/null || true; return 0 ;;
        flarum)     file="vendor/flarum/core/src/Foundation/Application.php"; line="const VERSION" ;;
        freescout)  file="config/app.php"; line="'version'" ;;
        grocy)      file="version.json"; line='"Version"' ;;
        kanboard)   file="ChangeLog"; line="^Version " ;;
        kimai)      file="src/Constants.php"; line="const VERSION " ;;
        matomo)     file="core/Version.php"; line="const VERSION" ;;
        osticket)   file="bootstrap.php"; line="'THIS_VERSION'" ;;
        jirafeau)   file="lib/settings.php"; line="'JIRAFEAU_VERSION'" ;;
        mediawiki)  file="includes/Defines.php"; line="'MW_VERSION'" ;;
        moodle)     file="public/version.php"; line="^\$release"; expr="s/^[^']*'\\([0-9][0-9.]*\\).*/\\1/p" ;;
        phpservermon) file="src/includes/psmconfig.inc.php"; line="'PSM_VERSION'" ;;
        privatebin) file="lib/Controller.php"; line="const VERSION " ;;
        tinyfilemanager) file="index.php"; line="'VERSION'" ;;
        phpmyfaq)
            app_sh "$2" 'sed -n "s/.*VERSION_\(MAJOR\|MINOR\|PATCH_LEVEL\) *= *\([0-9]*\);.*/\2/p" "$1" 2>/dev/null | head -3 | paste -sd.' "/home/${2}/htdocs/src/phpMyFAQ/System.php" < /dev/null || true
            return 0 ;;
        shlink)
            app_sh "$2" 'cd "$1" && "$2" bin/cli --version 2>/dev/null | sed -n "s/^Shlink //p"' "/home/${2}/htdocs" "/usr/bin/php$(app_get "$2" php)" < /dev/null || true
            return 0 ;;
        roundcube)  file="program/include/iniset.php"; line="'RCMAIL_VERSION'" ;;
        snappymail) file="index.php"; line="define('APP_VERSION'" ;;
        *) return 0 ;;
    esac
    app_sh "$2" 'grep -m1 -e "$2" "$1" 2>/dev/null | sed -n "$3"' "/home/${2}/htdocs/${file}" "$line" "$expr" < /dev/null || true
}
