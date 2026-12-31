#!/bin/bash
#############################################
# Cipi — Where a Laravel app keeps its own cache
#
# Not the page cache of nginx (cache.sh), nor the object cache of WordPress
# (object-cache.sh): what the app writes with Cache::put() and remember().
# Laravel calls it the store, and reads it from CACHE_STORE (CACHE_DRIVER
# before Laravel 11). To change it was a line in the .env, the cached config
# made again, and the workers and Octane restarted, each of which is easy to
# forget: the site then writes to one cache and the workers read another.
#
#   cipi cache <app> store                       where it is  [--json]
#   cipi cache <app> store redis|file|database   move it
#
# The app is asked first, as it is deployed: whether its config reads the
# variable, and whether something put in that store comes back. Until then
# nothing is changed. The .env is the only place it is written: there is
# nothing of it in apps.json.
#############################################

_cstore_libs() {
    # shellcheck source=/dev/null
    declare -f _valkey_app_target >/dev/null 2>&1 || source "${CIPI_LIB}/valkey.sh"
    # shellcheck source=/dev/null
    declare -f _env_set_key >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
}

cstore_command() {   # <app> [redis|file|database|status] [--json]
    local app="$1" to="${2:-status}" kind
    kind=$(app_kind "$app")
    if [[ "$kind" == "wordpress" ]]; then
        error "WordPress keeps its cache in an object cache: cipi cache ${app} object on"
        exit 1
    elif [[ "$kind" != "laravel" ]]; then
        error "Only for Laravel apps on PHP: where '${app}' keeps its cache is in its own config"
        exit 1
    fi
    _cstore_libs
    case "$to" in
        status|--json) _cstore_status "$app" "$@" ;;
        redis|file|database) _cstore_move "$app" "$to" ;;
        memory|disk)
            error "The app's own cache is on redis, file or database. Where nginx keeps its pages: cipi cache ${app} storage ${to}"
            exit 1 ;;
        *) error "Use: cipi cache ${app} store redis|file|database, or status [--json]"; exit 1 ;;
    esac
}

# ── The app, asked ───────────────────────────────────────────

# A few lines of PHP in the release being served, as the app's user. The two
# variables are given to the process, and Laravel does not replace one that is
# there with the .env's; nor is the cached config read (APP_CONFIG_CACHE). So
# the answer is about what the .env would do, before it is written. Prints
# "none" with no release to ask, "no <why>" when the app does not start.
_cstore_php() {   # <app> <CACHE_STORE> <CACHE_DRIVER> <code>
    local app="$1" php out code
    php=$(app_get "$app" php)
    [[ "$php" =~ ^[0-9]\.[0-9]$ ]] || { echo none; return 0; }
    # shellcheck disable=SC2016
    code='
        try {
            require "vendor/autoload.php";
            $app = require "bootstrap/app.php";
            '"$4"'
            echo "\nCIPI_CACHE=", $say, "\n";
        } catch (Throwable $e) {
            echo "\nCIPI_CACHE=no ", substr(preg_replace("/[^\x20-\x5b\x5d-\x7e]+/", " ", $e->getMessage()), 0, 240), "\n";
        }'
    # shellcheck disable=SC2016
    out=$(app_sh "$app" '
        cd "$1/current" 2>/dev/null && [[ -f artisan && -f vendor/autoload.php && -f bootstrap/app.php ]] || { echo "CIPI_CACHE=none"; exit 0; }
        export APP_CONFIG_CACHE=/nonexistent/config.php CACHE_STORE="$4" CACHE_DRIVER="$5"
        exec timeout 60 "/usr/bin/php$2" -r "$3" -- "$4"' \
        "/home/${app}" "$php" "$code" "$2" "$3" 2>/dev/null < /dev/null || true)
    out=$(sed -n 's/^CIPI_CACHE=//p' <<< "$out" | tail -n 1)
    echo "${out:-no the app does not start: cipi app artisan ${app} about}"
}

# Which variable its config reads: CACHE_STORE, CACHE_DRIVER, "fixed <name>"
# when config/cache.php names a store itself. Only the config is loaded: an app
# that uses its cache while it starts would stop at a store with this name.
_cstore_key() {   # <app>
    local said
    # shellcheck disable=SC2016
    said=$(_cstore_php "$1" cipi.store cipi.driver '
            $app->bootstrapWith([Illuminate\Foundation\Bootstrap\LoadEnvironmentVariables::class, Illuminate\Foundation\Bootstrap\LoadConfiguration::class]);
            $say = "is ".$app->make("config")->get("cache.default");')
    case "$said" in
        "is cipi.store")  echo CACHE_STORE ;;
        "is cipi.driver") echo CACHE_DRIVER ;;
        "is "*)           echo "fixed ${said#is }" ;;
        *)                echo "$said" ;;
    esac
}

