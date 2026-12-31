#!/bin/bash
#############################################
# Cipi — WordPress object cache on Valkey (cipi cache <app> object)
#
# The page cache (cipi cache <app> on) answers the visitors who are not signed
# in, without PHP. What it does not answer — wp-admin, a signed-in visitor,
# the cart and the checkout, the first visit to a page — still runs
# WordPress, and WordPress asks MariaDB the same things again at every
# request: options, posts, terms, metadata, transients. An object cache keeps
# those answers in memory between requests: fewer queries, a faster admin, a
# database that stops being the bottleneck of a busy shop.
#
#   cipi cache <app> object on [--memory=64mb]
#   cipi cache <app> object off
#   cipi cache <app> object memory <size>
#   cipi cache <app> object flush
#   cipi cache <app> object [status] [--json]
#
# For an app that runs WordPress: classic (below), or Bedrock and Radicle,
# whose configuration is in Git — there the port and the password go in the
# .env the project reads, never in wp-config.php (see "Bedrock and Radicle").
#
# The app gets a Valkey of its own —
# cipi-valkey@<app>, lib/valkey.sh, the instance a Laravel app gets — with the
# "cache" profile: a memory limit, the keys used least recently evicted when it
# is reached, nothing saved to disk (an object cache is rebuilt, never
# restored). Its port and password go in wp-config.php, as the WP_REDIS_*
# constants of the plugin that reads them, Redis Object Cache
# (wordpress.org/plugins/redis-cache), between two lines Cipi writes and
# removes. The plugin's drop-in, wp-content/object-cache.php, is what
# WordPress loads: it is installed from WordPress (Settings → Redis → Enable
# Object Cache), Cipi does not install plugins.
#
# How it stays safe:
#   - wp-config.php is read and written as the app's user, never as root: it
#     is the app's file. A symlink is refused. The new text is checked with
#     php -l, then put in place in one rename from a hidden file in the same
#     folder — nginx refuses dotfiles, and the name does not end in .php.
#   - the instance is the app's alone: WordPress's "Flush cache" empties this
#     app's keys and nobody else's. 127.0.0.1, a password of 40 characters,
#     the systemd sandbox of every app's Valkey. The password is in
#     wp-config.php and in the instance's configuration (root:<app> 0640),
#     never on a command line, in a log, or in an answer of the API.
#   - what WordPress already says is not overwritten: a WP_REDIS_HOST (or a
#     port, a password, a cluster…) of its own elsewhere in wp-config.php is
#     refused, with its name.
#   - off: the lines go — or say WP_REDIS_DISABLED while the plugin's drop-in
#     is there, so that WordPress does not knock at the server's shared Valkey
#     — then the instance and its memory.
#   - the RAM: with the page caches kept in memory, at most a quarter of the
#     server's (cache_memory_check, lib/cache.sh).
#############################################

declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }
# shellcheck source=/dev/null
declare -f valkey_instance_create >/dev/null 2>&1 || source "${CIPI_LIB}/valkey.sh"
# The share of the RAM every cache in memory has together (cache_memory_check).
# shellcheck source=/dev/null
declare -f cache_memory_check >/dev/null 2>&1 || source "${CIPI_LIB}/cache.sh"

OCACHE_DEFAULT_MEMORY="64mb"
OCACHE_BEGIN="/* BEGIN Cipi object cache"
OCACHE_END="/* END Cipi object cache */"

_ocache_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }

ocache_enabled() { [[ "$(vault_read apps.json 2>/dev/null | jq -r --arg a "$1" '.[$a].object_cache.enabled // false | tostring' 2>/dev/null)" == "true" ]]; }

ocache_memory() {
    local m
    m=$(vault_read apps.json 2>/dev/null | jq -r --arg a "$1" '.[$a].object_cache.memory // empty' 2>/dev/null || true)
    _ocache_memory_norm "$m" 2>/dev/null || echo "$OCACHE_DEFAULT_MEMORY"
}

# "64m", "64mb", "1g", "1gb" → "64mb", "1gb", as Valkey writes it. 16 MB to 8 GB.
_ocache_memory_norm() {   # <size>
    local s="${1,,}" n u mb
    [[ "$s" =~ ^([1-9][0-9]{0,4})(m|mb|g|gb)$ ]] || return 1
    n="${BASH_REMATCH[1]}"; u="${BASH_REMATCH[2]:0:1}"
    mb=$n; [[ "$u" == g ]] && mb=$(( n * 1024 ))
    (( mb >= 16 && mb <= 8192 )) || return 1
    printf '%s%sb\n' "$n" "$u"
}

# A PHP app Cipi serves from htdocs — the kind of app WordPress is on Cipi —
# or a WordPress app in releases (cipi app create --wordpress) whose
# wp-config.php is Cipi's, in shared/. Not Bedrock or Radicle, whichever way
# the app was created: their configuration is in Git (config/application.php,
# bedrock/application.php), where Cipi's lines would not outlive a deploy —
# and the wp-config.php of a Bedrock repository in htdocs is committed too.
ocache_supported() {   # <app>
    [[ "$(app_get "$1" custom)" == "true" && "$(app_get "$1" runtime)" != "node" ]] || return 1
    case "$(app_framework "$1")" in
        "") [[ -z "$(ocache_custom_layout "$1")" ]] ;;
        wordpress)
            # shellcheck source=/dev/null
            declare -f fw_wp_reads_dotenv >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
            ! fw_wp_reads_dotenv "$(app_get "$1" docroot)" ;;
        *) return 1 ;;
    esac
}

# An app whose wp-config.php can hold lines of Cipi's to take back: what
# ocache_supported says, and a custom app whose repository is Bedrock or
# Radicle — `object on` took it before 6.0.0, and `object off` still cleans
# up after it.
_ocache_cleanable() {   # <app>
    [[ "$(app_get "$1" custom)" == "true" && "$(app_get "$1" runtime)" != "node" ]] || return 1
    [[ -z "$(app_framework "$1")" ]] || ocache_supported "$1"
}

_ocache_home() { printf '/home/%s\n' "$1"; }

# "bedrock" or "radicle" for a custom app (htdocs, no --wordpress) whose
# repository is one of the two — told by the configuration they keep in Git
# one folder above the one nginx serves: bedrock/application.php (Radicle),
# config/application.php that applies Roots\WPConfig (Bedrock). Nothing for
# any other app.
ocache_custom_layout() {   # <app>
    local app="$1" up
    [[ "$(app_get "$app" custom)" == "true" && -z "$(app_framework "$app")" ]] || return 0
    up=$(dirname -- "$(_ocache_root "$app")")
    # The folder served is htdocs itself: WordPress at its root, nothing above it is the app's.
    [[ "$up" == "$(_ocache_home "$app")/htdocs" || "$up" == "$(_ocache_home "$app")/htdocs/"* ]] || return 0
    if app_as "$app" test -f "${up}/bedrock/application.php" 2>/dev/null; then
        echo radicle
    elif app_as "$app" grep -qs 'Roots.WPConfig' -- "${up}/config/application.php" 2>/dev/null; then
        echo bedrock
    fi
    return 0
}

# classic, bedrock or radicle: how the WordPress of an app is laid out, for
# either kind of app. Nothing when the app is not one Cipi reads as WordPress.
ocache_layout() {   # <app>
    local l
    [[ "$(app_get "$1" custom)" == "true" && "$(app_get "$1" runtime)" != "node" ]] || return 0
    case "$(app_framework "$1")" in
        wordpress)
            # shellcheck source=/dev/null
            declare -f fw_wp_layout >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
            fw_wp_layout "$(app_get "$1" docroot)" ;;
        "") l=$(ocache_custom_layout "$1"); echo "${l:-classic}" ;;
    esac
    return 0
}

# The folder nginx serves the app from: htdocs, or its docroot inside it —
# the live release for a WordPress app in releases.
_ocache_root() {   # <app>
    local d base="htdocs"; d=$(app_get "$1" docroot); d="${d#/}"; d="${d%/}"
    [[ -n "$(app_framework "$1")" ]] && base="current"
    printf '%s/%s%s\n' "$(_ocache_home "$1")" "$base" "${d:+/$d}"
}

