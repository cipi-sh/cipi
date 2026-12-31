#!/bin/bash
#############################################
# Cipi — the preview of a branch
#
#   cipi preview create <app> <branch>   [--db=empty|copy|none] [--no-deploy] [--no-ssl] [--keep]
#   cipi app feature-branch <app> <branch>      the same command, from the app's side
#   cipi preview list [app] [--json]
#   cipi preview keep <preview> on|off          on: not removed with its branch
#   cipi preview delete <preview> [--yes]       or: cipi preview delete <app> <branch>
#   cipi app feature-branch <app> <branch> --delete
#   cipi preview sweep [--cron]                 remove the ones whose branch is gone
#
# A preview is an app of its own — its own Linux user, home, PHP-FPM pool or
# process, database and certificate — made like the app it is a preview of
# (same type, PHP, repository, build), on another branch, under the server's
# domain (cipi server domain):
#
#   host       <app>-<branch>-<random>.<base>        e.g. shop-new-cart-7asfy.example.com
#   name       <app><branch><random>, letters and digits: it is the Linux user
#              and the database (a database cannot have "-" in its name here)
#   database   new and empty, named like the preview; --db=copy fills it with
#              the app's; --db=none makes none (not for a Laravel app)
#   .env       the app's, without what is the app's own (keys, database,
#              URLs, Valkey, Reverb, search): those are the preview's
#   cipi.yml   its environment label is "preview": the repository's
#              cipi-preview.yml is read before cipi.yml, when it has one
#   webhook    its own, on the server's domain: a push to the branch deploys it
#
# It goes when the branch goes. The Git webhook of the preview notes the
# deletion (~/.cipi/branch-deleted); `cipi preview sweep` — every five
# minutes, /etc/cron.d/cipi-preview — asks the repository itself and removes
# the preview only when the repository answers and has no such branch. A
# preview without a webhook is asked about every half hour. --keep, or
# `cipi preview keep <preview> on`, leaves it where it is.
#############################################

[[ -z "${CIPI_BIN:-}" ]] && CIPI_BIN="/usr/local/bin/cipi"
[[ -z "${CIPI_PREVIEW_STATE:-}" ]] && CIPI_PREVIEW_STATE="/var/lib/cipi/preview"
# How often a preview nobody flagged is asked about (seconds).
[[ -z "${CIPI_PREVIEW_RECHECK:-}" ]] && CIPI_PREVIEW_RECHECK=1800

# "feature/New_Cart!" → "feature-new-cart": what a host name takes.
_preview_slug() {   # <branch>
    printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-24 | sed -E 's/-+$//'
}