# Something put in the store, read back and taken out: "ok", or "no <why>".
_cstore_try() {   # <app> <store>
    # shellcheck disable=SC2016
    _cstore_php "$1" "$2" "$2" '
            $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
            $store = $app->make("cache")->store($argv[1]);
            $key = "cipi-check-".bin2hex(random_bytes(8));
            if (!$store->put($key, "cipi", 30) || $store->get($key) !== "cipi") { throw new RuntimeException("what is put in it does not come back"); }
            $store->forget($key);
            $say = "ok";'
}

# The store of the cached config, which is what the site reads. Nothing
# without one: the site then reads the .env.
_cstore_cached() {   # <app>
    local app="$1" php
    php=$(app_get "$app" php)
    [[ "$php" =~ ^[0-9]\.[0-9]$ ]] || return 0
    # shellcheck disable=SC2016
    app_sh "$app" '
        f="$1/current/bootstrap/cache/config.php"; [[ -f "$f" ]] || exit 0
        exec timeout 20 "/usr/bin/php$2" -r "echo (require \$argv[1])[\"cache\"][\"default\"] ?? \"\";" -- "$f"' \
        "/home/${app}" "$php" 2>/dev/null < /dev/null || true
}

# What the .env says: "<variable>\t<store>". Both can be there, after an
# upgrade to Laravel 11: the first is what a config of today reads.
_cstore_env() {   # <env text>
    local k v
    for k in CACHE_STORE CACHE_DRIVER; do
        v=$(_valkey_env_get "$1" "$k")
        [[ -z "$v" ]] || { printf '%s\t%s\n' "$k" "$v"; return 0; }
    done
    printf 'CACHE_STORE\t\n'
}

# ── Moving it ────────────────────────────────────────────────

_cstore_move() {   # <app> <redis|file|database>
    local app="$1" to="$2" env="/home/${1}/shared/.env" text key was said cached prefix=""
    text=$(_valkey_env_text "$app")
    [[ -n "$text" ]] || { error "${env} not found or empty"; exit 1; }
    if [[ "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].aws.cache.attached // false')" == "true" ]]; then
        error "'${app}' has its cache on ElastiCache. First: cipi aws cache ${app} off"
        exit 1
    fi
    IFS=$'\t' read -r key was <<< "$(_cstore_env "$text")"
    cached=$(_cstore_cached "$app")
    if [[ "$was" == "$to" && ( -z "$cached" || "$cached" == "$to" ) ]]; then
        info "The cache of '${app}' is on ${to} already"
        _cstore_status "$app"
        return 0
    fi

    said=$(_cstore_key "$app")
    case "$said" in
        CACHE_STORE|CACHE_DRIVER) key="$said" ;;
        none) ;;
        fixed\ *)
            error "config/cache.php of '${app}' says '${said#fixed }' itself and reads no CACHE_STORE: nothing was changed"
            echo -e "  In it: ${CYAN}'default' => env('CACHE_STORE', '${to}'),${NC} then a deploy, then this command again."
            exit 1 ;;
        *) error "'${app}' could not be asked: ${said#no }"; echo -e "  Its cache is where it was."; exit 1 ;;
    esac

    # What the site uses, where its config is cached; the .env may say another.
    was="${cached:-$was}"
    valkey_env_keep "$app" || exit 1
    if [[ "$to" == redis ]]; then
        valkey_app_ready "$app" "$text" || exit 1
        # On the server's Valkey the keys of every app are side by side, under
        # a prefix Laravel makes of APP_NAME, and two apps may have the same.
        if [[ "$VALKEY_APP_TARGET" == shared && -z "$(_valkey_env_get "$text" CACHE_PREFIX)" ]]; then prefix="${app}-cache-"; fi
    fi
    step "Trying ${to} from '${app}'..."
    said=$(_cstore_try "$app" "$to")
    if [[ "$said" == no\ * ]]; then
        valkey_env_back "$app"
        error "'${app}' cannot keep its cache on ${to}: ${said#no }"
        echo -e "  It is where it was."
        [[ "$to" != database ]] || echo -e "  ${DIM}No cache table: php artisan make:cache-table (cache:table before Laravel 11), then deploy.${NC}"
        exit 1
    fi

    step "Moving the cache of '${app}' to ${to}..."
    _env_set_key "$env" "$key" "$to" || { error "Could not write ${env}"; exit 1; }
    # Read by nothing before Laravel 11, but the .env must not say two things.
    if [[ "$key" == CACHE_DRIVER && -n "$(_valkey_env_get "$text" CACHE_STORE)" ]]; then _env_set_key "$env" CACHE_STORE "$to"; fi
    [[ -z "$prefix" ]] || _env_set_key "$env" CACHE_PREFIX "$prefix"
    app_as "$app" chmod 640 "$env" < /dev/null
    if ! valkey_config_again "$app"; then
        # Back as it was: the site would go on with the old store, and what
        # starts from now on would use the new one.
        valkey_env_back "$app"
        error "config:cache failed: the .env of '${app}' is as it was (cipi app artisan ${app} config:cache says why)"
        exit 1
    fi
    # Workers, Horizon, Octane and Reverb keep the config they started with.
    [[ ! -f "/etc/supervisor/conf.d/${app}.conf" ]] || step "Restarting its workers (each finishes the job it is on)..."
    _valkey_workers "$app" restart
    _cstore_lambda "$app" "$to"
    log_action "CACHE STORE: ${app} ${was:-?} -> ${to}"
    success "The cache of '${app}' is on ${to}"
    case "$was" in
        # Not for Redis: cache:clear empties the cache of every app on a shared one.
        file|database) echo -e "  ${DIM}Nothing is copied: what was on ${was} stays there, and is read again if you go back. To delete it: cipi app artisan ${app} cache:clear ${was}${NC}" ;;
        redis)         echo -e "  ${DIM}Nothing is copied: what was on Redis stays there until it expires.${NC}" ;;
    esac
    return 0
}