# The wp-config.php of the app's WordPress — in the folder it is served from,
# or the one above it, where WordPress looks too — when it is one: it loads
# wp-settings.php. Nothing, and 1, when the app does not run WordPress. A
# WordPress app in releases: the one in shared/, which every release links.
ocache_wp_config() {   # <app>
    local app="$1" root c
    root=$(_ocache_root "$app")
    local -a cands=("${root}/wp-config.php" "$(dirname -- "$root")/wp-config.php")
    [[ "$(app_framework "$app")" == "wordpress" ]] && cands=("$(_ocache_home "$app")/shared/wp-config.php")
    for c in "${cands[@]}"; do
        [[ "$c" == "$(_ocache_home "$app")/"* ]] || continue
        app_as "$app" test -f "$c" 2>/dev/null || continue
        if app_as "$app" grep -qs 'wp-settings\.php' -- "$c" 2>/dev/null; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    return 1
}

# ── wp-config.php ────────────────────────────────────────────

# The lines Cipi writes. The password is letters and digits (valkey.sh makes
# it so): nothing a PHP string could read as its own.
_ocache_block() {   # <app> on <port> <password> | <app> disabled
    local app="$1" state="$2"
    printf '%s — managed by `sudo cipi cache %s object`, do not edit */\n' "$OCACHE_BEGIN" "$app"
    if [[ "$state" == on ]]; then
        [[ "$3" =~ ^[0-9]{2,5}$ && "$4" =~ ^[A-Za-z0-9]{16,128}$ ]] || return 1
        printf '%s\n' \
            "define( 'WP_REDIS_HOST', '127.0.0.1' );" \
            "define( 'WP_REDIS_PORT', $3 );" \
            "define( 'WP_REDIS_PASSWORD', '$4' );" \
            "define( 'WP_REDIS_DATABASE', 0 );" \
            "define( 'WP_REDIS_TIMEOUT', 1 );" \
            "define( 'WP_REDIS_READ_TIMEOUT', 1 );"
    else
        printf '%s\n' "define( 'WP_REDIS_DISABLED', true ); // off — on again: sudo cipi cache ${app} object on"
    fi
    printf '%s\n' "$OCACHE_END"
}

# The text without Cipi's lines (file to file, byte for byte otherwise).
_ocache_strip() {   # <in> <out>
    perl -0777 -pe 's{^[ \t]*/\* BEGIN Cipi object cache\b.*?^[ \t]*/\* END Cipi object cache \*/[^\n]*\n?}{}gms' -- "$1" > "$2"
}

# on, disabled or none: what Cipi's lines in the file say.
_ocache_config_state() {   # <file>
    local s
    s=$(perl -0777 -ne 'if (m{/\* BEGIN Cipi object cache\b(.*?)/\* END Cipi object cache \*/}s) { print($1 =~ /WP_REDIS_DISABLED/ ? "disabled" : "on") } else { print "none" }' -- "$1" 2>/dev/null || true)
    echo "${s:-none}"
}

# The port and the password Cipi's lines name ("<port> <password>"), for an
# app that arrived from another server. Nothing when they name none.
_ocache_config_target() {   # <file>
    perl -0777 -ne 'if (m{/\* BEGIN Cipi object cache\b(.*?)/\* END Cipi object cache \*/}s) { my $b = $1;
        my ($p) = $b =~ /\x27WP_REDIS_PORT\x27,\s*([0-9]+)/; my ($w) = $b =~ /\x27WP_REDIS_PASSWORD\x27,\s*\x27([A-Za-z0-9]+)\x27/;
        print "$p $w\n" if $p && $w }' -- "$1" 2>/dev/null || true
}

# A WP_REDIS_ constant WordPress defines itself, outside Cipi's lines, that
# would name another server or turn the cache off: its name, or nothing.
# Lines that are comments are not read.
_ocache_conflict() {   # <file without Cipi's lines>
    perl -ne 'next if /^\s*(\/\/|#|\*|\/\*)/; if (/define\s*\(\s*["\x27](WP_REDIS_(?:HOST|PORT|PASSWORD|DATABASE|SERVERS|CLUSTER|SHARDS|SENTINEL|SCHEME|PATH|CONFIG|DISABLED))["\x27]/) { print "$1\n"; exit }' -- "$1" 2>/dev/null || true
}

# The text with the block (in $OC_BLOCK) where WordPress asks for custom
# values: above "That's all, stop editing!" when that is a comment of its own
# line, or else right above the line that loads wp-settings.php (Bedrock and
# other layouts). 3 when the file has neither.
_ocache_insert() {   # <in> <out>
    OC_BLOCK="${OC_BLOCK:-}" perl -0777 -e '
        my $t = do { local $/; open(my $f, "<", $ARGV[0]) or exit 1; <$f> };
        my $b = $ENV{OC_BLOCK};
        if ($t =~ s{^([ \t]*/\*[^\n]*That.s all, stop editing[^\n]*\*/[ \t]*\r?\n)}{$b$1}m) { print $t; exit 0 }
        if ($t =~ s{^([ \t]*(?:require|require_once|include|include_once)\b[^\n]*wp-settings\.php[^\n]*\n)}{$b$1}m) { print $t; exit 0 }
        exit 3;' -- "$1" > "$2"
}

# Puts a new wp-config.php in place, as the app's user: written next to the
# old one under a hidden name (nginx serves no dotfile, and it does not end in
# .php), with the old one's mode, checked with php -l, renamed over it. The
# text comes on standard input. 2: not a plain file; 3: php -l refused it.
_ocache_config_write() {   # <app> <file>
    local app="$1" f="$2" php buf rc=0
    php=$(app_get "$app" php)
    if [[ "$php" =~ ^[0-9]\.[0-9]$ && -x "/usr/bin/php${php}" ]]; then php="/usr/bin/php${php}"; else php="$(command -v php 2>/dev/null || true)"; fi
    buf=$(mktemp) || return 1
    cat > "$buf" || { rm -f "$buf"; return 1; }
    _app_file_op "$app" "$f" '
        f="$1"; php="$2"; umask 077
        [[ -f "$f" && ! -L "$f" ]] || exit 2
        t=$(mktemp "$(dirname -- "$f")/.cipi-wp-config.XXXXXX") || exit 1
        cat > "$t" || { rm -f -- "$t"; exit 1; }
        chmod --reference="$f" -- "$t" 2>/dev/null || chmod 640 -- "$t" || { rm -f -- "$t"; exit 1; }
        if [[ -n "$php" && -x "$php" ]] && ! "$php" -n -l "$t" >/dev/null 2>&1; then rm -f -- "$t"; exit 3; fi
        mv -f -- "$t" "$f" || { rm -f -- "$t"; exit 1; }
        exit 0' "$php" < "$buf" || rc=$?
    rm -f "$buf"
    return $rc
}

# With OPcache told not to look at the files again (validate_timestamps off
# in the app's pool) the new wp-config.php is read only after a reload.
_ocache_fpm_refresh() {   # <app>
    local app="$1" php pool
    php=$(app_get "$app" php)
    [[ "$php" =~ ^[0-9]\.[0-9]$ ]] || return 0
    pool="/etc/php/${php}/fpm/pool.d/${app}.conf"
    if grep -qsiE 'opcache\.validate_timestamps\][[:space:]]*=[[:space:]]*(off|0|false)' "$pool"; then
        systemctl reload "php${php}-fpm" >/dev/null 2>&1 || true
    fi
    return 0
}