# Five letters and digits.
_preview_rand() {
    local r=""
    while [[ ${#r} -lt 5 ]]; do
        r+=$(openssl rand -base64 24 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr -dc 'a-z0-9')
    done
    printf '%s' "${r:0:5}"
}

# The name of the preview: the app, the branch and the random part, without
# what a Linux user and a database cannot have in a name. 27 characters at most.
_preview_name() {   # <app> <slug> <rand>
    local slug="${2//-/}"
    printf '%s%s%s' "${1:0:12}" "${slug:0:10}" "$3"
}

# The preview of an app's branch, if it has one.
_preview_find() {   # <app> <branch>
    vault_read apps.json 2>/dev/null | jq -r --arg a "$1" --arg b "$2" \
        'to_entries[] | select((.value.preview_of // "") == $a and (.value.branch // "") == $b) | .key' 2>/dev/null | head -n 1
}

_preview_names() {   # [app]
    vault_read apps.json 2>/dev/null | jq -r --arg a "${1:-}" \
        'to_entries[] | select((.value.preview_of // "") != "" and ($a == "" or .value.preview_of == $a)) | .key' 2>/dev/null || true
}

# What is the app's own in its .env, and stays out of a preview's: its keys,
# its database, its URLs, its Valkey, Reverb and search. Everything else is
# carried over. Run as the preview's user (app_call), reading stdin.
_preview_env_copy() {
    local dst_env="$1" line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
        key="${line%%=*}"
        case "$key" in
            APP_KEY|APP_ENV|APP_URL|APP_SECRET|APP_DEBUG|DEFAULT_URI|ASSET_URL|SESSION_DOMAIN|SANCTUM_STATEFUL_DOMAINS) continue ;;
            DB_*|DATABASE_URL|MESSENGER_TRANSPORT_DSN|CIPI_*|OCTANE_*|REVERB_*|VITE_REVERB_*) continue ;;
            # The preview's worker reads the database. With the app's redis its
            # jobs went to the shared Valkey under the app's own key prefix
            # (the same APP_NAME): nothing of the preview's read them, and an
            # app that is on the shared Valkey ran them as its own.
            QUEUE_CONNECTION) case "${line#*=}" in redis*|\"redis\"*|\'redis\'*) continue ;; esac ;;
            MEILISEARCH_*|SCOUT_PREFIX|REDIS_HOST|REDIS_PORT|REDIS_PASSWORD|REDIS_USERNAME|REDIS_URL) continue ;;
            WP_HOME|WP_SITEURL|WP_ENV|WP_ENVIRONMENT_TYPE|AUTH_KEY|SECURE_AUTH_KEY|LOGGED_IN_KEY|NONCE_KEY|*_SALT) continue ;;
            PORT|HOST|NODE_ENV) continue ;;
            # The app's own keys in the cache: a preview is on the shared Valkey,
            # and with them it would read and overwrite the app's, or another preview's.
            CACHE_PREFIX) continue ;;
        esac
        _env_set_or_add "$dst_env" "$key" "${line#*=}"
        case "$line" in
            CACHE_STORE=redis|CACHE_DRIVER=redis) _env_set_or_add "$dst_env" CACHE_PREFIX "$(basename "${dst_env%/shared/.env}")-cache-" ;;
        esac
    done
}

