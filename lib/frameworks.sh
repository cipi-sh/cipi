#!/bin/bash
#############################################
# Cipi — WordPress and Symfony apps, deployed in releases
#
#   cipi app create --wordpress     (or --framework=wordpress)
#   cipi app create --symfony       (or --framework=symfony)
#
# The same zero-downtime deploy as a Laravel app: Deployer checks the commit
# out into releases/<n>, links what has to outlive a release from shared/,
# installs and builds there, and `current` moves to it in one step — nginx
# and PHP-FPM follow `current` through $realpath_root, so a request is served
# by the old release or by the new one, never by half of each. A deploy that
# fails leaves `current` where it was; `cipi deploy <app> --rollback` moves it
# back one release.
#
# In apps.json the app is a custom app (no artisan, no queue worker, no
# scheduler of Laravel's) with "framework": "wordpress" | "symfony" — so
# everything Laravel-only refuses it as it refuses a custom app — and, like a
# Node app, a Git webhook of its own (cipi-webhook.php) instead of cipi/agent.
#
# shared/.env is the app's environment in every kind of app, and here too: it
# is what `cipi app env <app>` and the panel's .env editor change, what the
# backups and `cipi sync` carry.
#   WordPress  Cipi's wp-config.php (shared/, linked into each release) reads
#              it; Bedrock (--docroot=web) and Radicle (--docroot=public)
#              read it themselves, as .env.
#              Uploads: shared/wp-content/uploads (Bedrock: web/app/uploads,
#              Radicle: public/content/uploads). Radicle's Acorn keeps its
#              logs and sessions in shared/storage; its caches are the
#              release's own.
#   Symfony    linked into each release as .env.local, read after the .env
#              committed in the repository. var/log and var/sessions are
#              shared; var/cache is each release's own, warmed before the
#              release goes live.
#############################################

# The receiver of the Git webhook (lib/cipi-webhook.php): run by the app's
# own pool, which may read it there (open_basedir, _create_fpm_pool).
[[ -z "${CIPI_WEBHOOK_PHP:-}" ]] && readonly CIPI_WEBHOOK_PHP="/usr/local/share/cipi/webhook.php"

fw_label() {   # <wordpress|symfony>
    case "${1:-}" in
        wordpress) echo "WordPress" ;;
        symfony)   echo "Symfony" ;;
        *)         echo "${1:-}" ;;
    esac
}

# How a WordPress app is laid out, told by its docroot:
#   classic  WordPress at the root of the repository, Cipi's wp-config.php;
#   bedrock  (roots.io) served from web/, WordPress in web/wp, the content in
#            web/app, the configuration in config/ reads .env;
#   radicle  (roots.io) served from public/, WordPress in public/wp, the
#            content in public/content, the configuration in bedrock/ reads
#            .env; Acorn (Laravel's components) keeps its files in storage/.
fw_wp_layout() {   # <docroot>
    case "${1:-}" in
        web)    echo "bedrock" ;;
        public) echo "radicle" ;;
        *)      echo "classic" ;;
    esac
}

fw_wp_layout_label() {   # <docroot>
    case "$(fw_wp_layout "${1:-}")" in
        bedrock) echo "Bedrock" ;;
        radicle) echo "Radicle" ;;
        *)       echo "" ;;
    esac
}

# Bedrock and Radicle: WordPress in <docroot>/wp, configured by the .env at
# the root of the release — no wp-config.php of Cipi's.
fw_wp_reads_dotenv() {   # <docroot>
    [[ "$(fw_wp_layout "${1:-}")" != "classic" ]]
}

# WordPress itself, relative to the release ("" for its root).
fw_wp_core_dir() {   # <docroot>
    case "$(fw_wp_layout "${1:-}")" in
        bedrock) echo "web/wp" ;;
        radicle) echo "public/wp" ;;
        *)       echo "${1:-}" ;;
    esac
}

# The content folder (plugins, themes, uploads), relative to the release.
fw_wp_content_dir() {   # <docroot>
    case "$(fw_wp_layout "${1:-}")" in
        bedrock) echo "web/app" ;;
        radicle) echo "public/content" ;;
        *)       echo "${1:+${1}/}wp-content" ;;
    esac
}