# Whose drop-in wp-content/object-cache.php is: redis-cache (the plugin that
# reads the WP_REDIS_ constants), object-cache-pro, other, or none.
_ocache_dropin() {   # <app> [wp-config.php]
    local app="$1" cfg="${2:-}" root c head
    root=$(_ocache_root "$app")
    [[ -n "$cfg" ]] || cfg=$(ocache_wp_config "$app" 2>/dev/null || true)
    for c in "${root}/wp-content/object-cache.php" "${root}/app/object-cache.php" "${root}/content/object-cache.php" ${cfg:+"$(dirname -- "$cfg")/wp-content/object-cache.php"}; do
        head=$(app_as "$app" head -c 8192 -- "$c" 2>/dev/null) || continue
        [[ -n "$head" ]] || continue
        if grep -qi 'Redis Object Cache' <<< "$head"; then echo redis-cache
        elif grep -qi 'Object Cache Pro' <<< "$head"; then echo object-cache-pro
        else echo other; fi
        return 0
    done
    echo none
}

# ── Bedrock and Radicle: the .env, never wp-config.php (#645) ─
# Their wp-config.php and their configuration are in Git: lines of Cipi's
# there are gone at the next deploy. What is not in Git is the .env they
# read — shared/.env of an app in releases, the one at the repository's root
# in htdocs. So the app's Valkey is named there, between two lines Cipi
# writes and removes, and the project says once, in Git, that WordPress's
# WP_REDIS_* constants come from it (_ocache_env_howto).
OCACHE_ENV_BEGIN="# BEGIN Cipi object cache"
OCACHE_ENV_END="# END Cipi object cache"

ocache_dotenv() {   # <app> — is it a Bedrock or Radicle app?
    case "$(ocache_layout "$1")" in bedrock|radicle) return 0 ;; esac
    return 1
}

_ocache_project() { dirname -- "$(_ocache_root "$1")"; }   # the repository's root: the folder above the one nginx serves

_ocache_env_file() {   # <app>
    if [[ "$(app_framework "$1")" == "wordpress" ]]; then printf '%s/shared/.env\n' "$(_ocache_home "$1")"; else printf '%s/.env\n' "$(_ocache_project "$1")"; fi
}

# The file in Git that turns the .env into WordPress's constants.
_ocache_app_config() {   # <app>
    if [[ "$(ocache_layout "$1")" == "radicle" ]]; then printf '%s/bedrock/application.php\n' "$(_ocache_project "$1")"; else printf '%s/config/application.php\n' "$(_ocache_project "$1")"; fi
}

# Does the project read WP_REDIS_HOST from the .env yet?
_ocache_wired() { app_as "$1" grep -qs 'WP_REDIS_HOST' -- "$(_ocache_app_config "$1")" 2>/dev/null; }

_ocache_env_block() {   # <app> on <port> <password> | <app> disabled
    printf '%s — managed by `sudo cipi cache %s object`, do not edit\n' "$OCACHE_ENV_BEGIN" "$1"
    if [[ "$2" == on ]]; then
        [[ "$3" =~ ^[0-9]{2,5}$ && "$4" =~ ^[A-Za-z0-9]{16,128}$ ]] || return 1
        printf '%s\n' "WP_REDIS_HOST='127.0.0.1'" "WP_REDIS_PORT=$3" "WP_REDIS_PASSWORD='$4'"
    else
        printf '%s\n' "WP_REDIS_DISABLED=true"
    fi
    printf '%s\n' "$OCACHE_ENV_END"
}

_ocache_env_strip() {   # <in> <out>
    perl -0777 -pe 's{^# BEGIN Cipi object cache\b.*?^# END Cipi object cache[^\n]*\n?}{}gms' -- "$1" > "$2"
}

_ocache_env_state() {   # <file> → on | disabled | none
    local s
    s=$(perl -0777 -ne 'if (m{^# BEGIN Cipi object cache\b(.*?)^# END Cipi object cache}ms) { print($1 =~ /^WP_REDIS_DISABLED=/m ? "disabled" : "on") } else { print "none" }' -- "$1" 2>/dev/null)
    echo "${s:-none}"
}

_ocache_env_target() {   # <file> → "<port> <password>" of Cipi's lines
    perl -0777 -ne 'if (m{^# BEGIN Cipi object cache\b(.*?)^# END Cipi object cache}ms) { my $b = $1;
        my ($p) = $b =~ /^WP_REDIS_PORT=([0-9]+)/m; my ($w) = $b =~ /^WP_REDIS_PASSWORD=\x27([A-Za-z0-9]+)\x27/m;
        print "$p $w\n" if $p && $w }' -- "$1" 2>/dev/null || true
}

# A WP_REDIS_ variable of the project's own, outside Cipi's lines: its name, or nothing.
_ocache_env_conflict() {   # <file without Cipi's lines>
    perl -ne 'next if /^\s*#/; if (/^\s*(?:export\s+)?(WP_REDIS_(?:HOST|PORT|PASSWORD|DATABASE|SERVERS|CLUSTER|SHARDS|SENTINEL|SCHEME|PATH|DISABLED))\s*=/) { print "$1\n"; exit }' -- "$1" 2>/dev/null || true
}

# Puts a new .env in place, as the app's user: next to the old one under a
# hidden name, with its mode, renamed over it. 2: not a plain file.
_ocache_env_write() {   # <app> <file> — the text on standard input
    local app="$1" f="$2" buf rc=0
    buf=$(mktemp) || return 1
    cat > "$buf" || { rm -f "$buf"; return 1; }
    _app_file_op "$app" "$f" '
        f="$1"; umask 077
        [[ -f "$f" && ! -L "$f" ]] || exit 2
        t=$(mktemp "$(dirname -- "$f")/.cipi-env.XXXXXX") || exit 1
        cat > "$t" || { rm -f -- "$t"; exit 1; }
        chmod --reference="$f" -- "$t" 2>/dev/null || chmod 640 -- "$t" || { rm -f -- "$t"; exit 1; }
        mv -f -- "$t" "$f" || { rm -f -- "$t"; exit 1; }
        exit 0' < "$buf" || rc=$?
    rm -f "$buf"
    return $rc
}

# Lines of Cipi's left in a committed wp-config.php by a version before 6.0: taken back.
_ocache_legacy_strip() {   # <app>
    local app="$1" cfg tmp
    cfg=$(ocache_wp_config "$app" 2>/dev/null) || return 0
    tmp=$(mktemp -d) || return 0
    if app_read "$app" "$cfg" > "${tmp}/c" 2>/dev/null && [[ "$(_ocache_config_state "${tmp}/c")" != none ]]; then
        _ocache_strip "${tmp}/c" "${tmp}/n" && _ocache_config_write "$app" "$cfg" < "${tmp}/n" >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp"
    return 0
}

# The plugin's name for Composer, as the project's repository has it: WP
# Packages, Bedrock's and Radicle's since March 2026, calls it wp-plugin/…;
# WPackagist, in the projects from before, wpackagist-plugin/….
_ocache_plugin_package() {   # <app>
    local f; f="$(_ocache_project "$1")/composer.json"
    if app_as "$1" grep -qs 'wpackagist\.org' -- "$f" 2>/dev/null && ! app_as "$1" grep -qs 'wp-packages\.org' -- "$f" 2>/dev/null; then
        echo "wpackagist-plugin/redis-cache"
    else
        echo "wp-plugin/redis-cache"
    fi
}

# What installs the plugin's drop-in on Bedrock and Radicle. They set
# DISALLOW_FILE_MODS (outside development), so wp-admin shows Settings → Redis
# → Enable Object Cache disabled; WP-CLI has no such check.
_ocache_enable_cmd() { printf 'sudo cipi app run %s wp redis enable\n' "$1"; }   # <app>
# And what takes it away: there is no Disable Object Cache there either. After
# Cipi's off it still works (WP_REDIS_DISABLED turns off the cache, not the
# plugin's commands), and it comes before the second off, which removes that
# line only once the drop-in is gone. A committed one is back at the next deploy.
_ocache_disable_howto() {   # <app>
    printf 'sudo cipi app run %s wp redis disable (and delete object-cache.php from the repository, if it is there: a deploy would bring it back), then: sudo cipi cache %s object off\n' "$1" "$1"
}