# The arguments of `cipi app create` that make an app like <src>, on another
# branch and host: in PREVIEW_ARGS. 1 for a type that has no previews.
_preview_create_args() {   # <src> <name> <host> <branch> <db mode>
    local src="$1" name="$2" host="$3" branch="$4" db_mode="$5"
    local kind engine docroot nb v
    kind=$(app_kind "$src")
    PREVIEW_ARGS=(--user="$name" --domain="$host" --repository="$(app_get "$src" repository)" --branch="$branch"
                  --env=preview --php="$(app_get "$src" php)" --valkey=shared)
    [[ "$(app_get "$src" git_public)" == "true" ]] && PREVIEW_ARGS+=(--public)
    # The engine of the app's own database: a Laravel app's, or the one made with the app.
    engine=$(app_get "$src" engine)
    [[ -n "$engine" ]] || engine=$(vault_read apps.json | jq -r --arg a "$src" '.[$a].databases[0].engine // empty' 2>/dev/null || true)
    docroot=$(app_get "$src" docroot)
    nb=$(app_get "$src" node_build)
    # An app on SQLite has previews on SQLite. One whose database is elsewhere:
    # a new one here, SQLite where there is no database server — never its own.
    if [[ "$(app_get "$src" db_at)" == "sqlite" && "$db_mode" != "none" ]]; then
        case "$kind" in laravel|symfony|laravel-rust|laravel-go) PREVIEW_ARGS+=(--sqlite) ;; esac
    fi
    case "$kind" in
        laravel)
            [[ -n "$engine" ]] && PREVIEW_ARGS+=(--engine="$engine")
            if [[ -n "$(app_get "$src" octane)" ]]; then
                PREVIEW_ARGS+=(--octane=frankenphp)
            else
                # The preview runs the PHP files its app runs (cipi php entry).
                v=$(app_php_entry "$src"); PREVIEW_ARGS+=(--php-entry="${v:-off}")
            fi
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--node-build="$nb") ;;
        wordpress)
            PREVIEW_ARGS+=(--wordpress)
            [[ -n "$docroot" ]] && PREVIEW_ARGS+=(--docroot="$docroot")
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--node-build="$nb")
            [[ "$db_mode" == "none" ]] && PREVIEW_ARGS+=(--no-db) ;;
        symfony)
            PREVIEW_ARGS+=(--symfony)
            [[ -n "$docroot" ]] && PREVIEW_ARGS+=(--docroot="$docroot")
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--node-build="$nb")
            if [[ "$db_mode" == "none" ]]; then PREVIEW_ARGS+=(--no-db); elif [[ -n "$engine" ]]; then PREVIEW_ARGS+=(--engine="$engine"); fi ;;
        laravel-rust)
            PREVIEW_ARGS+=(--rust)
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--build="$nb")
            v=$(app_get "$src" node_health);  [[ -n "$v" ]] && PREVIEW_ARGS+=(--health-path="$v")
            v=$(app_get "$src" node_version); [[ -n "$v" ]] && PREVIEW_ARGS+=(--node-version="$v")
            [[ "$(app_get "$src" rust_queue)" == "true" ]] || PREVIEW_ARGS+=(--no-queue)
            [[ "$(app_get "$src" rust_scheduler)" == "true" ]] || PREVIEW_ARGS+=(--no-scheduler)
            if [[ "$db_mode" == "none" ]]; then PREVIEW_ARGS+=(--no-db); elif [[ -n "$engine" ]]; then PREVIEW_ARGS+=(--engine="$engine"); fi ;;
        laravel-go)
            PREVIEW_ARGS+=(--go)
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--build="$nb")
            v=$(app_get "$src" node_health);  [[ -n "$v" ]] && PREVIEW_ARGS+=(--health-path="$v")
            v=$(app_get "$src" node_version); [[ -n "$v" ]] && PREVIEW_ARGS+=(--node-version="$v")
            [[ "$(app_get "$src" go_queue)" == "true" ]] || PREVIEW_ARGS+=(--no-queue)
            [[ "$(app_get "$src" go_scheduler)" == "true" ]] || PREVIEW_ARGS+=(--no-scheduler)
            # Each Laravel Go app has an SSR port of its own: a preview renders as its app does.
            [[ "$(app_get "$src" go_ssr)" == "true" ]] && PREVIEW_ARGS+=(--ssr)
            v=$(app_get "$src" go_main); [[ -n "$v" ]] && PREVIEW_ARGS+=(--go-main="$v")
            if [[ "$db_mode" == "none" ]]; then PREVIEW_ARGS+=(--no-db); elif [[ -n "$engine" ]]; then PREVIEW_ARGS+=(--engine="$engine"); fi ;;
        node)
            PREVIEW_ARGS+=(--node="$(app_get "$src" node_mode)")
            v=$(app_get "$src" node_framework); [[ -n "$v" ]] && PREVIEW_ARGS+=(--framework="$v")
            [[ -n "$nb" ]] && PREVIEW_ARGS+=(--build="$nb")
            v=$(app_get "$src" node_version); [[ -n "$v" ]] && PREVIEW_ARGS+=(--node-version="$v")
            if [[ "$(app_get "$src" node_mode)" == "ssr" ]]; then
                v=$(app_get "$src" node_start);  [[ -n "$v" ]] && PREVIEW_ARGS+=(--start="$v")
                v=$(app_get "$src" node_health); [[ -n "$v" ]] && PREVIEW_ARGS+=(--health-path="$v")
            else
                v=$(app_get "$src" node_output); [[ -n "$v" ]] && PREVIEW_ARGS+=(--output="$v")
            fi
            v=$(app_get "$src" node_shared_dirs); [[ -n "$v" ]] && PREVIEW_ARGS+=(--shared-dirs="$v")
            # A Node app has a database only when one was made with it.
            if [[ "$db_mode" != "none" && -n "$engine" ]]; then PREVIEW_ARGS+=(--db="$name" --engine="$engine"); else PREVIEW_ARGS+=(--no-db); fi ;;
        *) return 1 ;;
    esac
    # Beyond what the type shares (cipi app edit --shared-dirs): the preview
    # keeps the same directories, in its own home (they start empty).
    v=$(app_get "$src" shared_dirs); [[ -n "$v" && "$kind" != "node" ]] && PREVIEW_ARGS+=(--shared-dirs="$v")
    return 0
}