# The docroot a new app gets when none is given, inside the release.
fw_default_docroot() {   # <framework>
    case "${1:-}" in
        symfony) echo "public" ;;
        *)       echo "" ;;
    esac
}

# Directories of shared/ that every release links, relative to the release.
fw_shared_dirs() {   # <framework> <docroot>
    case "${1:-}" in
        wordpress)
            echo "$(fw_wp_content_dir "${2:-}")/uploads"
            # Acorn: the logs and the sessions outlive a release. Not
            # storage/framework/cache: its files name the release's own paths.
            if [[ "$(fw_wp_layout "${2:-}")" == "radicle" ]]; then
                printf '%s\n' storage/logs storage/framework/sessions
            fi ;;
        symfony)
            printf '%s\n' var/log var/sessions ;;
    esac
}

# The folders of shared/, made at create (as the app user, under ~/shared).
fw_make_shared_dirs() {   # <app> <framework> <docroot>
    local app="$1" fw="$2" docroot="$3" d
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        app_mkdir "$app" "/home/${app}/shared/${d}"
    done < <(fw_shared_dirs "$fw" "$docroot")
}

# 64 letters and digits: nothing a .env, a PHP string or a shell could read
# as its own (generate_password, lib/common.sh).
_fw_secret() { generate_password 64; }

# shared/.env of a WordPress app.
#   <app> <url host> <env label> <docroot> <db name> <db password> [db port] [php] [branch] [db user] [db host]
fw_wordpress_env() {
    local app="$1" host="$2" env_label="$3" docroot="$4" db="$5" pass="$6" port="${7:-3306}" php="${8:-}" branch="${9:-}"
    # A database elsewhere (lib/app-db.sh) has a user and a host of its own.
    local db_user="${10:-$db}" db_host="${11:-127.0.0.1}"
    [[ -n "$port" ]] || port=3306
    local wp_env="$env_label" siteurl="https://${host}" k
    # WordPress knows four environment types; anything else is production to it.
    case "$wp_env" in local|development|staging|production) ;; *) wp_env="production" ;; esac
    fw_wp_reads_dotenv "$docroot" && siteurl="https://${host}/wp"
    cat <<ENV
# ${app} — WordPress. Cipi links this file into every release: its
# wp-config.php reads it$(fw_wp_reads_dotenv "$docroot" && printf ' (%s reads it as .env)' "$(fw_wp_layout_label "$docroot")").
# Change it with: sudo cipi app env ${app}
WP_ENV=${wp_env}
WP_ENVIRONMENT_TYPE=${wp_env}
WP_HOME=https://${host}
WP_SITEURL=${siteurl}

DB_NAME=${db}
DB_USER=${db_user}
DB_PASSWORD=${pass}
DB_HOST=${db_host}:${port}
DB_PREFIX=wp_

ENV
    for k in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
        printf '%s=%s\n' "$k" "$(_fw_secret)"
    done
    cat <<ENV

# The code comes from Git: a release is replaced whole at the next deploy, so
# plugins, themes and WordPress itself are not installed or updated from
# wp-admin. Commit them (or require them with Composer) and deploy.
DISALLOW_FILE_MODS=true
AUTOMATIC_UPDATER_DISABLED=true
# WordPress's cron runs every minute from the app's crontab, not on page views.
DISABLE_WP_CRON=true

# Errors: not shown to visitors, not written to wp-content/debug.log. To look
# into a problem: WP_DEBUG=true with WP_DEBUG_LOG=true, and DISPLAY left false.
# wp-content/debug.log is the release's and goes at the next deploy; to keep
# the log, name a file: WP_DEBUG_LOG=/home/${app}/logs/wordpress.log
# Either way it is read with: sudo cipi app logs ${app} --type=wordpress
WP_DEBUG=false
WP_DEBUG_LOG=false
WP_DEBUG_DISPLAY=false

CIPI_APP_USER=${app}
CIPI_PHP_VERSION=${php}
CIPI_DEPLOY_BRANCH=${branch}
CIPI_ENV=${env_label}
ENV
}