_ocache_env_howto() {   # <app>
    local rel; rel=$(_ocache_app_config "$1"); rel="${rel#"$(_ocache_project "$1")/"}"
    echo -e "  ${BOLD}Once, in the repository${NC} — in ${rel}, with its other Config::define lines:"
    printf '%s\n' "      Config::define('WP_REDIS_HOST', env('WP_REDIS_HOST'));" "      Config::define('WP_REDIS_PORT', env('WP_REDIS_PORT'));" \
        "      Config::define('WP_REDIS_PASSWORD', env('WP_REDIS_PASSWORD'));" "      Config::define('WP_REDIS_DISABLED', env('WP_REDIS_DISABLED') ?? false);"
    echo -e "  ${DIM}and the plugin: composer require $(_ocache_plugin_package "$1") — commit, deploy, activate it, then: $(_ocache_enable_cmd "$1")${NC}"
}

_ocache_on_dotenv() {   # <app> [--memory=64mb]
    local app="$1"; shift
    unset ARG_memory 2>/dev/null || true
    parse_args "$@"
    local envf mem tmp conflict port pass created=false rc=0 label
    label=$([[ "$(ocache_layout "$app")" == radicle ]] && echo Radicle || echo Bedrock)
    envf=$(_ocache_env_file "$app")
    if [[ -n "${ARG_memory:-}" ]]; then
        mem=$(_ocache_memory_norm "$ARG_memory") || { error "Invalid --memory '${ARG_memory}' — megabytes or gigabytes, 16mb to 8gb (64mb, 256mb, 1gb)"; exit 1; }
    else
        mem=$(ocache_memory "$app")
    fi
    valkey_available || { error "valkey-server is not installed on this server"; exit 1; }
    command -v systemctl >/dev/null 2>&1 || { error "The object cache is a Valkey instance run by systemd, and this server has no systemctl"; exit 1; }
    tmp=$(mktemp -d) || exit 1
    # shellcheck disable=SC2064
    trap "rm -rf '${tmp}'" EXIT
    app_read "$app" "$envf" > "${tmp}/cur" 2>/dev/null || { error "'${app}' is a ${label} app and reads its settings from ${envf}: that file is not there (or is not the app's to read)"; exit 1; }
    _ocache_env_strip "${tmp}/cur" "${tmp}/base" || { error "Could not read ${envf}"; exit 1; }
    conflict=$(_ocache_env_conflict "${tmp}/base")
    if [[ -n "$conflict" ]]; then
        error "${envf} sets ${conflict} itself — it would win over Cipi's lines. Remove the WP_REDIS_* lines of your own, then: sudo cipi cache ${app} object on"
        exit 1
    fi
    if ocache_enabled "$app" && valkey_has_instance "$app" && [[ "$(_ocache_env_state "${tmp}/cur")" == on && "$mem" == "$(ocache_memory "$app")" ]]; then
        info "The object cache of '${app}' is on already (${mem})"
        _ocache_wired "$app" || _ocache_env_howto "$app"
        return 0
    fi
    if [[ "$mem" != "$(valkey_instance_maxmemory "$app" 2>/dev/null)" ]] || ! valkey_has_instance "$app"; then
        cache_memory_check "$app" object "$(_cache_size_mb "$mem")" || exit 1
    fi
    if valkey_has_instance "$app"; then
        if [[ "$(valkey_instance_profile "$app")" != cache ]]; then
            error "'${app}' has a Valkey instance that is not an object cache ($(_ocache_unit "$app")) — left as it is"; exit 1
        fi
        port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app")
        if [[ "$(valkey_instance_maxmemory "$app")" != "$mem" ]]; then
            valkey_instance_set_maxmemory "$app" "$mem" || { error "Could not give the instance of '${app}' ${mem}"; exit 1; }
        fi
        systemctl enable --now "$(_ocache_unit "$app")" >/dev/null 2>&1 || true
        _valkey_wait "$port" "$pass" || { error "The Valkey of '${app}' does not answer — journalctl -u $(_ocache_unit "$app")"; exit 1; }
    else
        step "${app}: starting a Valkey of its own (${mem}, nothing saved to disk)..."
        valkey_instance_create "$app" "" "" "$mem" "" cache \
            || { error "Could not start a Valkey for '${app}' (journalctl -u $(_ocache_unit "$app"))"; exit 1; }
        port="$VALKEY_NEW_PORT"; pass="$VALKEY_NEW_PASS"; created=true
    fi
    { cat "${tmp}/base"; [[ -s "${tmp}/base" && -n "$(tail -c1 "${tmp}/base")" ]] && echo; _ocache_env_block "$app" on "$port" "$pass"; } > "${tmp}/new"
    _ocache_env_write "$app" "$envf" < "${tmp}/new" || rc=$?
    if (( rc != 0 )); then
        [[ "$created" == true ]] && valkey_instance_remove "$app"
        case "$rc" in
            2) error "${envf} is not a plain file (a link?) — Cipi writes only the app's own file" ;;
            *) error "Could not write ${envf} as '${app}' — nothing was changed" ;;
        esac
        exit 1
    fi
    _ocache_legacy_strip "$app"
    vault_read apps.json | jq --arg a "$app" --arg m "$mem" --argjson p "$port" \
        '.[$a].object_cache = {enabled: true, memory: $m} | .[$a].valkey_port = $p' | vault_write apps.json
    ensure_apps_json_api_access
    _ocache_fpm_refresh "$app"
    log_action "OBJECT CACHE ON: ${app} memory=${mem} port=${port} (.env)"
    cipi_notify \
        "Cipi object cache on: ${app} on $(hostname)" \
        "A WordPress object cache on Valkey was turned on.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nMemory: ${mem}\nTime: $(notify_now)" \
        app_cache
    success "Object cache on for '${app}' (${label}) — a Valkey of its own, ${mem} at most; WP_REDIS_HOST, WP_REDIS_PORT and WP_REDIS_PASSWORD written in ${envf}"
    if _ocache_wired "$app"; then
        case "$(_ocache_dropin "$app")" in
            redis-cache) echo -e "  ${DIM}The project reads them, and the Redis Object Cache drop-in is there: WordPress uses it from the next request.${NC}" ;;
            none) echo -e "  ${BOLD}One step in WordPress:${NC} the plugin ${BOLD}Redis Object Cache${NC} (composer require $(_ocache_plugin_package "$app")), activated; then: ${BOLD}$(_ocache_enable_cmd "$app")${NC}" ;;
            *) warn "The object-cache.php in the content folder is another plugin's: it does not read WP_REDIS_* — replace it with Redis Object Cache's" ;;
        esac
    else
        _ocache_env_howto "$app"
    fi
    echo -e "  ${DIM}Check: sudo cipi cache ${app} object${NC}"
}

_ocache_off_dotenv() {   # <app>
    local app="$1" envf tmp state dropin rc=0 own=false disabled=false
    envf=$(_ocache_env_file "$app")
    if valkey_has_instance "$app" && [[ "$(valkey_instance_profile "$app")" == cache ]]; then own=true; fi
    tmp=$(mktemp -d) || exit 1
    # shellcheck disable=SC2064
    trap "rm -rf '${tmp}'" EXIT
    state=none
    if app_read "$app" "$envf" > "${tmp}/cur" 2>/dev/null; then state=$(_ocache_env_state "${tmp}/cur"); fi
    dropin=$(_ocache_dropin "$app")
    if ! ocache_enabled "$app" && [[ "$own" != true ]]; then
        if [[ "$state" == disabled && "$dropin" == none ]]; then
            _ocache_env_strip "${tmp}/cur" "${tmp}/new" && _ocache_env_write "$app" "$envf" < "${tmp}/new" && { success "Cipi's lines removed from ${envf} — the drop-in is gone"; return 0; }
        fi
        _ocache_legacy_strip "$app"
        info "The object cache of '${app}' is off already"
        return 0
    fi
    if [[ -s "${tmp}/cur" || "$state" != none ]]; then
        _ocache_env_strip "${tmp}/cur" "${tmp}/base"
        # With the drop-in there and no WP_REDIS_HOST, the plugin would try the server's shared Valkey at every request.
        if [[ "$dropin" == redis-cache ]]; then disabled=true; { cat "${tmp}/base"; [[ -s "${tmp}/base" && -n "$(tail -c1 "${tmp}/base")" ]] && echo; _ocache_env_block "$app" disabled; } > "${tmp}/new"
        else cp "${tmp}/base" "${tmp}/new"; fi
        if [[ "$state" != none || "$disabled" == true ]]; then
            _ocache_env_write "$app" "$envf" < "${tmp}/new" || rc=$?
            (( rc == 0 )) || { error "Could not write ${envf} as '${app}' — the object cache is left on"; exit 1; }
            _ocache_fpm_refresh "$app"
        fi
    fi
    _ocache_legacy_strip "$app"
    if [[ "$own" == true ]]; then
        valkey_instance_remove "$app"
        vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache) | del(.[$a].valkey_port)' | vault_write apps.json
    else
        vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache)' | vault_write apps.json
    fi
    ensure_apps_json_api_access
    log_action "OBJECT CACHE OFF: ${app}"
    cipi_notify \
        "Cipi object cache off: ${app} on $(hostname)" \
        "The WordPress object cache on Valkey was turned off.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        app_cache
    success "Object cache off for '${app}' — its Valkey and its memory are gone, WordPress asks MariaDB again"
    [[ "$disabled" == true ]] && echo -e "  ${DIM}The drop-in of Redis Object Cache is still in the content folder: the .env says WP_REDIS_DISABLED=true, so it stays quiet (if the project reads it — sudo cipi cache ${app} object). Remove it: $(_ocache_disable_howto "$app")${NC}"
    return 0
}