# The database a preview was given, when it has one: "<engine> TAB <name>".
_preview_db() {   # <app>
    local app="$1" engine
    case "$(app_get "$app" db_at)" in sqlite) printf 'sqlite\t%s\n' "$app"; return 0 ;; external) return 0 ;; esac
    if [[ "$(app_get "$app" custom)" != "true" ]]; then
        engine=$(app_get "$app" engine); printf '%s\t%s\n' "${engine:-mariadb}" "$app"
        return 0
    fi
    vault_read apps.json | jq -r --arg a "$app" '(.[$a].databases // [])[0] | select(. != null) | "\(.engine // "mariadb")\t\(.name)"' 2>/dev/null || true
}

preview_create() {
    local src="${1:-}" branch="${2:-}"
    if [[ -z "$src" || -z "$branch" || "$src" == --* || "$branch" == --* ]]; then
        error "Usage: cipi preview create <app> <branch> [--db=empty|copy|none] [--no-deploy] [--no-ssl] [--keep]"
        exit 1
    fi
    shift 2
    unset ARG_db ARG_no_deploy ARG_no_ssl ARG_keep
    parse_args "$@"
    local db_mode="${ARG_db:-empty}" no_deploy="${ARG_no_deploy:-}" no_ssl="${ARG_no_ssl:-}" keep="${ARG_keep:-}"

    app_exists "$src" || { error "App '${src}' not found"; exit 1; }
    validate_git_branch "$branch" || { error "Invalid branch name '${branch}'"; exit 1; }
    case "$db_mode" in empty|copy|none) ;; *) error "Invalid --db '${db_mode}'. Use: empty (default), copy, none"; exit 1 ;; esac

    local base; base=$(server_domain)
    if [[ -z "$base" ]]; then
        error "Previews live under the server's domain, and none is set"
        echo "  A wildcard record that points here, then: cipi server domain set *.example.com"
        exit 1
    fi
    if [[ -n "$(app_get "$src" preview_of)" ]]; then
        error "'${src}' is itself the preview of '$(app_get "$src" preview_of)': make the preview from that app"
        exit 1
    fi
    local kind repository; kind=$(app_kind "$src"); repository=$(app_get "$src" repository)
    if [[ "$kind" == "custom" || -z "$repository" ]]; then
        error "'${src}' is a custom app: a preview is another release of a repository, and a custom app has none"
        exit 1
    fi
    if [[ "$kind" == "laravel" && "$db_mode" == "none" ]]; then
        error "A Laravel app always has its own database: --db=empty (default) or --db=copy"
        exit 1
    fi
    [[ "$branch" != "$(app_get "$src" branch)" ]] || { error "'${branch}' is the branch '${src}' itself deploys: a preview is of another branch"; exit 1; }
    local existing; existing=$(_preview_find "$src" "$branch")
    if [[ -n "$existing" ]]; then
        error "'${src}' already has a preview of '${branch}': ${existing} (https://$(app_get "$existing" domain))"
        echo "  Deploy it again: cipi deploy ${existing}   ·   remove it: cipi preview delete ${existing}"
        exit 1
    fi

    # Asked of the repository with the app's own key, before anything is made.
    # shellcheck source=/dev/null
    declare -f _git_ls_remote >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    local rc=0
    _git_ls_remote "$src" "$repository" "$branch" || rc=$?
    if [[ $rc -eq 2 ]]; then
        error "The repository of '${src}' has no branch '${branch}'"
        if git_remote_branches "$src" "$repository" && [[ -n "$GIT_REMOTE_BRANCHES" ]]; then echo "  It has: $(git_branches_shown)"; fi
        exit 1
    fi
    [[ $rc -eq 0 ]] || warn "Could not ask the repository about '${branch}'${GIT_ACCESS_ERROR:+ (${GIT_ACCESS_ERROR})} — going on"

    local slug rand name host try
    slug=$(_preview_slug "$branch"); [[ -n "$slug" ]] || slug="branch"
    for try in 1 2 3 4 5 6; do
        rand=$(_preview_rand)
        name=$(_preview_name "$src" "$slug" "$rand")
        host="${src}-${slug}-${rand}.${base}"
        if validate_username "$name" && ! app_exists "$name" && ! id "$name" &>/dev/null \
            && ! domain_is_used_by_other_app "$host" && ! domain_is_used_by_panel "$host"; then
            break
        fi
        name=""
    done
    [[ -n "$name" ]] || { error "Could not find a free name for the preview — try again"; exit 1; }
    validate_domain "$host" || { error "'${host}' is not a valid host name"; exit 1; }

    _preview_create_args "$src" "$name" "$host" "$branch" "$db_mode" || { error "A ${kind} app has no previews"; exit 1; }

    echo ""; info "Preview of '${src}', branch '${branch}' → ${name} (https://${host})"; echo ""
    # A command of its own: it stops where a create stops, and what it parses
    # is its own arguments. Nothing is asked: there is no terminal.
    if ! "$CIPI_BIN" app create "${PREVIEW_ARGS[@]}" < /dev/null; then
        error "The preview was not created"
        # What a stopped create left behind.
        if app_exists "$name"; then "$CIPI_BIN" app delete "$name" --force < /dev/null >/dev/null 2>&1 || true
        elif id "$name" &>/dev/null; then remove_app_linux_user "$name" >/dev/null 2>&1 || true; fi
        exit 1
    fi
    app_exists "$name" || { error "The preview was not created"; exit 1; }

    app_set "$name" preview_of "$src"
    [[ "$keep" == "true" ]] && app_set_json "$name" preview_keep true
    # The receiver now knows it answers for a preview (the deletion of its branch is noted).
    app_webhook_config_write "$name" || true
    log_action "PREVIEW CREATED: ${name} of ${src} branch=${branch} host=${host} db=${db_mode}"

    # The app's .env, without what is the app's own.
    local src_env="/home/${src}/shared/.env" dst_env="/home/${name}/shared/.env"
    if [[ -f "$src_env" && -f "$dst_env" ]]; then
        step "Environment..."
        declare -f _env_set_or_add >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
        { app_read "$src" "$src_env" || true; } \
            | app_call "$name" "_preview_env_copy _env_set_or_add" _preview_env_copy "$dst_env" \
            && success "The .env of '${src}', with the preview's own keys, database and URL" \
            || warn "Could not copy the .env of '${src}': cipi app env ${name}"
    fi

    # cipi.yml, applied after each deploy as it is for the app.
    if [[ "$(app_get "$src" yml_auto)" == "true" ]]; then
        "$CIPI_BIN" yml auto "$name" on < /dev/null >/dev/null 2>&1 \
            && info "cipi.yml is applied after each deploy, as for '${src}' (cipi-preview.yml first, when the repository has one)" || true
    fi

    # --db=copy: the app's data.
    local db_line="" db_engine="" db_name="" src_db="" src_engine=""
    db_line=$(_preview_db "$name"); db_engine="${db_line%%$'\t'*}"; db_name="${db_line#*$'\t'}"
    [[ -n "$db_line" ]] || { db_engine=""; db_name=""; }
    if [[ "$db_mode" == "copy" && -n "$db_name" ]]; then
        src_db=$(_preview_db "$src"); src_engine="${src_db%%$'\t'*}"; src_db="${src_db#*$'\t'}"
        if [[ "$src_engine" == "sqlite" && "$db_engine" == "sqlite" ]]; then
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/app-db.sh"
            local dump; dump="/var/log/cipi/backups/sqlite_${src}_preview_$(date +%Y%m%d_%H%M%S).sqlite.gz"
            mkdir -p /var/log/cipi/backups
            step "Copying the SQLite database of ${src}..."
            if app_db_sqlite_dump "$src" "$dump" && app_db_sqlite_restore "$name" "$dump"; then
                success "Database copied"
            else
                warn "The database was not copied — the preview's is empty"
            fi
            rm -f "$dump"
        elif [[ -n "$src_db" && "$src_engine" == "$db_engine" ]]; then
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/db.sh"
            local dump; dump="/var/log/cipi/backups/${db_engine}_${src_db}_preview_$(date +%Y%m%d_%H%M%S).sql.gz"
            mkdir -p /var/log/cipi/backups
            step "Copying database ${src_db} → ${db_name}..."
            if db_dump_database "$db_engine" "$src_db" "$dump" && db_restore_database "$db_engine" "$db_name" "$dump"; then
                success "Database copied"
            else
                warn "The database was not copied — ${db_name} is empty"
            fi
            rm -f "$dump"
        else
            warn "'${src}' has no database here to copy — the preview's is empty"
        fi
    fi

    # The certificate: the name is under the wildcard, so it already points here.
    local https=false
    if [[ "$no_ssl" != "true" ]]; then
        if "$CIPI_BIN" ssl install "$name" < /dev/null; then https=true; else warn "No certificate yet: cipi ssl install ${name}"; fi
    fi

    # The first deploy — when the repository can be read with the preview's key.
    local deployed=""
    if [[ "$no_deploy" == "true" ]]; then
        deployed="skipped"
    else
        rc=0; _git_ls_remote "$name" "$(app_get "$name" repository)" "$branch" || rc=$?
        if [[ $rc -eq 0 ]]; then
            if "$CIPI_BIN" deploy "$name" < /dev/null; then deployed="ok"; else deployed="failed"; fi
        else
            deployed="no-access"
        fi
    fi

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}PREVIEW: ${name}${NC}  ${DIM}of ${src}, branch ${branch}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  URL        ${CYAN}$([[ "$https" == true ]] && echo https || echo http)://${host}${NC}"
    [[ -n "$db_name" ]] && echo -e "  Database   ${CYAN}${db_name}${NC} ${DIM}(${db_engine}$([[ "$db_mode" == "copy" ]] && echo ", a copy of ${src}'s" || echo ", empty"))${NC}"
    case "$deployed" in
        ok)        echo -e "  Deploy     ${GREEN}released ✓${NC}" ;;
        failed)    echo -e "  Deploy     ${RED}failed${NC} ${DIM}— cipi deploy ${name} --log; then: cipi deploy ${name}${NC}" ;;
        no-access) echo -e "  Deploy     ${YELLOW}not run${NC} ${DIM}— the preview's deploy key cannot read the repository yet: cipi app deploy-key ${name}, then cipi deploy ${name}${NC}" ;;
        skipped)   echo -e "  Deploy     ${DIM}not run (--no-deploy): cipi deploy ${name}${NC}" ;;
    esac
    if [[ "$(app_get "$name" git_public)" == "true" ]]; then
        echo -e "  Push       ${DIM}the repository is not yours: no webhook — cipi deploy ${name}${NC}"
    elif [[ -n "$(app_get "$name" git_webhook_id)" ]]; then
        echo -e "  Push       ${GREEN}a push to '${branch}' deploys it${NC} ${DIM}($(app_webhook_url "$name"))${NC}"
    else
        echo -e "  Push       ${DIM}no webhook registered — by hand: cipi app webhook show ${name}${NC}"
    fi
    if [[ "$keep" == "true" ]]; then
        echo -e "  Removed    ${DIM}by hand only (--keep): cipi preview delete ${name}${NC}"
    else
        echo -e "  Removed    ${DIM}when '${branch}' is deleted from the repository, or: cipi preview delete ${name}${NC}"
    fi
    echo -e "  PREVIEW_NAME: ${name}"
    echo -e "  PREVIEW_URL: $([[ "$https" == true ]] && echo https || echo http)://${host}"
    echo ""
    [[ "$deployed" != "failed" ]]
}