# The version of the database server, as Doctrine wants it in DATABASE_URL
# (serverVersion): "11.4.5-MariaDB", "8.4.3" for MySQL, "17" for PostgreSQL.
# With it Doctrine does not have to connect to learn what it is talking to —
# the cache is warmed, at a deploy, without a query. Nothing when it cannot
# be read: Doctrine then asks the server.
fw_db_server_version() {   # <mariadb|pgsql>
    local out v
    case "${1:-}" in
        mariadb)
            out=$( (mariadbd --version || mysqld --version) 2>/dev/null | head -n 1) || true
            v=$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<< "$out" | head -n 1) || true
            [[ -n "$v" ]] || return 0
            if grep -qi 'mariadb' <<< "$out"; then printf '%s-MariaDB' "$v"; else printf '%s' "$v"; fi ;;
        pgsql)
            out=$(psql --version 2>/dev/null | head -n 1) || true
            v=$(grep -oE '[0-9]+' <<< "${out#*)}" | head -n 1) || true
            [[ -n "$v" ]] && printf '%s' "$v" ;;
    esac
    return 0
}

# shared/.env of a Symfony app (.env.local in each release): what a Laravel
# app's first .env has, under the names Symfony's own recipes read.
#   <app> <url host> <env label> <engine> <db name> <db password> [php] [branch]
#   [valkey port] [valkey password] [database server version] [DATABASE_URL]
# DATABASE_URL, given: SQLite or a database elsewhere (lib/app-db.sh).
# Without a database (--no-db): no DATABASE_URL and no Messenger transport.
# Without a Valkey on the server: no REDIS_* lines.
fw_symfony_env() {
    local app="$1" host="$2" env_label="$3" engine="${4:-}" db="${5:-}" pass="${6:-}" php="${7:-}" branch="${8:-}"
    local vport="${9:-}" vpass="${10:-}" sv="${11:-}" url="${12:-}" q="" made="The database made with the app"
    [[ -z "$url" ]] || made="The app's database: $([[ "$url" == sqlite:* ]] && echo "SQLite, a file in ~/shared" || echo "not on this server")"
    [[ -n "$sv" ]] && q="serverVersion=${sv}&"
    if [[ -n "$db" ]]; then
        case "$engine" in
            mariadb) url="mysql://${db}:${pass}@127.0.0.1:3306/${db}?${q}charset=utf8mb4" ;;
            pgsql)   url="postgresql://${db}:${pass}@127.0.0.1:5432/${db}?${q}charset=utf8" ;;
        esac
    fi
    cat <<ENV
# ${app} — Symfony. Cipi links this file into every release as .env.local:
# it is read after the .env of the repository, and its values win.
# Change it with: sudo cipi app env ${app}
APP_ENV=prod
APP_DEBUG=0
APP_SECRET=$(_fw_secret)
DEFAULT_URI=https://${host}
ENV
    if [[ -n "$url" ]]; then
        cat <<ENV

# ${made} (doctrine/doctrine-bundle reads this).
DATABASE_URL="${url}"

# Messenger: messages wait in that database — the doctrine transport, which
# makes its table at the first message. A worker consumes them:
#   sudo cipi worker add ${app} --queue=async
MESSENGER_TRANSPORT_DSN=doctrine://default
ENV
    else
        cat <<ENV

# No database was made with the app: set DATABASE_URL to use one.
# DATABASE_URL=
ENV
    fi
    if [[ -n "$vport" && -n "$vpass" ]]; then
        cat <<ENV

# Valkey (Redis protocol)$([[ "$vport" != "6379" ]] && printf ' — an instance of this app alone'). REDIS_URL is what
# Symfony's cache, sessions, lock and Messenger take: %env(REDIS_URL)%.
REDIS_HOST=127.0.0.1
REDIS_PASSWORD=${vpass}
REDIS_PORT=${vport}
REDIS_URL=redis://\${REDIS_PASSWORD}@\${REDIS_HOST}:\${REDIS_PORT}
ENV
    fi
    cat <<ENV

# Mail: nothing is sent until a real transport is set here
# (smtp://user:pass@smtp.example.com:587).
MAILER_DSN=null://null