# ── the commands ─────────────────────────────────────────────

# Stops with the reason when the app is not a WordPress Cipi can give an
# object cache; prints its wp-config.php otherwise.
_ocache_need_wordpress() {   # <app>
    local app="$1" cfg
    if ! ocache_supported "$app"; then
        if [[ "$(app_get "$app" runtime)" == "node" ]]; then
            error "'${app}' is a Node app — the object cache is for WordPress"
        elif [[ "$(app_framework "$app")" == "symfony" ]]; then
            error "'${app}' is a Symfony app — the object cache is for WordPress. Symfony's cache on Valkey: REDIS_URL in its .env (cipi app env ${app}) and a cache pool on it"
        elif [[ "$(app_framework "$app")" == "wordpress" || -n "$(ocache_custom_layout "$app")" ]]; then
            # Bedrock, or Radicle — whose configuration is in bedrock/. A
            # --wordpress app, or a custom one with such a repository in htdocs.
            local layout="Bedrock" in_git="config/application.php"
            [[ "$(ocache_layout "$app")" == "radicle" ]] && { layout="Radicle"; in_git="bedrock/application.php"; }
            error "'${app}' is a ${layout} app: its configuration is in Git (${in_git}) — Cipi's lines in it would be gone at the next deploy."
            echo "  Cipi has no object cache for ${layout} yet: it would need a Valkey of the app's own and its WP_REDIS_* values in the .env the project reads, and neither is made here." >&2
            if ocache_enabled "$app" || { valkey_has_instance "$app" && [[ "$(valkey_instance_profile "$app")" == cache ]]; }; then
                echo "  It was turned on for '${app}' before Cipi refused it: turn it off — sudo cipi cache ${app} object off" >&2
            fi
        else
            error "'${app}' is a Laravel app: its cache, sessions and queues are on Valkey through its .env already — its own instance: sudo cipi valkey isolate ${app}"
        fi
        exit 1
    fi
    if ! cfg=$(ocache_wp_config "$app"); then
        error "No WordPress in '${app}': no wp-config.php that loads wp-settings.php in $(_ocache_root "$app") or the folder above it"
        exit 1
    fi
    printf '%s\n' "$cfg"
}

_ocache_unit() { printf 'cipi-valkey@%s.service' "$1"; }

# "used_bytes|used_human|keys|hits|misses|evicted" — empty fields when the
# instance does not say.
_ocache_stats() {   # <port> <password>
    local port="$1" pass="$2" mem stats keys
    mem=$(_valkey_cli "$port" "$pass" INFO memory 2>/dev/null | tr -d '\r' || true)
    stats=$(_valkey_cli "$port" "$pass" INFO stats 2>/dev/null | tr -d '\r' || true)
    keys=$(_valkey_dbsize "$port" "$pass" 2>/dev/null || echo 0)
    printf '%s|%s|%s|%s|%s|%s\n' \
        "$(awk -F: '$1 == "used_memory" { print $2 }' <<< "$mem" | head -1)" \
        "$(awk -F: '$1 == "used_memory_human" { print $2 }' <<< "$mem" | head -1)" \
        "${keys:-0}" \
        "$(awk -F: '$1 == "keyspace_hits" { print $2 }' <<< "$stats" | head -1)" \
        "$(awk -F: '$1 == "keyspace_misses" { print $2 }' <<< "$stats" | head -1)" \
        "$(awk -F: '$1 == "evicted_keys" { print $2 }' <<< "$stats" | head -1)"
}

_ocache_status_json() {   # <app>
    local app="$1" supported=false wordpress=false cfg="" state=none conflict="" dropin=none
    local instance="" port="" used="" human="" keys="" hits="" misses="" evicted="" tmp
    local dotenv=false wired=false appcfg=""
    ocache_supported "$app" && supported=true
    if ocache_dotenv "$app"; then
        dotenv=true; supported=true; cfg=$(_ocache_env_file "$app"); appcfg=$(_ocache_app_config "$app")
        app_as "$app" test -f "$appcfg" 2>/dev/null && wordpress=true
        _ocache_wired "$app" && wired=true
        tmp=$(mktemp -d) || return 1
        if app_read "$app" "$cfg" > "${tmp}/c" 2>/dev/null; then
            state=$(_ocache_env_state "${tmp}/c")
            _ocache_env_strip "${tmp}/c" "${tmp}/s" 2>/dev/null && conflict=$(_ocache_env_conflict "${tmp}/s")
        fi
        rm -rf "$tmp"
        dropin=$(_ocache_dropin "$app")
    elif [[ "$supported" == true ]] && cfg=$(ocache_wp_config "$app" 2>/dev/null); then
        wordpress=true
        tmp=$(mktemp -d) || return 1
        if app_read "$app" "$cfg" > "${tmp}/c" 2>/dev/null; then
            state=$(_ocache_config_state "${tmp}/c")
            _ocache_strip "${tmp}/c" "${tmp}/s" 2>/dev/null && conflict=$(_ocache_conflict "${tmp}/s")
        fi
        rm -rf "$tmp"
        dropin=$(_ocache_dropin "$app" "$cfg")
    fi
    if valkey_has_instance "$app" && [[ "$(valkey_instance_profile "$app")" == cache ]]; then
        port=$(valkey_instance_port "$app")
        if systemctl is-active --quiet "$(_ocache_unit "$app")" 2>/dev/null \
           || [[ "$(_valkey_cli "$port" "$(valkey_instance_pass "$app")" PING 2>/dev/null || true)" == PONG ]]; then
            instance=running
            IFS='|' read -r used human keys hits misses evicted <<< "$(_ocache_stats "$port" "$(valkey_instance_pass "$app")")"
        else
            instance=stopped
        fi
    fi
    jq -n --arg app "$app" --argjson supported "$supported" --argjson wordpress "$wordpress" \
        --arg layout "$(ocache_layout "$app")" \
        --argjson enabled "$(ocache_enabled "$app" && echo true || echo false)" \
        --arg memory "$(ocache_memory "$app")" --argjson memory_mb "$(_cache_size_mb "$(ocache_memory "$app")")" \
        --arg cfg "$cfg" --arg state "$state" --arg conflict "$conflict" --arg dropin "$dropin" \
        --arg instance "$instance" --arg port "$port" --arg used "$used" --arg human "$human" \
        --arg keys "$keys" --arg hits "$hits" --arg misses "$misses" --arg evicted "$evicted" \
        --argjson ram_mb "$(_cache_ram_mb)" --argjson limit_mb "$(cache_memory_limit_mb)" \
        --argjson others_mb "$(cache_memory_committed_mb "$app" object)" --argjson share "$CACHE_MEMORY_SHARE" \
        --argjson dotenv "$dotenv" --argjson wired "$wired" --arg appcfg "$appcfg" \
        'def num: if . == "" then null else (tonumber? // null) end;
         ($hits | num) as $h | ($misses | num) as $m |
         {app: $app, supported: $supported, wordpress: $wordpress, layout: (if $layout == "" then null else $layout end),
          enabled: $enabled, memory: $memory, memory_mb: $memory_mb,
          ready: ($enabled and $instance == "running" and $state == "on" and $dropin == "redis-cache" and (($dotenv | not) or $wired)),
          config: {path: (if $cfg == "" then null else $cfg end), state: $state,
                   conflict: (if $conflict == "" then null else $conflict end),
                   target: (if $dotenv then ".env" else "wp-config.php" end),
                   project_file: (if $appcfg == "" then null else $appcfg end), wired: (if $dotenv then $wired else null end)},
          dropin: $dropin, plugin: "redis-cache",
          instance: (if $instance == "" then null else $instance end), port: ($port | num),
          used_memory: (if $human == "" then null else $human end), used_bytes: ($used | num),
          keys: ($keys | num), hits: $h, misses: $m, evicted: ($evicted | num),
          hit_ratio: (if ($h != null and $m != null and ($h + $m) > 0) then (($h * 1000 / ($h + $m)) | round / 10) else null end),
          ram: {ram_mb: $ram_mb, share_percent: $share, limit_mb: $limit_mb, others_mb: $others_mb},
          flush_command: ("sudo cipi cache " + $app + " object flush")}'
}