_preview_json() {   # [app]
    local filter="${1:-}"
    vault_read apps.json 2>/dev/null | jq -c --arg a "$filter" '[to_entries[]
        | select((.value.preview_of // "") != "" and ($a == "" or .value.preview_of == $a))
        | {name: .key, app: .value.preview_of, branch: (.value.branch // ""), domain: (.value.domain // ""),
           url: ("https://" + (.value.domain // "")), php: (.value.php // null), created_at: (.value.created_at // null),
           keep: ((.value.preview_keep // false) == true),
           auto: ((.value.webhook_auto // "on") != "off"),
           webhook: ((.value.git_webhook_id // "") | tostring != ""),
           database: (if (.value.custom // false) == true then ((.value.databases // [])[0].name // null) else .key end)}]' 2>/dev/null || echo '[]'
}

preview_list() {
    local filter="" a
    for a in "$@"; do [[ "$a" == --* ]] || { filter="$a"; break; }; done
    unset ARG_json
    parse_args "$@"
    [[ -z "$filter" ]] || app_exists "$filter" || { error "App '${filter}' not found"; exit 1; }
    local j; j=$(_preview_json "$filter")
    [[ -n "$j" ]] || j="[]"
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --argjson p "$j" --arg base "$(server_domain)" '{server_domain: (if $base == "" then null else $base end), previews: $p}'
        return 0
    fi
    echo -e "\n${BOLD}Previews${NC}${filter:+ of ${filter}}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$(jq 'length' <<< "$j")" == "0" ]]; then
        if [[ -z "$(server_domain)" ]]; then
            echo -e "  ${DIM}None. Previews need the server's domain: cipi server domain set *.example.com${NC}"
        else
            echo -e "  ${DIM}None. cipi preview create <app> <branch>${NC}"
        fi
        echo ""
        return 0
    fi
    jq -r '.[] | [.name, .app, .branch, .url, (if .keep then "kept" else "with its branch" end)] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r n app b url kept; do
            printf "  ${CYAN}%-28s${NC} %s ${DIM}@${NC} %s\n" "$n" "$app" "$b"
            printf "  %-28s ${DIM}%s — removed %s${NC}\n" "" "$url" "$kept"
        done
    echo ""
}

# A preview by its name, or by the app and the branch it is of.
_preview_resolve() {   # <name | app> [branch]
    local a="${1:-}" b="${2:-}" n=""
    if [[ -n "$b" && "$b" != --* ]]; then
        n=$(_preview_find "$a" "$b")
        [[ -n "$n" ]] || { error "'${a}' has no preview of '${b}'"; return 1; }
    else
        n="$a"
        app_exists "$n" || { error "Preview '${n}' not found"; return 1; }
        [[ -n "$(app_get "$n" preview_of)" ]] || { error "'${n}' is not a preview — an app is removed with: cipi app delete ${n}"; return 1; }
    fi
    printf '%s\n' "$n"
}

preview_delete() {
    [[ -n "${1:-}" && "${1:-}" != --* ]] || { error "Usage: cipi preview delete <preview> [--yes]  |  cipi preview delete <app> <branch> [--yes]"; exit 1; }
    local name; name=$(_preview_resolve "${1:-}" "${2:-}") || exit 1
    unset ARG_yes ARG_force
    parse_args "$@"
    local src branch host
    src=$(app_get "$name" preview_of); branch=$(app_get "$name" branch); host=$(app_get "$name" domain)
    if [[ "${ARG_yes:-}" != "true" && "${ARG_force:-}" != "true" ]]; then
        echo ""; warn "Will permanently delete the preview ${name} (${src} @ ${branch}): its host ${host}, its database, its files"
        confirm "Delete the preview '${name}'?" || { info "Cancelled"; return 0; }
    fi
    "$CIPI_BIN" app delete "$name" --force < /dev/null || { error "The preview '${name}' was not removed"; exit 1; }
    rm -f "${CIPI_PREVIEW_STATE}/${name}.checked" 2>/dev/null || true
    log_action "PREVIEW DELETED: ${name} of ${src} branch=${branch}"
    success "Preview '${name}' removed (${src} @ ${branch})"
}

preview_keep() {
    local name="${1:-}" state="${2:-}"
    [[ -n "$name" && -n "$state" ]] || { error "Usage: cipi preview keep <preview> on|off"; exit 1; }
    name=$(_preview_resolve "$name") || exit 1
    case "$state" in
        on|true)   app_set_json "$name" preview_keep true;  success "'${name}' stays when its branch is deleted — remove it with: cipi preview delete ${name}" ;;
        off|false) app_unset "$name" preview_keep;          success "'${name}' is removed when its branch is deleted" ;;
        *) error "Usage: cipi preview keep <preview> on|off"; exit 1 ;;
    esac
}

# Remove the previews whose branch is gone. The repository is asked with the
# preview's own key: only "it answers, and has no such branch" removes one —
# a repository that cannot be reached removes nothing. With --cron a preview
# nobody flagged is asked about every CIPI_PREVIEW_RECHECK seconds.
preview_sweep() {
    unset ARG_cron
    parse_args "$@"
    local cron="${ARG_cron:-}" name src repository branch flag stamp now last rc removed=0 checked=0
    # shellcheck source=/dev/null
    declare -f _git_ls_remote >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    install -d -m 700 -o root -g root "$CIPI_PREVIEW_STATE" 2>/dev/null || mkdir -p "$CIPI_PREVIEW_STATE" 2>/dev/null || true
    now=$(date +%s)
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        [[ "$(app_get "$name" preview_keep)" == "true" ]] && continue
        repository=$(app_get "$name" repository); branch=$(app_get "$name" branch); src=$(app_get "$name" preview_of)
        [[ -n "$repository" && -n "$branch" ]] || continue
        flag="/home/${name}/.cipi/branch-deleted"
        stamp="${CIPI_PREVIEW_STATE}/${name}.checked"
        if [[ "$cron" == "true" && ! -e "$flag" ]]; then
            last=$(stat -c %Y "$stamp" 2>/dev/null || echo 0)
            (( now - last >= CIPI_PREVIEW_RECHECK )) || continue
        fi
        checked=$((checked + 1))
        rc=0; _git_ls_remote "$name" "$repository" "$branch" || rc=$?
        : > "$stamp" 2>/dev/null || true
        if [[ $rc -eq 2 ]]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] ${name}: branch '${branch}' is gone from the repository — removing the preview of ${src}"
            if "$CIPI_BIN" app delete "$name" --force < /dev/null >/dev/null 2>&1; then
                rm -f "$stamp" 2>/dev/null || true
                log_action "PREVIEW REMOVED (branch deleted): ${name} of ${src} branch=${branch}"
                removed=$((removed + 1))
                [[ "$cron" == "true" ]] || success "Preview '${name}' removed: '${branch}' is gone"
            else
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] ${name}: could not be removed — cipi preview delete ${name}"
            fi
        elif [[ $rc -eq 0 ]]; then
            # The branch is there (deleted and pushed again): the note is stale.
            [[ -e "$flag" ]] && { app_rm "$name" "$flag" 2>/dev/null || true; }
        else
            [[ "$cron" == "true" ]] || warn "${name}: the repository did not answer${GIT_ACCESS_ERROR:+ (${GIT_ACCESS_ERROR})} — left as it is"
        fi
    done < <(_preview_names)
    # The stamps of previews that are gone.
    local f n
    for f in "${CIPI_PREVIEW_STATE}"/*.checked; do
        [[ -f "$f" ]] || continue
        n="${f##*/}"; n="${n%.checked}"
        app_exists "$n" || rm -f "$f"
    done
    [[ "$cron" == "true" ]] || info "${checked} preview(s) asked about, ${removed} removed"
    return 0
}

# cipi app feature-branch <app> <branch> [--delete] […]
preview_from_app() {
    local a
    for a in "$@"; do
        if [[ "$a" == "--delete" || "$a" == "--remove" ]]; then
            local -a rest=()
            for a in "$@"; do [[ "$a" == "--delete" || "$a" == "--remove" ]] || rest+=("$a"); done
            preview_delete "${rest[@]}"
            return
        fi
    done
    if [[ -n "${1:-}" && -z "${2:-}" ]]; then preview_list "$1"; return; fi
    preview_create "$@"
}

preview_command() {
    local sub="${1:-list}"; shift || true
    case "$sub" in
        create|add|new)   preview_create "$@" ;;
        list|ls|status)   preview_list "$@" ;;
        delete|remove|rm) preview_delete "$@" ;;
        keep)             preview_keep "$@" ;;
        sweep)            preview_sweep "$@" ;;
        --json)           preview_list --json "$@" ;;
        *) error "Unknown: cipi preview ${sub}"
           echo "Use: create <app> <branch> [--db=empty|copy|none] [--no-deploy] [--no-ssl] [--keep] | list [app] [--json] | keep <preview> on|off | delete <preview> [--yes] | sweep"
           exit 1 ;;
    esac
}