# The app on Lambda (cipi serverless) reads its settings from what was sent there.
_cstore_lambda() {   # <app> <store>
    [[ -n "$(vault_read apps.json | jq -r --arg a "$1" '.[$a].serverless.mode // empty')" ]] || return 0
    [[ "$2" != file ]] || warn "'${1}' runs on Lambda too, where each instance has a disk of its own: on file, each has a cache of its own. redis or database is one for all"
    step "Lambda gets the new settings..."
    # shellcheck source=/dev/null
    declare -f _sls_env_cmd >/dev/null 2>&1 || source "${CIPI_LIB}/serverless.sh"
    ( _sls_env_cmd sync "$1" ) >/dev/null 2>&1 || warn "Lambda still has the old settings: sudo cipi serverless env sync ${1}"
    return 0
}

# ── Where it is ──────────────────────────────────────────────

_cstore_status() {   # <app> [--json]
    local app="$1" text key store cached target="" port="" pass="" host="" answers=null
    text=$(_valkey_env_text "$app")
    IFS=$'\t' read -r key store <<< "$(_cstore_env "$text")"
    cached=$(_cstore_cached "$app")
    if [[ "${cached:-$store}" == redis || "$store" == redis ]]; then
        target=$(_valkey_app_target "$app" "$text")
        case "$target" in
            own)    port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app") ;;
            shared) port="${VALKEY_SHARED_PORT}"; pass=$(valkey_shared_pass) ;;
            external) host=$(_valkey_env_get "$text" REDIS_HOST) ;;
        esac
        if [[ -n "$port" ]]; then
            host=127.0.0.1
            [[ "$(_valkey_cli "$port" "$pass" PING 2>/dev/null || true)" == "PONG" ]] && answers=true || answers=false
        fi
    fi
    if [[ " $* " == *" --json "* ]]; then
        jq -n --arg a "$app" --arg s "$store" --arg k "$key" --arg c "$cached" --arg t "$target" --arg h "$host" --arg p "$port" --argjson up "$answers" '
            def n: if . == "" then null else . end;
            {app: $a, store: ($s | n), variable: $k, cached_config: ($c | n),
             redis: (if $t == "" then null else {at: $t, host: ($h | n), port: ($p | n | if . then tonumber else . end), answers: $up} end)}'
        return 0
    fi
    echo -e "  Cache of '${app}': ${CYAN}${store:-not set, so what its config says}${NC} ${DIM}(${key} in the .env)${NC}"
    case "$target" in
        own|shared)
            if [[ "$answers" == true ]]; then echo -e "  Valkey: ${CYAN}${target}, ${host}:${port}${NC}"
            else warn "The Valkey of '${app}' (${target}) does not answer on ${host}:${port}"; fi ;;
        external) echo -e "  Valkey: ${CYAN}elsewhere${host:+ (${host})}${NC}" ;;
        none)     warn "The .env names no Redis. Repair: cipi cache ${app} store redis" ;;
    esac
    if [[ -n "$cached" && -n "$store" && "$cached" != "$store" ]]; then
        warn "The site still uses ${cached}: its cached config is older than the .env. Repair: cipi cache ${app} store ${store}"
    fi
    echo -e "  ${DIM}cipi cache ${app} store redis|file|database moves it${NC}"
    return 0
}