_ocache_status() {   # <app> [--json]
    local app="$1"; shift
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    if [[ "${ARG_json:-}" == "true" ]]; then _ocache_status_json "$app"; return 0; fi
    local j; j=$(_ocache_status_json "$app")
    echo -e "\n${BOLD}Object cache — ${app}${NC}"
    if [[ "$(jq -r .supported <<< "$j")" != true ]]; then
        case "$(jq -r '.layout // ""' <<< "$j")" in
            bedrock|radicle)
                echo -e "  ${DIM}Not for Bedrock or Radicle yet: their configuration is in Git, and Cipi's lines in it would be gone at the next deploy.${NC}"
                if [[ "$(jq -r .enabled <<< "$j")" == true || "$(jq -r '.instance // ""' <<< "$j")" != "" ]]; then
                    warn "It was turned on for '${app}' before Cipi refused it — turn it off: sudo cipi cache ${app} object off"
                fi
                echo ;;
            *) echo -e "  ${DIM}For WordPress, in a custom app. A Laravel app keeps its cache on Valkey through its .env: sudo cipi valkey list${NC}\n" ;;
        esac
        return 0
    fi
    if [[ "$(jq -r .wordpress <<< "$j")" != true ]]; then
        echo -e "  ${DIM}No WordPress found in $(_ocache_root "$app") (a wp-config.php that loads wp-settings.php).${NC}\n"
        return 0
    fi
    if [[ "$(jq -r .enabled <<< "$j")" != true ]]; then
        echo -e "  ${YELLOW}off${NC}  ${DIM}— WordPress asks MariaDB again at every request. Turn it on: ${CYAN}sudo cipi cache ${app} object on${NC}"
        if [[ "$(jq -r .config.state <<< "$j")" == disabled ]]; then
            if [[ "$(jq -r .config.target <<< "$j")" != ".env" ]]; then
                echo -e "  ${DIM}wp-config.php says WP_REDIS_DISABLED (Cipi's lines) while the drop-in is there: remove it in WordPress (Settings → Redis → Disable Object Cache), then: sudo cipi cache ${app} object off${NC}"
            elif [[ "$(jq -r .dropin <<< "$j")" == none ]]; then
                echo -e "  ${DIM}The .env still says WP_REDIS_DISABLED (Cipi's lines), and the drop-in is gone: sudo cipi cache ${app} object off${NC}"
            else
                echo -e "  ${DIM}The .env says WP_REDIS_DISABLED (Cipi's lines) while the drop-in is there. Remove it: $(_ocache_disable_howto "$app")${NC}"
            fi
        fi
        echo
        return 0
    fi
    echo -e "  ${GREEN}on${NC}   Valkey of its own, ${BOLD}$(jq -r .memory <<< "$j")${NC} at most  ${DIM}($(_ocache_unit "$app"), 127.0.0.1:$(jq -r '.port // "?"' <<< "$j"), nothing saved to disk)${NC}"
    if [[ "$(jq -r .instance <<< "$j")" == running ]]; then
        echo -e "  Now: $(jq -r '.keys // 0' <<< "$j") key(s), $(jq -r '.used_memory // "?"' <<< "$j")$(jq -r 'if .hit_ratio then ", \(.hit_ratio)% of the reads found" else "" end' <<< "$j")"
    else
        warn "The instance is not running — sudo cipi valkey restart ${app}  (journalctl -u $(_ocache_unit "$app"))"
    fi
    if [[ "$(jq -r .config.target <<< "$j")" == ".env" ]]; then
        case "$(jq -r .config.state <<< "$j")" in
            on) echo -e "  .env: ${GREEN}WP_REDIS_HOST, WP_REDIS_PORT, WP_REDIS_PASSWORD written${NC} ${DIM}($(jq -r .config.path <<< "$j"))${NC}" ;;
            *)  warn "The .env does not have Cipi's lines any more — write them again: sudo cipi cache ${app} object on" ;;
        esac
        if [[ "$(jq -r .config.wired <<< "$j")" == true ]]; then echo -e "  The project: ${GREEN}reads them${NC} ${DIM}($(jq -r .config.project_file <<< "$j"))${NC}"
        else echo -e "  The project: ${YELLOW}does not read them yet${NC}"; _ocache_env_howto "$app"; fi
    else
    case "$(jq -r .config.state <<< "$j")" in
        on) echo -e "  wp-config.php: ${GREEN}WP_REDIS_* written${NC} ${DIM}($(jq -r .config.path <<< "$j"))${NC}" ;;
        *)  warn "wp-config.php does not have Cipi's lines any more — write them again: sudo cipi cache ${app} object on" ;;
    esac
    fi
    case "$(jq -r .dropin <<< "$j")" in
        redis-cache) echo -e "  WordPress: ${GREEN}the Redis Object Cache drop-in is installed${NC}" ;;
        none)
            if [[ "$(jq -r .config.target <<< "$j")" == ".env" ]]; then
                echo -e "  WordPress: ${YELLOW}one step left${NC} — install and activate the plugin ${BOLD}Redis Object Cache${NC}, then: ${BOLD}$(_ocache_enable_cmd "$app")${NC}"
            else
                echo -e "  WordPress: ${YELLOW}one step left${NC} — install and activate the plugin ${BOLD}Redis Object Cache${NC}, then Settings → Redis → ${BOLD}Enable Object Cache${NC}"
            fi ;;
        *) warn "wp-content/object-cache.php is another plugin's ($(jq -r .dropin <<< "$j")): it does not read the WP_REDIS_* lines — replace it with Redis Object Cache's" ;;
    esac
    echo -e "  ${DIM}Empty it: ${CYAN}sudo cipi cache ${app} object flush${NC}${DIM} — more memory: sudo cipi cache ${app} object memory 128mb${NC}\n"
}