CIPI_APP_USER=${app}
CIPI_PHP_VERSION=${php}
CIPI_DEPLOY_BRANCH=${branch}
CIPI_ENV=${env_label}
ENV
}

# shared/wp-config.php: WordPress's configuration, the values from the .env
# next to it. Linked into every release in place of any wp-config.php the
# repository has. Not for Bedrock, whose own web/wp-config.php is in Git.
fw_wordpress_config() {   # <app> <docroot>
    local app="$1" docroot="$2" abspath envfile
    abspath="/home/${app}/current/${docroot:+${docroot}/}"
    envfile="/home/${app}/shared/.env"
    # The .env is next to this file — where PHP finds it, since it resolves
    # the release's link to shared/. WP-CLI does not load this file: it reads
    # its text and puts a path of its own where __DIR__ is, so the .env is
    # also named in full.
    sed "s|__CIPI_ENV_FILE__|${envfile}|" <<'PHP'
<?php
/**
 * WordPress configuration — written by Cipi.
 *
 * This file is linked into every release as wp-config.php; the values are in
 * the .env next to it (sudo cipi app env <app>), so it can stay as it is. A
 * wp-config.php in the repository is replaced by this one at every deploy.
 */

$cipi_env = (static function (string $file): array {
    $vars = [];
    if (!is_readable($file)) {
        return $vars;
    }
    foreach (file($file, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        $line = trim($line);
        if ($line === '' || $line[0] === '#') {
            continue;
        }
        if (strncmp($line, 'export ', 7) === 0) {
            $line = ltrim(substr($line, 7));
        }
        $eq = strpos($line, '=');
        if ($eq === false) {
            continue;
        }
        $key = rtrim(substr($line, 0, $eq));
        $value = ltrim(substr($line, $eq + 1));
        if (!preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $key)) {
            continue;
        }
        // "quoted" or 'quoted' up to the closing quote (what follows it, a
        // comment, is not the value); unquoted up to a " #" comment.
        $quote = $value[0] ?? '';
        if ($quote === '"' || $quote === "'") {
            $end = strpos($value, $quote, 1);
            $value = $end === false ? substr($value, 1) : substr($value, 1, $end - 1);
        } elseif (($hash = strpos($value, ' #')) !== false) {
            $value = rtrim(substr($value, 0, $hash));
        }
        $vars[$key] = $value;
    }
    return $vars;
})(is_readable(__DIR__ . '/.env') ? __DIR__ . '/.env' : '__CIPI_ENV_FILE__');

foreach ([
    'DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST', 'DB_CHARSET', 'DB_COLLATE',
    'AUTH_KEY', 'SECURE_AUTH_KEY', 'LOGGED_IN_KEY', 'NONCE_KEY',
    'AUTH_SALT', 'SECURE_AUTH_SALT', 'LOGGED_IN_SALT', 'NONCE_SALT',
    'WP_HOME', 'WP_SITEURL', 'WP_ENVIRONMENT_TYPE', 'WP_MEMORY_LIMIT', 'WP_MAX_MEMORY_LIMIT',
] as $cipi_key) {
    if (isset($cipi_env[$cipi_key]) && $cipi_env[$cipi_key] !== '' && !defined($cipi_key)) {
        define($cipi_key, $cipi_env[$cipi_key]);
    }
}
// WP_DEBUG_LOG is true, false, or the file to write: a path keeps the log
// across deploys (wp-content/debug.log is the release's, and goes with it).
if (isset($cipi_env['WP_DEBUG_LOG']) && ($cipi_env['WP_DEBUG_LOG'][0] ?? '') === '/' && !defined('WP_DEBUG_LOG')) {
    define('WP_DEBUG_LOG', $cipi_env['WP_DEBUG_LOG']);
}
foreach ([
    'WP_DEBUG', 'WP_DEBUG_LOG', 'WP_DEBUG_DISPLAY', 'SCRIPT_DEBUG',
    'DISALLOW_FILE_MODS', 'DISALLOW_FILE_EDIT', 'AUTOMATIC_UPDATER_DISABLED',
    'DISABLE_WP_CRON', 'FORCE_SSL_ADMIN', 'WP_CACHE',
] as $cipi_key) {
    if (isset($cipi_env[$cipi_key]) && !defined($cipi_key)) {
        define($cipi_key, filter_var($cipi_env[$cipi_key], FILTER_VALIDATE_BOOLEAN));
    }
}
defined('DB_CHARSET') || define('DB_CHARSET', 'utf8mb4');
defined('DB_COLLATE') || define('DB_COLLATE', '');
defined('WP_DEBUG') || define('WP_DEBUG', false);
$table_prefix = $cipi_env['DB_PREFIX'] ?? 'wp_';
unset($cipi_env, $cipi_key);

// Behind a proxy that ends TLS before nginx (the Cloudflare tunnel), the
// scheme the visitor asked for is in X-Forwarded-Proto.
if (($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https') {
    $_SERVER['HTTPS'] = 'on';
}

/* Add any custom values between this line and the "stop editing" line. */



/* That's all, stop editing! Happy publishing. */

PHP
    # wp-load.php defines ABSPATH before it reads this file; this is for
    # whatever loads it otherwise. __DIR__ would be shared/, not the release.
    printf "if ( ! defined( 'ABSPATH' ) ) {\n\tdefine( 'ABSPATH', '%s' );\n}\n\nrequire_once ABSPATH . 'wp-settings.php';\n" "$abspath"
}

# ~/.wp-cli/config.yml: `wp`, from any folder of the app's user, works on the
# live release (WP-CLI otherwise looks for WordPress from where it is run).
# Bedrock keeps WordPress itself in web/wp, Radicle in public/wp. For
# `cipi package install wp-cli`; harmless without it.
fw_wp_cli_config() {   # <app> <docroot>
    local app="$1" docroot="$2" path="/home/${1}/current" core
    if fw_wp_reads_dotenv "$docroot"; then core=$(fw_wp_core_dir "$docroot"); path="${path}/${core}"; fi
    printf '%s\n' \
        "# Written by Cipi: wp works on the live release from any folder." \
        "# WP-CLI itself: sudo cipi package install wp-cli" \
        "path: ${path}"
}

# The nginx location of the Git webhook (lib/cipi-webhook.php), in the app's
# own pool. No basic auth: a Git provider cannot send it, and the receiver
# checks the provider's signature.
fw_nginx_webhook_location() {   # <app>
    cat <<EOF
    location = /cipi/webhook {
        limit_except POST { deny all; }
        client_max_body_size 2m;
        fastcgi_pass unix:/run/php/${1}.sock;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME ${CIPI_WEBHOOK_PHP};
        fastcgi_param CIPI_APP ${1};
    }
EOF
}

# ~/.cipi/webhook.json — the secret and the branch the receiver checks a push
# against, readable by the app user only. Written again when either changes.
fw_webhook_config() {   # <app>
    app_webhook_config_write "$1"
}

# The receiver in place, root's, readable by everyone (it holds no secret).
fw_webhook_install_receiver() {
    if [[ ! -f "${CIPI_LIB}/cipi-webhook.php" ]]; then
        [[ -f "$CIPI_WEBHOOK_PHP" ]]; return
    fi
    install -d -m 755 -o root -g root "$(dirname "$CIPI_WEBHOOK_PHP")"
    install -m 644 -o root -g root "${CIPI_LIB}/cipi-webhook.php" "$CIPI_WEBHOOK_PHP"
}

# The app's crontab: the deploy trigger the webhook drops, and WordPress's
# cron (DISABLE_WP_CRON in its .env: not on page views).
fw_crontab_write() {   # <app> <framework> <php> <docroot>
    local app="$1" fw="$2" php="$3" docroot="$4" home="/home/${1}" wpcron core
    {
        echo "# Cipi deploy trigger (written by the Git webhook)"
        echo "* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app} ${php} webhook >/dev/null 2>&1"
        if [[ "$fw" == "wordpress" ]]; then
            core=$(fw_wp_core_dir "$docroot"); wpcron="${home}/current/${core:+${core}/}wp-cron.php"
            echo "# WordPress cron"
            echo "* * * * * test -f ${wpcron} && cd ${home}/current && /usr/bin/php${php} ${wpcron} >/dev/null 2>&1"
        fi
    } | crontab -u "$app" -
}