_ocache_on() {   # <app> [--memory=64mb]
    local app="$1"; shift
    if ocache_dotenv "$app"; then _ocache_on_dotenv "$app" "$@"; return 0; fi
    unset ARG_memory 2>/dev/null || true
    parse_args "$@"
    local cfg mem tmp conflict port pass created=false rc=0 same=false dropin
    cfg=$(_ocache_need_wordpress "$app") || exit 1
    if [[ -n "${ARG_memory:-}" ]]; then
        mem=$(_ocache_memory_norm "$ARG_memory") || { error "Invalid --memory '${ARG_memory}' — megabytes or gigabytes, 16mb to 8gb (64mb, 256mb, 1gb)"; exit 1; }
    else
        mem=$(ocache_memory "$app")
    fi
    valkey_available || { error "valkey-server is not installed on this server"; exit 1; }
    command -v systemctl >/dev/null 2>&1 || { error "The object cache is a Valkey instance run by systemd, and this server has no systemctl"; exit 1; }
    tmp=$(mktemp -d) || exit 1
    # shellcheck disable=SC2064
    trap "rm -rf '${tmp}'" EXIT
    app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null && [[ -s "${tmp}/cur" ]] || { error "Could not read ${cfg} as '${app}'"; exit 1; }
    _ocache_strip "${tmp}/cur" "${tmp}/base" || { error "Could not read ${cfg}"; exit 1; }
    conflict=$(_ocache_conflict "${tmp}/base")
    if [[ -n "$conflict" ]]; then
        error "${cfg} defines ${conflict} itself — it would win over Cipi's lines. Remove the WP_REDIS_* lines of your own, then: sudo cipi cache ${app} object on"
        exit 1
    fi
    if ocache_enabled "$app" && valkey_has_instance "$app" && [[ "$(_ocache_config_state "${tmp}/cur")" == on && "$mem" == "$(ocache_memory "$app")" ]]; then
        same=true
    fi
    if [[ "$same" == true ]]; then
        info "The object cache of '${app}' is on already (${mem})"
        return 0
    fi
    if [[ "$mem" != "$(valkey_instance_maxmemory "$app" 2>/dev/null)" ]] || ! valkey_has_instance "$app"; then
        cache_memory_check "$app" object "$(_cache_size_mb "$mem")" || exit 1
    fi

    if valkey_has_instance "$app"; then
        if [[ "$(valkey_instance_profile "$app")" != cache ]]; then
            error "'${app}' has a Valkey instance that is not an object cache ($(_ocache_unit "$app")) — left as it is"
            exit 1
        fi
        port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app")
        if [[ "$(valkey_instance_maxmemory "$app")" != "$mem" ]]; then
            valkey_instance_set_maxmemory "$app" "$mem" || { error "Could not give the instance of '${app}' ${mem}"; exit 1; }
        fi
        systemctl enable --now "$(_ocache_unit "$app")" >/dev/null 2>&1 || true
        _valkey_wait "$port" "$pass" || { error "The Valkey of '${app}' does not answer — journalctl -u $(_ocache_unit "$app")"; exit 1; }
    else
        step "${app}: starting a Valkey of its own (${mem}, nothing saved to disk)..."
        valkey_instance_create "$app" "" "" "$mem" "" cache \
            || { error "Could not start a Valkey for '${app}' (journalctl -u $(_ocache_unit "$app"))"; exit 1; }
        port="$VALKEY_NEW_PORT"; pass="$VALKEY_NEW_PASS"; created=true
    fi

    if ! OC_BLOCK="$(_ocache_block "$app" on "$port" "$pass")"$'\n' _ocache_insert "${tmp}/base" "${tmp}/new"; then
        [[ "$created" == true ]] && valkey_instance_remove "$app"
        error "${cfg} has neither the line \"That's all, stop editing!\" nor the one that loads wp-settings.php: Cipi does not know where to write — add these lines yourself above the one that loads wp-settings.php, after: sudo cipi cache ${app} object on --memory=${mem}"
        exit 1
    fi
    _ocache_config_write "$app" "$cfg" < "${tmp}/new" || rc=$?
    if (( rc != 0 )); then
        [[ "$created" == true ]] && valkey_instance_remove "$app"
        case "$rc" in
            2) error "${cfg} is not a plain file (a link?) — Cipi writes only the app's own file" ;;
            3) error "php -l refused wp-config.php with Cipi's lines in it — nothing was changed" ;;
            *) error "Could not write ${cfg} as '${app}' — nothing was changed" ;;
        esac
        exit 1
    fi
    vault_read apps.json | jq --arg a "$app" --arg m "$mem" --argjson p "$port" \
        '.[$a].object_cache = {enabled: true, memory: $m} | .[$a].valkey_port = $p' | vault_write apps.json
    ensure_apps_json_api_access
    _ocache_fpm_refresh "$app"
    log_action "OBJECT CACHE ON: ${app} memory=${mem} port=${port}"
    cipi_notify \
        "Cipi object cache on: ${app} on $(hostname)" \
        "A WordPress object cache on Valkey was turned on.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nMemory: ${mem}\nTime: $(notify_now)" \
        app_cache
    success "Object cache on for '${app}' — a Valkey of its own, ${mem} at most; WP_REDIS_* written in $(basename -- "$cfg")"
    dropin=$(_ocache_dropin "$app" "$cfg")
    case "$dropin" in
        redis-cache) echo -e "  ${DIM}The Redis Object Cache drop-in is there: WordPress uses it from the next request (Settings → Redis says Connected).${NC}" ;;
        none) echo -e "  ${BOLD}One step in WordPress:${NC} Plugins → Add New → ${BOLD}Redis Object Cache${NC} → Install, Activate; then Settings → Redis → ${BOLD}Enable Object Cache${NC}" ;;
        *) warn "wp-content/object-cache.php is another plugin's (${dropin}): it does not read WP_REDIS_* — disable that object cache and enable Redis Object Cache's" ;;
    esac
    echo -e "  ${DIM}Check: sudo cipi cache ${app} object — keys and reads found grow as the site is used${NC}"
}

_ocache_off() {   # <app>
    if ocache_dotenv "$1"; then _ocache_off_dotenv "$1"; return 0; fi
    local app="$1" cfg tmp state dropin rc=0 block="" own=false
    # The app's object cache instance — never a Laravel app's own Valkey.
    if valkey_has_instance "$app" && [[ "$(valkey_instance_profile "$app")" == cache ]]; then own=true; fi
    if ! ocache_enabled "$app" && [[ "$own" != true ]]; then
        if _ocache_cleanable "$app" && cfg=$(ocache_wp_config "$app" 2>/dev/null); then
            tmp=$(mktemp -d) || exit 1
            # shellcheck disable=SC2064
            trap "rm -rf '${tmp}'" EXIT
            if app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null && [[ "$(_ocache_config_state "${tmp}/cur")" == disabled ]] \
               && [[ "$(_ocache_dropin "$app" "$cfg")" == none ]]; then
                # The drop-in is gone since: the WP_REDIS_DISABLED line can go too.
                _ocache_strip "${tmp}/cur" "${tmp}/new" && _ocache_config_write "$app" "$cfg" < "${tmp}/new" \
                    && { success "Cipi's lines removed from $(basename -- "$cfg") — the drop-in is gone"; return 0; }
            fi
        fi
        info "The object cache of '${app}' is off already"
        return 0
    fi
    if _ocache_cleanable "$app" && cfg=$(ocache_wp_config "$app" 2>/dev/null); then
        tmp=$(mktemp -d) || exit 1
        # shellcheck disable=SC2064
        trap "rm -rf '${tmp}'" EXIT
        if app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null && [[ -s "${tmp}/cur" ]]; then
            state=$(_ocache_config_state "${tmp}/cur")
            dropin=$(_ocache_dropin "$app" "$cfg")
            _ocache_strip "${tmp}/cur" "${tmp}/base"
            if [[ "$dropin" == redis-cache ]]; then
                # With the drop-in there and no WP_REDIS_HOST, the plugin would
                # try the server's shared Valkey at every request.
                block="$(_ocache_block "$app" disabled)"$'\n'
            fi
            if [[ -n "$block" ]]; then
                OC_BLOCK="$block" _ocache_insert "${tmp}/base" "${tmp}/new" || cp "${tmp}/base" "${tmp}/new"
            else
                cp "${tmp}/base" "${tmp}/new"
            fi
            if [[ "$state" != none || -n "$block" ]]; then
                _ocache_config_write "$app" "$cfg" < "${tmp}/new" || rc=$?
                (( rc == 0 )) || { error "Could not write ${cfg} as '${app}' — the object cache is left on"; exit 1; }
                _ocache_fpm_refresh "$app"
            fi
        fi
    fi
    if [[ "$own" == true ]]; then
        valkey_instance_remove "$app"
        vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache) | del(.[$a].valkey_port)' | vault_write apps.json
    else
        vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache)' | vault_write apps.json
    fi
    ensure_apps_json_api_access
    log_action "OBJECT CACHE OFF: ${app}"
    cipi_notify \
        "Cipi object cache off: ${app} on $(hostname)" \
        "The WordPress object cache on Valkey was turned off.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        app_cache
    success "Object cache off for '${app}' — its Valkey and its memory are gone, WordPress asks MariaDB again"
    if [[ -n "$block" ]]; then
        echo -e "  ${DIM}The drop-in of Redis Object Cache is still in wp-content: wp-config.php says WP_REDIS_DISABLED, so it stays quiet. In WordPress: Settings → Redis → Disable Object Cache, then: sudo cipi cache ${app} object off${NC}"
    fi
}

_ocache_memory_cmd() {   # <app> [size]
    local app="$1" arg="${2:-}" mem
    if [[ -z "$arg" || "$arg" == --* ]]; then
        echo -e "  The object cache of '${app}' may take ${BOLD}$(ocache_memory "$app")${NC}$(ocache_enabled "$app" || echo " ${DIM}(it is off)${NC}")"
        return 0
    fi
    ocache_supported "$app" || ocache_dotenv "$app" || { error "'${app}' is not a custom PHP app — the object cache is for WordPress"; exit 1; }
    mem=$(_ocache_memory_norm "$arg") || { error "Invalid size '${arg}' — megabytes or gigabytes, 16mb to 8gb (64mb, 256mb, 1gb)"; exit 1; }
    [[ "$mem" == "$(ocache_memory "$app")" ]] && { info "The object cache of '${app}' may take ${mem} already"; return 0; }
    if ocache_enabled "$app"; then
        cache_memory_check "$app" object "$(_cache_size_mb "$mem")" || exit 1
        valkey_instance_set_maxmemory "$app" "$mem" || { error "Could not give the Valkey of '${app}' ${mem}"; exit 1; }
    fi
    vault_read apps.json | jq --arg a "$app" --arg m "$mem" '.[$a].object_cache = ((.[$a].object_cache // {enabled: false}) | .memory = $m)' | vault_write apps.json
    ensure_apps_json_api_access
    log_action "OBJECT CACHE MEMORY: ${app} ${mem}"
    success "The object cache of '${app}' may take ${mem}$(ocache_enabled "$app" && echo " — what it holds stays" || echo " — when it is turned on")"
}

_ocache_flush() {   # <app>
    local app="$1" port pass n
    ocache_enabled "$app" && valkey_has_instance "$app" || { info "The object cache of '${app}' is off — nothing to empty"; return 0; }
    port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app")
    n=$(_valkey_dbsize "$port" "$pass")
    [[ "$(_valkey_cli "$port" "$pass" FLUSHALL || true)" == "OK" ]] || { error "The Valkey of '${app}' refused to empty — sudo cipi valkey restart ${app}"; exit 1; }
    log_action "OBJECT CACHE FLUSHED: ${app} (${n})"
    success "Object cache of '${app}' emptied — ${n:-0} key(s); WordPress fills it again as pages are asked for"
}

# ── cipi sync ────────────────────────────────────────────────
# An app imported with its object cache on: its wp-config.php names the
# instance it had on the server it left. It gets one here — with the same
# port and password when the port is free, so the file stays as it is; on
# another port otherwise, and Cipi's lines follow. Where no instance can be
# started, the lines say WP_REDIS_DISABLED and the cache is off.
ocache_sync_adopt() {   # <app>
    local app="${1:-}" cfg tmp want port pass mem
    _ocache_app_ok "$app" || return 0
    ocache_enabled "$app" || return 0
    if ocache_dotenv "$app"; then
        # Bedrock, Radicle: the .env came with the app and names the instance it had.
        local envf; envf=$(_ocache_env_file "$app")
        tmp=$(mktemp -d) || return 1
        app_read "$app" "$envf" > "${tmp}/cur" 2>/dev/null || : > "${tmp}/cur"
        want=$(_ocache_env_target "${tmp}/cur"); mem=$(ocache_memory "$app")
        _ocache_env_strip "${tmp}/cur" "${tmp}/base"
        if ! valkey_has_instance "$app"; then
            if ! valkey_available || ! valkey_instance_create "$app" "${want%% *}" "${want#* }" "$mem" "" cache; then
                { cat "${tmp}/base"; [[ -s "${tmp}/base" && -n "$(tail -c1 "${tmp}/base")" ]] && echo; _ocache_env_block "$app" disabled; } > "${tmp}/new"
                _ocache_env_write "$app" "$envf" < "${tmp}/new" || true
                vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache) | del(.[$a].valkey_port)' | vault_write apps.json
                warn "${app}: no Valkey could be started for its object cache — off (later: sudo cipi cache ${app} object on)"
                rm -rf "$tmp"; return 1
            fi
        fi
        port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app")
        app_set_json "$app" valkey_port "$port"
        if [[ "$want" != "${port} ${pass}" ]]; then
            { cat "${tmp}/base"; [[ -s "${tmp}/base" && -n "$(tail -c1 "${tmp}/base")" ]] && echo; _ocache_env_block "$app" on "$port" "$pass"; } > "${tmp}/new"
            _ocache_env_write "$app" "$envf" < "${tmp}/new" || warn "${app}: could not point its .env at 127.0.0.1:${port}"
        fi
        _ocache_legacy_strip "$app"
        rm -rf "$tmp"
        return 0
    fi
    _ocache_cleanable "$app" || return 0
    cfg=$(ocache_wp_config "$app" 2>/dev/null) || return 0
    tmp=$(mktemp -d) || return 1
    app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null || { rm -rf "$tmp"; return 1; }
    want=$(_ocache_config_target "${tmp}/cur")
    mem=$(ocache_memory "$app")
    if ! valkey_has_instance "$app"; then
        # A custom app whose repository is Bedrock or Radicle (on since before
        # 6.0.0) gets no instance here: its lines say off, as where none can start.
        if ! ocache_supported "$app" || ! valkey_available || ! valkey_instance_create "$app" "${want%% *}" "${want#* }" "$mem" "" cache; then
            _ocache_strip "${tmp}/cur" "${tmp}/base"
            OC_BLOCK="$(_ocache_block "$app" disabled)"$'\n' _ocache_insert "${tmp}/base" "${tmp}/new" \
                && _ocache_config_write "$app" "$cfg" < "${tmp}/new" || true
            vault_read apps.json | jq --arg a "$app" 'del(.[$a].object_cache) | del(.[$a].valkey_port)' | vault_write apps.json
            warn "${app}: no Valkey could be started for its object cache — off (later: sudo cipi cache ${app} object on)"
            rm -rf "$tmp"
            return 1
        fi
    fi
    port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app")
    app_set_json "$app" valkey_port "$port"
    if [[ "$want" != "${port} ${pass}" ]]; then
        _ocache_strip "${tmp}/cur" "${tmp}/base"
        OC_BLOCK="$(_ocache_block "$app" on "$port" "$pass")"$'\n' _ocache_insert "${tmp}/base" "${tmp}/new" \
            && _ocache_config_write "$app" "$cfg" < "${tmp}/new" \
            || warn "${app}: could not point wp-config.php at 127.0.0.1:${port}"
    fi
    rm -rf "$tmp"
    return 0
}

ocache_command() {   # <app> [sub] [args…]
    local app="$1"; shift || true
    local sub="${1:-status}"
    [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status|show)    _ocache_status "$app" "$@" ;;
        on|enable)      _ocache_on "$app" "$@" ;;
        off|disable)    _ocache_off "$app" ;;
        memory|size)    _ocache_memory_cmd "$app" "$@" ;;
        flush|clear)    _ocache_flush "$app" ;;
        *) error "Use: cipi cache ${app} object on [--memory=64mb] | off | memory <size> | flush | status [--json]"; exit 1 ;;
    esac
}
